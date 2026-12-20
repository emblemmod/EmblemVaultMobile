import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'attachment_transfer.dart';
import 'biometric_unlock.dart';
import 'vault_attachment_store.dart';
import 'vault_core.dart';
import 'vault_file_store.dart';
import 'vault_snapshot.dart';
import 'vault_snapshot_restorer.dart';
import 'totp_auth.dart';

Future<Map<String, Object?>> _decodeSnapshotForRestoreInIsolate(
  Map<String, Object?> input,
) async {
  final codec = VaultSnapshotCodec(
    maxSnapshotBytes: input['maxSnapshotBytes']! as int,
    maxAttachmentBytes: input['maxAttachmentBytes']! as int,
    maxAttachmentCount: input['maxAttachmentCount']! as int,
  );
  final snapshot = codec.decode(List<int>.from(input['bytes']! as List<int>));
  return {
    'envelope': snapshot.envelope,
    'attachments': snapshot.attachments,
    'requiresTotp': snapshot.requiresTotp,
    'securityProfile': snapshot.securityProfile,
    'settings': snapshot.settings?.toJson(),
    'masterPasswordVerifier': snapshot.masterPasswordVerifier,
    'totpRecovery': snapshot.totpRecovery,
    'recoveryCodeEnvelope': snapshot.recoveryCodeEnvelope,
    'recoveryCodeSalt': snapshot.recoveryCodeSalt,
    'recoverySeedEnvelope': snapshot.recoverySeedEnvelope,
  };
}

VaultSnapshot _snapshotFromMessage(Map<String, Object?> message) {
  return VaultSnapshot(
    envelope: List<int>.from(message['envelope']! as List<int>),
    attachments: {
      for (final entry in (message['attachments']! as Map).entries)
        entry.key as String: List<int>.from(entry.value as List<int>),
    },
    requiresTotp: message['requiresTotp'] == true,
    securityProfile: message['securityProfile']! as String,
    settings: VaultSnapshotSettings.fromJson(message['settings']),
    masterPasswordVerifier: message['masterPasswordVerifier'] is Map
        ? Map<String, String>.from(message['masterPasswordVerifier'] as Map)
        : null,
    totpRecovery: (message['totpRecovery'] as List)
        .map((entry) => Map<String, String>.from(entry as Map))
        .toList(),
    recoveryCodeEnvelope: message['recoveryCodeEnvelope'] is Map
        ? Map<String, String>.from(message['recoveryCodeEnvelope'] as Map)
        : null,
    recoveryCodeSalt: message['recoveryCodeSalt'] as String?,
    recoverySeedEnvelope: message['recoverySeedEnvelope'] is Map
        ? Map<String, String>.from(message['recoverySeedEnvelope'] as Map)
        : null,
  );
}

Future<VaultSnapshot> decodeSnapshotForRestore(
  List<int> bytes, {
  VaultSnapshotCodec codec = const VaultSnapshotCodec(),
}) async {
  final message = await Isolate.run(
    () => _decodeSnapshotForRestoreInIsolate({
      'bytes': bytes,
      'maxSnapshotBytes': codec.maxSnapshotBytes,
      'maxAttachmentBytes': codec.maxAttachmentBytes,
      'maxAttachmentCount': codec.maxAttachmentCount,
    }),
  );
  return _snapshotFromMessage(message);
}

Future<bool> _verifySnapshotPasswordVerifierInIsolate(
  Map<String, Object?> input,
) async {
  final verifier = Map<String, String>.from(input['verifier']! as Map);
  final password = input['password']! as String;
  return const VaultCore().verifySnapshotPasswordVerifier(verifier, password);
}

Future<Map<String, String>> _createSnapshotPasswordVerifierInIsolate(
  Map<String, Object?> input,
) async {
  final params = VaultKdfParameters.fromJson(
    Map<String, dynamic>.from(input['kdf']! as Map),
  );
  return VaultCore(kdf: params)
      .createSnapshotPasswordVerifier(input['password']! as String);
}

Future<List<int>> _encodeSnapshotInIsolate(Map<String, Object?> input) async {
  final settingsValue = input['settings'];
  final settings = settingsValue is Map
      ? VaultSnapshotSettings.fromJson(settingsValue)
      : null;
  final snapshot = VaultSnapshot(
    envelope: List<int>.from(input['envelope']! as List<int>),
    attachments: {
      for (final entry in (input['attachments']! as Map).entries)
        entry.key as String: List<int>.from(entry.value as List<int>),
    },
    requiresTotp: input['requiresTotp'] == true,
    securityProfile: input['securityProfile']! as String,
    settings: settings,
    masterPasswordVerifier: input['masterPasswordVerifier'] is Map
        ? Map<String, String>.from(input['masterPasswordVerifier'] as Map)
        : null,
    totpRecovery: (input['totpRecovery'] as List)
        .map((entry) => Map<String, String>.from(entry as Map))
        .toList(),
    recoveryCodeEnvelope: input['recoveryCodeEnvelope'] is Map
        ? Map<String, String>.from(input['recoveryCodeEnvelope'] as Map)
        : null,
    recoverySeedEnvelope: input['recoverySeedEnvelope'] is Map
        ? Map<String, String>.from(input['recoverySeedEnvelope'] as Map)
        : null,
  );
  final codec = VaultSnapshotCodec(
    maxSnapshotBytes: input['maxSnapshotBytes']! as int,
    maxAttachmentBytes: input['maxAttachmentBytes']! as int,
    maxAttachmentCount: input['maxAttachmentCount']! as int,
  );
  return codec.encode(snapshot);
}

enum VaultControllerStatus { loading, needsCreation, locked, unlocked, error }

class VaultSnapshotExport {
  const VaultSnapshotExport({required this.bytes, this.recoveryCode});

  final List<int> bytes;
  final String? recoveryCode;
}

class VaultController extends ChangeNotifier {
  VaultController({
    required this.storage,
    VaultCore? core,
    this.biometric,
    this.totp,
    this.attachments,
  }) : core = core ?? const VaultCore();

  final VaultStorage storage;
  final VaultCore core;
  final BiometricUnlockService? biometric;
  final TotpAuthService? totp;
  final AttachmentStorage? attachments;

  VaultControllerStatus _status = VaultControllerStatus.loading;
  VaultSession? _session;
  Object? _error;
  bool _recoveryRenewalRequired = false;

  VaultControllerStatus get status => _status;
  VaultSession? get session => _session;
  Object? get error => _error;
  bool get hasVault =>
      _status != VaultControllerStatus.needsCreation &&
      _status != VaultControllerStatus.loading;
  bool get isUnlocked =>
      _status == VaultControllerStatus.unlocked && _session != null;
  List<VaultItem> get items =>
      List.unmodifiable(_session?.items ?? const <VaultItem>[]);
  Future<bool> get biometricEnabled async => biometric?.isEnabled ?? false;
  Future<bool> get biometricAvailable async => biometric?.isSupported ?? false;
  Future<bool> get totpEnabled async {
    final envelope = await storage.read();
    return envelope != null && core.requiresTotp(envelope);
  }

  Future<bool> get totpConfigured async => totp?.isEnabled ?? false;
  Future<int> get recoveryCodeCount async => totp?.recoveryCodeCount ?? 0;
  bool get recoveryRenewalRequired => _recoveryRenewalRequired;

  TotpSetupData? beginTotpSetup() => totp?.beginSetup();

  Future<void> confirmTotpSetup(
    TotpSetupData setup,
    String masterPassword,
    String code,
  ) async {
    _ensureUnlocked();
    final service = totp;
    if (service == null) throw const VaultException('TOTP is unavailable');
    final envelope = await storage.read();
    if (envelope == null) throw const VaultException('Vault does not exist');
    if (core.requiresTotp(envelope)) {
      throw const VaultException('TOTP is already enabled');
    }
    final verification = await core.unlock(envelope, masterPassword);
    verification.lock();
    final factorSalt = core.createTotpFactorSalt();
    await service.confirmSetup(setup, code);
    final factor = await service.authorizedFactor(
      input: code,
      salt: factorSalt,
    );
    if (factor == null) {
      await service.disable();
      throw const VaultException('Invalid two-step verification code');
    }
    try {
      final updated = await core.rekeyAuthentication(
        _session!,
        masterPassword,
        enableTotp: true,
        totpFactor: factor,
        factorSalt: factorSalt,
      );
      await storage.write(updated);
      notifyListeners();
    } catch (_) {
      await service.disable();
      rethrow;
    } finally {
      factor.fillRange(0, factor.length, 0);
    }
  }

  Future<void> replaceTotpSetup(
    TotpSetupData setup,
    String masterPassword,
    String code,
  ) async {
    _ensureUnlocked();
    final service = totp;
    if (service == null) throw const VaultException('TOTP is unavailable');
    final previousSeed = await service.currentSeed();
    final previousRecovery = await service.recoveryMetadata();
    try {
      await confirmTotpSetup(setup, masterPassword, code);
    } catch (_) {
      if (previousSeed != null && previousRecovery.length == 10) {
        await service.importSnapshotSeed(previousSeed, previousRecovery);
      } else {
        await service.disable();
      }
      rethrow;
    }
  }

  Future<List<String>> renewRecoveryCodesAfterUnlock() async {
    _ensureUnlocked();
    if (!_recoveryRenewalRequired) return const [];
    final service = totp;
    if (service == null || !await service.isEnabled) {
      throw const VaultException('Two-step verification is unavailable');
    }
    final codes = await service.regenerateRecoveryCodes();
    _recoveryRenewalRequired = false;
    notifyListeners();
    return codes;
  }

  Future<List<String>> regenerateRecoveryCodes(
    String masterPassword,
    String code,
  ) async {
    _ensureUnlocked();
    final service = totp;
    final envelope = await storage.read();
    if (service == null || envelope == null || !core.requiresTotp(envelope)) {
      throw const VaultException('Two-step verification is not enabled');
    }
    final factor = await service.authorizedCurrentFactor(
      input: code,
      salt: core.totpFactorSalt(envelope),
    );
    if (factor == null) {
      throw const VaultException('Invalid current Authenticator code');
    }
    try {
      final verification = await core.unlock(
        envelope,
        masterPassword,
        totpFactor: factor,
      );
      verification.lock();
      final codes = await service.regenerateRecoveryCodes();
      _recoveryRenewalRequired = false;
      notifyListeners();
      return codes;
    } finally {
      factor.fillRange(0, factor.length, 0);
    }
  }

  Future<void> enableExistingTotp(String masterPassword, String code) async {
    _ensureUnlocked();
    final service = totp;
    final envelope = await storage.read();
    if (service == null || envelope == null) {
      throw const VaultException('Two-step verification is unavailable');
    }
    if (core.requiresTotp(envelope)) return;
    final seed = await service.currentSeedForCode(code);
    if (seed == null) {
      throw const VaultException('Invalid current Authenticator code');
    }
    final factorSalt = core.createTotpFactorSalt();
    final factor = await service.deriveFactor(factorSalt);
    if (factor == null) {
      throw const VaultException('Two-step verification is unavailable');
    }
    try {
      final verification = await core.unlock(envelope, masterPassword);
      verification.lock();
      final updated = await core.rekeyAuthentication(
        _session!,
        masterPassword,
        enableTotp: true,
        totpFactor: factor,
        factorSalt: factorSalt,
      );
      await storage.write(updated);
      notifyListeners();
    } finally {
      factor.fillRange(0, factor.length, 0);
    }
  }

  Future<void> disableTotp(String masterPassword, String code) async {
    _ensureUnlocked();
    final service = totp;
    if (service == null) throw const VaultException('TOTP is unavailable');
    final envelope = await storage.read();
    if (envelope == null || !core.requiresTotp(envelope)) {
      throw const VaultException('Two-step verification is not enabled');
    }
    final factor = await service.authorizedFactor(
      input: code,
      salt: core.totpFactorSalt(envelope),
    );
    if (factor == null) {
      throw const VaultException('Invalid two-step verification code');
    }
    final verification = await core.unlock(
      envelope,
      masterPassword,
      totpFactor: factor,
    );
    verification.lock();
    try {
      final updated = await core.rekeyAuthentication(
        _session!,
        masterPassword,
        enableTotp: false,
      );
      await storage.write(updated);
      notifyListeners();
    } finally {
      factor.fillRange(0, factor.length, 0);
    }
  }

  Future<void> initialize() async {
    _status = VaultControllerStatus.loading;
    _error = null;
    notifyListeners();
    try {
      final envelope = await storage.read();
      _status = envelope == null
          ? VaultControllerStatus.needsCreation
          : VaultControllerStatus.locked;
    } catch (error) {
      _error = error;
      _status = VaultControllerStatus.error;
    }
    notifyListeners();
  }

  Future<void> create(String password) async {
    _clearError();
    try {
      final envelope = await core.create(password);
      await storage.write(envelope);
      await _unlockEnvelope(envelope, password);
    } catch (error) {
      _setError(error);
      rethrow;
    }
  }

  Future<void> unlock(String password, {String? totpCode}) async {
    _clearError();
    try {
      final envelope = await storage.read();
      if (envelope == null) throw const VaultException('Vault does not exist');
      final factor = await _totpFactor(envelope, totpCode);
      try {
        await _unlockEnvelope(envelope, password, totpFactor: factor);
        _recoveryRenewalRequired =
            await totp?.isEnabled == true && await recoveryCodeCount <= 1;
      } finally {
        factor?.fillRange(0, factor.length, 0);
      }
    } catch (error) {
      _setError(error);
      rethrow;
    }
  }

  Future<void> verifyMasterPassword(String masterPassword) async {
    final envelope = await storage.read();
    if (envelope == null) throw const VaultException('Vault does not exist');
    if (core.requiresTotp(envelope)) {
      final service = totp;
      if (service == null) {
        throw const VaultException('Two-step verification is unavailable');
      }
      final factor = await service.deriveFactor(core.totpFactorSalt(envelope));
      if (factor == null) {
        throw const VaultException('Two-step verification is unavailable');
      }
      try {
        final verification = await core.unlock(
          envelope,
          masterPassword,
          totpFactor: factor,
        );
        verification.lock();
      } finally {
        factor.fillRange(0, factor.length, 0);
      }
      return;
    }
    final verification = await core.unlock(envelope, masterPassword);
    verification.lock();
  }

  Future<void> reauthenticate(String masterPassword, {String? totpCode}) async {
    final envelope = await storage.read();
    if (envelope == null) throw const VaultException('Vault does not exist');
    final factor = await _totpFactor(envelope, totpCode);
    try {
      final verification = await core.unlock(
        envelope,
        masterPassword,
        totpFactor: factor,
      );
      verification.lock();
    } finally {
      factor?.fillRange(0, factor.length, 0);
    }
  }

  Future<bool> enableBiometricUnlock() async {
    _ensureUnlocked();
    final service = biometric;
    if (service == null) return false;
    try {
      return await service.enable(_session!);
    } catch (_) {
      return false;
    }
  }

  Future<void> disableBiometricUnlock() async {
    await biometric?.disable();
  }

  Future<List<int>?> authenticateBiometricKey() async {
    final service = biometric;
    if (service == null || !await service.isEnabled) return null;
    return service.authenticatedKey();
  }

  Future<bool> unlockWithBiometricKey(List<int> key, {String? totpCode}) async {
    VaultSession? session;
    try {
      final envelope = await storage.read();
      if (envelope == null) return false;
      session = await core.unlockWithKey(envelope, key);
      if (core.requiresTotp(envelope) && !await _isTotpSatisfied(totpCode)) {
        session.lock();
        return false;
      }
      _session?.lock();
      _session = session;
      _status = VaultControllerStatus.unlocked;
      _recoveryRenewalRequired =
          await totp?.isEnabled == true && await recoveryCodeCount <= 1;
      _error = null;
      notifyListeners();
      return true;
    } catch (error) {
      session?.lock();
      _setError(error);
      return false;
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  Future<bool> unlockBiometrically({String? totpCode}) async {
    final key = await authenticateBiometricKey();
    if (key == null) return false;
    return unlockWithBiometricKey(key, totpCode: totpCode);
  }

  Future<List<int>> exportSnapshot({
    VaultSnapshotCodec codec = const VaultSnapshotCodec(),
    String? totpCode,
    String? masterPassword,
    VaultSnapshotSettings? settings,
  }) async {
    final result = await exportSnapshotBundle(
      codec: codec,
      totpCode: totpCode,
      masterPassword: masterPassword,
      settings: settings,
    );
    return result.bytes;
  }

  Future<VaultSnapshotExport> exportSnapshotBundle({
    VaultSnapshotCodec codec = const VaultSnapshotCodec(),
    String? totpCode,
    String? masterPassword,
    bool advancedSecurity = false,
    VaultSnapshotSettings? settings,
    List<int>? authorizedTotpFactor,
  }) async {
    _ensureUnlocked();
    final storedEnvelope = await storage.read();
    if (storedEnvelope == null) {
      throw const VaultException('Vault does not exist');
    }
    final factor = authorizedTotpFactor == null
        ? await _totpFactor(storedEnvelope, totpCode)
        : List<int>.from(authorizedTotpFactor);
    try {
      final store = attachments;
      final encryptedAttachments = <String, List<int>>{};
      if (store != null) {
        for (final item in _session!.items) {
          for (final attachment in item.attachments) {
            final encrypted = await store.read(attachment.id);
            if (encrypted == null) {
              throw const VaultException('Attachment not found');
            }
            encryptedAttachments[attachment.id] = encrypted;
          }
        }
      }
      final currentEnvelope = await core.save(_session!);
      final totpEnabled = core.requiresTotp(storedEnvelope);
      if (advancedSecurity && !totpEnabled) {
        throw const VaultException(
          'Advanced security requires two-step verification',
        );
      }
      final recovery = totpEnabled
          ? await totp!.recoveryMetadata()
          : const <Map<String, String>>[];
      if (totpEnabled && masterPassword == null) {
        throw const VaultException('Master password is required for backup');
      }
      final seed = totpEnabled ? await totp!.currentSeed() : null;
      if (totpEnabled && seed == null) {
        throw const VaultException('Invalid current Authenticator code');
      }
      final recoveryCode = advancedSecurity
          ? core.createSnapshotRecoveryCode()
          : null;
      final masterPasswordVerifier = masterPassword == null
          ? null
          : await compute(_createSnapshotPasswordVerifierInIsolate, {
              'password': masterPassword,
              'kdf': core.kdf.toJson(),
            });
      final seedEnvelope = seed == null
          ? null
          : advancedSecurity
          ? await core.wrapRecoveryDataKey(utf8.encode(seed), recoveryCode!)
          : await core.wrapTotpSeedForSnapshot(
              seed: seed,
              masterPassword: masterPassword!,
            );
      final recoveryCodeEnvelope = recoveryCode == null
          ? null
          : await core.wrapRecoveryDataKey(currentEnvelope, recoveryCode);
      final bytes = await compute(_encodeSnapshotInIsolate, {
        'envelope': currentEnvelope,
        'attachments': encryptedAttachments,
        'requiresTotp': totpEnabled,
        'securityProfile': advancedSecurity ? 'advanced' : 'standard',
        'settings': settings?.toJson(),
        'masterPasswordVerifier': masterPasswordVerifier,
        'totpRecovery': recovery,
        'recoveryCodeEnvelope': recoveryCodeEnvelope,
        'recoverySeedEnvelope': seedEnvelope,
        'maxSnapshotBytes': codec.maxSnapshotBytes,
        'maxAttachmentBytes': codec.maxAttachmentBytes,
        'maxAttachmentCount': codec.maxAttachmentCount,
      });
      return VaultSnapshotExport(bytes: bytes, recoveryCode: recoveryCode);
    } finally {
      factor?.fillRange(0, factor.length, 0);
    }
  }

  Future<void> verifySnapshotMasterPassword(
    List<int> snapshotBytes,
    String password,
  ) async {
    final snapshot = await decodeSnapshotForRestore(snapshotBytes);
    final verifier = snapshot.masterPasswordVerifier;
    if (verifier != null) {
      final valid = await compute(_verifySnapshotPasswordVerifierInIsolate, {
        'verifier': verifier,
        'password': password,
      });
      if (!valid) {
        throw const VaultException('Invalid snapshot master password');
      }
      return;
    }
    if (!snapshot.requiresTotp) {
      final verification = await core.unlock(snapshot.envelope, password);
      verification.lock();
      return;
    }
    final storedEnvelope = await storage.read();
    final service = totp;
    if (storedEnvelope == null || service == null || !await service.isEnabled) {
      return;
    }
    final factor = await service.deriveFactor(
      core.totpFactorSalt(snapshot.envelope),
    );
    if (factor == null) return;
    try {
      final verification = await core.unlock(
        snapshot.envelope,
        password,
        totpFactor: factor,
      );
      verification.lock();
    } catch (_) {
      throw const VaultException('Invalid snapshot master password');
    } finally {
      factor.fillRange(0, factor.length, 0);
    }
  }

  Future<List<int>?> authorizeCurrentTotpFactor(String code) async {
    final envelope = await storage.read();
    final service = totp;
    if (envelope == null || service == null || !core.requiresTotp(envelope)) {
      return null;
    }
    return service.authorizedCurrentFactor(
      input: code,
      salt: core.totpFactorSalt(envelope),
    );
  }

  Future<bool> verifyCurrentTotpCode(String code) async {
    final envelope = await storage.read();
    final service = totp;
    if (envelope == null || service == null || !core.requiresTotp(envelope)) {
      return false;
    }
    final factor = await service.authorizedCurrentFactor(
      input: code,
      salt: core.totpFactorSalt(envelope),
    );
    if (factor == null) return false;
    factor.fillRange(0, factor.length, 0);
    return true;
  }

  Future<bool> verifyConfiguredTotpCode(String code) async {
    final service = totp;
    if (service == null) return false;
    return await service.currentSeedForCode(code) != null;
  }

  Future<bool> verifyTotpSetupCode(TotpSetupData setup, String code) async {
    return totp?.verifySetupCode(setup, code) ?? false;
  }

  Future<bool> verifySnapshotTotpCode(
    List<int> snapshotBytes,
    String password,
    String code,
  ) async {
    final snapshot = await decodeSnapshotForRestore(snapshotBytes);
    if (!snapshot.requiresTotp) return true;
    if (snapshot.securityProfile == 'advanced') return true;
    final recoverySeedEnvelope = snapshot.recoverySeedEnvelope;
    final service = totp;
    if (recoverySeedEnvelope == null || service == null) return false;
    try {
      final seed = await core.unwrapTotpSeedForSnapshot(
        envelope: recoverySeedEnvelope,
        masterPassword: password,
        legacyTotpCode: code,
      );
      return service.verifySeedCode(seed, code);
    } catch (_) {
      return false;
    }
  }

  Future<void> restoreSnapshot(
    List<int> snapshotBytes,
    String password, {
    VaultSnapshotCodec codec = const VaultSnapshotCodec(),
    String? totpCode,
    String? recoveryCode,
    TotpTransferData? totpTransfer,
    void Function(VaultSnapshotSettings settings)? onSettingsRestored,
  }) async {
    final store = attachments;
    if (store == null) {
      throw const VaultException('Attachment storage unavailable');
    }
    var restoreData = snapshotBytes;
    final snapshot = await decodeSnapshotForRestore(
      snapshotBytes,
      codec: codec,
    );
    if (snapshot.securityProfile == 'advanced') {
      if (recoveryCode == null || recoveryCode.trim().isEmpty) {
        throw const VaultException(
          'Advanced snapshot recovery code is required',
        );
      }
      final recoveryEnvelope = snapshot.recoveryCodeEnvelope;
      if (recoveryEnvelope == null) {
        throw const VaultException(
          'Advanced snapshot recovery metadata missing',
        );
      }
      late final List<int> recoveredEnvelope;
      try {
        recoveredEnvelope = await core.unwrapRecoveryDataKey(
          recoveryEnvelope,
          recoveryCode,
        );
      } catch (_) {
        throw const VaultException('Invalid advanced snapshot recovery code');
      }
      if (!_sameBytes(recoveredEnvelope, snapshot.envelope)) {
        recoveredEnvelope.fillRange(0, recoveredEnvelope.length, 0);
        throw const VaultException('Invalid advanced snapshot recovery code');
      }
      recoveredEnvelope.fillRange(0, recoveredEnvelope.length, 0);
    }
    List<int>? totpFactor;
    if (snapshot.requiresTotp) {
      final service = totp;
      final recoverySeedEnvelope = snapshot.recoverySeedEnvelope;
      if (service == null || recoverySeedEnvelope == null) {
        throw const VaultException('Two-step verification is required');
      }
      final seed = snapshot.securityProfile == 'advanced'
          ? await _unwrapAdvancedTotpSeed(snapshot, recoveryCode!)
          : await core.unwrapTotpSeedForSnapshot(
              envelope: recoverySeedEnvelope,
              masterPassword: password,
              legacyTotpCode: totpCode,
            );
      if (snapshot.securityProfile != 'advanced' &&
          (totpCode == null ||
              totpCode.trim().isEmpty ||
              !service.verifySeedCode(seed, totpCode))) {
        throw const VaultException('Invalid two-step verification code');
      }
      await service.importSnapshotSeed(seed, snapshot.totpRecovery);
      totpFactor = await service.deriveFactor(
        core.totpFactorSalt(snapshot.envelope),
      );
      if (totpFactor == null) {
        throw const VaultException('Two-step verification is unavailable');
      }
    }
    final decodedRestoreSnapshot = identical(restoreData, snapshotBytes)
        ? snapshot
        : await decodeSnapshotForRestore(restoreData, codec: codec);
    final restorer = VaultSnapshotRestorer(
      vaultStorage: storage,
      attachmentStorage: store,
      core: core,
      codec: codec,
    );
    try {
      await restorer.restore(
        restoreData,
        password,
        totpFactor: totpFactor,
        decodedSnapshot: decodedRestoreSnapshot,
      );
    } finally {
      totpFactor?.fillRange(0, totpFactor.length, 0);
    }
    lock();
    await initialize();
    if (snapshot.settings != null) {
      onSettingsRestored?.call(snapshot.settings!);
    }
  }

  Future<void> changeMasterPassword(
    String currentPassword,
    String newPassword, {
    String? totpCode,
    AttachmentCancellationToken? cancellation,
    void Function(AttachmentProgress progress)? onProgress,
  }) async {
    _ensureUnlocked();
    final envelope = await storage.read();
    if (envelope == null) throw const VaultException('Vault does not exist');
    final factor = await _totpFactor(envelope, totpCode);
    final verification = await core.unlock(
      envelope,
      currentPassword,
      totpFactor: factor,
    );
    verification.lock();
    List<int>? nextFactor;
    List<int>? nextFactorSalt;
    if (core.requiresTotp(envelope)) {
      nextFactorSalt = core.createTotpFactorSalt();
      nextFactor = await totp?.deriveFactor(nextFactorSalt);
      if (nextFactor == null) {
        factor?.fillRange(0, factor.length, 0);
        throw const VaultException('Two-step verification is unavailable');
      }
    }
    try {
      final store = attachments;
      if (store == null) {
        throw const VaultException('Attachment storage unavailable');
      }
      final oldAttachments = await store.readAll();
      final result = await core.changePassword(
        _session!,
        newPassword,
        oldAttachments,
        totpFactor: nextFactor,
        factorSalt: nextFactorSalt,
        cancellation: cancellation,
        onProgress: onProgress,
      );
      try {
        await store.replaceAll(result.attachments);
        await storage.write(result.envelope);
      } catch (error) {
        try {
          await store.replaceAll(oldAttachments);
        } catch (_) {
          throw const VaultException(
            'Password change failed and rollback was incomplete',
          );
        }
        rethrow;
      }
      final oldSession = _session;
      _session = result.session;
      oldSession?.lock();
      await biometric?.disable();
      notifyListeners();
    } finally {
      factor?.fillRange(0, factor.length, 0);
      nextFactor?.fillRange(0, nextFactor.length, 0);
    }
  }

  Future<void> save() async {
    _ensureUnlocked();
    try {
      final envelope = await core.save(_session!);
      await storage.write(envelope);
    } catch (error) {
      _setError(error);
      rethrow;
    }
  }

  Future<void> add(VaultItem item) async {
    _ensureUnlocked();
    _session!.add(item);
    await save();
    notifyListeners();
  }

  Future<void> update(VaultItem item) async {
    _ensureUnlocked();
    _session!.update(item);
    await save();
    notifyListeners();
  }

  Future<void> remove(String id) async {
    _ensureUnlocked();
    _session!.remove(id);
    await save();
    notifyListeners();
  }

  Future<VaultAttachment> addAttachment({
    required String itemId,
    required String name,
    required List<int> data,
    String? mimeType,
    AttachmentCancellationToken? cancellation,
    void Function(AttachmentProgress progress)? onProgress,
  }) async {
    _ensureUnlocked();
    final store = attachments;
    if (store == null) {
      throw const VaultException('Attachment storage unavailable');
    }
    final item = _session!.find(itemId);
    if (item == null) throw const VaultException('Vault item not found');
    final id =
        '${DateTime.now().microsecondsSinceEpoch}_${item.attachments.length}';
    final encrypted = await core.encryptAttachment(
      _session!,
      id,
      data,
      cancellation: cancellation,
      onProgress: onProgress,
    );
    try {
      await store.write(id, encrypted);
    } catch (_) {
      await store.delete(id);
      rethrow;
    }
    final previousAttachments = item.attachments;
    final attachment = VaultAttachment(
      id: id,
      name: name,
      size: data.length,
      mimeType: mimeType,
      createdAt: DateTime.now().toUtc(),
    );
    item.attachments = List.unmodifiable([...previousAttachments, attachment]);
    try {
      await save();
    } catch (_) {
      item.attachments = previousAttachments;
      try {
        await store.delete(id);
      } catch (_) {}
      rethrow;
    }
    notifyListeners();
    return attachment;
  }

  Future<VaultAttachment> addAttachmentStream({
    required String itemId,
    required String name,
    required Stream<List<int>> data,
    int? size,
    String? mimeType,
    AttachmentCancellationToken? cancellation,
    void Function(AttachmentProgress progress)? onProgress,
  }) async {
    _ensureUnlocked();
    final store = attachments;
    if (store == null) {
      throw const VaultException('Attachment storage unavailable');
    }
    final item = _session!.find(itemId);
    if (item == null) throw const VaultException('Vault item not found');
    final id =
        '${DateTime.now().microsecondsSinceEpoch}_${item.attachments.length}';
    final encrypted = core.encryptAttachmentStream(
      _session!,
      id,
      data,
      totalBytes: size,
      cancellation: cancellation,
      onProgress: onProgress,
    );
    try {
      await store.writeStream(id, encrypted);
    } catch (_) {
      await store.delete(id);
      rethrow;
    }
    final previousAttachments = item.attachments;
    final attachment = VaultAttachment(
      id: id,
      name: name,
      size: size ?? 0,
      mimeType: mimeType,
      createdAt: DateTime.now().toUtc(),
    );
    item.attachments = List.unmodifiable([...previousAttachments, attachment]);
    try {
      await save();
    } catch (_) {
      item.attachments = previousAttachments;
      try {
        await store.delete(id);
      } catch (_) {}
      rethrow;
    }
    notifyListeners();
    return attachment;
  }

  Future<List<int>> readAttachment(
    String id, {
    int? totalBytes,
    AttachmentCancellationToken? cancellation,
    void Function(AttachmentProgress progress)? onProgress,
  }) async {
    _ensureUnlocked();
    final store = attachments;
    if (store == null) {
      throw const VaultException('Attachment storage unavailable');
    }
    final encrypted = await store.read(id);
    if (encrypted == null) throw const VaultException('Attachment not found');
    return core.decryptAttachment(
      _session!,
      id,
      encrypted,
      totalBytes: totalBytes,
      cancellation: cancellation,
      onProgress: onProgress,
    );
  }

  Stream<List<int>> readAttachmentStream(
    String id, {
    int? totalBytes,
    AttachmentCancellationToken? cancellation,
    void Function(AttachmentProgress progress)? onProgress,
  }) {
    _ensureUnlocked();
    final store = attachments;
    if (store == null) {
      throw const VaultException('Attachment storage unavailable');
    }
    return core.decryptAttachmentStream(
      _session!,
      id,
      store.readStream(id),
      totalBytes: totalBytes,
      cancellation: cancellation,
      onProgress: onProgress,
    );
  }

  Future<void> replaceAttachment({
    required String itemId,
    required String attachmentId,
    required List<int> data,
  }) async {
    _ensureUnlocked();
    final store = attachments;
    if (store == null) {
      throw const VaultException('Attachment storage unavailable');
    }
    final item = _session!.find(itemId);
    if (item == null) throw const VaultException('Vault item not found');
    final existing = item.attachments
        .where((attachment) => attachment.id == attachmentId)
        .toList();
    if (existing.isEmpty) throw const VaultException('Attachment not found');
    final encrypted = await core.encryptAttachment(
      _session!,
      attachmentId,
      data,
    );
    await store.write(attachmentId, encrypted);
    item.attachments = List.unmodifiable(
      item.attachments.map(
        (attachment) => attachment.id == attachmentId
            ? VaultAttachment(
                id: attachment.id,
                name: attachment.name,
                size: data.length,
                mimeType: attachment.mimeType,
                createdAt: attachment.createdAt,
              )
            : attachment,
      ),
    );
    await save();
    notifyListeners();
  }

  Future<void> removeAttachment(String itemId, String attachmentId) =>
      removeAttachments(itemId, [attachmentId]);

  Future<void> removeAttachments(
    String itemId,
    Iterable<String> attachmentIds,
  ) async {
    _ensureUnlocked();
    final store = attachments;
    if (store == null) {
      throw const VaultException('Attachment storage unavailable');
    }
    final item = _session!.find(itemId);
    if (item == null) throw const VaultException('Vault item not found');
    final ids = attachmentIds.toSet();
    if (ids.isEmpty) return;
    final original = item.attachments;
    final removed = original
        .where((attachment) => ids.contains(attachment.id))
        .toList();
    if (removed.length != ids.length) {
      throw const VaultException('Attachment not found');
    }
    final encrypted = <String, List<int>>{};
    for (final attachment in removed) {
      final value = await store.read(attachment.id);
      if (value == null) throw const VaultException('Attachment not found');
      encrypted[attachment.id] = value;
    }
    item.attachments = List.unmodifiable(
      original.where((attachment) => !ids.contains(attachment.id)),
    );
    try {
      for (final id in ids) {
        await store.delete(id);
      }
      await save();
    } catch (_) {
      item.attachments = original;
      for (final entry in encrypted.entries) {
        await store.write(entry.key, entry.value);
      }
      rethrow;
    }
    notifyListeners();
  }

  void lock() {
    _session?.lock();
    _session = null;
    if (_status != VaultControllerStatus.needsCreation) {
      _status = VaultControllerStatus.locked;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _session?.lock();
    _session = null;
    super.dispose();
  }

  Future<void> _unlockEnvelope(
    List<int> envelope,
    String password, {
    List<int>? totpFactor,
  }) async {
    final session = await core.unlock(
      envelope,
      password,
      totpFactor: totpFactor,
    );
    try {
      _session?.lock();
      _session = session;
      _status = VaultControllerStatus.unlocked;
      notifyListeners();
    } catch (_) {
      session.lock();
      rethrow;
    }
  }

  Future<String> _unwrapAdvancedTotpSeed(
    VaultSnapshot snapshot,
    String recoveryCode,
  ) async {
    try {
      final clear = await core.unwrapRecoveryDataKey(
        snapshot.recoverySeedEnvelope!,
        recoveryCode,
      );
      try {
        return utf8.decode(clear);
      } finally {
        clear.fillRange(0, clear.length, 0);
      }
    } catch (_) {
      throw const VaultException('Invalid advanced snapshot recovery code');
    }
  }

  Future<List<int>?> _totpFactor(List<int> envelope, String? code) async {
    if (!core.requiresTotp(envelope)) return null;
    final service = totp;
    if (service == null || code == null || code.trim().isEmpty) {
      throw const VaultException('Two-step verification is required');
    }
    final factor = await service.authorizedFactor(
      input: code,
      salt: core.totpFactorSalt(envelope),
    );
    if (factor == null) {
      throw const VaultException('Invalid two-step verification code');
    }
    return factor;
  }

  Future<bool> _isTotpSatisfied(String? code) async {
    final service = totp;
    if (service == null || !await service.isEnabled) return true;
    return code != null && await service.verify(code);
  }

  void _ensureUnlocked() {
    if (!isUnlocked) throw const VaultException('Vault is locked');
  }

  void _clearError() {
    _error = null;
    if (_status == VaultControllerStatus.error) {
      _status = VaultControllerStatus.locked;
    }
    notifyListeners();
  }

  void _setError(Object error) {
    _error = error;
    notifyListeners();
  }
}

bool _sameBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) return false;
  }
  return true;
}
