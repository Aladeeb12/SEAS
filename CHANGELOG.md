# سجل الإصدارات والتغييرات (Changelog)

جميع التغييرات الجوهرية في مشروع **SEAS OMR** تُوثق في هذا الملف وفق معيار [Keep a Changelog](https://keepachangelog.com/ar/1.1.0/).

---

## [Unreleased] — الإصدار 3.0.0 (التحول الشامل من ويب إلى تطبيق متعدد المنصات)

### أُضيف (Added)
- دستور الوكيل المعماري [AGENTS.md](./AGENTS.md) لفرض معمارية `Feature-First Clean Architecture` ونمط `Offline-First SSOT`.
- حزمة مهارات هندسية متخصصة للمشروع في `.agents/skills/`:
  - `omr-sheet-and-engine`: مواصفة ورقة الإجابة الهجينة (4 علامات زاوية + `QR` / شبكة تظليل الرقم الأكاديمي) ومحرك التصحيح في `Isolate`.
  - `offline-first-drift-sync`: قواعد جداول `Drift (SQLite)` وطابور المزامنة `UUID + Sync Outbox` مع سكربت `Supabase PostgreSQL + RLS` الكامل.
  - `flutter-clean-feature`: دليل بناء وترحيل الواجهات المتجاوبة للجوال (`Android/iOS`) وسطح المكتب (`Windows/Linux`).
  - `batch-scanner-and-reports`: خط أنابيب التصحيح الدفعي لملفات PDF/السكانر ومعادلات التحليل الإحصائي وتصدير `Excel/PDF`.
- حزمة التوثيق الهندسي الكاملة في `docs/` (`PROJECT_BRIEF.md`, `PROJECT_STATUS.md`, `PROJECT_ROADMAP.md`, `ARCHITECTURE.md`, `DATABASE_ERD.md`, وسجلات القرارات المعمارية `ADR`).
- ملفات حوكمة وجودة المستودع الاحترافية (`.gitignore`, `.env.example`, `CONTRIBUTING.md`, `mobile/analysis_options.yaml`, قوالب GitHub وخط فحص `CI`).

### مخطط للترحيل القادم (Planned in Phases 1–4)
- ترقية قاعدة البيانات المحلية في تطبيق Flutter من `sqflite` المحدود إلى **`Drift`** لتوحيد التشغيل على الموبايل والويندوز واللينكس.
- ربط المزامنة السحابية التلقائية مع **Supabase** بدلاً من الاعتماد على خادم الشبكة المحلية `FastAPI`.
- نقل توليد أوراق الإجابة PDF والتقارير إلى داخل تطبيق Flutter مباشرة للعمل 100% أوفلاين.

---

## [2.0.0] — 2026-12-14 (نسخة الويب متعددة المؤسسات + محرك OpenCV + عميل مسح الجوال)

### أُضيف (Added)
- عزل قواعد بيانات المؤسسات المحلية في الباك إند (`registry.db` + `tenant_<username>.db`).
- محرك الرؤية الحاسوبية ذو الـ 9 مراحل بـ `OpenCV` في الباك إند ومحرك `Pure Dart Integral-Image` في تطبيق الجوال المصاحب (`mobile/`).
- توليد أوراق الإجابة الموحدة `SEAS_A4_OMR_V2.0` بـ 4 علامات زاوية سوداء ورمز `QR` موقّع بـ `HMAC`.
- خط بناء تلقائي لملف `APK` عبر GitHub Actions (`build-seas-apk.yml`).

---

## [1.0.0] — 2026-12-12 (النموذج الأولي على الويب — Core Web MVP)

### أُضيف (Added)
- خادم `FastAPI` ولوحة تحكم `React + TypeScript + Tailwind RTL` لإدارة الهيكل التعليمي، الطلاب، بنك الأسئلة، معالج النماذج المتعددة (`أ، ب، ج، د`)، والتقارير الأولية.
