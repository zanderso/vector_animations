// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:test/test.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';

String _repoPath(String relative) {
  final String candidate = '../$relative';
  if (File(candidate).existsSync()) return candidate;
  return relative;
}

String _minimalLottieJson({
  int w = 100,
  int h = 100,
  String? slotId,
  List<double> color = const <double>[1, 0, 0, 1],
}) {
  final Map<String, Object?> colorProp = <String, Object?>{
    'a': 0,
    'k': color,
    if (slotId != null) 'sid': slotId,
  };
  return jsonEncode(<String, Object?>{
    'v': '5.7.4',
    'fr': 30,
    'ip': 0,
    'op': 30,
    'w': w,
    'h': h,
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
            'k': <double>[50, 50, 0]
          },
          'a': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0, 0]
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[100, 100, 100]
          },
        },
        'shapes': <Object?>[
          <String, Object?>{
            'ty': 'rc',
            'p': <String, Object?>{
              'a': 0,
              'k': <double>[0, 0]
            },
            's': <String, Object?>{
              'a': 0,
              'k': <double>[40, 40]
            },
            'r': <String, Object?>{'a': 0, 'k': 0},
          },
          <String, Object?>{
            'ty': 'fl',
            'c': colorProp,
            'o': <String, Object?>{'a': 0, 'k': 100},
          },
        ],
      },
    ],
  });
}

Uint8List _makeDotLottieV2Archive() {
  final Archive archive = Archive();
  final List<int> manifest = utf8.encode(
    jsonEncode(<String, Object?>{
      'version': '2.0',
      'initial': <String, Object?>{'animation': 'first'},
      'animations': <Object?>[
        <String, Object?>{'id': 'first'},
        <String, Object?>{'id': 'second'},
      ],
      'themes': <Object?>[
        <String, Object?>{'id': 'dark'},
      ],
    }),
  );
  final List<int> a1 = utf8.encode(_minimalLottieJson(w: 100, h: 100));
  final List<int> a2 = utf8.encode(
    _minimalLottieJson(
      w: 240,
      h: 180,
      slotId: 'fill_color',
      color: const <double>[1, 0, 0, 1],
    ),
  );
  final List<int> theme = utf8.encode(
    jsonEncode(<String, Object?>{
      'rules': <Object?>[
        <String, Object?>{
          'id': 'fill_color',
          'type': 'Color',
          'value': <double>[0, 1, 0, 1],
        },
      ],
    }),
  );
  archive
    ..addFile(ArchiveFile('manifest.json', manifest.length, manifest))
    ..addFile(ArchiveFile('a/first.json', a1.length, a1))
    ..addFile(ArchiveFile('a/second.json', a2.length, a2))
    ..addFile(ArchiveFile('t/dark.json', theme.length, theme));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  late Directory tmpDir;
  late File tinySvgFile;
  late File twoCircleSvgFile;
  late File dotLottieFile;

  const String tinyAnimatedSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128">
  <circle cx="32" cy="64" r="12" fill="#3a86ff">
    <animate attributeName="cy" values="64;32;64" dur="1s" repeatCount="indefinite"/>
  </circle>
  <circle cx="96" cy="64" r="12" fill="#ff006e">
    <animate attributeName="cy" values="64;32;64" dur="1s" repeatCount="indefinite"/>
  </circle>
</svg>
''';

  const String twoStaticCirclesSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100">
  <circle cx="40" cy="50" r="20" fill="#ff0000"/>
  <circle cx="160" cy="50" r="20" fill="#ff0000"/>
</svg>
''';

  ProcessResult runCli(List<String> args) => Process.runSync(
        Platform.resolvedExecutable,
        <String>['run', 'bin/vector_animations_compiler.dart', ...args],
      );

  setUpAll(() {
    tmpDir = Directory.systemTemp.createTempSync('vanim_cli_test_');
    tinySvgFile = File('${tmpDir.path}/tiny.svg')
      ..writeAsStringSync(tinyAnimatedSvg);
    twoCircleSvgFile = File('${tmpDir.path}/two_circles.svg')
      ..writeAsStringSync(twoStaticCirclesSvg);
    dotLottieFile = File('${tmpDir.path}/multi.lottie')
      ..writeAsBytesSync(_makeDotLottieV2Archive());
  });

  tearDownAll(() {
    if (tmpDir.existsSync()) {
      tmpDir.deleteSync(recursive: true);
    }
  });

  group('CLI usage, validation & exit codes', () {
    test('--help exits 0 and documents new extensions & flags', () {
      final ProcessResult res = runCli(<String>['--help']);
      expect(res.exitCode, equals(0));
      final String out = res.stdout as String;
      expect(out, contains('.tgs'));
      expect(out, contains('.zip'));
      expect(out, contains('.vgpu'));
      expect(out, contains('--animation-id'));
      expect(out, contains('--theme-id'));
      expect(out, contains('--list-animations'));
      expect(out, contains('--input-format'));
      expect(out, contains('--priority'));
      expect(out, contains('--platform'));
      expect(out, contains('--rendered-width'));
      expect(out, contains('--rendered-height'));
      expect(out, contains('--dpr'));
      expect(out, contains('--concurrent-instances'));
      expect(out, contains('--[no-]using-flutter-gpu'));
      expect(out, contains('--[no-]prune-unused-artboards'));
      expect(out, contains('--audio-format'));
      expect(out, contains('--audio-bitrate'));
      expect(out, contains('--[no-]subset-fonts'));
    });

    test('missing -i exits 64 with diagnostic on stderr', () {
      final ProcessResult res = runCli(<String>[]);
      expect(res.exitCode, equals(64));
      expect(res.stderr as String, contains('--input'));
    });

    test('missing input file exits 66 with diagnostic on stderr', () {
      final ProcessResult res = runCli(<String>[
        '-i',
        '${tmpDir.path}/does_not_exist.svg',
      ]);
      expect(res.exitCode, equals(66));
      expect(res.stderr as String, contains('not found'));
    });

    test('invalid --image-quality and invalid enum/numeric flags exit 64', () {
      for (final List<String> badArgs in <List<String>>[
        <String>['-i', tinySvgFile.path, '--image-quality=abc'],
        <String>['-i', tinySvgFile.path, '--image-quality=-1'],
        <String>['-i', tinySvgFile.path, '--image-quality=101'],
        <String>['-i', tinySvgFile.path, '--audio-bitrate=16'],
        <String>['-i', tinySvgFile.path, '--audio-format=invalid'],
        <String>['-i', tinySvgFile.path, '--output-format=invalid'],
        <String>['-i', tinySvgFile.path, '--priority=invalid'],
        <String>['-i', tinySvgFile.path, '--platform=invalid'],
        <String>['-i', tinySvgFile.path, '--rendered-width=0'],
        <String>['-i', tinySvgFile.path, '--concurrent-instances=0'],
      ]) {
        final ProcessResult res = runCli(badArgs);
        expect(
          res.exitCode,
          equals(64),
          reason: 'Expected exit 64 for args: $badArgs (stderr: ${res.stderr})',
        );
        expect((res.stderr as String).trim(), isNotEmpty);
      }
    });

    test('corrupt input files exit 65 with clean stderr (no raw stack trace)',
        () {
      final File corruptSvg = File('${tmpDir.path}/corrupt.svg')
        ..writeAsStringSync('<svg><rect');
      final File corruptZip = File('${tmpDir.path}/corrupt.lottie')
        ..writeAsBytesSync(<int>[0x50, 0x4B, 0x03, 0x04, 0xFF, 0x00]);
      final File corruptRiv = File('${tmpDir.path}/corrupt.riv')
        ..writeAsBytesSync(<int>[0x52, 0x49, 0x56, 0x45, 0xFF, 0xFF]);
      final File unknownBin = File('${tmpDir.path}/mystery.bin')
        ..writeAsBytesSync(<int>[0x00, 0x01, 0x02, 0x03]);

      for (final File f in <File>[
        corruptSvg,
        corruptZip,
        corruptRiv,
        unknownBin
      ]) {
        final ProcessResult res = runCli(<String>[
          '-i',
          f.path,
          '-o',
          '${tmpDir.path}/should_not_exist.vanim',
        ]);
        expect(
          res.exitCode,
          equals(65),
          reason: 'Expected exit 65 for ${f.path} (stderr: ${res.stderr})',
        );
        final String err = res.stderr as String;
        expect(err, contains('Error'));
        expect(err, isNot(contains('#0 ')));
      }
    });
  });

  group('CLI compilation modes & feature flags', () {
    test('compiles valid SVG across vanim, glsl, vgpu, flutter_gpu, and auto',
        () {
      final String vanimOut = '${tmpDir.path}/out.vanim';
      final ProcessResult vanimRes = runCli(<String>[
        '-i',
        tinySvgFile.path,
        '-o',
        vanimOut,
        '--output-format=vanim',
        '--stats',
        '--dump-ir',
      ]);
      expect(vanimRes.exitCode, equals(0), reason: '${vanimRes.stderr}');
      final VectorAnimationData decodedVanim = const VectorAnimationsCodec()
          .decode(File(vanimOut).readAsBytesSync());
      expect(decodedVanim.width, equals(128.0));
      expect(vanimRes.stdout as String, contains('IrDocument('));
      expect(vanimRes.stdout as String, contains('Size:'));

      final String glslOut = '${tmpDir.path}/out.frag';
      final ProcessResult glslRes = runCli(<String>[
        '-i',
        tinySvgFile.path,
        '-o',
        glslOut,
        '--output-format=glsl',
        '--stats',
      ]);
      expect(glslRes.exitCode, equals(0), reason: '${glslRes.stderr}');
      final String glslSrc = File(glslOut).readAsStringSync();
      expect(glslSrc, contains('#version 460 core'));
      expect(glslSrc, contains('void main()'));

      for (final String gpuFlag in const <String>['vgpu', 'flutter_gpu']) {
        final String vgpuOut = '${tmpDir.path}/out_$gpuFlag.vgpu';
        final ProcessResult gpuRes = runCli(<String>[
          '-i',
          tinySvgFile.path,
          '-o',
          vgpuOut,
          '--output-format=$gpuFlag',
          '--stats',
        ]);
        expect(gpuRes.exitCode, equals(0), reason: '${gpuRes.stderr}');
        final VgpuData decodedGpu =
            VgpuCodec.decode(File(vgpuOut).readAsBytesSync());
        expect(decodedGpu.width, equals(128.0));
      }

      // --output-format=auto on desktop picks GLSL and honors --dump-ir & --stats
      final String autoFragOut = '${tmpDir.path}/auto_desktop.frag';
      final ProcessResult autoDesktopRes = runCli(<String>[
        '-i',
        tinySvgFile.path,
        '-o',
        autoFragOut,
        '--output-format=auto',
        '--device-tier=desktop',
        '--priority=max-fps',
        '--rendered-width=256',
        '--rendered-height=256',
        '--dpr=2',
        '--concurrent-instances=1',
        '--dump-ir',
        '--stats',
      ]);
      expect(autoDesktopRes.exitCode, equals(0),
          reason: '${autoDesktopRes.stderr}');
      expect(
          File(autoFragOut).readAsStringSync(), contains('#version 460 core'));
      expect(autoDesktopRes.stdout as String, contains('IrDocument('));
      expect(autoDesktopRes.stdout as String, contains('Auto-selected:'));

      // --output-format=auto on mobile + min-cold-start + skia-or-web picks VANIM
      final String autoVanimOut = '${tmpDir.path}/auto_mobile.vanim';
      final ProcessResult autoMobileRes = runCli(<String>[
        '-i',
        tinySvgFile.path,
        '-o',
        autoVanimOut,
        '--output-format=auto',
        '--device-tier=mobile',
        '--priority=min-cold-start',
        '--platform=skia-or-web',
        '--using-flutter-gpu',
        '--stats',
      ]);
      expect(autoMobileRes.exitCode, equals(0),
          reason: '${autoMobileRes.stderr}');
      final VectorAnimationData autoDecoded = const VectorAnimationsCodec()
          .decode(File(autoVanimOut).readAsBytesSync());
      expect(autoDecoded.width, equals(128.0));
      expect(autoMobileRes.stdout as String, contains('Selected vanim'));
    });

    test('--optimize=none with --image-format=webp never forces coalescing',
        () {
      final String noneOut = '${tmpDir.path}/two_none.vanim';
      final ProcessResult noneRes = runCli(<String>[
        '-i',
        twoCircleSvgFile.path,
        '-o',
        noneOut,
        '--optimize=none',
        '--image-format=webp',
        '--image-quality=80',
        '--no-prune-unused-artboards',
        '--stats',
      ]);
      expect(noneRes.exitCode, equals(0), reason: '${noneRes.stderr}');
      final VectorAnimationData noneData =
          const VectorAnimationsCodec().decode(File(noneOut).readAsBytesSync());
      final int noneShapeCount = noneData.compositions.first.nodes
          .where((NodeData n) => n.kind == NodeKind.shape)
          .length;
      // With --optimize=none, both circles must remain separate shapes!
      expect(noneShapeCount, equals(2));
      expect(noneRes.stdout as String, contains('goal=none'));

      // Media optimization flags (--image-format, --audio-format, --audio-bitrate,
      // --no-subset-fonts) are accepted and wired through cleanly.
      final String mediaOut = '${tmpDir.path}/two_media.vanim';
      final ProcessResult mediaRes = runCli(<String>[
        '-i',
        twoCircleSvgFile.path,
        '-o',
        mediaOut,
        '--image-format=png',
        '--audio-format=mp3',
        '--audio-bitrate=96',
        '--no-subset-fonts',
      ]);
      expect(mediaRes.exitCode, equals(0), reason: '${mediaRes.stderr}');
      expect(File(mediaOut).existsSync(), isTrue);
    });

    test('--list-animations, --animation-id, --theme-id, and --input-format',
        () {
      final ProcessResult listRes = runCli(<String>[
        '-i',
        dotLottieFile.path,
        '--list-animations',
      ]);
      expect(listRes.exitCode, equals(0), reason: '${listRes.stderr}');
      final String listOut = listRes.stdout as String;
      expect(listOut, contains('first'));
      expect(listOut, contains('second'));
      expect(listOut, contains('dark'));

      final String themedOut = '${tmpDir.path}/second_dark.vanim';
      final ProcessResult compileRes = runCli(<String>[
        '-i',
        dotLottieFile.path,
        '-o',
        themedOut,
        '--animation-id=second',
        '--theme-id=dark',
      ]);
      expect(compileRes.exitCode, equals(0), reason: '${compileRes.stderr}');
      final VectorAnimationData decoded = const VectorAnimationsCodec()
          .decode(File(themedOut).readAsBytesSync());
      expect(decoded.width, equals(240.0));
      expect(decoded.height, equals(180.0));
      expect(decoded.paints.first.color, equals(0xFF00FF00));

      // --input-format overrides unknown extension
      final File mysterySvg = File('${tmpDir.path}/payload.dat')
        ..writeAsStringSync(tinyAnimatedSvg);
      final String datOut = '${tmpDir.path}/dat.vanim';
      final ProcessResult fmtRes = runCli(<String>[
        '-i',
        mysterySvg.path,
        '-o',
        datOut,
        '--input-format=svg',
      ]);
      expect(fmtRes.exitCode, equals(0), reason: '${fmtRes.stderr}');
      expect(File(datOut).existsSync(), isTrue);
    });
  });

  group('Flutter asset transformer contract', () {
    ProcessResult runAsTransformer(
      List<String> args, {
      String buildMode = 'release',
    }) =>
        Process.runSync(
          Platform.resolvedExecutable,
          <String>['run', 'vector_animations_compiler', ...args],
          environment: <String, String>{
            ...Platform.environment,
            'FLUTTER_BUILD_MODE': buildMode,
          },
        );

    test(
      'invoked via `dart run vector_animations_compiler --input=... --output=...` preserves source extension and emits quiet VANIM',
      () {
        for (final String mode in const <String>[
          'debug',
          'profile',
          'release'
        ]) {
          final String outPath =
              '${tmpDir.path}/transformer_$mode/nested/tiny.svg';
          final ProcessResult res = runAsTransformer(
            <String>[
              '--input=${tinySvgFile.path}',
              '--output=$outPath',
              '--optimize=size',
            ],
            buildMode: mode,
          );
          expect(res.exitCode, equals(0), reason: '${res.stderr}');
          expect((res.stdout as String).trim(), isEmpty);
          expect((res.stderr as String).trim(), isEmpty);

          final Uint8List bytes = File(outPath).readAsBytesSync();
          // VANIM magic header: kVanimMagicNumber (little-endian)
          expect(
            ByteData.sublistView(bytes).getUint32(0, Endian.little),
            equals(kVanimMagicNumber),
          );
          final VectorAnimationData decoded =
              const VectorAnimationsCodec().decode(bytes);
          expect(decoded.width, equals(128.0));
          expect(decoded.height, equals(128.0));
        }
      },
    );

    test(
      'supports --output-format=flutter_gpu, flutter-gpu, and vgpu with source extension output',
      () {
        for (final String fmt in const <String>[
          'flutter_gpu',
          'flutter-gpu',
          'vgpu'
        ]) {
          final String outPath = '${tmpDir.path}/transformer_$fmt/tiny.svg';
          final ProcessResult res = runAsTransformer(<String>[
            '--input=${tinySvgFile.path}',
            '--output=$outPath',
            '--output-format=$fmt',
          ]);
          expect(res.exitCode, equals(0), reason: '${res.stderr}');
          expect((res.stdout as String).trim(), isEmpty);
          expect((res.stderr as String).trim(), isEmpty);

          final Uint8List bytes = File(outPath).readAsBytesSync();
          expect(
            ByteData.sublistView(bytes).getUint32(0, Endian.big),
            equals(kVgpuMagicNumber),
          );
          final VgpuData decoded = VgpuCodec.decode(bytes);
          expect(decoded.width, equals(128.0));
          expect(decoded.height, equals(128.0));
        }
      },
    );

    test(
      'forwards dotLottie --animation-id and --theme-id args under asset transformer invocation',
      () {
        final String outPath = '${tmpDir.path}/transformer_dl/multi.lottie';
        final ProcessResult res = runAsTransformer(<String>[
          '--input=${dotLottieFile.path}',
          '--output=$outPath',
          '--animation-id=second',
          '--theme-id=dark',
        ]);
        expect(res.exitCode, equals(0), reason: '${res.stderr}');
        expect((res.stdout as String).trim(), isEmpty);
        final VectorAnimationData decoded = const VectorAnimationsCodec()
            .decode(File(outPath).readAsBytesSync());
        expect(decoded.width, equals(240.0));
        expect(decoded.height, equals(180.0));
        expect(decoded.paints.first.color, equals(0xFF00FF00));
      },
    );

    test(
      'corrupt asset under asset transformer invocation exits non-zero with stderr diagnostic and writes no output',
      () {
        final File corrupt = File('${tmpDir.path}/bad_transformer.svg')
          ..writeAsStringSync('<svg><path');
        final String outPath = '${tmpDir.path}/transformer_fail/bad.svg';
        final ProcessResult res = runAsTransformer(<String>[
          '--input=${corrupt.path}',
          '--output=$outPath',
        ]);
        expect(res.exitCode, isNot(equals(0)));
        expect((res.stderr as String).trim(), isNotEmpty);
        expect(File(outPath).existsSync(), isFalse);
      },
    );
  });

  group(
    'CLI real-fixture flags (--strip-audio, --artboard, --prune-unused-artboards)',
    () {
      const VectorAnimationsCodec codec = VectorAnimationsCodec();

      test('--strip-audio removes audioAssets and audioCues and shrinks output',
          () {
        final File svgaFixture = File(
          _repoPath(
            'vector_animations/examples/gallery/assets/svga_audio_biling.svga',
          ),
        );
        expect(
          svgaFixture.existsSync(),
          isTrue,
          reason: 'Expected SVGA audio fixture at ${svgaFixture.path}',
        );

        final String withAudioOut = '${tmpDir.path}/svga_with_audio.vanim';
        final String strippedOut = '${tmpDir.path}/svga_stripped_audio.vanim';

        final ProcessResult withAudioRes = runCli(<String>[
          '-i',
          svgaFixture.path,
          '-o',
          withAudioOut,
        ]);
        expect(
          withAudioRes.exitCode,
          equals(0),
          reason: '${withAudioRes.stderr}',
        );

        final ProcessResult strippedRes = runCli(<String>[
          '-i',
          svgaFixture.path,
          '-o',
          strippedOut,
          '--strip-audio',
        ]);
        expect(
          strippedRes.exitCode,
          equals(0),
          reason: '${strippedRes.stderr}',
        );

        final Uint8List withAudioBytes = File(withAudioOut).readAsBytesSync();
        final Uint8List strippedBytes = File(strippedOut).readAsBytesSync();
        final VectorAnimationData withAudio = codec.decode(withAudioBytes);
        final VectorAnimationData stripped = codec.decode(strippedBytes);

        expect(withAudio.audioAssets, isNotEmpty);
        expect(withAudio.audioCues, isNotEmpty);
        expect(stripped.audioAssets, isEmpty);
        expect(stripped.audioCues, isEmpty);
        expect(strippedBytes.length, lessThan(withAudioBytes.length));
      });

      test(
          '--artboard selects a secondary Rive artboard and rejects unknown names',
          () {
        final File vehiclesFixture = File(
          _repoPath('vector_animations/examples/gallery/assets/vehicles.riv'),
        );
        expect(
          vehiclesFixture.existsSync(),
          isTrue,
          reason: 'Expected multi-artboard Rive fixture at '
              '${vehiclesFixture.path}',
        );

        final ProcessResult listRes = runCli(<String>[
          '-i',
          vehiclesFixture.path,
          '--list-animations',
        ]);
        expect(listRes.exitCode, equals(0), reason: '${listRes.stderr}');
        final String listOut = listRes.stdout as String;
        expect(listOut, contains('Truck'));
        expect(listOut, contains('Jeep'));

        final String jeepOut = '${tmpDir.path}/vehicles_jeep.vanim';
        final ProcessResult jeepRes = runCli(<String>[
          '-i',
          vehiclesFixture.path,
          '-o',
          jeepOut,
          '--artboard=Jeep',
        ]);
        expect(jeepRes.exitCode, equals(0), reason: '${jeepRes.stderr}');

        final VectorAnimationData jeepData =
            codec.decode(File(jeepOut).readAsBytesSync());
        expect(jeepData.width, equals(1000.0));
        expect(jeepData.height, equals(1000.0));
        expect(jeepData.compositions, hasLength(1));
        expect(
          jeepData.compositions.first.nameId,
          isNot(equals(kNoResourceId)),
        );
        expect(
          jeepData.strings[jeepData.compositions.first.nameId],
          equals('Jeep'),
        );

        final String missingOut = '${tmpDir.path}/vehicles_nonexistent.vanim';
        final ProcessResult badRes = runCli(<String>[
          '-i',
          vehiclesFixture.path,
          '-o',
          missingOut,
          '--artboard=__nonexistent__',
        ]);
        expect(badRes.exitCode, isNot(equals(0)));
        final String err = badRes.stderr as String;
        expect(err, contains('Error'));
        expect(err, contains('__nonexistent__'));
        expect(err, isNot(contains('#0 ')));
        expect(File(missingOut).existsSync(), isFalse);
      });

      test(
          '--prune-unused-artboards reduces compositions and byte size vs --no-prune-unused-artboards',
          () {
        final File vehiclesFixture = File(
          _repoPath('vector_animations/examples/gallery/assets/vehicles.riv'),
        );
        expect(
          vehiclesFixture.existsSync(),
          isTrue,
          reason: 'Expected multi-artboard Rive fixture at '
              '${vehiclesFixture.path}',
        );

        final String unprunedOut = '${tmpDir.path}/vehicles_unpruned.vanim';
        final String prunedOut = '${tmpDir.path}/vehicles_pruned.vanim';

        final ProcessResult unprunedRes = runCli(<String>[
          '-i',
          vehiclesFixture.path,
          '-o',
          unprunedOut,
          '-O',
          'balanced',
          '--no-prune-unused-artboards',
        ]);
        expect(
          unprunedRes.exitCode,
          equals(0),
          reason: '${unprunedRes.stderr}',
        );

        final ProcessResult prunedRes = runCli(<String>[
          '-i',
          vehiclesFixture.path,
          '-o',
          prunedOut,
          '-O',
          'balanced',
          '--prune-unused-artboards',
        ]);
        expect(prunedRes.exitCode, equals(0), reason: '${prunedRes.stderr}');

        final Uint8List unprunedBytes = File(unprunedOut).readAsBytesSync();
        final Uint8List prunedBytes = File(prunedOut).readAsBytesSync();
        final VectorAnimationData unpruned = codec.decode(unprunedBytes);
        final VectorAnimationData pruned = codec.decode(prunedBytes);

        expect(unpruned.compositions.length, greaterThan(1));
        expect(
            pruned.compositions.length, lessThan(unpruned.compositions.length));
        expect(pruned.compositions, hasLength(1));
        expect(prunedBytes.length, lessThan(unprunedBytes.length));
      });
    },
  );
}
