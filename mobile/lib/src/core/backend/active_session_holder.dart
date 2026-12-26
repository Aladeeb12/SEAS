import '../../features/auth/domain/entities/auth_session.dart';

/// Lightweight in-memory holder of the active [AuthSession] so repositories can
/// invoke server-authoritative workflows through [BackendGateway] without creating
/// circular Riverpod imports between `repository_providers.dart` and `sync_providers.dart`.
class ActiveSessionHolder {
  AuthSession? current;

  ActiveSessionHolder([this.current]);
}
