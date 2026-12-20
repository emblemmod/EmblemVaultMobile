import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/biometric_unlock.dart';
import 'package:emblem_vault_mobile/vault_core/totp_auth.dart';
import 'package:emblem_vault_mobile/vault_core/vault_controller.dart';
import 'package:emblem_vault_mobile/vault_core/vault_core.dart';
import 'package:emblem_vault_mobile/vault_core/vault_attachment_store.dart';
import 'package:emblem_vault_mobile/vault_core/vault_file_store.dart';
import 'package:emblem_vault_mobile/vault_core/vault_snapshot.dart';

VaultCore fastCore() => const VaultCore(
  kdf: VaultKdfParameters(memory: 1024, iterations: 1, parallelism: 1),
);

class MemorySecretStore implements SecretStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

void main() {
  test('matches RFC 6238 SHA-1 vector and accepts clock drift', () async {
    final store = MemorySecretStore();
    final service = TotpAuthService(
      store: store,
      clock: () => DateTime.fromMillisecondsSinceEpoch(59 * 1000, isUtc: true),
    );
    const secret = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ';

    expect(service.codeAt(secret, 1), '287082');
    final setup = TotpSetupData(
      secret: secret,
      provisioningUri: 'otpauth://totp/test',
      recoveryCodes: const ['ABCD-EFGH-IJKL-MNOP'],
    );
    await service.confirmSetup(setup, '287082');

    expect(await service.isEnabled, isTrue);
    expect(await service.verify('287082'), isTrue);
  });

  test('consumes each recovery code once', () async {
    final store = MemorySecretStore();
    final service = TotpAuthService(store: store);
    final setup = service.beginSetup();
    final code = service.codeAt(
      setup.secret,
      DateTime.now().millisecondsSinceEpoch ~/ 30000,
    );
    await service.confirmSetup(setup, code);

    final recovery = setup.recoveryCodes.first;
    expect(await service.verify(recovery), isTrue);
    expect(await service.verify(recovery), isFalse);
  });

  test('temporarily rate-limits repeated invalid codes', () async {
    var now = DateTime.fromMillisecondsSinceEpoch(60 * 1000, isUtc: true);
    final store = MemorySecretStore();
    final service = TotpAuthService(store: store, clock: () => now);
    final setup = service.beginSetup();
    await service.confirmSetup(setup, service.codeAt(setup.secret, 2));
    final valid = service.codeAt(setup.secret, 2);

    for (var attempt = 0; attempt < 5; attempt++) {
      expect(await service.verify('000000'), isFalse);
    }
    expect(await service.verify(valid), isFalse);
    now = now.add(const Duration(seconds: 31));
    expect(await service.verify(valid), isTrue);
  });

  test(
    'can replace a retained enrollment after two-step verification is disabled',
    () async {
      final store = MemorySecretStore();
      final totp = TotpAuthService(store: store);
      final controller = VaultController(
        storage: MemoryVaultStorage(),
        core: fastCore(),
        totp: totp,
        attachments: MemoryAttachmentStorage(),
      );
      await controller.initialize();
      await controller.create('12345678');

      final oldSetup = totp.beginSetup();
      final oldCode = totp.codeAt(
        oldSetup.secret,
        DateTime.now().millisecondsSinceEpoch ~/ 30000,
      );
      await controller.confirmTotpSetup(oldSetup, '12345678', oldCode);
      await controller.disableTotp('12345678', oldCode);

      final newSetup = totp.beginSetup();
      final newCode = totp.codeAt(
        newSetup.secret,
        DateTime.now().millisecondsSinceEpoch ~/ 30000,
      );
      await controller.replaceTotpSetup(newSetup, '12345678', newCode);
      expect(await totp.currentSeed(), newSetup.secret);
      controller.lock();
      await controller.unlock('12345678', totpCode: newCode);
      expect(controller.isUnlocked, isTrue);
      controller.dispose();
    },
  );

  test('requires TOTP for every password unlock when enabled', () async {
    final store = MemorySecretStore();
    final totp = TotpAuthService(store: store);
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
    final protectedEnvelope = await controller.storage.read();
    expect(protectedEnvelope, isNotNull);
    await expectLater(
      fastCore().unlock(protectedEnvelope!, '12345678'),
      throwsA(isA<VaultException>()),
    );
    await controller.changeMasterPassword(
      '12345678',
      '87654321',
      totpCode: code,
    );
    controller.lock();
    await expectLater(
      controller.unlock('12345678', totpCode: code),
      throwsA(isA<VaultException>()),
    );
    await controller.unlock('87654321', totpCode: code);
    expect(controller.isUnlocked, isTrue);
    controller.dispose();
  });

  test('exports TOTP requirement and requires TOTP during restore', () async {
    final sourceStore = MemorySecretStore();
    final sourceTotp = TotpAuthService(store: sourceStore);
    final source = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore(),
      totp: sourceTotp,
      attachments: MemoryAttachmentStorage(),
    );
    await source.initialize();
    await source.create('12345678');
    final sourceSetup = sourceTotp.beginSetup();
    final sourceCode = sourceTotp.codeAt(
      sourceSetup.secret,
      DateTime.now().millisecondsSinceEpoch ~/ 30000,
    );
    await source.confirmTotpSetup(sourceSetup, '12345678', sourceCode);
    await expectLater(source.exportSnapshot(), throwsA(isA<VaultException>()));
    final snapshotBytes = await source.exportSnapshot(
      totpCode: sourceCode,
      masterPassword: '12345678',
    );
    final snapshot = const VaultSnapshotCodec().decode(snapshotBytes);
    expect(snapshot.requiresTotp, isTrue);
    expect(snapshot.totpRecovery, hasLength(10));

    final targetTotp = TotpAuthService(store: sourceStore);
    final target = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore(),
      totp: targetTotp,
      attachments: MemoryAttachmentStorage(),
    );
    await target.initialize();
    await expectLater(
      target.restoreSnapshot(snapshotBytes, '12345678'),
      throwsA(isA<VaultException>()),
    );
    await target.restoreSnapshot(
      snapshotBytes,
      '12345678',
      totpCode: sourceCode,
    );
    await target.unlock('12345678', totpCode: sourceCode);
    expect(target.isUnlocked, isTrue);
    target.dispose();
    source.dispose();
  });

  test(
    'accepts the current snapshot OTP after the export code rotates',
    () async {
      final sourceStore = MemorySecretStore();
      final sourceTotp = TotpAuthService(
        store: sourceStore,
        clock: () =>
            DateTime.fromMillisecondsSinceEpoch(60 * 1000, isUtc: true),
      );
      final source = VaultController(
        storage: MemoryVaultStorage(),
        core: fastCore(),
        totp: sourceTotp,
        attachments: MemoryAttachmentStorage(),
      );
      await source.initialize();
      await source.create('12345678');
      final setup = sourceTotp.beginSetup();
      final exportCode = sourceTotp.codeAt(setup.secret, 2);
      await source.confirmTotpSetup(setup, '12345678', exportCode);
      final snapshotBytes = await source.exportSnapshot(
        totpCode: exportCode,
        masterPassword: '12345678',
      );
      final snapshot = const VaultSnapshotCodec().decode(snapshotBytes);
      expect(snapshot.recoverySeedEnvelope?['version'], '2');

      final targetTotp = TotpAuthService(
        store: MemorySecretStore(),
        clock: () =>
            DateTime.fromMillisecondsSinceEpoch(120 * 1000, isUtc: true),
      );
      final target = VaultController(
        storage: MemoryVaultStorage(),
        core: fastCore(),
        totp: targetTotp,
        attachments: MemoryAttachmentStorage(),
      );
      await target.initialize();
      final currentCode = targetTotp.codeAt(setup.secret, 4);
      expect(currentCode, isNot(exportCode));
      expect(
        await target.verifySnapshotTotpCode(
          snapshotBytes,
          '12345678',
          exportCode,
        ),
        isFalse,
      );
      expect(
        await target.verifySnapshotTotpCode(
          snapshotBytes,
          '12345678',
          currentCode,
        ),
        isTrue,
      );
      await target.restoreSnapshot(
        snapshotBytes,
        '12345678',
        totpCode: currentCode,
      );
      await target.unlock('12345678', totpCode: currentCode);
      expect(target.isUnlocked, isTrue);
      target.dispose();
      source.dispose();
    },
  );

  test('restores a standard snapshot with its source code when target enrollment differs', () async {
    final sourceStore = MemorySecretStore();
    final sourceTotp = TotpAuthService(store: sourceStore);
    final source = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore(),
      totp: sourceTotp,
      attachments: MemoryAttachmentStorage(),
    );
    await source.initialize();
    await source.create('12345678');
    final sourceSetup = sourceTotp.beginSetup();
    final sourceCode = sourceTotp.codeAt(
      sourceSetup.secret,
      DateTime.now().millisecondsSinceEpoch ~/ 30000,
    );
    await source.confirmTotpSetup(sourceSetup, '12345678', sourceCode);
    final snapshotBytes = await source.exportSnapshot(
      totpCode: sourceCode,
      masterPassword: '12345678',
    );

    final targetStore = MemorySecretStore();
    final targetTotp = TotpAuthService(store: targetStore);
    final target = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore(),
      totp: targetTotp,
      attachments: MemoryAttachmentStorage(),
    );
    await target.initialize();
    await target.create('12345678');
    final targetSetup = targetTotp.beginSetup();
    final targetCode = targetTotp.codeAt(
      targetSetup.secret,
      DateTime.now().millisecondsSinceEpoch ~/ 30000,
    );
    await target.confirmTotpSetup(targetSetup, '12345678', targetCode);
    await target.disableTotp('12345678', targetCode);
    expect(
      await target.verifySnapshotTotpCode(
        snapshotBytes,
        '12345678',
        sourceCode,
      ),
      isTrue,
    );

    await target.restoreSnapshot(
      snapshotBytes,
      '12345678',
      totpCode: sourceCode,
    );
    await target.unlock('12345678', totpCode: sourceCode);
    expect(target.isUnlocked, isTrue);
    target.dispose();
    source.dispose();
  });

  test(
    'snapshot authentication state remains authoritative during restore',
    () async {
      final source = VaultController(
        storage: MemoryVaultStorage(),
        core: fastCore(),
        totp: TotpAuthService(store: MemorySecretStore()),
        attachments: MemoryAttachmentStorage(),
      );
      await source.initialize();
      await source.create('12345678');
      final snapshotBytes = await source.exportSnapshot(
        masterPassword: '12345678',
      );

      final targetTotp = TotpAuthService(store: MemorySecretStore());
      final target = VaultController(
        storage: MemoryVaultStorage(),
        core: fastCore(),
        totp: targetTotp,
        attachments: MemoryAttachmentStorage(),
      );
      await target.initialize();
      await target.create('12345678');
      final setup = targetTotp.beginSetup();
      final code = targetTotp.codeAt(
        setup.secret,
        DateTime.now().millisecondsSinceEpoch ~/ 30000,
      );
      await target.confirmTotpSetup(setup, '12345678', code);

      await target.restoreSnapshot(snapshotBytes, '12345678');
      expect(await target.totpEnabled, isFalse);
      await target.unlock('12345678');
      expect(target.isUnlocked, isTrue);
      target.dispose();
      source.dispose();
    },
  );

  test('advanced snapshots require their dedicated recovery code', () async {
    final sourceStore = MemorySecretStore();
    final sourceTotp = TotpAuthService(store: sourceStore);
    final source = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore(),
      totp: sourceTotp,
      attachments: MemoryAttachmentStorage(),
    );
    await source.initialize();
    await source.create('12345678');
    final setup = sourceTotp.beginSetup();
    final code = sourceTotp.codeAt(
      setup.secret,
      DateTime.now().millisecondsSinceEpoch ~/ 30000,
    );
    await source.confirmTotpSetup(setup, '12345678', code);
    final exported = await source.exportSnapshotBundle(
      totpCode: code,
      masterPassword: '12345678',
      advancedSecurity: true,
    );
    expect(exported.recoveryCode, isNotNull);
    final snapshot = const VaultSnapshotCodec().decode(exported.bytes);
    expect(snapshot.securityProfile, 'advanced');
    expect(snapshot.recoveryCodeEnvelope, isNotNull);
    expect(snapshot.recoverySeedEnvelope, isNotNull);

    final target = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore(),
      totp: TotpAuthService(store: MemorySecretStore()),
      attachments: MemoryAttachmentStorage(),
    );
    await target.initialize();
    await expectLater(
      target.restoreSnapshot(
        exported.bytes,
        '12345678',
        recoveryCode: 'AAAA-AAAA-AAAA-AAAA-AAAA-AAAA',
      ),
      throwsA(isA<VaultException>()),
    );
    await target.restoreSnapshot(
      exported.bytes,
      '12345678',
      recoveryCode: exported.recoveryCode,
    );
    final restoredCode = sourceTotp.codeAt(
      setup.secret,
      DateTime.now().millisecondsSinceEpoch ~/ 30000,
    );
    await target.unlock('12345678', totpCode: restoredCode);
    expect(target.isUnlocked, isTrue);
    target.dispose();
    source.dispose();
  });

  test('advanced restore with retained enrollment does not require a code when target two-step is off', () async {
    final sourceStore = MemorySecretStore();
    final sourceTotp = TotpAuthService(store: sourceStore);
    final source = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore(),
      totp: sourceTotp,
      attachments: MemoryAttachmentStorage(),
    );
    await source.initialize();
    await source.create('12345678');
    final setup = sourceTotp.beginSetup();
    final code = sourceTotp.codeAt(
      setup.secret,
      DateTime.now().millisecondsSinceEpoch ~/ 30000,
    );
    await source.confirmTotpSetup(setup, '12345678', code);
    final exported = await source.exportSnapshotBundle(
      totpCode: code,
      masterPassword: '12345678',
      advancedSecurity: true,
    );
    final target = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore(),
      totp: TotpAuthService(store: sourceStore),
      attachments: MemoryAttachmentStorage(),
    );
    await target.initialize();
    await target.restoreSnapshot(
      exported.bytes,
      '12345678',
      recoveryCode: exported.recoveryCode,
    );
    expect(target.status, VaultControllerStatus.locked);
    expect(await target.totpConfigured, isTrue);
    target.dispose();
    source.dispose();
  });

  test(
    'restores on a reinstalled device with recovery code and new TOTP',
    () async {
      final sourceStore = MemorySecretStore();
      final sourceTotp = TotpAuthService(store: sourceStore);
      final source = VaultController(
        storage: MemoryVaultStorage(),
        core: fastCore(),
        totp: sourceTotp,
        attachments: MemoryAttachmentStorage(),
      );
      await source.initialize();
      await source.create('12345678');
      final sourceSetup = sourceTotp.beginSetup();
      final sourceCode = sourceTotp.codeAt(
        sourceSetup.secret,
        DateTime.now().millisecondsSinceEpoch ~/ 30000,
      );
      await source.confirmTotpSetup(sourceSetup, '12345678', sourceCode);
      final snapshotBytes = await source.exportSnapshot(
        totpCode: sourceCode,
        masterPassword: '12345678',
      );

      final targetStore = MemorySecretStore();
      final targetTotp = TotpAuthService(store: targetStore);
      final target = VaultController(
        storage: MemoryVaultStorage(),
        core: fastCore(),
        totp: targetTotp,
        attachments: MemoryAttachmentStorage(),
      );
      await target.initialize();
      await target.restoreSnapshot(
        snapshotBytes,
        '12345678',
        totpCode: sourceCode,
      );
      await target.unlock('12345678', totpCode: sourceCode);
      expect(target.isUnlocked, isTrue);
      target.dispose();
      source.dispose();
    },
  );
}
