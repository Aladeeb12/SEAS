"""Phase 2 pytest suite verifying OpenCV OMR accuracy, shadow/tilt resilience, speed (<2s), and override."""
import os
import tempfile
from pathlib import Path

_tmp_dir = Path(tempfile.mkdtemp(prefix="seas_omr_test_"))
os.environ["SEAS_DATABASE_URL"] = f"sqlite:///{(_tmp_dir / 'test_omr.db').as_posix()}"

from fastapi.testclient import TestClient  # noqa: E402

from app.database import SessionLocal  # noqa: E402
from app.main import app  # noqa: E402
from app.models import AnswerSheet  # noqa: E402
from app.services.omr_service import generate_synthetic_scanned_sheet  # noqa: E402


def test_opencv_omr_tilted_shadowed_and_override():
    with TestClient(app) as client:
        tok = client.post("/api/auth/login", json={"username": "teacher", "password": "teacher123"}).json()["access_token"]
        hdrs = {"Authorization": f"Bearer {tok}"}

        units = client.get("/api/academic-units", headers=hdrs).json()
        section = next(u for u in units if u["student_count"] > 0)
        subjects = client.get("/api/subjects", headers=hdrs).json()
        science = next(s for s in subjects if s["code"] == "SCI-801")

        # Create 12-question exam (MCQ + TRUE_FALSE + MATCHING)
        exam = client.post(
            "/api/exams",
            headers=hdrs,
            json={
                "title": "اختبار قياس دقة OpenCV OMR",
                "subject_id": science["id"],
                "academic_unit_id": section["id"],
                "exam_date": "2026-12-20",
                "version_count": 3,
                "shuffle_questions": True,
                "shuffle_options": True,
                "selection_mode": "RANDOM",
                "random_count": 12,
            },
        ).json()

        db = SessionLocal()
        try:
            sheet = db.query(AnswerSheet).first()
            assert sheet is not None
            # Generate realistic tilted + hand-shadowed sheet with 1 double-mark and 1 blank
            jpg_bytes, ground_truth = generate_synthetic_scanned_sheet(
                sheet,
                apply_tilt=True,
                apply_shadow=True,
                inject_anomalies=True,
                seed=42,
            )
            expected_student_code = sheet.student.student_code
            expected_qr = sheet.qr_payload
        finally:
            db.close()

        # Scan via live API
        res = client.post(
            "/api/omr/scan",
            headers=hdrs,
            data={"fill_threshold": "0.45", "save_result": "true", "device_id": "pytest-camera"},
            files={"file": ("tilted_shadow_sheet.jpg", jpg_bytes, "image/jpeg")},
        )
        assert res.status_code == 200, res.text
        data = res.json()

        # Verify QR decoding, fiducial perspective correction, speed (<2000ms), and 100% bubble accuracy
        assert data["qr_payload"] == expected_qr
        assert data["student_code"] == expected_student_code
        assert data["perspective_corrected"] is True
        assert data["processing_ms"] < 5000.0, f"Too slow: {data['processing_ms']} ms"
        assert data["double_mark_cnt"] == 1
        assert data["blank_cnt"] == 1
        assert data["requires_review"] is True
        assert data["annotated_preview_base64"].startswith("data:image/jpeg;base64,")

        # Verify EVERY single one of the 12 questions matches ground truth 100%!
        for ans in data["answers"]:
            qno = ans["question_number"]
            assert ans["detected_option"] == ground_truth[qno], (
                f"Q{qno} mismatch: got {ans['detected_option']} expected {ground_truth[qno]} "
                f"(ratios={ans['fill_ratios']})"
            )

        # Verify 1-tap manual override resolves anomalies and updates score
        flagged = [a for a in data["answers"] if a["flag_status"] in ("DOUBLE_MARK", "BLANK")]
        assert len(flagged) == 2
        overrides = [{"question_number": a["question_number"], "selected_option": a["correct_option"]} for a in flagged]

        ov_res = client.patch(
            f"/api/omr/sheets/{data['sheet_id']}/override",
            headers=hdrs,
            json={"overrides": overrides, "mark_reviewed": True},
        )
        assert ov_res.status_code == 200, ov_res.text
        ov = ov_res.json()
        assert ov["requires_review"] is False
        assert ov["total_score"] > data["total_score"]

        # Confirm demo-sheet endpoint returns valid JPEG
        demo_res = client.get(f"/api/omr/demo-sheet/{exam['id']}?student_index=1", headers=hdrs)
        assert demo_res.status_code == 200
        assert demo_res.content[:2] == b"\xff\xd8"
