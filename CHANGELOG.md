# سجل الإصدارات والتغييرات (Changelog)

جميع التغييرات الجوهرية في مشروع **SEAS OMR** تُوثق في هذا الملف وفق معيار [Keep a Changelog](https://keepachangelog.com/ar/1.1.0/).

---

## [3.0.0] — 2026-12-16 (الإصدار الموحّد متعدد المنصات — Cross-Platform Offline-First Flutter + Drift + Supabase)

### أُضيف (Added)
- **الحوكمة والمعمارية الاحترافية:**
  - دستور الوكيل المعماري [AGENTS.md](./AGENTS.md)، 4 مهارات هندسية في `.agents/skills/`، وثائق المشروع الكاملة في `docs/`، وملفات CI/CD متعددة المنصات.
- **المرحلة 1 — هندسة الورقة ومحرك التصحيح أوفلاين (`Isolate`):**
  - مواصفة الورقة القياسية الهجينة `SEAS_A4_OMR_V3.0` (`1..50` سؤالاً، 4 علامات زاوية `8mm × 8mm`، وضع `QR-H` + شبكة تظليل الرقم الأكاديمي `Student ID Grid` + نموذج `A/B/C/D`).
  - مولّد PDF أوفلاين بالكامل (`OfflinePdfSheetGenerator`) بخطوط عربية مدمجة `SeasArabic-Regular/Bold.ttf` داخل `Isolate`.
  - محرك التصحيح البصري أوفلاين (`PureDartIsolateOmrEngine`) بتصحيح الميلان `Homography 8×8` والعتبة التكيفية وكشف `BLANK`/`DOUBLE_MARK` وصورة المعاينة الملونة JPEG.
- **المرحلة 2 — النواة المحلية (`Drift SQLite`) والواجهات المتجاوبة (`Adaptive RTL UI`):**
  - قاعدة بيانات محلية من 10 جداول (`institutions`, `users`, `academic_units`, `students`, `exams`, `submissions`, `sync_outbox`, `media_upload_queue`, `sync_cursors`, `sync_conflicts_log`) بمعرفات `UUID v4` وعمليات ذرية.
  - تطبيق Flutter موحّد بـ `SeasAppShell` متجاوب (`NavigationRail` لسطح المكتب و `NavigationBar` للجوال) وشاشات كاملة: `DashboardAndSyncTab`، `StudentsScreen` (مع استيراد/تصدير CSV)، `ExamsScreen` (مع توليد وطباعة PDF)، `GradingHubScreen` (التصحيح الدفعي + المراجعة اليدوية بلمسة واحدة)، و `ReportsScreen`.
- **المرحلة 3 — السحابة (`Supabase`) ومحرك المزامنة ثنائي الاتجاه:**
  - تطبيق ترحيل PostgreSQL المتطابق `1:1` مع سياسات `RLS` وحاوية `exam-sheets` الخاصة على مشروع `seas-omr` (`0` تحذيرات أمنية).
  - خدمة المصادقة السحابية والأوفلاين `SupabaseAuthService` وبوابة `SupabaseRestGateway` ومحرك `SyncCoordinator` (`Outbox Push` بترتيب العلاقات + `Media Upload Queue` + `Incremental Watermark Pull` + حماية التعديل اليدوي للمعلم وتوثيق `sync_conflicts_log`).
- **المرحلة 4 — التحليل السيكومتري وتصدير Excel / PDF الرسمي أوفلاين:**
  - محرك التحليل التربوي `ExamAnalyticsCalculator` (نسبة النجاح، المتوسطات، توزيع التقديرات، معامل الصعوبة `P%` ومعامل التمييز `D` وتوزيع البدائل المشتتة).
  - مصدّر ملفات Microsoft Excel (`.xlsx`) عربي RTL بصفحتين (`OfflineXlsxGradebookExporter`) ومصدّر تقارير PDF عربية رسمية (`OfflinePdfGradebookExporter`) أوفلاين بالكامل داخل `Isolate`.
  - 6 حزم اختبارات آلية تغطي هندسة الورقة، توليد PDF، محرك OMR، قاعدة بيانات Drift، محرك المزامنة `SyncCoordinator`، والتحليل السيكومتري وتصدير Excel/PDF.
  - إصلاح دائم لخط بناء `Android APK` في GitHub Actions عبر ضبط `compileSdk` تلقائياً للتطبيق وكافة مكتبات Gradle الفرعية.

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
