import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/auto_lock_policy.dart';

void main() {
  test('uses five minutes by default and accepts supported choices', () {
    const defaults = AutoLockPolicy();
    expect(defaults.minutes, 5);
    expect(defaults.duration, const Duration(minutes: 5));
    expect(AutoLockPolicy.options, containsAll([1, 5, 10, 15, 30, 60]));
  });
}
