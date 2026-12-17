import 'dart:convert';

/// Exact 6 Commercial RBAC Roles aligned 1:1 with Supabase `public.users.role` (Phase 2 Rev 5).
///
/// 1. `platform_admin` — System Administrator / Platform Owner (Multi-Tenant SaaS)
/// 2. `institution_admin` — Institution Director / Administrator
/// 3. `teacher` — Subject & Class Teacher (scoped via `teacher_assignments`)
/// 4. `exam_officer` — Examiner / Examination Officer (separated OMR scan/review permissions)
/// 5. `student` — Student (Unified Student & Guardian read-only experience)
/// 6. `guardian` — Guardian (Unified Student & Guardian multi-student experience)
enum AppRole {
  platformAdmin('platform_admin', 'مدير المنصة', 'Platform Administrator'),
  institutionAdmin('institution_admin', 'مدير المؤسسة', 'Institution Administrator'),
  teacher('teacher', 'المعلّم', 'Teacher'),
  examOfficer('exam_officer', 'مسؤول الاختبارات / المصحّح', 'Examination Officer'),
  student('student', 'الطالب', 'Student'),
  guardian('guardian', 'ولي الأمر', 'Guardian');

  final String wireValue;
  final String labelAr;
  final String labelEn;

  const AppRole(this.wireValue, this.labelAr, this.labelEn);

  bool get isPlatformAdmin => this == AppRole.platformAdmin;
  bool get isInstitutionAdmin => this == AppRole.institutionAdmin;
  bool get isAdmin => isPlatformAdmin || isInstitutionAdmin;
  bool get isStudentOrGuardian => this == AppRole.student || this == AppRole.guardian;
  bool get isStaff => !isStudentOrGuardian;

  /// Institutional roles manageable by an Institution Administrator.
  static const List<AppRole> institutionManageableRoles = <AppRole>[
    AppRole.institutionAdmin,
    AppRole.teacher,
    AppRole.examOfficer,
    AppRole.student,
    AppRole.guardian,
  ];

  static AppRole fromWire(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    // Backward-compatible mapping for pre-Rev5 local cache values if any exist
    if (normalized == 'admin') return AppRole.institutionAdmin;
    if (normalized == 'grader') return AppRole.examOfficer;
    for (final role in values) {
      if (role.wireValue == normalized) return role;
    }
    return AppRole.teacher;
  }
}

/// Granular per-user permissions enforcing strict separation between:
/// - Institutional structure & student/guardian management
/// - Question bank & exam creation
/// - OMR scanning (`omr.scan`), manual review (`omr.review`), and essay grading (`essay.grade`)
/// - Result approval (`results.approve`) and publishing (`results.publish`)
class UserPermissions {
  final bool manageAcademicStructure;
  final bool manageStudents;
  final bool manageTeachers;
  final bool manageQuestionBank;
  final bool manageExams;
  final bool omrScan;
  final bool omrReview;
  final bool essayGrade;
  final bool resultsApprove;
  final bool resultsPublish;
  final bool viewReports;
  final bool exportReports;
  final bool manageInstitution;

  const UserPermissions({
    required this.manageAcademicStructure,
    required this.manageStudents,
    required this.manageTeachers,
    required this.manageQuestionBank,
    required this.manageExams,
    required this.omrScan,
    required this.omrReview,
    required this.essayGrade,
    required this.resultsApprove,
    required this.resultsPublish,
    required this.viewReports,
    required this.exportReports,
    required this.manageInstitution,
  });

  /// Strict zero-write permissions enforced on Student & Guardian accounts.
  static const UserPermissions readOnlyPortal = UserPermissions(
    manageAcademicStructure: false,
    manageStudents: false,
    manageTeachers: false,
    manageQuestionBank: false,
    manageExams: false,
    omrScan: false,
    omrReview: false,
    essayGrade: false,
    resultsApprove: false,
    resultsPublish: false,
    viewReports: false,
    exportReports: false,
    manageInstitution: false,
  );

  static const UserPermissions fullAdmin = UserPermissions(
    manageAcademicStructure: true,
    manageStudents: true,
    manageTeachers: true,
    manageQuestionBank: true,
    manageExams: true,
    omrScan: true,
    omrReview: true,
    essayGrade: true,
    resultsApprove: true,
    resultsPublish: true,
    viewReports: true,
    exportReports: true,
    manageInstitution: true,
  );

  static UserPermissions defaultsForRole(AppRole role) => switch (role) {
        AppRole.platformAdmin || AppRole.institutionAdmin => fullAdmin,
        AppRole.teacher => const UserPermissions(
            manageAcademicStructure: false,
            manageStudents: false,
            manageTeachers: false,
            manageQuestionBank: true,
            manageExams: true,
            omrScan: true,
            omrReview: true,
            essayGrade: true,
            resultsApprove: false,
            resultsPublish: false,
            viewReports: true,
            exportReports: true,
            manageInstitution: false,
          ),
        AppRole.examOfficer => const UserPermissions(
            manageAcademicStructure: false,
            manageStudents: false,
            manageTeachers: false,
            manageQuestionBank: false,
            manageExams: false,
            omrScan: true,
            omrReview: true,
            essayGrade: false,
            resultsApprove: false,
            resultsPublish: false,
            viewReports: true,
            exportReports: false,
            manageInstitution: false,
          ),
        AppRole.student || AppRole.guardian => readOnlyPortal,
      };

  factory UserPermissions.fromJsonMap(Map<String, dynamic> map, {required AppRole role}) {
    if (role.isStudentOrGuardian) return readOnlyPortal;
    if (role.isAdmin) return fullAdmin;
    final defaults = defaultsForRole(role);
    bool flag(String key, bool fallback, {String? legacyKey}) {
      if (map[key] is bool) return map[key] as bool;
      if (legacyKey != null && map[legacyKey] is bool) return map[legacyKey] as bool;
      return fallback;
    }

    return UserPermissions(
      manageAcademicStructure: flag('manage_academic_structure', defaults.manageAcademicStructure),
      manageStudents: flag('manage_students', defaults.manageStudents),
      manageTeachers: flag('manage_teachers', defaults.manageTeachers),
      manageQuestionBank: flag('manage_question_bank', defaults.manageQuestionBank),
      manageExams: flag('manage_exams', defaults.manageExams),
      omrScan: flag('omr.scan', defaults.omrScan, legacyKey: 'grade_sheets'),
      omrReview: flag('omr.review', defaults.omrReview, legacyKey: 'manual_override'),
      essayGrade: flag('essay.grade', defaults.essayGrade),
      resultsApprove: flag('results.approve', defaults.resultsApprove),
      resultsPublish: flag('results.publish', defaults.resultsPublish),
      viewReports: flag('view_reports', defaults.viewReports),
      exportReports: flag('export_reports', defaults.exportReports),
      manageInstitution: flag('manage_institution', defaults.manageInstitution),
    );
  }

  factory UserPermissions.fromJsonString(String rawJson, {required AppRole role}) {
    if (role.isStudentOrGuardian) return readOnlyPortal;
    if (role.isAdmin) return fullAdmin;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is Map<String, dynamic>) {
        return UserPermissions.fromJsonMap(decoded, role: role);
      }
    } catch (_) {}
    return defaultsForRole(role);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'manage_academic_structure': manageAcademicStructure,
        'manage_students': manageStudents,
        'manage_teachers': manageTeachers,
        'manage_question_bank': manageQuestionBank,
        'manage_exams': manageExams,
        'omr.scan': omrScan,
        'omr.review': omrReview,
        'essay.grade': essayGrade,
        'results.approve': resultsApprove,
        'results.publish': resultsPublish,
        'view_reports': viewReports,
        'export_reports': exportReports,
        'manage_institution': manageInstitution,
      };

  String toJsonString() => jsonEncode(toJson());

  UserPermissions copyWith({
    bool? manageAcademicStructure,
    bool? manageStudents,
    bool? manageTeachers,
    bool? manageQuestionBank,
    bool? manageExams,
    bool? omrScan,
    bool? omrReview,
    bool? essayGrade,
    bool? resultsApprove,
    bool? resultsPublish,
    bool? viewReports,
    bool? exportReports,
    bool? manageInstitution,
  }) {
    return UserPermissions(
      manageAcademicStructure: manageAcademicStructure ?? this.manageAcademicStructure,
      manageStudents: manageStudents ?? this.manageStudents,
      manageTeachers: manageTeachers ?? this.manageTeachers,
      manageQuestionBank: manageQuestionBank ?? this.manageQuestionBank,
      manageExams: manageExams ?? this.manageExams,
      omrScan: omrScan ?? this.omrScan,
      omrReview: omrReview ?? this.omrReview,
      essayGrade: essayGrade ?? this.essayGrade,
      resultsApprove: resultsApprove ?? this.resultsApprove,
      resultsPublish: resultsPublish ?? this.resultsPublish,
      viewReports: viewReports ?? this.viewReports,
      exportReports: exportReports ?? this.exportReports,
      manageInstitution: manageInstitution ?? this.manageInstitution,
    );
  }
}
