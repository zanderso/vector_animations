// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:test/test.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';

String _curvedSvg() => '''
<svg xmlns="http://www.w3.org/2000/svg" width="400" height="400">
  <path d="M 40,200 C 40,60 160,20 200,200 C 240,380 360,340 360,200 C 360,60 240,20 200,200 C 160,380 40,340 40,200 Z"
        fill="#3a86ff" stroke="#111111" stroke-width="4"/>
  <circle cx="200" cy="200" r="140" fill="none" stroke="#ff006e" stroke-width="6"/>
</svg>
''';

String _lottieWithEmbeddedImage({
  int naturalW = 256,
  int naturalH = 256,
  double scalePct = 25.0,
}) {
  final img.Image im = img.Image(
    width: naturalW,
    height: naturalH,
    numChannels: 4,
  );
  final math.Random rng = math.Random(99);
  for (int y = 0; y < naturalH; y++) {
    for (int x = 0; x < naturalW; x++) {
      final int noise = rng.nextInt(21) - 10;
      im.setPixelRgba(
        x,
        y,
        (x + noise).clamp(0, 255),
        (y + noise).clamp(0, 255),
        ((x + y) ~/ 2 + noise).clamp(0, 255),
        255,
      );
    }
  }
  final String b64 = base64Encode(img.encodePng(im));
  return jsonEncode(<String, Object?>{
    'v': '5.7.4',
    'fr': 30,
    'ip': 0,
    'op': 30,
    'w': naturalW,
    'h': naturalH,
    'nm': 'img_comp',
    'assets': <Object?>[
      <String, Object?>{
        'id': 'img_0',
        'w': naturalW,
        'h': naturalH,
        'u': '',
        'p': 'data:image/png;base64,$b64',
        'e': 1,
      },
    ],
    'layers': <Object?>[
      <String, Object?>{
        'ty': 2,
        'nm': 'photo',
        'refId': 'img_0',
        'ip': 0,
        'op': 30,
        'st': 0,
        'ks': <String, Object?>{
          'o': <String, Object?>{'a': 0, 'k': 100},
          'r': <String, Object?>{'a': 0, 'k': 0},
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0, 0],
          },
          'a': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[scalePct, scalePct, 100],
          },
        },
      },
    ],
  });
}

void main() {
  late Directory tmpDir;
  late File curvedSvgFile;
  late File imageLottieFile;

  ProcessResult runCli(List<String> args) => Process.runSync(
        Platform.resolvedExecutable,
        <String>['run', 'bin/vector_animations_compiler.dart', ...args],
      );

  setUpAll(() {
    tmpDir = Directory.systemTemp.createTempSync('vanim_cli_wave2_test_');
    curvedSvgFile = File('${tmpDir.path}/curved.svg')
      ..writeAsStringSync(_curvedSvg());
    imageLottieFile = File('${tmpDir.path}/image.json')
      ..writeAsStringSync(_lottieWithEmbeddedImage());
  });

  tearDownAll(() {
    if (tmpDir.existsSync()) {
      tmpDir.deleteSync(recursive: true);
    }
  });

  group('Wave 2 CLI flags validation & help', () {
    test('--help documents all Wave 2 flags and opus audio format', () {
      final ProcessResult res = runCli(<String>['--help']);
      expect(res.exitCode, equals(0));
      final String out = res.stdout as String;
      expect(out, contains('--flatten-tolerance'));
      expect(out, contains('--font-subset-charset'));
      expect(out, contains('--max-image-dim'));
      expect(out, contains('--max-image-scale'));
      expect(out, contains('opus'));
    });

    test('invalid Wave 2 flag values exit 64 with stderr diagnostics', () {
      for (final List<String> badArgs in <List<String>>[
        <String>['-i', curvedSvgFile.path, '--flatten-tolerance=0'],
        <String>['-i', curvedSvgFile.path, '--flatten-tolerance=-0.2'],
        <String>['-i', curvedSvgFile.path, '--flatten-tolerance=101'],
        <String>['-i', curvedSvgFile.path, '--flatten-tolerance=abc'],
        <String>['-i', curvedSvgFile.path, '--max-image-dim=4'],
        <String>['-i', curvedSvgFile.path, '--max-image-dim=15'],
        <String>['-i', curvedSvgFile.path, '--max-image-dim=nope'],
        <String>['-i', curvedSvgFile.path, '--max-image-scale=-1'],
        <String>['-i', curvedSvgFile.path, '--max-image-scale=0'],
        <String>['-i', curvedSvgFile.path, '--max-image-scale=nan'],
        <String>['-i', curvedSvgFile.path, '--font-subset-charset='],
      ]) {
        final ProcessResult res = runCli(badArgs);
        expect(
          res.exitCode,
          equals(64),
          reason: 'Expected exit 64 for $badArgs (stderr: ${res.stderr})',
        );
        expect((res.stderr as String).trim(), isNotEmpty);
      }
    });
  });

  group('Wave 2 CLI flags end-to-end execution', () {
    test('--flatten-tolerance tunes Flutter GPU tessellation & works with auto',
        () {
      final String fineOut = '${tmpDir.path}/fine.vgpu';
      final String coarseOut = '${tmpDir.path}/coarse.vgpu';
      final String autoOut = '${tmpDir.path}/auto_out';

      final ProcessResult fineRes = runCli(<String>[
        '-i',
        curvedSvgFile.path,
        '-o',
        fineOut,
        '-f',
        'vgpu',
        '--flatten-tolerance=0.05',
        '--stats',
      ]);
      expect(fineRes.exitCode, equals(0), reason: '${fineRes.stderr}');

      final ProcessResult coarseRes = runCli(<String>[
        '-i',
        curvedSvgFile.path,
        '-o',
        coarseOut,
        '-f',
        'vgpu',
        '--flatten-tolerance=0.35',
        '--stats',
      ]);
      expect(coarseRes.exitCode, equals(0), reason: '${coarseRes.stderr}');

      expect(
        File(coarseOut).lengthSync(),
        lessThan(File(fineOut).lengthSync()),
      );

      final ProcessResult autoRes = runCli(<String>[
        '-i',
        curvedSvgFile.path,
        '-o',
        autoOut,
        '-f',
        'auto',
        '--flatten-tolerance=0.35',
      ]);
      expect(autoRes.exitCode, equals(0), reason: '${autoRes.stderr}');
      expect(File(autoOut).existsSync(), isTrue);
    });

    test('--max-image-dim and --max-image-scale downscale embedded images', () {
      const VectorAnimationsCodec codec = VectorAnimationsCodec();
      final String dimOut = '${tmpDir.path}/dim64.vanim';
      final String scaleOut = '${tmpDir.path}/scale1.vanim';

      final ProcessResult dimRes = runCli(<String>[
        '-i',
        imageLottieFile.path,
        '-o',
        dimOut,
        '--image-format=png',
        '--max-image-dim=64',
      ]);
      expect(dimRes.exitCode, equals(0), reason: '${dimRes.stderr}');
      final VectorAnimationData dimData = codec.decode(
        Uint8List.fromList(File(dimOut).readAsBytesSync()),
      );
      expect(dimData.images.single.width, equals(64));
      expect(dimData.images.single.height, equals(64));

      final ProcessResult scaleRes = runCli(<String>[
        '-i',
        imageLottieFile.path,
        '-o',
        scaleOut,
        '--image-format=png',
        '--max-image-scale=1.0',
      ]);
      expect(scaleRes.exitCode, equals(0), reason: '${scaleRes.stderr}');
      final VectorAnimationData scaleData = codec.decode(
        Uint8List.fromList(File(scaleOut).readAsBytesSync()),
      );
      // Drawn at 25% of 256x256 -> 64x64 at scale 1.0.
      expect(scaleData.images.single.width, equals(64));
      expect(scaleData.images.single.height, equals(64));
    });

    test('--font-subset-charset and --audio-format=opus compile cleanly', () {
      for (final String charset in <String>['ascii', 'latin1', '0123456789%']) {
        final String outPath = '${tmpDir.path}/cs_${charset.length}.vanim';
        final ProcessResult res = runCli(<String>[
          '-i',
          curvedSvgFile.path,
          '-o',
          outPath,
          '--font-subset-charset=$charset',
          '--audio-format=opus',
          '--audio-bitrate=48',
        ]);
        expect(res.exitCode, equals(0), reason: '${res.stderr}');
        expect(File(outPath).existsSync(), isTrue);
      }
    });
  });
}
