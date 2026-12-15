"""
2-Section Multi-Version Exam Generator & Auto/Manual Grading Distributor (Req 5 & 6).
- Section 1 (section_number=1): TRUE_FALSE questions (صح أو خطأ)
- Section 2 (section_number=2): MCQ questions with numbered choices (1, 2, 3, 4)
- Grading Modes:
  * AUTO: splits section1_total_marks equally across Section 1, and section2_total_marks equally across Section 2.
  * MANUAL: uses custom mark per question.
"""
import hashlib
import hmac
import json
import random
from typing import Dict, List, Tuple

from sqlalchemy.orm import Session

from app.config import settings
from app.models import (
    AnswerSheet,
    Exam,
    ExamVersion,
    Question,
    Student,
    SyncOutbox,
    VersionQuestion,
)

VERSION_CODES = ["A", "B", "C", "D"]
VERSION_LABELS_AR = {"A": "أ", "B": "ب", "C": "ج", "D": "د"}


def build_qr_payload(tenant_username: str, exam_id: str, version_code: str, student_code: str) -> str:
    """Compact HMAC-signed QR payload identifying tenant + exam + version + student."""
    exam_short = exam_id.replace("-", "")[:10]
    tenant_short = tenant_username[:10]
    body = f"SEAS2|{tenant_short}|{exam_short}|{version_code}|{student_code}"
    sig = hmac.new(
        settings.qr_hmac_secret.encode("utf-8"),
        body.encode("utf-8"),
        hashlib.sha256,
    ).hexdigest()[:10].upper()
    return f"{body}|{sig}"


def verify_qr_payload(qr_payload: str) -> bool:
    parts = qr_payload.split("|")
    if len(parts) == 6 and parts[0] == "SEAS2":
        body = "|".join(parts[:5])
        expected = hmac.new(
            settings.qr_hmac_secret.encode("utf-8"),
            body.encode("utf-8"),
            hashlib.sha256,
        ).hexdigest()[:10].upper()
        return hmac.compare_digest(expected, parts[5])
    # Legacy SEAS1 compatibility
    if len(parts) == 5 and parts[0] == "SEAS1":
        body = "|".join(parts[:4])
        expected = hmac.new(
            settings.qr_hmac_secret.encode("utf-8"),
            body.encode("utf-8"),
            hashlib.sha256,
        ).hexdigest()[:10].upper()
        return hmac.compare_digest(expected, parts[4])
    return False


def _shuffle_options(
    question: Question,
    do_shuffle: bool,
    rng: random.Random,
) -> Tuple[Dict[str, str], str]:
    options: Dict[str, str] = json.loads(question.options_json)

    # Keep Section 1 True/False fixed (T=صح, F=خطأ)
    if question.question_type == "TRUE_FALSE" or not do_shuffle:
        return options, question.correct_key

    # Section 2 MCQ: numbered choices 1, 2, 3, 4
    keys = list(options.keys())
    items = [(k, options[k]) for k in keys]
    rng.shuffle(items)

    shuffled_map: Dict[str, str] = {}
    new_correct = question.correct_key
    for new_key, (old_key, text) in zip(keys, items):
        shuffled_map[new_key] = text
        if old_key == question.correct_key:
            new_correct = new_key

    return shuffled_map, new_correct


def _split_section_marks(total: float, count: int) -> List[float]:
    """Equally distribute section total marks across `count` questions with exact sum."""
    if count <= 0:
        return []
    per_q = round(total / count, 2)
    marks = [per_q] * count
    diff = round(total - sum(marks), 2)
    if abs(diff) > 0:
        marks[-1] = round(marks[-1] + diff, 2)
    return marks


def compute_structured_question_marks(
    question_pairs: List[Tuple[Question, float]],
    grading_mode: str,
    section1_total_marks: float,
    section2_total_marks: float,
) -> Tuple[List[Tuple[Question, float]], List[Tuple[Question, float]], float, float, float]:
    """
    Partition questions into Section 1 (TRUE_FALSE) and Section 2 (MCQ 1..4) and assign marks
    according to AUTO (equal section split) or MANUAL (per-question custom weight).
    """
    tf_raw = [(q, m) for (q, m) in question_pairs if q.question_type == "TRUE_FALSE"]
    mcq_raw = [(q, m) for (q, m) in question_pairs if q.question_type != "TRUE_FALSE"]

    if grading_mode == "AUTO":
        s1_total = section1_total_marks if tf_raw else 0.0
        s2_total = section2_total_marks if mcq_raw else 0.0
        if tf_raw and s1_total <= 0:
            s1_total = float(len(tf_raw))
        if mcq_raw and s2_total <= 0:
            s2_total = float(len(mcq_raw) * 2)

        tf_marks = _split_section_marks(s1_total, len(tf_raw))
        mcq_marks = _split_section_marks(s2_total, len(mcq_raw))
        tf_final = [(q, mk) for (q, _), mk in zip(tf_raw, tf_marks)]
        mcq_final = [(q, mk) for (q, _), mk in zip(mcq_raw, mcq_marks)]
    else:
        tf_final = [(q, round(float(m), 2)) for (q, m) in tf_raw]
        mcq_final = [(q, round(float(m), 2)) for (q, m) in mcq_raw]
        s1_total = round(sum(m for _, m in tf_final), 2)
        s2_total = round(sum(m for _, m in mcq_final), 2)

    grand_total = round(s1_total + s2_total, 2)
    return tf_final, mcq_final, s1_total, s2_total, grand_total


def generate_exam_versions_and_sheets(
    db: Session,
    tenant_username: str,
    exam: Exam,
    tf_pairs: List[Tuple[Question, float]],
    mcq_pairs: List[Tuple[Question, float]],
    version_count: int,
    shuffle_questions: bool,
    shuffle_options: bool,
    students: List[Student],
) -> List[ExamVersion]:
    """Generate 1..4 versions preserving Section 1 (True/False) then Section 2 (MCQ 1-4)."""
    created_versions: List[ExamVersion] = []
    codes = VERSION_CODES[:version_count]

    for v_idx, v_code in enumerate(codes):
        rng = random.Random(f"{exam.id}-{v_code}-{v_idx}")

        ordered_tf = list(tf_pairs)
        ordered_mcq = list(mcq_pairs)
        if shuffle_questions:
            rng.shuffle(ordered_tf)
            rng.shuffle(ordered_mcq)

        combined: List[Tuple[int, Question, float]] = (
            [(1, q, m) for q, m in ordered_tf] + [(2, q, m) for q, m in ordered_mcq]
        )

        answer_key: Dict[str, dict] = {}
        version = ExamVersion(
            exam_id=exam.id,
            version_code=v_code,
            answer_key_json="{}",
        )
        db.add(version)
        db.flush()

        for q_order, (sec_no, q, marks) in enumerate(combined, start=1):
            shuffled_opts, mapped_correct = _shuffle_options(q, shuffle_options, rng)
            vq = VersionQuestion(
                exam_version_id=version.id,
                question_id=q.id,
                section_number=sec_no,
                question_order=q_order,
                shuffled_options_map=json.dumps(shuffled_opts, ensure_ascii=False),
                mapped_correct_opt=mapped_correct,
                marks=marks,
            )
            db.add(vq)
            answer_key[str(q_order)] = {
                "section": sec_no,
                "question_id": q.id,
                "correct": mapped_correct,
                "type": q.question_type,
                "marks": marks,
            }

        version.answer_key_json = json.dumps(answer_key, ensure_ascii=False)
        created_versions.append(version)

    db.flush()

    sorted_students = sorted(students, key=lambda s: (s.student_code, s.full_name))
    for idx, student in enumerate(sorted_students):
        assigned_version = created_versions[idx % len(created_versions)]
        qr_payload = build_qr_payload(tenant_username, exam.id, assigned_version.version_code, student.student_code)
        sheet = AnswerSheet(
            exam_version_id=assigned_version.id,
            student_id=student.id,
            qr_payload=qr_payload,
            sync_status="PENDING",
        )
        db.add(sheet)

    # Record change in external sync outbox (Req 6)
    db.add(
        SyncOutbox(
            entity_type="exam",
            entity_id=exam.id,
            action="UPSERT",
            payload_json=json.dumps(
                {
                    "exam_id": exam.id,
                    "title": exam.title,
                    "total_marks": exam.total_marks,
                    "grading_mode": exam.grading_mode,
                    "versions": len(created_versions),
                    "sheets": len(sorted_students),
                },
                ensure_ascii=False,
            ),
        )
    )

    db.commit()
    return created_versions
