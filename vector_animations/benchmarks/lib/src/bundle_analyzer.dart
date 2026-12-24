// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// macOS `.app`, Linux desktop bundle, and Android `.apk` size & asset
/// breakdown analyzers.
library;

import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import 'process_runner.dart';

/// A single sized entry in a bundle or APK report.
final class SizedAssetEntry {
  /// Creates a [SizedAssetEntry].
  const SizedAssetEntry({
    required this.path,
    required this.sizeBytes,
    this.compressedBytes,
  });

  /// POSIX relative asset or framework path.
  final String path;

  /// Uncompressed size in bytes.
  final int sizeBytes;

  /// Optional compressed size in bytes (for APK ZIP entries).
  final int? compressedBytes;
}

/// Size breakdown of a built macOS `.app` bundle.
final class MacosBundleReport {
  /// Creates a [MacosBundleReport].
  const MacosBundleReport({
    required this.rawBytes,
    required this.zipBytes,
    required this.frameworks,
    required this.animAssets,
    required this.packageAssets,
  });

  /// Sum of all regular file sizes inside the `.app` bundle.
  final int rawBytes;

  /// Size of the symlink-preserving `.zip` archive of the `.app` bundle.
  final int zipBytes;

  /// Top-level framework / dylib sizes under `Contents/Frameworks/`.
  final List<SizedAssetEntry> frameworks;

  /// Bundled animation assets under `flutter_assets/assets/`.
  final List<SizedAssetEntry> animAssets;

  /// Bundled package assets and shaders under `flutter_assets/{packages,shaders}/`.
  final List<SizedAssetEntry> packageAssets;

  /// Formats this report in the standard `*_bundle.txt` layout.
  String formatReport() => _formatDesktopBundleReport(
        rawBytes: rawBytes,
        zipBytes: zipBytes,
        libsHeader: '--- FRAMEWORKS & DYLIBS ---',
        libs: frameworks,
        animAssets: animAssets,
        packageAssets: packageAssets,
      );
}

/// Size breakdown of a built Linux desktop release `bundle/` directory.
final class LinuxBundleReport {
  /// Creates a [LinuxBundleReport].
  const LinuxBundleReport({
    required this.rawBytes,
    required this.zipBytes,
    required this.sharedLibs,
    required this.animAssets,
    required this.packageAssets,
  });

  /// Sum of all regular file sizes inside the Linux `bundle/` directory.
  final int rawBytes;

  /// Size of the symlink-preserving `.zip` archive of the Linux `bundle/`.
  final int zipBytes;

  /// Bundled shared libraries under `lib/`.
  final List<SizedAssetEntry> sharedLibs;

  /// Bundled animation assets under `data/flutter_assets/assets/`.
  final List<SizedAssetEntry> animAssets;

  /// Bundled package assets and shaders under `data/flutter_assets/{packages,shaders}/`.
  final List<SizedAssetEntry> packageAssets;

  /// Formats this report in the standard `*_bundle.txt` layout.
  String formatReport() => _formatDesktopBundleReport(
        rawBytes: rawBytes,
        zipBytes: zipBytes,
        libsHeader: '--- SHARED LIBS ---',
        libs: sharedLibs,
        animAssets: animAssets,
        packageAssets: packageAssets,
      );
}

String _formatDesktopBundleReport({
  required int rawBytes,
  required int zipBytes,
  required String libsHeader,
  required List<SizedAssetEntry> libs,
  required List<SizedAssetEntry> animAssets,
  required List<SizedAssetEntry> packageAssets,
}) {
  String formatLine(SizedAssetEntry e) =>
      '${e.sizeBytes.toString().padLeft(12)}  ${e.path}';
  final StringBuffer buf = StringBuffer()
    ..writeln('APP_RAW_BYTES=$rawBytes')
    ..writeln('APP_ZIP_BYTES=$zipBytes');
  _writeSizedSection(buf, libsHeader, libs, formatLine);
  _writeSizedSection(buf, '--- ANIM ASSETS ---', animAssets, formatLine);
  _writeSizedSection(buf, '--- PACKAGE ASSETS ---', packageAssets, formatLine);
  return buf.toString();
}

/// Size breakdown of a built Android release `.apk`.
final class AndroidApkReport {
  /// Creates an [AndroidApkReport].
  const AndroidApkReport({
    required this.apkBytes,
    required this.nativeLibs,
    required this.animAssets,
    required this.packageAssets,
    required this.totalEntries,
    required this.totalUncompressedBytes,
    required this.totalCompressedBytes,
  });

  /// Total `.apk` file size in bytes.
  final int apkBytes;

  /// Native `lib/<abi>/*.so` entries.
  final List<SizedAssetEntry> nativeLibs;

  /// Bundled animation assets under `assets/flutter_assets/assets/`.
  final List<SizedAssetEntry> animAssets;

  /// Bundled package assets and shaders under `assets/flutter_assets/{packages,shaders}/`.
  final List<SizedAssetEntry> packageAssets;

  /// Total number of file entries in the APK ZIP archive.
  final int totalEntries;

  /// Sum of uncompressed entry sizes in the APK.
  final int totalUncompressedBytes;

  /// Sum of compressed entry sizes in the APK.
  final int totalCompressedBytes;

  /// Formats this report in the standard `*_apk.txt` layout.
  String formatReport() {
    final StringBuffer buf = StringBuffer()..writeln('APK_BYTES=$apkBytes');
    _writeSizedSection(buf, '--- NATIVE LIBS ---', nativeLibs, _formatApkLine);
    _writeSizedSection(buf, '--- ANIM ASSETS ---', animAssets, _formatApkLine);
    _writeSizedSection(
        buf, '--- PACKAGE ASSETS ---', packageAssets, _formatApkLine);
    buf
      ..writeln('--- ALL ENTRIES SUMMARY ---')
      ..writeln(
        '${totalUncompressedBytes.toString().padLeft(10)} '
        '${totalCompressedBytes.toString().padLeft(10)}  '
        '$totalEntries files',
      );
    return buf.toString();
  }

  static String _formatApkLine(SizedAssetEntry e) {
    final int comp = e.compressedBytes ?? e.sizeBytes;
    return '${e.sizeBytes.toString().padLeft(10)} '
        '${comp.toString().padLeft(10)}  ${e.path}';
  }
}

void _writeSizedSection(
  StringBuffer buf,
  String header,
  List<SizedAssetEntry> entries,
  String Function(SizedAssetEntry) formatLine,
) {
  buf.writeln(header);
  for (final SizedAssetEntry e in entries) {
    buf.writeln(formatLine(e));
  }
}

void _sortEntriesByPath(List<SizedAssetEntry> entries) {
  entries.sort(
    (SizedAssetEntry a, SizedAssetEntry b) => a.path.compareTo(b.path),
  );
}

/// Computes the byte size breakdown of a built macOS `.app` bundle.
Future<MacosBundleReport> analyzeMacosBundle(
  Directory appBundle, {
  required ProcessRunner processRunner,
  required String tag,
  Directory? tempDir,
}) async {
  final int rawBytes = _sumDirectoryFileBytes(appBundle);
  final int zipBytes = await _measureDirectoryZipBytes(
    appBundle,
    processRunner,
    '${tag}_macos.zip',
    tempDir,
  );
  final Directory frameworksDir = Directory(
    p.join(appBundle.path, 'Contents', 'Frameworks'),
  );
  final List<SizedAssetEntry> frameworks =
      _collectDirectoryEntries(frameworksDir);
  final (
    :List<SizedAssetEntry> animAssets,
    :List<SizedAssetEntry> packageAssets
  ) = _collectFlutterAssetsDir(
    Directory(p.join(frameworksDir.path, 'App.framework')),
  );

  return MacosBundleReport(
    rawBytes: rawBytes,
    zipBytes: zipBytes,
    frameworks: frameworks,
    animAssets: animAssets,
    packageAssets: packageAssets,
  );
}

/// Computes the byte size breakdown of a built Linux desktop `bundle/` dir.
Future<LinuxBundleReport> analyzeLinuxBundle(
  Directory bundleDir, {
  required ProcessRunner processRunner,
  required String tag,
  Directory? tempDir,
}) async {
  final int rawBytes = _sumDirectoryFileBytes(bundleDir);
  final int zipBytes = await _measureDirectoryZipBytes(
    bundleDir,
    processRunner,
    '${tag}_linux.zip',
    tempDir,
  );
  final List<SizedAssetEntry> sharedLibs = _collectDirectoryEntries(
    Directory(p.join(bundleDir.path, 'lib')),
  );
  final (
    :List<SizedAssetEntry> animAssets,
    :List<SizedAssetEntry> packageAssets
  ) = _collectFlutterAssetsDir(
    Directory(p.join(bundleDir.path, 'data')),
  );

  return LinuxBundleReport(
    rawBytes: rawBytes,
    zipBytes: zipBytes,
    sharedLibs: sharedLibs,
    animAssets: animAssets,
    packageAssets: packageAssets,
  );
}

Future<int> _measureDirectoryZipBytes(
  Directory bundleDir,
  ProcessRunner processRunner,
  String zipFileName,
  Directory? tempDir,
) async {
  final Directory zipDir = tempDir ?? Directory.systemTemp;
  final File tmpZip = File(p.join(zipDir.path, zipFileName));
  if (tmpZip.existsSync()) {
    tmpZip.deleteSync();
  }
  try {
    final ProcessRunResult zipRes = await processRunner.run(
      'zip',
      <String>['-q', '-r', '-y', tmpZip.path, p.basename(bundleDir.path)],
      workingDirectory: p.dirname(bundleDir.path),
    );
    if (zipRes.exitCode == 0 && tmpZip.existsSync()) {
      return tmpZip.lengthSync();
    }
    return 0;
  } finally {
    if (tmpZip.existsSync()) {
      tmpZip.deleteSync();
    }
  }
}

List<SizedAssetEntry> _collectDirectoryEntries(Directory dir) {
  if (!dir.existsSync()) {
    return <SizedAssetEntry>[];
  }
  final List<FileSystemEntity> entries = dir.listSync()
    ..sort(
      (FileSystemEntity a, FileSystemEntity b) => a.path.compareTo(b.path),
    );
  return <SizedAssetEntry>[
    for (final FileSystemEntity entity in entries)
      SizedAssetEntry(
        path: p.basename(entity.path),
        sizeBytes: switch (entity) {
          File f => f.lengthSync(),
          Directory d => _sumDirectoryFileBytes(d),
          _ => 0,
        },
      ),
  ];
}

({List<SizedAssetEntry> animAssets, List<SizedAssetEntry> packageAssets})
    _collectFlutterAssetsDir(Directory searchRoot) {
  final List<SizedAssetEntry> animAssets = <SizedAssetEntry>[];
  final List<SizedAssetEntry> packageAssets = <SizedAssetEntry>[];
  if (!searchRoot.existsSync()) {
    return (animAssets: animAssets, packageAssets: packageAssets);
  }
  for (final FileSystemEntity entity
      in searchRoot.listSync(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    final List<String> segments = p.split(
      p.relative(entity.path, from: searchRoot.path),
    );
    final int faIdx = segments.indexOf('flutter_assets');
    if (faIdx < 0 || faIdx + 1 >= segments.length) continue;
    final List<String> subSegments = segments.sublist(faIdx + 1);
    final String posixRel = p.posix.joinAll(subSegments);
    final int sz = entity.lengthSync();
    switch (subSegments) {
      case ['assets', ...]:
        animAssets.add(SizedAssetEntry(path: posixRel, sizeBytes: sz));
      case ['packages', ...] || ['shaders', ...]:
        packageAssets.add(SizedAssetEntry(path: posixRel, sizeBytes: sz));
      default:
        break;
    }
  }
  _sortEntriesByPath(animAssets);
  _sortEntriesByPath(packageAssets);
  return (animAssets: animAssets, packageAssets: packageAssets);
}

/// Computes the byte size breakdown of an Android `.apk` using `package:archive`.
AndroidApkReport analyzeAndroidApk(File apkFile) {
  final int apkBytes = apkFile.lengthSync();
  final Archive archive = ZipDecoder().decodeBytes(apkFile.readAsBytesSync());

  final List<SizedAssetEntry> nativeLibs = <SizedAssetEntry>[];
  final List<SizedAssetEntry> animAssets = <SizedAssetEntry>[];
  final List<SizedAssetEntry> packageAssets = <SizedAssetEntry>[];
  int totalEntries = 0;
  int totalUncompressed = 0;
  int totalCompressed = 0;

  for (final ArchiveFile file in archive.files) {
    if (!file.isFile) continue;
    totalEntries++;
    final int size = file.size;
    final int compSize = file.rawContent?.length ?? size;
    totalUncompressed += size;
    totalCompressed += compSize;

    final List<String> segments = p.posix.split(file.name);
    final SizedAssetEntry entry = SizedAssetEntry(
      path: file.name,
      sizeBytes: size,
      compressedBytes: compSize,
    );

    switch (segments) {
      case ['lib', final String abi, final String libName]
          when abi.isNotEmpty && p.posix.extension(libName) == '.so':
        nativeLibs.add(entry);
      case ['assets', 'flutter_assets', 'assets', ...]:
        animAssets.add(entry);
      case ['assets', 'flutter_assets', 'packages', ...] ||
            ['assets', 'flutter_assets', 'shaders', ...]:
        packageAssets.add(entry);
      default:
        break;
    }
  }

  _sortEntriesByPath(nativeLibs);
  _sortEntriesByPath(animAssets);
  _sortEntriesByPath(packageAssets);

  return AndroidApkReport(
    apkBytes: apkBytes,
    nativeLibs: nativeLibs,
    animAssets: animAssets,
    packageAssets: packageAssets,
    totalEntries: totalEntries,
    totalUncompressedBytes: totalUncompressed,
    totalCompressedBytes: totalCompressed,
  );
}

int _sumDirectoryFileBytes(Directory dir) {
  int total = 0;
  for (final FileSystemEntity entity
      in dir.listSync(recursive: true, followLinks: false)) {
    if (entity is File) {
      total += entity.lengthSync();
    }
  }
  return total;
}
