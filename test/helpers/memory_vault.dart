import 'package:music/core/security/secret_vault.dart';

class MemoryVault implements SecretVault {
  MemoryVault({this.available = true});
  bool available;
  VaultSecrets? stored;

  @override
  Future<bool> isAvailable() async => available;
  @override
  Future<VaultSecrets?> read() async {
    if (!available) {
      throw const SecretStoreUnavailable(
        reason: 'keyring unavailable',
        hint: 'use memory',
      );
    }
    return stored;
  }

  @override
  Future<void> write(VaultSecrets secrets) async {
    if (!available) {
      throw const SecretStoreUnavailable(
        reason: 'keyring unavailable',
        hint: 'use memory',
      );
    }
    stored = secrets;
  }

  @override
  Future<void> delete() async {
    stored = null;
  }
}
