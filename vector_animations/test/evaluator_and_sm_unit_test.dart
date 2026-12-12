// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';

Future<CompiledAnimation> _compile(VectorAnimationData data) async {
  return CompiledAnimation.fromBytes(
      const VectorAnimationsCodec().encode(data));
}

VectorAnimationData _minimalDoc({
  int flags = 0,
  List<String> strings = const <String>['Main'],
  List<CompositionData>? compositions,
  List<GeometryData> geometries = const <GeometryData>[],
  List<PaintData> paints = const <PaintData>[],
  List<EffectData> effects = const <EffectData>[],
  List<ShaderData> shaders = const <ShaderData>[],
  List<TextConfigData> textConfigs = const <TextConfigData>[],
  List<AnimationClipData> animations = const <AnimationClipData>[],
  List<StateMachineData> stateMachines = const <StateMachineData>[],
  List<ViewModelDefData> viewModels = const <ViewModelDefData>[],
  List<ViewModelInstanceData> viewModelInstances =
      const <ViewModelInstanceData>[],
  List<int> compositionViewModelIds = const <int>[],
  List<DataBindData> dataBindings = const <DataBindData>[],
  List<VmTransitionConditionData> vmTransitionConditions =
      const <VmTransitionConditionData>[],
  List<VmListenerActionData> vmListenerActions = const <VmListenerActionData>[],
  List<NestedStateMachineData> nestedStateMachines =
      const <NestedStateMachineData>[],
  List<LiveConstraintData> liveConstraints = const <LiveConstraintData>[],
}) {
  return VectorAnimationData(
    flags: flags,
    width: 100,
    height: 100,
    fps: 60,
    inPoint: 0,
    outPoint: 60,
    strings: strings,
    compositions: compositions ??
        <CompositionData>[
          const CompositionData(
            nameId: 0,
            width: 100,
            height: 100,
            nodes: <NodeData>[NodeData(id: 0, kind: NodeKind.group)],
          ),
        ],
    geometries: geometries,
    paints: paints,
    effects: effects,
    images: const <ImageAssetData>[],
    shaders: shaders,
    textConfigs: textConfigs,
    animations: animations,
    stateMachines: stateMachines,
    viewModels: viewModels,
    viewModelInstances: viewModelInstances,
    compositionViewModelIds: compositionViewModelIds,
    dataBindings: dataBindings,
    vmTransitionConditions: vmTransitionConditions,
    vmListenerActions: vmListenerActions,
    nestedStateMachines: nestedStateMachines,
    liveConstraints: liveConstraints,
  );
}

void main() {
  group('AnimationEvaluator fixes (T3.3)', () {
    test(
        'DataBindTargetKind.shaderGradStartY updates startY and sets dirty = true',
        () async {
      final VectorAnimationData data = _minimalDoc(
        strings: const <String>['Main', 'VM', 'gradY', 'inst'],
        shaders: <ShaderData>[
          ShaderData(
            kind: ShaderKind.linearGradient,
            startX: 0,
            startY: 10,
            endX: 100,
            endY: 100,
            colors: Uint32List.fromList(<int>[0xFFFF0000, 0xFF0000FF]),
            stops: Float32List.fromList(<double>[0.0, 1.0]),
          ),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
              fps: 60, inPoint: 0, outPoint: 60, tracks: <TrackData>[]),
        ],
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
        viewModelInstances: const <ViewModelInstanceData>[
          ViewModelInstanceData(
            nameId: 3,
            viewModelIndex: 0,
            values: <ViewModelInstanceValueData>[
              ViewModelInstanceValueData(propertyIndex: 0, numberValue: 42.5),
            ],
          ),
        ],
        compositionViewModelIds: const <int>[0],
        dataBindings: <DataBindData>[
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.shaderGradStartY,
            targetId: 0,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
          ),
        ],
      );
      final CompiledAnimation anim = await _compile(data);
      final AnimationEvaluator eval = AnimationEvaluator(anim);

      eval.evaluateClip(0, 0);
      expect(eval.shaderStates[0].startY, closeTo(42.5, 1e-4));
      expect(eval.shaderStates[0].dirty, isTrue);

      eval.viewModelRuntime!.setNumber(<int>[0, 0], 88.0);
      eval.shaderStates[0].dirty = false;
      eval.applyDataBindings(0);
      expect(eval.shaderStates[0].startY, closeTo(88.0, 1e-4));
      expect(eval.shaderStates[0].dirty, isTrue);

      anim.dispose();
    });

    test(
        'GeometryKind.polystar position/positionX/positionY write params[2..3] without clobbering isStar/points',
        () async {
      final VectorAnimationData data = _minimalDoc(
        geometries: <GeometryData>[
          GeometryData.polystar(
            isStar: true,
            points: 5,
            cx: 10,
            cy: 20,
            outerRadius: 50,
            innerRadius: 25,
          ),
          GeometryData.polystar(
            isStar: false,
            points: 6,
            cx: 5,
            cy: 15,
            outerRadius: 40,
            innerRadius: 20,
          ),
          GeometryData.rect(x: 0, y: 0, width: 20, height: 30),
          GeometryData.ellipse(cx: 0, cy: 0, rx: 10, ry: 20),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.geometry,
                targetId: 0,
                property: AnimatedProperty.position,
                valueType: KeyframeValueType.vec2,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.vec2,
                    vec2X: 10,
                    vec2Y: 20,
                  ),
                  KeyframeData(
                    frame: 60,
                    valueType: KeyframeValueType.vec2,
                    vec2X: 110,
                    vec2Y: 220,
                  ),
                ],
              ),
              TrackData(
                targetKind: TrackTargetKind.geometry,
                targetId: 1,
                property: AnimatedProperty.positionX,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 5),
                  KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 105),
                ],
              ),
              TrackData(
                targetKind: TrackTargetKind.geometry,
                targetId: 1,
                property: AnimatedProperty.positionY,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 15),
                  KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 215),
                ],
              ),
              TrackData(
                targetKind: TrackTargetKind.geometry,
                targetId: 2,
                property: AnimatedProperty.position,
                valueType: KeyframeValueType.vec2,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.vec2,
                      vec2X: 0,
                      vec2Y: 0),
                  KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.vec2,
                      vec2X: 40,
                      vec2Y: 60),
                ],
              ),
              TrackData(
                targetKind: TrackTargetKind.geometry,
                targetId: 3,
                property: AnimatedProperty.positionX,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0),
                  KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 80),
                ],
              ),
              TrackData(
                targetKind: TrackTargetKind.geometry,
                targetId: 3,
                property: AnimatedProperty.positionY,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0),
                  KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 90),
                ],
              ),
            ],
          ),
        ],
      );
      final CompiledAnimation anim = await _compile(data);
      final AnimationEvaluator eval = AnimationEvaluator(anim);

      eval.evaluateClip(0, 30);
      final Float32List p0 = eval.geometryParamOverrides[0]!;
      expect(p0[0], closeTo(1.0, 1e-4)); // isStar preserved
      expect(p0[1], closeTo(5.0, 1e-4)); // points preserved
      expect(p0[2], closeTo(60.0, 1e-4)); // cx
      expect(p0[3], closeTo(120.0, 1e-4)); // cy

      final Float32List p1 = eval.geometryParamOverrides[1]!;
      expect(p1[0], closeTo(0.0, 1e-4)); // isStar preserved
      expect(p1[1], closeTo(6.0, 1e-4)); // points preserved
      expect(p1[2], closeTo(55.0, 1e-4)); // cx
      expect(p1[3], closeTo(115.0, 1e-4)); // cy

      final Float32List rectP = eval.geometryParamOverrides[2]!;
      expect(rectP[0], closeTo(20.0, 1e-4));
      expect(rectP[1], closeTo(30.0, 1e-4));

      final Float32List ellP = eval.geometryParamOverrides[3]!;
      expect(ellP[0], closeTo(40.0, 1e-4));
      expect(ellP[1], closeTo(45.0, 1e-4));

      anim.dispose();
    });

    test(
        'evaluateComposition keys track indices per clip instead of hardcoding animations.first',
        () async {
      final VectorAnimationData data = _minimalDoc(
        strings: const <String>['Root', 'Sub', 'Clip0', 'Clip1'],
        compositions: const <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 100,
            height: 100,
            nodes: <NodeData>[
              NodeData(id: 0, kind: NodeKind.precomp, precompIndex: 1),
            ],
          ),
          CompositionData(
            nameId: 1,
            width: 100,
            height: 100,
            nodes: <NodeData>[
              NodeData(id: 0, kind: NodeKind.group),
            ],
          ),
        ],
        animations: const <AnimationClipData>[
          // Clip 0: 3 tracks (comp 0 at idx 0, comp 1 posX at idx 1 & 2)
          AnimationClipData(
            nameId: 2,
            compositionIndex: 0,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.node,
                compositionIndex: 0,
                targetId: 0,
                property: AnimatedProperty.opacity,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 1.0),
                ],
              ),
              TrackData(
                targetKind: TrackTargetKind.node,
                compositionIndex: 1,
                targetId: 0,
                property: AnimatedProperty.positionX,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0.0),
                  KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 100.0),
                ],
              ),
              TrackData(
                targetKind: TrackTargetKind.node,
                compositionIndex: 1,
                targetId: 0,
                property: AnimatedProperty.rotation,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0.0),
                  KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 2.0),
                ],
              ),
            ],
          ),
          // Clip 1: only 1 track (at idx 0!) animating comp 1 posY.
          // Hardcoding Clip 0's track indices [1, 2] would RangeError here!
          AnimationClipData(
            nameId: 3,
            compositionIndex: 0,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.node,
                compositionIndex: 1,
                targetId: 0,
                property: AnimatedProperty.positionY,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0.0),
                  KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 200.0),
                ],
              ),
            ],
          ),
        ],
      );
      final CompiledAnimation anim = await _compile(data);
      final AnimationEvaluator eval = AnimationEvaluator(anim);

      eval.evaluateClip(1, 0);
      eval.evaluateComposition(1, 30);
      expect(eval.nodeStatesByComp[1][0].posY, closeTo(100.0, 1e-4));
      expect(eval.nodeStatesByComp[1][0].posX, closeTo(0.0, 1e-4));

      eval.evaluateClip(0, 0);
      eval.evaluateComposition(1, 30);
      expect(eval.nodeStatesByComp[1][0].posX, closeTo(50.0, 1e-4));
      expect(eval.nodeStatesByComp[1][0].rotation, closeTo(1.0, 1e-4));
      expect(eval.nodeStatesByComp[1][0].posY, closeTo(0.0, 1e-4));

      anim.dispose();
    });

    test(
        'TrackTargetKind.effect supports AnimatedProperty.opacity on fillOverlay, tint, and dropShadow',
        () async {
      final VectorAnimationData data = _minimalDoc(
        effects: <EffectData>[
          EffectData(
            kind: EffectKind.fillOverlay,
            params: Float32List.fromList(<double>[0.1]),
            intParams: Uint32List.fromList(<int>[0xFFFF0000]),
          ),
          EffectData(
            kind: EffectKind.tint,
            params: Float32List.fromList(<double>[0.0]),
            intParams: Uint32List.fromList(<int>[0xFF000000, 0xFFFFFFFF]),
          ),
          EffectData(
            kind: EffectKind.dropShadow,
            params: Float32List.fromList(<double>[4.0, 4.0, 2.0]),
            intParams: Uint32List.fromList(<int>[0xFF123456]),
          ),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.effect,
                targetId: 0,
                property: AnimatedProperty.opacity,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0.2),
                  KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0.8),
                ],
              ),
              TrackData(
                targetKind: TrackTargetKind.effect,
                targetId: 1,
                property: AnimatedProperty.opacity,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0.0),
                  KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 1.0),
                ],
              ),
              TrackData(
                targetKind: TrackTargetKind.effect,
                targetId: 2,
                property: AnimatedProperty.opacity,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0.0),
                  KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 1.0),
                ],
              ),
            ],
          ),
        ],
      );
      final CompiledAnimation anim = await _compile(data);
      final AnimationEvaluator eval = AnimationEvaluator(anim);

      eval.evaluateClip(0, 30);
      expect(eval.effectStates[0].params[0], closeTo(0.5, 1e-4));
      expect(eval.effectStates[1].params[0], closeTo(0.5, 1e-4));
      final int? shadowColor = eval.effectStates[2].colorOverride;
      expect(shadowColor, isNotNull);
      expect(shadowColor! & 0x00FFFFFF, equals(0x00123456));
      expect((shadowColor >>> 24) & 0xFF, closeTo(128, 1));

      anim.dispose();
    });

    test(
        'partial-mix dashArray and gradientStops blend from base values instead of snapping',
        () async {
      final VectorAnimationData data = _minimalDoc(
        strings: const <String>['Main', 'SM', 'L', 'A', 'B', 'Go'],
        paints: <PaintData>[
          PaintData(
            style: CodecPaintStyle.stroke,
            color: 0xFFFFFFFF,
            strokeWidth: 4.0,
            dashArray: Float32List.fromList(<double>[10.0, 4.0]),
          ),
        ],
        shaders: <ShaderData>[
          // Shader 0: same stop count (2 stops)
          ShaderData(
            kind: ShaderKind.linearGradient,
            startX: 0,
            startY: 0,
            endX: 100,
            endY: 0,
            colors: Uint32List.fromList(<int>[0xFF000000, 0xFF000000]),
            stops: Float32List.fromList(<double>[0.0, 1.0]),
          ),
          // Shader 1: different stop count (2 static stops -> 3 target stops)
          ShaderData(
            kind: ShaderKind.linearGradient,
            startX: 0,
            startY: 0,
            endX: 100,
            endY: 0,
            colors: Uint32List.fromList(<int>[0xFF000000, 0xFFFF0000]),
            stops: Float32List.fromList(<double>[0.0, 1.0]),
          ),
        ],
        animations: <AnimationClipData>[
          // Clip A: empty (leaves static base dashArray [10,4] and static shaders)
          const AnimationClipData(
            nameId: 3,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[],
          ),
          // Clip B: keys dashArray [20, 12] and white gradient stops
          AnimationClipData(
            nameId: 4,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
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
                    floatListValue: Float32List.fromList(<double>[20.0, 12.0]),
                  ),
                ],
              ),
              TrackData(
                targetKind: TrackTargetKind.shader,
                targetId: 0,
                property: AnimatedProperty.gradientStops,
                valueType: KeyframeValueType.floatList,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: Float32List.fromList(<double>[
                      0.2,
                      1.0,
                      1.0,
                      1.0,
                      1.0,
                      0.8,
                      1.0,
                      1.0,
                      1.0,
                      1.0,
                    ]),
                  ),
                ],
              ),
              TrackData(
                targetKind: TrackTargetKind.shader,
                targetId: 1,
                property: AnimatedProperty.gradientStops,
                valueType: KeyframeValueType.floatList,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: Float32List.fromList(<double>[
                      0.0,
                      1.0,
                      1.0,
                      1.0,
                      1.0,
                      0.5,
                      1.0,
                      1.0,
                      1.0,
                      1.0,
                      1.0,
                      1.0,
                      1.0,
                      1.0,
                      1.0,
                    ]),
                  ),
                ],
              ),
            ],
          ),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 1,
            inputs: <StateMachineInputData>[
              StateMachineInputData(
                  nameId: 5, kind: StateMachineInputKind.trigger),
            ],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 2,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                      kind: StateKind.animation, nameId: 3, animationIndex: 0),
                  StateData(
                      kind: StateKind.animation, nameId: 4, animationIndex: 1),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                  StateTransitionData(
                    fromStateIndex: 1,
                    toStateIndex: 2,
                    durationSeconds: 1.0,
                    conditions: <TransitionConditionData>[
                      TransitionConditionData(
                          inputIndex: 0, op: ConditionOp.equal),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      final CompiledAnimation anim = await _compile(data);
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final StateMachineRunner sm = eval.createStateMachineRunner(0);
      eval.stateMachine = sm;

      eval.advanceStateMachine(0.0);
      sm.fireTrigger('Go');
      eval.advanceStateMachine(0.0); // starts crossfade (mix = 0)
      eval.advanceStateMachine(0.5); // 50% crossfade (mix = 0.5)

      // dashArray blends [10, 4] -> [20, 12] at 0.5 => [15, 8]
      expect(eval.paintStates[0].dashArray, isNotNull);
      expect(eval.paintStates[0].dashArray![0], closeTo(15.0, 1e-3));
      expect(eval.paintStates[0].dashArray![1], closeTo(8.0, 1e-3));

      // gradientStops (same count) blends [0.0, 1.0] -> [0.2, 0.8] => [0.1, 0.9]
      // and black 0xFF000000 -> white 0xFFFFFFFF => ~0xFF808080
      expect(eval.shaderStates[0].stops![0], closeTo(0.1, 1e-3));
      expect(eval.shaderStates[0].stops![1], closeTo(0.9, 1e-3));
      final int c0 = eval.shaderStates[0].colors![0];
      expect((c0 >>> 16) & 0xFF, closeTo(128, 2));
      expect((c0 >>> 8) & 0xFF, closeTo(128, 2));
      expect(c0 & 0xFF, closeTo(128, 2));

      // gradientStops (different count): stop 1 at offset 0.5 sampled from
      // black->red is ~0xFF800000; 50% blend with white 0xFFFFFFFF is ~0xFFC08080.
      final int c1Mid = eval.shaderStates[1].colors![1];
      expect((c1Mid >>> 16) & 0xFF, closeTo(192, 3));
      expect((c1Mid >>> 8) & 0xFF, closeTo(128, 3));
      expect(c1Mid & 0xFF, closeTo(128, 3));

      anim.dispose();
    });

    test(
        'crossfade snapshot captures and restores motionPathProgress, timeRemap, flexOffsetX/Y, dashArray, and textRunModifiers',
        () async {
      final VectorAnimationData data = _minimalDoc(
        strings: const <String>['Main', 'SM', 'L', 'A', 'B', 'Go', 'Hello'],
        paints: <PaintData>[
          PaintData(
            style: CodecPaintStyle.stroke,
            color: 0xFFFFFFFF,
            strokeWidth: 2.0,
            dashArray: Float32List.fromList(<double>[2.0, 2.0]),
          ),
        ],
        textConfigs: const <TextConfigData>[
          TextConfigData(textId: 6, fontFamilyId: 6, fontSize: 16),
        ],
        animations: <AnimationClipData>[
          // Clip A sets non-default values on all 6 properties
          AnimationClipData(
            nameId: 3,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[
              const TrackData(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.motionPathProgress,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0.2),
                ],
              ),
              const TrackData(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.timeRemap,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 1.5),
                ],
              ),
              const TrackData(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.flexOffsetX,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 10.0),
                  KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 10.0),
                ],
              ),
              const TrackData(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.flexOffsetY,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 20.0),
                  KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 20.0),
                ],
              ),
              TrackData(
                targetKind: TrackTargetKind.paint,
                targetId: 0,
                property: AnimatedProperty.dashArray,
                valueType: KeyframeValueType.floatList,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: Float32List.fromList(<double>[10.0, 20.0]),
                  ),
                ],
              ),
              const TrackData(
                targetKind: TrackTargetKind.textRun,
                targetId: 0, // cfgId=0, runIdx=0
                property: AnimatedProperty.positionX,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 10.0),
                ],
              ),
              const TrackData(
                targetKind: TrackTargetKind.textRun,
                targetId: 0,
                property: AnimatedProperty.opacity,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0.2),
                ],
              ),
            ],
          ),
          // Clip B sets different targets
          AnimationClipData(
            nameId: 4,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[
              const TrackData(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.motionPathProgress,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0.8),
                ],
              ),
              const TrackData(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.flexOffsetX,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 50.0),
                  KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 50.0),
                ],
              ),
              const TrackData(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.flexOffsetY,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 60.0),
                  KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 60.0),
                ],
              ),
              TrackData(
                targetKind: TrackTargetKind.paint,
                targetId: 0,
                property: AnimatedProperty.dashArray,
                valueType: KeyframeValueType.floatList,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: Float32List.fromList(<double>[30.0, 40.0]),
                  ),
                ],
              ),
              const TrackData(
                targetKind: TrackTargetKind.textRun,
                targetId: 0,
                property: AnimatedProperty.positionX,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 50.0),
                ],
              ),
              const TrackData(
                targetKind: TrackTargetKind.textRun,
                targetId: 0,
                property: AnimatedProperty.opacity,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 1.0),
                ],
              ),
            ],
          ),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 1,
            inputs: <StateMachineInputData>[
              StateMachineInputData(
                  nameId: 5, kind: StateMachineInputKind.trigger),
            ],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 2,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                      kind: StateKind.animation, nameId: 3, animationIndex: 0),
                  StateData(
                      kind: StateKind.animation, nameId: 4, animationIndex: 1),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                  StateTransitionData(
                    fromStateIndex: 1,
                    toStateIndex: 2,
                    durationSeconds: 0.4,
                    conditions: <TransitionConditionData>[
                      TransitionConditionData(
                          inputIndex: 0, op: ConditionOp.equal),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      final CompiledAnimation anim = await _compile(data);
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final StateMachineRunner sm = eval.createStateMachineRunner(0);
      eval.stateMachine = sm;

      // Settle in State A
      eval.advanceStateMachine(0.1);
      expect(
          eval.nodeStatesByComp[0][0].motionPathProgress, closeTo(0.2, 1e-4));
      expect(eval.nodeStatesByComp[0][0].timeRemapSeconds, closeTo(1.5, 1e-4));
      expect(eval.nodeStatesByComp[0][0].posX, closeTo(10.0, 1e-4));
      expect(eval.nodeStatesByComp[0][0].posY, closeTo(20.0, 1e-4));
      expect(eval.paintStates[0].dashArray![0], closeTo(10.0, 1e-4));
      expect(eval.textRunModifiers[(0, 0)]!.dx, closeTo(10.0, 1e-4));
      expect(eval.textRunModifiers[(0, 0)]!.opacity, closeTo(0.2, 1e-4));

      // Trigger 0.4s crossfade to B; advance two 0.1s ticks (25% then 50%).
      // Without snapshot restore, repeated partial mixes would compound!
      sm.fireTrigger('Go');
      eval.advanceStateMachine(0.0); // mix = 0.0
      eval.advanceStateMachine(0.1); // mix = 0.25
      eval.advanceStateMachine(0.1); // mix = 0.50

      expect(
          eval.nodeStatesByComp[0][0].motionPathProgress, closeTo(0.5, 1e-3));
      expect(eval.nodeStatesByComp[0][0].timeRemapSeconds, closeTo(1.5, 1e-3));
      expect(eval.nodeStatesByComp[0][0].posX, closeTo(30.0, 1e-3));
      expect(eval.nodeStatesByComp[0][0].posY, closeTo(40.0, 1e-3));
      expect(eval.paintStates[0].dashArray![0], closeTo(20.0, 1e-3));
      expect(eval.paintStates[0].dashArray![1], closeTo(30.0, 1e-3));
      expect(eval.textRunModifiers[(0, 0)]!.dx, closeTo(30.0, 1e-3));
      expect(eval.textRunModifiers[(0, 0)]!.opacity, closeTo(0.6, 1e-3));

      anim.dispose();
    });

    test('fastEasingHints LUT cache is bounded and collision-free', () async {
      final List<TrackData> tracks = <TrackData>[];
      final List<NodeData> nodes = <NodeData>[];
      const int curveCount = 320;
      for (int i = 0; i < curveCount; i++) {
        nodes.add(NodeData(id: i, kind: NodeKind.group));
        final double x1 = 0.05 + (i % 40) * 0.022;
        final double y1 = -0.3 + (i ~/ 40) * 0.2;
        final double x2 = 0.95 - (i % 20) * 0.04;
        final double y2 = 1.2 - (i ~/ 32) * 0.1;
        tracks.add(
          TrackData(
            targetKind: TrackTargetKind.node,
            targetId: i,
            property: AnimatedProperty.positionX,
            valueType: KeyframeValueType.scalar,
            keyframes: <KeyframeData>[
              KeyframeData(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                interpolation: InterpolationMode.cubicBezier,
                easingX1: x1,
                easingY1: y1,
                easingX2: x2,
                easingY2: y2,
                scalarValue: 0.0,
              ),
              const KeyframeData(
                frame: 60,
                valueType: KeyframeValueType.scalar,
                scalarValue: 100.0,
              ),
            ],
          ),
        );
      }
      final VectorAnimationData data = _minimalDoc(
        flags: CodecFlags.fastEasingHints,
        compositions: <CompositionData>[
          CompositionData(nameId: 0, width: 100, height: 100, nodes: nodes),
        ],
        animations: <AnimationClipData>[
          AnimationClipData(fps: 60, inPoint: 0, outPoint: 60, tracks: tracks),
        ],
      );
      final CompiledAnimation anim = await _compile(data);
      final AnimationEvaluator eval = AnimationEvaluator(anim);

      eval.evaluateClip(0, 30);
      expect(
        eval.easingLutCacheSize,
        lessThanOrEqualTo(AnimationEvaluator.maxEasingLutEntries),
      );
      expect(
        eval.easingLutCacheSize,
        equals(AnimationEvaluator.maxEasingLutEntries),
      );

      // Verify LUT-accelerated outputs match exact solveCubicBezierY closely
      // for distinct curves (zero hash collisions).
      for (int i = 0; i < 20; i++) {
        final KeyframeData kf = tracks[i].keyframes.first;
        final double exact = AnimationEvaluator.solveCubicBezierY(
              0.5,
              kf.easingX1,
              kf.easingY1,
              kf.easingX2,
              kf.easingY2,
            ) *
            100.0;
        expect(eval.nodeStatesByComp[0][i].posX, closeTo(exact, 0.5));
      }

      anim.dispose();
    });

    test('LiveConstraintKind.inverseLocal includes target skew and skewAxis',
        () async {
      const double posX = 35.0;
      const double posY = -12.0;
      const double anchorX = 10.0;
      const double anchorY = 5.0;
      const double scaleX = 1.4;
      const double scaleY = 0.75;
      const double rot = 0.6;
      const double skew = 0.45;
      const double skewAxis = 0.3;

      final VectorAnimationData data = _minimalDoc(
        compositions: const <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 100,
            height: 100,
            nodes: <NodeData>[
              NodeData(
                id: 0,
                kind: NodeKind.group,
                transform: TransformData(
                  posX: posX,
                  posY: posY,
                  anchorX: anchorX,
                  anchorY: anchorY,
                  scaleX: scaleX,
                  scaleY: scaleY,
                  rotation: rot,
                  skew: skew,
                  skewAxis: skewAxis,
                ),
              ),
              NodeData(id: 1, kind: NodeKind.group),
            ],
          ),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
              fps: 60, inPoint: 0, outPoint: 60, tracks: <TrackData>[]),
        ],
        liveConstraints: const <LiveConstraintData>[
          LiveConstraintData(
            compositionIndex: 0,
            kind: LiveConstraintKind.inverseLocal,
            ownerNodeIndex: 1,
            targetNodeIndex: 0,
          ),
        ],
      );
      final CompiledAnimation anim = await _compile(data);
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      eval.evaluateClip(0, 0);

      final Float32List? inv = eval.nodeStatesByComp[0][1].affineMatrix;
      expect(inv, isNotNull);

      // Compute exact forward matrix matching _computeSkinNodeWorld
      final double cr = math.cos(rot), sr = math.sin(rot);
      final double ca = math.cos(skewAxis), sa = math.sin(skewAxis);
      final double ts = math.tan(skew);
      final double m00 = ca * ca - ca * sa * ts + sa * sa;
      final double m10 = sa * ca - sa * sa * ts - ca * sa;
      final double m01 = -ca * sa + ca * ca * ts + sa * ca;
      final double m11 = -sa * sa + sa * ca * ts + ca * ca;
      final double a = (cr * m00 - sr * m10) * scaleX;
      final double b = (sr * m00 + cr * m10) * scaleX;
      final double c = (cr * m01 - sr * m11) * scaleY;
      final double d = (sr * m01 + cr * m11) * scaleY;
      final double tx = posX - (a * anchorX + c * anchorY);
      final double ty = posY - (b * anchorX + d * anchorY);

      // Verify M_target * M_inv == Identity
      final double ia = inv![0], ib = inv[1], ic = inv[2], id = inv[3];
      final double itx = inv[4], ity = inv[5];
      expect(a * ia + c * ib, closeTo(1.0, 1e-4));
      expect(b * ia + d * ib, closeTo(0.0, 1e-4));
      expect(a * ic + c * id, closeTo(0.0, 1e-4));
      expect(b * ic + d * id, closeTo(1.0, 1e-4));
      expect(a * itx + c * ity + tx, closeTo(0.0, 1e-3));
      expect(b * itx + d * ity + ty, closeTo(0.0, 1e-3));

      anim.dispose();
    });

    test(
      'evaluateClip fast-path matches full resetToStatic across static & animated nodes (T3.5)',
      () async {
        final VectorAnimationData data = _minimalDoc(
          paints: const <PaintData>[
            PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
            PaintData(style: CodecPaintStyle.fill, color: 0xFF00FF00),
          ],
          compositions: const <CompositionData>[
            CompositionData(
              nameId: 0,
              width: 100,
              height: 100,
              nodes: <NodeData>[
                NodeData(
                  id: 0,
                  kind: NodeKind.shape,
                  transform: TransformData(posX: 10.0, posY: 20.0),
                ),
                NodeData(
                  id: 1,
                  kind: NodeKind.shape,
                  transform: TransformData(posX: 50.0, posY: 60.0),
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
                  targetId: 0,
                  property: AnimatedProperty.positionX,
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
                      scalarValue: 100.0,
                    ),
                  ],
                ),
                TrackData(
                  compositionIndex: 0,
                  targetKind: TrackTargetKind.paint,
                  targetId: 0,
                  property: AnimatedProperty.color,
                  valueType: KeyframeValueType.color,
                  keyframes: <KeyframeData>[
                    KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.color,
                      intValue: 0xFFFF0000,
                    ),
                    KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.color,
                      intValue: 0xFF0000FF,
                    ),
                  ],
                ),
              ],
            ),
          ],
        );
        final CompiledAnimation anim = await _compile(data);
        final AnimationEvaluator fastEval = AnimationEvaluator(anim);
        final AnimationEvaluator refEval = AnimationEvaluator(anim);

        for (final double f in <double>[0, 15, 30, 30, 45, 10, 60, 0]) {
          fastEval.evaluateClip(0, f);
          refEval.resetToStatic();
          refEval.evaluateClip(0, f);

          expect(
            fastEval.nodeStatesByComp[0][0].posX,
            closeTo(refEval.nodeStatesByComp[0][0].posX, 1e-6),
          );
          expect(
            fastEval.nodeStatesByComp[0][0].posY,
            closeTo(refEval.nodeStatesByComp[0][0].posY, 1e-6),
          );
          expect(
            fastEval.nodeStatesByComp[0][1].posX,
            equals(50.0),
          );
          expect(
            fastEval.paintStates[0].color,
            equals(refEval.paintStates[0].color),
          );
          expect(
            fastEval.paintStates[1].color,
            equals(0xFF00FF00),
          );
        }
        anim.dispose();
      },
    );
  });

  group('StateMachineRunner timing, speed & VM events (T3.3)', () {
    test(
        'StateData.speed honored in spilledTime, _exitTimeMet, and negative-speed playback',
        () {
      final VectorAnimationData data = _minimalDoc(
        strings: const <String>[
          'Main',
          'SM',
          'L',
          'FastOne',
          'NegTwo',
          'LoopThree'
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
            nameId: 3,
            fps: 60,
            inPoint: 0,
            outPoint: 60, // 1.0s at 1x -> 0.5s at 2x
            loopMode: AnimationLoopMode.oneShot,
            tracks: <TrackData>[],
          ),
          AnimationClipData(
            nameId: 4,
            fps: 60,
            inPoint: 0,
            outPoint: 60, // 1.0s at 1x -> 0.5s at -2x
            loopMode: AnimationLoopMode.oneShot,
            tracks: <TrackData>[],
          ),
          AnimationClipData(
            nameId: 5,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            loopMode: AnimationLoopMode.loop,
            tracks: <TrackData>[],
          ),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 1,
            inputs: <StateMachineInputData>[],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 2,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                    kind: StateKind.animation,
                    nameId: 3,
                    animationIndex: 0,
                    speed: 2.0,
                  ),
                  StateData(
                    kind: StateKind.animation,
                    nameId: 4,
                    animationIndex: 1,
                    speed: -2.0,
                  ),
                  StateData(
                    kind: StateKind.animation,
                    nameId: 5,
                    animationIndex: 2,
                    speed: -1.0,
                  ),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                  StateTransitionData(
                    fromStateIndex: 1,
                    toStateIndex: 2,
                    hasExitTime: true,
                    exitTimeNormalized: 1.0,
                  ),
                  StateTransitionData(
                    fromStateIndex: 2,
                    toStateIndex: 3,
                    hasExitTime: true,
                    exitTimeNormalized: 1.0,
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final StateMachineRunner sm =
          StateMachineRunner(data, data.stateMachines.single);
      expect(sm.activeStateName, 'FastOne');

      // 0.25s < 0.5s: stays in FastOne at frame 30 (2x speed)
      List<(int, double, double)> samples = sm.advance(0.25);
      expect(sm.activeStateName, 'FastOne');
      expect(samples.single.$2, closeTo(30.0, 1e-3));

      // Advance 0.35s (total 0.60s): FastOne finished at 0.50s, spills 0.10s
      // into NegTwo (speed -2.0 -> 12 frames backward from 60 => frame 48!)
      samples = sm.advance(0.35);
      expect(sm.activeStateName, 'NegTwo');
      expect(samples.single.$1, 1);
      expect(samples.single.$2, closeTo(48.0, 1e-3));

      // Advance 0.50s (total 0.60s in NegTwo): NegTwo finishes at 0.50s,
      // spills 0.10s into LoopThree (speed -1.0 -> 6 frames back from 60 => 54)
      samples = sm.advance(0.50);
      expect(sm.activeStateName, 'LoopThree');
      expect(samples.single.$1, 2);
      expect(samples.single.$2, closeTo(54.0, 1e-3));

      // Advance 1.0s in LoopThree (speed -1.0): wraps cleanly back to frame 54
      samples = sm.advance(1.0);
      expect(samples.single.$2, closeTo(54.0, 1e-3));
    });

    test(
        'negative StateData.speed pingPong and vmEventActionsByAnim (frame 0, speed, negative speed, loop wrap)',
        () {
      final VectorAnimationData data = _minimalDoc(
        strings: const <String>[
          'Main',
          'SM',
          'L',
          'FwdLoop',
          'RevLoop',
          'PingPongNeg',
          'VM',
          'count',
          'inst',
          'Switch'
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
            nameId: 3,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            loopMode: AnimationLoopMode.loop,
            tracks: <TrackData>[],
          ),
          AnimationClipData(
            nameId: 4,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            loopMode: AnimationLoopMode.loop,
            tracks: <TrackData>[],
          ),
          AnimationClipData(
            nameId: 5,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            loopMode: AnimationLoopMode.pingPong,
            tracks: <TrackData>[],
          ),
        ],
        viewModels: const <ViewModelDefData>[
          ViewModelDefData(
            nameId: 6,
            properties: <ViewModelPropertyData>[
              ViewModelPropertyData(
                  nameId: 7, kind: ViewModelPropertyKind.number),
              ViewModelPropertyData(
                  nameId: 7, kind: ViewModelPropertyKind.number),
              ViewModelPropertyData(
                  nameId: 7, kind: ViewModelPropertyKind.number),
              ViewModelPropertyData(
                  nameId: 7, kind: ViewModelPropertyKind.number),
              ViewModelPropertyData(
                  nameId: 7, kind: ViewModelPropertyKind.number),
            ],
          ),
        ],
        viewModelInstances: const <ViewModelInstanceData>[
          ViewModelInstanceData(
            nameId: 8,
            viewModelIndex: 0,
            values: <ViewModelInstanceValueData>[
              ViewModelInstanceValueData(propertyIndex: 0, numberValue: 0.0),
              ViewModelInstanceValueData(propertyIndex: 1, numberValue: 1.0),
              ViewModelInstanceValueData(propertyIndex: 2, numberValue: 10.0),
              ViewModelInstanceValueData(propertyIndex: 3, numberValue: 100.0),
              ViewModelInstanceValueData(propertyIndex: 4, numberValue: 1000.0),
            ],
          ),
        ],
        compositionViewModelIds: const <int>[0],
        vmListenerActions: <VmListenerActionData>[
          // Clip 0: event at frame 0.0 (+1) and event at frame 30.0 (+10)
          VmListenerActionData(
            triggerKind: VmActionTriggerKind.animationEvent,
            animationIndex: 0,
            eventFrame: 0.0,
            op: VmActionOp.addNumberFromPath,
            targetPath: Uint16List.fromList(<int>[0, 0]),
            valuePath: Uint16List.fromList(<int>[0, 1]),
          ),
          VmListenerActionData(
            triggerKind: VmActionTriggerKind.animationEvent,
            animationIndex: 0,
            eventFrame: 30.0,
            op: VmActionOp.addNumberFromPath,
            targetPath: Uint16List.fromList(<int>[0, 0]),
            valuePath: Uint16List.fromList(<int>[0, 2]),
          ),
          // Clip 1 (negative speed -2.0): event at frame 45.0 (+100) and frame 0.0 (+1000)
          VmListenerActionData(
            triggerKind: VmActionTriggerKind.animationEvent,
            animationIndex: 1,
            eventFrame: 45.0,
            op: VmActionOp.addNumberFromPath,
            targetPath: Uint16List.fromList(<int>[0, 0]),
            valuePath: Uint16List.fromList(<int>[0, 3]),
          ),
          VmListenerActionData(
            triggerKind: VmActionTriggerKind.animationEvent,
            animationIndex: 1,
            eventFrame: 0.0,
            op: VmActionOp.addNumberFromPath,
            targetPath: Uint16List.fromList(<int>[0, 0]),
            valuePath: Uint16List.fromList(<int>[0, 4]),
          ),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 1,
            inputs: <StateMachineInputData>[
              StateMachineInputData(
                  nameId: 9, kind: StateMachineInputKind.number),
            ],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 2,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                      kind: StateKind.animation,
                      nameId: 3,
                      animationIndex: 0,
                      speed: 2.0),
                  StateData(
                      kind: StateKind.animation,
                      nameId: 4,
                      animationIndex: 1,
                      speed: -2.0),
                  StateData(
                      kind: StateKind.animation,
                      nameId: 5,
                      animationIndex: 2,
                      speed: -1.0),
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
                          numberValue: 1.0),
                    ],
                  ),
                  StateTransitionData(
                    fromStateIndex: 2,
                    toStateIndex: 3,
                    conditions: <TransitionConditionData>[
                      TransitionConditionData(
                          inputIndex: 0,
                          op: ConditionOp.equal,
                          numberValue: 2.0),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final ViewModelRuntime vm = ViewModelRuntime(data);
      final StateMachineRunner sm = StateMachineRunner(
        data,
        data.stateMachines.single,
        vmRuntime: vm,
        vmContext: vm.defaultInstanceForComposition(0),
      );

      // Step 1: 0.1s at speed 2.0 (frames 0 -> 12). eventFrame == 0.0 MUST fire (+1).
      sm.advance(0.1);
      expect(vm.getNumber(<int>[0, 0]), closeTo(1.0, 1e-4));

      // Step 2: 0.2s (frames 12 -> 36). Crosses 30.0 (+10), does NOT re-fire 0.0.
      sm.advance(0.2);
      expect(vm.getNumber(<int>[0, 0]), closeTo(11.0, 1e-4));

      // Step 3: 0.25s (frames 36 -> 66 => wraps across 60 -> 6). Re-fires 0.0 (+1)!
      sm.advance(0.25);
      expect(vm.getNumber(<int>[0, 0]), closeTo(12.0, 1e-4));

      // Switch to RevLoop (speed -2.0, 120 frames/s backwards from 60 -> 0)
      sm.setNumber('Switch', 1.0);
      sm.advance(0.0);
      expect(sm.activeStateName, 'RevLoop');

      // 0.2s backwards: frame 60 -> 36, crosses 45.0 (+100)
      sm.advance(0.2);
      expect(vm.getNumber(<int>[0, 0]), closeTo(112.0, 1e-4));

      // 0.35s more backwards: frame 36 -> -6 (wraps to 54), crosses 0.0 (+1000)
      sm.advance(0.35);
      expect(vm.getNumber(<int>[0, 0]), closeTo(1112.0, 1e-4));

      // Switch to PingPongNeg (speed -1.0): starts at 60, 0.25s -> 45, 1.25s -> 15 (bounced!)
      sm.setNumber('Switch', 2.0);
      sm.advance(0.0);
      List<(int, double, double)> samples = sm.advance(0.25);
      expect(samples.single.$2, closeTo(45.0, 1e-3));
      samples = sm
          .advance(1.0); // total 1.25s => raw = 60 - 75 = -15 => pingPong = 15
      expect(samples.single.$2, closeTo(15.0, 1e-3));
    });
  });

  group('StateMachineRunner states, transitions, blends & events (T3.3)', () {
    test(
        'AnyState -> currentState re-triggers on trigger without looping on steady-state or empty conditions',
        () {
      final VectorAnimationData data = _minimalDoc(
        strings: const <String>[
          'Main',
          'SM',
          'L',
          'Any',
          'A',
          'B',
          'Pulse',
          'HoldA'
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
              nameId: 4,
              fps: 60,
              inPoint: 0,
              outPoint: 60,
              tracks: <TrackData>[]),
          AnimationClipData(
              nameId: 5,
              fps: 60,
              inPoint: 0,
              outPoint: 60,
              tracks: <TrackData>[]),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 1,
            inputs: <StateMachineInputData>[
              StateMachineInputData(
                  nameId: 6, kind: StateMachineInputKind.trigger),
              StateMachineInputData(
                  nameId: 7, kind: StateMachineInputKind.boolean),
            ],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 2,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(kind: StateKind.any, nameId: 3),
                  StateData(
                      kind: StateKind.animation, nameId: 4, animationIndex: 0),
                  StateData(
                      kind: StateKind.animation, nameId: 5, animationIndex: 1),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 2),
                  // AnyState -> A on trigger 'Pulse' (MUST re-trigger when already in A!)
                  StateTransitionData(
                    fromStateIndex: 1,
                    toStateIndex: 2,
                    conditions: <TransitionConditionData>[
                      TransitionConditionData(
                          inputIndex: 0, op: ConditionOp.equal),
                    ],
                  ),
                  // AnyState -> A on steady bool 'HoldA == true' (must NOT reset A every frame)
                  StateTransitionData(
                    fromStateIndex: 1,
                    toStateIndex: 2,
                    conditions: <TransitionConditionData>[
                      TransitionConditionData(
                        inputIndex: 1,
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

      final StateMachineRunner sm =
          StateMachineRunner(data, data.stateMachines.single);
      expect(sm.activeStateName, 'A');

      // Enable steady bool HoldA = true; A must still advance normally without resetting!
      sm.setBool('HoldA', true);
      List<(int, double, double)> samples = sm.advance(0.5);
      expect(samples.single.$2, closeTo(30.0, 1e-3));
      samples = sm.advance(0.25);
      expect(samples.single.$2, closeTo(45.0, 1e-3));

      // Fire 'Pulse' trigger: AnyState -> A re-triggers A back to frame 0!
      sm.fireTrigger('Pulse');
      samples = sm.advance(0.1);
      expect(sm.activeStateName, 'A');
      expect(samples.single.$2, closeTo(0.0, 1e-3));

      // Next tick advances cleanly without re-triggering
      samples = sm.advance(0.2);
      expect(samples.single.$2, closeTo(12.0, 1e-3));
    });

    test(
        'StateKind.exit stops layer cleanly without permanent stall and allows AnyState re-entry',
        () {
      final VectorAnimationData data = _minimalDoc(
        strings: const <String>[
          'Main',
          'SM',
          'L',
          'Any',
          'Play',
          'Exit',
          'Restart'
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
            nameId: 4,
            fps: 60,
            inPoint: 0,
            outPoint: 30, // 0.5s oneShot
            loopMode: AnimationLoopMode.oneShot,
            tracks: <TrackData>[],
          ),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 1,
            inputs: <StateMachineInputData>[
              StateMachineInputData(
                  nameId: 6, kind: StateMachineInputKind.trigger),
            ],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 2,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(kind: StateKind.any, nameId: 3),
                  StateData(
                      kind: StateKind.animation, nameId: 4, animationIndex: 0),
                  StateData(kind: StateKind.exit, nameId: 5),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 2),
                  StateTransitionData(
                    fromStateIndex: 2,
                    toStateIndex: 3,
                    hasExitTime: true,
                    exitTimeNormalized: 1.0,
                  ),
                  StateTransitionData(
                    fromStateIndex: 1,
                    toStateIndex: 2,
                    conditions: <TransitionConditionData>[
                      TransitionConditionData(
                          inputIndex: 0, op: ConditionOp.equal),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final StateMachineRunner sm =
          StateMachineRunner(data, data.stateMachines.single);
      expect(sm.activeStateName, 'Play');
      expect(sm.isExited, isFalse);

      // Finish Play -> enters Exit cleanly
      List<(int, double, double)> samples = sm.advance(0.6);
      expect(sm.activeStateName, 'Exit');
      expect(sm.isLayerExited(0), isTrue);
      expect(sm.isExited, isTrue);
      expect(samples, isEmpty);

      // Additional advances remain cleanly exited with no samples
      samples = sm.advance(1.0);
      expect(sm.isExited, isTrue);
      expect(samples, isEmpty);

      // AnyState trigger pulls layer cleanly out of Exit back into Play!
      sm.fireTrigger('Restart');
      samples = sm.advance(0.1);
      expect(sm.isExited, isFalse);
      expect(sm.activeStateName, 'Play');
      expect(samples.single.$2, closeTo(0.0, 1e-3));

      samples = sm.advance(0.25);
      expect(samples.single.$2, closeTo(15.0, 1e-3));
    });

    test(
        'onEvent callback, drainPendingEvents(), and bounded pending event queue cap',
        () {
      final List<String> strings = <String>['Main', 'SM', 'L', 'Idle'];
      final List<StateMachineListenerData> listeners =
          <StateMachineListenerData>[];
      for (int i = 0; i < 300; i++) {
        strings.add('ev_$i');
        listeners.add(
          StateMachineListenerData(
            targetNodeIndex: i,
            event: PointerListenerEvent.pointerDown,
            inputIndex: kNoResourceId,
            fireEventNameId: 4 + i,
          ),
        );
      }
      final VectorAnimationData data = _minimalDoc(
        strings: strings,
        animations: const <AnimationClipData>[
          AnimationClipData(
              nameId: 3,
              fps: 60,
              inPoint: 0,
              outPoint: 60,
              tracks: <TrackData>[]),
        ],
        stateMachines: <StateMachineData>[
          StateMachineData(
            nameId: 1,
            inputs: const <StateMachineInputData>[],
            layers: const <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 2,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                      kind: StateKind.animation, nameId: 3, animationIndex: 0),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                ],
              ),
            ],
            listeners: listeners,
          ),
        ],
      );

      final StateMachineRunner sm =
          StateMachineRunner(data, data.stateMachines.single);
      final List<String> callbackLog = <String>[];
      sm.onEvent = callbackLog.add;

      // Fire 2 events and verify callback + drain
      sm.handlePointerEvent(PointerListenerEvent.pointerDown, 0);
      sm.handlePointerEvent(PointerListenerEvent.pointerDown, 1);
      expect(callbackLog, equals(<String>['ev_0', 'ev_1']));
      expect(sm.drainPendingEvents(), equals(<String>['ev_0', 'ev_1']));
      expect(sm.drainPendingEvents(), isEmpty);

      // Fire 300 events unread -> internal buffer stays capped at maxPendingEvents (256)
      callbackLog.clear();
      for (int i = 0; i < 300; i++) {
        sm.handlePointerEvent(PointerListenerEvent.pointerDown, i);
      }
      expect(callbackLog.length, equals(300));
      final List<String> drained = sm.drainPendingEvents();
      expect(drained.length, equals(StateMachineRunner.maxPendingEvents));
      expect(drained.first,
          equals('ev_${300 - StateMachineRunner.maxPendingEvents}'));
      expect(drained.last, equals('ev_299'));
      expect(sm.hasPendingFiredEvents, isFalse);
    });

    test('hasElasticEasing modes 0 (easeIn), 1 (easeOut), and 2 (easeInOut)',
        () {
      StateMachineRunner buildElastic(double mode) {
        final VectorAnimationData data = _minimalDoc(
          strings: const <String>['Main', 'SM', 'L', 'A', 'B', 'Go'],
          animations: const <AnimationClipData>[
            AnimationClipData(
                nameId: 3,
                fps: 60,
                inPoint: 0,
                outPoint: 60,
                tracks: <TrackData>[]),
            AnimationClipData(
                nameId: 4,
                fps: 60,
                inPoint: 0,
                outPoint: 60,
                tracks: <TrackData>[]),
          ],
          stateMachines: <StateMachineData>[
            StateMachineData(
              nameId: 1,
              inputs: const <StateMachineInputData>[
                StateMachineInputData(
                    nameId: 5, kind: StateMachineInputKind.trigger),
              ],
              layers: <StateMachineLayerData>[
                StateMachineLayerData(
                  nameId: 2,
                  states: const <StateData>[
                    StateData(kind: StateKind.entry),
                    StateData(
                        kind: StateKind.animation,
                        nameId: 3,
                        animationIndex: 0),
                    StateData(
                        kind: StateKind.animation,
                        nameId: 4,
                        animationIndex: 1),
                  ],
                  transitions: <StateTransitionData>[
                    const StateTransitionData(
                        fromStateIndex: 0, toStateIndex: 1),
                    StateTransitionData(
                      fromStateIndex: 1,
                      toStateIndex: 2,
                      durationSeconds: 1.0,
                      hasElasticEasing: true,
                      easingX1: mode,
                      easingY1: 1.5, // amplitude
                      easingX2: 0.4, // period
                      conditions: const <TransitionConditionData>[
                        TransitionConditionData(
                            inputIndex: 0, op: ConditionOp.equal),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        );
        final StateMachineRunner sm =
            StateMachineRunner(data, data.stateMachines.single);
        sm.fireTrigger('Go');
        sm.advance(0.0);
        return sm;
      }

      List<double> sampleCurve(StateMachineRunner sm) {
        final List<double> weights = <double>[];
        for (int i = 0; i < 19; i++) {
          final List<(int, double, double)> s = sm.advance(0.05);
          weights.add(s.last.$3);
        }
        return weights;
      }

      final List<double> easeIn = sampleCurve(buildElastic(0.0));
      final List<double> easeOut = sampleCurve(buildElastic(1.0));
      final List<double> easeInOut = sampleCurve(buildElastic(2.0));

      // easeIn oscillates below 0 before accelerating to 1
      expect(easeIn.any((double w) => w < -0.01), isTrue);
      // easeOut overshoots > 1 before settling
      expect(easeOut.any((double w) => w > 1.05), isTrue);
      // easeInOut dips below 0 in first half and overshoots > 1 in second half
      expect(easeInOut.sublist(0, 9).any((double w) => w < -0.01), isTrue);
      expect(easeInOut.sublist(10).any((double w) => w > 1.01), isTrue);
    });

    test(
        'enableEarlyExit allows interrupting an in-flight crossfade while false blocks interruption',
        () {
      StateMachineRunner buildRunner({required bool allowEarlyExit}) {
        final VectorAnimationData data = _minimalDoc(
          strings: const <String>[
            'Main',
            'SM',
            'L',
            'A',
            'B',
            'C',
            'ToB',
            'ToC'
          ],
          animations: const <AnimationClipData>[
            AnimationClipData(
                nameId: 3,
                fps: 60,
                inPoint: 0,
                outPoint: 60,
                tracks: <TrackData>[]),
            AnimationClipData(
                nameId: 4,
                fps: 60,
                inPoint: 0,
                outPoint: 60,
                tracks: <TrackData>[]),
            AnimationClipData(
                nameId: 5,
                fps: 60,
                inPoint: 0,
                outPoint: 60,
                tracks: <TrackData>[]),
          ],
          stateMachines: <StateMachineData>[
            StateMachineData(
              nameId: 1,
              inputs: const <StateMachineInputData>[
                StateMachineInputData(
                    nameId: 6, kind: StateMachineInputKind.trigger),
                StateMachineInputData(
                    nameId: 7, kind: StateMachineInputKind.trigger),
              ],
              layers: <StateMachineLayerData>[
                StateMachineLayerData(
                  nameId: 2,
                  states: const <StateData>[
                    StateData(kind: StateKind.entry),
                    StateData(
                        kind: StateKind.animation,
                        nameId: 3,
                        animationIndex: 0),
                    StateData(
                        kind: StateKind.animation,
                        nameId: 4,
                        animationIndex: 1),
                    StateData(
                        kind: StateKind.animation,
                        nameId: 5,
                        animationIndex: 2),
                  ],
                  transitions: <StateTransitionData>[
                    const StateTransitionData(
                        fromStateIndex: 0, toStateIndex: 1),
                    StateTransitionData(
                      fromStateIndex: 1,
                      toStateIndex: 2,
                      durationSeconds: 1.0,
                      enableEarlyExit: allowEarlyExit,
                      conditions: const <TransitionConditionData>[
                        TransitionConditionData(
                            inputIndex: 0, op: ConditionOp.equal),
                      ],
                    ),
                    const StateTransitionData(
                      fromStateIndex: 2,
                      toStateIndex: 3,
                      durationSeconds: 0.0,
                      conditions: <TransitionConditionData>[
                        TransitionConditionData(
                            inputIndex: 1, op: ConditionOp.equal),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        );
        return StateMachineRunner(data, data.stateMachines.single);
      }

      // enableEarlyExit == false: ToC is ignored mid-crossfade
      final StateMachineRunner blocked = buildRunner(allowEarlyExit: false);
      blocked.fireTrigger('ToB');
      blocked.advance(0.0);
      blocked.advance(0.3);
      expect(blocked.hasActiveCrossfade, isTrue);
      blocked.fireTrigger('ToC');
      blocked.advance(0.1);
      expect(blocked.activeStateName, 'B');

      // enableEarlyExit == true: ToC interrupts crossfade immediately
      final StateMachineRunner early = buildRunner(allowEarlyExit: true);
      early.fireTrigger('ToB');
      early.advance(0.0);
      early.advance(0.3);
      expect(early.hasActiveCrossfade, isTrue);
      early.fireTrigger('ToC');
      early.advance(0.1);
      expect(early.activeStateName, 'C');
    });

    test(
        'multi-hop transitions chain non-trigger hops while ignoring triggers on hop > 0',
        () {
      final VectorAnimationData data = _minimalDoc(
        strings: const <String>[
          'Main',
          'SM',
          'L',
          'A',
          'B',
          'C',
          'D',
          'Go',
          'Flag'
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
              nameId: 3,
              fps: 60,
              inPoint: 0,
              outPoint: 60,
              tracks: <TrackData>[]),
          AnimationClipData(
              nameId: 4,
              fps: 60,
              inPoint: 0,
              outPoint: 60,
              tracks: <TrackData>[]),
          AnimationClipData(
              nameId: 5,
              fps: 60,
              inPoint: 0,
              outPoint: 60,
              tracks: <TrackData>[]),
          AnimationClipData(
              nameId: 6,
              fps: 60,
              inPoint: 0,
              outPoint: 60,
              tracks: <TrackData>[]),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 1,
            inputs: <StateMachineInputData>[
              StateMachineInputData(
                  nameId: 7, kind: StateMachineInputKind.trigger),
              StateMachineInputData(
                nameId: 8,
                kind: StateMachineInputKind.boolean,
                defaultBool: true,
              ),
            ],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 2,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                      kind: StateKind.animation, nameId: 3, animationIndex: 0),
                  StateData(
                      kind: StateKind.animation, nameId: 4, animationIndex: 1),
                  StateData(
                      kind: StateKind.animation, nameId: 5, animationIndex: 2),
                  StateData(
                      kind: StateKind.animation, nameId: 6, animationIndex: 3),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                  // A -> B on trigger 'Go'
                  StateTransitionData(
                    fromStateIndex: 1,
                    toStateIndex: 2,
                    conditions: <TransitionConditionData>[
                      TransitionConditionData(
                          inputIndex: 0, op: ConditionOp.equal),
                    ],
                  ),
                  // B -> C on steady bool Flag == true (chains on hop 1!)
                  StateTransitionData(
                    fromStateIndex: 2,
                    toStateIndex: 3,
                    conditions: <TransitionConditionData>[
                      TransitionConditionData(
                        inputIndex: 1,
                        op: ConditionOp.equal,
                        boolValue: true,
                      ),
                    ],
                  ),
                  // C -> D on SAME trigger 'Go' (must NOT fire on hop 2!)
                  StateTransitionData(
                    fromStateIndex: 3,
                    toStateIndex: 4,
                    conditions: <TransitionConditionData>[
                      TransitionConditionData(
                          inputIndex: 0, op: ConditionOp.equal),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final StateMachineRunner sm =
          StateMachineRunner(data, data.stateMachines.single);
      expect(sm.activeStateName, 'A');

      // Single 'Go' pulse chains A -> B -> C, stopping before C -> D
      sm.fireTrigger('Go');
      sm.advance(0.016);
      expect(sm.activeStateName, 'C');

      // Second 'Go' pulse transitions C -> D
      sm.fireTrigger('Go');
      sm.advance(0.016);
      expect(sm.activeStateName, 'D');
    });

    test(
        'ConditionOp evaluates all 6 numeric variants and boolean equal/notEqual accurately',
        () {
      bool testOp(ConditionOp op, double inputVal, double threshold) {
        final VectorAnimationData data = _minimalDoc(
          strings: const <String>['Main', 'SM', 'L', 'A', 'B', 'X'],
          animations: const <AnimationClipData>[
            AnimationClipData(
                nameId: 3,
                fps: 60,
                inPoint: 0,
                outPoint: 60,
                tracks: <TrackData>[]),
            AnimationClipData(
                nameId: 4,
                fps: 60,
                inPoint: 0,
                outPoint: 60,
                tracks: <TrackData>[]),
          ],
          stateMachines: <StateMachineData>[
            StateMachineData(
              nameId: 1,
              inputs: <StateMachineInputData>[
                StateMachineInputData(
                  nameId: 5,
                  kind: StateMachineInputKind.number,
                  defaultNumber: inputVal,
                ),
              ],
              layers: <StateMachineLayerData>[
                StateMachineLayerData(
                  nameId: 2,
                  states: const <StateData>[
                    StateData(kind: StateKind.entry),
                    StateData(
                        kind: StateKind.animation,
                        nameId: 3,
                        animationIndex: 0),
                    StateData(
                        kind: StateKind.animation,
                        nameId: 4,
                        animationIndex: 1),
                  ],
                  transitions: <StateTransitionData>[
                    const StateTransitionData(
                        fromStateIndex: 0, toStateIndex: 1),
                    StateTransitionData(
                      fromStateIndex: 1,
                      toStateIndex: 2,
                      conditions: <TransitionConditionData>[
                        TransitionConditionData(
                          inputIndex: 0,
                          op: op,
                          numberValue: threshold,
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        );
        final StateMachineRunner sm =
            StateMachineRunner(data, data.stateMachines.single);
        return sm.activeStateName == 'B';
      }

      expect(testOp(ConditionOp.equal, 5.0, 5.0), isTrue);
      expect(testOp(ConditionOp.equal, 5.1, 5.0), isFalse);
      expect(testOp(ConditionOp.notEqual, 5.1, 5.0), isTrue);
      expect(testOp(ConditionOp.notEqual, 5.0, 5.0), isFalse);
      expect(testOp(ConditionOp.lessThan, 4.9, 5.0), isTrue);
      expect(testOp(ConditionOp.lessThan, 5.0, 5.0), isFalse);
      expect(testOp(ConditionOp.lessThanOrEqual, 5.0, 5.0), isTrue);
      expect(testOp(ConditionOp.lessThanOrEqual, 5.1, 5.0), isFalse);
      expect(testOp(ConditionOp.greaterThan, 5.1, 5.0), isTrue);
      expect(testOp(ConditionOp.greaterThan, 5.0, 5.0), isFalse);
      expect(testOp(ConditionOp.greaterThanOrEqual, 5.0, 5.0), isTrue);
      expect(testOp(ConditionOp.greaterThanOrEqual, 4.9, 5.0), isFalse);

      // Boolean notEqual
      final VectorAnimationData boolData = _minimalDoc(
        strings: const <String>['Main', 'SM', 'L', 'A', 'B', 'Flag'],
        animations: const <AnimationClipData>[
          AnimationClipData(
              nameId: 3,
              fps: 60,
              inPoint: 0,
              outPoint: 60,
              tracks: <TrackData>[]),
          AnimationClipData(
              nameId: 4,
              fps: 60,
              inPoint: 0,
              outPoint: 60,
              tracks: <TrackData>[]),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 1,
            inputs: <StateMachineInputData>[
              StateMachineInputData(
                nameId: 5,
                kind: StateMachineInputKind.boolean,
                defaultBool: true,
              ),
            ],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 2,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                      kind: StateKind.animation, nameId: 3, animationIndex: 0),
                  StateData(
                      kind: StateKind.animation, nameId: 4, animationIndex: 1),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                  StateTransitionData(
                    fromStateIndex: 1,
                    toStateIndex: 2,
                    conditions: <TransitionConditionData>[
                      TransitionConditionData(
                        inputIndex: 0,
                        op: ConditionOp.notEqual,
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
      final StateMachineRunner boolSm =
          StateMachineRunner(boolData, boolData.stateMachines.single);
      expect(boolSm.activeStateName, 'A');
      boolSm.setBool('Flag', false);
      boolSm.advance(0.016);
      expect(boolSm.activeStateName, 'B');
    });

    test(
        'multi-child blend1D (pre-sorted unsorted children + blendVmPath) and blendDirect (input + static negative mix)',
        () {
      final VectorAnimationData data = _minimalDoc(
        strings: const <String>[
          'Main',
          'SM',
          'L1D',
          'LDir',
          'B1D',
          'BDir',
          'Mix1D',
          'MixA',
          'VM',
          'vmVal',
          'inst'
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
              fps: 60, inPoint: 0, outPoint: 60, tracks: <TrackData>[]),
          AnimationClipData(
              fps: 60, inPoint: 0, outPoint: 60, tracks: <TrackData>[]),
          AnimationClipData(
              fps: 60, inPoint: 0, outPoint: 60, tracks: <TrackData>[]),
        ],
        viewModels: const <ViewModelDefData>[
          ViewModelDefData(
            nameId: 8,
            properties: <ViewModelPropertyData>[
              ViewModelPropertyData(
                  nameId: 9, kind: ViewModelPropertyKind.number),
            ],
          ),
        ],
        viewModelInstances: const <ViewModelInstanceData>[
          ViewModelInstanceData(
            nameId: 10,
            viewModelIndex: 0,
            values: <ViewModelInstanceValueData>[
              ViewModelInstanceValueData(propertyIndex: 0, numberValue: 25.0),
            ],
          ),
        ],
        compositionViewModelIds: const <int>[0],
        stateMachines: <StateMachineData>[
          StateMachineData(
            nameId: 1,
            inputs: const <StateMachineInputData>[
              StateMachineInputData(
                  nameId: 6, kind: StateMachineInputKind.number),
              StateMachineInputData(
                  nameId: 7,
                  kind: StateMachineInputKind.number,
                  defaultNumber: 40.0),
            ],
            layers: <StateMachineLayerData>[
              // Layer 0: multi-child blend1D with intentionally UNSORTED children
              StateMachineLayerData(
                nameId: 2,
                states: <StateData>[
                  const StateData(kind: StateKind.entry),
                  StateData(
                    kind: StateKind.blend1D,
                    nameId: 4,
                    blendInputIndex: 0,
                    blendVmPath: Uint16List.fromList(<int>[0, 0]),
                    blendChildren: const <Blend1DChildData>[
                      Blend1DChildData(animationIndex: 2, value: 100.0),
                      Blend1DChildData(animationIndex: 0, value: 0.0),
                      Blend1DChildData(animationIndex: 1, value: 50.0),
                    ],
                  ),
                ],
                transitions: const <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                ],
              ),
              // Layer 1: blendDirect with input-driven child (idx 1 -> 40%) and
              // static negative mix child (-(75 + 1) = -76.0 -> 75%)
              const StateMachineLayerData(
                nameId: 3,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                    kind: StateKind.blendDirect,
                    nameId: 5,
                    blendChildren: <Blend1DChildData>[
                      Blend1DChildData(animationIndex: 0, value: 1.0),
                      Blend1DChildData(animationIndex: 2, value: -76.0),
                    ],
                  ),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                ],
              ),
            ],
          ),
        ],
      );

      final ViewModelRuntime vm = ViewModelRuntime(data);
      final StateMachineRunner sm = StateMachineRunner(
        data,
        data.stateMachines.single,
        vmRuntime: vm,
        vmContext: vm.defaultInstanceForComposition(0),
      );

      // vmVal = 25.0 -> halfway between child 0 (0.0) and child 1 (50.0)
      List<(int, double, double)> samples = sm.advance(0.0);
      expect(samples[0].$1, 0);
      expect(samples[0].$3, closeTo(1.0, 1e-4));
      expect(samples[1].$1, 1);
      expect(samples[1].$3, closeTo(0.5, 1e-4));
      // Layer 1 blendDirect: clip 0 at 0.4, clip 2 at 0.75
      expect(samples[2].$1, 0);
      expect(samples[2].$3, closeTo(0.4, 1e-4));
      expect(samples[3].$1, 2);
      expect(samples[3].$3, closeTo(0.75, 1e-4));

      // Below min (-10) -> single clip 0
      vm.setNumber(<int>[0, 0], -10.0);
      samples = sm.advance(0.0);
      expect(samples.length, 3); // 1 from blend1D + 2 from blendDirect
      expect(samples[0].$1, 0);
      expect(samples[0].$3, closeTo(1.0, 1e-4));

      // Above max (150) -> single clip 2
      vm.setNumber(<int>[0, 0], 150.0);
      samples = sm.advance(0.0);
      expect(samples.length, 3);
      expect(samples[0].$1, 2);
      expect(samples[0].$3, closeTo(1.0, 1e-4));

      // Between 50 and 100 (75) -> clip 1 + clip 2 at 0.5
      vm.setNumber(<int>[0, 0], 75.0);
      samples = sm.advance(0.0);
      expect(samples[0].$1, 1);
      expect(samples[1].$1, 2);
      expect(samples[1].$3, closeTo(0.5, 1e-4));
    });

    test(
        'structural detection replaces __nested_simple_ and *_x_blend name heuristics while preserving legacy compatibility',
        () {
      // 1. Structural nested simple animation WITHOUT __nested_simple_ prefix
      final VectorAnimationData nestedData = _minimalDoc(
        strings: const <String>[
          'Root',
          'Child',
          'FanDriver',
          'speed',
          'isPlaying',
          'Simple',
          'Spin'
        ],
        compositions: const <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 100,
            height: 100,
            nodes: <NodeData>[
              NodeData(id: 0, kind: NodeKind.precomp, precompIndex: 1)
            ],
          ),
          CompositionData(
            nameId: 1,
            width: 100,
            height: 100,
            nodes: <NodeData>[NodeData(id: 0, kind: NodeKind.group)],
          ),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
              nameId: 6,
              compositionIndex: 1,
              fps: 60,
              inPoint: 0,
              outPoint: 60,
              tracks: <TrackData>[]),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 2, // 'FanDriver' — NOT '__nested_simple_*'!
            compositionIndex: 1,
            inputs: <StateMachineInputData>[
              StateMachineInputData(
                  nameId: 3,
                  kind: StateMachineInputKind.number,
                  defaultNumber: 2.0),
              StateMachineInputData(
                  nameId: 4,
                  kind: StateMachineInputKind.boolean,
                  defaultBool: false),
            ],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 5,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                      kind: StateKind.animation, nameId: 6, animationIndex: 0),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                ],
              ),
            ],
          ),
        ],
        nestedStateMachines: const <NestedStateMachineData>[
          NestedStateMachineData(
            compositionIndex: 0,
            precompNodeIndex: 0,
            targetStateMachineIndex: 0,
          ),
        ],
      );

      final StateMachineRunner fanSm = StateMachineRunner(
        nestedData,
        nestedData.stateMachines.single,
        stateMachineIndex: 0,
      );
      expect(fanSm.isNestedSimpleAnimation, isTrue);
      // isPlaying == false -> stays at frame 0
      expect(fanSm.advance(0.25).single.$2, closeTo(0.0, 1e-4));
      // isPlaying == true, speed == 2.0 -> 0.25s advances 30 frames
      fanSm.setBool('isPlaying', true);
      expect(fanSm.advance(0.25).single.$2, closeTo(30.0, 1e-3));

      // 2. Structural joystick axis via LiveConstraintKind.joystickHandle with
      // custom non-*_x_blend state names and custom non-*_x input names
      final VectorAnimationData joyData = _minimalDoc(
        strings: const <String>[
          'Main',
          'JoySM',
          'HorzLayer',
          'AnimLayer',
          'AimHorz',
          'BaseAnim',
          'horz',
          'vert'
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
              fps: 60, inPoint: 0, outPoint: 60, tracks: <TrackData>[]),
          AnimationClipData(
              fps: 60, inPoint: 0, outPoint: 60, tracks: <TrackData>[]),
        ],
        liveConstraints: const <LiveConstraintData>[
          LiveConstraintData(
            compositionIndex: 0,
            kind: LiveConstraintKind.joystickHandle,
            ownerNodeIndex: 0,
            targetNodeIndex: (0 << 8) | 1, // xInp=0 ('horz'), yInp=1 ('vert')
            secondaryNodeIndex: 0, // stateMachineIndex=0
            param0: 50,
            param1: 50,
            param2: 50,
            param3: 50,
          ),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 1,
            inputs: <StateMachineInputData>[
              StateMachineInputData(
                  nameId: 6,
                  kind: StateMachineInputKind.number,
                  defaultNumber: 0.0),
              StateMachineInputData(
                  nameId: 7,
                  kind: StateMachineInputKind.number,
                  defaultNumber: 0.0),
            ],
            layers: <StateMachineLayerData>[
              // Joystick layer comes BEFORE regular animation layer
              StateMachineLayerData(
                nameId: 2,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                    kind: StateKind.blendDirect,
                    nameId: 4, // 'AimHorz' — NOT '*_x_blend'!
                    blendChildren: <Blend1DChildData>[
                      Blend1DChildData(animationIndex: 0, value: 0.0),
                    ],
                  ),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                ],
              ),
              StateMachineLayerData(
                nameId: 3,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                      kind: StateKind.animation, nameId: 5, animationIndex: 1),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                ],
              ),
            ],
          ),
        ],
      );

      final StateMachineRunner joySm = StateMachineRunner(
        joyData,
        joyData.stateMachines.single,
        stateMachineIndex: 0,
      );
      expect(joySm.hasUserControlledJoystick, isFalse);
      // Before user control: layer 0 (joystick, clip 0) at frame 30 (norm 0.5),
      // emitted BEFORE layer 1 (clip 1).
      List<(int, double, double)> samples = joySm.advance(0.0);
      expect(samples[0].$1, 0);
      expect(samples[0].$2, closeTo(30.0, 1e-3));
      expect(samples[1].$1, 1);

      // After user sets 'horz' = 1.0: joystick layer is DEFERRED AFTER clip 1
      // and scrubs clip 0 to frame 60!
      joySm.setNumber('horz', 1.0);
      expect(joySm.hasUserControlledJoystick, isTrue);
      samples = joySm.advance(0.0);
      expect(samples[0].$1, 1);
      expect(samples[1].$1, 0);
      expect(samples[1].$2, closeTo(60.0, 1e-3));
    });

    test(
        'Solo-hidden nested SM is destroyed when hidden and restarts fresh when re-shown',
        () async {
      final VectorAnimationData data = _minimalDoc(
        strings: const <String>[
          'Root',
          'Child',
          'RootSM',
          'ChildSM',
          'L',
          'Show0',
          'Show1',
          'Run',
          'Toggle'
        ],
        compositions: const <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 100,
            height: 100,
            nodes: <NodeData>[
              NodeData(id: 0, kind: NodeKind.solo, soloActiveChild: 0),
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
            nodes: <NodeData>[
              NodeData(id: 0, kind: NodeKind.group),
            ],
          ),
        ],
        animations: const <AnimationClipData>[
          // Clip 0 (root): soloActiveChild = 0
          AnimationClipData(
            nameId: 5,
            compositionIndex: 0,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.node,
                compositionIndex: 0,
                targetId: 0,
                property: AnimatedProperty.soloActiveChild,
                valueType: KeyframeValueType.intVal,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.intVal,
                      intValue: 0),
                ],
              ),
            ],
          ),
          // Clip 1 (root): soloActiveChild = 1 (hides child precomp node 1!)
          AnimationClipData(
            nameId: 6,
            compositionIndex: 0,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.node,
                compositionIndex: 0,
                targetId: 0,
                property: AnimatedProperty.soloActiveChild,
                valueType: KeyframeValueType.intVal,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.intVal,
                      intValue: 1),
                ],
              ),
            ],
          ),
          // Clip 2 (child comp 1): posX 0 -> 60 over 1.0s
          AnimationClipData(
            nameId: 7,
            compositionIndex: 1,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            loopMode: AnimationLoopMode.oneShot,
            tracks: <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.node,
                compositionIndex: 1,
                targetId: 0,
                property: AnimatedProperty.positionX,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0.0),
                  KeyframeData(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 60.0),
                ],
              ),
            ],
          ),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 2,
            compositionIndex: 0,
            inputs: <StateMachineInputData>[
              StateMachineInputData(
                  nameId: 8, kind: StateMachineInputKind.boolean),
            ],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 4,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                      kind: StateKind.animation, nameId: 5, animationIndex: 0),
                  StateData(
                      kind: StateKind.animation, nameId: 6, animationIndex: 1),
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
                          boolValue: true),
                    ],
                  ),
                  StateTransitionData(
                    fromStateIndex: 2,
                    toStateIndex: 1,
                    conditions: <TransitionConditionData>[
                      TransitionConditionData(
                          inputIndex: 0,
                          op: ConditionOp.equal,
                          boolValue: false),
                    ],
                  ),
                ],
              ),
            ],
          ),
          StateMachineData(
            nameId: 3,
            compositionIndex: 1,
            inputs: <StateMachineInputData>[],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 4,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                      kind: StateKind.animation, nameId: 7, animationIndex: 2),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                ],
              ),
            ],
          ),
        ],
        nestedStateMachines: const <NestedStateMachineData>[
          NestedStateMachineData(
            compositionIndex: 0,
            precompNodeIndex: 1,
            targetStateMachineIndex: 1,
          ),
        ],
      );

      final CompiledAnimation anim = await _compile(data);
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final StateMachineRunner rootSm = eval.createStateMachineRunner(0);
      eval.stateMachine = rootSm;

      // Advance 0.5s with Solo showing child 0 -> nested child posX == 30
      eval.advanceStateMachine(0.5);
      final NestedPrecompRuntime? firstInst = eval.nestedInstanceFor(0, 1);
      expect(firstInst, isNotNull);
      expect(firstInst!.evaluator.nodeStatesByComp[1][0].posX,
          closeTo(30.0, 1e-3));

      // Hide child 0 via Solo -> nested instance is discarded
      rootSm.setBool('Toggle', true);
      eval.advanceStateMachine(0.1);
      expect(eval.nestedInstanceFor(0, 1), isNull);

      // Re-show child 0 via Solo -> fresh nested SM starts from frame 0 (+0.1s => posX == 6)
      rootSm.setBool('Toggle', false);
      eval.advanceStateMachine(0.1);
      final NestedPrecompRuntime? restarted = eval.nestedInstanceFor(0, 1);
      expect(restarted, isNotNull);
      expect(identical(restarted, firstInst), isFalse);
      expect(
          restarted!.evaluator.nodeStatesByComp[1][0].posX, closeTo(6.0, 1e-3));

      anim.dispose();
    });

    test(
        'ListenerFireEvent bubbles across 3 nested levels (Grandchild -> Child -> Root)',
        () async {
      final VectorAnimationData data = _minimalDoc(
        strings: const <String>[
          'Root',
          'Child',
          'Grandchild',
          'RootSM',
          'ChildSM',
          'GrandchildSM',
          'L',
          'Idle',
          'ev_gc',
          'ev_child',
          'ev_root',
          'RootHit',
        ],
        compositions: const <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 100,
            height: 100,
            nodes: <NodeData>[
              NodeData(id: 0, kind: NodeKind.precomp, precompIndex: 1)
            ],
          ),
          CompositionData(
            nameId: 1,
            width: 100,
            height: 100,
            nodes: <NodeData>[
              NodeData(id: 0, kind: NodeKind.precomp, precompIndex: 2)
            ],
          ),
          CompositionData(
            nameId: 2,
            width: 100,
            height: 100,
            nodes: <NodeData>[NodeData(id: 0, kind: NodeKind.group)],
          ),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
              nameId: 7,
              compositionIndex: 0,
              fps: 60,
              inPoint: 0,
              outPoint: 60,
              tracks: <TrackData>[]),
          AnimationClipData(
              nameId: 7,
              compositionIndex: 1,
              fps: 60,
              inPoint: 0,
              outPoint: 60,
              tracks: <TrackData>[]),
          AnimationClipData(
              nameId: 7,
              compositionIndex: 2,
              fps: 60,
              inPoint: 0,
              outPoint: 60,
              tracks: <TrackData>[]),
        ],
        stateMachines: const <StateMachineData>[
          // Root SM (comp 0): listens for 'ev_child' on precomp node 0 -> sets RootHit=true & fires 'ev_root'
          StateMachineData(
            nameId: 3,
            compositionIndex: 0,
            inputs: <StateMachineInputData>[
              StateMachineInputData(
                  nameId: 11, kind: StateMachineInputKind.boolean),
            ],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 6,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                      kind: StateKind.animation, nameId: 7, animationIndex: 0),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                ],
              ),
            ],
            listeners: <StateMachineListenerData>[
              StateMachineListenerData(
                targetNodeIndex: 0,
                event: PointerListenerEvent.pointerDown,
                inputIndex: 0,
                boolValue: true,
                listenEventNameId: 9, // 'ev_child'
                fireEventNameId: 10, // 'ev_root'
              ),
            ],
          ),
          // Child SM (comp 1): listens for 'ev_gc' on precomp node 0 -> fires 'ev_child'
          StateMachineData(
            nameId: 4,
            compositionIndex: 1,
            inputs: <StateMachineInputData>[],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 6,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                      kind: StateKind.animation, nameId: 7, animationIndex: 1),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                ],
              ),
            ],
            listeners: <StateMachineListenerData>[
              StateMachineListenerData(
                targetNodeIndex: 0,
                event: PointerListenerEvent.pointerDown,
                inputIndex: kNoResourceId,
                listenEventNameId: 8, // 'ev_gc'
                fireEventNameId: 9, // 'ev_child'
              ),
            ],
          ),
          // Grandchild SM (comp 2): pointerDown on node 0 -> fires 'ev_gc'
          StateMachineData(
            nameId: 5,
            compositionIndex: 2,
            inputs: <StateMachineInputData>[],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 6,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                      kind: StateKind.animation, nameId: 7, animationIndex: 2),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                ],
              ),
            ],
            listeners: <StateMachineListenerData>[
              StateMachineListenerData(
                targetNodeIndex: 0,
                event: PointerListenerEvent.pointerDown,
                inputIndex: kNoResourceId,
                fireEventNameId: 8, // 'ev_gc'
              ),
            ],
          ),
        ],
        nestedStateMachines: const <NestedStateMachineData>[
          NestedStateMachineData(
            compositionIndex: 0,
            precompNodeIndex: 0,
            targetStateMachineIndex: 1,
          ),
          NestedStateMachineData(
            compositionIndex: 1,
            precompNodeIndex: 0,
            targetStateMachineIndex: 2,
          ),
        ],
      );

      final CompiledAnimation anim = await _compile(data);
      final AnimationEvaluator rootEval = AnimationEvaluator(anim);
      final StateMachineRunner rootSm = rootEval.createStateMachineRunner(0);
      rootEval.stateMachine = rootSm;

      final List<String> rootEvents = <String>[];
      rootSm.onEvent = rootEvents.add;

      // Instantiate nested hierarchy
      rootEval.advanceStateMachine(0.016);
      final NestedPrecompRuntime child = rootEval.nestedInstanceFor(0, 0)!;
      final NestedPrecompRuntime grandchild =
          child.evaluator.nestedInstanceFor(1, 0)!;

      // Fire pointer event on grandchild -> bubbles through child to root on next tick
      grandchild.runner.handlePointerEvent(PointerListenerEvent.pointerDown, 0);
      rootEval.advanceStateMachine(0.016);

      expect(rootSm.getBool('RootHit'), isTrue);
      expect(rootEvents, equals(<String>['ev_root']));
      expect(rootSm.drainPendingEvents(), equals(<String>['ev_root']));

      anim.dispose();
    });
  });
}
