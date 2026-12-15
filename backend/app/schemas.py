"""Pydantic v2 request and response schemas for Multi-Tenant SEAS v2.0."""
from datetime import date, datetime
from typing import Any, Dict, List, Literal, Optional
from pydantic import BaseModel, Field, field_validator


# --- Multi-Tenant Registry & Auth (Username-Only, No Email) ---
class TenantPublicInfo(BaseModel):
    institution_username: str
    display_name: str
    institution_type: str


class TenantRegisterRequest(BaseModel):
    institution_username: str = Field(..., min_length=3, max_length=48)
    display_name: str = Field(..., min_length=2, max_length=200)
    institution_type: Literal["SCHOOL", "INSTITUTE"] = "SCHOOL"
    admin_full_name: str = Field(..., min_length=2, max_length=160)
    admin_password: str = Field(..., min_length=4, max_length=128)


class LoginRequest(BaseModel):
    institution_username: str = Field(..., min_length=2, max_length=64)
    username: Optional[str] = Field(None, max_length=80)  # Defaults to institution_username (admin) if omitted
    password: str = Field(..., min_length=3, max_length=128)


class InstitutionOut(BaseModel):
    id: str
    institution_username: str
    name: str
    institution_type: Literal["SCHOOL", "INSTITUTE"]
    director_name: Optional[str] = None
    phone: Optional[str] = None
    city: Optional[str] = None
    address: Optional[str] = None
    academic_year: Optional[str] = None
    logo_url: Optional[str] = None
    enable_student_portal: bool = True
    profile_completed: bool = False
    external_sync_url: Optional[str] = None
    external_sync_enabled: bool = False
    last_external_sync_at: Optional[datetime] = None
    created_at: datetime

    model_config = {"from_attributes": True}


class InstitutionProfileUpdate(BaseModel):
    name: str = Field(..., min_length=2, max_length=200)
    institution_type: Literal["SCHOOL", "INSTITUTE"]
    director_name: str = Field(..., min_length=2, max_length=160)
    phone: str = Field(..., min_length=5, max_length=40)
    city: str = Field(..., min_length=2, max_length=100)
    address: str = Field(..., min_length=2, max_length=260)
    academic_year: str = Field(..., min_length=4, max_length=40)
    enable_student_portal: bool = True
    logo_url: Optional[str] = None


class UserOut(BaseModel):
    id: str
    institution_id: str
    full_name: str
    username: str
    role: Literal["ADMIN", "TEACHER", "GRADER", "STUDENT_PARENT"]
    permissions: Dict[str, bool] = {}
    linked_student_id: Optional[str] = None
    linked_student_name: Optional[str] = None
    is_active: bool
    created_at: datetime


class TokenResponse(BaseModel):
    access_token: str
    token_type: str = "bearer"
    tenant_username: str
    profile_completed: bool
    institution: InstitutionOut
    user: UserOut


class UserCreate(BaseModel):
    full_name: str = Field(..., min_length=2, max_length=160)
    username: str = Field(..., min_length=2, max_length=80)
    password: str = Field(..., min_length=4, max_length=128)
    role: Literal["ADMIN", "TEACHER", "GRADER", "STUDENT_PARENT"] = "TEACHER"
    permissions: Optional[Dict[str, bool]] = None
    linked_student_id: Optional[str] = None


class UserUpdate(BaseModel):
    full_name: Optional[str] = Field(None, min_length=2, max_length=160)
    password: Optional[str] = Field(None, min_length=4, max_length=128)
    role: Optional[Literal["ADMIN", "TEACHER", "GRADER", "STUDENT_PARENT"]] = None
    permissions: Optional[Dict[str, bool]] = None
    linked_student_id: Optional[str] = None
    is_active: Optional[bool] = None


# --- Academic Hierarchy & Subjects ---
class AcademicUnitCreate(BaseModel):
    name: str = Field(..., min_length=1, max_length=160)
    unit_level: Literal["stage", "grade", "section", "program", "level", "group"]
    parent_unit_id: Optional[str] = None


class AcademicUnitUpdate(BaseModel):
    name: str = Field(..., min_length=1, max_length=160)


class AcademicUnitOut(BaseModel):
    id: str
    institution_id: str
    parent_unit_id: Optional[str] = None
    name: str
    unit_level: str
    student_count: int = 0
    subject_count: int = 0


class SubjectCreate(BaseModel):
    academic_unit_id: str
    name: str = Field(..., min_length=1, max_length=160)
    code: Optional[str] = Field(None, max_length=40)


class SubjectOut(BaseModel):
    id: str
    academic_unit_id: str
    academic_unit_name: Optional[str] = None
    name: str
    code: Optional[str] = None
    question_count: int = 0


# --- Teachers & Relational Assignments (Req 2) ---
class AssignmentItem(BaseModel):
    subject_id: str
    academic_unit_id: str


class TeacherAssignmentOut(BaseModel):
    id: str
    subject_id: str
    subject_name: str
    academic_unit_id: str
    academic_unit_name: str


class TeacherCreateRequest(BaseModel):
    full_name: str = Field(..., min_length=2, max_length=160)
    username: str = Field(..., min_length=2, max_length=80)
    password: str = Field(..., min_length=4, max_length=128)
    permissions: Optional[Dict[str, bool]] = None
    assignments: List[AssignmentItem] = []


class TeacherOut(BaseModel):
    id: str
    full_name: str
    username: str
    is_active: bool
    permissions: Dict[str, bool]
    assignments: List[TeacherAssignmentOut] = []


# --- Students ---
class StudentCreate(BaseModel):
    academic_unit_id: str
    student_code: str = Field(..., min_length=1, max_length=40)
    full_name: str = Field(..., min_length=2, max_length=180)
    guardian_phone: Optional[str] = Field(None, max_length=40)
    create_portal_account: bool = False
    portal_password: Optional[str] = None


class StudentUpdate(BaseModel):
    academic_unit_id: Optional[str] = None
    student_code: Optional[str] = Field(None, min_length=1, max_length=40)
    full_name: Optional[str] = Field(None, min_length=2, max_length=180)
    guardian_phone: Optional[str] = Field(None, max_length=40)


class StudentOut(BaseModel):
    id: str
    academic_unit_id: str
    academic_unit_name: Optional[str] = None
    student_code: str
    full_name: str
    guardian_phone: Optional[str] = None
    has_portal_account: bool = False
    portal_username: Optional[str] = None
    created_at: datetime


class ImportResult(BaseModel):
    imported_count: int
    skipped_count: int
    errors: List[str] = []


# --- Questions (Req 5: Section 1 TRUE_FALSE | Section 2 MCQ with choices 1, 2, 3, 4) ---
class QuestionCreate(BaseModel):
    subject_id: str
    question_type: Literal["TRUE_FALSE", "MCQ"]
    stem_text: str = Field(..., min_length=2)
    options: Dict[str, str]
    correct_key: str
    default_weight: float = Field(1.0, gt=0, le=100)

    @field_validator("correct_key")
    @classmethod
    def normalize_correct_key(cls, v: str) -> str:
        return v.strip().upper()


class QuestionUpdate(BaseModel):
    question_type: Optional[Literal["TRUE_FALSE", "MCQ"]] = None
    stem_text: Optional[str] = Field(None, min_length=2)
    options: Optional[Dict[str, str]] = None
    correct_key: Optional[str] = None
    default_weight: Optional[float] = Field(None, gt=0, le=100)


class QuestionOut(BaseModel):
    id: str
    subject_id: str
    subject_name: Optional[str] = None
    question_type: str
    stem_text: str
    options: Dict[str, str]
    correct_key: str
    default_weight: float
    created_at: datetime


# --- 2-Section Exams with AUTO / MANUAL Grading Distribution (Req 5) ---
class ExamQuestionSelection(BaseModel):
    question_id: str
    marks: Optional[float] = Field(None, gt=0, le=100)


class ExamCreate(BaseModel):
    title: str = Field(..., min_length=2, max_length=220)
    subject_id: str
    academic_unit_id: str
    exam_date: date
    version_count: int = Field(3, ge=1, le=4)
    shuffle_questions: bool = True
    shuffle_options: bool = True
    grading_mode: Literal["AUTO", "MANUAL"] = "AUTO"
    section1_total_marks: float = Field(0.0, ge=0, le=500)  # Total marks for Section 1 (True/False) in AUTO mode
    section2_total_marks: float = Field(0.0, ge=0, le=500)  # Total marks for Section 2 (MCQ 1-4) in AUTO mode
    selection_mode: Literal["MANUAL", "RANDOM"] = "MANUAL"
    selected_questions: List[ExamQuestionSelection] = []
    random_tf_count: int = Field(0, ge=0, le=25)
    random_mcq_count: int = Field(0, ge=0, le=40)


class ExamVersionSummary(BaseModel):
    id: str
    version_code: str
    version_label_ar: str
    question_count: int
    section1_count: int
    section2_count: int
    sheet_count: int
    answer_key: Dict[str, Any]


class ExamOut(BaseModel):
    id: str
    title: str
    subject_id: str
    subject_name: Optional[str] = None
    academic_unit_id: str
    academic_unit_name: Optional[str] = None
    teacher_name: Optional[str] = None
    exam_date: date
    grading_mode: str
    section1_total_marks: float
    section2_total_marks: float
    total_marks: float
    status: str
    shuffle_questions: bool
    shuffle_options: bool
    question_count: int = 0
    student_count: int = 0
    graded_count: int = 0
    versions: List[ExamVersionSummary] = []
    created_at: datetime


# --- Sync & External Server Readiness (Req 6) ---
class ManualAnswerInput(BaseModel):
    question_number: int = Field(..., ge=1)
    detected_option: Optional[str] = None  # T, F, 1, 2, 3, 4, BLANK, MULTI
    flag_status: Literal["OK", "BLANK", "DOUBLE_MARK", "MANUAL_OVERRIDE"] = "OK"


class SheetSyncPayload(BaseModel):
    qr_payload: str
    device_id: str = "web-manual"
    answers: List[ManualAnswerInput]


class BatchSyncRequest(BaseModel):
    sheets: List[SheetSyncPayload]


class ExternalSyncConfigUpdate(BaseModel):
    external_sync_url: Optional[str] = None
    external_sync_api_key: Optional[str] = None
    external_sync_enabled: bool = False


class DashboardStats(BaseModel):
    institution_username: str
    institution_name: str
    institution_type: str
    profile_completed: bool
    academic_units_count: int
    subjects_count: int
    teachers_count: int
    students_count: int
    questions_count: int
    exams_count: int
    answer_sheets_count: int
    graded_sheets_count: int
    pending_external_sync: int
    db_file: str
    lan_status: str
