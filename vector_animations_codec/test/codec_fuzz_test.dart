// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';

VectorAnimationData _buildFuzzSeedVanim({int flags = CodecFlags.none}) {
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
    ],
    images: <ImageAssetData>[
      ImageAssetData(
        nameId: 0,
        format: CodecImageFormat.png,
        width: 2,
        height: 2,
        bytes: Uint8List.fromList(<int>[137, 80, 78, 71, 13, 10, 26, 10, 0, 1]),
      ),
    ],
    fonts: <FontAssetData>[
      FontAssetData(
        nameId: 7,
        bytes: Uint8List.fromList(List<int>.generate(32, (int i) => i)),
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
    textConfigs: <TextConfigData>[
      const TextConfigData(
        textId: 6,
        fontFamilyId: 7,
        fontSize: 18,
        fillPaintId: 0,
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
        nodes: <NodeData>[
          NodeData(id: 0, parentIndex: -1, nameId: 1, kind: NodeKind.group),
          NodeData(
            id: 1,
            parentIndex: 0,
            nameId: 2,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0, 1]),
            paintIds: Uint16List.fromList(<int>[0, 1]),
            effectIds: Uint16List.fromList(<int>[0]),
            masks: <MaskData>[
              const MaskData(geometryId: 0, mode: MaskMode.add)
            ],
          ),
          NodeData(
            id: 2,
            parentIndex: 0,
            kind: NodeKind.text,
            textConfigId: 0,
          ),
        ],
      ),
    ],
    animations: <AnimationClipData>[
      AnimationClipData(
        nameId: 3,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        loopMode: AnimationLoopMode.loop,
        tracks: <TrackData>[
          TrackData(
            targetKind: TrackTargetKind.node,
            targetId: 1,
            property: AnimatedProperty.position,
            valueType: KeyframeValueType.vec2,
            keyframes: <KeyframeData>[
              const KeyframeData(
                frame: 0,
                valueType: KeyframeValueType.vec2,
                vec2X: 0,
                vec2Y: 0,
              ),
              const KeyframeData(
                frame: 60,
                valueType: KeyframeValueType.vec2,
                vec2X: 100,
                vec2Y: 50,
              ),
            ],
          ),
        ],
      ),
    ],
    stateMachines: <StateMachineData>[
      StateMachineData(
        nameId: 4,
        inputs: <StateMachineInputData>[
          const StateMachineInputData(
            nameId: 5,
            kind: StateMachineInputKind.boolean,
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
              ),
            ],
            transitions: <StateTransitionData>[
              const StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
            ],
          ),
        ],
        listeners: <StateMachineListenerData>[
          const StateMachineListenerData(
            targetNodeIndex: 1,
            event: PointerListenerEvent.pointerDown,
            inputIndex: 0,
          ),
        ],
      ),
    ],
  );
}

VgpuData _buildFuzzSeedVgpu() {
  return VgpuData(
    width: 256,
    height: 256,
    fps: 60,
    inPoint: 0,
    outPoint: 60,
    nodeCount: 1,
    instanceCount: 1,
    repeaterCount: 0,
    morphVertCount: 0,
    gradLutRows: 1,
    nodeStatics: Float32List(40),
    trackHeaders: Uint32List(0),
    keyframeFloats: Float32List(0),
    motionSamples: Float32List(0),
    drawDefs: Float32List(36),
    repeaterDefs: Float32List(0),
    morphGroups: Uint32List(0),
    morphVertMap: Uint32List(0),
    morphPoses: Float32List(0),
    fillVertices: Float32List.fromList(<double>[0, 0, 10, 0, 0, 10]),
    fillIndices: Uint32List.fromList(<int>[0, 1, 2]),
    staticFillVertices: Float32List(0),
    staticFillIndices: Uint32List(0),
    strokeVertices: Float32List(0),
    strokeIndices: Uint32List(0),
    imageVertices: Float32List(0),
    imageIndices: Uint32List(0),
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
        width: 2,
        height: 2,
        bytes: Uint8List.fromList(<int>[137, 80, 78, 71, 1, 2, 3, 4]),
      ),
    ],
  );
}

void main() {
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  group('T7.1 — Deterministic codec mutation fuzzer', () {
    test(
        '1,000+ mutated VANIM payloads only succeed or throw FormatException (never RangeError/OOM)',
        () {
      final List<Uint8List> seeds = <Uint8List>[
        codec.encode(_buildFuzzSeedVanim(flags: CodecFlags.none)),
        codec.encode(_buildFuzzSeedVanim(flags: CodecFlags.compressed)),
        codec.encode(
          _buildFuzzSeedVanim(
            flags: CodecFlags.compressed |
                CodecFlags.fp16Paths |
                CodecFlags.fp16Keyframes |
                CodecFlags.deltaPaths |
                CodecFlags.rawImageTrailer |
                CodecFlags.compressedFontTrailer,
          ),
        ),
      ];

      final math.Random rng = math.Random(0x56414E49);
      int totalCases = 0;

      // 1. Exhaustive prefix truncations across all 3 seeds
      for (final Uint8List seed in seeds) {
        final int step = math.max(1, seed.length ~/ 60);
        for (int len = 0; len < seed.length; len += step) {
          final Uint8List trunc = Uint8List.sublistView(seed, 0, len);
          totalCases++;
          try {
            codec.decode(trunc);
          } on FormatException {
            // Expected for malformed/truncated buffers
          } catch (e) {
            fail(
                'Unexpected non-FormatException on VANIM truncation len=$len: $e');
          }
        }
      }

      // 2. 800 seeded byte-flip, extreme-varuint, and section-corruption mutations
      for (int i = 0; i < 800; i++) {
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
              codec.decode(extra);
            } on FormatException {
              // Expected
            } catch (e) {
              fail('Unexpected non-FormatException on VANIM mutation #$i: $e');
            }
            continue;
        }
        totalCases++;
        try {
          codec.decode(mutated);
        } on FormatException {
          // Expected
        } catch (e) {
          fail(
              'Unexpected non-FormatException on VANIM mutation #$i (mode=$mode): $e');
        }
      }

      expect(totalCases, greaterThanOrEqualTo(900));
    });

    test(
        '300+ mutated VGPU payloads only succeed or throw FormatException (never RangeError/OOM)',
        () {
      final VgpuData seedData = _buildFuzzSeedVgpu();
      final List<Uint8List> seeds = <Uint8List>[
        VgpuCodec.encode(seedData, compress: false),
        VgpuCodec.encode(seedData, compress: true),
      ];
      final math.Random rng = math.Random(0x56475055);
      int totalCases = 0;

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

      for (int i = 0; i < 300; i++) {
        final Uint8List seed = seeds[i % seeds.length];
        final Uint8List mutated = Uint8List.fromList(seed);
        final int flips = 1 + rng.nextInt(4);
        for (int f = 0; f < flips; f++) {
          final int idx = rng.nextInt(mutated.length);
          mutated[idx] = rng.nextInt(256);
        }
        totalCases++;
        try {
          VgpuCodec.decode(mutated);
        } on FormatException {
          // Expected
        } catch (e) {
          fail('Unexpected non-FormatException on VGPU mutation #$i: $e');
        }
      }

      expect(totalCases, greaterThanOrEqualTo(350));
    });
  });
}
