/// Pure domain entities for Phase 3 Core Institutional Management (aligned 1:1 with Rev 5).
library;

class AcademicYearEntity {
  final String id;
  final String institutionId;
  final String name;
  final String startDateIso;
  final String endDateIso;
  final bool isCurrent;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;
  final String syncStatus;

  const AcademicYearEntity({
    required this.id,
    required this.institutionId,
    required this.name,
    required this.startDateIso,
    required this.endDateIso,
    this.isCurrent = false,
    required this.createdAtUtc,
    required this.updatedAtUtc,
    this.syncStatus = 'pending',
  });

  Map<String, dynamic> toSupabaseJson() => <String, dynamic>{
        'id': id,
        'institution_id': institutionId,
        'name': name,
        'start_date': startDateIso,
        'end_date': endDateIso,
        'is_current': isCurrent,
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': null,
      };
}

class AcademicTermEntity {
  final String id;
  final String institutionId;
  final String academicYearId;
  final String name;
  final int termOrder;
  final String? startDateIso;
  final String? endDateIso;
  final bool isCurrent;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;

  const AcademicTermEntity({
    required this.id,
    required this.institutionId,
    required this.academicYearId,
    required this.name,
    this.termOrder = 1,
    this.startDateIso,
    this.endDateIso,
    this.isCurrent = false,
    required this.createdAtUtc,
    required this.updatedAtUtc,
  });

  Map<String, dynamic> toSupabaseJson() => <String, dynamic>{
        'id': id,
        'institution_id': institutionId,
        'academic_year_id': academicYearId,
        'name': name,
        'term_order': termOrder,
        'start_date': startDateIso,
        'end_date': endDateIso,
        'is_current': isCurrent,
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': null,
      };
}

/// Hierarchical Educational Structure node: `stage` -> `level` -> `class` -> `section`.
class AcademicUnitEntity {
  final String id;
  final String institutionId;
  final String? academicYearId;
  final String? parentId;
  final String? code;
  final String name;
  final String unitLevel; // stage | level | class | section
  final int displayOrder;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;

  const AcademicUnitEntity({
    required this.id,
    required this.institutionId,
    this.academicYearId,
    this.parentId,
    this.code,
    required this.name,
    this.unitLevel = 'class',
    this.displayOrder = 0,
    required this.createdAtUtc,
    required this.updatedAtUtc,
  });

  String get levelLabelAr => switch (unitLevel) {
        'stage' => 'مرحلة تعليمية',
        'level' => 'صف / مستوى',
        'class' => 'فصل دراسي',
        'section' => 'شعبة',
        _ => unitLevel,
      };

  Map<String, dynamic> toSupabaseJson() => <String, dynamic>{
        'id': id,
        'institution_id': institutionId,
        'academic_year_id': academicYearId,
        'parent_id': parentId,
        'code': code,
        'name': name,
        'unit_level': unitLevel,
        'display_order': displayOrder,
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': null,
      };
}

class SubjectEntity {
  final String id;
  final String institutionId;
  final String? stageUnitId;
  final String code;
  final String name;
  final String? nameEn;
  final bool isActive;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;

  const SubjectEntity({
    required this.id,
    required this.institutionId,
    this.stageUnitId,
    required this.code,
    required this.name,
    this.nameEn,
    this.isActive = true,
    required this.createdAtUtc,
    required this.updatedAtUtc,
  });

  Map<String, dynamic> toSupabaseJson() => <String, dynamic>{
        'id': id,
        'institution_id': institutionId,
        'stage_unit_id': stageUnitId,
        'code': code,
        'name': name,
        'name_en': nameEn,
        'is_active': isActive,
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': null,
      };
}

/// One row in a hierarchy import workbook; each non-empty level creates or reuses a child node.
class AcademicStructureImportDraft {
  final int sourceRow;
  final String? stageName;
  final String? levelName;
  final String? className;
  final String? sectionName;
  final String? validationError;

  const AcademicStructureImportDraft({
    this.sourceRow = 0,
    this.stageName,
    this.levelName,
    this.className,
    this.sectionName,
    this.validationError,
  });
}

/// One row in a subject directory import workbook.
class SubjectImportDraft {
  final int sourceRow;
  final String code;
  final String name;
  final String? nameEn;
  final String? stageName;
  final String? validationError;

  const SubjectImportDraft({
    this.sourceRow = 0,
    required this.code,
    required this.name,
    this.nameEn,
    this.stageName,
    this.validationError,
  });
}

class GuardianEntity {
  final String id;
  final String institutionId;
  final String? userId;
  final String fullName;
  final String? phone;
  final String? email;
  final bool isActive;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;

  const GuardianEntity({
    required this.id,
    required this.institutionId,
    this.userId,
    required this.fullName,
    this.phone,
    this.email,
    this.isActive = true,
    required this.createdAtUtc,
    required this.updatedAtUtc,
  });

  Map<String, dynamic> toSupabaseJson() => <String, dynamic>{
        'id': id,
        'institution_id': institutionId,
        'user_id': userId,
        'full_name': fullName,
        'phone': phone,
        'email': email,
        'is_active': isActive,
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': null,
      };
}

class StudentGuardianLinkEntity {
  final String id;
  final String institutionId;
  final String studentId;
  final String guardianId;
  final String relationshipType; // father | mother | parent | legal_guardian | other
  final bool canViewResults;
  final bool canViewSchedule;
  final bool canReceiveAnnouncements;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;

  const StudentGuardianLinkEntity({
    required this.id,
    required this.institutionId,
    required this.studentId,
    required this.guardianId,
    this.relationshipType = 'parent',
    this.canViewResults = true,
    this.canViewSchedule = true,
    this.canReceiveAnnouncements = true,
    required this.createdAtUtc,
    required this.updatedAtUtc,
  });

  Map<String, dynamic> toSupabaseJson() => <String, dynamic>{
        'id': id,
        'institution_id': institutionId,
        'student_id': studentId,
        'guardian_id': guardianId,
        'relationship_type': relationshipType,
        'can_view_results': canViewResults,
        'can_view_schedule': canViewSchedule,
        'can_receive_announcements': canReceiveAnnouncements,
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': null,
      };
}

class TeacherAssignmentEntity {
  final String id;
  final String institutionId;
  final String teacherId;
  final String subjectId;
  final String academicUnitId;
  final String academicYearId;
  final String? termId;
  final bool isActive;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;

  const TeacherAssignmentEntity({
    required this.id,
    required this.institutionId,
    required this.teacherId,
    required this.subjectId,
    required this.academicUnitId,
    required this.academicYearId,
    this.termId,
    this.isActive = true,
    required this.createdAtUtc,
    required this.updatedAtUtc,
  });

  Map<String, dynamic> toSupabaseJson() => <String, dynamic>{
        'id': id,
        'institution_id': institutionId,
        'teacher_id': teacherId,
        'subject_id': subjectId,
        'academic_unit_id': academicUnitId,
        'academic_year_id': academicYearId,
        'term_id': termId,
        'is_active': isActive,
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': null,
      };
}

class AnnouncementEntity {
  final String id;
  final String institutionId;
  final String? targetAcademicUnitId;
  final String audience; // all | students_guardians | teachers | staff
  final String title;
  final String body;
  final bool isPublished;
  final DateTime publishedAtUtc;
  final String? createdBy;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;

  const AnnouncementEntity({
    required this.id,
    required this.institutionId,
    this.targetAcademicUnitId,
    this.audience = 'all',
    required this.title,
    required this.body,
    this.isPublished = true,
    required this.publishedAtUtc,
    this.createdBy,
    required this.createdAtUtc,
    required this.updatedAtUtc,
  });

  Map<String, dynamic> toSupabaseJson() => <String, dynamic>{
        'id': id,
        'institution_id': institutionId,
        'target_academic_unit_id': targetAcademicUnitId,
        'audience': audience,
        'title': title,
        'body': body,
        'is_published': isPublished,
        'published_at': publishedAtUtc.toUtc().toIso8601String(),
        'created_by': createdBy,
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': null,
      };
}

class AuditLogEntity {
  final String id;
  final String? institutionId;
  final String? actorUserId;
  final String actorRole;
  final String action;
  final String entityType;
  final String? entityId;
  final String? reason;
  final String metadataJson;
  final DateTime createdAtUtc;

  const AuditLogEntity({
    required this.id,
    this.institutionId,
    this.actorUserId,
    required this.actorRole,
    required this.action,
    required this.entityType,
    this.entityId,
    this.reason,
    this.metadataJson = '{}',
    required this.createdAtUtc,
  });
}
