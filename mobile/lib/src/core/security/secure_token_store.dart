import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Pure security contract for OS-encrypted credential & JWT persistence (`S1` remediation).
///
/// Production uses Windows DPAPI / Android Keystore via [OsSecureTokenStore].
/// Unit and widget tests use [InMemorySecureTokenStore] for 100% deterministic execution.
abstract interface class SecureTokenStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Production implementation backed by `flutter_secure_storage` (Windows DPAPI / Android Keystore).
class OsSecureTokenStore implements SecureTokenStore {
  final FlutterSecureStorage _storage;

  const OsSecureTokenStore([
    FlutterSecureStorage? storage,
  ]) : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
            );

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Deterministic in-memory implementation for unit tests and widget tests.
class InMemorySecureTokenStore implements SecureTokenStore {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}
