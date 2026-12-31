import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/database_providers.dart';
import '../../database/repository_providers.dart';
import '../../features/auth/data/supabase_auth_service.dart';
import '../../features/auth/domain/entities/auth_session.dart';
import '../../features/portal/data/student_guardian_portal_service.dart';
import '../data/supabase_rest_gateway.dart';
import '../data/sync_coordinator.dart';
import '../domain/sync_models.dart';

final supabaseAuthServiceProvider = Provider<SupabaseAuthService>((ref) {
  return SupabaseAuthService(
    backend: ref.watch(backendGatewayProvider),
    tokenStore: ref.watch(secureTokenStoreProvider),
  );
});

final supabaseRestGatewayProvider = Provider<SupabaseRestGateway>((ref) {
  return SupabaseRestGateway(backend: ref.watch(backendGatewayProvider));
});

final syncCoordinatorProvider = Provider<SyncCoordinator>((ref) {
  return SyncCoordinator(
    db: ref.watch(appDatabaseProvider),
    gateway: ref.watch(supabaseRestGatewayProvider),
  );
});

final studentGuardianPortalServiceProvider = Provider<StudentGuardianPortalService>((ref) {
  return StudentGuardianPortalService(
    db: ref.watch(appDatabaseProvider),
    backend: ref.watch(backendGatewayProvider),
  );
});

/// Manages the active Authenticated Session (`null` displays [UnifiedLoginScreen]).
///
/// `RC-2` Fix: Sign-in failures NEVER unmount [UnifiedLoginScreen] via `AsyncLoading()`,
/// preserving inline validation/error messages and form state reliably on Windows & Android.
class AuthSessionNotifier extends AsyncNotifier<AuthSession?> {
  @override
  Future<AuthSession?> build() async {
    final auth = ref.watch(supabaseAuthServiceProvider);
    final studentRepo = ref.watch(studentRepositoryProvider);
    final loaded = await auth.loadSavedSession(studentRepo: studentRepo);
    ref.read(activeSessionHolderProvider).current = loaded;
    return loaded;
  }

  void _setSession(AuthSession? session) {
    ref.read(activeSessionHolderProvider).current = session;
    state = AsyncData(session);
  }

  Future<AuthSession> signInUnified({
    required String identifier,
    required String password,
    String? preferredInstitutionCode,
    bool rememberMe = true,
  }) async {
    final current = state.valueOrNull;
    final auth = ref.read(supabaseAuthServiceProvider);
    final studentRepo = ref.read(studentRepositoryProvider);
    final userRepo = ref.read(userManagementRepositoryProvider);
    final session = await auth.signInUnified(
      identifier: identifier,
      password: password,
      preferredInstitutionCode: preferredInstitutionCode,
      rememberMe: rememberMe,
      studentRepo: studentRepo,
      userRepo: userRepo,
      fallbackLocalSession: current,
    );
    _setSession(session);
    return session;
  }

  Future<AuthSession> signInWithCloud({
    required String email,
    required String password,
    bool rememberMe = true,
  }) async {
    final current = state.valueOrNull;
    final auth = ref.read(supabaseAuthServiceProvider);
    final studentRepo = ref.read(studentRepositoryProvider);
    final session = await auth.signInWithCloud(
      email: email,
      password: password,
      rememberMe: rememberMe,
      studentRepo: studentRepo,
      fallbackLocalSession: current,
    );
    _setSession(session);
    return session;
  }

  Future<AuthSession> signInLocal({
    required String emailOrUsername,
    required String pinOrPassword,
    bool rememberMe = true,
  }) async {
    final auth = ref.read(supabaseAuthServiceProvider);
    final studentRepo = ref.read(studentRepositoryProvider);
    final userRepo = ref.read(userManagementRepositoryProvider);
    final session = await auth.signInLocalAccount(
      emailOrUsername: emailOrUsername,
      pinOrPassword: pinOrPassword,
      rememberMe: rememberMe,
      studentRepo: studentRepo,
      userRepo: userRepo,
    );
    _setSession(session);
    return session;
  }

  Future<void> sendPasswordResetEmail({required String email}) async {
    await ref.read(supabaseAuthServiceProvider).sendPasswordResetEmail(email: email);
  }

  /// Stage 2/3: Switches active institution strictly for THIS device session
  /// (supports BOTH Cloud SaaS multi-tenant sessions and Local multi-school teachers!).
  Future<AuthSession?> switchActiveInstitution(String targetInstitutionId) async {
    final current = state.valueOrNull;
    if (current == null || targetInstitutionId == current.institutionId) return current;
    final studentRepo = ref.read(studentRepositoryProvider);

    if (current.hasCloudToken) {
      final updated = await ref.read(supabaseAuthServiceProvider).switchActiveInstitution(
            currentSession: current,
            targetInstitutionId: targetInstitutionId,
            studentRepo: studentRepo,
          );
      _setSession(updated);
      return updated;
    }

    // Local multi-school account switch on the same device
    final userRepo = ref.read(userManagementRepositoryProvider);
    final targetUsers = await userRepo.listActiveAccounts(targetInstitutionId);
    final matchedUser = targetUsers
        .where((u) => u.emailOrUsername.trim().toLowerCase() == current.email.trim().toLowerCase())
        .toList();
    if (matchedUser.isEmpty) {
      throw Exception('هذا الحساب غير مسجل في المدرسة المحددة محلياً.');
    }
    final nextUser = matchedUser.first;
    final nextInst = await studentRepo.watchInstitution(targetInstitutionId).first;
    final updated = current.copyWith(
      userId: nextUser.id,
      institutionId: targetInstitutionId,
      institutionCode: nextInst?.code ?? current.institutionCode,
      institutionName: nextInst?.name ?? current.institutionName,
      institutionType: nextInst?.institutionType ?? current.institutionType,
      fullName: nextUser.fullName,
      role: nextUser.role.wireValue,
      activeRoles: <String>[nextUser.role.wireValue],
      permissions: nextUser.permissions,
      linkedStudentId: nextUser.linkedStudentId,
    );
    await ref.read(supabaseAuthServiceProvider).saveSession(updated);
    _setSession(updated);
    return updated;
  }

  Future<Map<String, dynamic>> activatePortalAccount({
    required String institutionCode,
    required String academicOrSeatingNumber,
    required String activationCode,
    required String newPassword,
  }) async {
    return ref.read(supabaseAuthServiceProvider).activatePortalAccount(
          institutionCode: institutionCode,
          academicOrSeatingNumber: academicOrSeatingNumber,
          activationCode: activationCode,
          newPassword: newPassword,
        );
  }

  Future<AuthSession> provisionInitialLocalAdmin({
    required String institutionName,
    required String institutionCode,
    required String institutionType,
    required String adminFullName,
    required String adminEmail,
    required String strongPin,
  }) async {
    final auth = ref.read(supabaseAuthServiceProvider);
    final studentRepo = ref.read(studentRepositoryProvider);
    final userRepo = ref.read(userManagementRepositoryProvider);
    final session = await auth.provisionInitialLocalAdmin(
      institutionName: institutionName,
      institutionCode: institutionCode,
      institutionType: institutionType,
      adminFullName: adminFullName,
      adminEmail: adminEmail,
      strongPin: strongPin,
      studentRepo: studentRepo,
      userRepo: userRepo,
    );
    _setSession(session);
    return session;
  }

  Future<void> updateSessionInstitutionMetadata({
    required String institutionCode,
    required String institutionName,
    required String institutionType,
  }) async {
    final current = state.valueOrNull;
    if (current == null) return;
    final updated = current.copyWith(
      institutionCode: institutionCode,
      institutionName: institutionName,
      institutionType: institutionType,
    );
    await ref.read(supabaseAuthServiceProvider).saveSession(updated);
    _setSession(updated);
  }

  Future<void> signOutToOffline() async {
    final current = state.valueOrNull;
    if (current == null) return;
    final auth = ref.read(supabaseAuthServiceProvider);
    final offline = await auth.signOutToOfflineMode(current);
    _setSession(offline);
  }

  /// Propagates a refreshed cloud session into both [authSessionProvider] & [ActiveSessionHolder].
  void updateSessionInMemory(AuthSession updated) {
    _setSession(updated);
  }

  Future<void> signOutCompletely() async {
    final current = state.valueOrNull;
    await ref.read(supabaseAuthServiceProvider).clearSession(accessToken: current?.accessToken);
    _setSession(null);
  }
}

final authSessionProvider = AsyncNotifierProvider<AuthSessionNotifier, AuthSession?>(
  AuthSessionNotifier.new,
);

/// Manages on-demand and connectivity-triggered synchronization with Cloud SaaS.
class SyncStatusNotifier extends StateNotifier<AsyncValue<SyncRunReport?>> {
  final Ref _ref;

  SyncStatusNotifier(this._ref) : super(const AsyncData(null));

  Future<SyncRunReport> runSyncNow() async {
    state = const AsyncLoading();
    final connectivity = await Connectivity().checkConnectivity();
    if (connectivity.contains(ConnectivityResult.none)) {
      final offlineReport = SyncRunReport(
        pushedOutboxCount: 0,
        uploadedMediaCount: 0,
        pulledRemoteCount: 0,
        conflictsResolvedCount: 0,
        failedCount: 0,
        completedAtUtc: DateTime.now().toUtc(),
        errorMessage: 'لا يوجد اتصال بالإنترنت حالياً — تم الاحتفاظ بالعمليات محلياً بأمان.',
      );
      state = AsyncData(offlineReport);
      return offlineReport;
    }

    final session = await _ref.read(authSessionProvider.future);
    if (session == null || session.isStudentOrGuardian) {
      final noSessionReport = SyncRunReport(
        pushedOutboxCount: 0,
        uploadedMediaCount: 0,
        pulledRemoteCount: 0,
        conflictsResolvedCount: 0,
        failedCount: 0,
        completedAtUtc: DateTime.now().toUtc(),
        errorMessage: 'المزامنة متاحة فقط لحسابات الإدارة والكادر التعليمي.',
      );
      state = AsyncData(noSessionReport);
      return noSessionReport;
    }

    final refreshed = await _ref.read(supabaseAuthServiceProvider).refreshIfNeeded(session);
    if (refreshed.accessToken != session.accessToken ||
        refreshed.expiresAtUtc != session.expiresAtUtc) {
      _ref.read(authSessionProvider.notifier).updateSessionInMemory(refreshed);
    }
    final report = await _ref.read(syncCoordinatorProvider).syncAll(refreshed);
    state = AsyncData(report);
    return report;
  }
}

final syncControllerProvider =
    StateNotifierProvider<SyncStatusNotifier, AsyncValue<SyncRunReport?>>(
  SyncStatusNotifier.new,
);
