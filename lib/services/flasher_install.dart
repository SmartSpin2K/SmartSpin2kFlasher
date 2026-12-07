import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'firmware_http_client.dart';
import 'flasher_update.dart';

Future<void> installFlasherUpdate(
  FlasherUpdate update,
  void Function(double?) progress,
) async {
  final executable = File(Platform.resolvedExecutable);
  final cache = await getApplicationCacheDirectory();
  final lock = await File(
    p.join(cache.path, 'flasher-update.lock'),
  ).open(mode: FileMode.append);
  try {
    await lock.lock(FileLock.exclusive);
    await _downloadAndInstall(update, executable, cache, progress);
  } finally {
    await lock.close();
  }
}

Future<void> _downloadAndInstall(
  FlasherUpdate update,
  File executable,
  Directory cache,
  void Function(double?) progress,
) async {
  final downloadDir = await cache.createTemp('flasher-');
  final package = File(p.join(downloadDir.path, update.url.pathSegments.last));
  try {
    final client = await createFirmwareHttpClient();
    try {
      await update.download(client, package, progress);
    } finally {
      client.close();
    }
    progress(null);
    if (Platform.isWindows) {
      // Inno needs the installer after this process exits. Keep one verified
      // installer in the app cache, replacing it on the next update.
      final installer = await package.rename(
        p.join(downloadDir.parent.path, 'flasher-update.exe'),
      );
      await Process.start(installer.path, [
        '/SP-',
        '/SILENT',
        '/NORESTART',
        '/FLASHERUPDATE=1',
        '/NOCLOSEAPPLICATIONS',
        '/DIR=${executable.parent.path}',
      ], mode: ProcessStartMode.detached);
    } else if (Platform.isMacOS) {
      await _installMac(package, executable);
    } else if (Platform.isLinux) {
      await installLinuxBundle(package, executable);
    } else {
      throw UnsupportedError('Unsupported update platform.');
    }
  } finally {
    await _cleanup(downloadDir);
  }
}

Future<void> _run(String executable, List<String> arguments) async {
  final result = await Process.run(executable, arguments);
  if (result.exitCode != 0) {
    throw ProcessException(
      executable,
      arguments,
      result.stderr.toString(),
      result.exitCode,
    );
  }
}

Future<void> _cleanup(Directory dir) async {
  try {
    await dir.delete(recursive: true);
  } on FileSystemException {
    // A cleanup failure must not turn a successful relaunch into a retry.
  }
}

Future<void> _installMac(File package, File executable) async {
  final app = executable.parent.parent.parent;
  if (!app.path.endsWith('.app') || app.path.contains('/AppTranslocation/')) {
    throw StateError(
      'Move SmartSpin2k Flasher to Applications and open it there to update.',
    );
  }
  late final Directory stage;
  try {
    stage = await app.parent.createTemp('.flasher-update-');
  } on FileSystemException {
    throw StateError(
      'Move SmartSpin2k Flasher to a writable Applications folder and open it there to update.',
    );
  }
  final mount = await Directory(p.join(stage.path, 'volume')).create();
  final replacement = Directory(p.join(stage.path, 'new.app'));
  final backup = Directory(p.join(stage.path, 'previous.app'));
  var mounted = false;
  try {
    await _run('/usr/bin/hdiutil', [
      'attach',
      '-readonly',
      '-nobrowse',
      '-mountpoint',
      mount.path,
      package.path,
    ]);
    mounted = true;
    await _run('/usr/bin/ditto', [
      p.join(mount.path, 'smartspin2k_flasher.app'),
      replacement.path,
    ]);
    await _run('/usr/bin/codesign', [
      '--verify',
      '--deep',
      '--strict',
      replacement.path,
    ]);
    await _run('/usr/bin/hdiutil', ['detach', mount.path]);
    mounted = false;
    await app.rename(backup.path);
    try {
      await replacement.rename(app.path);
      await _run('/usr/bin/open', ['-n', app.path]);
    } catch (_) {
      if (await app.exists()) await app.rename(replacement.path);
      await backup.rename(app.path);
      rethrow;
    }
    await _cleanup(backup);
  } finally {
    if (mounted) await _run('/usr/bin/hdiutil', ['detach', mount.path]);
    if (!await backup.exists()) await _cleanup(stage);
  }
}

/// A Linux release can be unpacked into a shared directory such as ~/Downloads.
/// Replace only files present in the release, preserving all unrelated files.
Future<void> installLinuxBundle(File package, File executable) async {
  final root = executable.parent;
  final stage = await root.createTemp('.flasher-update-');
  final bundle = await Directory(p.join(stage.path, 'bundle')).create();
  final backup = await Directory(p.join(stage.path, 'previous')).create();
  final installed = <FileSystemEntity>[];
  final originals = <FileSystemEntity>[];
  var canClean = true;
  try {
    await _run('/usr/bin/tar', ['-xzf', package.path, '-C', bundle.path]);
    final binary = p.basename(executable.path);
    if (!await File(p.join(bundle.path, binary)).exists() ||
        !await File(p.join(bundle.path, 'data', 'icudtl.dat')).exists()) {
      throw const FormatException(
        'The Linux release is missing application files.',
      );
    }
    // Visit parents before children and never write through a directory symlink.
    Future<void> install(Directory source) async {
      await for (final entry in source.list(followLinks: false)) {
        final relative = p.relative(entry.path, from: bundle.path);
        final target = p.join(root.path, relative);
        final type = await FileSystemEntity.type(target, followLinks: false);
        if (entry is Directory) {
          if (type == FileSystemEntityType.notFound) {
            installed.add(await Directory(target).create());
          } else if (type != FileSystemEntityType.directory) {
            throw FileSystemException(
              'Expected an installation directory',
              target,
            );
          }
          await install(entry);
        } else {
          if (type == FileSystemEntityType.directory) {
            throw FileSystemException('Expected an application file', target);
          }
          if (type != FileSystemEntityType.notFound) {
            final saved = p.join(backup.path, relative);
            await Directory(p.dirname(saved)).create(recursive: true);
            final old = type == FileSystemEntityType.link
                ? Link(target)
                : File(target);
            originals.add(await old.rename(saved));
          }
          installed.add(await entry.rename(target));
        }
      }
    }

    await install(bundle);
    await Process.start(executable.path, [], mode: ProcessStartMode.detached);
  } catch (_) {
    canClean = false;
    for (final entry in installed.reversed) {
      await entry.delete();
    }
    for (final old in originals.reversed) {
      await old.rename(
        p.join(root.path, p.relative(old.path, from: backup.path)),
      );
    }
    canClean = true;
    rethrow;
  } finally {
    if (canClean) await _cleanup(stage);
  }
}
