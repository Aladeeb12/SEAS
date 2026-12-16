import 'package:drift/drift.dart';

import '../../../database/app_database.dart';
import '../../../sync/data/supabase_rest_gateway.dart';
import '../domain/entities/learner_portal_models.dart';

/// Hybrid Offline + Cloud Read-Only Service for the Learner & Guardian Results Portal.
/// Strictly returns ONLY the authenticated learner's published exam scores — never answer keys or peer records.
class LearnerPortalService {
  final AppDatabase _db;
  final SupabaseRestGateway _gateway;

  const LearnerPortalService({
    required AppDatabase db,
    required SupabaseRestGateway gateway,
  })  : _db = db,
        _gateway = gateway;

  Future<LearnerPortalSnapshot> fetchLearnerResults({
    required String institutionCode,
    required String academicNumber,
    String? guardianPhone,
    bool preferCloud = true,
  }) async {
    final cleanInstCode = institutionCode.trim().toLowerCase();
    final cleanAcademic = academicNumber.trim();
    final cleanPhone = (guardianPhone ?? '').trim();

    if (cleanInstCode.isEmpty || cleanAcademic.isEmpty) {
      throw Exception('يرجى إدخال رمز المؤسسة والرقم التعريفي / الأكاديمي.');
    }

    // 1. Try secure Cloud RPC first when online & requested
    if (preferCloud) {
      try {
        final cloudPayload = await _gateway.fetchLearnerPortalResults(
          institutionCode: cleanInstCode,
          academicNumber: cleanAcademic,
          guardianPhone: cleanPhone.isEmpty ? null : cleanPhone,
        );
        if (cloudPayload['ok'] == true) {
          return _parseCloudSnapshot(cloudPayload);
        }
        // If cloud explicitly rejected with an auth/portal error, propagate unless found locally
        final localFallback = await _tryLoadLocal(
          institutionCode: cleanInstCode,
          academicNumber: cleanAcademic,
          guardianPhone: cleanPhone,
        );
        if (localFallback != null) return localFallback;
        throw Exception((cloudPayload['error'] as String?) ?? 'لم يتم العثور على سجل مطابق.');
      } catch (e) {
        final localFallback = await _tryLoadLocal(
          institutionCode: cleanInstCode,
          academicNumber: cleanAcademic,
          guardianPhone: cleanPhone,
        );
        if (localFallback != null) return localFallback;
        rethrow;
      }
    }

    // 2. Pure offline lookup from Drift SQLite
    final local = await _tryLoadLocal(
      institutionCode: cleanInstCode,
      academicNumber: cleanAcademic,
      guardianPhone: cleanPhone,
    );
    if (local != null) return local;
    throw Exception('لم يتم العثور على بيانات المتعلّم محلياً بهذا الرمز والرقم التعريفي.');
  }

  Future<LearnerPortalSnapshot?> _tryLoadLocal({
    required String institutionCode,
    required String academicNumber,
    required String guardianPhone,
  }) async {
    final inst = await (_db.select(_db.institutions)
          ..where((t) => t.code.equals(institutionCode) & t.deletedAt.isNull()))
        .getSingleOrNull();
    if (inst == null) return null;
    if (!inst.portalEnabled) {
      throw Exception('بوابة النتائج متوقفة مؤقتاً من قِبل إدارة المؤسسة.');
    }

    final student = await (_db.select(_db.students)
          ..where(
            (t) =>
                t.institutionId.equals(inst.id) &
                t.academicNumber.equals(academicNumber) &
                t.deletedAt.isNull(),
          ))
        .getSingleOrNull();
    if (student == null) return null;

    final storedDigits = (student.guardianPhone ?? '').replaceAll(RegExp(r'[^0-9]'), '');
    final inputDigits = guardianPhone.replaceAll(RegExp(r'[^0-9]'), '');
    if (storedDigits.length >= 4) {
      final storedTail = storedDigits.substring(storedDigits.length - 4);
      final inputTail =
          inputDigits.length >= 4 ? inputDigits.substring(inputDigits.length - 4) : '';
      if (inputTail != storedTail) {
        throw Exception('يرجى إدخال رقم الجوال المسجل (أو آخر 4 أرقام منه) للتحقق من الهوية.');
      }
    }

    final subs = await (_db.select(_db.submissions)
          ..where(
            (t) =>
                t.institutionId.equals(inst.id) &
                t.studentId.equals(student.id) &
                t.deletedAt.isNull(),
          )
          ..orderBy([(t) => OrderingTerm.desc(t.scannedAt)]))
        .get();

    final exams = await (_db.select(_db.exams)
          ..where((t) => t.institutionId.equals(inst.id) & t.deletedAt.isNull()))
        .get();
    final examById = {for (final e in exams) e.id: e};

    final results = <LearnerPortalExamResult>[];
    for (final s in subs) {
      final ex = examById[s.examId];
      if (ex == null || ex.status != 'published') continue;
      results.add(
        LearnerPortalExamResult(
          submissionId: s.id,
          examId: ex.id,
          examTitle: ex.title,
          subjectName: ex.subjectName,
          examDateIso: ex.examDateIso,
          versionCode: s.versionCode,
          finalScore: s.finalScore,
          totalMarks: s.totalMarks,
          correctCount: s.correctCount,
          wrongCount: s.wrongCount,
          blankCount: s.blankCount,
          doubleMarkCount: s.doubleMarkCount,
          requiresReview: s.requiresReview,
          scannedAtUtc: s.scannedAt.toUtc(),
        ),
      );
    }

    return LearnerPortalSnapshot(
      institutionId: inst.id,
      institutionCode: inst.code,
      institutionName: inst.name,
      institutionType: inst.institutionType,
      academicYear: inst.academicYear,
      logoBase64: inst.logoBase64,
      contactPhone: inst.contactPhone,
      learnerId: student.id,
      academicNumber: student.academicNumber,
      learnerName: student.fullName,
      classSection: student.classSection,
      results: results,
      isFromCloud: false,
    );
  }

  LearnerPortalSnapshot _parseCloudSnapshot(Map<String, dynamic> payload) {
    final inst = payload['institution'] as Map<String, dynamic>;
    final learner = payload['learner'] as Map<String, dynamic>;
    final rawResults = (payload['results'] as List<dynamic>?) ?? const <dynamic>[];

    final results = rawResults.map((item) {
      final m = item as Map<String, dynamic>;
      return LearnerPortalExamResult(
        submissionId: m['submission_id'] as String,
        examId: m['exam_id'] as String,
        examTitle: m['exam_title'] as String,
        subjectName: m['subject_name'] as String,
        examDateIso: m['exam_date'].toString(),
        versionCode: (m['version_code'] as String?) ?? 'A',
        finalScore: (m['final_score'] as num?)?.toDouble() ?? 0.0,
        totalMarks: (m['total_marks'] as num?)?.toDouble() ?? 0.0,
        correctCount: (m['correct_count'] as num?)?.toInt() ?? 0,
        wrongCount: (m['wrong_count'] as num?)?.toInt() ?? 0,
        blankCount: (m['blank_count'] as num?)?.toInt() ?? 0,
        doubleMarkCount: (m['double_mark_count'] as num?)?.toInt() ?? 0,
        requiresReview: (m['requires_review'] as bool?) ?? false,
        scannedAtUtc: DateTime.tryParse(m['scanned_at']?.toString() ?? '')?.toUtc() ??
            DateTime.now().toUtc(),
      );
    }).toList();

    return LearnerPortalSnapshot(
      institutionId: inst['id'] as String,
      institutionCode: inst['code'] as String,
      institutionName: inst['name'] as String,
      institutionType: (inst['institution_type'] as String?) ?? 'SCHOOL',
      academicYear: inst['academic_year'] as String?,
      logoBase64: inst['logo_base64'] as String?,
      contactPhone: inst['contact_phone'] as String?,
      learnerId: learner['id'] as String,
      academicNumber: learner['academic_number'] as String,
      learnerName: learner['full_name'] as String,
      classSection: learner['class_section'] as String?,
      results: results,
      isFromCloud: true,
    );
  }
}
