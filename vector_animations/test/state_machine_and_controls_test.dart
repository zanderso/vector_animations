// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';

VectorAnimationData _buildTestSmData() {
  return VectorAnimationData(
    flags: 0,
    width: 100,
    height: 100,
    fps: 60,
    inPoint: 0,
    outPoint: 60,
    effects: const <EffectData>[],
    images: const <ImageAssetData>[],
    shaders: const <ShaderData>[],
    textConfigs: const <TextConfigData>[],
    strings: const <String>[
      'Main',
      'Alt',
      'MainSM',
      'AltSM',
      'LayerA',
      'LayerB',
      'Idle',
      'Active',
      'Second',
      'Level',
      'Go',
      'ActiveFlag',
    ],
    compositions: <CompositionData>[
      CompositionData(
        nameId: 0,
        width: 100,
        height: 100,
        nodes: <NodeData>[
          NodeData(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
        ],
      ),
      CompositionData(
        nameId: 1,
        width: 100,
        height: 100,
        nodes: <NodeData>[
          NodeData(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
        ],
      ),
    ],
    geometries: <GeometryData>[
      GeometryData(
        kind: GeometryKind.rect,
        params: Float32List.fromList(<double>[10, 10, 80, 80, 0, 0]),
      ),
    ],
    paints: <PaintData>[
      PaintData(style: CodecPaintStyle.fill, color: 0xFF3366FF),
    ],
    animations: <AnimationClipData>[
      // Clip 0: Idle (posX 0 -> 20, oneShot)
      AnimationClipData(
        nameId: 6,
        compositionIndex: 0,
        fps: 60,
        inPoint: 0,
        outPoint: 30,
        loopMode: AnimationLoopMode.oneShot,
        tracks: <TrackData>[
          TrackData(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: 0,
            property: AnimatedProperty.positionX,
            valueType: KeyframeValueType.scalar,
            keyframes: <KeyframeData>[
              KeyframeData(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 0,
              ),
              KeyframeData(
                frame: 30,
                valueType: KeyframeValueType.scalar,
                scalarValue: 20,
              ),
            ],
          ),
        ],
      ),
      // Clip 1: Active (posY 0 -> 50, loop; does NOT key posX -> tests retention)
      AnimationClipData(
        nameId: 7,
        compositionIndex: 0,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        loopMode: AnimationLoopMode.loop,
        tracks: <TrackData>[
          TrackData(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: 0,
            property: AnimatedProperty.positionY,
            valueType: KeyframeValueType.scalar,
            keyframes: <KeyframeData>[
              KeyframeData(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 0,
              ),
              KeyframeData(
                frame: 60,
                valueType: KeyframeValueType.scalar,
                scalarValue: 50,
              ),
            ],
          ),
        ],
      ),
      // Clip 2: Alt comp clip
      AnimationClipData(
        nameId: 8,
        compositionIndex: 1,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        tracks: <TrackData>[],
      ),
    ],
    stateMachines: <StateMachineData>[
      StateMachineData(
        nameId: 2,
        compositionIndex: 0,
        inputs: <StateMachineInputData>[
          StateMachineInputData(
            nameId: 9,
            kind: StateMachineInputKind.number,
            defaultNumber: 0.0,
          ),
          StateMachineInputData(
            nameId: 10,
            kind: StateMachineInputKind.trigger,
          ),
          StateMachineInputData(
            nameId: 11,
            kind: StateMachineInputKind.boolean,
            defaultBool: false,
          ),
        ],
        layers: <StateMachineLayerData>[
          StateMachineLayerData(
            nameId: 4,
            states: <StateData>[
              StateData(kind: StateKind.entry),
              StateData(
                  kind: StateKind.animation, nameId: 6, animationIndex: 0),
              StateData(
                  kind: StateKind.animation, nameId: 7, animationIndex: 1),
            ],
            transitions: <StateTransitionData>[
              StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
              StateTransitionData(
                fromStateIndex: 1,
                toStateIndex: 2,
                durationSeconds: 0.4,
                hasCubicEasing: true,
                easingX1: 0.8,
                easingY1: 0.0,
                easingX2: 0.9,
                easingY2: 0.1,
                conditions: <TransitionConditionData>[
                  TransitionConditionData(
                    inputIndex: 0,
                    op: ConditionOp.equal,
                    numberValue: 2.0,
                  ),
                ],
              ),
              StateTransitionData(
                fromStateIndex: 1,
                toStateIndex: 2,
                durationSeconds: 0.0,
                conditions: <TransitionConditionData>[
                  TransitionConditionData(
                    inputIndex: 1,
                    op: ConditionOp.equal,
                  ),
                ],
              ),
            ],
          ),
          StateMachineLayerData(
            nameId: 5,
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
                  kind: StateKind.animation, nameId: 8, animationIndex: 2),
            ],
            transitions: <StateTransitionData>[
              StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
            ],
          ),
        ],
      ),
    ],
  );
}

void main() {
  group('StateMachineRunner & AnimationEvaluator runtime semantics', () {
    test(
        'evaluates cubic transition easing, multi-layer activeStateNames, and stateful retention',
        () async {
      final VectorAnimationData data = _buildTestSmData();
      final CompiledAnimation anim = await CompiledAnimation.fromBytes(
        const VectorAnimationsCodec().encode(data),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final StateMachineRunner sm = StateMachineRunner(
        anim.data,
        anim.data.stateMachines.first,
      );
      eval.stateMachine = sm;

      // Advance 0.5s in Idle (posX reaches 20.0 at end of 30-frame clip)
      eval.advanceStateMachine(0.5);
      expect(sm.activeStateNames, equals(<String>['Idle', 'Active']));
      expect(eval.nodeStatesByComp[0][0].posX, closeTo(20.0, 1e-4));

      // Trigger cubic-eased transition Idle -> Active (duration 0.4s, strong ease-in)
      sm.setNumber('Level', 2.0);
      eval.advanceStateMachine(0.0);
      // At midpoint (0.2s / 0.4s = 0.5 raw), ease-in cubic (0.8, 0.0, 0.9, 0.1)
      // must produce weight strictly less than linear 0.5!
      final List<(int, double, double)> samples = sm.advance(0.2);
      final double incomingWeight = samples[1].$3;
      expect(incomingWeight, lessThan(0.25));
      expect(incomingWeight, greaterThan(0.0));

      // Finish transition into Active (which does NOT key posX):
      // stateful retention preserves posX == 20.0!
      // activeStateNames deduplicates identical layer state names (`Active`).
      // Total elapsed = 0.5 + 0.2 + 0.25 = 0.95s (non-zero in 1.0s Active loop).
      eval.advanceStateMachine(0.25);
      expect(sm.activeStateNames, equals(<String>['Active']));
      expect(eval.nodeStatesByComp[0][0].posX, closeTo(20.0, 1e-4));
      expect(eval.nodeStatesByComp[0][0].posY, greaterThan(0.0));
      anim.dispose();
    });

    test(
        'forwards spilledTime from finished oneShot clip across exitTime transition',
        () {
      const VectorAnimationData data = VectorAnimationData(
        flags: 0,
        width: 100,
        height: 100,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        geometries: <GeometryData>[],
        paints: <PaintData>[],
        effects: <EffectData>[],
        images: <ImageAssetData>[],
        shaders: <ShaderData>[],
        textConfigs: <TextConfigData>[],
        strings: <String>['Main', 'SM', 'L', 'One', 'Two'],
        compositions: <CompositionData>[
          CompositionData(
              nameId: 0, width: 100, height: 100, nodes: <NodeData>[]),
        ],
        animations: <AnimationClipData>[
          AnimationClipData(
            nameId: 3,
            compositionIndex: 0,
            fps: 60,
            inPoint: 0,
            outPoint: 30, // 0.5s oneShot
            loopMode: AnimationLoopMode.oneShot,
            tracks: <TrackData>[],
          ),
          AnimationClipData(
            nameId: 4,
            compositionIndex: 0,
            fps: 60,
            inPoint: 0,
            outPoint: 60, // 1.0s loop
            loopMode: AnimationLoopMode.loop,
            tracks: <TrackData>[],
          ),
        ],
        stateMachines: <StateMachineData>[
          StateMachineData(
            nameId: 1,
            compositionIndex: 0,
            inputs: <StateMachineInputData>[],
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
      sm.advance(0.0);
      expect(sm.activeStateName, 'One');
      // Advance 0.75s: 0.5s finishes clip 0, 0.25s (15 frames) spills into clip 1
      final List<(int, double, double)> samples = sm.advance(0.75);
      expect(sm.activeStateName, 'Two');
      expect(samples.single.$1, 1);
      expect(samples.single.$2, closeTo(15.0, 1e-3));
    });
  });

  group('VectorAnimationController & VectorAnimationControls SM integration',
      () {
    testWidgets(
      'controller reset(), selectComposition(), discrete Slider divisions, and multi-layer state chip',
      (WidgetTester tester) async {
        final VectorAnimationData data = _buildTestSmData();
        final Uint8List bytes = const VectorAnimationsCodec().encode(data);

        final VectorAnimationController ctrl = VectorAnimationController(
          autoPlay: false,
          initialStateMachineName: 'MainSM',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: <Widget>[
                  SizedBox(
                    width: 120,
                    height: 120,
                    child: VectorAnimation.memory(
                      bytes,
                      controller: ctrl,
                    ),
                  ),
                  VectorAnimationControls(controller: ctrl),
                ],
              ),
            ),
          ),
        );
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
        await tester.pump();

        // Multi-layer state chip displays both layers
        expect(find.byKey(const ValueKey<String>('sm_state_chip')),
            findsOneWidget);
        expect(find.textContaining('Idle • Active'), findsOneWidget);

        // Discrete integer number input `Level` (equality condition at 2.0) gets integer Slider divisions
        final Finder sliderFinder =
            find.byKey(const ValueKey<String>('sm_number_Level'));
        expect(sliderFinder, findsOneWidget);
        final Slider slider = tester.widget<Slider>(sliderFinder);
        expect(slider.divisions, isNotNull);
        expect(slider.divisions, greaterThanOrEqualTo(2));

        // Fire trigger via button & verify state advances + triggerSequence increments
        final int trigBefore = ctrl.triggerSequence;
        await tester.tap(find.byKey(const ValueKey<String>('sm_trigger_Go')));
        await tester.pump();
        expect(ctrl.activeStateName, 'Active');
        expect(ctrl.triggerSequence, greaterThan(trigBefore));
        expect(ctrl.lastFiredTrigger, 'Go');

        // Explicit advance() while playing increments advanceSequence in SM mode
        ctrl.play();
        final int advBefore = ctrl.advanceSequence;
        ctrl.advance(0.1);
        await tester.pump();
        expect(ctrl.advanceSequence, equals(advBefore + 1));
        ctrl.pause();

        // Reset in SM mode restores initial state and increments resetSequence
        final int resetBefore = ctrl.resetSequence;
        ctrl.reset();
        await tester.pump();
        expect(ctrl.resetSequence, equals(resetBefore + 1));
        expect(ctrl.activeStateName, 'Idle');

        // selectComposition(1) stays in SM mode and binds AltSM (index 1)
        ctrl.selectComposition(1);
        await tester.pump();
        expect(ctrl.isStateMachineActive, isTrue);
        expect(ctrl.activeStateMachineIndex, equals(1));
        expect(ctrl.activeStateName, 'Second');

        ctrl.dispose();
      },
    );

    test(
        'Task 5.3: ViewModelRuntime, per-instance NestedStateMachines, DataBindings & ArtboardList evaluate independently',
        () async {
      // Root comp 0 ("Main") embeds TWO instances of comp 1 ("Pill"), bound to
      // Coin (1300) and Gem (3000) sub-ViewModels, plus an ArtboardList host
      // spawning 2 instances of comp 2 ("Item").
      final VectorAnimationData vmData = VectorAnimationData(
        width: 400,
        height: 200,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: CodecFlags.hasStateMachines,
        strings: const <String>[
          'Main', 'Pill', 'Item', // 0..2
          'MainSM', 'PillSM', 'ItemSM', // 3..5
          'Layer0', 'Idle', 'Active', // 6..8
          'Rewards', 'Coin', 'Gem', 'Pressed', 'ItemCount', // 9..13
          'PillVM', 'Value', // 14..15
          'Default', 'CoinInst', 'GemInst', // 16..18
          '0', // 19
        ],
        images: const <ImageAssetData>[],
        geometries: <GeometryData>[
          GeometryData(
            kind: GeometryKind.rect,
            params: Float32List.fromList(<double>[0, 0, 100, 40, 0, 0]),
          ),
        ],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFFFFFF),
        ],
        textConfigs: const <TextConfigData>[
          TextConfigData(textId: 19, fillPaintId: 0, baselineMode: 1),
        ],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 400,
            height: 200,
            nodes: <NodeData>[
              NodeData(
                  id: 0,
                  kind: NodeKind.precomp,
                  parentIndex: -1,
                  precompIndex: 1),
              NodeData(
                  id: 1,
                  kind: NodeKind.precomp,
                  parentIndex: -1,
                  precompIndex: 1),
              NodeData(id: 2, kind: NodeKind.group, parentIndex: -1),
            ],
          ),
          CompositionData(
            nameId: 1,
            width: 100,
            height: 40,
            nodes: <NodeData>[
              NodeData(
                  id: 0, kind: NodeKind.text, parentIndex: -1, textConfigId: 0),
              NodeData(
                id: 1,
                kind: NodeKind.shape,
                parentIndex: -1,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
          CompositionData(
            nameId: 2,
            width: 50,
            height: 50,
            nodes: <NodeData>[
              NodeData(id: 0, kind: NodeKind.group, parentIndex: -1),
            ],
          ),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
            nameId: 7,
            compositionIndex: 0,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[],
          ),
          AnimationClipData(
            nameId: 7,
            compositionIndex: 1,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[],
          ),
          AnimationClipData(
            nameId: 8,
            compositionIndex: 1,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[],
          ),
          AnimationClipData(
            nameId: 7,
            compositionIndex: 2,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[],
          ),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 3,
            compositionIndex: 0,
            inputs: <StateMachineInputData>[],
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
          ),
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
                  StateData(
                      kind: StateKind.animation, nameId: 8, animationIndex: 2),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                  StateTransitionData(fromStateIndex: 1, toStateIndex: 2),
                ],
              ),
            ],
          ),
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
                      kind: StateKind.animation, nameId: 7, animationIndex: 3),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                ],
              ),
            ],
          ),
        ],
        viewModels: const <ViewModelDefData>[
          ViewModelDefData(
            nameId: 9, // Rewards (vm 0)
            properties: <ViewModelPropertyData>[
              ViewModelPropertyData(
                  nameId: 10,
                  kind: ViewModelPropertyKind.viewModel,
                  refIndex: 1),
              ViewModelPropertyData(
                  nameId: 11,
                  kind: ViewModelPropertyKind.viewModel,
                  refIndex: 1),
              ViewModelPropertyData(
                  nameId: 12, kind: ViewModelPropertyKind.trigger),
              ViewModelPropertyData(
                  nameId: 13, kind: ViewModelPropertyKind.number),
            ],
          ),
          ViewModelDefData(
            nameId: 14, // PillVM (vm 1)
            properties: <ViewModelPropertyData>[
              ViewModelPropertyData(
                  nameId: 15, kind: ViewModelPropertyKind.number),
            ],
          ),
        ],
        viewModelInstances: const <ViewModelInstanceData>[
          ViewModelInstanceData(
            nameId: 16,
            viewModelIndex: 0,
            values: <ViewModelInstanceValueData>[
              ViewModelInstanceValueData(
                  propertyIndex: 0, intValue: 0), // Coin -> CoinInst
              ViewModelInstanceValueData(
                  propertyIndex: 1, intValue: 1), // Gem -> GemInst
              ViewModelInstanceValueData(
                  propertyIndex: 3, numberValue: 2.0), // ItemCount = 2
            ],
          ),
          ViewModelInstanceData(
            nameId: 17,
            viewModelIndex: 1,
            values: <ViewModelInstanceValueData>[
              ViewModelInstanceValueData(propertyIndex: 0, numberValue: 1300.0),
            ],
          ),
          ViewModelInstanceData(
            nameId: 18,
            viewModelIndex: 1,
            values: <ViewModelInstanceValueData>[
              ViewModelInstanceValueData(propertyIndex: 0, numberValue: 3000.0),
            ],
          ),
        ],
        compositionViewModelIds: const <int>[0, 1, kNoResourceId],
        dataBindings: <DataBindData>[
          DataBindData(
            compositionIndex: 1,
            targetKind: DataBindTargetKind.textRun,
            targetId: 0,
            targetSubId: 0,
            sourcePath: Uint16List.fromList(<int>[1, 0]),
            converterKind: DataBindConverterKind.toStringInt,
          ),
        ],
        artboardLists: <ArtboardListData>[
          ArtboardListData(
            compositionIndex: 0,
            hostNodeIndex: 2,
            itemCompositionIndex: 2,
            sourcePath: Uint16List.fromList(<int>[0, 3]),
          ),
        ],
        vmTransitionConditions: <VmTransitionConditionData>[
          VmTransitionConditionData(
            stateMachineIndex: 1,
            layerIndex: 0,
            transitionIndex: 1,
            sourcePath: Uint16List.fromList(<int>[0, 2]),
            kind: VmConditionKind.triggerFired,
          ),
        ],
        vmListenerActions: <VmListenerActionData>[
          VmListenerActionData(
            triggerKind: VmActionTriggerKind.pointer,
            op: VmActionOp.fireTrigger,
            stateMachineIndex: 1,
            targetNodeIndex: 1,
            pointerEvent: PointerListenerEvent.pointerDown,
            targetPath: Uint16List.fromList(<int>[0, 2]),
          ),
        ],
        nestedStateMachines: <NestedStateMachineData>[
          NestedStateMachineData(
            compositionIndex: 0,
            precompNodeIndex: 0,
            targetStateMachineIndex: 1,
            boundVmPath: Uint16List.fromList(<int>[0, 0]),
          ),
          NestedStateMachineData(
            compositionIndex: 0,
            precompNodeIndex: 1,
            targetStateMachineIndex: 1,
            boundVmPath: Uint16List.fromList(<int>[0, 1]),
          ),
        ],
      );

      final CompiledAnimation anim = await CompiledAnimation.fromBytes(
        const VectorAnimationsCodec().encode(vmData),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final StateMachineRunner rootSm = StateMachineRunner(
        anim.data,
        anim.data.stateMachines.first,
        stateMachineIndex: 0,
        vmRuntime: eval.viewModelRuntime,
        vmContext: eval.viewModelRuntime!.defaultInstanceForComposition(0),
      );
      eval.stateMachine = rootSm;
      eval.advanceStateMachine(0.0);

      // Verify per-instance nested precomp states evaluate Coin ("1300") and Gem ("3000") independently!
      final NestedPrecompRuntime? coinInst = eval.nestedInstanceFor(0, 0);
      final NestedPrecompRuntime? gemInst = eval.nestedInstanceFor(0, 1);
      expect(coinInst, isNotNull);
      expect(gemInst, isNotNull);
      expect(coinInst!.evaluator.textRunOverrides[(0, 0)], equals('1300'));
      expect(gemInst!.evaluator.textRunOverrides[(0, 0)], equals('3000'));
      expect(coinInst.runner.activeStateName, equals('Idle'));
      expect(gemInst.runner.activeStateName, equals('Idle'));

      // Verify ArtboardList spawned 2 dynamic item instances
      final List<NestedPrecompRuntime>? items = eval.artboardListItemsFor(0, 2);
      expect(items, hasLength(2));

      // Click inside nested precomp node 0 (50, 20) -> fires shared Rewards.Pressed trigger
      // -> BOTH nested Pill state machines transition to Active on the same tick!
      final AnimationRenderer renderer = AnimationRenderer(
        animation: anim,
        evaluator: eval,
      );
      final bool hit = renderer.dispatchPointerEvent(
        PointerListenerEvent.pointerDown,
        const Offset(50, 20),
        rootSm,
        compositionIndex: 0,
      );
      expect(hit, isTrue);
      eval.advanceStateMachine(0.016);
      expect(coinInst.runner.activeStateName, equals('Active'));
      expect(gemInst.runner.activeStateName, equals('Active'));

      // Mutate Coin.Value via setPropertyByName -> updates only Coin pill
      expect(
        eval.viewModelRuntime!.setPropertyByName(0, 'Coin.Value', 1315.0),
        isTrue,
      );
      eval.advanceStateMachine(0.0);
      expect(coinInst.evaluator.textRunOverrides[(0, 0)], equals('1315'));
      expect(gemInst.evaluator.textRunOverrides[(0, 0)], equals('3000'));

      anim.dispose();
    });

    test(
        'Rewards Phase 3 (Tasks 3.1–3.4): null-VM gate, controller attach/reset VM wiring, nestedInput tracks, layoutWidth staticPaths exemption & slash/cross-VM paths',
        () async {
      final VectorAnimationData vmData = VectorAnimationData(
        width: 200,
        height: 100,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: CodecFlags.none,
        strings: const <String>[
          'Root', // 0
          'Child', // 1
          'SM_Root', // 2
          'SM_Child', // 3
          'Layer0', // 4
          'Idle', // 5
          'Active', // 6
          'numScale', // 7
          'RootVM', // 8
          'Button', // 9
          'Pressed', // 10
          'EnergyBar', // 11
          'EmptyVM', // 12
          'InstRoot', // 13
          'InstBtn', // 14
          'InstEmpty', // 15
        ],
        images: const <ImageAssetData>[],
        geometries: <GeometryData>[
          GeometryData(
            kind: GeometryKind.rect,
            params: Float32List.fromList(<double>[0, 0, 100, 20, 4, 4]),
          ),
        ],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFF00AAFF),
        ],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 200,
            height: 100,
            nodes: <NodeData>[
              NodeData(
                id: 0,
                kind: NodeKind.precomp,
                precompIndex: 1,
                transform: TransformData(),
              ),
              NodeData(
                id: 1,
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
                transform: TransformData(),
              ),
            ],
          ),
          CompositionData(
            nameId: 1,
            width: 100,
            height: 100,
            nodes: <NodeData>[
              NodeData(id: 0, kind: NodeKind.group, transform: TransformData()),
            ],
          ),
        ],
        animations: <AnimationClipData>[
          AnimationClipData(
            nameId: 5,
            compositionIndex: 0,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[
              // Task 3.2: Parent Idle sets Child's nested input 0 (`numScale`) = 100.0 at frame 0
              TrackData(
                targetKind: TrackTargetKind.nestedInput,
                compositionIndex: 0,
                targetId: (0 << 6) | 0,
                property: AnimatedProperty.nestedInputValue,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 100.0,
                  ),
                ],
              ),
            ],
          ),
          const AnimationClipData(
            nameId: 6,
            compositionIndex: 0,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[],
          ),
          const AnimationClipData(
            nameId: 5,
            compositionIndex: 1,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[],
          ),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 2,
            compositionIndex: 0,
            inputs: <StateMachineInputData>[],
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
                  StateTransitionData(fromStateIndex: 1, toStateIndex: 2),
                ],
              ),
            ],
          ),
          StateMachineData(
            nameId: 3,
            compositionIndex: 1,
            inputs: <StateMachineInputData>[
              StateMachineInputData(
                nameId: 7,
                kind: StateMachineInputKind.number,
                defaultNumber: 0.0,
              ),
            ],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 4,
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(
                      kind: StateKind.animation, nameId: 5, animationIndex: 2),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                ],
              ),
            ],
          ),
        ],
        viewModels: const <ViewModelDefData>[
          ViewModelDefData(
            nameId: 8, // RootVM (vm 0)
            properties: <ViewModelPropertyData>[
              ViewModelPropertyData(
                nameId: 9,
                kind: ViewModelPropertyKind.viewModel,
                refIndex: 1,
              ),
              ViewModelPropertyData(
                nameId: 11,
                kind: ViewModelPropertyKind.number,
              ),
            ],
          ),
          ViewModelDefData(
            nameId: 9, // Button (vm 1)
            properties: <ViewModelPropertyData>[
              ViewModelPropertyData(
                nameId: 10,
                kind: ViewModelPropertyKind.trigger,
              ),
            ],
          ),
          ViewModelDefData(nameId: 12, properties: <ViewModelPropertyData>[]),
        ],
        viewModelInstances: const <ViewModelInstanceData>[
          ViewModelInstanceData(
            nameId: 13,
            viewModelIndex: 0,
            values: <ViewModelInstanceValueData>[
              ViewModelInstanceValueData(propertyIndex: 0, intValue: 0),
              ViewModelInstanceValueData(propertyIndex: 1, numberValue: 50.0),
            ],
          ),
          ViewModelInstanceData(
            nameId: 14,
            viewModelIndex: 1,
            values: <ViewModelInstanceValueData>[],
          ),
          ViewModelInstanceData(
            nameId: 15,
            viewModelIndex: 2,
            values: <ViewModelInstanceValueData>[],
          ),
        ],
        compositionViewModelIds: const <int>[0, 2],
        dataBindings: <DataBindData>[
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.layoutWidth,
            targetId: 0,
            targetSubId: 200,
            sourcePath: Uint16List.fromList(<int>[0, 1]),
          ),
        ],
        vmTransitionConditions: <VmTransitionConditionData>[
          VmTransitionConditionData(
            stateMachineIndex: 0,
            layerIndex: 0,
            transitionIndex: 1,
            sourcePath: Uint16List.fromList(<int>[0, 0, 0]),
            kind: VmConditionKind.triggerFired,
          ),
        ],
        nestedStateMachines: const <NestedStateMachineData>[
          NestedStateMachineData(
            compositionIndex: 0,
            precompNodeIndex: 0,
            targetStateMachineIndex: 1,
          ),
        ],
      );

      final CompiledAnimation anim = await CompiledAnimation.fromBytes(
        const VectorAnimationsCodec().encode(vmData),
      );

      // Task 3.3: layoutWidth geometry must NOT be pre-baked into staticPaths
      expect(anim.staticPaths[0], isNull);

      // Task 3.1a: StateMachineRunner with vmRuntime == null must NEVER take
      // VM-conditioned transitions!
      final StateMachineRunner noVmRunner = StateMachineRunner(
        anim.data,
        anim.data.stateMachines.first,
        stateMachineIndex: 0,
      );
      expect(noVmRunner.activeStateName, equals('Idle'));
      noVmRunner.advance(0.1);
      expect(noVmRunner.activeStateName, equals('Idle'));

      // Task 3.1b: VectorAnimationController.attach() and reset() wire vmRuntime
      final VectorAnimationController ctrl = VectorAnimationController(
        initialStateMachineName: 'SM_Root',
      );
      ctrl.attach(anim);
      final AnimationEvaluator eval = ctrl.evaluator!;
      expect(eval.stateMachine!.vmRuntime, isNotNull);
      expect(eval.stateMachine!.activeStateName, equals('Idle'));

      // Task 3.2: Parent frame-0 nestedInput track sets Child's numScale = 100.0
      final NestedPrecompRuntime? childInst = eval.nestedInstanceFor(0, 0);
      expect(childInst, isNotNull);
      expect(childInst!.runner.getNumber('numScale'), closeTo(100.0, 1e-4));

      // Task 3.3: Dynamic layoutWidth updates geometryParamOverrides[0][2]
      expect(eval.geometryParamOverrides[0]![2], closeTo(100.0, 1e-3));
      expect(
        eval.viewModelRuntime!.setPropertyByName(0, 'EnergyBar', 10.0),
        isTrue,
      );
      ctrl.notifyViewModelChanged();
      expect(eval.geometryParamOverrides[0]![2], closeTo(20.0, 1e-3));

      // Task 3.4: Both slash ('Button/Pressed') and cross-VM fallback (comp 1
      // has EmptyVM, resolves 'Button/Pressed' on RootVM) work cleanly!
      expect(
        eval.viewModelRuntime!.resolveNamedPath(1, 'Button/Pressed'),
        isNotNull,
      );
      expect(
        eval.viewModelRuntime!.setPropertyByName(0, 'Button/Pressed', true),
        isTrue,
      );
      ctrl.notifyViewModelChanged();
      expect(eval.stateMachine!.activeStateName, equals('Active'));

      // Task 3.1c: reset() preserves vmRuntime wiring and returns to Idle
      ctrl.reset();
      expect(eval.stateMachine!.vmRuntime, isNotNull);
      expect(eval.stateMachine!.activeStateName, equals('Idle'));

      ctrl.dispose();
      anim.dispose();
    });
  });
}
