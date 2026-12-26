// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

IrDocument _doc({
  List<IrGeometry>? geometries,
  List<IrShader>? shaders,
  List<IrPaint>? paints,
  List<IrEffect>? effects,
  List<IrNode>? nodes,
  List<IrTrack>? tracks,
}) {
  final List<IrGeometry> geoms = geometries ??
      <IrGeometry>[
        IrGeometry(
          kind: GeometryKind.rect,
          params: <double>[10, 10, 80, 80, 0, 0],
        ),
      ];
  final List<IrPaint> ps = paints ??
      <IrPaint>[
        IrPaint(style: CodecPaintStyle.fill, color: 0xFFFF0000),
      ];
  final List<IrNode> ns = nodes ??
      <IrNode>[
        IrNode(
          id: 0,
          kind: NodeKind.shape,
          geometryIds: <int>[0],
          paintIds: <int>[0],
        ),
      ];
  return IrDocument(
    width: 100,
    height: 100,
    fps: 30,
    inPoint: 0,
    outPoint: 60,
    sourceFormat: 'test',
    geometries: geoms,
    shaders: shaders,
    paints: ps,
    effects: effects,
    compositions: <IrComposition>[
      IrComposition(width: 100, height: 100, nodes: ns),
    ],
    animations: <IrAnimation>[
      IrAnimation(fps: 30, inPoint: 0, outPoint: 60, tracks: tracks),
    ],
  );
}

IrGeometry _squarePath({double x = 10, double y = 10, double s = 80}) =>
    IrGeometry(
      kind: GeometryKind.staticPath,
      verbs: <int>[
        PathVerb.moveTo,
        PathVerb.lineTo,
        PathVerb.lineTo,
        PathVerb.lineTo,
        PathVerb.close,
      ],
      coordinates: <double>[x, y, x + s, y, x + s, y + s, x, y + s],
    );

List<IrNode> _tiledNodes(
  int count, {
  List<int> geometryIds = const <int>[0],
  List<int> paintIds = const <int>[0],
  List<int>? effectIds,
}) =>
    List<IrNode>.generate(
      count,
      (int i) => IrNode(
        id: i,
        kind: NodeKind.shape,
        transform: IrTransform(posX: (i % 4) * 24.0, posY: (i ~/ 4) * 24.0),
        geometryIds: geometryIds,
        paintIds: paintIds,
        effectIds: effectIds,
      ),
    );

void main() {
  group('GlslShaderBackend sweepGradient codegen', () {
    test('emits atan angle-to-t formula for full-circle and bounded sweeps',
        () {
      final IrDocument fullDoc = _doc(
        shaders: <IrShader>[
          IrShader(
            kind: ShaderKind.sweepGradient,
            startX: 50,
            startY: 50,
            colors: <int>[0xFFFF0000, 0xFF00FF00, 0xFF0000FF],
            stops: <double>[0.0, 0.5, 1.0],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
        ],
      );
      final GlslShaderOutput fullOut = const GlslShaderBackend().emit(fullDoc);
      expect(fullOut.warnings, isEmpty);
      expect(fullOut.glslSource, contains('float ang = atan(d.y, d.x);'));
      expect(fullOut.glslSource, contains('if (ang < 0.0) ang += 6.2831853;'));
      expect(fullOut.glslSource, contains('/ 6.2832;'));

      final IrDocument boundedDoc = _doc(
        shaders: <IrShader>[
          IrShader(
            kind: ShaderKind.sweepGradient,
            startX: 50,
            startY: 50,
            endX: 0.5,
            endY: 3.5,
            colors: <int>[0xFFFF0000, 0xFF0000FF],
            stops: <double>[0.0, 1.0],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
        ],
      );
      final GlslShaderOutput boundedOut =
          const GlslShaderBackend().emit(boundedDoc);
      expect(boundedOut.warnings, isEmpty);
      expect(boundedOut.glslSource, contains('(ang - 0.5) / 3.0;'));
    });

    test('supports animated sweep gradient center', () {
      final IrDocument doc = _doc(
        shaders: <IrShader>[
          IrShader(
            kind: ShaderKind.sweepGradient,
            startX: 25,
            startY: 25,
            endX: 0.0,
            endY: math.pi,
            colors: <int>[0xFFFF0000, 0xFF0000FF],
            stops: <double>[0.0, 1.0],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
        ],
        tracks: <IrTrack>[
          IrTrack(
            targetKind: TrackTargetKind.shader,
            targetId: 0,
            property: AnimatedProperty.gradientStart,
            valueType: KeyframeValueType.vec2,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.vec2,
                vec2X: 20,
                vec2Y: 20,
              ),
              IrKeyframe(
                frame: 30,
                valueType: KeyframeValueType.vec2,
                vec2X: 80,
                vec2Y: 80,
              ),
            ],
          ),
        ],
      );
      final GlslShaderOutput out = const GlslShaderBackend().emit(doc);
      expect(out.warnings, isEmpty);
      expect(out.glslSource, contains('vec4 grad_0(vec2 p, vec2 a, vec2 b)'));
      expect(out.glslSource, contains('vec2 d = p - a;'));
    });
  });

  group('GlslShaderBackend CodecTileMode.{repeated, mirror, decal}', () {
    test('emits repeated (fract), mirror (triangle wave), and decal (zero)',
        () {
      for (final ShaderKind kind in <ShaderKind>[
        ShaderKind.linearGradient,
        ShaderKind.radialGradient,
        ShaderKind.sweepGradient,
      ]) {
        final IrDocument repDoc = _doc(
          shaders: <IrShader>[
            IrShader(
              kind: kind,
              tileMode: CodecTileMode.repeated,
              startX: 20,
              startY: 20,
              endX: 80,
              endY: 80,
              radius: 30,
              colors: <int>[0xFFFF0000, 0xFF0000FF],
              stops: <double>[0.0, 1.0],
            ),
          ],
          paints: <IrPaint>[
            IrPaint(
                style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
          ],
        );
        final GlslShaderOutput repOut = const GlslShaderBackend().emit(repDoc);
        expect(repOut.warnings, isEmpty);
        expect(repOut.glslSource, contains('t = fract(t);'));

        final IrDocument mirDoc = _doc(
          shaders: <IrShader>[
            IrShader(
              kind: kind,
              tileMode: CodecTileMode.mirror,
              startX: 20,
              startY: 20,
              endX: 80,
              endY: 80,
              radius: 30,
              colors: <int>[0xFFFF0000, 0xFF0000FF],
              stops: <double>[0.0, 1.0],
            ),
          ],
          paints: <IrPaint>[
            IrPaint(
                style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
          ],
        );
        final GlslShaderOutput mirOut = const GlslShaderBackend().emit(mirDoc);
        expect(mirOut.warnings, isEmpty);
        expect(mirOut.glslSource, contains('float tm = mod(t, 2.0);'));
        expect(
            mirOut.glslSource, contains('t = (tm > 1.0) ? (2.0 - tm) : tm;'));

        final IrDocument decDoc = _doc(
          shaders: <IrShader>[
            IrShader(
              kind: kind,
              tileMode: CodecTileMode.decal,
              startX: 20,
              startY: 20,
              endX: 80,
              endY: 80,
              radius: 30,
              colors: <int>[0xFFFF0000, 0xFF0000FF],
              stops: <double>[0.0, 1.0],
            ),
          ],
          paints: <IrPaint>[
            IrPaint(
                style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
          ],
        );
        final GlslShaderOutput decOut = const GlslShaderBackend().emit(decDoc);
        expect(decOut.warnings, isEmpty);
        expect(
          decOut.glslSource,
          contains('if (t < 0.0 || t > 1.0) return vec4(0.0);'),
        );
      }
    });
  });

  group('GlslShaderBackend radial focal offsets', () {
    test('emits focal quadratic when focalX/focalY differ from center', () {
      final IrDocument focalDoc = _doc(
        shaders: <IrShader>[
          IrShader(
            kind: ShaderKind.radialGradient,
            startX: 50,
            startY: 50,
            radius: 40,
            focalX: 65,
            focalY: 42,
            focalRadius: 0,
            colors: <int>[0xFFFFFFFF, 0xFF000000],
            stops: <double>[0.0, 1.0],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
        ],
      );
      final GlslShaderOutput out = const GlslShaderBackend().emit(focalDoc);
      expect(out.warnings, isEmpty);
      expect(out.glslSource, contains('vec2 fOff = vec2(15.0, -8.0);'));
      expect(out.glslSource,
          contains('float fa = max(rad * rad - dot(fOff, fOff), 1e-6);'));
      expect(out.glslSource, contains('float fb = dot(d, fOff);'));
      expect(out.glslSource, contains('float fq = dot(d, d);'));
      expect(
        out.glslSource,
        contains('float t = (fb + sqrt(max(fb * fb + fa * fq, 0.0))) / fa;'),
      );
    });

    test('uses simple radial distance when focal matches center', () {
      final IrDocument centeredDoc = _doc(
        shaders: <IrShader>[
          IrShader(
            kind: ShaderKind.radialGradient,
            startX: 50,
            startY: 50,
            radius: 40,
            focalX: 50,
            focalY: 50,
            colors: <int>[0xFFFFFFFF, 0xFF000000],
            stops: <double>[0.0, 1.0],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
        ],
      );
      final GlslShaderOutput out = const GlslShaderBackend().emit(centeredDoc);
      expect(out.warnings, isEmpty);
      expect(out.glslSource, contains('float t = length(p - c) / rad;'));
      expect(out.glslSource, isNot(contains('fOff')));
    });
  });

  group('GlslShaderBackend compile-time static roundCorners baking', () {
    test(
        'bakes static roundCorners onto staticPath with curved segments and zero warnings',
        () {
      final IrDocument sharpDoc = _doc(geometries: <IrGeometry>[_squarePath()]);
      final IrDocument roundedDoc = _doc(
        geometries: <IrGeometry>[_squarePath()],
        effects: <IrEffect>[
          IrEffect(kind: EffectKind.roundCorners, params: <double>[12.0]),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[0],
          ),
        ],
      );

      final GlslShaderOutput sharpOut =
          const GlslShaderBackend().emit(sharpDoc);
      final GlslShaderOutput roundedOut =
          const GlslShaderBackend().emit(roundedDoc);

      expect(roundedOut.warnings, isEmpty);
      expect(sharpOut.segmentCount, equals(4));
      expect(roundedOut.segmentCount, greaterThan(sharpOut.segmentCount * 3));
      expect(roundedOut.glslSource, contains('sdPath_0_r1200'));
    });

    test(
        'bakes roundCorners on polystar, straight-cubic path, open path, rect, and tiled mode',
        () {
      // Polystar with static roundCorners bakes to rounded SEGS path.
      final IrDocument starDoc = _doc(
        geometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.polystar,
            params: <double>[1, 5, 50, 50, 40, 20, 0, 0, 0],
          ),
        ],
        effects: <IrEffect>[
          IrEffect(kind: EffectKind.roundCorners, params: <double>[6.0]),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[0],
          ),
        ],
      );
      final GlslShaderOutput starOut = const GlslShaderBackend().emit(starDoc);
      expect(starOut.warnings, isEmpty);
      expect(starOut.segmentCount, greaterThan(10));
      expect(starOut.glslSource, contains('sdPath_0_r600'));

      // Straight-cubic polygonal path + open subpath.
      final IrDocument straightCubicDoc = _doc(
        geometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.staticPath,
            verbs: <int>[
              PathVerb.moveTo,
              PathVerb.cubicTo,
              PathVerb.lineTo,
              PathVerb.close,
              PathVerb.moveTo,
              PathVerb.lineTo,
              PathVerb.lineTo,
            ],
            coordinates: <double>[
              10, 10,
              10, 10, 90, 10, 90, 10, // straight cubic
              50, 90,
              0, 0, 40, 0, 40, 40, // open L-shape
            ],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFFFFFFFF,
            strokeWidth: 2.0,
          ),
        ],
        effects: <IrEffect>[
          IrEffect(kind: EffectKind.roundCorners, params: <double>[8.0]),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[0],
          ),
        ],
      );
      final GlslShaderOutput cubicOut =
          const GlslShaderBackend().emit(straightCubicDoc);
      expect(cubicOut.warnings, isEmpty);
      expect(cubicOut.segmentCount, greaterThan(12));

      // Rect with static roundCorners applies max(..., roundRadius) in sdRRect
      // and bakes rounded rect when stroked with trimPath.
      final IrDocument rectDoc = _doc(
        effects: <IrEffect>[
          IrEffect(kind: EffectKind.roundCorners, params: <double>[10.0]),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[0],
          ),
        ],
      );
      final GlslShaderOutput rectOut = const GlslShaderBackend().emit(rectDoc);
      expect(rectOut.warnings, isEmpty);
      expect(rectOut.glslSource, contains('max(0.0, 10.0)'));

      // Tiled mode with static roundCorners on staticPath.
      final IrDocument tiledDoc = _doc(
        geometries: <IrGeometry>[_squarePath(x: 0, y: 0, s: 12)],
        effects: <IrEffect>[
          IrEffect(kind: EffectKind.roundCorners, params: <double>[3.0]),
        ],
        nodes: _tiledNodes(12, effectIds: <int>[0]),
      );
      final GlslShaderOutput tiledOut =
          const GlslShaderBackend().emit(tiledDoc);
      expect(tiledOut.warnings, isEmpty);
      expect(tiledOut.glslSource, contains('TILE_RANGE'));
      expect(tiledOut.segmentCount, greaterThan(12));
    });
  });

  group('GlslShaderBackend multi-segment dashArray support', () {
    test(
        'emits DASH_SPANS and evalDashMultiSegs for 4-entry and 6-entry dashes',
        () {
      final IrDocument dash4Doc = _doc(
        geometries: <IrGeometry>[_squarePath()],
        paints: <IrPaint>[
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFFFFFFFF,
            strokeWidth: 3.0,
            strokeCap: CodecStrokeCap.round,
            dashArray: <double>[8.0, 4.0, 2.0, 4.0],
          ),
        ],
      );
      final GlslShaderOutput out4 = const GlslShaderBackend().emit(dash4Doc);
      expect(out4.warnings, isEmpty);
      expect(out4.glslSource, contains('const vec2 DASH_SPANS[2]'));
      expect(out4.glslSource, contains('vec2(0.0,8.0)'));
      expect(out4.glslSource, contains('vec2(12.0,14.0)'));
      expect(out4.glslSource, contains('evalDashMultiSegs('));

      final IrDocument dash6ButtDoc = _doc(
        geometries: <IrGeometry>[_squarePath()],
        paints: <IrPaint>[
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFFFFFFFF,
            strokeWidth: 3.0,
            strokeCap: CodecStrokeCap.butt,
            dashArray: <double>[10.0, 3.0, 4.0, 3.0, 2.0, 3.0],
          ),
        ],
      );
      final GlslShaderOutput out6 =
          const GlslShaderBackend().emit(dash6ButtDoc);
      expect(out6.warnings, isEmpty);
      expect(out6.glslSource, contains('const vec2 DASH_SPANS[3]'));
      expect(out6.glslSource, contains('vec2(0.0,10.0)'));
      expect(out6.glslSource, contains('vec2(13.0,17.0)'));
      expect(out6.glslSource, contains('vec2(20.0,22.0)'));
      expect(out6.glslSource, contains('evalDashMultiSegsButt('));
    });

    test('duplicates odd-length dashArray per SVG/Canvas spec', () {
      // [8, 4, 2] -> [8, 4, 2, 8, 4, 2] -> spans (0,8), (12,14), (22,26), period 28.
      final IrDocument oddDoc = _doc(
        geometries: <IrGeometry>[_squarePath()],
        paints: <IrPaint>[
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFFFFFFFF,
            strokeWidth: 2.0,
            strokeCap: CodecStrokeCap.round,
            dashArray: <double>[8.0, 4.0, 2.0],
          ),
        ],
      );
      final GlslShaderOutput out = const GlslShaderBackend().emit(oddDoc);
      expect(out.warnings, isEmpty);
      expect(out.glslSource, contains('const vec2 DASH_SPANS[3]'));
      expect(out.glslSource, contains('vec2(0.0,8.0)'));
      expect(out.glslSource, contains('vec2(12.0,14.0)'));
      expect(out.glslSource, contains('vec2(22.0,26.0)'));
      expect(out.glslSource, contains('28.0'));
    });

    test(
        'supports animated 4-entry and odd 3-entry dashArray in direct and tiled modes',
        () {
      IrDocument makeAnimDashDoc({
        required List<double> kf0,
        required List<double> kf1,
        required CodecStrokeCap cap,
        required bool tiled,
      }) =>
          _doc(
            geometries: <IrGeometry>[
              _squarePath(x: 0, y: 0, s: tiled ? 12 : 80),
            ],
            paints: <IrPaint>[
              IrPaint(
                style: CodecPaintStyle.stroke,
                color: 0xFFFFFFFF,
                strokeWidth: 2.0,
                strokeCap: cap,
              ),
            ],
            nodes: tiled ? _tiledNodes(12) : null,
            tracks: <IrTrack>[
              IrTrack(
                targetKind: TrackTargetKind.paint,
                targetId: 0,
                property: AnimatedProperty.dashArray,
                valueType: KeyframeValueType.floatList,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: kf0,
                  ),
                  IrKeyframe(
                    frame: 30,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: kf1,
                  ),
                ],
              ),
            ],
          );

      final GlslShaderOutput directRound = const GlslShaderBackend().emit(
        makeAnimDashDoc(
          kf0: <double>[6.0, 3.0, 2.0, 3.0],
          kf1: <double>[10.0, 4.0, 4.0, 4.0],
          cap: CodecStrokeCap.round,
          tiled: false,
        ),
      );
      expect(directRound.warnings, isEmpty);
      expect(directRound.glslSource, contains('evalDashAnimSegs('));
      expect(directRound.glslSource, contains('_animDashSpan'));

      final GlslShaderOutput directButtOdd = const GlslShaderBackend().emit(
        makeAnimDashDoc(
          kf0: <double>[6.0, 3.0, 2.0],
          kf1: <double>[8.0, 4.0, 3.0],
          cap: CodecStrokeCap.butt,
          tiled: false,
        ),
      );
      expect(directButtOdd.warnings, isEmpty);
      expect(directButtOdd.glslSource, contains('evalDashAnimSegsButt('));

      final GlslShaderOutput tiledAnim = const GlslShaderBackend().emit(
        makeAnimDashDoc(
          kf0: <double>[6.0, 3.0, 2.0, 3.0],
          kf1: <double>[10.0, 4.0, 4.0, 4.0],
          cap: CodecStrokeCap.butt,
          tiled: true,
        ),
      );
      expect(tiledAnim.warnings, isEmpty);
      expect(tiledAnim.glslSource, contains('TILE_RANGE'));
      expect(tiledAnim.glslSource, contains('evalS01'));
      expect(tiledAnim.glslSource, contains('evalS23'));
      expect(tiledAnim.glslSource, contains('evalDashAnimSegsButt('));

      final GlslShaderOutput tiledStaticMulti = const GlslShaderBackend().emit(
        _doc(
          geometries: <IrGeometry>[_squarePath(x: 0, y: 0, s: 12)],
          paints: <IrPaint>[
            IrPaint(
              style: CodecPaintStyle.stroke,
              color: 0xFFFFFFFF,
              strokeWidth: 2.0,
              strokeCap: CodecStrokeCap.butt,
              dashArray: <double>[6.0, 2.0, 3.0, 2.0],
            ),
          ],
          nodes: _tiledNodes(12),
        ),
      );
      expect(tiledStaticMulti.warnings, isEmpty);
      expect(tiledStaticMulti.glslSource, contains('TILE_RANGE'));
      expect(tiledStaticMulti.glslSource, contains('evalDashMultiSegsButt('));
    });
  });

  group('GlslShaderBackend codegen compaction', () {
    test(
        'prunes unused core and W3C blend helpers while keeping transitive deps',
        () {
      final IrDocument simpleDoc = _doc(
        geometries: <IrGeometry>[_squarePath()],
        paints: <IrPaint>[
          IrPaint(
            style: CodecPaintStyle.fill,
            color: 0xFF336699,
            blendMode: CodecBlendMode.difference,
          ),
        ],
      );
      final GlslShaderOutput out = const GlslShaderBackend().emit(simpleDoc);
      expect(out.glslSource, contains('void segFillStep('));
      expect(out.glslSource, contains('float segDist2('));
      expect(out.glslSource, contains('vec4 blendDifference('));
      expect(out.glslSource, contains('vec4 _w3cComp('));
      expect(out.glslSource, contains('vec3 _unpremul('));
      // Unused helpers and unused blend modes are omitted.
      expect(out.glslSource, isNot(contains('float solveCubicY(')));
      expect(out.glslSource, isNot(contains('mat3 trsSkewMat(')));
      expect(out.glslSource, isNot(contains('float sdPolystar(')));
      expect(out.glslSource, isNot(contains('float dashSegDist2(')));
      expect(out.glslSource, isNot(contains('vec4 blendLuminosity(')));
      expect(out.glslSource, isNot(contains('float applyInterp(')));
    });

    test(
        'deduplicates shared SEGS ranges, morph poses, and identical tile buckets',
        () {
      final IrGeometry morphTri = IrGeometry(
        kind: GeometryKind.morphPath,
        verbs: <int>[
          PathVerb.moveTo,
          PathVerb.lineTo,
          PathVerb.lineTo,
          PathVerb.close,
        ],
        coordinates: <double>[0, 0, 10, 0, 5, 10],
      );
      final IrTrack morphTrack = IrTrack(
        targetKind: TrackTargetKind.geometry,
        targetId: 1,
        property: AnimatedProperty.pathVertices,
        valueType: KeyframeValueType.floatList,
        keyframes: <IrKeyframe>[
          IrKeyframe(
            frame: 0,
            valueType: KeyframeValueType.floatList,
            floatListValue: <double>[0, 0, 10, 0, 5, 10],
          ),
          IrKeyframe(
            frame: 20,
            valueType: KeyframeValueType.floatList,
            floatListValue: <double>[0, 0, 12, 0, 6, 12],
          ),
          // Repeat pose 0 and pose 1 to verify pose deduplication.
          IrKeyframe(
            frame: 40,
            valueType: KeyframeValueType.floatList,
            floatListValue: <double>[0, 0, 10, 0, 5, 10],
          ),
          IrKeyframe(
            frame: 60,
            valueType: KeyframeValueType.floatList,
            floatListValue: <double>[0, 0, 12, 0, 6, 12],
          ),
        ],
      );
      // 12 tiled nodes with both fill and stroke of the same closed square path
      // plus repeated morph poses.
      final IrDocument doc = _doc(
        geometries: <IrGeometry>[_squarePath(x: 0, y: 0, s: 10), morphTri],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFF0000),
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFF0000FF,
            strokeWidth: 2.0,
          ),
        ],
        nodes: <IrNode>[
          ..._tiledNodes(10, geometryIds: <int>[0], paintIds: <int>[0, 1]),
          IrNode(
            id: 10,
            kind: NodeKind.shape,
            geometryIds: <int>[1],
            paintIds: <int>[0],
          ),
          IrNode(
            id: 11,
            kind: NodeKind.shape,
            geometryIds: <int>[1],
            paintIds: <int>[1],
          ),
        ],
        tracks: <IrTrack>[morphTrack],
      );
      final GlslShaderOutput out = const GlslShaderBackend().emit(doc);
      // Fill and stroke of the same closed square share one 4-segment SEGS slice.
      expect(out.glslSource, contains('const vec4 SEGS[4]'));
      // 4 morph keyframes with only 2 unique 4-vertex poses -> 8 vertices, not 16.
      expect(out.glslSource, contains('const vec2 MORPH_V[8]'));
      expect(out.glslSource, contains('int offA = int(a.w + 0.5);'));
      // Identical tile buckets are deduplicated.
      expect(out.glslSource, contains('const uint TILE_RANGE[64]'));
    });

    test(
        'emits compact vec2/vec3 track tables, omits constant KF_VEC2_META, and upgrades 4-cubic static circles to analytic ellipseFill/Stroke',
        () {
      const double r = 4.0;
      const double k = 0.55228475 * r;
      final IrGeometry cubicCircle = IrGeometry(
        kind: GeometryKind.staticPath,
        verbs: <int>[
          PathVerb.moveTo,
          PathVerb.cubicTo,
          PathVerb.cubicTo,
          PathVerb.cubicTo,
          PathVerb.cubicTo,
          PathVerb.close,
        ],
        coordinates: <double>[
          r, 0, // moveTo right
          r, k, k, r, 0, r, // right -> bottom
          -k, r, -r, k, -r, 0, // bottom -> left
          -r, -k, -k, -r, 0, -r, // left -> top
          k, -r, r, -k, r, 0, // top -> right
        ],
      );
      final List<IrNode> nodes = _tiledNodes(
        10,
        geometryIds: <int>[0],
        paintIds: <int>[0, 1],
      );
      final List<IrTrack> tracks = <IrTrack>[
        IrTrack(
          targetKind: TrackTargetKind.node,
          targetId: 0,
          property: AnimatedProperty.opacity,
          valueType: KeyframeValueType.scalar,
          keyframes: <IrKeyframe>[
            IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 0.2),
            IrKeyframe(
                frame: 30,
                valueType: KeyframeValueType.scalar,
                scalarValue: 1.0),
            IrKeyframe(
                frame: 60,
                valueType: KeyframeValueType.scalar,
                scalarValue: 0.4),
          ],
        ),
        IrTrack(
          targetKind: TrackTargetKind.node,
          targetId: 1,
          property: AnimatedProperty.position,
          valueType: KeyframeValueType.vec2,
          keyframes: <IrKeyframe>[
            IrKeyframe(
              frame: 0,
              valueType: KeyframeValueType.vec2,
              vec2X: 10,
              vec2Y: 10,
            ),
            IrKeyframe(
              frame: 30,
              valueType: KeyframeValueType.vec2,
              vec2X: 50,
              vec2Y: 50,
            ),
            IrKeyframe(
              frame: 60,
              valueType: KeyframeValueType.vec2,
              vec2X: 20,
              vec2Y: 80,
            ),
          ],
        ),
        IrTrack(
          targetKind: TrackTargetKind.node,
          targetId: 2,
          property: AnimatedProperty.affineMatrix,
          valueType: KeyframeValueType.floatList,
          keyframes: <IrKeyframe>[
            IrKeyframe(
              frame: 0,
              valueType: KeyframeValueType.floatList,
              floatListValue: <double>[1, 0, 0, 1, 0, 0],
            ),
            IrKeyframe(
              frame: 30,
              valueType: KeyframeValueType.floatList,
              floatListValue: <double>[1, 0, 0, 1, 40, 20],
            ),
            IrKeyframe(
              frame: 60,
              valueType: KeyframeValueType.floatList,
              floatListValue: <double>[1, 0, 0, 1, 10, 60],
            ),
          ],
        ),
      ];
      final IrDocument doc = _doc(
        geometries: <IrGeometry>[cubicCircle],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFF00AAFF),
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFFFFFFFF,
            strokeWidth: 4.0,
          ),
        ],
        nodes: nodes,
        tracks: tracks,
      );
      final GlslShaderOutput out = const GlslShaderBackend().emit(doc);
      // 4-cubic circle lowers analytically with zero flattened SEGS.
      expect(out.segmentCount, equals(0));
      expect(out.glslSource, isNot(contains('const vec4 SEGS[')));
      expect(out.glslSource, contains('kind = 9;'));
      expect(out.glslSource, contains('kind = 10;'));
      // Linear-only scalar/mat tables drop unused metadata channels; constant
      // KF_VEC2_META is omitted completely.
      expect(out.glslSource, contains('const vec2 KF_SCALAR['));
      expect(out.glslSource, contains('const vec3 KF_MAT_B['));
      expect(out.glslSource, isNot(contains('KF_VEC2_META')));
      // Default `evalOp = 1.0;` is omitted in tiled cases (only the loop init
      // `float evalOp = 1.0;` appears).
      expect(out.glslSource, isNot(contains('\n  evalOp = 1.0;')));
    });
  });
}
