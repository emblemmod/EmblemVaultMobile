import 'dart:async';

import 'package:flutter/services.dart';

abstract interface class ClipboardAdapter {
  Future<void> setText(String value);
  Future<String?> getText();
  Future<void> clear();
}

class FlutterClipboardAdapter implements ClipboardAdapter {
  @override
  Future<void> setText(String value) async {
    await Clipboard.setData(ClipboardData(text: value));
  }

  @override
  Future<String?> getText() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    return data?.text;
  }

  @override
  Future<void> clear() async {
    await Clipboard.setData(const ClipboardData(text: ''));
  }
}

class ClipboardGuard {
  ClipboardGuard({ClipboardAdapter? adapter})
    : adapter = adapter ?? FlutterClipboardAdapter();

  final ClipboardAdapter adapter;
  Timer? _timer;

  Future<void> copyAndClearIfUnchanged(
    String value, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    _timer?.cancel();
    await adapter.setText(value);
    _timer = Timer(timeout, () async {
      if (await adapter.getText() == value) await adapter.clear();
      _timer = null;
    });
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}
