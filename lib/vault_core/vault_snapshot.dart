import 'dart:convert';

import 'package:archive_plus/archive_plus.dart';

import 'auto_lock_policy.dart';
import 'transfer_limits.dart';
import 'user_preferences.dart';
import 'vault_core.dart';

class VaultSnapshotSettings {
  const VaultSnapshotSettings({
    required this.preferences,
    required this.limits,
    required this.autoLockPolicy,
  });

  final UserPreferences preferences;
  final TransferLimits limits;
  final AutoLockPolicy autoLockPolicy;

  Map<String, dynamic> toJson() => {
    'preferences': preferences.toJson(),
    'limits': limits.clamped().toJson(),
    'autoLockMinutes': autoLockPolicy.minutes,
  };

  static VaultSnapshotSettings? fromJson(dynamic value) {
    if (value is! Map) return null;
    final map = Map<String, dynamic>.from(value);
    final preferencesValue = map['preferences'];
    final limitsValue = map['limits'];
    final preferences = preferencesValue is Map
        ? UserPreferences.fromJson(Map<String, dynamic>.from(preferencesValue))
        : const UserPreferences();
    final limits = limitsValue is Map
        ? TransferLimits.fromJson(Map<String, dynamic>.from(limitsValue))
        : TransferLimits.defaults;
    final minutes = map['autoLockMinutes'];
    final autoLockPolicy =
        minutes is int && AutoLockPolicy.options.contains(minutes)
        ? AutoLockPolicy(minutes: minutes)
        : const AutoLockPolicy();
    return VaultSnapshotSettings(
      preferences: preferences,
      limits: limits,
      autoLockPolicy: autoLockPolicy,
    );
  }
}

class VaultSnapshot {
  const VaultSnapshot({
    required this.envelope,
    required this.attachments,
    this.requiresTotp = false,
    this.totpRecovery = const [],
    this.securityProfile = 'standard',
    this.settings,
    this.masterPasswordVerifier,
    this.recoveryCodeEnvelope,
    this.recoveryCodeSalt,
    this.recoverySeedEnvelope,
  });

  final List<int> envelope;
  final Map<String, List<int>> attachments;
  final bool requiresTotp;
  final String securityProfile;
  final VaultSnapshotSettings? settings;
  final Map<String, String>? masterPasswordVerifier;
  final List<Map<String, String>> totpRecovery;
  final Map<String, String>? recoveryCodeEnvelope;
  final String? recoveryCodeSalt;
  final Map<String, String>? recoverySeedEnvelope;
}

class VaultSnapshotCodec {
  const VaultSnapshotCodec({
    this.maxSnapshotBytes = 160 * 1024 * 1024,
    this.maxAttachmentBytes = 128 * 1024 * 1024,
    this.maxAttachmentCount = 5000,
  });

  static const magic = 'EVSN';
  static const version = 1;

  final int maxSnapshotBytes;
  final int maxAttachmentBytes;
  final int maxAttachmentCount;

  List<int> encode(VaultSnapshot snapshot) {
    if (snapshot.envelope.isEmpty) {
      throw const VaultException('Snapshot vault envelope is empty');
    }
    if (snapshot.securityProfile != 'standard' &&
        snapshot.securityProfile != 'advanced') {
      throw const VaultException('Unsupported snapshot security profile');
    }
    if (snapshot.securityProfile == 'advanced' &&
        (snapshot.recoveryCodeEnvelope == null ||
            (snapshot.requiresTotp && snapshot.recoverySeedEnvelope == null))) {
      throw const VaultException('Advanced snapshot recovery metadata missing');
    }
    if (snapshot.attachments.length > maxAttachmentCount) {
      throw const VaultException('Snapshot has too many attachments');
    }
    var total = snapshot.envelope.length;
    final manifest = <String, dynamic>{
      'magic': magic,
      'version': version,
      'envelope': base64Url.encode(snapshot.envelope),
      'attachments': <Map<String, dynamic>>[],
      'requiresTotp': snapshot.requiresTotp,
      'securityProfile': snapshot.securityProfile,
      if (snapshot.settings != null) 'settings': snapshot.settings!.toJson(),
      if (snapshot.masterPasswordVerifier != null)
        'masterPasswordVerifier': snapshot.masterPasswordVerifier,
      'totpRecovery': snapshot.totpRecovery,
      if (snapshot.recoveryCodeEnvelope != null)
        'recoveryCodeEnvelope': snapshot.recoveryCodeEnvelope,
      if (snapshot.recoverySeedEnvelope != null)
        'recoverySeedEnvelope': snapshot.recoverySeedEnvelope,
    };
    final builder = ArchivePlus.builder();
    for (final entry in snapshot.attachments.entries) {
      _validateId(entry.key);
      if (entry.value.length > maxAttachmentBytes) {
        throw const VaultException('Snapshot attachment is too large');
      }
      total += entry.value.length;
      if (total > maxSnapshotBytes) {
        throw const VaultException('Snapshot is too large');
      }
      (manifest['attachments'] as List<Map<String, dynamic>>).add({
        'id': entry.key,
        'size': entry.value.length,
      });
    }
    builder.addText('manifest.json', jsonEncode(manifest));
    for (final entry in snapshot.attachments.entries) {
      builder.addBytes('attachments/${entry.key}.evat', entry.value);
    }
    final encoded = builder.encodeZip();
    if (encoded.length > maxSnapshotBytes) {
      throw const VaultException('Snapshot is too large');
    }
    return encoded;
  }

  VaultSnapshot decode(List<int> bytes) {
    if (bytes.length > maxSnapshotBytes) {
      throw const VaultException('Snapshot is too large');
    }
    try {
      final archive = ArchivePlus.decodeAuto(
        bytes,
        fileName: 'emblem-vault.evsn',
        securityPolicy: ArchiveSecurityPolicy(
          maxTotalUncompressedSize: maxSnapshotBytes,
          maxEntrySize: maxAttachmentBytes,
          maxEntryCount: maxAttachmentCount + 1,
          maxCompressionRatio: 100,
          minRatioCheckBytes: 1024 * 1024,
          allowPathTraversal: false,
          allowSymlinks: false,
          strictChecksum: true,
        ),
      );
      final manifestEntry = archive
          .where((entry) => entry.name == 'manifest.json')
          .firstOrNull;
      if (manifestEntry == null) {
        throw const VaultException('Snapshot manifest missing');
      }
      final manifest = jsonDecode(manifestEntry.readAsString());
      if (manifest is! Map ||
          manifest['magic'] != magic ||
          manifest['version'] != version) {
        throw const VaultException('Unsupported snapshot format');
      }
      final envelopeValue = manifest['envelope'];
      final listed = manifest['attachments'];
      if (envelopeValue is! String ||
          listed is! List ||
          listed.length > maxAttachmentCount) {
        throw const VaultException('Invalid snapshot manifest');
      }
      final envelope = base64Url.decode(envelopeValue);
      final files = <String, List<int>>{};
      for (final item in listed) {
        if (item is! Map || item['id'] is! String || item['size'] is! int) {
          throw const VaultException('Invalid snapshot attachment metadata');
        }
        final id = item['id'] as String;
        final expectedSize = item['size'] as int;
        _validateId(id);
        if (expectedSize < 0 || expectedSize > maxAttachmentBytes) {
          throw const VaultException('Invalid snapshot attachment size');
        }
        final entry = archive
            .where((candidate) => candidate.name == 'attachments/$id.evat')
            .firstOrNull;
        if (entry == null || entry.size != expectedSize) {
          throw const VaultException(
            'Snapshot attachment is missing or corrupt',
          );
        }
        files[id] = [...entry.bytes];
      }
      final requiresTotp = manifest['requiresTotp'] == true;
      final securityProfile = manifest['securityProfile'] is String
          ? manifest['securityProfile'] as String
          : 'standard';
      if (securityProfile != 'standard' && securityProfile != 'advanced') {
        throw const VaultException('Unsupported snapshot security profile');
      }
      final recoveryCodeEnvelope = manifest['recoveryCodeEnvelope'] is Map
          ? Map<String, String>.from(manifest['recoveryCodeEnvelope'] as Map)
          : null;
      final masterPasswordVerifier = manifest['masterPasswordVerifier'] is Map
          ? Map<String, String>.from(manifest['masterPasswordVerifier'] as Map)
          : null;
      final recoverySeedEnvelope = manifest['recoverySeedEnvelope'] is Map
          ? Map<String, String>.from(manifest['recoverySeedEnvelope'] as Map)
          : null;
      if (securityProfile == 'advanced' &&
          (recoveryCodeEnvelope == null ||
              (requiresTotp && recoverySeedEnvelope == null))) {
        throw const VaultException(
          'Advanced snapshot recovery metadata missing',
        );
      }
      final recoveryValue = manifest['totpRecovery'];
      final totpRecovery = recoveryValue is List
          ? recoveryValue
                .whereType<Map>()
                .map(
                  (entry) => Map<String, String>.fromEntries(
                    entry.entries
                        .where(
                          (item) => item.key is String && item.value is String,
                        )
                        .map(
                          (item) => MapEntry(
                            item.key as String,
                            item.value as String,
                          ),
                        ),
                  ),
                )
                .where(
                  (entry) =>
                      entry.containsKey('salt') && entry.containsKey('hash'),
                )
                .take(10)
                .toList()
          : const <Map<String, String>>[];
      if (requiresTotp && totpRecovery.length != 10) {
        throw const VaultException('Snapshot two-step metadata is incomplete');
      }
      return VaultSnapshot(
        envelope: envelope,
        attachments: files,
        requiresTotp: requiresTotp,
        totpRecovery: totpRecovery,
        securityProfile: securityProfile,
        settings: VaultSnapshotSettings.fromJson(manifest['settings']),
        masterPasswordVerifier: masterPasswordVerifier,
        recoveryCodeEnvelope: recoveryCodeEnvelope,
        recoveryCodeSalt: manifest['recoveryCodeSalt'] is String
            ? manifest['recoveryCodeSalt'] as String
            : null,
        recoverySeedEnvelope: recoverySeedEnvelope,
      );
    } on VaultException {
      rethrow;
    } catch (_) {
      throw const VaultException('Unable to read vault snapshot');
    }
  }

  void _validateId(String id) {
    if (id.isEmpty || !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id)) {
      throw const VaultException('Invalid snapshot attachment id');
    }
  }
}
