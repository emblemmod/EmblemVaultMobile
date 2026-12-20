import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/transfer_limits.dart';

void main() {
  test('keeps current defaults and clamps custom values to hard caps', () {
    expect(TransferLimits.defaults.importBytes, 128 * 1024 * 1024);
    final limits = TransferLimits.defaults.copyWith(
      importBytes: 10 * 1024 * 1024 * 1024,
      imageDecodePixels: 100 * 1000 * 1000,
    );
    expect(limits.importBytes, TransferLimits.hardCaps.importBytes);
    expect(limits.imageDecodePixels, TransferLimits.hardCaps.imageDecodePixels);
  });

  test('round-trips settings and exposes device presets', () {
    final performance = TransferLimits.preset('performance');
    final restored = TransferLimits.fromJsonString(performance.toJsonString());
    expect(restored.imagePreviewBytes, performance.imagePreviewBytes);
    expect(
      TransferLimits.preset('economy').imagePreviewBytes,
      lessThan(TransferLimits.defaults.imagePreviewBytes),
    );
  });
}
