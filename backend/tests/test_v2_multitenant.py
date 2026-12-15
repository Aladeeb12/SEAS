"""Comprehensive pytest suite verifying ALL 6 SEAS v2.0 architectural requirements."""
import io
import os
import tempfile
from pathlib import Path

_tmp_dir = Path(tempfile.mkdtemp(prefix="seas_v2_test_"))
os.environ["SEAS_REGISTRY_DB_PATH"] = (_tmp_dir / "registry.db").as_posix()
os.environ["SEAS_TENANTS_DIR"] = (_tmp_dir / "tenants").as_posix()

from fastapi.testclient import TestClient  # noqa: E402
from openpyxl import Workbook  # noqa: E402

from app.database import open_tenant_session, reset_all_engines_for_tests  # noqa: E402
from app.main import app  # noqa: E402
from app.models import AnswerSheet  # noqa: E402
from app.services.omr_service import generate_synthetic_scanned_sheet  # noqa: E402


def _login(client: TestClient, inst_user: str, user: str, pwd: str):
    res = client.post(
        "/api/auth/login",
        json={"institution_username": inst_user, "username": user, "password": pwd},
    )
    assert res.status_code == 200, res.text
    data = res.json()
    return data, {"Authorization": f"Bearer {data['access_token']}"}


def test_v2_full_multitenant_rbac_2section_omr_portal_sync():
    reset_all_engines_for_tests()
    with TestClient(app) as client:
        # 1. Multi-Tenancy + Isolated Local DB + Mandatory Onboarding Gate (Req 1 & 6)
        reg = client.post(
            "/api/tenants/register",
            json={
                "institution_username": "future_academy",
                "display_name": "أكاديمية المستقبل",
                "institution_type": "INSTITUTE",
                "admin_full_name": "مدير الأكاديمية",
                "admin_password": "secret123",
            },
        )
        assert reg.status_code == 201, reg.text
        reg_data = reg.json()
        assert reg_data["profile_completed"] is False
        assert (_tmp_dir / "tenants" / "tenant_future_academy.db").exists()
        f_hdrs = {"Authorization": f"Bearer {reg_data['access_token']}"}

        # Blocked with 428 before completing mandatory profile!
        blocked = client.post(
            "/api/academic-units",
            headers=f_hdrs,
            json={"name": "برنامج البرمجة", "unit_level": "program"},
        )
        assert blocked.status_code == 428

        # Complete mandatory profile
        prof = client.put(
            "/api/institution/profile",
            headers=f_hdrs,
            json={
                "name": "أكاديمية المستقبل التقنية",
                "institution_type": "INSTITUTE",
                "director_name": "د. فهد العلي",
                "phone": "0559998877",
                "city": "جدة",
                "address": "طريق الملك",
                "academic_year": "2026-2027",
                "enable_student_portal": True,
            },
        )
        assert prof.status_code == 200, prof.text
        assert prof.json()["profile_completed"] is True

        # Now unlocked & completely isolated (0 students in future_academy vs 12 in alamal)
        assert len(client.get("/api/students", headers=f_hdrs).json()) == 0

        # 2. Switch to seeded `alamal` institution — verify isolation + Teachers & Students Excel Import (Req 2)
        _, admin_h = _login(client, "alamal", "admin", "admin123")
        _, teacher_h = _login(client, "alamal", "teacher", "teacher123")
        _, grader_h = _login(client, "alamal", "grader", "grader123")
        _, student_h = _login(client, "alamal", "2026001", "1234")

        # Import Teachers with relational Subject + Section links via Excel
        twb = Workbook()
        tws = twb.active
        tws.append(["الاسم الكامل", "اسم المستخدم", "كلمة المرور", "المواد", "الشعب"])
        tws.append(["أ. طارق المعلم", "tariq_t", "pass1234", "العلوم العامة, الرياضيات", "شعبة (أ)"])
        tbuf = io.BytesIO()
        twb.save(tbuf)
        t_imp = client.post(
            "/api/teachers/import",
            headers=admin_h,
            files={"file": ("teachers.xlsx", tbuf.getvalue(), "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")},
        )
        assert t_imp.status_code == 200, t_imp.text
        assert t_imp.json()["imported_count"] == 1

        teachers_list = client.get("/api/teachers", headers=admin_h).json()
        tariq = next(t for t in teachers_list if t["username"] == "tariq_t")
        assert len(tariq["assignments"]) == 2  # Linked to 2 subjects x 1 section automatically!

        # 3. Dynamic Fine-Grained RBAC Control (Req 3 & 4)
        subjects = client.get("/api/subjects", headers=admin_h).json()
        science = next(s for s in subjects if s["code"] == "SCI-801")
        units = client.get("/api/academic-units", headers=admin_h).json()
        section_a = next(u for u in units if u["name"] == "شعبة (أ)")

        # Teacher initially can upload questions
        q_ok = client.post(
            "/api/questions",
            headers=teacher_h,
            json={
                "subject_id": science["id"],
                "question_type": "MCQ",
                "stem_text": "سؤال اختبار صلاحيات",
                "options": {"1": "خيار 1", "2": "خيار 2", "3": "خيار 3", "4": "خيار 4"},
                "correct_key": "2",
                "default_weight": 1.0,
            },
        )
        assert q_ok.status_code == 201, q_ok.text

        # Admin dynamically revokes `upload_questions` from teacher
        all_users = client.get("/api/users", headers=admin_h).json()
        teacher_u = next(u for u in all_users if u["username"] == "teacher")
        client.patch(
            f"/api/users/{teacher_u['id']}",
            headers=admin_h,
            json={"permissions": {"upload_questions": False}},
        )
        q_denied = client.post(
            "/api/questions",
            headers=teacher_h,
            json={
                "subject_id": science["id"],
                "question_type": "TRUE_FALSE",
                "stem_text": "يجب رفضه",
                "options": {"T": "صح", "F": "خطأ"},
                "correct_key": "T",
                "default_weight": 1.0,
            },
        )
        assert q_denied.status_code == 403

        # Grader (المصحح) strictly restricted: cannot view questions/users/reports
        assert client.get("/api/questions", headers=grader_h).status_code == 403
        assert client.get("/api/users", headers=grader_h).status_code == 403

        # 4. 2-Section Exam (Section 1: TF + Section 2: MCQ 1-4) with AUTO Equal Section Distribution (Req 5)
        exam_res = client.post(
            "/api/exams",
            headers=admin_h,
            json={
                "title": "اختبار منتصف الفصل — هيكل الفقرتين",
                "subject_id": science["id"],
                "academic_unit_id": section_a["id"],
                "exam_date": "2026-12-20",
                "version_count": 3,
                "shuffle_questions": True,
                "shuffle_options": True,
                "grading_mode": "AUTO",
                "section1_total_marks": 10.0,  # 4 TF -> 2.5 each
                "section2_total_marks": 20.0,  # 4 MCQ -> 5.0 each
                "selection_mode": "RANDOM",
                "random_tf_count": 4,
                "random_mcq_count": 4,
            },
        )
        assert exam_res.status_code == 201, exam_res.text
        exam = exam_res.json()
        assert exam["grading_mode"] == "AUTO"
        assert exam["section1_total_marks"] == 10.0
        assert exam["section2_total_marks"] == 20.0
        assert exam["total_marks"] == 30.0
        v_a = exam["versions"][0]
        assert v_a["section1_count"] == 4
        assert v_a["section2_count"] == 4
        # Confirm Section 1 (Q1..4) = TRUE_FALSE (2.5 marks), Section 2 (Q5..8) = MCQ 1..4 (5.0 marks)
        for qno in ("1", "2", "3", "4"):
            assert v_a["answer_key"][qno]["section"] == 1
            assert v_a["answer_key"][qno]["marks"] == 2.5
        for qno in ("5", "6", "7", "8"):
            assert v_a["answer_key"][qno]["section"] == 2
            assert v_a["answer_key"][qno]["marks"] == 5.0
            assert v_a["answer_key"][qno]["correct"] in {"1", "2", "3", "4"}

        # PDF generation works for both 2-section question paper and 1-2-3-4 bubble sheets
        assert client.get(f"/api/exams/{exam['id']}/versions/A/pdf", headers=admin_h).content.startswith(b"%PDF")
        assert client.get(f"/api/exams/{exam['id']}/bubble-sheets/pdf", headers=admin_h).content.startswith(b"%PDF")

        # 5. OpenCV OMR Scan by GRADER role on student `2026001` tilted+shadowed sheet (Req 4 & 5)
        tdb = open_tenant_session("alamal")
        try:
            sheet_001 = next(
                s for s in tdb.query(AnswerSheet).all() if s.student.student_code == "2026001"
            )
            jpg_bytes, ground_truth = generate_synthetic_scanned_sheet(
                sheet_001, apply_tilt=True, apply_shadow=True, inject_anomalies=False, seed=7
            )
        finally:
            tdb.close()

        scan_res = client.post(
            "/api/omr/scan",
            headers=grader_h,
            data={"fill_threshold": "0.45", "save_result": "true"},
            files={"file": ("s001.jpg", jpg_bytes, "image/jpeg")},
        )
        assert scan_res.status_code == 200, scan_res.text
        assert scan_res.json()["grader_only_mode"] is True
        assert scan_res.json()["student_code"] == "2026001"

        # 6. Student / Parent Read-Only Portal sees ONLY their graded result (Req 4)
        portal = client.get("/api/portal/my-results", headers=student_h)
        assert portal.status_code == 200, portal.text
        p_data = portal.json()
        assert p_data["student"]["student_code"] == "2026001"
        assert len(p_data["results"]) == 1
        assert p_data["results"][0]["is_graded"] is True
        assert p_data["results"][0]["total_marks"] == 30.0
        # Student cannot access admin/teacher endpoints
        assert client.get("/api/exams", headers=student_h).status_code == 403

        # 7. Tenant-Isolated Backup & External Sync Snapshot (Req 6)
        assert client.post("/api/backups", headers=admin_h).status_code == 200
        snap = client.get("/api/external-sync/snapshot", headers=admin_h)
        assert snap.status_code == 200
        assert snap.json()["tenant_username"] == "alamal"
        assert snap.json()["counts"]["exams"] >= 1
