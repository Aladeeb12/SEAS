import 'package:drift/drift.dart';

/// Standard sync lifecycle states shared across all Offline-First tables.
final class SyncStateValues {
  const SyncStateValues._();

  static const String pending = 'pending';
  static const String synced = 'synced';
  static const String failed = 'failed';
  static const String conflict = 'conflict';
}

/// 1. Institutions (Multi-Tenant Schools & Institutes) — 1:1 with `public.institutions`.
@DataClassName('InstitutionRow')
class Institutions extends Table {
  TextColumn get id => text()(); // UUID v4
  TextColumn get code => text().unique()();
  TextColumn get name => text()();
  TextColumn get institutionType => text().withDefault(const Constant('SCHOOL'))();
  TextColumn get academicYear => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 2. Users & RBAC Roles (`admin` | `teacher` | `grader`) — 1:1 with `public.users`.
@DataClassName('AppUserRow')
class AppUsers extends Table {
  @override
  String get tableName => 'users';

  TextColumn get id => text()(); // UUID matching Supabase auth.uid()
  TextColumn get institutionId => text().references(Institutions, #id, onDelete: KeyAction.cascade)();
  TextColumn get fullName => text()();
  TextColumn get emailOrUsername => text()();
  TextColumn get role => text().withDefault(const Constant('teacher'))();
  TextColumn get permissionsJson => text().withDefault(const Constant('{}'))();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.synced))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 3. Academic Units (Grades / Sections / Levels / Groups) — 1:1 with `public.academic_units`.
@DataClassName('AcademicUnitRow')
class AcademicUnits extends Table {
  TextColumn get id => text()(); // UUID v4
  TextColumn get institutionId => text().references(Institutions, #id, onDelete: KeyAction.cascade)();
  TextColumn get parentId => text().nullable()();
  TextColumn get name => text()();
  TextColumn get unitLevel => text().withDefault(const Constant('section'))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 4. Students (Core Table) — 1:1 with `public.students`.
@DataClassName('StudentRow')
class Students extends Table {
  TextColumn get id => text()(); // UUID v4
  TextColumn get institutionId => text().references(Institutions, #id, onDelete: KeyAction.cascade)();
  TextColumn get academicUnitId => text().nullable()();
  TextColumn get academicNumber => text()();
  TextColumn get fullName => text()();
  TextColumn get classSection => text().nullable()();
  TextColumn get guardianPhone => text().nullable()();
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

/// 5. Exams & Answer Keys (Core Table) — 1:1 with `public.exams`.
@DataClassName('ExamRow')
class Exams extends Table {
  TextColumn get id => text()(); // UUID v4
  TextColumn get institutionId => text().references(Institutions, #id, onDelete: KeyAction.cascade)();
  TextColumn get academicUnitId => text().nullable()();
  TextColumn get createdBy => text().nullable()();
  TextColumn get title => text()();
  TextColumn get subjectName => text()();
  TextColumn get examDateIso => text()(); // YYYY-MM-DD matching Postgres DATE
  IntColumn get questionCount => integer()();
  RealColumn get totalMarks => real().withDefault(const Constant(100.0))();
  TextColumn get answerKeyJson => text()(); // Structured JSON supporting A/B/C/D versions
  TextColumn get sheetTemplateSpecJson =>
      text().withDefault(const Constant('{"spec_version":"SEAS_A4_OMR_V3.0"}'))();
  TextColumn get status => text().withDefault(const Constant('published'))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// 6. Graded Sheet Submissions (Core Table) — 1:1 with `public.submissions`.
@DataClassName('SubmissionRow')
class Submissions extends Table {
  TextColumn get id => text()(); // UUID v4
  TextColumn get institutionId => text().references(Institutions, #id, onDelete: KeyAction.cascade)();
  TextColumn get examId => text().references(Exams, #id, onDelete: KeyAction.cascade)();
  TextColumn get studentId => text().references(Students, #id, onDelete: KeyAction.cascade)();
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

  @override
  Set<Column<Object>> get primaryKey => {id};

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
        {examId, studentId},
      ];
}
