import 'dart:convert';

import 'package:archive/archive.dart' as encrypted_archive;
import 'package:archive_plus/archive_plus.dart';
import 'package:crypto/crypto.dart' as crypto;

import 'vault_core.dart';
import 'vault_snapshot.dart';

class VaultSnapshotBundle {
  const VaultSnapshotBundle({
    required this.snapshotBytes,
    required this.recoveryCode,
    required this.securityProfile,
  });

  final List<int> snapshotBytes;
  final String? recoveryCode;
  final String securityProfile;
}

class VaultSnapshotBundleCodec {
  const VaultSnapshotBundleCodec({this.maxBundleBytes = 160 * 1024 * 1024});

  static const magic = 'EVSB';
  static const version = 1;
  static const snapshotEntryName = 'snapshot.evsn';
  static const recoveryEntryName = 'recovery-code.txt';
  static const manifestEntryName = 'manifest.json';

  final int maxBundleBytes;

  List<int> encode({
    required List<int> snapshotBytes,
    String? recoveryCode,
    String? password,
  }) {
    if (snapshotBytes.isEmpty || snapshotBytes.length > maxBundleBytes) {
      throw const VaultException('Snapshot bundle is too large');
    }
    final snapshot = const VaultSnapshotCodec().decode(snapshotBytes);
    if (snapshot.securityProfile == 'advanced' &&
        (recoveryCode == null || recoveryCode.trim().isEmpty)) {
      throw const VaultException(
        'Advanced snapshot bundle recovery code is missing',
      );
    }
    if (snapshot.securityProfile == 'standard' && recoveryCode != null) {
      throw const VaultException(
        'Standard snapshot cannot contain an Advanced recovery code',
      );
    }
    final normalizedRecovery = recoveryCode?.trim();
    final manifest = <String, dynamic>{
      'magic': magic,
      'version': version,
      'securityProfile': snapshot.securityProfile,
      'snapshotEntry': snapshotEntryName,
      'snapshotSha256': crypto.sha256.convert(snapshotBytes).toString(),
      'hasRecoveryCode': normalizedRecovery != null,
      if (normalizedRecovery != null) 'recoveryEntry': recoveryEntryName,
    };
    final encoded = password == null || password.isEmpty
        ? _encodePlainBundle(
            manifest: manifest,
            snapshotBytes: snapshotBytes,
            recoveryCode: normalizedRecovery,
          )
        : _encodePasswordBundle(
            manifest: manifest,
            snapshotBytes: snapshotBytes,
            recoveryCode: normalizedRecovery,
            password: password,
          );
    if (encoded.length > maxBundleBytes) {
      throw const VaultException('Snapshot bundle is too large');
    }
    return encoded;
  }

  List<int> _encodePlainBundle({
    required Map<String, dynamic> manifest,
    required List<int> snapshotBytes,
    required String? recoveryCode,
  }) {
    final builder = ArchivePlus.builder()
      ..addText(manifestEntryName, jsonEncode(manifest))
      ..addBytes(snapshotEntryName, snapshotBytes);
    if (recoveryCode != null) {
      builder.addText(recoveryEntryName, '$recoveryCode\n');
    }
    return builder.encodeZip();
  }

  List<int> _encodePasswordBundle({
    required Map<String, dynamic> manifest,
    required List<int> snapshotBytes,
    required String? recoveryCode,
    required String password,
  }) {
    final archive = encrypted_archive.Archive()
      ..add(
        encrypted_archive.ArchiveFile.string(
          manifestEntryName,
          jsonEncode(manifest),
        ),
      )
      ..add(
        encrypted_archive.ArchiveFile.bytes(snapshotEntryName, snapshotBytes),
      );
    if (recoveryCode != null) {
      archive.add(
        encrypted_archive.ArchiveFile.string(
          recoveryEntryName,
          '$recoveryCode\n',
        ),
      );
    }
    return encrypted_archive.ZipEncoder(password: password)
        .encodeBytes(archive);
  }

  List<int> _entryBytes(dynamic entry) {
    try {
      return List<int>.from(entry.bytes as Iterable);
    } catch (_) {
      final bytes = entry.readBytes();
      if (bytes == null) {
        throw const VaultException('Snapshot bundle entry missing');
      }
      return List<int>.from(bytes);
    }
  }

  String _entryText(dynamic entry) => utf8.decode(_entryBytes(entry));

  VaultSnapshotBundle decode(List<int> bytes, {String? password}) {
    if (bytes.length > maxBundleBytes) {
      throw const VaultException('Snapshot bundle is too large');
    }
    try {
      final Iterable<dynamic> archive = password == null || password.isEmpty
          ? ArchivePlus.decodeAuto(
              bytes,
              fileName: 'emblem-vault.evault.zip',
              securityPolicy: ArchiveSecurityPolicy(
                maxTotalUncompressedSize: maxBundleBytes,
                maxEntrySize: maxBundleBytes,
                maxEntryCount: 3,
                maxCompressionRatio: 100,
                minRatioCheckBytes: 1024 * 1024,
                allowPathTraversal: false,
                allowSymlinks: false,
                strictChecksum: true,
              ),
            )
          : encrypted_archive.ZipDecoder().decodeBytes(
              bytes,
              password: password,
              verify: true,
            );
      if (archive.length > 3 ||
          archive.any((entry) => entry.size > maxBundleBytes) ||
          archive.fold<int>(0, (total, entry) => total + (entry.size as int)) >
              maxBundleBytes) {
        throw const VaultException('Snapshot bundle is too large');
      }
      final names = archive.map((entry) => entry.name).toSet();
      if (!names.contains(manifestEntryName) ||
          !names.contains(snapshotEntryName) ||
          names.any(
            (name) =>
                name != manifestEntryName &&
                name != snapshotEntryName &&
                name != recoveryEntryName,
          )) {
        throw const VaultException('Invalid snapshot bundle entries');
      }
      final manifestEntry = archive
          .where((entry) => entry.name == manifestEntryName)
          .firstOrNull;
      final snapshotEntry = archive
          .where((entry) => entry.name == snapshotEntryName)
          .firstOrNull;
      if (manifestEntry == null || snapshotEntry == null) {
        throw const VaultException('Snapshot bundle is incomplete');
      }
      final manifest = jsonDecode(_entryText(manifestEntry));
      if (manifest is! Map ||
          manifest['magic'] != magic ||
          manifest['version'] != version ||
          manifest['snapshotEntry'] != snapshotEntryName ||
          manifest['snapshotSha256'] is! String) {
        throw const VaultException('Invalid snapshot bundle manifest');
      }
      final snapshotBytes = _entryBytes(snapshotEntry);
      final digest = crypto.sha256.convert(snapshotBytes).toString();
      if (digest != manifest['snapshotSha256']) {
        throw const VaultException('Snapshot bundle checksum mismatch');
      }
      final snapshot = const VaultSnapshotCodec().decode(snapshotBytes);
      final profile = manifest['securityProfile'];
      if (profile != snapshot.securityProfile ||
          (profile != 'standard' && profile != 'advanced')) {
        throw const VaultException('Snapshot bundle security profile mismatch');
      }
      final recoveryEntry = archive
          .where((entry) => entry.name == recoveryEntryName)
          .firstOrNull;
      final hasRecoveryCode = manifest['hasRecoveryCode'] == true;
      if (snapshot.securityProfile == 'advanced' &&
          (!hasRecoveryCode || recoveryEntry == null)) {
        throw const VaultException(
          'Advanced snapshot bundle recovery code is missing',
        );
      }
      if (snapshot.securityProfile == 'standard' &&
          (hasRecoveryCode || recoveryEntry != null)) {
        throw const VaultException(
          'Standard snapshot bundle contains unexpected recovery data',
        );
      }
      final recoveryCode = recoveryEntry == null
          ? null
          : _entryText(recoveryEntry).trim();
      if (hasRecoveryCode && (recoveryCode == null || recoveryCode.isEmpty)) {
        throw const VaultException('Snapshot bundle recovery code is empty');
      }
      return VaultSnapshotBundle(
        snapshotBytes: snapshotBytes,
        recoveryCode: recoveryCode,
        securityProfile: snapshot.securityProfile,
      );
    } on VaultException {
      rethrow;
    } catch (_) {
      throw const VaultException('Unable to read snapshot bundle');
    }
  }
}
