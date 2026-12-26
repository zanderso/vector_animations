// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:vector_animations_benchmarks/vector_animations_benchmarks.dart';

String _repoFilePath(String relativePath) {
  for (final String prefix in const <String>['../..', '..', '.']) {
    final File candidate = File(p.join(prefix, relativePath));
    if (candidate.existsSync()) {
      return candidate.absolute.path;
    }
  }
  fail('Could not locate $relativePath from ${Directory.current.path}');
}

ProcessResult _runChecker(String scriptPath, List<String> args) {
  return Process.runSync(
    Platform.resolvedExecutable,
    <String>[scriptPath, ...args],
  );
}

void _writeBundleReport(
  Directory resultsDir,
  String appDir, {
  required int rawBytes,
  required int zipBytes,
}) {
  final LinuxBundleReport report = LinuxBundleReport(
    rawBytes: rawBytes,
    zipBytes: zipBytes,
    sharedLibs: const <SizedAssetEntry>[
      SizedAssetEntry(path: 'libflutter_linux_gtk.so', sizeBytes: 30000000),
    ],
    animAssets: const <SizedAssetEntry>[
      SizedAssetEntry(path: 'assets/anim.vanim', sizeBytes: 50000),
    ],
    packageAssets: const <SizedAssetEntry>[],
  );
  File(p.join(resultsDir.path, '${appDir}_bundle.txt'))
      .writeAsStringSync(report.formatReport());
}

File _writeJsonFile(Directory dir, String name, Object data) {
  final File file = File(p.join(dir.path, name));
  file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(data));
  return file;
}

void main() {
  final String checkerScript = _repoFilePath(
    'tool/check_benchmark_bundle_sizes.dart',
  );
  final String checkedInBaseline = _repoFilePath(
    'tool/benchmark_bundle_size_baseline.json',
  );

  group('tool/check_benchmark_bundle_sizes.dart', () {
    late Directory tmpDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('va_bundle_gate_test_');
    });

    tearDown(() {
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test(
        'checked-in baseline covers every kBenchmarkTargets entry and passes '
        'realistic Linux measurements', () {
      final Map<String, Object?> baseline =
          jsonDecode(File(checkedInBaseline).readAsStringSync())
              as Map<String, Object?>;
      expect(baseline['schemaVersion'], equals(1));
      expect(baseline['platform'], equals('linux'));

      final Map<String, Object?> apps =
          baseline['apps']! as Map<String, Object?>;
      for (final BenchmarkTarget target in kBenchmarkTargets) {
        expect(
          apps.containsKey(target.appDir),
          isTrue,
          reason: 'Missing ${target.appDir} in checked-in baseline JSON',
        );
      }

      final Directory resultsDir = Directory(p.join(tmpDir.path, 'results'))
        ..createSync();
      _writeBundleReport(
        resultsDir,
        'lottie_vanim_size',
        rawBytes: 42000000,
        zipBytes: 17500000,
      );
      _writeBundleReport(
        resultsDir,
        'rive_vanim_size',
        rawBytes: 41800000,
        zipBytes: 17300000,
      );

      final ProcessResult res = _runChecker(
        checkerScript,
        <String>[
          '--results-dir',
          resultsDir.path,
          '--baseline',
          checkedInBaseline,
          '--mode',
          'vanim_size',
          '--max-regression-pct',
          '5',
        ],
      );

      expect(res.exitCode, equals(0), reason: '${res.stderr}');
      final String out = res.stdout as String;
      expect(
        out,
        contains(
          '### Linux Benchmark Bundle Sizes (vanim_size, Max Regression: 5%)',
        ),
      );
      expect(out, contains('| `lottie_vanim_size` |'));
      expect(out, contains('| `rive_vanim_size` |'));
      expect(out,
          contains('**Result: PASS** (2 app(s) checked, 0 regression(s))'));
    });

    test('passes when APP_RAW_BYTES and APP_ZIP_BYTES stay within 5% threshold',
        () {
      final Directory resultsDir = Directory(p.join(tmpDir.path, 'results'))
        ..createSync();
      // Exact 5.0% growth on rawBytes, 4.0% growth on zipBytes.
      _writeBundleReport(
        resultsDir,
        'lottie_vanim_size',
        rawBytes: 42000000,
        zipBytes: 15600000,
      );
      // Non-bundle artifacts in results_linux must be ignored.
      File(p.join(resultsDir.path, 'lottie_vanim_size_runs.txt'))
          .writeAsStringSync('A2A_LOAD loadAllMs=12\n');

      final File baseline = _writeJsonFile(
        tmpDir,
        'baseline.json',
        <String, Object?>{
          'schemaVersion': 1,
          'apps': <String, Object?>{
            'lottie_vanim_size': <String, Object?>{
              'rawBytes': 40000000,
              'zipBytes': 15000000,
              'maxRawBytes': 85000000,
              'maxZipBytes': 38000000,
            },
          },
        },
      );

      final ProcessResult res = _runChecker(
        checkerScript,
        <String>[
          '--results-dir=${resultsDir.path}',
          '--baseline=${baseline.path}',
          '--max-regression-pct=5.0',
        ],
      );

      expect(res.exitCode, equals(0), reason: '${res.stderr}');
      final String out = res.stdout as String;
      expect(out, contains('40.05 MB (42,000,000)'));
      expect(out, contains('+5.0% vs 38.15 MB'));
      expect(out, contains('14.88 MB (15,600,000)'));
      expect(out, contains('+4.0% vs 14.31 MB'));
      expect(out, contains('| PASS |'));
      expect(out, contains('**Result: PASS**'));
    });

    test('fails with exit 1 on APP_ZIP_BYTES regression over baseline', () {
      final Directory resultsDir = Directory(p.join(tmpDir.path, 'results'))
        ..createSync();
      _writeBundleReport(
        resultsDir,
        'lottie_vanim_size',
        rawBytes: 40500000,
        zipBytes: 16200000, // +8.0% vs 15,000,000
      );

      final File baseline = _writeJsonFile(
        tmpDir,
        'baseline.json',
        <String, Object?>{
          'apps': <String, Object?>{
            'lottie_vanim_size': <String, Object?>{
              'rawBytes': 40000000,
              'zipBytes': 15000000,
            },
          },
        },
      );

      final ProcessResult res = _runChecker(
        checkerScript,
        <String>[
          '--results-dir',
          resultsDir.path,
          '--baseline',
          baseline.path,
          '--max-regression-pct',
          '5',
        ],
      );

      expect(res.exitCode, equals(1));
      final String out = res.stdout as String;
      expect(out, contains('| FAIL |'));
      expect(out, contains('**Result: FAIL** (1 failure(s) across 1 app(s))'));
      expect(
        out,
        contains(
          '`lottie_vanim_size`: `APP_ZIP_BYTES` regressed to 16,200,000 B '
          '(+8.0% vs baseline 15,000,000 B, max allowed 15,750,000 B).',
        ),
      );
    });

    test('fails with exit 1 on APP_RAW_BYTES regression over baseline', () {
      final Directory resultsDir = Directory(p.join(tmpDir.path, 'results'))
        ..createSync();
      _writeBundleReport(
        resultsDir,
        'rive_vanim_size',
        rawBytes: 44000000, // +10.0% vs 40,000,000
        zipBytes: 15200000,
      );

      final File baseline = _writeJsonFile(
        tmpDir,
        'baseline.json',
        <String, Object?>{
          'apps': <String, Object?>{
            'rive_vanim_size': <String, Object?>{
              'rawBytes': 40000000,
              'zipBytes': 15000000,
            },
          },
        },
      );

      final ProcessResult res = _runChecker(
        checkerScript,
        <String>[
          '--results-dir',
          resultsDir.path,
          '--baseline',
          baseline.path,
          '--max-regression-pct',
          '5',
        ],
      );

      expect(res.exitCode, equals(1));
      final String out = res.stdout as String;
      expect(out, contains('| FAIL |'));
      expect(
        out,
        contains(
          '`rive_vanim_size`: `APP_RAW_BYTES` regressed to 44,000,000 B '
          '(+10.0% vs baseline 40,000,000 B, max allowed 42,000,000 B).',
        ),
      );
    });

    test('fails with exit 1 when absolute ceilings are exceeded', () {
      final Directory resultsDir = Directory(p.join(tmpDir.path, 'results'))
        ..createSync();
      _writeBundleReport(
        resultsDir,
        'svg_vanim_size',
        rawBytes: 90000000,
        zipBytes: 40000000,
      );

      final ProcessResult res = _runChecker(
        checkerScript,
        <String>[
          '--results-dir',
          resultsDir.path,
          '--baseline',
          checkedInBaseline,
        ],
      );

      expect(res.exitCode, equals(1));
      final String out = res.stdout as String;
      expect(
          out,
          contains(
              '`svg_vanim_size`: `APP_RAW_BYTES` 90,000,000 B exceeds ceiling 85,000,000 B.'));
      expect(
          out,
          contains(
              '`svg_vanim_size`: `APP_ZIP_BYTES` 40,000,000 B exceeds ceiling 38,000,000 B.'));
    });

    test('respects --min-regression-bytes noise floor', () {
      final File inputJson = _writeJsonFile(
        tmpDir,
        'measured.json',
        <String, Object?>{
          'svg_vanim_size': <String, Object?>{
            'APP_RAW_BYTES': 10100, // +1.0% (100 B)
            'APP_ZIP_BYTES': 5600, // +12.0% (600 B, below 1024 B floor)
          },
        },
      );
      final File baseline = _writeJsonFile(
        tmpDir,
        'baseline.json',
        <String, Object?>{
          'apps': <String, Object?>{
            'svg_vanim_size': <String, Object?>{
              'rawBytes': 10000,
              'zipBytes': 5000,
            },
          },
        },
      );

      final ProcessResult res = _runChecker(
        checkerScript,
        <String>[
          '--input-json',
          inputJson.path,
          '--baseline',
          baseline.path,
          '--max-regression-pct',
          '5',
          '--min-regression-bytes',
          '1024',
        ],
      );

      expect(res.exitCode, equals(0), reason: '${res.stderr}');
      expect(res.stdout as String, contains('**Result: PASS**'));
    });

    test('parses --log output and enforces comparePairs relative invariants',
        () {
      final File logFile = File(p.join(tmpDir.path, 'bench.log'))
        ..writeAsStringSync(
          '==================================================================\n'
          'LINUX BENCHMARKING: lottie_canonical (canonical / bench_lottie_canonical)\n'
          '==================================================================\n'
          'Building Linux application...\n'
          'APP_RAW_BYTES=48000000\n'
          'APP_ZIP_BYTES=19500000\n'
          '==================================================================\n'
          'LINUX BENCHMARKING: lottie_vanim_size (vanim_size / bench_lottie_vanim_size)\n'
          '==================================================================\n'
          'APP_RAW_BYTES=41000000\n'
          'APP_ZIP_BYTES=20500000\n',
        );

      final ProcessResult failRes = _runChecker(
        checkerScript,
        <String>[
          '--log',
          logFile.path,
          '--baseline',
          checkedInBaseline,
          '--mode',
          'all',
        ],
      );

      expect(failRes.exitCode, equals(1));
      final String out = failRes.stdout as String;
      expect(out, contains('#### Relative Bundle Size Invariants'));
      expect(
        out,
        contains(
          '`lottie_vanim_size` vs `lottie_canonical`: `APP_ZIP_BYTES` ratio',
        ),
      );

      // Now verify passing relative invariant when vanim_size <= canonical.
      logFile.writeAsStringSync(
        'LINUX BENCHMARKING: lottie_canonical (canonical / bench_lottie_canonical)\n'
        'APP_RAW_BYTES=48000000\n'
        'APP_ZIP_BYTES=19500000\n'
        'LINUX BENCHMARKING: lottie_vanim_size (vanim_size / bench_lottie_vanim_size)\n'
        'APP_RAW_BYTES=41000000\n'
        'APP_ZIP_BYTES=17000000\n',
      );
      final ProcessResult passRes = _runChecker(
        checkerScript,
        <String>[
          '--log',
          logFile.path,
          '--baseline',
          checkedInBaseline,
        ],
      );
      expect(passRes.exitCode, equals(0), reason: '${passRes.stderr}');
      expect(
        passRes.stdout as String,
        contains('| `lottie_vanim_size` | `lottie_canonical` |'),
      );
      expect(passRes.stdout as String, contains('**Result: PASS**'));
    });

    test(
        '--write-baseline creates new baseline and merges into existing '
        'baseline while preserving ceilings and other apps', () {
      final File newBaseline = File(
        p.join(tmpDir.path, 'nested', 'new_baseline.json'),
      );
      final File inputJson = _writeJsonFile(
        tmpDir,
        'in.json',
        <String, Object?>{
          'apps': <String, Object?>{
            'lottie_vanim_size': <String, Object?>{
              'rawBytes': 41000000,
              'zipBytes': 17000000,
            },
          },
        },
      );

      final ProcessResult createRes = _runChecker(
        checkerScript,
        <String>[
          '--input-json',
          inputJson.path,
          '--baseline',
          newBaseline.path,
          '--write-baseline',
        ],
      );
      expect(createRes.exitCode, equals(0), reason: '${createRes.stderr}');
      expect(newBaseline.existsSync(), isTrue);
      expect(createRes.stdout as String, contains('**Baseline updated:**'));

      // Copy checked-in baseline and merge a subset of measured apps into it.
      final File mergedBaseline = File(p.join(tmpDir.path, 'merged.json'))
        ..writeAsStringSync(File(checkedInBaseline).readAsStringSync());
      final ProcessResult mergeRes = _runChecker(
        checkerScript,
        <String>[
          '--input-json',
          inputJson.path,
          '--baseline',
          mergedBaseline.path,
          '--write-baseline',
        ],
      );
      expect(mergeRes.exitCode, equals(0), reason: '${mergeRes.stderr}');

      final Map<String, Object?> decoded =
          jsonDecode(mergedBaseline.readAsStringSync()) as Map<String, Object?>;
      expect(decoded['defaults'], isA<Map<String, Object?>>());
      expect(decoded['comparePairs'], isA<List<Object?>>());
      final Map<String, Object?> apps =
          decoded['apps']! as Map<String, Object?>;
      final Map<String, Object?> lottie =
          apps['lottie_vanim_size']! as Map<String, Object?>;
      expect(lottie['rawBytes'], equals(41000000));
      expect(lottie['zipBytes'], equals(17000000));
      // Preserves original absolute ceilings & untouched apps.
      expect(lottie['maxRawBytes'], equals(85000000));
      expect(lottie['maxZipBytes'], equals(38000000));
      expect(apps.containsKey('rive_canonical_rive'), isTrue);

      // Re-checking against the newly written baseline passes at 0% growth.
      final ProcessResult verifyPass = _runChecker(
        checkerScript,
        <String>[
          '--input-json',
          inputJson.path,
          '--baseline',
          mergedBaseline.path,
        ],
      );
      expect(verifyPass.exitCode, equals(0), reason: '${verifyPass.stderr}');
    });

    test('fails with exit 2 on missing or malformed inputs and CLI errors', () {
      // --help exits 0
      final ProcessResult help = _runChecker(checkerScript, <String>['--help']);
      expect(help.exitCode, equals(0));
      expect(help.stdout as String, contains('Usage:'));

      // Missing results directory
      final ProcessResult missingDir = _runChecker(
        checkerScript,
        <String>[
          '--results-dir',
          p.join(tmpDir.path, 'nope'),
          '--baseline',
          checkedInBaseline,
        ],
      );
      expect(missingDir.exitCode, equals(2));
      expect(
          missingDir.stderr as String, contains('Results directory not found'));

      // Empty results directory
      final Directory emptyDir = Directory(p.join(tmpDir.path, 'empty'))
        ..createSync();
      final ProcessResult emptyRes = _runChecker(
        checkerScript,
        <String>[
          '--results-dir',
          emptyDir.path,
          '--baseline',
          checkedInBaseline,
        ],
      );
      expect(emptyRes.exitCode, equals(2));
      expect(emptyRes.stderr as String,
          contains('No benchmark bundle measurements'));

      // Malformed *_bundle.txt (missing APP_ZIP_BYTES)
      final Directory badBundleDir =
          Directory(p.join(tmpDir.path, 'bad_bundle'))..createSync();
      File(p.join(badBundleDir.path, 'svg_vanim_size_bundle.txt'))
          .writeAsStringSync('APP_RAW_BYTES=12345\n');
      final ProcessResult missingZip = _runChecker(
        checkerScript,
        <String>[
          '--results-dir',
          badBundleDir.path,
          '--baseline',
          checkedInBaseline,
        ],
      );
      expect(missingZip.exitCode, equals(2));
      expect(missingZip.stderr as String, contains('missing APP_ZIP_BYTES'));

      // Non-positive APP_ZIP_BYTES (e.g. zip command failed -> 0)
      File(p.join(badBundleDir.path, 'svg_vanim_size_bundle.txt'))
          .writeAsStringSync('APP_RAW_BYTES=12345\nAPP_ZIP_BYTES=0\n');
      final ProcessResult zeroZip = _runChecker(
        checkerScript,
        <String>[
          '--results-dir',
          badBundleDir.path,
          '--baseline',
          checkedInBaseline,
        ],
      );
      expect(zeroZip.exitCode, equals(2));
      expect(zeroZip.stderr as String, contains('expected a positive integer'));

      // Malformed log (metric before BENCHMARKING header)
      final File badLog = File(p.join(tmpDir.path, 'bad.log'))
        ..writeAsStringSync('APP_RAW_BYTES=100\nAPP_ZIP_BYTES=50\n');
      final ProcessResult badLogRes = _runChecker(
        checkerScript,
        <String>['--log', badLog.path, '--baseline', checkedInBaseline],
      );
      expect(badLogRes.exitCode, equals(2));
      expect(badLogRes.stderr as String,
          contains('before any BENCHMARKING header'));

      // Malformed JSON syntax
      final File badJson = File(p.join(tmpDir.path, 'bad.json'))
        ..writeAsStringSync('{not valid json');
      final ProcessResult badJsonRes = _runChecker(
        checkerScript,
        <String>[
          '--input-json',
          badJson.path,
          '--baseline',
          checkedInBaseline,
        ],
      );
      expect(badJsonRes.exitCode, equals(2));
      expect(badJsonRes.stderr as String, contains('Malformed Input JSON'));

      // Missing baseline file (without --write-baseline)
      final File okJson = _writeJsonFile(
        tmpDir,
        'ok.json',
        <String, Object?>{
          'svg_vanim_size': <String, Object?>{
            'rawBytes': 1000,
            'zipBytes': 500
          },
        },
      );
      final ProcessResult missingBase = _runChecker(
        checkerScript,
        <String>[
          '--input-json',
          okJson.path,
          '--baseline',
          p.join(tmpDir.path, 'missing_baseline.json'),
        ],
      );
      expect(missingBase.exitCode, equals(2));
      expect(missingBase.stderr as String,
          contains('Baseline JSON file not found'));

      // Mutually exclusive input flags
      final ProcessResult conflictInputs = _runChecker(
        checkerScript,
        <String>['--log', badLog.path, '--input-json', okJson.path],
      );
      expect(conflictInputs.exitCode, equals(2));
      expect(conflictInputs.stderr as String, contains('Specify at most one'));

      // Invalid --max-regression-pct
      final ProcessResult badPct = _runChecker(
        checkerScript,
        <String>['--max-regression-pct', '-1'],
      );
      expect(badPct.exitCode, equals(2));
      expect(badPct.stderr as String, contains('Invalid --max-regression-pct'));

      // --strict-baseline rejects unchecked app with exit 1
      final File emptyBase = _writeJsonFile(
        tmpDir,
        'empty_base.json',
        <String, Object?>{'apps': <String, Object?>{}},
      );
      final ProcessResult strictRes = _runChecker(
        checkerScript,
        <String>[
          '--input-json',
          okJson.path,
          '--baseline',
          emptyBase.path,
          '--strict-baseline',
        ],
      );
      expect(strictRes.exitCode, equals(1));
      expect(strictRes.stdout as String, contains('--strict-baseline'));
    });
  });
}
