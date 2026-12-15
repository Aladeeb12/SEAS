---
name: flutter-clean-feature
description: >-
  Use this skill whenever building a new feature or migrating an existing React/FastAPI web screen into the unified
  cross-platform Flutter app (Android, iOS, Windows, Linux) following Feature-First Clean Architecture, Riverpod state
  management, Adaptive RTL Mobile/Desktop layouts, and unit/widget testing standards.
---

# مهارة بناء وترحيل الميزات بمعمارية Clean Architecture المتجاوبة (Flutter Mobile + Desktop)

تُستخدم هذه المهارة عند إضافة أي ميزة جديدة أو ترحيل إحدى شاشات الويب الـ 14 الموجودة في `frontend/src/pages/` إلى تطبيق **Flutter** الموحد.

## 1. هيكل المجلد القياسي لكل ميزة (`Feature Folder Blueprint`)
عند إنشاء ميزة جديدة باسم `<feature_name>` تحت `lib/src/features/<feature_name>/`، أنشئ الطبقات الثلاث التالية بصرامة:

```text
lib/src/features/<feature_name>/
├── domain/
│   ├── entities/             # كائنات الأعمال النقية غير القابلة للتعديل (Immutable Dart Classes)
│   ├── repositories/         # عقود مجردة (abstract interface class ...Repository)
│   └── usecases/             # منطق الأعمال المنفرد (مثلاً CreateExamWithAnswerKeyUseCase)
├── data/
│   ├── datasources/          # استعلامات Drift المحلية + استدعاءات Supabase البعيدة
│   ├── models/               # محولات البيانات (Drift Row <-> Entity <-> Supabase JSON)
│   └── repositories/         # التنفيذ الفعلي للعقد (يحفظ في Drift + sync_outbox)
└── presentation/
    ├── controllers/          # AsyncNotifier / StreamProvider عبر flutter_riverpod
    ├── screens/              # الشاشات الرئيسية مع AdaptiveLayoutBuilder
    └── widgets/              # المكونات البصرية المعاد استخدامها
```

## 2. قاعدة التصميم المتجاوب بين الجوال والكمبيوتر (`Adaptive RTL Layout`)
بما أن نفس الكود يخرج **APK للجوال** و**برنامج `.exe` / Linux للكمبيوتر**، يُمنع تصميم شاشة بعرض ثابت أو افتراض وجود شاشة لمس فقط:

* **نقاط التوقف القياسية (`Breakpoints`):**
  * `width < 640px` (**Mobile Compact**): شريط تنقل سفلي (`NavigationBar`)، قوائم عمودية، زر عائم للكاميرا الفورية (`FAB`).
  * `640px <= width < 1024px` (**Tablet Medium**): شريط جانبي مدمج (`NavigationRail`)، شبكات من عمودين.
  * `width >= 1024px` (**Desktop Expanded — Windows / Linux**): شريط جانبي كامل، تخطيط **Master-Detail** (مثلاً قائمة الأوراق الممسوحة يميناً، ومعاينة الورقة المصححة وتعديل الدرجات يساراً)، دعم اختصارات لوحة المفاتيح (`Ctrl+S`, `Arrow Keys`)، ومنطقة سحب وإفلات الملفات (`Drag & Drop`) لصور السكانر وملفات PDF.

## 3. خطوات ترحيل ميزة من الويب الحالي (`Web -> App Migration Procedure`)
1. **تحليل المرجع الحالي:** اقرأ منطق التحقق والحساب في `backend/app/services/` ونموذج العرض في `frontend/src/pages/` لفهم قواعد المجال الحالية وعدم فقدان أي ميزة فرعية (مثل خلط النماذج `A/B/C/D` أو استيراد ملفات Excel).
2. **بناء طبقة `domain`:** عرّف الكيان (`Entity`) بمعرف `UUID` وعقد المستودع الذي يُرجع `Stream` للقراءة الحية و`Future<Result<T>>` للكتابة.
3. **بناء طبقة `data`:** نفّذ التخزين عبر `Drift` أولاً مع إدراج الحدث في `sync_outbox` (راجع مهارة `offline-first-drift-sync`).
4. **بناء طبقة `presentation`:** اربط الواجهة بمزود `Riverpod` (`ref.watch(...)`) وتأكد من معالجة الحالات الثلاث (`data`, `loading`, `error`) بأناقة باللغة العربية `RTL`.
5. **كتابة الاختبارات:** أضف ملف اختبار مقابل في `test/features/<feature_name>/` قبل اعتبار المهمة مكتملة.
