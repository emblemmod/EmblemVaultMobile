import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/attachment_transfer.dart';
import 'package:emblem_vault_mobile/vault_core/biometric_unlock.dart';
import 'package:emblem_vault_mobile/vault_core/vault_attachment_store.dart';
import 'package:emblem_vault_mobile/vault_core/vault_controller.dart';
import 'package:emblem_vault_mobile/vault_core/vault_core.dart';
import 'package:emblem_vault_mobile/vault_core/vault_file_store.dart';
import 'package:emblem_vault_mobile/vault_core/vault_snapshot.dart';
import 'package:emblem_vault_mobile/vault_core/vault_snapshot_restorer.dart';

const fastCore = VaultCore(
  kdf: VaultKdfParameters(memory: 8, iterations: 1, parallelism: 1),
);

class FailingAttachmentStorage implements AttachmentStorage {
  FailingAttachmentStorage(this.delegate);

  final MemoryAttachmentStorage delegate;
  bool failWrite = false;
  bool failReplace = false;

  @override
  Future<void> write(String id, List<int> encrypted) {
    if (failWrite) throw const VaultException('simulated disk full');
    return delegate.write(id, encrypted);
  }

  @override
  Future<void> writeStream(String id, Stream<List<int>> chunks) =>
      delegate.writeStream(id, chunks);

  @override
  Future<List<int>?> read(String id) => delegate.read(id);

  @override
  Stream<List<int>> readStream(String id) => delegate.readStream(id);

  @override
  Future<Map<String, List<int>>> readAll() => delegate.readAll();

  @override
  Future<void> replaceAll(Map<String, List<int>> values) async {
    if (failReplace) throw const VaultException('simulated disk full');
    await delegate.replaceAll(values);
  }

  @override
  Future<void> delete(String id) => delegate.delete(id);
}

class FailingVaultStorage extends MemoryVaultStorage {
  bool failWrite = false;

  @override
  Future<void> write(List<int> envelope) async {
    if (failWrite) throw const VaultException('simulated rename failure');
    await super.write(envelope);
  }
}

class MutableGate implements BiometricGate {
  bool supported = true;
  bool authenticated = true;

  @override
  Future<bool> isSupported() async => supported;

  @override
  Future<bool> authenticate() async => authenticated;
}

class MutableSecrets implements SecretStore {
  String? value;

  @override
  Future<String?> read(String key) async => value;

  @override
  Future<void> write(String key, String value) async => this.value = value;

  @override
  Future<void> delete(String key) async => value = null;
}

void main() {
  test(
    'simulates disk-full during snapshot restore and preserves old data',
    () async {
      final vault = MemoryVaultStorage();
      final attachments = FailingAttachmentStorage(MemoryAttachmentStorage());
      final oldEnvelope = await fastCore.create('password');
      await vault.write(oldEnvelope);
      await attachments.write('old', [1, 2, 3]);
      attachments.failReplace = true;

      final snapshot = VaultSnapshot(
        envelope: await fastCore.create('password'),
        attachments: {
          'new': [4, 5],
        },
      );
      final restorer = VaultSnapshotRestorer(
        vaultStorage: vault,
        attachmentStorage: attachments,
        core: fastCore,
      );

      await expectLater(
        restorer.restore(
          const VaultSnapshotCodec().encode(snapshot),
          'password',
        ),
        throwsA(isA<VaultException>()),
      );
      expect(await vault.read(), oldEnvelope);
      expect(await attachments.delegate.readAll(), {
        'old': [1, 2, 3],
      });
    },
  );

  test('simulates a rename failure and removes pending vault output', () async {
    final directory = await Directory.systemTemp.createTemp(
      'emblem-fault-vault-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}${Platform.pathSeparator}vault.evlt');
    final store = VaultFileStore(file);
    await store.write([1, 2, 3]);
    final pending = File('${file.path}.pending');
    await pending.writeAsBytes([9], flush: true);
    await store.recover();
    expect(await pending.exists(), isFalse);
    expect(await store.read(), [1, 2, 3]);
  });

  test(
    'simulates biometric enrollment change by removing the secure secret',
    () async {
      final gate = MutableGate();
      final secrets = MutableSecrets();
      final service = BiometricUnlockService(gate: gate, store: secrets);
      final session = await fastCore.unlock(
        await fastCore.create('password'),
        'password',
      );
      expect(await service.enable(session), isTrue);
      await secrets.delete(BiometricUnlockService.secretKeyName);
      expect(await service.authenticatedKey(), isNull);
      session.lock();
    },
  );

  test('simulates file-provider loss by failing the source stream', () async {
    final envelope = await fastCore.create('password');
    final session = await fastCore.unlock(envelope, 'password');
    final source = Stream<List<int>>.error(
      const FileSystemException('provider revoked'),
    );
    final token = AttachmentCancellationToken();
    await expectLater(
      fastCore
          .encryptAttachmentStream(
            session,
            'provider-loss',
            source,
            cancellation: token,
          )
          .toList(),
      throwsA(anything),
    );
    session.lock();
  });

  test('simulates attachment disk-full and cleans the pending blob', () async {
    final vault = MemoryVaultStorage();
    final attachments = FailingAttachmentStorage(MemoryAttachmentStorage())
      ..failWrite = true;
    final controller = VaultController(
      storage: vault,
      core: fastCore,
      attachments: attachments,
    );
    await controller.initialize();
    await controller.create('password');
    await controller.add(VaultItem(id: 'item', title: 'Pending cleanup'));

    await expectLater(
      controller.addAttachment(
        itemId: 'item',
        name: 'full.bin',
        data: [1, 2, 3],
      ),
      throwsA(isA<VaultException>()),
    );
    expect(controller.items.single.attachments, isEmpty);
    expect(attachments.delegate.values, isEmpty);
    controller.dispose();
  });

  test(
    'simulates manifest write failure after attachment write and rolls back',
    () async {
      final vault = FailingVaultStorage();
      final attachments = FailingAttachmentStorage(MemoryAttachmentStorage());
      final controller = VaultController(
        storage: vault,
        core: fastCore,
        attachments: attachments,
      );
      await controller.initialize();
      await controller.create('password');
      await controller.add(VaultItem(id: 'item', title: 'Atomic add'));
      final before = await vault.read();
      vault.failWrite = true;

      await expectLater(
        controller.addAttachment(
          itemId: 'item',
          name: 'orphan.bin',
          data: [4, 5, 6],
        ),
        throwsA(isA<VaultException>()),
      );
      expect(await vault.read(), before);
      expect(controller.items.single.attachments, isEmpty);
      expect(attachments.delegate.values, isEmpty);
      controller.dispose();
    },
  );

  test(
    'simulates stream manifest write failure and rolls back metadata',
    () async {
      final vault = FailingVaultStorage();
      final attachments = FailingAttachmentStorage(MemoryAttachmentStorage());
      final controller = VaultController(
        storage: vault,
        core: fastCore,
        attachments: attachments,
      );
      await controller.initialize();
      await controller.create('password');
      await controller.add(VaultItem(id: 'item', title: 'Atomic stream add'));
      vault.failWrite = true;

      await expectLater(
        controller.addAttachmentStream(
          itemId: 'item',
          name: 'orphan-stream.bin',
          data: Stream.value([7, 8, 9]),
          size: 3,
        ),
        throwsA(isA<VaultException>()),
      );
      expect(controller.items.single.attachments, isEmpty);
      expect(attachments.delegate.values, isEmpty);
      controller.dispose();
    },
  );

  test(
    'simulates rekey storage failure and preserves old vault data',
    () async {
      final vault = FailingVaultStorage();
      final attachments = FailingAttachmentStorage(MemoryAttachmentStorage());
      final controller = VaultController(
        storage: vault,
        core: fastCore,
        attachments: attachments,
      );
      await controller.initialize();
      await controller.create('old-password');
      await controller.add(VaultItem(id: 'item', title: 'Keep me'));
      await controller.addAttachment(
        itemId: 'item',
        name: 'keep.txt',
        data: [1, 2, 3],
      );
      final oldEnvelope = await vault.read();
      final oldBlob = Map<String, List<int>>.from(attachments.delegate.values);
      vault.failWrite = true;

      await expectLater(
        controller.changeMasterPassword('old-password', 'new-password'),
        throwsA(isA<VaultException>()),
      );
      expect(await vault.read(), oldEnvelope);
      expect(attachments.delegate.values, oldBlob);
      expect(controller.items.single.title, 'Keep me');
      controller.dispose();
    },
  );

  test('simulates a large archive policy rejection', () {
    const codec = VaultSnapshotCodec(maxSnapshotBytes: 64);
    expect(
      () => codec.encode(
        VaultSnapshot(
          envelope: List<int>.filled(100, 1),
          attachments: const {},
        ),
      ),
      throwsA(isA<VaultException>()),
    );
  });
}
