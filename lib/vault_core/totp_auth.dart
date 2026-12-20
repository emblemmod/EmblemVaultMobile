import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'biometric_unlock.dart';

class TotpSetupData {
  const TotpSetupData({
    required this.secret,
    required this.provisioningUri,
    required this.recoveryCodes,
  });

  final String secret;
  final String provisioningUri;
  final List<String> recoveryCodes;
}

class TotpTransferData {
  const TotpTransferData({
    required this.setup,
    required this.recoveryCode,
    required this.code,
  });

  final TotpSetupData setup;
  final String recoveryCode;
  final String code;
}

class TotpAuthService {
  TotpAuthService({required this.store, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  static const seedKey = 'emblem_vault_totp_seed_v1';
  static const recoveryKey = 'emblem_vault_totp_recovery_v1';
  static const _issuer = 'Emblem Vault';
  static const _account = 'Vault';
  static const _recoveryCount = 10;
  static const _recoveryAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  final SecretStore store;
  final DateTime Function() _clock;
  int _failedAttempts = 0;
  DateTime? _lockedUntil;

  Future<bool> get isEnabled async => await store.read(seedKey) != null;

  Future<String?> currentSeed() => store.read(seedKey);

  String codeAt(String secret, int counter) => _generateTotp(secret, counter);

  bool verifySeedCode(String seed, String code) =>
      _verifyTotp(seed, code.trim().replaceAll(RegExp(r'\s+'), ''));

  bool verifySetupCode(TotpSetupData setup, String code) =>
      verifySeedCode(setup.secret, code);

  TotpSetupData beginSetup() {
    final secret = _encodeBase32(_randomBytes(20));
    final recoveryCodes = List<String>.generate(
      _recoveryCount,
      (_) => _newRecoveryCode(),
    );
    final label = '$_issuer:$_account';
    final provisioningUri = Uri(
      scheme: 'otpauth',
      host: 'totp',
      path: '/$label',
      queryParameters: {
        'secret': secret,
        'issuer': _issuer,
        'algorithm': 'SHA1',
        'digits': '6',
        'period': '30',
      },
    ).toString();
    return TotpSetupData(
      secret: secret,
      provisioningUri: provisioningUri,
      recoveryCodes: recoveryCodes,
    );
  }

  Future<void> confirmSetup(TotpSetupData setup, String code) async {
    if (!_verifyTotp(setup.secret, code)) {
      throw const FormatException('Invalid verification code');
    }
    await _storeSetup(setup);
  }

  Future<int> get recoveryCodeCount async => (await recoveryMetadata()).length;

  Future<List<Map<String, String>>> recoveryMetadata() async {
    final encoded = await store.read(recoveryKey);
    if (encoded == null) return const [];
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map(
            (entry) => Map<String, String>.fromEntries(
              entry.entries
                  .where((item) => item.key is String && item.value is String)
                  .map(
                    (item) =>
                        MapEntry(item.key as String, item.value as String),
                  ),
            ),
          )
          .where(
            (entry) => entry.containsKey('salt') && entry.containsKey('hash'),
          )
          .take(_recoveryCount)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> confirmTransferredSetup(
    TotpSetupData setup,
    String code,
    String recoveryCode,
    List<Map<String, String>> previousRecovery,
  ) async {
    if (!_verifyTotp(setup.secret, code) ||
        !_matchesRecoveryCode(recoveryCode, previousRecovery)) {
      throw const FormatException('Invalid two-step transfer data');
    }
    await _storeSetup(setup);
  }

  Future<bool> verify(String input) async {
    final now = _clock();
    final lockedUntil = _lockedUntil;
    if (lockedUntil != null && now.isBefore(lockedUntil)) return false;
    final normalized = input.trim();
    final totpNormalized = normalized.replaceAll(RegExp(r'\s+'), '');
    final seed = await store.read(seedKey);
    if (seed == null) return false;
    try {
      if (_verifyTotp(seed, totpNormalized) ||
          await _consumeRecoveryCode(normalized)) {
        _failedAttempts = 0;
        _lockedUntil = null;
        return true;
      }
    } catch (_) {
      // Treat malformed secure-storage data as a failed verification.
    }
    _failedAttempts++;
    if (_failedAttempts >= 5) {
      _failedAttempts = 0;
      _lockedUntil = now.add(const Duration(seconds: 30));
    }
    return false;
  }

  Future<List<int>?> authorizedFactor({
    required String input,
    required List<int> salt,
  }) async {
    if (!await verify(input)) return null;
    final seed = await store.read(seedKey);
    if (seed == null) return null;
    try {
      return Hmac(
        sha256,
        _decodeBase32(seed),
      ).convert([...utf8.encode('EMBLEM-VAULT-TOTP-FACTOR-V1'), ...salt]).bytes;
    } catch (_) {
      return null;
    }
  }

  Future<bool> _verifyCurrentTotp(String input) async {
    final now = _clock();
    if (_lockedUntil != null && now.isBefore(_lockedUntil!)) return false;
    final seed = await store.read(seedKey);
    final normalized = input.replaceAll(RegExp(r'\s+'), '');
    final valid = seed != null && _verifyTotp(seed, normalized);
    if (valid) {
      _failedAttempts = 0;
      _lockedUntil = null;
      return true;
    }
    _failedAttempts++;
    if (_failedAttempts >= 5) {
      _failedAttempts = 0;
      _lockedUntil = now.add(const Duration(seconds: 30));
    }
    return false;
  }

  Future<List<int>?> authorizedCurrentFactor({
    required String input,
    required List<int> salt,
  }) async {
    if (!await _verifyCurrentTotp(input)) return null;
    return deriveFactor(salt);
  }

  Future<void> importSnapshotSeed(
    String seed,
    List<Map<String, String>> recoveryMetadata,
  ) async {
    if (seed.isEmpty || recoveryMetadata.length != _recoveryCount) {
      throw const FormatException('Invalid snapshot TOTP seed');
    }
    await store.write(seedKey, seed);
    await store.write(recoveryKey, jsonEncode(recoveryMetadata));
  }

  Future<String?> currentSeedForCode(String input) async {
    final seed = await store.read(seedKey);
    if (seed == null || !_verifyTotp(seed, input.trim())) return null;
    return seed;
  }

  Future<bool> verifyRecoveryCode(String input) async {
    final metadata = await recoveryMetadata();
    return _matchesRecoveryCode(input, metadata);
  }

  Future<String?> exportSeedForRecovery(String recoveryCode) async {
    if (!await verifyRecoveryCode(recoveryCode)) return null;
    return store.read(seedKey);
  }

  Future<void> importSeedForRecovery(
    String seed,
    List<Map<String, String>> metadata,
    String recoveryCode,
  ) async {
    if (!_matchesRecoveryCode(recoveryCode, metadata)) {
      throw const FormatException('Invalid recovery code');
    }
    final normalized = recoveryCode.replaceAll('-', '').trim().toUpperCase();
    final remaining = metadata.where((entry) {
      final salt = entry['salt'];
      final hash = entry['hash'];
      return salt == null ||
          hash == null ||
          !_constantTimeEquals(_hashRecoveryCode(salt, normalized), hash);
    }).toList();
    await store.write(seedKey, seed);
    await store.write(recoveryKey, jsonEncode(remaining));
  }

  Future<List<String>> regenerateRecoveryCodes() async {
    final codes = List<String>.generate(
      _recoveryCount,
      (_) => _newRecoveryCode(),
    );
    await store.write(recoveryKey, await _encodeRecoveryCodes(codes));
    return codes;
  }

  Future<List<int>?> deriveFactor(List<int> salt) async {
    final seed = await store.read(seedKey);
    if (seed == null) return null;
    try {
      return Hmac(
        sha256,
        _decodeBase32(seed),
      ).convert([...utf8.encode('EMBLEM-VAULT-TOTP-FACTOR-V1'), ...salt]).bytes;
    } catch (_) {
      return null;
    }
  }

  Future<void> disable() async {
    await store.delete(seedKey);
    await store.delete(recoveryKey);
  }

  Future<bool> _consumeRecoveryCode(String input) async {
    final encoded = await store.read(recoveryKey);
    if (encoded == null) return false;
    dynamic decoded;
    try {
      decoded = jsonDecode(encoded);
    } catch (_) {
      return false;
    }
    if (decoded is! List) return false;
    final entries = decoded
        .whereType<Map>()
        .map((entry) => Map<String, dynamic>.from(entry))
        .toList();
    for (var index = 0; index < entries.length; index++) {
      final salt = entries[index]['salt'];
      final hash = entries[index]['hash'];
      if (salt is! String || hash is! String) continue;
      final candidate = _hashRecoveryCode(salt, input);
      if (_constantTimeEquals(candidate, hash)) {
        entries.removeAt(index);
        await store.write(recoveryKey, jsonEncode(entries));
        return true;
      }
    }
    return false;
  }

  bool _matchesRecoveryCode(String input, List<Map<String, String>> entries) {
    final normalized = input.replaceAll('-', '').trim().toUpperCase();
    for (final entry in entries) {
      final salt = entry['salt'];
      final hash = entry['hash'];
      if (salt != null &&
          hash != null &&
          _constantTimeEquals(_hashRecoveryCode(salt, normalized), hash)) {
        return true;
      }
    }
    return false;
  }

  Future<void> _storeSetup(TotpSetupData setup) async {
    final encodedRecovery = await _encodeRecoveryCodes(setup.recoveryCodes);
    try {
      await store.write(seedKey, setup.secret);
      await store.write(recoveryKey, encodedRecovery);
    } catch (_) {
      await store.delete(seedKey);
      await store.delete(recoveryKey);
      rethrow;
    }
  }

  Future<String> _encodeRecoveryCodes(List<String> codes) async {
    final entries = <Map<String, String>>[];
    for (final code in codes) {
      final salt = _encodeBase32(_randomBytes(16));
      entries.add({'salt': salt, 'hash': _hashRecoveryCode(salt, code)});
    }
    return jsonEncode(entries);
  }

  String _newRecoveryCode() {
    final random = Random.secure();
    final raw = List<String>.generate(
      16,
      (_) => _recoveryAlphabet[random.nextInt(_recoveryAlphabet.length)],
    ).join();
    return '${raw.substring(0, 4)}-${raw.substring(4, 8)}-'
        '${raw.substring(8, 12)}-${raw.substring(12)}';
  }

  String _hashRecoveryCode(String salt, String code) {
    final normalized = code.replaceAll('-', '').trim().toUpperCase();
    return sha256.convert(utf8.encode('$salt:$normalized')).toString();
  }

  bool _verifyTotp(String secret, String input) {
    if (!RegExp(r'^\d{6}$').hasMatch(input)) return false;
    final now = _clock().millisecondsSinceEpoch ~/ 1000;
    final counter = now ~/ 30;
    for (final offset in const [-1, 0, 1]) {
      if (_generateTotp(secret, counter + offset) == input) return true;
    }
    return false;
  }

  String _generateTotp(String secret, int counter) {
    final key = _decodeBase32(secret);
    final message = ByteData(8)..setUint64(0, counter, Endian.big);
    final digest = Hmac(sha1, key).convert(message.buffer.asUint8List()).bytes;
    final offset = digest.last & 0x0f;
    final binary =
        ((digest[offset] & 0x7f) << 24) |
        ((digest[offset + 1] & 0xff) << 16) |
        ((digest[offset + 2] & 0xff) << 8) |
        (digest[offset + 3] & 0xff);
    return binary.remainder(1000000).toString().padLeft(6, '0');
  }

  List<int> _randomBytes(int length) {
    final random = Random.secure();
    return List<int>.generate(length, (_) => random.nextInt(256));
  }

  String _encodeBase32(List<int> bytes) {
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
    var buffer = 0;
    var bits = 0;
    final output = StringBuffer();
    for (final byte in bytes) {
      buffer = (buffer << 8) | byte;
      bits += 8;
      while (bits >= 5) {
        bits -= 5;
        output.write(alphabet[(buffer >> bits) & 31]);
      }
    }
    if (bits > 0) output.write(alphabet[(buffer << (5 - bits)) & 31]);
    return output.toString();
  }

  List<int> _decodeBase32(String value) {
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
    var buffer = 0;
    var bits = 0;
    final output = <int>[];
    for (final character in value.toUpperCase().replaceAll('=', '').runes) {
      final index = alphabet.indexOf(String.fromCharCode(character));
      if (index < 0) throw const FormatException('Invalid TOTP secret');
      buffer = (buffer << 5) | index;
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        output.add((buffer >> bits) & 0xff);
      }
    }
    return output;
  }

  bool _constantTimeEquals(String left, String right) {
    if (left.length != right.length) return false;
    var difference = 0;
    for (var index = 0; index < left.length; index++) {
      difference |= left.codeUnitAt(index) ^ right.codeUnitAt(index);
    }
    return difference == 0;
  }
}
