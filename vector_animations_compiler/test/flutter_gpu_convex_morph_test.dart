// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

List<int> _polygonVerbs(int count, {bool closed = true}) => <int>[
      PathVerb.moveTo,
      for (int i = 1; i < count; i++) PathVerb.lineTo,
      if (closed) PathVerb.close,
    ];

List<double> _flattenPts(List<(double, double)> pts) => <double>[
      for (final (double x, double y) in pts) ...<double>[x, y],
    ];

List<(double, double)> _regularPolygon(
  int sides,
  double cx,
  double cy,
  double radius, {
  double startAngle = 0.0,
  bool clockwise = false,
}) =>
    List<(double, double)>.generate(sides, (int i) {
      final double dir = clockwise ? -1.0 : 1.0;
      final double ang = startAngle + dir * (2.0 * math.pi * i) / sides;
      return (cx + math.cos(ang) * radius, cy + math.sin(ang) * radius);
    });

List<(double, double)> _starPolygon(
  int points,
  double cx,
  double cy,
  double outerR,
  double innerR,
) =>
    List<(double, double)>.generate(points * 2, (int i) {
      final double r = i.isOdd ? innerR : outerR;
      final double ang = -math.pi * 0.5 + (2.0 * math.pi * i) / (points * 2);
      return (cx + math.cos(ang) * r, cy + math.sin(ang) * r);
    });

/// Builds a square with 8 vertices (4 corners + 4 edge midpoints) to morph
/// cleanly into a regular octagon with uniform topology.
List<(double, double)> _squareAs8Verts(
  double cx,
  double cy,
  double halfSize, {
  bool clockwise = false,
}) {
  final List<(double, double)> ccw = <(double, double)>[
    (cx + halfSize, cy),
    (cx + halfSize, cy + halfSize),
    (cx, cy + halfSize),
    (cx - halfSize, cy + halfSize),
    (cx - halfSize, cy),
    (cx - halfSize, cy - halfSize),
    (cx, cy - halfSize),
    (cx + halfSize, cy - halfSize),
  ];
  return clockwise ? ccw.reversed.toList() : ccw;
}

/// Builds a closed cubic Bezier polygon from vertices with straight handles
/// (`c1 = a + (b-a)/3`, `c2 = a + 2*(b-a)/3`) or outward-bowed curved handles.
(List<int> verbs, List<double> coords) _cubicClosedPath(
  List<(double, double)> pts, {
  double bulge = 0.0,
  double cx = 64.0,
  double cy = 64.0,
}) {
  final int n = pts.length;
  final List<int> verbs = <int>[
    PathVerb.moveTo,
    for (int i = 0; i < n; i++) PathVerb.cubicTo,
    PathVerb.close,
  ];
  final List<double> coords = <double>[pts.first.$1, pts.first.$2];
  for (int i = 0; i < n; i++) {
    final (double ax, double ay) = pts[i];
    final (double bx, double by) = pts[(i + 1) % n];
    final double mx = (ax + bx) * 0.5;
    final double my = (ay + by) * 0.5;
    final double rx = mx - cx;
    final double ry = my - cy;
    final double c1x = ax + (bx - ax) / 3.0 + rx * bulge;
    final double c1y = ay + (by - ay) / 3.0 + ry * bulge;
    final double c2x = ax + (bx - ax) * 2.0 / 3.0 + rx * bulge;
    final double c2y = ay + (by - ay) * 2.0 / 3.0 + ry * bulge;
    coords.addAll(<double>[c1x, c1y, c2x, c2y, bx, by]);
  }
  return (verbs, coords);
}

IrDocument _buildMorphDoc({
  required List<int> verbs,
  required List<List<double>> poseCoords,
  List<InterpolationMode>? interpolations,
  List<(double x1, double y1, double x2, double y2)>? easings,
  List<IrEffect>? effects,
  List<IrNode>? prefixNodes,
  List<IrNode>? suffixNodes,
  List<IrGeometry>? extraGeometries,
  List<IrAnimation>? extraAnimations,
  List<IrStateMachine>? stateMachines,
  PathFillRule fillRule = PathFillRule.nonZero,
}) {
  final List<IrKeyframe> kfs = <IrKeyframe>[];
  for (int i = 0; i < poseCoords.length; i++) {
    final double frame =
        poseCoords.length == 1 ? 0.0 : (30.0 * i) / (poseCoords.length - 1);
    final InterpolationMode interp =
        interpolations != null && i < interpolations.length
            ? interpolations[i]
            : InterpolationMode.linear;
    final (double x1, double y1, double x2, double y2) ease =
        easings != null && i < easings.length
            ? easings[i]
            : (0.0, 0.0, 1.0, 1.0);
    kfs.add(
      IrKeyframe(
        frame: frame,
        valueType: KeyframeValueType.floatList,
        interpolation: interp,
        easingX1: ease.$1,
        easingY1: ease.$2,
        easingX2: ease.$3,
        easingY2: ease.$4,
        floatListValue: poseCoords[i],
      ),
    );
  }

  return IrDocument(
    width: 128,
    height: 128,
    fps: 30,
    inPoint: 0,
    outPoint: 30,
    sourceFormat: 'test',
    geometries: <IrGeometry>[
      IrGeometry(
        kind: GeometryKind.morphPath,
        verbs: verbs,
        coordinates: poseCoords.first,
        fillRule: fillRule,
      ),
      ...?extraGeometries,
    ],
    paints: <IrPaint>[
      IrPaint(style: CodecPaintStyle.fill, color: 0xFF2563EB),
    ],
    effects: effects,
    compositions: <IrComposition>[
      IrComposition(
        name: 'main',
        width: 128,
        height: 128,
        nodes: <IrNode>[
          ...?prefixNodes,
          IrNode(
            id: 10,
            name: 'morph_shape',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: effects == null
                ? null
                : List<int>.generate(effects.length, (int i) => i),
          ),
          ...?suffixNodes,
        ],
      ),
    ],
    animations: <IrAnimation>[
      IrAnimation(
        name: 'morph',
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        tracks: <IrTrack>[
          IrTrack(
            targetKind: TrackTargetKind.geometry,
            targetId: 0,
            property: AnimatedProperty.pathVertices,
            valueType: KeyframeValueType.floatList,
            keyframes: kfs,
          ),
        ],
      ),
      ...?extraAnimations,
    ],
    stateMachines: stateMachines,
  );
}

List<List<int>> _commandsOf(VgpuData data) => <List<int>>[
      for (int i = 0; i < data.commandCount; i++)
        data.commands.sublist(
          i * kVgpuCommandStride,
          (i + 1) * kVgpuCommandStride,
        ),
    ];

List<List<int>> _morphFillCommands(VgpuData data) => _commandsOf(data)
    .where(
      (List<int> c) =>
          (c[0] == VgpuCmdOp.drawFillDirect && c[7] == 1) ||
          (c[0] == VgpuCmdOp.drawFillStencilCover && c[10] == 1),
    )
    .toList();

void main() {
  group('L-ENG-6 compile-time convexity check for Flutter GPU morph fills', () {
    test('strictly convex square -> octagon morph emits drawFillDirect', () {
      final List<(double, double)> sq8 = _squareAs8Verts(64.0, 64.0, 40.0);
      final List<(double, double)> oct = _regularPolygon(8, 64.0, 64.0, 44.0);

      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(8),
        poseCoords: <List<double>>[_flattenPts(sq8), _flattenPts(oct)],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillDirect));
      expect(morphCmds.single[2], equals((8 - 2) * 3)); // fan indices
      expect(morphCmds.single[7], equals(1)); // isMorph
      // No cover quad emitted in fillVerts for convex direct morph.
      expect(out.data.fillVertices, isEmpty);
    });

    test('strictly convex CW diamond -> hexagon curved cubic morph uses direct',
        () {
      // 6-vertex diamond (two edge midpoints) morphing to curved hexagon in CW.
      final List<(double, double)> diamond6 = <(double, double)>[
        (64.0, 16.0),
        (90.0, 40.0),
        (112.0, 64.0),
        (64.0, 112.0),
        (38.0, 88.0),
        (16.0, 64.0),
      ];
      final List<(double, double)> hex6 = _regularPolygon(
        6,
        64.0,
        64.0,
        46.0,
        startAngle: -math.pi * 0.5,
      );
      final (List<int> verbs, List<double> c0) = _cubicClosedPath(diamond6);
      final (_, List<double> c1) = _cubicClosedPath(hex6, bulge: 0.15);

      final IrDocument doc = _buildMorphDoc(
        verbs: verbs,
        poseCoords: <List<double>>[c0, c1],
        interpolations: const <InterpolationMode>[
          InterpolationMode.cubicBezier,
          InterpolationMode.linear,
        ],
        easings: const <(double, double, double, double)>[
          (0.42, 0.0, 0.58, 1.0),
          (0.0, 0.0, 1.0, 1.0),
        ],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillDirect));
      expect(morphCmds.single[7], equals(1));
    });

    test('hold keyframe between two same-winding convex poses uses direct', () {
      final List<(double, double)> sq = _squareAs8Verts(64.0, 64.0, 38.0);
      // Shifted vertices (would collapse if interpolated linearly, safe on hold).
      final List<(double, double)> shiftedOct = <List<(double, double)>>[
        _regularPolygon(8, 64.0, 64.0, 42.0),
      ].single;
      final List<(double, double)> rotatedBy4 = <(double, double)>[
        ...shiftedOct.sublist(4),
        ...shiftedOct.sublist(0, 4),
      ];

      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(8),
        poseCoords: <List<double>>[_flattenPts(sq), _flattenPts(rotatedBy4)],
        interpolations: const <InterpolationMode>[
          InterpolationMode.hold,
          InterpolationMode.hold,
        ],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillDirect));
    });

    test('single-pose convex morph uses drawFillDirect', () {
      final List<(double, double)> tri = <(double, double)>[
        (64.0, 20.0),
        (108.0, 104.0),
        (20.0, 104.0),
      ];
      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(3),
        poseCoords: <List<double>>[_flattenPts(tri)],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillDirect));
    });

    test('convex variable-topology morph (resampled) uses drawFillDirect', () {
      final List<(double, double)> sq = <(double, double)>[
        (24.0, 24.0),
        (104.0, 24.0),
        (104.0, 104.0),
        (24.0, 104.0),
      ];
      final List<(double, double)> diamond = <(double, double)>[
        (64.0, 12.0),
        (116.0, 64.0),
        (64.0, 116.0),
        (12.0, 64.0),
      ];
      // Force `_internVariableTopologyMorphFill` by passing a mismatched-length
      // keyframe that falls back to `_flattenGeometry(geom)` (still convex sq).
      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(4),
        poseCoords: <List<double>>[
          _flattenPts(sq),
          <double>[0.0], // triggers variable-topology path -> fallback to sq
          _flattenPts(diamond),
        ],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillDirect));
    });

    test('convex morph with roundCorners (multiMorph path) uses drawFillDirect',
        () {
      final List<(double, double)> sq = <(double, double)>[
        (24.0, 24.0),
        (104.0, 24.0),
        (104.0, 104.0),
        (24.0, 104.0),
      ];
      final List<(double, double)> diamond = <(double, double)>[
        (64.0, 12.0),
        (116.0, 64.0),
        (64.0, 116.0),
        (12.0, 64.0),
      ];
      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(4),
        poseCoords: <List<double>>[_flattenPts(sq), _flattenPts(diamond)],
        effects: <IrEffect>[
          IrEffect(kind: EffectKind.roundCorners, params: <double>[6.0]),
        ],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillDirect));
    });

    test(
        'animated parametric ellipse upgrades to drawFillDirect while star stays stencilCover',
        () {
      IrDocument parametricDoc(IrGeometry geom, AnimatedProperty prop) =>
          IrDocument(
            width: 128,
            height: 128,
            fps: 30,
            inPoint: 0,
            outPoint: 30,
            sourceFormat: 'test',
            geometries: <IrGeometry>[geom],
            paints: <IrPaint>[
              IrPaint(style: CodecPaintStyle.fill, color: 0xFF10B981),
            ],
            compositions: <IrComposition>[
              IrComposition(
                name: 'main',
                width: 128,
                height: 128,
                nodes: <IrNode>[
                  IrNode(
                    id: 0,
                    kind: NodeKind.shape,
                    geometryIds: <int>[0],
                    paintIds: <int>[0],
                  ),
                ],
              ),
            ],
            animations: <IrAnimation>[
              IrAnimation(
                name: 'anim',
                fps: 30,
                inPoint: 0,
                outPoint: 30,
                tracks: <IrTrack>[
                  IrTrack(
                    targetKind: TrackTargetKind.geometry,
                    targetId: 0,
                    property: prop,
                    valueType: KeyframeValueType.scalar,
                    keyframes: <IrKeyframe>[
                      IrKeyframe(
                        frame: 0,
                        valueType: KeyframeValueType.scalar,
                        scalarValue: 20.0,
                      ),
                      IrKeyframe(
                        frame: 30,
                        valueType: KeyframeValueType.scalar,
                        scalarValue: 48.0,
                      ),
                    ],
                  ),
                ],
              ),
            ],
          );

      final FlutterGpuOutput ellipseOut = const FlutterGpuBackend().emit(
        parametricDoc(
          IrGeometry(
            kind: GeometryKind.ellipse,
            params: <double>[64.0, 64.0, 20.0, 30.0],
          ),
          AnimatedProperty.sizeX,
        ),
      );
      expect(
        _morphFillCommands(ellipseOut.data).single[0],
        equals(VgpuCmdOp.drawFillDirect),
      );

      final FlutterGpuOutput starOut = const FlutterGpuBackend().emit(
        parametricDoc(
          IrGeometry(
            kind: GeometryKind.polystar,
            params: <double>[1.0, 5.0, 64.0, 64.0, 48.0, 20.0],
          ),
          AnimatedProperty.innerRadius,
        ),
      );
      expect(
        _morphFillCommands(starOut.data).single[0],
        equals(VgpuCmdOp.drawFillStencilCover),
      );
    });

    test(
        'convex morph between static batches does not break static batch coalescing',
        () {
      final List<(double, double)> sq = <(double, double)>[
        (24.0, 24.0),
        (104.0, 24.0),
        (104.0, 104.0),
        (24.0, 104.0),
      ];
      final List<(double, double)> diamond = <(double, double)>[
        (64.0, 12.0),
        (116.0, 64.0),
        (64.0, 116.0),
        (12.0, 64.0),
      ];
      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(4),
        poseCoords: <List<double>>[_flattenPts(sq), _flattenPts(diamond)],
        extraGeometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[0.0, 0.0, 20.0, 20.0, 0.0],
          ),
          IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[108.0, 108.0, 20.0, 20.0, 0.0],
          ),
        ],
        prefixNodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[1],
            paintIds: <int>[0],
          ),
        ],
        suffixNodes: <IrNode>[
          IrNode(
            id: 20,
            kind: NodeKind.shape,
            geometryIds: <int>[2],
            paintIds: <int>[0],
          ),
        ],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);
      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillDirect));
      // Morphed direct fill acts as a conservative barrier between static batches.
      expect(out.staticBatchCount, equals(2));
    });

    test('concave star morph stays on drawFillStencilCover', () {
      final List<(double, double)> star =
          _starPolygon(5, 64.0, 64.0, 50.0, 22.0);
      final List<(double, double)> decagon =
          _regularPolygon(10, 64.0, 64.0, 48.0);
      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(10),
        poseCoords: <List<double>>[_flattenPts(star), _flattenPts(decagon)],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillStencilCover));
    });

    test('concave C-shape morph stays on drawFillStencilCover', () {
      final List<(double, double)> cShape = <(double, double)>[
        (20.0, 20.0),
        (108.0, 20.0),
        (108.0, 42.0),
        (46.0, 42.0),
        (46.0, 86.0),
        (108.0, 86.0),
        (108.0, 108.0),
        (20.0, 108.0),
      ];
      final List<(double, double)> oct = _regularPolygon(8, 64.0, 64.0, 44.0);
      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(8),
        poseCoords: <List<double>>[_flattenPts(oct), _flattenPts(cShape)],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillStencilCover));
    });

    test(
        'midpoint-concave twisted morph (both endpoints strictly convex same winding) stays on drawFillStencilCover',
        () {
      // Both pose 0 and pose 1 are strictly convex CCW quads, yet at t=0.5 the
      // linearly interpolated vertices fold concave into a dart!
      final List<(double, double)> pose0 = <(double, double)>[
        (20.0, 40.0),
        (110.0, 40.0),
        (110.0, 60.0),
        (20.0, 60.0),
      ];
      final List<(double, double)> pose1 = <(double, double)>[
        (110.0, 90.0),
        (30.0, 100.0),
        (20.0, 20.0),
        (110.0, 40.0),
      ];
      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(4),
        poseCoords: <List<double>>[_flattenPts(pose0), _flattenPts(pose1)],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillStencilCover));
    });

    test('overshooting cubic Bezier ease stays on drawFillStencilCover', () {
      final List<(double, double)> sq = <(double, double)>[
        (24.0, 24.0),
        (104.0, 24.0),
        (104.0, 104.0),
        (24.0, 104.0),
      ];
      final List<(double, double)> smallSq = <(double, double)>[
        (56.0, 56.0),
        (72.0, 56.0),
        (72.0, 72.0),
        (56.0, 72.0),
      ];
      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(4),
        poseCoords: <List<double>>[_flattenPts(sq), _flattenPts(smallSq)],
        interpolations: const <InterpolationMode>[
          InterpolationMode.cubicBezier,
          InterpolationMode.linear,
        ],
        easings: const <(double, double, double, double)>[
          (0.34, 1.56, 0.64, 1.0), // y1 > 1.0 overshoots!
          (0.0, 0.0, 1.0, 1.0),
        ],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillStencilCover));
    });

    test(
        'self-intersecting pentagram {5/2} (all cross products same sign, turning 4pi) stays on drawFillStencilCover',
        () {
      List<(double, double)> pentagram(double r) =>
          List<(double, double)>.generate(5, (int i) {
            final double ang = -math.pi * 0.5 + (4.0 * math.pi * i) / 5.0;
            return (64.0 + math.cos(ang) * r, 64.0 + math.sin(ang) * r);
          });
      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(5),
        poseCoords: <List<double>>[
          _flattenPts(pentagram(40.0)),
          _flattenPts(pentagram(52.0)),
        ],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillStencilCover));
    });

    test(
        'multi-contour morph (polygon with hole) stays on drawFillStencilCover',
        () {
      final List<int> verbs = <int>[
        ..._polygonVerbs(4),
        ..._polygonVerbs(4),
      ];
      final List<double> pose0 = <double>[
        // Outer square (CCW)
        16.0, 16.0, 112.0, 16.0, 112.0, 112.0, 16.0, 112.0,
        // Inner hole (CW)
        44.0, 44.0, 44.0, 84.0, 84.0, 84.0, 84.0, 44.0,
      ];
      final List<double> pose1 = <double>[
        12.0,
        12.0,
        116.0,
        12.0,
        116.0,
        116.0,
        12.0,
        116.0,
        48.0,
        48.0,
        48.0,
        80.0,
        80.0,
        80.0,
        80.0,
        48.0,
      ];
      final IrDocument doc = _buildMorphDoc(
        verbs: verbs,
        poseCoords: <List<double>>[pose0, pose1],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillStencilCover));
    });

    test('unclosed single-contour morph stays on drawFillStencilCover', () {
      final List<(double, double)> sq = <(double, double)>[
        (24.0, 24.0),
        (104.0, 24.0),
        (104.0, 104.0),
        (24.0, 104.0),
      ];
      final List<(double, double)> diamond = <(double, double)>[
        (64.0, 12.0),
        (116.0, 64.0),
        (64.0, 116.0),
        (12.0, 64.0),
      ];
      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(4, closed: false),
        poseCoords: <List<double>>[_flattenPts(sq), _flattenPts(diamond)],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillStencilCover));
    });

    test('collinear flat-line morph pose stays on drawFillStencilCover', () {
      final List<(double, double)> sq = <(double, double)>[
        (24.0, 24.0),
        (104.0, 24.0),
        (104.0, 104.0),
        (24.0, 104.0),
      ];
      final List<(double, double)> flatLine = <(double, double)>[
        (10.0, 64.0),
        (45.0, 64.0),
        (85.0, 64.0),
        (118.0, 64.0),
      ];
      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(4),
        poseCoords: <List<double>>[_flattenPts(sq), _flattenPts(flatLine)],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillStencilCover));
    });

    test('collapsed zero-area morph pose stays on drawFillStencilCover', () {
      final List<(double, double)> sq = <(double, double)>[
        (24.0, 24.0),
        (104.0, 24.0),
        (104.0, 104.0),
        (24.0, 104.0),
      ];
      final List<(double, double)> collapsed = <(double, double)>[
        (64.0, 64.0),
        (64.0, 64.0),
        (64.0, 64.0),
        (64.0, 64.0),
      ];
      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(4),
        poseCoords: <List<double>>[_flattenPts(sq), _flattenPts(collapsed)],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillStencilCover));
    });

    test('winding-reversing morph (CCW -> CW) stays on drawFillStencilCover',
        () {
      final List<(double, double)> ccw = <(double, double)>[
        (24.0, 24.0),
        (104.0, 24.0),
        (104.0, 104.0),
        (24.0, 104.0),
      ];
      final List<(double, double)> cw = ccw.reversed.toList();
      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(4),
        poseCoords: <List<double>>[_flattenPts(ccw), _flattenPts(cw)],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillStencilCover));
    });

    test('180-degree spike backtrack pose stays on drawFillStencilCover', () {
      final List<(double, double)> sq = <(double, double)>[
        (20.0, 20.0),
        (64.0, 20.0),
        (108.0, 20.0),
        (108.0, 108.0),
        (20.0, 108.0),
      ];
      // Out-and-back collinear spike along top edge: (20,20)->(108,20)->(64,20)
      final List<(double, double)> spiked = <(double, double)>[
        (20.0, 20.0),
        (108.0, 20.0),
        (64.0, 20.0),
        (108.0, 108.0),
        (20.0, 108.0),
      ];
      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(5),
        poseCoords: <List<double>>[_flattenPts(sq), _flattenPts(spiked)],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillStencilCover));
    });

    test('multi-clip StateMachine morph conservatively stays on stencilCover',
        () {
      final List<(double, double)> sq = <(double, double)>[
        (24.0, 24.0),
        (104.0, 24.0),
        (104.0, 104.0),
        (24.0, 104.0),
      ];
      final List<(double, double)> diamond = <(double, double)>[
        (64.0, 12.0),
        (116.0, 64.0),
        (64.0, 116.0),
        (12.0, 64.0),
      ];
      final IrDocument doc = _buildMorphDoc(
        verbs: _polygonVerbs(4),
        poseCoords: <List<double>>[_flattenPts(sq), _flattenPts(diamond)],
        extraAnimations: <IrAnimation>[
          IrAnimation(
            name: 'idle',
            fps: 30,
            inPoint: 0,
            outPoint: 30,
          ),
        ],
        stateMachines: <IrStateMachine>[
          IrStateMachine(name: 'SM'),
        ],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend(
        options: FlutterGpuOptions(enableStateMachine: true),
      ).emit(doc);
      final List<List<int>> morphCmds = _morphFillCommands(out.data);

      expect(morphCmds, hasLength(1));
      expect(morphCmds.single[0], equals(VgpuCmdOp.drawFillStencilCover));
    });
  });
}
