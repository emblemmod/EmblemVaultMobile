import 'dart:convert';

import 'package:archive_plus/archive_plus.dart';

import 'vault_core.dart';

enum OfficeDocumentKind { docx, xlsx, pptx }

class OfficeDocument {
  const OfficeDocument({
    required this.kind,
    required this.text,
    required this.editable,
    this.rows = const [],
  });

  final OfficeDocumentKind kind;
  final String text;
  final bool editable;
  final List<List<String>> rows;
}

class OfficeDocumentCodec {
  const OfficeDocumentCodec({this.maxBytes = 16 * 1024 * 1024});

  final int maxBytes;

  OfficeDocument inspect(List<int> bytes, String name) {
    if (bytes.length > maxBytes) {
      throw const VaultException('Office document preview limit exceeded');
    }
    final kind = _kind(name);
    if (kind == null) throw const VaultException('Unsupported Office document');
    final archive = ArchivePlus.decodeAuto(
      bytes,
      fileName: name,
      securityPolicy: const ArchiveSecurityPolicy(
        maxTotalUncompressedSize: 64 * 1024 * 1024,
        maxEntrySize: 16 * 1024 * 1024,
        maxEntryCount: 5000,
        maxCompressionRatio: 100,
        allowPathTraversal: false,
        allowSymlinks: false,
        strictChecksum: true,
      ),
    );
    final parts = _xmlParts(archive, kind);
    final rows = _extractRows(parts, archive, kind);
    final text = rows.isNotEmpty
        ? rows.map((row) => row.join('\t')).join('\n')
        : _extractText(parts.join('\n'));
    return OfficeDocument(kind: kind, text: text, editable: false, rows: rows);
  }

  OfficeDocumentKind? _kind(String name) {
    switch (name.toLowerCase().split('.').last) {
      case 'docx':
        return OfficeDocumentKind.docx;
      case 'xlsx':
        return OfficeDocumentKind.xlsx;
      case 'pptx':
        return OfficeDocumentKind.pptx;
      default:
        return null;
    }
  }

  List<String> _partNames(OfficeDocumentKind kind) {
    switch (kind) {
      case OfficeDocumentKind.docx:
        return const ['word/document.xml', 'word/header', 'word/footer'];
      case OfficeDocumentKind.xlsx:
        return const ['xl/sharedStrings.xml', 'xl/worksheets/'];
      case OfficeDocumentKind.pptx:
        return const ['ppt/slides/slide'];
    }
  }

  List<String> _xmlParts(Archive archive, OfficeDocumentKind kind) {
    final names = _partNames(kind);
    return [
      for (final entry in archive)
        if (entry.isFile && names.any(entry.name.startsWith))
          utf8.decode(entry.bytes, allowMalformed: true),
    ];
  }

  List<List<String>> _extractRows(
    List<String> parts,
    Archive archive,
    OfficeDocumentKind kind,
  ) {
    switch (kind) {
      case OfficeDocumentKind.xlsx:
        return _extractSpreadsheetRows(parts, archive);
      case OfficeDocumentKind.docx:
        return _extractParagraphRows(parts);
      case OfficeDocumentKind.pptx:
        return _extractSlideRows(parts);
    }
  }

  List<List<String>> _extractParagraphRows(List<String> parts) {
    final rows = <List<String>>[];
    for (final xml in parts) {
      for (final paragraph in RegExp(
        r'<(?:w:)?p\b[^>]*>(.*?)</(?:w:)?p>',
        dotAll: true,
      ).allMatches(xml)) {
        final value = _extractText(paragraph.group(1) ?? '').trim();
        if (value.isNotEmpty) rows.add([value]);
      }
    }
    return rows;
  }

  List<List<String>> _extractSlideRows(List<String> parts) {
    final rows = <List<String>>[];
    for (final xml in parts) {
      final values = RegExp(r'<(?:a:)?t\b[^>]*>(.*?)</(?:a:)?t>', dotAll: true)
          .allMatches(xml)
          .map((match) => _decodeEntities(match.group(1) ?? '').trim())
          .where((value) => value.isNotEmpty)
          .toList();
      if (values.isNotEmpty) rows.add([values.join(' ')]);
    }
    return rows;
  }

  List<List<String>> _extractSpreadsheetRows(
    List<String> parts,
    Archive archive,
  ) {
    final shared = <String>[];
    for (final entry in archive) {
      if (!entry.isFile || entry.name != 'xl/sharedStrings.xml') continue;
      final xml = utf8.decode(entry.bytes, allowMalformed: true);
      for (final item in RegExp(
        r'<si\b[^>]*>(.*?)</si>',
        dotAll: true,
      ).allMatches(xml)) {
        shared.add(_extractText(item.group(1) ?? '').trim());
      }
    }
    final rows = <List<String>>[];
    for (final xml in parts) {
      for (final rowMatch in RegExp(
        r'<(?:x:)?row\b[^>]*>(.*?)</(?:x:)?row>',
        dotAll: true,
      ).allMatches(xml)) {
        final cells = <String>[];
        for (final cell in RegExp(
          r'<(?:x:)?c\b([^>]*)>(.*?)</(?:x:)?c>',
          dotAll: true,
        ).allMatches(rowMatch.group(1) ?? '')) {
          final attributes = cell.group(1) ?? '';
          final body = cell.group(2) ?? '';
          final type = RegExp(r'\bt="([^"]+)"')
              .firstMatch(attributes)
              ?.group(1);
          final raw =
              RegExp(
                r'<(?:x:)?v\b[^>]*>(.*?)</(?:x:)?v>',
                dotAll: true,
              ).firstMatch(body)?.group(1) ??
              RegExp(
                r'<(?:x:)?t\b[^>]*>(.*?)</(?:x:)?t>',
                dotAll: true,
              ).firstMatch(body)?.group(1) ??
              '';
          final decoded = _decodeEntities(raw.trim());
          final value =
              type == 's' &&
                  int.tryParse(decoded) != null &&
                  int.parse(decoded) < shared.length
              ? shared[int.parse(decoded)]
              : decoded;
          cells.add(value);
        }
        if (cells.any((value) => value.isNotEmpty)) rows.add(cells);
      }
    }
    return rows;
  }

  String _extractText(String xml) {
    final matches = RegExp(
      r'<(?:\w+:)?t\b[^>]*>(.*?)</(?:\w+:)?t>',
      dotAll: true,
    ).allMatches(xml);
    final parts = matches
        .map((match) => _decodeEntities(match.group(1) ?? ''))
        .where((value) => value.isNotEmpty)
        .toList();
    return parts.join('\n');
  }

  String _decodeEntities(String value) => value
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');
}
