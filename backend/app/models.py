"""
Per-Tenant Isolated 3NF SQLAlchemy Database Models (SEAS v2.0 Multi-Tenant).

Covers:
- Complete Institution Profile & Mandatory Onboarding (`profile_completed`, `enable_student_portal`)
- Dynamic Fine-Grained RBAC (`User.role`, `User.permissions_json`, `User.linked_student_id`)
- Relational Teacher Assignments (`TeacherAssignment` linking Teacher <-> Subject <-> AcademicUnit)
- Structured 2-Section Exams (`SECTION_1_TF` + `SECTION_2_MCQ` with options 1, 2, 3, 4)
- Dual Grading Modes (`AUTO` section-level equal distribution vs `MANUAL` per-question marks)
- External Server Sync Readiness (`ExternalSyncConfig` + `SyncOutbox`)
"""
import uuid
from datetime import datetime, timezone
from sqlalchemy import (
    Boolean,
    Column,
    Date,
    DateTime,
    Float,
    ForeignKey,
    Integer,
    Numeric,
    String,
    Text,
    UniqueConstraint,
)
from sqlalchemy.orm import relationship

from app.database import Base


def _uuid() -> str:
    return str(uuid.uuid4())


def _now() -> datetime:
    return datetime.now(timezone.utc)


class Institution(Base):
    __tablename__ = "institutions"

    id = Column(String(36), primary_key=True, default=_uuid)
    institution_username = Column(String(64), unique=True, nullable=False, index=True)
    name = Column(String(200), nullable=False)
    institution_type = Column(String(20), nullable=False, default="SCHOOL")  # SCHOOL | INSTITUTE
    director_name = Column(String(160), nullable=True)
    phone = Column(String(40), nullable=True)
    city = Column(String(100), nullable=True)
    address = Column(String(260), nullable=True)
    academic_year = Column(String(40), nullable=True)
    logo_url = Column(String(500), nullable=True)
    enable_student_portal = Column(Boolean, default=True, nullable=False)
    profile_completed = Column(Boolean, default=False, nullable=False)
    # External sync configuration (provider-agnostic for future remote server)
    external_sync_url = Column(String(400), nullable=True)
    external_sync_api_key = Column(String(200), nullable=True)
    external_sync_enabled = Column(Boolean, default=False, nullable=False)
    last_external_sync_at = Column(DateTime(timezone=True), nullable=True)
    created_at = Column(DateTime(timezone=True), default=_now, nullable=False)

    users = relationship("User", back_populates="institution", cascade="all, delete-orphan")
    academic_units = relationship("AcademicUnit", back_populates="institution", cascade="all, delete-orphan")


class User(Base):
    """
    Institution Users with Dynamic Fine-Grained RBAC:
    Roles: ADMIN | TEACHER | GRADER (المصحح) | STUDENT_PARENT (الطالب/ولي الأمر)
    """
    __tablename__ = "users"

    id = Column(String(36), primary_key=True, default=_uuid)
    institution_id = Column(String(36), ForeignKey("institutions.id", ondelete="CASCADE"), nullable=False)
    full_name = Column(String(160), nullable=False)
    username = Column(String(80), unique=True, nullable=False, index=True)
    password_hash = Column(String(256), nullable=False)
    role = Column(String(24), nullable=False, default="TEACHER")  # ADMIN | TEACHER | GRADER | STUDENT_PARENT
    permissions_json = Column(Text, nullable=False, default="{}")  # Dynamic fine-grained toggles
    linked_student_id = Column(String(36), ForeignKey("students.id", ondelete="SET NULL"), nullable=True)
    is_active = Column(Boolean, default=True, nullable=False)
    created_at = Column(DateTime(timezone=True), default=_now, nullable=False)

    institution = relationship("Institution", back_populates="users")
    questions = relationship("Question", back_populates="creator")
    exams = relationship("Exam", back_populates="teacher")
    teacher_assignments = relationship(
        "TeacherAssignment", back_populates="teacher", cascade="all, delete-orphan"
    )
    linked_student = relationship("Student", foreign_keys=[linked_student_id])


class AcademicUnit(Base):
    """Self-referencing hierarchy supporting Schools (stage->grade->section) and Institutes (program->level->group)."""
    __tablename__ = "academic_units"

    id = Column(String(36), primary_key=True, default=_uuid)
    institution_id = Column(String(36), ForeignKey("institutions.id", ondelete="CASCADE"), nullable=False)
    parent_unit_id = Column(String(36), ForeignKey("academic_units.id", ondelete="CASCADE"), nullable=True)
    name = Column(String(160), nullable=False)
    unit_level = Column(String(30), nullable=False)  # stage | grade | section | program | level | group
    created_at = Column(DateTime(timezone=True), default=_now, nullable=False)

    institution = relationship("Institution", back_populates="academic_units")
    parent = relationship("AcademicUnit", remote_side=[id], backref="children")
    subjects = relationship("Subject", back_populates="academic_unit", cascade="all, delete-orphan")
    students = relationship("Student", back_populates="academic_unit", cascade="all, delete-orphan")
    exams = relationship("Exam", back_populates="academic_unit")
    teacher_assignments = relationship(
        "TeacherAssignment", back_populates="academic_unit", cascade="all, delete-orphan"
    )


class Subject(Base):
    __tablename__ = "subjects"

    id = Column(String(36), primary_key=True, default=_uuid)
    academic_unit_id = Column(String(36), ForeignKey("academic_units.id", ondelete="CASCADE"), nullable=False)
    name = Column(String(160), nullable=False)
    code = Column(String(40), nullable=True)
    created_at = Column(DateTime(timezone=True), default=_now, nullable=False)

    academic_unit = relationship("AcademicUnit", back_populates="subjects")
    questions = relationship("Question", back_populates="subject", cascade="all, delete-orphan")
    exams = relationship("Exam", back_populates="subject")
    teacher_assignments = relationship(
        "TeacherAssignment", back_populates="subject", cascade="all, delete-orphan"
    )


class TeacherAssignment(Base):
    """Relational mapping: Which Teacher teaches which Subject in which Section/Group (Req 2)."""
    __tablename__ = "teacher_assignments"
    __table_args__ = (
        UniqueConstraint("teacher_id", "subject_id", "academic_unit_id", name="uq_teacher_subj_unit"),
    )

    id = Column(String(36), primary_key=True, default=_uuid)
    teacher_id = Column(String(36), ForeignKey("users.id", ondelete="CASCADE"), nullable=False)
    subject_id = Column(String(36), ForeignKey("subjects.id", ondelete="CASCADE"), nullable=False)
    academic_unit_id = Column(String(36), ForeignKey("academic_units.id", ondelete="CASCADE"), nullable=False)
    created_at = Column(DateTime(timezone=True), default=_now, nullable=False)

    teacher = relationship("User", back_populates="teacher_assignments")
    subject = relationship("Subject", back_populates="teacher_assignments")
    academic_unit = relationship("AcademicUnit", back_populates="teacher_assignments")


class Student(Base):
    __tablename__ = "students"

    id = Column(String(36), primary_key=True, default=_uuid)
    academic_unit_id = Column(String(36), ForeignKey("academic_units.id", ondelete="CASCADE"), nullable=False)
    student_code = Column(String(40), unique=True, nullable=False, index=True)
    full_name = Column(String(180), nullable=False)
    guardian_phone = Column(String(40), nullable=True)
    created_at = Column(DateTime(timezone=True), default=_now, nullable=False)

    academic_unit = relationship("AcademicUnit", back_populates="students")
    answer_sheets = relationship("AnswerSheet", back_populates="student", cascade="all, delete-orphan")


class Question(Base):
    """
    Structured Objective Questions (Req 5):
    - TRUE_FALSE: Section 1 (T=صح, F=خطأ)
    - MCQ: Section 2 with numbered choices 1, 2, 3, 4
    """
    __tablename__ = "questions"

    id = Column(String(36), primary_key=True, default=_uuid)
    subject_id = Column(String(36), ForeignKey("subjects.id", ondelete="CASCADE"), nullable=False)
    created_by = Column(String(36), ForeignKey("users.id", ondelete="SET NULL"), nullable=True)
    question_type = Column(String(20), nullable=False)  # TRUE_FALSE | MCQ
    stem_text = Column(Text, nullable=False)
    options_json = Column(Text, nullable=False)  # {"T":"صح","F":"خطأ"} OR {"1":"..","2":"..","3":"..","4":".."}
    correct_key = Column(String(10), nullable=False)  # T, F, 1, 2, 3, 4
    default_weight = Column(Float, default=1.0, nullable=False)
    created_at = Column(DateTime(timezone=True), default=_now, nullable=False)

    subject = relationship("Subject", back_populates="questions")
    creator = relationship("User", back_populates="questions")
    version_links = relationship("VersionQuestion", back_populates="question")


class Exam(Base):
    """
    2-Section Structured Exam (Req 5):
    - Section 1: TRUE_FALSE
    - Section 2: MCQ (1, 2, 3, 4)
    - Grading Mode: AUTO (equal split of section total marks) | MANUAL (custom per-question marks)
    """
    __tablename__ = "exams"

    id = Column(String(36), primary_key=True, default=_uuid)
    subject_id = Column(String(36), ForeignKey("subjects.id", ondelete="CASCADE"), nullable=False)
    academic_unit_id = Column(String(36), ForeignKey("academic_units.id", ondelete="CASCADE"), nullable=False)
    teacher_id = Column(String(36), ForeignKey("users.id", ondelete="SET NULL"), nullable=True)
    title = Column(String(220), nullable=False)
    exam_date = Column(Date, nullable=False)
    grading_mode = Column(String(16), default="AUTO", nullable=False)  # AUTO | MANUAL
    section1_total_marks = Column(Float, default=0.0, nullable=False)
    section2_total_marks = Column(Float, default=0.0, nullable=False)
    total_marks = Column(Float, default=0.0, nullable=False)
    status = Column(String(20), default="PUBLISHED", nullable=False)  # DRAFT | PUBLISHED | GRADED
    shuffle_questions = Column(Boolean, default=True, nullable=False)
    shuffle_options = Column(Boolean, default=True, nullable=False)
    created_at = Column(DateTime(timezone=True), default=_now, nullable=False)

    subject = relationship("Subject", back_populates="exams")
    academic_unit = relationship("AcademicUnit", back_populates="exams")
    teacher = relationship("User", back_populates="exams")
    versions = relationship("ExamVersion", back_populates="exam", cascade="all, delete-orphan")


class ExamVersion(Base):
    __tablename__ = "exam_versions"
    __table_args__ = (UniqueConstraint("exam_id", "version_code", name="uq_exam_version_code"),)

    id = Column(String(36), primary_key=True, default=_uuid)
    exam_id = Column(String(36), ForeignKey("exams.id", ondelete="CASCADE"), nullable=False)
    version_code = Column(String(10), nullable=False)  # A, B, C, D
    answer_key_json = Column(Text, nullable=False)
    created_at = Column(DateTime(timezone=True), default=_now, nullable=False)

    exam = relationship("Exam", back_populates="versions")
    version_questions = relationship(
        "VersionQuestion",
        back_populates="exam_version",
        cascade="all, delete-orphan",
        order_by="VersionQuestion.question_order",
    )
    answer_sheets = relationship("AnswerSheet", back_populates="exam_version", cascade="all, delete-orphan")


class VersionQuestion(Base):
    __tablename__ = "version_questions"

    id = Column(String(36), primary_key=True, default=_uuid)
    exam_version_id = Column(String(36), ForeignKey("exam_versions.id", ondelete="CASCADE"), nullable=False)
    question_id = Column(String(36), ForeignKey("questions.id", ondelete="CASCADE"), nullable=False)
    section_number = Column(Integer, nullable=False, default=2)  # 1 = True/False, 2 = MCQ (1,2,3,4)
    question_order = Column(Integer, nullable=False)
    shuffled_options_map = Column(Text, nullable=False)
    mapped_correct_opt = Column(String(10), nullable=False)
    marks = Column(Float, default=1.0, nullable=False)

    exam_version = relationship("ExamVersion", back_populates="version_questions")
    question = relationship("Question", back_populates="version_links")
    student_answers = relationship("StudentAnswer", back_populates="version_question")


class AnswerSheet(Base):
    __tablename__ = "answer_sheets"

    id = Column(String(36), primary_key=True, default=_uuid)
    exam_version_id = Column(String(36), ForeignKey("exam_versions.id", ondelete="CASCADE"), nullable=False)
    student_id = Column(String(36), ForeignKey("students.id", ondelete="CASCADE"), nullable=False)
    qr_payload = Column(String(128), unique=True, nullable=False, index=True)
    total_score = Column(Numeric(6, 2), default=0, nullable=False)
    correct_cnt = Column(Integer, default=0, nullable=False)
    wrong_cnt = Column(Integer, default=0, nullable=False)
    blank_cnt = Column(Integer, default=0, nullable=False)
    double_mark_cnt = Column(Integer, default=0, nullable=False)
    requires_review = Column(Boolean, default=False, nullable=False)
    sync_status = Column(String(20), default="PENDING", nullable=False)
    device_id = Column(String(100), nullable=True)
    scanned_at = Column(DateTime(timezone=True), nullable=True)
    synced_at = Column(DateTime(timezone=True), nullable=True)
    created_at = Column(DateTime(timezone=True), default=_now, nullable=False)

    exam_version = relationship("ExamVersion", back_populates="answer_sheets")
    student = relationship("Student", back_populates="answer_sheets")
    answers = relationship(
        "StudentAnswer",
        back_populates="answer_sheet",
        cascade="all, delete-orphan",
        order_by="StudentAnswer.question_number",
    )


class StudentAnswer(Base):
    __tablename__ = "student_answers"

    id = Column(String(36), primary_key=True, default=_uuid)
    answer_sheet_id = Column(String(36), ForeignKey("answer_sheets.id", ondelete="CASCADE"), nullable=False)
    version_question_id = Column(String(36), ForeignKey("version_questions.id", ondelete="CASCADE"), nullable=False)
    question_number = Column(Integer, nullable=False)
    detected_option = Column(String(10), nullable=True)  # T, F, 1, 2, 3, 4, BLANK, MULTI
    is_correct = Column(Boolean, default=False, nullable=False)
    flag_status = Column(String(20), default="OK", nullable=False)  # OK | BLANK | DOUBLE_MARK | MANUAL_OVERRIDE
    earned_marks = Column(Float, default=0.0, nullable=False)

    answer_sheet = relationship("AnswerSheet", back_populates="answers")
    version_question = relationship("VersionQuestion", back_populates="student_answers")


class SyncOutbox(Base):
    """Provider-agnostic change log ready to synchronize this tenant's local DB to any future external server (Req 6)."""
    __tablename__ = "sync_outbox"

    id = Column(String(36), primary_key=True, default=_uuid)
    entity_type = Column(String(50), nullable=False)  # exam | answer_sheet | student | institution
    entity_id = Column(String(36), nullable=False)
    action = Column(String(24), nullable=False)  # UPSERT | DELETE
    payload_json = Column(Text, nullable=False)
    status = Column(String(20), default="PENDING", nullable=False)  # PENDING | PUSHED | FAILED
    created_at = Column(DateTime(timezone=True), default=_now, nullable=False)
    pushed_at = Column(DateTime(timezone=True), nullable=True)
