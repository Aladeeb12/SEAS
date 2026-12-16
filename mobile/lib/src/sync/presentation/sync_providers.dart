import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/database_providers.dart';
import '../../database/repository_providers.dart';
import '../../features/auth/data/supabase_auth_service.dart';
import '../../features/auth/domain/entities/auth_session.dart';
import '../../features/portal/data/learner_portal_service.dart';
import '../../features/portal/domain/entities/learner_portal_models.dart';
import '../data/supabase_rest_gateway.dart';
import '../data/sync_coordinator.dart';
import '../domain/sync_models.dart';

final supabaseAuthServiceProvider = Provider<SupabaseAuthService>((ref) {
  return SupabaseAuthService();
});

final supabaseRestGatewayProvider = Provider<SupabaseRestGateway>((ref) {
  return SupabaseRestGateway();
});

final syncCoordinatorProvider = Provider<SyncCoordinator>((ref) {
  return SyncCoordinator(
    db: ref.watch(appDatabaseProvider),
    gateway: ref.watch(supabaseRestGatewayProvider),
  );
});

final learnerPortalServiceProvider = Provider<LearnerPortalService>((ref) {
  return LearnerPortalService(
    db: ref.watch(appDatabaseProvider),
    gateway: ref.watch(supabaseRestGatewayProvider),
  );
});

/// Holds the active Read-Only Learner/Guardian Portal snapshot when logged into the Portal.
final activeLearnerPortalSnapshotProvider = StateProvider<LearnerPortalSnapshot?>((ref) => null);

/// Manages the active Authenticated Session (`null` displays the Unified Multi-Role Login Screen).
class AuthSessionNotifier extends AsyncNotifier<AuthSession?> {
  @override
  Future<AuthSession?> build() async {
    final auth = ref.watch(supabaseAuthServiceProvider);
    final studentRepo = ref.watch(studentRepositoryProvider);
    final userRepo = ref.watch(userManagementRepositoryProvider);
    return auth.loadSavedSession(studentRepo: studentRepo, userRepo: userRepo);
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

  Future<LearnerPortalSnapshot> signInLearnerPortal({
    required String institutionCode,
    required String academicNumber,
    String? guardianPhone,
  }) async {
    final portalService = ref.read(learnerPortalServiceProvider);
    final snapshot = await portalService.fetchLearnerResults(
      institutionCode: institutionCode,
      academicNumber: academicNumber,
      guardianPhone: guardianPhone,
    );
    ref.read(activeLearnerPortalSnapshotProvider.notifier).state = snapshot;
    final auth = ref.read(supabaseAuthServiceProvider);
    final session = await auth.createLearnerPortalSession(snapshot);
    state = AsyncData(session);
    return snapshot;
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
    await ref.read(supabaseAuthServiceProvider).clearSession();
    ref.read(activeLearnerPortalSnapshotProvider.notifier).state = null;
    state = const AsyncData(null);
  }
}

final authSessionProvider = AsyncNotifierProvider<AuthSessionNotifier, AuthSession?>(
  AuthSessionNotifier.new,
);

/// Manages on-demand and connectivity-triggered synchronization with Supabase.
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
        errorMessage: 'لا يوجد اتصال بالإنترنت حالياً — تم الاحتفاظ بجميع التغييرات محلياً بأمان.',
      );
      state = AsyncData(offlineReport);
      return offlineReport;
    }

    final session = await _ref.read(authSessionProvider.future);
    if (session == null || session.isReadOnlyPortal) {
      final noSessionReport = SyncRunReport(
        pushedOutboxCount: 0,
        uploadedMediaCount: 0,
        pulledRemoteCount: 0,
        conflictsResolvedCount: 0,
        failedCount: 0,
        completedAtUtc: DateTime.now().toUtc(),
        errorMessage: 'المزامنة السحابية متاحة فقط لحسابات الإدارة والكادر التعليمي.',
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
