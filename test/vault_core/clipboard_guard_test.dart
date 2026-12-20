import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/clipboard_guard.dart';

class FakeClipboard implements ClipboardAdapter {
  String value = '';

  @override
  Future<void> setText(String value) async => this.value = value;

  @override
  Future<String?> getText() async => value;

  @override
  Future<void> clear() async => value = '';
}

void main() {
  test('clears copied value only when clipboard is unchanged', () async {
    final fake = FakeClipboard();
    final guard = ClipboardGuard(adapter: fake);
    await guard.copyAndClearIfUnchanged(
      'secret',
      timeout: const Duration(milliseconds: 10),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(fake.value, isEmpty);

    await guard.copyAndClearIfUnchanged(
      'secret',
      timeout: const Duration(milliseconds: 20),
    );
    fake.value = 'something else';
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(fake.value, 'something else');
    guard.dispose();
  });
}
