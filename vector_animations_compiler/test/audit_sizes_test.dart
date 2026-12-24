// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

import '../tool/audit_sizes.dart' show extractRawVanimPayload;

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
  });
}
