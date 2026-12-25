import 'package:drift/drift.dart';

/// Standard sync lifecycle states shared across all local cached tables.
final class SyncStateValues {
  const SyncStateValues._();

  static const String pending = 'pending';
  static const String synced = 'synced';
  static const String failed = 'failed';
  static const String conflict = 'conflict';
}

/// 1. Institutions — 1:1 parity with `public.institutions` (Rev 5).
@DataClassName('InstitutionRow')
class Institutions extends Table {
  TextColumn get id => text()(); // UUID v4
  TextColumn get code => text().unique()();
  TextColumn get name => text()();
  TextColumn get institutionType => text().withDefault(const Constant('SCHOOL'))();
  TextColumn get academicYear => text().nullable()();
  TextColumn get logoBase64 => text().nullable()();
  TextColumn get primaryColor => text().withDefault(const Constant('#10283F'))();
  TextColumn get secondaryColor => text().withDefault(const Constant('#1C4963'))();
  TextColumn get accentColor => text().withDefault(const Constant('#20B89A'))();
  TextColumn get defaultLocale => text().withDefault(const Constant('ar'))();
  TextColumn get subscriptionStatus => text().withDefault(const Constant('active'))();
  TextColumn get contactPhone => text().nullable()();
  TextColumn get contactEmail => text().nullable()();
  TextColumn get address => text().nullable()();
  BoolColumn get portalEnabled => boolean().withDefault(const Constant(true))();
  BoolColumn get feesEnabled => boolean().withDefault(const Constant(false))();
  TextColumn get feeAdmissionPolicy => text().withDefault(const Constant('allow'))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 2. Users & 6-Role RBAC (`platform_admin` | `institution_admin` | `teacher` | `exam_officer` | `student` | `guardian`).
/// 1:1 with `public.users` (plus local-only PBKDF2-HMAC-SHA256 unlock hash, never synced).
@DataClassName('AppUserRow')
class AppUsers extends Table {
  @override
  String get tableName => 'users';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get fullName => text()();
  TextColumn get emailOrUsername => text()();
  TextColumn get role => text().withDefault(const Constant('teacher'))();
  TextColumn get permissionsJson => text().withDefault(const Constant('{}'))();
  TextColumn get phone => text().nullable()();
  TextColumn get preferredLocale => text().withDefault(const Constant('ar'))();
  TextColumn get linkedStudentId => text().nullable()();
  TextColumn get localPinHash => text().nullable()(); // Local-only PBKDF2 hash (never synced)
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 3. Academic Units (Educational Stages -> Levels -> Classes -> Sections) — 1:1 with `public.academic_units`.
@DataClassName('AcademicUnitRow')
class AcademicUnits extends Table {
  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get academicYearId => text().nullable()();
  TextColumn get parentId => text().nullable()();
  TextColumn get code => text().nullable()();
  TextColumn get name => text()();
  TextColumn get unitLevel => text().withDefault(const Constant('class'))();
  IntColumn get displayOrder => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 4. Students — 1:1 with `public.students` (Rev 5).
@DataClassName('StudentRow')
class Students extends Table {
  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get academicUnitId => text().nullable()();
  TextColumn get userId => text().nullable()();
  TextColumn get academicNumber => text()();
  TextColumn get seatingNumber => text().nullable()();
  TextColumn get fullName => text()();
  TextColumn get classSection => text().nullable()();
  TextColumn get guardianPhone => text().nullable()();
  TextColumn get enrollmentStatus => text().withDefault(const Constant('active'))();
  TextColumn get qrIdentityCode => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
        {institutionId, academicNumber},
      ];
}

/// 5. Question Bank Items (Local Cache — expanded in Phase 4 to shared/private banks).
@DataClassName('QuestionBankRow')
class QuestionBankItems extends Table {
  @override
  String get tableName => 'question_bank';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get createdBy => text().nullable()();
  TextColumn get subjectName => text()();
  TextColumn get topic => text().nullable()();
  TextColumn get questionText => text()();
  TextColumn get questionType => text().withDefault(const Constant('MCQ'))();
  TextColumn get optionsJson => text().withDefault(const Constant('[]'))();
  TextColumn get correctOption => text()();
  RealColumn get marks => real().withDefault(const Constant(1.0))();
  TextColumn get difficulty => text().withDefault(const Constant('medium'))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 6. Exams & Answer Keys (Local Cache — expanded in Phase 4 to frozen version snapshots).
@DataClassName('ExamRow')
class Exams extends Table {
  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get academicUnitId => text().nullable()();
  TextColumn get createdBy => text().nullable()();
  TextColumn get title => text()();
  TextColumn get subjectName => text()();
  TextColumn get examDateIso => text()();
  IntColumn get questionCount => integer()();
  RealColumn get totalMarks => real().withDefault(const Constant(100.0))();
  TextColumn get answerKeyJson => text()();
  TextColumn get sheetTemplateSpecJson =>
      text().withDefault(const Constant('{"spec_version":"PENDING_PHYSICAL_TEMPLATE_CALIBRATION"}'))();
  TextColumn get status => text().withDefault(const Constant('published'))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 7. Graded Sheet Submissions (Local OMR Queue Cache).
@DataClassName('SubmissionRow')
class Submissions extends Table {
  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get examId => text()();
  TextColumn get studentId => text()();
  TextColumn get gradedBy => text().nullable()();
  TextColumn get versionCode => text().withDefault(const Constant('A'))();
  TextColumn get qrPayload => text().nullable()();
  TextColumn get readAnswersJson => text()();
  RealColumn get finalScore => real().withDefault(const Constant(0.0))();
  RealColumn get totalMarks => real().withDefault(const Constant(0.0))();
  IntColumn get correctCount => integer().withDefault(const Constant(0))();
  IntColumn get wrongCount => integer().withDefault(const Constant(0))();
  IntColumn get blankCount => integer().withDefault(const Constant(0))();
  IntColumn get doubleMarkCount => integer().withDefault(const Constant(0))();
  BoolColumn get requiresReview => boolean().withDefault(const Constant(false))();
  BoolColumn get isManualOverride => boolean().withDefault(const Constant(false))();
  TextColumn get localSheetImagePath => text().nullable()();
  TextColumn get remoteSheetImagePath => text().nullable()();
  TextColumn get devicePlatform => text().nullable()();
  DateTimeColumn get scannedAt => dateTime()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();
  TextColumn get assignmentId => text().nullable()();
  TextColumn get examVersionId => text().nullable()();
  IntColumn get attemptNumber => integer().withDefault(const Constant(1))();
  TextColumn get tokenHash => text().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};

}
