import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/attachment_transfer.dart';
import 'package:emblem_vault_mobile/vault_core/vault_core.dart';

const fastCore = VaultCore(
  kdf: VaultKdfParameters(memory: 8, iterations: 1, parallelism: 1),
);

void main() {
  test('decrypts encrypted chunks as a stream', () async {
    final envelope = await fastCore.create('12345678');
    final session = await fastCore.unlock(envelope, '12345678');
    final data = List<int>.generate(13_000, (index) => index % 251);
    final encrypted = await fastCore.encryptAttachment(
      session,
      'stream',
      data,
      chunkSize: 4096,
    );
    final chunks = <List<int>>[];
    for (var offset = 0; offset < encrypted.length; offset += 37) {
      chunks.add(
        encrypted.sublist(offset, (offset + 37).clamp(0, encrypted.length)),
      );
    }
    final restored = <int>[];
    await for (final chunk in fastCore.decryptAttachmentStream(
      session,
      'stream',
      Stream.fromIterable(chunks),
    )) {
      restored.addAll(chunk);
    }
    expect(restored, data);
    session.lock();
  });

  test('stream decrypt cancellation is cooperative', () async {
    final envelope = await fastCore.create('12345678');
    final session = await fastCore.unlock(envelope, '12345678');
    final encrypted = await fastCore.encryptAttachment(
      session,
      'cancel-stream',
      List<int>.filled(9000, 4),
      chunkSize: 4096,
    );
    final token = AttachmentCancellationToken()..cancel();
    Future<void> consume() async {
      await for (final _ in fastCore.decryptAttachmentStream(
        session,
        'cancel-stream',
        Stream.value(encrypted),
        cancellation: token,
      )) {}
    }

    await expectLater(consume(), throwsA(isA<VaultException>()));
    session.lock();
  });
}
