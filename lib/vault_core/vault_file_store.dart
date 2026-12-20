import 'dart:io';

import 'vault_core.dart';

abstract interface class VaultStorage {
  Future<bool> get exists;
  Future<List<int>?> read();
  Future<void> write(List<int> envelope);
  Future<void> delete();
  Future<void> replaceWithBackup(List<int> envelope);
}

class MemoryVaultStorage implements VaultStorage {
  List<int>? _envelope;
  List<int>? backup;

  @override
  Future<bool> get exists async => _envelope != null;

  @override
  Future<List<int>?> read() async => _envelope == null ? null : [..._envelope!];

  @override
  Future<void> write(List<int> envelope) async => _envelope = [...envelope];

  @override
  Future<void> delete() async => _envelope = null;

  @override
  Future<void> replaceWithBackup(List<int> envelope) async {
    backup = _envelope == null ? null : [..._envelope!];
    await write(envelope);
  }
}

class VaultFileStore implements VaultStorage {
  VaultFileStore(this.file);

  final File file;

  Future<void> recover() async {
    final pending = File('${file.path}.pending');
    final backup = File('${file.path}.backup');
    if (await pending.exists()) await pending.delete();
    if (!await file.exists() && await backup.exists()) {
      await backup.rename(file.path);
    }
  }

  @override
  Future<bool> get exists => file.exists();

  @override
  Future<List<int>?> read() async {
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  @override
  Future<void> write(List<int> envelope) async {
    final parent = file.parent;
    await parent.create(recursive: true);
    final temporary = File('${file.path}.pending');
    try {
      await temporary.writeAsBytes(envelope, flush: true);
      if (Platform.isWindows && await file.exists()) {
        await file.delete();
      }
      await temporary.rename(file.path);
    } catch (_) {
      if (await temporary.exists()) await temporary.delete();
      throw const VaultException('Unable to persist vault');
    }
  }

  @override
  Future<void> delete() async {
    if (await file.exists()) await file.delete();
  }

  @override
  Future<void> replaceWithBackup(List<int> envelope) async {
    final backup = File('${file.path}.backup');
    final current = await read();
    if (current != null) await backup.writeAsBytes(current, flush: true);
    await write(envelope);
  }
}
