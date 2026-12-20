import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/biometric_unlock.dart';
import 'package:emblem_vault_mobile/vault_core/totp_auth.dart';
import 'package:emblem_vault_mobile/vault_core/vault_attachment_store.dart';
import 'package:emblem_vault_mobile/vault_core/vault_controller.dart';
import 'package:emblem_vault_mobile/vault_core/vault_core.dart';
import 'package:emblem_vault_mobile/vault_core/vault_file_store.dart';

class SecretMemory implements SecretStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

void main() {
  test('disabling TOTP keeps the enrollment for later re-enable', () async {
    const core = VaultCore(
      kdf: VaultKdfParameters(memory: 8, iterations: 1, parallelism: 1),
    );
    final secrets = SecretMemory();
    final totp = TotpAuthService(store: secrets);
    final controller = VaultController(
      storage: MemoryVaultStorage(),
      core: core,
      totp: totp,
      attachments: MemoryAttachmentStorage(),
    );
    await controller.initialize();
    await controller.create('12345678');
    final setup = totp.beginSetup();
    final code = totp.codeAt(
      setup.secret,
      DateTime.now().millisecondsSinceEpoch ~/ 30000,
    );
    await controller.confirmTotpSetup(setup, '12345678', code);
    await controller.disableTotp('12345678', code);

    expect(await controller.totpEnabled, isFalse);
    expect(await controller.totpConfigured, isTrue);
    expect(await totp.currentSeedForCode(code), setup.secret);

    await controller.enableExistingTotp('12345678', code);
    expect(await controller.totpEnabled, isTrue);
    expect(await totp.currentSeedForCode(code), setup.secret);
    controller.dispose();
  });
}
