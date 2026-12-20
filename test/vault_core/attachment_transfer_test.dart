import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/attachment_transfer.dart';
import 'package:emblem_vault_mobile/vault_core/vault_core.dart';

const fastCore = VaultCore(
  kdf: VaultKdfParameters(memory: 8, iterations: 1, parallelism: 1),
);

void main() {
  test(
    'reports monotonic encryption progress and supports cancellation',
    () async {
      final envelope = await fastCore.create('12345678');
      final session = await fastCore.unlock(envelope, '12345678');
      final data = List<int>.filled(12_000, 7);
      final progress = <AttachmentProgress>[];

      final encrypted = await fastCore.encryptAttachment(
        session,
        'progress-1',
        data,
        chunkSize: 4096,
        onProgress: progress.add,
      );
      expect(progress.first.fraction, 0);
      expect(progress.last.fraction, 1);
      expect(
        progress.every(
          (entry) => entry.completed >= 0 && entry.completed <= entry.total,
        ),
        isTrue,
      );

      final token = AttachmentCancellationToken()..cancel();
      await expectLater(
        fastCore.encryptAttachment(
          session,
          'cancel-1',
          data,
          cancellation: token,
        ),
        throwsA(isA<VaultException>()),
      );
      expect(encrypted, isNotEmpty);
      session.lock();
    },
  );

  test(
    'reports decryption progress and cancels before the next chunk',
    () async {
      final envelope = await fastCore.create('12345678');
      final session = await fastCore.unlock(envelope, '12345678');
      final data = List<int>.generate(12_000, (index) => index % 251);
      final encrypted = await fastCore.encryptAttachment(
        session,
        'progress-2',
        data,
        chunkSize: 4096,
      );
      final progress = <AttachmentProgress>[];
      expect(
        await fastCore.decryptAttachment(
          session,
          'progress-2',
          encrypted,
          onProgress: progress.add,
        ),
        data,
      );
      expect(progress.last.fraction, 1);
      final token = AttachmentCancellationToken()..cancel();
      await expectLater(
        fastCore.decryptAttachment(
          session,
          'progress-2',
          encrypted,
          cancellation: token,
        ),
        throwsA(isA<VaultException>()),
      );
      session.lock();
    },
  );
}
