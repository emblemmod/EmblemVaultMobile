import 'package:archive_plus/archive_plus.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archive/archive.dart' as aes_archive;

import 'package:emblem_vault_mobile/vault_core/archive_inspector.dart';

void main() {
  test('lists safe archive entries without extracting them to disk', () {
    final bytes = ArchivePlus.builder()
        .addText('docs/readme.txt', 'hello')
        .addDirectory('images/')
        .encodeZip();

    final entries = const ArchiveInspector().list(
      bytes,
      fileName: 'sample.zip',
    );
    expect(
      entries.map((entry) => entry.name),
      containsAll(['docs/readme.txt', 'images/']),
    );
    expect(
      entries.firstWhere((entry) => entry.name == 'images/').directory,
      isTrue,
    );
  });

  test('opens password-protected ZIP metadata with the supplied password', () {
    final bytes = ArchivePlus.builder()
        .addText('private/readme.txt', 'secret')
        .encodeZip(options: const ZipEncodeOptions(password: 'open-sesame'));

    expect(
      () => const ArchiveInspector().list(bytes, fileName: 'private.zip'),
      throwsA(isA<ArchivePasswordException>()),
    );
    expect(
      const ArchiveInspector()
          .list(bytes, fileName: 'private.zip', password: 'open-sesame')
          .single
          .name,
      'private/readme.txt',
    );
  });
  test('opens WinZip AES ZIP metadata with the supplied password', () {
    final archive = aes_archive.Archive()
      ..addFile(aes_archive.ArchiveFile.string('private/readme.txt', 'secret'));
    final bytes = aes_archive.ZipEncoder(password: 'open-sesame')
        .encodeBytes(archive);

    expect(
      const ArchiveInspector().list(
        bytes,
        fileName: 'private-aes.zip',
        password: 'open-sesame',
      ),
      hasLength(1),
    );
    expect(
      () => const ArchiveInspector().list(
        bytes,
        fileName: 'private-aes.zip',
        password: 'wrong',
      ),
      throwsA(isA<aes_archive.ArchivePasswordException>()),
    );
  });
  test('rejects traversal entries under the default security policy', () {
    final bytes = ArchivePlus.builder()
        .addText('../escape.txt', 'bad')
        .encodeZip();
    expect(
      () => const ArchiveInspector().list(bytes, fileName: 'unsafe.zip'),
      throwsA(isA<ArchiveException>()),
    );
  });
}
