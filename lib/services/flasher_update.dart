import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:pub_semver/pub_semver.dart';

import 'firmware_http_client.dart';

const _repository = 'SmartSpin2K/SmartSpin2kFlasher';
const _assets = {
  'windows': 'SmartSpin2kFlasher-windows-setup.exe',
  'macos': 'SmartSpin2kFlasher-macos.dmg',
  'linux': 'SmartSpin2kFlasher-linux.tar.gz',
};
const _timeout = Duration(seconds: 30);

class FlasherUpdate {
  const FlasherUpdate._(this.tag, this.url, this.size, this.digest);

  final String tag;
  final Uri url;
  final int size;
  final String digest;

  static Future<FlasherUpdate?> check(String installedVersion) async {
    final client = await createFirmwareHttpClient();
    try {
      final response = await client
          .get(
            Uri.https('api.github.com', '/repos/$_repository/releases/latest'),
          )
          .timeout(_timeout);
      if (response.statusCode == 404) return null;
      if (response.statusCode != 200) {
        throw HttpException('GitHub returned HTTP ${response.statusCode}.');
      }
      return fromRelease(
        jsonDecode(response.body),
        installedVersion,
        Platform.operatingSystem,
      );
    } finally {
      client.close();
    }
  }

  static FlasherUpdate? fromRelease(
    Map<String, dynamic> release,
    String installedVersion,
    String platform,
  ) {
    final tag = release['tag_name'];
    final name = _assets[platform];
    if (name == null ||
        release['draft'] != false ||
        release['prerelease'] != false ||
        tag is! String ||
        !RegExp(r'^v\d+\.\d+\.\d+$').hasMatch(tag)) {
      return null;
    }
    final latest = Version.parse(tag.substring(1));
    if (latest <= Version.parse(installedVersion.split('+').first)) return null;
    final url = Uri.https(
      'github.com',
      '/$_repository/releases/download/$tag/$name',
    );
    for (final asset in release['assets'] as List) {
      if (asset['name'] != name ||
          asset['state'] != 'uploaded' ||
          asset['browser_download_url'] != url.toString()) {
        continue;
      }
      final size = asset['size'];
      final digest = asset['digest'];
      if (size is int &&
          size > 0 &&
          digest is String &&
          RegExp(r'^sha256:[a-f0-9]{64}$').hasMatch(digest)) {
        return FlasherUpdate._(tag, url, size, digest.substring(7));
      }
    }
    return null;
  }

  Future<void> download(
    http.Client client,
    File target,
    void Function(double) progress,
  ) async {
    final response = await client
        .send(http.Request('GET', url))
        .timeout(_timeout);
    if (response.statusCode != 200) {
      throw HttpException('Download returned HTTP ${response.statusCode}.');
    }
    var received = 0;
    final file = await target.open(mode: FileMode.write);
    try {
      await for (final bytes in response.stream.timeout(_timeout)) {
        received += bytes.length;
        if (received > size) {
          throw const FormatException('Update exceeds its published size.');
        }
        await file.writeFrom(bytes);
        progress(received / size);
      }
    } finally {
      await file.close();
    }
    if (received != size ||
        (await sha256.bind(target.openRead()).first).toString() != digest) {
      throw const FormatException(
        'The download does not match the GitHub release. Try again.',
      );
    }
  }
}
