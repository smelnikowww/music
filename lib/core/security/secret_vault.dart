import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class SecretStoreUnavailable implements Exception {
  const SecretStoreUnavailable({required this.reason, required this.hint});
  final String reason;
  final String hint;

  @override
  String toString() => 'SecretStoreUnavailable: $reason ($hint)';
}

class VaultSecrets {
  const VaultSecrets({required this.archivePassword, required this.gitToken});

  final String archivePassword;
  final String gitToken;

  Map<String, dynamic> toJson() => {
    'archivePassword': archivePassword,
    'gitToken': gitToken,
  };

  static VaultSecrets? fromJson(Map<String, dynamic>? map) {
    if (map == null) return null;
    final password = map['archivePassword'];
    final token = map['gitToken'];
    if (password is! String || token is! String) return null;
    return VaultSecrets(archivePassword: password, gitToken: token);
  }
}

abstract interface class SecretVault {
  Future<bool> isAvailable();
  Future<VaultSecrets?> read();
  Future<void> write(VaultSecrets secrets);
  Future<void> delete();
}

abstract interface class SecretStorageBackend {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class FlutterSecureStorageBackend implements SecretStorageBackend {
  FlutterSecureStorageBackend([FlutterSecureStorage? storage])
    : _storage = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class SecureStorageVault implements SecretVault {
  SecureStorageVault({SecretStorageBackend? backend})
    : _backend = backend ?? FlutterSecureStorageBackend();

  static const String storageKey = 'music.secret.vault.v1';
  final SecretStorageBackend _backend;

  static String installHint() =>
      'Linux: установите и запустите keyring (sudo apt install gnome-keyring libsecret-1-0). '
      'Windows: используется DPAPI/Credential Manager. '
      'Android: используется Android Keystore.';

  @override
  Future<bool> isAvailable() async {
    try {
      await _backend.read(storageKey);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<VaultSecrets?> read() async {
    final String? raw;
    try {
      raw = await _backend.read(storageKey);
    } catch (error) {
      throw SecretStoreUnavailable(
        reason: 'Системное хранилище секретов недоступно: $error',
        hint: installHint(),
      );
    }
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return VaultSecrets.fromJson(Map<String, dynamic>.from(decoded));
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> write(VaultSecrets secrets) async {
    try {
      await _backend.write(storageKey, jsonEncode(secrets.toJson()));
    } catch (error) {
      throw SecretStoreUnavailable(
        reason: 'Не удалось сохранить секреты в системное хранилище: $error',
        hint: installHint(),
      );
    }
  }

  @override
  Future<void> delete() async {
    try {
      await _backend.delete(storageKey);
    } catch (error) {
      throw SecretStoreUnavailable(
        reason: 'Не удалось удалить секреты из системного хранилища: $error',
        hint: installHint(),
      );
    }
  }
}
