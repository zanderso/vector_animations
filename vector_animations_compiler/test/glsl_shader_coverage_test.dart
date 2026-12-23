// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

IrGeometry _trianglePath({
  double ox = 0,
  double oy = 0,
  double size = 20,
  PathFillRule fillRule = PathFillRule.nonZero,
}) =>
    IrGeometry(
      kind: GeometryKind.staticPath,
      fillRule: fillRule,
      verbs: <int>[
        PathVerb.moveTo,
        PathVerb.lineTo,
        PathVerb.lineTo,
        PathVerb.close,
      ],
      coordinates: <double>[
        ox,
        oy,
        ox + size,
        oy,
        ox + size * 0.5,
        oy + size,
      ],
    );

IrGeometry _squarePath({
  double ox = 0,
  double oy = 0,
  double size = 20,
  PathFillRule fillRule = PathFillRule.nonZero,
}) =>
    IrGeometry(
      kind: GeometryKind.staticPath,
      fillRule: fillRule,
      verbs: <int>[
        PathVerb.moveTo,
        PathVerb.lineTo,
        PathVerb.lineTo,
        PathVerb.lineTo,
        PathVerb.close,
      ],
      coordinates: <double>[
        ox,
        oy,
        ox + size,
        oy,
        ox + size,
        oy + size,
        ox,
        oy + size,
      ],
    );

IrGeometry _polystar({
  double cx = 10,
  double cy = 10,
  double points = 5,
  double outerR = 10,
  double innerR = 5,
}) =>
    IrGeometry(
      kind: GeometryKind.polystar,
      params: <double>[cx, cy, points, outerR, innerR, 0.0, 1.0],
    );

IrDocument _makeDoc({
  required List<IrGeometry> geometries,
  required List<IrPaint> paints,
  required List<IrNode> nodes,
  List<IrEffect>? effects,
  List<IrShader>? shaders,
  List<IrTrack>? tracks,
  double width = 400,
  double height = 400,
}) =>
    IrDocument(
      width: width,
      height: height,
      fps: 30,
      inPoint: 0,
      outPoint: 60,
      sourceFormat: 'test',
      geometries: geometries,
      paints: paints,
      effects: effects,
      shaders: shaders,
      compositions: <IrComposition>[
        IrComposition(
          width: width,
          height: height,
          nodes: nodes,
        ),
      ],
      animations: <IrAnimation>[
        IrAnimation(
          fps: 30,
          inPoint: 0,
          outPoint: 60,
          tracks: tracks,
        ),
      ],
    );

void main() {
  group('GlslShaderBackend direct mode coverage (glsl_shader_direct.dart)', () {
    test(
        'emits pure-rot & TRS repeaters, solo nodes, frame ranges, vis tracks, nested transforms, masks, compound even-odd & multi-geom fills',
        () {
      final IrDocument doc = _makeDoc(
        geometries: <IrGeometry>[
          // 0: staticPath nonZero
          _trianglePath(ox: 0, oy: 0, size: 30),
          // 1, 2: compound evenOdd pair
          _squarePath(ox: 0, oy: 0, size: 40, fillRule: PathFillRule.evenOdd),
          _squarePath(ox: 10, oy: 10, size: 20, fillRule: PathFillRule.evenOdd),
          // 3: empty staticPath (hits pid < 0 fallback)
          IrGeometry(kind: GeometryKind.staticPath),
          // 4: rect
          IrGeometry(
              kind: GeometryKind.rect, params: <double>[0, 0, 30, 30, 4, 4]),
          // 5: morphPath without track
          IrGeometry(
            kind: GeometryKind.morphPath,
            verbs: <int>[
              PathVerb.moveTo,
              PathVerb.lineTo,
              PathVerb.lineTo,
              PathVerb.close,
            ],
            coordinates: <double>[0, 0, 20, 0, 10, 20],
          ),
          // 6: polystar
          _polystar(cx: 15, cy: 15),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFF0000),
          IrPaint(
            style: CodecPaintStyle.fill,
            color: 0xFF00FF00,
            blendMode: CodecBlendMode.overlay,
          ),
        ],
        effects: <IrEffect>[
          // 0: pure rotation repeater (tx=ty=ax=ay=0, sx=sy=1, rot=0.5)
          IrEffect(
            kind: EffectKind.repeater,
            params: <double>[4, 0, 0, 0, 0, 0, 1, 1, 0.5, 1.0, 0.25],
          ),
          // 1: full TRS repeater
          IrEffect(
            kind: EffectKind.repeater,
            params: <double>[3, 0.5, 15, 5, 2, 2, 0.9, 0.9, 0.2, 1.0, 0.5],
          ),
        ],
        nodes: <IrNode>[
          // 0: always-hidden via bool visible track (all false)
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          // 1: parent with non-identity transform + range [inFrame, outFrame] + visible track
          IrNode(
            id: 1,
            kind: NodeKind.group,
            inFrame: 5,
            outFrame: 50,
            transform: IrTransform(posX: 40, posY: 40),
          ),
          // 2: child with non-identity transform (parentMatVar != identity), inFrame only,
          //    masks (add + subtract + add) and pure-rot repeater + compound evenOdd
          IrNode(
            id: 2,
            parentId: 1,
            kind: NodeKind.shape,
            inFrame: 10,
            transform: IrTransform(posX: 10, posY: 10, rotation: 0.3),
            geometryIds: <int>[1, 2],
            paintIds: <int>[0],
            effectIds: <int>[0],
            masks: <IrMask>[
              IrMask(geometryId: 4, mode: MaskMode.add),
              IrMask(geometryId: 0, mode: MaskMode.subtract),
              IrMask(geometryId: 6, mode: MaskMode.add),
            ],
          ),
          // 3: outFrame only + TRS repeater + multi-geom union fill + morphPath (no track) + empty path
          IrNode(
            id: 3,
            kind: NodeKind.shape,
            outFrame: 45,
            geometryIds: <int>[0, 3, 5],
            paintIds: <int>[1],
            effectIds: <int>[1],
          ),
          // 4: solo node with animated soloActiveChild track
          IrNode(
            id: 4,
            kind: NodeKind.solo,
            soloActiveChild: 0,
          ),
          IrNode(
            id: 5,
            parentId: 4,
            kind: NodeKind.shape,
            geometryIds: <int>[4],
            paintIds: <int>[0],
          ),
          // 6: solo node without track
          IrNode(
            id: 6,
            kind: NodeKind.solo,
            soloActiveChild: 0,
          ),
          IrNode(
            id: 7,
            parentId: 6,
            kind: NodeKind.shape,
            geometryIds: <int>[6],
            paintIds: <int>[0],
          ),
        ],
        tracks: <IrTrack>[
          // Node 0: always-zero boolVal visible track
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: 0,
            property: AnimatedProperty.visible,
            valueType: KeyframeValueType.boolVal,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.boolVal,
                boolValue: false,
              ),
              IrKeyframe(
                frame: 30,
                valueType: KeyframeValueType.boolVal,
                boolValue: false,
              ),
            ],
          ),
          // Node 1: toggling visible track
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: 1,
            property: AnimatedProperty.visible,
            valueType: KeyframeValueType.boolVal,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.boolVal,
                boolValue: false,
              ),
              IrKeyframe(
                frame: 20,
                valueType: KeyframeValueType.boolVal,
                boolValue: true,
              ),
            ],
          ),
          // Node 4: animated soloActiveChild
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: 4,
            property: AnimatedProperty.soloActiveChild,
            valueType: KeyframeValueType.intVal,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.intVal,
                intValue: 0,
              ),
              IrKeyframe(
                frame: 30,
                valueType: KeyframeValueType.intVal,
                intValue: 1,
              ),
            ],
          ),
        ],
      );

      final GlslShaderOutput out = const GlslShaderBackend(
        options: GlslShaderOptions(enableTileGrid: false),
      ).emit(doc);

      expect(out.glslSource, contains('for (int ci_'));
      expect(out.glslSource, contains('sdComp_1_2_1'));
      expect(out.glslSource, contains('min('));
      expect(out.glslSource, contains('solo_'));
      expect(out.glslSource, contains('return 1e5;'));
      expect(out.glslSource, contains('= max(msk_'));
      expect(out.glslSource, contains('*= (1.0 - '));
    });

    test(
        'emits all direct stroke variants: cap-non-miter, round-cap untrimmed, dash round-cap, trim circle, trim path, parametric & morph strokes',
        () {
      final IrDocument doc = _makeDoc(
        geometries: <IrGeometry>[
          // 0: staticPath
          _trianglePath(ox: 10, oy: 10, size: 30),
          // 1: circle (rx == ry)
          IrGeometry(
            kind: GeometryKind.ellipse,
            params: <double>[50, 50, 20, 20],
          ),
          // 2: rect
          IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[10, 10, 40, 20, 2, 2],
          ),
          // 3: morphPath WITHOUT track
          IrGeometry(
            kind: GeometryKind.morphPath,
            verbs: <int>[PathVerb.moveTo, PathVerb.lineTo, PathVerb.lineTo],
            coordinates: <double>[0, 0, 20, 0, 20, 20],
          ),
          // 4: morphPath WITH track
          IrGeometry(
            kind: GeometryKind.morphPath,
            verbs: <int>[PathVerb.moveTo, PathVerb.lineTo, PathVerb.lineTo],
            coordinates: <double>[0, 0, 30, 0, 30, 30],
          ),
          // 5: uvMesh (untrimmed stroke returns null)
          IrGeometry(
            kind: GeometryKind.uvMesh,
            coordinates: <double>[0, 0, 10, 0, 0, 10],
            params: <double>[0, 0, 1, 0, 0, 1],
            indices: <int>[0, 1, 2],
          ),
        ],
        paints: <IrPaint>[
          // 0: staticPath stroke with bevel join & butt cap (capCode != 1, join != miter)
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFFFF0000,
            strokeWidth: 3.0,
            strokeCap: CodecStrokeCap.butt,
            strokeJoin: CodecStrokeJoin.bevel,
          ),
          // 1: round cap + round join (falls into _emitGeometryStrokeDist -> _emitUntrimmedStrokeDist)
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFF00FF00,
            strokeWidth: 4.0,
            strokeCap: CodecStrokeCap.round,
            strokeJoin: CodecStrokeJoin.round,
          ),
          // 2: dashed stroke with round cap (buttCap: false)
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFF0000FF,
            strokeWidth: 2.0,
            strokeCap: CodecStrokeCap.round,
            dashArray: <double>[8.0, 4.0],
          ),
        ],
        effects: <IrEffect>[
          IrEffect(kind: EffectKind.trimPath, params: <double>[0.1, 0.8, 0.0]),
        ],
        nodes: <IrNode>[
          // 0: cap-only variant (stPathCap_0)
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          // 1: untrimmed round-cap strokes on staticPath, rect, morphPath (no track), morphPath (with track), uvMesh
          IrNode(
            id: 1,
            kind: NodeKind.shape,
            geometryIds: <int>[0, 2, 3, 4, 5],
            paintIds: <int>[1],
          ),
          // 2: dashed round-cap stroke (dsPath_0)
          IrNode(
            id: 2,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[2],
          ),
          // 3: trimmed circle (sdTrimCircle) + trimmed staticPath (trPath_0)
          IrNode(
            id: 3,
            kind: NodeKind.shape,
            geometryIds: <int>[1, 0],
            paintIds: <int>[1],
            effectIds: <int>[0],
          ),
        ],
        tracks: <IrTrack>[
          IrTrack(
            targetKind: TrackTargetKind.geometry,
            compositionIndex: 0,
            targetId: 4,
            property: AnimatedProperty.pathVertices,
            valueType: KeyframeValueType.floatList,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.floatList,
                floatListValue: <double>[0, 0, 30, 0, 30, 30],
              ),
              IrKeyframe(
                frame: 60,
                valueType: KeyframeValueType.floatList,
                floatListValue: <double>[5, 5, 35, 5, 35, 35],
              ),
            ],
          ),
        ],
      );

      final GlslShaderOutput out = const GlslShaderBackend(
        options: GlslShaderOptions(enableTileGrid: false),
      ).emit(doc);

      expect(out.glslSource, contains('stPathCap_0'));
      expect(out.glslSource, contains('stPath_0'));
      expect(out.glslSource, contains('stPath_3'));
      expect(out.glslSource, contains('dsPath_0'));
      expect(out.glslSource, contains('sdTrimCircle'));
      expect(out.glslSource, contains('trPath_0'));
      expect(out.glslSource, contains('sdMorph_4'));
    });
  });

  group(
      'GlslShaderBackend tiled passes & bounds coverage (glsl_shader_passes.dart & glsl_shader_bounds.dart)',
      () {
    test(
        'covers tiled solo, alpha/inverted mattes, hoisted masks, repeaters, compound even-odd, opacity tracks, morph without track, circle trim, hoisted affineMatrix, motion paths, skew, and spatial tangents',
        () {
      // Build a large-artboard (400x400) scene with many small scattered passes
      // so tile-grid culling activates (>= 8 passes, high cull ratio & many tracks).
      final List<IrGeometry> geoms = <IrGeometry>[
        // 0: small rect
        IrGeometry(
            kind: GeometryKind.rect, params: <double>[0, 0, 12, 12, 0, 0]),
        // 1: small staticPath triangle
        _trianglePath(ox: 0, oy: 0, size: 12),
        // 2: small polystar
        _polystar(cx: 6, cy: 6, outerR: 6, innerR: 3),
        // 3, 4: compound evenOdd pair
        _squarePath(ox: 0, oy: 0, size: 14, fillRule: PathFillRule.evenOdd),
        _squarePath(ox: 4, oy: 4, size: 6, fillRule: PathFillRule.evenOdd),
        // 5: circle for trimCircle
        IrGeometry(kind: GeometryKind.ellipse, params: <double>[6, 6, 5, 5]),
        // 6: morphPath WITHOUT track (fill & stroke)
        IrGeometry(
          kind: GeometryKind.morphPath,
          verbs: <int>[
            PathVerb.moveTo,
            PathVerb.lineTo,
            PathVerb.lineTo,
            PathVerb.close,
          ],
          coordinates: <double>[0, 0, 10, 0, 5, 10],
        ),
        // 7: motion path geometry (non-empty)
        IrGeometry(
          kind: GeometryKind.staticPath,
          verbs: <int>[PathVerb.moveTo, PathVerb.lineTo, PathVerb.lineTo],
          coordinates: <double>[10, 10, 40, 15, 60, 40],
        ),
        // 8: empty motion path / empty geometry (triggers !isFinite bounds & empty motion path)
        IrGeometry(kind: GeometryKind.staticPath),
        // 9: animated rect geometry (for _geomScalarBounds vec2 position)
        IrGeometry(
            kind: GeometryKind.rect, params: <double>[0, 0, 10, 10, 0, 0]),
      ];

      final List<IrPaint> paints = <IrPaint>[
        // 0: solid red fill
        IrPaint(style: CodecPaintStyle.fill, color: 0xFFFF0000),
        // 1: always-zero animated opacity paint (pruned in _collectShapeDrawPasses)
        IrPaint(style: CodecPaintStyle.fill, color: 0xFF00FF00),
        // 2: advanced blend fill (overlay)
        IrPaint(
          style: CodecPaintStyle.fill,
          color: 0xFF0000FF,
          blendMode: CodecBlendMode.overlay,
        ),
        // 3: stroke with dash (for repeater stroke fallback)
        IrPaint(
          style: CodecPaintStyle.stroke,
          color: 0xFFFFFF00,
          strokeWidth: 2.0,
          strokeCap: CodecStrokeCap.round,
          dashArray: <double>[4.0, 2.0],
        ),
        // 4: plain stroke (for trimCircle & morphPath stroke & empty geom stroke)
        IrPaint(
          style: CodecPaintStyle.stroke,
          color: 0xFF00FFFF,
          strokeWidth: 2.0,
        ),
      ];

      final List<IrEffect> effects = <IrEffect>[
        // 0: repeater (TRS)
        IrEffect(
          kind: EffectKind.repeater,
          params: <double>[3, 0, 8, 2, 0, 0, 0.95, 0.95, 0.15, 1.0, 0.4],
        ),
        // 1: trimPath
        IrEffect(kind: EffectKind.trimPath, params: <double>[0.1, 0.9, 0.0]),
      ];

      final List<IrNode> nodes = <IrNode>[];
      final List<IrTrack> tracks = <IrTrack>[];

      // Node 0: dead node with intVal visible track always 0 (hits _isTrackAlwaysZero intVal)
      nodes.add(IrNode(
        id: 0,
        kind: NodeKind.shape,
        geometryIds: <int>[0],
        paintIds: <int>[0],
      ));
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: 0,
        targetId: 0,
        property: AnimatedProperty.visible,
        valueType: KeyframeValueType.intVal,
        keyframes: <IrKeyframe>[
          IrKeyframe(
              frame: 0, valueType: KeyframeValueType.intVal, intValue: 0),
          IrKeyframe(
              frame: 60, valueType: KeyframeValueType.intVal, intValue: 0),
        ],
      ));

      // Paint 1 always-zero opacity track (hits line 106 in glsl_shader_passes.dart)
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.paint,
        compositionIndex: 0,
        targetId: 1,
        property: AnimatedProperty.opacity,
        valueType: KeyframeValueType.scalar,
        keyframes: <IrKeyframe>[
          IrKeyframe(
              frame: 0, valueType: KeyframeValueType.scalar, scalarValue: 0.0),
          IrKeyframe(
              frame: 60, valueType: KeyframeValueType.scalar, scalarValue: 0.0),
        ],
      ));

      // Node 1: solo node (with animated soloActiveChild) -> child node 2
      nodes.add(IrNode(
        id: 1,
        kind: NodeKind.solo,
        transform: IrTransform(posX: 10, posY: 10),
      ));
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: 0,
        targetId: 1,
        property: AnimatedProperty.soloActiveChild,
        valueType: KeyframeValueType.intVal,
        keyframes: <IrKeyframe>[
          IrKeyframe(
              frame: 0, valueType: KeyframeValueType.intVal, intValue: 0),
          IrKeyframe(
              frame: 30, valueType: KeyframeValueType.intVal, intValue: 1),
        ],
      ));
      nodes.add(IrNode(
        id: 2,
        parentId: 1,
        kind: NodeKind.shape,
        geometryIds: <int>[0],
        paintIds: <int>[0, 1], // paint 1 pruned
      ));

      // Node 3: solo node WITHOUT track -> child node 4 (compound even-odd)
      nodes.add(IrNode(
        id: 3,
        kind: NodeKind.solo,
        soloActiveChild: 0,
        transform: IrTransform(posX: 60, posY: 10),
      ));
      nodes.add(IrNode(
        id: 4,
        parentId: 3,
        kind: NodeKind.shape,
        geometryIds: <int>[3, 4],
        paintIds: <int>[0],
      ));

      // Node 5: root matte source group (parentId: -1) -> child shape node 6 (static transform)
      nodes.add(IrNode(
        id: 5,
        kind: NodeKind.group,
        isMatteSource: true,
        transform: IrTransform(posX: 110, posY: 10),
      ));
      nodes.add(IrNode(
        id: 6,
        parentId: 5,
        kind: NodeKind.shape,
        isMatteSource: true,
        geometryIds: <int>[1],
        paintIds: <int>[0],
      ));

      // Node 7: shape under parent group (node 23) with MatteMode.alpha referencing root matte source group 5
      nodes.add(IrNode(
        id: 7,
        parentId: 23,
        kind: NodeKind.shape,
        matteMode: MatteMode.alpha,
        matteSourceNodeId: 5,
        geometryIds: <int>[0],
        paintIds: <int>[0],
      ));

      // Node 8: parent group for nested dynamic matte source (node 9)
      nodes.add(IrNode(
        id: 8,
        kind: NodeKind.group,
        transform: IrTransform(posX: 160, posY: 10),
      ));
      // Node 9: nested matte source shape with dynamic position track
      nodes.add(IrNode(
        id: 9,
        parentId: 8,
        kind: NodeKind.shape,
        isMatteSource: true,
        geometryIds: <int>[2],
        paintIds: <int>[0],
      ));
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: 0,
        targetId: 9,
        property: AnimatedProperty.positionX,
        valueType: KeyframeValueType.scalar,
        keyframes: <IrKeyframe>[
          IrKeyframe(
              frame: 0, valueType: KeyframeValueType.scalar, scalarValue: 0),
          IrKeyframe(
              frame: 60, valueType: KeyframeValueType.scalar, scalarValue: 10),
        ],
      ));
      // Node 10: shape with MatteMode.alphaInverted referencing nested dynamic matte source 9
      nodes.add(IrNode(
        id: 10,
        kind: NodeKind.shape,
        transform: IrTransform(posX: 160, posY: 10),
        matteMode: MatteMode.alphaInverted,
        matteSourceNodeId: 9,
        geometryIds: <int>[0],
        paintIds: <int>[2], // advanced blend
      ));

      // Node 11: hoisted single staticPath mask (subtract -> inverted) + visible track + single-kf opacity
      nodes.add(IrNode(
        id: 11,
        kind: NodeKind.shape,
        transform: IrTransform(posX: 210, posY: 10),
        geometryIds: <int>[0],
        paintIds: <int>[0],
        masks: <IrMask>[
          IrMask(geometryId: 1, mode: MaskMode.subtract),
        ],
      ));
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: 0,
        targetId: 11,
        property: AnimatedProperty.visible,
        valueType: KeyframeValueType.boolVal,
        keyframes: <IrKeyframe>[
          IrKeyframe(
              frame: 0, valueType: KeyframeValueType.boolVal, boolValue: true),
          IrKeyframe(
              frame: 30,
              valueType: KeyframeValueType.boolVal,
              boolValue: false),
          IrKeyframe(
              frame: 45, valueType: KeyframeValueType.boolVal, boolValue: true),
        ],
      ));
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: 0,
        targetId: 11,
        property: AnimatedProperty.opacity,
        valueType: KeyframeValueType.scalar,
        keyframes: <IrKeyframe>[
          IrKeyframe(
              frame: 0, valueType: KeyframeValueType.scalar, scalarValue: 0.8),
        ],
      ));

      // Node 12: hoisted single polystar mask + repeater + compound evenOdd + hoisted mask in repeater fallback
      nodes.add(IrNode(
        id: 12,
        kind: NodeKind.shape,
        transform: IrTransform(posX: 260, posY: 10),
        geometryIds: <int>[3, 4],
        paintIds: <int>[0],
        effectIds: <int>[0],
        masks: <IrMask>[
          IrMask(geometryId: 2, mode: MaskMode.add),
        ],
      ));

      // Node 13: repeater with regular fill + repeater with dashed/trimmed stroke + advanced blend
      nodes.add(IrNode(
        id: 13,
        kind: NodeKind.shape,
        transform: IrTransform(posX: 310, posY: 10),
        geometryIds: <int>[1],
        paintIds: <int>[2, 3],
        effectIds: <int>[0, 1],
      ));

      // Node 14: dynamic parent -> child with static non-identity transform (hits _flushStaticAffine matDeclared=true)
      // Also multi-keyframe table-lookup opacity on node 14, and second dynamic opacity on node 15.
      nodes.add(IrNode(
        id: 14,
        kind: NodeKind.group,
        transform: IrTransform(posX: 10, posY: 80),
      ));
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: 0,
        targetId: 14,
        property: AnimatedProperty.position,
        valueType: KeyframeValueType.vec2,
        keyframes: <IrKeyframe>[
          IrKeyframe(
            frame: 0,
            valueType: KeyframeValueType.vec2,
            vec2X: 10,
            vec2Y: 80,
            hasSpatialTangents: true,
            spatialOutX: 10,
            spatialOutY: -5,
            spatialInX: -10,
            spatialInY: 5,
          ),
          IrKeyframe(
            frame: 60,
            valueType: KeyframeValueType.vec2,
            vec2X: 30,
            vec2Y: 95,
          ),
        ],
      ));
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: 0,
        targetId: 14,
        property: AnimatedProperty.opacity,
        valueType: KeyframeValueType.scalar,
        keyframes: <IrKeyframe>[
          IrKeyframe(
              frame: 0, valueType: KeyframeValueType.scalar, scalarValue: 0.5),
          IrKeyframe(
              frame: 30, valueType: KeyframeValueType.scalar, scalarValue: 1.0),
          IrKeyframe(
              frame: 60, valueType: KeyframeValueType.scalar, scalarValue: 0.4),
        ],
      ));
      // Node 15: child with static transform + second dynamic opacity track (hits multi dynOpTracks)
      nodes.add(IrNode(
        id: 15,
        parentId: 14,
        kind: NodeKind.shape,
        transform: IrTransform(posX: 5, posY: 5, skew: 0.2, skewAxis: 0.4),
        geometryIds: <int>[2], // polystar bounds
        paintIds: <int>[0],
      ));
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: 0,
        targetId: 15,
        property: AnimatedProperty.opacity,
        valueType: KeyframeValueType.scalar,
        keyframes: <IrKeyframe>[
          IrKeyframe(
              frame: 0, valueType: KeyframeValueType.scalar, scalarValue: 0.3),
          IrKeyframe(
              frame: 60, valueType: KeyframeValueType.scalar, scalarValue: 0.9),
        ],
      ));

      // Node 16: single dynamic opacity track needing table lookup (>= 3 keyframes, hits hoisted opTr)
      // + trimCircle on circle geom 5
      nodes.add(IrNode(
        id: 16,
        kind: NodeKind.shape,
        transform: IrTransform(posX: 110, posY: 80),
        geometryIds: <int>[5],
        paintIds: <int>[4],
        effectIds: <int>[1],
      ));
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: 0,
        targetId: 16,
        property: AnimatedProperty.opacity,
        valueType: KeyframeValueType.scalar,
        keyframes: <IrKeyframe>[
          IrKeyframe(
              frame: 0, valueType: KeyframeValueType.scalar, scalarValue: 0.2),
          IrKeyframe(
              frame: 20, valueType: KeyframeValueType.scalar, scalarValue: 0.9),
          IrKeyframe(
              frame: 40, valueType: KeyframeValueType.scalar, scalarValue: 0.5),
          IrKeyframe(
              frame: 60, valueType: KeyframeValueType.scalar, scalarValue: 1.0),
        ],
      ));

      // Node 17: morphPath WITHOUT track (both fill & stroke)
      nodes.add(IrNode(
        id: 17,
        kind: NodeKind.shape,
        transform: IrTransform(posX: 160, posY: 80),
        geometryIds: <int>[6],
        paintIds: <int>[0, 4],
      ));

      // Node 18: hoisted affineMatrix track (identity ancestors, no mask/matte/repeater/shader)
      nodes.add(IrNode(
        id: 18,
        kind: NodeKind.shape,
        geometryIds: <int>[0],
        paintIds: <int>[0],
      ));
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: 0,
        targetId: 18,
        property: AnimatedProperty.affineMatrix,
        valueType: KeyframeValueType.floatList,
        keyframes: <IrKeyframe>[
          IrKeyframe(
            frame: 10,
            valueType: KeyframeValueType.floatList,
            floatListValue: <double>[1, 0, 0, 1, 210, 80],
          ),
          IrKeyframe(
            frame: 50,
            valueType: KeyframeValueType.floatList,
            floatListValue: <double>[1, 0, 0, 1, 230, 90],
          ),
        ],
      ));

      // Node 19: motionPath (autoOrient: true) + positionY & scaleY scalar tracks
      nodes.add(IrNode(
        id: 19,
        kind: NodeKind.shape,
        geometryIds: <int>[0],
        paintIds: <int>[0],
        motionPathGeometryId: 7,
        motionAutoOrient: true,
      ));
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: 0,
        targetId: 19,
        property: AnimatedProperty.motionPathProgress,
        valueType: KeyframeValueType.scalar,
        keyframes: <IrKeyframe>[
          IrKeyframe(
              frame: 0, valueType: KeyframeValueType.scalar, scalarValue: 0.0),
          IrKeyframe(
              frame: 60, valueType: KeyframeValueType.scalar, scalarValue: 1.0),
        ],
      ));
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: 0,
        targetId: 19,
        property: AnimatedProperty.positionY,
        valueType: KeyframeValueType.scalar,
        keyframes: <IrKeyframe>[
          IrKeyframe(
              frame: 0, valueType: KeyframeValueType.scalar, scalarValue: 120),
          IrKeyframe(
              frame: 60, valueType: KeyframeValueType.scalar, scalarValue: 130),
        ],
      ));
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: 0,
        targetId: 19,
        property: AnimatedProperty.scaleY,
        valueType: KeyframeValueType.scalar,
        keyframes: <IrKeyframe>[
          IrKeyframe(
              frame: 0, valueType: KeyframeValueType.scalar, scalarValue: 0.8),
          IrKeyframe(
              frame: 60, valueType: KeyframeValueType.scalar, scalarValue: 1.2),
        ],
      ));

      // Node 20: motionPath (autoOrient: false)
      nodes.add(IrNode(
        id: 20,
        kind: NodeKind.shape,
        geometryIds: <int>[0],
        paintIds: <int>[0],
        motionPathGeometryId: 7,
        motionAutoOrient: false,
      ));
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: 0,
        targetId: 20,
        property: AnimatedProperty.motionPathProgress,
        valueType: KeyframeValueType.scalar,
        keyframes: <IrKeyframe>[
          IrKeyframe(
              frame: 0, valueType: KeyframeValueType.scalar, scalarValue: 0.2),
          IrKeyframe(
              frame: 60, valueType: KeyframeValueType.scalar, scalarValue: 0.8),
        ],
      ));

      // Node 21: empty motion path + empty stroke geom (hits !lMinX0.isFinite & empty motion path)
      nodes.add(IrNode(
        id: 21,
        kind: NodeKind.shape,
        geometryIds: <int>[8],
        paintIds: <int>[4],
        motionPathGeometryId: 8,
      ));
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: 0,
        targetId: 21,
        property: AnimatedProperty.motionPathProgress,
        valueType: KeyframeValueType.scalar,
        keyframes: <IrKeyframe>[
          IrKeyframe(
              frame: 0, valueType: KeyframeValueType.scalar, scalarValue: 0.0),
          IrKeyframe(
              frame: 60, valueType: KeyframeValueType.scalar, scalarValue: 1.0),
        ],
      ));

      // Node 22: rect geom 9 with animated geometry vec2 position track
      nodes.add(IrNode(
        id: 22,
        kind: NodeKind.shape,
        transform: IrTransform(posX: 300, posY: 200),
        geometryIds: <int>[9],
        paintIds: <int>[0],
      ));
      tracks.add(IrTrack(
        targetKind: TrackTargetKind.geometry,
        compositionIndex: 0,
        targetId: 9,
        property: AnimatedProperty.position,
        valueType: KeyframeValueType.vec2,
        keyframes: <IrKeyframe>[
          IrKeyframe(
            frame: 0,
            valueType: KeyframeValueType.vec2,
            vec2X: 0,
            vec2Y: 0,
          ),
          IrKeyframe(
            frame: 60,
            valueType: KeyframeValueType.vec2,
            vec2X: 15,
            vec2Y: 15,
          ),
        ],
      ));

      // Node 23: static parent group for node 7 (exercises srcAncestors propagation for root matte source)
      nodes.add(IrNode(
        id: 23,
        kind: NodeKind.group,
        transform: IrTransform(posX: 110, posY: 10),
      ));

      final IrDocument doc = _makeDoc(
        geometries: geoms,
        paints: paints,
        effects: effects,
        nodes: nodes,
        tracks: tracks,
      );

      final GlslShaderOutput out = const GlslShaderBackend(
        options: GlslShaderOptions(enableTileGrid: true),
      ).emit(doc);

      // Verify tiled mode was selected and all targeted features emitted valid GLSL
      expect(out.glslSource, contains('TILE_RANGE'));
      expect(out.glslSource, contains('matTr ='));
      expect(out.glslSource, contains('opTr ='));
      expect(out.glslSource, contains('maskPathId ='));
      expect(out.glslSource, contains('maskInv = true;'));
      expect(out.glslSource, contains('matteCov_'));
      expect(out.glslSource, contains('evalBlend ='));
      expect(out.glslSource, contains('for (int ci_'));
      expect(out.glslSource, contains('evalT ='));
      expect(out.glslSource, contains('sdComp_3_4_1'));
    });
  });
}
