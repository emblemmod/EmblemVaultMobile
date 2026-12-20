import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

class UpdateInfo {
  const UpdateInfo({
    required this.version,
    required this.buildNumber,
    required this.releaseNotes,
    required this.downloadUrl,
    this.releaseUrl,
    this.mandatory = false,
  });

  final String version;
  final int buildNumber;
  final String releaseNotes;
  final Uri downloadUrl;
  final Uri? releaseUrl;
  final bool mandatory;
}

class UpdateService {
  UpdateService({Uri? manifestUri, this.productId = defaultProductId})
    : manifestUri = manifestUri ?? defaultManifestUri;

  static const defaultProductId = 'emblem-vault-mobile';
  static final Uri defaultManifestUri = Uri.parse(
    'https://raw.githubusercontent.com/emblemmod/EmblemVaultMobile/main/updates.json',
  );

  final Uri manifestUri;
  final String productId;

  Future<UpdateInfo?> check() async {
    try {
      final package = await PackageInfo.fromPlatform();
      final response = await http
          .get(manifestUri, headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 5));
      if (response.statusCode != 200) return null;
      final decoded = jsonDecode(response.body);
      if (decoded is! Map || decoded['products'] is! Map) return null;
      final products = Map<String, dynamic>.from(decoded['products'] as Map);
      final product = products[productId];
      if (product is! Map) return null;
      final values = Map<String, dynamic>.from(product);
      final version = values['latestVersion'] ?? values['version'];
      final build = values['buildNumber'];
      final notes = values['releaseNotes'];
      final releaseUrl = _parseUrl(values['releaseUrl'] ?? values['page']);
      final downloadUrl = _parseUrl(
        values['downloadUrl'] ??
            (values['full'] is Map ? values['full']['url'] : null) ??
            values['releaseUrl'] ??
            values['page'],
      );
      if (version is! String || downloadUrl == null) return null;
      final remoteBuild = build is int ? build : 0;
      if (!_isNewer(
        version,
        remoteBuild,
        package.version,
        int.tryParse(package.buildNumber) ?? 0,
      )) {
        return null;
      }
      return UpdateInfo(
        version: version,
        buildNumber: remoteBuild,
        releaseNotes: notes is String ? notes : '',
        downloadUrl: downloadUrl,
        releaseUrl: releaseUrl,
        mandatory: values['mandatory'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> open(UpdateInfo info) async {
    final target = info.releaseUrl ?? info.downloadUrl;
    try {
      final launched = await launchUrl(
        target,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) {
        await launchUrl(target, mode: LaunchMode.platformDefault);
      }
    } catch (_) {
      await launchUrl(target, mode: LaunchMode.platformDefault);
    }
  }

  Uri? _parseUrl(dynamic value) {
    if (value is! String) return null;
    final uri = Uri.tryParse(value);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      return null;
    }
    return uri;
  }

  bool _isNewer(String remote, int remoteBuild, String local, int localBuild) {
    final comparison = _compareVersions(remote, local);
    return comparison > 0 || (comparison == 0 && remoteBuild > localBuild);
  }

  int _compareVersions(String left, String right) {
    final a = left.split('.').map((value) => int.tryParse(value) ?? 0).toList();
    final b = right
        .split('.')
        .map((value) => int.tryParse(value) ?? 0)
        .toList();
    for (var index = 0; index < 3; index++) {
      final av = index < a.length ? a[index] : 0;
      final bv = index < b.length ? b[index] : 0;
      if (av != bv) return av.compareTo(bv);
    }
    return 0;
  }
}
