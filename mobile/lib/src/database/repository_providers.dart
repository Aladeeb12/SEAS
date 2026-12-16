import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/academic/data/repositories/drift_student_repository.dart';
import '../features/academic/domain/repositories/student_repository.dart';
import '../features/auth/data/repositories/drift_user_management_repository.dart';
import '../features/auth/domain/repositories/user_management_repository.dart';
import '../features/exams/data/repositories/drift_exam_repository.dart';
import '../features/exams/domain/repositories/exam_repository.dart';
import '../features/omr_grading/data/repositories/drift_submission_repository.dart';
import '../features/omr_grading/domain/repositories/submission_repository.dart';
import '../features/question_bank/data/repositories/drift_question_bank_repository.dart';
import '../features/question_bank/domain/repositories/question_bank_repository.dart';
import 'database_providers.dart';

/// Dependency Injection providers for Offline-First Drift Repositories.
final studentRepositoryProvider = Provider<StudentRepository>((ref) {
  return DriftStudentRepository(ref.watch(appDatabaseProvider));
});

final userManagementRepositoryProvider = Provider<UserManagementRepository>((ref) {
  return DriftUserManagementRepository(ref.watch(appDatabaseProvider));
});

final questionBankRepositoryProvider = Provider<QuestionBankRepository>((ref) {
  return DriftQuestionBankRepository(ref.watch(appDatabaseProvider));
});

final examRepositoryProvider = Provider<ExamRepository>((ref) {
  return DriftExamRepository(ref.watch(appDatabaseProvider));
});

final submissionRepositoryProvider = Provider<SubmissionRepository>((ref) {
  return DriftSubmissionRepository(ref.watch(appDatabaseProvider));
});
