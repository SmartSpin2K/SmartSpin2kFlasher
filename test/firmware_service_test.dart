import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:smartspin2k_flasher/models/chip_info.dart';
import 'package:smartspin2k_flasher/services/firmware_manifest.dart';
import 'package:smartspin2k_flasher/services/firmware_service.dart';

// Published manifest and detached signature for SmartSpin2k 26.12.7.
const manifest =
    '{"schema":1,"tag":"26.12.7","archive":{"name":"SmartSpin2kFirmware-26.12.7.bin.zip",'
    '"size":3312339,"sha256":"111e1b211f17ba7c78f4f5c09d7f3bddfb37af80d6d558b59de27095b6573c17"},'
    '"images":{"firmware.bin":{"size":1150064,"sha256":"a2122a75dbcdd02a3d197d7557118ec28033ccd8119aa11481c5991c586293a2"},'
    '"S3firmware.bin":{"size":1268224,"sha256":"a8afa70182762dccf68e1ed7716b0026c501bdaab19448730f07f6766e97345b"}}}\n';
final signature = base64Decode(
  'MEUCIECvakgi7W0OqSu8LK4OJd3Vw8vJBz/S/4cFoFZvhb0iAiEAoQa/j/uxsXeT+qwct3AErSMb2Q6kkzambS11R6AwjsQ=',
);

List<int> makeZip(Map<String, List<int>> members) {
  final archive = Archive();
  for (final entry in members.entries) {
    archive.add(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encode(archive);
}

void main() {
  late FirmwareRelease legacy;
  setUp(() {
    legacy = FirmwareRelease(tag: '26.11.18', name: '', publishedAt: '');
  });
  const signed = FirmwareRelease(
    tag: '26.12.7',
    name: '',
    publishedAt: '',
    hasSigningAssets: true,
  );

  test(
    'date tags from the first signed release require a manifest even when both sidecars are missing',
    () {
      FirmwareRelease release(String tag) =>
          FirmwareRelease(tag: tag, name: '', publishedAt: '');
      expect(release('26.12.6').requiresManifest, isFalse);
      expect(release('26.12.7').requiresManifest, isTrue);
      expect(release('27.1.1').requiresManifest, isTrue);
    },
  );

  test(
    'both legacy boards get their own factory image and filesystem',
    () async {
      final zip = makeZip({
        'firmware.factory.bin': [1],
        'littlefs.bin': [2],
        'S3firmware.factory.bin': [3],
        'S3littlefs.bin': [4],
      });
      var downloads = 0;
      final client = MockClient((request) async {
        downloads++;
        expect(request.url.pathSegments.last, legacy.archiveName);
        return http.Response.bytes(zip, 200);
      });
      for (final chip in SmartSpin2kChip.values) {
        final images = await FirmwareService.loadReleaseImages(
          legacy,
          chip,
          client: client,
        );
        expect(images.factory, chip == SmartSpin2kChip.esp32 ? [1] : [3]);
        expect(images.littlefs, chip == SmartSpin2kChip.esp32 ? [2] : [4]);
      }
      expect(downloads, 1);
    },
  );

  test('factory-only bundles select the detected board and omit LittleFS', () {
    final archive = ZipDecoder().decodeBytes(
      makeZip({
        'firmware.bin': [1],
        'firmware.factory.bin': [2],
        'S3firmware.bin': [3],
        'S3firmware.factory.bin': [4],
      }),
    );
    for (final chip in SmartSpin2kChip.values) {
      final images = FirmwareService.factoryImageSetFor(
        chip,
      ).extract(archive, requireLittlefs: false);
      expect(images.factory, chip == SmartSpin2kChip.esp32 ? [2] : [4]);
      expect(images.littlefs, isNull);
    }
  });

  test('a missing legacy filesystem stops the flash', () async {
    final zip = makeZip({
      'firmware.factory.bin': [1],
      'S3littlefs.bin': [2],
    });
    await expectLater(
      FirmwareService.loadReleaseImages(
        legacy,
        SmartSpin2kChip.esp32,
        client: MockClient((_) async => http.Response.bytes(zip, 200)),
      ),
      throwsFormatException,
    );
  });

  test('publisher signature covers exact bytes and the chosen release', () {
    FirmwareManifest verify(String raw, String tag) => FirmwareManifest.verify(
      utf8.encode(raw),
      signature,
      tag: tag,
      archiveName: signed.archiveName,
    );
    final verified = verify(manifest, signed.tag);
    expect(verified.size, 3312339);
    expect(
      () => verify(manifest.trimRight(), signed.tag),
      throwsFormatException,
    );
    expect(() => verify(manifest, legacy.tag), throwsFormatException);
    expect(
      () => verified.checkArchive(Uint8List(verified.size)),
      throwsFormatException,
    );
  });

  test(
    'signed release with a missing sidecar never falls back to legacy',
    () async {
      final client = MockClient((request) async {
        if (request.url.pathSegments.last == 'firmware-manifest.json') {
          return http.Response(manifest, 200);
        }
        expect(request.url.pathSegments.last, 'firmware-manifest.sig');
        return http.Response('', 404);
      });
      await expectLater(
        FirmwareService.loadReleaseImages(
          signed,
          SmartSpin2kChip.esp32s3,
          client: client,
        ),
        throwsA(predicate((e) => e.toString().contains('HTTP 404'))),
      );
    },
  );

  group('FirmwareService.factoryImageSetFor', () {
    test('selects the original ESP32 factory image and LittleFS map', () {
      final imageSet = FirmwareService.factoryImageSetFor(
        SmartSpin2kChip.esp32,
      );

      expect(imageSet.factoryFilename, 'firmware.factory.bin');
      expect(imageSet.littlefsFilename, 'littlefs.bin');
      expect(imageSet.littlefsAddress, 0x3D0000);
    });

    test('selects the ESP32-S3 factory image and LittleFS map', () {
      final imageSet = FirmwareService.factoryImageSetFor(
        SmartSpin2kChip.esp32s3,
      );

      expect(imageSet.factoryFilename, 'S3firmware.factory.bin');
      expect(imageSet.littlefsFilename, 'S3littlefs.bin');
      expect(imageSet.littlefsAddress, 0x860000);
    });
  });
}
