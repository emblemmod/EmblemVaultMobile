import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/vault_attachment_store.dart';
import 'package:emblem_vault_mobile/vault_core/vault_controller.dart';
import 'package:emblem_vault_mobile/vault_core/vault_core.dart';
import 'package:emblem_vault_mobile/vault_core/vault_file_store.dart';

const fastCore = VaultCore(
  kdf: VaultKdfParameters(memory: 8, iterations: 1, parallelism: 1),
);

void main() {
  test('controller persists and reads encrypted attachment bytes', () async {
    final controller = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore,
      attachments: MemoryAttachmentStorage(),
    );
    await controller.initialize();
    await controller.create('12345678');
    await controller.add(VaultItem(id: 'item-1', title: 'Documents'));

    final attachment = await controller.addAttachment(
      itemId: 'item-1',
      name: 'note.txt',
      mimeType: 'text/plain',
      data: [1, 2, 3, 4, 5],
    );
    expect(attachment.size, 5);
    expect(await controller.readAttachment(attachment.id), [1, 2, 3, 4, 5]);
    expect(controller.items.single.attachments.single.name, 'note.txt');

    await controller.removeAttachment('item-1', attachment.id);
    expect(controller.items.single.attachments, isEmpty);
    controller.dispose();
  });

  test('removes multiple attachments in one metadata transaction', () async {
    final controller = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore,
      attachments: MemoryAttachmentStorage(),
    );
    await controller.initialize();
    await controller.create('12345678');
    await controller.add(VaultItem(id: 'item-1', title: 'Documents'));
    final first = await controller.addAttachment(
      itemId: 'item-1',
      name: 'one.txt',
      data: [1],
    );
    final second = await controller.addAttachment(
      itemId: 'item-1',
      name: 'two.txt',
      data: [2],
    );

    await controller.removeAttachments('item-1', [first.id, second.id]);
    expect(controller.items.single.attachments, isEmpty);
    expect(await controller.attachments!.read(first.id), isNull);
    expect(await controller.attachments!.read(second.id), isNull);
    controller.dispose();
  });
}
