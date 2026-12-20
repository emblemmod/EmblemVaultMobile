import 'dart:isolate';

import 'vault_attachment_store.dart';
import 'vault_core.dart';
import 'vault_file_store.dart';
import 'vault_snapshot.dart';

Future<bool> _verifySnapshotEnvelopeInIsolate(
  Map<String, Object?> input,
) async {
  try {
    final session = await const VaultCore().unlock(
      List<int>.from(input['envelope']! as List<int>),
      input['password']! as String,
      totpFactor: input['totpFactor'] == null
          ? null
          : List<int>.from(input['totpFactor']! as List<int>),
    );
    session.lock();
    return true;
  } catch (_) {
    return false;
  }
}

class VaultSnapshotRestorer {
  const VaultSnapshotRestorer({
    required this.vaultStorage,
    required this.attachmentStorage,
    required this.core,
    this.codec = const VaultSnapshotCodec(),
  });

  final VaultStorage vaultStorage;
  final AttachmentStorage attachmentStorage;
  final VaultCore core;
  final VaultSnapshotCodec codec;

  Future<void> restore(
    List<int> snapshotBytes,
    String password, {
    List<int>? totpFactor,
    VaultSnapshot? decodedSnapshot,
  }) async {
    if (attachmentStorage is VaultAttachmentFileStore) {
      await (attachmentStorage as VaultAttachmentFileStore).recover();
    }
    if (vaultStorage is VaultFileStore) {
      await (vaultStorage as VaultFileStore).recover();
    }
    final snapshot = decodedSnapshot ?? codec.decode(snapshotBytes);
    final verified = await Isolate.run(
      () => _verifySnapshotEnvelopeInIsolate({
        'envelope': snapshot.envelope,
        'password': password,
        'totpFactor': totpFactor,
      }),
    );
    if (!verified) {
      throw const VaultException('Invalid snapshot master password');
    }

    final oldEnvelope = await vaultStorage.read();
    final oldAttachments = await attachmentStorage.readAll();
    try {
      if (oldEnvelope == null) {
        await vaultStorage.write(snapshot.envelope);
      } else {
        await vaultStorage.replaceWithBackup(snapshot.envelope);
      }
      await attachmentStorage.replaceAll(snapshot.attachments);
    } catch (error) {
      try {
        if (oldEnvelope == null) {
          await vaultStorage.delete();
        } else {
          await vaultStorage.write(oldEnvelope);
        }
        await attachmentStorage.replaceAll(oldAttachments);
      } catch (_) {
        throw const VaultException(
          'Restore failed and rollback was incomplete',
        );
      }
      throw error is VaultException
          ? error
          : const VaultException('Unable to restore vault snapshot');
    }
  }
}
