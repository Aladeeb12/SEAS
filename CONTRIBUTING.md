# دليل المساهمة ومعايير التطوير (Contributing Guide)

مرحباً بك في مستودع **نظام أتمتة وتصحيح الاختبارات الورقية (SEAS OMR)**. يهدف هذا الدليل إلى ضمان التزام جميع أعضاء الفريق (والوكلاء الأذكياء) بأفضل الممارسات المتبعة في سوق العمل.

---

## 1. المرجعية المعمارية الإلزامية
قبل البدء بكتابة أي كود جديد، يرجى قراءة:
1. دستور المعمارية للوكلاء والمطورين: [AGENTS.md](./AGENTS.md)
2. وثيقة المعمارية الهندسية: [docs/ARCHITECTURE.md](./docs/ARCHITECTURE.md)
3. تصميم قاعدة البيانات: [docs/DATABASE_ERD.md](./docs/DATABASE_ERD.md)

---

## 2. استراتيجية الفروع في Git (Branching Strategy)
* **`main`**: الفرع المستقر الجاهز للإصدار والمناقشة دائماً (محمي من الدفع المباشر بدون مراجعة).
* **`develop`**: فرع التكامل الرئيسي للمراحل قيد التنفيذ.
* **فروع الميزات والإصلاحات:**
  * `feat/<scope>-<short-description>` (مثال: `feat/omr-student-id-grid`, `feat/sync-supabase-outbox`)
  * `fix/<scope>-<short-description>` (مثال: `fix/homography-shadow-threshold`)
  * `docs/<short-description>`
  * `refactor/<scope>-<short-description>`

---

## 3. صيغة رسائل الالتزام (Conventional Commits)
نلتزم بمعيار **Conventional Commits** لسهولة تتبع سجل التغييرات:
```text
<type>(<scope>): <concise summary>

أمثلة:
feat(omr): run perspective homography and bubble grading inside background isolate
feat(database): add drift tables for exams, students, submissions, and sync_outbox
fix(sync): resolve last-write-wins timestamp comparison in UTC
docs(roadmap): update phase 2 acceptance criteria
```

---

## 4. قائمة التحقق قبل فتح طلب الدمج (Pre-PR Quality Checklist)
لا يُعتمد أي Pull Request إلا بعد استيفاء الشروط التالية:
- [ ] **فصل الطبقات (`Clean Architecture`):** لا يوجد أي استيراد لـ `drift` أو `supabase_flutter` داخل ملفات واجهات المستخدم (`presentation/`).
- [ ] **دعم العمل بدون إنترنت (`Offline-First`):** الميزة تعمل بالكامل في وضع الطيران وتكتب التغييرات في `Drift` + `sync_outbox` بمعرفات `UUID`.
- [ ] **التجاوب والاتجاه العربي (`Adaptive RTL`):** تم اختبار الشاشة بعرض الجوال (`< 640px`) وبعرض الكمبيوتر (`>= 1024px`) باتجاه `RTL` سليم.
- [ ] **عدم تجميد الواجهة:** أي معالجة صور أو توليد PDF أو تفكيك ملفات يعمل داخل `Isolate`.
- [ ] **اجتياز الفحص والاختبارات:**
  ```powershell
  cd mobile
  flutter analyze
  flutter test
  ```
- [ ] **الأمان:** عدم تضمين أي مفاتيح سرية أو ملفات `.env` أو قواعد بيانات `.db` محلية في الالتزام.
