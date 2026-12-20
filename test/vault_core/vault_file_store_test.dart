import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/vault_file_store.dart';

void main() {
  test(
    'writes encrypted bytes through a pending file and reads them back',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'emblem-vault-store-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final store = VaultFileStore(File('${directory.path}/vault.evlt'));

      await store.write([1, 2, 3, 4]);
      expect(await store.exists, isTrue);
      expect(await store.read(), [1, 2, 3, 4]);
      expect(
        await File('${directory.path}/vault.evlt.pending').exists(),
        isFalse,
      );
    },
  );

  test('keeps a backup when replacing an existing vault', () async {
    final directory = await Directory.systemTemp.createTemp(
      'emblem-vault-store-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/vault.evlt');
    final store = VaultFileStore(file);

    await store.write([1]);
    await store.replaceWithBackup([2]);

    expect(await store.read(), [2]);
    expect(await File('${file.path}.backup').readAsBytes(), [1]);
  });
}
