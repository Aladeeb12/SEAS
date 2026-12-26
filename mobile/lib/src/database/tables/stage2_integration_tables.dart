import 'package:drift/drift.dart';

import 'core_tables.dart';

/// 1. Multi-Institution Memberships — 1:1 with `public.institution_memberships`.
@DataClassName('InstitutionMembershipRow')
class InstitutionMemberships extends Table {
  @override
  String get tableName => 'institution_memberships';

  TextColumn get id => text()();
  TextColumn get userId => text()();
  TextColumn get institutionId => text()();
  TextColumn get institutionCode => text().withDefault(const Constant('seas'))();
  TextColumn get institutionName => text().withDefault(const Constant('SEAS OMR'))();
  TextColumn get membershipStatus => text().withDefault(const Constant('active'))();
  BoolColumn get isDefault => boolean().withDefault(const Constant(false))();
  DateTimeColumn get joinedAt => dateTime()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 2. Decoupled Teacher Profiles — 1:1 with `public.teacher_profiles`.
/// Allows creating a teacher BEFORE creating a login account (`userId` is nullable!).
@DataClassName('TeacherProfileRow')
class TeacherProfiles extends Table {
  @override
  String get tableName => 'teacher_profiles';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get userId => text().nullable()();
  TextColumn get employeeCode => text().nullable()();
  TextColumn get fullName => text()();
  TextColumn get specialization => text().nullable()();
  TextColumn get phone => text().nullable()();
  TextColumn get email => text().nullable()();
  TextColumn get employmentStatus => text().withDefault(const Constant('active'))();
  DateTimeColumn get hireDate => dateTime().nullable()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 3. Bell Schedule Templates — 1:1 with `public.timetable_bell_schedules`.
@DataClassName('TimetableBellScheduleRow')
class TimetableBellSchedules extends Table {
  @override
  String get tableName => 'timetable_bell_schedules';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get academicYearId => text()();
  IntColumn get periodNumber => integer()();
  TextColumn get label => text()();
  TextColumn get startTime => text()(); // HH:mm
  TextColumn get endTime => text()();
  BoolColumn get isBreak => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 4. Fee Categories — 1:1 with `public.fee_categories`.
@DataClassName('FeeCategoryRow')
class FeeCategories extends Table {
  @override
  String get tableName => 'fee_categories';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get name => text()();
  RealColumn get defaultAmount => real().withDefault(const Constant(0.0))();
  TextColumn get currencyCode => text().withDefault(const Constant('USD'))();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 5. Idempotent Student Fee Charges — 1:1 with `public.student_fee_charges`.
@DataClassName('StudentFeeChargeRow')
class StudentFeeCharges extends Table {
  @override
  String get tableName => 'student_fee_charges';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get studentId => text()();
  TextColumn get academicYearId => text()();
  TextColumn get categoryId => text().nullable()();
  RealColumn get amount => real()();
  TextColumn get dueDateIso => text().nullable()();
  TextColumn get notes => text().nullable()();
  TextColumn get idempotencyKey => text()();
  TextColumn get targetScope => text().withDefault(const Constant('student'))();
  TextColumn get targetAcademicUnitId => text().nullable()();
  TextColumn get createdBy => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 6. Hierarchical OMR Question Groups — 1:1 with `public.question_groups`.
@DataClassName('QuestionGroupRow')
class QuestionGroups extends Table {
  @override
  String get tableName => 'question_groups';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get academicYearId => text()();
  TextColumn get termId => text().nullable()();
  TextColumn get academicUnitId => text().nullable()();
  TextColumn get subjectId => text()();
  TextColumn get teacherProfileId => text().nullable()();
  TextColumn get title => text()();
  TextColumn get periodLabel => text().nullable()();
  TextColumn get description => text().nullable()();
  TextColumn get status => text().withDefault(const Constant('draft'))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 7. Immutable Exam Version Snapshots — mirrors locked `exam_versions` + `exam_version_questions`.
@DataClassName('ExamVersionSnapshotRow')
class ExamVersionSnapshots extends Table {
  @override
  String get tableName => 'exam_version_snapshots';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get examId => text()();
  TextColumn get versionCode => text()();
  BoolColumn get isLocked => boolean().withDefault(const Constant(true))();
  BoolColumn get serverConfirmed => boolean().withDefault(const Constant(false))();
  RealColumn get totalMarks => real()();
  TextColumn get questionsSnapshotJson => text()();
  TextColumn get snapshotHash => text().nullable()();
  DateTimeColumn get lockedAt => dateTime()();
  DateTimeColumn get createdAt => dateTime()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}
