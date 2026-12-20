class CsvDocument {
  const CsvDocument({
    required this.rows,
    required this.delimiter,
    required this.truncated,
  });

  final List<List<String>> rows;
  final String delimiter;
  final bool truncated;

  int get columnCount => rows.fold<int>(
    0,
    (maximum, row) => row.length > maximum ? row.length : maximum,
  );

  factory CsvDocument.parse(
    String source, {
    int maxRows = 2000,
    int maxColumns = 100,
  }) {
    if (maxRows < 1 || maxColumns < 1) {
      throw ArgumentError('CSV limits must be positive');
    }

    final normalized = source.startsWith('\uFEFF')
        ? source.substring(1)
        : source;
    final delimiter = _detectDelimiter(normalized);
    final parsedRows = <List<String>>[];
    var row = <String>[];
    var cell = StringBuffer();
    var inQuotes = false;
    var closedQuote = false;
    var truncated = false;

    void addCell() {
      if (row.length < maxColumns) {
        row.add(cell.toString());
      } else {
        truncated = true;
      }
      cell = StringBuffer();
      closedQuote = false;
    }

    void addRow() {
      addCell();
      if (parsedRows.length < maxRows) {
        parsedRows.add(row);
      } else {
        truncated = true;
      }
      row = <String>[];
    }

    for (var index = 0; index < normalized.length; index++) {
      final character = normalized[index];
      if (inQuotes) {
        if (character == '"') {
          if (index + 1 < normalized.length && normalized[index + 1] == '"') {
            cell.write('"');
            index++;
          } else {
            inQuotes = false;
            closedQuote = true;
          }
        } else {
          cell.write(character);
        }
        continue;
      }

      if (character == '"' && cell.isEmpty) {
        inQuotes = true;
        continue;
      }
      if (closedQuote &&
          character != delimiter &&
          character != '\r' &&
          character != '\n') {
        cell.write(character);
        closedQuote = false;
        continue;
      }
      if (character == delimiter) {
        addCell();
      } else if (character == '\n') {
        addRow();
      } else if (character != '\r') {
        cell.write(character);
      }
    }

    if (inQuotes ||
        cell.isNotEmpty ||
        row.isNotEmpty ||
        normalized.endsWith(delimiter)) {
      addRow();
    }

    while (parsedRows.isNotEmpty &&
        parsedRows.last.every((value) => value.isEmpty)) {
      parsedRows.removeLast();
    }

    return CsvDocument(
      rows: List.unmodifiable(parsedRows),
      delimiter: delimiter,
      truncated: truncated,
    );
  }

  static String _detectDelimiter(String source) {
    const candidates = [',', ';', '\t', '|'];
    final counts = <String, int>{
      for (final candidate in candidates)
        candidate: _countDelimiter(source, candidate),
    };
    var selected = ',';
    var highest = 0;
    for (final candidate in candidates) {
      final count = counts[candidate]!;
      if (count > highest) {
        highest = count;
        selected = candidate;
      }
    }
    return selected;
  }

  static int _countDelimiter(String source, String delimiter) {
    var count = 0;
    var inQuotes = false;
    var lines = 0;
    for (var index = 0; index < source.length && lines < 20; index++) {
      final character = source[index];
      if (character == '"') {
        if (inQuotes && index + 1 < source.length && source[index + 1] == '"') {
          index++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (character == delimiter && !inQuotes) {
        count++;
      } else if (character == '\n' && !inQuotes) {
        lines++;
      }
    }
    return count;
  }
}
