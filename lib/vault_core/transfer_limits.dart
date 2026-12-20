import 'dart:convert';

class TransferLimits {
  const TransferLimits({
    required this.importBytes,
    required this.textPreviewBytes,
    required this.imagePreviewBytes,
    required this.officePreviewBytes,
    required this.pdfPreviewBytes,
    required this.archivePreviewBytes,
    required this.exportBytes,
    required this.imageDecodePixels,
  });

  static const defaults = TransferLimits(
    importBytes: 128 * 1024 * 1024,
    textPreviewBytes: 8 * 1024 * 1024,
    imagePreviewBytes: 64 * 1024 * 1024,
    officePreviewBytes: 64 * 1024 * 1024,
    pdfPreviewBytes: 128 * 1024 * 1024,
    archivePreviewBytes: 64 * 1024 * 1024,
    exportBytes: 128 * 1024 * 1024,
    imageDecodePixels: 16 * 1000 * 1000,
  );

  static const hardCaps = TransferLimits(
    importBytes: 1024 * 1024 * 1024,
    textPreviewBytes: 64 * 1024 * 1024,
    imagePreviewBytes: 256 * 1024 * 1024,
    officePreviewBytes: 256 * 1024 * 1024,
    pdfPreviewBytes: 512 * 1024 * 1024,
    archivePreviewBytes: 256 * 1024 * 1024,
    exportBytes: 1024 * 1024 * 1024,
    imageDecodePixels: 50 * 1000 * 1000,
  );

  final int importBytes;
  final int textPreviewBytes;
  final int imagePreviewBytes;
  final int officePreviewBytes;
  final int pdfPreviewBytes;
  final int archivePreviewBytes;
  final int exportBytes;
  final int imageDecodePixels;

  TransferLimits copyWith({
    int? importBytes,
    int? textPreviewBytes,
    int? imagePreviewBytes,
    int? officePreviewBytes,
    int? pdfPreviewBytes,
    int? archivePreviewBytes,
    int? exportBytes,
    int? imageDecodePixels,
  }) {
    final candidate = TransferLimits(
      importBytes: importBytes ?? this.importBytes,
      textPreviewBytes: textPreviewBytes ?? this.textPreviewBytes,
      imagePreviewBytes: imagePreviewBytes ?? this.imagePreviewBytes,
      officePreviewBytes: officePreviewBytes ?? this.officePreviewBytes,
      pdfPreviewBytes: pdfPreviewBytes ?? this.pdfPreviewBytes,
      archivePreviewBytes: archivePreviewBytes ?? this.archivePreviewBytes,
      exportBytes: exportBytes ?? this.exportBytes,
      imageDecodePixels: imageDecodePixels ?? this.imageDecodePixels,
    );
    return candidate.clamped();
  }

  TransferLimits clamped() => TransferLimits(
    importBytes: importBytes.clamp(1, hardCaps.importBytes),
    textPreviewBytes: textPreviewBytes.clamp(1, hardCaps.textPreviewBytes),
    imagePreviewBytes: imagePreviewBytes.clamp(1, hardCaps.imagePreviewBytes),
    officePreviewBytes: officePreviewBytes.clamp(
      1,
      hardCaps.officePreviewBytes,
    ),
    pdfPreviewBytes: pdfPreviewBytes.clamp(1, hardCaps.pdfPreviewBytes),
    archivePreviewBytes: archivePreviewBytes.clamp(
      1,
      hardCaps.archivePreviewBytes,
    ),
    exportBytes: exportBytes.clamp(1, hardCaps.exportBytes),
    imageDecodePixels: imageDecodePixels.clamp(1, hardCaps.imageDecodePixels),
  );

  Map<String, int> toJson() => {
    'importBytes': importBytes,
    'textPreviewBytes': textPreviewBytes,
    'imagePreviewBytes': imagePreviewBytes,
    'officePreviewBytes': officePreviewBytes,
    'pdfPreviewBytes': pdfPreviewBytes,
    'archivePreviewBytes': archivePreviewBytes,
    'exportBytes': exportBytes,
    'imageDecodePixels': imageDecodePixels,
  };

  factory TransferLimits.fromJson(Map<String, dynamic> json) {
    int value(String key, int fallback) =>
        json[key] is int ? json[key] as int : fallback;
    return TransferLimits(
      importBytes: value('importBytes', defaults.importBytes),
      textPreviewBytes: value('textPreviewBytes', defaults.textPreviewBytes),
      imagePreviewBytes: value('imagePreviewBytes', defaults.imagePreviewBytes),
      officePreviewBytes: value(
        'officePreviewBytes',
        defaults.officePreviewBytes,
      ),
      pdfPreviewBytes: value('pdfPreviewBytes', defaults.pdfPreviewBytes),
      archivePreviewBytes: value(
        'archivePreviewBytes',
        defaults.archivePreviewBytes,
      ),
      exportBytes: value('exportBytes', defaults.exportBytes),
      imageDecodePixels: value('imageDecodePixels', defaults.imageDecodePixels),
    ).clamped();
  }

  String toJsonString() => jsonEncode(toJson());

  static TransferLimits fromJsonString(String value) {
    final decoded = jsonDecode(value);
    if (decoded is! Map) {
      return defaults;
    }
    return TransferLimits.fromJson(Map<String, dynamic>.from(decoded));
  }

  static TransferLimits preset(String name) {
    switch (name) {
      case 'performance':
        return defaults.copyWith(
          importBytes: 256 * 1024 * 1024,
          textPreviewBytes: 16 * 1024 * 1024,
          imagePreviewBytes: 128 * 1024 * 1024,
          officePreviewBytes: 128 * 1024 * 1024,
          pdfPreviewBytes: 256 * 1024 * 1024,
          archivePreviewBytes: 128 * 1024 * 1024,
          exportBytes: 512 * 1024 * 1024,
          imageDecodePixels: 32 * 1000 * 1000,
        );
      case 'economy':
        return defaults.copyWith(
          importBytes: 64 * 1024 * 1024,
          textPreviewBytes: 4 * 1024 * 1024,
          imagePreviewBytes: 32 * 1024 * 1024,
          officePreviewBytes: 32 * 1024 * 1024,
          pdfPreviewBytes: 64 * 1024 * 1024,
          archivePreviewBytes: 32 * 1024 * 1024,
          exportBytes: 128 * 1024 * 1024,
          imageDecodePixels: 8 * 1000 * 1000,
        );
      default:
        return defaults;
    }
  }
}

String formatLimitBytes(int bytes) {
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024 * 1024)).round()} GiB';
  }
  return '${(bytes / (1024 * 1024)).round()} MiB';
}
