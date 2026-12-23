// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

IrGeometry _rect(double x, double y, double w, double h) => IrGeometry(
      kind: GeometryKind.rect,
      params: <double>[x, y, w, h, 0.0, 0.0],
    );

IrPaint _fill([
  int color = 0xFF2563EB,
  CodecBlendMode blend = CodecBlendMode.srcOver,
]) =>
    IrPaint(style: CodecPaintStyle.fill, color: color, blendMode: blend);

IrPaint _stroke([
  int color = 0xFF10B981,
  double width = 4.0,
]) =>
    IrPaint(
      style: CodecPaintStyle.stroke,
      color: color,
      strokeWidth: width,
      strokeCap: CodecStrokeCap.round,
      strokeJoin: CodecStrokeJoin.round,
    );

IrDocument _doc({
  required List<IrGeometry> geometries,
  required List<IrPaint> paints,
  required List<IrNode> nodes,
  List<IrImageAsset>? images,
  List<IrShader>? shaders,
  List<IrTrack>? tracks,
}) =>
    IrDocument(
      width: 400,
      height: 400,
      fps: 30,
      inPoint: 0,
      outPoint: 60,
      sourceFormat: 'test',
      geometries: geometries,
      paints: paints,
      images: images,
      shaders: shaders,
      compositions: <IrComposition>[
        IrComposition(
          name: 'main',
          width: 400,
          height: 400,
          nodes: nodes,
        ),
      ],
      animations: <IrAnimation>[
        IrAnimation(
          name: 'default',
          fps: 30,
          inPoint: 0,
          outPoint: 60,
          tracks: tracks,
        ),
      ],
    );

int _countCmdOp(FlutterGpuOutput out, int op) {
  int count = 0;
  final Int32List cmds = out.data.commands;
  for (int i = 0; i < cmds.length; i += kVgpuCommandStride) {
    if (cmds[i] == op) count++;
  }
  return count;
}

int _countStaticBatches(FlutterGpuOutput out) =>
    _countCmdOp(out, VgpuCmdOp.drawStaticBatch);

void main() {
  group('FlutterGpuBackend static batch coalescing', () {
    test('coalesces static batches separated by a disjoint drawImage node', () {
      // Minimal 2x2 RGBA8888 image (2*2*4 = 16 bytes)
      final Uint8List rgba = Uint8List.fromList(List<int>.filled(16, 0xFF));
      final IrDocument doc = _doc(
        geometries: <IrGeometry>[
          _rect(0, 0, 40, 40), // static batch 1 (top-left)
          _rect(300, 300, 40, 40), // static batch 2 (bottom-right)
        ],
        paints: <IrPaint>[_fill(0xFFFF0000), _stroke(0xFF00FF00)],
        images: <IrImageAsset>[
          IrImageAsset(
            format: CodecImageFormat.rgba8888,
            width: 2,
            height: 2,
            bytes: rgba,
            name: 'tex',
          ),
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
            kind: NodeKind.image,
            imageId: 0,
            imageWidth: 30,
            imageHeight: 30,
            transform: IrTransform(posX: 150, posY: 150),
          ),
          IrNode(
            id: 2,
            kind: NodeKind.shape,
            geometryIds: <int>[1],
            paintIds: <int>[0, 1],
          ),
        ],
      );

      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      // Both static shapes (top-left and bottom-right) are disjoint from the
      // intervening image at (150,150..180,180), so they coalesce into 1 batch.
      expect(_countStaticBatches(out), 1);
      expect(_countCmdOp(out, VgpuCmdOp.drawImage), 1);
    });

    test(
        'coalesces static batches across animated TRS nodes (vec2 spatial bezier, scalar X/Y, scale, rotation, static parent)',
        () {
      // Static shape A at (0..30, 0..30), static shape B at (340..370, 340..370).
      // Intervening animated nodes all stay in the middle (140..220, 140..220):
      //  - node 1: animated vec2 position with spatial tangents + animated vec2 scale + animated rotation
      //  - node 2: child of static parent group (node 5), animated scalar positionX/positionY + scaleX/scaleY, no rotation
      //  - node 3: animated scalar positionX with non-zero static rotation
      final IrDocument doc = _doc(
        geometries: <IrGeometry>[
          _rect(0, 0, 30, 30),
          _rect(340, 340, 30, 30),
          _rect(-10, -10, 20, 20),
        ],
        paints: <IrPaint>[_fill(0xFFFF0000), _fill(0xFF0000FF)],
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
            geometryIds: <int>[2],
            paintIds: <int>[1],
            transform: IrTransform(posX: 170, posY: 170),
          ),
          IrNode(
            id: 2,
            kind: NodeKind.group,
            transform: IrTransform(posX: 100, posY: 100),
          ),
          IrNode(
            id: 3,
            parentId: 2,
            kind: NodeKind.shape,
            geometryIds: <int>[2],
            paintIds: <int>[1],
            transform: IrTransform(posX: 80, posY: 80),
          ),
          IrNode(
            id: 4,
            kind: NodeKind.shape,
            geometryIds: <int>[2],
            paintIds: <int>[1],
            transform: IrTransform(posX: 200, posY: 200, rotation: 0.5),
          ),
          IrNode(
            id: 5,
            kind: NodeKind.shape,
            geometryIds: <int>[1],
            paintIds: <int>[0],
          ),
        ],
        tracks: <IrTrack>[
          // Node 1: vec2 position with spatial tangents
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: 1,
            property: AnimatedProperty.position,
            valueType: KeyframeValueType.vec2,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.vec2,
                vec2X: 160,
                vec2Y: 160,
                hasSpatialTangents: true,
                spatialOutX: 15,
                spatialOutY: -10,
                spatialInX: -15,
                spatialInY: 10,
              ),
              IrKeyframe(
                frame: 60,
                valueType: KeyframeValueType.vec2,
                vec2X: 190,
                vec2Y: 190,
              ),
            ],
          ),
          // Node 1: vec2 scale
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: 1,
            property: AnimatedProperty.scale,
            valueType: KeyframeValueType.vec2,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.vec2,
                vec2X: 0.8,
                vec2Y: 0.8,
              ),
              IrKeyframe(
                frame: 60,
                valueType: KeyframeValueType.vec2,
                vec2X: 1.2,
                vec2Y: 1.2,
              ),
            ],
          ),
          // Node 1: rotation
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: 1,
            property: AnimatedProperty.rotation,
            valueType: KeyframeValueType.scalar,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 0.0,
              ),
              IrKeyframe(
                frame: 60,
                valueType: KeyframeValueType.scalar,
                scalarValue: 1.5,
              ),
            ],
          ),
          // Node 3 (under static parent node 2): scalar positionX, positionY, scaleX, scaleY
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: 3,
            property: AnimatedProperty.positionX,
            valueType: KeyframeValueType.scalar,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 70,
              ),
              IrKeyframe(
                frame: 60,
                valueType: KeyframeValueType.scalar,
                scalarValue: 90,
              ),
            ],
          ),
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: 3,
            property: AnimatedProperty.positionY,
            valueType: KeyframeValueType.scalar,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 70,
              ),
              IrKeyframe(
                frame: 60,
                valueType: KeyframeValueType.scalar,
                scalarValue: 95,
              ),
            ],
          ),
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: 3,
            property: AnimatedProperty.scaleX,
            valueType: KeyframeValueType.scalar,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 0.9,
              ),
              IrKeyframe(
                frame: 60,
                valueType: KeyframeValueType.scalar,
                scalarValue: 1.1,
              ),
            ],
          ),
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: 3,
            property: AnimatedProperty.scaleY,
            valueType: KeyframeValueType.scalar,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 0.9,
              ),
              IrKeyframe(
                frame: 60,
                valueType: KeyframeValueType.scalar,
                scalarValue: 1.1,
              ),
            ],
          ),
          // Node 4: animated positionX with static non-zero rotation
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: 4,
            property: AnimatedProperty.positionX,
            valueType: KeyframeValueType.scalar,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 195,
              ),
              IrKeyframe(
                frame: 60,
                valueType: KeyframeValueType.scalar,
                scalarValue: 215,
              ),
            ],
          ),
        ],
      );

      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      // All intervening animated nodes have conservative AABBs disjoint from
      // both static batches -> coalesced into 1 static batch!
      expect(_countStaticBatches(out), 1);
    });

    test(
        'acts as barrier when intervening animated node uses skew, animated parent, or blend/clip boundaries',
        () {
      // Case 1: Intervening node has static skew != 0 -> conservative TRS AABB rejected -> barrier!
      final IrDocument skewedDoc = _doc(
        geometries: <IrGeometry>[
          _rect(0, 0, 30, 30),
          _rect(340, 340, 30, 30),
          _rect(0, 0, 20, 20),
        ],
        paints: <IrPaint>[_fill(0xFFFF0000), _fill(0xFF00FF00)],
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
            geometryIds: <int>[2],
            paintIds: <int>[1],
            transform: IrTransform(posX: 180, posY: 180, skew: 0.3),
          ),
          IrNode(
            id: 2,
            kind: NodeKind.shape,
            geometryIds: <int>[1],
            paintIds: <int>[0],
          ),
        ],
        tracks: <IrTrack>[
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: 1,
            property: AnimatedProperty.positionX,
            valueType: KeyframeValueType.scalar,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 180,
              ),
              IrKeyframe(
                frame: 60,
                valueType: KeyframeValueType.scalar,
                scalarValue: 200,
              ),
            ],
          ),
        ],
      );
      final FlutterGpuOutput skewedOut =
          const FlutterGpuBackend().emit(skewedDoc);
      expect(_countStaticBatches(skewedOut), 2);

      // Case 2: Intervening node whose parent is dynamic -> barrier!
      final IrDocument dynParentDoc = _doc(
        geometries: <IrGeometry>[
          _rect(0, 0, 30, 30),
          _rect(340, 340, 30, 30),
          _rect(0, 0, 20, 20),
        ],
        paints: <IrPaint>[_fill(0xFFFF0000), _fill(0xFF00FF00)],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          IrNode(
            id: 1,
            kind: NodeKind.group,
            transform: IrTransform(posX: 150, posY: 150),
          ),
          IrNode(
            id: 2,
            parentId: 1,
            kind: NodeKind.shape,
            geometryIds: <int>[2],
            paintIds: <int>[1],
          ),
          IrNode(
            id: 3,
            kind: NodeKind.shape,
            geometryIds: <int>[1],
            paintIds: <int>[0],
          ),
        ],
        tracks: <IrTrack>[
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: 1,
            property: AnimatedProperty.positionX,
            valueType: KeyframeValueType.scalar,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 150,
              ),
              IrKeyframe(
                frame: 60,
                valueType: KeyframeValueType.scalar,
                scalarValue: 180,
              ),
            ],
          ),
        ],
      );
      final FlutterGpuOutput dynParentOut =
          const FlutterGpuBackend().emit(dynParentDoc);
      expect(_countStaticBatches(dynParentOut), 2);

      // Case 3: Intervening draw overlapping both static batches preserves painter's order (2 batches)
      final IrDocument overlapBothDoc = _doc(
        geometries: <IrGeometry>[
          _rect(0, 0, 30, 30),
          _rect(10, 10, 360, 360),
          _rect(340, 340, 30, 30),
        ],
        paints: <IrPaint>[
          _fill(0xFFFF0000, CodecBlendMode.srcOver),
          _fill(0xFF00FF00, CodecBlendMode.multiply),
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
          IrNode(
            id: 2,
            kind: NodeKind.shape,
            geometryIds: <int>[2],
            paintIds: <int>[0],
          ),
        ],
      );
      final FlutterGpuOutput overlapBothOut =
          const FlutterGpuBackend().emit(overlapBothDoc);
      expect(_countStaticBatches(overlapBothOut), 2);

      // Case 4: Intervening draw overlapping only the second static batch merges earlier batch forward (aDisjoint)
      final IrDocument overlapSecondDoc = _doc(
        geometries: <IrGeometry>[
          _rect(0, 0, 30, 30),
          _rect(320, 320, 50, 50),
          _rect(340, 340, 30, 30),
        ],
        paints: <IrPaint>[
          _fill(0xFFFF0000, CodecBlendMode.srcOver),
          _fill(0xFF00FF00, CodecBlendMode.multiply),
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
          IrNode(
            id: 2,
            kind: NodeKind.shape,
            geometryIds: <int>[2],
            paintIds: <int>[0],
          ),
        ],
      );
      final FlutterGpuOutput overlapSecondOut =
          const FlutterGpuBackend().emit(overlapSecondDoc);
      expect(_countStaticBatches(overlapSecondOut), 1);
    });
  });
}
