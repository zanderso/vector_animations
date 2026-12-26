// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

Map<String, Object?> _staticProp(Object? val) => <String, Object?>{
      'a': 0,
      'k': val,
    };

Map<String, Object?> _linearScalar(
  double v0,
  double v1, {
  double t0 = 0,
  double t1 = 30,
}) =>
    <String, Object?>{
      'a': 1,
      'k': <Object?>[
        <String, Object?>{
          't': t0,
          's': <double>[v0],
          'o': <String, Object?>{'x': 0.5, 'y': 0.5},
          'i': <String, Object?>{'x': 0.5, 'y': 0.5},
        },
        <String, Object?>{
          't': t1,
          's': <double>[v1],
        },
      ],
    };

Map<String, Object?> _defaultKs({
  List<double> p = const <double>[0, 0],
}) =>
    <String, Object?>{
      'a': _staticProp(<double>[0, 0]),
      'p': _staticProp(p),
      's': _staticProp(<double>[100, 100]),
      'r': _staticProp(0),
      'o': _staticProp(100),
    };

Map<String, Object?> _squareBezier(double x, double y, double size) =>
    <String, Object?>{
      'c': true,
      'v': <Object?>[
        <double>[x, y],
        <double>[x + size, y],
        <double>[x + size, y + size],
        <double>[x, y + size],
      ],
      'i': List<Object?>.filled(4, <double>[0, 0]),
      'o': List<Object?>.filled(4, <double>[0, 0]),
    };

Map<String, Object?> _lineBezier(double x0, double y0, double x1, double y1) =>
    <String, Object?>{
      'c': false,
      'v': <Object?>[
        <double>[x0, y0],
        <double>[x1, y1],
      ],
      'i': <Object?>[
        <double>[0, 0],
        <double>[0, 0],
      ],
      'o': <Object?>[
        <double>[0, 0],
        <double>[0, 0],
      ],
    };

Future<ByteData> _renderLottieAtFrame(
  Map<String, Object?> lottie,
  double frame, {
  int width = 120,
  int height = 120,
}) async {
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  final CompilationResult res = compiler.compileBytes(
    Uint8List.fromList(utf8.encode(jsonEncode(lottie))),
    format: InputAnimationFormat.lottieJson,
    goal: OptimizationGoal.balanced,
  );
  final CompiledAnimation anim = await CompiledAnimation.fromBytes(res.bytes);
  final AnimationEvaluator evaluator = AnimationEvaluator(anim);
  final AnimationRenderer renderer = AnimationRenderer(
    animation: anim,
    evaluator: evaluator,
    enableStaticSubtreeCaching: false,
  );
  evaluator.evaluateClip(0, frame);
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  renderer.paint(canvas, currentFrame: frame);
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(width, height);
  final ByteData? rgba = await img.toByteData(
    format: ui.ImageByteFormat.rawRgba,
  );
  img.dispose();
  pic.dispose();
  renderer.dispose();
  anim.dispose();
  return rgba!;
}

(int r, int g, int b, int a) _pixelAt(ByteData rgba, int w, int x, int y) {
  final int i = (y * w + x) * 4;
  return (
    rgba.getUint8(i),
    rgba.getUint8(i + 1),
    rgba.getUint8(i + 2),
    rgba.getUint8(i + 3),
  );
}

int _countMatchingPixels(
  ByteData rgba,
  int w,
  int h,
  bool Function(int r, int g, int b, int a) pred, {
  int x0 = 0,
  int? x1,
  int y0 = 0,
  int? y1,
}) {
  final int maxX = x1 ?? w;
  final int maxY = y1 ?? h;
  int count = 0;
  for (int y = y0; y < maxY; y++) {
    for (int x = x0; x < maxX; x++) {
      final (int r, int g, int b, int a) = _pixelAt(rgba, w, x, y);
      if (pred(r, g, b, a)) count++;
    }
  }
  return count;
}

void main() {
  test(
    'Lottie glyph text range-selector opacity sweep reveals characters left-to-right',
    () async {
      final Map<String, Object?> lottie = <String, Object?>{
        'v': '5.7.4',
        'fr': 30,
        'ip': 0,
        'op': 30,
        'w': 120,
        'h': 120,
        'fonts': <String, Object?>{
          'list': <Object?>[
            <String, Object?>{
              'fName': 'BoxFont',
              'fFamily': 'BoxFont',
              'fStyle': 'Regular',
            },
          ],
        },
        'chars': <Object?>[
          <String, Object?>{
            'ch': 'A',
            'fFamily': 'BoxFont',
            'style': 'Regular',
            'size': 100,
            'w': 100,
            'data': <String, Object?>{
              'shapes': <Object?>[
                <String, Object?>{
                  'ty': 'sh',
                  'ks': _staticProp(_squareBezier(0, -80, 80)),
                },
              ],
            },
          },
          <String, Object?>{
            'ch': 'B',
            'fFamily': 'BoxFont',
            'style': 'Regular',
            'size': 100,
            'w': 100,
            'data': <String, Object?>{
              'shapes': <Object?>[
                <String, Object?>{
                  'ty': 'sh',
                  'ks': _staticProp(_squareBezier(0, -80, 80)),
                },
              ],
            },
          },
        ],
        'layers': <Object?>[
          <String, Object?>{
            'ty': 5,
            'ind': 1,
            'ks': _defaultKs(p: const <double>[10, 100]),
            'ip': 0,
            'op': 30,
            'st': 0,
            't': <String, Object?>{
              'd': <String, Object?>{
                'k': <Object?>[
                  <String, Object?>{
                    't': 0,
                    's': <String, Object?>{
                      't': 'AB',
                      'f': 'BoxFont',
                      's': 50,
                      'j': 0,
                      'fc': <double>[1, 0, 0, 1],
                    },
                  },
                ],
              },
              'a': <Object?>[
                <String, Object?>{
                  's': <String, Object?>{
                    's': _linearScalar(0, 100, t0: 0, t1: 30),
                    'e': _staticProp(100),
                    'r': 1,
                    'b': 1,
                    'sh': 1,
                    'sm': _staticProp(0),
                  },
                  'a': <String, Object?>{
                    'o': _staticProp(0),
                  },
                },
              ],
            },
          },
        ],
      };

      bool isRed(int r, int g, int b, int a) =>
          a > 200 && r > 200 && g < 30 && b < 30;

      // Frame 0: selector covers 0..100% -> both chars have opacity 0.
      final ByteData f0 = await _renderLottieAtFrame(lottie, 0);
      expect(_countMatchingPixels(f0, 120, 120, isRed), equals(0));

      // Frame 15: selector covers 50..100% -> left char A visible, right char B hidden.
      final ByteData f15 = await _renderLottieAtFrame(lottie, 15);
      expect(
        _countMatchingPixels(f15, 120, 120, isRed, x0: 0, x1: 55),
        greaterThan(500),
      );
      expect(
        _countMatchingPixels(f15, 120, 120, isRed, x0: 60, x1: 120),
        equals(0),
      );

      // Frame 30: selector empty (100..100%) -> both chars visible!
      final ByteData f30 = await _renderLottieAtFrame(lottie, 30);
      expect(
        _countMatchingPixels(f30, 120, 120, isRed, x0: 0, x1: 55),
        greaterThan(500),
      );
      expect(
        _countMatchingPixels(f30, 120, 120, isRed, x0: 60, x1: 120),
        greaterThan(500),
      );
    },
  );

  test(
    'Lottie system-font text animator sweeps fill color and opacity across runs',
    () async {
      final Map<String, Object?> lottie = <String, Object?>{
        'v': '5.7.4',
        'fr': 30,
        'ip': 0,
        'op': 30,
        'w': 120,
        'h': 120,
        'layers': <Object?>[
          <String, Object?>{
            'ty': 5,
            'ind': 1,
            'ks': _defaultKs(p: const <double>[10, 80]),
            'ip': 0,
            'op': 30,
            'st': 0,
            't': <String, Object?>{
              'd': <String, Object?>{
                'k': <Object?>[
                  <String, Object?>{
                    't': 0,
                    's': <String, Object?>{
                      't': 'HI',
                      'f': 'Roboto',
                      's': 48,
                      'j': 0,
                      'fc': <double>[1, 0, 0, 1],
                    },
                  },
                ],
              },
              'a': <Object?>[
                <String, Object?>{
                  's': <String, Object?>{
                    's': _linearScalar(0, 100, t0: 0, t1: 30),
                    'e': _staticProp(100),
                    'r': 1,
                    'b': 1,
                    'sh': 1,
                    'sm': _staticProp(0),
                  },
                  'a': <String, Object?>{
                    'fc': _staticProp(<double>[0, 0, 1, 1]),
                  },
                },
              ],
            },
          },
        ],
      };

      bool isRed(int r, int g, int b, int a) => a > 100 && r > 180 && b < 80;
      bool isBlue(int r, int g, int b, int a) => a > 100 && b > 180 && r < 80;

      // Frame 0: selector covers 0..100% -> text is blue.
      final ByteData f0 = await _renderLottieAtFrame(lottie, 0);
      expect(_countMatchingPixels(f0, 120, 120, isBlue), greaterThan(50));
      expect(_countMatchingPixels(f0, 120, 120, isRed), equals(0));

      // Frame 30: selector empty -> text returns to base red.
      final ByteData f30 = await _renderLottieAtFrame(lottie, 30);
      expect(_countMatchingPixels(f30, 120, 120, isRed), greaterThan(50));
      expect(_countMatchingPixels(f30, 120, 120, isBlue), equals(0));
    },
  );

  test(
    'Lottie ef Stroke (ty: 22) renders Paint Style 1 (On Original), 2 (On Transparent), and 3 (Reveal Original) with animated trim',
    () async {
      Map<String, Object?> buildStrokeLottie(int paintStyle) =>
          <String, Object?>{
            'v': '5.7.4',
            'fr': 30,
            'ip': 0,
            'op': 30,
            'w': 120,
            'h': 120,
            'layers': <Object?>[
              <String, Object?>{
                'ty': 1,
                'ind': 1,
                'sw': 120,
                'sh': 120,
                'sc': '#ff0000',
                'ks': _defaultKs(),
                'ip': 0,
                'op': 30,
                'st': 0,
                'masksProperties': <Object?>[
                  <String, Object?>{
                    'mode': 'n',
                    'pt': _staticProp(_lineBezier(20, 60, 100, 60)),
                  },
                ],
                'ef': <Object?>[
                  <String, Object?>{
                    'ty': 22,
                    'mn': 'ADBE Stroke',
                    'en': 1,
                    'ef': <Object?>[
                      <String, Object?>{'v': _staticProp(1)},
                      <String, Object?>{'v': _staticProp(0)},
                      <String, Object?>{'v': _staticProp(1)},
                      <String, Object?>{
                        'v': _staticProp(<double>[0, 1, 0, 1])
                      },
                      <String, Object?>{
                        'v': _staticProp(10)
                      }, // diameter = 20px
                      <String, Object?>{'v': _staticProp(100)},
                      <String, Object?>{'v': _staticProp(100)},
                      <String, Object?>{'v': _staticProp(0)},
                      <String, Object?>{
                        'v': _linearScalar(0, 100, t0: 0, t1: 30)
                      },
                      <String, Object?>{'v': _staticProp(15)},
                      <String, Object?>{'v': _staticProp(paintStyle)},
                    ],
                  },
                ],
              },
            ],
          };

      // Style 1 (On Original): red solid background + green stroke at (40, 60) at frame 15 (end=50% -> x=20..60).
      final ByteData s1Mid =
          await _renderLottieAtFrame(buildStrokeLottie(1), 15);
      final (int bgR, int bgG, _, int bgA) = _pixelAt(s1Mid, 120, 10, 10);
      expect(bgA, equals(255));
      expect(bgR, greaterThan(220));
      expect(bgG, lessThan(20));
      final (int stR, int stG, _, int stA) = _pixelAt(s1Mid, 120, 40, 60);
      expect(stA, equals(255));
      expect(stG, greaterThan(220));
      expect(stR, lessThan(20));
      // Beyond 50% trim (x=90, y=60) is still red background, not green stroke.
      final (int farR, int farG, _, _) = _pixelAt(s1Mid, 120, 90, 60);
      expect(farR, greaterThan(220));
      expect(farG, lessThan(20));

      // Style 2 (On Transparent): background transparent, green stroke on x=20..60 at frame 15.
      final ByteData s2Mid =
          await _renderLottieAtFrame(buildStrokeLottie(2), 15);
      expect(_pixelAt(s2Mid, 120, 10, 10).$4, equals(0));
      final (int s2R, int s2G, _, int s2A) = _pixelAt(s2Mid, 120, 40, 60);
      expect(s2A, equals(255));
      expect(s2G, greaterThan(220));
      expect(s2R, lessThan(20));
      expect(_pixelAt(s2Mid, 120, 90, 60).$4, equals(0));

      // Style 3 (Reveal Original Image): original RED solid revealed ONLY along the stroked path!
      final ByteData s3Mid =
          await _renderLottieAtFrame(buildStrokeLottie(3), 15);
      expect(_pixelAt(s3Mid, 120, 10, 10).$4, equals(0));
      final (int s3R, int s3G, _, int s3A) = _pixelAt(s3Mid, 120, 40, 60);
      expect(s3A, equals(255));
      expect(s3R, greaterThan(220)); // reveals ORIGINAL red, NOT stroke green!
      expect(s3G, lessThan(20));
      expect(_pixelAt(s3Mid, 120, 90, 60).$4, equals(0));

      // At frame 30 (end=100%), x=90, y=60 is now revealed as RED!
      final ByteData s3End =
          await _renderLottieAtFrame(buildStrokeLottie(3), 30);
      final (int endR, int endG, _, int endA) = _pixelAt(s3End, 120, 90, 60);
      expect(endA, equals(255));
      expect(endR, greaterThan(220));
      expect(endG, lessThan(20));
    },
  );
}
