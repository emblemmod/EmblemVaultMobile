import 'package:archive_plus/archive_plus.dart';
import 'package:archive/archive.dart' as aes_archive;

class ArchiveEntryView {
  const ArchiveEntryView({
    required this.name,
    required this.size,
    required this.directory,
    this.encrypted = false,
  });

  final String name;
  final int size;
  final bool directory;
  final bool encrypted;
}

class ArchiveInspector {
  const ArchiveInspector({
    this.policy = const ArchiveSecurityPolicy(
      maxTotalUncompressedSize: 64 * 1024 * 1024,
      maxEntrySize: 64 * 1024 * 1024,
      maxEntryCount: 5000,
      maxCompressionRatio: 100,
      minRatioCheckBytes: 1024 * 1024,
      allowPathTraversal: false,
      allowSymlinks: false,
      strictChecksum: true,
    ),
  });

  final ArchiveSecurityPolicy policy;

  List<ArchiveEntryView> list(
    List<int> bytes, {
    String? fileName,
    String? password,
  }) {
    final lowerName = fileName?.toLowerCase() ?? '';
    final looksLikeZip =
        lowerName.endsWith('.zip') ||
        (bytes.length >= 4 &&
            bytes[0] == 0x50 &&
            bytes[1] == 0x4b &&
            bytes[2] == 0x03 &&
            bytes[3] == 0x04);
    ZipArchiveSummary? zipSummary;
    if (looksLikeZip) {
      zipSummary = ArchivePlus.inspectZip(bytes, securityPolicy: policy);
      if (zipSummary.encryptedCount > 0 &&
          (password == null || password.isEmpty)) {
        throw const ArchivePasswordException('Archive password is required');
      }
    }
    if (zipSummary != null && zipSummary.encryptedCount > 0) {
      final archive = aes_archive.ZipDecoder().decodeBytes(
        bytes,
        password: password,
        verify: true,
      );
      for (final entry in archive.files) {
        if (entry.isFile) entry.readBytes();
      }
      return [
        for (final entry in archive.files)
          ArchiveEntryView(
            name: entry.name,
            size: entry.size,
            directory: entry.isDirectory,
            encrypted: true,
          ),
      ];
    }
    final archive = ArchivePlus.decodeAuto(
      bytes,
      fileName: fileName,
      password: password,
      securityPolicy: policy,
    );
    return [
      for (final entry in archive)
        ArchiveEntryView(
          name: entry.name,
          size: entry.size,
          directory: entry.isDirectory,
          encrypted: entry.isEncrypted,
        ),
    ];
  }
}
