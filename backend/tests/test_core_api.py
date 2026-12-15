"""End-to-end pytest suite verifying SEAS Phase 1 Core (FR-01..09, FR-15..18, PDF & QR)."""
import io
import os
import tempfile
from pathlib import Path

# Point to an isolated temporary SQLite database before importing app modules
_tmp_dir = Path(tempfile.mkdtemp(prefix="seas_test_"))
os.environ["SEAS_DATABASE_URL"] = f"sqlite:///{(_tmp_dir / 'test_seas.db').as_posix()}"

from fastapi.testclient import TestClient  # noqa: E402
from openpyxl import Workbook  # noqa: E402
import docx  # noqa: E402

from app.main import app  # noqa: E402
from app.services.exam_generator import verify_qr_payload  # noqa: E402


def _auth_headers(client: TestClient, username: str = "admin", password: str = "admin123") -> dict:
    res = client.post("/api/auth/login", json={"username": username, "password": password})
    assert res.status_code == 200, res.text
    token = res.json()["access_token"]
    return {"Authorization": f"Bearer {token}"}


def test_full_phase1_workflow():
    with TestClient(app) as client:
        # 1. Health check & RBAC Login (FR-01)
        health = client.get("/api/health")
        assert health.status_code == 200
        assert health.json()["status"] == "ok"

        admin_hdrs = _auth_headers(client, "admin", "admin123")
        teacher_hdrs = _auth_headers(client, "teacher", "teacher123")
        proctor_hdrs = _auth_headers(client, "proctor", "proctor123")

        # Proctor cannot manage users
        assert client.get("/api/users", headers=proctor_hdrs).status_code == 403
        assert client.get("/api/users", headers=admin_hdrs).status_code == 200

        # 2. Institution & Flexible Academic Hierarchy (FR-02)
        inst = client.get("/api/institution", headers=admin_hdrs).json()
        assert inst["institution_type"] == "SCHOOL"

        units = client.get("/api/academic-units", headers=teacher_hdrs).json()
        section = next(u for u in units if u["unit_level"] == "section")
        subjects = client.get("/api/subjects", headers=teacher_hdrs).json()
        science = next(s for s in subjects if s["code"] == "SCI-801")

        # 3. Student Excel Import & Duplicate Prevention (FR-03)
        wb = Workbook()
        ws = wb.active
        ws.append(["الرقم المدرسي", "الاسم الكامل"])
        ws.append(["2026901", "طالب اختبار أول"])
        ws.append(["2026902", "طالب اختبار ثاني"])
        ws.append(["2026901", "طالب مكرر"])  # duplicate should be skipped
        xlsx_buf = io.BytesIO()
        wb.save(xlsx_buf)
        xlsx_buf.seek(0)

        imp_res = client.post(
            "/api/students/import",
            headers=admin_hdrs,
            data={"academic_unit_id": section["id"]},
            files={"file": ("students.xlsx", xlsx_buf.getvalue(), "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")},
        )
        assert imp_res.status_code == 200, imp_res.text
        assert imp_res.json()["imported_count"] == 2
        assert imp_res.json()["skipped_count"] == 1

        # 4. Question Bank CRUD & Word (.docx) Import (FR-04, FR-05)
        doc = docx.Document()
        table = doc.add_table(rows=2, cols=8)
        for i, h in enumerate(["النوع", "نص السؤال", "أ", "ب", "ج", "د", "الإجابة", "الدرجة"]):
            table.rows[0].cells[i].text = h
        for i, v in enumerate(["MCQ", "ما أكبر محيط على سطح الأرض؟", "الأطلسي", "الهادئ", "الهندي", "المتجمد", "ب", "1.5"]):
            table.rows[1].cells[i].text = v
        docx_buf = io.BytesIO()
        doc.save(docx_buf)
        docx_buf.seek(0)

        q_imp = client.post(
            "/api/questions/import",
            headers=teacher_hdrs,
            data={"subject_id": science["id"]},
            files={"file": ("q.docx", docx_buf.getvalue(), "application/vnd.openxmlformats-officedocument.wordprocessingml.document")},
        )
        assert q_imp.status_code == 200, q_imp.text
        assert q_imp.json()["imported_count"] == 1

        # 5. Create Multi-Version Exam (A, B, C) with Shuffling (FR-06, FR-07)
        exam_res = client.post(
            "/api/exams",
            headers=teacher_hdrs,
            json={
                "title": "اختبار تجريبي شامل",
                "subject_id": science["id"],
                "academic_unit_id": section["id"],
                "exam_date": "2026-12-15",
                "version_count": 3,
                "shuffle_questions": True,
                "shuffle_options": True,
                "selection_mode": "RANDOM",
                "random_count": 10,
            },
        )
        assert exam_res.status_code == 201, exam_res.text
        exam = exam_res.json()
        assert len(exam["versions"]) == 3
        assert exam["student_count"] >= 12

        # 6. Verify Offline Bundle & HMAC Signed QR Payloads (FR-08, FR-09, NFR-05)
        bundle_res = client.get(f"/api/exams/{exam['id']}/bundle", headers=proctor_hdrs)
        assert bundle_res.status_code == 200
        bundle = bundle_res.json()
        assert len(bundle["expected_sheets"]) == exam["student_count"]
        for sh in bundle["expected_sheets"]:
            assert verify_qr_payload(sh["qr_payload"]) is True

        # 7. Verify PDF Generation (Question Paper, Answer Key, Standardized A4 QR Bubble Sheets)
        q_pdf = client.get(f"/api/exams/{exam['id']}/versions/A/pdf", headers=teacher_hdrs)
        assert q_pdf.status_code == 200
        assert q_pdf.content.startswith(b"%PDF")
        assert len(q_pdf.content) > 5_000

        key_pdf = client.get(f"/api/exams/{exam['id']}/versions/B/pdf?include_key=true", headers=teacher_hdrs)
        assert key_pdf.status_code == 200
        assert key_pdf.content.startswith(b"%PDF")

        bubble_pdf = client.get(f"/api/exams/{exam['id']}/bubble-sheets/pdf", headers=teacher_hdrs)
        assert bubble_pdf.status_code == 200
        assert bubble_pdf.content.startswith(b"%PDF")
        assert len(bubble_pdf.content) > 15_000

        # 8. Verify Idempotent Sync + Reports + Difficulty Analytics + Excel/PDF Export (FR-15..17)
        first_sheet = bundle["expected_sheets"][0]
        v_key = next(v["answer_key"] for v in bundle["versions"] if v["version_code"] == first_sheet["version_code"])
        sync_answers = [
            {"question_number": int(qno), "detected_option": info["correct"], "flag_status": "OK"}
            for qno, info in v_key.items()
        ]
        sync_res = client.post(
            "/api/sync/sheets",
            headers=proctor_hdrs,
            json={"sheets": [{"qr_payload": first_sheet["qr_payload"], "device_id": "test-phone", "answers": sync_answers}]},
        )
        assert sync_res.status_code == 200
        assert sync_res.json()["synced_count"] == 1

        report = client.get(f"/api/reports/exams/{exam['id']}", headers=teacher_hdrs).json()
        assert report["graded_students"] == 1
        assert report["average_percentage"] == 100.0
        assert len(report["difficulty_analysis"]) == 10

        excel_rep = client.get(f"/api/reports/exams/{exam['id']}/export/excel", headers=teacher_hdrs)
        assert excel_rep.status_code == 200
        assert excel_rep.content[:2] == b"PK"  # valid .xlsx zip

        pdf_rep = client.get(f"/api/reports/exams/{exam['id']}/export/pdf", headers=teacher_hdrs)
        assert pdf_rep.status_code == 200
        assert pdf_rep.content.startswith(b"%PDF")

        # 9. Verify Backup creation & listing (FR-18)
        bkp = client.post("/api/backups", headers=admin_hdrs)
        assert bkp.status_code == 200
        bkp_list = client.get("/api/backups", headers=admin_hdrs).json()["backups"]
        assert len(bkp_list) >= 1
