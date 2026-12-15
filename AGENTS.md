---
description: >-
  القواعد المعمارية والمعايير الهندسية لنظام أتمتة وتصحيح الاختبارات الورقية (SEAS OMR)
  أثناء التحول من تطبيق ويب محلي إلى تطبيق متعدد المنصات Offline-First باستخدام Flutter و Drift و Supabase.
---

# AGENTS.md — دليل الوكيل والمعايير الهندسية لمشروع SEAS OMR

## 1. هوية المشروع والهدف الاستراتيجي
**SEAS (Smart Exam Automation System)** هو نظام متعدد المنصات (**Cross-Platform Offline-First OMR**) لأتمتة إعداد وطباعة وتصحيح أوراق الاختبارات الموضوعية (`MCQ` و `True/False`) وتحليل نتائجها للمدارس والمعاهد بأقل تكلفة تشغيلية.

* **الحالة الانتقالية للمستودع (Web-to-App Migration):**
  * `backend/` (FastAPI + OpenCV + ReportLab) و `frontend/` (React + Vite): يمثلان **الإصدار السابق v2.0 (Web/LAN)**، ويُحتفظ بهما كمرجع خوارزمي واختباري (خصوصاً هندسة الورقة `pdf_service.py` وخوارزمية `omr_service.py`) إلى حين اكتمال نقل كافة الميزات.
  * `mobile/` (المرشح للترقية والتوسيع إلى `app/` أو توحيد المنصات داخله): نواة تطبيق **Flutter** الموحد المستهدف للعمل على **Android / iOS / Windows / Linux** من كود برمجي واحد.
  * **القاعدة الذهبية:** أي ميزة جديدة تُبنى وفق معمارية **التطبيق الموحد (Flutter + Drift + Supabase)** وليس بإضافة شاشات React جديدة أو الاعتماد الإلزامي على خادم FastAPI محلي.

---

## 2. المكدس التقني المعتمد (Target Tech Stack)

| الطبقة | التقنية المعتمدة | القيد الهندسي |
| :--- | :--- | :--- |
| **التطبيق والواجهات** | **Flutter (Dart 3.4+)** | كود موحد يستهدف `Android`, `iOS`, `Windows`, `Linux` بتصميم متجاوب (`Adaptive RTL UI`). |
| **إدارة الحالة وحقن الاعتماديات** | **Riverpod (`flutter_riverpod`)** | يُمنع استدعاء قواعد البيانات أو HTTP مباشرة من داخل Widgets (`StatefulWidget`). |
| **التوجيه (Routing)** | **GoRouter (`go_router`)** | مسارات مهيكلة مع حراس صلاحيات (`Auth & Role Guards`). |
| **قاعدة البيانات المحلية (SSOT)** | **Drift (SQLite)** | المصدر الوحيد للحقيقة (`Single Source of Truth`) لجميع القراءات والكتابات في الواجهة. يُمنع استخدام `sqflite` المباشر في الميزات الجديدة لعدم توافقه الموحد مع سطح المكتب. |
| **السحابة والمصادقة والتخزين** | **Supabase** | `PostgreSQL` مع سياسات عزل المؤسسات (`RLS`) + `Supabase Auth` + `Supabase Storage` لصور الأوراق المصححة. |
| **محرك الرؤية الحاسوبية (OMR)** | **`opencv_dart` + Isolate** | يعمل 100% أوفلاين داخل `Isolate` مستقل لمنع تجميد الواجهة (`UI Jank`)، مع الإبقاء على محرك `Pure Dart Integral-Image` كبديل احتياطي خفيف. |
| **توليد الأوراق والتقارير** | **`pdf` + `printing` + `excel` + `pdfrx`** | توليد أوراق الإجابة A4 وتصدير التقارير وقراءة ملفات PDF الممسوحة ضوئياً أوفلاين بالكامل. |

---

## 3. المبادئ المعمارية الصارمة (Architectural Invariants)

### 3.1 معمارية Clean Architecture مقسمة بالميزات (Feature-First)
يُنظم كود تطبيق Flutter تحت `lib/src/` وفق الهيكل التالي:
```text
lib/src/
├── core/                  # الثوابت، الثيم العربي RTL، الأخطاء، المساعدات، إعدادات البيئة
├── database/              # تعريف جداول Drift، الترحيلات (Migrations)، و DAOs المشتركة
├── sync/                  # محرك المزامنة (Outbox Push + Incremental Watermark Pull)
└── features/
    ├── auth/              # تسجيل الدخول، الجلسة أوفلاين، الصلاحيات (admin, teacher, grader)
    ├── academic/          # بيانات المؤسسة، الصفوف/الشعب، الطلاب، استيراد Excel/CSV
    ├── exams/             # إنشاء الاختبارات، نماذج الإجابة (A/B/C/D)، بنك الأسئلة
    ├── sheet_generator/   # توليد ورقة الإجابة القياسية A4 PDF بعلامات الزوايا الأربع و QR/ID
    ├── omr_Grading/       # مسح الكاميرا الحي (جوال) + التصحيح الدفعي لملفات PDF/صور (كمبيوتر)
    └── reports/           # تحليل الأسئلة، إحصائيات النجاح، وتصدير كشوف الدرجات (Excel/PDF)
```
كل ميزة (`feature`) تُفصل داخلياً إلى ثلاث طبقات لا يجوز كسر اتجاه اعتماديتها (`presentation -> domain <- data`):
1. **`domain/`**: الكيانات النقية (`Entities`)، واجهات المستودعات (`Repository Interfaces`)، وحالات الاستخدام (`UseCases`). لا تستورد `drift` أو `supabase_flutter` أو `flutter/material.dart`.
2. **`data/`**: تنفيذ المستودعات (`Repositories`)، مصادر البيانات المحلية (`Drift DataSource`) والسحابية (`Supabase DataSource`)، ونماذج التحويل (`DTOs / Mappers`).
3. **`presentation/`**: مزودات الحالة (`Riverpod Controllers/Notifiers`)، الشاشات المتجاوبة (`Mobile View` / `Desktop Split-View`)، والمكونات البصرية.

### 3.2 قاعدة Offline-First والمصدر الوحيد للحقيقة (SSOT)
1. **القراءة (`Read`):** الواجهات تراقب حصراً تدفقات البيانات المحلية (`Stream<List<T>>` من `Drift`).
2. **الكتابة (`Write`):** أي إضافة أو تعديل أو تصحيح ورقة يُحفظ أولاً داخل معاملة ذرية (`Database Transaction`) في `Drift` مع إدراج سجل في جدول طابور المزامنة `sync_outbox` وتعيين:
   * `id`: معرّف فريد من نوع **UUID v4** يُولّد محلياً على الجهاز (يُمنع استخدام `AUTOINCREMENT INTEGER` كمعرّف أساسي).
   * `updated_at`: طابع زمني بصيغة **UTC ISO-8601**.
   * `sync_status`: يبدأ بـ `'pending'` ثم يتحول إلى `'synced'` فقط بعد تأكيد Supabase، أو `'failed'` مع سبب الخطأ لإعادة المحاولة.
   * `deleted_at`: للحذف المنطقي (`Soft Delete / Tombstone`) حتى ينتقل الحذف إلى السحابة وبقية الأجهزة بأمان.
3. **عدم حجب المستخدم:** فشل الشبكة لا يُظهر أبداً رسالة خطأ تمنع المدرس من التصحيح أو إنشاء اختبار؛ بل يستمر العمل محلياً وتظهر شارة عدد العناصر المعلقة للمزامنة (`Pending Sync Badge`).

### 3.3 عقد الهندسة البصرية لورقة الإجابة (OMR Geometry Contract)
* مواصفة الورقة القياسية **`SEAS_A4_OMR_V2.0`** (`210mm × 297mm`) هي عقد مشترك ومقدس بين مولّد PDF ومحرك التصحيح `OMR`:
  * **علامات الزوايا الأربع (`4 Corner Anchor Markers`):** مربعات سوداء مصمتة بحجم `8mm × 8mm` على هامش `12mm` من حواف الورقة (مراكزها بالمليمتر: `[16, 16]`, `[194, 16]`, `[16, 281]`, `[194, 281]`).
  * **التعرّف على الطالب والنموذج:** يدعم النظام الوضع الهجين:
    1. رمز `QR` موقّع (`Reed-Solomon Error Correction Level H`) للأوراق المطبوعة مسبقاً بأسماء الطلاب.
    2. شبكة تظليل الرقم الأكاديمي (`Student ID Bubble Grid`) للأوراق العامة غير المخصصة مسبقاً.
  * **معايير القراءة البصرية:** تصحيح الميلان رباعي النقاط (`4-Point Perspective Homography`) ← العتبة التكيفية (`Adaptive Thresholding`) لمقاومة ظلال اليد ← نسبة امتلاء الدائرة (`Fill Ratio >= 0.45`) ← تمييز الحالات الشاذة (`BLANK` عند عدم تظليل أي خيار، و `DOUBLE_MARK` عند تظليل خيارين فأكثر) وتفعيل علم `requires_review = true` للمراجعة البصرية السريعة.
  * **الأداء:** زمن تصحيح الورقة الواحدة على الهاتف يجب أن يبقى **أقل من 500 مللي ثانية** داخل `Isolate` خلفي.

---

## 4. معايير الكود والأمان وجودة التسليم
* **اللغة والاتجاه:** جميع واجهات المستخدم، رسائل التنبيه، وملفات PDF المصدرة يجب أن تدعم **العربية واتجاه RTL أصلياً** بخطوط مدمجة داخل حزمة التطبيق (`assets/fonts/`) لضمان عملها أوفلاين على Windows و Linux و Android و iOS بدون الاعتماد على خطوط النظام (`C:/Windows/Fonts`).
* **الأمان وعزل البيانات:**
  * يُمنع تخزين أي مفاتيح سرية (`Service Role Keys` أو كلمات مرور) داخل الكود المصدري. يُستخدم فقط `SUPABASE_URL` و `SUPABASE_ANON_KEY` عبر `--dart-define-from-file` مع تفعيل **Row-Level Security (RLS)** على جميع جداول Supabase.
  * تُخزن رموز الجلسة محلياً باستخدام تخزين آمن (`flutter_secure_storage`).
* **الاختبارات الإلزامية قبل اعتماد أي ميزة:**
  1. اختبار وحدة (`Unit Test`) لمنطق التصحيح وحساب الدرجات وحل تعارضات المزامنة.
  2. اختبار قاعدة بيانات (`Drift In-Memory DB Test`) للتحقق من الاستعلامات وطابور `sync_outbox`.
  3. التحقق من خلو الكود من التحذيرات عبر `flutter analyze`.

---

## 5. المهارات المتخصصة في المستودع (Project Skills)
قبل العمل على أي من المجالات التالية، اقرأ ملف المهارة المخصص في `.agents/skills/`:
1. **هندسة الورقة ومحرك التصحيح البصري:** [omr-sheet-and-engine](.agents/skills/omr-sheet-and-engine/SKILL.md)
2. **قاعدة البيانات المحلية Drift ومحرك مزامنة Supabase:** [offline-first-drift-sync](.agents/skills/offline-first-drift-sync/SKILL.md)
3. **بناء وترحيل الميزات بمعمارية Clean Architecture المتجاوبة:** [flutter-clean-feature](.agents/skills/flutter-clean-feature/SKILL.md)
4. **التصحيح الدفعي للسكانر على الكمبيوتر والتقارير الإحصائية:** [batch-scanner-and-reports](.agents/skills/batch-scanner-and-reports/SKILL.md)
5. **الوثائق المرجعية للمشروع:** راجع مجلد `docs/` (`PROJECT_BRIEF.md`, `PROJECT_STATUS.md`, `PROJECT_ROADMAP.md`, `ARCHITECTURE.md`, `DATABASE_ERD.md`).
