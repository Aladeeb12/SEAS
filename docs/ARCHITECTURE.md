# وثيقة المعمارية الهندسية وأفضل الممارسات (System Architecture & Best Practices)

تُعرّف هذه الوثيقة البنية المعمارية المعتمدة لنظام **SEAS OMR v3.0** بعد تحويله من تطبيق ويب محلي إلى **تطبيق أصلي متعدد المنصات يعمل بدون إنترنت أولاً (`Offline-First Cross-Platform App`)** وفق المعايير القياسية المتبعة في سوق العمل.

---

## 1. النظرة المعمارية الشاملة (High-Level System Architecture)

يعتمد النظام نمط **Offline-First Single Source of Truth (SSOT)**، حيث تمثل قاعدة البيانات المحلية **Drift (SQLite)** على كل جهاز (جوال أو كمبيوتر) محور القراءة والكتابة الوحيد لواجهة المستخدم، بينما يعمل **محرك المزامنة (`Sync Engine`)** كجسر خلفي غير حاجب (`Non-Blocking`) مع سحابة **Supabase**.

```mermaid
flowchart TD
    subgraph Client["تطبيق Flutter الموحد (Android / iOS / Windows / Linux)"]
        UI["طبقة العرض المتجاوبة RTL (Mobile Camera UI / Desktop Dashboard)"]
        State["إدارة الحالة Riverpod Controllers"]
        UseCases["طبقة منطق الأعمال Domain UseCases"]
        Repo["طبقة المستودعات Repositories"]
        DriftDB[("قاعدة البيانات المحلية Drift SQLite - SSOT")]
        Outbox[("طابور المزامنة المحلي Sync Outbox")]
        IsolateOMR["محرك التصحيح البصري في الخلفية (Isolate: opencv_dart + PDF Generator)"]
    end

    subgraph Cloud["السحابة الخلفية Supabase"]
        SupaAuth["مصادقة المستخدمين Supabase Auth (JWT)"]
        SupaPG[("قاعدة البيانات السحابية PostgreSQL + RLS")]
        SupaStorage[("تخزين صور الأوراق Supabase Storage")]
    end

    UI --> State
    State --> UseCases
    UseCases --> Repo
    UseCases --> IsolateOMR
    Repo -->|"قراءة تفاعلية Stream & كتابة ذرية <10ms"| DriftDB
    Repo -->|"تسجيل التغييرات ضمن نفس المعاملة"| Outbox
    DriftDB -.->|"تحديث حي للواجهة"| State

    Outbox ==>|"Push Upsert (عند توفر الإنترنت)"| SupaPG
    Outbox ==>|"رفع صور المعاينة المضغوطة"| SupaStorage
    SupaPG ==>|"Incremental Pull (updated_at > cursor)"| DriftDB
    SupaAuth <-->|"تسجيل الدخول وتجديد الجلسة"| Repo
```

---

## 2. لماذا تتبع هذه المعمارية أفضل ممارسات سوق العمل؟ (Industry Best Practices)

### أ. الفصل الصارم للطبقات (`Feature-First Clean Architecture`)
بدلاً من تكديس استعلامات SQLite وطلبات HTTP داخل شاشات الواجهة (كما كان في النسخة التجريبية الأولية `mobile/lib/screens/`)، يُقسم المشروع حسب الميزات (`Features`)، وداخل كل ميزة ثلاث طبقات معزولة:
1. **`Presentation Layer` (`Riverpod + Flutter Widgets`):** مسؤولة فقط عن عرض البيانات التفاعلية والتقاط تفاعل المستخدم، مع فصل تخطيط الجوال (`Compact View`) عن تخطيط سطح المكتب (`Expanded Split-View`).
2. **`Domain Layer` (`Pure Dart Entities & UseCases`):** تحتوي على قوانين التصحيح، حساب الدرجات، وتوزيع النماذج بدون أي ارتباط بمكتبة قاعدة بيانات أو سحابة؛ مما يجعلها قابلة للاختبار بنسبة 100% بسرعة فائقة.
3. **`Data Layer` (`Drift DAOs + Supabase DataSources + Repository Implementations`):** تخفي تفاصيل التخزين المحلي والمزامنة عن بقية التطبيق.

### ب. عدم تجميد واجهة المستخدم أبداً (`Zero UI Jank via Dart Isolates`)
* معالجة صورة ورقة اختبار بدقة كاميرا الهاتف أو تفكيك ملف PDF من 150 صفحة على الكمبيوتر هي عمليات كثيفة حسابياً (`CPU-Bound`).
* تُنفذ جميع عمليات الرؤية الحاسوبية (`opencv_dart` / `Homography` / `Adaptive Thresholding`) وتوليد ملفات الـ PDF داخل **`Isolate` مستقل** (أو `Isolate Pool` على سطح المكتب) ليبقى معدل إطارات الواجهة ثابتاً عند `60/120 FPS`.

### ج. المزامنة الحتمية الخالية من التضارب (`Idempotent Outbox & Watermark Sync`)

```mermaid
sequenceDiagram
    participant Teacher as "جوال المدرس (أوفلاين ثم أونلاين)"
    participant Drift as "Drift SQLite + SyncOutbox"
    participant Sync as "SyncCoordinator"
    participant Supa as "Supabase (PostgreSQL + Storage)"
    participant AdminPC as "كمبيوتر الإدارة (Windows)"

    Teacher->>Drift: تصحيح ورقة الطالب بالكاميرا (بدون إنترنت)
    Note over Drift: معاملة ذرية: حفظ النتيجة (UUID, sync_status='pending') + إضافة سجل في sync_outbox
    Drift-->>Teacher: عرض الدرجة فوراً (< 400ms)
    Note over Teacher,Supa: لاحقاً: عودة الاتصال بالإنترنت
    Sync->>Drift: قراءة دفعة السجلات المعلقة من sync_outbox
    Sync->>Supa: UPSERT submissions (onConflict: id)
    Supa-->>Sync: 200 OK (تم الحفظ بعزل RLS)
    Sync->>Drift: تحديث sync_status = 'synced' وحذف المهمة من sync_outbox
    Sync->>Supa: رفع صورة الورقة الموثقة إلى Storage
    AdminPC->>Supa: Pull submissions WHERE updated_at > last_cursor
    Supa-->>AdminPC: استلام الدرجات الجديدة وتحديث لوحة التقارير فوراً
```

### د. الأمان متعدد المستأجرين من المصدر (`Security & Multi-Tenant RLS`)
* لا يثق السيرفر السحابي بالتطبيق المحمول وحده؛ بل تُفعّل سياسات **Row-Level Security (`RLS`)** داخل محرك PostgreSQL في Supabase بحيث لا يستطيع أي مستخدم قراءة أو تعديل أي صف في جداول `exams` أو `students` أو `submissions` إلا إذا تطابق `institution_id` مع مؤسسته المسجلة في رمز المصادقة (`auth.uid()`).
* تُحفظ رموز الجلسة محلياً في مخزن النظام المشفّر (`Android Keystore` / `iOS Keychain` / `Windows Credential Locker` / `Linux libsecret`) عبر `flutter_secure_storage`.

---

## 3. هيكلة المجلدات القياسية المستهدفة للمستودع (Target Repository Structure)

```text
seas-omr/
├── AGENTS.md                        # القواعد المعمارية للوكلاء والمطورين
├── README.md                        # الواجهة التوثيقية للمستودع
├── CONTRIBUTING.md                  # دليل المساهمة ومعايير الكود والـ Git
├── CHANGELOG.md                     # سجل الإصدارات والتغييرات
├── .gitignore                       # استثناء الملفات البنائية وقواعد البيانات المحلية والأسرار
├── .env.example                     # قالب متغيرات البيئة (Supabase URL & Anon Key)
├── .agents/
│   └── skills/                      # مهارات المشروع التخصصية (OMR, Drift/Supabase, Clean Arch, Reports)
├── .github/
│   ├── workflows/                   # خطوط أنابيب CI/CD لبناء وفحص APK و Windows EXE
│   ├── ISSUE_TEMPLATE/              # قوالب الإبلاغ عن الأخطاء وطلب الميزات
│   └── PULL_REQUEST_TEMPLATE.md     # قائمة فحص مراجعة الكود
├── docs/
│   ├── PROJECT_BRIEF.md             # موجز المشروع التنفيذي
│   ├── PROJECT_STATUS.md            # مقارنة الحالة الحالية مع الرؤية وتحليل الفجوات
│   ├── PROJECT_ROADMAP.md           # خارطة طريق التنفيذ المرحلية
│   ├── ARCHITECTURE.md              # هذه الوثيقة (المعمارية الهندسية)
│   ├── DATABASE_ERD.md              # مخطط علاقات قاعدة البيانات وقاموس الحقول
│   └── ADR/                         # سجلات القرارات المعمارية الموثقة
├── mobile/                          # نواة تطبيق Flutter (يتم توسيعه ليشمل Android/iOS/Windows/Linux)
│   ├── assets/fonts/                # الخطوط العربية المدمجة (Cairo/Tajawal) للواجهات والـ PDF أوفلاين
│   ├── lib/
│   │   ├── main.dart
│   │   └── src/
│   │       ├── core/                # الثيم، التوجيه (GoRouter)، الأخطاء، الثوابت
│   │       ├── database/            # جداول Drift والترحيلات
│   │       ├── sync/                # محرك المزامنة مع Supabase
│   │       └── features/            # الميزات المعزولة (auth, academic, exams, sheet_generator, omr_grading, reports)
│   └── test/                        # اختبارات الوحدة، قاعدة البيانات، ومحرك OMR
└── [legacy v2.0 reference: backend/ & frontend/]  # يُحتفظ بهما كمرجع خوارزمي أثناء الترحيل التدريجي
```

---

## 4. معايير الجودة والاختبار الآلي (Quality Assurance Strategy)

| نوع الاختبار | الهدف الهندسي | الأدوات المعتمدة |
| :--- | :--- | :--- |
| **اختبارات محرك OMR (`Golden Vision Tests`)** | التحقق من ثبات دقة قراءة الصور المائلة والمظللة وكشف التظليل المزدوج والفارغ عند أي تعديل في الكود. | `flutter_test` + مجموعة صور اختبار معيارية (`fixtures/`). |
| **اختبارات قاعدة البيانات والمزامنة** | التحقق من معاملات `Drift`، توليد `UUID`، طابور `sync_outbox`، وحل التعارضات بدون اتصال شبكي حقيقي. | `drift` (`NativeDatabase.memory()`) + `mocktail`. |
| **التحليل الساكن للكود (`Static Analysis`)** | منع الأخطاء الشائعة وفرض قواعد تسمية ونمط Dart الحديث والصارم. | `flutter analyze` مع قواعد `flutter_lints` الصارمة. |
| **اختبار البناء التلقائي (`CI Build Gate`)** | التأكد من أن كل تعديل يُخرج حزمة تطبيق صالحة للتشغيل دون كسر الاعتماديات. | `GitHub Actions` لبناء Android APK و Windows Release. |
