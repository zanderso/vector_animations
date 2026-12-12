// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

Uint8List _vmPathBytes(List<int> ids) {
  final AnimationWriteBuffer buf = AnimationWriteBuffer();
  for (final int id in ids) {
    buf.putVarUint(id);
  }
  return buf.takeBytes();
}

Future<CompiledAnimation> _compileModel(VectorAnimationData data) async {
  const VectorAnimationsCodec codec = VectorAnimationsCodec();
  final Uint8List bytes = codec.encode(data);
  return CompiledAnimation.fromBytes(bytes);
}

Future<CompiledAnimation> _compileRive(
  Uint8List riv, {
  OptimizationConfig? optimization,
}) async {
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  final CompilationResult res = compiler.compileRive(
    riv,
    optimization: optimization ?? OptimizationConfig.none(),
  );
  return CompiledAnimation.fromBytes(res.bytes);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group(
      'T6.1 — Runtime: Hidden hitbox, StateMachineFireEvent, Event Bubbling & NestedRemap',
      () {
    test(
        '08_Rabbit hidden hitbox fires live dispatchPointerEvent on compiled asset',
        () async {
      final File f =
          File('examples/gallery/assets/rive_mp_interactive_icon_set.riv');
      final File resolved = f.existsSync()
          ? f
          : File(
              '../vector_animations/examples/gallery/assets/rive_mp_interactive_icon_set.riv');
      final Uint8List riv = resolved.readAsBytesSync();
      final CompiledAnimation anim = await _compileRive(
        riv,
        optimization: OptimizationConfig.balanced(),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final StateMachineRunner sm = eval.createStateMachineRunner(21);
      eval.stateMachine = sm;
      eval.advanceStateMachine(0.0);
      final AnimationRenderer renderer = AnimationRenderer(
        animation: anim,
        evaluator: eval,
      );

      final CompositionData comp = anim.data.compositions[21];
      final ui.Offset center = ui.Offset(comp.width * 0.5, comp.height * 0.5);
      final bool entered = renderer.dispatchPointerEvent(
        PointerListenerEvent.pointerMove,
        center,
        sm,
        compositionIndex: 21,
      );
      final bool downed = renderer.dispatchPointerEvent(
        PointerListenerEvent.pointerDown,
        center,
        sm,
        compositionIndex: 21,
      );
      expect(entered || downed, isTrue);
      // Verify at least one listener target on 08_Rabbit is visible with opacity 0.0
      expect(
        sm.machine.listeners.any((StateMachineListenerData l) {
          final NodeData n = comp.nodes[l.targetNodeIndex];
          return n.visible && n.opacity == 0.0;
        }),
        isTrue,
      );
      renderer.dispose();
      anim.dispose();
    });

    test(
        'StateMachineFireEvent (enter/exit/transition start & end), KeyFrameCallback bubbling, same-artboard event listener & VM actions in handleNestedEvent',
        () async {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(435, <int, Object>{557: 'VM'})
        ..addObject(431, <int, Object>{557: 'score'})
        ..addObject(437, <int, Object>{557: 'Default', 566: 0})
        ..addObject(442, <int, Object>{554: 0, 575: 0.0})
        // Artboard 0 (Parent)
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'Parent',
          RivePropKey.width: 200.0,
          RivePropKey.height: 200.0,
          583: 0,
        })
        // obj 1: NestedArtboard -> Child AB 1
        ..addObject(RiveTypeKey.nestedArtboard, <int, Object>{
          RivePropKey.name: 'ChildPrecomp',
          RivePropKey.parentId: 0,
          RivePropKey.nestedArtboardId: 1,
        })
        // obj 2: NestedStateMachine
        ..addObject(RiveTypeKey.nestedStateMachine, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.nestedAnimationId: 0,
        })
        // obj 3..7: Events on Parent
        ..addObject(RiveTypeKey.event, <int, Object>{
          RivePropKey.name: 'EnterA',
          RivePropKey.parentId: 0,
        })
        ..addObject(RiveTypeKey.event, <int, Object>{
          RivePropKey.name: 'ExitA',
          RivePropKey.parentId: 0,
        })
        ..addObject(RiveTypeKey.event, <int, Object>{
          RivePropKey.name: 'TrStart',
          RivePropKey.parentId: 0,
        })
        ..addObject(RiveTypeKey.event, <int, Object>{
          RivePropKey.name: 'TrEnd',
          RivePropKey.parentId: 0,
        })
        ..addObject(RiveTypeKey.event, <int, Object>{
          RivePropKey.name: 'LocalBeat',
          RivePropKey.parentId: 0,
        })
        // Parent Anim 0 with KeyFrameCallback firing LocalBeat at frame 6 (0.1s @ 60fps)
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'A',
          RivePropKey.animFps: 60,
          RivePropKey.animDuration: 60,
          RivePropKey.animLoop: 0,
        })
        ..addObject(RiveTypeKey.keyedObject, <int, Object>{
          RivePropKey.keyedObjectId: 7,
        })
        ..addObject(RiveTypeKey.keyedProperty, <int, Object>{
          RivePropKey.keyedPropertyKey: 395,
        })
        ..addObject(RiveTypeKey.keyFrameCallback, <int, Object>{
          RivePropKey.kfFrame: 6,
        })
        // Parent Anim 1
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'B',
          RivePropKey.animFps: 60,
          RivePropKey.animDuration: 60,
        })
        // Parent SM
        ..addObject(RiveTypeKey.stateMachine, <int, Object>{
          RivePropKey.animName: 'ParentSM',
        })
        ..addObject(RiveTypeKey.stateMachineTrigger, <int, Object>{
          RivePropKey.smName: 'Next',
        })
        ..addObject(RiveTypeKey.stateMachineBool, <int, Object>{
          RivePropKey.smName: 'HeardLocalBeat',
          RivePropKey.smBoolValue: 0,
        })
        ..addObject(RiveTypeKey.stateMachineBool, <int, Object>{
          RivePropKey.smName: 'HeardChildBeat',
          RivePropKey.smBoolValue: 0,
        })
        ..addObject(RiveTypeKey.stateMachineLayer, <int, Object>{
          RivePropKey.smName: 'L0',
        })
        ..addObject(RiveTypeKey.entryState, <int, Object>{})
        ..addObject(RiveTypeKey.stateTransition, <int, Object>{
          RivePropKey.transitionStateToId: 1,
        })
        ..addObject(RiveTypeKey.animationState, <int, Object>{
          RivePropKey.stateAnimationId: 0,
        })
        ..addObject(RiveTypeKey.stateMachineFireEvent, <int, Object>{
          RivePropKey.stateMachineFireEventId: 3,
          RivePropKey.fireActionOccurs: 0,
        })
        ..addObject(RiveTypeKey.stateMachineFireEvent, <int, Object>{
          RivePropKey.stateMachineFireEventId: 4,
          RivePropKey.fireActionOccurs: 1,
        })
        ..addObject(RiveTypeKey.stateTransition, <int, Object>{
          RivePropKey.transitionStateToId: 2,
          RivePropKey.transitionDuration: 200, // 0.2s
        })
        ..addObject(RiveTypeKey.transitionTriggerCondition, <int, Object>{
          RivePropKey.conditionInputId: 0,
        })
        ..addObject(RiveTypeKey.stateMachineFireEvent, <int, Object>{
          RivePropKey.stateMachineFireEventId: 5,
          RivePropKey.fireActionOccurs: 0,
        })
        ..addObject(RiveTypeKey.stateMachineFireEvent, <int, Object>{
          RivePropKey.stateMachineFireEventId: 6,
          RivePropKey.fireActionOccurs: 1,
        })
        ..addObject(RiveTypeKey.animationState, <int, Object>{
          RivePropKey.stateAnimationId: 1,
        })
        // Same-artboard event listener (target=0) for LocalBeat (obj 7)
        ..addObject(RiveTypeKey.stateMachineListener, <int, Object>{
          RivePropKey.listenerTargetId: 0,
          RivePropKey.listenerTypeValue: 5,
          RivePropKey.listenerEventId: 7,
        })
        ..addObject(RiveTypeKey.listenerBoolChange, <int, Object>{
          RivePropKey.listenerInputId: 1,
          RivePropKey.listenerBoolValue: 1,
        })
        // Nested event listener (target=1 ChildPrecomp) for ChildBeat (obj 1 in Child AB)
        // setting HeardChildBeat=true AND VM score=99!
        ..addObject(RiveTypeKey.stateMachineListener, <int, Object>{
          RivePropKey.listenerTargetId: 1,
          RivePropKey.listenerTypeValue: 5,
          RivePropKey.listenerEventId: 1,
        })
        ..addObject(RiveTypeKey.listenerBoolChange, <int, Object>{
          RivePropKey.listenerInputId: 2,
          RivePropKey.listenerBoolValue: 1,
        })
        ..addObject(RiveTypeKey.listenerVmNumberChange, <int, Object>{
          636: 99.0,
        })
        ..addObject(RiveTypeKey.dataBindContext, <int, Object>{
          587: 1,
          588: _vmPathBytes(<int>[0, 0]),
        })
        // Artboard 1 (Child)
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'Child',
          RivePropKey.width: 100.0,
          RivePropKey.height: 100.0,
        })
        // obj 1 in Child: Event "ChildBeat"
        ..addObject(RiveTypeKey.event, <int, Object>{
          RivePropKey.name: 'ChildBeat',
          RivePropKey.parentId: 0,
        })
        // obj 2 in Child: Event "ChildUnhandled" (should bubble all the way to host onEvent!)
        ..addObject(RiveTypeKey.event, <int, Object>{
          RivePropKey.name: 'ChildUnhandled',
          RivePropKey.parentId: 0,
        })
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'ChildAnim',
          RivePropKey.animFps: 60,
          RivePropKey.animDuration: 60,
          RivePropKey.animLoop: 0,
        })
        ..addObject(RiveTypeKey.keyedObject, <int, Object>{
          RivePropKey.keyedObjectId: 1,
        })
        ..addObject(RiveTypeKey.keyedProperty, <int, Object>{
          RivePropKey.keyedPropertyKey: 395,
        })
        ..addObject(RiveTypeKey.keyFrameCallback, <int, Object>{
          RivePropKey.kfFrame: 12,
        })
        ..addObject(RiveTypeKey.keyedObject, <int, Object>{
          RivePropKey.keyedObjectId: 2,
        })
        ..addObject(RiveTypeKey.keyedProperty, <int, Object>{
          RivePropKey.keyedPropertyKey: 395,
        })
        ..addObject(RiveTypeKey.keyFrameCallback, <int, Object>{
          RivePropKey.kfFrame: 18,
        })
        ..addObject(RiveTypeKey.stateMachine, <int, Object>{
          RivePropKey.animName: 'ChildSM',
        })
        ..addObject(RiveTypeKey.stateMachineLayer, <int, Object>{
          RivePropKey.smName: 'CL0',
        })
        ..addObject(RiveTypeKey.entryState, <int, Object>{})
        ..addObject(RiveTypeKey.stateTransition, <int, Object>{
          RivePropKey.transitionStateToId: 1,
        })
        ..addObject(RiveTypeKey.animationState, <int, Object>{
          RivePropKey.stateAnimationId: 0,
        });

      final CompiledAnimation anim = await _compileRive(
        w.toBytes(),
        optimization: OptimizationConfig.balanced(),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final StateMachineRunner sm = eval.createStateMachineRunner(0);
      eval.stateMachine = sm;

      // EnterA fired during Entry -> State 1 in constructor
      expect(sm.drainPendingEvents(), contains('EnterA'));

      final List<String> hostEvents = <String>[];
      sm.onEvent = hostEvents.add;

      // Step 0.15s (frame 9): crosses LocalBeat (frame 6) on Parent!
      eval.advanceStateMachine(0.15);
      expect(hostEvents, contains('LocalBeat'));
      expect(sm.getBool('HeardLocalBeat'), isTrue);

      // Step another 0.20s (t=0.35s, frame 21): Child crosses ChildBeat (12) & ChildUnhandled (18)!
      eval.advanceStateMachine(0.20);
      expect(sm.getBool('HeardChildBeat'), isTrue);
      expect(
          eval.viewModelRuntime!.getNumber(<int>[0, 0]), closeTo(99.0, 1e-4));
      expect(hostEvents, contains('ChildUnhandled'));

      // Fire trigger to transition State 1 -> State 2 (0.2s crossfade)
      sm.fireTrigger('Next');
      eval.advanceStateMachine(0.05);
      expect(hostEvents, containsAllInOrder(<String>['ExitA', 'TrStart']));
      expect(hostEvents, isNot(contains('TrEnd')));

      // Complete crossfade -> TrEnd fires!
      eval.advanceStateMachine(0.20);
      expect(hostEvents, contains('TrEnd'));

      anim.dispose();
    });

    test(
        'NestedRemapAnimation honors animationId, child fps, duration scaling, and runs child dataBindings & liveConstraints',
        () async {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(435, <int, Object>{557: 'ChildVM'})
        ..addObject(431, <int, Object>{557: 'boundY'})
        ..addObject(437, <int, Object>{557: 'Default', 566: 0})
        ..addObject(442, <int, Object>{554: 0, 575: 77.0})
        // Artboard 0 (Parent): 1s anim @ 60fps remapping child's 2nd anim (4s @ 30fps) at t=0.5
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'Parent',
          RivePropKey.width: 200.0,
          RivePropKey.height: 200.0,
        })
        ..addObject(RiveTypeKey.nestedArtboard, <int, Object>{
          RivePropKey.name: 'Host',
          RivePropKey.parentId: 0,
          RivePropKey.nestedArtboardId: 1,
        })
        ..addObject(RiveTypeKey.nestedRemapAnimation, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.nestedAnimationId: 1, // 2nd animation!
        })
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'Drive',
          RivePropKey.animFps: 60,
          RivePropKey.animDuration: 60,
        })
        ..addObject(RiveTypeKey.keyedObject, <int, Object>{
          RivePropKey.keyedObjectId: 2,
        })
        ..addObject(RiveTypeKey.keyedProperty, <int, Object>{
          RivePropKey.keyedPropertyKey: RivePropKey.nestedRemapTime,
        })
        ..addObject(RiveTypeKey.keyFrameDouble, <int, Object>{
          RivePropKey.kfFrame: 0,
          RivePropKey.kfInterpolationType: 1,
          RivePropKey.kfDoubleValue: 0.5,
        })
        ..addObject(RiveTypeKey.keyFrameDouble, <int, Object>{
          RivePropKey.kfFrame: 60,
          RivePropKey.kfInterpolationType: 1,
          RivePropKey.kfDoubleValue: 0.5,
        })
        // Artboard 1 (Child) bound to ChildVM (0)
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'Child',
          RivePropKey.width: 100.0,
          RivePropKey.height: 100.0,
          583: 0,
        })
        // obj 1: Mover animated by Child Anim 1 (0 -> 200) and DataBound on Y to ChildVM.boundY (77)
        ..addObject(RiveTypeKey.node, <int, Object>{
          RivePropKey.name: 'Mover',
          RivePropKey.parentId: 0,
          RivePropKey.x: 0.0,
          RivePropKey.y: 0.0,
        })
        ..addObject(RiveTypeKey.dataBindContext, <int, Object>{
          586: RivePropKey.y,
          587: 0,
          588: _vmPathBytes(<int>[0, 0]),
        })
        // Child Anim 0 (ignored by animationId=1): moves X to 999
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'WrongAnim',
          RivePropKey.animFps: 60,
          RivePropKey.animDuration: 60,
        })
        ..addObject(RiveTypeKey.keyedObject, <int, Object>{
          RivePropKey.keyedObjectId: 1,
        })
        ..addObject(RiveTypeKey.keyedProperty, <int, Object>{
          RivePropKey.keyedPropertyKey: RivePropKey.x,
        })
        ..addObject(RiveTypeKey.keyFrameDouble, <int, Object>{
          RivePropKey.kfFrame: 0,
          RivePropKey.kfInterpolationType: 1,
          RivePropKey.kfDoubleValue: 999.0,
        })
        // Child Anim 1 (30fps, 120f = 4.0s): X goes 0 -> 200, so at t=0.5 (2.0s = frame 60 @ 30fps) X == 100!
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'TargetAnim',
          RivePropKey.animFps: 30,
          RivePropKey.animDuration: 120,
        })
        ..addObject(RiveTypeKey.keyedObject, <int, Object>{
          RivePropKey.keyedObjectId: 1,
        })
        ..addObject(RiveTypeKey.keyedProperty, <int, Object>{
          RivePropKey.keyedPropertyKey: RivePropKey.x,
        })
        ..addObject(RiveTypeKey.keyFrameDouble, <int, Object>{
          RivePropKey.kfFrame: 0,
          RivePropKey.kfInterpolationType: 1,
          RivePropKey.kfDoubleValue: 0.0,
        })
        ..addObject(RiveTypeKey.keyFrameDouble, <int, Object>{
          RivePropKey.kfFrame: 120,
          RivePropKey.kfInterpolationType: 1,
          RivePropKey.kfDoubleValue: 200.0,
        });

      final CompiledAnimation anim = await _compileRive(w.toBytes());
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      eval.evaluateClip(0, 0.0);
      final AnimationRenderer renderer = AnimationRenderer(
        animation: anim,
        evaluator: eval,
      );
      final ui.PictureRecorder rec = ui.PictureRecorder();
      final ui.Canvas canvas = ui.Canvas(rec);
      renderer.paint(canvas, currentFrame: 0.0);
      rec.endRecording().dispose();

      final int moverIdx = anim.data.compositions[1].nodes.indexWhere(
        (NodeData n) => anim.data.stringAt(n.nameId) == 'Mover',
      );
      expect(moverIdx, greaterThanOrEqualTo(0));
      // TargetAnim @ frame 60 (t=0.5 of 120f @ 30fps) => posX == 100.0 (not 999, not 25!)
      expect(eval.nodeStatesByComp[1][moverIdx].posX, closeTo(100.0, 1e-2));
      // Child DataBinding ran during evaluateComposition => posY == 77.0!
      expect(eval.nodeStatesByComp[1][moverIdx].posY, closeTo(77.0, 1e-2));

      renderer.dispose();
      anim.dispose();
    });
  });

  group(
      'T6.2 — Runtime: Live Constraints (Transform TRS, Scale, Clamps, 3-Bone IK, Distance), BlendDirect & Click',
      () {
    test(
        'live TransformConstraint 180 deg at strength=0.5 preserves scale 1.0 and honors originX/Y',
        () async {
      final VectorAnimationData model = VectorAnimationData(
        width: 200,
        height: 200,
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
        compositions: <CompositionData>[
          CompositionData(
            width: 200,
            height: 200,
            nodes: <NodeData>[
              const NodeData(id: 0, kind: NodeKind.group),
              const NodeData(
                id: 1,
                kind: NodeKind.group,
                parentIndex: 0,
                transform: TransformData(
                  posX: 100,
                  posY: 0,
                  rotation: math.pi,
                  scaleX: 1.0,
                  scaleY: 1.0,
                ),
              ),
              const NodeData(
                id: 2,
                kind: NodeKind.group,
                parentIndex: 0,
                transform: TransformData(
                  posX: 0,
                  posY: 0,
                  rotation: 0.0,
                  scaleX: 1.0,
                  scaleY: 1.0,
                ),
              ),
            ],
          ),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
              fps: 60, inPoint: 0, outPoint: 60, tracks: <TrackData>[]),
        ],
        stateMachines: const <StateMachineData>[],
        liveConstraints: const <LiveConstraintData>[
          LiveConstraintData(
            kind: LiveConstraintKind.transform,
            compositionIndex: 0,
            ownerNodeIndex: 2,
            targetNodeIndex: 1,
            param0: 0.5, // strength
            param1: 20.0, // originX
            param2: 0.0, // originY
          ),
        ],
      );
      final CompiledAnimation anim = await _compileModel(model);
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      eval.evaluateClip(0, 0.0);

      final EvaluatedNodeState owner = eval.nodeStatesByComp[0][2];
      expect(owner.scaleX, closeTo(1.0, 1e-4));
      expect(owner.scaleY, closeTo(1.0, 1e-4));
      expect(owner.rotation.abs(), closeTo(math.pi / 2.0, 1e-4));
      expect(owner.posX, closeTo(40.0, 1e-3));
      expect(owner.posY, closeTo(0.0, 1e-3));
      anim.dispose();
    });

    test(
        'live Scale, clamped & negative-strength Translation & Rotation, 3-bone CCD IK, and coincident DistanceConstraint',
        () async {
      final VectorAnimationData model = VectorAnimationData(
        width: 400,
        height: 400,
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
        compositions: <CompositionData>[
          CompositionData(
            width: 400,
            height: 400,
            nodes: <NodeData>[
              const NodeData(id: 0, kind: NodeKind.group),
              // 1: Target at (100, 0), rot=1.0, scale=(3.0, 2.0)
              const NodeData(
                id: 1,
                kind: NodeKind.group,
                parentIndex: 0,
                transform: TransformData(
                  posX: 100,
                  posY: 0,
                  rotation: 1.0,
                  scaleX: 3.0,
                  scaleY: 2.0,
                ),
              ),
              // 2: Scale owner (clamped maxX=2.0, strength=1.0 -> scaleX=2.0, scaleY=2.0)
              const NodeData(id: 2, kind: NodeKind.group, parentIndex: 0),
              // 3: Translation owner (clamped maxX=40, negative strength=-0.5 -> 0 + (40 - 0)*-0.5 = -20)
              const NodeData(id: 3, kind: NodeKind.group, parentIndex: 0),
              // 4: Rotation owner (clamped max=0.6, negative strength=-0.5 -> 0 + 0.6 * -0.5 = -0.3)
              const NodeData(id: 4, kind: NodeKind.group, parentIndex: 0),
              // 5: Distance owner coincident with target at (100, 0) -> exact dist 25 => (125, 0)
              const NodeData(
                id: 5,
                kind: NodeKind.group,
                parentIndex: 0,
                transform: TransformData(posX: 100, posY: 0),
              ),
              // 6, 7, 8: 3-bone IK chain (lengths 50, 50, 50 = 150 reach), target 9 at (80, 60)
              const NodeData(
                id: 6,
                kind: NodeKind.bone,
                parentIndex: 0,
                boneLength: 50.0,
              ),
              const NodeData(
                id: 7,
                kind: NodeKind.bone,
                parentIndex: 6,
                boneLength: 50.0,
                transform: TransformData(posX: 50.0),
              ),
              const NodeData(
                id: 8,
                kind: NodeKind.bone,
                parentIndex: 7,
                boneLength: 50.0,
                transform: TransformData(posX: 50.0),
              ),
              const NodeData(
                id: 9,
                kind: NodeKind.group,
                parentIndex: 0,
                transform: TransformData(posX: 80.0, posY: 60.0),
              ),
            ],
          ),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
              fps: 60, inPoint: 0, outPoint: 60, tracks: <TrackData>[]),
        ],
        stateMachines: const <StateMachineData>[],
        liveConstraints: const <LiveConstraintData>[
          LiveConstraintData(
            kind: LiveConstraintKind.scale,
            compositionIndex: 0,
            ownerNodeIndex: 2,
            targetNodeIndex: 1,
            param0: 1.0,
            param1: 1.0,
            param2: 1.0,
            clampFlags: 2, // maxX
            maxX: 2.0,
          ),
          LiveConstraintData(
            kind: LiveConstraintKind.translation,
            compositionIndex: 0,
            ownerNodeIndex: 3,
            targetNodeIndex: 1,
            param0: -0.5, // negative strength!
            param1: 1.0,
            param2: 1.0,
            clampFlags: 2, // maxX=40
            maxX: 40.0,
          ),
          LiveConstraintData(
            kind: LiveConstraintKind.rotation,
            compositionIndex: 0,
            ownerNodeIndex: 4,
            targetNodeIndex: 1,
            param0: -0.5, // negative strength!
            param1: 1.0,
            clampFlags: 2, // maxX=0.6
            maxX: 0.6,
          ),
          LiveConstraintData(
            kind: LiveConstraintKind.distance,
            compositionIndex: 0,
            ownerNodeIndex: 5,
            targetNodeIndex: 1,
            flags: 2, // exact
            param0: 25.0,
            param1: 1.0,
          ),
          LiveConstraintData(
            kind: LiveConstraintKind.ik,
            compositionIndex: 0,
            ownerNodeIndex: 8,
            secondaryNodeIndex: 7,
            targetNodeIndex: 9,
            param0: 1.0,
            param1: 2.0, // parentBoneCount = 2 -> 3-bone chain!
          ),
        ],
      );

      final CompiledAnimation anim = await _compileModel(model);
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      eval.evaluateClip(0, 0.0);

      // Scale constraint
      expect(eval.nodeStatesByComp[0][2].scaleX, closeTo(2.0, 1e-3));
      expect(eval.nodeStatesByComp[0][2].scaleY, closeTo(2.0, 1e-3));

      // Clamped + negative-strength Translation
      expect(eval.nodeStatesByComp[0][3].posX, closeTo(-20.0, 1e-3));

      // Clamped + negative-strength Rotation
      expect(eval.nodeStatesByComp[0][4].rotation, closeTo(-0.3, 1e-3));

      // Coincident Distance constraint (no NaN, pushed to exact 25)
      final EvaluatedNodeState distSt = eval.nodeStatesByComp[0][5];
      expect(distSt.posX.isFinite && distSt.posY.isFinite, isTrue);
      final double ddx = distSt.posX - 100.0;
      final double ddy = distSt.posY;
      expect(math.sqrt(ddx * ddx + ddy * ddy), closeTo(25.0, 1e-3));

      // 3-bone CCD IK tip reaches target (80, 60)!
      final double r0 = eval.nodeStatesByComp[0][6].rotation;
      final double r1 = eval.nodeStatesByComp[0][7].rotation;
      final double r2 = eval.nodeStatesByComp[0][8].rotation;
      final double tipX = 50.0 * math.cos(r0) +
          50.0 * math.cos(r0 + r1) +
          50.0 * math.cos(r0 + r1 + r2);
      final double tipY = 50.0 * math.sin(r0) +
          50.0 * math.sin(r0 + r1) +
          50.0 * math.sin(r0 + r1 + r2);
      final double ikDx = tipX - 80.0;
      final double ikDy = tipY - 60.0;
      expect(math.sqrt(ikDx * ikDx + ikDy * ikDy), lessThan(0.5));

      anim.dispose();
    });

    test(
        'ListenerType.click verifies down-then-up same target and rejects mismatch',
        () async {
      final VectorAnimationData model = VectorAnimationData(
        width: 200,
        height: 100,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: CodecFlags.hasStateMachines,
        strings: const <String>['SM', 'ClickA', 'ClickB', 'L0', 'Entry'],
        images: const <ImageAssetData>[],
        geometries: <GeometryData>[
          GeometryData(
            kind: GeometryKind.rect,
            fillRule: PathFillRule.nonZero,
            params: Float32List.fromList(<double>[0, 0, 80, 80, 0, 0]),
          ),
        ],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
        ],
        textConfigs: const <TextConfigData>[],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[
          CompositionData(
            width: 200,
            height: 100,
            nodes: <NodeData>[
              NodeData(id: 0, kind: NodeKind.group),
              // Button A at (0..80, 0..80)
              NodeData(
                id: 1,
                kind: NodeKind.shape,
                parentIndex: 0,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
              // Button B at (100..180, 0..80)
              NodeData(
                id: 2,
                kind: NodeKind.shape,
                parentIndex: 0,
                transform: TransformData(posX: 100),
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
        ],
        animations: const <AnimationClipData>[],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 0,
            inputs: <StateMachineInputData>[
              StateMachineInputData(
                nameId: 1,
                kind: StateMachineInputKind.boolean,
              ),
              StateMachineInputData(
                nameId: 2,
                kind: StateMachineInputKind.boolean,
              ),
            ],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                nameId: 3,
                states: <StateData>[
                  StateData(kind: StateKind.entry, nameId: 4)
                ],
                transitions: <StateTransitionData>[],
              ),
            ],
            listeners: <StateMachineListenerData>[
              StateMachineListenerData(
                targetNodeIndex: 1,
                event: PointerListenerEvent.click,
                inputIndex: 0,
                boolValue: true,
              ),
              StateMachineListenerData(
                targetNodeIndex: 2,
                event: PointerListenerEvent.click,
                inputIndex: 1,
                boolValue: true,
              ),
            ],
          ),
        ],
      );

      final CompiledAnimation anim = await _compileModel(model);
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final StateMachineRunner sm = eval.createStateMachineRunner(0);
      eval.stateMachine = sm;
      eval.advanceStateMachine(0.0);
      final AnimationRenderer renderer = AnimationRenderer(
        animation: anim,
        evaluator: eval,
      );

      const ui.Offset ptA = ui.Offset(40, 40);
      const ui.Offset ptB = ui.Offset(140, 40);

      // 1. Bare pointerUp on A without pointerDown -> click MUST NOT fire!
      renderer.dispatchPointerEvent(PointerListenerEvent.pointerUp, ptA, sm);
      expect(sm.getBool('ClickA'), isFalse);

      // 2. pointerDown on A, pointerUp on B -> mismatched target, neither clicks!
      renderer.dispatchPointerEvent(PointerListenerEvent.pointerDown, ptA, sm);
      renderer.dispatchPointerEvent(PointerListenerEvent.pointerUp, ptB, sm);
      expect(sm.getBool('ClickA'), isFalse);
      expect(sm.getBool('ClickB'), isFalse);

      // 3. pointerDown on B, pointerUp on B -> matching target, ClickB FIRES!
      renderer.dispatchPointerEvent(PointerListenerEvent.pointerDown, ptB, sm);
      expect(sm.getBool('ClickB'), isFalse); // Not fired on down!
      renderer.dispatchPointerEvent(PointerListenerEvent.pointerUp, ptB, sm);
      expect(sm.getBool('ClickB'), isTrue);
      expect(sm.getBool('ClickA'), isFalse);

      renderer.dispose();
      anim.dispose();
    });

    test(
        'BlendStateDirect additive blending adds deltas from rest without frame drift and honors blendSource==2 VM mix',
        () async {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(435, <int, Object>{557: 'VM'})
        ..addObject(431, <int, Object>{557: 'mixA'})
        ..addObject(431, <int, Object>{557: 'mixB'})
        ..addObject(437, <int, Object>{557: 'Default', 566: 0})
        ..addObject(442, <int, Object>{554: 0, 575: 50.0}) // mixA = 50%
        ..addObject(442, <int, Object>{554: 1, 575: 50.0}) // mixB = 50%
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'AddBlendAB',
          RivePropKey.width: 200.0,
          RivePropKey.height: 200.0,
          583: 0,
        })
        // obj 1: Node at rest posX = 10.0
        ..addObject(RiveTypeKey.node, <int, Object>{
          RivePropKey.name: 'Target',
          RivePropKey.parentId: 0,
          RivePropKey.x: 10.0,
        })
        // Anim 0 (Base): posX = 100.0
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'Base',
          RivePropKey.animFps: 60,
          RivePropKey.animDuration: 60,
        })
        ..addObject(RiveTypeKey.keyedObject, <int, Object>{
          RivePropKey.keyedObjectId: 1,
        })
        ..addObject(RiveTypeKey.keyedProperty, <int, Object>{
          RivePropKey.keyedPropertyKey: RivePropKey.x,
        })
        ..addObject(RiveTypeKey.keyFrameDouble, <int, Object>{
          RivePropKey.kfFrame: 0,
          RivePropKey.kfInterpolationType: 1,
          RivePropKey.kfDoubleValue: 100.0,
        })
        // Anim 1 (Add1): posX = 30.0 (delta from rest 10 = +20)
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'Add1',
          RivePropKey.animFps: 60,
          RivePropKey.animDuration: 60,
        })
        ..addObject(RiveTypeKey.keyedObject, <int, Object>{
          RivePropKey.keyedObjectId: 1,
        })
        ..addObject(RiveTypeKey.keyedProperty, <int, Object>{
          RivePropKey.keyedPropertyKey: RivePropKey.x,
        })
        ..addObject(RiveTypeKey.keyFrameDouble, <int, Object>{
          RivePropKey.kfFrame: 0,
          RivePropKey.kfInterpolationType: 1,
          RivePropKey.kfDoubleValue: 30.0,
        })
        // Anim 2 (Add2): posX = 50.0 (delta from rest 10 = +40)
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'Add2',
          RivePropKey.animFps: 60,
          RivePropKey.animDuration: 60,
        })
        ..addObject(RiveTypeKey.keyedObject, <int, Object>{
          RivePropKey.keyedObjectId: 1,
        })
        ..addObject(RiveTypeKey.keyedProperty, <int, Object>{
          RivePropKey.keyedPropertyKey: RivePropKey.x,
        })
        ..addObject(RiveTypeKey.keyFrameDouble, <int, Object>{
          RivePropKey.kfFrame: 0,
          RivePropKey.kfInterpolationType: 1,
          RivePropKey.kfDoubleValue: 50.0,
        })
        // StateMachine with L0=Base, L1=Additive BlendStateDirect (mixA=50%, mixB=50%)
        ..addObject(RiveTypeKey.stateMachine, <int, Object>{
          RivePropKey.animName: 'SM',
        })
        ..addObject(RiveTypeKey.stateMachineLayer, <int, Object>{
          RivePropKey.smName: 'L0',
        })
        ..addObject(RiveTypeKey.entryState, <int, Object>{})
        ..addObject(RiveTypeKey.stateTransition, <int, Object>{
          RivePropKey.transitionStateToId: 1,
        })
        ..addObject(RiveTypeKey.animationState, <int, Object>{
          RivePropKey.stateAnimationId: 0,
        })
        ..addObject(RiveTypeKey.stateMachineLayer, <int, Object>{
          RivePropKey.smName: 'L1',
        })
        ..addObject(RiveTypeKey.entryState, <int, Object>{})
        ..addObject(RiveTypeKey.stateTransition, <int, Object>{
          RivePropKey.transitionStateToId: 1,
        })
        ..addObject(RiveTypeKey.blendStateDirect, <int, Object>{
          RivePropKey.name: 'AddDirect',
          RivePropKey.layerStateFlags: 1, // additive!
        })
        ..addObject(RiveTypeKey.blendAnimationDirect, <int, Object>{
          RivePropKey.blendAnimationId: 1,
          RivePropKey.blendDirectSource: 2, // VM mixA
        })
        ..addObject(RiveTypeKey.dataBindContext, <int, Object>{
          587: 0,
          588: _vmPathBytes(<int>[0, 0]),
        })
        ..addObject(RiveTypeKey.blendAnimationDirect, <int, Object>{
          RivePropKey.blendAnimationId: 2,
          RivePropKey.blendDirectSource: 2, // VM mixB
        })
        ..addObject(RiveTypeKey.dataBindContext, <int, Object>{
          587: 0,
          588: _vmPathBytes(<int>[0, 1]),
        });

      final CompiledAnimation anim = await _compileRive(w.toBytes());
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final StateMachineRunner sm = eval.createStateMachineRunner(0);
      eval.stateMachine = sm;

      final int targetIdx = anim.data.compositions[0].nodes.indexWhere(
        (NodeData n) => anim.data.stringAt(n.nameId) == 'Target',
      );
      // Base=100 + (30-10)*0.5 (+10) + (50-10)*0.5 (+20) = 130.0!
      eval.advanceStateMachine(0.016);
      expect(eval.nodeStatesByComp[0][targetIdx].posX, closeTo(130.0, 1e-3));

      // Advancing more frames must NOT drift!
      eval.advanceStateMachine(0.016);
      eval.advanceStateMachine(0.016);
      expect(eval.nodeStatesByComp[0][targetIdx].posX, closeTo(130.0, 1e-3));

      // Mutating VM mixB from 50 -> 100 updates result live to 100 + 10 + 40 = 150.0!
      eval.viewModelRuntime!.setNumber(<int>[0, 1], 100.0);
      eval.advanceStateMachine(0.016);
      expect(eval.nodeStatesByComp[0][targetIdx].posX, closeTo(150.0, 1e-3));

      anim.dispose();
    });
  });
}
