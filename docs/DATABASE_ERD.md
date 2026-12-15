# تصميم قاعدة البيانات وعلاقاتها (Database Design & ERD — Drift + Supabase)

توثق هذه الصفحة مخطط قاعدة البيانات الموحّد الذي يطابق المتطلبات الأساسية (`users`, `exams`, `students`, `submissions`) مع دعم عزل المدارس/المعاهد (`institutions`) وميكانيكية المزامنة بدون تضارب (`UUID + updated_at + sync_status`).

---

## 1. مخطط العلاقات والكيانات (Entity-Relationship Diagram)

```mermaid
erDiagram
    INSTITUTIONS ||--o{ USERS : "تضم"
    INSTITUTIONS ||--o{ ACADEMIC_UNITS : "تهيكل"
    INSTITUTIONS ||--o{ STUDENTS : "تقيّد"
    INSTITUTIONS ||--o{ EXAMS : "تنظم"
    INSTITUTIONS ||--o{ SUBMISSIONS : "تمتلك"

    ACADEMIC_UNITS ||--o{ STUDENTS : "تحتوي"
    ACADEMIC_UNITS ||--o{ EXAMS : "تُستهدف بـ"
    USERS ||--o{ EXAMS : "ينشئ"
    USERS ||--o{ SUBMISSIONS : "يصحح"
    EXAMS ||--o{ SUBMISSIONS : "يُقيّم عبر"
    STUDENTS ||--o{ SUBMISSIONS : "يقدم"

    INSTITUTIONS {
        uuid id PK
        text code UK "معرف المدرسة المختصر"
        text name "اسم المدرسة أو المعهد"
        text institution_type "SCHOOL | INSTITUTE"
        timestamptz updated_at
        text sync_status "محلياً في Drift فقط"
    }

    USERS {
        uuid id PK "مطابق لـ Supabase auth.uid"
        uuid institution_id FK
        text full_name
        text email_or_username
        text role "admin | teacher | grader"
        jsonb permissions
        timestamptz updated_at
        text sync_status "محلياً في Drift فقط"
    }

    STUDENTS {
        uuid id PK
        uuid institution_id FK
        uuid academic_unit_id FK
        text academic_number "الرقم الأكاديمي المظلل أو المرمّز"
        text full_name
        text class_section "الصف / الشعبة"
        timestamptz updated_at
        timestamptz deleted_at
        text sync_status "pending | synced"
    }

    EXAMS {
        uuid id PK
        uuid institution_id FK
        uuid academic_unit_id FK
        uuid created_by FK
        text title "عنوان الاختبار"
        text subject_name "اسم المادة"
        date exam_date
        int question_count
        numeric total_marks
        jsonb answer_key "نموذج الإجابة الصحيح (يدعم A/B/C/D)"
        jsonb sheet_template_spec "إحداثيات الورقة القياسية"
        timestamptz updated_at
        timestamptz deleted_at
        text sync_status "pending | synced"
    }

    SUBMISSIONS {
        uuid id PK
        uuid institution_id FK
        uuid exam_id FK
        uuid student_id FK
        uuid graded_by FK
        text version_code "A | B | C | D"
        jsonb read_answers "إجابات الطالب المقروءة ونسب التظليل"
        numeric final_score "الدرجة النهائية"
        int correct_count
        int wrong_count
        int blank_count
        int double_mark_count
        boolean requires_review
        text sheet_image_path "مسار صورة الورقة المصححة"
        timestamptz scanned_at
        timestamptz updated_at
        timestamptz deleted_at
        text sync_status "pending | synced"
    }
```

---

## 2. الجداول التشغيلية المحلية فقط في `Drift` (Local-Only Sync Tables)

بالإضافة إلى جداول الأعمال أعلاه، تحتوي قاعدة البيانات المحلية `Drift (SQLite)` على ثلاثة جداول تشغيلية خفيفة لا تُرسل كجداول للسحابة بل تدير المزامنة بكفاءة:

| اسم الجدول المحلي | الوظيفة الهندسية | أهم الحقول |
| :--- | :--- | :--- |
| **`sync_outbox`** | طابور التغييرات المحلية المنتظرة للرفع إلى Supabase بالترتيب الزمني (`FIFO`). | `id`, `entity_type`, `entity_id (UUID)`, `operation (UPSERT/DELETE)`, `payload_json`, `retry_count`, `last_error`, `created_at` |
| **`media_upload_queue`** | طابور مستقل لرفع صور الأوراق المصححة إلى `Supabase Storage` دون تأخير مزامنة الدرجات الرقمية. | `submission_id (PK)`, `local_file_path`, `remote_storage_path`, `upload_status`, `retry_count` |
| **`sync_cursors`** | يحفظ آخر طابع زمني (`last_pulled_at`) تم سحبه بنجاح لكل جدول لضمان سحب التحديثات الجديدة فقط (`Delta Pull`). | `table_name (PK)`, `last_pulled_at (UTC ISO-8601)` |

---

## 3. مواصفة حقول الـ JSON المهيكلة (JSON Contracts)

### أ. هيكل `exams.answer_key` (مرن لدعم نموذج واحد أو عدة نماذج `A, B, C, D`)
```json
{
  "schema_version": 1,
  "grading_mode": "AUTO",
  "versions": {
    "A": [
      { "q": 1, "type": "TRUE_FALSE", "correct": "T", "marks": 1.0 },
      { "q": 2, "type": "MCQ", "correct": "3", "marks": 2.0 }
    ]
  }
}
```
> [!TIP]
> هذا الهيكل البسيط يحقق التوازن المثالي: إذا أراد المدرس نموذجاً واحداً فقط يُخزّن تحت المفتاح `"A"`، وإذا أراد خلط الأسئلة في 4 نماذج (`A, B, C, D`) لمنع الغش (كما في النسخة السابقة من المشروع) يدعمه نفس العمود مباشرة دون تعقيد المزامنة بجداول فرعية كثيرة!

### ب. هيكل `submissions.read_answers` (توثيق كامل لكل سؤال مقروء بصرياً)
```json
[
  {
    "q": 1,
    "detected": "T",
    "correct": "T",
    "is_correct": true,
    "earned_marks": 1.0,
    "flag": "OK",
    "fill_ratios": { "T": 0.78, "F": 0.04 }
  },
  {
    "q": 2,
    "detected": "MULTI",
    "correct": "3",
    "is_correct": false,
    "earned_marks": 0.0,
    "flag": "DOUBLE_MARK",
    "fill_ratios": { "1": 0.62, "2": 0.03, "3": 0.71, "4": 0.02 }
  }
]
```

---

## 4. سكربت إنشاء الجداول السحابية الجاهز للتنفيذ
السكربت الكامل لإنشاء الجداول والفهارس وسياسات الأمان `RLS` في لوحة تحكم **Supabase SQL Editor** متوفر وجاهز للتشغيل المباشر في:
[supabase_schema_rls.sql](file:///c:/Users/alady/OneDrive/Desktop/my%20prog/.agents/skills/offline-first-drift-sync/references/supabase_schema_rls.sql).
