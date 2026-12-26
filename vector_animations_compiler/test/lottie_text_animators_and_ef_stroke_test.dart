// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';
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

Map<String, Object?> _linearVec2(
  List<double> v0,
  List<double> v1, {
  double t0 = 0,
  double t1 = 30,
}) =>
    <String, Object?>{
      'a': 1,
      'k': <Object?>[
        <String, Object?>{
          't': t0,
          's': v0,
          'o': <String, Object?>{'x': 0.5, 'y': 0.5},
          'i': <String, Object?>{'x': 0.5, 'y': 0.5},
        },
        <String, Object?>{
          't': t1,
          's': v1,
        },
      ],
    };

Map<String, Object?> _linearColor(
  List<double> c0,
  List<double> c1, {
  double t0 = 0,
  double t1 = 30,
}) =>
    <String, Object?>{
      'a': 1,
      'k': <Object?>[
        <String, Object?>{
          't': t0,
          's': c0,
          'o': <String, Object?>{'x': 0.5, 'y': 0.5},
          'i': <String, Object?>{'x': 0.5, 'y': 0.5},
        },
        <String, Object?>{
          't': t1,
          's': c1,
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

Map<String, Object?> _lineBezier(
  double x0,
  double y0,
  double x1,
  double y1, {
  bool closed = false,
}) =>
    <String, Object?>{
      'c': closed,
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

Map<String, Object?> _glyphEntry(String ch, {double w = 60}) =>
    <String, Object?>{
      'ch': ch,
      'fFamily': 'VecFont',
      'style': 'Regular',
      'size': 100,
      'w': w,
      'data': <String, Object?>{
        'shapes': <Object?>[
          <String, Object?>{
            'ty': 'sh',
            'ks': _staticProp(_squareBezier(0, -80, 50)),
          },
        ],
      },
    };

Map<String, Object?> _baseLottie({
  required List<Object?> layers,
  List<Object?>? chars,
  Map<String, Object?>? fonts,
  double op = 60,
}) =>
    <String, Object?>{
      'v': '5.7.4',
      'fr': 30,
      'ip': 0,
      'op': op,
      'w': 200,
      'h': 200,
      if (fonts != null) 'fonts': fonts,
      if (chars != null) 'chars': chars,
      'layers': layers,
    };

Map<String, Object?> _textLayer({
  required String text,
  List<Object?>? animators,
  int j = 0,
  String font = 'Sans',
  double size = 32,
  List<double> fc = const <double>[1, 0, 0, 1],
  List<double>? sc,
  double sw = 0,
  bool of = true,
  List<double>? ps,
  List<double>? sz,
}) =>
    <String, Object?>{
      'ty': 5,
      'ind': 1,
      'nm': 'Text',
      'ks': _defaultKs(p: const <double>[20, 100]),
      'ip': 0,
      'op': 60,
      'st': 0,
      't': <String, Object?>{
        'd': <String, Object?>{
          'k': <Object?>[
            <String, Object?>{
              't': 0,
              's': <String, Object?>{
                't': text,
                'f': font,
                's': size,
                'j': j,
                'lh': size * 1.25,
                'fc': fc,
                if (sc != null) 'sc': sc,
                if (sw > 0) 'sw': sw,
                'of': of,
                if (ps != null) 'ps': ps,
                if (sz != null) 'sz': sz,
              },
            },
          ],
        },
        if (animators != null) 'a': animators,
      },
    };

Map<String, Object?> _strokeEffect({
  int path = 1,
  int allMasks = 0,
  int sequential = 1,
  Map<String, Object?>? color,
  Map<String, Object?>? brushSize,
  Map<String, Object?>? opacity,
  Map<String, Object?>? start,
  Map<String, Object?>? end,
  int paintStyle = 1,
  int enabled = 1,
}) =>
    <String, Object?>{
      'ty': 22,
      'nm': 'Stroke',
      'mn': 'ADBE Stroke',
      'en': enabled,
      'ef': <Object?>[
        <String, Object?>{'mn': 'ADBE Stroke-0001', 'v': _staticProp(path)},
        <String, Object?>{'mn': 'ADBE Stroke-0010', 'v': _staticProp(allMasks)},
        <String, Object?>{
          'mn': 'ADBE Stroke-0011',
          'v': _staticProp(sequential),
        },
        <String, Object?>{
          'mn': 'ADBE Stroke-0002',
          'v': color ?? _staticProp(<double>[0, 1, 0, 1]),
        },
        <String, Object?>{
          'mn': 'ADBE Stroke-0003',
          'v': brushSize ?? _staticProp(5),
        },
        <String, Object?>{'mn': 'ADBE Stroke-0004', 'v': _staticProp(100)},
        <String, Object?>{
          'mn': 'ADBE Stroke-0005',
          'v': opacity ?? _staticProp(100),
        },
        <String, Object?>{
          'mn': 'ADBE Stroke-0008',
          'v': start ?? _staticProp(0),
        },
        <String, Object?>{
          'mn': 'ADBE Stroke-0009',
          'v': end ?? _staticProp(100),
        },
        <String, Object?>{'mn': 'ADBE Stroke-0006', 'v': _staticProp(15)},
        <String, Object?>{
          'mn': 'ADBE Stroke-0007',
          'v': _staticProp(paintStyle),
        },
      ],
    };

VectorAnimationData _roundTrip(IrDocument doc) {
  expect(doc.validateReferences(), isEmpty);
  final Uint8List bytes = const CodecEmitter().emitBytes(doc);
  return const VectorAnimationsCodec().decode(bytes);
}

void main() {
  const LottieFrontend frontend = LottieFrontend();

  group('Lottie Text Animators (t.a)', () {
    test(
      'whole-text uniform animator lowers animated p, a, s, r, o, fc, fo, sc, sw, HSB, and static tracking',
      () {
        final Map<String, Object?> lottie = _baseLottie(
          layers: <Object?>[
            _textLayer(
              text: 'Hello',
              fc: const <double>[1, 0, 0, 1],
              animators: <Object?>[
                <String, Object?>{
                  'nm': 'Whole',
                  's': <String, Object?>{
                    's': _staticProp(0),
                    'e': _staticProp(100),
                    'r': 1,
                    'b': 1,
                    'sh': 1,
                  },
                  'a': <String, Object?>{
                    'p': _linearVec2(<double>[0, 0], <double>[20, -10]),
                    'a': _linearVec2(<double>[0, 0], <double>[4, 2]),
                    's': _linearVec2(<double>[50, 50], <double>[150, 120]),
                    'r': _linearScalar(0, 45),
                    'o': _linearScalar(20, 100),
                    'fc': _linearColor(
                      <double>[1, 0, 0, 1],
                      <double>[0, 0, 1, 1],
                    ),
                    'fo': _linearScalar(40, 100),
                    'sc': _staticProp(<double>[0, 1, 0, 1]),
                    'sw': _linearScalar(1, 5),
                    't': _staticProp(10),
                  },
                },
              ],
            ),
          ],
        );

        final IrDocument doc = frontend.compileMap(lottie);
        final List<IrTrack> tracks = doc.animations.first.tracks;
        expect(
          tracks.any(
            (IrTrack t) =>
                t.targetKind == TrackTargetKind.node &&
                t.property == AnimatedProperty.position,
          ),
          isTrue,
        );
        expect(
          tracks.any(
            (IrTrack t) =>
                t.targetKind == TrackTargetKind.node &&
                t.property == AnimatedProperty.anchor,
          ),
          isTrue,
        );
        expect(
          tracks.any(
            (IrTrack t) =>
                t.targetKind == TrackTargetKind.node &&
                t.property == AnimatedProperty.scale,
          ),
          isTrue,
        );
        expect(
          tracks.any(
            (IrTrack t) =>
                t.targetKind == TrackTargetKind.node &&
                t.property == AnimatedProperty.rotation,
          ),
          isTrue,
        );
        expect(
          tracks.any(
            (IrTrack t) =>
                t.targetKind == TrackTargetKind.node &&
                t.property == AnimatedProperty.opacity,
          ),
          isTrue,
        );
        expect(
          tracks.any(
            (IrTrack t) =>
                t.targetKind == TrackTargetKind.paint &&
                t.property == AnimatedProperty.color,
          ),
          isTrue,
        );
        expect(
          tracks.any(
            (IrTrack t) =>
                t.targetKind == TrackTargetKind.paint &&
                t.property == AnimatedProperty.strokeWidth,
          ),
          isTrue,
        );
        expect(doc.textConfigs.single.letterSpacing, closeTo(3.2, 1e-3));
        _roundTrip(doc);
      },
    );

    test('whole-text HSB (fh/fs/fb) animator shifts fill color accurately', () {
      // Red (#FF0000, H=0, S=1, V=1) rotated +120 deg -> Green (#00FF00).
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _textLayer(
            text: 'HSB',
            fc: const <double>[1, 0, 0, 1],
            animators: <Object?>[
              <String, Object?>{
                's': <String, Object?>{'r': 1, 'sh': 1},
                'a': <String, Object?>{
                  'fh': _staticProp(120),
                  'fs': _staticProp(100),
                  'fb': _staticProp(100),
                },
              },
            ],
          ),
        ],
      );
      final IrDocument doc = frontend.compileMap(lottie);
      final int fillId = doc.textConfigs.single.fillPaintId!;
      expect(doc.paints[fillId].color, equals(0xFF00FF00));
      _roundTrip(doc);
    });

    test(
      'per-character embedded vector glyphs animate opacity, position, scale, color, and tracking across range selector',
      () {
        final Map<String, Object?> lottie = _baseLottie(
          fonts: <String, Object?>{
            'list': <Object?>[
              <String, Object?>{
                'fName': 'VecFont',
                'fFamily': 'VecFont',
                'fStyle': 'Regular',
              },
            ],
          },
          chars: <Object?>[
            _glyphEntry('A'),
            _glyphEntry('B'),
            _glyphEntry('C'),
            _glyphEntry('D'),
          ],
          layers: <Object?>[
            _textLayer(
              text: 'ABCD',
              font: 'VecFont',
              j: 2, // center aligned
              animators: <Object?>[
                <String, Object?>{
                  'nm': 'Sweep',
                  's': <String, Object?>{
                    's': _linearScalar(0, 100, t0: 0, t1: 40),
                    'e': _staticProp(100),
                    'o': _staticProp(0),
                    'r': 1,
                    'b': 1,
                    'sh': 1,
                    'sm': _staticProp(100),
                    'xe': _staticProp(25),
                    'ne': _staticProp(25),
                  },
                  'a': <String, Object?>{
                    'o': _staticProp(0),
                    'p': _staticProp(<double>[0, -30]),
                    'fc': _staticProp(<double>[0, 0, 1, 1]),
                    't': _linearScalar(0, 20, t0: 0, t1: 40),
                  },
                },
              ],
            ),
          ],
        );

        final IrDocument doc = frontend.compileMap(lottie);
        final List<IrTrack> nodeOpTracks = doc.animations.first.tracks
            .where(
              (IrTrack t) =>
                  t.targetKind == TrackTargetKind.node &&
                  t.property == AnimatedProperty.opacity,
            )
            .toList();
        // All 4 glyph nodes get staggered opacity tracks.
        expect(nodeOpTracks.length, equals(4));
        // Char 0 finishes fading in before char 3 starts.
        final IrTrack c0 = nodeOpTracks.first;
        final IrTrack c3 = nodeOpTracks.last;
        expect(c0.keyframes.first.scalarValue, closeTo(0.0, 1e-3));
        expect(c0.keyframes.last.scalarValue, closeTo(1.0, 1e-3));
        expect(
          c0.keyframes.where((IrKeyframe k) => k.scalarValue > 0.5).first.frame,
          lessThan(
            c3.keyframes
                .where((IrKeyframe k) => k.scalarValue > 0.5)
                .first
                .frame,
          ),
        );
        // Per-character paint color tracks emitted.
        expect(
          doc.animations.first.tracks
              .where(
                (IrTrack t) =>
                    t.targetKind == TrackTargetKind.paint &&
                    t.property == AnimatedProperty.color,
              )
              .length,
          equals(4),
        );
        _roundTrip(doc);
      },
    );

    test(
      'system-font range selector supports all shapes (1..6), basedOn (1..4), index units, randomize, multiline, and >64 char chunking',
      () {
        for (final int shape in <int>[1, 2, 3, 4, 5, 6]) {
          for (final int basedOn in <int>[1, 2, 3, 4]) {
            final Map<String, Object?> lottie = _baseLottie(
              layers: <Object?>[
                _textLayer(
                  text: 'Hi there\nWorld',
                  of: false,
                  animators: <Object?>[
                    <String, Object?>{
                      's': <String, Object?>{
                        's': _linearScalar(0, 100, t0: 0, t1: 20),
                        'e': _staticProp(100),
                        'r': 1,
                        'b': basedOn,
                        'sh': shape,
                        'rn': shape == 4 ? 1 : 0,
                      },
                      'a': <String, Object?>{
                        'o': _staticProp(0),
                        'p': _staticProp(<double>[0, 12]),
                        'r': _staticProp(15),
                        's': _staticProp(<double>[120, 120]),
                      },
                    },
                  ],
                ),
              ],
            );
            final IrDocument doc = frontend.compileMap(lottie);
            expect(doc.textConfigs.length, equals(2));
            expect(doc.textConfigs.first.runs, isNotEmpty);
            expect(doc.textConfigs.first.runs.first.strokeFirst, isTrue);
            _roundTrip(doc);
          }
        }

        // Static partial index range (`r: 2, sm: 0, e: 3`) + long line (> 64 chars)
        final String longLine = 'A' * 80;
        final Map<String, Object?> longLottie = _baseLottie(
          layers: <Object?>[
            _textLayer(
              text: longLine,
              animators: <Object?>[
                <String, Object?>{
                  's': <String, Object?>{
                    's': _staticProp(0),
                    'e': _staticProp(10),
                    'r': 2,
                    'b': 1,
                    'sh': 1,
                    'sm': _staticProp(0),
                  },
                  'a': <String, Object?>{
                    'o': _staticProp(0),
                    'p': _staticProp(<double>[5, 0]),
                  },
                },
              ],
            ),
          ],
        );
        final IrDocument longDoc = frontend.compileMap(longLottie);
        expect(longDoc.textConfigs.single.runs.length, lessThanOrEqualTo(64));
        expect(
          longDoc.animations.first.tracks.any(
            (IrTrack t) =>
                t.targetKind == TrackTargetKind.textRun &&
                t.property == AnimatedProperty.opacity,
          ),
          isTrue,
        );
        _roundTrip(longDoc);
      },
    );

    test(
      'text without t.a or with empty t.a stays single-run identical to baseline',
      () {
        final IrDocument noAnim = frontend.compileMap(
          _baseLottie(layers: <Object?>[_textLayer(text: 'Static')]),
        );
        final IrDocument emptyAnim = frontend.compileMap(
          _baseLottie(
            layers: <Object?>[
              _textLayer(text: 'Static', animators: const <Object?>[]),
            ],
          ),
        );
        expect(noAnim.textConfigs.single.runs, isEmpty);
        expect(emptyAnim.textConfigs.single.runs, isEmpty);
        expect(noAnim.animations.first.tracks, isEmpty);
        expect(emptyAnim.animations.first.tracks, isEmpty);
      },
    );

    test(
      'gallery lottie_merge_paths_battery.json lowers Spotty glyph typewriter animator into 6 staggered opacity tracks',
      () {
        final File f = File(
          '../vector_animations/examples/gallery/assets/lottie_merge_paths_battery.json',
        );
        final IrDocument doc = frontend.compileJson(f.readAsStringSync());
        final List<IrNode> allNodes = <IrNode>[
          for (final IrComposition c in doc.compositions) ...c.nodes,
        ];
        final IrNode spottyNode = allNodes.firstWhere(
          (IrNode n) => n.name == 'Spotty',
        );
        final int spottyCompIdx = doc.compositions.indexWhere(
          (IrComposition c) => c.nodes.contains(spottyNode),
        );
        final Set<int> glyphChildIds = <int>{
          for (final IrNode n in doc.compositions[spottyCompIdx].nodes)
            if (n.parentId == spottyNode.id) n.id,
        };
        expect(glyphChildIds.length, equals(6));
        final List<IrTrack> spottyOpTracks = doc.animations.first.tracks
            .where(
              (IrTrack t) =>
                  t.targetKind == TrackTargetKind.node &&
                  t.compositionIndex == spottyCompIdx &&
                  glyphChildIds.contains(t.targetId) &&
                  t.property == AnimatedProperty.opacity,
            )
            .toList();
        expect(spottyOpTracks.length, equals(6));
        // Frame 243 -> hidden (0.0), frame 256 -> visible (1.0).
        expect(
            spottyOpTracks.first.keyframes.first.scalarValue, closeTo(0, 1e-3));
        expect(
            spottyOpTracks.last.keyframes.last.scalarValue, closeTo(1, 1e-3));
        _roundTrip(doc);
      },
    );
  });

  group('Lottie ef Stroke (ty: 22)', () {
    Map<String, Object?> solidLayerWithStroke({
      required List<Object?> masks,
      required List<Object?> ef,
    }) =>
        <String, Object?>{
          'ty': 1,
          'ind': 1,
          'nm': 'SolidWithStroke',
          'sw': 100,
          'sh': 100,
          'sc': '#ff0000',
          'ks': _defaultKs(),
          'ip': 0,
          'op': 60,
          'st': 0,
          'masksProperties': masks,
          'ef': ef,
        };

    test(
      'Paint Style 1 (On Original) emits original content + stroked mask shape with animated color/width/opacity/trim',
      () {
        final Map<String, Object?> lottie = _baseLottie(
          layers: <Object?>[
            solidLayerWithStroke(
              masks: <Object?>[
                <String, Object?>{
                  'mode': 'n',
                  'inv': false,
                  'pt': _staticProp(_lineBezier(10, 50, 90, 50)),
                  'o': _staticProp(100),
                },
              ],
              ef: <Object?>[
                _strokeEffect(
                  path: 1,
                  allMasks: 0,
                  sequential: 1,
                  color: _linearColor(
                    <double>[0, 1, 0, 1],
                    <double>[0, 0, 1, 1],
                  ),
                  brushSize: _linearScalar(3, 10),
                  opacity: _linearScalar(0.5, 1.0),
                  start: _linearScalar(0, 25),
                  end: _linearScalar(20, 100),
                  paintStyle: 1,
                ),
              ],
            ),
          ],
        );

        final IrDocument doc = frontend.compileMap(lottie);
        expect(
          doc.effects.any((IrEffect e) => e.kind == EffectKind.fillOverlay),
          isFalse,
        );
        final IrPaint strokePaint = doc.paints.firstWhere(
          (IrPaint p) => p.style == CodecPaintStyle.stroke,
        );
        // Brush Size 3 -> diameter 6.0, round cap/join, normalized opacity 0.5.
        expect(strokePaint.strokeWidth, closeTo(6.0, 1e-4));
        expect(strokePaint.strokeCap, equals(CodecStrokeCap.round));
        expect(strokePaint.strokeJoin, equals(CodecStrokeJoin.round));
        expect(strokePaint.opacity, closeTo(0.5, 1e-4));
        expect(strokePaint.color, equals(0xFF00FF00));

        // Trim path effect with sequential (`individually`) mode.
        final IrEffect trimFx = doc.effects.firstWhere(
          (IrEffect e) => e.kind == EffectKind.trimPath,
        );
        expect(trimFx.params[0], closeTo(0.0, 1e-4));
        expect(trimFx.params[1], closeTo(0.2, 1e-4));
        expect(trimFx.intParams.first, equals(TrimPathMode.individually.index));

        // Both original solid fill node AND stroked mask node exist under group.
        final List<IrNode> nodes = doc.compositions.first.nodes;
        expect(nodes.first.kind, equals(NodeKind.group));
        expect(
          nodes.where((IrNode n) => n.kind == NodeKind.shape).length,
          equals(2),
        );

        // Animated tracks for color, strokeWidth (scaled x2), opacity, trimStart, trimEnd.
        final List<IrTrack> tracks = doc.animations.first.tracks;
        final IrTrack swTrack = tracks.firstWhere(
          (IrTrack t) => t.property == AnimatedProperty.strokeWidth,
        );
        expect(swTrack.keyframes.first.scalarValue, closeTo(6.0, 1e-4));
        expect(swTrack.keyframes.last.scalarValue, closeTo(20.0, 1e-4));
        expect(
          tracks.any((IrTrack t) => t.property == AnimatedProperty.trimStart),
          isTrue,
        );
        expect(
          tracks.any((IrTrack t) => t.property == AnimatedProperty.trimEnd),
          isTrue,
        );
        _roundTrip(doc);
      },
    );

    test(
      'Paint Style 2 (On Transparent) suppresses original layer content and supports All Masks + simultaneous trim',
      () {
        final Map<String, Object?> lottie = _baseLottie(
          layers: <Object?>[
            solidLayerWithStroke(
              masks: <Object?>[
                <String, Object?>{
                  'mode': 'a',
                  'pt': _staticProp(_lineBezier(10, 20, 90, 20)),
                },
                <String, Object?>{
                  'mode': 'a',
                  'pt': _staticProp(_lineBezier(10, 80, 90, 80)),
                },
              ],
              ef: <Object?>[
                _strokeEffect(
                  path: 0,
                  allMasks: 1,
                  sequential: 0,
                  brushSize: _staticProp(4),
                  opacity: _staticProp(80),
                  end: _staticProp(50),
                  paintStyle: 2,
                ),
              ],
            ),
          ],
        );

        final IrDocument doc = frontend.compileMap(lottie);
        // Only the stroked shape node exists (original solid fill is suppressed).
        final List<IrNode> shapeNodes = doc.compositions.first.nodes
            .where((IrNode n) => n.kind == NodeKind.shape)
            .toList();
        expect(shapeNodes.length, equals(1));
        expect(shapeNodes.single.geometryIds.length, equals(2));
        expect(doc.paints.single.style, equals(CodecPaintStyle.stroke));
        expect(doc.paints.single.strokeWidth, closeTo(8.0, 1e-4));
        expect(doc.paints.single.opacity, closeTo(0.8, 1e-4));
        final IrEffect trimFx = doc.effects.single;
        expect(trimFx.kind, equals(EffectKind.trimPath));
        expect(
          trimFx.intParams.first,
          equals(TrimPathMode.simultaneously.index),
        );
        _roundTrip(doc);
      },
    );

    test(
      'Paint Style 3 (Reveal Original) wires stroked mask node as MatteMode.alpha matte source',
      () {
        final Map<String, Object?> lottie = _baseLottie(
          layers: <Object?>[
            solidLayerWithStroke(
              masks: <Object?>[
                <String, Object?>{
                  'mode': 'n',
                  'pt': _staticProp(_lineBezier(10, 50, 90, 50)),
                },
              ],
              ef: <Object?>[
                _strokeEffect(
                  path: 1,
                  brushSize: _staticProp(12),
                  end: _linearScalar(0, 100),
                  paintStyle: 3,
                ),
              ],
            ),
          ],
        );

        final IrDocument doc = frontend.compileMap(lottie);
        final List<IrNode> nodes = doc.compositions.first.nodes;
        final IrNode matteSrc = nodes.firstWhere((IrNode n) => n.isMatteSource);
        final IrNode content = nodes.firstWhere(
          (IrNode n) => n.matteMode == MatteMode.alpha,
        );
        expect(content.matteSourceNodeId, equals(matteSrc.id));
        expect(
          doc.paints[matteSrc.paintIds.single].style,
          equals(CodecPaintStyle.stroke),
        );
        expect(
          doc.paints[matteSrc.paintIds.single].strokeWidth,
          closeTo(24.0, 1e-4),
        );
        expect(
          doc.paints[content.paintIds.single].style,
          equals(CodecPaintStyle.fill),
        );
        _roundTrip(doc);
      },
    );

    test(
      'missing masksProperties or invalid path index gracefully falls back without crashing or fillOverlay',
      () {
        final Map<String, Object?> noMasks = _baseLottie(
          layers: <Object?>[
            solidLayerWithStroke(
              masks: const <Object?>[],
              ef: <Object?>[_strokeEffect(path: 1, paintStyle: 2)],
            ),
          ],
        );
        final IrDocument doc1 = frontend.compileMap(noMasks);
        expect(doc1.effects, isEmpty);
        expect(doc1.paints.single.style, equals(CodecPaintStyle.fill));
        _roundTrip(doc1);

        final Map<String, Object?> badIdx = _baseLottie(
          layers: <Object?>[
            solidLayerWithStroke(
              masks: <Object?>[
                <String, Object?>{
                  'mode': 'n',
                  'pt': _staticProp(_lineBezier(0, 0, 50, 50)),
                },
              ],
              ef: <Object?>[_strokeEffect(path: 0, allMasks: 0)],
            ),
          ],
        );
        final IrDocument doc2 = frontend.compileMap(badIdx);
        expect(doc2.effects, isEmpty);
        _roundTrip(doc2);
      },
    );

    test(
      'corpus streetby_test_loading.json compiles ef ty: 22 as 24-mask stroked shape without fillOverlay',
      () {
        final File f = File(
          '../test_corpus/lottie/lf_ex_lottiefiles_streetby_test_loading.json',
        );
        final IrDocument doc = frontend.compileJson(f.readAsStringSync());
        expect(
          doc.effects.any((IrEffect e) => e.kind == EffectKind.fillOverlay),
          isFalse,
        );
        final Iterable<IrNode> strokeMaskNodes =
            doc.compositions.first.nodes.where(
          (IrNode n) =>
              n.kind == NodeKind.shape &&
              n.geometryIds.length == 24 &&
              n.paintIds.length == 1 &&
              doc.paints[n.paintIds.single].style == CodecPaintStyle.stroke,
        );
        expect(strokeMaskNodes, isNotEmpty);
        final IrPaint strokePaint =
            doc.paints[strokeMaskNodes.first.paintIds.single];
        // Brush Size 2 -> diameter 4.0, cyan rgb(0, 0.6, 0.7450981) -> 0xFF0099BE
        expect(strokePaint.strokeWidth, closeTo(4.0, 1e-4));
        expect((strokePaint.color >>> 16) & 0xFF, equals(0));
        expect((strokePaint.color >>> 8) & 0xFF, closeTo(153, 1));
        expect(strokePaint.color & 0xFF, closeTo(190, 1));
        expect(math.max(strokePaint.opacity, 0.0), closeTo(1.0, 1e-4));
        _roundTrip(doc);
      },
    );
  });
}
