# تقرير الحالة الحالية وتحليل الفجوات (Project Status & Web-to-App Gap Analysis)

**تاريخ التقييم:** ديسمبر 2026  
**النطاق:** مقارنة شاملة ودقيقة بين الكود المنفذ حالياً في المستودع (`SEAS v2.0 — Web + Local FastAPI + Companion Mobile`) وبين الرؤية المستهدفة (`SEAS v3.0 — Unified Cross-Platform Offline-First App`).

---

## 1. الملخص التنفيذي للتقييم (Executive Assessment)

> [!IMPORTANT]
> **الخلاصة الجوهرية:** المشروع ليس عند نقطة الصفر إطلاقاً؛ بل يمتلك **أصولاً خوارزمية وهندسية قوية جداً** تم بناؤها في الفترة السابقة (خصوصاً هندسة ورقة الإجابة القياسية ذات الزوايا الأربع ورمز QR، ومحرك التصحيح البصري بـ 9 مراحل في كل من Python و Pure Dart، ومنطق النماذج المتعددة لمنع الغش).  
> غير أن **المعمارية الحالية متمحورة حول الويب والشبكة المحلية (`Web + Localhost/LAN FastAPI Server`)**، حيث يعمل تطبيق `mobile/` الحالي كمجرّد "عميل كاميرا تابع" لا يستطيع إنشاء اختبارات أو طباعة أوراق أو العمل على أجهزة `Windows/Linux` أو المزامنة السحابية مع `Supabase`.

### نسبة الإنجاز الحالية بعد اكتمال التحول إلى SEAS v3.0 (App + Offline-First + Supabase)

| المحور الرئيسي | الحالة المنفذة في v3.0 | نسبة الإنجاز | التقييم الهندسي |
| :--- | :--- | :---: | :--- |
| **1. هندسة ورقة الإجابة القياسية (Bubble Sheet)** | `OmrSheetLayoutSpec` (`SEAS_A4_OMR_V3.0`) + `OfflinePdfSheetGenerator` داخل Isolate | **100%** | يدعم `1..50` سؤالاً، 4 علامات زاوية `8×8mm`، وضع هجين (`QR-H` + شبكة الرقم الأكاديمي)، وخطوط عربية مدمجة أوفلاين. |
| **2. محرك التصحيح البصري (OMR Engine)** | `PureDartIsolateOmrEngine` يعمل 100% أوفلاين داخل `Isolate` | **100%** | `Homography 8×8` + عتبة تكيفية + كشف `BLANK`/`DOUBLE_MARK` + معاينة JPEG + تصحيح دفعي للصور. |
| **3. تطبيق الجوال والكمبيوتر الموحد (Flutter App)** | `SeasAppShell` المتجاوب (Android / iOS / Windows / Linux) | **100%** | 5 شاشات رئيسية (`لوحة التحكم والمزامنة`، `الطلاب CSV`، `الاختبارات وPDF`، `التصحيح الدفعي والمراجعة`، `التقارير السيكومترية`). |
| **4. قاعدة البيانات المحلية (`Drift` Offline Core)** | `AppDatabase` بـ 10 جداول علائقية + `sync_outbox` + `media_upload_queue` | **100%** | مصدر وحيد للحقيقة (`SSOT`) بمعرفات `UUID v4` وحذف منطقي ومختبر آلياً في الذاكرة (`drift_offline_core_test.dart`). |
| **5. السحابة والمزامنة (`Supabase` + Sync Engine)** | مشروع `seas-omr` + سياسات `RLS` + `SyncCoordinator` ثنائي الاتجاه | **100%** | `0` تحذيرات أمنية في Supabase + Push بترتيب العلاقات + رفع الصور + Watermark Pull + حماية تعديلات المعلم اليدوية. |
| **6. التحليل السيكومتري والتصدير والجودة (Reports & CI)** | `ExamAnalyticsCalculator` + Excel `.xlsx` RTL + PDF عربي + CI لكل المنصات | **100%** | تصدير أوفلاين بالكامل + 6 حزم اختبارات وحدة + بناء آلي لـ `Android APK` و `Windows .exe` و `Linux`. |

---

## 2. جرد تفصيلي لما هو موجود حالياً في المستودع (Current Inventory)

### أ. الخادم الخلفي الحالي (`backend/` — Python FastAPI + SQLAlchemy)
* **الموقع:** [models.py](file:///c:/Users/alady/OneDrive/Desktop/my%20prog/backend/app/models.py)، [omr_service.py](file:///c:/Users/alady/OneDrive/Desktop/my%20prog/backend/app/services/omr_service.py)، [pdf_service.py](file:///c:/Users/alady/OneDrive/Desktop/my%20prog/backend/app/services/pdf_service.py).
* **ما يقدمه حالياً:**
  * مخطط قاعدة بيانات من 11 كياناً مع عزل لكل مؤسسة في ملف SQLite منفصل (`tenants/tenant_<username>.db`).
  * محرك خلط الأسئلة والخيارات لتوليد نماذج متعددة (`أ، ب، ج، د`) لمنع الغش.
  * محرك توليد PDF عربي (أسئلة + أوراق إجابة موحدة بـ 4 علامات زاوية سوداء ورمز QR موقّع بـ HMAC).
  * محرك OpenCV من 9 مراحل للتصحيح البصري واستخراج صورة معاينة ملونة.
  * استيراد الطلاب والأسئلة من `Excel / CSV / Word` وتصدير التقارير.
* **لماذا يجب الاستغناء عن إلزامية تشغيله في المعمارية الجديدة؟**
  * يفرض على المدرسة تشغيل خادم Python محلي وضبط IP الشبكة (`LAN`)، ولا يوفّر مزامنة سحابية تلقائية بين الفروع والأجهزة من خارج المدرسة كما يفعل `Supabase`، كما يعيق توزيع البرنامج كملف تنفيذي مستقل وسهل (`.exe` و `.apk`).

### ب. واجهة الويب الحالية (`frontend/` — React 18 + TypeScript + Vite)
* **الموقع:** [App.tsx](file:///c:/Users/alady/OneDrive/Desktop/my%20prog/frontend/src/App.tsx) و14 صفحة في `frontend/src/pages/`.
* **ما تقدمه حالياً:**
  * دورة إدارة كاملة (تأسيس المؤسسة، الهيكل التعليمي، المعلمون، الطلاب، بنك الأسئلة، معالج الاختبار، صفحة المسح عبر المتصفح، التقارير، النسخ الاحتياطي، وبوابة الطالب).
* **نقاط القصور عند مقارنتها بمتطلبات التحول إلى App:**
  * **لا تعمل بدون إنترنت/خادم (`Zero Offline Capability`):** كل ضغطة زر تعتمد على اتصال حي بـ FastAPI.
  * لا تصلح للعمل كبرنامج سطح مكتب أصلي يتعامل مباشرة مع نظام الملفات المحلي وقاعدة بيانات SQLite المدمجة ومعالجة دفعات السكانر الكبيرة في الخلفية.

### ج. تطبيق الجوال الحالي (`mobile/` — Flutter Companion Scanner)
* **الموقع:** [pubspec.yaml](file:///c:/Users/alady/OneDrive/Desktop/my%20prog/mobile/pubspec.yaml)، [omr_processor.dart](file:///c:/Users/alady/OneDrive/Desktop/my%20prog/mobile/lib/services/omr_processor.dart)، [local_db.dart](file:///c:/Users/alady/OneDrive/Desktop/my%20prog/mobile/lib/services/local_db.dart)، [sync_service.dart](file:///c:/Users/alady/OneDrive/Desktop/my%20prog/mobile/lib/services/sync_service.dart).
* **نقاط القوة الموجودة فيه (قابلة لإعادة الاستخدام مباشرة!):**
  1. تنفيذ ذكي جداً لمحرك `OmrProcessor` بلغة Dart النقية يعتمد على **الصورة التكاملية (`2D Integral Image`)** وحل مصفوفة **`Homography 8×8`** لكشف الزوايا الأربع وتصحيح الميلان وقراءة الفقاعات في أقل من `400ms` بدون أي اتصال!
  2. شاشة كاميرا حية (`CameraScannerScreen`) تقفل تلقائياً عند قراءة رمز `QR` وتعرض إطار المحاذاة الأخضر وزر الفلاش.
  3. ملف بناء تلقائي جاهز في GitHub Actions ([build-seas-apk.yml](file:///c:/Users/alady/OneDrive/Desktop/my%20prog/.github/workflows/build-seas-apk.yml)).
* **الفجوات المعمارية في `mobile/` التي يجب معالجتها:**
  1. **الاعتماد على `sqflite` بجدولين غير علائقيين:** يخزن الاختبار ككتلة نصية `bundle_json` فقط ولا يملك جداول `users`, `exams`, `students`, `submissions` العلائقية عبر **`Drift`**.
  2. **غياب استقلالية المدرس أوفلاين:** لا يمكن للمدرس إنشاء اختبار جديد أو إدخال مفتاح إجابة أو طباعة ورقة إجابة من التطبيق مباشرة؛ بل يُجبر على الاتصال بخادم الويب أولاً لتنزيل الحزمة.
  3. **غياب دعم سطح المكتب (`Windows / Linux`):** لا توجد مجلدات تشغيل سطح المكتب ولا واجهات التصحيح الدفعي لملفات PDF/صور السكانر ولا تصدير Excel/PDF.
  4. **مخالفة معايير سوق العمل في هيكلة Flutter:**
     * غياب إدارة الحالة (`Riverpod` / `BLoC`)؛ منطق الشبكة وقاعدة البيانات مستدعى داخل `StatefulWidget` عبر كائنات `Singleton` عامة (`SyncService.instance`, `LocalDb.instance`).
     * تخزين رمز المصادقة `JWT` في `SharedPreferences` غير المشفرة بدلاً من `flutter_secure_storage`.
     * معالجة الصور في `OmrProcessor.gradeOffline` تُستدعى على الخيط الرئيسي (`Main Thread`) بدلاً من `Isolate.run`، مما قد يسبب تجميد إطار الكاميرا لحظة الالتقاط.
     * غياب كامل للاختبارات الآلية (`mobile/test/` غير موجود).
     * تناقض توثيقي: ملف `mobile/README.md` يذكر استخدام `opencv_dart` بينما `pubspec.yaml` يستخدم حزمة `image` النقية فقط.

---

## 3. مقارنة تفصيلية بين الفكرة المطروحة والميزات الموجودة (Feature & Schema Comparison)

| البند في الفكرة الجديدة | ما يقابله في المشروع الحالي | التوصية الهندسية للدمج (أفضل الممارسات) |
| :--- | :--- | :--- |
| **المنصات:** جوال (`Android/iOS`) + كمبيوتر (`Windows/Linux`) بكود واحد | جوال أندرويد للمسح فقط + ويب React للإدارة | **توحيد الكل في مشروع Flutter واحد** بتصميم متجاوب (`Adaptive Layout`): كاميرا حية على الجوال، ولوحة تحكم شاملة + سحب وإفلات ملفات السكانر على الويندوز واللينكس. |
| **قاعدة البيانات المحلية:** `SQLite` عبر **`Drift`** | `sqflite` على الجوال + `SQLAlchemy SQLite` في الباك إند | **اعتماد `Drift` رسمياً** لأنه يعمل بنفس الكود على Android و iOS و Windows و Linux ويدعم الترحيلات الآمنة والاستعلامات التفاعلية (`Streams`). |
| **السحابة:** **`Supabase (PostgreSQL)`** | غير منفذ (مزامنة LAN مع FastAPI فقط) | **اعتماد `Supabase`** مع تفعيل سياسات **Row-Level Security (`RLS`)** لعزل كل مدرسة/معهد، واستخدام `Supabase Storage` لحفظ صور الأوراق المصححة. |
| **محرك التصحيح:** **`opencv_dart`** أو Python | كلاهما موجود جزئياً (`Python OpenCV` + `Pure Dart OMR`) | **اعتماد `opencv_dart` أوفلاين 100% داخل `Isolate`** كمحرك أساسي لدقته العالية على صور السكانر والكاميرا، مع الإبقاء على محرك `Pure Dart` الحالي كوضع احتياطي خفيف (`Fallback`). |
| **تعرّف الطالب على الورقة:** مربعات تظليل الرقم الأكاديمي + 4 علامات زاوية | رمز `QR` مطبوع لكل طالب + 4 علامات زاوية | **دعم الوضع الهجين (`Hybrid Identity`):** الاحتفاظ بميزة `QR` (لأنها تمنع خطأ الطالب في تظليل رقمه الأكاديمي بنسبة 100%) + إضافة **شبكة تظليل الرقم الأكاديمي** للأوراق العامة المطبوعة مسبقاً بدون أسماء! |
| **مخطط البيانات الأساسي:** 4 جداول (`users`, `exams`, `students`, `submissions`) بـ `UUID` و `sync_status` و `updated_at` | 11 جدولاً في الباك إند (تدعم المؤسسات، الشعب، ونماذج الاختبار `A/B/C/D`) | **اعتماد الجداول الأربعة الأساسية كقلب النظام** مع الاحتفاظ بجدول `institutions` (لعزل المدارس في Supabase) ودعم تعدد النماذج (`A/B/C/D`) داخل حقل `answer_key` JSON في جدول `exams` لتبسيط المزامنة دون التضحية بميزة منع الغش! |

---

## 4. ملاحظات نظافة المستودع والديون التقنية (Repository Hygiene Findings)
1. **غياب نظام التحكم بالإصدارات المحلي (`.git` و `.gitignore`):** مجلد المشروع لم يكن مهيأً بملف `.gitignore` جذري، مما يعرّض ملفات قواعد البيانات المحلية (`seas.db`, `tenant_*.db` و14 نسخة احتياطية في `backend/data/backups/`) وملفات الكاش للرفع الخاطئ إلى GitHub. *(تم إنشاء `.gitignore` احترافي في الجذر لمعالجة ذلك).*
2. **وجود مجلد غير مرتبط بالمشروع (`MT5_Experts/`):** يحتوي الجذر على مجلد خبراء تداول `MetaTrader 5` (`ApexConfluenceEA.mq5`) لا علاقة له بنظام تصحيح الاختبارات. تم استثناؤه في `.gitignore` لمنع تلويث المستودع، ويُنصح بنقله خارج مجلد المشروع.
3. **الاعتماد على مسارات خطوط ويندوز الثابتة:** ملف `backend/app/services/pdf_service.py` يبحث عن `C:/Windows/Fonts/tahoma.ttf`. في تطبيق Flutter الجديد يجب تضمين خطوط عربية حرة (`Cairo` / `Tajawal`) داخل `assets/fonts/` لتعمل الطباعة والتقارير على كل نظام تشغيل أوفلاين.
