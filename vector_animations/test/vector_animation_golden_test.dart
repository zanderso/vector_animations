// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

/// Cross-platform golden comparator that tolerates minor rasterization and
/// anti-aliasing deltas between Impeller Metal (macOS) and Impeller Vulkan
/// SwiftShader (Linux) while still failing on dimension mismatches or real
/// rendering regressions.
final class _RmsToleranceGoldenComparator extends LocalFileComparator {
  _RmsToleranceGoldenComparator(super.testFile, {required this.maxRms});

  final double maxRms;

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final List<int> goldenBytes = await getGoldenBytes(golden);
    final ComparisonResult result = await GoldenFileComparator.compareLists(
      imageBytes,
      goldenBytes,
    );
    if (result.passed) {
      result.dispose();
      return true;
    }

    final ({int width, int height, Uint8List rgba}) actual =
        await _decodePngRgba(imageBytes);
    final ({int width, int height, Uint8List rgba}) expected =
        await _decodePngRgba(
      goldenBytes is Uint8List ? goldenBytes : Uint8List.fromList(goldenBytes),
    );

    if (actual.width == expected.width && actual.height == expected.height) {
      final double rms = _rgbaRms(expected.rgba, actual.rgba);
      if (rms <= maxRms) {
        result.dispose();
        return true;
      }
      final String error = await generateFailureOutput(result, golden, basedir);
      result.dispose();
      throw FlutterError(
        '$error\nPer-channel RGBA RMS delta ${rms.toStringAsFixed(5)} '
        'exceeds tolerance ${maxRms.toStringAsFixed(5)}.',
      );
    }

    final String error = await generateFailureOutput(result, golden, basedir);
    result.dispose();
    throw FlutterError(error);
  }

  static Future<({int width, int height, Uint8List rgba})> _decodePngRgba(
    Uint8List pngBytes,
  ) async {
    final ui.Codec codec = await ui.instantiateImageCodec(pngBytes);
    final ui.FrameInfo frame = await codec.getNextFrame();
    final ui.Image image = frame.image;
    final ByteData? bd =
        await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final int width = image.width;
    final int height = image.height;
    image.dispose();
    codec.dispose();
    return (width: width, height: height, rgba: bd!.buffer.asUint8List());
  }

  static double _rgbaRms(Uint8List expected, Uint8List actual) {
    final int n = math.min(expected.length, actual.length);
    if (n == 0) return 0.0;
    double sumSq = 0.0;
    for (int i = 0; i < n; i++) {
      final double d = (expected[i] - actual[i]) / 255.0;
      sumSq += d * d;
    }
    return math.sqrt(sumSq / n);
  }
}

Uint8List _goldenSvgBytes() {
  const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 240" width="240" height="240">
  <defs>
    <linearGradient id="sky" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#0D47A1"/>
      <stop offset="100%" stop-color="#7B1FA2"/>
    </linearGradient>
    <path id="arc" d="M 40 160 C 40 40 200 40 200 160"/>
  </defs>
  <rect x="12" y="12" width="216" height="216" rx="28" fill="url(#sky)"/>
  <circle cx="0" cy="0" r="22" fill="#FFCA28">
    <animateMotion dur="2s" rotate="auto">
      <mpath href="#arc"/>
    </animateMotion>
  </circle>
  <path d="M 60 190 L 120 130 L 180 190 Z" fill="#26A69A">
    <animate attributeName="d" values="M 60 190 L 120 130 L 180 190 Z;M 50 200 L 120 95 L 190 200 Z" dur="2s"/>
    <animate attributeName="fill" values="#26A69A;#FF7043" dur="2s"/>
  </path>
</svg>
''';
  return const VectorAnimationCompiler()
      .compileSvg(svg, goal: OptimizationGoal.balanced)
      .bytes;
}

Uint8List _goldenSvgCssPathMorphBytes() {
  const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 240" width="240" height="240">
  <defs>
    <linearGradient id="bg" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#1A237E"/>
      <stop offset="100%" stop-color="#006064"/>
    </linearGradient>
  </defs>
  <style>
    @keyframes blobMorph {
      0% {
        d: path('M 120 32 C 168 32 204 72 204 120 C 204 168 168 208 120 208 C 72 208 36 168 36 120 C 36 72 72 32 120 32 Z');
      }
      50% {
        d: path('M 120 56 C 176 20 220 84 188 132 C 164 168 184 212 120 184 C 56 212 76 168 52 132 C 20 84 64 20 120 56 Z');
      }
      100% {
        d: path('M 120 32 C 168 32 204 72 204 120 C 204 168 168 208 120 208 C 72 208 36 168 36 120 C 36 72 72 32 120 32 Z');
      }
    }
    .morph-blob {
      animation: blobMorph 2s linear 1 both;
    }
  </style>
  <rect x="12" y="12" width="216" height="216" rx="28" fill="url(#bg)"/>
  <path class="morph-blob"
        d="M 120 32 C 168 32 204 72 204 120 C 204 168 168 208 120 208 C 72 208 36 168 36 120 C 36 72 72 32 120 32 Z"
        fill="#FF7043" stroke="#FFF8E1" stroke-width="6" stroke-linejoin="round"/>
</svg>
''';
  return const VectorAnimationCompiler()
      .compileSvg(svg, goal: OptimizationGoal.balanced)
      .bytes;
}

Uint8List _goldenLottieBytes() {
  final Map<String, Object?> lottie = <String, Object?>{
    'v': '5.9.0',
    'fr': 60,
    'ip': 0,
    'op': 120,
    'w': 240,
    'h': 240,
    'nm': 'TrimBadge',
    'assets': <Object?>[],
    'layers': <Object?>[
      <String, Object?>{
        'ty': 4,
        'ind': 1,
        'ip': 0,
        'op': 120,
        'ks': <String, Object?>{
          'o': <String, Object?>{'a': 0, 'k': 100},
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[120, 120]
          },
          'a': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0]
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[100, 100]
          },
          'r': <String, Object?>{
            'a': 1,
            'k': <Object?>[
              <String, Object?>{
                't': 0,
                's': <double>[0]
              },
              <String, Object?>{
                't': 120,
                's': <double>[180]
              },
            ],
          },
        },
        'shapes': <Object?>[
          <String, Object?>{
            'ty': 'el',
            'p': <String, Object?>{
              'a': 0,
              'k': <double>[0, 0]
            },
            's': <String, Object?>{
              'a': 0,
              'k': <double>[170, 170]
            },
          },
          <String, Object?>{
            'ty': 'tm',
            's': <String, Object?>{'a': 0, 'k': 0},
            'e': <String, Object?>{
              'a': 1,
              'k': <Object?>[
                <String, Object?>{
                  't': 0,
                  's': <double>[25]
                },
                <String, Object?>{
                  't': 60,
                  's': <double>[90]
                },
                <String, Object?>{
                  't': 120,
                  's': <double>[25]
                },
              ],
            },
            'o': <String, Object?>{'a': 0, 'k': 0},
          },
          <String, Object?>{
            'ty': 'st',
            'c': <String, Object?>{
              'a': 0,
              'k': <double>[0.0, 0.85, 0.95, 1.0]
            },
            'o': <String, Object?>{'a': 0, 'k': 100},
            'w': <String, Object?>{'a': 0, 'k': 14},
            'lc': 2,
          },
        ],
      },
      <String, Object?>{
        'ty': 4,
        'ind': 2,
        'ip': 0,
        'op': 120,
        'ks': <String, Object?>{
          'o': <String, Object?>{'a': 0, 'k': 100},
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[120, 120]
          },
          'a': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0]
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[100, 100]
          },
          'r': <String, Object?>{'a': 0, 'k': 0},
        },
        'shapes': <Object?>[
          <String, Object?>{
            'ty': 'sr',
            'sy': 1,
            'pt': <String, Object?>{'a': 0, 'k': 5},
            'p': <String, Object?>{
              'a': 0,
              'k': <double>[0, 0]
            },
            'or': <String, Object?>{'a': 0, 'k': 56},
            'ir': <String, Object?>{'a': 0, 'k': 26},
            'r': <String, Object?>{'a': 0, 'k': 0},
          },
          <String, Object?>{
            'ty': 'fl',
            'c': <String, Object?>{
              'a': 0,
              'k': <double>[1.0, 0.78, 0.0, 1.0]
            },
            'o': <String, Object?>{'a': 0, 'k': 100},
          },
        ],
      },
    ],
  };
  return const VectorAnimationCompiler()
      .compileLottieJson(jsonEncode(lottie), goal: OptimizationGoal.speed)
      .bytes;
}

Uint8List _goldenRiveBytes() {
  final RiveBinaryWriter w = RiveBinaryWriter();
  final int ab = w.addObject(RiveTypeKey.artboard, <int, Object>{
    RivePropKey.name: 'RiveStar',
    RivePropKey.width: 240.0,
    RivePropKey.height: 240.0,
  });
  // In Rive v7, child 0 is front-most and later siblings are drawn behind.
  final int star = w.addObject(RiveTypeKey.shape, <int, Object>{
    RivePropKey.parentId: ab,
    RivePropKey.x: 120.0,
    RivePropKey.y: 120.0,
  });
  w.addObject(RiveTypeKey.star, <int, Object>{
    RivePropKey.parentId: star,
    RivePropKey.polygonPoints: 6,
    RivePropKey.width: 130.0,
    RivePropKey.height: 130.0,
    RivePropKey.starInnerRadius: 0.45,
  });
  final int stFill =
      w.addObject(RiveTypeKey.fill, <int, Object>{RivePropKey.parentId: star});
  final int stCol = w.addObject(RiveTypeKey.solidColor, <int, Object>{
    RivePropKey.parentId: stFill,
    RivePropKey.colorValue: const RiveColor(0xFFFF4081),
  });

  final int bg = w.addObject(RiveTypeKey.shape, <int, Object>{
    RivePropKey.parentId: ab,
    RivePropKey.x: 120.0,
    RivePropKey.y: 120.0,
  });
  w.addObject(RiveTypeKey.rectangle, <int, Object>{
    RivePropKey.parentId: bg,
    RivePropKey.width: 200.0,
    RivePropKey.height: 200.0,
    RivePropKey.cornerRadius: 36.0,
  });
  final int bgFill =
      w.addObject(RiveTypeKey.fill, <int, Object>{RivePropKey.parentId: bg});
  w.addObject(RiveTypeKey.solidColor, <int, Object>{
    RivePropKey.parentId: bgFill,
    RivePropKey.colorValue: const RiveColor(0xFF1A237E),
  });

  w.addObject(RiveTypeKey.linearAnimation, <int, Object>{
    RivePropKey.name: 'Pulse',
    RivePropKey.animFps: 60,
    RivePropKey.animDuration: 60,
    RivePropKey.animLoop: 1,
  });
  w.addObject(
      RiveTypeKey.keyedObject, <int, Object>{RivePropKey.keyedObjectId: star});
  w.addObject(RiveTypeKey.keyedProperty,
      <int, Object>{RivePropKey.keyedPropertyKey: RivePropKey.rotation});
  w.addObject(RiveTypeKey.keyFrameDouble, <int, Object>{
    RivePropKey.kfFrame: 0,
    RivePropKey.kfInterpolationType: 1,
    RivePropKey.kfDoubleValue: 0.0,
  });
  w.addObject(RiveTypeKey.keyFrameDouble, <int, Object>{
    RivePropKey.kfFrame: 60,
    RivePropKey.kfInterpolationType: 1,
    RivePropKey.kfDoubleValue: math.pi / 2,
  });
  w.addObject(
      RiveTypeKey.keyedObject, <int, Object>{RivePropKey.keyedObjectId: stCol});
  w.addObject(RiveTypeKey.keyedProperty,
      <int, Object>{RivePropKey.keyedPropertyKey: RivePropKey.colorValue});
  w.addObject(RiveTypeKey.keyFrameColor, <int, Object>{
    RivePropKey.kfFrame: 0,
    RivePropKey.kfInterpolationType: 1,
    RivePropKey.kfColorValue: const RiveColor(0xFFFF4081),
  });
  w.addObject(RiveTypeKey.keyFrameColor, <int, Object>{
    RivePropKey.kfFrame: 60,
    RivePropKey.kfInterpolationType: 1,
    RivePropKey.kfColorValue: const RiveColor(0xFF00E5FF),
  });

  return const VectorAnimationCompiler().compileRive(w.toBytes()).bytes;
}

Uint8List _goldenSvgaBytes() {
  final List<SvgaFrameSpec> frames = List<SvgaFrameSpec>.generate(20, (int i) {
    final double t = i / 19.0;
    return SvgaFrameSpec(
      alpha: 0.4 + 0.6 * t,
      width: 240,
      height: 240,
      tx: 30.0 + 100.0 * t,
      ty: 60.0,
      shapes: i == 0
          ? const <SvgaShapeSpec>[
              SvgaShapeSpec(
                type: 1,
                x: 0,
                y: 0,
                w: 80,
                h: 80,
                cornerRadius: 16,
                fillArgb: 0xFFFF6D00,
                strokeArgb: 0xFFFFFFFF,
                strokeWidth: 6.0,
              ),
            ]
          : const <SvgaShapeSpec>[],
    );
  });
  final Uint8List svga = SvgaBinaryWriter.encodeMovie(
    width: 240,
    height: 240,
    fps: 20,
    frames: 20,
    sprites: <SvgaSpriteSpec>[
      SvgaSpriteSpec(imageKey: 'badge', frames: frames)
    ],
  );
  return const VectorAnimationCompiler()
      .compileSvga(svga, goal: OptimizationGoal.size)
      .bytes;
}

Uint8List _goldenSvgUseCompositionsBytes() {
  const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 240" width="240" height="240">
  <defs>
    <g id="petal">
      <path d="M 0 6 C -14 -4 -18 -20 0 -32 C 18 -20 14 -4 0 6 Z" stroke="#FFFFFF" stroke-width="1.5"/>
      <path d="M 0 2 L 0 -22 M -5 -12 L 0 -17 L 5 -12" fill="none" stroke="currentColor" stroke-width="1.5" opacity="0.85"/>
    </g>
    <g id="blossom">
      <use href="#petal" transform="rotate(0) translate(0 -12)"/>
      <use href="#petal" transform="rotate(72) translate(0 -12)"/>
      <use href="#petal" transform="rotate(144) translate(0 -12)"/>
      <use href="#petal" transform="rotate(216) translate(0 -12)"/>
      <use href="#petal" transform="rotate(288) translate(0 -12)"/>
      <circle cx="0" cy="0" r="8" fill="#FBBF24" stroke="#92400E" stroke-width="1.5"/>
    </g>
  </defs>
  <rect x="8" y="8" width="224" height="224" rx="24" fill="#1E1B4B"/>
  <use href="#blossom" transform="translate(74 76) scale(1.05)" fill="#C084FC" color="#F3E8FF"/>
  <use href="#blossom" transform="translate(120 120) rotate(18) scale(0.55)" fill="#C084FC" color="#F3E8FF"/>
  <use href="#blossom" transform="translate(166 164) rotate(24) scale(0.95)" fill="#F472B6" color="#FCE7F3"/>
  <use href="#petal" transform="translate(178 72) rotate(-30) scale(1.0)" fill="#38BDF8" color="#E0F2FE"/>
  <use href="#petal" transform="translate(64 176) rotate(35) scale(1.0)" fill="#34D399" color="#D1FAE5"/>
</svg>
''';
  return const VectorAnimationCompiler()
      .compileSvg(svg, goal: OptimizationGoal.balanced)
      .bytes;
}

Future<void> _pumpAndVerifyGolden(
  WidgetTester tester, {
  required Uint8List bytes,
  required double progress,
  required String goldenFile,
}) async {
  final VectorAnimationController controller =
      VectorAnimationController(autoPlay: false);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      home: ColoredBox(
        color: const Color(0xFF121212),
        child: Center(
          child: RepaintBoundary(
            key: const Key('golden_target'),
            child: VectorAnimation.memory(
              bytes,
              controller: controller,
              width: 240,
              height: 240,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  controller.seek(progress);
  await tester.pump();

  await expectLater(
    find.byKey(const Key('golden_target')),
    matchesGoldenFile('goldens/$goldenFile'),
  );
  controller.dispose();
}

void main() {
  final GoldenFileComparator previousComparator = goldenFileComparator;
  setUpAll(() {
    if (previousComparator is LocalFileComparator) {
      goldenFileComparator = _RmsToleranceGoldenComparator(
        previousComparator.basedir.resolve('vector_animation_golden_test.dart'),
        maxRms: 0.015,
      );
    }
  });
  tearDownAll(() {
    goldenFileComparator = previousComparator;
  });

  group('Screenshot-based golden tests across all 4 formats', () {
    testWidgets('Animated SVG SMIL renders accurately at t=0.0 and t=0.5',
        (WidgetTester tester) async {
      final Uint8List bytes = _goldenSvgBytes();
      await _pumpAndVerifyGolden(tester,
          bytes: bytes, progress: 0.0, goldenFile: 'svg_t0.png');
      await _pumpAndVerifyGolden(tester,
          bytes: bytes, progress: 0.5, goldenFile: 'svg_t50.png');
    });

    testWidgets(
        'Lottie trim path & polystar renders accurately at t=0.0 and t=0.5',
        (WidgetTester tester) async {
      final Uint8List bytes = _goldenLottieBytes();
      await _pumpAndVerifyGolden(tester,
          bytes: bytes, progress: 0.0, goldenFile: 'lottie_t0.png');
      await _pumpAndVerifyGolden(tester,
          bytes: bytes, progress: 0.5, goldenFile: 'lottie_t50.png');
    });

    testWidgets('Rive v7 animation renders accurately at t=0.0 and t=0.5',
        (WidgetTester tester) async {
      final Uint8List bytes = _goldenRiveBytes();
      await _pumpAndVerifyGolden(tester,
          bytes: bytes, progress: 0.0, goldenFile: 'rive_t0.png');
      await _pumpAndVerifyGolden(tester,
          bytes: bytes, progress: 0.5, goldenFile: 'rive_t50.png');
    });

    testWidgets('SVGA 2.0 animation renders accurately at t=0.0 and t=0.75',
        (WidgetTester tester) async {
      final Uint8List bytes = _goldenSvgaBytes();
      await _pumpAndVerifyGolden(tester,
          bytes: bytes, progress: 0.0, goldenFile: 'svga_t0.png');
      await _pumpAndVerifyGolden(tester,
          bytes: bytes, progress: 0.75, goldenFile: 'svga_t75.png');
    });

    testWidgets(
        'Animated SVG CSS d: path() morph renders accurately at t=0.0 and t=0.5',
        (WidgetTester tester) async {
      final Uint8List bytes = _goldenSvgCssPathMorphBytes();
      await _pumpAndVerifyGolden(tester,
          bytes: bytes, progress: 0.0, goldenFile: 'svg_css_path_morph_t0.png');
      await _pumpAndVerifyGolden(tester,
          bytes: bytes,
          progress: 0.5,
          goldenFile: 'svg_css_path_morph_t50.png');
    });

    testWidgets(
        'SVG text paint-order="stroke" renders stroke behind fill vs paint-order="fill"',
        (WidgetTester tester) async {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="240" height="240" viewBox="0 0 240 240">
  <rect width="240" height="240" fill="#121824"/>
  <text x="120" y="96" text-anchor="middle" font-size="38" font-weight="700"
        letter-spacing="10" fill="#FFFFFF" stroke="#45B4E2" stroke-width="16"
        stroke-linejoin="round" paint-order="fill">ABCD</text>
  <text x="120" y="182" text-anchor="middle" font-size="38" font-weight="700"
        letter-spacing="10" fill="#FFFFFF" stroke="#45B4E2" stroke-width="16"
        stroke-linejoin="round" paint-order="stroke">ABCD</text>
</svg>
''';
      final Uint8List bytes = const VectorAnimationCompiler()
          .compileSvg(svg, goal: OptimizationGoal.balanced)
          .bytes;
      await _pumpAndVerifyGolden(
        tester,
        bytes: bytes,
        progress: 0.0,
        goldenFile: 'svg_text_paint_order.png',
      );
    });

    testWidgets(
        'SVG nested <use> shared sub-compositions render unclipped with distinct inherited fills',
        (WidgetTester tester) async {
      final Uint8List bytes = _goldenSvgUseCompositionsBytes();
      await _pumpAndVerifyGolden(
        tester,
        bytes: bytes,
        progress: 0.0,
        goldenFile: 'svg_use_compositions.png',
      );
    });
  });
}
