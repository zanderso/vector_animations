// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

import '../tool/audit_sizes.dart'
    show SizeRegression, evaluateSizeRegressions, extractRawVanimPayload;

String _repoPath(String relative) {
  final String candidate = '../$relative';
  if (File(candidate).existsSync()) {
    return candidate;
  }
  return relative;
}

String _minimalLottieJson() {
  return jsonEncode(<String, Object?>{
    'v': '5.7.4',
    'fr': 30,
    'ip': 0,
    'op': 30,
    'w': 100,
    'h': 100,
    'nm': 'box',
    'layers': <Object?>[
      <String, Object?>{
        'ty': 4,
        'nm': 'rect',
        'ip': 0,
        'op': 30,
        'st': 0,
        'ks': <String, Object?>{
          'o': <String, Object?>{'a': 0, 'k': 100},
          'r': <String, Object?>{'a': 0, 'k': 0},
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[50, 50, 0],
          },
          'a': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[100, 100, 100],
          },
        },
        'shapes': <Object?>[
          <String, Object?>{
            'ty': 'rc',
            'p': <String, Object?>{
              'a': 0,
              'k': <double>[0, 0],
            },
            's': <String, Object?>{
              'a': 0,
              'k': <double>[40, 40],
            },
            'r': <String, Object?>{'a': 0, 'k': 0},
          },
          <String, Object?>{
            'ty': 'fl',
            'c': <String, Object?>{
              'a': 0,
              'k': <double>[1, 0, 0, 1],
            },
            'o': <String, Object?>{'a': 0, 'k': 100},
          },
        ],
      },
    ],
  });
}

VectorAnimationData _minimalAnimationData({
  int flags = CodecFlags.compressed,
  List<AudioAssetData> audioAssets = const <AudioAssetData>[],
}) {
  return VectorAnimationData(
    width: 100,
    height: 100,
    fps: 30,
    inPoint: 0,
    outPoint: 30,
    flags: flags,
    strings: const <String>['clip'],
    images: const <ImageAssetData>[],
    geometries: const <GeometryData>[],
    shaders: const <ShaderData>[],
    paints: const <PaintData>[],
    textConfigs: const <TextConfigData>[],
    effects: const <EffectData>[],
    compositions: const <CompositionData>[],
    animations: const <AnimationClipData>[],
    stateMachines: const <StateMachineData>[],
    audioAssets: audioAssets,
  );
}

void main() {
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  group('extractRawVanimPayload', () {
    test('extracts compressed VANIM with rawAudioTrailer only', () {
      final Uint8List audioBytes = Uint8List.fromList(
        List<int>.generate(512, (int i) => (i * 37) & 0xFF),
      );
      final VectorAnimationData data = _minimalAnimationData(
        flags: CodecFlags.compressed,
        audioAssets: <AudioAssetData>[
          AudioAssetData(
            format: CodecAudioFormat.mp3,
            bytes: audioBytes,
            nameId: 0,
            durationMs: 1200,
          ),
        ],
      );

      final Uint8List encoded = codec.encode(data);
      final ByteData header = ByteData.sublistView(encoded);
      final int flags = header.getUint16(5, Endian.little);
      final int declaredUncompressedLen = header.getUint32(8, Endian.little);

      expect(flags & CodecFlags.compressed, isNonZero);
      expect(flags & CodecFlags.rawAudioTrailer, isNonZero);
      expect(flags & CodecFlags.rawImageTrailer, equals(0));
      expect(flags & CodecFlags.compressedFontTrailer, equals(0));

      final Uint8List rawPayload = extractRawVanimPayload(encoded);
      expect(rawPayload.length, equals(declaredUncompressedLen));
      expect(rawPayload.isNotEmpty, isTrue);
    });

    test('extracts compressed and uncompressed VANIM without trailers', () {
      for (final int flags in <int>[CodecFlags.compressed, 0]) {
        final Uint8List encoded = codec.encode(
          _minimalAnimationData(flags: flags),
        );
        final ByteData header = ByteData.sublistView(encoded);
        final int declaredUncompressedLen = header.getUint32(8, Endian.little);

        final Uint8List rawPayload = extractRawVanimPayload(encoded);
        expect(rawPayload.length, equals(declaredUncompressedLen));
      }
    });

    test('throws FormatException on truncated VANIM buffer', () {
      expect(
        () => extractRawVanimPayload(Uint8List(8)),
        throwsFormatException,
      );
    });
  });

  group('audit_sizes.dart CLI', () {
    late Directory tmpDir;
    late Directory assetsDir;
    late File baselineFile;

    ProcessResult runAuditTool(List<String> args) => Process.runSync(
          Platform.resolvedExecutable,
          <String>['run', 'tool/audit_sizes.dart', ...args],
        );

    setUpAll(() {
      tmpDir = Directory.systemTemp.createTempSync('vanim_audit_sizes_test_');
      assetsDir = Directory('${tmpDir.path}/assets')..createSync();
      baselineFile = File('${tmpDir.path}/baseline.json');

      final File rivSource = File(
        _repoPath('vector_animations/examples/gallery/assets/rive_solo.riv'),
      );
      expect(
        rivSource.existsSync(),
        isTrue,
        reason: 'Expected gallery fixture ${rivSource.path} to exist.',
      );
      rivSource.copySync('${assetsDir.path}/rive_solo.riv');

      final String lottieJson = _minimalLottieJson();
      File('${assetsDir.path}/sample.json').writeAsStringSync(lottieJson);
      File('${assetsDir.path}/sample.tgs').writeAsBytesSync(
        GZipCodec().encode(utf8.encode(lottieJson)),
      );
    });

    tearDownAll(() {
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test(
        'audits only .riv by default and includes .json/.tgs with '
        '--all-formats, --save-baseline, and --baseline', () {
      final ProcessResult defaultRes = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
      ]);
      expect(defaultRes.exitCode, equals(0), reason: '${defaultRes.stderr}');
      final String defaultOut = defaultRes.stdout as String;
      expect(defaultOut, contains('rive_solo.riv'));
      expect(defaultOut, isNot(contains('sample.json')));
      expect(defaultOut, isNot(contains('sample.tgs')));
      expect(defaultOut, contains('TOTAL (1 files'));

      final ProcessResult saveRes = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--all-formats',
        '--save-baseline=${baselineFile.path}',
      ]);
      expect(saveRes.exitCode, equals(0), reason: '${saveRes.stderr}');
      final String saveOut = saveRes.stdout as String;
      expect(saveOut, contains('rive_solo.riv'));
      expect(saveOut, contains('sample.json'));
      expect(saveOut, contains('sample.tgs'));
      expect(saveOut, contains('TOTAL (3 files'));
      expect(saveOut, contains('Saved baseline JSON to ${baselineFile.path}'));
      expect(baselineFile.existsSync(), isTrue);

      final Map<String, dynamic> savedJson =
          jsonDecode(baselineFile.readAsStringSync()) as Map<String, dynamic>;
      expect(
        savedJson.keys,
        containsAll(<String>['rive_solo.riv', 'sample.json', 'sample.tgs']),
      );
      for (final String key in <String>[
        'rive_solo.riv',
        'sample.json',
        'sample.tgs',
      ]) {
        final Map<String, dynamic> entry =
            savedJson[key] as Map<String, dynamic>;
        expect(entry['source'], isA<int>());
        expect(entry['balanced'], isA<int>());
        expect(entry['size'], isA<int>());
        expect(entry['speed'], isA<int>());
        expect(entry['rawUncompressed'], isA<int>());
      }

      final ProcessResult diffRes = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--all-formats',
        '--baseline=${baselineFile.path}',
      ]);
      expect(diffRes.exitCode, equals(0), reason: '${diffRes.stderr}');
      final String diffOut = diffRes.stdout as String;
      expect(diffOut, contains('Δ Bal'));
      expect(diffOut, contains('rive_solo.riv'));
      expect(diffOut, contains('sample.json'));
      expect(diffOut, contains('sample.tgs'));
      expect(diffOut, contains('TOTAL (3 files'));
    });

    test('returns exit code 66 when assets directory or baseline is missing',
        () {
      final ProcessResult missingDir = runAuditTool(<String>[
        '--assets-dir=${tmpDir.path}/does_not_exist',
      ]);
      expect(missingDir.exitCode, equals(66));
      expect(missingDir.stderr as String, contains('Assets directory'));

      final ProcessResult missingBaseline = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--baseline=${tmpDir.path}/missing_baseline.json',
      ]);
      expect(missingBaseline.exitCode, equals(66));
      expect(missingBaseline.stderr as String, contains('Baseline file'));
    });

    test('passes --max-regression-pct when matching, shrinking, or tiny growth',
        () {
      // Exact baseline match passes.
      final ProcessResult exactRes = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--all-formats',
        '--baseline=${baselineFile.path}',
        '--max-regression-pct=5',
      ]);
      expect(exactRes.exitCode, equals(0), reason: '${exactRes.stderr}');

      // Shrinking assets and a tiny asset growing by < min-regression-bytes
      // both pass.
      final Map<String, dynamic> baselineJson =
          jsonDecode(baselineFile.readAsStringSync()) as Map<String, dynamic>;
      final Map<String, dynamic> relaxedBaseline =
          jsonDecode(jsonEncode(baselineJson)) as Map<String, dynamic>;
      final Map<String, dynamic> rivEntry =
          relaxedBaseline['rive_solo.riv'] as Map<String, dynamic>;
      rivEntry['balanced'] = (rivEntry['balanced'] as int) + 4096;
      final Map<String, dynamic> sampleEntry =
          relaxedBaseline['sample.json'] as Map<String, dynamic>;
      final int currentSampleBytes = sampleEntry['balanced'] as int;
      // Pretend sample.json grew by > 50% in percentage, yet < 2048 bytes.
      sampleEntry['balanced'] = currentSampleBytes > 10 ? 10 : 1;

      final File relaxedFile = File('${tmpDir.path}/relaxed_baseline.json')
        ..writeAsStringSync(jsonEncode(relaxedBaseline));

      final ProcessResult relaxedRes = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--all-formats',
        '--baseline=${relaxedFile.path}',
        '--max-regression-pct=5',
      ]);
      expect(relaxedRes.exitCode, equals(0), reason: '${relaxedRes.stderr}');
    });

    test(
        'fails with exit code 1 when an individual asset or corpus total '
        'exceeds --max-regression-pct', () {
      final Map<String, dynamic> baselineJson =
          jsonDecode(baselineFile.readAsStringSync()) as Map<String, dynamic>;

      // Case 1: Individual asset exceeds BOTH >5% and >min-regression-bytes,
      // while total corpus size stays below baseline (by inflating another).
      final Map<String, dynamic> perAssetBaseline =
          jsonDecode(jsonEncode(baselineJson)) as Map<String, dynamic>;
      final Map<String, dynamic> rivEntry =
          perAssetBaseline['rive_solo.riv'] as Map<String, dynamic>;
      final int rivActual = rivEntry['balanced'] as int;
      rivEntry['balanced'] = rivActual - 3000;
      final Map<String, dynamic> tgsEntry =
          perAssetBaseline['sample.tgs'] as Map<String, dynamic>;
      tgsEntry['balanced'] = (tgsEntry['balanced'] as int) + 10000;

      final File perAssetFile = File('${tmpDir.path}/per_asset_baseline.json')
        ..writeAsStringSync(jsonEncode(perAssetBaseline));

      final ProcessResult perAssetRes = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--all-formats',
        '--baseline=${perAssetFile.path}',
        '--max-regression-pct=5',
        '--min-regression-bytes=2048',
      ]);
      expect(perAssetRes.exitCode, equals(1));
      final String perAssetErr = perAssetRes.stderr as String;
      expect(perAssetErr, contains('Size regression gate failed'));
      expect(perAssetErr, contains('rive_solo.riv'));
      expect(perAssetErr, isNot(contains('TOTAL')));

      // Case 2: Total corpus exceeds >5% even when --min-regression-bytes
      // is larger than any individual asset's delta.
      final Map<String, dynamic> totalBaseline =
          jsonDecode(jsonEncode(baselineJson)) as Map<String, dynamic>;
      for (final String key in totalBaseline.keys) {
        final Map<String, dynamic> entry =
            totalBaseline[key] as Map<String, dynamic>;
        entry['balanced'] = ((entry['balanced'] as int) * 0.8).floor();
      }
      final File totalFile = File('${tmpDir.path}/total_baseline.json')
        ..writeAsStringSync(jsonEncode(totalBaseline));

      final ProcessResult totalRes = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--all-formats',
        '--baseline=${totalFile.path}',
        '--max-regression-pct=5',
        '--min-regression-bytes=10000000',
      ]);
      expect(totalRes.exitCode, equals(1));
      final String totalErr = totalRes.stderr as String;
      expect(totalErr, contains('Size regression gate failed'));
      expect(totalErr, contains('TOTAL:'));
    });

    test('returns exit code 64 for invalid regression gate CLI options', () {
      final ProcessResult negPct = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--baseline=${baselineFile.path}',
        '--max-regression-pct=-1',
      ]);
      expect(negPct.exitCode, equals(64));
      expect(negPct.stderr as String, contains('--max-regression-pct'));

      final ProcessResult badPct = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--baseline=${baselineFile.path}',
        '--max-regression-pct=abc',
      ]);
      expect(badPct.exitCode, equals(64));
      expect(badPct.stderr as String, contains('--max-regression-pct'));

      final ProcessResult negBytes = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--baseline=${baselineFile.path}',
        '--max-regression-pct=5',
        '--min-regression-bytes=-5',
      ]);
      expect(negBytes.exitCode, equals(64));
      expect(negBytes.stderr as String, contains('--min-regression-bytes'));

      final ProcessResult noBaseline = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--max-regression-pct=5',
      ]);
      expect(noBaseline.exitCode, equals(64));
      expect(noBaseline.stderr as String, contains('--baseline'));
    });
  });

  group('evaluateSizeRegressions', () {
    Map<String, dynamic> makeReport(Map<String, int> sizes) =>
        sizes.map((String k, int v) => MapEntry<String, dynamic>(
              k,
              <String, dynamic>{'balanced': v},
            ));

    test('passes when matched assets are equal, smaller, or within thresholds',
        () {
      final Map<String, dynamic> baseline = makeReport(<String, int>{
        'a.riv': 100000,
        'tiny.svg': 300,
      });
      final Map<String, dynamic> current = makeReport(<String, int>{
        'a.riv': 99000,
        // +500% growth on a tiny icon, but only +1500B (<= 2048B) and total
        // only grew +500B (+0.5% <= 5%).
        'tiny.svg': 1800,
        // Unmatched new asset should not affect matched baseline total.
        'brand_new.riv': 500000,
      });

      final List<SizeRegression> regressions = evaluateSizeRegressions(
        current,
        baseline,
        maxRegressionPct: 5.0,
      );
      expect(regressions, isEmpty);
    });

    test('reports individual asset regression when both pct and bytes exceed',
        () {
      final Map<String, dynamic> baseline = makeReport(<String, int>{
        'big.riv': 200000,
        'regressed.riv': 10000,
      });
      final Map<String, dynamic> current = makeReport(<String, int>{
        'big.riv': 195000,
        'regressed.riv': 13000, // +3000B (> 2048B) and +30% (> 5%)
      });

      final List<SizeRegression> regressions = evaluateSizeRegressions(
        current,
        baseline,
        maxRegressionPct: 5.0,
        minRegressionBytes: 2048,
      );
      expect(regressions, hasLength(1));
      expect(regressions.single.assetName, equals('regressed.riv'));
      expect(regressions.single.deltaBytes, equals(3000));
      expect(regressions.single.deltaPct, closeTo(30.0, 1e-6));
      expect(
        regressions.single.formatDiagnostic(),
        contains('regressed.riv: 10000 B -> 13000 B (+3000 B, +30.00%)'),
      );
    });

    test('reports TOTAL regression when matched corpus total exceeds threshold',
        () {
      final Map<String, dynamic> baseline = makeReport(<String, int>{
        'a.svg': 5000,
        'b.svg': 5000,
      });
      final Map<String, dynamic> current = makeReport(<String, int>{
        // Each grows by 400B (<= 2048B), so neither trips per-asset gate,
        // but total grows +800B / 10000B = +8% (> 5%).
        'a.svg': 5400,
        'b.svg': 5400,
      });

      final List<SizeRegression> regressions = evaluateSizeRegressions(
        current,
        baseline,
        maxRegressionPct: 5.0,
        minRegressionBytes: 2048,
      );
      expect(regressions, hasLength(1));
      expect(regressions.single.assetName, equals('TOTAL'));
      expect(regressions.single.baselineBytes, equals(10000));
      expect(regressions.single.currentBytes, equals(10800));
      expect(regressions.single.deltaBytes, equals(800));
      expect(regressions.single.deltaPct, closeTo(8.0, 1e-6));
    });
  });
}
