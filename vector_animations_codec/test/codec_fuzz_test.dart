// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';

Uint8List _makeSyntheticPngPayload(int length) {
  final Uint8List bytes = Uint8List(length);
  const List<int> pngSig = <int>[137, 80, 78, 71, 13, 10, 26, 10];
  bytes.setRange(0, pngSig.length, pngSig);
  for (int i = pngSig.length; i < length; i++) {
    bytes[i] = (i * 37 + 13) & 0xFF;
  }
  return bytes;
}

VectorAnimationData _buildMinimalStateMachineVanim() {
  return VectorAnimationData(
    width: 256,
    height: 256,
    fps: 60,
    inPoint: 0,
    outPoint: 60,
    flags: CodecFlags.none,
    strings: const <String>['Main', 'Clip0', 'Clip1', 'SM', 'go'],
    images: const <ImageAssetData>[],
    geometries: const <GeometryData>[],
    shaders: const <ShaderData>[],
    paints: const <PaintData>[],
    textConfigs: const <TextConfigData>[],
    effects: const <EffectData>[],
    compositions: const <CompositionData>[
      CompositionData(
        nameId: 0,
        width: 256,
        height: 256,
        nodes: <NodeData>[
          NodeData(id: 0, parentIndex: -1, kind: NodeKind.group),
        ],
      ),
    ],
    animations: const <AnimationClipData>[
      AnimationClipData(
        nameId: 1,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        tracks: <TrackData>[],
      ),
      AnimationClipData(
        nameId: 2,
        fps: 60,
        inPoint: 0,
        outPoint: 30,
        tracks: <TrackData>[],
      ),
    ],
    stateMachines: const <StateMachineData>[
      StateMachineData(
        nameId: 3,
        inputs: <StateMachineInputData>[
          StateMachineInputData(
            nameId: 4,
            kind: StateMachineInputKind.boolean,
          ),
        ],
        layers: <StateMachineLayerData>[
          StateMachineLayerData(
            nameId: 0,
            states: <StateData>[
              StateData(kind: StateKind.entry),
              StateData(
                nameId: 1,
                kind: StateKind.animation,
                animationIndex: 0,
              ),
              StateData(
                nameId: 2,
                kind: StateKind.animation,
                animationIndex: 1,
              ),
            ],
            transitions: <StateTransitionData>[
              StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
              StateTransitionData(
                fromStateIndex: 1,
                toStateIndex: 2,
                conditions: <TransitionConditionData>[
                  TransitionConditionData(
                    inputIndex: 0,
                    op: ConditionOp.equal,
                    boolValue: true,
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    ],
  );
}

VectorAnimationData _buildFuzzSeedVanim({int flags = CodecFlags.none}) {
  final Float32List morphRest = Float32List.fromList(<double>[
    0,
    0,
    40,
    0,
    50,
    10,
    60,
    30,
    40,
    40,
  ]);
  final Float32List morphPoseA = Float32List.fromList(<double>[
    2,
    4,
    44,
    2,
    54,
    14,
    62,
    34,
    42,
    44,
  ]);
  final Float32List morphPosePooled = Float32List.fromList(<double>[
    5,
    8,
    48,
    6,
    58,
    18,
    66,
    38,
    46,
    48,
  ]);

  return VectorAnimationData(
    width: 256,
    height: 256,
    fps: 60,
    inPoint: 0,
    outPoint: 60,
    flags: flags,
    strings: const <String>[
      'Main', // 0
      'Group', // 1
      'Shape', // 2
      'Idle', // 3
      'SM', // 4
      'flag', // 5
      'Hello', // 6
      'FontFam', // 7
      'AudioMp3', // 8
      'AudioWav', // 9
      'AudioExt', // 10
      'CueEvent', // 11
      'ModeEnum', // 12
      'ModeA', // 13
      'ModeB', // 14
      'MainVM', // 15
      'score', // 16
      'label', // 17
      'mode', // 18
      'items', // 19
      'DefaultInst', // 20
      'SubComp', // 21
      'Bone0', // 22
      'Precomp0', // 23
      'RunSpan', // 24
    ],
    images: <ImageAssetData>[
      ImageAssetData(
        nameId: 0,
        format: CodecImageFormat.png,
        width: 16,
        height: 16,
        bytes: _makeSyntheticPngPayload(300),
      ),
      ImageAssetData(
        nameId: 1,
        format: CodecImageFormat.rgba8888,
        width: 2,
        height: 2,
        bytes: Uint8List.fromList(List<int>.generate(16, (int i) => i * 15)),
      ),
    ],
    fonts: <FontAssetData>[
      FontAssetData(
        nameId: 7,
        bytes: Uint8List.fromList(
          List<int>.generate(320, (int i) => (i * 29 + 7) & 0xFF),
        ),
        ascentRatio: 0.8,
        isVariableWght: true,
      ),
    ],
    audioAssets: <AudioAssetData>[
      AudioAssetData(
        format: CodecAudioFormat.mp3,
        nameId: 8,
        durationMs: 1200,
        bytes: Uint8List.fromList(
          List<int>.generate(300, (int i) => (i * 19 + 3) & 0xFF),
        ),
      ),
      AudioAssetData(
        format: CodecAudioFormat.wav,
        nameId: 9,
        durationMs: 850,
        bytes: Uint8List.fromList(
          List<int>.generate(280, (int i) => (i * 11 + 5) & 0xFF),
        ),
      ),
      const AudioAssetData.external(
        format: CodecAudioFormat.ogg,
        nameId: 10,
        durationMs: 500,
      ),
    ],
    audioCues: const <AudioCueData>[
      AudioCueData(
        assetId: 0,
        kind: AudioCueKind.oneShot,
        compositionIndex: 0,
        animationIndex: 0,
        eventNameId: 11,
        startFrame: 12.0,
        clipOffsetMs: 100,
        volume: 0.75,
      ),
      AudioCueData(
        assetId: 1,
        kind: AudioCueKind.ranged,
        compositionIndex: 0,
        startFrame: 0.0,
        endFrame: 45.0,
        volume: 0.5,
        loop: true,
      ),
    ],
    geometries: <GeometryData>[
      GeometryData.rect(x: 0, y: 0, width: 100, height: 100, rx: 8, ry: 8),
      GeometryData(
        kind: GeometryKind.staticPath,
        verbs: Uint8List.fromList(<int>[
          PathVerb.moveTo,
          PathVerb.lineTo,
          PathVerb.cubicTo,
          PathVerb.close,
        ]),
        coordinates: Float32List.fromList(<double>[
          0,
          0,
          50,
          0,
          60,
          10,
          70,
          40,
          50,
          50,
        ]),
      ),
      GeometryData.morphPath(
        verbs: Uint8List.fromList(<int>[
          PathVerb.moveTo,
          PathVerb.lineTo,
          PathVerb.cubicTo,
          PathVerb.close,
        ]),
        coordinates: morphRest,
      ),
      GeometryData.uvMesh(
        coordinates: Float32List.fromList(<double>[0, 0, 20, 0, 0, 20]),
        uvs: Float32List.fromList(<double>[0, 0, 1, 0, 0, 1]),
        indices: Uint16List.fromList(<int>[0, 1, 2]),
      ),
    ],
    shaders: <ShaderData>[
      ShaderData(
        kind: ShaderKind.linearGradient,
        startX: 0,
        startY: 0,
        endX: 100,
        endY: 100,
        colors: Uint32List.fromList(<int>[0xFFFF0000, 0xFF0000FF]),
        stops: Float32List.fromList(<double>[0.0, 1.0]),
      ),
    ],
    paints: <PaintData>[
      PaintData(
        style: CodecPaintStyle.fill,
        color: 0xFFFF0000,
        shaderId: 0,
      ),
      PaintData(
        style: CodecPaintStyle.stroke,
        color: 0xFF00FF00,
        strokeWidth: 4,
        dashArray: Float32List.fromList(<double>[6, 4]),
      ),
    ],
    textConfigs: const <TextConfigData>[
      TextConfigData(
        textId: 6,
        fontFamilyId: 7,
        fontSize: 18,
        fillPaintId: 0,
        boxWidth: 160,
        boxHeight: 48,
        verticalAlign: 1,
        baselineMode: 1,
        overflow: 2,
        strokeFirst: true,
        runs: <TextRunData>[
          TextRunData(
            textId: 24,
            fontFamilyId: 7,
            fontSize: 18,
            fontWeight: 600,
            italic: true,
            letterSpacing: 0.5,
            fillPaintId: 0,
            strokePaintId: 1,
            blurSigma: 1.5,
            extraFillPaintIds: <int>[0],
            extraFillBlurSigmas: <double>[2.0],
            strokeFirst: true,
          ),
        ],
      ),
    ],
    effects: <EffectData>[
      EffectData(
        kind: EffectKind.gaussianBlur,
        params: Float32List.fromList(<double>[4.0, 4.0]),
      ),
    ],
    compositions: <CompositionData>[
      CompositionData(
        nameId: 0,
        width: 256,
        height: 256,
        clipToBounds: false,
        nodes: <NodeData>[
          const NodeData(
              id: 0, parentIndex: -1, nameId: 1, kind: NodeKind.group),
          NodeData(
            id: 1,
            parentIndex: 0,
            nameId: 2,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0, 1, 2]),
            paintIds: Uint16List.fromList(<int>[0, 1]),
            effectIds: Uint16List.fromList(<int>[0]),
            masks: const <MaskData>[
              MaskData(geometryId: 0, mode: MaskMode.add),
            ],
          ),
          const NodeData(
            id: 2,
            parentIndex: 0,
            kind: NodeKind.text,
            textConfigId: 0,
          ),
          const NodeData(
            id: 3,
            parentIndex: 0,
            nameId: 22,
            kind: NodeKind.bone,
            boneLength: 40.0,
          ),
          const NodeData(
            id: 4,
            parentIndex: 0,
            nameId: 23,
            kind: NodeKind.precomp,
            precompIndex: 1,
            precompStartTime: 0.0,
            precompAnimationIndex: 0,
          ),
        ],
      ),
      const CompositionData(
        nameId: 21,
        width: 64,
        height: 64,
        nodes: <NodeData>[
          NodeData(id: 0, parentIndex: -1, nameId: 1, kind: NodeKind.group),
        ],
      ),
    ],
    skins: <GeometrySkinData>[
      GeometrySkinData(
        compositionIndex: 0,
        shapeNodeIndex: 1,
        geometryId: 2,
        tendonBoneNodeIndices: Uint16List.fromList(<int>[kNoResourceId, 3]),
        tendonInvBindMatrices: Float32List.fromList(<double>[
          1, 0, 0, 1, 0, 0, //
          1, 0, 0, 1, -10, 0,
        ]),
        baseCoords: morphRest,
        packedBoneIndices: Uint32List.fromList(<int>[
          0x00000100,
          0x00000100,
          0x00000100,
          0x00000100,
          0x00000100,
        ]),
        packedWeights: Uint32List.fromList(<int>[
          0x0000807F,
          0x0000807F,
          0x0000807F,
          0x0000807F,
          0x0000807F,
        ]),
      ),
    ],
    animations: <AnimationClipData>[
      AnimationClipData(
        nameId: 3,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        loopMode: AnimationLoopMode.loop,
        events: const <AnimationEventData>[
          AnimationEventData(frame: 12.0, nameId: 11),
        ],
        tracks: <TrackData>[
          const TrackData(
            targetKind: TrackTargetKind.node,
            targetId: 1,
            property: AnimatedProperty.position,
            valueType: KeyframeValueType.vec2,
            keyframes: <KeyframeData>[
              KeyframeData(
                frame: 0,
                valueType: KeyframeValueType.vec2,
                interpolation: InterpolationMode.cubicBezier,
                easingX1: 0.25,
                easingY1: 0.1,
                easingX2: 0.25,
                easingY2: 1.0,
                vec2X: 0,
                vec2Y: 0,
                hasSpatialTangents: true,
                spatialOutX: 12,
                spatialOutY: 6,
                spatialInX: -12,
                spatialInY: -6,
              ),
              KeyframeData(
                frame: 60,
                valueType: KeyframeValueType.vec2,
                vec2X: 100,
                vec2Y: 50,
              ),
            ],
          ),
          TrackData(
            targetKind: TrackTargetKind.geometry,
            targetId: 2,
            property: AnimatedProperty.pathVertices,
            valueType: KeyframeValueType.floatList,
            keyframes: <KeyframeData>[
              KeyframeData(
                frame: 0,
                valueType: KeyframeValueType.floatList,
                floatListValue: morphRest,
              ),
              KeyframeData(
                frame: 20,
                valueType: KeyframeValueType.floatList,
                floatListValue: morphPoseA,
              ),
              KeyframeData(
                frame: 40,
                valueType: KeyframeValueType.floatList,
                floatListValue: morphPosePooled,
              ),
              KeyframeData(
                frame: 60,
                valueType: KeyframeValueType.floatList,
                floatListValue: morphPosePooled,
              ),
            ],
          ),
        ],
      ),
    ],
    stateMachines: const <StateMachineData>[
      StateMachineData(
        nameId: 4,
        inputs: <StateMachineInputData>[
          StateMachineInputData(
            nameId: 5,
            kind: StateMachineInputKind.boolean,
          ),
        ],
        layers: <StateMachineLayerData>[
          StateMachineLayerData(
            nameId: 0,
            states: <StateData>[
              StateData(kind: StateKind.entry),
              StateData(
                nameId: 3,
                kind: StateKind.animation,
                animationIndex: 0,
              ),
            ],
            transitions: <StateTransitionData>[
              StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
            ],
          ),
        ],
        listeners: <StateMachineListenerData>[
          StateMachineListenerData(
            targetNodeIndex: 1,
            event: PointerListenerEvent.pointerDown,
            inputIndex: 0,
          ),
        ],
      ),
    ],
    viewModelEnums: const <ViewModelEnumData>[
      ViewModelEnumData(nameId: 12, valueNameIds: <int>[13, 14]),
    ],
    viewModels: const <ViewModelDefData>[
      ViewModelDefData(
        nameId: 15,
        defaultInstanceId: 1,
        properties: <ViewModelPropertyData>[
          ViewModelPropertyData(
            nameId: 16,
            kind: ViewModelPropertyKind.number,
          ),
          ViewModelPropertyData(
            nameId: 17,
            kind: ViewModelPropertyKind.string,
          ),
          ViewModelPropertyData(
            nameId: 18,
            kind: ViewModelPropertyKind.enumVal,
            refIndex: 0,
          ),
          ViewModelPropertyData(
            nameId: 19,
            kind: ViewModelPropertyKind.list,
            refIndex: 0,
          ),
        ],
      ),
    ],
    viewModelInstances: const <ViewModelInstanceData>[
      ViewModelInstanceData(
        nameId: 20,
        viewModelIndex: 0,
        values: <ViewModelInstanceValueData>[
          ViewModelInstanceValueData(propertyIndex: 0, numberValue: 42.5),
          ViewModelInstanceValueData(propertyIndex: 1, stringValueId: 6),
          ViewModelInstanceValueData(propertyIndex: 2, intValue: 1),
          ViewModelInstanceValueData(
            propertyIndex: 3,
            listItemInstanceIndices: <int>[0],
          ),
        ],
      ),
    ],
    compositionViewModelIds: const <int>[0, kNoResourceId],
    dataBindings: <DataBindData>[
      DataBindData(
        compositionIndex: 0,
        targetKind: DataBindTargetKind.nodeOpacity,
        targetId: 1,
        sourcePath: Uint16List.fromList(<int>[0, 0]),
        converterKind: DataBindConverterKind.scale,
        converterParam: 0.01,
        converterChain: const <DataConverterStepData>[
          DataConverterStepData(
            kind: DataConverterStepKind.rangeMapper,
            flags: 1,
            p0: 0.0,
            p1: 100.0,
            p2: 0.0,
            p3: 1.0,
          ),
          DataConverterStepData(
            kind: DataConverterStepKind.operation,
            flags: 0,
            p0: 0.1,
          ),
        ],
      ),
    ],
    artboardLists: <ArtboardListData>[
      ArtboardListData(
        compositionIndex: 0,
        hostNodeIndex: 0,
        itemCompositionIndex: 1,
        sourcePath: Uint16List.fromList(<int>[0, 3]),
        maxItems: 8,
      ),
    ],
    vmTransitionConditions: <VmTransitionConditionData>[
      VmTransitionConditionData(
        stateMachineIndex: 0,
        layerIndex: 0,
        transitionIndex: 0,
        sourcePath: Uint16List.fromList(<int>[0, 0]),
        kind: VmConditionKind.numberCompare,
        op: ConditionOp.greaterThan,
        compareValue: 10.0,
        rhsSourcePath: Uint16List.fromList(<int>[0, 0]),
        compareStringId: 6,
      ),
    ],
    vmListenerActions: <VmListenerActionData>[
      VmListenerActionData(
        triggerKind: VmActionTriggerKind.pointer,
        op: VmActionOp.addNumberFromPath,
        targetPath: Uint16List.fromList(<int>[0, 0]),
        stateMachineIndex: 0,
        targetNodeIndex: 1,
        pointerEvent: PointerListenerEvent.pointerDown,
        valuePath: Uint16List.fromList(<int>[0, 0]),
        stringValueId: 6,
        numberValue: 1.5,
        intValue: 1,
      ),
    ],
    nestedStateMachines: <NestedStateMachineData>[
      NestedStateMachineData(
        compositionIndex: 0,
        precompNodeIndex: 4,
        targetStateMachineIndex: 0,
        boundVmPath: Uint16List.fromList(<int>[0, 0]),
        initialInputs: const <NestedInputInitData>[
          NestedInputInitData(
            inputIndex: 0,
            numberValue: 1.0,
            boolValue: true,
          ),
        ],
        speed: 1.25,
      ),
    ],
    followPaths: const <FollowPathConstraintData>[
      FollowPathConstraintData(
        compositionIndex: 0,
        ownerNodeIndex: 1,
        pathGeometryId: 1,
        pathShapeNodeIndex: 1,
        defaultDistance: 0.25,
        strength: 0.9,
        orient: true,
        offset: true,
      ),
    ],
    liveConstraints: const <LiveConstraintData>[
      LiveConstraintData(
        kind: LiveConstraintKind.ik,
        compositionIndex: 0,
        ownerNodeIndex: 3,
        targetNodeIndex: 1,
        secondaryNodeIndex: 0,
        flags: 1,
        param0: 1.0,
        param1: 2.0,
        clampFlags: 0x0F,
        minX: -10.0,
        maxX: 10.0,
        minY: -20.0,
        maxY: 20.0,
      ),
    ],
    liveFlexNodes: const <LiveFlexNodeData>[
      LiveFlexNodeData(
        compositionIndex: 0,
        nodeIndex: 0,
        parentFlexIndex: -1,
        rectGeometryIndex: 0,
        direction: 2,
        wrap: 1,
        hAlign: 1,
        vAlign: 1,
        justifyMode: 1,
        baseWidth: 200.0,
        baseHeight: 100.0,
        padLeft: 8.0,
        gapH: 4.0,
        flexGrow: 1.0,
        textNodeIndex: 2,
        posEdgeUnits: 0x55,
        posLeft: 4.0,
        posTop: 4.0,
      ),
    ],
  );
}

VgpuData _buildFuzzSeedVgpu(VectorAnimationsCodec codec) {
  final Uint8List smBytes = codec.encode(_buildMinimalStateMachineVanim());
  return VgpuData(
    width: 256,
    height: 256,
    fps: 60,
    inPoint: 0,
    outPoint: 60,
    nodeCount: 1,
    instanceCount: 1,
    repeaterCount: 1,
    morphVertCount: 6,
    gradLutRows: 1,
    nodeStatics: Float32List(40),
    trackHeaders: Uint32List.fromList(<int>[0, 2, 0, 6, 12, 2, 0, 6]),
    keyframeFloats: Float32List.fromList(<double>[
      0, 0, 0, 0, 1, 1, //
      60, 10, 0, 0, 1, 1,
      0, 1, 60, 2,
    ]),
    motionSamples: Float32List.fromList(<double>[0, 0, 0, 0, 10, 20, 0.5, 0]),
    drawDefs: Float32List(36),
    repeaterDefs: Float32List(16),
    morphGroups: Uint32List.fromList(<int>[
      // Group 0: single-clip (track 0, 2 verts, base 0 -> [0, 4))
      0, 2, 0, 0, 0xFFFFFFFF, 0, 0, 0,
      // Group 1: multi-clip (rest base 4 -> [4, 6), clipEntryBase 0)
      0xFFFFFFFF, 2, 4, 2, 0xFFFFFFFF, 0, 0, 0xFFFFFFFE,
    ]),
    morphVertMap: Uint32List.fromList(<int>[0, 0, 0, 1, 1, 0, 1, 1]),
    morphPoses: Float32List.fromList(<double>[
      // Group 0 poses (4 vec2)
      0, 0, 10, 20, 5, 5, 15, 25,
      // Group 1 rest pose (2 vec2)
      1, 2, 3, 4,
      // Group 1 clip 0 poses (4 vec2)
      1, 2, 3, 4, 2, 4, 6, 8,
      // Group 1 clip 1 poses (4 vec2)
      -1, -2, -3, -4, 4, -2, 8, -4,
    ]),
    morphClipEntries: Uint32List.fromList(<int>[0, 6, 1, 10]),
    skinVertCount: 2,
    skinGroups: Uint32List.fromList(<int>[0, 0, 1, 4]),
    skinTendons: Float32List.fromList(<double>[1, 0, 0, 0, 0, 1, 0, 0]),
    skinVertices: Float32List.fromList(<double>[0, 0, 0, 0, 10, 10, 0, 0]),
    skinVertMap: Uint32List.fromList(<int>[0, 0, 0, 1]),
    clipCount: 2,
    clipTrackStride: 1,
    stateMachineBytes: smBytes,
    clipToBounds: false,
    fillVertices: Float32List.fromList(<double>[0, 0, 10, 0, 0, 10]),
    fillIndices: Uint32List.fromList(<int>[0, 1, 2]),
    staticFillVertices: Float32List.fromList(<double>[
      0, 0, 1, 0, 0, 1, //
      10, 0, 1, 0, 0, 1,
      0, 10, 1, 0, 0, 1,
    ]),
    staticFillIndices: Uint32List.fromList(<int>[0, 1, 2]),
    strokeVertices: Float32List.fromList(<double>[
      0, 0, 0, 1, 0, 0, //
      10, 0, 0, 1, 10, 0,
      0, 10, 1, 0, 20, 0,
    ]),
    strokeIndices: Uint32List.fromList(<int>[0, 1, 2]),
    imageVertices: Float32List.fromList(<double>[
      0, 0, 0, 0, //
      10, 0, 1, 0,
      0, 10, 0, 1,
    ]),
    imageIndices: Uint32List.fromList(<int>[0, 1, 2]),
    gradLutRgba: Uint8List(256 * 4),
    commands: Int32List.fromList(<int>[
      VgpuCmdOp.drawFillDirect,
      0,
      3,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
    ]),
    images: <VgpuImageAsset>[
      VgpuImageAsset(
        format: CodecImageFormat.png,
        width: 16,
        height: 16,
        bytes: _makeSyntheticPngPayload(300),
      ),
      VgpuImageAsset(
        format: CodecImageFormat.rgba8888,
        width: 2,
        height: 2,
        bytes: Uint8List.fromList(List<int>.generate(16, (int i) => i * 16)),
      ),
    ],
  );
}

void _verifyVanimSeedRoundTrip(
  VectorAnimationsCodec codec,
  Uint8List encoded, {
  required bool expectTrailers,
  required bool expectDeltaFloatLists,
}) {
  final VectorAnimationData decoded = codec.decode(encoded);
  expect(decoded.images.length, 2);
  expect(decoded.images[0].bytes.length, 300);
  expect(decoded.fonts.length, 1);
  expect(decoded.fonts[0].bytes.length, 320);
  expect(decoded.audioAssets.length, 3);
  expect(decoded.audioAssets[0].bytes?.length, 300);
  expect(decoded.audioAssets[1].bytes?.length, 280);
  expect(decoded.audioAssets[2].isExternal, isTrue);
  expect(decoded.audioCues.length, 2);
  expect(decoded.geometries.length, 4);
  expect(decoded.textConfigs.single.runs.length, 1);
  expect(decoded.compositions.length, 2);
  expect(decoded.compositions[0].clipToBounds, isFalse);
  expect(decoded.skins.length, 1);
  expect(decoded.animations.single.tracks.length, 2);
  expect(decoded.animations.single.events.length, 1);
  expect(decoded.viewModelEnums.length, 1);
  expect(decoded.viewModels.length, 1);
  expect(decoded.viewModelInstances.length, 1);
  expect(decoded.compositionViewModelIds.length, 2);
  expect(decoded.dataBindings.length, 1);
  expect(decoded.dataBindings.single.converterChain.length, 2);
  expect(decoded.artboardLists.length, 1);
  expect(decoded.vmTransitionConditions.length, 1);
  expect(decoded.vmListenerActions.length, 1);
  expect(decoded.nestedStateMachines.length, 1);
  expect(decoded.followPaths.length, 1);
  expect(decoded.liveConstraints.length, 1);
  expect(decoded.liveFlexNodes.length, 1);
  if (expectTrailers) {
    expect(decoded.flags & CodecFlags.rawImageTrailer, isNonZero);
    expect(decoded.flags & CodecFlags.compressedFontTrailer, isNonZero);
    expect(decoded.flags & CodecFlags.rawAudioTrailer, isNonZero);
  }
  if (expectDeltaFloatLists) {
    expect(decoded.flags & CodecFlags.deltaFloatLists, isNonZero);
    expect(decoded.flags & CodecFlags.fp16Paths, isNonZero);
    expect(decoded.flags & CodecFlags.fp16Keyframes, isNonZero);
    expect(decoded.flags & CodecFlags.deltaPaths, isNonZero);
    expect(decoded.flags & CodecFlags.fastEasingHints, isNonZero);
  }
}

void _verifyVgpuSeedRoundTrip(
  Uint8List encoded, {
  required bool expectHalfMorph,
  required bool expectDeltaMorph,
  required bool expectRawImageTrailer,
}) {
  final int headerFlags =
      ByteData.sublistView(encoded, 0, 12).getUint16(6, Endian.little);
  expect(headerFlags & kVgpuFlagHasStateMachine, isNonZero);
  expect(headerFlags & kVgpuFlagHasSkins, isNonZero);
  expect(headerFlags & kVgpuFlagHasMultiClipMorphs, isNonZero);
  expect(headerFlags & kVgpuFlagUnclipped, isNonZero);
  if (expectHalfMorph) {
    expect(headerFlags & kVgpuFlagHalfMorphPoses, isNonZero);
  } else {
    expect(headerFlags & kVgpuFlagHalfMorphPoses, 0);
  }
  if (expectDeltaMorph) {
    expect(headerFlags & kVgpuFlagDeltaMorphPoses, isNonZero);
  } else {
    expect(headerFlags & kVgpuFlagDeltaMorphPoses, 0);
  }
  if (expectRawImageTrailer) {
    expect(headerFlags & kVgpuFlagRawImageTrailer, isNonZero);
  } else {
    expect(headerFlags & kVgpuFlagRawImageTrailer, 0);
  }

  final VgpuData decoded = VgpuCodec.decode(encoded);
  expect(decoded.repeaterCount, 1);
  expect(decoded.repeaterDefs.length, 16);
  expect(decoded.morphVertCount, 6);
  expect(decoded.morphGroups.length, 16);
  expect(decoded.morphVertMap.length, 8);
  if (expectHalfMorph) {
    expect(decoded.morphPoses, isEmpty);
    expect(decoded.morphPosesHalf?.length, 14);
  } else {
    expect(decoded.morphPoses.length, 28);
    expect(decoded.morphPosesHalf, isNull);
  }
  expect(decoded.morphClipEntries.length, 4);
  expect(decoded.skinVertCount, 2);
  expect(decoded.skinGroups.length, 4);
  expect(decoded.skinTendons.length, 8);
  expect(decoded.skinVertices.length, 8);
  expect(decoded.skinVertMap.length, 4);
  expect(decoded.clipCount, 2);
  expect(decoded.clipTrackStride, 1);
  expect(decoded.stateMachineBytes, isNotNull);
  expect(decoded.stateMachineBytes, isNotEmpty);
  expect(decoded.trackHeaders.length, 8);
  expect(decoded.keyframeFloats.length, 16);
  expect(decoded.motionSamples.length, 8);
  expect(decoded.clipToBounds, isFalse);
  expect(decoded.images.length, 2);
  expect(decoded.images[0].format, CodecImageFormat.png);
  expect(decoded.images[0].bytes.length, 300);
  expect(decoded.images[1].format, CodecImageFormat.rgba8888);
  expect(decoded.images[1].bytes.length, 16);
}

void main() {
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  group('T7.1 — Deterministic codec mutation fuzzer', () {
    test(
        '1,200+ mutated VANIM payloads only succeed or throw FormatException (never RangeError/OOM)',
        () {
      const int uncompressedFeatureFlags = CodecFlags.fp16Paths |
          CodecFlags.fp16Keyframes |
          CodecFlags.deltaPaths |
          CodecFlags.deltaFloatLists |
          CodecFlags.fastEasingHints;
      const int fullFlags = CodecFlags.compressed |
          uncompressedFeatureFlags |
          CodecFlags.rawImageTrailer |
          CodecFlags.compressedFontTrailer |
          CodecFlags.rawAudioTrailer;

      final Uint8List seedRaw =
          codec.encode(_buildFuzzSeedVanim(flags: CodecFlags.none));
      final Uint8List seedRawFull =
          codec.encode(_buildFuzzSeedVanim(flags: uncompressedFeatureFlags));
      final Uint8List seedCompressed =
          codec.encode(_buildFuzzSeedVanim(flags: CodecFlags.compressed));
      final Uint8List seedFull =
          codec.encode(_buildFuzzSeedVanim(flags: fullFlags));

      // Verify every seed cleanly round-trips with all optional sections and
      // expected trailers/flags before fuzzing.
      _verifyVanimSeedRoundTrip(
        codec,
        seedRaw,
        expectTrailers: false,
        expectDeltaFloatLists: false,
      );
      _verifyVanimSeedRoundTrip(
        codec,
        seedRawFull,
        expectTrailers: false,
        expectDeltaFloatLists: true,
      );
      _verifyVanimSeedRoundTrip(
        codec,
        seedCompressed,
        expectTrailers: true,
        expectDeltaFloatLists: false,
      );
      _verifyVanimSeedRoundTrip(
        codec,
        seedFull,
        expectTrailers: true,
        expectDeltaFloatLists: true,
      );

      final List<Uint8List> seeds = <Uint8List>[
        seedRaw,
        seedRawFull,
        seedCompressed,
        seedFull,
      ];

      void decodeAndInflateLazyTrailers(Uint8List payload) {
        final VectorAnimationData decoded = codec.decode(payload);
        for (final FontAssetData font in decoded.fonts) {
          font.bytes;
        }
        for (final AudioAssetData audio in decoded.audioAssets) {
          audio.bytes;
        }
      }

      final math.Random rng = math.Random(0x56414E49);
      int totalCases = 0;

      // 1. Exhaustive prefix truncations across all 4 seeds
      for (final Uint8List seed in seeds) {
        final int step = math.max(1, seed.length ~/ 60);
        for (int len = 0; len < seed.length; len += step) {
          final Uint8List trunc = Uint8List.sublistView(seed, 0, len);
          totalCases++;
          try {
            decodeAndInflateLazyTrailers(trunc);
          } on FormatException {
            // Expected for malformed/truncated buffers
          } catch (e) {
            fail(
                'Unexpected non-FormatException on VANIM truncation len=$len: $e');
          }
        }
      }

      // 2. 1,000 seeded byte-flip, extreme-varuint, and section-corruption mutations
      for (int i = 0; i < 1000; i++) {
        final Uint8List seed = seeds[i % seeds.length];
        final Uint8List mutated = Uint8List.fromList(seed);
        final int mode = i % 5;
        switch (mode) {
          case 0: // Random single/multi byte bit flips
            final int flips = 1 + rng.nextInt(4);
            for (int f = 0; f < flips; f++) {
              final int idx = rng.nextInt(mutated.length);
              mutated[idx] ^= 1 << rng.nextInt(8);
            }
          case 1: // Extreme varuint injection (0xFF runs inside payload)
            final int start = math.min(mutated.length - 1,
                12 + rng.nextInt(math.max(1, mutated.length - 12)));
            final int run = math.min(10, mutated.length - start);
            for (int k = 0; k < run; k++) {
              mutated[start + k] = k == run - 1 ? 0x7F : 0xFF;
            }
          case 2: // Random byte overwrite slice
            final int idx = rng.nextInt(mutated.length);
            mutated[idx] = rng.nextInt(256);
          case 3: // Corrupt header / flags / trailer length
            final int idx = rng.nextInt(math.min(24, mutated.length));
            mutated[idx] = rng.nextInt(256);
          case 4: // Random truncation + trailing garbage
            final int cut = rng.nextInt(mutated.length);
            final Uint8List extra = Uint8List(cut + 8);
            extra.setRange(0, cut, mutated);
            for (int k = cut; k < extra.length; k++) {
              extra[k] = rng.nextInt(256);
            }
            totalCases++;
            try {
              decodeAndInflateLazyTrailers(extra);
            } on FormatException {
              // Expected
            } catch (e) {
              fail('Unexpected non-FormatException on VANIM mutation #$i: $e');
            }
            continue;
        }
        totalCases++;
        try {
          decodeAndInflateLazyTrailers(mutated);
        } on FormatException {
          // Expected
        } catch (e) {
          fail(
              'Unexpected non-FormatException on VANIM mutation #$i (mode=$mode): $e');
        }
      }

      expect(totalCases, greaterThanOrEqualTo(1200));
    });

    test(
        '800+ mutated VGPU payloads across all encoding variants only succeed or throw FormatException (never RangeError/OOM)',
        () {
      final VgpuData seedData = _buildFuzzSeedVgpu(codec);
      final Uint8List seedUncompressed = VgpuCodec.encode(
        seedData,
        compress: false,
      );
      final Uint8List seedUncompressedFp16Delta = VgpuCodec.encode(
        seedData,
        compress: false,
        halfMorphPoses: true,
        deltaMorphPoses: true,
      );
      final Uint8List seedUncompressedFp16Raw = VgpuCodec.encode(
        seedData,
        compress: false,
        halfMorphPoses: true,
        deltaMorphPoses: false,
      );
      final Uint8List seedCompressedF32Trailer = VgpuCodec.encode(
        seedData,
        compress: true,
        halfMorphPoses: false,
        rawImageTrailer: true,
      );
      final Uint8List seedCompressedFp16MaxTrailer = VgpuCodec.encode(
        seedData,
        compress: true,
        maxCompression: true,
        halfMorphPoses: true,
        deltaMorphPoses: true,
        rawImageTrailer: true,
      );
      final Uint8List seedCompressedInline = VgpuCodec.encode(
        seedData,
        compress: true,
        rawImageTrailer: false,
      );

      // Verify every VGPU encoding variant cleanly round-trips before fuzzing.
      _verifyVgpuSeedRoundTrip(
        seedUncompressed,
        expectHalfMorph: false,
        expectDeltaMorph: false,
        expectRawImageTrailer: false,
      );
      _verifyVgpuSeedRoundTrip(
        seedUncompressedFp16Delta,
        expectHalfMorph: true,
        expectDeltaMorph: true,
        expectRawImageTrailer: false,
      );
      _verifyVgpuSeedRoundTrip(
        seedUncompressedFp16Raw,
        expectHalfMorph: true,
        expectDeltaMorph: false,
        expectRawImageTrailer: false,
      );
      _verifyVgpuSeedRoundTrip(
        seedCompressedF32Trailer,
        expectHalfMorph: false,
        expectDeltaMorph: false,
        expectRawImageTrailer: true,
      );
      _verifyVgpuSeedRoundTrip(
        seedCompressedFp16MaxTrailer,
        expectHalfMorph: true,
        expectDeltaMorph: true,
        expectRawImageTrailer: true,
      );
      _verifyVgpuSeedRoundTrip(
        seedCompressedInline,
        expectHalfMorph: false,
        expectDeltaMorph: false,
        expectRawImageTrailer: false,
      );

      final List<Uint8List> seeds = <Uint8List>[
        seedUncompressed,
        seedUncompressedFp16Delta,
        seedUncompressedFp16Raw,
        seedCompressedF32Trailer,
        seedCompressedFp16MaxTrailer,
        seedCompressedInline,
      ];
      final math.Random rng = math.Random(0x56475055);
      int totalCases = 0;

      // 1. Prefix truncations across all 5 encoding variants
      for (final Uint8List seed in seeds) {
        final int step = math.max(1, seed.length ~/ 40);
        for (int len = 0; len < seed.length; len += step) {
          totalCases++;
          try {
            VgpuCodec.decode(Uint8List.sublistView(seed, 0, len));
          } on FormatException {
            // Expected
          } catch (e) {
            fail(
                'Unexpected non-FormatException on VGPU truncation len=$len: $e');
          }
        }
      }

      // 2. 600 seeded bit-flip, extreme-byte, header/trailer, and truncation
      // mutations across all 5 VGPU encoding variants
      for (int i = 0; i < 600; i++) {
        final Uint8List seed = seeds[i % seeds.length];
        final Uint8List mutated = Uint8List.fromList(seed);
        final int mode = i % 5;
        switch (mode) {
          case 0: // Random single/multi byte bit flips
            final int flips = 1 + rng.nextInt(4);
            for (int f = 0; f < flips; f++) {
              final int idx = rng.nextInt(mutated.length);
              mutated[idx] ^= 1 << rng.nextInt(8);
            }
          case 1: // Extreme-byte (0xFF) injection inside body/trailer
            final int start = math.min(
              mutated.length - 1,
              12 + rng.nextInt(math.max(1, mutated.length - 12)),
            );
            final int run = math.min(8, mutated.length - start);
            for (int k = 0; k < run; k++) {
              mutated[start + k] = 0xFF;
            }
          case 2: // Random byte overwrites
            final int flips = 1 + rng.nextInt(4);
            for (int f = 0; f < flips; f++) {
              final int idx = rng.nextInt(mutated.length);
              mutated[idx] = rng.nextInt(256);
            }
          case 3: // Corrupt header / flags / body length / trailer length
            final int idx = rng.nextInt(math.min(24, mutated.length));
            mutated[idx] = rng.nextInt(256);
          case 4: // Random truncation + trailing garbage
            final int cut = rng.nextInt(mutated.length);
            final Uint8List extra = Uint8List(cut + 8);
            extra.setRange(0, cut, mutated);
            for (int k = cut; k < extra.length; k++) {
              extra[k] = rng.nextInt(256);
            }
            totalCases++;
            try {
              VgpuCodec.decode(extra);
            } on FormatException {
              // Expected
            } catch (e) {
              fail('Unexpected non-FormatException on VGPU mutation #$i: $e');
            }
            continue;
        }
        totalCases++;
        try {
          VgpuCodec.decode(mutated);
        } on FormatException {
          // Expected
        } catch (e) {
          fail(
              'Unexpected non-FormatException on VGPU mutation #$i (mode=$mode): $e');
        }
      }

      expect(totalCases, greaterThanOrEqualTo(800));
    });
  });
}
