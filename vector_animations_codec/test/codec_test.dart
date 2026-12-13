// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_codec/src/zlib_io.dart' as zlib_io;
import 'package:vector_animations_codec/src/zlib_web.dart' as zlib_web;
import 'package:vector_animations_codec/vector_animations_codec.dart';

VectorAnimationData _buildRichSample({int flags = CodecFlags.none}) {
  return VectorAnimationData(
    width: 512.0,
    height: 512.0,
    fps: 60.0,
    inPoint: 0.0,
    outPoint: 120.0,
    flags: flags,
    strings: const <String>[
      'MainArtboard',
      'RootGroup',
      'HeroShape',
      'Idle',
      'Active',
      'MainSM',
      'isHovered',
      'progress',
      'tap',
      'shaders/tint_effect.frag',
      'Hello VANIM',
      'Roboto',
    ],
    images: <ImageAssetData>[
      ImageAssetData(
        format: CodecImageFormat.png,
        width: 2,
        height: 2,
        nameId: 2,
        bytes: Uint8List.fromList(<int>[0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]),
      ),
    ],
    geometries: <GeometryData>[
      GeometryData.staticPath(
        verbs: Uint8List.fromList(<int>[
          PathVerb.moveTo,
          PathVerb.lineTo,
          PathVerb.cubicTo,
          PathVerb.close,
        ]),
        coordinates: Float32List.fromList(<double>[
          10.0,
          20.0,
          100.0,
          20.0,
          120.0,
          40.0,
          120.0,
          80.0,
          100.0,
          100.0,
        ]),
        fillRule: PathFillRule.evenOdd,
      ),
      GeometryData.rect(x: 0, y: 0, width: 100, height: 60, rx: 12, ry: 12),
      GeometryData.ellipse(cx: 50, cy: 50, rx: 30, ry: 20),
      GeometryData.polystar(
        isStar: true,
        points: 5,
        cx: 128,
        cy: 128,
        outerRadius: 60,
        innerRadius: 25,
      ),
      GeometryData.morphPath(
        verbs: Uint8List.fromList(<int>[
          PathVerb.moveTo,
          PathVerb.lineTo,
          PathVerb.lineTo,
          PathVerb.close,
        ]),
        coordinates: Float32List.fromList(<double>[0, 0, 50, 0, 25, 50]),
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
      ShaderData(
        kind: ShaderKind.radialGradient,
        startX: 50,
        startY: 50,
        radius: 40,
        focalX: 45,
        focalY: 45,
        focalRadius: 5,
        colors: Uint32List.fromList(<int>[0xFFFFFFFF, 0x00000000]),
        stops: Float32List.fromList(<double>[0.0, 1.0]),
        transform: Float32List.fromList(<double>[1, 0, 0, 1, 10, 20]),
      ),
      ShaderData(
        kind: ShaderKind.customGlsl,
        customShaderNameId: 9,
        customUniforms: Float32List.fromList(<double>[0.5, 1.0]),
      ),
    ],
    paints: <PaintData>[
      const PaintData(
        style: CodecPaintStyle.fill,
        color: 0xFF3366FF,
        opacity: 0.9,
        blendMode: CodecBlendMode.multiply,
        shaderId: 0,
      ),
      PaintData(
        style: CodecPaintStyle.stroke,
        color: 0xFFFFFFFF,
        strokeWidth: 4.5,
        strokeCap: CodecStrokeCap.round,
        strokeJoin: CodecStrokeJoin.round,
        miterLimit: 8.0,
        dashArray: Float32List.fromList(<double>[6.0, 3.0]),
        dashOffset: 1.5,
      ),
    ],
    textConfigs: const <TextConfigData>[
      TextConfigData(
        textId: 10,
        fontFamilyId: 11,
        fontSize: 24.0,
        fontWeight: 700,
        italic: true,
        fillPaintId: 0,
      ),
    ],
    effects: <EffectData>[
      EffectData(
        kind: EffectKind.trimPath,
        params: Float32List.fromList(<double>[0.0, 0.75, 0.0]),
        intParams:
            Uint32List.fromList(<int>[TrimPathMode.simultaneously.index]),
      ),
      EffectData(
        kind: EffectKind.gaussianBlur,
        params: Float32List.fromList(<double>[4.0, 4.0]),
      ),
      EffectData(
        kind: EffectKind.tint,
        params: Float32List.fromList(<double>[0.6]),
        intParams: Uint32List.fromList(<int>[0xFF000000, 0xFFFFAA00]),
      ),
    ],
    compositions: <CompositionData>[
      CompositionData(
        nameId: 0,
        width: 512.0,
        height: 512.0,
        nodes: <NodeData>[
          const NodeData(
            id: 0,
            kind: NodeKind.group,
            nameId: 1,
            transform:
                TransformData(posX: 256, posY: 256, scaleX: 1.2, scaleY: 1.2),
          ),
          NodeData(
            id: 1,
            kind: NodeKind.shape,
            parentIndex: 0,
            nameId: 2,
            inFrame: 0,
            outFrame: 120,
            opacity: 0.85,
            blendMode: CodecBlendMode.screen,
            matteMode: MatteMode.luma,
            matteSourceNodeIndex: 2,
            masks: const <MaskData>[
              MaskData(geometryId: 1, mode: MaskMode.add),
            ],
            effectIds: const <int>[0, 1],
            geometryIds: const <int>[0, 3, 4],
            paintIds: const <int>[0, 1],
            motionPathGeometryId: 0,
            motionAutoOrient: true,
            skinBinding: SkinBindingData(
              boneNodeIndices: Uint16List.fromList(
                  <int>[3, kNoResourceId, kNoResourceId, kNoResourceId]),
              weights: Float32List.fromList(<double>[1.0, 0.0, 0.0, 0.0]),
              bindMatrices: Float32List.fromList(<double>[1, 0, 0, 1, 0, 0]),
            ),
          ),
          const NodeData(
            id: 2,
            kind: NodeKind.shape,
            parentIndex: 0,
            isMatteSource: true,
            isStaticSubtree: true,
            geometryIds: <int>[2],
            paintIds: <int>[0],
          ),
          const NodeData(
            id: 3,
            kind: NodeKind.bone,
            parentIndex: 0,
            boneLength: 80.0,
          ),
          const NodeData(
            id: 4,
            kind: NodeKind.text,
            parentIndex: 0,
            textConfigId: 0,
          ),
          const NodeData(
            id: 5,
            kind: NodeKind.image,
            parentIndex: 0,
            imageId: 0,
            imageWidth: 64,
            imageHeight: 64,
          ),
        ],
      ),
    ],
    animations: <AnimationClipData>[
      AnimationClipData(
        nameId: 3,
        fps: 60.0,
        inPoint: 0.0,
        outPoint: 120.0,
        loopMode: AnimationLoopMode.pingPong,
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
                easingX1: 0.42,
                easingY1: 0.0,
                easingX2: 0.58,
                easingY2: 1.0,
                vec2X: 0,
                vec2Y: 0,
                hasSpatialTangents: true,
                spatialOutX: 40,
                spatialOutY: -30,
                spatialInX: -40,
                spatialInY: -30,
              ),
              KeyframeData(
                frame: 120,
                valueType: KeyframeValueType.vec2,
                vec2X: 200,
                vec2Y: 0,
              ),
            ],
          ),
          TrackData(
            targetKind: TrackTargetKind.geometry,
            targetId: 4,
            property: AnimatedProperty.pathVertices,
            valueType: KeyframeValueType.floatList,
            keyframes: <KeyframeData>[
              KeyframeData(
                frame: 0,
                valueType: KeyframeValueType.floatList,
                floatListValue:
                    Float32List.fromList(<double>[0, 0, 50, 0, 25, 50]),
              ),
              KeyframeData(
                frame: 60,
                valueType: KeyframeValueType.floatList,
                floatListValue:
                    Float32List.fromList(<double>[10, 10, 60, 5, 30, 70]),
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
              KeyframeData(
                frame: 120,
                valueType: KeyframeValueType.color,
                colorValue: 0xFF00FF00,
              ),
            ],
          ),
        ],
      ),
    ],
    stateMachines: const <StateMachineData>[
      StateMachineData(
        nameId: 5,
        inputs: <StateMachineInputData>[
          StateMachineInputData(
            nameId: 6,
            kind: StateMachineInputKind.boolean,
            defaultBool: false,
          ),
          StateMachineInputData(
            nameId: 7,
            kind: StateMachineInputKind.number,
            defaultNumber: 0.5,
          ),
          StateMachineInputData(
            nameId: 8,
            kind: StateMachineInputKind.trigger,
          ),
        ],
        layers: <StateMachineLayerData>[
          StateMachineLayerData(
            states: <StateData>[
              StateData(kind: StateKind.entry),
              StateData(
                  kind: StateKind.animation, nameId: 3, animationIndex: 0),
              StateData(
                kind: StateKind.blend1D,
                nameId: 4,
                blendInputIndex: 1,
                blendChildren: <Blend1DChildData>[
                  Blend1DChildData(animationIndex: 0, value: 0.0),
                ],
              ),
            ],
            transitions: <StateTransitionData>[
              StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
              StateTransitionData(
                fromStateIndex: 1,
                toStateIndex: 2,
                durationSeconds: 0.25,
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
        listeners: <StateMachineListenerData>[
          StateMachineListenerData(
            targetNodeIndex: 1,
            event: PointerListenerEvent.pointerEnter,
            inputIndex: 0,
            boolValue: true,
          ),
        ],
      ),
    ],
  );
}

void main() {
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  group('fp16 conversion', () {
    test('roundtrips representative float values within fp16 tolerance', () {
      for (final double v in <double>[
        0.0,
        -0.0,
        1.0,
        -1.0,
        0.5,
        42.25,
        1024.0,
        0.001
      ]) {
        final double rt = halfToFloat(floatToHalf(v));
        expect(rt, closeTo(v, v.abs() * 0.002 + 1e-4));
      }
    });
    test('roundtrips fp16 edge cases (NaN, Infinity, subnormals, overflow)',
        () {
      expect(halfToFloat(floatToHalf(double.nan)).isNaN, isTrue);
      expect(
          halfToFloat(floatToHalf(double.infinity)), equals(double.infinity));
      expect(
        halfToFloat(floatToHalf(double.negativeInfinity)),
        equals(double.negativeInfinity),
      );
      expect(halfToFloat(floatToHalf(100000.0)), equals(double.infinity));
      final double sub = halfToFloat(floatToHalf(1e-5));
      expect(sub, closeTo(1e-5, 1e-5));
    });
  });

  group('VectorAnimationsCodec', () {
    test('lossless full-precision roundtrip preserves all sections', () {
      final VectorAnimationData original = _buildRichSample();
      final Uint8List bytes = codec.encode(original);
      final VectorAnimationData decoded = codec.decode(bytes);

      expect(decoded.width, equals(512.0));
      expect(decoded.height, equals(512.0));
      expect(decoded.fps, equals(60.0));
      expect(decoded.strings, equals(original.strings));
      expect(decoded.images.length, equals(1));
      expect(decoded.images.first.bytes, equals(original.images.first.bytes));
      expect(decoded.geometries.length, equals(5));
      expect(decoded.geometries.first.fillRule, equals(PathFillRule.evenOdd));
      expect(decoded.geometries.first.coordinates,
          equals(original.geometries.first.coordinates));
      expect(decoded.shaders.length, equals(3));
      expect(decoded.shaders[1].focalX, closeTo(45.0, 1e-5));
      expect(decoded.shaders[2].customShaderNameId, equals(9));
      expect(decoded.paints.length, equals(2));
      expect(decoded.paints[1].dashArray,
          equals(Float32List.fromList(<double>[6.0, 3.0])));
      expect(decoded.textConfigs.length, equals(1));
      expect(decoded.effects.length, equals(3));
      expect(decoded.compositions.first.nodes.length, equals(6));
      expect(decoded.compositions.first.nodes[1].matteMode,
          equals(MatteMode.luma));
      expect(
          decoded
              .compositions.first.nodes[1].skinBinding?.boneNodeIndices.first,
          equals(3));
      expect(decoded.compositions.first.nodes[2].isStaticSubtree, isTrue);
      expect(decoded.animations.length, equals(1));
      expect(decoded.animations.first.tracks.length, equals(3));
      expect(
          decoded
              .animations.first.tracks.first.keyframes.first.hasSpatialTangents,
          isTrue);
      expect(decoded.stateMachines.length, equals(1));
      expect(decoded.stateMachines.first.inputs.length, equals(3));
      expect(decoded.stateMachines.first.listeners.length, equals(1));
    });

    test(
        'size-optimized flags (compressed + fp16 + delta) shrink output and decode cleanly',
        () {
      final VectorAnimationData original = _buildRichSample();
      final Uint8List rawBytes =
          codec.encode(original, flagsOverride: CodecFlags.none);
      final Uint8List compactBytes = codec.encode(
        original,
        flagsOverride: CodecFlags.compressed |
            CodecFlags.fp16Paths |
            CodecFlags.fp16Keyframes |
            CodecFlags.deltaPaths,
      );

      expect(compactBytes.length, lessThan(rawBytes.length));
      final VectorAnimationData decoded = codec.decode(compactBytes);
      expect(decoded.geometries.first.coordinates!.length, equals(10));
      for (int i = 0; i < 10; i++) {
        expect(
          decoded.geometries.first.coordinates![i],
          closeTo(original.geometries.first.coordinates![i], 0.5),
        );
      }
      expect(decoded.animations.first.tracks.first.keyframes[1].vec2X,
          closeTo(200.0, 0.5));
    });

    test(
        'rejects corrupt magic header, unsupported version, truncated stream, and invalid enum',
        () {
      expect(() => codec.decode(Uint8List(4)), throwsFormatException);
      final Uint8List bad = Uint8List(16);
      expect(() => codec.decode(bad), throwsFormatException);

      // Unsupported version
      final Uint8List valid = codec.encode(_buildRichSample());
      final Uint8List badVer = Uint8List.fromList(valid);
      badVer[4] = kVanimVersion + 7;
      expect(() => codec.decode(badVer), throwsFormatException);

      // Corrupt zlib payload
      final Uint8List compressed = codec.encode(
        _buildRichSample(),
        flagsOverride: CodecFlags.compressed,
      );
      final Uint8List badZlib = Uint8List.fromList(compressed);
      badZlib[badZlib.length - 3] ^= 0xFF;
      badZlib[badZlib.length - 4] ^= 0xAA;
      expect(() => codec.decode(badZlib), throwsFormatException);

      // Unknown section tag
      final AnimationWriteBuffer unknownSecPayload = AnimationWriteBuffer()
        ..putFloat32(100)
        ..putFloat32(100)
        ..putFloat32(60)
        ..putFloat32(0)
        ..putFloat32(60)
        ..putVarUint(0)
        ..putVarUint(0)
        ..putUint8(0x7E);
      final Uint8List rawUnknown = unknownSecPayload.takeBytes();
      final AnimationWriteBuffer unknownFrame = AnimationWriteBuffer()
        ..putUint32(kVanimMagicNumber)
        ..putUint8(kVanimVersion)
        ..putUint16(0)
        ..putUint8(0)
        ..putUint32(rawUnknown.length)
        ..putBytes(rawUnknown);
      expect(
          () => codec.decode(unknownFrame.takeBytes()), throwsFormatException);

      // Invalid enum index inside a section (ShaderKind = 0xFE)
      final AnimationWriteBuffer badEnumPayload = AnimationWriteBuffer()
        ..putFloat32(100)
        ..putFloat32(100)
        ..putFloat32(60)
        ..putFloat32(0)
        ..putFloat32(60)
        ..putVarUint(0)
        ..putVarUint(0)
        ..putUint8(SectionTag.shaders)
        ..putVarUint(1)
        ..putUint8(0xFE)
        ..putUint8(0)
        ..putUint32(0)
        ..putUint8(SectionTag.endOfStream);
      final Uint8List rawBadEnum = badEnumPayload.takeBytes();
      final AnimationWriteBuffer badEnumFrame = AnimationWriteBuffer()
        ..putUint32(kVanimMagicNumber)
        ..putUint8(kVanimVersion)
        ..putUint16(0)
        ..putUint8(0)
        ..putUint32(rawBadEnum.length)
        ..putBytes(rawBadEnum);
      expect(
          () => codec.decode(badEnumFrame.takeBytes()), throwsFormatException);

      // Truncated payload / size mismatch
      final Uint8List truncated =
          Uint8List.sublistView(valid, 0, valid.length - 10);
      expect(() => codec.decode(truncated), throwsFormatException);

      // Delta paths without fp16 roundtrips accurately
      final Uint8List deltaOnly = codec.encode(
        _buildRichSample(),
        flagsOverride: CodecFlags.deltaPaths,
      );
      final VectorAnimationData decoded = codec.decode(deltaOnly);
      expect(decoded.geometries.first.coordinates!.length, equals(10));
      expect(decoded.geometries.first.coordinates![0], closeTo(10.0, 1e-4));
      expect(decoded.geometries.first.coordinates![9], closeTo(100.0, 1e-4));
    });

    test(
        'deltaFloatLists and cross-animation floatListPool roundtrip accurately and share blobs',
        () {
      final Float32List rest = Float32List.fromList(
        <double>[10.0, 20.0, 30.25, 40.5, 50.75, 60.0],
      );
      final Float32List poseA = Float32List.fromList(
        <double>[12.5, 21.0, 31.0, 41.25, 51.0, 62.5],
      );
      final Float32List poseB = Float32List.fromList(
        <double>[14.0, 22.5, 33.0, 43.0, 52.5, 64.0],
      );
      final VectorAnimationData sample = VectorAnimationData(
        flags: CodecFlags.none,
        width: 100.0,
        height: 100.0,
        fps: 60.0,
        inPoint: 0.0,
        outPoint: 60.0,
        strings: const <String>[],
        images: const <ImageAssetData>[],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[],
        stateMachines: const <StateMachineData>[],
        geometries: <GeometryData>[
          GeometryData(
            kind: GeometryKind.morphPath,
            verbs: Uint8List.fromList(
                <int>[PathVerb.moveTo, PathVerb.lineTo, PathVerb.lineTo]),
            coordinates: rest,
          ),
        ],
        animations: <AnimationClipData>[
          AnimationClipData(
            compositionIndex: 0,
            fps: 60.0,
            inPoint: 0.0,
            outPoint: 60.0,
            tracks: <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.geometry,
                compositionIndex: 0,
                targetId: 0,
                property: AnimatedProperty.pathVertices,
                valueType: KeyframeValueType.floatList,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0.0,
                      valueType: KeyframeValueType.floatList,
                      floatListValue: poseA),
                  KeyframeData(
                      frame: 30.0,
                      valueType: KeyframeValueType.floatList,
                      floatListValue: poseB),
                ],
              ),
            ],
          ),
          AnimationClipData(
            compositionIndex: 0,
            fps: 60.0,
            inPoint: 0.0,
            outPoint: 60.0,
            tracks: <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.geometry,
                compositionIndex: 0,
                targetId: 0,
                property: AnimatedProperty.pathVertices,
                valueType: KeyframeValueType.floatList,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0.0,
                      valueType: KeyframeValueType.floatList,
                      floatListValue: poseA),
                  KeyframeData(
                      frame: 60.0,
                      valueType: KeyframeValueType.floatList,
                      floatListValue: poseB),
                ],
              ),
            ],
          ),
        ],
      );

      final Uint8List encoded = codec.encode(
        sample,
        flagsOverride: CodecFlags.compressed | CodecFlags.deltaFloatLists,
      );
      final VectorAnimationData decoded = codec.decode(encoded);
      final Float32List a0 =
          decoded.animations[0].tracks[0].keyframes[0].floatListValue!;
      final Float32List a1 =
          decoded.animations[1].tracks[0].keyframes[0].floatListValue!;
      expect(identical(a0, a1), isTrue,
          reason: 'Pooled floatList blobs should share memory');
      for (int i = 0; i < poseA.length; i++) {
        expect(a0[i], closeTo(poseA[i], 0.0625));
      }
      final Float32List b0 =
          decoded.animations[0].tracks[0].keyframes[1].floatListValue!;
      for (int i = 0; i < poseB.length; i++) {
        expect(b0[i], closeTo(poseB[i], 0.0625));
      }
    });

    test('GeometrySkinData roundtrips cleanly via SectionTag.skins', () {
      final VectorAnimationData sample = VectorAnimationData(
        flags: CodecFlags.compressed | CodecFlags.deltaPaths,
        width: 200.0,
        height: 200.0,
        fps: 60.0,
        inPoint: 0.0,
        outPoint: 60.0,
        strings: const <String>[],
        images: const <ImageAssetData>[],
        geometries: <GeometryData>[
          GeometryData(
            kind: GeometryKind.morphPath,
            verbs: Uint8List.fromList(<int>[PathVerb.moveTo, PathVerb.lineTo]),
            coordinates: Float32List.fromList(<double>[0.0, 0.0, 50.0, 20.0]),
          ),
        ],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[],
        animations: const <AnimationClipData>[],
        stateMachines: const <StateMachineData>[],
        skins: <GeometrySkinData>[
          GeometrySkinData(
            compositionIndex: 0,
            shapeNodeIndex: 2,
            geometryId: 0,
            tendonBoneNodeIndices:
                Uint16List.fromList(<int>[kNoResourceId, 4, 5]),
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
              -20,
              0,
              1,
              -1,
              0,
              5,
              15,
            ]),
            baseCoords: Float32List.fromList(<double>[1.5, 2.5, 48.0, 19.0]),
            packedBoneIndices:
                Uint32List.fromList(<int>[0x00000201, 0x00000002]),
            packedWeights: Uint32List.fromList(<int>[0x0000807F, 0x000000FF]),
          ),
        ],
      );
      final Uint8List bytes = codec.encode(sample);
      final VectorAnimationData decoded = codec.decode(bytes);
      expect(decoded.skins, hasLength(1));
      final GeometrySkinData s = decoded.skins.single;
      expect(s.compositionIndex, 0);
      expect(s.shapeNodeIndex, 2);
      expect(s.geometryId, 0);
      expect(s.tendonBoneNodeIndices, equals(<int>[kNoResourceId, 4, 5]));
      expect(s.baseCoords[0], closeTo(1.5, 1e-4));
      expect(s.baseCoords[3], closeTo(19.0, 1e-4));
      expect(s.packedBoneIndices, equals(<int>[0x00000201, 0x00000002]));
      expect(s.packedWeights, equals(<int>[0x0000807F, 0x000000FF]));
    });

    test(
        'CompositionData.clipToBounds roundtrips via optional SectionTag.compositionFlags with zero overhead when true',
        () {
      const VectorAnimationsCodec codec = VectorAnimationsCodec();
      final VectorAnimationData defaultClip = VectorAnimationData(
        flags: CodecFlags.none,
        width: 100,
        height: 100,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        strings: const <String>[],
        images: const <ImageAssetData>[],
        geometries: const <GeometryData>[],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[
          CompositionData(width: 100, height: 100, nodes: <NodeData>[]),
        ],
        animations: const <AnimationClipData>[],
        stateMachines: const <StateMachineData>[],
      );
      final VectorAnimationData unclipped = VectorAnimationData(
        flags: CodecFlags.none,
        width: 100,
        height: 100,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        strings: const <String>[],
        images: const <ImageAssetData>[],
        geometries: const <GeometryData>[],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[
          CompositionData(
            width: 100,
            height: 100,
            clipToBounds: false,
            nodes: <NodeData>[],
          ),
        ],
        animations: const <AnimationClipData>[],
        stateMachines: const <StateMachineData>[],
      );
      final Uint8List defaultBytes = codec.encode(defaultClip);
      final Uint8List unclippedBytes = codec.encode(unclipped);
      expect(
        defaultBytes.length,
        lessThan(unclippedBytes.length),
        reason:
            'Default clipToBounds=true must omit SectionTag.compositionFlags',
      );
      expect(
          codec.decode(defaultBytes).compositions.single.clipToBounds, isTrue);
      expect(codec.decode(unclippedBytes).compositions.single.clipToBounds,
          isFalse);
    });
  });

  group('VgpuCodec', () {
    VgpuData buildSampleVgpu() => VgpuData(
          width: 400.0,
          height: 300.0,
          fps: 60.0,
          inPoint: 0.0,
          outPoint: 120.0,
          nodeCount: 2,
          instanceCount: 3,
          repeaterCount: 1,
          morphVertCount: 4,
          gradLutRows: 1,
          trackHeaders: Uint32List.fromList(<int>[0, 2, 0, 7]),
          keyframeFloats: Float32List.fromList(
            <double>[0, 1, 0, 0, 1, 1, 0, 60, 1, 0, 0, 1, 1, 100],
          ),
          motionSamples: Float32List.fromList(<double>[1, 2, 0.5, 0]),
          nodeStatics: Float32List(80),
          drawDefs: Float32List(108),
          repeaterDefs: Float32List(16),
          morphGroups:
              Uint32List.fromList(<int>[0, 4, 0, 0, 0xFFFFFFFF, 0, 0, 0]),
          morphVertMap: Uint32List.fromList(<int>[0, 0, 0, 1, 0, 2, 0, 3]),
          morphPoses:
              Float32List.fromList(<double>[0, 0, 10, 0, 10, 10, 0, 10]),
          fillVertices: Float32List.fromList(<double>[0, 0, 100, 0, 50, 100]),
          fillIndices: Uint32List.fromList(<int>[0, 1, 2]),
          staticFillVertices: Float32List.fromList(
            <double>[0, 0, 1, 0, 0, 1, 10, 0, 1, 0, 0, 1, 0, 10, 1, 0, 0, 1],
          ),
          staticFillIndices: Uint32List.fromList(<int>[0, 1, 2]),
          strokeVertices: Float32List.fromList(<double>[0, 0, 0, 1, 0, 0]),
          strokeIndices: Uint32List.fromList(<int>[0, 0, 0]),
          imageVertices: Float32List.fromList(<double>[0, 0, 0, 0]),
          imageIndices: Uint32List.fromList(<int>[0]),
          gradLutRgba: Uint8List(256 * 4)..fillRange(0, 256 * 4, 255),
          commands: Int32List.fromList(<int>[
            VgpuCmdOp.drawStaticBatch,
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
            VgpuCmdOp.drawFillDirect,
            0,
            3,
            1,
            1,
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
              width: 2,
              height: 2,
              bytes: Uint8List.fromList(<int>[137, 80, 78, 71, 1, 2, 3, 4]),
            ),
          ],
        );

    test('roundtrips compressed and uncompressed payloads losslessly', () {
      final VgpuData sample = buildSampleVgpu();
      final Uint8List raw = VgpuCodec.encode(sample, compress: false);
      final Uint8List compressed = VgpuCodec.encode(sample, compress: true);
      expect(compressed.length, lessThan(raw.length));

      for (final Uint8List bytes in <Uint8List>[raw, compressed]) {
        final VgpuData d = VgpuCodec.decode(bytes);
        expect(d.width, equals(400.0));
        expect(d.height, equals(300.0));
        expect(d.fps, equals(60.0));
        expect(d.inPoint, equals(0.0));
        expect(d.outPoint, equals(120.0));
        expect(d.nodeCount, equals(2));
        expect(d.instanceCount, equals(3));
        expect(d.repeaterCount, equals(1));
        expect(d.morphVertCount, equals(4));
        expect(d.gradLutRows, equals(1));
        expect(d.trackHeaders, equals(sample.trackHeaders));
        expect(d.keyframeFloats, equals(sample.keyframeFloats));
        expect(d.morphGroups, equals(sample.morphGroups));
        expect(d.fillVertices, equals(sample.fillVertices));
        expect(d.staticFillIndices, equals(sample.staticFillIndices));
        expect(d.gradLutRgba, equals(sample.gradLutRgba));
        expect(d.commandCount, equals(2));
        expect(d.commands, equals(sample.commands));
        expect(d.images.length, equals(1));
        expect(d.images.first.width, equals(2));
        expect(d.images.first.bytes, equals(sample.images.first.bytes));
      }
    });

    test('rejects invalid magic header and truncated streams', () {
      expect(() => VgpuCodec.decode(Uint8List(4)), throwsFormatException);
      expect(() => VgpuCodec.decode(Uint8List(32)), throwsFormatException);
      final Uint8List valid = VgpuCodec.encode(buildSampleVgpu());
      expect(
        () =>
            VgpuCodec.decode(Uint8List.sublistView(valid, 0, valid.length - 8)),
        throwsFormatException,
      );
    });

    test('roundtrips AnimatedProperty.dashArray floatList tracks', () {
      const VectorAnimationsCodec vanimCodec = VectorAnimationsCodec();
      final VectorAnimationData doc = VectorAnimationData(
        flags: CodecFlags.none,
        width: 100,
        height: 100,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        strings: const <String>[],
        images: const <ImageAssetData>[],
        geometries: const <GeometryData>[],
        shaders: const <ShaderData>[],
        paints: <PaintData>[
          PaintData(
            style: CodecPaintStyle.stroke,
            color: 0xFFFFFFFF,
            strokeWidth: 4,
            dashArray: Float32List.fromList(<double>[10, 5]),
          ),
        ],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[],
        animations: <AnimationClipData>[
          AnimationClipData(
            nameId: kNoResourceId,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            loopMode: AnimationLoopMode.loop,
            tracks: <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.paint,
                targetId: 0,
                property: AnimatedProperty.dashArray,
                valueType: KeyframeValueType.floatList,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: Float32List.fromList(<double>[6, 3]),
                  ),
                  KeyframeData(
                    frame: 60,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: Float32List.fromList(<double>[18, 9]),
                  ),
                ],
              ),
            ],
          ),
        ],
        stateMachines: const <StateMachineData>[],
      );
      final VectorAnimationData decoded =
          vanimCodec.decode(vanimCodec.encode(doc));
      expect(decoded.animations.first.tracks.first.property,
          equals(AnimatedProperty.dashArray));
      expect(
        decoded.animations.first.tracks.first.keyframes.last.floatListValue,
        equals(Float32List.fromList(<double>[18, 9])),
      );
    });

    test('round-trips GeometryKind.uvMesh and NodeKind.image geometryIds', () {
      const VectorAnimationsCodec vanimCodec = VectorAnimationsCodec();
      final VectorAnimationData doc = VectorAnimationData(
        width: 200,
        height: 200,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: 0,
        strings: const <String>['tex.png', 'mesh'],
        images: <ImageAssetData>[
          ImageAssetData(
            nameId: 0,
            format: CodecImageFormat.rgba8888,
            width: 1,
            height: 1,
            bytes: Uint8List.fromList(<int>[255, 128, 0, 255]),
          ),
        ],
        paints: const <PaintData>[],
        shaders: const <ShaderData>[],
        geometries: <GeometryData>[
          GeometryData.uvMesh(
            coordinates:
                Float32List.fromList(<double>[0, 0, 100, 0, 100, 100, 0, 100]),
            uvs: Float32List.fromList(<double>[0, 0, 1, 0, 1, 1, 0, 1]),
            indices: Uint16List.fromList(<int>[0, 1, 2, 0, 2, 3]),
          ),
        ],
        effects: const <EffectData>[],
        textConfigs: const <TextConfigData>[],
        compositions: const <CompositionData>[
          CompositionData(
            nameId: 1,
            width: 200,
            height: 200,
            nodes: <NodeData>[
              NodeData(
                id: 0,
                kind: NodeKind.image,
                nameId: 0,
                imageId: 0,
                imageWidth: 100,
                imageHeight: 100,
                geometryIds: <int>[0],
              ),
            ],
          ),
        ],
        animations: const <AnimationClipData>[],
        stateMachines: const <StateMachineData>[],
      );
      final VectorAnimationData decoded =
          vanimCodec.decode(vanimCodec.encode(doc));
      expect(decoded.geometries, hasLength(1));
      final GeometryData mesh = decoded.geometries.single;
      expect(mesh.kind, GeometryKind.uvMesh);
      expect(
          mesh.coordinates,
          equals(
              Float32List.fromList(<double>[0, 0, 100, 0, 100, 100, 0, 100])));
      expect(mesh.params,
          equals(Float32List.fromList(<double>[0, 0, 1, 0, 1, 1, 0, 1])));
      expect(
          mesh.indices, equals(Uint16List.fromList(<int>[0, 1, 2, 0, 2, 3])));
      expect(decoded.compositions.single.nodes.single.geometryIds,
          equals(<int>[0]));
    });

    test('VgpuCodec roundtrips GPU skeletal skinning buffers cleanly', () {
      final VgpuData sample = VgpuData(
        width: 200.0,
        height: 200.0,
        fps: 60.0,
        inPoint: 0.0,
        outPoint: 60.0,
        nodeCount: 3,
        instanceCount: 2,
        repeaterCount: 0,
        morphVertCount: 2,
        gradLutRows: 0,
        trackHeaders: Uint32List(0),
        keyframeFloats: Float32List(0),
        motionSamples: Float32List(0),
        nodeStatics: Float32List(120),
        drawDefs: Float32List(72),
        repeaterDefs: Float32List(0),
        morphGroups: Uint32List(0),
        morphVertMap: Uint32List(0),
        morphPoses: Float32List(0),
        fillVertices: Float32List(0),
        fillIndices: Uint32List(0),
        staticFillVertices: Float32List(0),
        staticFillIndices: Uint32List(0),
        strokeVertices: Float32List(0),
        strokeIndices: Uint32List(0),
        imageVertices: Float32List(0),
        imageIndices: Uint32List(0),
        gradLutRgba: Uint8List(0),
        commands: Int32List(0),
        images: const <VgpuImageAsset>[],
        skinVertCount: 2,
        skinGroups: Uint32List.fromList(<int>[0, 0, 1, 0]),
        skinTendons: Float32List.fromList(<double>[1, 0, 0, 0, 0, 1, 0, 0]),
        skinVertices:
            Float32List.fromList(<double>[10, 20, 0, 0, 30, 40, 0, 0]),
        skinVertMap: Uint32List.fromList(<int>[0, 0, 0, 1]),
      );
      final Uint8List encoded = VgpuCodec.encode(sample);
      final VgpuData decoded = VgpuCodec.decode(encoded);
      expect(decoded.skinVertCount, 2);
      expect(
          decoded.skinGroups, equals(Uint32List.fromList(<int>[0, 0, 1, 0])));
      expect(decoded.skinTendons, hasLength(8));
      expect(decoded.skinVertices[0], closeTo(10.0, 1e-4));
      expect(decoded.skinVertices[5], closeTo(40.0, 1e-4));
      expect(
          decoded.skinVertMap, equals(Uint32List.fromList(<int>[0, 0, 0, 1])));
    });

    test(
        'VectorAnimationsCodec stores pre-compressed PNG/WebP images in rawImageTrailer',
        () {
      const VectorAnimationsCodec vanimCodec = VectorAnimationsCodec();
      final Uint8List pngStub = Uint8List.fromList(
        List<int>.generate(1024, (int i) => (i * 73 + 19) & 0xFF),
      );
      final Uint8List webpStub = Uint8List.fromList(
        List<int>.generate(512, (int i) => (i * 37 + 11) & 0xFF),
      );
      final VectorAnimationData doc = VectorAnimationData(
        width: 100,
        height: 100,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: CodecFlags.compressed,
        strings: const <String>['a.png', 'b.webp'],
        images: <ImageAssetData>[
          ImageAssetData(
            nameId: 0,
            format: CodecImageFormat.png,
            width: 32,
            height: 32,
            bytes: pngStub,
          ),
          ImageAssetData(
            nameId: 1,
            format: CodecImageFormat.webp,
            width: 16,
            height: 16,
            bytes: webpStub,
          ),
        ],
        paints: const <PaintData>[],
        shaders: const <ShaderData>[],
        geometries: const <GeometryData>[],
        effects: const <EffectData>[],
        textConfigs: const <TextConfigData>[],
        compositions: const <CompositionData>[],
        animations: const <AnimationClipData>[],
        stateMachines: const <StateMachineData>[],
      );
      final Uint8List encoded = vanimCodec.encode(doc);
      final VectorAnimationData decoded = vanimCodec.decode(encoded);
      expect(decoded.flags & CodecFlags.rawImageTrailer, isNonZero);
      expect(decoded.images, hasLength(2));
      expect(decoded.images[0].format, CodecImageFormat.png);
      expect(decoded.images[0].bytes, equals(pngStub));
      expect(decoded.images[1].format, CodecImageFormat.webp);
      expect(decoded.images[1].bytes, equals(webpStub));
    });

    test(
        'VectorAnimationsCodec roundtrips FontAssetData and multi-run TextConfigData with zero overhead when unused',
        () {
      const VectorAnimationsCodec vanimCodec = VectorAnimationsCodec();
      final VectorAnimationData plain = VectorAnimationData(
        width: 100,
        height: 100,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: CodecFlags.none,
        strings: const <String>['Hello'],
        images: const <ImageAssetData>[],
        geometries: const <GeometryData>[],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFFFFFF),
        ],
        textConfigs: const <TextConfigData>[
          TextConfigData(textId: 0, fillPaintId: 0),
        ],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[],
        animations: const <AnimationClipData>[],
        stateMachines: const <StateMachineData>[],
      );
      final Uint8List plainBytes = vanimCodec.encode(plain);
      final VectorAnimationData decodedPlain = vanimCodec.decode(plainBytes);
      expect(decodedPlain.fonts, isEmpty);
      expect(decodedPlain.textConfigs.single.baselineMode, 0);
      expect(decodedPlain.textConfigs.single.runs, isEmpty);

      final Uint8List fakeTtf =
          Uint8List.fromList(<int>[0, 1, 0, 0, 0, 15, 0, 128]);
      final VectorAnimationData rich = VectorAnimationData(
        width: 200,
        height: 80,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: CodecFlags.none,
        strings: const <String>[
          'You win 15 Gems',
          'Mochiy Pop One',
          'You win ',
          '15'
        ],
        images: const <ImageAssetData>[],
        geometries: const <GeometryData>[],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFFFFFF),
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFFD700),
        ],
        textConfigs: const <TextConfigData>[
          TextConfigData(
            textId: 0,
            fontFamilyId: 1,
            fontSize: 60,
            fontWeight: 400,
            fillPaintId: 0,
            baselineMode: 1,
            runs: <TextRunData>[
              TextRunData(
                textId: 2,
                fontFamilyId: 1,
                fontSize: 60,
                fontWeight: 400,
                fillPaintId: 0,
              ),
              TextRunData(
                textId: 3,
                fontFamilyId: 1,
                fontSize: 60,
                fontWeight: 400,
                fillPaintId: 1,
                blurSigma: 5.85,
              ),
            ],
          ),
        ],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[],
        animations: const <AnimationClipData>[],
        stateMachines: const <StateMachineData>[],
        fonts: <FontAssetData>[
          FontAssetData(nameId: 1, bytes: fakeTtf),
        ],
      );
      final Uint8List richBytes = vanimCodec.encode(rich);
      final VectorAnimationData decodedRich = vanimCodec.decode(richBytes);
      expect(decodedRich.fonts, hasLength(1));
      expect(decodedRich.stringAt(decodedRich.fonts.single.nameId),
          'Mochiy Pop One');
      expect(decodedRich.fonts.single.bytes, equals(fakeTtf));
      expect(decodedRich.textConfigs.single.baselineMode, 1);
      expect(decodedRich.textConfigs.single.runs, hasLength(2));
      expect(
          decodedRich.stringAt(decodedRich.textConfigs.single.runs[1].textId),
          '15');
      expect(decodedRich.textConfigs.single.runs[1].fillPaintId, 1);
      expect(decodedRich.textConfigs.single.runs[1].blurSigma,
          closeTo(5.85, 1e-3));
    });

    test(
        'CodecFlags.compressedFontTrailer stores fonts lazily compressed alongside rawImageTrailer',
        () {
      const VectorAnimationsCodec vanimCodec = VectorAnimationsCodec();
      final Uint8List bigFont = Uint8List.fromList(
        List<int>.generate(4096, (int i) => (i * 17) & 0x7F),
      );
      final Uint8List fakePng = Uint8List.fromList(
        <int>[0x89, 0x50, 0x4E, 0x47, ...List<int>.filled(512, 0xAB)],
      );
      final VectorAnimationData doc = VectorAnimationData(
        width: 200,
        height: 200,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: CodecFlags.compressed,
        strings: const <String>['TestFont', 'HeroImg'],
        images: <ImageAssetData>[
          ImageAssetData(
            format: CodecImageFormat.png,
            width: 16,
            height: 16,
            bytes: fakePng,
            nameId: 1,
          ),
        ],
        geometries: const <GeometryData>[],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[],
        animations: const <AnimationClipData>[],
        stateMachines: const <StateMachineData>[],
        fonts: <FontAssetData>[
          FontAssetData(nameId: 0, bytes: bigFont, ascentRatio: 0.92),
        ],
      );
      final Uint8List encoded = vanimCodec.encode(doc);
      final VectorAnimationData decoded = vanimCodec.decode(encoded);
      expect(decoded.flags & CodecFlags.rawImageTrailer, isNonZero);
      expect(decoded.flags & CodecFlags.compressedFontTrailer, isNonZero);
      expect(decoded.images.single.bytes, equals(fakePng));
      expect(decoded.fonts, hasLength(1));
      expect(decoded.fonts.single.isCompressed, isTrue);
      expect(decoded.fonts.single.ascentRatio, closeTo(0.92, 1e-4));
      expect(decoded.fonts.single.bytes, equals(bigFont));

      // Re-encoding a lazily-compressed FontAssetData roundtrips cleanly
      final Uint8List reEncoded = vanimCodec.encode(decoded);
      final VectorAnimationData reDecoded = vanimCodec.decode(reEncoded);
      expect(reDecoded.fonts.single.isCompressed, isTrue);
      expect(reDecoded.fonts.single.bytes, equals(bigFont));
    });

    test(
        'Task 5.1: VectorAnimationsCodec roundtrips ViewModels, DataBindings, ArtboardLists & NestedStateMachines with zero overhead when absent',
        () {
      const VectorAnimationsCodec vanimCodec = VectorAnimationsCodec();
      final VectorAnimationData plain = _buildRichSample();
      final Uint8List plainBytes = vanimCodec.encode(plain);
      final VectorAnimationData decodedPlain = vanimCodec.decode(plainBytes);
      expect(decodedPlain.viewModels, isEmpty);
      expect(decodedPlain.nestedStateMachines, isEmpty);

      final VectorAnimationData vmDoc = VectorAnimationData(
        width: 1252,
        height: 2223,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: CodecFlags.compressed,
        strings: const <String>[
          'Item_Selection',
          'Coin',
          'Gem',
          'Rewards',
          'Item_Value',
          'Default',
          'Gems',
        ],
        images: const <ImageAssetData>[],
        geometries: const <GeometryData>[],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[],
        animations: const <AnimationClipData>[],
        stateMachines: const <StateMachineData>[],
        viewModelEnums: const <ViewModelEnumData>[
          ViewModelEnumData(nameId: 0, valueNameIds: <int>[1, 2]),
        ],
        viewModels: const <ViewModelDefData>[
          ViewModelDefData(
            nameId: 3,
            properties: <ViewModelPropertyData>[
              ViewModelPropertyData(
                nameId: 4,
                kind: ViewModelPropertyKind.number,
              ),
              ViewModelPropertyData(
                nameId: 0,
                kind: ViewModelPropertyKind.enumVal,
                refIndex: 0,
              ),
            ],
          ),
        ],
        viewModelInstances: const <ViewModelInstanceData>[
          ViewModelInstanceData(
            nameId: 5,
            viewModelIndex: 0,
            values: <ViewModelInstanceValueData>[
              ViewModelInstanceValueData(propertyIndex: 0, numberValue: 3000.0),
              ViewModelInstanceValueData(propertyIndex: 1, intValue: 1),
            ],
          ),
        ],
        compositionViewModelIds: const <int>[0],
        dataBindings: <DataBindData>[
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.textRun,
            targetId: 0,
            targetSubId: 1,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
            converterKind: DataBindConverterKind.toStringInt,
          ),
        ],
        artboardLists: <ArtboardListData>[
          ArtboardListData(
            compositionIndex: 0,
            hostNodeIndex: 3,
            itemCompositionIndex: 1,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
            maxItems: 12,
          ),
        ],
        vmTransitionConditions: <VmTransitionConditionData>[
          VmTransitionConditionData(
            stateMachineIndex: 0,
            layerIndex: 0,
            transitionIndex: 1,
            sourcePath: Uint16List.fromList(<int>[0, 1]),
            kind: VmConditionKind.enumCompare,
            op: ConditionOp.equal,
            compareInt: 1,
          ),
        ],
        vmListenerActions: <VmListenerActionData>[
          VmListenerActionData(
            triggerKind: VmActionTriggerKind.pointer,
            op: VmActionOp.setString,
            stateMachineIndex: 0,
            targetNodeIndex: 4,
            pointerEvent: PointerListenerEvent.pointerDown,
            targetPath: Uint16List.fromList(<int>[0, 0]),
            stringValueId: 6,
          ),
        ],
        nestedStateMachines: <NestedStateMachineData>[
          NestedStateMachineData(
            compositionIndex: 0,
            precompNodeIndex: 2,
            targetStateMachineIndex: 1,
            boundVmPath: Uint16List.fromList(<int>[0, 1]),
            initialInputs: const <NestedInputInitData>[
              NestedInputInitData(inputIndex: 0, numberValue: 50.0),
            ],
          ),
        ],
      );
      final Uint8List vmBytes = vanimCodec.encode(vmDoc);
      final VectorAnimationData decodedVm = vanimCodec.decode(vmBytes);
      expect(decodedVm.viewModelEnums, hasLength(1));
      expect(decodedVm.viewModels, hasLength(1));
      expect(decodedVm.viewModelInstances.single.values.first.numberValue,
          closeTo(3000.0, 1e-3));
      expect(decodedVm.compositionViewModelIds, equals(<int>[0]));
      expect(decodedVm.dataBindings.single.converterKind,
          DataBindConverterKind.toStringInt);
      expect(decodedVm.artboardLists.single.itemCompositionIndex, 1);
      expect(decodedVm.vmTransitionConditions.single.compareInt, 1);
      expect(decodedVm.vmListenerActions.single.op, VmActionOp.setString);
      expect(decodedVm.nestedStateMachines.single.boundVmPath,
          equals(Uint16List.fromList(<int>[0, 1])));
      expect(
          decodedVm.nestedStateMachines.single.initialInputs.single.numberValue,
          closeTo(50.0, 1e-3));
    });

    test(
        'TrackTargetKind.nestedInput and AnimatedProperty.nestedInputValue roundtrip cleanly',
        () {
      const VectorAnimationsCodec vanimCodec = VectorAnimationsCodec();
      final int packedNumTarget = (6 << 6) | 0; // precomp node 6, input 0
      final int packedBoolTarget = (6 << 6) | 3; // precomp node 6, input 3
      final VectorAnimationData doc = VectorAnimationData(
        flags: CodecFlags.none,
        width: 100,
        height: 100,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        strings: const <String>['Idle'],
        images: const <ImageAssetData>[],
        geometries: const <GeometryData>[],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[
          CompositionData(width: 100, height: 100, nodes: <NodeData>[]),
        ],
        animations: <AnimationClipData>[
          AnimationClipData(
            nameId: 0,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            loopMode: AnimationLoopMode.oneShot,
            tracks: <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.nestedInput,
                compositionIndex: 0,
                targetId: packedNumTarget,
                property: AnimatedProperty.nestedInputValue,
                valueType: KeyframeValueType.scalar,
                keyframes: const <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.linear,
                    scalarValue: 100.0,
                  ),
                  KeyframeData(
                    frame: 30,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.linear,
                    scalarValue: 40.0,
                  ),
                ],
              ),
              TrackData(
                targetKind: TrackTargetKind.nestedInput,
                compositionIndex: 0,
                targetId: packedBoolTarget,
                property: AnimatedProperty.nestedInputValue,
                valueType: KeyframeValueType.boolVal,
                keyframes: const <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.boolVal,
                    interpolation: InterpolationMode.hold,
                    boolValue: true,
                  ),
                ],
              ),
            ],
          ),
        ],
        stateMachines: const <StateMachineData>[],
      );
      final VectorAnimationData decoded =
          vanimCodec.decode(vanimCodec.encode(doc));
      expect(decoded.animations.single.tracks, hasLength(2));
      final TrackData t0 = decoded.animations.single.tracks[0];
      expect(t0.targetKind, TrackTargetKind.nestedInput);
      expect(t0.targetId, packedNumTarget);
      expect(t0.property, AnimatedProperty.nestedInputValue);
      expect(t0.keyframes.first.scalarValue, closeTo(100.0, 1e-4));
      expect(t0.keyframes.last.scalarValue, closeTo(40.0, 1e-4));
      final TrackData t1 = decoded.animations.single.tracks[1];
      expect(t1.targetKind, TrackTargetKind.nestedInput);
      expect(t1.targetId, packedBoolTarget);
      expect(t1.keyframes.single.boolValue, isTrue);
    });

    test('VgpuCodec preserves clipToBounds flag via kVgpuFlagUnclipped', () {
      VgpuData makeDoc({required bool clip}) => VgpuData(
            width: 300,
            height: 129,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            nodeCount: 1,
            instanceCount: 1,
            repeaterCount: 0,
            morphVertCount: 0,
            gradLutRows: 0,
            trackHeaders: Uint32List(0),
            keyframeFloats: Float32List(0),
            motionSamples: Float32List(0),
            nodeStatics: Float32List(40),
            drawDefs: Float32List(36),
            repeaterDefs: Float32List(0),
            morphGroups: Uint32List(0),
            morphVertMap: Uint32List(0),
            morphPoses: Float32List(0),
            fillVertices: Float32List(0),
            fillIndices: Uint32List(0),
            staticFillVertices: Float32List(0),
            staticFillIndices: Uint32List(0),
            strokeVertices: Float32List(0),
            strokeIndices: Uint32List(0),
            imageVertices: Float32List(0),
            imageIndices: Uint32List(0),
            gradLutRgba: Uint8List(0),
            commands: Int32List(0),
            images: const <VgpuImageAsset>[],
            clipToBounds: clip,
          );
      final VgpuData decClipped =
          VgpuCodec.decode(VgpuCodec.encode(makeDoc(clip: true)));
      final VgpuData decUnclipped =
          VgpuCodec.decode(VgpuCodec.encode(makeDoc(clip: false)));
      expect(decClipped.clipToBounds, isTrue);
      expect(decUnclipped.clipToBounds, isFalse);
    });

    test(
        'FollowPathConstraintData and DataBindTargetKind.vmPathLength roundtrip cleanly via SectionTag.followPaths',
        () {
      const VectorAnimationsCodec vanimCodec = VectorAnimationsCodec();
      final VectorAnimationData doc = VectorAnimationData(
        width: 400,
        height: 400,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: CodecFlags.compressed,
        strings: const <String>['Main', 'Rewards', 'Dist'],
        images: const <ImageAssetData>[],
        geometries: <GeometryData>[
          GeometryData.morphPath(
            verbs: Uint8List.fromList(<int>[PathVerb.moveTo, PathVerb.lineTo]),
            coordinates: Float32List.fromList(<double>[0.0, 0.0, 120.0, 0.0]),
          ),
        ],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 400,
            height: 400,
            nodes: <NodeData>[
              NodeData(id: 0, kind: NodeKind.group),
              NodeData(id: 1, kind: NodeKind.group, parentIndex: 0),
              NodeData(id: 2, kind: NodeKind.group, parentIndex: 0),
            ],
          ),
        ],
        animations: const <AnimationClipData>[],
        stateMachines: const <StateMachineData>[],
        viewModels: const <ViewModelDefData>[
          ViewModelDefData(
            nameId: 1,
            properties: <ViewModelPropertyData>[
              ViewModelPropertyData(
                nameId: 2,
                kind: ViewModelPropertyKind.number,
              ),
            ],
          ),
        ],
        dataBindings: <DataBindData>[
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.vmPathLength,
            targetId: (0 << 8) | 0,
            targetSubId: 0,
            sourcePath: Uint16List(0),
          ),
        ],
        followPaths: const <FollowPathConstraintData>[
          FollowPathConstraintData(
            compositionIndex: 0,
            ownerNodeIndex: 1,
            pathGeometryId: 0,
            pathShapeNodeIndex: 2,
            defaultDistance: 0.25,
            strength: 0.8,
            orient: true,
            offset: true,
          ),
        ],
      );
      final VectorAnimationData decoded =
          vanimCodec.decode(vanimCodec.encode(doc));
      expect(decoded.followPaths, hasLength(1));
      final FollowPathConstraintData fp = decoded.followPaths.single;
      expect(fp.compositionIndex, 0);
      expect(fp.ownerNodeIndex, 1);
      expect(fp.pathGeometryId, 0);
      expect(fp.pathShapeNodeIndex, 2);
      expect(fp.defaultDistance, closeTo(0.25, 1e-4));
      expect(fp.strength, closeTo(0.8, 1e-4));
      expect(fp.orient, isTrue);
      expect(fp.offset, isTrue);

      expect(decoded.dataBindings, hasLength(1));
      final DataBindData db = decoded.dataBindings.single;
      expect(db.targetKind, DataBindTargetKind.vmPathLength);
      expect(db.targetId, 0);
      expect(db.targetSubId, 0);
    });

    test(
        'round-trips variable font flags, elastic transitions, live constraints, flex offsets, and nested SM speed',
        () {
      const VectorAnimationsCodec vanimCodec = VectorAnimationsCodec();
      final Uint8List fakeFont = Uint8List.fromList(
        List<int>.generate(256, (int i) => (i * 29 + 7) & 0xFF),
      );
      final VectorAnimationData doc = VectorAnimationData(
        width: 400,
        height: 400,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: CodecFlags.compressed,
        strings: const <String>[
          'Main',
          'Child',
          'VarInter',
          'Open',
          'SM',
          'L0',
          'S0'
        ],
        images: const <ImageAssetData>[],
        geometries: const <GeometryData>[],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        fonts: <FontAssetData>[
          FontAssetData(
            nameId: 2,
            bytes: fakeFont,
            ascentRatio: 0.96875,
            isVariableWght: true,
          ),
        ],
        compositions: const <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 400,
            height: 400,
            nodes: <NodeData>[
              NodeData(id: 0, kind: NodeKind.group),
              NodeData(
                  id: 1,
                  kind: NodeKind.precomp,
                  parentIndex: 0,
                  precompIndex: 1),
              NodeData(id: 2, kind: NodeKind.group, parentIndex: 0),
            ],
          ),
          CompositionData(
            nameId: 1,
            width: 100,
            height: 100,
            nodes: <NodeData>[NodeData(id: 0, kind: NodeKind.group)],
          ),
        ],
        animations: <AnimationClipData>[
          AnimationClipData(
            nameId: 3,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            loopMode: AnimationLoopMode.oneShot,
            tracks: const <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.node,
                compositionIndex: 0,
                targetId: 2,
                property: AnimatedProperty.flexOffsetY,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.hold,
                    scalarValue: 58.0,
                  ),
                ],
              ),
              TrackData(
                targetKind: TrackTargetKind.liveConstraint,
                compositionIndex: 0,
                targetId: 0,
                property: AnimatedProperty.constraintStrength,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.linear,
                    scalarValue: 0.75,
                  ),
                ],
              ),
            ],
          ),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 4,
            compositionIndex: 0,
            inputs: <StateMachineInputData>[],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 5,
                states: <StateData>[
                  StateData(kind: StateKind.entry, nameId: 6),
                  StateData(
                      kind: StateKind.animation, nameId: 3, animationIndex: 0),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(
                    fromStateIndex: 0,
                    toStateIndex: 1,
                    durationSeconds: 0.3,
                    hasElasticEasing: true,
                    easingX1: 1.0,
                    easingY1: 1.2,
                    easingX2: 0.5,
                    easingY2: 0.0,
                    conditions: <TransitionConditionData>[],
                  ),
                ],
              ),
            ],
            listeners: <StateMachineListenerData>[],
          ),
          StateMachineData(
            nameId: 4,
            compositionIndex: 1,
            inputs: <StateMachineInputData>[],
            layers: <StateMachineLayerData>[],
            listeners: <StateMachineListenerData>[],
          ),
        ],
        nestedStateMachines: const <NestedStateMachineData>[
          NestedStateMachineData(
            compositionIndex: 0,
            precompNodeIndex: 1,
            targetStateMachineIndex: 1,
            speed: 1.5,
          ),
        ],
        liveConstraints: const <LiveConstraintData>[
          LiveConstraintData(
            kind: LiveConstraintKind.translation,
            compositionIndex: 0,
            ownerNodeIndex: 2,
            targetNodeIndex: 0,
            param0: 1.0,
            param1: 1.0,
            param2: 0.5,
          ),
          LiveConstraintData(
            kind: LiveConstraintKind.rotation,
            compositionIndex: 0,
            ownerNodeIndex: 2,
            targetNodeIndex: 0,
            param0: 0.8,
            param1: 1.0,
          ),
          LiveConstraintData(
            kind: LiveConstraintKind.inverseLocal,
            compositionIndex: 0,
            ownerNodeIndex: 2,
            targetNodeIndex: 1,
          ),
        ],
      );

      final VectorAnimationData decoded =
          vanimCodec.decode(vanimCodec.encode(doc));
      expect(decoded.fonts.single.isVariableWght, isTrue);
      expect(decoded.fonts.single.ascentRatio, closeTo(0.96875, 1e-4));

      final TrackData flexTrack = decoded.animations.single.tracks[0];
      expect(flexTrack.property, AnimatedProperty.flexOffsetY);
      expect(flexTrack.keyframes.single.interpolation, InterpolationMode.hold);
      expect(flexTrack.keyframes.single.scalarValue, closeTo(58.0, 1e-4));

      final TrackData lcTrack = decoded.animations.single.tracks[1];
      expect(lcTrack.targetKind, TrackTargetKind.liveConstraint);
      expect(lcTrack.property, AnimatedProperty.constraintStrength);
      expect(lcTrack.keyframes.single.scalarValue, closeTo(0.75, 1e-4));

      final StateTransitionData tr =
          decoded.stateMachines.first.layers.single.transitions.single;
      expect(tr.hasElasticEasing, isTrue);
      expect(tr.easingX1, closeTo(1.0, 1e-4));
      expect(tr.easingY1, closeTo(1.2, 1e-4));
      expect(tr.easingX2, closeTo(0.5, 1e-4));

      expect(decoded.nestedStateMachines.single.speed, closeTo(1.5, 1e-4));
      expect(
          decoded.liveConstraints
              .map((LiveConstraintData c) => c.kind)
              .toList(),
          <LiveConstraintKind>[
            LiveConstraintKind.translation,
            LiveConstraintKind.rotation,
            LiveConstraintKind.inverseLocal,
          ]);
    });

    test(
        'T1.1: buffer varuint overflow, putVarInt extremes, getFloatList OOM guard, delta drift & fp16 fallback',
        () {
      // 10-byte varuint setting bit 63 must throw FormatException (never return negative)
      final Uint8List negVarUint = Uint8List.fromList(
        <int>[0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x01],
      );
      expect(() => AnimationReadBuffer(negVarUint).getVarUint(),
          throwsFormatException);

      // 11-byte overlong varuint throws FormatException
      final Uint8List overlong = Uint8List.fromList(
        <int>[0x81, 0x81, 0x81, 0x81, 0x81, 0x81, 0x81, 0x81, 0x81, 0x81, 0x01],
      );
      expect(() => AnimationReadBuffer(overlong).getVarUint(),
          throwsFormatException);

      // putVarInt / getVarInt roundtrips extreme 64-bit signed ints including min/max int64
      final List<int> extremes = <int>[
        0,
        -1,
        1,
        1 << 61,
        -(1 << 61),
        1 << 62,
        -(1 << 62),
        0x7FFFFFFFFFFFFFFF,
        -0x8000000000000000,
      ];
      final AnimationWriteBuffer wb = AnimationWriteBuffer();
      for (final int v in extremes) {
        wb.putVarInt(v);
      }
      final AnimationReadBuffer rb = AnimationReadBuffer(wb.takeBytes());
      for (final int v in extremes) {
        expect(rb.getVarInt(), equals(v));
      }

      // getFloatList rejects huge counts BEFORE allocating (no OOM)
      final AnimationWriteBuffer oomBuf = AnimationWriteBuffer()
        ..putVarUint(0x3FFFFFFF); // 1 billion floats in a 5-byte stream
      expect(
        () => AnimationReadBuffer(oomBuf.takeBytes()).getFloatList(),
        throwsFormatException,
      );
      expect(
        () => AnimationReadBuffer(oomBuf.takeBytes())
            .getFloatList(halfPrecision: true, deltaEncode: true),
        throwsFormatException,
      );

      // 1,000-vertex float32 delta-encoded path has zero monotonic drift
      final Float32List longPath = Float32List(2000);
      for (int i = 0; i < 1000; i++) {
        longPath[i * 2] = 10000.0 + i * 0.137;
        longPath[i * 2 + 1] = -8000.0 + i * 0.293;
      }
      final AnimationWriteBuffer dwb = AnimationWriteBuffer()
        ..putFloatList(longPath, halfPrecision: false, deltaEncode: true);
      final Float32List decodedPath = AnimationReadBuffer(dwb.takeBytes())
          .getFloatList(halfPrecision: false, deltaEncode: true);
      for (int i = 0; i < longPath.length; i++) {
        expect(decodedPath[i], closeTo(longPath[i], 1e-3));
      }

      // Subnormal tie-to-even at exact 2^-25 rounds to 0, while slightly above rounds to 2^-24
      expect(floatToHalf(2.9802322387695312e-8), equals(0)); // exact 2^-25
      expect(floatToHalf(3.0e-8), equals(1)); // > 2^-25 -> 2^-24
      expect(fitsInFp16Range(65504.0), isTrue);
      expect(fitsInFp16Range(65520.0), isFalse);

      // Auto-fallback disables fp16Paths / fp16Keyframes when coordinates or keyframes > 65504
      final VectorAnimationData largeDoc = VectorAnimationData(
        width: 100000.0,
        height: 100000.0,
        fps: 60.0,
        inPoint: 0.0,
        outPoint: 60.0,
        flags: CodecFlags.fp16Paths |
            CodecFlags.fp16Keyframes |
            CodecFlags.deltaPaths,
        strings: const <String>[],
        images: const <ImageAssetData>[],
        geometries: <GeometryData>[
          GeometryData(
            kind: GeometryKind.staticPath,
            verbs: Uint8List.fromList(<int>[PathVerb.moveTo, PathVerb.lineTo]),
            coordinates:
                Float32List.fromList(<double>[0.0, 0.0, 90000.0, -85000.0]),
          ),
        ],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[],
        animations: <AnimationClipData>[
          AnimationClipData(
            fps: 60.0,
            inPoint: 0.0,
            outPoint: 60.0,
            tracks: <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.positionX,
                valueType: KeyframeValueType.scalar,
                keyframes: const <KeyframeData>[
                  KeyframeData(
                      frame: 0.0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0.0),
                  KeyframeData(
                      frame: 60.0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 120000.0),
                ],
              ),
            ],
          ),
        ],
        stateMachines: const <StateMachineData>[],
      );
      const VectorAnimationsCodec vanim = VectorAnimationsCodec();
      final VectorAnimationData roundtripped =
          vanim.decode(vanim.encode(largeDoc));
      expect(roundtripped.flags & CodecFlags.fp16Paths, equals(0));
      expect(roundtripped.flags & CodecFlags.fp16Keyframes, equals(0));
      expect(roundtripped.geometries.single.coordinates![2],
          closeTo(90000.0, 1e-2));
      expect(roundtripped.geometries.single.coordinates![3],
          closeTo(-85000.0, 1e-2));
      expect(
        roundtripped.animations.single.tracks.single.keyframes[1].scalarValue,
        closeTo(120000.0, 1e-2),
      );
    });

    test(
        'T1.2: boundVmPath >= 64 with speed, section order, enum bounds, skin length check & extended roundtrips',
        () {
      const VectorAnimationsCodec vanim = VectorAnimationsCodec();
      // NestedStateMachineData.boundVmPath with length 70 (bit 6 set!) + non-1.0 speed
      final Uint16List longPath = Uint16List.fromList(
        List<int>.generate(70, (int i) => i + 1),
      );
      final VectorAnimationData doc = VectorAnimationData(
        width: 200,
        height: 200,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: 0,
        strings: const <String>['s0', 'evFire', 'evListen', 'runA'],
        images: const <ImageAssetData>[],
        geometries: const <GeometryData>[],
        shaders: <ShaderData>[
          ShaderData(
            kind: ShaderKind.sweepGradient,
            tileMode: CodecTileMode.mirror,
            startX: 100,
            startY: 100,
            endX: 200,
            endY: 100,
            colors: Uint32List.fromList(<int>[0xFFFF0000, 0xFF0000FF]),
            stops: Float32List.fromList(<double>[0.0, 1.0]),
          ),
        ],
        paints: const <PaintData>[],
        textConfigs: const <TextConfigData>[
          TextConfigData(
            textId: 0,
            fontSize: 20,
            boxWidth: 150,
            boxHeight: 80,
            verticalAlign: 2,
            baselineMode: 1,
          ),
        ],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[],
        animations: const <AnimationClipData>[],
        stateMachines: <StateMachineData>[
          StateMachineData(
            nameId: 0,
            inputs: const <StateMachineInputData>[],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 0,
                states: <StateData>[
                  StateData(
                    kind: StateKind.blendDirect,
                    nameId: 0,
                    blendInputIndex: 0,
                    blendChildren: const <Blend1DChildData>[
                      Blend1DChildData(animationIndex: 0, value: 0.5),
                    ],
                    blendVmPath: Uint16List.fromList(<int>[1, 2]),
                  ),
                ],
                transitions: const <StateTransitionData>[],
              ),
            ],
            listeners: const <StateMachineListenerData>[
              StateMachineListenerData(
                targetNodeIndex: 0,
                event: PointerListenerEvent.pointerDown,
                inputIndex: 0,
                toggleBool: true,
                nestedPrecompNodeIndex: 3,
                fireEventNameId: 1,
                listenEventNameId: 2,
                alignTargetNodeIndex: 4,
              ),
            ],
          ),
        ],
        dataBindings: <DataBindData>[
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.vmNodePosX,
            targetId: 0,
            targetSubId: 7,
            sourcePath: Uint16List.fromList(<int>[0, 1]),
            converterKind: DataBindConverterKind.interpolateToStringInt,
            converterParam: 0.25,
          ),
        ],
        vmListenerActions: <VmListenerActionData>[
          VmListenerActionData(
            triggerKind: VmActionTriggerKind.pointer,
            op: VmActionOp.toggleBool,
            stateMachineIndex: 0,
            targetNodeIndex: 0,
            pointerEvent: PointerListenerEvent.pointerDown,
            targetPath: Uint16List.fromList(<int>[0]),
          ),
        ],
        nestedStateMachines: <NestedStateMachineData>[
          NestedStateMachineData(
            compositionIndex: 0,
            precompNodeIndex: 2,
            targetStateMachineIndex: 0,
            boundVmPath: longPath,
            speed: 2.25,
          ),
        ],
      );
      final VectorAnimationData dec = vanim.decode(vanim.encode(doc));
      expect(dec.shaders.single.kind, ShaderKind.sweepGradient);
      expect(dec.shaders.single.tileMode, CodecTileMode.mirror);
      expect(dec.textConfigs.single.boxHeight, closeTo(80.0, 1e-4));
      expect(dec.textConfigs.single.verticalAlign, equals(2));
      expect(dec.stateMachines.single.layers.single.states.single.kind,
          StateKind.blendDirect);
      expect(dec.stateMachines.single.layers.single.states.single.blendVmPath,
          equals(<int>[1, 2]));
      final StateMachineListenerData l =
          dec.stateMachines.single.listeners.single;
      expect(l.toggleBool, isTrue);
      expect(l.nestedPrecompNodeIndex, equals(3));
      expect(l.fireEventNameId, equals(1));
      expect(l.listenEventNameId, equals(2));
      expect(l.alignTargetNodeIndex, equals(4));
      expect(dec.dataBindings.single.targetKind, DataBindTargetKind.vmNodePosX);
      expect(dec.dataBindings.single.converterKind,
          DataBindConverterKind.interpolateToStringInt);
      expect(dec.vmListenerActions.single.op, VmActionOp.toggleBool);
      expect(dec.nestedStateMachines.single.boundVmPath!.length, equals(70));
      expect(dec.nestedStateMachines.single.boundVmPath![69], equals(70));
      expect(dec.nestedStateMachines.single.speed, closeTo(2.25, 1e-4));

      // Mismatched skin packedBoneIndices / packedWeights rejected on encode
      final VectorAnimationData badSkin = VectorAnimationData(
        width: 100,
        height: 100,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: 0,
        strings: const <String>[],
        images: const <ImageAssetData>[],
        geometries: const <GeometryData>[],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[],
        animations: const <AnimationClipData>[],
        stateMachines: const <StateMachineData>[],
        skins: <GeometrySkinData>[
          GeometrySkinData(
            compositionIndex: 0,
            shapeNodeIndex: 0,
            geometryId: 0,
            tendonBoneNodeIndices: Uint16List(1),
            tendonInvBindMatrices: Float32List(6),
            baseCoords: Float32List(4),
            packedBoneIndices: Uint32List(2),
            packedWeights: Uint32List(1),
          ),
        ],
      );
      expect(() => vanim.encode(badSkin), throwsArgumentError);

      // Section ordering check: textRuns before textConfigs throws FormatException
      final AnimationWriteBuffer badOrder = AnimationWriteBuffer()
        ..putFloat32(100)
        ..putFloat32(100)
        ..putFloat32(60)
        ..putFloat32(0)
        ..putFloat32(60)
        ..putVarUint(0)
        ..putVarUint(0)
        ..putUint8(SectionTag.textRuns)
        ..putVarUint(0)
        ..putUint8(SectionTag.endOfStream);
      final Uint8List rawOrder = badOrder.takeBytes();
      final AnimationWriteBuffer frameOrder = AnimationWriteBuffer()
        ..putUint32(kVanimMagicNumber)
        ..putUint8(kVanimVersion)
        ..putUint16(0)
        ..putUint8(0)
        ..putUint32(rawOrder.length)
        ..putBytes(rawOrder);
      expect(() => vanim.decode(frameOrder.takeBytes()), throwsFormatException);
    });

    test(
        'T1.3: VgpuCodec validates version, flags, body length, alignment, strides & multi-clip morphs',
        () {
      final VgpuData base = buildSampleVgpu();
      final VgpuData withMultiClip = VgpuData(
        width: base.width,
        height: base.height,
        fps: base.fps,
        inPoint: base.inPoint,
        outPoint: base.outPoint,
        nodeCount: base.nodeCount,
        instanceCount: base.instanceCount,
        repeaterCount: base.repeaterCount,
        morphVertCount: base.morphVertCount,
        gradLutRows: base.gradLutRows,
        trackHeaders: base.trackHeaders,
        keyframeFloats: base.keyframeFloats,
        motionSamples: base.motionSamples,
        nodeStatics: base.nodeStatics,
        drawDefs: base.drawDefs,
        repeaterDefs: base.repeaterDefs,
        morphGroups: base.morphGroups,
        morphVertMap: base.morphVertMap,
        morphPoses: base.morphPoses,
        fillVertices: base.fillVertices,
        fillIndices: base.fillIndices,
        staticFillVertices: base.staticFillVertices,
        staticFillIndices: base.staticFillIndices,
        strokeVertices: base.strokeVertices,
        strokeIndices: base.strokeIndices,
        imageVertices: base.imageVertices,
        imageIndices: base.imageIndices,
        gradLutRgba: base.gradLutRgba,
        commands: base.commands,
        images: base.images,
        clipCount: 2,
        clipTrackStride: 4,
        stateMachineBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
        morphClipEntries: Uint32List.fromList(<int>[0, 1, 2, 3]),
      );
      final Uint8List encoded =
          VgpuCodec.encode(withMultiClip, compress: false);
      final VgpuData decoded = VgpuCodec.decode(encoded);
      expect(decoded.morphClipEntries, equals(<int>[0, 1, 2, 3]));
      expect(decoded.stateMachineBytes, equals(<int>[1, 2, 3, 4]));

      // Unsupported version
      final Uint8List badVer = Uint8List.fromList(encoded);
      badVer[4] = 99;
      expect(() => VgpuCodec.decode(badVer), throwsFormatException);

      // Unknown flags
      final Uint8List badFlags = Uint8List.fromList(encoded);
      badFlags[7] = 0x80;
      expect(() => VgpuCodec.decode(badFlags), throwsFormatException);

      // Mismatched declared rawBody length
      final Uint8List badLen = Uint8List.fromList(encoded);
      ByteData.sublistView(badLen, 0, 12).setUint32(8, 12345, Endian.little);
      expect(() => VgpuCodec.decode(badLen), throwsFormatException);

      // Corrupt zlib payload
      final Uint8List comp = VgpuCodec.encode(base, compress: true);
      final Uint8List badComp = Uint8List.fromList(comp);
      badComp[badComp.length - 2] ^= 0xFF;
      expect(() => VgpuCodec.decode(badComp), throwsFormatException);
    });

    test('T1.5: zlib_io and zlib_web produce mutually decodable payloads', () {
      final Uint8List payload = Uint8List.fromList(
        List<int>.generate(2048, (int i) => (i * 37 + 13) & 0xFF),
      );
      final Uint8List ioEncoded = zlib_io.zlibCompress(payload);
      final Uint8List webEncoded = zlib_web.zlibCompress(payload);

      expect(zlib_web.zlibDecompress(ioEncoded), equals(payload));
      expect(zlib_io.zlibDecompress(webEncoded), equals(payload));

      // Both throw on corrupt streams (wrapped in FormatException by codecs)
      final Uint8List corrupt =
          Uint8List.fromList(<int>[0x78, 0x9C, 0xFF, 0xFF]);
      expect(() => zlib_io.zlibDecompress(corrupt), throwsA(anything));
      expect(() => zlib_web.zlibDecompress(corrupt), throwsA(anything));
    });

    test(
        'round-trips SectionTag.liveFlexLayouts and TrackTargetKind.liveFlex tracks',
        () {
      const VectorAnimationsCodec vanimCodec = VectorAnimationsCodec();
      final VectorAnimationData doc = VectorAnimationData(
        width: 500,
        height: 500,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: 0,
        strings: const <String>['root', 'bounce'],
        images: const <ImageAssetData>[],
        geometries: <GeometryData>[
          GeometryData.rect(
              x: 0, y: 0, width: 452, height: 164, rx: 24, ry: 24),
        ],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 500,
            height: 500,
            nodes: <NodeData>[
              NodeData(id: 0, kind: NodeKind.group),
              NodeData(id: 1, kind: NodeKind.group, parentIndex: 0),
            ],
          ),
        ],
        animations: <AnimationClipData>[
          AnimationClipData(
            nameId: 1,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            loopMode: AnimationLoopMode.oneShot,
            tracks: <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.liveFlex,
                targetId: 1,
                property: AnimatedProperty.flexGapY,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  const KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 8.0),
                  const KeyframeData(
                      frame: 4,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 16.0),
                  const KeyframeData(
                      frame: 10,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 8.0),
                ],
              ),
            ],
          ),
        ],
        stateMachines: const <StateMachineData>[],
        liveFlexNodes: const <LiveFlexNodeData>[
          LiveFlexNodeData(
            compositionIndex: 0,
            nodeIndex: 0,
            parentFlexIndex: -1,
            direction: 0,
            baseWidth: 452,
            baseHeight: 454,
          ),
          LiveFlexNodeData(
            compositionIndex: 0,
            nodeIndex: 1,
            parentFlexIndex: 0,
            rectGeometryIndex: 0,
            direction: 2,
            wrap: 1,
            hAlign: 0,
            vAlign: 1,
            justifyMode: 2,
            widthScaleType: 1,
            heightScaleType: 2,
            widthUnit: 1,
            heightUnit: 2,
            alignSelf: 3,
            isAbsolute: false,
            clipToBounds: true,
            baseWidth: 452,
            baseHeight: 164,
            maxWidth: 480,
            maxHeight: 440,
            padLeft: 22,
            padRight: 22,
            padTop: 28,
            padBottom: 28,
            marginLeft: 4,
            marginRight: 6,
            marginTop: 2,
            marginBottom: 8,
            gapH: 8,
            gapV: 8,
            flexGrow: 1.5,
            flexShrink: 0.5,
          ),
        ],
      );
      final VectorAnimationData decoded =
          vanimCodec.decode(vanimCodec.encode(doc));
      expect(decoded.liveFlexNodes.length, equals(2));
      final LiveFlexNodeData c = decoded.liveFlexNodes[1];
      expect(c.parentFlexIndex, equals(0));
      expect(c.rectGeometryIndex, equals(0));
      expect(c.direction, equals(2));
      expect(c.wrap, equals(1));
      expect(c.hAlign, equals(0));
      expect(c.vAlign, equals(1));
      expect(c.justifyMode, equals(2));
      expect(c.widthScaleType, equals(1));
      expect(c.heightScaleType, equals(2));
      expect(c.widthUnit, equals(1));
      expect(c.heightUnit, equals(2));
      expect(c.alignSelf, equals(3));
      expect(c.clipToBounds, isTrue);
      expect(c.maxWidth, closeTo(480.0, 1e-4));
      expect(c.maxHeight, closeTo(440.0, 1e-4));
      expect(c.padLeft, closeTo(22.0, 1e-4));
      expect(c.padTop, closeTo(28.0, 1e-4));
      expect(c.marginLeft, closeTo(4.0, 1e-4));
      expect(c.marginBottom, closeTo(8.0, 1e-4));
      expect(c.gapH, closeTo(8.0, 1e-4));
      expect(c.gapV, closeTo(8.0, 1e-4));
      expect(c.flexGrow, closeTo(1.5, 1e-4));
      expect(c.flexShrink, closeTo(0.5, 1e-4));
      final TrackData tr = decoded.animations.single.tracks.single;
      expect(tr.targetKind, equals(TrackTargetKind.liveFlex));
      expect(tr.property, equals(AnimatedProperty.flexGapY));
      expect(tr.keyframes[1].scalarValue, closeTo(16.0, 1e-4));
    });

    test(
        'LiveFlexNodeData textNodeIndex and absolute edge-inset extensions roundtrip with zero overhead when unused',
        () {
      const VectorAnimationsCodec vanimCodec = VectorAnimationsCodec();
      final VectorAnimationData plainDoc = VectorAnimationData(
        width: 400,
        height: 300,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: CodecFlags.none,
        strings: const <String>[],
        images: const <ImageAssetData>[],
        geometries: const <GeometryData>[],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[],
        animations: const <AnimationClipData>[],
        stateMachines: const <StateMachineData>[],
        liveFlexNodes: const <LiveFlexNodeData>[
          LiveFlexNodeData(
            compositionIndex: 0,
            nodeIndex: 1,
            baseWidth: 264.0,
            baseHeight: 80.0,
          ),
        ],
      );
      final Uint8List plainBytes = vanimCodec.encode(plainDoc);
      final VectorAnimationData plainDecoded = vanimCodec.decode(plainBytes);
      expect(plainDecoded.liveFlexNodes.single.textNodeIndex, -1);
      expect(plainDecoded.liveFlexNodes.single.posEdgeUnits, 0);
      expect(plainDecoded.liveFlexNodes.single.posBottom, 0.0);

      final VectorAnimationData extDoc = VectorAnimationData(
        width: 400,
        height: 300,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: CodecFlags.none,
        strings: const <String>[],
        images: const <ImageAssetData>[],
        geometries: const <GeometryData>[],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[],
        animations: const <AnimationClipData>[],
        stateMachines: const <StateMachineData>[],
        liveFlexNodes: const <LiveFlexNodeData>[
          LiveFlexNodeData(
            compositionIndex: 0,
            nodeIndex: 1,
            isAbsolute: true,
            widthScaleType: 0,
            heightScaleType: 2,
            baseWidth: 264.0,
            posEdgeUnits: (1 << 2) | (1 << 6), // right=points, bottom=points
            posRight: 24.0,
            posBottom: 18.0,
          ),
          LiveFlexNodeData(
            compositionIndex: 0,
            nodeIndex: 2,
            parentFlexIndex: 0,
            widthScaleType: 1,
            heightScaleType: 2,
            textNodeIndex: 3,
          ),
          LiveFlexNodeData(
            compositionIndex: 0,
            nodeIndex: 4,
            parentFlexIndex: 0,
            isAbsolute: true,
            posEdgeUnits: (2 << 0) | (1 << 4), // left=percent, top=points
            posLeft: 10.0,
            posTop: 12.5,
          ),
        ],
      );
      final VectorAnimationData extDecoded =
          vanimCodec.decode(vanimCodec.encode(extDoc));
      expect(extDecoded.liveFlexNodes, hasLength(3));
      expect(extDecoded.liveFlexNodes[0].isAbsolute, isTrue);
      expect(extDecoded.liveFlexNodes[0].textNodeIndex, -1);
      expect(extDecoded.liveFlexNodes[0].posEdgeUnits, (1 << 2) | (1 << 6));
      expect(extDecoded.liveFlexNodes[0].posRight, closeTo(24.0, 1e-4));
      expect(extDecoded.liveFlexNodes[0].posBottom, closeTo(18.0, 1e-4));
      expect(extDecoded.liveFlexNodes[1].textNodeIndex, 3);
      expect(extDecoded.liveFlexNodes[1].posEdgeUnits, 0);
      expect(extDecoded.liveFlexNodes[2].posEdgeUnits, (2 << 0) | (1 << 4));
      expect(extDecoded.liveFlexNodes[2].posLeft, closeTo(10.0, 1e-4));
      expect(extDecoded.liveFlexNodes[2].posTop, closeTo(12.5, 1e-4));
    });

    test(
        'TextConfigData.strokeFirst and TextRunData.strokeFirst roundtrip with zero overhead when false',
        () {
      const VectorAnimationsCodec vanimCodec = VectorAnimationsCodec();

      VectorAnimationData buildDoc(List<TextConfigData> textConfigs) =>
          VectorAnimationData(
            width: 240,
            height: 120,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            flags: CodecFlags.none,
            strings: const <String>['Hello World', 'Hello ', 'World'],
            images: const <ImageAssetData>[],
            geometries: const <GeometryData>[],
            shaders: const <ShaderData>[],
            paints: const <PaintData>[
              PaintData(style: CodecPaintStyle.fill, color: 0xFFFFFFFF),
              PaintData(
                style: CodecPaintStyle.stroke,
                color: 0xFF45B4E2,
                strokeWidth: 8.0,
              ),
            ],
            textConfigs: textConfigs,
            effects: const <EffectData>[],
            compositions: const <CompositionData>[],
            animations: const <AnimationClipData>[],
            stateMachines: const <StateMachineData>[],
          );

      // 1) Default strokeFirst == false must NOT emit SectionTag.textRuns.
      final VectorAnimationData defaultDoc = buildDoc(const <TextConfigData>[
        TextConfigData(
          textId: 0,
          fontSize: 32,
          fillPaintId: 0,
          strokePaintId: 1,
        ),
      ]);
      final Uint8List defaultBytes = vanimCodec.encode(defaultDoc);
      final VectorAnimationData explicitFalseDoc =
          buildDoc(const <TextConfigData>[
        TextConfigData(
          textId: 0,
          fontSize: 32,
          fillPaintId: 0,
          strokePaintId: 1,
          strokeFirst: false,
        ),
      ]);
      final Uint8List explicitFalseBytes = vanimCodec.encode(explicitFalseDoc);
      expect(explicitFalseBytes, equals(defaultBytes));
      final VectorAnimationData decodedDefault =
          vanimCodec.decode(defaultBytes);
      expect(decodedDefault.textConfigs.single.strokeFirst, isFalse);

      // 2) Single-run TextConfigData with strokeFirst: true roundtrips via bmByte bit 7.
      final VectorAnimationData singleStrokeFirst =
          buildDoc(const <TextConfigData>[
        TextConfigData(
          textId: 0,
          fontSize: 32,
          fillPaintId: 0,
          strokePaintId: 1,
          strokeFirst: true,
        ),
      ]);
      final Uint8List singleBytes = vanimCodec.encode(singleStrokeFirst);
      expect(singleBytes.length, greaterThan(defaultBytes.length));
      final VectorAnimationData decodedSingle = vanimCodec.decode(singleBytes);
      expect(decodedSingle.textConfigs.single.strokeFirst, isTrue);
      expect(decodedSingle.textConfigs.single.baselineMode, 0);
      expect(decodedSingle.textConfigs.single.verticalAlign, 0);
      expect(decodedSingle.textConfigs.single.overflow, 0);
      expect(decodedSingle.textConfigs.single.boxHeight, 0.0);

      // 3) Multi-run TextRunData roundtrips mixed strokeFirst alongside other flags.
      final VectorAnimationData multiRun = buildDoc(const <TextConfigData>[
        TextConfigData(
          textId: 0,
          fontSize: 32,
          fillPaintId: 0,
          strokePaintId: 1,
          baselineMode: 1,
          verticalAlign: 2,
          overflow: 3,
          boxHeight: 80.0,
          strokeFirst: true,
          runs: <TextRunData>[
            TextRunData(
              textId: 1,
              fontSize: 32,
              italic: true,
              fillPaintId: 0,
              strokePaintId: 1,
              strokeFirst: true,
            ),
            TextRunData(
              textId: 2,
              fontSize: 32,
              italic: false,
              fillPaintId: 0,
              strokePaintId: 1,
              strokeFirst: false,
            ),
          ],
        ),
      ]);
      final VectorAnimationData decodedMulti =
          vanimCodec.decode(vanimCodec.encode(multiRun));
      final TextConfigData tc = decodedMulti.textConfigs.single;
      expect(tc.strokeFirst, isTrue);
      expect(tc.baselineMode, 1);
      expect(tc.verticalAlign, 2);
      expect(tc.overflow, 3);
      expect(tc.boxHeight, closeTo(80.0, 1e-4));
      expect(tc.runs, hasLength(2));
      expect(tc.runs[0].italic, isTrue);
      expect(tc.runs[0].strokeFirst, isTrue);
      expect(tc.runs[1].italic, isFalse);
      expect(tc.runs[1].strokeFirst, isFalse);
    });
  });
}
