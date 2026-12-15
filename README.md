# نظام أتمتة وتصحيح الاختبارات الورقية الذكي — SEAS OMR

**تطبيق متعدد المنصات يعمل بدون إنترنت أولاً (`Cross-Platform Offline-First OMR App`)** لإلغاء التصحيح اليدوي لاختبارات الاختيار من متعدد (`MCQ`) والصح والخطأ في المدارس والمعاهد والجامعات بأقل تكلفة تشغيلية ممكنة.

---

## نظرة عامة على النظام

يوحّد **SEAS OMR** دورة حياة الاختبار الورقي كاملةً في شيفرة مصدرية واحدة تعمل على **الجوال** و**الكمبيوتر** مع مزامنة سحابية تلقائية:

* **على الجوال (`Android / iOS`):** يوجه المدرس كاميرا هاتفه نحو ورقة الطالب داخل الفصل **بدون إنترنت 100%**؛ يكتشف التطبيق علامات الزوايا الأربع السوداء، يصحح ميلان الورقة (`Perspective Homography`)، يقرأ الإجابات المظللة في أقل من نصف ثانية، ويحفظ النتيجة فوراً في قاعدة البيانات المحلية.
* **على الكمبيوتر (`Windows / Linux`):** يسحب مسؤول الكنترول أو المدرس مجلد الصور أو ملف الـ `PDF` الناتج من طابعة السكانر لتصحيح مئات الأوراق دفعة واحدة، واستخراج تحليلات الأسئلة وتصدير كشوف الدرجات الرسمية (`Excel / PDF`).
* **المزامنة السحابية التلقائية (`Supabase Sync`):** فور توفر الإنترنت، يرفع محرك المزامنة (`UUID + Sync Outbox`) السجلات ذات الحالة `pending` ويسحب التحديثات الجديدة بأمان تام مع عزل بيانات كل مؤسسة عبر سياسات `Row-Level Security (RLS)`.

---

## المكدس التقني المعتمد (Tech Stack)

| الطبقة (Layer) | التقنية المعتمدة | الدور الهندسي |
| :--- | :--- | :--- |
| **التطبيق والواجهات** | **Flutter (Dart 3)** | كود موحد يُخرج تطبيق الجوال (`.apk` / iOS) وبرنامج سطح المكتب (`.exe` / Linux) بتصميم عربي `RTL` متجاوب. |
| **المعمارية وإدارة الحالة** | **Clean Architecture + Riverpod** | فصل صارم بين طبقات `Presentation` و `Domain` و `Data` لضمان القابلية للاختبار والصيانة. |
| **قاعدة البيانات المحلية (Offline)** | **SQLite عبر `Drift`** | المصدر الوحيد للحقيقة (`SSOT`) على الجوال وسطح المكتب باستعلامات علائقية وتدفقات تفاعلية (`Streams`). |
| **السحابة والـ Backend (Online)** | **Supabase (`PostgreSQL`)** | قاعدة بيانات علائقية مجانية، مصادقة `Auth`، عزل أمني `RLS`، وتخزين صور الأوراق المصححة `Storage`. |
| **محرك التصحيح البصري (OMR)** | **`opencv_dart` (+ Pure Dart Fallback)** | معالجة رؤية حاسوبية أوفلاين 100% داخل `Isolate` خلفي مع مقاومة ظلال اليد وتفاوت الإضاءة. |
| **محرك المزامنة (Sync Engine)** | **`UUID v4` + `Sync Outbox` + `updated_at`** | مزامنة ثنائية الاتجاه (`Push & Incremental Watermark Pull`) تمنع تضارب أو ضياع الدرجات. |

---

## فهرس وثائق المشروع والوكيل الذكي (Documentation & AI Agent Hub)

تم تنظيم المستودع وفق أفضل الممارسات الهندسية المتبعة في سوق العمل:

### 1. الوثائق الهندسية والإدارية (`docs/`)
* **[ملخص وموجز المشروع (Project Brief)](./docs/PROJECT_BRIEF.md):** المشكلة، القيمة المضافة، أدوار المستخدمين، ومؤشرات الأداء المستهدفة (`KPIs`).
* **[تقرير الحالة الحالية وتحليل الفجوات (Project Status & Gap Analysis)](./docs/PROJECT_STATUS.md):** مقارنة تفصيلية بين الكود المنفذ سابقاً (`Web/LAN v2.0`) والرؤية المستهدفة (`Cross-Platform App v3.0`) ونسب الإنجاز وما يُعاد استخدامه.
* **[خارطة طريق التنفيذ (Project Roadmap)](./docs/PROJECT_ROADMAP.md):** المراحل التنفيذية الأربع للتحول من ويب إلى تطبيق متكامل مع معايير القبول والجدول الزمني.
* **[وثيقة المعمارية وأفضل الممارسات (System Architecture)](./docs/ARCHITECTURE.md):** مخططات `Clean Architecture`، تدفق البيانات `Offline-First SSOT`، وبروتوكول المزامنة.
* **[تصميم قاعدة البيانات وعلاقاتها (Database Design & ERD)](./docs/DATABASE_ERD.md):** مخطط الكيانات والعلاقات، هيكل ملفات JSON، والجداول المحلية والسحابية.
* **سجلات القرارات المعمارية (`ADRs`):**
  * [ADR-0001: التحول من الويب المحلي إلى تطبيق Flutter موحد مع Drift و Supabase](./docs/ADR/0001-migrate-web-to-offline-first-flutter-app.md)
  * [ADR-0002: اعتماد محرك رؤية حاسوبية هجين أوفلاين داخل Isolate](./docs/ADR/0002-omr-hybrid-opencv-dart-engine.md)

### 2. قواعد ومهارات الوكيل الذكي (`AGENTS.md` & `.agents/skills/`)
* **[AGENTS.md](./AGENTS.md):** القواعد المعمارية الصارمة ومعايير الكود والأمان للمشروع.
* **[omr-sheet-and-engine](./.agents/skills/omr-sheet-and-engine/SKILL.md):** المواصفة الهندسية لورقة الإجابة القياسية A4 ([geometry_spec.md](./.agents/skills/omr-sheet-and-engine/references/geometry_spec.md)) وخط معالجة الرؤية الحاسوبية ذو الـ 9 مراحل.
* **[offline-first-drift-sync](./.agents/skills/offline-first-drift-sync/SKILL.md):** قواعد `Drift` ومحرك المزامنة وسكربت إنشاء جداول وسياسات أمان Supabase الجاهز للتنفيذ ([supabase_schema_rls.sql](./.agents/skills/offline-first-drift-sync/references/supabase_schema_rls.sql)).
* **[flutter-clean-feature](./.agents/skills/flutter-clean-feature/SKILL.md):** دليل بناء وترحيل الميزات بتخطيط متجاوب للجوال وسطح المكتب.
* **[batch-scanner-and-reports](./.agents/skills/batch-scanner-and-reports/SKILL.md):** دليل التصحيح الدفعي لملفات PDF/السكانر على الكمبيوتر وحساب مؤشرات صعوبة الأسئلة وتصدير `Excel / PDF`.

---

## خريطة مجلدات المستودع (Repository Map)

```text
.
├── AGENTS.md                  # الدستور المعماري للوكيل وفريق التطوير
├── .agents/skills/            # مهارات التطوير التخصصية للمشروع (4 مهارات + مراجع SQL وهندسة الورقة)
├── docs/                      # الوثائق الرسمية (Brief, Status, Roadmap, Architecture, ERD, ADRs)
├── .github/                   # خطوط أنابيب CI/CD لبناء APK و Windows EXE وقوالب PR/Issues
├── mobile/                    # نواة تطبيق Flutter (الهدف الموحد للجوال وسطح المكتب)
├── backend/                   # [مرجع الإصدار السابق v2.0] خادم FastAPI + محرك OpenCV و ReportLab المرجعي
├── frontend/                  # [مرجع الإصدار السابق v2.0] واجهة React RTL قيد الترحيل إلى Flutter
├── CONTRIBUTING.md            # سياسة الفروع، الرسائل القياسية، وقائمة فحص الجودة
├── CHANGELOG.md               # سجل تطور إصدارات المشروع
└── .env.example               # قالب متغيرات البيئة للربط مع Supabase
```

---

## التشغيل السريع (Quick Start)

### 1. تشغيل تطبيق Flutter (الجوال أو سطح المكتب)
```powershell
# انسخ ملف البيئة وأضف بيانات مشروع Supabase عند تفعيل المزامنة السحابية
Copy-Item .env.example .env

cd mobile
flutter pub get

# للتشغيل على الهاتف المتصل أو المحاكي
flutter run --dart-define-from-file=../.env

# لتفعيل وتشغيل نسخة سطح المكتب Windows (أثناء التطوير)
flutter config --enable-windows-desktop
flutter run -d windows --dart-define-from-file=../.env
```

### 2. تشغيل النسخة المرجعية السابقة (Legacy Web/LAN Prototype v2.0)
للاطلاع على السلوك المرجعي لمعالج الاختبارات ومحرّك `OpenCV/ReportLab` أثناء ترحيل الميزات:
```powershell
powershell -ExecutionPolicy Bypass -File .\start_seas.ps1
```
*(تعمل اللوحة المرجعية على `http://localhost:8000` بحسابات التجربة: `admin / admin123` أو `teacher / teacher123`).*

---

## المساهمة وضمان الجودة
يرجى مراجعة [دليل المساهمة (CONTRIBUTING.md)](./CONTRIBUTING.md) قبل فتح أي فرع جديد أو طلب دمج (`Pull Request`).
