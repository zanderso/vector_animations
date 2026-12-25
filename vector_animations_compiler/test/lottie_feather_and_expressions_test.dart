// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

Map<String, Object?> _rectMaskPath() => <String, Object?>{
      'a': 0,
      'k': <String, Object?>{
        'c': true,
        'v': <Object?>[
          <double>[20, 20],
          <double>[180, 20],
          <double>[180, 180],
          <double>[20, 180],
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
      },
    };

Map<String, Object?> _baseLottie({
  double fps = 60,
  double ip = 0,
  double op = 60,
  required List<Map<String, Object?>> layers,
}) =>
    <String, Object?>{
      'v': '5.9.0',
      'fr': fps,
      'ip': ip,
      'op': op,
      'w': 200,
      'h': 200,
      'layers': layers,
    };

Map<String, Object?> _shapeLayer({
  int ind = 1,
  double ip = 0,
  double op = 60,
  Map<String, Object?>? ks,
  List<Map<String, Object?>>? masks,
  Map<String, Object?>? fillColor,
}) =>
    <String, Object?>{
      'ty': 4,
      'ind': ind,
      'nm': 'Layer_$ind',
      'ip': ip,
      'op': op,
      if (masks != null) 'hasMask': true,
      if (masks != null) 'masksProperties': masks,
      'ks': ks ??
          <String, Object?>{
            'o': <String, Object?>{'a': 0, 'k': 100},
            'p': <String, Object?>{
              'a': 0,
              'k': <double>[100, 100],
            },
            'a': <String, Object?>{
              'a': 0,
              'k': <double>[0, 0],
            },
            's': <String, Object?>{
              'a': 0,
              'k': <double>[100, 100],
            },
            'r': <String, Object?>{'a': 0, 'k': 0},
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
            'k': <double>[120, 120],
          },
          'r': <String, Object?>{'a': 0, 'k': 0},
        },
        <String, Object?>{
          'ty': 'fl',
          'c': fillColor ??
              <String, Object?>{
                'a': 0,
                'k': <double>[1, 0, 0, 1],
              },
          'o': <String, Object?>{'a': 0, 'k': 100},
        },
      ],
    };

double _evalScalarAt(IrTrack track, double frame) {
  final List<IrKeyframe> kfs = track.keyframes;
  if (frame <= kfs.first.frame) return kfs.first.scalarValue;
  if (frame >= kfs.last.frame) return kfs.last.scalarValue;
  for (int i = 0; i + 1 < kfs.length; i++) {
    final IrKeyframe a = kfs[i];
    final IrKeyframe b = kfs[i + 1];
    if (frame <= b.frame) {
      final double u = (b.frame - a.frame) > 1e-6
          ? (frame - a.frame) / (b.frame - a.frame)
          : 0.0;
      return a.scalarValue + (b.scalarValue - a.scalarValue) * u;
    }
  }
  return kfs.last.scalarValue;
}

(double, double) _evalVec2At(IrTrack track, double frame) {
  final List<IrKeyframe> kfs = track.keyframes;
  if (frame <= kfs.first.frame) return (kfs.first.vec2X, kfs.first.vec2Y);
  if (frame >= kfs.last.frame) return (kfs.last.vec2X, kfs.last.vec2Y);
  for (int i = 0; i + 1 < kfs.length; i++) {
    final IrKeyframe a = kfs[i];
    final IrKeyframe b = kfs[i + 1];
    if (frame <= b.frame) {
      final double u = (b.frame - a.frame) > 1e-6
          ? (frame - a.frame) / (b.frame - a.frame)
          : 0.0;
      return (
        a.vec2X + (b.vec2X - a.vec2X) * u,
        a.vec2Y + (b.vec2Y - a.vec2Y) * u,
      );
    }
  }
  return (kfs.last.vec2X, kfs.last.vec2Y);
}

IrTrack _findTrack(IrDocument doc, AnimatedProperty prop) =>
    doc.animations.first.tracks.firstWhere(
      (IrTrack t) => t.property == prop,
    );

void main() {
  const LottieFrontend frontend = LottieFrontend();
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  group('Lottie mask feathering (rawMask["f"])', () {
    test('static feathered mask routes through alpha matte with gaussianBlur',
        () {
      final IrDocument doc = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(
              masks: <Map<String, Object?>>[
                <String, Object?>{
                  'mode': 'a',
                  'inv': false,
                  'o': <String, Object?>{'a': 0, 'k': 100},
                  'f': <String, Object?>{
                    'a': 0,
                    'k': <double>[12, 6],
                  },
                  'pt': _rectMaskPath(),
                },
              ],
            ),
          ],
        ),
      );

      final IrComposition comp = doc.compositions.first;
      final IrNode target = comp.nodes.firstWhere(
        (IrNode n) => n.name == 'Layer_1',
      );
      expect(target.masks, isEmpty);
      expect(target.matteMode, MatteMode.alpha);
      expect(target.matteSourceNodeId, greaterThanOrEqualTo(0));

      final IrNode matteNode = comp.nodes[target.matteSourceNodeId];
      expect(matteNode.isMatteSource, isTrue);
      expect(matteNode.effectIds, hasLength(1));

      final IrEffect blurFx = doc.effects[matteNode.effectIds.first];
      expect(blurFx.kind, EffectKind.gaussianBlur);
      expect(blurFx.params, <double>[6.0, 3.0]);

      // End-to-end VANIM codec + Flutter GPU compilation must succeed.
      final String jsonStr = jsonEncode(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(
              masks: <Map<String, Object?>>[
                <String, Object?>{
                  'mode': 'a',
                  'inv': false,
                  'o': <String, Object?>{'a': 0, 'k': 100},
                  'f': <String, Object?>{
                    'a': 0,
                    'k': <double>[12, 6],
                  },
                  'pt': _rectMaskPath(),
                },
              ],
            ),
          ],
        ),
      );
      final CompilationResult res = compiler.compileLottieJson(jsonStr);
      final VectorAnimationData decoded = codec.decode(res.bytes);
      expect(
        decoded.effects
            .any((EffectData e) => e.kind == EffectKind.gaussianBlur),
        isTrue,
      );
    });

    test('zero feather keeps fast hard vector mask path without blur effect',
        () {
      final IrDocument doc = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(
              masks: <Map<String, Object?>>[
                <String, Object?>{
                  'mode': 'a',
                  'inv': false,
                  'o': <String, Object?>{'a': 0, 'k': 100},
                  'f': <String, Object?>{
                    'a': 0,
                    'k': <double>[0, 0],
                  },
                  'pt': _rectMaskPath(),
                },
              ],
            ),
          ],
        ),
      );

      final IrNode target = doc.compositions.first.nodes.firstWhere(
        (IrNode n) => n.name == 'Layer_1',
      );
      expect(target.masks, hasLength(1));
      expect(target.matteMode, MatteMode.none);
      expect(doc.effects, isEmpty);
    });

    test('animated feathered mask attaches blurSigmaX and blurSigmaY tracks',
        () {
      final IrDocument doc = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(
              masks: <Map<String, Object?>>[
                <String, Object?>{
                  'mode': 'a',
                  'inv': false,
                  'o': <String, Object?>{'a': 0, 'k': 100},
                  'f': <String, Object?>{
                    'a': 1,
                    'k': <Object?>[
                      <String, Object?>{
                        't': 0,
                        's': <double>[0, 0],
                      },
                      <String, Object?>{
                        't': 30,
                        's': <double>[20, 10],
                      },
                    ],
                  },
                  'pt': _rectMaskPath(),
                },
              ],
            ),
          ],
        ),
      );

      final IrNode target = doc.compositions.first.nodes.firstWhere(
        (IrNode n) => n.name == 'Layer_1',
      );
      expect(target.matteMode, MatteMode.alpha);
      final IrNode matteNode =
          doc.compositions.first.nodes[target.matteSourceNodeId];
      expect(matteNode.effectIds, hasLength(1));
      final int fxId = matteNode.effectIds.first;
      expect(doc.effects[fxId].kind, EffectKind.gaussianBlur);

      final IrTrack sigmaX = doc.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.effect &&
            t.targetId == fxId &&
            t.property == AnimatedProperty.blurSigmaX,
      );
      final IrTrack sigmaY = doc.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.effect &&
            t.targetId == fxId &&
            t.property == AnimatedProperty.blurSigmaY,
      );
      expect(_evalScalarAt(sigmaX, 0), closeTo(0.0, 1e-4));
      expect(_evalScalarAt(sigmaX, 30), closeTo(10.0, 1e-4));
      expect(_evalScalarAt(sigmaY, 0), closeTo(0.0, 1e-4));
      expect(_evalScalarAt(sigmaY, 30), closeTo(5.0, 1e-4));
    });

    test(
        'multi-mask with one feathered mask routes cleanly through matte group',
        () {
      final IrDocument doc = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(
              masks: <Map<String, Object?>>[
                <String, Object?>{
                  'mode': 'a',
                  'inv': false,
                  'o': <String, Object?>{'a': 0, 'k': 100},
                  'f': <String, Object?>{
                    'a': 0,
                    'k': <double>[0, 0],
                  },
                  'pt': _rectMaskPath(),
                },
                <String, Object?>{
                  'mode': 'a',
                  'inv': false,
                  'o': <String, Object?>{'a': 0, 'k': 100},
                  'f': <String, Object?>{
                    'a': 0,
                    'k': <double>[16, 8],
                  },
                  'pt': _rectMaskPath(),
                },
              ],
            ),
          ],
        ),
      );

      final IrComposition comp = doc.compositions.first;
      final IrNode target =
          comp.nodes.firstWhere((IrNode n) => n.name == 'Layer_1');
      expect(target.matteMode, MatteMode.alpha);
      final IrNode matteGroup = comp.nodes[target.matteSourceNodeId];
      expect(matteGroup.kind, NodeKind.group);
      expect(matteGroup.isMatteSource, isTrue);

      final List<IrNode> matteChildren =
          comp.nodes.where((IrNode n) => n.parentId == matteGroup.id).toList();
      expect(matteChildren, hasLength(2));
      expect(matteChildren[0].effectIds, isEmpty);
      expect(matteChildren[1].effectIds, hasLength(1));
      final IrEffect fx = doc.effects[matteChildren[1].effectIds.first];
      expect(fx.kind, EffectKind.gaussianBlur);
      expect(fx.params, <double>[8.0, 4.0]);
    });

    test('scalar and split-dimension mask feathering and expression feathering',
        () {
      final IrDocument doc = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(
              ind: 1,
              masks: <Map<String, Object?>>[
                <String, Object?>{
                  'mode': 's',
                  'inv': false,
                  'o': <String, Object?>{'a': 0, 'k': 100},
                  'f': <String, Object?>{
                    'a': 0,
                    'k': <double>[10],
                  },
                  'pt': _rectMaskPath(),
                },
              ],
            ),
            _shapeLayer(
              ind: 2,
              masks: <Map<String, Object?>>[
                <String, Object?>{
                  'mode': 'a',
                  'inv': false,
                  'o': <String, Object?>{'a': 0, 'k': 100},
                  'f': <String, Object?>{
                    'a': 0,
                    'k': <double>[0, 0],
                    'x':
                        '[linear(time, 0, 1, 0, 20), linear(time, 0, 1, 0, 10)]',
                  },
                  'pt': _rectMaskPath(),
                },
              ],
            ),
          ],
        ),
      );

      final IrNode layer1 = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'Layer_1');
      expect(layer1.matteMode, MatteMode.alphaInverted);
      final IrNode m1 = doc.compositions.first.nodes[layer1.matteSourceNodeId];
      expect(doc.effects[m1.effectIds.first].params, <double>[5.0, 5.0]);

      final IrNode layer2 = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'Layer_2');
      expect(layer2.matteMode, MatteMode.alpha);
      final IrNode m2 = doc.compositions.first.nodes[layer2.matteSourceNodeId];
      final int fx2 = m2.effectIds.first;
      final IrTrack sx = doc.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.effect &&
            t.targetId == fx2 &&
            t.property == AnimatedProperty.blurSigmaX,
      );
      expect(_evalScalarAt(sx, 0), closeTo(0.0, 1e-3));
      expect(_evalScalarAt(sx, 60), closeTo(10.0, 1e-3));
    });
  });

  group('After Effects JS expressions: loopOut & loopIn', () {
    Map<String, Object?> twoKeyRotation(String expr,
            {double t0 = 0, double t1 = 20}) =>
        <String, Object?>{
          'o': <String, Object?>{'a': 0, 'k': 100},
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[100, 100],
          },
          'a': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[100, 100],
          },
          'r': <String, Object?>{
            'a': 1,
            'k': <Object?>[
              <String, Object?>{
                't': t0,
                's': <double>[0],
              },
              <String, Object?>{
                't': t1,
                's': <double>[100],
              },
            ],
            'x': expr,
          },
        };

    double degAt(IrDocument doc, double frame) =>
        _evalScalarAt(_findTrack(doc, AnimatedProperty.rotation), frame) *
        180.0 /
        math.pi;

    test('loopOut("cycle") and loop_out() repeat [0..20] across [0..60]', () {
      final IrDocument doc = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(ks: twoKeyRotation('loopOut("cycle")')),
          ],
        ),
      );
      expect(degAt(doc, 0), closeTo(0.0, 0.2));
      expect(degAt(doc, 10), closeTo(50.0, 0.2));
      expect(degAt(doc, 25), closeTo(25.0, 0.5));
      expect(degAt(doc, 30), closeTo(50.0, 0.5));
      expect(degAt(doc, 50), closeTo(50.0, 0.5));

      final IrDocument bmDoc = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(
                ks: twoKeyRotation(r'var $bm_rt; $bm_rt = loop_out();')),
          ],
        ),
      );
      expect(degAt(bmDoc, 30), closeTo(50.0, 0.5));
    });

    test('loopOut("pingpong") bounces smoothly and compacts linear spans', () {
      final IrDocument doc = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(ks: twoKeyRotation('loopOut("pingpong")')),
          ],
        ),
      );
      final IrTrack tr = _findTrack(doc, AnimatedProperty.rotation);
      expect(tr.keyframes.length, lessThanOrEqualTo(6));
      expect(degAt(doc, 0), closeTo(0.0, 0.2));
      expect(degAt(doc, 20), closeTo(100.0, 0.2));
      expect(degAt(doc, 30), closeTo(50.0, 0.2));
      expect(degAt(doc, 40), closeTo(0.0, 0.2));
      expect(degAt(doc, 50), closeTo(50.0, 0.2));
      expect(degAt(doc, 60), closeTo(100.0, 0.2));
    });

    test('loopOut("offset") accumulates keyframe delta each cycle', () {
      final IrDocument doc = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(ks: twoKeyRotation('loopOut("offset")')),
          ],
        ),
      );
      expect(degAt(doc, 0), closeTo(0.0, 0.2));
      expect(degAt(doc, 20), closeTo(100.0, 0.2));
      expect(degAt(doc, 40), closeTo(200.0, 0.2));
      expect(degAt(doc, 60), closeTo(300.0, 0.2));
    });

    test('loopOut("continue") extrapolates incoming velocity linearly', () {
      final IrDocument doc = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(ks: twoKeyRotation('loopOut("continue")')),
          ],
        ),
      );
      expect(degAt(doc, 20), closeTo(100.0, 0.2));
      expect(degAt(doc, 40), closeTo(200.0, 0.5));
      expect(degAt(doc, 60), closeTo(300.0, 0.5));
    });

    test(
        'loopIn("cycle"), loopIn("pingpong"), loopIn("offset"), loopIn("continue")',
        () {
      final IrDocument cyc = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(ks: twoKeyRotation('loopIn("cycle")', t0: 40, t1: 60)),
          ],
        ),
      );
      expect(degAt(cyc, 10), closeTo(50.0, 0.5));
      expect(degAt(cyc, 30), closeTo(50.0, 0.5));
      expect(degAt(cyc, 50), closeTo(50.0, 0.5));

      final IrDocument pp = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(
              ks: twoKeyRotation('loopIn("pingpong")', t0: 40, t1: 60),
            ),
          ],
        ),
      );
      expect(degAt(pp, 40), closeTo(0.0, 0.2));
      expect(degAt(pp, 30), closeTo(50.0, 0.2));
      expect(degAt(pp, 20), closeTo(100.0, 0.2));
      expect(degAt(pp, 0), closeTo(0.0, 0.2));

      final IrDocument off = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(ks: twoKeyRotation('loopIn("offset")', t0: 40, t1: 60)),
          ],
        ),
      );
      expect(degAt(off, 40), closeTo(0.0, 0.2));
      expect(degAt(off, 20), closeTo(-100.0, 0.2));
      expect(degAt(off, 0), closeTo(-200.0, 0.2));

      final IrDocument cont = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(
              ks: twoKeyRotation('loopIn("continue")', t0: 40, t1: 60),
            ),
          ],
        ),
      );
      expect(degAt(cont, 40), closeTo(0.0, 0.2));
      expect(degAt(cont, 20), closeTo(-100.0, 0.5));
      expect(degAt(cont, 0), closeTo(-200.0, 0.5));
    });
  });

  group('After Effects JS expressions: wiggle, interp, Math, vec2 & color', () {
    test('wiggle(2, 20) on scalar and vec2 is deterministic and bounded', () {
      Map<String, Object?> buildDoc() => _baseLottie(
            op: 120,
            layers: <Map<String, Object?>>[
              _shapeLayer(
                op: 120,
                ks: <String, Object?>{
                  'o': <String, Object?>{
                    'a': 0,
                    'k': 50,
                    'x': 'wiggle(2, 20)',
                  },
                  'p': <String, Object?>{
                    'a': 0,
                    'k': <double>[100, 150],
                    'x': 'wiggle(2, 20, 2, 0.5)',
                  },
                  'a': <String, Object?>{
                    'a': 0,
                    'k': <double>[0, 0],
                  },
                  's': <String, Object?>{
                    'a': 0,
                    'k': <double>[100, 100],
                  },
                  'r': <String, Object?>{'a': 0, 'k': 0},
                },
              ),
            ],
          );

      final IrDocument d1 = frontend.compileMap(buildDoc());
      final IrDocument d2 = frontend.compileMap(buildDoc());

      final IrTrack op1 = _findTrack(d1, AnimatedProperty.opacity);
      final IrTrack op2 = _findTrack(d2, AnimatedProperty.opacity);
      expect(op1.keyframes.length, op2.keyframes.length);
      expect(op1.keyframes.length, greaterThan(4));

      double minOp = double.infinity;
      double maxOp = -double.infinity;
      for (int i = 0; i < op1.keyframes.length; i++) {
        expect(op1.keyframes[i].scalarValue, op2.keyframes[i].scalarValue);
        final double v = op1.keyframes[i].scalarValue;
        expect(v, inInclusiveRange(0.29, 0.71));
        if (v < minOp) minOp = v;
        if (v > maxOp) maxOp = v;
      }
      expect(maxOp - minOp, greaterThan(0.05));

      final IrTrack pos1 = _findTrack(d1, AnimatedProperty.position);
      final IrTrack pos2 = _findTrack(d2, AnimatedProperty.position);
      expect(pos1.keyframes.length, pos2.keyframes.length);
      expect(pos1.keyframes.length, greaterThan(4));
      bool xDiffersFromY = false;
      for (int i = 0; i < pos1.keyframes.length; i++) {
        expect(pos1.keyframes[i].vec2X, pos2.keyframes[i].vec2X);
        expect(pos1.keyframes[i].vec2Y, pos2.keyframes[i].vec2Y);
        final double dx = pos1.keyframes[i].vec2X - 100.0;
        final double dy = pos1.keyframes[i].vec2Y - 150.0;
        expect(dx.abs(), lessThanOrEqualTo(31.0));
        expect(dy.abs(), lessThanOrEqualTo(31.0));
        if ((dx - dy).abs() > 0.5) xDiffersFromY = true;
      }
      expect(xDiffersFromY, isTrue);
    });

    test('linear, ease, easeIn, easeOut, and clamp (3-arg & 5-arg)', () {
      IrTrack compileRot(String expr) {
        final IrDocument doc = frontend.compileMap(
          _baseLottie(
            layers: <Map<String, Object?>>[
              _shapeLayer(
                ks: <String, Object?>{
                  'o': <String, Object?>{'a': 0, 'k': 100},
                  'p': <String, Object?>{
                    'a': 0,
                    'k': <double>[100, 100],
                  },
                  'a': <String, Object?>{
                    'a': 0,
                    'k': <double>[0, 0],
                  },
                  's': <String, Object?>{
                    'a': 0,
                    'k': <double>[100, 100],
                  },
                  'r': <String, Object?>{'a': 0, 'k': 0, 'x': expr},
                },
              ),
            ],
          ),
        );
        return _findTrack(doc, AnimatedProperty.rotation);
      }

      double deg(IrTrack t, double f) => _evalScalarAt(t, f) * 180.0 / math.pi;

      final IrTrack lin = compileRot('linear(time, 0, 1, 0, 100)');
      expect(lin.keyframes.length, 2); // Collinear reduction!
      expect(deg(lin, 0), closeTo(0.0, 0.1));
      expect(deg(lin, 30), closeTo(50.0, 0.1));
      expect(deg(lin, 60), closeTo(100.0, 0.1));

      final IrTrack lin3 = compileRot('linear(time, 0, 100)');
      expect(deg(lin3, 30), closeTo(50.0, 0.1));

      final IrTrack ez = compileRot('ease(time, 0, 1, 0, 100)');
      final IrTrack ezIn = compileRot('easeIn(time, 0, 1, 0, 100)');
      final IrTrack ezOut = compileRot('easeOut(time, 0, 1, 0, 100)');
      expect(deg(ez, 0), closeTo(0.0, 0.1));
      expect(deg(ez, 30), closeTo(50.0, 0.2));
      expect(deg(ez, 60), closeTo(100.0, 0.1));
      expect(deg(ezIn, 30), lessThan(deg(lin, 30)));
      expect(deg(ezOut, 30), greaterThan(deg(lin, 30)));

      final IrTrack cl = compileRot('clamp(time * 200, 20, 80)');
      expect(deg(cl, 0), closeTo(20.0, 0.1));
      expect(deg(cl, 15), closeTo(50.0, 0.2));
      expect(deg(cl, 60), closeTo(80.0, 0.1));
    });

    test(
        'Math.*, \$bm_rt, ternary, if/else, vec2, color, index, numKeys, key(n), valueAtTime',
        () {
      final IrDocument doc = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(
              ind: 3,
              ks: <String, Object?>{
                'o': <String, Object?>{
                  'a': 0,
                  'k': 100,
                  'x': 'var a = 20; a += time >= 0.5 ? 60 : 10; a;',
                },
                'p': <String, Object?>{
                  'a': 0,
                  'k': <double>[10, 20],
                  'x':
                      'clamp([value[0] + time * 10, value[1] + index * 5], [0, 0], [500, 500])',
                },
                'a': <String, Object?>{
                  'a': 0,
                  'k': <double>[0, 0],
                },
                's': <String, Object?>{
                  'a': 0,
                  'k': <double>[100, 100],
                  'x': r'var $bm_rt; $bm_rt = sum(value, mul([10, 20], time));',
                },
                'r': <String, Object?>{
                  'a': 0,
                  'k': 0,
                  'x': r'''
                    // sine wave with Math functions
                    var $bm_rt;
                    var s = Math.sin(time * Math.PI * 2) * 50;
                    if (Math.abs(s) >= 0) {
                      $bm_rt = Math.round(s * 100) / 100;
                    }
                  ''',
                },
              },
              fillColor: <String, Object?>{
                'a': 0,
                'k': <double>[1, 0, 0, 1],
                'x': 'linear(time, 0, 1, [1, 0, 0, 1], [0, 0, 1, 1])',
              },
            ),
            _shapeLayer(
              ind: 4,
              ks: <String, Object?>{
                'o': <String, Object?>{'a': 0, 'k': 100},
                'p': <String, Object?>{
                  'a': 0,
                  'k': <double>[0, 0],
                },
                'a': <String, Object?>{
                  'a': 0,
                  'k': <double>[0, 0],
                },
                's': <String, Object?>{
                  'a': 0,
                  'k': <double>[100, 100],
                },
                'r': <String, Object?>{
                  'a': 1,
                  'k': <Object?>[
                    <String, Object?>{
                      't': 0,
                      's': <double>[0],
                    },
                    <String, Object?>{
                      't': 30,
                      's': <double>[90],
                    },
                  ],
                  'x':
                      'numKeys >= 2 ? valueAtTime(time - 0.5) + key(1).time : value',
                },
              },
            ),
          ],
        ),
      );

      final IrTrack posTr = _findTrack(doc, AnimatedProperty.position);
      expect(_evalVec2At(posTr, 0).$1, closeTo(10.0, 0.1));
      expect(_evalVec2At(posTr, 0).$2, closeTo(35.0, 0.1)); // 20 + index(3)*5
      expect(_evalVec2At(posTr, 60).$1, closeTo(20.0, 0.1));

      final IrTrack scaleTr = _findTrack(doc, AnimatedProperty.scale);
      expect(_evalVec2At(scaleTr, 60).$1, closeTo(1.1, 1e-3));
      expect(_evalVec2At(scaleTr, 60).$2, closeTo(1.2, 1e-3));

      final IrTrack opTr = _findTrack(doc, AnimatedProperty.opacity);
      expect(_evalScalarAt(opTr, 0), closeTo(0.3, 0.01));
      expect(_evalScalarAt(opTr, 60), closeTo(0.8, 0.01));

      final IrTrack colorTr = _findTrack(doc, AnimatedProperty.color);
      expect(colorTr.keyframes.first.colorValue, 0xFFFF0000);
      expect(colorTr.keyframes.last.colorValue, 0xFF0000FF);

      // Layer 3's sine rotation track: at t = 0.25s (frame 15), sin(pi/2)*50 = 50 deg
      final IrNode layer3 = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'Layer_3');
      final IrTrack rot3 = doc.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == layer3.id && t.property == AnimatedProperty.rotation,
      );
      expect(_evalScalarAt(rot3, 15) * 180.0 / math.pi, closeTo(50.0, 0.5));
      expect(_evalScalarAt(rot3, 45) * 180.0 / math.pi, closeTo(-50.0, 0.5));

      // Layer 4's valueAtTime(time - 0.5): delayed by 30 frames!
      final IrNode layer4 = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'Layer_4');
      final IrTrack rot4 = doc.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == layer4.id && t.property == AnimatedProperty.rotation,
      );
      expect(_evalScalarAt(rot4, 0) * 180.0 / math.pi, closeTo(0.0, 0.2));
      expect(_evalScalarAt(rot4, 30) * 180.0 / math.pi, closeTo(0.0, 0.2));
      expect(_evalScalarAt(rot4, 60) * 180.0 / math.pi, closeTo(90.0, 0.2));
    });

    test('unsupported runtime APIs fail gracefully and preserve base keyframes',
        () {
      final IrDocument doc = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(
              ks: <String, Object?>{
                'o': <String, Object?>{
                  'a': 0,
                  'k': 100,
                  'x': 'effect("Slider")("Slider")',
                },
                'p': <String, Object?>{
                  'a': 1,
                  'k': <Object?>[
                    <String, Object?>{
                      't': 0,
                      's': <double>[10, 20],
                    },
                    <String, Object?>{
                      't': 30,
                      's': <double>[90, 120],
                    },
                  ],
                  'x': 'thisComp.layer("A").transform.position',
                },
                'a': <String, Object?>{
                  'a': 0,
                  'k': <double>[0, 0],
                },
                's': <String, Object?>{
                  'a': 0,
                  'k': <double>[100, 100],
                  'x': '@@@ invalid syntax !!!',
                },
                'r': <String, Object?>{
                  'a': 1,
                  'k': <Object?>[
                    <String, Object?>{
                      't': 0,
                      's': <double>[15],
                    },
                    <String, Object?>{
                      't': 30,
                      's': <double>[45],
                    },
                  ],
                  'x': '1 / 0',
                },
              },
            ),
          ],
        ),
      );

      final IrTrack posTr = _findTrack(doc, AnimatedProperty.position);
      expect(posTr.keyframes, hasLength(2));
      expect(_evalVec2At(posTr, 0), (10.0, 20.0));
      expect(_evalVec2At(posTr, 30), (90.0, 120.0));

      final IrTrack rotTr = _findTrack(doc, AnimatedProperty.rotation);
      expect(rotTr.keyframes, hasLength(2));
      expect(_evalScalarAt(rotTr, 0) * 180.0 / math.pi, closeTo(15.0, 1e-4));
      expect(_evalScalarAt(rotTr, 30) * 180.0 / math.pi, closeTo(45.0, 1e-4));
    });

    test('real Lottie corpus files with expressions compile cleanly', () {
      const List<String> corpusFiles = <String>[
        '../test_corpus/lottie/lf_ex_lottiefiles_bomb.json',
        '../test_corpus/lottie/lf_ex_lottiefiles_delivery_van.json',
        '../test_corpus/lottie/lf_ex_lottiefiles_cooking_app.json',
        '../test_corpus/lottie/lf_ex_lottiefiles_elephant_trunk_swing.json',
      ];
      for (final String path in corpusFiles) {
        final File file = File(path);
        if (!file.existsSync()) continue;
        final CompilationResult res = compiler.compileBytes(
          file.readAsBytesSync(),
        );
        final VectorAnimationData decoded = codec.decode(res.bytes);
        expect(decoded.animations, isNotEmpty, reason: 'Failed on $path');
        expect(
          decoded.animations.first.tracks,
          isNotEmpty,
          reason: 'Expected baked tracks on $path',
        );
      }

      // Real gallery asset: lottie_tint_truecosmos.json has 4 bodymovin
      // `mul(time, -150)` / `mul(time, 200)` expressions on Trim Paths `o`.
      final File trueCosmos = File(
        '../vector_animations/examples/gallery/assets/lottie_tint_truecosmos.json',
      );
      if (trueCosmos.existsSync()) {
        final IrDocument ir =
            frontend.compileJson(trueCosmos.readAsStringSync());
        final List<IrTrack> trimOffsets = ir.animations.first.tracks
            .where((IrTrack t) => t.property == AnimatedProperty.trimOffset)
            .toList();
        expect(trimOffsets.length, greaterThanOrEqualTo(4));
        for (final IrTrack tr in trimOffsets) {
          expect(tr.keyframes.length, greaterThanOrEqualTo(2));
        }
        final CompilationResult res =
            compiler.compileBytes(trueCosmos.readAsBytesSync());
        expect(codec.decode(res.bytes).animations, isNotEmpty);
      }
    });

    test('additional operators, Math.*, helpers, comments, and edge cases', () {
      final IrDocument doc = frontend.compileMap(
        _baseLottie(
          layers: <Map<String, Object?>>[
            _shapeLayer(
              ind: 1,
              ks: <String, Object?>{
                'o': <String, Object?>{
                  'a': 0,
                  'k': 100,
                  'x': r'''
                    /* block comment */
                    let a = 1e1, b = .5;
                    a -= 2;
                    a *= 2;
                    a /= 2;
                    const cond = (true && !false) || (1 === 2);
                    const s = 'ok\'s';
                    if (cond && s != '' && 1 < 2 && 2 <= 2 && 3 > 2 && 3 >= 3) {
                      const m = Math.min(Math.max(Math.floor(1.9), Math.ceil(0.1)), 10);
                      const trig = Math.cos(0) + Math.tan(0) + Math.asin(0) +
                          Math.acos(1) + Math.atan(0) + Math.atan2(0, 1);
                      const misc = Math.sqrt(4) + Math.pow(2, 2) + Math.exp(0) +
                          Math.log(Math.E) + Math.sign(-5) +
                          degreesToRadians(180) / Math.PI +
                          radiansToDegrees(Math.PI) / 180;
                      const bm = sub(div(mod(10, 4), 1), $bm_neg(1));
                      const len = length([3, 4]) + length([0, 0], [3, 4]) + length(-2);
                      return a + b + m + trig + misc + bm + len + time * 10;
                    }
                    return 0;
                  ''',
                },
                'p': <String, Object?>{
                  'a': 0,
                  'k': <double>[50, 50],
                  // Constant expression equal to static value skips emitting track
                  'x': '[50, 50]',
                },
                'a': <String, Object?>{
                  'a': 0,
                  'k': <double>[0, 0],
                  'x': '-value + [time * 2, time * 4]',
                },
                's': <String, Object?>{
                  'a': 0,
                  'k': <double>[100, 100],
                  'x': 'thisProperty.value + [thisProperty.numKeys, 0]',
                },
                'r': <String, Object?>{
                  'a': 1,
                  'k': <Object?>[
                    <String, Object?>{
                      't': 0,
                      's': <double>[0]
                    },
                    <String, Object?>{
                      't': 10,
                      's': <double>[30]
                    },
                    <String, Object?>{
                      't': 20,
                      's': <double>[90]
                    },
                  ],
                  'x': 'loopOut("cycle", 1) + key(1).index - 1',
                },
              },
              masks: <Map<String, Object?>>[
                <String, Object?>{
                  'mode': 'a',
                  'inv': false,
                  'o': <String, Object?>{'a': 0, 'k': 100},
                  'f': <String, Object?>{
                    's': true,
                    'x': <String, Object?>{'a': 0, 'k': -8},
                    'y': <String, Object?>{
                      'a': 1,
                      'k': <Object?>[
                        <String, Object?>{
                          't': 0,
                          's': <double>[-4]
                        },
                        <String, Object?>{
                          't': 30,
                          's': <double>[12]
                        },
                      ],
                    },
                  },
                  'pt': _rectMaskPath(),
                },
              ],
            ),
          ],
        ),
      );

      // Position expression equal to static [50, 50] must not emit redundant track.
      expect(
        doc.animations.first.tracks
            .where((IrTrack t) => t.property == AnimatedProperty.position),
        isEmpty,
      );
      // Rotation loopOut("cycle", 1) repeats [10..20] (30..90 deg) after frame 20.
      final IrTrack rot = _findTrack(doc, AnimatedProperty.rotation);
      expect(_evalScalarAt(rot, 25) * 180.0 / math.pi, closeTo(60.0, 0.5));
      // Opacity expression evaluated cleanly.
      final IrTrack op = _findTrack(doc, AnimatedProperty.opacity);
      expect(_evalScalarAt(op, 60), greaterThan(_evalScalarAt(op, 0)));
      // Negative feather keyframes were clamped non-negative.
      final IrTrack sigY = _findTrack(doc, AnimatedProperty.blurSigmaY);
      expect(_evalScalarAt(sigY, 0), greaterThanOrEqualTo(0.0));
      expect(_evalScalarAt(sigY, 30), closeTo(6.0, 1e-4));
    });
  });
}
