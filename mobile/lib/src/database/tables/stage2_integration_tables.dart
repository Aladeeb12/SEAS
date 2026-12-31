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

/// 8. Customizable Institutional Grading Schemes — 1:1 with `public.grading_schemes`.
/// Lets each school name and weight Homework (`واجبات`), Coursework (`أعمال الشهر/الفصل`), and Exam (`اختبار`).
@DataClassName('GradingSchemeRow')
class GradingSchemes extends Table {
  @override
  String get tableName => 'grading_schemes';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get academicYearId => text().nullable()();
  TextColumn get termId => text().nullable()();
  TextColumn get name => text().withDefault(const Constant('نظام التقييم المعتمد'))();
  TextColumn get homeworkLabel => text().withDefault(const Constant('واجبات'))();
  RealColumn get homeworkMax => real().withDefault(const Constant(20.0))();
  TextColumn get courseworkLabel => text().withDefault(const Constant('أعمال الفصل / الشهر'))();
  RealColumn get courseworkMax => real().withDefault(const Constant(30.0))();
  TextColumn get examLabel => text().withDefault(const Constant('اختبار'))();
  RealColumn get examMax => real().withDefault(const Constant(50.0))();
  RealColumn get passPercentage => real().withDefault(const Constant(50.0))();
  BoolColumn get isDefault => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 9. Unified Student Subject Grades — 1:1 with `public.student_subject_grades`.
/// Stores manual grades, coursework/monthly grades, and synced OMR exam grades per student & subject.
@DataClassName('StudentSubjectGradeRow')
class StudentSubjectGrades extends Table {
  @override
  String get tableName => 'student_subject_grades';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get academicYearId => text()();
  TextColumn get termId => text().nullable()();
  TextColumn get academicUnitId => text()();
  TextColumn get subjectId => text()();
  TextColumn get studentId => text()();
  TextColumn get teacherId => text().nullable()();
  RealColumn get homeworkScore => real().withDefault(const Constant(0.0))();
  RealColumn get homeworkMax => real().withDefault(const Constant(20.0))();
  RealColumn get courseworkScore => real().withDefault(const Constant(0.0))();
  RealColumn get courseworkMax => real().withDefault(const Constant(30.0))();
  RealColumn get examScore => real().withDefault(const Constant(0.0))();
  RealColumn get examMax => real().withDefault(const Constant(50.0))();
  TextColumn get examSource => text().withDefault(const Constant('manual'))();
  TextColumn get linkedExamId => text().nullable()();
  RealColumn get totalScore => real().withDefault(const Constant(0.0))();
  RealColumn get maxTotalScore => real().withDefault(const Constant(100.0))();
  TextColumn get approvalStatus => text().withDefault(const Constant('approved'))();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}
