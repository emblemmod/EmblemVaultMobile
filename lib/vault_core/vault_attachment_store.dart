import 'dart:async';
import 'dart:io';

import 'vault_core.dart';

abstract interface class AttachmentStorage {
  Future<void> write(String id, List<int> encrypted);
  Future<void> writeStream(String id, Stream<List<int>> encryptedChunks);
  Future<List<int>?> read(String id);
  Stream<List<int>> readStream(String id);
  Future<Map<String, List<int>>> readAll();
  Future<void> replaceAll(Map<String, List<int>> values);
  Future<void> delete(String id);
}

class MemoryAttachmentStorage implements AttachmentStorage {
  final Map<String, List<int>> values = {};

  @override
  Future<void> write(String id, List<int> encrypted) async {
    values[id] = [...encrypted];
  }

  @override
  Future<void> writeStream(String id, Stream<List<int>> encryptedChunks) async {
    final chunks = <int>[];
    await for (final chunk in encryptedChunks) {
      chunks.addAll(chunk);
    }
    await write(id, chunks);
  }

  @override
  Future<List<int>?> read(String id) async {
    final value = values[id];
    return value == null ? null : [...value];
  }

  @override
  Stream<List<int>> readStream(String id) async* {
    final value = values[id];
    if (value != null) yield [...value];
  }

  @override
  Future<Map<String, List<int>>> readAll() async => {
    for (final entry in values.entries) entry.key: [...entry.value],
  };

  @override
  Future<void> replaceAll(Map<String, List<int>> next) async {
    values
      ..clear()
      ..addAll({
        for (final entry in next.entries) entry.key: [...entry.value],
      });
  }

  @override
  Future<void> delete(String id) async => values.remove(id);
}

class VaultAttachmentFileStore implements AttachmentStorage {
  VaultAttachmentFileStore(this.directory);

  final Directory directory;

  File _file(String id) {
    if (id.isEmpty || id.contains(RegExp(r'[^a-zA-Z0-9_-]'))) {
      throw const VaultException('Invalid attachment id');
    }
    return File('${directory.path}${Platform.pathSeparator}$id.evat');
  }

  Future<void> recover() async {
    final pending = Directory('${directory.path}.restore-pending');
    final backup = Directory('${directory.path}.restore-backup');
    if (!await directory.exists() && await backup.exists()) {
      await backup.rename(directory.path);
    }
    if (await pending.exists()) await pending.delete(recursive: true);
  }

  @override
  Future<void> write(String id, List<int> encrypted) async {
    await directory.create(recursive: true);
    final target = _file(id);
    final pending = File('${target.path}.pending');
    try {
      await pending.writeAsBytes(encrypted, flush: true);
      if (await target.exists()) await target.delete();
      await pending.rename(target.path);
    } catch (_) {
      if (await pending.exists()) await pending.delete();
      throw const VaultException('Unable to persist attachment');
    }
  }

  @override
  Future<void> writeStream(String id, Stream<List<int>> encryptedChunks) async {
    await directory.create(recursive: true);
    final target = _file(id);
    final pending = File('${target.path}.pending');
    IOSink? sink;
    try {
      sink = pending.openWrite();
      await for (final chunk in encryptedChunks) {
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (await target.exists()) await target.delete();
      await pending.rename(target.path);
    } catch (_) {
      await sink?.close();
      if (await pending.exists()) await pending.delete();
      throw const VaultException('Unable to persist attachment');
    }
  }

  @override
  Future<List<int>?> read(String id) async {
    final target = _file(id);
    if (!await target.exists()) return null;
    return target.readAsBytes();
  }

  @override
  Stream<List<int>> readStream(String id) {
    final target = _file(id);
    return target.openRead();
  }

  @override
  Future<Map<String, List<int>>> readAll() async {
    if (!await directory.exists()) return {};
    final result = <String, List<int>>{};
    await for (final entity in directory.list()) {
      if (entity is! File || !entity.path.endsWith('.evat')) continue;
      final name = entity.uri.pathSegments.last;
      final id = name.substring(0, name.length - 5);
      _file(id);
      result[id] = await entity.readAsBytes();
    }
    return result;
  }

  @override
  Future<void> replaceAll(Map<String, List<int>> next) async {
    for (final id in next.keys) {
      _file(id);
    }
    final staging = Directory('${directory.path}.restore-pending');
    final backup = Directory('${directory.path}.restore-backup');
    if (await staging.exists()) await staging.delete(recursive: true);
    if (await backup.exists()) await backup.delete(recursive: true);
    try {
      await staging.create(recursive: true);
      for (final entry in next.entries) {
        final target = File(
          '${staging.path}${Platform.pathSeparator}${entry.key}.evat',
        );
        final pending = File('${target.path}.pending');
        await pending.writeAsBytes(entry.value, flush: true);
        await pending.rename(target.path);
      }
      if (await directory.exists()) await directory.rename(backup.path);
      await staging.rename(directory.path);
      if (await backup.exists()) await backup.delete(recursive: true);
    } catch (_) {
      if (await directory.exists()) await directory.delete(recursive: true);
      if (await backup.exists() && !await directory.exists()) {
        await backup.rename(directory.path);
      }
      if (await staging.exists()) await staging.delete(recursive: true);
      throw const VaultException('Unable to replace attachment storage');
    }
  }

  @override
  Future<void> delete(String id) async {
    final target = _file(id);
    if (await target.exists()) await target.delete();
  }
}
