---
name: offline-first-drift-sync
description: >-
  Use this skill whenever creating or migrating local SQLite tables with Drift, writing DAOs/repositories,
  implementing UUID + sync_status + updated_at offline mutations, configuring Supabase PostgreSQL tables
  and Row-Level Security (RLS), or building the bidirectional Push/Pull Sync Engine.
---

# مهارة قاعدة البيانات المحلية Drift ومحرك المزامنة السحابية مع Supabase

تحدد هذه المهارة الآلية القياسية لتخزين البيانات محلياً على الجوال والكمبيوتر عبر **Drift (SQLite)** ومزامنتها تلقائياً وبأمان مع **Supabase (PostgreSQL + Storage)**.

## 1. القواعد الإلزامية لتصميم الجداول المحلية (Drift Schema Rules)
كل جدول أعمال قابل للمزامنة (`institutions`, `users`, `academic_units`, `students`, `exams`, `exam_versions`, `submissions`) **يجب** أن يشتمل على الأعمدة القياسية التالية:
* `id`: `TextColumn` يحمل **UUID v4** يُولّد على الجهاز عبر حزمة `uuid` (`clientDefault(() => const Uuid().v4())`).
* `institutionId`: `TextColumn` لعزل بيانات كل مدرسة أو معهد (`Multi-Tenant Isolation`).
* `createdAt`: `DateTimeColumn` بتوقيت **UTC**.
* `updatedAt`: `DateTimeColumn` بتوقيت **UTC** يُحدّث عند كل تعديل محلي.
* `deletedAt`: `DateTimeColumn().nullable()` للحذف المنطقي (`Soft Delete`) بدلاً من `DELETE FROM` الفيزيائي.
* `syncStatus`: `TextColumn` بالقيم المسموحة: `'pending'` | `'synced'` | `'failed'` | `'conflict'`.

راجع مخطط الجداول وسياسات الحماية السحابية الكاملة في:
[supabase_schema_rls.sql](./references/supabase_schema_rls.sql).

## 2. نمط الكتابة المحلية الذرية (Transactional Write + Outbox Pattern)
عند تنفيذ أي عملية حفظ في طبقة `Data Repository` (مثل إنشاء اختبار، إضافة طالب، أو حفظ ورقة مصححة):
1. افتح معاملة `db.transaction(() async { ... })`.
2. نفّذ `into(table).insertOnConflictUpdate(...)` مع ضبط `syncStatus = 'pending'` و `updatedAt = DateTime.now().toUtc()`.
3. أدرج أو حدّث سجل المهمة في جدول `sync_outbox` (`entity_type`, `entity_id`, `operation: 'UPSERT' | 'DELETE'`, `payload_json`, `retry_count: 0`).
4. إذا تضمنت العملية صورة ورقة مصححة (`annotated_image_local_path`)، أدرج مهمة رفع منفصلة في `media_upload_queue` حتى لا يؤدي بطء رفع الصور إلى تأخير مزامنة الدرجات الرقمية!

## 3. بروتوكول محرك المزامنة ثنائي الاتجاه (Bidirectional Sync Engine)
يعمل `SyncCoordinator` عند: (أ) استعادة الاتصال بالإنترنت (`connectivity_plus`)، (ب) بدء تشغيل التطبيق، (ج) الضغط اليدوي على زر "مزامنة الآن"، (د) بعد حفظ دفعة تصحيح.

### المرحلة الأولى: الدفع للسحابة (`Push Outbox -> Supabase`)
1. اقرأ السجلات من `sync_outbox` مرتبة زمنياً (`ORDER BY created_at ASC`) على دفعات (`batch size = 50`) مع احترام ترتيب الاعتمادية الأبوية:
   `institutions` ← `academic_units` ← `students` ← `exams` ← `exam_versions` ← `submissions`.
2. نفّذ `supabase.from(table).upsert(batchPayloads, onConflict: 'id')`.
3. عند النجاح: داخل معاملة محلية، احذف السجلات المرسلة من `sync_outbox` وحدّث `sync_status = 'synced'` في الجدول الأصلي (بشرط أن `updated_at` المحلي لم يتغير أثناء الإرسال!).
4. ارفع صور الأوراق المصححة من `media_upload_queue` إلى `Supabase Storage` في المسار:
   `sheets/{institution_id}/{exam_id}/{submission_id}.jpg` ثم حدّث حقل `sheet_image_url`.

### المرحلة الثانية: السحب التزايدي (`Incremental Watermark Pull <- Supabase`)
1. لكل جدول، اقرأ آخر طابع زمني ناجح للسحب `last_pulled_at` من جدول `sync_cursors` المحلي (الافتراضي `1970-01-01T00:00:00Z`).
2. استعلم من Supabase:
   `.select().eq('institution_id', currentInstitutionId).gt('updated_at', lastPulledAt).order('updated_at', ascending: true).limit(200)`
3. **قاعدة فض التعارض (`Conflict Resolution`):**
   * إذا كان السجل المحلي في حالة `'synced'` أو غير موجود: استبدله بالسجل السحابي واضبط `sync_status = 'synced'`.
   * إذا كان السجل المحلي في حالة `'pending'`:
     * بالنسبة لجدول `submissions`: إذا كان التعديل المحلي يتضمن مراجعة يدوية صريحة من المدرس (`is_manual_override == true`) وأحدث زمنياً، يفوز التعديل المحلي؛ وإلا تُطبق قاعدة **Last-Write-Wins (`updated_at`)** مع تسجيل نسخة احتياطية في جدول `sync_conflicts_log` لضمان عدم ضياع أي درجة إطلاقاً.
4. حدّث مؤشر `last_pulled_at` بأكبر قيمة `updated_at` تم استلامها.

## 4. التحقق والاختبار (Verification Steps)
1. تشغيل `dart run build_runner build --delete-conflicting-outputs` بعد أي تعديل على جداول `Drift`.
2. كتابة اختبار بمحاكي قاعدة بيانات في الذاكرة (`NativeDatabase.memory()`) يتحقق من:
   * حفظ نتيجة اختبار في وضع الطيران (`sync_status == 'pending'`).
   * عدم تكرار الدرجات عند إرسال نفس الدفعة مرتين (`Idempotent Upsert`).
   * حل التعارض عند تعديل نفس السجل من الجوال والكمبيوتر أوفلاين.
