import 'package:drift/drift.dart';

import 'core_tables.dart';

/// 1. Timetable Slots — 1:1 with `public.timetable_slots`.
@DataClassName('TimetableSlotRow')
class TimetableSlots extends Table {
  @override
  String get tableName => 'timetable_slots';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get academicYearId => text()();
  TextColumn get termId => text().nullable()();
  TextColumn get academicUnitId => text()();
  TextColumn get subjectId => text()();
  TextColumn get teacherId => text()();
  IntColumn get dayOfWeek => integer()(); // 0=Sat..6=Fri
  IntColumn get periodNumber => integer()();
  TextColumn get startTime => text()(); // HH:mm
  TextColumn get endTime => text()();
  TextColumn get roomName => text().nullable()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 2. Attendance Sessions (Daily & Lesson) — 1:1 with `public.attendance_sessions`.
@DataClassName('AttendanceSessionRow')
class AttendanceSessions extends Table {
  @override
  String get tableName => 'attendance_sessions';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get academicYearId => text()();
  TextColumn get academicUnitId => text()();
  TextColumn get attendanceMode => text().withDefault(const Constant('daily'))(); // daily | lesson
  TextColumn get timetableSlotId => text().nullable()();
  TextColumn get subjectId => text().nullable()();
  TextColumn get teacherId => text().nullable()();
  TextColumn get attendanceDateIso => text()(); // YYYY-MM-DD
  TextColumn get approvalStatus => text().withDefault(const Constant('draft'))(); // draft | approved
  TextColumn get recordedBy => text()();
  TextColumn get approvedBy => text().nullable()();
  DateTimeColumn get approvedAt => dateTime().nullable()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 3. Attendance Records (Unified local mirror of daily_attendance & lesson_attendance).
@DataClassName('AttendanceEntryRow')
class AttendanceEntries extends Table {
  @override
  String get tableName => 'attendance_entries';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get sessionId => text()();
  TextColumn get attendanceMode => text().withDefault(const Constant('daily'))();
  TextColumn get timetableSlotId => text().nullable()();
  TextColumn get studentId => text()();
  TextColumn get academicUnitId => text()();
  TextColumn get attendanceDateIso => text()();
  TextColumn get status => text().withDefault(const Constant('present'))(); // present|absent|late|excused
  BoolColumn get inheritedFromDaily => boolean().withDefault(const Constant(false))();
  TextColumn get reason => text().nullable()();
  TextColumn get recordedBy => text()();
  TextColumn get approvalStatus => text().withDefault(const Constant('draft'))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 4. Homework & Exercises Assignments (4 Types) — 1:1 with `public.homework_assignments`.
@DataClassName('HomeworkAssignmentRow')
class HomeworkAssignments extends Table {
  @override
  String get tableName => 'homework_assignments';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get academicYearId => text()();
  TextColumn get termId => text().nullable()();
  TextColumn get academicUnitId => text()();
  TextColumn get subjectId => text()();
  TextColumn get teacherId => text()();
  TextColumn get title => text()();
  TextColumn get description => text().nullable()();
  TextColumn get homeworkType => text().withDefault(const Constant('electronic'))();
  TextColumn get questionsJson => text().withDefault(const Constant('[]'))();
  RealColumn get maxScore => real().withDefault(const Constant(10.0))();
  DateTimeColumn get dueAt => dateTime().nullable()();
  BoolColumn get allowLateSubmission => boolean().withDefault(const Constant(true))();
  BoolColumn get requireGradeApproval => boolean().withDefault(const Constant(true))();
  BoolColumn get isPublished => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 5. Homework Submissions (Split completion_status vs grading_status; NULLABLE score!).
@DataClassName('HomeworkSubmissionRow')
class HomeworkSubmissions extends Table {
  @override
  String get tableName => 'homework_submissions';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get homeworkId => text()();
  TextColumn get studentId => text()();
  TextColumn get completionStatus => text().withDefault(const Constant('not_started'))();
  TextColumn get gradingStatus => text().withDefault(const Constant('pending_review'))();
  TextColumn get answersJson => text().withDefault(const Constant('{}'))();
  TextColumn get attachmentPath => text().nullable()();
  DateTimeColumn get submittedAt => dateTime().nullable()();
  RealColumn get awardedScore => real().nullable()(); // NEVER auto-zero before grading!
  RealColumn get autoGradedScore => real().nullable()();
  TextColumn get teacherFeedback => text().nullable()();
  TextColumn get gradedBy => text().nullable()();
  DateTimeColumn get gradedAt => dateTime().nullable()();
  TextColumn get approvedBy => text().nullable()();
  DateTimeColumn get approvedAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 6. Student Notes (Educational / Behavioral / General with Privacy Levels).
@DataClassName('StudentNoteRow')
class StudentNotes extends Table {
  @override
  String get tableName => 'student_notes';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get studentId => text()();
  TextColumn get authorUserId => text()();
  TextColumn get noteType => text().withDefault(const Constant('educational'))();
  TextColumn get privacyLevel => text().withDefault(const Constant('staff_only'))();
  TextColumn get title => text()();
  TextColumn get body => text()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 7. Central Notification Center (`public.notifications`).
@DataClassName('AppNotificationRow')
class AppNotifications extends Table {
  @override
  String get tableName => 'notifications';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get userId => text()();
  TextColumn get studentId => text().nullable()();
  TextColumn get eventType => text()();
  TextColumn get title => text()();
  TextColumn get body => text()();
  TextColumn get deepLinkRoute => text().nullable()();
  TextColumn get dedupKey => text().nullable()();
  BoolColumn get isRead => boolean().withDefault(const Constant(false))();
  DateTimeColumn get readAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 8. Student Tuition Fee Accounts (STRICTLY SEPARATED from SEAS OMR SaaS Billing!).
@DataClassName('StudentFeeAccountRow')
class StudentFeeAccounts extends Table {
  @override
  String get tableName => 'student_fee_accounts';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get studentId => text()();
  TextColumn get academicYearId => text()();
  TextColumn get currencyCode => text().withDefault(const Constant('YER'))();
  RealColumn get totalCharged => real().withDefault(const Constant(0.0))();
  RealColumn get totalDiscounts => real().withDefault(const Constant(0.0))();
  RealColumn get totalPaid => real().withDefault(const Constant(0.0))();
  RealColumn get balanceDue => real().withDefault(const Constant(0.0))();
  TextColumn get accountStatus => text().withDefault(const Constant('clear'))();
  BoolColumn get isExempted => boolean().withDefault(const Constant(false))();
  TextColumn get exemptionReason => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 9. Student Tuition Fee Payments (Yemen Cash & Bank Transfer + Maker-Checker + Receipts).
@DataClassName('StudentFeePaymentRow')
class StudentFeePayments extends Table {
  @override
  String get tableName => 'student_fee_payments';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get accountId => text()();
  TextColumn get studentId => text()();
  RealColumn get amount => real()();
  TextColumn get currencyCode => text().withDefault(const Constant('YER'))();
  TextColumn get paymentMethod => text().withDefault(const Constant('cash'))(); // cash | bank_transfer
  TextColumn get paymentStatus => text().withDefault(const Constant('submitted'))();
  TextColumn get receiptNumber => text().nullable()();
  TextColumn get bankName => text().nullable()();
  TextColumn get transferReference => text().nullable()();
  TextColumn get recordedBy => text()();
  TextColumn get verifiedBy => text().nullable()();
  DateTimeColumn get verifiedAt => dateTime().nullable()();
  TextColumn get rejectionReason => text().nullable()();
  TextColumn get idempotencyKey => text().nullable()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get paidAt => dateTime()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 10. Optional Fee-Based Result Access Policies (`public.result_access_policies`).
@DataClassName('ResultAccessPolicyRow')
class ResultAccessPolicies extends Table {
  @override
  String get tableName => 'result_access_policies';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get policyMode => text().withDefault(const Constant('unrestricted'))();
  RealColumn get minArrearsAmount => real().withDefault(const Constant(0.0))();
  TextColumn get targetExamIdsJson => text().withDefault(const Constant('[]'))();
  TextColumn get bannerMessageAr => text().withDefault(
        const Constant('يرجى مراجعة الإدارة المالية لتسوية الرسوم الدراسية المستحقة.'),
      )();
  TextColumn get bannerMessageEn => text().withDefault(
        const Constant('Please contact school finance regarding outstanding tuition balance.'),
      )();
  BoolColumn get isActive => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 11. Per-Student Explicit Result Holds & Exemptions (`public.student_result_holds`).
@DataClassName('StudentResultHoldRow')
class StudentResultHolds extends Table {
  @override
  String get tableName => 'student_result_holds';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get studentId => text()();
  TextColumn get examId => text().nullable()();
  TextColumn get holdStatus => text().withDefault(const Constant('active'))(); // active|exempted|released
  TextColumn get reason => text()();
  TextColumn get createdBy => text()();
  TextColumn get releasedBy => text().nullable()();
  DateTimeColumn get releasedAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 12. WhatsApp Business Cloud API Settings (Public Metadata ONLY — ZERO secrets in Flutter!).
@DataClassName('WhatsappConfigRow')
class WhatsappConfigs extends Table {
  @override
  String get tableName => 'whatsapp_institution_configs';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get providerMode => text().withDefault(const Constant('disabled'))();
  TextColumn get phoneNumberId => text().nullable()();
  TextColumn get wabaId => text().nullable()();
  TextColumn get displayPhone => text().nullable()();
  BoolColumn get isEnabled => boolean().withDefault(const Constant(false))();
  IntColumn get dailyRateLimit => integer().withDefault(const Constant(500))();
  DateTimeColumn get updatedAt => dateTime()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}
