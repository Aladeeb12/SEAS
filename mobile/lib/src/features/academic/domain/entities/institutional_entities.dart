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
        'stage' => 'مرحلة دراسية',
        'level' => 'صف دراسي',
        'class' => 'صف دراسي',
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

  /// Returns all explicitly linked Stage/Grade UUIDs (supports single UUID or comma-separated list).
  List<String> get linkedUnitIds {
    final raw = stageUnitId?.trim();
    if (raw == null || raw.isEmpty) return const <String>[];
    return raw
        .split(',')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList();
  }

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

/// Canonical educational hierarchy sorter & scope resolver across **SEAS OMR**.
///
/// Guarantees logical school progression everywhere (`Stage: KG -> Primary -> Prep -> Secondary`,
/// `Grades: 1 -> 2 -> ... -> 12`, `Sections: أ -> ب -> ج -> د`) regardless of creation order or
/// Arabic alphabetical order, and provides strict teacher unit-expansion & grade-subject matching.
class AcademicUnitSorter {
  const AcademicUnitSorter._();

  static String normalizeArabic(String input) {
    return input
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\u064B-\u065F\u0670\u0640]'), '')
        .replaceAll(RegExp(r'[أإآٱ]'), 'ا')
        .replaceAll('ة', 'ه')
        .replaceAll('ى', 'ي')
        .replaceAll('ؤ', 'و')
        .replaceAll('ئ', 'ي');
  }

  static int stageRank(String rawName) {
    final n = normalizeArabic(rawName);
    if (n.contains('روضه') || n.contains('تمهيد') || n.contains('kg') || n.contains('kinder')) {
      return 0;
    }
    if (n.contains('ابتداي') || n.contains('ابتدائ') || n.contains('اساسي') || n.contains('primary') || n.contains('element')) {
      return 1;
    }
    if (n.contains('اعداد') || n.contains('متوسط') || n.contains('prep') || n.contains('middle')) {
      return 2;
    }
    if (n.contains('ثانو') || n.contains('second') || n.contains('high')) {
      return 3;
    }
    if (n.contains('معهد') || n.contains('دبلوم') || n.contains('جامع') || n.contains('instit')) {
      return 4;
    }
    return 9;
  }

  static int gradeRank(String rawName, {int fallbackOrder = 999}) {
    final n = normalizeArabic(rawName);

    // 1. Explicit secondary ordinals (Grades 10..12)
    if (n.contains('ثانو')) {
      if (n.contains('ثالث') || RegExp(r'(^|\D)12(\D|$)').hasMatch(n)) return 12;
      if (n.contains('ثاني') || RegExp(r'(^|\D)11(\D|$)').hasMatch(n)) return 11;
      if (n.contains('اول') || n.contains('عاشر') || RegExp(r'(^|\D)10(\D|$)').hasMatch(n)) return 10;
    }

    // 2. Explicit preparatory / middle ordinals (Grades 7..9)
    if (n.contains('اعداد') || n.contains('متوسط')) {
      if (n.contains('تاسع') || n.contains('ثالث') || RegExp(r'(^|\D)9(\D|$)').hasMatch(n)) return 9;
      if (n.contains('ثامن') || n.contains('ثاني') || RegExp(r'(^|\D)8(\D|$)').hasMatch(n)) return 8;
      if (n.contains('سابع') || n.contains('اول') || RegExp(r'(^|\D)7(\D|$)').hasMatch(n)) return 7;
    }

    // 3. Compound ordinals 11 & 12 MUST be checked before 1 & 2!
    if (n.contains('ثاني عشر') || n.contains('الثاني عشر') || RegExp(r'(^|\D)12(\D|$)').hasMatch(n)) {
      return 12;
    }
    if (n.contains('حادي عشر') || n.contains('احد عشر') || RegExp(r'(^|\D)11(\D|$)').hasMatch(n)) {
      return 11;
    }
    if (n.contains('عاشر') || RegExp(r'(^|\D)10(\D|$)').hasMatch(n)) return 10;
    if (n.contains('تاسع') || RegExp(r'(^|\D)9(\D|$)').hasMatch(n)) return 9;
    if (n.contains('ثامن') || RegExp(r'(^|\D)8(\D|$)').hasMatch(n)) return 8;
    if (n.contains('سابع') || RegExp(r'(^|\D)7(\D|$)').hasMatch(n)) return 7;
    if (n.contains('سادس') || RegExp(r'(^|\D)6(\D|$)').hasMatch(n)) return 6;
    if (n.contains('خامس') || RegExp(r'(^|\D)5(\D|$)').hasMatch(n)) return 5;
    if (n.contains('رابع') || RegExp(r'(^|\D)4(\D|$)').hasMatch(n)) return 4;
    if (n.contains('ثالث') || RegExp(r'(^|\D)3(\D|$)').hasMatch(n)) return 3;
    if (n.contains('ثاني') || RegExp(r'(^|\D)2(\D|$)').hasMatch(n)) return 2;
    if (n.contains('اول') || RegExp(r'(^|\D)1(\D|$)').hasMatch(n)) return 1;
    if (n.contains('تمهيد') || n.contains('روضه')) return 0;

    return fallbackOrder > 0 ? 100 + fallbackOrder : 999;
  }

  static int sectionRank(String rawName, {int fallbackOrder = 999}) {
    final n = normalizeArabic(rawName);
    String token = n;
    final secMatch = RegExp(r'(?:شعبه|section|فصل)\s*([ا-يa-z0-9]+)').firstMatch(n);
    if (secMatch != null) {
      token = secMatch.group(1)!;
    } else if (n.contains('-')) {
      token = n.split('-').last.trim();
    } else {
      final parts = n.split(RegExp(r'\s+'));
      if (parts.isNotEmpty) token = parts.last.trim();
    }

    const arLetters = <String, int>{
      'ا': 1,
      'ب': 2,
      'ج': 3,
      'د': 4,
      'ه': 5,
      'و': 6,
      'ز': 7,
      'ح': 8,
      'ط': 9,
      'ي': 10,
      'a': 1,
      'b': 2,
      'c': 3,
      'd': 4,
      'e': 5,
      'f': 6,
    };
    if (arLetters.containsKey(token)) return arLetters[token]!;
    final parsedNum = int.tryParse(token);
    if (parsedNum != null) return parsedNum;
    return fallbackOrder > 0 ? 100 + fallbackOrder : 999;
  }

  /// Returns units ordered canonically:
  /// 1. Stages (`ابتدائية -> إعدادية -> ثانوية`)
  /// 2. Each Grade (`1 -> 2 -> ... -> 12`) immediately followed by its ordered Sections (`أ -> ب -> ج`)
  /// 3. Any orphan Sections ordered cleanly at the end.
  static List<AcademicUnitEntity> sortUnits(List<AcademicUnitEntity> units) {
    if (units.length <= 1) return List<AcademicUnitEntity>.from(units);
    final byId = <String, AcademicUnitEntity>{for (final u in units) u.id: u};

    final stages = units.where((u) => u.unitLevel == 'stage').toList()
      ..sort((a, b) {
        final c1 = stageRank(a.name).compareTo(stageRank(b.name));
        if (c1 != 0) return c1;
        final c2 = a.displayOrder.compareTo(b.displayOrder);
        return c2 != 0 ? c2 : a.name.compareTo(b.name);
      });

    final stageOrderById = <String, int>{
      for (var i = 0; i < stages.length; i++) stages[i].id: i,
    };

    int resolveStageIndex(AcademicUnitEntity u) {
      if (u.parentId != null && stageOrderById.containsKey(u.parentId)) {
        return stageOrderById[u.parentId!]!;
      }
      final parent = u.parentId != null ? byId[u.parentId!] : null;
      if (parent != null && parent.parentId != null && stageOrderById.containsKey(parent.parentId)) {
        return stageOrderById[parent.parentId!]!;
      }
      return stageRank(u.name);
    }

    final grades = units.where((u) => u.unitLevel == 'class' || u.unitLevel == 'level').toList()
      ..sort((a, b) {
        final g1 = gradeRank(a.name, fallbackOrder: a.displayOrder);
        final g2 = gradeRank(b.name, fallbackOrder: b.displayOrder);
        // Primary sort by true numerical grade 1..12, with stage index as tiebreaker
        final s1 = resolveStageIndex(a).compareTo(resolveStageIndex(b));
        if (s1 != 0 && (g1 >= 100 || g2 >= 100)) return s1;
        final cg = g1.compareTo(g2);
        if (cg != 0) return cg;
        if (s1 != 0) return s1;
        final cd = a.displayOrder.compareTo(b.displayOrder);
        return cd != 0 ? cd : a.name.compareTo(b.name);
      });

    final sections = units.where((u) => u.unitLevel == 'section').toList();
    final sectionsByParent = <String, List<AcademicUnitEntity>>{};
    final gradeIds = grades.map((g) => g.id).toSet();
    final orphanSections = <AcademicUnitEntity>[];

    for (final sec in sections) {
      if (sec.parentId != null && gradeIds.contains(sec.parentId)) {
        sectionsByParent.putIfAbsent(sec.parentId!, () => <AcademicUnitEntity>[]).add(sec);
      } else {
        orphanSections.add(sec);
      }
    }

    int compareSections(AcademicUnitEntity a, AcademicUnitEntity b) {
      final g1 = gradeRank(a.name, fallbackOrder: 0);
      final g2 = gradeRank(b.name, fallbackOrder: 0);
      if (g1 != g2 && g1 < 100 && g2 < 100) return g1.compareTo(g2);
      final r1 = sectionRank(a.name, fallbackOrder: a.displayOrder);
      final r2 = sectionRank(b.name, fallbackOrder: b.displayOrder);
      final cr = r1.compareTo(r2);
      if (cr != 0) return cr;
      final cd = a.displayOrder.compareTo(b.displayOrder);
      return cd != 0 ? cd : a.name.compareTo(b.name);
    }

    for (final list in sectionsByParent.values) {
      list.sort(compareSections);
    }
    orphanSections.sort(compareSections);

    final others = units
        .where(
          (u) =>
              u.unitLevel != 'stage' &&
              u.unitLevel != 'class' &&
              u.unitLevel != 'level' &&
              u.unitLevel != 'section',
        )
        .toList();

    return <AcademicUnitEntity>[
      ...stages,
      for (final g in grades) ...[
        g,
        ...?sectionsByParent[g.id],
      ],
      ...orphanSections,
      ...others,
    ];
  }

  /// Expands a teacher's directly assigned `academicUnitId`s:
  /// - A Section assignment stays strictly scoped to that Section (plus parent Grade lookup when needed).
  /// - A Grade (`class`/`level`) assignment automatically covers its child Sections.
  /// - A Stage assignment covers its child Grades and Sections.
  static Set<String> expandAssignedUnitIds({
    required Iterable<String> directUnitIds,
    required List<AcademicUnitEntity> allUnits,
  }) {
    final expanded = <String>{...directUnitIds};
    if (expanded.isEmpty) return expanded;

    // Expand stage -> child grades
    for (final u in allUnits) {
      if ((u.unitLevel == 'class' || u.unitLevel == 'level') &&
          u.parentId != null &&
          expanded.contains(u.parentId)) {
        expanded.add(u.id);
      }
    }
    // Expand grade -> child sections
    for (final u in allUnits) {
      if (u.unitLevel == 'section' && u.parentId != null && expanded.contains(u.parentId)) {
        expanded.add(u.id);
      }
    }
    return expanded;
  }

  /// Checks whether an assignment on `assignedUnitId` applies to `targetUnitId`
  /// (exact match OR `assignedUnitId` is an ancestor Grade/Stage of `targetUnitId`).
  static bool assignmentCoversUnit({
    required String assignedUnitId,
    required String targetUnitId,
    required Map<String, AcademicUnitEntity> unitById,
  }) {
    if (assignedUnitId == targetUnitId) return true;
    var current = unitById[targetUnitId];
    var hops = 0;
    while (current?.parentId != null && hops < 4) {
      if (current!.parentId == assignedUnitId) return true;
      current = unitById[current.parentId!];
      hops++;
    }
    return false;
  }

  /// Resolves active subjects applicable to `unitId` (Section, Grade, or Stage),
  /// deduplicating subjects that share the same normalized name (preferring the most
  /// specific Grade-level subject over Stage-level or General subjects).
  static List<SubjectEntity> subjectsForUnit({
    required String? unitId,
    required List<AcademicUnitEntity> allUnits,
    required List<SubjectEntity> allSubjects,
    bool deduplicateByName = true,
  }) {
    final active = allSubjects.where((s) => s.isActive).toList();
    if (unitId == null || unitId.isEmpty) {
      if (!deduplicateByName) return active;
      final seen = <String>{};
      return [
        for (final sb in active)
          if (seen.add(normalizeArabic(sb.name))) sb,
      ];
    }

    final byId = <String, AcademicUnitEntity>{for (final u in allUnits) u.id: u};
    final lineage = <String>[];
    String? cursor = unitId;
    var guard = 0;
    while (cursor != null && guard < 4) {
      lineage.add(cursor);
      cursor = byId[cursor]?.parentId;
      guard++;
    }

    int specificity(SubjectEntity sb) {
      final ids = sb.linkedUnitIds;
      if (ids.isEmpty) return 99;
      var best = -1;
      for (final linkedId in ids) {
        final idx = lineage.indexOf(linkedId);
        if (idx >= 0 && (best == -1 || idx < best)) {
          best = idx;
        }
      }
      return best;
    }

    final matching = active.where((sb) => specificity(sb) >= 0).toList()
      ..sort((a, b) {
        final c = specificity(a).compareTo(specificity(b));
        return c != 0 ? c : a.name.compareTo(b.name);
      });

    if (!deduplicateByName) return matching;
    final seenNames = <String>{};
    return <SubjectEntity>[
      for (final sb in matching)
        if (seenNames.add(normalizeArabic(sb.name))) sb,
    ];
  }
}
