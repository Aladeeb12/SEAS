import 'dart:convert';

/// Canonical 15 Commercial RBAC Roles aligned 1:1 with Stage A + Pilot SQL (`public.roles`):
/// - 4 Platform Roles: `platform_super_admin`, `platform_ops_admin`, `billing_manager`, `support_agent`
/// - 11 Institution Roles:
///   - Tier 1 Admin (2): `institution_owner`, `institution_admin`
///   - Tier 2 Staff (7): `academic_manager`, `exam_manager`, `results_approver`,
///     `answer_reviewer`, `accountant`, `omr_operator`, `teacher`
///   - Tier 3 Portal (2): `guardian`, `student`
enum AppRole {
  // 4 Platform Central Roles
  platformSuperAdmin('platform_super_admin', 'المشرف الأعلى للمنصة', 'Platform Super Admin', 'platform'),
  platformOpsAdmin('platform_ops_admin', 'مدير عمليات المنصة', 'Platform Ops Admin', 'platform'),
  billingManager('billing_manager', 'مدير الاشتراكات والفوترة', 'Billing Manager', 'platform'),
  supportAgent('support_agent', 'مسؤول الدعم الفني', 'Support Agent', 'platform'),

  // 11 Institution Roles
  institutionOwner('institution_owner', 'مالك المؤسسة', 'Institution Owner', 'institution'),
  institutionAdmin('institution_admin', 'مدير المؤسسة', 'Institution Admin', 'institution'),
  academicManager('academic_manager', 'المدير الأكاديمي', 'Academic Manager', 'institution'),
  examManager('exam_manager', 'مدير الاختبارات', 'Exam Manager', 'institution'),
  resultsApprover('results_approver', 'معتمد النتائج', 'Results Approver', 'institution'),
  answerReviewer('answer_reviewer', 'مراجع الإجابات', 'Answer Reviewer', 'institution'),
  accountant('accountant', 'محاسب المدرسة', 'School Accountant', 'institution'),
  omrOperator('omr_operator', 'مشغّل التصحيح البصري', 'OMR Operator', 'institution'),
  teacher('teacher', 'المعلّم', 'Teacher', 'institution'),
  guardian('guardian', 'ولي الأمر', 'Guardian', 'institution'),
  student('student', 'الطالب', 'Student', 'institution');

  /// Backward-compatible aliases for Phase 3 callers & tests.
  static const AppRole platformAdmin = AppRole.platformSuperAdmin;
  static const AppRole examOfficer = AppRole.omrOperator;

  final String wireValue;
  final String labelAr;
  final String labelEn;
  final String scope;

  const AppRole(this.wireValue, this.labelAr, this.labelEn, this.scope);

  bool get isPlatformRole => scope == 'platform';
  bool get isPlatformAdmin => this == AppRole.platformSuperAdmin;
  bool get isInstitutionAdmin =>
      this == AppRole.institutionOwner || this == AppRole.institutionAdmin;
  bool get isAdmin => isPlatformAdmin || isInstitutionAdmin;
  bool get isAccountant => this == AppRole.accountant;
  bool get isStudentOrGuardian => this == AppRole.student || this == AppRole.guardian;
  bool get isStaff => !isStudentOrGuardian && !isPlatformRole;

  /// Institutional roles manageable by an Institution Administrator.
  static const List<AppRole> institutionManageableRoles = <AppRole>[
    AppRole.institutionAdmin,
    AppRole.academicManager,
    AppRole.examManager,
    AppRole.resultsApprover,
    AppRole.answerReviewer,
    AppRole.omrOperator,
    AppRole.teacher,
    AppRole.accountant,
    AppRole.student,
    AppRole.guardian,
  ];

  static AppRole fromWire(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    if (normalized == 'admin') return AppRole.institutionAdmin;
    if (normalized == 'platform_admin') return AppRole.platformSuperAdmin;
    if (normalized == 'grader' || normalized == 'exam_officer') return AppRole.omrOperator;
    for (final role in values) {
      if (role.wireValue == normalized) return role;
    }
    return AppRole.teacher;
  }
}

/// Multi-Role Permission Evaluator matching Stage A + Pilot SQL:
/// `deny` overrides ALWAYS win over `allow` and role grants.
final class RbacEvaluator {
  const RbacEvaluator._();

  static const Map<String, Set<String>> defaultRolePermissionCodes = <String, Set<String>>{
    // 4 Platform Central Roles (aligned with `public.role_permissions`)
    'platform_super_admin': <String>{
      'platform.institutions.create', 'platform.institutions.manage',
      'platform.plans.manage', 'platform.subscriptions.manage',
      'platform.invoices.manage', 'platform.payments.record', 'platform.payments.verify',
      'platform.support.tickets.manage', 'platform.access_grants.request',
      'platform.audit.read', 'platform.settings.manage',
    },
    'platform_ops_admin': <String>{
      'platform.institutions.create', 'platform.institutions.manage',
      'platform.subscriptions.manage', 'platform.support.tickets.manage',
      'platform.access_grants.request', 'platform.audit.read',
    },
    'billing_manager': <String>{
      'platform.plans.manage', 'platform.subscriptions.manage',
      'platform.invoices.manage', 'platform.payments.record', 'platform.payments.verify',
    },
    'support_agent': <String>{
      'platform.support.tickets.manage', 'platform.access_grants.request',
    },
    // 11 Institution Roles (canonical PostgreSQL permission codes!)
    'institution_owner': <String>{
      'institution.settings.manage', 'users.manage', 'audit.tenant.read',
      'academic.structure.manage', 'students.manage', 'teachers.manage',
      'qbank.private.manage', 'qbank.shared.read', 'qbank.shared.submit', 'qbank.shared.approve',
      'exams.unified.manage', 'exams.individual.manage',
      'omr.scan', 'omr.review', 'essay.grade', 'results.approve', 'results.publish',
      'reports.view', 'reports.export',
      'timetable.manage', 'attendance.record', 'attendance.approve',
      'homework.manage', 'homework.grade', 'homework.approve',
      'notes.manage', 'notes.view_sensitive', 'announcements.manage', 'notifications.manage',
      'fees.manage', 'fees.payments.record', 'fees.payments.approve',
      'results.access_policy.manage', 'integrations.whatsapp.manage',
    },
    'institution_admin': <String>{
      'institution.settings.manage', 'users.manage', 'audit.tenant.read',
      'academic.structure.manage', 'students.manage', 'teachers.manage',
      'qbank.private.manage', 'qbank.shared.read', 'qbank.shared.submit', 'qbank.shared.approve',
      'exams.unified.manage', 'exams.individual.manage',
      'omr.scan', 'omr.review', 'essay.grade', 'results.approve', 'results.publish',
      'reports.view', 'reports.export',
      'timetable.manage', 'attendance.record', 'attendance.approve',
      'homework.manage', 'homework.grade', 'homework.approve',
      'notes.manage', 'notes.view_sensitive', 'announcements.manage', 'notifications.manage',
      'fees.manage', 'fees.payments.record', 'fees.payments.approve',
      'results.access_policy.manage', 'integrations.whatsapp.manage',
    },
    'academic_manager': <String>{
      'academic.structure.manage', 'students.manage', 'teachers.manage', 'reports.view',
      'qbank.shared.read', 'qbank.shared.approve',
      'timetable.manage', 'attendance.record', 'attendance.approve', 'homework.manage',
      'notes.manage', 'notes.view_sensitive', 'announcements.manage', 'notifications.manage',
    },
    'exam_manager': <String>{
      'qbank.private.manage', 'qbank.shared.read', 'qbank.shared.submit', 'qbank.shared.approve',
      'exams.unified.manage', 'exams.individual.manage',
      'reports.view', 'reports.export', 'timetable.manage', 'announcements.manage',
    },
    'teacher': <String>{
      'qbank.private.manage', 'qbank.shared.read', 'qbank.shared.submit',
      'exams.individual.manage', 'omr.scan', 'omr.review',
      'essay.grade', 'reports.view', 'attendance.record', 'attendance.approve',
      'homework.manage', 'homework.grade', 'homework.approve', 'notes.manage',
    },
    'omr_operator': <String>{'omr.scan', 'reports.view'},
    'answer_reviewer': <String>{'omr.review', 'essay.grade', 'reports.view'},
    // Strict separation of duties: `results_approver` approves results; `institution_owner/admin` publishes.
    'results_approver': <String>{'results.approve', 'reports.view', 'reports.export'},
    // School Accountant: strictly Tuition Fees + Reports ONLY (ZERO academic grades or result hold!)
    'accountant': <String>{
      'fees.manage', 'fees.payments.record', 'fees.payments.approve', 'reports.view', 'reports.export',
    },
    'student': <String>{},
    'guardian': <String>{},
  };

  /// Computes effective permission codes from active roles + explicit overrides (`deny` beats `allow`).
  static Set<String> computeEffectivePermissions({
    required Iterable<String> activeRoles,
    Iterable<String> allowOverrides = const <String>[],
    Iterable<String> denyOverrides = const <String>[],
  }) {
    final result = <String>{};
    for (final role in activeRoles) {
      result.addAll(defaultRolePermissionCodes[role] ?? const <String>{});
    }
    result.addAll(allowOverrides);
    result.removeAll(denyOverrides);
    return result;
  }
}

/// Granular per-user permissions supporting both Stage A RBAC and Pilot School Operations.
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
  // Pilot Operational & Financial Permissions
  final bool manageTimetable;
  final bool recordAttendance;
  final bool approveAttendance;
  final bool manageHomework;
  final bool gradeHomework;
  final bool approveHomework;
  final bool manageNotes;
  final bool viewSensitiveNotes;
  final bool manageAnnouncements;
  final bool manageNotifications;
  final bool manageFees;
  final bool recordFeePayments;
  final bool approveFeePayments;
  final bool manageResultAccessPolicy;
  final bool manageWhatsapp;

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
    this.manageTimetable = false,
    this.recordAttendance = false,
    this.approveAttendance = false,
    this.manageHomework = false,
    this.gradeHomework = false,
    this.approveHomework = false,
    this.manageNotes = false,
    this.viewSensitiveNotes = false,
    this.manageAnnouncements = false,
    this.manageNotifications = false,
    this.manageFees = false,
    this.recordFeePayments = false,
    this.approveFeePayments = false,
    this.manageResultAccessPolicy = false,
    this.manageWhatsapp = false,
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
    manageTimetable: true,
    recordAttendance: true,
    approveAttendance: true,
    manageHomework: true,
    gradeHomework: true,
    approveHomework: true,
    manageNotes: true,
    viewSensitiveNotes: true,
    manageAnnouncements: true,
    manageNotifications: true,
    manageFees: true,
    recordFeePayments: true,
    approveFeePayments: true,
    manageResultAccessPolicy: true,
    manageWhatsapp: true,
  );

  factory UserPermissions.fromEffectiveCodes(Set<String> codes) {
    bool has(String c) => codes.contains(c);
    return UserPermissions(
      manageAcademicStructure: has('academic.structure.manage'),
      manageStudents: has('students.manage'),
      manageTeachers: has('teachers.manage'),
      manageQuestionBank: has('qbank.private.manage') ||
          has('qbank.shared.submit') ||
          has('qbank.shared.approve') ||
          has('question_bank.manage'),
      manageExams: has('exams.unified.manage') || has('exams.individual.manage'),
      omrScan: has('omr.scan'),
      omrReview: has('omr.review'),
      essayGrade: has('essay.grade'),
      resultsApprove: has('results.approve'),
      resultsPublish: has('results.publish'),
      viewReports: has('reports.view'),
      exportReports: has('reports.export'),
      manageInstitution: has('institution.settings.manage') ||
          has('users.manage') ||
          has('institution.users.manage'),
      manageTimetable: has('timetable.manage'),
      recordAttendance: has('attendance.record'),
      approveAttendance: has('attendance.approve'),
      manageHomework: has('homework.manage'),
      gradeHomework: has('homework.grade'),
      approveHomework: has('homework.approve'),
      manageNotes: has('notes.manage'),
      viewSensitiveNotes: has('notes.view_sensitive'),
      manageAnnouncements: has('announcements.manage') || has('institution.settings.manage'),
      manageNotifications: has('notifications.manage'),
      manageFees: has('fees.manage'),
      recordFeePayments: has('fees.payments.record'),
      approveFeePayments: has('fees.payments.approve'),
      manageResultAccessPolicy: has('results.access_policy.manage'),
      manageWhatsapp: has('integrations.whatsapp.manage'),
    );
  }

  static UserPermissions defaultsForRole(AppRole role) {
    if (role.isStudentOrGuardian) return readOnlyPortal;
    if (role.isAdmin) return fullAdmin;
    final codes = RbacEvaluator.defaultRolePermissionCodes[role.wireValue] ?? const <String>{};
    return UserPermissions.fromEffectiveCodes(codes);
  }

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
      manageTimetable: flag('timetable.manage', defaults.manageTimetable),
      recordAttendance: flag('attendance.record', defaults.recordAttendance),
      approveAttendance: flag('attendance.approve', defaults.approveAttendance),
      manageHomework: flag('homework.manage', defaults.manageHomework),
      gradeHomework: flag('homework.grade', defaults.gradeHomework),
      approveHomework: flag('homework.approve', defaults.approveHomework),
      manageNotes: flag('notes.manage', defaults.manageNotes),
      viewSensitiveNotes: flag('notes.view_sensitive', defaults.viewSensitiveNotes),
      manageAnnouncements: flag('announcements.manage', defaults.manageAnnouncements),
      manageNotifications: flag('notifications.manage', defaults.manageNotifications),
      manageFees: flag('fees.manage', defaults.manageFees),
      recordFeePayments: flag('fees.payments.record', defaults.recordFeePayments),
      approveFeePayments: flag('fees.payments.approve', defaults.approveFeePayments),
      manageResultAccessPolicy: flag('results.access_policy.manage', defaults.manageResultAccessPolicy),
      manageWhatsapp: flag('integrations.whatsapp.manage', defaults.manageWhatsapp),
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
        'timetable.manage': manageTimetable,
        'attendance.record': recordAttendance,
        'attendance.approve': approveAttendance,
        'homework.manage': manageHomework,
        'homework.grade': gradeHomework,
        'homework.approve': approveHomework,
        'notes.manage': manageNotes,
        'notes.view_sensitive': viewSensitiveNotes,
        'announcements.manage': manageAnnouncements,
        'notifications.manage': manageNotifications,
        'fees.manage': manageFees,
        'fees.payments.record': recordFeePayments,
        'fees.payments.approve': approveFeePayments,
        'results.access_policy.manage': manageResultAccessPolicy,
        'integrations.whatsapp.manage': manageWhatsapp,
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
    bool? manageTimetable,
    bool? recordAttendance,
    bool? approveAttendance,
    bool? manageHomework,
    bool? gradeHomework,
    bool? approveHomework,
    bool? manageNotes,
    bool? viewSensitiveNotes,
    bool? manageAnnouncements,
    bool? manageNotifications,
    bool? manageFees,
    bool? recordFeePayments,
    bool? approveFeePayments,
    bool? manageResultAccessPolicy,
    bool? manageWhatsapp,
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
      manageTimetable: manageTimetable ?? this.manageTimetable,
      recordAttendance: recordAttendance ?? this.recordAttendance,
      approveAttendance: approveAttendance ?? this.approveAttendance,
      manageHomework: manageHomework ?? this.manageHomework,
      gradeHomework: gradeHomework ?? this.gradeHomework,
      approveHomework: approveHomework ?? this.approveHomework,
      manageNotes: manageNotes ?? this.manageNotes,
      viewSensitiveNotes: viewSensitiveNotes ?? this.viewSensitiveNotes,
      manageAnnouncements: manageAnnouncements ?? this.manageAnnouncements,
      manageNotifications: manageNotifications ?? this.manageNotifications,
      manageFees: manageFees ?? this.manageFees,
      recordFeePayments: recordFeePayments ?? this.recordFeePayments,
      approveFeePayments: approveFeePayments ?? this.approveFeePayments,
      manageResultAccessPolicy: manageResultAccessPolicy ?? this.manageResultAccessPolicy,
      manageWhatsapp: manageWhatsapp ?? this.manageWhatsapp,
    );
  }
}
