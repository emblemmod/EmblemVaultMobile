import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/attachment_transfer.dart';
import 'package:emblem_vault_mobile/vault_core/vault_controller.dart';
import 'package:emblem_vault_mobile/vault_core/vault_core.dart';
import 'package:emblem_vault_mobile/vault_core/vault_attachment_store.dart';
import 'package:emblem_vault_mobile/vault_core/vault_file_store.dart';

const fastCore = VaultCore(
  kdf: VaultKdfParameters(memory: 8, iterations: 1, parallelism: 1),
);

void main() {
  test('streams source chunks into encrypted attachment storage', () async {
    final storage = MemoryVaultStorage();
    final attachments = MemoryAttachmentStorage();
    final controller = VaultController(
      storage: storage,
      core: fastCore,
      attachments: attachments,
    );
    await controller.initialize();
    await controller.create('12345678');
    await controller.add(VaultItem(id: 'item', title: 'Streamed'));

    final source = Stream<List<int>>.fromIterable([
      List<int>.filled(3000, 1),
      List<int>.filled(5000, 2),
      List<int>.filled(2000, 3),
    ]);
    final progress = <AttachmentProgress>[];
    final attachment = await controller.addAttachmentStream(
      itemId: 'item',
      name: 'stream.bin',
      data: source,
      size: 10000,
      onProgress: progress.add,
    );
    expect(progress.last.fraction, 1);
    expect((await controller.readAttachment(attachment.id)).length, 10000);
    controller.dispose();
  });

  test('canceled stream leaves no attachment metadata or file', () async {
    final storage = MemoryVaultStorage();
    final attachments = MemoryAttachmentStorage();
    final controller = VaultController(
      storage: storage,
      core: fastCore,
      attachments: attachments,
    );
    await controller.initialize();
    await controller.create('12345678');
    await controller.add(VaultItem(id: 'item', title: 'Cancel'));
    final token = AttachmentCancellationToken()..cancel();

    await expectLater(
      controller.addAttachmentStream(
        itemId: 'item',
        name: 'cancel.bin',
        data: Stream.value(List<int>.filled(5000, 4)),
        size: 5000,
        cancellation: token,
      ),
      throwsA(isA<VaultException>()),
    );
    expect(controller.items.single.attachments, isEmpty);
    expect(attachments.values, isEmpty);
    controller.dispose();
  });
}
