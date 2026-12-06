// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Deterministic generator for heavy stress-test animation payloads covering:
/// 1. 1,000-path animated vector scene
/// 2. 500-vertex × 100-keyframe path morph
/// 3. Depth-25 nested precomp chain
/// 4. Stacked Gaussian blurs (`sigma > 12`) + `luminance_matte` + `tint` + `dropShadow`
/// 5. Animated text + per-run transform/opacity modifiers
/// 6. Interactive multi-layer Rive-style StateMachine + ViewModel + DataBind +
///    live 2-bone IK + FollowPath + pointer listeners
/// 7. Six CSS `@keyframes` animated SVGs
///
/// Can be imported by tests (`StressAssetBuilder`) or invoked as a CLI tool:
/// ```sh
/// dart run tool/generate_stress_assets.dart [output_dir]
/// ```
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_animations/vector_animations.dart';

/// Pure-codec synthetic stress payload builders (fast & deterministic).
final class StressAssetBuilder {
  static const VectorAnimationsCodec _codec = VectorAnimationsCodec();

  static VectorAnimationData _doc({
    required double width,
    required double height,
    required double fps,
    required double inPoint,
    required double outPoint,
    required List<String> strings,
    List<GeometryData> geometries = const <GeometryData>[],
    List<PaintData> paints = const <PaintData>[],
    List<ShaderData> shaders = const <ShaderData>[],
    List<ImageAssetData> images = const <ImageAssetData>[],
    List<EffectData> effects = const <EffectData>[],
    List<TextConfigData> textConfigs = const <TextConfigData>[],
    required List<CompositionData> compositions,
    required List<AnimationClipData> animations,
    List<StateMachineData> stateMachines = const <StateMachineData>[],
    List<ViewModelDefData> viewModels = const <ViewModelDefData>[],
    List<ViewModelInstanceData> viewModelInstances =
        const <ViewModelInstanceData>[],
    List<DataBindData> dataBindings = const <DataBindData>[],
    List<FollowPathConstraintData> followPaths =
        const <FollowPathConstraintData>[],
    List<LiveConstraintData> liveConstraints = const <LiveConstraintData>[],
  }) =>
      VectorAnimationData(
        flags: stateMachines.isNotEmpty
            ? CodecFlags.hasStateMachines
            : CodecFlags.none,
        width: width,
        height: height,
        fps: fps,
        inPoint: inPoint,
        outPoint: outPoint,
        strings: strings,
        geometries: geometries,
        paints: paints,
        shaders: shaders,
        images: images,
        effects: effects,
        textConfigs: textConfigs,
        compositions: compositions,
        animations: animations,
        stateMachines: stateMachines,
        viewModels: viewModels,
        viewModelInstances: viewModelInstances,
        dataBindings: dataBindings,
        followPaths: followPaths,
        liveConstraints: liveConstraints,
      );

  /// 1. Synthetic 1,000-path scene with animated transforms and opacity.
  static Uint8List buildThousandPathsVanim({int pathCount = 1000}) {
    final int cols = math.sqrt(pathCount).ceil();
    final double cell = 512.0 / cols;
    final List<GeometryData> geoms = <GeometryData>[];
    final List<PaintData> paints = <PaintData>[];
    final List<NodeData> nodes = <NodeData>[];
    final List<TrackData> tracks = <TrackData>[];

    for (int i = 0; i < pathCount; i++) {
      final int cx = i % cols;
      final int cy = i ~/ cols;
      final double r = cell * 0.4;
      geoms.add(
        GeometryData.staticPath(
          verbs: Uint8List.fromList(<int>[
            PathVerb.moveTo,
            PathVerb.lineTo,
            PathVerb.lineTo,
            PathVerb.lineTo,
            PathVerb.close,
          ]),
          coordinates: Float32List.fromList(<double>[
            -r, -r,
            r, -r,
            r, r,
            -r, r,
          ]),
        ),
      );
      paints.add(
        PaintData(
          style: CodecPaintStyle.fill,
          color: 0xFF000000 |
              (((cx * 255) ~/ cols) << 16) |
              (((cy * 255) ~/ cols) << 8) |
              ((i * 37) & 0xFF),
        ),
      );
      nodes.add(
        NodeData(
          id: i,
          kind: NodeKind.shape,
          inFrame: 0,
          outFrame: 120,
          transform: TransformData(
            posX: (cx + 0.5) * cell,
            posY: (cy + 0.5) * cell,
          ),
          geometryIds: Uint16List.fromList(<int>[i]),
          paintIds: Uint16List.fromList(<int>[i]),
        ),
      );
      if (i % 4 == 0) {
        tracks.add(
          TrackData(
            compositionIndex: 0,
            targetKind: TrackTargetKind.node,
            targetId: i,
            property: AnimatedProperty.rotation,
            valueType: KeyframeValueType.scalar,
            keyframes: <KeyframeData>[
              const KeyframeData(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 0.0,
              ),
              KeyframeData(
                frame: 120,
                valueType: KeyframeValueType.scalar,
                scalarValue: (i.isEven ? 1 : -1) * math.pi * 2,
              ),
            ],
          ),
        );
      }
    }

    return _codec.encode(
      _doc(
        width: 512,
        height: 512,
        fps: 60,
        inPoint: 0,
        outPoint: 120,
        strings: const <String>['main'],
        geometries: geoms,
        paints: paints,
        compositions: <CompositionData>[
          CompositionData(nameId: 0, width: 512, height: 512, nodes: nodes),
        ],
        animations: <AnimationClipData>[
          AnimationClipData(fps: 60, inPoint: 0, outPoint: 120, tracks: tracks),
        ],
      ),
    );
  }

  /// 2. Synthetic 500-vertex × 100-keyframe animated path morph.
  static Uint8List buildHeavyMorphVanim({
    int vertexCount = 500,
    int keyframeCount = 100,
  }) {
    final Uint8List verbs = Uint8List(vertexCount + 1);
    verbs[0] = PathVerb.moveTo;
    for (int i = 1; i < vertexCount; i++) {
      verbs[i] = PathVerb.lineTo;
    }
    verbs[vertexCount] = PathVerb.close;

    Float32List coordsForPhase(double phase) {
      final Float32List out = Float32List(vertexCount * 2);
      for (int i = 0; i < vertexCount; i++) {
        final double theta = (i / vertexCount) * math.pi * 2.0;
        final double r = 160.0 +
            45.0 * math.sin(theta * 7.0 + phase) +
            20.0 * math.cos(theta * 13.0 - phase * 2.0);
        out[i * 2] = 256.0 + r * math.cos(theta);
        out[i * 2 + 1] = 256.0 + r * math.sin(theta);
      }
      return out;
    }

    final List<KeyframeData> kfs = List<KeyframeData>.generate(
      keyframeCount,
      (int k) => KeyframeData(
        frame: (k * 120.0) / math.max(1, keyframeCount - 1),
        valueType: KeyframeValueType.floatList,
        floatListValue: coordsForPhase((k / keyframeCount) * math.pi * 2.0),
      ),
    );

    return _codec.encode(
      _doc(
        width: 512,
        height: 512,
        fps: 60,
        inPoint: 0,
        outPoint: 120,
        strings: const <String>['main'],
        geometries: <GeometryData>[
          GeometryData(
            kind: GeometryKind.morphPath,
            verbs: verbs,
            coordinates: coordsForPhase(0.0),
          ),
        ],
        paints: const <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFF3F51B5),
          PaintData(
            style: CodecPaintStyle.stroke,
            color: 0xFF80DEEA,
            strokeWidth: 3.0,
          ),
        ],
        compositions: <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 512,
            height: 512,
            nodes: <NodeData>[
              NodeData(
                id: 0,
                kind: NodeKind.shape,
                inFrame: 0,
                outFrame: 120,
                geometryIds: Uint16List.fromList(<int>[0]),
                paintIds: Uint16List.fromList(<int>[0, 1]),
              ),
            ],
          ),
        ],
        animations: <AnimationClipData>[
          AnimationClipData(
            fps: 60,
            inPoint: 0,
            outPoint: 120,
            tracks: <TrackData>[
              TrackData(
                compositionIndex: 0,
                targetKind: TrackTargetKind.geometry,
                targetId: 0,
                property: AnimatedProperty.pathVertices,
                valueType: KeyframeValueType.floatList,
                keyframes: kfs,
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 3. Synthetic depth-25 nested precomp chain (`comp 0 -> comp 1 -> ... -> comp 25`).
  static Uint8List buildDeepPrecompChainVanim({int depth = 25}) {
    final List<String> strings = List<String>.generate(
      depth + 1,
      (int i) => 'comp_$i',
    );
    final List<CompositionData> comps = <CompositionData>[];
    final List<TrackData> tracks = <TrackData>[];

    for (int i = 0; i < depth; i++) {
      comps.add(
        CompositionData(
          nameId: i,
          width: 256,
          height: 256,
          nodes: <NodeData>[
            NodeData(
              id: 0,
              kind: NodeKind.precomp,
              inFrame: 0,
              outFrame: 60,
              precompIndex: i + 1,
              transform: const TransformData(
                posX: 128,
                posY: 128,
                anchorX: 128,
                anchorY: 128,
                scaleX: 0.96,
                scaleY: 0.96,
              ),
            ),
          ],
        ),
      );
      tracks.add(
        TrackData(
          compositionIndex: i,
          targetKind: TrackTargetKind.node,
          targetId: 0,
          property: AnimatedProperty.rotation,
          valueType: KeyframeValueType.scalar,
          keyframes: const <KeyframeData>[
            KeyframeData(
              frame: 0,
              valueType: KeyframeValueType.scalar,
              scalarValue: 0.0,
            ),
            KeyframeData(
              frame: 60,
              valueType: KeyframeValueType.scalar,
              scalarValue: 0.12,
            ),
          ],
        ),
      );
    }

    comps.add(
      CompositionData(
        nameId: depth,
        width: 256,
        height: 256,
        nodes: <NodeData>[
          NodeData(
            id: 0,
            kind: NodeKind.shape,
            inFrame: 0,
            outFrame: 60,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
        ],
      ),
    );

    return _codec.encode(
      _doc(
        width: 256,
        height: 256,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        strings: strings,
        geometries: <GeometryData>[
          GeometryData(
            kind: GeometryKind.rect,
            params: Float32List.fromList(<double>[128, 128, 180, 180, 16]),
          ),
        ],
        paints: const <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFF5722),
        ],
        compositions: comps,
        animations: <AnimationClipData>[
          AnimationClipData(fps: 60, inPoint: 0, outPoint: 60, tracks: tracks),
        ],
      ),
    );
  }

  /// 4. Heavy effects stress: stacked Gaussian blurs (`sigma=14`) +
  ///    `MatteMode.luma` (`luminance_matte.frag`) + `EffectKind.tint` + `dropShadow`.
  static Uint8List buildHeavyEffectsVanim() {
    return _codec.encode(
      _doc(
        width: 256,
        height: 256,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        strings: const <String>['main'],
        geometries: <GeometryData>[
          GeometryData(
            kind: GeometryKind.ellipse,
            params: Float32List.fromList(<double>[128, 128, 180, 180]),
          ),
          GeometryData(
            kind: GeometryKind.rect,
            params: Float32List.fromList(<double>[128, 128, 150, 150, 20]),
          ),
        ],
        paints: const <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFCCCCCC),
          PaintData(style: CodecPaintStyle.fill, color: 0xFF2196F3),
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFFEB3B),
        ],
        effects: <EffectData>[
          EffectData(
            kind: EffectKind.gaussianBlur,
            params: Float32List.fromList(<double>[14.0, 14.0]),
          ),
          EffectData(
            kind: EffectKind.tint,
            params: Float32List.fromList(<double>[0.85]),
            intParams: Uint32List.fromList(<int>[0xFF1A237E, 0xFFFF8A65]),
          ),
          EffectData(
            kind: EffectKind.dropShadow,
            params: Float32List.fromList(<double>[6.0, 8.0, 14.0]),
            intParams: Uint32List.fromList(<int>[0xAA000000]),
          ),
        ],
        compositions: <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 256,
            height: 256,
            nodes: <NodeData>[
              NodeData(
                id: 0,
                kind: NodeKind.shape,
                inFrame: 0,
                outFrame: 60,
                isMatteSource: true,
                geometryIds: Uint16List.fromList(<int>[0]),
                paintIds: Uint16List.fromList(<int>[0]),
              ),
              NodeData(
                id: 1,
                kind: NodeKind.shape,
                inFrame: 0,
                outFrame: 60,
                matteMode: MatteMode.luma,
                matteSourceNodeIndex: 0,
                geometryIds: Uint16List.fromList(<int>[1]),
                paintIds: Uint16List.fromList(<int>[1]),
                effectIds: Uint16List.fromList(<int>[0, 1]),
              ),
              NodeData(
                id: 2,
                kind: NodeKind.shape,
                inFrame: 0,
                outFrame: 60,
                geometryIds: Uint16List.fromList(<int>[1]),
                paintIds: Uint16List.fromList(<int>[2]),
                effectIds: Uint16List.fromList(<int>[2]),
              ),
            ],
          ),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[
              TrackData(
                compositionIndex: 0,
                targetKind: TrackTargetKind.node,
                targetId: 1,
                property: AnimatedProperty.rotation,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0.0,
                  ),
                  KeyframeData(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 1.57,
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 5. Animated text stress (multiple runs + textValue & run modifier tracks).
  static Uint8List buildAnimatedTextVanim() {
    return _codec.encode(
      _doc(
        width: 320,
        height: 120,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        strings: const <String>[
          'main',
          'Roboto',
          'VANIM ',
          'STRESS ',
          'SCORE: 0',
          'SCORE: 999',
        ],
        paints: const <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFFFFFF),
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFFCA28),
        ],
        textConfigs: const <TextConfigData>[
          TextConfigData(
            fontFamilyId: 1,
            fontSize: 28.0,
            textId: 2,
            fillPaintId: 0,
            boxWidth: 300.0,
            boxHeight: 100.0,
            runs: <TextRunData>[
              TextRunData(
                textId: 2,
                fontFamilyId: 1,
                fontSize: 28.0,
                fillPaintId: 0,
              ),
              TextRunData(
                textId: 3,
                fontFamilyId: 1,
                fontSize: 28.0,
                fillPaintId: 1,
              ),
              TextRunData(
                textId: 4,
                fontFamilyId: 1,
                fontSize: 28.0,
                fillPaintId: 0,
              ),
            ],
          ),
        ],
        compositions: const <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 320,
            height: 120,
            nodes: <NodeData>[
              NodeData(
                id: 0,
                kind: NodeKind.text,
                inFrame: 0,
                outFrame: 60,
                transform: TransformData(posX: 10, posY: 20),
                textConfigId: 0,
              ),
            ],
          ),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[
              TrackData(
                compositionIndex: 0,
                targetKind: TrackTargetKind.textRun,
                targetId: (0 << 6) | 2,
                property: AnimatedProperty.textValue,
                valueType: KeyframeValueType.intVal,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.intVal,
                    intValue: 4,
                  ),
                  KeyframeData(
                    frame: 30,
                    valueType: KeyframeValueType.intVal,
                    intValue: 5,
                  ),
                ],
              ),
              TrackData(
                compositionIndex: 0,
                targetKind: TrackTargetKind.textRun,
                targetId: (0 << 6) | 1,
                property: AnimatedProperty.positionY,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0.0,
                  ),
                  KeyframeData(
                    frame: 30,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: -12.0,
                  ),
                  KeyframeData(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0.0,
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 6. Interactive Rive-style stress scene: multi-layer StateMachine +
  ///    ViewModel + DataBinding + live 2-bone IK + FollowPath + pointer listeners.
  static Uint8List buildInteractiveRiveStressVanim() {
    return _codec.encode(
      _doc(
        width: 300,
        height: 300,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        strings: const <String>[
          'main',
          'StressSM',
          'LayerMain',
          'Idle',
          'Active',
          'hovered',
          'axisX',
          'StressVM',
          'progress',
          'DefaultInst',
          'btnHit',
          'ikTarget',
          'boneRoot',
          'boneMid',
          'follower',
          'pathHost',
        ],
        geometries: <GeometryData>[
          GeometryData(
            kind: GeometryKind.rect,
            params: Float32List.fromList(<double>[150, 150, 260, 260, 12]),
          ),
          GeometryData.staticPath(
            verbs: Uint8List.fromList(<int>[
              PathVerb.moveTo,
              PathVerb.cubicTo,
            ]),
            coordinates: Float32List.fromList(<double>[
              30, 150,
              100, 30,
              200, 270,
              270, 150,
            ]),
          ),
          GeometryData(
            kind: GeometryKind.ellipse,
            params: Float32List.fromList(<double>[0, 0, 24, 24]),
          ),
        ],
        paints: const <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFF263238),
          PaintData(style: CodecPaintStyle.fill, color: 0xFF00E676),
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFFAB00),
        ],
        compositions: <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 300,
            height: 300,
            nodes: <NodeData>[
              NodeData(
                id: 0,
                nameId: 10,
                kind: NodeKind.shape,
                inFrame: 0,
                outFrame: 60,
                geometryIds: Uint16List.fromList(<int>[0]),
                paintIds: Uint16List.fromList(<int>[0]),
              ),
              const NodeData(
                id: 1,
                nameId: 11,
                kind: NodeKind.group,
                inFrame: 0,
                outFrame: 60,
                transform: TransformData(posX: 190, posY: 120),
              ),
              const NodeData(
                id: 2,
                nameId: 12,
                kind: NodeKind.bone,
                inFrame: 0,
                outFrame: 60,
                transform: TransformData(posX: 80, posY: 220),
              ),
              NodeData(
                id: 3,
                nameId: 13,
                kind: NodeKind.shape,
                parentIndex: 2,
                inFrame: 0,
                outFrame: 60,
                transform: const TransformData(posX: 70, posY: 0),
                geometryIds: Uint16List.fromList(<int>[2]),
                paintIds: Uint16List.fromList(<int>[1]),
              ),
              NodeData(
                id: 4,
                nameId: 14,
                kind: NodeKind.shape,
                inFrame: 0,
                outFrame: 60,
                geometryIds: Uint16List.fromList(<int>[2]),
                paintIds: Uint16List.fromList(<int>[2]),
              ),
              NodeData(
                id: 5,
                nameId: 15,
                kind: NodeKind.shape,
                inFrame: 0,
                outFrame: 60,
                geometryIds: Uint16List.fromList(<int>[1]),
              ),
            ],
          ),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[
              TrackData(
                compositionIndex: 0,
                targetKind: TrackTargetKind.node,
                targetId: 4,
                property: AnimatedProperty.motionPathProgress,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0.0,
                  ),
                  KeyframeData(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 1.0,
                  ),
                ],
              ),
            ],
          ),
          AnimationClipData(
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[
              TrackData(
                compositionIndex: 0,
                targetKind: TrackTargetKind.node,
                targetId: 4,
                property: AnimatedProperty.scaleX,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 1.0,
                  ),
                  KeyframeData(
                    frame: 30,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 1.6,
                  ),
                  KeyframeData(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 1.0,
                  ),
                ],
              ),
            ],
          ),
        ],
        viewModels: const <ViewModelDefData>[
          ViewModelDefData(
            nameId: 7,
            properties: <ViewModelPropertyData>[
              ViewModelPropertyData(
                nameId: 8,
                kind: ViewModelPropertyKind.number,
              ),
            ],
          ),
        ],
        viewModelInstances: const <ViewModelInstanceData>[
          ViewModelInstanceData(
            nameId: 9,
            viewModelIndex: 0,
            values: <ViewModelInstanceValueData>[
              ViewModelInstanceValueData(propertyIndex: 0, numberValue: 0.5),
            ],
          ),
        ],
        dataBindings: <DataBindData>[
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.nodeScaleY,
            targetId: 4,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
            converterKind: DataBindConverterKind.scale,
            converterParam: 1.5,
          ),
        ],
        followPaths: const <FollowPathConstraintData>[
          FollowPathConstraintData(
            compositionIndex: 0,
            ownerNodeIndex: 4,
            pathGeometryId: 1,
            pathShapeNodeIndex: 5,
            defaultDistance: 0.25,
            orient: true,
          ),
        ],
        liveConstraints: const <LiveConstraintData>[
          LiveConstraintData(
            compositionIndex: 0,
            kind: LiveConstraintKind.ik,
            ownerNodeIndex: 3,
            targetNodeIndex: 1,
            secondaryNodeIndex: 2,
            param0: 1.0,
            param1: 1.0,
            param2: 70.0,
            param3: 60.0,
          ),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 1,
            compositionIndex: 0,
            inputs: <StateMachineInputData>[
              StateMachineInputData(
                nameId: 5,
                kind: StateMachineInputKind.boolean,
              ),
              StateMachineInputData(
                nameId: 6,
                kind: StateMachineInputKind.number,
              ),
            ],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 2,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(kind: StateKind.animation, nameId: 3, animationIndex: 0),
                  StateData(kind: StateKind.animation, nameId: 4, animationIndex: 1),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                  StateTransitionData(
                    fromStateIndex: 1,
                    toStateIndex: 2,
                    durationSeconds: 0.15,
                    conditions: <TransitionConditionData>[
                      TransitionConditionData(
                        inputIndex: 0,
                        op: ConditionOp.equal,
                        boolValue: true,
                      ),
                    ],
                  ),
                  StateTransitionData(
                    fromStateIndex: 2,
                    toStateIndex: 1,
                    durationSeconds: 0.15,
                    conditions: <TransitionConditionData>[
                      TransitionConditionData(
                        inputIndex: 0,
                        op: ConditionOp.equal,
                        boolValue: false,
                      ),
                    ],
                  ),
                ],
              ),
            ],
            listeners: <StateMachineListenerData>[
              StateMachineListenerData(
                targetNodeIndex: 0,
                event: PointerListenerEvent.pointerMove,
                alignTargetNodeIndex: 1,
                inputIndex: 0,
                boolValue: true,
              ),
              StateMachineListenerData(
                targetNodeIndex: 0,
                event: PointerListenerEvent.pointerExit,
                inputIndex: 0,
                boolValue: false,
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 7. Six distinct CSS `@keyframes` animated SVGs for CSS/SVG stress testing.
  static List<String> buildSixCssKeyframeSvgs() => const <String>[
        '''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
  <style>@keyframes spin { from { transform: rotate(0deg); } to { transform: rotate(360deg); } } .a { transform-origin: 50px 50px; animation: spin 1s linear infinite; }</style>
  <rect class="a" x="25" y="25" width="50" height="50" rx="8" fill="#42A5F5"/>
</svg>''',
        '''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
  <style>@keyframes pulse { 0%, 100% { opacity: 0.25; transform: scale(0.8); } 50% { opacity: 1; transform: scale(1.2); } } .a { transform-origin: 50px 50px; animation: pulse 1.2s ease-in-out infinite; }</style>
  <circle class="a" cx="50" cy="50" r="28" fill="#EF5350"/>
</svg>''',
        '''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
  <style>@keyframes slide { 0% { transform: translateX(-20px); } 50% { transform: translateX(20px); } 100% { transform: translateX(-20px); } } .a { animation: slide 1s ease infinite; }</style>
  <polygon class="a" points="50,15 80,85 20,85" fill="#66BB6A"/>
</svg>''',
        '''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
  <style>@keyframes hue { 0% { fill: #AB47BC; } 50% { fill: #FFA726; } 100% { fill: #AB47BC; } } .a { animation: hue 1.5s linear infinite; }</style>
  <rect class="a" x="20" y="20" width="60" height="60" rx="14" fill="#AB47BC"/>
</svg>''',
        '''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
  <style>@keyframes bounce { 0%, 100% { transform: translateY(0px); } 50% { transform: translateY(-18px); } } .a { animation: bounce 0.8s ease-out infinite; }</style>
  <ellipse class="a" cx="50" cy="60" rx="28" ry="18" fill="#26C6DA"/>
</svg>''',
        '''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
  <style>@keyframes tilt { 0%, 100% { transform: skewX(-12deg); } 50% { transform: skewX(12deg); } } .a { transform-origin: 50px 50px; animation: tilt 1s ease-in-out infinite; }</style>
  <path class="a" d="M 20 70 Q 50 15 80 70 Z" fill="#FFCA28"/>
</svg>''',
      ];
}

void main(List<String> args) {
  final String outDir = args.isNotEmpty ? args.first : 'assets/stress';
  final Directory dir = Directory(outDir)..createSync(recursive: true);

  final Map<String, Uint8List> files = <String, Uint8List>{
    'stress_1000_paths.vanim': StressAssetBuilder.buildThousandPathsVanim(),
    'stress_500v_100kf_morph.vanim': StressAssetBuilder.buildHeavyMorphVanim(),
    'stress_depth25_precomp.vanim': StressAssetBuilder.buildDeepPrecompChainVanim(),
    'stress_heavy_effects.vanim': StressAssetBuilder.buildHeavyEffectsVanim(),
    'stress_animated_text.vanim': StressAssetBuilder.buildAnimatedTextVanim(),
    'stress_interactive_rive.vanim':
        StressAssetBuilder.buildInteractiveRiveStressVanim(),
  };

  for (final MapEntry<String, Uint8List> e in files.entries) {
    final File f = File('${dir.path}/${e.key}')..writeAsBytesSync(e.value);
    stdout.writeln('Wrote ${f.path} (${e.value.length} bytes)');
  }
}
