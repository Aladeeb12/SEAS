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
class AuthSessionNotifier extends AsyncNotifier<AuthSession?> {
  @override
  Future<AuthSession?> build() async {
    final auth = ref.watch(supabaseAuthServiceProvider);
    final studentRepo = ref.watch(studentRepositoryProvider);
    return auth.loadSavedSession(studentRepo: studentRepo);
  }

  Future<void> signInWithCloud({required String email, required String password}) async {
    final current = state.valueOrNull;
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      final auth = ref.read(supabaseAuthServiceProvider);
      final studentRepo = ref.read(studentRepositoryProvider);
      return auth.signInWithCloud(
        email: email,
        password: password,
        studentRepo: studentRepo,
        fallbackLocalSession: current,
      );
    });
  }

  Future<void> signInLocal({
    required String emailOrUsername,
    required String pinOrPassword,
  }) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      final auth = ref.read(supabaseAuthServiceProvider);
      final studentRepo = ref.read(studentRepositoryProvider);
      final userRepo = ref.read(userManagementRepositoryProvider);
      return auth.signInLocalAccount(
        emailOrUsername: emailOrUsername,
        pinOrPassword: pinOrPassword,
        studentRepo: studentRepo,
        userRepo: userRepo,
      );
    });
  }

  Future<void> provisionInitialLocalAdmin({
    required String institutionName,
    required String institutionCode,
    required String institutionType,
    required String adminFullName,
    required String adminEmail,
    required String strongPin,
  }) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      final auth = ref.read(supabaseAuthServiceProvider);
      final studentRepo = ref.read(studentRepositoryProvider);
      final userRepo = ref.read(userManagementRepositoryProvider);
      return auth.provisionInitialLocalAdmin(
        institutionName: institutionName,
        institutionCode: institutionCode,
        institutionType: institutionType,
        adminFullName: adminFullName,
        adminEmail: adminEmail,
        strongPin: strongPin,
        studentRepo: studentRepo,
        userRepo: userRepo,
      );
    });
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
    final report = await _ref.read(syncCoordinatorProvider).syncAll(refreshed);
    state = AsyncData(report);
    return report;
  }
}

final syncControllerProvider =
    StateNotifierProvider<SyncStatusNotifier, AsyncValue<SyncRunReport?>>(
  SyncStatusNotifier.new,
);
