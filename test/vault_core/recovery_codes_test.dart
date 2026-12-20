import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/biometric_unlock.dart';
import 'package:emblem_vault_mobile/vault_core/totp_auth.dart';
import 'package:emblem_vault_mobile/vault_core/vault_attachment_store.dart';
import 'package:emblem_vault_mobile/vault_core/vault_controller.dart';
import 'package:emblem_vault_mobile/vault_core/vault_core.dart';
import 'package:emblem_vault_mobile/vault_core/vault_file_store.dart';

class MemorySecretStore implements SecretStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

VaultCore fastCore() => const VaultCore(
  kdf: VaultKdfParameters(memory: 1024, iterations: 1, parallelism: 1),
);

void main() {
  test('regenerating recovery codes invalidates the old set', () async {
    final store = MemorySecretStore();
    final service = TotpAuthService(store: store);
    final setup = service.beginSetup();
    final code = service.codeAt(
      setup.secret,
      DateTime.now().millisecondsSinceEpoch ~/ 30000,
    );
    await service.confirmSetup(setup, code);

    final replacement = await service.regenerateRecoveryCodes();
    expect(replacement, hasLength(10));
    expect(await service.verify(setup.recoveryCodes.first), isFalse);
    expect(await service.verify(replacement.first), isTrue);
    expect(await service.recoveryCodeCount, 9);
  });

  test(
    'requires master password and current TOTP to regenerate codes',
    () async {
      final secrets = MemorySecretStore();
      final totp = TotpAuthService(store: secrets);
      final controller = VaultController(
        storage: MemoryVaultStorage(),
        core: fastCore(),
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

      await expectLater(
        controller.regenerateRecoveryCodes('wrong-password', code),
        throwsA(isA<VaultException>()),
      );
      await expectLater(
        controller.regenerateRecoveryCodes('12345678', '000000'),
        throwsA(isA<VaultException>()),
      );
      final replacement = await controller.regenerateRecoveryCodes(
        '12345678',
        code,
      );
      expect(replacement, hasLength(10));
      expect(await controller.recoveryCodeCount, 10);
      controller.dispose();
    },
  );

  test(
    'automatically renews codes after unlocking with the last code',
    () async {
      final secrets = MemorySecretStore();
      final totp = TotpAuthService(store: secrets);
      final controller = VaultController(
        storage: MemoryVaultStorage(),
        core: fastCore(),
        totp: totp,
        attachments: MemoryAttachmentStorage(),
      );
      await controller.initialize();
      await controller.create('12345678');
      final setup = totp.beginSetup();
      final currentCode = totp.codeAt(
        setup.secret,
        DateTime.now().millisecondsSinceEpoch ~/ 30000,
      );
      await controller.confirmTotpSetup(setup, '12345678', currentCode);
      for (final recoveryCode in setup.recoveryCodes.take(9)) {
        expect(await totp.verify(recoveryCode), isTrue);
      }
      controller.lock();
      await controller.unlock('12345678', totpCode: setup.recoveryCodes.last);
      expect(controller.recoveryRenewalRequired, isTrue);
      final replacement = await controller.renewRecoveryCodesAfterUnlock();
      expect(replacement, hasLength(10));
      expect(controller.recoveryRenewalRequired, isFalse);
      expect(await totp.verify(setup.recoveryCodes.last), isFalse);
      expect(await controller.recoveryCodeCount, 10);
      controller.dispose();
    },
  );
}
