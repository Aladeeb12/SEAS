import 'package:drift/drift.dart';

import 'core_tables.dart';

/// Academic Years — 1:1 with `public.academic_years`.
@DataClassName('AcademicYearRow')
class AcademicYears extends Table {
  @override
  String get tableName => 'academic_years';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get name => text()();
  TextColumn get startDateIso => text()();
  TextColumn get endDateIso => text()();
  BoolColumn get isCurrent => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Terms / Semesters — 1:1 with `public.terms`.
@DataClassName('AcademicTermRow')
class AcademicTerms extends Table {
  @override
  String get tableName => 'terms';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get academicYearId => text()();
  TextColumn get name => text()();
  IntColumn get termOrder => integer().withDefault(const Constant(1))();
  TextColumn get startDateIso => text().nullable()();
  TextColumn get endDateIso => text().nullable()();
  BoolColumn get isCurrent => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Subjects — 1:1 with `public.subjects`.
@DataClassName('SubjectRow')
class Subjects extends Table {
  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get stageUnitId => text().nullable()();
  TextColumn get code => text()();
  TextColumn get name => text()();
  TextColumn get nameEn => text().nullable()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
        {institutionId, code},
      ];
}

/// Guardians — 1:1 with `public.guardians`.
@DataClassName('GuardianRow')
class Guardians extends Table {
  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get userId => text().nullable()();
  TextColumn get fullName => text()();
  TextColumn get phone => text().nullable()();
  TextColumn get email => text().nullable()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Student-Guardian Relationships (M:N with per-link permissions) — 1:1 with `public.student_guardians`.
@DataClassName('StudentGuardianRow')
class StudentGuardians extends Table {
  @override
  String get tableName => 'student_guardians';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get studentId => text()();
  TextColumn get guardianId => text()();
  TextColumn get relationshipType => text().withDefault(const Constant('parent'))();
  BoolColumn get canViewResults => boolean().withDefault(const Constant(true))();
  BoolColumn get canViewSchedule => boolean().withDefault(const Constant(true))();
  BoolColumn get canReceiveAnnouncements => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
        {institutionId, studentId, guardianId},
      ];
}

/// Teacher Assignments (Explicit Teacher <-> Subject <-> Class <-> Academic Year) — 1:1 with `public.teacher_assignments`.
@DataClassName('TeacherAssignmentRow')
class TeacherAssignments extends Table {
  @override
  String get tableName => 'teacher_assignments';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get teacherId => text()();
  TextColumn get subjectId => text()();
  TextColumn get academicUnitId => text()();
  TextColumn get academicYearId => text()();
  TextColumn get termId => text().nullable()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Institutional Announcements — 1:1 with `public.announcements`.
@DataClassName('AnnouncementRow')
class Announcements extends Table {
  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get targetAcademicUnitId => text().nullable()();
  TextColumn get audience => text().withDefault(const Constant('all'))();
  TextColumn get title => text()();
  TextColumn get body => text()();
  BoolColumn get isPublished => boolean().withDefault(const Constant(true))();
  DateTimeColumn get publishedAt => dateTime()();
  TextColumn get createdBy => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant(SyncStateValues.pending))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Local Append-Only Audit Log Cache (Mirrors `public.audit_logs`).
@DataClassName('AuditLogRow')
class LocalAuditLogs extends Table {
  @override
  String get tableName => 'audit_logs';

  TextColumn get id => text()();
  TextColumn get institutionId => text().nullable()();
  TextColumn get actorUserId => text().nullable()();
  TextColumn get actorRole => text()();
  TextColumn get action => text()();
  TextColumn get entityType => text()();
  TextColumn get entityId => text().nullable()();
  TextColumn get reason => text().nullable()();
  TextColumn get metadataJson => text().withDefault(const Constant('{}'))();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}
