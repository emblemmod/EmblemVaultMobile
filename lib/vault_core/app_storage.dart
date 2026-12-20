import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'auto_lock_policy.dart';
import 'transfer_limits.dart';
import 'user_preferences.dart';
import 'vault_attachment_store.dart';
import 'vault_file_store.dart';
import 'vault_snapshot.dart';

Future<Directory> _supportDirectory() => getApplicationSupportDirectory();

Future<VaultFileStore> createAppVaultStore() async {
  final directory = await _supportDirectory();
  return VaultFileStore(
    File('${directory.path}${Platform.pathSeparator}emblem-vault.evlt'),
  );
}

Future<VaultAttachmentFileStore> createAppAttachmentStore() async {
  final directory = await _supportDirectory();
  return VaultAttachmentFileStore(
    Directory('${directory.path}${Platform.pathSeparator}attachments'),
  );
}

Future<File> _settingsFile() async {
  final directory = await _supportDirectory();
  await directory.create(recursive: true);
  return File('${directory.path}${Platform.pathSeparator}settings.json');
}

Future<Map<String, dynamic>> _readSettings() async {
  final file = await _settingsFile();
  if (!await file.exists()) return {};
  try {
    final decoded = jsonDecode(await file.readAsString());
    return decoded is Map ? Map<String, dynamic>.from(decoded) : {};
  } catch (_) {
    return {};
  }
}

Future<void> _writeSettings(Map<String, dynamic> values) async {
  final file = await _settingsFile();
  final pending = File('${file.path}.pending');
  try {
    await pending.writeAsString(jsonEncode(values), flush: true);
    if (await file.exists()) await file.delete();
    await pending.rename(file.path);
  } finally {
    if (await pending.exists()) await pending.delete();
  }
}

Future<UserPreferences> loadUserPreferences() async =>
    UserPreferences.fromJson(await _readSettings());

Future<void> saveUserPreferences(UserPreferences preferences) async {
  final values = await _readSettings();
  values.addAll(preferences.normalized().toJson());
  await _writeSettings(values);
}

Future<TransferLimits> loadTransferLimits() async =>
    TransferLimits.fromJson(await _readSettings());

Future<void> saveTransferLimits(TransferLimits limits) async {
  final values = await _readSettings();
  values.addAll(limits.clamped().toJson());
  await _writeSettings(values);
}

Future<AutoLockPolicy> loadAutoLockPolicy() async {
  final value = (await _readSettings())['autoLockMinutes'];
  return value is int && AutoLockPolicy.options.contains(value)
      ? AutoLockPolicy(minutes: value)
      : const AutoLockPolicy();
}

Future<void> saveAutoLockPolicy(AutoLockPolicy policy) async {
  final values = await _readSettings();
  values['autoLockMinutes'] = policy.minutes;
  await _writeSettings(values);
}

Future<void> saveSnapshotSettings(VaultSnapshotSettings settings) async {
  final values = await _readSettings();
  values.addAll(settings.preferences.normalized().toJson());
  values.addAll(settings.limits.clamped().toJson());
  values['autoLockMinutes'] = settings.autoLockPolicy.minutes;
  await _writeSettings(values);
}
