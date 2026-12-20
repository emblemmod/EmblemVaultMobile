import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/vault_core.dart';

VaultCore testCore() => const VaultCore(
  kdf: VaultKdfParameters(memory: 1024, iterations: 1, parallelism: 1),
);

void main() {
  test(
    'creates, unlocks, edits, searches, and saves encrypted records',
    () async {
      final core = testCore();
      final envelope = await core.create('correct horse battery staple');
      expect(utf8.decode(envelope), isNot(contains('correct horse')));

      final session = await core.unlock(
        envelope,
        'correct horse battery staple',
      );
      session.add(
        VaultItem(
          id: 'email-1',
          title: 'Personal email',
          username: 'alice@example.com',
          password: 'secret-value',
          notes: 'primary account',
          favorite: true,
        ),
      );
      expect(session.search('alice'), hasLength(1));
      expect(session.search('primary'), isEmpty);
      expect(session.search('primary', deep: true), hasLength(1));

      final saved = await core.save(session);
      session.lock();
      final restored = await core.unlock(saved, 'correct horse battery staple');
      expect(restored.items.single.password, 'secret-value');
      expect(restored.items.single.favorite, isTrue);
      restored.lock();
    },
  );

  test('rejects wrong passwords and tampered envelopes', () async {
    final core = testCore();
    final envelope = await core.create('12345678');

    expect(
      () => core.unlock(envelope, '87654321'),
      throwsA(isA<VaultException>()),
    );

    final tampered = [...envelope];
    tampered[tampered.length - 1] ^= 1;
    expect(
      () => core.unlock(tampered, '12345678'),
      throwsA(isA<VaultException>()),
    );
  });

  test(
    'encrypts and decrypts attachments in multiple authenticated chunks',
    () async {
      final core = testCore();
      final envelope = await core.create('12345678');
      final session = await core.unlock(envelope, '12345678');
      final data = List<int>.generate(10_000, (index) => index % 251);

      final encrypted = await core.encryptAttachment(
        session,
        'attachment-1',
        data,
        chunkSize: 4096,
      );
      expect(encrypted, isNot(equals(data)));
      expect(
        await core.decryptAttachment(session, 'attachment-1', encrypted),
        data,
      );

      await expectLater(
        core.decryptAttachment(session, 'other-attachment', encrypted),
        throwsA(isA<VaultException>()),
      );
      final tampered = [...encrypted];
      tampered[tampered.length - 1] ^= 1;
      await expectLater(
        core.decryptAttachment(session, 'attachment-1', tampered),
        throwsA(isA<VaultException>()),
      );
      session.lock();
    },
  );

  test('requires eight characters for a new master password', () async {
    expect(() => testCore().create('short'), throwsA(isA<VaultException>()));
  });

  test('locked sessions reject access and destroy the in-memory key', () async {
    final core = testCore();
    final envelope = await core.create('12345678');
    final session = await core.unlock(envelope, '12345678');
    session.lock();

    expect(session.isLocked, isTrue);
    expect(() => session.search('anything'), throwsA(isA<VaultException>()));
    expect(() => core.save(session), throwsA(isA<VaultException>()));
  });
}
