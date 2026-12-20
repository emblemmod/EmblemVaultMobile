import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography_plus/dart.dart';
import 'package:cryptography_plus/cryptography_plus.dart';
import 'package:crypto/crypto.dart' as crypto;

import 'attachment_transfer.dart';
import 'vault_rekey.dart';

const _vaultMagic = 'EVLT';
const _vaultVersion = 2;
const _legacyVaultVersion = 1;
const _masterOnlyAuthMode = 'master_only';
const _masterTotpAuthMode = 'master_plus_totp';
const _attachmentMagic = 'EVAT';
const _attachmentVersion = 1;

class VaultException implements Exception {
  const VaultException(this.message);

  final String message;

  @override
  String toString() => message;
}

class VaultKdfParameters {
  const VaultKdfParameters({
    this.memory = 19 * 1024,
    this.iterations = 2,
    this.parallelism = 1,
    this.hashLength = 32,
  });

  final int memory;
  final int iterations;
  final int parallelism;
  final int hashLength;

  Map<String, int> toJson() => {
    'memory': memory,
    'iterations': iterations,
    'parallelism': parallelism,
    'hashLength': hashLength,
  };

  static VaultKdfParameters fromJson(Map<String, dynamic> json) {
    return VaultKdfParameters(
      memory: _positiveInt(json['memory'], 'memory'),
      iterations: _positiveInt(json['iterations'], 'iterations'),
      parallelism: _positiveInt(json['parallelism'], 'parallelism'),
      hashLength: _positiveInt(json['hashLength'], 'hashLength'),
    );
  }
}

class VaultAttachment {
  const VaultAttachment({
    required this.id,
    required this.name,
    required this.size,
    this.mimeType,
    this.createdAt,
  });

  final String id;
  final String name;
  final int size;
  final String? mimeType;
  final DateTime? createdAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'size': size,
    if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
    if (mimeType != null) 'mimeType': mimeType,
  };

  factory VaultAttachment.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final name = json['name'];
    final size = json['size'];
    if (id is! String ||
        id.isEmpty ||
        name is! String ||
        name.isEmpty ||
        size is! int ||
        size < 0) {
      throw const VaultException('Invalid attachment metadata');
    }
    final createdAtValue = json['createdAt'];
    final createdAt = createdAtValue is String
        ? DateTime.tryParse(createdAtValue)?.toUtc()
        : _createdAtFromLegacyId(id);
    if (createdAt == null) {
      throw const VaultException('Invalid attachment timestamp');
    }
    final mimeType = json['mimeType'];
    if (mimeType != null && mimeType is! String) {
      throw const VaultException('Invalid attachment MIME type');
    }
    return VaultAttachment(
      id: id,
      name: name,
      size: size,
      mimeType: mimeType,
      createdAt: createdAt,
    );
  }
}

DateTime? _createdAtFromLegacyId(String id) {
  final value = int.tryParse(id.split('_').first);
  if (value == null || value <= 0) {
    return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  }
  return DateTime.fromMicrosecondsSinceEpoch(value, isUtc: true);
}

class VaultItem {
  VaultItem({
    required this.id,
    required this.title,
    this.username = '',
    this.password = '',
    this.website = '',
    this.notes = '',
    this.favorite = false,
    DateTime? updatedAt,
    List<VaultAttachment>? attachments,
  }) : updatedAt = updatedAt ?? DateTime.now().toUtc(),
       attachments = List.unmodifiable(attachments ?? const []);

  final String id;
  String title;
  String username;
  String password;
  String website;
  String notes;
  bool favorite;
  DateTime updatedAt;
  List<VaultAttachment> attachments;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'username': username,
    'password': password,
    'website': website,
    'notes': notes,
    'favorite': favorite,
    'updatedAt': updatedAt.toIso8601String(),
    'attachments': attachments.map((item) => item.toJson()).toList(),
  };

  factory VaultItem.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final title = json['title'];
    final username = json['username'];
    final password = json['password'];
    final website = json['website'];
    final notes = json['notes'];
    final favorite = json['favorite'];
    final updatedAt = json['updatedAt'];
    final attachments = json['attachments'];
    if (id is! String ||
        id.isEmpty ||
        title is! String ||
        username is! String ||
        password is! String ||
        website is! String ||
        notes is! String ||
        favorite is! bool ||
        updatedAt is! String ||
        attachments is! List) {
      throw const VaultException('Invalid vault item');
    }
    final parsedDate = DateTime.tryParse(updatedAt);
    if (parsedDate == null) {
      throw const VaultException('Invalid item timestamp');
    }
    return VaultItem(
      id: id,
      title: title,
      username: username,
      password: password,
      website: website,
      notes: notes,
      favorite: favorite,
      updatedAt: parsedDate.toUtc(),
      attachments: attachments
          .map(
            (item) => VaultAttachment.fromJson(
              Map<String, dynamic>.from(item as Map),
            ),
          )
          .toList(),
    );
  }
}

class VaultSession {
  VaultSession._({
    required this.items,
    required this.key,
    required this.salt,
    required this.kdf,
    required this.header,
  });

  final List<VaultItem> items;
  final List<int> salt;
  final VaultKdfParameters kdf;
  final Map<String, dynamic> header;
  SecretKeyData key;
  bool _locked = false;

  bool get isLocked => _locked || key.isDestroyed;

  Future<List<int>> copyKeyBytes() async {
    _ensureOpen();
    return List<int>.from(await key.extractBytes());
  }

  VaultItem? find(String id) {
    _ensureOpen();
    for (final item in items) {
      if (item.id == id) return item;
    }
    return null;
  }

  void add(VaultItem item) {
    _ensureOpen();
    if (items.any((existing) => existing.id == item.id)) {
      throw const VaultException('Vault item already exists');
    }
    items.add(item);
  }

  void update(VaultItem item) {
    _ensureOpen();
    final index = items.indexWhere((existing) => existing.id == item.id);
    if (index < 0) throw const VaultException('Vault item not found');
    item.updatedAt = DateTime.now().toUtc();
    items[index] = item;
  }

  void remove(String id) {
    _ensureOpen();
    final before = items.length;
    items.removeWhere((item) => item.id == id);
    if (items.length == before) {
      throw const VaultException('Vault item not found');
    }
  }

  List<VaultItem> search(String query, {bool deep = false}) {
    _ensureOpen();
    final term = query.trim().toLowerCase();
    if (term.isEmpty) return List.unmodifiable(items);
    return List.unmodifiable(
      items.where((item) {
        final fields = [item.title, item.username, item.website];
        if (deep) fields.add(item.notes);
        return fields.any((field) => field.toLowerCase().contains(term));
      }),
    );
  }

  void lock() {
    if (!_locked) {
      key.destroy();
      _locked = true;
    }
  }

  void _ensureOpen() {
    if (isLocked) throw const VaultException('Vault is locked');
  }
}

class VaultCore {
  const VaultCore({this.kdf = const VaultKdfParameters()});

  final VaultKdfParameters kdf;

  bool requiresTotp(List<int> envelope) {
    final header = _decodeEnvelope(envelope);
    return header['authMode'] == _masterTotpAuthMode;
  }

  List<int> totpFactorSalt(List<int> envelope) {
    final header = _decodeEnvelope(envelope);
    return _decodeB64(header['factorSalt'], 'factorSalt');
  }

  Future<Map<String, String>> wrapRecoveryDataKey(
    List<int> dataKey,
    String recoveryCode,
  ) async {
    final salt = _randomBytes(16);
    final key = _recoveryKey(recoveryCode, salt);
    final box = await AesGcm.with256bits().encrypt(
      dataKey,
      secretKey: SecretKeyData(key),
      aad: _recoveryAad(salt),
    );
    key.fillRange(0, key.length, 0);
    return {
      'salt': base64Url.encode(salt),
      'nonce': base64Url.encode(box.nonce),
      'cipherText': base64Url.encode(box.cipherText),
      'mac': base64Url.encode(box.mac.bytes),
    };
  }

  Future<List<int>> unwrapRecoveryDataKey(
    Map<String, String> envelope,
    String recoveryCode,
  ) async {
    final salt = _decodeB64(envelope['salt'], 'recoverySalt');
    final key = _recoveryKey(recoveryCode, salt);
    try {
      final box = SecretBox(
        _decodeB64(envelope['cipherText'], 'recoveryCipherText'),
        nonce: _decodeB64(envelope['nonce'], 'recoveryNonce'),
        mac: Mac(_decodeB64(envelope['mac'], 'recoveryMac')),
      );
      return await AesGcm.with256bits().decrypt(
        box,
        secretKey: SecretKeyData(key),
        aad: _recoveryAad(salt),
      );
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  Future<Map<String, String>> createSnapshotPasswordVerifier(
    String password,
  ) async {
    final salt = _randomBytes(16);
    final key = await _derive(password, salt, kdf);
    try {
      final digest = crypto.Hmac(
        crypto.sha256,
        await key.extractBytes(),
      ).convert([...utf8.encode('EVSN-MASTER-PASSWORD-V1'), ...salt]).bytes;
      return {
        'kdf': jsonEncode(kdf.toJson()),
        'salt': base64Url.encode(salt),
        'digest': base64Url.encode(digest),
      };
    } finally {
      key.destroy();
    }
  }

  Future<bool> verifySnapshotPasswordVerifier(
    Map<String, String> verifier,
    String password,
  ) async {
    try {
      final kdfValue = verifier['kdf'];
      final decodedKdf = kdfValue == null ? null : jsonDecode(kdfValue);
      if (decodedKdf is! Map) return false;
      final params = VaultKdfParameters.fromJson(
        Map<String, dynamic>.from(decodedKdf),
      );
      final salt = _decodeB64(verifier['salt'], 'snapshotVerifierSalt');
      final expected = _decodeB64(verifier['digest'], 'snapshotVerifierDigest');
      final key = await _derive(password, salt, params);
      try {
        final actual = crypto.Hmac(
          crypto.sha256,
          await key.extractBytes(),
        ).convert([...utf8.encode('EVSN-MASTER-PASSWORD-V1'), ...salt]).bytes;
        return _constantTimeBytesEqual(actual, expected);
      } finally {
        key.destroy();
      }
    } catch (_) {
      return false;
    }
  }

  static const _snapshotSeedEnvelopeVersion = '2';

  Future<Map<String, String>> wrapTotpSeedForSnapshot({
    required String seed,
    required String masterPassword,
  }) async {
    final salt = _randomBytes(16);
    final key = await _deriveSnapshotSeedKey(masterPassword, salt);
    try {
      final box = await AesGcm.with256bits().encrypt(
        utf8.encode(seed),
        secretKey: SecretKeyData(key),
        aad: _snapshotSeedAad(salt),
      );
      return {
        'version': _snapshotSeedEnvelopeVersion,
        'salt': base64Url.encode(salt),
        'nonce': base64Url.encode(box.nonce),
        'cipherText': base64Url.encode(box.cipherText),
        'mac': base64Url.encode(box.mac.bytes),
      };
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  Future<String> unwrapTotpSeedForSnapshot({
    required Map<String, String> envelope,
    required String masterPassword,
    String? legacyTotpCode,
  }) async {
    final salt = _decodeB64(envelope['salt'], 'seedSalt');
    final key = envelope['version'] == _snapshotSeedEnvelopeVersion
        ? await _deriveSnapshotSeedKey(masterPassword, salt)
        : legacyTotpCode == null || legacyTotpCode.trim().isEmpty
        ? throw const VaultException('Unsupported snapshot TOTP seed format')
        : await _deriveLegacySnapshotSeedKey(
            masterPassword,
            legacyTotpCode,
            salt,
          );
    try {
      final box = SecretBox(
        _decodeB64(envelope['cipherText'], 'seedCipherText'),
        nonce: _decodeB64(envelope['nonce'], 'seedNonce'),
        mac: Mac(_decodeB64(envelope['mac'], 'seedMac')),
      );
      final clear = await AesGcm.with256bits().decrypt(
        box,
        secretKey: SecretKeyData(key),
        aad: _snapshotSeedAad(salt),
      );
      return utf8.decode(clear);
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  Future<List<int>> _deriveLegacySnapshotSeedKey(
    String masterPassword,
    String totpCode,
    List<int> salt,
  ) async {
    final master = await _derive(masterPassword, salt, kdf);
    try {
      return crypto.Hmac(crypto.sha256, await master.extractBytes()).convert([
        ...utf8.encode('EVSN-TOTP-SEED-V1'),
        ...salt,
        ...utf8.encode(totpCode.replaceAll(RegExp(r'\s+'), '')),
      ]).bytes;
    } finally {
      master.destroy();
    }
  }

  Future<List<int>> _deriveSnapshotSeedKey(
    String masterPassword,
    List<int> salt,
  ) async {
    final master = await _derive(masterPassword, salt, kdf);
    try {
      return crypto.Hmac(
        crypto.sha256,
        await master.extractBytes(),
      ).convert([...utf8.encode('EVSN-TOTP-SEED-V2'), ...salt]).bytes;
    } finally {
      master.destroy();
    }
  }

  Future<List<int>> create(String password) async {
    _validateNewPassword(password);
    final salt = _randomBytes(16);
    final masterKey = await _derive(password, salt, kdf);
    final dataKey = SecretKeyData.random(length: 32);
    final session = VaultSession._(
      items: <VaultItem>[],
      key: dataKey,
      salt: salt,
      kdf: kdf,
      header: {
        'magic': _vaultMagic,
        'version': _vaultVersion,
        'authMode': _masterOnlyAuthMode,
        'kdf': kdf.toJson(),
        'salt': base64Url.encode(salt),
        'wrapSalt': base64Url.encode(_randomBytes(16)),
      },
    );
    try {
      return await _encode(session, masterKey: masterKey);
    } finally {
      masterKey.destroy();
      session.lock();
    }
  }

  Future<VaultSession> unlock(
    List<int> envelope,
    String password, {
    List<int>? totpFactor,
  }) async {
    SecretKeyData? masterKey;
    try {
      final header = _decodeEnvelope(envelope);
      final salt = _decodeB64(header['salt'], 'salt');
      final params = VaultKdfParameters.fromJson(
        Map<String, dynamic>.from(header['kdf'] as Map),
      );
      masterKey = await _derive(password, salt, params);
      return await _unlockWithMaster(
        envelope,
        header,
        masterKey,
        totpFactor: totpFactor,
      );
    } catch (_) {
      masterKey?.destroy();
      throw const VaultException('Unable to unlock vault');
    }
  }

  Future<VaultSession> unlockWithKey(
    List<int> envelope,
    List<int> keyBytes,
  ) async {
    if (keyBytes.length != 32) {
      throw const VaultException('Invalid unlock key');
    }
    final key = SecretKeyData(
      List<int>.from(keyBytes),
      overwriteWhenDestroyed: true,
    );
    try {
      final header = _decodeEnvelope(envelope);
      return await _unlockWithDataKey(envelope, header, key);
    } catch (_) {
      key.destroy();
      throw const VaultException('Unable to unlock vault');
    }
  }

  Map<String, dynamic> _decodeEnvelope(List<int> envelope) {
    final decoded = jsonDecode(utf8.decode(envelope));
    if (decoded is! Map) throw const VaultException('Invalid vault envelope');
    final header = Map<String, dynamic>.from(decoded);
    if (header['magic'] != _vaultMagic ||
        (header['version'] != _vaultVersion &&
            header['version'] != _legacyVaultVersion)) {
      throw const VaultException('Unsupported vault format');
    }
    return header;
  }

  Future<VaultSession> _unlockWithMaster(
    List<int> envelope,
    Map<String, dynamic> header,
    SecretKeyData masterKey, {
    List<int>? totpFactor,
  }) async {
    if (header['version'] == _legacyVaultVersion) {
      return _unlockLegacy(envelope, header, masterKey);
    }
    final authMode = header['authMode'];
    if (authMode != _masterOnlyAuthMode && authMode != _masterTotpAuthMode) {
      throw const VaultException('Unsupported vault authentication mode');
    }
    List<int>? wrappingKey;
    try {
      if (authMode == _masterTotpAuthMode) {
        if (totpFactor == null || totpFactor.length != 32) {
          throw const VaultException('Two-step verification is required');
        }
        wrappingKey = _combineFactors(
          List<int>.from(await masterKey.extractBytes()),
          totpFactor,
          _decodeB64(header['factorSalt'], 'factorSalt'),
        );
      } else {
        wrappingKey = List<int>.from(await masterKey.extractBytes());
      }
      final dataKey = await _unwrapDataKey(header, wrappingKey);
      return await _decryptBody(
        envelope,
        header,
        SecretKeyData(dataKey, overwriteWhenDestroyed: true),
      );
    } finally {
      wrappingKey?.fillRange(0, wrappingKey.length, 0);
    }
  }

  Future<VaultSession> _unlockWithDataKey(
    List<int> envelope,
    Map<String, dynamic> header,
    SecretKeyData dataKey,
  ) async {
    if (header['version'] == _legacyVaultVersion) {
      return _unlockLegacy(envelope, header, dataKey);
    }
    return _decryptBody(envelope, header, dataKey);
  }

  Future<VaultSession> _unlockLegacy(
    List<int> envelope,
    Map<String, dynamic> header,
    SecretKeyData key,
  ) async {
    final salt = _decodeB64(header['salt'], 'salt');
    final params = VaultKdfParameters.fromJson(
      Map<String, dynamic>.from(header['kdf'] as Map),
    );
    final box = SecretBox(
      _decodeB64(header['cipherText'], 'cipherText'),
      nonce: _decodeB64(header['nonce'], 'nonce'),
      mac: Mac(_decodeB64(header['mac'], 'mac')),
    );
    final clear = await AesGcm.with256bits().decrypt(
      box,
      secretKey: key,
      aad: _legacyAad(params, base64Url.encode(salt)),
    );
    return _sessionFromBody(header, salt, params, key, clear);
  }

  Future<VaultSession> _decryptBody(
    List<int> envelope,
    Map<String, dynamic> header,
    SecretKeyData dataKey,
  ) async {
    final salt = _decodeB64(header['salt'], 'salt');
    final params = VaultKdfParameters.fromJson(
      Map<String, dynamic>.from(header['kdf'] as Map),
    );
    final box = SecretBox(
      _decodeB64(header['bodyCipherText'], 'bodyCipherText'),
      nonce: _decodeB64(header['bodyNonce'], 'bodyNonce'),
      mac: Mac(_decodeB64(header['bodyMac'], 'bodyMac')),
    );
    final clear = await AesGcm.with256bits().decrypt(
      box,
      secretKey: SecretKeyData(
        Uint8List.fromList(await dataKey.extractBytes()),
        overwriteWhenDestroyed: false,
      ),
      aad: _bodyAad(header),
    );
    return _sessionFromBody(header, salt, params, dataKey, clear);
  }

  VaultSession _sessionFromBody(
    Map<String, dynamic> header,
    List<int> salt,
    VaultKdfParameters params,
    SecretKeyData key,
    List<int> clear,
  ) {
    final body = jsonDecode(utf8.decode(clear));
    if (body is! Map || body['items'] is! List) {
      throw const VaultException('Invalid vault contents');
    }
    final items = (body['items'] as List)
        .map(
          (item) => VaultItem.fromJson(Map<String, dynamic>.from(item as Map)),
        )
        .toList();
    return VaultSession._(
      items: items,
      key: key,
      salt: salt,
      kdf: params,
      header: Map<String, dynamic>.from(header),
    );
  }

  Future<List<int>> _unwrapDataKey(
    Map<String, dynamic> header,
    List<int> wrappingKey,
  ) async {
    final box = SecretBox(
      _decodeB64(header['wrappedDekCipherText'], 'wrappedDekCipherText'),
      nonce: _decodeB64(header['wrappedDekNonce'], 'wrappedDekNonce'),
      mac: Mac(_decodeB64(header['wrappedDekMac'], 'wrappedDekMac')),
    );
    return AesGcm.with256bits().decrypt(
      box,
      secretKey: SecretKeyData(wrappingKey),
      aad: _keyEnvelopeAad(header),
    );
  }

  List<int> createTotpFactorSalt() => _randomBytes(16);

  String createSnapshotRecoveryCode() {
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final bytes = _randomBytes(24);
    final characters = <String>[];
    for (var index = 0; index < bytes.length; index++) {
      if (index > 0 && index % 4 == 0) characters.add('-');
      characters.add(alphabet[bytes[index] & 31]);
    }
    return characters.join();
  }

  Future<List<int>> rekeyAuthentication(
    VaultSession session,
    String masterPassword, {
    required bool enableTotp,
    List<int>? totpFactor,
    List<int>? factorSalt,
  }) async {
    if (session.isLocked) throw const VaultException('Vault is locked');
    _ensurePassword(masterPassword);
    final masterKey = await _derive(masterPassword, session.salt, session.kdf);
    final nextHeader = Map<String, dynamic>.from(session.header)
      ..['magic'] = _vaultMagic
      ..['version'] = _vaultVersion
      ..['authMode'] = enableTotp ? _masterTotpAuthMode : _masterOnlyAuthMode
      ..['kdf'] = session.kdf.toJson()
      ..['salt'] = base64Url.encode(session.salt)
      ..['wrapSalt'] = base64Url.encode(_randomBytes(16));
    if (enableTotp) {
      if (totpFactor == null || totpFactor.length != 32) {
        masterKey.destroy();
        throw const VaultException('TOTP factor is required');
      }
      final salt = factorSalt ?? createTotpFactorSalt();
      nextHeader['factorSalt'] = base64Url.encode(salt);
    } else {
      nextHeader.remove('factorSalt');
    }
    final original = Map<String, dynamic>.from(session.header);
    session.header
      ..clear()
      ..addAll(nextHeader)
      ..remove('wrappedDekNonce')
      ..remove('wrappedDekCipherText')
      ..remove('wrappedDekMac');
    try {
      final envelope = await _encode(
        session,
        masterKey: masterKey,
        totpFactor: totpFactor,
      );
      masterKey.destroy();
      return envelope;
    } catch (_) {
      masterKey.destroy();
      session.header
        ..clear()
        ..addAll(original);
      rethrow;
    }
  }

  Future<List<int>> save(VaultSession session) async {
    if (session.isLocked) throw const VaultException('Vault is locked');
    return _encode(session);
  }

  Future<VaultRekeyResult> changePassword(
    VaultSession session,
    String newPassword,
    Map<String, List<int>> encryptedAttachments, {
    List<int>? totpFactor,
    List<int>? factorSalt,
    AttachmentCancellationToken? cancellation,
    void Function(AttachmentProgress progress)? onProgress,
  }) async {
    _ensurePassword(newPassword);
    if (session.isLocked) throw const VaultException('Vault is locked');
    if (session.header['authMode'] == _masterTotpAuthMode &&
        (totpFactor == null || factorSalt == null)) {
      throw const VaultException('TOTP factor is required');
    }
    final newSalt = _randomBytes(16);
    final newKey = await _derive(newPassword, newSalt, kdf);
    final dataBytes = await session.copyKeyBytes();
    final nextHeader = {
      'magic': _vaultMagic,
      'version': _vaultVersion,
      'authMode': session.header['authMode'] ?? _masterOnlyAuthMode,
      'kdf': kdf.toJson(),
      'salt': base64Url.encode(newSalt),
      'wrapSalt': base64Url.encode(_randomBytes(16)),
      if (totpFactor != null && factorSalt != null)
        'factorSalt': base64Url.encode(factorSalt),
    };
    final newSession = VaultSession._(
      items: session.items,
      key: SecretKeyData(dataBytes, overwriteWhenDestroyed: true),
      salt: newSalt,
      kdf: kdf,
      header: nextHeader,
    );
    final reencrypted = <String, List<int>>{};
    final totalBytes = encryptedAttachments.values.fold<int>(
      0,
      (sum, value) => sum + value.length,
    );
    var completedBytes = 0;
    onProgress?.call(AttachmentProgress(completed: 0, total: totalBytes));
    try {
      for (final entry in encryptedAttachments.entries) {
        if (cancellation?.isCancelled ?? false) {
          throw const VaultException('Password change cancelled');
        }
        reencrypted[entry.key] = entry.value;
        completedBytes += entry.value.length;
        onProgress?.call(
          AttachmentProgress(completed: completedBytes, total: totalBytes),
        );
      }
      final envelope = await _encode(
        newSession,
        masterKey: newKey,
        totpFactor: totpFactor,
      );
      newKey.destroy();
      return VaultRekeyResult(
        envelope: envelope,
        attachments: reencrypted,
        session: newSession,
      );
    } catch (_) {
      newKey.destroy();
      newSession.lock();
      throw const VaultException('Unable to change master password');
    }
  }

  void _ensurePassword(String password) {
    if (password.length < 8) {
      throw const VaultException(
        'Master password must be at least 8 characters',
      );
    }
  }

  Future<List<int>> encryptAttachment(
    VaultSession session,
    String attachmentId,
    List<int> data, {
    int chunkSize = 1024 * 1024,
    AttachmentCancellationToken? cancellation,
    void Function(AttachmentProgress progress)? onProgress,
  }) async {
    if (session.isLocked) throw const VaultException('Vault is locked');
    if (attachmentId.isEmpty || chunkSize < 4096) {
      throw const VaultException('Invalid attachment parameters');
    }
    final header = utf8.encode(
      '$_attachmentMagic:$_attachmentVersion:$attachmentId',
    );
    final output = BytesBuilder(copy: false)
      ..add(_u32(header.length))
      ..add(header);
    final cipher = AesGcm.with256bits();
    var index = 0;
    onProgress?.call(AttachmentProgress(completed: 0, total: data.length));
    for (
      var offset = 0;
      offset < data.length || (data.isEmpty && index == 0);
      offset += chunkSize
    ) {
      final end = (offset + chunkSize).clamp(0, data.length);
      if (cancellation?.isCancelled ?? false) {
        throw const VaultException('Attachment operation cancelled');
      }
      final chunk = data.sublist(offset, end);
      final box = await cipher.encrypt(
        chunk,
        secretKey: session.key,
        aad: [...header, ..._u64(index)],
      );
      final encoded = box.concatenation();
      output.add(_u32(encoded.length));
      output.add(encoded);
      onProgress?.call(AttachmentProgress(completed: end, total: data.length));
      index++;
      if (end == data.length) break;
    }
    return output.takeBytes();
  }

  Stream<List<int>> encryptAttachmentStream(
    VaultSession session,
    String attachmentId,
    Stream<List<int>> source, {
    int? totalBytes,
    int chunkSize = 1024 * 1024,
    AttachmentCancellationToken? cancellation,
    void Function(AttachmentProgress progress)? onProgress,
  }) async* {
    if (session.isLocked) throw const VaultException('Vault is locked');
    if (attachmentId.isEmpty || chunkSize < 4096) {
      throw const VaultException('Invalid attachment parameters');
    }
    final header = utf8.encode(
      '$_attachmentMagic:$_attachmentVersion:$attachmentId',
    );
    yield [..._u32(header.length), ...header];
    final cipher = AesGcm.with256bits();
    final buffer = <int>[];
    var index = 0;
    var completed = 0;
    var sawData = false;
    onProgress?.call(AttachmentProgress(completed: 0, total: totalBytes ?? 0));

    Future<List<int>> encryptChunk(List<int> chunk) async {
      if (cancellation?.isCancelled ?? false) {
        throw const VaultException('Attachment operation cancelled');
      }
      final box = await cipher.encrypt(
        chunk,
        secretKey: session.key,
        aad: [...header, ..._u64(index)],
      );
      final encoded = box.concatenation();
      index++;
      completed += chunk.length;
      onProgress?.call(
        AttachmentProgress(completed: completed, total: totalBytes ?? 0),
      );
      return [..._u32(encoded.length), ...encoded];
    }

    await for (final sourceChunk in source) {
      if (cancellation?.isCancelled ?? false) {
        throw const VaultException('Attachment operation cancelled');
      }
      if (sourceChunk.isEmpty) continue;
      sawData = true;
      buffer.addAll(sourceChunk);
      while (buffer.length >= chunkSize) {
        final chunk = buffer.sublist(0, chunkSize);
        buffer.removeRange(0, chunkSize);
        yield await encryptChunk(chunk);
      }
    }
    if (buffer.isNotEmpty || !sawData) {
      yield await encryptChunk([...buffer]);
    }
  }

  Stream<List<int>> decryptAttachmentStream(
    VaultSession session,
    String attachmentId,
    Stream<List<int>> source, {
    int? totalBytes,
    AttachmentCancellationToken? cancellation,
    void Function(AttachmentProgress progress)? onProgress,
  }) async* {
    if (session.isLocked) throw const VaultException('Vault is locked');
    final reader = _StreamByteReader(source);
    try {
      final headerLengthBytes = await reader.readExact(4);
      if (headerLengthBytes == null) {
        throw const VaultException('Truncated attachment header');
      }
      final headerLength = _readU32(headerLengthBytes);
      final header = await reader.readExact(headerLength);
      if (header == null) {
        throw const VaultException('Truncated attachment header');
      }
      final expected = utf8.encode(
        '$_attachmentMagic:$_attachmentVersion:$attachmentId',
      );
      if (!_sameBytes(header, expected)) {
        throw const VaultException('Invalid attachment header');
      }
      final cipher = AesGcm.with256bits();
      var index = 0;
      onProgress?.call(
        AttachmentProgress(completed: reader.consumed, total: totalBytes ?? 0),
      );
      while (true) {
        if (cancellation?.isCancelled ?? false) {
          throw const VaultException('Attachment operation cancelled');
        }
        final lengthBytes = await reader.readExact(4);
        if (lengthBytes == null) break;
        final boxBytes = await reader.readExact(_readU32(lengthBytes));
        if (boxBytes == null) {
          throw const VaultException('Truncated attachment chunk');
        }
        final box = SecretBox.fromConcatenation(
          boxBytes,
          nonceLength: 12,
          macLength: 16,
        );
        final clear = await cipher.decrypt(
          box,
          secretKey: session.key,
          aad: [...header, ..._u64(index)],
        );
        yield clear;
        index++;
        onProgress?.call(
          AttachmentProgress(
            completed: reader.consumed,
            total: totalBytes ?? 0,
          ),
        );
      }
    } catch (error) {
      if (error is VaultException) rethrow;
      throw const VaultException('Unable to decrypt attachment');
    }
  }

  Future<List<int>> decryptAttachment(
    VaultSession session,
    String attachmentId,
    List<int> encrypted, {
    int? totalBytes,
    AttachmentCancellationToken? cancellation,
    void Function(AttachmentProgress progress)? onProgress,
  }) async {
    if (session.isLocked) throw const VaultException('Vault is locked');
    final reader = _ByteReader(encrypted);
    final header = reader.read(reader.readU32());
    final expected = utf8.encode(
      '$_attachmentMagic:$_attachmentVersion:$attachmentId',
    );
    if (!_sameBytes(header, expected)) {
      throw const VaultException('Invalid attachment header');
    }
    final cipher = AesGcm.with256bits();
    final output = BytesBuilder(copy: false);
    var index = 0;
    onProgress?.call(
      AttachmentProgress(completed: 0, total: totalBytes ?? encrypted.length),
    );
    try {
      while (!reader.done) {
        if (cancellation?.isCancelled ?? false) {
          throw const VaultException('Attachment operation cancelled');
        }
        final box = SecretBox.fromConcatenation(
          reader.read(reader.readU32()),
          nonceLength: 12,
          macLength: 16,
        );
        final clear = await cipher.decrypt(
          box,
          secretKey: session.key,
          aad: [...header, ..._u64(index)],
        );
        output.add(clear);
        onProgress?.call(
          AttachmentProgress(
            completed: reader.offset,
            total: totalBytes ?? encrypted.length,
          ),
        );
        index++;
      }
    } catch (_) {
      throw const VaultException('Unable to decrypt attachment');
    }
    return output.takeBytes();
  }

  Future<List<int>> _encode(
    VaultSession session, {
    SecretKeyData? masterKey,
    List<int>? totpFactor,
  }) async {
    final header = Map<String, dynamic>.from(session.header);
    if (header['version'] != _vaultVersion) {
      header
        ..clear()
        ..addAll({
          'magic': _vaultMagic,
          'version': _vaultVersion,
          'authMode': _masterOnlyAuthMode,
          'kdf': session.kdf.toJson(),
          'salt': base64Url.encode(session.salt),
          'wrapSalt': base64Url.encode(_randomBytes(16)),
        });
    }
    header['magic'] = _vaultMagic;
    header['version'] = _vaultVersion;
    header['kdf'] = session.kdf.toJson();
    header['salt'] = base64Url.encode(session.salt);
    final wrappingKey = masterKey == null
        ? await session.copyKeyBytes()
        : header['authMode'] == _masterTotpAuthMode
        ? _combineFactors(
            List<int>.from(await masterKey.extractBytes()),
            totpFactor ??
                (throw const VaultException('TOTP factor is required')),
            _decodeB64(header['factorSalt'], 'factorSalt'),
          )
        : List<int>.from(await masterKey.extractBytes());
    try {
      if (!header.containsKey('wrappedDekCipherText')) {
        final wrapped = await AesGcm.with256bits().encrypt(
          await session.copyKeyBytes(),
          secretKey: SecretKeyData(wrappingKey),
          aad: _keyEnvelopeAad(header),
        );
        header
          ..['wrappedDekNonce'] = base64Url.encode(wrapped.nonce)
          ..['wrappedDekCipherText'] = base64Url.encode(wrapped.cipherText)
          ..['wrappedDekMac'] = base64Url.encode(wrapped.mac.bytes);
      }
      final body = utf8.encode(
        jsonEncode({
          'items': session.items.map((item) => item.toJson()).toList(),
        }),
      );
      final box = await AesGcm.with256bits().encrypt(
        body,
        secretKey: SecretKeyData(
          List<int>.from(await session.key.extractBytes()),
          overwriteWhenDestroyed: false,
        ),
        aad: _bodyAad(header),
      );
      header
        ..['bodyNonce'] = base64Url.encode(box.nonce)
        ..['bodyCipherText'] = base64Url.encode(box.cipherText)
        ..['bodyMac'] = base64Url.encode(box.mac.bytes);
      session.header
        ..clear()
        ..addAll(header);
      return utf8.encode(jsonEncode(header));
    } finally {
      wrappingKey.fillRange(0, wrappingKey.length, 0);
    }
  }

  Future<SecretKeyData> _derive(
    String password,
    List<int> salt,
    VaultKdfParameters params,
  ) async {
    final algorithm = DartArgon2id(
      memory: params.memory,
      iterations: params.iterations,
      parallelism: params.parallelism,
      hashLength: params.hashLength,
    );
    final key = await algorithm.deriveKeyFromPassword(
      password: password,
      nonce: salt,
    );
    final bytes = List<int>.from(await key.extractBytes());
    key.destroy();
    return SecretKeyData(bytes, overwriteWhenDestroyed: true);
  }

  void _validateNewPassword(String password) {
    _ensurePassword(password);
  }
}

List<int> _randomBytes(int length) =>
    SecretKeyData.random(length: length).bytes;

int _positiveInt(dynamic value, String name) {
  if (value is! int || value <= 0) throw VaultException('Invalid KDF $name');
  return value;
}

List<int> _decodeB64(dynamic value, String name) {
  if (value is! String) throw VaultException('Invalid $name');
  try {
    return base64Url.decode(value);
  } catch (_) {
    throw VaultException('Invalid $name');
  }
}

List<int> _snapshotSeedAad(List<int> salt) =>
    utf8.encode('EVSN:1:totp-seed:${base64Url.encode(salt)}');

List<int> _recoveryKey(String code, List<int> salt) => crypto.Hmac(
  crypto.sha256,
  utf8.encode(
    'EVSN-RECOVERY-V1:${code.replaceAll('-', '').trim().toUpperCase()}',
  ),
).convert(salt).bytes;

List<int> _recoveryAad(List<int> salt) =>
    utf8.encode('EVSN:1:recovery:${base64Url.encode(salt)}');

bool _constantTimeBytesEqual(List<int> left, List<int> right) {
  var difference = left.length ^ right.length;
  final length = left.length < right.length ? left.length : right.length;
  for (var index = 0; index < length; index++) {
    difference |= left[index] ^ right[index];
  }
  return difference == 0;
}

List<int> _legacyAad(VaultKdfParameters params, String salt) => utf8.encode(
  '$_vaultMagic:$_legacyVaultVersion:argon2id:${params.memory}:${params.iterations}:${params.parallelism}:${params.hashLength}:$salt',
);

List<int> _keyEnvelopeAad(Map<String, dynamic> header) => utf8.encode(
  '$_vaultMagic:${header['version']}:dek:${header['authMode']}:${header['salt']}:${header['wrapSalt']}:${header['factorSalt'] ?? ''}',
);

List<int> _bodyAad(Map<String, dynamic> header) => utf8.encode(
  '$_vaultMagic:${header['version']}:body:${header['authMode']}:${header['salt']}:${header['wrapSalt']}:${header['factorSalt'] ?? ''}',
);

List<int> _combineFactors(List<int> master, List<int> factor, List<int> salt) =>
    crypto.Hmac(
      crypto.sha256,
      master,
    ).convert([...utf8.encode('EVLT-TOTP-WRAP-V1'), ...salt, ...factor]).bytes;

List<int> _u32(int value) => [
  (value >> 24) & 0xff,
  (value >> 16) & 0xff,
  (value >> 8) & 0xff,
  value & 0xff,
];

List<int> _u64(int value) => [
  (value >> 56) & 0xff,
  (value >> 48) & 0xff,
  (value >> 40) & 0xff,
  (value >> 32) & 0xff,
  (value >> 24) & 0xff,
  (value >> 16) & 0xff,
  (value >> 8) & 0xff,
  value & 0xff,
];

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

int _readU32(List<int> value) =>
    (value[0] << 24) | (value[1] << 16) | (value[2] << 8) | value[3];

class _StreamByteReader {
  _StreamByteReader(Stream<List<int>> source)
    : iterator = StreamIterator(source);

  final StreamIterator<List<int>> iterator;
  final List<int> buffer = [];
  int consumed = 0;

  Future<List<int>?> readExact(int length) async {
    while (buffer.length < length) {
      if (!await iterator.moveNext()) {
        if (buffer.isEmpty) return null;
        return null;
      }
      buffer.addAll(iterator.current);
    }
    final result = buffer.sublist(0, length);
    buffer.removeRange(0, length);
    consumed += length;
    return result;
  }
}

class _ByteReader {
  _ByteReader(this.bytes);

  final List<int> bytes;
  int offset = 0;

  bool get done => offset == bytes.length;

  int readU32() {
    if (offset + 4 > bytes.length) {
      throw const VaultException('Truncated encrypted attachment');
    }
    final value =
        (bytes[offset] << 24) |
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
    offset += 4;
    return value;
  }

  List<int> read(int length) {
    if (length < 0 || offset + length > bytes.length) {
      throw const VaultException('Truncated encrypted attachment');
    }
    final value = bytes.sublist(offset, offset + length);
    offset += length;
    return value;
  }
}
