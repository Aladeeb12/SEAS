import 'dart:convert';

/// Universal system roles connecting Institution Admin, Teaching/Training Staff, and Learners/Guardians.
enum AppRole {
  admin('admin', 'مدير النظام / مسؤول المؤسسة'),
  teacher('teacher', 'المعلّم / المدرّب'),
  grader('grader', 'مصحّح / مراقب اختبارات'),
  student('student', 'المتعلّم / الطالب (عرض النتائج فقط)'),
  guardian('guardian', 'ولي الأمر / المتابع (عرض النتائج فقط)');

  final String wireValue;
  final String labelAr;

  const AppRole(this.wireValue, this.labelAr);

  bool get isReadOnlyPortal => this == AppRole.student || this == AppRole.guardian;
  bool get isStaff => !isReadOnlyPortal;

  static AppRole fromWire(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final role in values) {
      if (role.wireValue == normalized) return role;
    }
    return AppRole.teacher;
  }
}

/// Granular per-user permissions controlled dynamically by the Institution Admin.
class UserPermissions {
  final bool manageLearners;
  final bool manageQuestionBank;
  final bool manageExams;
  final bool gradeSheets;
  final bool manualOverride;
  final bool viewReports;
  final bool exportReports;
  final bool manageInstitution;

  const UserPermissions({
    required this.manageLearners,
    required this.manageQuestionBank,
    required this.manageExams,
    required this.gradeSheets,
    required this.manualOverride,
    required this.viewReports,
    required this.exportReports,
    required this.manageInstitution,
  });

  /// Strict zero-write permissions enforced on Learner / Guardian read-only accounts.
  static const UserPermissions readOnlyPortal = UserPermissions(
    manageLearners: false,
    manageQuestionBank: false,
    manageExams: false,
    gradeSheets: false,
    manualOverride: false,
    viewReports: false,
    exportReports: false,
    manageInstitution: false,
  );

  static const UserPermissions fullAdmin = UserPermissions(
    manageLearners: true,
    manageQuestionBank: true,
    manageExams: true,
    gradeSheets: true,
    manualOverride: true,
    viewReports: true,
    exportReports: true,
    manageInstitution: true,
  );

  static UserPermissions defaultsForRole(AppRole role) => switch (role) {
        AppRole.admin => fullAdmin,
        AppRole.teacher => const UserPermissions(
            manageLearners: true,
            manageQuestionBank: true,
            manageExams: true,
            gradeSheets: true,
            manualOverride: true,
            viewReports: true,
            exportReports: true,
            manageInstitution: false,
          ),
        AppRole.grader => const UserPermissions(
            manageLearners: false,
            manageQuestionBank: false,
            manageExams: false,
            gradeSheets: true,
            manualOverride: true,
            viewReports: true,
            exportReports: false,
            manageInstitution: false,
          ),
        AppRole.student || AppRole.guardian => readOnlyPortal,
      };

  factory UserPermissions.fromJsonMap(Map<String, dynamic> map, {required AppRole role}) {
    if (role.isReadOnlyPortal) return readOnlyPortal;
    final defaults = defaultsForRole(role);
    bool flag(String key, bool fallback) => map[key] is bool ? map[key] as bool : fallback;

    return UserPermissions(
      manageLearners: flag('manage_learners', defaults.manageLearners),
      manageQuestionBank: flag('manage_question_bank', defaults.manageQuestionBank),
      manageExams: flag('manage_exams', defaults.manageExams),
      gradeSheets: flag('grade_sheets', defaults.gradeSheets),
      manualOverride: flag('manual_override', defaults.manualOverride),
      viewReports: flag('view_reports', defaults.viewReports),
      exportReports: flag('export_reports', defaults.exportReports),
      manageInstitution: flag('manage_institution', defaults.manageInstitution),
    );
  }

  factory UserPermissions.fromJsonString(String rawJson, {required AppRole role}) {
    if (role.isReadOnlyPortal) return readOnlyPortal;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is Map<String, dynamic>) {
        return UserPermissions.fromJsonMap(decoded, role: role);
      }
    } catch (_) {
      // Fallback to role defaults if JSON is empty or malformed
    }
    return defaultsForRole(role);
  }

  Map<String, dynamic> toJson() => {
        'manage_learners': manageLearners,
        'manage_question_bank': manageQuestionBank,
        'manage_exams': manageExams,
        'grade_sheets': gradeSheets,
        'manual_override': manualOverride,
        'view_reports': viewReports,
        'export_reports': exportReports,
        'manage_institution': manageInstitution,
      };

  String toJsonString() => jsonEncode(toJson());

  UserPermissions copyWith({
    bool? manageLearners,
    bool? manageQuestionBank,
    bool? manageExams,
    bool? gradeSheets,
    bool? manualOverride,
    bool? viewReports,
    bool? exportReports,
    bool? manageInstitution,
  }) {
    return UserPermissions(
      manageLearners: manageLearners ?? this.manageLearners,
      manageQuestionBank: manageQuestionBank ?? this.manageQuestionBank,
      manageExams: manageExams ?? this.manageExams,
      gradeSheets: gradeSheets ?? this.gradeSheets,
      manualOverride: manualOverride ?? this.manualOverride,
      viewReports: viewReports ?? this.viewReports,
      exportReports: exportReports ?? this.exportReports,
      manageInstitution: manageInstitution ?? this.manageInstitution,
    );
  }
}
