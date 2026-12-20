import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/auto_lock_policy.dart';
import 'package:emblem_vault_mobile/vault_core/transfer_limits.dart';
import 'package:emblem_vault_mobile/vault_core/user_preferences.dart';
import 'package:emblem_vault_mobile/vault_core/vault_attachment_store.dart';
import 'package:emblem_vault_mobile/vault_core/vault_controller.dart';
import 'package:emblem_vault_mobile/vault_core/vault_core.dart';
import 'package:emblem_vault_mobile/vault_core/vault_file_store.dart';
import 'package:emblem_vault_mobile/vault_core/vault_snapshot.dart';

const fastCore = VaultCore(
  kdf: VaultKdfParameters(memory: 8, iterations: 1, parallelism: 1),
);

void main() {
  test(
    'exports the encrypted manifest and referenced encrypted attachments',
    () async {
      final controller = VaultController(
        storage: MemoryVaultStorage(),
        core: fastCore,
        attachments: MemoryAttachmentStorage(),
      );
      await controller.initialize();
      await controller.create('12345678');
      await controller.add(VaultItem(id: 'item', title: 'Snapshot item'));
      await controller.addAttachment(
        itemId: 'item',
        name: 'note.txt',
        data: [1, 2, 3],
      );

      final snapshot = await controller.exportSnapshot();
      final decoded = const VaultSnapshotCodec().decode(snapshot);
      expect(decoded.envelope, isNotEmpty);
      expect(decoded.attachments, hasLength(1));
      controller.dispose();
    },
  );

  test('exports the selected user settings with the snapshot', () async {
    final controller = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore,
      attachments: MemoryAttachmentStorage(),
    );
    await controller.initialize();
    await controller.create('12345678');
    final bytes = await controller.exportSnapshot(
      masterPassword: '12345678',
      settings: VaultSnapshotSettings(
        preferences: const UserPreferences(
          languageCode: 'en',
          themeMode: 'dark',
          advancedSecurityEnabled: true,
        ),
        limits: TransferLimits.defaults,
        autoLockPolicy: const AutoLockPolicy(minutes: 15),
      ),
    );
    final settings = const VaultSnapshotCodec().decode(bytes).settings;
    expect(settings?.preferences.languageCode, 'en');
    expect(settings?.preferences.themeMode, 'dark');
    expect(settings?.preferences.advancedSecurityEnabled, isTrue);
    expect(settings?.autoLockPolicy.minutes, 15);
    expect(
      const VaultSnapshotCodec().decode(bytes).masterPasswordVerifier,
      isNotNull,
    );
    controller.dispose();
  });
}
