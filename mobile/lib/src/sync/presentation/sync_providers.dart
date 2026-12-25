import 'dart:async';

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
    return auth.loadSavedSession(studentRepo: studentRepo);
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
    state = AsyncData(session);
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
    state = AsyncData(session);
    return session;
  }

  Future<void> sendPasswordResetEmail({required String email}) async {
    await ref.read(supabaseAuthServiceProvider).sendPasswordResetEmail(email: email);
  }

  /// Stage 2/3: Switches active institution strictly for THIS device session.
  Future<AuthSession?> switchActiveInstitution(String targetInstitutionId) async {
    final current = state.valueOrNull;
    if (current == null || !current.hasCloudToken) return current;
    final updated = await ref.read(supabaseAuthServiceProvider).switchActiveInstitution(
          currentSession: current,
          targetInstitutionId: targetInstitutionId,
        );
    state = AsyncData(updated);
    return updated;
  }

  Future<Map<String, dynamic>> activatePortalAccount({
    required String institutionCode,
    required String academicOrSeatingNumber,
    required String activationCode,
    String guardianPhone = '',
    required String newPassword,
  }) async {
    return ref.read(supabaseAuthServiceProvider).activatePortalAccount(
          institutionCode: institutionCode,
          academicOrSeatingNumber: academicOrSeatingNumber,
          activationCode: activationCode,
          guardianPhone: guardianPhone,
          newPassword: newPassword,
        );
  }

  Future<AuthSession> provisionInitialLocalAdmin({
    required String institutionName,
    required String institutionCode,
    required String institutionType,
    required String adminFullName,
    required String adminIdentifier,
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
      adminIdentifier: adminIdentifier,
      strongPin: strongPin,
      studentRepo: studentRepo,
      userRepo: userRepo,
    );
    state = AsyncData(session);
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
    state = AsyncData(updated);
  }

  Future<void> signOutToOffline() async {
    final current = state.valueOrNull;
    if (current == null) return;
    final auth = ref.read(supabaseAuthServiceProvider);
    final offline = await auth.signOutToOfflineMode(current);
    state = AsyncData(offline);
  }

  Future<void> signOutCompletely() async {
    final current = state.valueOrNull;
    await ref.read(supabaseAuthServiceProvider).clearSession(accessToken: current?.accessToken);
    state = const AsyncData(null);
  }
}

final authSessionProvider = AsyncNotifierProvider<AuthSessionNotifier, AuthSession?>(
  AuthSessionNotifier.new,
);

/// Manages on-demand and automatic connectivity-triggered synchronization with Cloud SaaS.
class SyncStatusNotifier extends StateNotifier<AsyncValue<SyncRunReport?>> {
  final Ref _ref;
  final Connectivity _connectivity = Connectivity();
  late final StreamSubscription<List<ConnectivityResult>> _connectionSubscription;
  Timer? _reconnectDebounce;
  Future<SyncRunReport>? _activeSync;

  SyncStatusNotifier(this._ref) : super(const AsyncData(null)) {
    _connectionSubscription = _connectivity.onConnectivityChanged.listen((results) {
      if (results.contains(ConnectivityResult.none)) {
        _reconnectDebounce?.cancel();
        _reconnectDebounce = null;
        return;
      }

      // Debounce network flapping and let the OS finish restoring the transport.
      _reconnectDebounce?.cancel();
      _reconnectDebounce = Timer(const Duration(seconds: 2), () {
        unawaited(_syncAfterReconnect());
      });
    });
  }

  Future<void> _syncAfterReconnect() async {
    try {
      final session = await _ref.read(authSessionProvider.future);
      // Never auto-sync local-only accounts or the read-only Student & Guardian portal.
      if (session == null || !session.hasCloudToken || session.isStudentOrGuardian) return;
      await runSyncNow();
    } catch (_) {
      // A later connectivity event or an explicit user action can retry.
    }
  }

  /// Concurrent manual and automatic triggers share one in-flight sync operation.
  Future<SyncRunReport> runSyncNow() {
    final active = _activeSync;
    if (active != null) return active;

    final future = _executeSync();
    _activeSync = future;
    return future.whenComplete(() {
      if (identical(_activeSync, future)) _activeSync = null;
    });
  }

  Future<SyncRunReport> _executeSync() async {
    state = const AsyncLoading();
    try {
      final connectivity = await _connectivity.checkConnectivity();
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
      final report = await _ref.read(syncCoordinatorProvider).syncAll(refreshed);
      state = AsyncData(report);
      return report;
    } catch (error) {
      final failedReport = SyncRunReport(
        pushedOutboxCount: 0,
        uploadedMediaCount: 0,
        pulledRemoteCount: 0,
        conflictsResolvedCount: 0,
        failedCount: 1,
        completedAtUtc: DateTime.now().toUtc(),
        errorMessage: error.toString().replaceFirst('Exception: ', ''),
      );
      state = AsyncData(failedReport);
      return failedReport;
    }
  }

  @override
  void dispose() {
    _reconnectDebounce?.cancel();
    unawaited(_connectionSubscription.cancel());
    super.dispose();
  }
}

final syncControllerProvider =
    StateNotifierProvider<SyncStatusNotifier, AsyncValue<SyncRunReport?>>(
  SyncStatusNotifier.new,
);
