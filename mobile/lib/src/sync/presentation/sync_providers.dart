import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/database_providers.dart';
import '../../database/repository_providers.dart';
import '../../features/auth/data/supabase_auth_service.dart';
import '../../features/auth/domain/entities/auth_session.dart';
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

/// Manages the active Offline / Cloud Supabase session reactively.
class AuthSessionNotifier extends AsyncNotifier<AuthSession> {
  @override
  Future<AuthSession> build() async {
    final auth = ref.watch(supabaseAuthServiceProvider);
    final studentRepo = ref.watch(studentRepositoryProvider);
    return auth.loadOrCreateOfflineSession(studentRepo);
  }

  Future<void> signInWithCloud({required String email, required String password}) async {
    final current = state.valueOrNull ?? await future;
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

  Future<void> signOutToOffline() async {
    final current = state.valueOrNull;
    if (current == null) return;
    final auth = ref.read(supabaseAuthServiceProvider);
    final offline = await auth.signOutToOfflineMode(current);
    state = AsyncData(offline);
  }
}

final authSessionProvider = AsyncNotifierProvider<AuthSessionNotifier, AuthSession>(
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
