import 'package:archive_plus/archive_plus.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/auto_lock_policy.dart';
import 'package:emblem_vault_mobile/vault_core/transfer_limits.dart';
import 'package:emblem_vault_mobile/vault_core/user_preferences.dart';
import 'package:emblem_vault_mobile/vault_core/vault_core.dart';
import 'package:emblem_vault_mobile/vault_core/vault_snapshot.dart';
import 'package:emblem_vault_mobile/vault_core/vault_snapshot_bundle.dart';

void main() {
  test(
    'round-trips a bounded snapshot with encrypted envelope and attachments',
    () {
      const codec = VaultSnapshotCodec();
      final snapshot = VaultSnapshot(
        envelope: [1, 2, 3],
        attachments: {
          'one': [4, 5, 6],
          'two': [7, 8],
        },
      );
      final encoded = codec.encode(snapshot);
      final restored = codec.decode(encoded);
      expect(restored.envelope, [1, 2, 3]);
      expect(restored.attachments['one'], [4, 5, 6]);
      expect(restored.attachments['two'], [7, 8]);
    },
  );

  test('round-trips user settings in a snapshot', () {
    final snapshot = VaultSnapshot(
      envelope: [1, 2, 3],
      attachments: {},
      settings: VaultSnapshotSettings(
        preferences: UserPreferences(
          languageCode: 'en',
          themeMode: 'dark',
          advancedSecurityEnabled: true,
          searchFavoritesOnly: true,
        ),
        limits: TransferLimits.defaults,
        autoLockPolicy: AutoLockPolicy(minutes: 15),
      ),
    );
    final codec = VaultSnapshotCodec();
    final restored = codec.decode(codec.encode(snapshot));
    expect(restored.settings, isNotNull);
    expect(restored.settings!.preferences.languageCode, 'en');
    expect(restored.settings!.preferences.themeMode, 'dark');
    expect(restored.settings!.preferences.advancedSecurityEnabled, isTrue);
    expect(restored.settings!.preferences.searchFavoritesOnly, isTrue);
    expect(restored.settings!.autoLockPolicy.minutes, 15);
  });

  test('packages an Advanced snapshot with its matching recovery code', () {
    final snapshotBytes = const VaultSnapshotCodec().encode(
      const VaultSnapshot(
        envelope: [1, 2, 3],
        attachments: {},
        requiresTotp: true,
        securityProfile: 'advanced',
        totpRecovery: [
          {'salt': 'salt', 'hash': 'hash'},
          {'salt': 'salt', 'hash': 'hash'},
          {'salt': 'salt', 'hash': 'hash'},
          {'salt': 'salt', 'hash': 'hash'},
          {'salt': 'salt', 'hash': 'hash'},
          {'salt': 'salt', 'hash': 'hash'},
          {'salt': 'salt', 'hash': 'hash'},
          {'salt': 'salt', 'hash': 'hash'},
          {'salt': 'salt', 'hash': 'hash'},
          {'salt': 'salt', 'hash': 'hash'},
        ],
        recoveryCodeEnvelope: {
          'salt': 'salt',
          'nonce': 'nonce',
          'cipherText': 'cipherText',
          'mac': 'mac',
        },
        recoverySeedEnvelope: {
          'salt': 'salt',
          'nonce': 'nonce',
          'cipherText': 'cipherText',
          'mac': 'mac',
        },
      ),
    );
    final bundleCodec = const VaultSnapshotBundleCodec();
    final bundle = bundleCodec.encode(
      snapshotBytes: snapshotBytes,
      recoveryCode: 'ABCD-EFGH-IJKL-MNOP',
    );
    final decoded = bundleCodec.decode(bundle);
    expect(decoded.snapshotBytes, snapshotBytes);
    expect(decoded.recoveryCode, 'ABCD-EFGH-IJKL-MNOP');
    expect(decoded.securityProfile, 'advanced');
  });

  test('rejects a snapshot bundle with a changed snapshot payload', () {
    final snapshotBytes = const VaultSnapshotCodec().encode(
      const VaultSnapshot(envelope: [1, 2, 3], attachments: {}),
    );
    final bundleCodec = const VaultSnapshotBundleCodec();
    final bundle = bundleCodec.encode(snapshotBytes: snapshotBytes);
    final tampered = [...bundle]..[bundle.length - 1] ^= 1;
    expect(() => bundleCodec.decode(tampered), throwsA(isA<VaultException>()));
  });

  test('protects and opens a snapshot bundle with a ZIP password', () {
    final snapshotBytes = const VaultSnapshotCodec().encode(
      const VaultSnapshot(envelope: [1, 2, 3], attachments: {}),
    );
    final codec = const VaultSnapshotBundleCodec();
    final bundle = codec.encode(
      snapshotBytes: snapshotBytes,
      password: 'zip-password-123',
    );
    expect(
      () => codec.decode(bundle, password: 'wrong-password'),
      throwsA(isA<VaultException>()),
    );
    final decoded = codec.decode(bundle, password: 'zip-password-123');
    expect(decoded.snapshotBytes, snapshotBytes);
  });

  test(
    'verifies snapshot master passwords before second-factor restore',
    () async {
      const core = VaultCore(
        kdf: VaultKdfParameters(memory: 1024, iterations: 1, parallelism: 1),
      );
      final verifier = await core.createSnapshotPasswordVerifier('12345678');
      expect(
        await core.verifySnapshotPasswordVerifier(verifier, '12345678'),
        isTrue,
      );
      expect(
        await core.verifySnapshotPasswordVerifier(verifier, 'wrong-password'),
        isFalse,
      );
    },
  );

  test('rejects traversal ids and tampered snapshot bytes', () {
    const codec = VaultSnapshotCodec();
    expect(
      () => codec.encode(
        const VaultSnapshot(
          envelope: [1],
          attachments: {
            '../bad': [2],
          },
        ),
      ),
      throwsA(isA<VaultException>()),
    );
    final encoded = codec.encode(
      const VaultSnapshot(envelope: [1], attachments: {}),
    );
    final tampered = [...encoded]..[encoded.length - 1] ^= 1;
    expect(() => codec.decode(tampered), throwsA(isA<VaultException>()));
  });

  test('enforces snapshot size and archive security bounds', () {
    const codec = VaultSnapshotCodec(
      maxSnapshotBytes: 100,
      maxAttachmentBytes: 50,
    );
    expect(
      () => codec.encode(
        VaultSnapshot(
          envelope: List<int>.filled(101, 1),
          attachments: const {},
        ),
      ),
      throwsA(isA<VaultException>()),
    );
    final zip = ArchivePlus.builder()
        .addText('../manifest.json', '{}')
        .encodeZip();
    expect(() => codec.decode(zip), throwsA(isA<VaultException>()));
  });
}
