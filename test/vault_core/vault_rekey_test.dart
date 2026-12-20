import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/attachment_transfer.dart';

import 'package:emblem_vault_mobile/vault_core/vault_attachment_store.dart';
import 'package:emblem_vault_mobile/vault_core/vault_controller.dart';
import 'package:emblem_vault_mobile/vault_core/vault_core.dart';
import 'package:emblem_vault_mobile/vault_core/vault_file_store.dart';

const fastCore = VaultCore(
  kdf: VaultKdfParameters(memory: 8, iterations: 1, parallelism: 1),
);

void main() {
  test(
    'changes master password by re-wrapping the stable data key',
    () async {
      final storage = MemoryVaultStorage();
      final attachments = MemoryAttachmentStorage();
      final controller = VaultController(
        storage: storage,
        core: fastCore,
        attachments: attachments,
      );
      await controller.initialize();
      await controller.create('old-password');
      await controller.add(VaultItem(id: 'item', title: 'Secure item'));
      final attachment = await controller.addAttachment(
        itemId: 'item',
        name: 'note.txt',
        data: [1, 2, 3],
      );
      final oldBlob = [...attachments.values[attachment.id]!];

      final progress = <AttachmentProgress>[];
      await controller.changeMasterPassword(
        'old-password',
        'new-password',
        onProgress: progress.add,
      );
      expect(progress.first.fraction, 0);
      expect(progress.last.fraction, 1);
      expect(await controller.readAttachment(attachment.id), [1, 2, 3]);
      expect(attachments.values[attachment.id], equals(oldBlob));
      controller.lock();

      final reloaded = VaultController(
        storage: storage,
        core: fastCore,
        attachments: attachments,
      );
      await reloaded.initialize();
      await expectLater(
        reloaded.unlock('old-password'),
        throwsA(isA<VaultException>()),
      );
      await reloaded.unlock('new-password');
      expect(reloaded.items.single.title, 'Secure item');
      reloaded.dispose();
      controller.dispose();
    },
  );

  test('wrong current password does not alter the vault', () async {
    final storage = MemoryVaultStorage();
    final attachments = MemoryAttachmentStorage();
    final controller = VaultController(
      storage: storage,
      core: fastCore,
      attachments: attachments,
    );
    await controller.initialize();
    await controller.create('old-password');
    final before = await storage.read();
    await expectLater(
      controller.changeMasterPassword('wrong-password', 'new-password'),
      throwsA(isA<VaultException>()),
    );
    expect(await storage.read(), before);
    controller.dispose();
  });
}
