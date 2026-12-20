import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/csv_document.dart';

void main() {
  test('detects semicolon CSV and parses quoted values', () {
    final document = CsvDocument.parse(
      'Username;Identifier;Notes\n'
      'alice;"id-1";"Line one\nLine two"\n',
    );

    expect(document.delimiter, ';');
    expect(document.rows, [
      ['Username', 'Identifier', 'Notes'],
      ['alice', 'id-1', 'Line one\nLine two'],
    ]);
    expect(document.columnCount, 3);
    expect(document.truncated, isFalse);
  });

  test('supports escaped quotes and removes the final empty line', () {
    final document = CsvDocument.parse(
      'Name,Comment\nAlice,"She said ""hi"""\n',
    );

    expect(document.rows, [
      ['Name', 'Comment'],
      ['Alice', 'She said "hi"'],
    ]);
  });

  test('marks rows and columns beyond preview bounds as truncated', () {
    final document = CsvDocument.parse(
      'a;b;c\n1;2;3\n4;5;6',
      maxRows: 2,
      maxColumns: 2,
    );

    expect(document.rows, [
      ['a', 'b'],
      ['1', '2'],
    ]);
    expect(document.truncated, isTrue);
  });
}
