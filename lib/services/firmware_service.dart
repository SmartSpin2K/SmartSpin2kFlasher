import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;

import '../models/chip_info.dart';
import 'firmware_http_client.dart';
import 'firmware_manifest.dart';

/// Represents a SmartSpin2k firmware release from GitHub.
class FirmwareRelease {
  final String tag;
  final String name;
  final String publishedAt;
  final bool hasSigningAssets;

  const FirmwareRelease({
    required this.tag,
    required this.name,
    required this.publishedAt,
    this.hasSigningAssets = false,
  });

  String get archiveName => 'SmartSpin2kFirmware-$tag.bin.zip';

  bool get requiresManifest {
    if (hasSigningAssets) return true;
    // Signing began with 26.12.7. Missing release assets must not silently
    // turn an official signed release into an unsigned legacy installation.
    final date = RegExp(r'^(\d{2})\.(\d{1,2})\.(\d{1,2})$').firstMatch(tag);
    if (date == null) return false;
    final year = int.parse(date[1]!);
    final month = int.parse(date[2]!);
    final day = int.parse(date[3]!);
    return !DateTime.utc(
      2000 + year,
      month,
      day,
    ).isBefore(DateTime.utc(2026, 12, 7));
  }

  String get displayName => '$name ($tag)';
}

/// Firmware files and LittleFS location for one SmartSpin2k board family.
class FirmwareImageSet {
  const FirmwareImageSet({
    required this.factoryFilename,
    required this.littlefsFilename,
    required this.littlefsAddress,
  });

  final String factoryFilename;
  final String littlefsFilename;
  final int littlefsAddress;

  FirmwareImages extract(Archive archive, {required bool requireLittlefs}) {
    Uint8List? read(String name, {required bool requiredImage}) {
      for (final entry in archive) {
        if (entry.name.toLowerCase() != name.toLowerCase()) continue;
        final data = entry.content;
        if (!entry.isFile ||
            data.isEmpty ||
            data.length != entry.size ||
            getCrc32(data) != entry.crc32) {
          throw FormatException('Damaged firmware file: $name');
        }
        return data;
      }
      if (requiredImage) {
        throw FormatException("Firmware ZIP is missing $name.");
      }
      return null;
    }

    return (
      factory: read(factoryFilename, requiredImage: true)!,
      littlefs: read(littlefsFilename, requiredImage: requireLittlefs),
    );
  }
}

typedef FirmwareImages = ({Uint8List factory, Uint8List? littlefs});

class FirmwareService {
  // Reuse a verified download for other boards. Refreshing the release list
  // creates new release objects, so a republished tag is checked again.
  static final _downloads = Expando<Uint8List>('firmware ZIP');

  static Future<http.Response> _get(
    Uri url, {
    Map<String, String>? headers,
  }) async {
    final client = await createFirmwareHttpClient();
    try {
      return await client.get(url, headers: headers);
    } finally {
      client.close();
    }
  }

  /// Return the release artifacts appropriate for the detected ESP target.
  static FirmwareImageSet factoryImageSetFor(SmartSpin2kChip chip) {
    switch (chip) {
      case SmartSpin2kChip.esp32:
        return const FirmwareImageSet(
          factoryFilename: 'firmware.factory.bin',
          littlefsFilename: 'littlefs.bin',
          littlefsAddress: 0x3D0000,
        );
      case SmartSpin2kChip.esp32s3:
        return const FirmwareImageSet(
          factoryFilename: 'S3firmware.factory.bin',
          littlefsFilename: 'S3littlefs.bin',
          littlefsAddress: 0x860000,
        );
    }
  }

  /// Fetch available releases from GitHub.
  static Future<List<FirmwareRelease>> listReleases({
    void Function(String)? onLog,
  }) async {
    onLog?.call('Fetching SmartSpin2k releases...\n');

    final response = await _get(
      Uri.parse('https://api.github.com/repos/doudar/SmartSpin2k/releases'),
      headers: {'Accept': 'application/vnd.github.v3+json'},
    );

    if (response.statusCode != 200) {
      throw Exception('Failed to fetch releases: HTTP ${response.statusCode}');
    }

    final List<dynamic> data = jsonDecode(response.body);
    final releases = <FirmwareRelease>[];

    for (final release in data) {
      final tag = release['tag_name'] as String? ?? '';
      final name = release['name'] as String? ?? tag;
      final publishedAt = release['published_at'] as String? ?? '';
      final assets = release['assets'] as List<dynamic>? ?? [];
      final names = assets.map((asset) => asset['name']).toSet();
      if (names.contains('SmartSpin2kFirmware-$tag.bin.zip')) {
        releases.add(
          FirmwareRelease(
            tag: tag,
            name: name,
            publishedAt: publishedAt,
            hasSigningAssets:
                names.contains('firmware-manifest.json') ||
                names.contains('firmware-manifest.sig'),
          ),
        );
      }
    }

    onLog?.call('Found ${releases.length} releases\n');
    return releases;
  }

  static Future<FirmwareImages> loadReleaseImages(
    FirmwareRelease release,
    SmartSpin2kChip chip, {
    void Function(String)? onLog,
    http.Client? client,
  }) async {
    final signed = release.requiresManifest;
    final bytes =
        _downloads[release] ??
        await _downloadRelease(release, client: client, onLog: onLog);
    final archive = ZipDecoder().decodeBytes(bytes);
    if (!signed &&
        archive.any((f) => f.name.toLowerCase().endsWith('.bin.sig'))) {
      throw const FormatException(
        'Signed firmware requires a signed release manifest.',
      );
    }
    final imageSet = factoryImageSetFor(chip);
    final images = imageSet.extract(archive, requireLittlefs: !signed);
    _downloads[release] = bytes;
    return images;
  }

  static Future<Uint8List> _downloadRelease(
    FirmwareRelease release, {
    http.Client? client,
    void Function(String)? onLog,
  }) async {
    final downloader = client ?? await createFirmwareHttpClient();
    Future<Uint8List> fetch(String name) async {
      final uri = Uri.https(
        'github.com',
        '/doudar/SmartSpin2k/releases/download/${release.tag}/$name',
      );
      final response = await downloader.get(uri);
      if (response.statusCode != 200) {
        throw Exception(
          'Failed to download $name: HTTP ${response.statusCode}',
        );
      }
      return response.bodyBytes;
    }

    try {
      FirmwareManifest? manifest;
      if (release.requiresManifest) {
        manifest = FirmwareManifest.verify(
          await fetch('firmware-manifest.json'),
          await fetch('firmware-manifest.sig'),
          tag: release.tag,
          archiveName: release.archiveName,
        );
      }
      final bytes = await fetch(release.archiveName);
      manifest?.checkArchive(bytes);
      if (manifest != null) onLog?.call('Verified the signed firmware ZIP.\n');

      return bytes;
    } finally {
      if (client == null) downloader.close();
    }
  }
}
