// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:test/test.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';
import 'package:vector_animations_compiler/src/backend/codec_emitter.dart';
import 'package:vector_animations_compiler/src/frontends/lottie_frontend.dart';
import 'package:vector_animations_compiler/src/ir/ir.dart';
import 'package:vector_animations_compiler/src/ir/path_math.dart';

Map<String, Object?> _staticProp(Object value) => <String, Object?>{
      'a': 0,
      'k': value,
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
          'o': <String, Object?>{'x': 0.33, 'y': 0.33},
          'i': <String, Object?>{'x': 0.67, 'y': 0.67},
        },
        <String, Object?>{
          't': t1,
          's': <double>[v1],
        },
      ],
    };

Map<String, Object?> _defaultKs({
  Object? p,
  Object? a,
  Object? s,
  Object? r,
  Object? rz,
  Object? o,
}) =>
    <String, Object?>{
      'a': a ?? _staticProp(<double>[0, 0, 0]),
      'p': p ?? _staticProp(<double>[100, 100, 0]),
      's': s ?? _staticProp(<double>[100, 100, 100]),
      if (r != null) 'r': r,
      if (rz != null) 'rz': rz,
      if (r == null && rz == null) 'r': _staticProp(0),
      'o': o ?? _staticProp(100),
    };

Map<String, Object?> _baseLottie({
  required List<Object?> layers,
  List<Object?>? assets,
  Map<String, Object?>? fonts,
  List<Object?>? chars,
  Map<String, Object?>? slots,
  double w = 200,
  double h = 200,
  double fr = 30,
  double ip = 0,
  double op = 60,
}) =>
    <String, Object?>{
      'v': '5.10.0',
      'fr': fr,
      'ip': ip,
      'op': op,
      'w': w,
      'h': h,
      'nm': 'test',
      'ddd': 0,
      'assets': assets ?? <Object?>[],
      'layers': layers,
      if (fonts != null) 'fonts': fonts,
      if (chars != null) 'chars': chars,
      if (slots != null) 'slots': slots,
    };

Map<String, Object?> _shapeLayer({
  required List<Object?> shapes,
  int ind = 1,
  String nm = 'Shape',
  Map<String, Object?>? ks,
  int? parent,
  int? bm,
  int? ao,
  double? sr,
  double ip = 0,
  double op = 60,
  double st = 0,
  bool? guide,
  Object? guideRaw,
  List<Object?>? masksProperties,
  List<Object?>? ef,
  List<Object?>? sy,
  int? tt,
  int? td,
  int? tp,
}) =>
    <String, Object?>{
      'ddd': 0,
      'ind': ind,
      'ty': 4,
      'nm': nm,
      'sr': sr ?? 1,
      'ks': ks ?? _defaultKs(),
      'ao': ao ?? 0,
      'shapes': shapes,
      'ip': ip,
      'op': op,
      'st': st,
      if (parent != null) 'parent': parent,
      if (bm != null) 'bm': bm,
      if (guide != null) 'guide': guide,
      if (guideRaw != null) 'guide': guideRaw,
      if (masksProperties != null) 'masksProperties': masksProperties,
      if (ef != null) 'ef': ef,
      if (sy != null) 'sy': sy,
      if (tt != null) 'tt': tt,
      if (td != null) 'td': td,
      if (tp != null) 'tp': tp,
    };

Map<String, Object?> _rectShape({
  double w = 40,
  double h = 40,
  double r = 0,
  int? d,
  Object? p,
  Object? s,
  Object? rProp,
}) =>
    <String, Object?>{
      'ty': 'rc',
      'nm': 'Rect',
      if (d != null) 'd': d,
      'p': p ?? _staticProp(<double>[0, 0]),
      's': s ?? _staticProp(<double>[w, h]),
      'r': rProp ?? _staticProp(r),
    };

Map<String, Object?> _ellipseShape({
  double w = 40,
  double h = 40,
  int? d,
  Object? p,
  Object? s,
}) =>
    <String, Object?>{
      'ty': 'el',
      'nm': 'Ellipse',
      if (d != null) 'd': d,
      'p': p ?? _staticProp(<double>[0, 0]),
      's': s ?? _staticProp(<double>[w, h]),
    };

Map<String, Object?> _solidFill({
  List<double> c = const <double>[1, 0, 0, 1],
  double o = 100,
  int r = 1,
  int? bm,
}) =>
    <String, Object?>{
      'ty': 'fl',
      'nm': 'Fill',
      'c': _staticProp(c),
      'o': _staticProp(o),
      'r': r,
      if (bm != null) 'bm': bm,
    };

Map<String, Object?> _groupTransform({
  Object? p,
  Object? a,
  Object? s,
  Object? r,
  Object? rz,
  Object? o,
}) =>
    <String, Object?>{
      'ty': 'tr',
      'p': p ?? _staticProp(<double>[0, 0]),
      'a': a ?? _staticProp(<double>[0, 0]),
      's': s ?? _staticProp(<double>[100, 100]),
      if (r != null) 'r': r,
      if (rz != null) 'rz': rz,
      if (r == null && rz == null) 'r': _staticProp(0),
      'o': o ?? _staticProp(100),
    };

Map<String, Object?> _shapeGroup(
  List<Object?> items, {
  String nm = 'Group',
  int? bm,
  Map<String, Object?>? tr,
}) =>
    <String, Object?>{
      'ty': 'gr',
      'nm': nm,
      if (bm != null) 'bm': bm,
      'it': <Object?>[...items, tr ?? _groupTransform()],
    };

Map<String, Object?> _squarePathData(double half) => <String, Object?>{
      'c': true,
      'v': <Object?>[
        <double>[-half, -half],
        <double>[half, -half],
        <double>[half, half],
        <double>[-half, half],
      ],
      'i': <Object?>[
        <double>[0, 0],
        <double>[0, 0],
        <double>[0, 0],
        <double>[0, 0],
      ],
      'o': <Object?>[
        <double>[0, 0],
        <double>[0, 0],
        <double>[0, 0],
        <double>[0, 0],
      ],
    };

double _signedArea(List<double> coords, List<int> verbs) {
  final List<(double, double)> pts = <(double, double)>[];
  int ci = 0;
  for (final int v in verbs) {
    if (v == PathVerb.moveTo || v == PathVerb.lineTo) {
      pts.add((coords[ci], coords[ci + 1]));
      ci += 2;
    } else if (v == PathVerb.cubicTo) {
      pts.add((coords[ci + 4], coords[ci + 5]));
      ci += 6;
    } else if (v == PathVerb.quadTo) {
      pts.add((coords[ci + 2], coords[ci + 3]));
      ci += 4;
    }
  }
  double area = 0;
  for (int i = 0; i < pts.length; i++) {
    final (double x0, double y0) = pts[i];
    final (double x1, double y1) = pts[(i + 1) % pts.length];
    area += x0 * y1 - x1 * y0;
  }
  return area * 0.5;
}

VectorAnimationData _roundTrip(IrDocument doc) {
  const CodecEmitter emitter = CodecEmitter();
  final Uint8List bytes = emitter.emitBytes(doc);
  return const VectorAnimationsCodec().decode(bytes);
}

void main() {
  const LottieFrontend frontend = LottieFrontend();

  group(
      'T5.1: Lottie core bugs, shapes, transforms, blends & slot immutability',
      () {
    test(
        'animated repeater with copies == 1 preserves child node animation tracks',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            shapes: <Object?>[
              _shapeGroup(<Object?>[
                _rectShape(),
                _solidFill(),
                <String, Object?>{
                  'ty': 'rp',
                  'nm': 'Repeater',
                  'c': _staticProp(1),
                  'o': _staticProp(0),
                  'm': 1,
                  'tr': <String, Object?>{
                    'ty': 'tr',
                    'p': _staticProp(<double>[20, 0]),
                    'a': _staticProp(<double>[0, 0]),
                    's': _staticProp(<double>[100, 100]),
                    'r': _linearScalar(0, 90),
                    'so': _staticProp(100),
                    'eo': _staticProp(100),
                  },
                },
              ], tr: _groupTransform(r: _linearScalar(0, 45))),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final List<IrTrack> tracks = doc.animations.first.tracks;
      // The inner group's 0->45 degree rotation track must survive (not stripped when copies == 1).
      final List<IrTrack> rotTracks = tracks
          .where((IrTrack t) => t.property == AnimatedProperty.rotation)
          .toList();
      expect(rotTracks.length, greaterThanOrEqualTo(1));
      final bool hasInnerRot = rotTracks.any((IrTrack t) {
        if (t.keyframes.length < 2) return false;
        final double lastDeg = t.keyframes.last.scalarValue * 180 / math.pi;
        return (lastDeg - 45.0).abs() < 1.0;
      });
      expect(hasInnerRot, isTrue);
      _roundTrip(doc);
    });

    test(
        'repeater composite order m == 1 (Below) vs m == 2 (Above) for animated and static repeaters',
        () {
      Map<String, Object?> buildAnimated(int m) => _baseLottie(
            layers: <Object?>[
              _shapeLayer(
                shapes: <Object?>[
                  _shapeGroup(<Object?>[
                    _rectShape(),
                    _solidFill(),
                    <String, Object?>{
                      'ty': 'rp',
                      'nm': 'Repeater',
                      'c': _staticProp(3),
                      'o': _staticProp(0),
                      'm': m,
                      'tr': <String, Object?>{
                        'ty': 'tr',
                        'p': _staticProp(<double>[10, 0]),
                        'a': _staticProp(<double>[0, 0]),
                        's': _staticProp(<double>[100, 100]),
                        'r': _linearScalar(0, 30),
                        'so': _staticProp(100),
                        'eo': _staticProp(100),
                      },
                    },
                  ]),
                ],
              ),
            ],
          );

      final IrDocument belowDoc = frontend.compileMap(buildAnimated(1));
      final IrDocument aboveDoc = frontend.compileMap(buildAnimated(2));
      List<double> repeaterWrapperTx(IrDocument d) {
        final IrNode outerGroup = d.compositions.first.nodes.firstWhere(
          (IrNode n) => n.kind == NodeKind.group && n.name == 'Group',
        );
        final IrNode trGroup = d.compositions.first.nodes.firstWhere(
          (IrNode n) => n.kind == NodeKind.group && n.parentId == outerGroup.id,
        );
        return d.compositions.first.nodes
            .where(
              (IrNode n) =>
                  n.kind == NodeKind.group && n.parentId == trGroup.id,
            )
            .map((IrNode n) => n.transform.posX)
            .toList();
      }

      final List<double> belowTx = repeaterWrapperTx(belowDoc);
      final List<double> aboveTx = repeaterWrapperTx(aboveDoc);
      // Below (m == 1): copy 2 (tx=20) drawn before copy 1 (tx=10) before copy 0 (tx=0).
      expect(belowTx, equals(<double>[20.0, 10.0, 0.0]));
      // Above (m == 2): copy 0 (tx=0) drawn before copy 1 (tx=10) before copy 2 (tx=20).
      expect(aboveTx, equals(<double>[0.0, 10.0, 20.0]));

      // Static repeater: m == 1 reverses EffectKind.repeater step parameters
      // and records composite in intParams.
      Map<String, Object?> buildStatic(int m) => _baseLottie(
            layers: <Object?>[
              _shapeLayer(
                shapes: <Object?>[
                  _shapeGroup(<Object?>[
                    _rectShape(),
                    _solidFill(),
                    <String, Object?>{
                      'ty': 'rp',
                      'nm': 'StaticRepeater',
                      'c': _staticProp(4),
                      'o': _staticProp(0),
                      'm': m,
                      'tr': <String, Object?>{
                        'ty': 'tr',
                        'p': _staticProp(<double>[15, 0]),
                        'a': _staticProp(<double>[0, 0]),
                        's': _staticProp(<double>[100, 100]),
                        'r': _staticProp(0),
                        'so': _staticProp(100),
                        'eo': _staticProp(25),
                      },
                    },
                  ]),
                ],
              ),
            ],
          );

      final IrDocument staticBelow = frontend.compileMap(buildStatic(1));
      final IrDocument staticAbove = frontend.compileMap(buildStatic(2));
      final IrEffect fxBelow = staticBelow.effects.firstWhere(
        (IrEffect e) => e.kind == EffectKind.repeater,
      );
      final IrEffect fxAbove = staticAbove.effects.firstWhere(
        (IrEffect e) => e.kind == EffectKind.repeater,
      );
      expect(fxBelow.intParams, equals(<int>[1]));
      expect(fxAbove.intParams, equals(<int>[2]));
      expect(fxAbove.params[1], closeTo(0.0, 1e-4));
      expect(fxAbove.params[4], closeTo(15.0, 1e-4));
      expect(fxAbove.params[9], closeTo(1.0, 1e-4));
      expect(fxAbove.params[10], closeTo(0.25, 1e-4));
      expect(fxBelow.params[1], closeTo(-3.0, 1e-4));
      expect(fxBelow.params[4], closeTo(-15.0, 1e-4));
      // At runtime i=0 (copy 3) -> effSo = 1.0 + (0.25 - 1.0) * 3/4 = 0.4375;
      // at i=3 (copy 0) -> effSo + (effEo - effSo) * 3/4 = 1.0.
      expect(fxBelow.params[9], closeTo(0.4375, 1e-4));
      expect(
        fxBelow.params[9] + (fxBelow.params[10] - fxBelow.params[9]) * 0.75,
        closeTo(1.0, 1e-4),
      );
    });

    test(
        'animated repeater supports copies > 8 (up to 64) and animated copies + tr',
        () {
      final Map<String, Object?> lottie16 = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            shapes: <Object?>[
              _shapeGroup(<Object?>[
                _rectShape(),
                _solidFill(),
                <String, Object?>{
                  'ty': 'rp',
                  'nm': 'BigRepeater',
                  'c': _staticProp(16),
                  'o': _staticProp(0),
                  'm': 2,
                  'tr': <String, Object?>{
                    'ty': 'tr',
                    'p': _staticProp(<double>[5, 0]),
                    'a': _staticProp(<double>[0, 0]),
                    's': _staticProp(<double>[100, 100]),
                    'r': _linearScalar(0, 15),
                    'so': _staticProp(100),
                    'eo': _staticProp(100),
                  },
                },
              ]),
            ],
          ),
        ],
      );

      final IrDocument doc16 = frontend.compileMap(lottie16);
      final IrNode group16 = doc16.compositions.first.nodes.firstWhere(
        (IrNode n) => n.kind == NodeKind.group && n.name == 'Group',
      );
      final IrNode trGroup16 = doc16.compositions.first.nodes.firstWhere(
        (IrNode n) => n.kind == NodeKind.group && n.parentId == group16.id,
      );
      final List<IrNode> wrappers16 = doc16.compositions.first.nodes
          .where(
            (IrNode n) =>
                n.kind == NodeKind.group && n.parentId == trGroup16.id,
          )
          .toList();
      expect(wrappers16.length, equals(16));

      // Animated copies (1 -> 12) combined with animated tr.r
      final Map<String, Object?> lottieAnimCopies = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            shapes: <Object?>[
              _shapeGroup(<Object?>[
                _rectShape(),
                _solidFill(),
                <String, Object?>{
                  'ty': 'rp',
                  'nm': 'DynRepeater',
                  'c': _linearScalar(1, 12),
                  'o': _staticProp(0),
                  'm': 2,
                  'tr': <String, Object?>{
                    'ty': 'tr',
                    'p': _staticProp(<double>[8, 0]),
                    'a': _staticProp(<double>[0, 0]),
                    's': _staticProp(<double>[100, 100]),
                    'r': _linearScalar(0, 20),
                    'so': _staticProp(100),
                    'eo': _staticProp(100),
                  },
                },
              ]),
            ],
          ),
        ],
      );

      final IrDocument docDyn = frontend.compileMap(lottieAnimCopies);
      final IrNode groupDyn = docDyn.compositions.first.nodes.firstWhere(
        (IrNode n) => n.kind == NodeKind.group && n.name == 'Group',
      );
      final IrNode trGroupDyn = docDyn.compositions.first.nodes.firstWhere(
        (IrNode n) => n.kind == NodeKind.group && n.parentId == groupDyn.id,
      );
      final List<IrNode> wrappersDyn = docDyn.compositions.first.nodes
          .where(
            (IrNode n) =>
                n.kind == NodeKind.group && n.parentId == trGroupDyn.id,
          )
          .toList();
      expect(wrappersDyn.length, equals(12));
      final int lastWrapperId = wrappersDyn.last.id;
      final IrTrack opTrack = docDyn.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.node &&
            t.targetId == lastWrapperId &&
            t.property == AnimatedProperty.opacity,
      );
      expect(opTrack.keyframes.first.scalarValue, closeTo(0.0, 1e-4));
      expect(opTrack.keyframes.last.scalarValue, closeTo(1.0, 1e-4));
      _roundTrip(docDyn);
    });

    test(
        'bm == 16 (Add) maps to CodecBlendMode.plus on layer, group, and paint',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            bm: 16,
            shapes: <Object?>[
              _shapeGroup(<Object?>[
                _rectShape(),
                _solidFill(bm: 16),
              ], bm: 16),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final List<IrNode> nodes = doc.compositions.first.nodes;
      expect(nodes.first.blendMode, equals(CodecBlendMode.plus));
      expect(
        nodes.any(
          (IrNode n) =>
              n.kind == NodeKind.group &&
              n.name == 'Group' &&
              n.blendMode == CodecBlendMode.plus,
        ),
        isTrue,
      );
      expect(doc.paints.first.blendMode, equals(CodecBlendMode.plus));
      _roundTrip(doc);
    });

    test(
        'Polystar animates pt and p, bakes animated os/is roundness, and honors CCW d == 3',
        () {
      // 1. Animated pt (starPoints) and p (position) on parametric polystar.
      final Map<String, Object?> lottieParam = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            shapes: <Object?>[
              _shapeGroup(<Object?>[
                <String, Object?>{
                  'ty': 'sr',
                  'sy': 1,
                  'pt': _linearScalar(5, 8),
                  'p': <String, Object?>{
                    'a': 1,
                    'k': <Object?>[
                      <String, Object?>{
                        't': 0,
                        's': <double>[0, 0],
                        'o': <String, Object?>{'x': 0.33, 'y': 0.33},
                        'i': <String, Object?>{'x': 0.67, 'y': 0.67},
                      },
                      <String, Object?>{
                        't': 30,
                        's': <double>[40, 20],
                      },
                    ],
                  },
                  'r': _staticProp(0),
                  'or': _staticProp(50),
                  'ir': _staticProp(25),
                  'os': _staticProp(0),
                  'is': _staticProp(0),
                },
                _solidFill(),
              ]),
            ],
          ),
        ],
      );

      final IrDocument docParam = frontend.compileMap(lottieParam);
      expect(
        docParam.geometries.any(
          (IrGeometry g) => g.kind == GeometryKind.polystar,
        ),
        isTrue,
      );
      expect(
        docParam.animations.first.tracks.any(
          (IrTrack t) =>
              t.targetKind == TrackTargetKind.geometry &&
              t.property == AnimatedProperty.starPoints,
        ),
        isTrue,
      );
      expect(
        docParam.animations.first.tracks.any(
          (IrTrack t) =>
              t.targetKind == TrackTargetKind.geometry &&
              (t.property == AnimatedProperty.position ||
                  t.property == AnimatedProperty.positionX),
        ),
        isTrue,
      );
      _roundTrip(docParam);

      // 2. Animated outer roundness (os) -> harmonized morphPath + pathVertices track.
      final Map<String, Object?> lottieRound = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            shapes: <Object?>[
              _shapeGroup(<Object?>[
                <String, Object?>{
                  'ty': 'sr',
                  'sy': 1,
                  'pt': _staticProp(5),
                  'p': _staticProp(<double>[0, 0]),
                  'r': _staticProp(0),
                  'or': _staticProp(50),
                  'ir': _staticProp(25),
                  'os': _linearScalar(0, 80),
                  'is': _staticProp(0),
                },
                _solidFill(),
              ]),
            ],
          ),
        ],
      );

      final IrDocument docRound = frontend.compileMap(lottieRound);
      expect(
        docRound.geometries.any(
          (IrGeometry g) => g.kind == GeometryKind.morphPath,
        ),
        isTrue,
      );
      final IrTrack morphTrack = docRound.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.geometry &&
            t.property == AnimatedProperty.pathVertices,
      );
      expect(morphTrack.keyframes.length, greaterThanOrEqualTo(2));
      expect(
        morphTrack.keyframes.first.floatListValue,
        isNot(equals(morphTrack.keyframes.last.floatListValue)),
      );
      _roundTrip(docRound);

      // 3. CCW d == 3 polystar has opposite winding sign to CW polystar.
      Map<String, Object?> buildStar(int d) => _baseLottie(
            layers: <Object?>[
              _shapeLayer(
                shapes: <Object?>[
                  _shapeGroup(<Object?>[
                    <String, Object?>{
                      'ty': 'sr',
                      'sy': 1,
                      'd': d,
                      'pt': _staticProp(5),
                      'p': _staticProp(<double>[0, 0]),
                      'r': _staticProp(0),
                      'or': _staticProp(50),
                      'ir': _staticProp(25),
                      'os': _staticProp(10),
                      'is': _staticProp(0),
                    },
                    _solidFill(),
                  ]),
                ],
              ),
            ],
          );

      final IrGeometry cwStar =
          frontend.compileMap(buildStar(1)).geometries.first;
      final IrGeometry ccwStar =
          frontend.compileMap(buildStar(3)).geometries.first;
      expect(cwStar.kind, equals(GeometryKind.polystar));
      expect(ccwStar.kind, equals(GeometryKind.staticPath));
      final List<(double, double)> cwPoly =
          flattenGeometryToPolygons(cwStar, tolerance: 0.25).first;
      double cwArea = 0;
      for (int i = 0; i < cwPoly.length; i++) {
        final (double x0, double y0) = cwPoly[i];
        final (double x1, double y1) = cwPoly[(i + 1) % cwPoly.length];
        cwArea += x0 * y1 - x1 * y0;
      }
      final double ccwArea = _signedArea(ccwStar.coordinates, ccwStar.verbs);
      expect(cwArea * ccwArea, lessThan(0));
    });

    test('CCW d == 3 is honored on animated rc and animated el', () {
      // Animated rc with d == 3
      final Map<String, Object?> lottieRc = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            shapes: <Object?>[
              _shapeGroup(<Object?>[
                _rectShape(
                  d: 3,
                  s: <String, Object?>{
                    'a': 1,
                    'k': <Object?>[
                      <String, Object?>{
                        't': 0,
                        's': <double>[40, 20],
                        'o': <String, Object?>{'x': 0.33, 'y': 0.33},
                        'i': <String, Object?>{'x': 0.67, 'y': 0.67},
                      },
                      <String, Object?>{
                        't': 30,
                        's': <double>[80, 60],
                      },
                    ],
                  },
                  rProp: _linearScalar(0, 10),
                ),
                _solidFill(),
              ]),
            ],
          ),
        ],
      );

      final IrDocument docRc = frontend.compileMap(lottieRc);
      final IrGeometry geomRc = docRc.geometries.first;
      expect(geomRc.kind, equals(GeometryKind.morphPath));
      expect(_signedArea(geomRc.coordinates, geomRc.verbs), lessThan(0));
      expect(
        docRc.animations.first.tracks.any(
          (IrTrack t) => t.property == AnimatedProperty.pathVertices,
        ),
        isTrue,
      );
      _roundTrip(docRc);

      // Animated el with d == 3
      final Map<String, Object?> lottieEl = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            shapes: <Object?>[
              _shapeGroup(<Object?>[
                _ellipseShape(
                  d: 3,
                  s: <String, Object?>{
                    'a': 1,
                    'k': <Object?>[
                      <String, Object?>{
                        't': 0,
                        's': <double>[30, 30],
                        'o': <String, Object?>{'x': 0.33, 'y': 0.33},
                        'i': <String, Object?>{'x': 0.67, 'y': 0.67},
                      },
                      <String, Object?>{
                        't': 30,
                        's': <double>[90, 50],
                      },
                    ],
                  },
                ),
                _solidFill(),
              ]),
            ],
          ),
        ],
      );

      final IrDocument docEl = frontend.compileMap(lottieEl);
      final IrGeometry geomEl = docEl.geometries.first;
      expect(geomEl.kind, equals(GeometryKind.morphPath));
      expect(_signedArea(geomEl.coordinates, geomEl.verbs), lessThan(0));
      expect(
        docEl.animations.first.tracks.any(
          (IrTrack t) => t.property == AnimatedProperty.pathVertices,
        ),
        isTrue,
      );
      _roundTrip(docEl);
    });

    test('per-axis cubic easing preserves distinct X and Y easing curves', () {
      final Map<String, Object?> perAxisScale = <String, Object?>{
        'a': 1,
        'k': <Object?>[
          <String, Object?>{
            't': 0,
            's': <double>[100, 100, 100],
            'o': <String, Object?>{
              'x': <double>[0.1, 0.9],
              'y': <double>[0.0, 0.2],
            },
            'i': <String, Object?>{
              'x': <double>[0.2, 0.8],
              'y': <double>[1.0, 0.7],
            },
          },
          <String, Object?>{
            't': 30,
            's': <double>[200, 200, 100],
          },
        ],
      };

      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            ks: _defaultKs(s: perAxisScale),
            shapes: <Object?>[
              _shapeGroup(<Object?>[
                _rectShape(s: perAxisScale),
                _solidFill(),
              ]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final List<IrTrack> tracks = doc.animations.first.tracks;

      final IrTrack sxTrack = tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.scaleX,
      );
      final IrTrack syTrack = tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.scaleY,
      );
      expect(sxTrack.keyframes.first.easingX1, closeTo(0.1, 1e-4));
      expect(sxTrack.keyframes.first.easingY1, closeTo(0.0, 1e-4));
      expect(syTrack.keyframes.first.easingX1, closeTo(0.9, 1e-4));
      expect(syTrack.keyframes.first.easingY1, closeTo(0.2, 1e-4));

      final IrTrack wTrack = tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.sizeX,
      );
      final IrTrack hTrack = tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.sizeY,
      );
      expect(wTrack.keyframes.first.easingX1, closeTo(0.1, 1e-4));
      expect(hTrack.keyframes.first.easingX1, closeTo(0.9, 1e-4));
    });

    test(
        'split dimensions (s: true, x/y) work across static/animated shapes, gradients, and transforms',
        () {
      final Map<String, Object?> splitStatic = <String, Object?>{
        's': true,
        'x': _staticProp(25),
        'y': _staticProp(45),
      };
      final Map<String, Object?> splitAnim = <String, Object?>{
        's': true,
        'x': _linearScalar(0, 80, t0: 0, t1: 30),
        'y': _linearScalar(10, 60, t0: 0, t1: 30),
      };

      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            ks: _defaultKs(p: splitAnim),
            shapes: <Object?>[
              _shapeGroup(<Object?>[
                _rectShape(p: splitStatic, s: splitAnim),
                <String, Object?>{
                  'ty': 'gf',
                  'nm': 'GradFill',
                  't': 1,
                  's': splitStatic,
                  'e': splitAnim,
                  'g': <String, Object?>{
                    'p': 2,
                    'k': _staticProp(<double>[0, 1, 0, 0, 1, 0, 0, 1]),
                  },
                  'o': _staticProp(100),
                },
              ]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final IrGeometry rectGeom = doc.geometries.firstWhere(
        (IrGeometry g) => g.kind == GeometryKind.rect,
      );
      // Rect params store top-left `(cx - w/2, cy - h/2)` at t=0:
      // cx=25, cy=45, w=0, h=10 => (25.0, 40.0).
      expect(rectGeom.params[0], closeTo(25.0, 1e-4));
      expect(rectGeom.params[1], closeTo(40.0, 1e-4));

      final List<IrTrack> tracks = doc.animations.first.tracks;
      expect(
        tracks.any((IrTrack t) => t.property == AnimatedProperty.sizeX),
        isTrue,
      );
      expect(
        tracks.any((IrTrack t) => t.property == AnimatedProperty.sizeY),
        isTrue,
      );

      final IrShader grad = doc.shaders.first;
      expect(grad.startX, closeTo(25.0, 1e-4));
      expect(grad.startY, closeTo(45.0, 1e-4));
      final IrTrack gradEndTrack = tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.gradientEnd,
      );
      expect(gradEndTrack.keyframes.first.vec2X, closeTo(0.0, 1e-4));
      expect(gradEndTrack.keyframes.first.vec2Y, closeTo(10.0, 1e-4));
      expect(gradEndTrack.keyframes.last.vec2X, closeTo(80.0, 1e-4));
      expect(gradEndTrack.keyframes.last.vec2Y, closeTo(60.0, 1e-4));
      _roundTrip(doc);
    });

    test(
        '3D Z-rotation ks.rz fallback works for static and animated transforms',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            ind: 1,
            nm: 'StaticRZ',
            ks: _defaultKs(rz: _staticProp(90)),
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
          _shapeLayer(
            ind: 2,
            nm: 'AnimRZ',
            ks: _defaultKs(rz: _linearScalar(0, 180)),
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final IrNode staticNode = doc.compositions.first.nodes.firstWhere(
        (IrNode n) => n.name == 'StaticRZ',
      );
      expect(staticNode.transform.rotation, closeTo(math.pi / 2, 1e-4));

      final IrNode animNode = doc.compositions.first.nodes.firstWhere(
        (IrNode n) => n.name == 'AnimRZ',
      );
      final IrTrack rotTrack = doc.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == animNode.id &&
            t.property == AnimatedProperty.rotation,
      );
      expect(rotTrack.keyframes.last.scalarValue, closeTo(math.pi, 1e-4));
    });

    test('_colorFromArray handles 0..255 alpha even when rgb <= 1.0', () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            shapes: <Object?>[
              _shapeGroup(<Object?>[
                _rectShape(),
                _solidFill(c: const <double>[0, 0, 0, 128]),
              ]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final int argb = doc.paints.first.color;
      final int alpha = (argb >>> 24) & 0xFF;
      expect(alpha, equals(128));
    });

    test(
        'animated radial gradient highlight h and a emit gradientStart/gradientEnd tracks',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            shapes: <Object?>[
              _shapeGroup(<Object?>[
                _rectShape(),
                <String, Object?>{
                  'ty': 'gf',
                  'nm': 'RadialHighlight',
                  't': 2,
                  's': _staticProp(<double>[0, 0]),
                  'e': _staticProp(<double>[100, 0]),
                  'h': _linearScalar(0, 50),
                  'a': _linearScalar(0, 90),
                  'g': <String, Object?>{
                    'p': 2,
                    'k': _staticProp(<double>[0, 1, 1, 1, 1, 0, 0, 0]),
                  },
                  'o': _staticProp(100),
                },
              ]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final List<IrTrack> tracks = doc.animations.first.tracks;
      final IrTrack startTrack = tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.gradientStart,
      );
      final IrTrack endTrack = tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.gradientEnd,
      );
      expect(startTrack.keyframes.first.vec2X, closeTo(0.0, 1e-3));
      expect(startTrack.keyframes.first.vec2Y, closeTo(0.0, 1e-3));
      final double sxEnd = startTrack.keyframes.last.vec2X;
      final double syEnd = startTrack.keyframes.last.vec2Y;
      final double exEnd = endTrack.keyframes.last.vec2X;
      final double eyEnd = endTrack.keyframes.last.vec2Y;
      expect(sxEnd, closeTo(0.0, 1e-2));
      expect(syEnd, closeTo(50.0, 1e-2));
      final double dx = exEnd - sxEnd;
      final double dy = eyEnd - syEnd;
      expect(math.sqrt(dx * dx + dy * dy), closeTo(100.0, 1e-2));
      _roundTrip(doc);
    });

    test('multi-fill winding rules (r: 1 vs r: 2) do not clobber sibling fills',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            shapes: <Object?>[
              _shapeGroup(<Object?>[
                _rectShape(),
                _solidFill(c: const <double>[1, 0, 0, 1], r: 1),
                _solidFill(c: const <double>[0, 0, 1, 1], r: 2),
              ]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final List<IrNode> shapeNodes = doc.compositions.first.nodes
          .where((IrNode n) => n.kind == NodeKind.shape)
          .toList();
      expect(shapeNodes.length, equals(2));
      final Set<PathFillRule> fillRules = shapeNodes
          .map((IrNode n) => doc.geometries[n.geometryIds.first].fillRule)
          .toSet();
      expect(
        fillRules,
        equals(<PathFillRule>{PathFillRule.nonZero, PathFillRule.evenOdd}),
      );
      _roundTrip(doc);
    });

    test(
        'shared-precomp w/h isolation clones distinct dimensions without mutating input map',
        () {
      final Map<String, Object?> sharedAsset = <String, Object?>{
        'id': 'comp_0',
        'w': 100,
        'h': 100,
        'layers': <Object?>[
          _shapeLayer(
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
        ],
      };
      final Map<String, Object?> lottie = _baseLottie(
        assets: <Object?>[sharedAsset],
        layers: <Object?>[
          <String, Object?>{
            'ddd': 0,
            'ind': 1,
            'ty': 0,
            'nm': 'RefA',
            'refId': 'comp_0',
            'w': 100,
            'h': 100,
            'sr': 1,
            'ks': _defaultKs(),
            'ip': 0,
            'op': 60,
            'st': 0,
          },
          <String, Object?>{
            'ddd': 0,
            'ind': 2,
            'ty': 0,
            'nm': 'RefB',
            'refId': 'comp_0',
            'w': 160,
            'h': 80,
            'sr': 1,
            'ks': _defaultKs(),
            'ip': 0,
            'op': 60,
            'st': 0,
          },
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      expect(doc.compositions.length, equals(3));
      final IrNode refA = doc.compositions.first.nodes.firstWhere(
        (IrNode n) => n.kind == NodeKind.precomp && n.name == 'RefA',
      );
      final IrNode refB = doc.compositions.first.nodes.firstWhere(
        (IrNode n) => n.kind == NodeKind.precomp && n.name == 'RefB',
      );
      expect(refA.precompIndex, isNot(equals(refB.precompIndex)));
      expect(doc.compositions[refA.precompIndex!].width, closeTo(100.0, 1e-4));
      expect(doc.compositions[refA.precompIndex!].height, closeTo(100.0, 1e-4));
      expect(doc.compositions[refB.precompIndex!].width, closeTo(160.0, 1e-4));
      expect(doc.compositions[refB.precompIndex!].height, closeTo(80.0, 1e-4));
      expect(sharedAsset['w'], equals(100));
      expect(sharedAsset['h'], equals(100));
      _roundTrip(doc);
    });

    test(
        'guide layers (guide: true / 1) are skipped from rendering but work as parent transforms',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            ind: 1,
            nm: 'GuideBool',
            guide: true,
            ks: _defaultKs(p: _staticProp(<double>[50, 75, 0])),
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
          _shapeLayer(
            ind: 2,
            nm: 'GuideInt',
            guideRaw: 1,
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
          _shapeLayer(
            ind: 3,
            nm: 'ChildOfGuide',
            parent: 1,
            ks: _defaultKs(p: _staticProp(<double>[10, 20, 0])),
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final List<IrNode> nodes = doc.compositions.first.nodes;
      expect(
        nodes.where((IrNode n) => n.kind == NodeKind.shape).length,
        equals(1),
      );
      expect(
        nodes.any(
          (IrNode n) =>
              n.kind == NodeKind.group &&
              (n.transform.posX - 50.0).abs() < 1e-4 &&
              (n.transform.posY - 75.0).abs() < 1e-4,
        ),
        isTrue,
      );
    });

    test('non-precomp layer sr does not double-stretch exported keyframe times',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            ind: 1,
            nm: 'Stretched',
            sr: 0.2,
            st: 10.0,
            ks: _defaultKs(r: _linearScalar(0, 90, t0: 30, t1: 34)),
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final IrTrack rotTrack = doc.animations.first.tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.rotation,
      );
      // Bodymovin/AE already exports non-precomp layer keyframes in composition
      // frame coordinates (`package:lottie` base_layer.dart:563).
      expect(rotTrack.keyframes.first.frame, closeTo(30.0, 1e-4));
      expect(rotTrack.keyframes.last.frame, closeTo(34.0, 1e-4));
    });

    test(
        '_applyAutoOrient avoids double-subdivision and produces accurate tangent rotation',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            ao: 1,
            ks: _defaultKs(
              p: <String, Object?>{
                'a': 1,
                'k': <Object?>[
                  <String, Object?>{
                    't': 0,
                    's': <double>[0, 0, 0],
                    'to': <double>[50, 0, 0],
                    'ti': <double>[0, -50, 0],
                    'o': <String, Object?>{'x': 0.33, 'y': 0.33},
                    'i': <String, Object?>{'x': 0.67, 'y': 0.67},
                  },
                  <String, Object?>{
                    't': 30,
                    's': <double>[100, 100, 0],
                  },
                ],
              },
            ),
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final IrTrack rotTrack = doc.animations.first.tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.rotation,
      );
      expect(rotTrack.keyframes.length, greaterThanOrEqualTo(5));
      expect(rotTrack.keyframes.length, lessThanOrEqualTo(50));
      expect(rotTrack.keyframes.first.scalarValue, closeTo(0.0, 0.15));
      expect(
        rotTrack.keyframes.last.scalarValue,
        closeTo(math.pi / 2, 0.15),
      );
    });

    test(
        '_applyLottieSlots does not mutate caller JSON map (including split s/x/y)',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        slots: <String, Object?>{
          'fill_color': <String, Object?>{
            'p': _staticProp(<double>[0, 1, 0, 1]),
          },
          'split_pos': <String, Object?>{
            'p': <String, Object?>{
              's': true,
              'x': _staticProp(77),
              'y': _staticProp(88),
            },
          },
        },
        layers: <Object?>[
          _shapeLayer(
            ks: _defaultKs(
              p: <String, Object?>{
                'sid': 'split_pos',
                'a': 0,
                'k': <double>[10, 20, 0],
              },
            ),
            shapes: <Object?>[
              _shapeGroup(<Object?>[
                _rectShape(),
                <String, Object?>{
                  'ty': 'fl',
                  'nm': 'Fill',
                  'c': <String, Object?>{
                    'sid': 'fill_color',
                    'a': 0,
                    'k': <double>[1, 0, 0, 1],
                  },
                  'o': _staticProp(100),
                },
              ]),
            ],
          ),
        ],
      );

      final String beforeJson = jsonEncode(lottie);
      final IrDocument doc = frontend.compileMap(lottie);
      final String afterJson = jsonEncode(lottie);

      expect(afterJson, equals(beforeJson));
      expect(doc.paints.first.color, equals(0xFF00FF00));
      expect(doc.compositions.first.nodes.first.transform.posX,
          closeTo(77.0, 1e-4));
      expect(doc.compositions.first.nodes.first.transform.posY,
          closeTo(88.0, 1e-4));
    });

    test(
        'throws FormatException on non-object JSON roots and cyclic parent layer chains',
        () {
      expect(() => frontend.compileJson('[]'), throwsFormatException);
      expect(() => frontend.compileJson('123'), throwsFormatException);
      expect(() => frontend.compileJson('null'), throwsFormatException);
      expect(() => frontend.compileJson('"hello"'), throwsFormatException);

      final Map<String, Object?> selfCycle = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            ind: 1,
            parent: 1,
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
        ],
      );
      expect(() => frontend.compileMap(selfCycle), throwsFormatException);

      final Map<String, Object?> twoCycle = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            ind: 1,
            parent: 2,
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
          _shapeLayer(
            ind: 2,
            parent: 1,
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
        ],
      );
      expect(() => frontend.compileMap(twoCycle), throwsFormatException);
    });
  });

  group('T5.2: Geometric modifiers, masks, layer effects/styles & text', () {
    test(
        'mm (modes 2..5), op, zz, pb, and tw propagate into child gr subgroups',
        () {
      for (final int mmMode in <int>[2, 3, 4, 5]) {
        final Map<String, Object?> lottieMm = _baseLottie(
          layers: <Object?>[
            _shapeLayer(
              shapes: <Object?>[
                _shapeGroup(<Object?>[
                  _shapeGroup(<Object?>[
                    _rectShape(w: 40, h: 40),
                  ], tr: _groupTransform(p: _staticProp(<double>[-10, 0]))),
                  _shapeGroup(<Object?>[
                    _rectShape(w: 40, h: 40),
                  ], tr: _groupTransform(p: _staticProp(<double>[10, 0]))),
                  <String, Object?>{'ty': 'mm', 'mm': mmMode},
                  _solidFill(),
                ]),
              ],
            ),
          ],
        );
        final IrDocument docMm = frontend.compileMap(lottieMm);
        final List<IrNode> shapeNodes = docMm.compositions.first.nodes
            .where((IrNode n) => n.kind == NodeKind.shape)
            .toList();
        expect(
          shapeNodes.length,
          equals(1),
          reason: 'mm mode $mmMode merges into 1 shape',
        );
        expect(
          docMm.geometries[shapeNodes.first.geometryIds.first].kind,
          equals(GeometryKind.staticPath),
        );
      }

      for (final Map<String, Object?> mod in <Map<String, Object?>>[
        <String, Object?>{
          'ty': 'op',
          'a': _staticProp(8),
          'lj': 1,
          'ml': _staticProp(4),
        },
        <String, Object?>{
          'ty': 'zz',
          's': _staticProp(6),
          'r': _staticProp(3),
          'pt': _staticProp(1),
        },
        <String, Object?>{'ty': 'pb', 'a': _staticProp(40)},
        <String, Object?>{
          'ty': 'tw',
          'a': _staticProp(45),
          'c': _staticProp(<double>[0, 0]),
        },
      ]) {
        final Map<String, Object?> lottieMod = _baseLottie(
          layers: <Object?>[
            _shapeLayer(
              shapes: <Object?>[
                _shapeGroup(<Object?>[
                  _shapeGroup(
                      <Object?>[_rectShape(w: 40, h: 40), _solidFill()]),
                  mod,
                ]),
              ],
            ),
          ],
        );
        final IrDocument docMod = frontend.compileMap(lottieMod);
        final IrNode shapeNode = docMod.compositions.first.nodes.firstWhere(
          (IrNode n) => n.kind == NodeKind.shape,
        );
        final IrGeometry geom = docMod.geometries[shapeNode.geometryIds.first];
        expect(
          geom.kind,
          equals(GeometryKind.staticPath),
          reason:
              '${mod['ty']} must modify child subgroup geometry to staticPath',
        );
        expect(geom.coordinates.isNotEmpty, isTrue);
      }
    });

    test(
        'morphPath inputs work in _applyGeometricShapeModifier and animated mm',
        () {
      final Map<String, Object?> animPath = <String, Object?>{
        'ty': 'sh',
        'ks': <String, Object?>{
          'a': 1,
          'k': <Object?>[
            <String, Object?>{
              't': 0,
              's': <Object?>[_squarePathData(20)],
              'o': <String, Object?>{'x': 0.33, 'y': 0.33},
              'i': <String, Object?>{'x': 0.67, 'y': 0.67},
            },
            <String, Object?>{
              't': 30,
              's': <Object?>[_squarePathData(40)],
            },
          ],
        },
      };

      final Map<String, Object?> lottieOp = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            shapes: <Object?>[
              _shapeGroup(<Object?>[
                animPath,
                <String, Object?>{
                  'ty': 'op',
                  'a': _staticProp(5),
                  'lj': 1,
                  'ml': _staticProp(4),
                },
                _solidFill(),
              ]),
            ],
          ),
        ],
      );
      final IrDocument docOp = frontend.compileMap(lottieOp);
      expect(docOp.geometries.first.kind, equals(GeometryKind.morphPath));
      final IrTrack opTrack = docOp.animations.first.tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.pathVertices,
      );
      expect(opTrack.keyframes.length, greaterThanOrEqualTo(2));
      expect(
        opTrack.keyframes.first.floatListValue,
        isNot(equals(opTrack.keyframes.last.floatListValue)),
      );
      _roundTrip(docOp);

      final Map<String, Object?> lottieMmAnim = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            shapes: <Object?>[
              _shapeGroup(<Object?>[
                animPath,
                _rectShape(w: 30, h: 30, p: _staticProp(<double>[15, 0])),
                <String, Object?>{'ty': 'mm', 'mm': 2},
                _solidFill(),
              ]),
            ],
          ),
        ],
      );
      final IrDocument docMmAnim = frontend.compileMap(lottieMmAnim);
      expect(docMmAnim.geometries.first.kind, equals(GeometryKind.morphPath));
      final IrTrack mmTrack = docMmAnim.animations.first.tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.pathVertices,
      );
      expect(mmTrack.keyframes.length, greaterThanOrEqualTo(2));
      _roundTrip(docMmAnim);
    });

    test(
        'geometric modifiers honor cubic easing, hold keyframes, and animated ml/pt/c',
        () {
      Map<String, Object?> buildEasedOp(bool hold) => _baseLottie(
            layers: <Object?>[
              _shapeLayer(
                shapes: <Object?>[
                  _shapeGroup(<Object?>[
                    _rectShape(w: 40, h: 40),
                    <String, Object?>{
                      'ty': 'op',
                      'a': <String, Object?>{
                        'a': 1,
                        'k': <Object?>[
                          <String, Object?>{
                            't': 0,
                            's': <double>[0],
                            if (hold)
                              'h': 1
                            else ...<String, Object?>{
                              'o': <String, Object?>{'x': 0.95, 'y': 0.0},
                              'i': <String, Object?>{'x': 1.0, 'y': 0.05},
                            },
                          },
                          <String, Object?>{
                            't': 30,
                            's': <double>[20],
                          },
                        ],
                      },
                      'lj': 1,
                      'ml': _staticProp(4),
                    },
                    _solidFill(),
                  ]),
                ],
              ),
            ],
          );

      final IrDocument docHold = frontend.compileMap(buildEasedOp(true));
      final IrTrack holdTrack = docHold.animations.first.tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.pathVertices,
      );
      final IrKeyframe midHold = holdTrack.keyframes.firstWhere(
        (IrKeyframe k) => k.frame > 0 && k.frame < 29,
      );
      expect(
        midHold.floatListValue!.first,
        closeTo(holdTrack.keyframes.first.floatListValue!.first, 1e-3),
      );

      final IrDocument docCubic = frontend.compileMap(buildEasedOp(false));
      final IrTrack cubicTrack = docCubic.animations.first.tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.pathVertices,
      );
      final IrKeyframe midCubic = cubicTrack.keyframes.reduce(
        (IrKeyframe a, IrKeyframe b) =>
            (a.frame - 15).abs() < (b.frame - 15).abs() ? a : b,
      );
      final double maxAbsMid =
          midCubic.floatListValue!.map((double v) => v.abs()).reduce(math.max);
      expect(maxAbsMid, lessThan(26.0));

      for (final Map<String, Object?> animMod in <Map<String, Object?>>[
        <String, Object?>{
          'ty': 'op',
          'a': _staticProp(10),
          'lj': 1,
          'ml': _linearScalar(1, 8),
        },
        <String, Object?>{
          'ty': 'zz',
          's': _staticProp(8),
          'r': _staticProp(2),
          'pt': _linearScalar(1, 2),
        },
        <String, Object?>{
          'ty': 'tw',
          'a': _staticProp(60),
          'c': <String, Object?>{
            'a': 1,
            'k': <Object?>[
              <String, Object?>{
                't': 0,
                's': <double>[-20, 0],
                'o': <String, Object?>{'x': 0.33, 'y': 0.33},
                'i': <String, Object?>{'x': 0.67, 'y': 0.67},
              },
              <String, Object?>{
                't': 30,
                's': <double>[20, 0],
              },
            ],
          },
        },
      ]) {
        final IrDocument doc = frontend.compileMap(
          _baseLottie(
            layers: <Object?>[
              _shapeLayer(
                shapes: <Object?>[
                  _shapeGroup(<Object?>[
                    _rectShape(w: 40, h: 40),
                    animMod,
                    _solidFill(),
                  ]),
                ],
              ),
            ],
          ),
        );
        expect(
          doc.geometries.first.kind,
          equals(GeometryKind.morphPath),
          reason:
              '${animMod['ty']} with animated secondary prop must emit morphPath',
        );
        expect(
          doc.animations.first.tracks.any(
            (IrTrack t) => t.property == AnimatedProperty.pathVertices,
          ),
          isTrue,
        );
      }
    });

    test(
        'applyTwistModifier preserves open paths and keeps closed paths closed',
        () {
      final IrGeometry openLine = IrGeometry(
        kind: GeometryKind.staticPath,
        verbs: <int>[PathVerb.moveTo, PathVerb.lineTo],
        coordinates: <double>[-50, 0, 50, 0],
      );
      final IrGeometry twistedOpen = applyTwistModifier(
        openLine,
        angleDegrees: 90,
        centerX: 0,
        centerY: 0,
      );
      expect(twistedOpen.verbs.contains(PathVerb.close), isFalse);
      expect(twistedOpen.verbs.first, equals(PathVerb.moveTo));
      expect(twistedOpen.coordinates.length, greaterThanOrEqualTo(4));

      final IrGeometry closedSquare = IrGeometry(
        kind: GeometryKind.staticPath,
        verbs: <int>[
          PathVerb.moveTo,
          PathVerb.lineTo,
          PathVerb.lineTo,
          PathVerb.lineTo,
          PathVerb.close,
        ],
        coordinates: <double>[-20, -20, 20, -20, 20, 20, -20, 20],
      );
      final IrGeometry twistedClosed = applyTwistModifier(
        closedSquare,
        angleDegrees: 90,
        centerX: 0,
        centerY: 0,
      );
      expect(twistedClosed.verbs.contains(PathVerb.close), isTrue);
    });

    test(
        'translucent/animated opacity on multi-mask layers and layers with tt > 0',
        () {
      final Map<String, Object?> multiMaskLottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            masksProperties: <Object?>[
              <String, Object?>{
                'mode': 'a',
                'inv': false,
                'pt': _staticProp(_squarePathData(30)),
                'o': _staticProp(50),
                'x': _staticProp(0),
              },
              <String, Object?>{
                'mode': 's',
                'inv': false,
                'pt': _staticProp(_squarePathData(15)),
                'o': _linearScalar(0, 100),
                'x': _staticProp(0),
              },
            ],
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(w: 80, h: 80), _solidFill()]),
            ],
          ),
        ],
      );

      final IrDocument docMulti = frontend.compileMap(multiMaskLottie);
      final List<IrNode> multiNodes = docMulti.compositions.first.nodes;
      expect(
        multiNodes
            .any((IrNode n) => n.isMatteSource && n.kind == NodeKind.group),
        isTrue,
      );
      expect(
        multiNodes.any((IrNode n) => n.matteMode == MatteMode.alpha),
        isTrue,
      );
      expect(
        docMulti.animations.first.tracks.any(
          (IrTrack t) => t.property == AnimatedProperty.opacity,
        ),
        isTrue,
      );
      _roundTrip(docMulti);

      final Map<String, Object?> ttPlusMask = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            ind: 1,
            nm: 'TrackMatteSrc',
            td: 1,
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(w: 60, h: 60), _solidFill()]),
            ],
          ),
          _shapeLayer(
            ind: 2,
            nm: 'ContentWithBoth',
            tt: 1,
            masksProperties: <Object?>[
              <String, Object?>{
                'mode': 'a',
                'inv': false,
                'pt': _staticProp(_squarePathData(25)),
                'o': _staticProp(60),
                'x': _staticProp(0),
              },
            ],
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(w: 80, h: 80), _solidFill()]),
            ],
          ),
        ],
      );

      final IrDocument docBoth = frontend.compileMap(ttPlusMask);
      final List<IrNode> bothNodes = docBoth.compositions.first.nodes;
      expect(
        bothNodes.where((IrNode n) => n.isMatteSource).length,
        greaterThanOrEqualTo(2),
      );
      expect(
        bothNodes.where((IrNode n) => n.matteMode != MatteMode.none).length,
        greaterThanOrEqualTo(2),
      );
      _roundTrip(docBoth);
    });

    test(
        '_applyAutoOrient forwards rotation onto single translucent mask matte node',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            ao: 1,
            ks: _defaultKs(
              p: <String, Object?>{
                'a': 1,
                'k': <Object?>[
                  <String, Object?>{
                    't': 0,
                    's': <double>[0, 0, 0],
                    'o': <String, Object?>{'x': 0.33, 'y': 0.33},
                    'i': <String, Object?>{'x': 0.67, 'y': 0.67},
                  },
                  <String, Object?>{
                    't': 30,
                    's': <double>[100, 100, 0],
                  },
                ],
              },
            ),
            masksProperties: <Object?>[
              <String, Object?>{
                'mode': 'a',
                'inv': false,
                'pt': _staticProp(_squarePathData(20)),
                'o': _staticProp(50),
                'x': _staticProp(0),
              },
            ],
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final IrNode maskMatte = doc.compositions.first.nodes.firstWhere(
        (IrNode n) => n.isMatteSource,
      );
      final bool hasMaskAutoOrientRot = doc.animations.first.tracks.any(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.node &&
            t.targetId == maskMatte.id &&
            t.property == AnimatedProperty.rotation,
      );
      expect(hasMaskAutoOrientRot, isTrue);
    });

    test('mask expansion (x) works on animated masks (static and animated x)',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            masksProperties: <Object?>[
              <String, Object?>{
                'mode': 'a',
                'inv': false,
                'pt': <String, Object?>{
                  'a': 1,
                  'k': <Object?>[
                    <String, Object?>{
                      't': 0,
                      's': <Object?>[_squarePathData(20)],
                      'o': <String, Object?>{'x': 0.33, 'y': 0.33},
                      'i': <String, Object?>{'x': 0.67, 'y': 0.67},
                    },
                    <String, Object?>{
                      't': 30,
                      's': <Object?>[_squarePathData(30)],
                    },
                  ],
                },
                'o': _staticProp(100),
                'x': _linearScalar(5, 15),
              },
            ],
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final IrNode maskNode = doc.compositions.first.nodes.firstWhere(
        (IrNode n) => n.masks.isNotEmpty,
      );
      final int maskGeomId = maskNode.masks.first.geometryId;
      final IrGeometry maskGeom = doc.geometries[maskGeomId];
      expect(maskGeom.kind, equals(GeometryKind.morphPath));
      final IrTrack maskTrack = doc.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.geometry &&
            t.targetId == maskGeomId &&
            t.property == AnimatedProperty.pathVertices,
      );
      final double max0 = maskTrack.keyframes.first.floatListValue!
          .map((double v) => v.abs())
          .reduce(math.max);
      final double max1 = maskTrack.keyframes.last.floatListValue!
          .map((double v) => v.abs())
          .reduce(math.max);
      expect(max0, closeTo(25.0, 1.0));
      expect(max1, closeTo(45.0, 1.0));
      _roundTrip(doc);
    });

    test(
        'matteMode is isolated from ancestor infinite-range transform wrappers',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            ind: 1,
            nm: 'ParentNull',
            ip: 0,
            op: 60,
            ks: _defaultKs(p: _staticProp(<double>[50, 50, 0])),
            shapes: <Object?>[],
          ),
          _shapeLayer(
            ind: 2,
            nm: 'MatteSource',
            td: 1,
            ip: 10,
            op: 40,
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
          _shapeLayer(
            ind: 3,
            nm: 'ParentedMatteTarget',
            parent: 1,
            tt: 1,
            ip: 10,
            op: 40,
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final IrNode matteTarget = doc.compositions.first.nodes.firstWhere(
        (IrNode n) => n.matteMode != MatteMode.none,
      );
      expect(matteTarget.inFrame, closeTo(10.0, 1e-4));
      expect(matteTarget.outFrame, closeTo(40.0, 1e-4));
      expect(matteTarget.parentId, equals(-1));
      _roundTrip(doc);
    });

    test('animated ef Tint (ty: 20) and Fill (ty: 21) emit effect tracks', () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            ef: <Object?>[
              <String, Object?>{
                'ty': 20,
                'nm': 'Tint',
                'ef': <Object?>[
                  <String, Object?>{
                    'v': _staticProp(<double>[0, 0, 0, 1])
                  },
                  <String, Object?>{
                    'v': _staticProp(<double>[1, 0, 0, 1])
                  },
                  <String, Object?>{'v': _linearScalar(0, 100)},
                ],
              },
              <String, Object?>{
                'ty': 21,
                'nm': 'Fill',
                'ef': <Object?>[
                  <String, Object?>{'v': _staticProp(0)},
                  <String, Object?>{'v': _staticProp(0)},
                  <String, Object?>{
                    'v': <String, Object?>{
                      'a': 1,
                      'k': <Object?>[
                        <String, Object?>{
                          't': 0,
                          's': <double>[1, 0, 0, 1],
                          'o': <String, Object?>{'x': 0.33, 'y': 0.33},
                          'i': <String, Object?>{'x': 0.67, 'y': 0.67},
                        },
                        <String, Object?>{
                          't': 30,
                          's': <double>[0, 0, 1, 1],
                        },
                      ],
                    },
                  },
                  <String, Object?>{'v': _staticProp(0)},
                  <String, Object?>{'v': _staticProp(0)},
                  <String, Object?>{'v': _staticProp(0)},
                  <String, Object?>{'v': _linearScalar(0.2, 1.0)},
                ],
              },
            ],
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final int tintId = doc.effects.indexWhere(
        (IrEffect e) => e.kind == EffectKind.tint,
      );
      final int fillId = doc.effects.indexWhere(
        (IrEffect e) => e.kind == EffectKind.fillOverlay,
      );
      expect(tintId, greaterThanOrEqualTo(0));
      expect(fillId, greaterThanOrEqualTo(0));

      final List<IrTrack> tracks = doc.animations.first.tracks;
      final IrTrack tintAmt = tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.effect &&
            t.targetId == tintId &&
            t.property == AnimatedProperty.opacity,
      );
      expect(tintAmt.keyframes.first.scalarValue, closeTo(0.0, 1e-4));
      expect(tintAmt.keyframes.last.scalarValue, closeTo(1.0, 1e-4));

      final IrTrack fillCol = tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.effect &&
            t.targetId == fillId &&
            t.property == AnimatedProperty.color,
      );
      expect(fillCol.keyframes.first.colorValue, equals(0xFFFF0000));
      expect(fillCol.keyframes.last.colorValue, equals(0xFF0000FF));

      final IrTrack fillOp = tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.effect &&
            t.targetId == fillId &&
            t.property == AnimatedProperty.opacity,
      );
      expect(fillOp.keyframes.first.scalarValue, closeTo(0.2, 1e-4));
      expect(fillOp.keyframes.last.scalarValue, closeTo(1.0, 1e-4));
      _roundTrip(doc);
    });

    test(
        'Gaussian Blur (ty: 29) honors Blur Dimensions H (2), V (3), and H&V (1)',
        () {
      IrDocument compileBlur(int dim) => frontend.compileMap(
            _baseLottie(
              layers: <Object?>[
                _shapeLayer(
                  ef: <Object?>[
                    <String, Object?>{
                      'ty': 29,
                      'nm': 'Gaussian Blur',
                      'ef': <Object?>[
                        <String, Object?>{'v': _linearScalar(6, 18)},
                        <String, Object?>{'v': _staticProp(dim)},
                      ],
                    },
                  ],
                  shapes: <Object?>[
                    _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
                  ],
                ),
              ],
            ),
          );

      final IrDocument docH = compileBlur(2);
      expect(docH.effects.first.params[0], greaterThan(0));
      expect(docH.effects.first.params[1], equals(0.0));
      expect(
        docH.animations.first.tracks.map((IrTrack t) => t.property),
        equals(<AnimatedProperty>[AnimatedProperty.blurSigmaX]),
      );

      final IrDocument docV = compileBlur(3);
      expect(docV.effects.first.params[0], equals(0.0));
      expect(docV.effects.first.params[1], greaterThan(0));
      expect(
        docV.animations.first.tracks.map((IrTrack t) => t.property),
        equals(<AnimatedProperty>[AnimatedProperty.blurSigmaY]),
      );

      final IrDocument docHV = compileBlur(1);
      expect(docHV.effects.first.params[0], greaterThan(0));
      expect(docHV.effects.first.params[1], greaterThan(0));
      expect(
        docHV.animations.first.tracks.map((IrTrack t) => t.property).toSet(),
        equals(<AnimatedProperty>{
          AnimatedProperty.blurSigmaX,
          AnimatedProperty.blurSigmaY,
        }),
      );
    });

    test(
        'Drop Shadow (ty: 25) shadowOnly lowers to colorMatrix + gaussianBlur + offset',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            ks: _defaultKs(p: _staticProp(<double>[100, 100, 0])),
            ef: <Object?>[
              <String, Object?>{
                'ty': 25,
                'nm': 'Drop Shadow',
                'ef': <Object?>[
                  <String, Object?>{
                    'v': _staticProp(<double>[0, 0, 1, 1])
                  },
                  <String, Object?>{'v': _staticProp(128)},
                  <String, Object?>{'v': _staticProp(90)},
                  <String, Object?>{'v': _staticProp(10)},
                  <String, Object?>{'v': _staticProp(8)},
                  <String, Object?>{'v': _staticProp(1)},
                ],
              },
            ],
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      expect(
        doc.effects.any((IrEffect e) => e.kind == EffectKind.dropShadow),
        isFalse,
      );
      expect(
        doc.effects.any((IrEffect e) => e.kind == EffectKind.colorMatrix),
        isTrue,
      );
      expect(
        doc.effects.any((IrEffect e) => e.kind == EffectKind.gaussianBlur),
        isTrue,
      );
      expect(
        doc.compositions.first.nodes.first.transform.posX,
        closeTo(110.0, 1e-3),
      );
      expect(
        doc.compositions.first.nodes.first.transform.posY,
        closeTo(100.0, 1e-3),
      );
      _roundTrip(doc);
    });

    test(
        'linear color effects Tritone (ty: 24) and Levels (ty: 26) map to EffectKind.colorMatrix',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            ef: <Object?>[
              <String, Object?>{
                'ty': 24,
                'nm': 'Tritone',
                'ef': <Object?>[
                  <String, Object?>{
                    'v': _staticProp(<double>[1, 1, 1, 1])
                  },
                  <String, Object?>{
                    'v': _staticProp(<double>[0.5, 0.25, 0.0, 1])
                  },
                  <String, Object?>{
                    'v': _staticProp(<double>[0, 0, 0, 1])
                  },
                  <String, Object?>{'v': _staticProp(0)},
                ],
              },
              <String, Object?>{
                'ty': 26,
                'nm': 'Levels',
                'ef': <Object?>[
                  <String, Object?>{
                    'mn': 'ADBE Pro Levels2-0004',
                    'v': _staticProp(0.2)
                  },
                  <String, Object?>{
                    'mn': 'ADBE Pro Levels2-0005',
                    'v': _staticProp(0.8)
                  },
                  <String, Object?>{
                    'mn': 'ADBE Pro Levels2-0006',
                    'v': _staticProp(1.0)
                  },
                  <String, Object?>{
                    'mn': 'ADBE Pro Levels2-0007',
                    'v': _staticProp(0.1)
                  },
                  <String, Object?>{
                    'mn': 'ADBE Pro Levels2-0008',
                    'v': _staticProp(0.9)
                  },
                ],
              },
            ],
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final List<IrEffect> matrices = doc.effects
          .where((IrEffect e) => e.kind == EffectKind.colorMatrix)
          .toList();
      expect(matrices.length, equals(2));
      expect(matrices[0].params.length, equals(20));
      expect(matrices[1].params.length, equals(20));
      expect(matrices[1].params[0], closeTo(4.0 / 3.0, 1e-3));
      _roundTrip(doc);
    });

    test(
        'Layer Styles sy (ty: 1 Drop Shadow and ty: 7 Color Overlay) lower statically and animated',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            sy: <Object?>[
              <String, Object?>{
                'ty': 1,
                'nm': 'Drop Shadow',
                'c': _staticProp(<double>[0, 0, 0, 1]),
                'o': _staticProp(75),
                'a': _staticProp(180),
                'd': _linearScalar(4, 16),
                's': _linearScalar(2, 10),
              },
              <String, Object?>{
                'ty': 7,
                'nm': 'Color Overlay',
                'c': <String, Object?>{
                  'a': 1,
                  'k': <Object?>[
                    <String, Object?>{
                      't': 0,
                      's': <double>[1, 0, 0, 1],
                      'o': <String, Object?>{'x': 0.33, 'y': 0.33},
                      'i': <String, Object?>{'x': 0.67, 'y': 0.67},
                    },
                    <String, Object?>{
                      't': 30,
                      's': <double>[0, 1, 0, 1],
                    },
                  ],
                },
                'o': _linearScalar(25, 100),
              },
            ],
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final int dsId = doc.effects.indexWhere(
        (IrEffect e) => e.kind == EffectKind.dropShadow,
      );
      final int coId = doc.effects.indexWhere(
        (IrEffect e) => e.kind == EffectKind.fillOverlay,
      );
      expect(dsId, greaterThanOrEqualTo(0));
      expect(coId, greaterThanOrEqualTo(0));

      expect(doc.effects[dsId].params[0], closeTo(4.0, 1e-3));
      expect(doc.effects[dsId].params[1], closeTo(0.0, 1e-3));

      final List<IrTrack> tracks = doc.animations.first.tracks;
      expect(
        tracks.any(
          (IrTrack t) =>
              t.targetKind == TrackTargetKind.effect &&
              t.targetId == dsId &&
              t.property == AnimatedProperty.position,
        ),
        isTrue,
      );
      expect(
        tracks.any(
          (IrTrack t) =>
              t.targetKind == TrackTargetKind.effect &&
              t.targetId == dsId &&
              t.property == AnimatedProperty.blurSigmaX,
        ),
        isTrue,
      );
      expect(
        tracks.any(
          (IrTrack t) =>
              t.targetKind == TrackTargetKind.effect &&
              t.targetId == coId &&
              t.property == AnimatedProperty.color,
        ),
        isTrue,
      );
      final IrTrack coOp = tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.effect &&
            t.targetId == coId &&
            t.property == AnimatedProperty.opacity,
      );
      expect(coOp.keyframes.first.scalarValue, closeTo(0.25, 1e-4));
      expect(coOp.keyframes.last.scalarValue, closeTo(1.0, 1e-4));
      _roundTrip(doc);
    });

    test(
        'text supports animated t.d.k keyframes, sz[1] boxHeight, of stroke-over-fill, and full j justification',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        fonts: <String, Object?>{
          'list': <Object?>[
            <String, Object?>{
              'fName': 'Sans',
              'fFamily': 'Sans',
              'fStyle': 'Regular',
            },
          ],
        },
        layers: <Object?>[
          <String, Object?>{
            'ddd': 0,
            'ind': 1,
            'ty': 5,
            'nm': 'AnimText',
            'sr': 1,
            'ks': _defaultKs(),
            'ip': 0,
            'op': 60,
            'st': 0,
            't': <String, Object?>{
              'd': <String, Object?>{
                'k': <Object?>[
                  <String, Object?>{
                    't': 0,
                    's': <String, Object?>{
                      't': 'Hello',
                      'f': 'Sans',
                      's': 24,
                      'j': 4,
                      'fc': <double>[1, 0, 0, 1],
                      'sc': <double>[0, 0, 0, 1],
                      'sw': 2,
                      'of': false,
                      'ps': <double>[0, 0],
                      'sz': <double>[180, 90],
                    },
                  },
                  <String, Object?>{
                    't': 30,
                    's': <String, Object?>{
                      't': 'World',
                      'f': 'Sans',
                      's': 24,
                      'j': 4,
                      'fc': <double>[0, 1, 0, 1],
                      'sc': <double>[0, 0, 0, 1],
                      'sw': 2,
                      'of': false,
                      'ps': <double>[0, 0],
                      'sz': <double>[180, 90],
                    },
                  },
                ],
              },
            },
          },
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      expect(doc.textConfigs.length, equals(2));
      expect(doc.textConfigs[0].boxWidth, closeTo(180.0, 1e-4));
      expect(doc.textConfigs[0].boxHeight, closeTo(90.0, 1e-4));
      expect(doc.textConfigs[0].textAlign, equals(2));
      expect(doc.textConfigs[0].strokePaintId, isNotNull);
      expect(doc.textConfigs[0].fillPaintId, isNull);
      expect(doc.textConfigs[1].fillPaintId, isNotNull);
      expect(doc.textConfigs[1].strokePaintId, isNull);

      final List<IrTrack> textValTracks = doc.animations.first.tracks
          .where(
            (IrTrack t) =>
                t.targetKind == TrackTargetKind.textRun &&
                t.property == AnimatedProperty.textValue,
          )
          .toList();
      expect(textValTracks.length, equals(2));
      expect(textValTracks.first.keyframes[0].stringValue, equals('Hello'));
      expect(textValTracks.first.keyframes[1].stringValue, equals('World'));

      final VectorAnimationData decoded = _roundTrip(doc);
      expect(decoded.strings, containsAll(<String>['Hello', 'World']));
      final TrackData decodedTextTrack = decoded.animations.first.tracks
          .firstWhere(
              (TrackData t) => t.property == AnimatedProperty.textValue);
      final int s0 = decodedTextTrack.keyframes[0].intValue;
      final int s1 = decodedTextTrack.keyframes[1].intValue;
      expect(decoded.strings[s0], equals('Hello'));
      expect(decoded.strings[s1], equals('World'));

      // Full justification (j = 6) on vector glyphs spreads words across boxWidth.
      final Map<String, Object?> glyphLottie = _baseLottie(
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
          <String, Object?>{
            'ch': 'A',
            'fFamily': 'VecFont',
            'style': 'Regular',
            'size': 100,
            'w': 50,
            'data': <String, Object?>{
              'shapes': <Object?>[
                <String, Object?>{
                  'ty': 'sh',
                  'ks': _staticProp(_squarePathData(20)),
                },
              ],
            },
          },
          <String, Object?>{
            'ch': ' ',
            'fFamily': 'VecFont',
            'style': 'Regular',
            'size': 100,
            'w': 20,
            'data': <String, Object?>{'shapes': <Object?>[]},
          },
        ],
        layers: <Object?>[
          <String, Object?>{
            'ddd': 0,
            'ind': 1,
            'ty': 5,
            'nm': 'JustifiedGlyphs',
            'sr': 1,
            'ks': _defaultKs(),
            'ip': 0,
            'op': 60,
            'st': 0,
            't': <String, Object?>{
              'd': <String, Object?>{
                'k': <Object?>[
                  <String, Object?>{
                    't': 0,
                    's': <String, Object?>{
                      't': 'A A',
                      'f': 'VecFont',
                      's': 100,
                      'j': 6,
                      'fc': <double>[1, 1, 1, 1],
                      'ps': <double>[0, 0],
                      'sz': <double>[200, 120],
                    },
                  },
                ],
              },
            },
          },
        ],
      );

      final IrDocument docGlyph = frontend.compileMap(glyphLottie);
      final IrNode textLayer = docGlyph.compositions.first.nodes.firstWhere(
        (IrNode n) => n.name == 'JustifiedGlyphs',
      );
      final List<IrNode> glyphGroups = docGlyph.compositions.first.nodes
          .where(
            (IrNode n) =>
                n.kind == NodeKind.group && n.parentId == textLayer.id,
          )
          .toList();
      expect(glyphGroups.length, equals(2));
      expect(glyphGroups[0].transform.posX, closeTo(0.0, 1e-2));
      expect(glyphGroups[1].transform.posX, closeTo(150.0, 1e-2));
    });

    test('dotLottie extracts f/*.ttf and f/*.otf embedded fonts into doc.fonts',
        () {
      final Uint8List fakeTtf =
          Uint8List.fromList(<int>[0, 1, 0, 0, 1, 2, 3, 4]);
      final Uint8List fakeOtf =
          Uint8List.fromList(<int>[0x4F, 0x54, 0x54, 0x4F, 5, 6, 7, 8]);
      final Map<String, Object?> lottie = _baseLottie(
        fonts: <String, Object?>{
          'list': <Object?>[
            <String, Object?>{
              'fName': 'CustomSans',
              'fFamily': 'CustomSans',
              'fStyle': 'Regular',
            },
            <String, Object?>{
              'fName': 'DisplaySerif',
              'fFamily': 'DisplaySerif',
              'fStyle': 'Bold',
            },
          ],
        },
        layers: <Object?>[
          _shapeLayer(
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
        ],
      );

      final Archive archive = Archive();
      final List<int> animBytes = utf8.encode(jsonEncode(lottie));
      archive.addFile(
          ArchiveFile('animations/main.json', animBytes.length, animBytes));
      archive.addFile(ArchiveFile('f/CustomSans.ttf', fakeTtf.length, fakeTtf));
      archive
          .addFile(ArchiveFile('f/DisplaySerif.otf', fakeOtf.length, fakeOtf));
      final Uint8List zipBytes =
          Uint8List.fromList(ZipEncoder().encode(archive));

      final IrDocument doc = frontend.compileDotLottie(zipBytes);
      expect(doc.fonts.length, equals(2));
      expect(
        doc.fonts.any(
          (IrFontAsset f) =>
              f.name == 'CustomSans' &&
              f.bytes.length == fakeTtf.length &&
              f.bytes[0] == 0,
        ),
        isTrue,
      );
      expect(
        doc.fonts.any(
          (IrFontAsset f) =>
              f.name == 'DisplaySerif' &&
              f.bytes.length == fakeOtf.length &&
              f.bytes[0] == 0x4F,
        ),
        isTrue,
      );

      final VectorAnimationData decoded = _roundTrip(doc);
      expect(decoded.fonts.length, equals(2));
    });

    test('negative precomp sr lowers to reversed linear timeRemap track', () {
      final Map<String, Object?> lottie = _baseLottie(
        fr: 30.0,
        ip: 0.0,
        op: 60.0,
        assets: <Object?>[
          <String, Object?>{
            'id': 'comp_rev',
            'layers': <Object?>[
              _shapeLayer(
                ind: 1,
                shapes: <Object?>[
                  _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
                ],
              ),
            ],
          },
        ],
        layers: <Object?>[
          <String, Object?>{
            'ddd': 0,
            'ind': 1,
            'ty': 0,
            'nm': 'RevPrecomp',
            'refId': 'comp_rev',
            'sr': -2.0,
            'st': 60.0,
            'ip': 0,
            'op': 60,
            'w': 200,
            'h': 200,
            'ks': _defaultKs(),
          },
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final IrTrack remap = doc.animations.first.tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.timeRemap,
      );
      // (f0 - st) / sr / fps = (0 - 60) / -2 / 30 = 1.0s
      // (f1 - st) / sr / fps = (60 - 60) / -2 / 30 = 0.0s
      expect(remap.keyframes.first.scalarValue, closeTo(1.0, 1e-4));
      expect(remap.keyframes.last.scalarValue, closeTo(0.0, 1e-4));
    });

    test(
        'animated Drop Shadow shadowOnly offsets animated layer position track',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        layers: <Object?>[
          _shapeLayer(
            ks: _defaultKs(p: _staticProp(<double>[100, 100, 0])),
            ef: <Object?>[
              <String, Object?>{
                'ty': 25,
                'nm': 'Drop Shadow',
                'ef': <Object?>[
                  <String, Object?>{
                    'v': _staticProp(<double>[0, 0, 0, 1])
                  },
                  <String, Object?>{'v': _staticProp(255)},
                  <String, Object?>{'v': _staticProp(90)},
                  <String, Object?>{'v': _linearScalar(0, 20)},
                  <String, Object?>{'v': _staticProp(4)},
                  <String, Object?>{'v': _staticProp(1)},
                ],
              },
            ],
            shapes: <Object?>[
              _shapeGroup(<Object?>[_rectShape(), _solidFill()]),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      final IrTrack posTrack = doc.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.node &&
            t.property == AnimatedProperty.position,
      );
      expect(posTrack.keyframes.first.vec2X, closeTo(100.0, 1e-2));
      expect(posTrack.keyframes.last.vec2X, closeTo(120.0, 1e-2));
      _roundTrip(doc);
    });

    test(
        'system font of: true (stroke-over-fill) stays single IrTextConfig with fill and stroke',
        () {
      final Map<String, Object?> lottie = _baseLottie(
        fonts: <String, Object?>{
          'list': <Object?>[
            <String, Object?>{
              'fName': 'Sans',
              'fFamily': 'Sans',
              'fStyle': 'Regular',
            },
          ],
        },
        layers: <Object?>[
          <String, Object?>{
            'ddd': 0,
            'ind': 1,
            'ty': 5,
            'nm': 'StrokeOverFill',
            'sr': 1,
            'ks': _defaultKs(),
            'ip': 0,
            'op': 60,
            'st': 0,
            't': <String, Object?>{
              'd': <String, Object?>{
                'k': <Object?>[
                  <String, Object?>{
                    't': 0,
                    's': <String, Object?>{
                      't': 'Hi',
                      'f': 'Sans',
                      's': 24,
                      'j': 5, // justify-last-center -> system align 1
                      'fc': <double>[1, 0, 0, 1],
                      'sc': <double>[0, 0, 0, 1],
                      'sw': 2,
                      'of': true,
                    },
                  },
                ],
              },
            },
          },
        ],
      );

      final IrDocument doc = frontend.compileMap(lottie);
      expect(doc.textConfigs.length, equals(1));
      expect(doc.textConfigs.first.textAlign, equals(1));
      expect(doc.textConfigs.first.fillPaintId, isNotNull);
      expect(doc.textConfigs.first.strokePaintId, isNotNull);
      _roundTrip(doc);
    });

    test(
        'all 80 LottieFiles conformance corpus JSONs compile and VANIM round-trip cleanly',
        () {
      final Directory root = Directory('../test_corpus/lottie_test_files/data');
      if (!root.existsSync()) return;
      final List<File> files = root
          .listSync(recursive: true)
          .whereType<File>()
          .where(
            (File f) =>
                f.path.endsWith('.json') && !f.path.endsWith('-meta.json'),
          )
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));
      expect(files.length, equals(80));
      for (final File file in files) {
        final IrDocument doc = frontend.compileJson(file.readAsStringSync());
        final VectorAnimationData decoded = _roundTrip(doc);
        expect(
          decoded.compositions.isNotEmpty,
          isTrue,
          reason: 'Failed on ${file.path}',
        );
      }
    });
  });
}
