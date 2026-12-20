import 'package:archive_plus/archive_plus.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/office_document.dart';
import 'package:emblem_vault_mobile/vault_core/vault_core.dart';

void main() {
  test('extracts basic DOCX paragraphs for read-only preview', () {
    final bytes = ArchivePlus.builder()
        .addText(
          'word/document.xml',
          '<w:document><w:body><w:p><w:r><w:t>Hello</w:t></w:r></w:p></w:body></w:document>',
        )
        .addText('[Content_Types].xml', '<Types/>')
        .encodeZip();
    const codec = OfficeDocumentCodec();
    final document = codec.inspect(bytes, 'note.docx');
    expect(document.text, 'Hello');
    expect(document.rows, [
      ['Hello'],
    ]);
    expect(document.editable, isFalse);
  });

  test('extracts spreadsheet rows for structured preview', () {
    final bytes = ArchivePlus.builder()
        .addText(
          'xl/sharedStrings.xml',
          '<sst><si><t>First Name</t></si><si><t>Alice</t></si></sst>',
        )
        .addText(
          'xl/worksheets/sheet1.xml',
          '<worksheet><sheetData><row><c t="s"><v>0</v></c></row><row><c t="s"><v>1</v></c></row></sheetData></worksheet>',
        )
        .encodeZip();
    final document = const OfficeDocumentCodec().inspect(bytes, 'data.xlsx');
    expect(document.rows, [
      ['First Name'],
      ['Alice'],
    ]);
    expect(document.text, 'First Name\nAlice');
  });
  test('extracts PPTX text and rejects unsupported formats', () {
    final bytes = ArchivePlus.builder()
        .addText(
          'ppt/slides/slide1.xml',
          '<p:sld><a:t>Slide title</a:t></p:sld>',
        )
        .encodeZip();
    expect(
      const OfficeDocumentCodec().inspect(bytes, 'deck.pptx').text,
      'Slide title',
    );
    expect(
      () => const OfficeDocumentCodec().inspect(bytes, 'old.doc'),
      throwsA(isA<VaultException>()),
    );
  });
}
