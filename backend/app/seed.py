"""
Multi-Tenant Seeder creating two isolated local-DB institutions:
1. `alamal` (مدرسة الأمل النموذجية) — Profile completed + full demo data (Admin, Teacher with assignments,
   Grader, Student/Parent portal user, 12 students, 15 2-section questions [TRUE_FALSE + MCQ 1..4]).
2. `noor_inst` (معهد النور للتدريب) — Fresh isolated local DB with `profile_completed = False`
   to demonstrate Multi-Tenancy + Mandatory Institution Profile Onboarding right upon login!
"""
import json
from sqlalchemy.orm import Session

from app.auth import default_permissions_for_role, hash_password
from app.database import (
    TenantRegistry,
    get_registry_session,
    open_tenant_session,
    sanitize_tenant_username,
)
from app.models import (
    AcademicUnit,
    Institution,
    Question,
    Student,
    Subject,
    TeacherAssignment,
    User,
)


def provision_tenant(
    institution_username: str,
    display_name: str,
    institution_type: str,
    admin_full_name: str,
    admin_password: str,
    profile_completed: bool = False,
) -> str:
    """Register a brand-new institution in registry.db and create its isolated local SQLite DB."""
    uname = sanitize_tenant_username(institution_username)
    db_filename = f"tenant_{uname}.db"

    reg = get_registry_session()
    try:
        if reg.query(TenantRegistry).filter(TenantRegistry.institution_username == uname).first():
            raise ValueError(f"اسم مستخدم المؤسسة ({uname}) مسجّل مسبقاً")
        reg.add(
            TenantRegistry(
                institution_username=uname,
                display_name=display_name.strip(),
                institution_type=institution_type,
                db_filename=db_filename,
                is_active=True,
            )
        )
        reg.commit()
    finally:
        reg.close()

    tdb = open_tenant_session(uname)
    try:
        inst = Institution(
            institution_username=uname,
            name=display_name.strip(),
            institution_type=institution_type,
            profile_completed=profile_completed,
            enable_student_portal=True,
        )
        tdb.add(inst)
        tdb.flush()

        # Primary institution admin uses the institution username (and can also log in with it directly)
        admin_user = User(
            institution_id=inst.id,
            full_name=admin_full_name.strip(),
            username=uname,
            password_hash=hash_password(admin_password),
            role="ADMIN",
            permissions_json=json.dumps(default_permissions_for_role("ADMIN")),
            is_active=True,
        )
        tdb.add(admin_user)
        tdb.commit()
    finally:
        tdb.close()

    return uname


def _seed_alamal_demo(db: Session) -> None:
    inst = db.query(Institution).first()
    if not inst or db.query(AcademicUnit).first():
        return

    inst.director_name = "أ. عبد الله بن سعيد المدير"
    inst.phone = "0501234567"
    inst.city = "الرياض"
    inst.address = "حي الياسمين — شارع التعليم العام"
    inst.academic_year = "1447-1448هـ / 2026م"
    inst.profile_completed = True
    inst.enable_student_portal = True

    # Additional admin alias `admin` for convenience alongside `alamal`
    if not db.query(User).filter(User.username == "admin").first():
        db.add(
            User(
                institution_id=inst.id,
                full_name="أ. عبد الله المدير",
                username="admin",
                password_hash=hash_password("admin123"),
                role="ADMIN",
                permissions_json=json.dumps(default_permissions_for_role("ADMIN")),
                is_active=True,
            )
        )

    teacher = User(
        institution_id=inst.id,
        full_name="أ. خالد المنصور",
        username="teacher",
        password_hash=hash_password("teacher123"),
        role="TEACHER",
        permissions_json=json.dumps(default_permissions_for_role("TEACHER")),
        is_active=True,
    )
    grader = User(
        institution_id=inst.id,
        full_name="أ. سارة المصححة",
        username="grader",
        password_hash=hash_password("grader123"),
        role="GRADER",
        permissions_json=json.dumps(default_permissions_for_role("GRADER")),
        is_active=True,
    )
    db.add_all([teacher, grader])
    db.flush()

    # Academic Hierarchy
    stage = AcademicUnit(institution_id=inst.id, name="المرحلة الإعدادية", unit_level="stage")
    db.add(stage)
    db.flush()

    grade = AcademicUnit(institution_id=inst.id, parent_unit_id=stage.id, name="الصف الثامن", unit_level="grade")
    db.add(grade)
    db.flush()

    section_a = AcademicUnit(institution_id=inst.id, parent_unit_id=grade.id, name="شعبة (أ)", unit_level="section")
    section_b = AcademicUnit(institution_id=inst.id, parent_unit_id=grade.id, name="شعبة (ب)", unit_level="section")
    db.add_all([section_a, section_b])
    db.flush()

    subj_science = Subject(academic_unit_id=grade.id, name="العلوم العامة", code="SCI-801")
    subj_english = Subject(academic_unit_id=grade.id, name="اللغة الإنجليزية", code="ENG-802")
    subj_math = Subject(academic_unit_id=grade.id, name="الرياضيات", code="MATH-803")
    db.add_all([subj_science, subj_english, subj_math])
    db.flush()

    # Relational Teacher Assignments (Req 2)
    db.add_all(
        [
            TeacherAssignment(teacher_id=teacher.id, subject_id=subj_science.id, academic_unit_id=section_a.id),
            TeacherAssignment(teacher_id=teacher.id, subject_id=subj_science.id, academic_unit_id=section_b.id),
            TeacherAssignment(teacher_id=teacher.id, subject_id=subj_english.id, academic_unit_id=section_a.id),
        ]
    )

    # Students
    sample_students = [
        ("2026001", "أحمد محمد صالح العلي", "0551110001"),
        ("2026002", "فاطمة عبد الله الحسن", "0551110002"),
        ("2026003", "عمر خالد إبراهيم السالم", "0551110003"),
        ("2026004", "نورة سعد المنصور", "0551110004"),
        ("2026005", "يوسف طارق العمري", "0551110005"),
        ("2026006", "مريم فيصل الزهراني", "0551110006"),
        ("2026007", "عبد الرحمن ناصر القحطاني", "0551110007"),
        ("2026008", "سلمى علي الدوسري", "0551110008"),
        ("2026009", "حمزة وليد الشريف", "0551110009"),
        ("2026010", "لينا ماجد الحربي", "0551110010"),
    ]
    created_students = []
    for code, name, phone in sample_students:
        st = Student(academic_unit_id=section_a.id, student_code=code, full_name=name, guardian_phone=phone)
        db.add(st)
        created_students.append(st)

    for code, name, phone in [
        ("2026011", "زياد فهد الشمري", "0551110011"),
        ("2026012", "رغد سامي العنزي", "0551110012"),
    ]:
        db.add(Student(academic_unit_id=section_b.id, student_code=code, full_name=name, guardian_phone=phone))
    db.flush()

    # Optional Student/Parent Read-Only Portal User linked to first student (Req 4)
    student_portal_user = User(
        institution_id=inst.id,
        full_name="ولي أمر / الطالب: أحمد محمد صالح العلي",
        username="2026001",
        password_hash=hash_password("1234"),
        role="STUDENT_PARENT",
        permissions_json=json.dumps(default_permissions_for_role("STUDENT_PARENT")),
        linked_student_id=created_students[0].id,
        is_active=True,
    )
    db.add(student_portal_user)

    # Structured 2-Section Question Bank (Section 1: TRUE_FALSE | Section 2: MCQ with choices 1, 2, 3, 4)
    science_tf = [
        ("ينتقل الصوت في الفراغ أسرع من انتقاله في المواد الصلبة.", "F", 1.0),
        ("تُعد الشمس المصدر الرئيسي للطاقة على سطح كوكب الأرض.", "T", 1.0),
        ("درجة غليان الماء النقي عند مستوى سطح البحر هي 100 درجة مئوية.", "T", 1.0),
        ("تحتوي الخلية النباتية على جدار خلوي لا يوجد في الخلية الحيوانية.", "T", 1.0),
        ("يتكون جزيء الماء من ذرتي أكسجين وذرة هيدروجين واحدة.", "F", 1.0),
    ]
    for stem, key, w in science_tf:
        db.add(
            Question(
                subject_id=subj_science.id,
                created_by=teacher.id,
                question_type="TRUE_FALSE",
                stem_text=stem,
                options_json=json.dumps({"T": "صح", "F": "خطأ"}, ensure_ascii=False),
                correct_key=key,
                default_weight=w,
            )
        )

    science_mcq = [
        (
            "ما هو العضو المسؤول عن ضخ الدم إلى جميع أجزاء جسم الإنسان؟",
            {"1": "القلب", "2": "الرئتان", "3": "الكبد", "4": "المعدة"},
            "1",
            2.0,
        ),
        (
            "أي من الغازات التالية يمثل النسبة الأكبر في الغلاف الجوي للأرض؟",
            {"1": "الأكسجين", "2": "النيتروجين", "3": "ثاني أكسيد الكربون", "4": "الهيدروجين"},
            "2",
            2.0,
        ),
        (
            "ما وحدة قياس القوة في النظام الدولي للوحدات (SI)؟",
            {"1": "الجول", "2": "الواط", "3": "النيوتن", "4": "الباسكال"},
            "3",
            2.0,
        ),
        (
            "أي كوكب يُعرف بالكوكب الأحمر في المجموعة الشمسية؟",
            {"1": "الزهرة", "2": "المشتري", "3": "عطارد", "4": "المريخ"},
            "4",
            2.0,
        ),
        (
            "تحدث عملية البناء الضوئي في النباتات داخل:",
            {"1": "البلاستيدات الخضراء", "2": "الميتوكندريا", "3": "النواة", "4": "الغشاء البلازمي"},
            "1",
            2.0,
        ),
        (
            "ما الرمز الكيميائي لعنصر الصوديوم؟",
            {"1": "So", "2": "Na", "3": "S", "4": "K"},
            "2",
            2.0,
        ),
        (
            "أي من الفيتامينات التالية يُنتجه الجلد عند التعرض لأشعة الشمس؟",
            {"1": "فيتامين A", "2": "فيتامين C", "3": "فيتامين D", "4": "فيتامين K"},
            "3",
            2.0,
        ),
        (
            "عدد الكروموسومات في الخلية الجسدية الطبيعية للإنسان هو:",
            {"1": "23", "2": "46", "3": "44", "4": "48"},
            "2",
            2.0,
        ),
    ]
    for stem, opts, key, w in science_mcq:
        db.add(
            Question(
                subject_id=subj_science.id,
                created_by=teacher.id,
                question_type="MCQ",
                stem_text=stem,
                options_json=json.dumps(opts, ensure_ascii=False),
                correct_key=key,
                default_weight=w,
            )
        )

    db.commit()


def seed_default_tenants() -> None:
    """Ensure default multi-tenant demo institutions exist in registry.db."""
    reg = get_registry_session()
    try:
        has_any = reg.query(TenantRegistry).first() is not None
    finally:
        reg.close()

    if has_any:
        return

    # Institution 1: Complete ready-to-explore school
    provision_tenant(
        institution_username="alamal",
        display_name="مدرسة الأمل النموذجية",
        institution_type="SCHOOL",
        admin_full_name="أ. عبد الله المدير",
        admin_password="admin123",
        profile_completed=True,
    )
    tdb = open_tenant_session("alamal")
    try:
        _seed_alamal_demo(tdb)
    finally:
        tdb.close()

    # Institution 2: Brand-new institute requiring Mandatory Profile Onboarding on first login!
    provision_tenant(
        institution_username="noor_inst",
        display_name="معهد النور للتدريب",
        institution_type="INSTITUTE",
        admin_full_name="مدير معهد النور",
        admin_password="admin123",
        profile_completed=False,
    )
