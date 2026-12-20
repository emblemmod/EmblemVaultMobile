import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/vault_controller.dart';
import 'package:emblem_vault_mobile/vault_core/vault_core.dart';
import 'package:emblem_vault_mobile/vault_core/vault_file_store.dart';

VaultCore fastCore() => const VaultCore(
  kdf: VaultKdfParameters(memory: 1024, iterations: 1, parallelism: 1),
);

void main() {
  test('controller creates, saves, locks, and reloads a vault', () async {
    final storage = MemoryVaultStorage();
    final controller = VaultController(storage: storage, core: fastCore());
    await controller.initialize();
    expect(controller.status, VaultControllerStatus.needsCreation);

    await controller.create('12345678');
    expect(controller.isUnlocked, isTrue);
    await controller.add(VaultItem(id: 'one', title: 'First item'));
    controller.lock();
    expect(controller.isUnlocked, isFalse);

    final reloaded = VaultController(storage: storage, core: fastCore());
    await reloaded.initialize();
    expect(reloaded.status, VaultControllerStatus.locked);
    await reloaded.unlock('12345678');
    expect(reloaded.items.single.title, 'First item');
    reloaded.dispose();
    controller.dispose();
  });

  test(
    'controller reports wrong password without exposing a session',
    () async {
      final storage = MemoryVaultStorage();
      final first = VaultController(storage: storage, core: fastCore());
      await first.initialize();
      await first.create('12345678');
      first.lock();

      final second = VaultController(storage: storage, core: fastCore());
      await second.initialize();
      await expectLater(
        second.unlock('87654321'),
        throwsA(isA<VaultException>()),
      );
      expect(second.session, isNull);
      expect(second.status, VaultControllerStatus.locked);
      second.dispose();
      first.dispose();
    },
  );
}
