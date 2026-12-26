// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

import '../tool/audit_sizes.dart'
    show
        SizeRegression,
        evaluateSizeRegressions,
        extractRawVanimPayload,
        measureVanimSections;

String _repoPath(String relative) {
  final String candidate = '../$relative';
  if (File(candidate).existsSync()) {
    return candidate;
  }
  return relative;
}

String _minimalLottieJson() {
  return jsonEncode(<String, Object?>{
    'v': '5.7.4',
    'fr': 30,
    'ip': 0,
    'op': 30,
    'w': 100,
    'h': 100,
    'nm': 'box',
    'layers': <Object?>[
      <String, Object?>{
        'ty': 4,
        'nm': 'rect',
        'ip': 0,
        'op': 30,
        'st': 0,
        'ks': <String, Object?>{
          'o': <String, Object?>{'a': 0, 'k': 100},
          'r': <String, Object?>{'a': 0, 'k': 0},
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[50, 50, 0],
          },
          'a': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[100, 100, 100],
          },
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
              'k': <double>[40, 40],
            },
            'r': <String, Object?>{'a': 0, 'k': 0},
          },
          <String, Object?>{
            'ty': 'fl',
            'c': <String, Object?>{
              'a': 0,
              'k': <double>[1, 0, 0, 1],
            },
            'o': <String, Object?>{'a': 0, 'k': 100},
          },
        ],
      },
    ],
  });
}

VectorAnimationData _minimalAnimationData({
  int flags = CodecFlags.compressed,
  List<ImageAssetData> images = const <ImageAssetData>[],
  List<FontAssetData> fonts = const <FontAssetData>[],
  List<AudioAssetData> audioAssets = const <AudioAssetData>[],
}) {
  return VectorAnimationData(
    width: 100,
    height: 100,
    fps: 30,
    inPoint: 0,
    outPoint: 30,
    flags: flags,
    strings: const <String>['clip'],
    images: images,
    geometries: const <GeometryData>[],
    shaders: const <ShaderData>[],
    paints: const <PaintData>[],
    textConfigs: const <TextConfigData>[],
    effects: const <EffectData>[],
    compositions: const <CompositionData>[],
    animations: const <AnimationClipData>[],
    stateMachines: const <StateMachineData>[],
    fonts: fonts,
    audioAssets: audioAssets,
  );
}

int _sumPayloadSections(Map<String, int> sections) {
  int total = 0;
  for (final MapEntry<String, int> entry in sections.entries) {
    if (!entry.key.endsWith('Trailer')) {
      total += entry.value;
    }
  }
  return total;
}

int _sumTrailerSections(Map<String, int> sections) {
  int total = 0;
  for (final MapEntry<String, int> entry in sections.entries) {
    if (entry.key.endsWith('Trailer')) {
      total += entry.value;
    }
  }
  return total;
}

int _actualTrailerBytes(Uint8List vanimBytes) {
  final ByteData header = ByteData.sublistView(vanimBytes);
  final int flags = header.getUint16(5, Endian.little);
  const int trailerMask = CodecFlags.rawImageTrailer |
      CodecFlags.compressedFontTrailer |
      CodecFlags.rawAudioTrailer;
  if ((flags & trailerMask) == 0) {
    return 0;
  }
  final int compressedLen = header.getUint32(12, Endian.little);
  return vanimBytes.length - 16 - compressedLen;
}

VectorAnimationData _buildAllSectionsAnimationData({required int flags}) {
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
      'Main',
      'Group',
      'Shape',
      'Idle',
      'SM',
      'flag',
      'Hello',
      'FontFam',
      'AudioMp3',
      'AudioWav',
      'AudioExt',
      'CueEvent',
      'ModeEnum',
      'ModeA',
      'ModeB',
      'MainVM',
      'score',
      'label',
      'mode',
      'items',
      'DefaultInst',
      'SubComp',
      'Bone0',
      'Precomp0',
      'RunSpan',
    ],
    images: <ImageAssetData>[
      ImageAssetData(
        nameId: 0,
        format: CodecImageFormat.png,
        width: 16,
        height: 16,
        bytes: Uint8List.fromList(
          List<int>.generate(320, (int i) => (i * 37 + 13) & 0xFF),
        ),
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
          List<int>.generate(340, (int i) => (i * 29 + 7) & 0xFF),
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
        kind: ShaderKind.radialGradient,
        startX: 0,
        startY: 0,
        endX: 100,
        endY: 100,
        radius: 50,
        focalX: 10,
        focalY: 10,
        focalRadius: 5,
        colors: Uint32List.fromList(<int>[0xFFFF0000, 0xFF0000FF]),
        stops: Float32List.fromList(<double>[0.0, 1.0]),
        transform: Float32List.fromList(<double>[1, 0, 0, 1, 0, 0]),
      ),
      ShaderData(
        kind: ShaderKind.customGlsl,
        customShaderNameId: 0,
        customUniforms: Float32List.fromList(<double>[1.0, 0.5]),
      ),
    ],
    paints: <PaintData>[
      const PaintData(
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
            id: 0,
            parentIndex: -1,
            nameId: 1,
            kind: NodeKind.group,
            transform: TransformData(posX: 10, posY: 20, rotation: 0.5),
          ),
          NodeData(
            id: 1,
            parentIndex: 0,
            nameId: 2,
            kind: NodeKind.shape,
            opacity: 0.8,
            blendMode: CodecBlendMode.multiply,
            geometryIds: Uint16List.fromList(<int>[0, 1, 2]),
            paintIds: Uint16List.fromList(<int>[0, 1]),
            effectIds: Uint16List.fromList(<int>[0]),
            masks: const <MaskData>[
              MaskData(geometryId: 0, mode: MaskMode.add),
            ],
            motionPathGeometryId: 1,
            motionAutoOrient: true,
            skinBinding: SkinBindingData(
              boneNodeIndices: Uint16List.fromList(<int>[3]),
              weights: Float32List.fromList(<double>[1.0]),
              bindMatrices: Float32List.fromList(<double>[1, 0, 0, 1, 0, 0]),
            ),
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
          NodeData(
            id: 5,
            parentIndex: 0,
            kind: NodeKind.image,
            imageId: 0,
            imageWidth: 16,
            imageHeight: 16,
            geometryIds: Uint16List.fromList(<int>[3]),
          ),
          const NodeData(
            id: 6,
            parentIndex: 0,
            kind: NodeKind.solo,
            soloActiveChild: 0,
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
          1,
          0,
          0,
          1,
          0,
          0,
          1,
          0,
          0,
          1,
          -10,
          0,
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
          const TrackData(
            targetKind: TrackTargetKind.paint,
            targetId: 0,
            property: AnimatedProperty.color,
            valueType: KeyframeValueType.color,
            keyframes: <KeyframeData>[
              KeyframeData(
                frame: 0,
                valueType: KeyframeValueType.color,
                colorValue: 0xFFFF0000,
              ),
            ],
          ),
          const TrackData(
            targetKind: TrackTargetKind.node,
            targetId: 6,
            property: AnimatedProperty.soloActiveChild,
            valueType: KeyframeValueType.intVal,
            keyframes: <KeyframeData>[
              KeyframeData(
                frame: 0,
                valueType: KeyframeValueType.intVal,
                intValue: 1,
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
    stateMachines: <StateMachineData>[
      StateMachineData(
        nameId: 4,
        inputs: const <StateMachineInputData>[
          StateMachineInputData(
            nameId: 5,
            kind: StateMachineInputKind.boolean,
          ),
          StateMachineInputData(
            nameId: 16,
            kind: StateMachineInputKind.number,
            defaultNumber: 0.5,
          ),
          StateMachineInputData(
            nameId: 11,
            kind: StateMachineInputKind.trigger,
          ),
        ],
        layers: <StateMachineLayerData>[
          StateMachineLayerData(
            nameId: 0,
            states: <StateData>[
              const StateData(kind: StateKind.entry),
              const StateData(
                nameId: 3,
                kind: StateKind.animation,
                animationIndex: 0,
                speed: 1.5,
                enterEventNameIds: <int>[11],
                exitEventNameIds: <int>[11],
              ),
              StateData(
                nameId: 3,
                kind: StateKind.blend1D,
                blendInputIndex: 1,
                blendVmPath: Uint16List.fromList(<int>[0, 0]),
                blendAdditive: true,
                blendChildren: <Blend1DChildData>[
                  Blend1DChildData(
                    animationIndex: 0,
                    value: 0.0,
                    mixVmPath: Uint16List.fromList(<int>[0, 0]),
                  ),
                ],
              ),
            ],
            transitions: const <StateTransitionData>[
              StateTransitionData(
                fromStateIndex: 0,
                toStateIndex: 1,
                hasCubicEasing: true,
                easingX1: 0.4,
                easingY1: 0.0,
                easingX2: 0.2,
                easingY2: 1.0,
                conditions: <TransitionConditionData>[
                  TransitionConditionData(
                    inputIndex: 0,
                    op: ConditionOp.equal,
                    boolValue: true,
                  ),
                ],
                startEventNameIds: <int>[11],
                endEventNameIds: <int>[11],
              ),
            ],
          ),
        ],
        listeners: const <StateMachineListenerData>[
          StateMachineListenerData(
            targetNodeIndex: 1,
            event: PointerListenerEvent.pointerDown,
            inputIndex: 0,
            fireEventNameId: 11,
            alignTargetNodeIndex: 0,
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

void main() {
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  group('extractRawVanimPayload', () {
    test('extracts compressed VANIM with rawAudioTrailer only', () {
      final Uint8List audioBytes = Uint8List.fromList(
        List<int>.generate(512, (int i) => (i * 37) & 0xFF),
      );
      final VectorAnimationData data = _minimalAnimationData(
        flags: CodecFlags.compressed,
        audioAssets: <AudioAssetData>[
          AudioAssetData(
            format: CodecAudioFormat.mp3,
            bytes: audioBytes,
            nameId: 0,
            durationMs: 1200,
          ),
        ],
      );

      final Uint8List encoded = codec.encode(data);
      final ByteData header = ByteData.sublistView(encoded);
      final int flags = header.getUint16(5, Endian.little);
      final int declaredUncompressedLen = header.getUint32(8, Endian.little);

      expect(flags & CodecFlags.compressed, isNonZero);
      expect(flags & CodecFlags.rawAudioTrailer, isNonZero);
      expect(flags & CodecFlags.rawImageTrailer, equals(0));
      expect(flags & CodecFlags.compressedFontTrailer, equals(0));

      final Uint8List rawPayload = extractRawVanimPayload(encoded);
      expect(rawPayload.length, equals(declaredUncompressedLen));
      expect(rawPayload.isNotEmpty, isTrue);
    });

    test('extracts compressed and uncompressed VANIM without trailers', () {
      for (final int flags in <int>[CodecFlags.compressed, 0]) {
        final Uint8List encoded = codec.encode(
          _minimalAnimationData(flags: flags),
        );
        final ByteData header = ByteData.sublistView(encoded);
        final int declaredUncompressedLen = header.getUint32(8, Endian.little);

        final Uint8List rawPayload = extractRawVanimPayload(encoded);
        expect(rawPayload.length, equals(declaredUncompressedLen));
      }
    });

    test('throws FormatException on truncated VANIM buffer', () {
      expect(
        () => extractRawVanimPayload(Uint8List(8)),
        throwsFormatException,
      );
    });
  });

  group('measureVanimSections', () {
    test('measures minimal compressed and uncompressed VANIM payloads', () {
      for (final int flags in <int>[CodecFlags.compressed, CodecFlags.none]) {
        final Uint8List encoded = codec.encode(
          _minimalAnimationData(flags: flags),
        );
        final Uint8List rawPayload = extractRawVanimPayload(encoded);
        final Map<String, int> sections = measureVanimSections(encoded);

        expect(
          sections.keys,
          unorderedEquals(<String>['header', 'strings', 'endOfStream']),
        );
        expect(sections['header'], greaterThanOrEqualTo(22));
        expect(sections['strings'], greaterThan(0));
        expect(sections['endOfStream'], equals(1));
        expect(_sumPayloadSections(sections), equals(rawPayload.length));
        expect(_sumTrailerSections(sections), equals(0));
        if (flags == CodecFlags.none) {
          expect(
            _sumPayloadSections(sections) + 12,
            equals(encoded.length),
          );
        }
      }
    });

    test('measures rawImageTrailer with both trailer PNG and inline RGBA', () {
      final Uint8List pngBytes = Uint8List.fromList(
        List<int>.generate(400, (int i) => (i * 17 + 3) & 0xFF),
      );
      final Uint8List rgbaBytes = Uint8List.fromList(
        List<int>.generate(16, (int i) => i * 11),
      );
      final Uint8List encoded = codec.encode(
        _minimalAnimationData(
          flags: CodecFlags.compressed,
          images: <ImageAssetData>[
            ImageAssetData(
              format: CodecImageFormat.png,
              width: 16,
              height: 16,
              nameId: 0,
              bytes: pngBytes,
            ),
            ImageAssetData(
              format: CodecImageFormat.rgba8888,
              width: 2,
              height: 2,
              nameId: 0,
              bytes: rgbaBytes,
            ),
          ],
        ),
      );
      final Uint8List rawPayload = extractRawVanimPayload(encoded);
      final Map<String, int> sections = measureVanimSections(encoded);

      expect(sections['images'], greaterThan(rgbaBytes.length));
      expect(sections['imageTrailer'], equals(pngBytes.length));
      expect(sections.containsKey('fontTrailer'), isFalse);
      expect(sections.containsKey('audioTrailer'), isFalse);
      expect(_sumPayloadSections(sections), equals(rawPayload.length));
      expect(
          _sumTrailerSections(sections), equals(_actualTrailerBytes(encoded)));
    });

    test('measures compressedFontTrailer accurately', () {
      final Uint8List fontBytes = Uint8List.fromList(
        List<int>.generate(512, (int i) => (i * 23 + 7) & 0xFF),
      );
      final Uint8List encoded = codec.encode(
        _minimalAnimationData(
          flags: CodecFlags.compressed,
          fonts: <FontAssetData>[
            FontAssetData(nameId: 0, bytes: fontBytes, ascentRatio: 0.8),
          ],
        ),
      );
      final Uint8List rawPayload = extractRawVanimPayload(encoded);
      final Map<String, int> sections = measureVanimSections(encoded);

      expect(sections['fonts'], greaterThan(0));
      expect(sections['fontTrailer'], greaterThan(0));
      expect(sections.containsKey('imageTrailer'), isFalse);
      expect(sections.containsKey('audioTrailer'), isFalse);
      expect(_sumPayloadSections(sections), equals(rawPayload.length));
      expect(
          _sumTrailerSections(sections), equals(_actualTrailerBytes(encoded)));
    });

    test('measures rawAudioTrailer with MP3, WAV, and external audio', () {
      final Uint8List mp3Bytes = Uint8List.fromList(
        List<int>.generate(512, (int i) => (i * 37) & 0xFF),
      );
      final Uint8List wavBytes = Uint8List.fromList(
        List<int>.generate(384, (int i) => (i * 13) & 0xFF),
      );
      final Uint8List encoded = codec.encode(
        _minimalAnimationData(
          flags: CodecFlags.compressed,
          audioAssets: <AudioAssetData>[
            AudioAssetData(
              format: CodecAudioFormat.mp3,
              bytes: mp3Bytes,
              nameId: 0,
              durationMs: 1200,
            ),
            AudioAssetData(
              format: CodecAudioFormat.wav,
              bytes: wavBytes,
              nameId: 0,
              durationMs: 800,
            ),
            const AudioAssetData.external(
              format: CodecAudioFormat.ogg,
              nameId: 0,
              durationMs: 400,
            ),
          ],
        ),
      );
      final Uint8List rawPayload = extractRawVanimPayload(encoded);
      final Map<String, int> sections = measureVanimSections(encoded);

      expect(sections['audioAssets'], greaterThan(0));
      expect(sections['audioTrailer'], greaterThan(mp3Bytes.length));
      expect(sections.containsKey('imageTrailer'), isFalse);
      expect(sections.containsKey('fontTrailer'), isFalse);
      expect(_sumPayloadSections(sections), equals(rawPayload.length));
      expect(
          _sumTrailerSections(sections), equals(_actualTrailerBytes(encoded)));
    });

    test(
        'measures every VANIM section and all trailers across compressed+fp16 '
        'and uncompressed encodings', () {
      const int compressedAllFlags = CodecFlags.compressed |
          CodecFlags.fp16Paths |
          CodecFlags.fp16Keyframes |
          CodecFlags.deltaPaths |
          CodecFlags.deltaFloatLists;
      const List<String> expectedPayloadKeys = <String>[
        'header',
        'strings',
        'images',
        'geometries',
        'shaders',
        'paints',
        'textConfigs',
        'textRuns',
        'fonts',
        'audioAssets',
        'effects',
        'compositions',
        'compositionFlags',
        'floatListPool',
        'skins',
        'animations',
        'stateMachines',
        'viewModels',
        'nestedStateMachines',
        'followPaths',
        'liveConstraints',
        'liveFlexLayouts',
        'audioCues',
        'endOfStream',
      ];

      for (final int flags in <int>[compressedAllFlags, CodecFlags.none]) {
        final Uint8List encoded = codec.encode(
          _buildAllSectionsAnimationData(flags: flags),
        );
        final Uint8List rawPayload = extractRawVanimPayload(encoded);
        final Map<String, int> sections = measureVanimSections(encoded);

        for (final String key in expectedPayloadKeys) {
          expect(sections[key], greaterThan(0), reason: 'Missing $key');
        }
        expect(_sumPayloadSections(sections), equals(rawPayload.length));

        final int trailerLen = _actualTrailerBytes(encoded);
        expect(_sumTrailerSections(sections), equals(trailerLen));
        if ((flags & CodecFlags.compressed) != 0) {
          expect(sections['imageTrailer'], equals(320));
          expect(sections['fontTrailer'], greaterThan(0));
          expect(sections['audioTrailer'], greaterThan(300));
        } else {
          expect(trailerLen, equals(0));
          expect(
            _sumPayloadSections(sections) + 12,
            equals(encoded.length),
          );
        }
      }
    });

    test(
        'measures real gallery assets with images, fonts, audio, skins, and '
        'viewModels', () {
      const VectorAnimationCompiler compiler = VectorAnimationCompiler();
      final Map<String, List<String>> fixtures = <String, List<String>>{
        'dotlottie_v2_image.lottie': <String>[
          'header',
          'images',
          'geometries',
          'compositions',
          'animations',
          'imageTrailer',
        ],
        'rive_mp_glass_battery.riv': <String>[
          'header',
          'fonts',
          'textConfigs',
          'viewModels',
          'liveFlexLayouts',
          'fontTrailer',
        ],
        'rive_mp_jazz_manouche_character.riv': <String>[
          'header',
          'fonts',
          'audioAssets',
          'audioCues',
          'skins',
          'stateMachines',
          'fontTrailer',
          'audioTrailer',
        ],
      };

      for (final MapEntry<String, List<String>> fixture in fixtures.entries) {
        final File sourceFile = File(
          _repoPath('vector_animations/examples/gallery/assets/${fixture.key}'),
        );
        expect(sourceFile.existsSync(), isTrue, reason: sourceFile.path);
        final CompilationResult compiled = compiler.compileBytes(
          sourceFile.readAsBytesSync(),
          filenameHint: sourceFile.path,
          goal: OptimizationGoal.balanced,
        );
        final Uint8List rawPayload = extractRawVanimPayload(compiled.bytes);
        final Map<String, int> sections = measureVanimSections(compiled.bytes);

        for (final String requiredKey in fixture.value) {
          expect(
            sections[requiredKey],
            greaterThan(0),
            reason: '${fixture.key} missing $requiredKey',
          );
        }
        expect(_sumPayloadSections(sections), equals(rawPayload.length));
        expect(
          _sumTrailerSections(sections),
          equals(_actualTrailerBytes(compiled.bytes)),
        );
      }
    });

    test('throws FormatException on malformed VANIM headers and unknown tags',
        () {
      expect(() => measureVanimSections(Uint8List(8)), throwsFormatException);

      // Invalid magic number.
      final Uint8List badMagic = Uint8List(16);
      expect(() => measureVanimSections(badMagic), throwsFormatException);

      // Unknown section tag inside uncompressed payload.
      final Uint8List encoded = codec.encode(
        _minimalAnimationData(flags: CodecFlags.none),
      );
      final Uint8List badTag = Uint8List.fromList(encoded);
      // Overwrite the first section tag (right after the 12-byte outer header
      // and 22-byte payload metadata header) with an invalid tag 0xFE.
      badTag[12 + 22] = 0xFE;
      expect(() => measureVanimSections(badTag), throwsFormatException);
    });
  });

  group('audit_sizes.dart CLI', () {
    late Directory tmpDir;
    late Directory assetsDir;
    late File baselineFile;

    ProcessResult runAuditTool(List<String> args) => Process.runSync(
          Platform.resolvedExecutable,
          <String>['run', 'tool/audit_sizes.dart', ...args],
        );

    setUpAll(() {
      tmpDir = Directory.systemTemp.createTempSync('vanim_audit_sizes_test_');
      assetsDir = Directory('${tmpDir.path}/assets')..createSync();
      baselineFile = File('${tmpDir.path}/baseline.json');

      final File rivSource = File(
        _repoPath('vector_animations/examples/gallery/assets/rive_solo.riv'),
      );
      expect(
        rivSource.existsSync(),
        isTrue,
        reason: 'Expected gallery fixture ${rivSource.path} to exist.',
      );
      rivSource.copySync('${assetsDir.path}/rive_solo.riv');

      final String lottieJson = _minimalLottieJson();
      File('${assetsDir.path}/sample.json').writeAsStringSync(lottieJson);
      File('${assetsDir.path}/sample.tgs').writeAsBytesSync(
        GZipCodec().encode(utf8.encode(lottieJson)),
      );
    });

    tearDownAll(() {
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test(
        'audits only .riv by default and includes .json/.tgs with '
        '--all-formats, --save-baseline, and --baseline', () {
      final ProcessResult defaultRes = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
      ]);
      expect(defaultRes.exitCode, equals(0), reason: '${defaultRes.stderr}');
      final String defaultOut = defaultRes.stdout as String;
      expect(defaultOut, contains('rive_solo.riv'));
      expect(defaultOut, isNot(contains('sample.json')));
      expect(defaultOut, isNot(contains('sample.tgs')));
      expect(defaultOut, contains('TOTAL (1 files'));

      final ProcessResult saveRes = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--all-formats',
        '--save-baseline=${baselineFile.path}',
      ]);
      expect(saveRes.exitCode, equals(0), reason: '${saveRes.stderr}');
      final String saveOut = saveRes.stdout as String;
      expect(saveOut, contains('rive_solo.riv'));
      expect(saveOut, contains('sample.json'));
      expect(saveOut, contains('sample.tgs'));
      expect(saveOut, contains('TOTAL (3 files'));
      expect(saveOut, contains('Saved baseline JSON to ${baselineFile.path}'));
      expect(baselineFile.existsSync(), isTrue);

      final Map<String, dynamic> savedJson =
          jsonDecode(baselineFile.readAsStringSync()) as Map<String, dynamic>;
      expect(
        savedJson.keys,
        containsAll(<String>['rive_solo.riv', 'sample.json', 'sample.tgs']),
      );
      for (final String key in <String>[
        'rive_solo.riv',
        'sample.json',
        'sample.tgs',
      ]) {
        final Map<String, dynamic> entry =
            savedJson[key] as Map<String, dynamic>;
        expect(entry['source'], isA<int>());
        expect(entry['balanced'], isA<int>());
        expect(entry['size'], isA<int>());
        expect(entry['speed'], isA<int>());
        expect(entry['rawUncompressed'], isA<int>());
        final Map<String, int> sections =
            (entry['sections'] as Map<String, dynamic>).map(
          (String k, dynamic v) => MapEntry<String, int>(k, v as int),
        );
        expect(sections['header'], greaterThan(0));
        expect(sections['compositions'], greaterThan(0));
        expect(sections['endOfStream'], equals(1));
        expect(
          _sumPayloadSections(sections),
          equals(entry['rawUncompressed']),
        );
      }

      final ProcessResult diffRes = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--all-formats',
        '--baseline=${baselineFile.path}',
      ]);
      expect(diffRes.exitCode, equals(0), reason: '${diffRes.stderr}');
      final String diffOut = diffRes.stdout as String;
      expect(diffOut, contains('Δ Bal'));
      expect(diffOut, contains('rive_solo.riv'));
      expect(diffOut, contains('sample.json'));
      expect(diffOut, contains('sample.tgs'));
      expect(diffOut, contains('TOTAL (3 files'));
    });

    test('returns exit code 66 when assets directory or baseline is missing',
        () {
      final ProcessResult missingDir = runAuditTool(<String>[
        '--assets-dir=${tmpDir.path}/does_not_exist',
      ]);
      expect(missingDir.exitCode, equals(66));
      expect(missingDir.stderr as String, contains('Assets directory'));

      final ProcessResult missingBaseline = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--baseline=${tmpDir.path}/missing_baseline.json',
      ]);
      expect(missingBaseline.exitCode, equals(66));
      expect(missingBaseline.stderr as String, contains('Baseline file'));
    });

    test('passes --max-regression-pct when matching, shrinking, or tiny growth',
        () {
      // Exact baseline match passes.
      final ProcessResult exactRes = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--all-formats',
        '--baseline=${baselineFile.path}',
        '--max-regression-pct=5',
      ]);
      expect(exactRes.exitCode, equals(0), reason: '${exactRes.stderr}');

      // Shrinking assets and a tiny asset growing by < min-regression-bytes
      // both pass.
      final Map<String, dynamic> baselineJson =
          jsonDecode(baselineFile.readAsStringSync()) as Map<String, dynamic>;
      final Map<String, dynamic> relaxedBaseline =
          jsonDecode(jsonEncode(baselineJson)) as Map<String, dynamic>;
      final Map<String, dynamic> rivEntry =
          relaxedBaseline['rive_solo.riv'] as Map<String, dynamic>;
      rivEntry['balanced'] = (rivEntry['balanced'] as int) + 4096;
      final Map<String, dynamic> sampleEntry =
          relaxedBaseline['sample.json'] as Map<String, dynamic>;
      final int currentSampleBytes = sampleEntry['balanced'] as int;
      // Pretend sample.json grew by > 50% in percentage, yet < 2048 bytes.
      sampleEntry['balanced'] = currentSampleBytes > 10 ? 10 : 1;

      final File relaxedFile = File('${tmpDir.path}/relaxed_baseline.json')
        ..writeAsStringSync(jsonEncode(relaxedBaseline));

      final ProcessResult relaxedRes = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--all-formats',
        '--baseline=${relaxedFile.path}',
        '--max-regression-pct=5',
      ]);
      expect(relaxedRes.exitCode, equals(0), reason: '${relaxedRes.stderr}');
    });

    test(
        'fails with exit code 1 when an individual asset or corpus total '
        'exceeds --max-regression-pct', () {
      final Map<String, dynamic> baselineJson =
          jsonDecode(baselineFile.readAsStringSync()) as Map<String, dynamic>;

      // Case 1: Individual asset exceeds BOTH >5% and >min-regression-bytes,
      // while total corpus size stays below baseline (by inflating another).
      final Map<String, dynamic> perAssetBaseline =
          jsonDecode(jsonEncode(baselineJson)) as Map<String, dynamic>;
      final Map<String, dynamic> rivEntry =
          perAssetBaseline['rive_solo.riv'] as Map<String, dynamic>;
      final int rivActual = rivEntry['balanced'] as int;
      rivEntry['balanced'] = rivActual - 3000;
      final Map<String, dynamic> tgsEntry =
          perAssetBaseline['sample.tgs'] as Map<String, dynamic>;
      tgsEntry['balanced'] = (tgsEntry['balanced'] as int) + 10000;

      final File perAssetFile = File('${tmpDir.path}/per_asset_baseline.json')
        ..writeAsStringSync(jsonEncode(perAssetBaseline));

      final ProcessResult perAssetRes = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--all-formats',
        '--baseline=${perAssetFile.path}',
        '--max-regression-pct=5',
        '--min-regression-bytes=2048',
      ]);
      expect(perAssetRes.exitCode, equals(1));
      final String perAssetErr = perAssetRes.stderr as String;
      expect(perAssetErr, contains('Size regression gate failed'));
      expect(perAssetErr, contains('rive_solo.riv'));
      expect(perAssetErr, isNot(contains('TOTAL')));

      // Case 2: Total corpus exceeds >5% even when --min-regression-bytes
      // is larger than any individual asset's delta.
      final Map<String, dynamic> totalBaseline =
          jsonDecode(jsonEncode(baselineJson)) as Map<String, dynamic>;
      for (final String key in totalBaseline.keys) {
        final Map<String, dynamic> entry =
            totalBaseline[key] as Map<String, dynamic>;
        entry['balanced'] = ((entry['balanced'] as int) * 0.8).floor();
      }
      final File totalFile = File('${tmpDir.path}/total_baseline.json')
        ..writeAsStringSync(jsonEncode(totalBaseline));

      final ProcessResult totalRes = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--all-formats',
        '--baseline=${totalFile.path}',
        '--max-regression-pct=5',
        '--min-regression-bytes=10000000',
      ]);
      expect(totalRes.exitCode, equals(1));
      final String totalErr = totalRes.stderr as String;
      expect(totalErr, contains('Size regression gate failed'));
      expect(totalErr, contains('TOTAL:'));
    });

    test('returns exit code 64 for invalid regression gate CLI options', () {
      final ProcessResult negPct = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--baseline=${baselineFile.path}',
        '--max-regression-pct=-1',
      ]);
      expect(negPct.exitCode, equals(64));
      expect(negPct.stderr as String, contains('--max-regression-pct'));

      final ProcessResult badPct = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--baseline=${baselineFile.path}',
        '--max-regression-pct=abc',
      ]);
      expect(badPct.exitCode, equals(64));
      expect(badPct.stderr as String, contains('--max-regression-pct'));

      final ProcessResult negBytes = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--baseline=${baselineFile.path}',
        '--max-regression-pct=5',
        '--min-regression-bytes=-5',
      ]);
      expect(negBytes.exitCode, equals(64));
      expect(negBytes.stderr as String, contains('--min-regression-bytes'));

      final ProcessResult noBaseline = runAuditTool(<String>[
        '--assets-dir=${assetsDir.path}',
        '--max-regression-pct=5',
      ]);
      expect(noBaseline.exitCode, equals(64));
      expect(noBaseline.stderr as String, contains('--baseline'));
    });
  });

  group('evaluateSizeRegressions', () {
    Map<String, dynamic> makeReport(Map<String, int> sizes) =>
        sizes.map((String k, int v) => MapEntry<String, dynamic>(
              k,
              <String, dynamic>{'balanced': v},
            ));

    test('passes when matched assets are equal, smaller, or within thresholds',
        () {
      final Map<String, dynamic> baseline = makeReport(<String, int>{
        'a.riv': 100000,
        'tiny.svg': 300,
      });
      final Map<String, dynamic> current = makeReport(<String, int>{
        'a.riv': 99000,
        // +500% growth on a tiny icon, but only +1500B (<= 2048B) and total
        // only grew +500B (+0.5% <= 5%).
        'tiny.svg': 1800,
        // Unmatched new asset should not affect matched baseline total.
        'brand_new.riv': 500000,
      });

      final List<SizeRegression> regressions = evaluateSizeRegressions(
        current,
        baseline,
        maxRegressionPct: 5.0,
      );
      expect(regressions, isEmpty);
    });

    test('reports individual asset regression when both pct and bytes exceed',
        () {
      final Map<String, dynamic> baseline = makeReport(<String, int>{
        'big.riv': 200000,
        'regressed.riv': 10000,
      });
      final Map<String, dynamic> current = makeReport(<String, int>{
        'big.riv': 195000,
        'regressed.riv': 13000, // +3000B (> 2048B) and +30% (> 5%)
      });

      final List<SizeRegression> regressions = evaluateSizeRegressions(
        current,
        baseline,
        maxRegressionPct: 5.0,
        minRegressionBytes: 2048,
      );
      expect(regressions, hasLength(1));
      expect(regressions.single.assetName, equals('regressed.riv'));
      expect(regressions.single.deltaBytes, equals(3000));
      expect(regressions.single.deltaPct, closeTo(30.0, 1e-6));
      expect(
        regressions.single.formatDiagnostic(),
        contains('regressed.riv: 10000 B -> 13000 B (+3000 B, +30.00%)'),
      );
    });

    test('reports TOTAL regression when matched corpus total exceeds threshold',
        () {
      final Map<String, dynamic> baseline = makeReport(<String, int>{
        'a.svg': 5000,
        'b.svg': 5000,
      });
      final Map<String, dynamic> current = makeReport(<String, int>{
        // Each grows by 400B (<= 2048B), so neither trips per-asset gate,
        // but total grows +800B / 10000B = +8% (> 5%).
        'a.svg': 5400,
        'b.svg': 5400,
      });

      final List<SizeRegression> regressions = evaluateSizeRegressions(
        current,
        baseline,
        maxRegressionPct: 5.0,
        minRegressionBytes: 2048,
      );
      expect(regressions, hasLength(1));
      expect(regressions.single.assetName, equals('TOTAL'));
      expect(regressions.single.baselineBytes, equals(10000));
      expect(regressions.single.currentBytes, equals(10800));
      expect(regressions.single.deltaBytes, equals(800));
      expect(regressions.single.deltaPct, closeTo(8.0, 1e-6));
    });
  });
}
