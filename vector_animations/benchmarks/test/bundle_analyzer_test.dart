// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:vector_animations_benchmarks/vector_animations_benchmarks.dart';

final class _FakeZipRunner implements ProcessRunner {
  @override
  Future<ProcessRunResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
    StringSink? stdoutSink,
    StringSink? stderrSink,
  }) async {
    if (executable == 'zip' && arguments.length >= 4) {
      // Write a deterministic dummy archive file at arguments[3].
      File(arguments[3]).writeAsBytesSync(Uint8List(1234));
      return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
    }
    return const ProcessRunResult(
        exitCode: 1, stdout: '', stderr: 'unexpected');
  }

  @override
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) {
    throw UnimplementedError();
  }
}

void main() {
  late Directory tmpDir;

  setUp(() {
    tmpDir = Directory.systemTemp.createTempSync('vanim_bundle_analyzer_test_');
  });

  tearDown(() {
    if (tmpDir.existsSync()) {
      tmpDir.deleteSync(recursive: true);
    }
  });

  group('analyzeAndroidApk', () {
    test('extracts native libs, anim assets, package assets, and summary', () {
      final Archive archive = Archive()
        ..addFile(ArchiveFile('lib/arm64-v8a/libapp.so', 400, Uint8List(400)))
        ..addFile(
            ArchiveFile('lib/arm64-v8a/libflutter.so', 1000, Uint8List(1000)))
        ..addFile(
          ArchiveFile(
            'assets/flutter_assets/assets/animations/complex_lottie.json',
            128,
            Uint8List(128),
          ),
        )
        ..addFile(
          ArchiveFile(
            'assets/flutter_assets/packages/vector_animations/shaders/tint_effect.frag',
            64,
            Uint8List(64),
          ),
        )
        ..addFile(
          ArchiveFile(
            'assets/flutter_assets/shaders/ink_sparkle.frag',
            32,
            Uint8List(32),
          ),
        )
        ..addFile(ArchiveFile('resources.arsc', 16, Uint8List(16)));

      final File apk = File(p.join(tmpDir.path, 'app-release.apk'))
        ..writeAsBytesSync(ZipEncoder().encode(archive));

      final AndroidApkReport report = analyzeAndroidApk(apk);
      expect(report.apkBytes, equals(apk.lengthSync()));
      expect(report.totalEntries, equals(6));
      expect(report.totalUncompressedBytes,
          equals(400 + 1000 + 128 + 64 + 32 + 16));
      expect(
        report.nativeLibs.map((SizedAssetEntry e) => e.path),
        equals(
            <String>['lib/arm64-v8a/libapp.so', 'lib/arm64-v8a/libflutter.so']),
      );
      expect(
        report.animAssets.map((SizedAssetEntry e) => e.path),
        equals(<String>[
          'assets/flutter_assets/assets/animations/complex_lottie.json',
        ]),
      );
      expect(
        report.packageAssets.map((SizedAssetEntry e) => e.path),
        equals(<String>[
          'assets/flutter_assets/packages/vector_animations/shaders/tint_effect.frag',
          'assets/flutter_assets/shaders/ink_sparkle.frag',
        ]),
      );

      final String text = report.formatReport();
      expect(text, contains('APK_BYTES=${report.apkBytes}'));
      expect(text, contains('lib/arm64-v8a/libapp.so'));
      expect(text, contains('complex_lottie.json'));
      expect(text, contains('6 files'));
    });

    test('extracts x86_64 native libs for emulator APKs', () {
      final Archive archive = Archive()
        ..addFile(ArchiveFile('lib/x86_64/libapp.so', 300, Uint8List(300)))
        ..addFile(
            ArchiveFile('lib/x86_64/librive_native.so', 500, Uint8List(500)));

      final File apk = File(p.join(tmpDir.path, 'app-x64-release.apk'))
        ..writeAsBytesSync(ZipEncoder().encode(archive));

      final AndroidApkReport report = analyzeAndroidApk(apk);
      expect(
        report.nativeLibs.map((SizedAssetEntry e) => e.path),
        equals(
            <String>['lib/x86_64/libapp.so', 'lib/x86_64/librive_native.so']),
      );
    });
  });

  group('analyzeMacosBundle', () {
    test('computes raw bytes, zip bytes, frameworks, and flutter assets',
        () async {
      final Directory bundle = Directory(p.join(tmpDir.path, 'bench_test.app'));
      void writeBytes(List<String> relParts, int len) {
        final File f = File(p.joinAll(<String>[bundle.path, ...relParts]));
        f.parent.createSync(recursive: true);
        f.writeAsBytesSync(Uint8List(len));
      }

      writeBytes(<String>['Contents', 'MacOS', 'bench_test'], 500);
      writeBytes(
        <String>[
          'Contents',
          'Frameworks',
          'App.framework',
          'Resources',
          'flutter_assets',
          'assets',
          'animations',
          'hero.riv',
        ],
        250,
      );
      writeBytes(
        <String>[
          'Contents',
          'Frameworks',
          'App.framework',
          'Resources',
          'flutter_assets',
          'packages',
          'vector_animations',
          'shaders',
          'tint_effect.frag',
        ],
        80,
      );
      writeBytes(
        <String>[
          'Contents',
          'Frameworks',
          'FlutterMacOS.framework',
          'FlutterMacOS'
        ],
        2000,
      );

      final MacosBundleReport report = await analyzeMacosBundle(
        bundle,
        processRunner: _FakeZipRunner(),
        tag: 'test_app',
        tempDir: tmpDir,
      );

      expect(report.rawBytes, equals(500 + 250 + 80 + 2000));
      expect(report.zipBytes, equals(1234));
      expect(
        report.frameworks.map((SizedAssetEntry e) => (e.path, e.sizeBytes)),
        equals(<(String, int)>[
          ('App.framework', 330),
          ('FlutterMacOS.framework', 2000),
        ]),
      );
      expect(
        report.animAssets.map((SizedAssetEntry e) => (e.path, e.sizeBytes)),
        equals(<(String, int)>[('assets/animations/hero.riv', 250)]),
      );
      expect(
        report.packageAssets.map((SizedAssetEntry e) => (e.path, e.sizeBytes)),
        equals(<(String, int)>[
          ('packages/vector_animations/shaders/tint_effect.frag', 80),
        ]),
      );

      final String text = report.formatReport();
      expect(text, contains('APP_RAW_BYTES=2830'));
      expect(text, contains('APP_ZIP_BYTES=1234'));
      expect(text, contains('assets/animations/hero.riv'));
    });
  });

  group('analyzeLinuxBundle', () {
    test('computes raw bytes, zip bytes, shared libs, and flutter assets',
        () async {
      final Directory bundle = Directory(p.join(tmpDir.path, 'bundle'));
      void writeBytes(List<String> relParts, int len) {
        final File f = File(p.joinAll(<String>[bundle.path, ...relParts]));
        f.parent.createSync(recursive: true);
        f.writeAsBytesSync(Uint8List(len));
      }

      writeBytes(<String>['bench_test'], 600);
      writeBytes(<String>['lib', 'libapp.so'], 400);
      writeBytes(<String>['lib', 'libflutter_linux_gtk.so'], 2500);
      writeBytes(
        <String>[
          'data',
          'flutter_assets',
          'assets',
          'animations',
          'hero.vanim',
        ],
        220,
      );
      writeBytes(
        <String>[
          'data',
          'flutter_assets',
          'packages',
          'vector_animations',
          'shaders',
          'tint_effect.frag',
        ],
        90,
      );
      writeBytes(
        <String>[
          'data',
          'flutter_assets',
          'shaders',
          'ink_sparkle.frag',
        ],
        40,
      );

      final LinuxBundleReport report = await analyzeLinuxBundle(
        bundle,
        processRunner: _FakeZipRunner(),
        tag: 'test_linux_app',
        tempDir: tmpDir,
      );

      expect(report.rawBytes, equals(600 + 400 + 2500 + 220 + 90 + 40));
      expect(report.zipBytes, equals(1234));
      expect(
        report.sharedLibs.map((SizedAssetEntry e) => (e.path, e.sizeBytes)),
        equals(<(String, int)>[
          ('libapp.so', 400),
          ('libflutter_linux_gtk.so', 2500),
        ]),
      );
      expect(
        report.animAssets.map((SizedAssetEntry e) => (e.path, e.sizeBytes)),
        equals(<(String, int)>[('assets/animations/hero.vanim', 220)]),
      );
      expect(
        report.packageAssets.map((SizedAssetEntry e) => (e.path, e.sizeBytes)),
        equals(<(String, int)>[
          ('packages/vector_animations/shaders/tint_effect.frag', 90),
          ('shaders/ink_sparkle.frag', 40),
        ]),
      );

      final String text = report.formatReport();
      expect(text, contains('APP_RAW_BYTES=3850'));
      expect(text, contains('APP_ZIP_BYTES=1234'));
      expect(text, contains('--- SHARED LIBS ---'));
      expect(text, contains('libflutter_linux_gtk.so'));
      expect(text, contains('assets/animations/hero.vanim'));
    });
  });
}
