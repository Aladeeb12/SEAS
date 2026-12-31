import 'package:drift/drift.dart';

import '../../../core/backend/backend_gateway.dart';
import '../../../database/app_database.dart';
import '../../auth/domain/entities/auth_session.dart';
import '../../auth/domain/entities/rbac_permissions.dart';
import '../domain/entities/student_guardian_portal_models.dart';

/// Authenticated **Student & Guardian** Portal Service (Phase 2 Rev 5).
///
/// Enforces server-side RLS via [DataGateway] using the user's Supabase Auth JWT:
/// - Students see ONLY their own profile, schedules, published non-excluded results, & announcements.
/// - Guardians see ONLY their explicitly linked students (`student_guardians`) and can switch between them.
/// - Zero unauthenticated `anon` RPC calls exist in this service (`S2` remediation).
class StudentGuardianPortalService {
  final AppDatabase _db;
  final BackendGateway _backend;

  const StudentGuardianPortalService({
    required AppDatabase db,
    required BackendGateway backend,
  })  : _db = db,
        _backend = backend;

  Future<StudentGuardianPortalSnapshot> loadPortalSnapshot({
    required AuthSession session,
    String? selectedStudentId,
  }) async {
    if (session.hasCloudToken) {
      return _loadFromCloud(session: session, selectedStudentId: selectedStudentId);
    }
    return _loadFromLocalCache(session: session, selectedStudentId: selectedStudentId);
  }

  Future<StudentGuardianPortalSnapshot> _loadFromCloud({
    required AuthSession session,
    String? selectedStudentId,
  }) async {
    final token = session.accessToken!;
    final isGuardian = session.appRole == AppRole.guardian;

    // 1. Load linked students governed strictly by PostgreSQL RLS
    final linkedStudents = <PortalStudentProfile>[];
    if (isGuardian) {
      final linkRows = await _backend.data.selectRows(
        table: 'student_guardians',
        accessToken: token,
        select:
            'student_id,relationship_type,can_view_results,can_view_schedule,can_receive_announcements,students(id,academic_number,seating_number,full_name,class_section,enrollment_status)',
      );
      for (final row in linkRows) {
        final st = row['students'] as Map<String, dynamic>?;
        if (st == null) continue;
        linkedStudents.add(
          PortalStudentProfile(
            studentId: st['id'] as String,
            academicNumber: (st['academic_number'] as String?) ?? '',
            seatingNumber: st['seating_number'] as String?,
            fullName: (st['full_name'] as String?) ?? '',
            classSection: st['class_section'] as String?,
            enrollmentStatus: (st['enrollment_status'] as String?) ?? 'active',
            relationshipLabel: row['relationship_type'] as String?,
            canViewResults: (row['can_view_results'] as bool?) ?? true,
            canViewSchedule: (row['can_view_schedule'] as bool?) ?? true,
            canReceiveAnnouncements: (row['can_receive_announcements'] as bool?) ?? true,
          ),
        );
      }
    } else {
      final studentRows = await _backend.data.selectRows(
        table: 'students',
        accessToken: token,
        select: 'id,academic_number,seating_number,full_name,class_section,enrollment_status',
        limit: 1,
      );
      for (final st in studentRows) {
        linkedStudents.add(
          PortalStudentProfile(
            studentId: st['id'] as String,
            academicNumber: (st['academic_number'] as String?) ?? '',
            seatingNumber: st['seating_number'] as String?,
            fullName: (st['full_name'] as String?) ?? session.fullName,
            classSection: st['class_section'] as String?,
            enrollmentStatus: (st['enrollment_status'] as String?) ?? 'active',
          ),
        );
      }
    }

    final activeStudent = _resolveSelectedStudent(linkedStudents, selectedStudentId);
    final schedules = <PortalExamSchedule>[];
    final results = <PortalPublishedResult>[];

    if (activeStudent != null) {
      // 2. Load exam schedules & results WITHOUT brittle PostgREST implicit FK embedding
      //    (prevents HTTP 400 PGRST200/PGRST201 across all schema revisions!)
      List<Map<String, dynamic>> assignRows = const <Map<String, dynamic>>[];
      if (activeStudent.canViewSchedule) {
        assignRows = await _backend.data.selectRows(
          table: 'student_exam_assignments',
          accessToken: token,
          filters: <String, String>{'student_id': 'eq.${activeStudent.studentId}'},
          select: 'exam_id,attempt_number,assignment_status',
        );
      }

      List<Map<String, dynamic>> resRows = const <Map<String, dynamic>>[];
      if (activeStudent.canViewResults) {
        final activeHolds = await _backend.data.selectRows(
          table: 'student_result_holds',
          accessToken: token,
          filters: <String, String>{
            'student_id': 'eq.${activeStudent.studentId}',
            'hold_status': 'eq.active',
          },
          select: 'id,reason',
          limit: 1,
        );
        if (activeHolds.isEmpty) {
          resRows = await _backend.data.selectRows(
            table: 'student_exam_results',
            accessToken: token,
            filters: <String, String>{'student_id': 'eq.${activeStudent.studentId}'},
            select:
                'id,exam_id,scoring_policy_used,approved_attempts_count,official_score,official_total_marks,official_percentage,used_percentage_normalization',
          );
        }
      }

      final examIds = <String>{
        for (final r in assignRows)
          if (r['exam_id'] is String && (r['exam_id'] as String).isNotEmpty) r['exam_id'] as String,
        for (final r in resRows)
          if (r['exam_id'] is String && (r['exam_id'] as String).isNotEmpty) r['exam_id'] as String,
      };
      final examMap = <String, Map<String, dynamic>>{};
      if (examIds.isNotEmpty) {
        try {
          final examRows = await _backend.data.selectRows(
            table: 'exams',
            accessToken: token,
            filters: <String, String>{'id': 'in.(${examIds.join(",")})'},
            select: 'id,title,subject_name,exam_date,duration_minutes',
          );
          for (final ex in examRows) {
            final id = ex['id']?.toString() ?? '';
            if (id.isNotEmpty) examMap[id] = ex;
          }
        } catch (_) {
          // Graceful fallback if exams metadata is restricted
        }
      }

      for (final row in assignRows) {
        final exId = (row['exam_id'] as String?) ?? '';
        if (exId.isEmpty) continue;
        final ex = examMap[exId];
        schedules.add(
          PortalExamSchedule(
            examId: exId,
            examTitle: (ex?['title'] as String?) ?? 'اختبار',
            subjectName: (ex?['subject_name'] as String?) ?? '',
            examDateIso: (ex?['exam_date'] as String?) ?? '',
            durationMinutes: (ex?['duration_minutes'] as num?)?.toInt() ?? 60,
            attemptNumber: (row['attempt_number'] as num?)?.toInt() ?? 1,
            assignmentStatus: (row['assignment_status'] as String?) ?? 'assigned',
          ),
        );
      }

      for (final row in resRows) {
        final exId = (row['exam_id'] as String?) ?? '';
        final ex = examMap[exId];
        final score = (row['official_score'] as num?)?.toDouble();
        final total = (row['official_total_marks'] as num?)?.toDouble();
        final pct = (row['official_percentage'] as num?)?.toDouble();
        if (score == null || total == null || pct == null) continue;
        results.add(
          PortalPublishedResult(
            resultId: row['id'] as String,
            examId: exId,
            examTitle: (ex?['title'] as String?) ?? 'نتيجة اختبار معتمد',
            subjectName: (ex?['subject_name'] as String?) ?? '',
            examDateIso: (ex?['exam_date'] as String?) ?? '',
            scoringPolicyUsed: (row['scoring_policy_used'] as String?) ?? 'HIGHEST_APPROVED',
            approvedAttemptsCount: (row['approved_attempts_count'] as num?)?.toInt() ?? 1,
            officialScore: score,
            officialTotalMarks: total,
            officialPercentage: pct,
            usedPercentageNormalization:
                (row['used_percentage_normalization'] as bool?) ?? false,
          ),
        );
      }
    }

    // 4. Load authorized announcements (audience filtered by PostgreSQL RLS)
    final announcements = <PortalAnnouncement>[];
    if (activeStudent == null || activeStudent.canReceiveAnnouncements) {
      final annRows = await _backend.data.selectRows(
        table: 'announcements',
        accessToken: token,
        select: 'id,title,body,published_at',
        orderBy: 'published_at.desc',
        limit: 30,
      );
      for (final row in annRows) {
        announcements.add(
          PortalAnnouncement(
            id: row['id'] as String,
            title: (row['title'] as String?) ?? '',
            body: (row['body'] as String?) ?? '',
            publishedAtUtc:
                DateTime.tryParse((row['published_at'] as String?) ?? '')?.toUtc() ??
                    DateTime.now().toUtc(),
          ),
        );
      }
    }

    return StudentGuardianPortalSnapshot(
      institutionId: session.institutionId,
      institutionCode: session.institutionCode,
      institutionName: session.institutionName,
      isGuardianView: isGuardian,
      linkedStudents: linkedStudents,
      selectedStudentId: activeStudent?.studentId,
      schedules: schedules,
      publishedResults: results,
      announcements: announcements,
      isFromCloud: true,
    );
  }

  Future<StudentGuardianPortalSnapshot> _loadFromLocalCache({
    required AuthSession session,
    String? selectedStudentId,
  }) async {
    final isGuardian = session.appRole == AppRole.guardian;
    final inst = await (_db.select(_db.institutions)
          ..where((t) => t.id.equals(session.institutionId) & t.deletedAt.isNull()))
        .getSingleOrNull();

    final linkedStudents = <PortalStudentProfile>[];
    if (isGuardian) {
      final guardian = await (_db.select(_db.guardians)
            ..where((t) =>
                t.institutionId.equals(session.institutionId) &
                t.userId.equals(session.userId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();
      if (guardian != null) {
        final links = await (_db.select(_db.studentGuardians)
              ..where((t) =>
                  t.institutionId.equals(session.institutionId) &
                  t.guardianId.equals(guardian.id) &
                  t.deletedAt.isNull()))
            .get();
        for (final link in links) {
          final st = await (_db.select(_db.students)
                ..where(
                  (t) =>
                      t.id.equals(link.studentId) &
                      t.institutionId.equals(session.institutionId) &
                      t.deletedAt.isNull(),
                ))
              .getSingleOrNull();
          if (st == null) continue;
          linkedStudents.add(
            PortalStudentProfile(
              studentId: st.id,
              academicNumber: st.academicNumber,
              seatingNumber: st.seatingNumber,
              fullName: st.fullName,
              classSection: st.classSection,
              enrollmentStatus: st.enrollmentStatus,
              relationshipLabel: link.relationshipType,
              canViewResults: link.canViewResults,
              canViewSchedule: link.canViewSchedule,
              canReceiveAnnouncements: link.canReceiveAnnouncements,
            ),
          );
        }
      }
    } else if (session.linkedStudentId != null) {
      final st = await (_db.select(_db.students)
            ..where(
              (t) =>
                  t.id.equals(session.linkedStudentId!) &
                  t.institutionId.equals(session.institutionId) &
                  t.deletedAt.isNull(),
            ))
          .getSingleOrNull();
      if (st != null) {
        linkedStudents.add(
          PortalStudentProfile(
            studentId: st.id,
            academicNumber: st.academicNumber,
            seatingNumber: st.seatingNumber,
            fullName: st.fullName,
            classSection: st.classSection,
            enrollmentStatus: st.enrollmentStatus,
          ),
        );
      }
    }

    final activeStudent = _resolveSelectedStudent(linkedStudents, selectedStudentId);

    final annRows = (activeStudent == null || activeStudent.canReceiveAnnouncements)
        ? await (_db.select(_db.announcements)
              ..where((t) =>
                  t.institutionId.equals(session.institutionId) &
                  t.isPublished.equals(true) &
                  t.deletedAt.isNull() &
                  (t.audience.equals('all') | t.audience.equals('students_guardians')))
              ..orderBy([(t) => OrderingTerm.desc(t.publishedAt)]))
            .get()
        : const <AnnouncementRow>[];

    return StudentGuardianPortalSnapshot(
      institutionId: session.institutionId,
      institutionCode: inst?.code ?? session.institutionCode,
      institutionName: inst?.name ?? session.institutionName,
      logoBase64: inst?.logoBase64,
      isGuardianView: isGuardian,
      linkedStudents: linkedStudents,
      selectedStudentId: activeStudent?.studentId,
      schedules: const <PortalExamSchedule>[],
      publishedResults: const <PortalPublishedResult>[],
      announcements: annRows
          .map(
            (r) => PortalAnnouncement(
              id: r.id,
              title: r.title,
              body: r.body,
              publishedAtUtc: r.publishedAt.toUtc(),
            ),
          )
          .toList(),
      isFromCloud: false,
    );
  }

  PortalStudentProfile? _resolveSelectedStudent(
    List<PortalStudentProfile> students,
    String? requestedId,
  ) {
    if (students.isEmpty) return null;
    if (requestedId != null) {
      for (final s in students) {
        if (s.studentId == requestedId) return s;
      }
    }
    return students.first;
  }
}
