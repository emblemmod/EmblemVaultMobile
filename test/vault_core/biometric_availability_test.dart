import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/biometric_unlock.dart';

class FakeGate implements BiometricGate {
  bool supported;
  bool authenticated;
  FakeGate({this.supported = true, this.authenticated = true});
  @override
  Future<bool> isSupported() async => supported;
  @override
  Future<bool> authenticate() async => authenticated;
}

class FakeStore implements SecretStore {
  String? value;
  @override
  Future<String?> read(String key) async => value;
  @override
  Future<void> write(String key, String value) async => this.value = value;
  @override
  Future<void> delete(String key) async => value = null;
}

void main() {
  test('reports unsupported devices before showing an unlock prompt', () async {
    final gate = FakeGate(supported: false);
    final store = FakeStore();
    final service = BiometricUnlockService(gate: gate, store: store);
    expect(await service.isSupported, isFalse);
    expect(await service.authenticatedKey(), isNull);
    expect(store.value, isNull);
  });
}
