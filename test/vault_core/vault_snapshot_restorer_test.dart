import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/vault_attachment_store.dart';
import 'package:emblem_vault_mobile/vault_core/vault_core.dart';
import 'package:emblem_vault_mobile/vault_core/vault_file_store.dart';
import 'package:emblem_vault_mobile/vault_core/vault_snapshot.dart';
import 'package:emblem_vault_mobile/vault_core/vault_snapshot_restorer.dart';

const fastCore = VaultCore(
  kdf: VaultKdfParameters(memory: 8, iterations: 1, parallelism: 1),
);

Future<List<int>> envelopeWithItem(String title) async {
  final envelope = await fastCore.create('snapshot-pass');
  final session = await fastCore.unlock(envelope, 'snapshot-pass');
  session.add(VaultItem(id: title, title: title));
  final saved = await fastCore.save(session);
  session.lock();
  return saved;
}

void main() {
  test(
    'validates password before atomically replacing vault and attachments',
    () async {
      final vault = MemoryVaultStorage();
      final attachments = MemoryAttachmentStorage();
      await vault.write(await envelopeWithItem('old'));
      await attachments.write('old-blob', [1, 2]);
      final restorer = VaultSnapshotRestorer(
        vaultStorage: vault,
        attachmentStorage: attachments,
        core: fastCore,
      );
      final next = VaultSnapshot(
        envelope: await envelopeWithItem('new'),
        attachments: {
          'new-blob': [3, 4, 5],
        },
      );

      await restorer.restore(
        const VaultSnapshotCodec().encode(next),
        'snapshot-pass',
      );
      expect((await vault.read()), isNotEmpty);
      expect(await attachments.readAll(), {
        'new-blob': [3, 4, 5],
      });
    },
  );

  test('wrong snapshot password leaves current data untouched', () async {
    final vault = MemoryVaultStorage();
    final attachments = MemoryAttachmentStorage();
    final old = await envelopeWithItem('old');
    await vault.write(old);
    await attachments.write('old-blob', [1, 2]);
    final restorer = VaultSnapshotRestorer(
      vaultStorage: vault,
      attachmentStorage: attachments,
      core: fastCore,
    );
    final next = VaultSnapshot(
      envelope: await envelopeWithItem('new'),
      attachments: {
        'new-blob': [3],
      },
    );

    await expectLater(
      restorer.restore(const VaultSnapshotCodec().encode(next), 'wrong-pass'),
      throwsA(isA<VaultException>()),
    );
    expect(await vault.read(), old);
    expect(await attachments.readAll(), {
      'old-blob': [1, 2],
    });
  });
}
