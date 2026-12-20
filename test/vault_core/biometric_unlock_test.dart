import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/biometric_unlock.dart';
import 'package:emblem_vault_mobile/vault_core/vault_controller.dart';
import 'package:emblem_vault_mobile/vault_core/vault_core.dart';
import 'package:emblem_vault_mobile/vault_core/vault_file_store.dart';

class FakeGate implements BiometricGate {
  bool supported = true;
  bool authenticated = true;

  @override
  Future<bool> isSupported() async => supported;

  @override
  Future<bool> authenticate() async => authenticated;
}

class FakeSecretStore implements SecretStore {
  String? value;

  @override
  Future<String?> read(String key) async => value;

  @override
  Future<void> write(String key, String value) async => this.value = value;

  @override
  Future<void> delete(String key) async => value = null;
}

const fastCore = VaultCore(
  kdf: VaultKdfParameters(memory: 8, iterations: 1, parallelism: 1),
);

void main() {
  test(
    'stores only a derived key and can unlock after the session is locked',
    () async {
      final storage = MemoryVaultStorage();
      final gate = FakeGate();
      final secrets = FakeSecretStore();
      final service = BiometricUnlockService(gate: gate, store: secrets);
      final controller = VaultController(
        storage: storage,
        core: fastCore,
        biometric: service,
      );
      await controller.initialize();
      await controller.create('12345678');
      final enabled = await controller.enableBiometricUnlock();
      expect(enabled, isTrue);
      expect(secrets.value, isNotNull);

      controller.lock();
      expect(await controller.unlockBiometrically(), isTrue);
      expect(controller.isUnlocked, isTrue);
      controller.dispose();
    },
  );

  test('does not unlock when biometric authentication is canceled', () async {
    final storage = MemoryVaultStorage();
    final gate = FakeGate()..authenticated = false;
    final service = BiometricUnlockService(
      gate: gate,
      store: FakeSecretStore(),
    );
    final controller = VaultController(
      storage: storage,
      core: fastCore,
      biometric: service,
    );
    await controller.initialize();
    await controller.create('12345678');
    controller.lock();

    expect(await controller.unlockBiometrically(), isFalse);
    expect(controller.isUnlocked, isFalse);
    controller.dispose();
  });
}
