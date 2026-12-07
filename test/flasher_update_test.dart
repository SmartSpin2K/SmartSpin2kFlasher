import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:smartspin2k_flasher/services/flasher_install.dart';
import 'package:smartspin2k_flasher/services/flasher_update.dart';
import 'package:smartspin2k_flasher/widgets/flasher_update_button.dart';

const payload = [1, 2, 3];
const names = {
  'windows': 'SmartSpin2kFlasher-windows-setup.exe',
  'linux': 'SmartSpin2kFlasher-linux.tar.gz',
  'macos': 'SmartSpin2kFlasher-macos.dmg',
};

Map<String, dynamic> release() => {
  'tag_name': 'v1.10.0',
  'draft': false,
  'prerelease': false,
  'assets': [
    for (final name in names.values)
      <String, dynamic>{
        'name': name,
        'state': 'uploaded',
        'size': payload.length,
        'digest': 'sha256:${sha256.convert(payload)}',
        'browser_download_url':
            'https://github.com/SmartSpin2K/SmartSpin2kFlasher/releases/download/v1.10.0/$name',
      },
  ],
};

void main() {
  test('offers the matching package only for a newer stable release', () {
    for (final platform in names.entries) {
      final update = FlasherUpdate.fromRelease(
        release(),
        '1.9.9+2',
        platform.key,
      );
      expect(update?.url.pathSegments.last, platform.value);
    }
    for (final version in ['1.10.0+1', '2.0.0']) {
      expect(FlasherUpdate.fromRelease(release(), version, 'windows'), isNull);
    }
    for (final changes in [
      {'draft': true},
      {'prerelease': true},
      {'tag_name': 'nightly'},
      {'assets': []},
    ]) {
      expect(
        FlasherUpdate.fromRelease({...release(), ...changes}, '1.0.0', 'macos'),
        isNull,
      );
    }
    for (final changes in [
      {'state': 'starter'},
      {'digest': null},
      {'browser_download_url': 'https://example.com/installer.exe'},
    ]) {
      final metadata = release();
      metadata['assets'].first.addAll(changes);
      expect(FlasherUpdate.fromRelease(metadata, '1.0.0', 'windows'), isNull);
    }
  });

  test(
    'verifies downloaded bytes and rejects corrupt or incomplete downloads',
    () async {
      final update = FlasherUpdate.fromRelease(release(), '1.0.0', 'windows')!;
      final dir = await Directory.systemTemp.createTemp(
        'flasher-download-test-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final file = File(p.join(dir.path, 'update'));
      final progress = <double>[];
      for (final bytes in [
        payload,
        [3, 2, 1],
        [1],
        [1, 2, 3, 4],
      ]) {
        final client = MockClient((request) async {
          expect(request.url, update.url);
          return http.Response.bytes(bytes, 200);
        });
        addTearDown(client.close);
        final download = update.download(client, file, progress.add);
        if (bytes == payload) {
          await download;
          expect(await file.readAsBytes(), payload);
          expect(progress.last, 1);
        } else {
          await expectLater(download, throwsFormatException);
        }
      }
    },
  );

  testWidgets(
    'shows Update after a newer release appears and guards active device work',
    (tester) async {
      FlasherUpdate? available;
      Widget app(bool busy) => MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            actions: [
              FlasherUpdateButton(
                version: '1.0.0',
                deviceBusy: busy,
                check: (_) async => available,
              ),
            ],
          ),
        ),
      );
      await tester.pumpWidget(app(false));
      expect(find.text('Update'), findsNothing);
      available = FlasherUpdate.fromRelease(release(), '1.0.0', 'linux');
      await tester.pump(const Duration(hours: 4));
      await tester.pump();
      await tester.pumpWidget(app(true));
      await tester.tap(find.text('Update'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pumpWidget(app(false));
      await tester.tap(find.text('Update'));
      await tester.pumpAndSettle();
      expect(find.text('Update Flasher to v1.10.0?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  for (final launchable in [true, false]) {
    test(
      'Linux installation ${launchable ? "replaces" : "restores"} the running bundle',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'flasher-install-test-',
        );
        addTearDown(() => root.delete(recursive: true));
        final source = await root.createTemp('release-');
        final target = await root.createTemp('installed-');
        final package = File(p.join(root.path, 'update.tar.gz'));
        const name = 'smartspin2k_flasher';
        final binary = File(p.join(target.path, name));
        await binary.writeAsString('old binary');
        final unrelated = await File(
          p.join(target.path, 'ride.log'),
        ).writeAsString('keep');
        await Directory(p.join(source.path, 'data')).create();
        await File(
          p.join(source.path, 'data', 'icudtl.dat'),
        ).writeAsString('new data');
        final next = await File(
          p.join(source.path, name),
        ).writeAsString('#!/bin/sh\nexit 0\n');
        if (launchable) {
          expect((await Process.run('chmod', ['+x', next.path])).exitCode, 0);
        }
        expect(
          (await Process.run('tar', [
            'czf',
            package.path,
            '-C',
            source.path,
            '.',
          ])).exitCode,
          0,
        );
        final install = installLinuxBundle(package, binary);
        if (launchable) {
          await install;
          expect(await binary.readAsString(), startsWith('#!/bin/sh'));
        } else {
          await expectLater(install, throwsA(isA<ProcessException>()));
          expect(await binary.readAsString(), 'old binary');
          expect(
            await Directory(p.join(target.path, 'data')).exists(),
            isFalse,
          );
        }
        expect(await unrelated.readAsString(), 'keep');
      },
      skip: !Platform.isLinux,
    );
  }
}
