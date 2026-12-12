// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

IrGeometry _rectGeom(double x, double y, double w, double h) => IrGeometry(
      kind: GeometryKind.rect,
      params: <double>[x, y, w, h, 0, 0],
    );

IrGeometry _trianglePath(double ox, double oy) => IrGeometry(
      kind: GeometryKind.staticPath,
      verbs: <int>[
        PathVerb.moveTo,
        PathVerb.lineTo,
        PathVerb.lineTo,
        PathVerb.close,
      ],
      coordinates: <double>[ox, oy, ox + 20, oy, ox + 10, oy + 20],
    );

IrPaint _solidFill(int argb, {double opacity = 1.0}) => IrPaint(
      style: CodecPaintStyle.fill,
      color: argb,
      opacity: opacity,
    );

IrDocument _baseDoc({
  double inPoint = 0.0,
  double outPoint = 60.0,
  List<IrNode>? nodes,
  List<IrGeometry>? geometries,
  List<IrPaint>? paints,
  List<IrTrack>? tracks,
}) {
  return IrDocument(
    width: 200,
    height: 200,
    fps: 60,
    inPoint: inPoint,
    outPoint: outPoint,
    geometries: geometries ?? <IrGeometry>[],
    paints: paints ?? <IrPaint>[],
    compositions: <IrComposition>[
      IrComposition(
        name: 'main',
        width: 200,
        height: 200,
        nodes: nodes ?? <IrNode>[],
      ),
    ],
    animations: <IrAnimation>[
      IrAnimation(
        name: 'main',
        fps: 60,
        inPoint: inPoint,
        outPoint: outPoint,
        tracks: tracks ?? <IrTrack>[],
      ),
    ],
  );
}

void main() {
  group('T2.1 — IrOptimizer node-ID compaction, protection & localized fixes',
      () {
    test('preserves and remaps vmNodePosX/Y targetSubId across DCE compaction',
        () {
      final IrDocument doc = _baseDoc(
        geometries: <IrGeometry>[_rectGeom(0, 0, 10, 10)],
        paints: <IrPaint>[_solidFill(0xFFFF0000)],
        nodes: <IrNode>[
          // Node 0: dead invisible node that will be pruned, shifting IDs
          IrNode(id: 0, kind: NodeKind.group, visible: false),
          // Node 1: invisible-opacity node targeted by vmNodePosX -> must survive
          IrNode(
            id: 1,
            kind: NodeKind.group,
            opacity: 0.0,
          ),
          // Node 2: visible shape
          IrNode(
            id: 2,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
        ],
      );
      doc.dataBindings.add(
        IrDataBind(
          compositionIndex: 0,
          targetKind: DataBindTargetKind.vmNodePosX,
          targetId: 0,
          targetSubId: 1,
          sourcePath: <int>[0, 0],
        ),
      );

      const IrOptimizer(
        OptimizationConfig(
          goal: OptimizationGoal.size,
          enableConstantFolding: false,
          enableKeyframeReduction: false,
          enableOpacityPeephole: false,
          enableStaticParametricBaking: false,
          enableTransformFlattening: false,
          enableGroupCollapsing: true,
          enablePathSimplification: false,
          enableDeadCodeElimination: true,
          enableResourceDeduplication: false,
          enableStaticSiblingCoalescing: false,
          enableStaticSubtreeAnalysis: false,
          enableTrackSorting: false,
        ),
      ).optimize(doc);

      // Dead node 0 pruned -> old node 1 shifts to ID 0 and survives!
      expect(doc.compositions.first.nodes.length, equals(2));
      expect(doc.dataBindings.length, equals(1));
      expect(doc.dataBindings.first.targetSubId, equals(0));
    });

    test(
        'remaps TrackTargetKind.liveConstraint when liveConstraints shift on compaction',
        () {
      final IrDocument doc = _baseDoc(
        geometries: <IrGeometry>[_rectGeom(0, 0, 10, 10)],
        paints: <IrPaint>[_solidFill(0xFF00FF00)],
        nodes: <IrNode>[
          // Node 0: kept owner for constraint 1
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          // Node 1: kept target for constraint 1
          IrNode(
            id: 1,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          // Node 2: dead node (only referenced by a constraint with invalid target 99)
          IrNode(id: 2, kind: NodeKind.group, visible: false),
        ],
        tracks: <IrTrack>[
          IrTrack(
            targetKind: TrackTargetKind.liveConstraint,
            targetId: 0,
            property: AnimatedProperty.constraintStrength,
            valueType: KeyframeValueType.scalar,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 0.0,
              ),
              IrKeyframe(
                frame: 30,
                valueType: KeyframeValueType.scalar,
                scalarValue: 1.0,
              ),
            ],
          ),
          IrTrack(
            targetKind: TrackTargetKind.liveConstraint,
            targetId: 1,
            property: AnimatedProperty.constraintStrength,
            valueType: KeyframeValueType.scalar,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 0.25,
              ),
              IrKeyframe(
                frame: 30,
                valueType: KeyframeValueType.scalar,
                scalarValue: 0.75,
              ),
            ],
          ),
        ],
      );
      // Constraint 0 references dead/missing target 99 -> dropped on compaction
      doc.liveConstraints.addAll(<IrLiveConstraint>[
        IrLiveConstraint(
          compositionIndex: 0,
          kind: LiveConstraintKind.translation,
          ownerNodeId: 2,
          targetNodeId: 99,
        ),
        IrLiveConstraint(
          compositionIndex: 0,
          kind: LiveConstraintKind.translation,
          ownerNodeId: 0,
          targetNodeId: 1,
        ),
      ]);

      // Add a genuinely dead node 3 so compaction triggers
      doc.compositions.first.nodes.add(
        IrNode(id: 3, kind: NodeKind.group, visible: false),
      );

      const IrOptimizer(
        OptimizationConfig(
          goal: OptimizationGoal.size,
          enableConstantFolding: false,
          enableKeyframeReduction: false,
          enableOpacityPeephole: false,
          enableStaticParametricBaking: false,
          enableTransformFlattening: false,
          enableGroupCollapsing: false,
          enablePathSimplification: false,
          enableDeadCodeElimination: true,
          enableResourceDeduplication: false,
          enableStaticSiblingCoalescing: false,
          enableStaticSubtreeAnalysis: false,
          enableTrackSorting: false,
        ),
      ).optimize(doc);

      // Constraint 0 had missing targetNodeId 99 -> removed; constraint 1 moved to index 0
      expect(doc.liveConstraints.length, equals(1));
      expect(doc.liveConstraints.first.ownerNodeId, equals(0));
      expect(doc.liveConstraints.first.targetNodeId, equals(1));
      // Track targeting old constraint 1 must be remapped to 0; track for old 0 pruned
      final List<IrTrack> lcTracks = doc.animations.first.tracks
          .where((IrTrack t) => t.targetKind == TrackTargetKind.liveConstraint)
          .toList();
      expect(lcTracks.length, equals(1));
      expect(lcTracks.first.targetId, equals(0));
      expect(lcTracks.first.keyframes.first.scalarValue, closeTo(0.25, 1e-6));
    });

    test(
        'DCE protects listener hitboxes, liveConstraints, bones, solo ancestors & artboard-wide listeners',
        () {
      final IrDocument doc = _baseDoc(
        geometries: <IrGeometry>[_rectGeom(0, 0, 50, 50)],
        paints: <IrPaint>[_solidFill(0xFFFFFFFF)],
        nodes: <IrNode>[
          // Node 0: dead unreferenced node (triggers compaction)
          IrNode(id: 0, kind: NodeKind.group, visible: false),
          // Node 1: opacity 0 parent wrapping listener hitbox (node 2)
          IrNode(id: 1, kind: NodeKind.group, opacity: 0.0),
          IrNode(
            id: 2,
            parentId: 1,
            kind: NodeKind.shape,
            opacity: 0.0,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          // Node 3: opacity 0 parent wrapping solo node (node 4) and its child (node 5)
          IrNode(id: 3, kind: NodeKind.group, opacity: 0.0),
          IrNode(id: 4, parentId: 3, kind: NodeKind.solo, soloActiveChild: 0),
          IrNode(
            id: 5,
            parentId: 4,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          // Node 6: opacity 0 parent wrapping a bone (node 7)
          IrNode(id: 6, kind: NodeKind.group, opacity: 0.0),
          IrNode(id: 7, parentId: 6, kind: NodeKind.bone, boneLength: 40),
          // Node 8: opacity 0 parent wrapping liveConstraint target (node 9)
          IrNode(id: 8, kind: NodeKind.group, opacity: 0.0),
          IrNode(id: 9, parentId: 8, kind: NodeKind.group),
        ],
      );
      doc.stateMachines.add(
        IrStateMachine(
          name: 'SM',
          listeners: <IrStateMachineListener>[
            IrStateMachineListener(
              targetNodeId: 2,
              event: PointerListenerEvent.pointerDown,
              inputIndex: 0,
            ),
            // Artboard-wide listener (kNoResourceId) must NOT be deleted!
            IrStateMachineListener(
              targetNodeId: kNoResourceId,
              event: PointerListenerEvent.pointerMove,
              inputIndex: 0,
            ),
          ],
        ),
      );
      doc.liveConstraints.add(
        IrLiveConstraint(
          compositionIndex: 0,
          kind: LiveConstraintKind.translation,
          ownerNodeId: 7,
          targetNodeId: 9,
        ),
      );

      const IrOptimizer(
        OptimizationConfig(
          goal: OptimizationGoal.size,
          enableConstantFolding: false,
          enableKeyframeReduction: false,
          enableOpacityPeephole: false,
          enableStaticParametricBaking: false,
          enableTransformFlattening: false,
          enableGroupCollapsing: false,
          enablePathSimplification: false,
          enableDeadCodeElimination: true,
          enableResourceDeduplication: false,
          enableStaticSiblingCoalescing: false,
          enableStaticSubtreeAnalysis: false,
          enableTrackSorting: false,
        ),
      ).optimize(doc);

      // Only node 0 was dead; all 9 remaining nodes (1..9 -> 0..8) must survive!
      expect(doc.compositions.first.nodes.length, equals(9));
      expect(doc.stateMachines.first.listeners.length, equals(2));
      expect(doc.stateMachines.first.listeners[0].targetNodeId, equals(1));
      expect(
        doc.stateMachines.first.listeners[1].targetNodeId,
        equals(kNoResourceId),
      );
      expect(doc.liveConstraints.length, equals(1));
      expect(doc.liveConstraints.first.ownerNodeId, equals(6));
      expect(doc.liveConstraints.first.targetNodeId, equals(8));
    });

    test(
        'ConstantFolding checks stringValue and uses scaled epsilon for normalized/affine tracks',
        () {
      final IrDocument doc = _baseDoc(
        nodes: <IrNode>[IrNode(id: 0, kind: NodeKind.group)],
        tracks: <IrTrack>[
          // intVal track with different stringValues -> NOT constant
          IrTrack(
            targetKind: TrackTargetKind.textRun,
            targetId: 0,
            property: AnimatedProperty.textValue,
            valueType: KeyframeValueType.intVal,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.intVal,
                intValue: 0,
                stringValue: 'Hello',
              ),
              IrKeyframe(
                frame: 30,
                valueType: KeyframeValueType.intVal,
                intValue: 0,
                stringValue: 'World',
              ),
            ],
          ),
          // scaleX varying by 5e-5 (> 1e-4 / 200 = 5e-7) -> NOT constant
          IrTrack(
            targetKind: TrackTargetKind.node,
            targetId: 0,
            property: AnimatedProperty.scaleX,
            valueType: KeyframeValueType.scalar,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 1.0,
              ),
              IrKeyframe(
                frame: 30,
                valueType: KeyframeValueType.scalar,
                scalarValue: 1.00005,
              ),
            ],
          ),
          // affineMatrix scale term varying by 5e-5 (weighted * 200 = 0.01 > 1e-4) -> NOT constant
          IrTrack(
            targetKind: TrackTargetKind.node,
            targetId: 0,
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
                floatListValue: <double>[1.00005, 0, 0, 1, 0, 0],
              ),
            ],
          ),
        ],
      );

      doc.textConfigs.add(IrTextConfig(text: 'A'));
      const IrOptimizer(
        OptimizationConfig(
          goal: OptimizationGoal.size,
          enableConstantFolding: true,
          enableKeyframeReduction: false,
          enableOpacityPeephole: false,
          enableStaticParametricBaking: false,
          enableTransformFlattening: false,
          enableGroupCollapsing: false,
          enablePathSimplification: false,
          enableDeadCodeElimination: false,
          enableResourceDeduplication: false,
          enableStaticSiblingCoalescing: false,
          enableStaticSubtreeAnalysis: false,
          enableTrackSorting: false,
        ),
      ).optimize(doc);

      expect(doc.animations.first.tracks.length, equals(3));
    });

    test(
        'StaticParametricBaking skips layoutWidth geoms and negative/zero rect sizes',
        () {
      final IrDocument doc = _baseDoc(
        geometries: <IrGeometry>[
          _rectGeom(0, 0, 100, 50), // bound by layoutWidth -> keep rect
          _rectGeom(0, 0, -20, 50), // negative width -> do not throw or bake
          _rectGeom(0, 0, 40, 40), // normal static rect -> bake to staticPath
        ],
        paints: <IrPaint>[_solidFill(0xFF0000FF)],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0, 1, 2],
            paintIds: <int>[0],
          ),
        ],
      );
      doc.dataBindings.add(
        IrDataBind(
          compositionIndex: 0,
          targetKind: DataBindTargetKind.layoutWidth,
          targetId: 0,
          sourcePath: <int>[0, 0],
        ),
      );

      const IrOptimizer(
        OptimizationConfig(
          goal: OptimizationGoal.speed,
          enableConstantFolding: false,
          enableKeyframeReduction: false,
          enableOpacityPeephole: false,
          enableStaticParametricBaking: true,
          enableTransformFlattening: false,
          enableGroupCollapsing: false,
          enablePathSimplification: false,
          enableDeadCodeElimination: false,
          enableResourceDeduplication: false,
          enableStaticSiblingCoalescing: false,
          enableStaticSubtreeAnalysis: false,
          enableTrackSorting: false,
        ),
      ).optimize(doc);

      expect(doc.geometries[0].kind, equals(GeometryKind.rect));
      expect(doc.geometries[1].kind, equals(GeometryKind.rect));
      expect(doc.geometries[2].kind, equals(GeometryKind.staticPath));
    });

    test('TransformFlattening skips geometries shared as motionPathGeometryId',
        () {
      final IrDocument doc = _baseDoc(
        geometries: <IrGeometry>[_trianglePath(0, 0)],
        paints: <IrPaint>[_solidFill(0xFFFF0000)],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            transform: IrTransform(posX: 50, posY: 25),
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          IrNode(
            id: 1,
            kind: NodeKind.group,
            motionPathGeometryId: 0,
          ),
        ],
      );

      final OptimizationReport report = const IrOptimizer(
        OptimizationConfig(
          goal: OptimizationGoal.size,
          enableConstantFolding: false,
          enableKeyframeReduction: false,
          enableOpacityPeephole: false,
          enableStaticParametricBaking: false,
          enableTransformFlattening: true,
          enableGroupCollapsing: false,
          enablePathSimplification: false,
          enableDeadCodeElimination: false,
          enableResourceDeduplication: false,
          enableStaticSiblingCoalescing: false,
          enableStaticSubtreeAnalysis: false,
          enableTrackSorting: false,
        ),
      ).optimize(doc);

      expect(report.transformsFlattened, equals(0));
      expect(doc.compositions.first.nodes[0].transform.posX, equals(50.0));
      expect(doc.geometries[0].coordinates[0], equals(0.0));
    });

    test('GroupCollapsing respects negative doc.inPoint', () {
      final IrDocument doc = _baseDoc(
        inPoint: -10.0,
        outPoint: 60.0,
        geometries: <IrGeometry>[_rectGeom(0, 0, 10, 10)],
        paints: <IrPaint>[_solidFill(0xFFFF0000)],
        nodes: <IrNode>[
          // Group enters at frame 0 > inPoint (-10) -> must NOT collapse!
          IrNode(id: 0, kind: NodeKind.group, inFrame: 0.0),
          IrNode(
            id: 1,
            parentId: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
        ],
      );

      const IrOptimizer(
        OptimizationConfig(
          goal: OptimizationGoal.size,
          enableConstantFolding: false,
          enableKeyframeReduction: false,
          enableOpacityPeephole: false,
          enableStaticParametricBaking: false,
          enableTransformFlattening: false,
          enableGroupCollapsing: true,
          enablePathSimplification: false,
          enableDeadCodeElimination: false,
          enableResourceDeduplication: false,
          enableStaticSiblingCoalescing: false,
          enableStaticSubtreeAnalysis: false,
          enableTrackSorting: false,
        ),
      ).optimize(doc);

      expect(doc.compositions.first.nodes.length, equals(2));
    });

    test('StaticSubtreeAnalysis inspects all clips [inPoint, outPoint]', () {
      final IrDocument doc = _baseDoc(
        inPoint: 0.0,
        outPoint: 60.0,
        geometries: <IrGeometry>[_trianglePath(0, 0), _trianglePath(40, 0)],
        paints: <IrPaint>[_solidFill(0xFFFF0000)],
        nodes: <IrNode>[
          IrNode(id: 0, kind: NodeKind.group),
          IrNode(
            id: 1,
            parentId: 0,
            kind: NodeKind.shape,
            inFrame: 0.0,
            outFrame:
                60.0, // static for clip 0, but cuts off in clip 1 (0..120)!
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          IrNode(
            id: 2,
            parentId: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[1],
            paintIds: <int>[0],
          ),
        ],
      );
      doc.animations.add(
        IrAnimation(name: 'longClip', fps: 60, inPoint: 0, outPoint: 120),
      );

      final OptimizationReport report = const IrOptimizer(
        OptimizationConfig(
          goal: OptimizationGoal.speed,
          enableConstantFolding: false,
          enableKeyframeReduction: false,
          enableOpacityPeephole: false,
          enableStaticParametricBaking: false,
          enableTransformFlattening: false,
          enableGroupCollapsing: false,
          enablePathSimplification: false,
          enableDeadCodeElimination: false,
          enableResourceDeduplication: false,
          enableStaticSiblingCoalescing: false,
          enableStaticSubtreeAnalysis: true,
          enableTrackSorting: false,
        ),
      ).optimize(doc);

      expect(report.staticSubtreesTagged, equals(0));
      expect(doc.compositions.first.nodes[0].isStaticSubtree, isFalse);
    });
  });

  group(
      'T2.2 — Sorting, coalescing, keyframe reduction, path simplification, dedup & opacity',
      () {
    test(
        'Pass 0 sorts keyframes stably for >32 keyframes (preserving equal-timestamp step order) before reduction',
        () {
      // Build 50 keyframes with equal-timestamp step/revert pairs at frames 10, 20, 30
      final List<IrKeyframe> kfs = <IrKeyframe>[];
      for (int i = 0; i < 40; i++) {
        final double frame = (i ~/ 2).toDouble();
        // Alternating values at the SAME timestamp: first 0.0, then 100.0
        final double val = (i % 2 == 0) ? 0.0 : 100.0;
        kfs.add(
          IrKeyframe(
            frame: frame,
            valueType: KeyframeValueType.scalar,
            scalarValue: val,
            interpolation: InterpolationMode.hold,
          ),
        );
      }
      // Put a later keyframe at the very front to test Pass 0 sorting
      kfs.insert(
        0,
        IrKeyframe(
          frame: 50.0,
          valueType: KeyframeValueType.scalar,
          scalarValue: 50.0,
          interpolation: InterpolationMode.hold,
        ),
      );

      final IrDocument doc = _baseDoc(
        nodes: <IrNode>[IrNode(id: 0, kind: NodeKind.group)],
        tracks: <IrTrack>[
          IrTrack(
            targetKind: TrackTargetKind.node,
            targetId: 0,
            property: AnimatedProperty.positionX,
            valueType: KeyframeValueType.scalar,
            keyframes: kfs,
          ),
        ],
      );

      const IrOptimizer(
        OptimizationConfig(
          goal: OptimizationGoal.size,
          enableConstantFolding: true,
          enableKeyframeReduction: false,
          enableOpacityPeephole: false,
          enableStaticParametricBaking: false,
          enableTransformFlattening: false,
          enableGroupCollapsing: false,
          enablePathSimplification: false,
          enableDeadCodeElimination: false,
          enableResourceDeduplication: false,
          enableStaticSiblingCoalescing: false,
          enableStaticSubtreeAnalysis: false,
          enableTrackSorting: true,
        ),
      ).optimize(doc);

      final List<IrKeyframe> sorted =
          doc.animations.first.tracks.first.keyframes;
      expect(sorted.last.frame, equals(50.0));
      // Every equal-timestamp pair must retain exact original order: 0.0 then 100.0
      for (int i = 0; i < 40; i += 2) {
        expect(sorted[i].frame, equals((i ~/ 2).toDouble()));
        expect(sorted[i].scalarValue, equals(0.0));
        expect(sorted[i + 1].frame, equals((i ~/ 2).toDouble()));
        expect(sorted[i + 1].scalarValue, equals(100.0));
      }
    });

    test(
        'StaticSiblingCoalescing respects inFrame/outFrame, solo parents, uvMesh, skins, followPaths & DataBinds',
        () {
      final IrDocument doc = _baseDoc(
        geometries: <IrGeometry>[
          _rectGeom(0, 0, 10, 10), // 0: mismatched outFrame
          _rectGeom(30, 0, 10, 10), // 1: mismatched outFrame
          _rectGeom(0, 30, 10, 10), // 2: solo child 0
          _rectGeom(30, 30, 10, 10), // 3: solo child 1
          IrGeometry(
            kind: GeometryKind.uvMesh,
            coordinates: <double>[0, 0, 10, 0, 10, 10],
            params: <double>[0, 0, 1, 0, 1, 1],
            indices: <int>[0, 1, 2],
          ), // 4: uvMesh
          _rectGeom(60, 0, 10, 10), // 5: coalescable sibling A
          _rectGeom(90, 0, 10, 10), // 6: coalescable sibling B
          _rectGeom(120, 0, 10, 10), // 7: layoutWidth data-bound
        ],
        paints: <IrPaint>[
          _solidFill(0xFFFF0000), // 0: normal
          _solidFill(0xFF00FF00), // 1: paintColor data-bound
        ],
        nodes: <IrNode>[
          // Group 0: mismatched inFrame/outFrame siblings -> do NOT coalesce
          IrNode(id: 0, kind: NodeKind.group),
          IrNode(
            id: 1,
            parentId: 0,
            kind: NodeKind.shape,
            inFrame: 0,
            outFrame: 20,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          IrNode(
            id: 2,
            parentId: 0,
            kind: NodeKind.shape,
            inFrame: 10,
            outFrame: 40,
            geometryIds: <int>[1],
            paintIds: <int>[0],
          ),
          // Node 3: Solo parent -> children must NOT coalesce!
          IrNode(id: 3, kind: NodeKind.solo, soloActiveChild: 0),
          IrNode(
            id: 4,
            parentId: 3,
            kind: NodeKind.shape,
            geometryIds: <int>[2],
            paintIds: <int>[0],
          ),
          IrNode(
            id: 5,
            parentId: 3,
            kind: NodeKind.shape,
            geometryIds: <int>[3],
            paintIds: <int>[0],
          ),
          // Group 6: uvMesh + layoutWidth + paintColor -> do NOT coalesce
          IrNode(id: 6, kind: NodeKind.group),
          IrNode(
            id: 7,
            parentId: 6,
            kind: NodeKind.shape,
            geometryIds: <int>[4],
            paintIds: <int>[0],
          ),
          IrNode(
            id: 8,
            parentId: 6,
            kind: NodeKind.shape,
            geometryIds: <int>[7],
            paintIds: <int>[0],
          ),
          // Group 9: two genuinely static disjoint siblings -> MUST coalesce!
          IrNode(id: 9, kind: NodeKind.group),
          IrNode(
            id: 10,
            parentId: 9,
            kind: NodeKind.shape,
            inFrame: 5,
            outFrame: 50,
            geometryIds: <int>[5],
            paintIds: <int>[0],
          ),
          IrNode(
            id: 11,
            parentId: 9,
            kind: NodeKind.shape,
            inFrame: 5,
            outFrame: 50,
            geometryIds: <int>[6],
            paintIds: <int>[0],
          ),
        ],
      );
      doc.dataBindings.addAll(<IrDataBind>[
        IrDataBind(
          compositionIndex: 0,
          targetKind: DataBindTargetKind.layoutWidth,
          targetId: 7,
          sourcePath: <int>[0, 0],
        ),
        IrDataBind(
          compositionIndex: 0,
          targetKind: DataBindTargetKind.paintColor,
          targetId: 1,
          sourcePath: <int>[0, 1],
        ),
      ]);

      const IrOptimizer(
        OptimizationConfig(
          goal: OptimizationGoal.size,
          enableConstantFolding: false,
          enableKeyframeReduction: false,
          enableOpacityPeephole: false,
          enableStaticParametricBaking: false,
          enableTransformFlattening: false,
          enableGroupCollapsing: false,
          enablePathSimplification: false,
          enableDeadCodeElimination: false,
          enableResourceDeduplication: false,
          enableStaticSiblingCoalescing: true,
          enableStaticSubtreeAnalysis: false,
          enableTrackSorting: false,
        ),
      ).optimize(doc);

      final List<IrNode> nodes = doc.compositions.first.nodes;
      // Mismatched lifespan siblings both remain visible
      expect(nodes[1].visible, isTrue);
      expect(nodes[2].visible, isTrue);
      // Solo children both remain visible
      expect(nodes[4].visible, isTrue);
      expect(nodes[5].visible, isTrue);
      // uvMesh & layoutWidth siblings remain visible
      expect(nodes[7].visible, isTrue);
      expect(nodes[8].visible, isTrue);
      // Matching static disjoint siblings coalesced: node 10 kept, node 11 hidden
      expect(nodes[10].visible, isTrue);
      expect(nodes[11].visible, isFalse);
    });

    test(
        'KeyframeReduction fixes tail-trim drift, preserves cubic overshoot & uses sensitive opacity/gradientStops eps',
        () {
      // 1. Staircase tail of 10 steps of 0.4 each (total drift 4.0 > eps 0.5)
      final List<IrKeyframe> stair = <IrKeyframe>[
        IrKeyframe(
          frame: 0,
          valueType: KeyframeValueType.scalar,
          scalarValue: 0.0,
          interpolation: InterpolationMode.hold,
        ),
        for (int i = 1; i <= 10; i++)
          IrKeyframe(
            frame: i * 5.0,
            valueType: KeyframeValueType.scalar,
            scalarValue: i * 0.4,
            interpolation: InterpolationMode.hold,
          ),
      ];
      // 2. Cubic Bezier overshoot with small endpoint delta (0.1 < eps 0.5)
      final List<IrKeyframe> overshoot = <IrKeyframe>[
        IrKeyframe(
          frame: 0,
          valueType: KeyframeValueType.scalar,
          scalarValue: 10.0,
          interpolation: InterpolationMode.cubicBezier,
          easingX1: 0.3,
          easingY1: 5.0,
          easingX2: 0.7,
          easingY2: 1.0,
        ),
        IrKeyframe(
          frame: 30,
          valueType: KeyframeValueType.scalar,
          scalarValue: 10.1,
          interpolation: InterpolationMode.linear,
        ),
      ];
      // 3. Opacity ramp from 0.0 to 0.05 (must NOT collapse under eps 0.5)
      final List<IrKeyframe> opacityTrack = <IrKeyframe>[
        IrKeyframe(
          frame: 0,
          valueType: KeyframeValueType.scalar,
          scalarValue: 0.0,
        ),
        IrKeyframe(
          frame: 30,
          valueType: KeyframeValueType.scalar,
          scalarValue: 0.05,
        ),
      ];
      // 4. GradientStops ramp from 0.0 to 0.05 (must NOT collapse under eps 0.5)
      final List<IrKeyframe> gradTrack = <IrKeyframe>[
        IrKeyframe(
          frame: 0,
          valueType: KeyframeValueType.floatList,
          floatListValue: <double>[0.0, 1.0, 0.0, 0.0, 1.0],
        ),
        IrKeyframe(
          frame: 30,
          valueType: KeyframeValueType.floatList,
          floatListValue: <double>[0.05, 1.0, 0.0, 0.0, 1.0],
        ),
      ];

      final IrDocument doc = _baseDoc(
        nodes: <IrNode>[IrNode(id: 0, kind: NodeKind.group)],
        tracks: <IrTrack>[
          IrTrack(
            targetKind: TrackTargetKind.node,
            targetId: 0,
            property: AnimatedProperty.positionX,
            valueType: KeyframeValueType.scalar,
            keyframes: stair,
          ),
          IrTrack(
            targetKind: TrackTargetKind.node,
            targetId: 0,
            property: AnimatedProperty.positionY,
            valueType: KeyframeValueType.scalar,
            keyframes: overshoot,
          ),
          IrTrack(
            targetKind: TrackTargetKind.node,
            targetId: 0,
            property: AnimatedProperty.opacity,
            valueType: KeyframeValueType.scalar,
            keyframes: opacityTrack,
          ),
          IrTrack(
            targetKind: TrackTargetKind.shader,
            targetId: 0,
            property: AnimatedProperty.gradientStops,
            valueType: KeyframeValueType.floatList,
            keyframes: gradTrack,
          ),
        ],
      );

      doc.shaders.add(
        IrShader(
          kind: ShaderKind.linearGradient,
          colors: <int>[0xFF000000, 0xFFFFFFFF],
          stops: <double>[0.0, 1.0],
        ),
      );
      const IrOptimizer(
        OptimizationConfig(
          goal: OptimizationGoal.size,
          keyframeEpsilon: 0.5,
          enableConstantFolding: false,
          enableKeyframeReduction: true,
          enableOpacityPeephole: false,
          enableStaticParametricBaking: false,
          enableTransformFlattening: false,
          enableGroupCollapsing: false,
          enablePathSimplification: false,
          enableDeadCodeElimination: false,
          enableResourceDeduplication: false,
          enableStaticSiblingCoalescing: false,
          enableStaticSubtreeAnalysis: false,
          enableTrackSorting: false,
        ),
      ).optimize(doc);

      // Staircase final value must stay within epsilon (0.5) of original 4.0
      final double stairFinal =
          doc.animations.first.tracks[0].keyframes.last.scalarValue;
      expect((stairFinal - 4.0).abs(), lessThanOrEqualTo(0.5 + 1e-6));
      // Cubic overshoot track must retain both keyframes
      expect(doc.animations.first.tracks[1].keyframes.length, equals(2));
      // Opacity & gradientStops tracks must retain both keyframes
      expect(doc.animations.first.tracks[2].keyframes.length, equals(2));
      expect(doc.animations.first.tracks[3].keyframes.length, equals(2));
    });

    test(
        'PathSimplification preserves 180-deg spikes, cubic overshoots, round-cap dots, close cursor & motionPaths without chained drift',
        () {
      // 0: 180-deg needle spike: (0,0) -> (100,0) -> (0,0)
      final IrGeometry spike = IrGeometry(
        kind: GeometryKind.staticPath,
        verbs: <int>[PathVerb.moveTo, PathVerb.lineTo, PathVerb.lineTo],
        coordinates: <double>[0, 0, 100, 0, 0, 0],
      );
      // 1: Collinear cubic Bezier overshoot: (0,0) -> C(200,0, -100,0, 100,0)
      final IrGeometry overshootCubic = IrGeometry(
        kind: GeometryKind.staticPath,
        verbs: <int>[PathVerb.moveTo, PathVerb.cubicTo],
        coordinates: <double>[0, 0, 200, 0, -100, 0, 100, 0],
      );
      // 2: Round-cap dot: M 10 10 L 10 10
      final IrGeometry roundDot = IrGeometry(
        kind: GeometryKind.staticPath,
        verbs: <int>[PathVerb.moveTo, PathVerb.lineTo],
        coordinates: <double>[10, 10, 10, 10],
      );
      // 3: Close cursor reset: M 0 0 L 10 0 L 10 10 Z L 10 10
      // After Z, cursor is back at (0,0), so L(10,10) has dist ~14.14 (not 0!)
      final IrGeometry closeReset = IrGeometry(
        kind: GeometryKind.staticPath,
        verbs: <int>[
          PathVerb.moveTo,
          PathVerb.lineTo,
          PathVerb.lineTo,
          PathVerb.close,
          PathVerb.lineTo,
        ],
        coordinates: <double>[0, 0, 10, 0, 10, 10, 10, 10],
      );
      // 4: Gentle circular arc polyline (radius 100, 20 steps) -> no chained drift > tol
      final List<int> arcVerbs = <int>[PathVerb.moveTo];
      final List<double> arcCoords = <double>[100, 0];
      for (int i = 1; i <= 20; i++) {
        final double ang = (math.pi / 2) * (i / 20.0);
        arcVerbs.add(PathVerb.lineTo);
        arcCoords.addAll(<double>[100 * math.cos(ang), 100 * math.sin(ang)]);
      }
      final IrGeometry arcPoly = IrGeometry(
        kind: GeometryKind.staticPath,
        verbs: arcVerbs,
        coordinates: arcCoords,
      );
      // 5: Motion path with collinear segments -> excluded from simplification
      final IrGeometry motionPath = IrGeometry(
        kind: GeometryKind.staticPath,
        verbs: <int>[PathVerb.moveTo, PathVerb.lineTo, PathVerb.lineTo],
        coordinates: <double>[0, 0, 50, 0, 100, 0],
      );

      final IrDocument doc = _baseDoc(
        geometries: <IrGeometry>[
          spike,
          overshootCubic,
          roundDot,
          closeReset,
          arcPoly,
          motionPath,
        ],
        paints: <IrPaint>[
          _solidFill(0xFFFF0000),
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFF000000,
            strokeWidth: 4,
            strokeCap: CodecStrokeCap.round,
          ),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0, 1, 3, 4],
            paintIds: <int>[0],
          ),
          IrNode(
            id: 1,
            kind: NodeKind.shape,
            geometryIds: <int>[2],
            paintIds: <int>[1],
          ),
          IrNode(
            id: 2,
            kind: NodeKind.group,
            motionPathGeometryId: 5,
          ),
        ],
      );

      const IrOptimizer(
        OptimizationConfig(
          goal: OptimizationGoal.size,
          pathSimplifyTolerance: 0.5,
          enableConstantFolding: false,
          enableKeyframeReduction: false,
          enableOpacityPeephole: false,
          enableStaticParametricBaking: false,
          enableTransformFlattening: false,
          enableGroupCollapsing: false,
          enablePathSimplification: true,
          enableDeadCodeElimination: false,
          enableResourceDeduplication: false,
          enableStaticSiblingCoalescing: false,
          enableStaticSubtreeAnalysis: false,
          enableTrackSorting: false,
        ),
      ).optimize(doc);

      // 0: Needle spike preserved (still 3 verbs, peak at x=100)
      expect(doc.geometries[0].verbs.length, equals(3));
      expect(doc.geometries[0].coordinates[2], equals(100.0));
      // 1: Collinear cubic overshoot NOT demoted to lineTo
      expect(doc.geometries[1].verbs,
          equals(<int>[PathVerb.moveTo, PathVerb.cubicTo]));
      // 2: Round-cap dot preserved
      expect(doc.geometries[2].verbs,
          equals(<int>[PathVerb.moveTo, PathVerb.lineTo]));
      // 3: Close cursor reset preserved final L(10,10)
      expect(doc.geometries[3].verbs.last, equals(PathVerb.lineTo));
      // 4: Arc polyline must NOT collapse into a single straight chord (mid-arc error would be ~29px >> 0.5)
      expect(doc.geometries[4].verbs.length, greaterThan(4));
      // 5: Motion path untouched
      expect(doc.geometries[5].verbs.length, equals(3));
    });

    test(
        'ResourceDeduplication excludes DataBindTargetKind.paintColor & layoutWidth',
        () {
      final IrDocument doc = _baseDoc(
        geometries: <IrGeometry>[
          _rectGeom(0, 0, 50, 50),
          _rectGeom(0, 0, 50, 50),
        ],
        paints: <IrPaint>[
          _solidFill(0xFFFF0000),
          _solidFill(0xFFFF0000),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          IrNode(
            id: 1,
            kind: NodeKind.shape,
            geometryIds: <int>[1],
            paintIds: <int>[1],
          ),
        ],
      );
      doc.dataBindings.addAll(<IrDataBind>[
        IrDataBind(
          compositionIndex: 0,
          targetKind: DataBindTargetKind.layoutWidth,
          targetId: 0,
          sourcePath: <int>[0, 0],
        ),
        IrDataBind(
          compositionIndex: 0,
          targetKind: DataBindTargetKind.paintColor,
          targetId: 0,
          sourcePath: <int>[0, 1],
        ),
      ]);

      const IrOptimizer(
        OptimizationConfig(
          goal: OptimizationGoal.size,
          enableConstantFolding: false,
          enableKeyframeReduction: false,
          enableOpacityPeephole: false,
          enableStaticParametricBaking: false,
          enableTransformFlattening: false,
          enableGroupCollapsing: false,
          enablePathSimplification: false,
          enableDeadCodeElimination: false,
          enableResourceDeduplication: true,
          enableStaticSiblingCoalescing: false,
          enableStaticSubtreeAnalysis: false,
          enableTrackSorting: false,
        ),
      ).optimize(doc);

      expect(doc.geometries.length, equals(2));
      expect(doc.paints.length, equals(2));
    });

    test(
        'OpacityPeephole counts text paint refs and guards nodeOpacity, ArtboardList & masks',
        () {
      final IrDocument doc = _baseDoc(
        geometries: <IrGeometry>[_rectGeom(0, 0, 40, 40)],
        paints: <IrPaint>[
          _solidFill(0xFFFF0000), // 0: shared with textConfig -> must clone!
          _solidFill(0xFF00FF00), // 1: used on nodeOpacity-bound node
          _solidFill(0xFF0000FF), // 2: used on masked node
        ],
        nodes: <IrNode>[
          // 0: shape sharing paint 0 with textConfig -> clones paint instead of mutating paint 0
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            opacity: 0.5,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          // 1: node targeted by DataBind nodeOpacity -> must NOT fold
          IrNode(
            id: 1,
            kind: NodeKind.shape,
            opacity: 0.5,
            geometryIds: <int>[0],
            paintIds: <int>[1],
          ),
          // 2: masked shape -> must NOT fold
          IrNode(
            id: 2,
            kind: NodeKind.shape,
            opacity: 0.5,
            geometryIds: <int>[0],
            paintIds: <int>[2],
            masks: <IrMask>[
              IrMask(geometryId: 0, mode: MaskMode.add),
            ],
          ),
          // 3: ArtboardList host group -> must NOT push opacity down to child 4
          IrNode(id: 3, kind: NodeKind.group, opacity: 0.5),
          IrNode(
            id: 4,
            parentId: 3,
            kind: NodeKind.shape,
            opacity: 1.0,
            geometryIds: <int>[0],
            paintIds: <int>[1],
          ),
        ],
      );
      doc.textConfigs.add(IrTextConfig(text: 'hi', fillPaintId: 0));
      doc.dataBindings.add(
        IrDataBind(
          compositionIndex: 0,
          targetKind: DataBindTargetKind.nodeOpacity,
          targetId: 1,
          sourcePath: <int>[0, 0],
        ),
      );
      doc.artboardLists.add(
        IrArtboardList(
          compositionIndex: 0,
          hostNodeId: 3,
          itemCompositionIndex: 0,
          sourcePath: <int>[0, 1],
        ),
      );

      const IrOptimizer(
        OptimizationConfig(
          goal: OptimizationGoal.size,
          enableConstantFolding: false,
          enableKeyframeReduction: false,
          enableOpacityPeephole: true,
          enableStaticParametricBaking: false,
          enableTransformFlattening: false,
          enableGroupCollapsing: false,
          enablePathSimplification: false,
          enableDeadCodeElimination: false,
          enableResourceDeduplication: false,
          enableStaticSiblingCoalescing: false,
          enableStaticSubtreeAnalysis: false,
          enableTrackSorting: false,
        ),
      ).optimize(doc);

      // Paint 0 was shared with textConfig -> cloned to paint 3, paint 0 opacity stays 1.0!
      expect(doc.paints[0].opacity, equals(1.0));
      expect(doc.paints.length, equals(4));
      expect(doc.compositions.first.nodes[0].paintIds.first, equals(3));
      expect(doc.paints[3].opacity, closeTo(0.5, 1e-6));
      // Node 1 (nodeOpacity), Node 2 (masked), Node 3 (ArtboardList) all keep opacity 0.5
      expect(doc.compositions.first.nodes[1].opacity, closeTo(0.5, 1e-6));
      expect(doc.compositions.first.nodes[2].opacity, closeTo(0.5, 1e-6));
      expect(doc.compositions.first.nodes[3].opacity, closeTo(0.5, 1e-6));
      expect(doc.compositions.first.nodes[4].opacity, closeTo(1.0, 1e-6));
    });

    test(
        'OptimizationGoal equivalence: none, size, balanced, speed produce consistent decoded outputs across SVG and Lottie fixtures',
        () {
      final Uint8List svgBytes = Uint8List.fromList(utf8.encode('''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">
  <g opacity="0.8">
    <rect x="10" y="10" width="30" height="30" fill="#ff0000">
      <animate attributeName="x" from="10" to="50" dur="1s" repeatCount="indefinite"/>
    </rect>
    <circle cx="70" cy="70" r="15" fill="#00ff00"/>
  </g>
</svg>
'''));

      final Uint8List lottieBytes =
          Uint8List.fromList(utf8.encode(jsonEncode(<String, Object>{
        'v': '5.7.4',
        'fr': 30,
        'ip': 0,
        'op': 30,
        'w': 100,
        'h': 100,
        'layers': <Map<String, Object>>[
          <String, Object>{
            'ty': 4,
            'nm': 'Box',
            'ip': 0,
            'op': 30,
            'st': 0,
            'ks': <String, Object>{
              'o': <String, Object>{'a': 0, 'k': 100},
              'r': <String, Object>{'a': 0, 'k': 0},
              'p': <String, Object>{
                'a': 1,
                'k': <Map<String, Object>>[
                  <String, Object>{
                    't': 0,
                    's': <double>[20, 50],
                    'e': <double>[80, 50],
                  },
                  <String, Object>{
                    't': 30,
                    's': <double>[80, 50],
                  },
                ],
              },
              'a': <String, Object>{
                'a': 0,
                'k': <double>[0, 0]
              },
              's': <String, Object>{
                'a': 0,
                'k': <double>[100, 100]
              },
            },
            'shapes': <Map<String, Object>>[
              <String, Object>{
                'ty': 'rc',
                'p': <String, Object>{
                  'a': 0,
                  'k': <double>[0, 0]
                },
                's': <String, Object>{
                  'a': 0,
                  'k': <double>[20, 20]
                },
                'r': <String, Object>{'a': 0, 'k': 4},
              },
              <String, Object>{
                'ty': 'fl',
                'c': <String, Object>{
                  'a': 0,
                  'k': <double>[0.2, 0.4, 0.8, 1.0]
                },
                'o': <String, Object>{'a': 0, 'k': 100},
              },
            ],
          },
        ],
      })));

      const VectorAnimationCompiler compiler = VectorAnimationCompiler();
      const VectorAnimationsCodec codec = VectorAnimationsCodec();

      for (final Uint8List input in <Uint8List>[svgBytes, lottieBytes]) {
        final VectorAnimationData baseline = codec.decode(
          compiler
              .compileBytes(
                input,
                optimization: OptimizationConfig.forGoal(OptimizationGoal.none),
              )
              .bytes,
        );
        for (final OptimizationGoal goal in <OptimizationGoal>[
          OptimizationGoal.size,
          OptimizationGoal.balanced,
          OptimizationGoal.speed,
        ]) {
          final VectorAnimationData opt = codec.decode(
            compiler
                .compileBytes(
                  input,
                  optimization: OptimizationConfig.forGoal(goal),
                )
                .bytes,
          );
          expect(opt.width, equals(baseline.width));
          expect(opt.height, equals(baseline.height));
          expect(opt.fps, equals(baseline.fps));
          expect(opt.compositions.length, equals(baseline.compositions.length));
          expect(opt.animations.length, equals(baseline.animations.length));
          expect(opt.geometries, isNotEmpty);
          expect(opt.paints, isNotEmpty);
        }
      }
    });
  });
}
