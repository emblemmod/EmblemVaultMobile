import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

import 'vault_core.dart';

abstract interface class BiometricGate {
  Future<bool> isSupported();
  Future<bool> authenticate();
}

abstract interface class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class PlatformBiometricGate implements BiometricGate {
  PlatformBiometricGate({LocalAuthentication? authentication})
    : authentication = authentication ?? LocalAuthentication();

  final LocalAuthentication authentication;

  @override
  Future<bool> isSupported() async {
    try {
      return await authentication.isDeviceSupported() &&
          await authentication.canCheckBiometrics;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> authenticate() async {
    try {
      return await authentication.authenticate(
        localizedReason: 'Authenticate to unlock Emblem Vault',
        biometricOnly: false,
        sensitiveTransaction: true,
        persistAcrossBackgrounding: true,
      );
    } catch (_) {
      return false;
    }
  }
}

class PlatformSecretStore implements SecretStore {
  PlatformSecretStore({FlutterSecureStorage? storage})
    : storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage storage;

  @override
  Future<String?> read(String key) => storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => storage.delete(key: key);
}

class BiometricUnlockService {
  BiometricUnlockService({required this.gate, required this.store});

  static const secretKeyName = 'emblem_vault_derived_key_v1';

  final BiometricGate gate;
  final SecretStore store;

  Future<bool> get isEnabled async => await store.read(secretKeyName) != null;

  Future<bool> get isAvailable async =>
      await gate.isSupported() && await isEnabled;

  Future<bool> get isSupported async => gate.isSupported();

  Future<bool> enable(VaultSession session) async {
    if (!await gate.isSupported() || !await gate.authenticate()) return false;
    final key = await session.copyKeyBytes();
    try {
      await store.write(secretKeyName, base64Url.encode(key));
      return true;
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  Future<void> disable() => store.delete(secretKeyName);

  Future<List<int>?> authenticatedKey() async {
    if (!await gate.isSupported() || !await gate.authenticate()) return null;
    final encoded = await store.read(secretKeyName);
    if (encoded == null) return null;
    try {
      return base64Url.decode(encoded);
    } catch (_) {
      await disable();
      throw const VaultException('Invalid biometric unlock data');
    }
  }
}
