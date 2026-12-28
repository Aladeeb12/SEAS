import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/backend/active_session_holder.dart';
import '../core/backend/backend_gateway.dart';
import '../core/security/secure_token_store.dart';
import '../features/academic/data/repositories/drift_institutional_repository.dart';
import '../features/academic/data/repositories/drift_student_repository.dart';
import '../features/academic/domain/repositories/institutional_repository.dart';
import '../features/academic/domain/repositories/student_repository.dart';
import '../features/admin/data/services/tenant_backup_service.dart';
import '../features/auth/data/repositories/drift_user_management_repository.dart';
import '../features/auth/domain/repositories/user_management_repository.dart';
import '../features/exams/data/repositories/drift_exam_repository.dart';
import '../features/exams/domain/repositories/exam_repository.dart';
import '../features/omr_grading/data/repositories/drift_submission_repository.dart';
import '../features/omr_grading/domain/repositories/submission_repository.dart';
import '../features/pilot_ops/data/repositories/drift_pilot_operations_repository.dart';
import '../features/pilot_ops/domain/repositories/pilot_operations_repository.dart';
import '../features/question_bank/data/repositories/drift_question_bank_repository.dart';
import '../features/question_bank/domain/repositories/question_bank_repository.dart';
import '../features/stage2_integration/data/repositories/drift_stage2_integration_repository.dart';
import '../features/stage2_integration/domain/repositories/stage2_integration_repository.dart';
import '../infrastructure/backends/supabase/supabase_backend_adapter.dart';
import 'database_providers.dart';

/// Provider-Independent Backend Abstraction (`v1.0` wired to Supabase Cloud SaaS).
final backendGatewayProvider = Provider<BackendGateway>((ref) {
  return SupabaseBackendAdapter().asBackendGateway();
});

/// Shared active session holder updated by [AuthSessionNotifier] for server-authoritative repositories.
final activeSessionHolderProvider = Provider<ActiveSessionHolder>((ref) {
  return ActiveSessionHolder();
});

/// OS-Encrypted Token & Session Store (`S1` Remediation — overridable in tests).
final secureTokenStoreProvider = Provider<SecureTokenStore>((ref) {
  return const OsSecureTokenStore();
});

/// Dependency Injection providers for Drift Repositories.
final studentRepositoryProvider = Provider<StudentRepository>((ref) {
  return DriftStudentRepository(ref.watch(appDatabaseProvider));
});

final institutionalRepositoryProvider = Provider<InstitutionalRepository>((ref) {
  return DriftInstitutionalRepository(ref.watch(appDatabaseProvider));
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

final pilotOperationsRepositoryProvider = Provider<PilotOperationsRepository>((ref) {
  return DriftPilotOperationsRepository(
    ref.watch(appDatabaseProvider),
    gateway: ref.watch(backendGatewayProvider),
    sessionHolder: ref.watch(activeSessionHolderProvider),
  );
});

final stage2IntegrationRepositoryProvider = Provider<Stage2IntegrationRepository>((ref) {
  return DriftStage2IntegrationRepository(
    ref.watch(appDatabaseProvider),
    gateway: ref.watch(backendGatewayProvider),
    sessionHolder: ref.watch(activeSessionHolderProvider),
  );
});

final tenantBackupServiceProvider = Provider<TenantBackupService>((ref) {
  return TenantBackupService(ref.watch(appDatabaseProvider));
});
