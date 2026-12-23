// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// macOS `.app` bundle and Android `.apk` size & asset breakdown analyzers.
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
  String formatReport() {
    final StringBuffer buf = StringBuffer()
      ..writeln('APP_RAW_BYTES=$rawBytes')
      ..writeln('APP_ZIP_BYTES=$zipBytes');
    _writeSizedSection(
        buf, '--- FRAMEWORKS & DYLIBS ---', frameworks, _formatBundleLine);
    _writeSizedSection(
        buf, '--- ANIM ASSETS ---', animAssets, _formatBundleLine);
    _writeSizedSection(
        buf, '--- PACKAGE ASSETS ---', packageAssets, _formatBundleLine);
    return buf.toString();
  }

  static String _formatBundleLine(SizedAssetEntry e) =>
      '${e.sizeBytes.toString().padLeft(12)}  ${e.path}';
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
  final int zipBytes = await _measureMacosZipBytes(
    appBundle,
    processRunner,
    tag,
    tempDir,
  );
  final Directory frameworksDir = Directory(
    p.join(appBundle.path, 'Contents', 'Frameworks'),
  );
  final List<SizedAssetEntry> frameworks =
      _collectMacosFrameworks(frameworksDir);
  final (
    :List<SizedAssetEntry> animAssets,
    :List<SizedAssetEntry> packageAssets
  ) = _collectMacosFlutterAssets(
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

Future<int> _measureMacosZipBytes(
  Directory appBundle,
  ProcessRunner processRunner,
  String tag,
  Directory? tempDir,
) async {
  final Directory zipDir = tempDir ?? Directory.systemTemp;
  final File tmpZip = File(p.join(zipDir.path, '${tag}_macos.zip'));
  if (tmpZip.existsSync()) {
    tmpZip.deleteSync();
  }
  try {
    final ProcessRunResult zipRes = await processRunner.run(
      'zip',
      <String>['-q', '-r', '-y', tmpZip.path, p.basename(appBundle.path)],
      workingDirectory: p.dirname(appBundle.path),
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

List<SizedAssetEntry> _collectMacosFrameworks(Directory frameworksDir) {
  if (!frameworksDir.existsSync()) {
    return <SizedAssetEntry>[];
  }
  final List<FileSystemEntity> entries = frameworksDir.listSync()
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
    _collectMacosFlutterAssets(Directory appFrameworkDir) {
  final List<SizedAssetEntry> animAssets = <SizedAssetEntry>[];
  final List<SizedAssetEntry> packageAssets = <SizedAssetEntry>[];
  if (!appFrameworkDir.existsSync()) {
    return (animAssets: animAssets, packageAssets: packageAssets);
  }
  for (final FileSystemEntity entity
      in appFrameworkDir.listSync(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    final List<String> segments = p.split(
      p.relative(entity.path, from: appFrameworkDir.path),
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
