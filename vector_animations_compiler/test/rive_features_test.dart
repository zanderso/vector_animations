// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

Uint8List _vmPathBytes(List<int> ids) {
  final AnimationWriteBuffer buf = AnimationWriteBuffer();
  for (final int id in ids) {
    buf.putVarUint(id);
  }
  return buf.takeBytes();
}

void main() {
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  VectorAnimationData compileAndDecode(
    Uint8List riv, {
    OptimizationConfig? optimization,
  }) {
    final CompilationResult res = compiler.compileRive(
      riv,
      optimization: optimization ?? OptimizationConfig.none(),
    );
    return codec.decode(res.bytes);
  }

  group('T6.1 — Binary parser error paths, ToC hygiene & re-entrancy', () {
    test('rejects bad magic header', () {
      final Uint8List bad = Uint8List.fromList(<int>[
        0x58,
        0x58,
        0x58,
        0x58,
        7,
        0,
        1,
        0,
      ]);
      expect(() => compiler.compileRive(bad), throwsFormatException);
    });

    test('rejects major version < 7', () {
      final Uint8List old = Uint8List.fromList(<int>[
        0x52,
        0x49,
        0x56,
        0x45,
        6,
        0,
        1,
        0,
      ]);
      expect(() => compiler.compileRive(old), throwsFormatException);
    });

    test('rejects truncated header, ToC, uint32, float32, varuint, and bytes',
        () {
      // Too short (< 8 bytes)
      expect(
        () => compiler.compileRive(Uint8List.fromList(<int>[0x52, 0x49, 0x56])),
        throwsFormatException,
      );

      // Truncated ToC backing-type uint32 (key 4 present, only 2 bytes after 0)
      final Uint8List truncToc = Uint8List.fromList(<int>[
        0x52, 0x49, 0x56, 0x45, // RIVE
        7, 0, 1, // v7.0, fileId=1
        4, 0, // ToC key=4, end=0
        0x01, 0x00, // truncated uint32!
      ]);
      expect(() => compiler.compileRive(truncToc), throwsFormatException);

      // Truncated float32 property payload
      final Uint8List truncFloat = Uint8List.fromList(<int>[
        0x52, 0x49, 0x56, 0x45,
        7, 0, 1,
        7, 0, // key=7 (width, float32)
        2, 0, 0, 0, // backing=2 (float32)
        1, // Artboard
        7, 0x00, 0x00, // only 2 bytes of float32!
      ]);
      expect(() => compiler.compileRive(truncFloat), throwsFormatException);

      // Truncated length-prefixed bytes/string payload
      final Uint8List truncBytes = Uint8List.fromList(<int>[
        0x52, 0x49, 0x56, 0x45,
        7, 0, 1,
        4, 0, // key=4 (name, string/bytes)
        1, 0, 0, 0, // backing=1 (string)
        1, // Artboard
        4, 10, 0x41, 0x42, // declares 10 bytes, only 2 present!
      ]);
      expect(() => compiler.compileRive(truncBytes), throwsFormatException);

      // Unterminated varuint
      final Uint8List truncVaruint = Uint8List.fromList(<int>[
        0x52, 0x49, 0x56, 0x45,
        7, 0, 1,
        0, // empty ToC
        0x80, 0x80, // unterminated varuint!
      ]);
      expect(() => compiler.compileRive(truncVaruint), throwsFormatException);
    });

    test('compiles empty artboard cleanly', () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'Empty',
          RivePropKey.width: 320.0,
          RivePropKey.height: 240.0,
        });
      final VectorAnimationData data = compileAndDecode(w.toBytes());
      expect(data.compositions.length, 1);
      expect(data.width, closeTo(320.0, 1e-4));
      expect(data.height, closeTo(240.0, 1e-4));
      expect(data.compositions.first.nodes, isNotEmpty);
    });

    test(
        'preserves arbitrary binary payloads in unknown ToC string-backed props without corruption',
        () {
      final Uint8List rawPayload = Uint8List.fromList(<int>[
        0xFF,
        0xFE,
        0x80,
        0x00,
        0xC3,
        0x28,
        0xA0,
        0xA1,
      ]);
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'BinaryPropHost',
          RivePropKey.width: 200.0,
          RivePropKey.height: 200.0,
          999: rawPayload, // Unknown custom property with ToC backing=string(1)
        });
      final VectorAnimationData data = compileAndDecode(w.toBytes());
      expect(data.stringAt(data.compositions.first.nameId), 'BinaryPropHost');
    });

    test(
        'back-to-back compiles with different artboards do not leak static state',
        () {
      final RiveBinaryWriter w1 = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'First',
          RivePropKey.width: 100.0,
          RivePropKey.height: 100.0,
        });
      final RiveBinaryWriter w2 = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'Second',
          RivePropKey.width: 400.0,
          RivePropKey.height: 300.0,
        });
      final VectorAnimationData d1 = compileAndDecode(w1.toBytes());
      final VectorAnimationData d2 = compileAndDecode(w2.toBytes());
      expect(d1.width, closeTo(100.0, 1e-4));
      expect(d2.width, closeTo(400.0, 1e-4));
    });
  });

  group(
      'T6.1 — Hidden hitboxes, NestedArtboardLeaf/Layout, FireEvent, NestedRemap, Blend1DVM',
      () {
    test(
        'hidden listener hitbox emits visible=true, opacity=0.0 in BOTH Tree and DrawOrder branches',
        () {
      for (final bool useDrawOrder in <bool>[false, true]) {
        final RiveBinaryWriter w = RiveBinaryWriter()
          ..addObject(RiveTypeKey.backboard, <int, Object>{});
        // Artboard (0)
        w.addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'HitboxAB',
          RivePropKey.width: 200.0,
          RivePropKey.height: 200.0,
        });
        // Shape 1: Hidden listener hitbox (drawableFlags = 1)
        w.addObject(RiveTypeKey.shape, <int, Object>{
          RivePropKey.name: 'HiddenHitbox',
          RivePropKey.parentId: 0,
          RivePropKey.x: 100.0,
          RivePropKey.y: 100.0,
          RivePropKey.drawableFlags: 1,
        });
        // Rect path (2) under shape 1
        w.addObject(RiveTypeKey.rectangle, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.paramWidth: 80.0,
          RivePropKey.paramHeight: 80.0,
        });
        // Shape 3: Visible sibling shape
        w.addObject(RiveTypeKey.shape, <int, Object>{
          RivePropKey.name: 'VisibleBox',
          RivePropKey.parentId: 0,
          RivePropKey.x: 50.0,
          RivePropKey.y: 50.0,
        });
        // Rect path (4) under shape 3
        w.addObject(RiveTypeKey.rectangle, <int, Object>{
          RivePropKey.parentId: 3,
          RivePropKey.paramWidth: 20.0,
          RivePropKey.paramHeight: 20.0,
        });
        // Fill (5) + SolidColor (6) under shape 3
        w.addObject(RiveTypeKey.fill, <int, Object>{RivePropKey.parentId: 3});
        w.addObject(RiveTypeKey.solidColor, <int, Object>{
          RivePropKey.parentId: 5,
          RivePropKey.colorValue: const RiveColor(0xFFFF0000),
        });
        // Shape 7: Non-listener hidden shape (should be skipped!)
        w.addObject(RiveTypeKey.shape, <int, Object>{
          RivePropKey.name: 'DeadHidden',
          RivePropKey.parentId: 0,
          RivePropKey.drawableFlags: 1,
        });
        w.addObject(RiveTypeKey.rectangle, <int, Object>{
          RivePropKey.parentId: 7,
          RivePropKey.paramWidth: 10.0,
          RivePropKey.paramHeight: 10.0,
        });
        if (useDrawOrder) {
          // DrawRules (9) + DrawTarget (10) forces the DrawOrder emission branch
          w.addObject(RiveTypeKey.drawRules, <int, Object>{
            RivePropKey.parentId: 3,
            RivePropKey.drawRulesTargetId: 10,
          });
          w.addObject(RiveTypeKey.drawTarget, <int, Object>{
            RivePropKey.parentId: 9,
            RivePropKey.drawTargetDrawableId: 1,
            RivePropKey.drawTargetPlacement: 0,
          });
        }
        // StateMachine with listener targeting HiddenHitbox (obj 1)
        w.addObject(RiveTypeKey.stateMachine, <int, Object>{
          RivePropKey.animName: 'SM',
        });
        w.addObject(RiveTypeKey.stateMachineBool, <int, Object>{
          RivePropKey.smName: 'Clicked',
          RivePropKey.smBoolValue: 0,
        });
        w.addObject(RiveTypeKey.stateMachineListener, <int, Object>{
          RivePropKey.listenerTargetId: 1,
          RivePropKey.listenerTypeValue: 2, // pointerDown
        });
        w.addObject(RiveTypeKey.listenerBoolChange, <int, Object>{
          RivePropKey.listenerInputId: 0,
          RivePropKey.listenerBoolValue: 1,
        });

        final VectorAnimationData data = compileAndDecode(
          w.toBytes(),
          optimization: OptimizationConfig.balanced(),
        );
        final CompositionData comp = data.compositions.first;
        final StateMachineData sm = data.stateMachines.first;
        expect(sm.listeners, hasLength(1),
            reason: 'useDrawOrder=$useDrawOrder');
        final NodeData hitbox = comp.nodes[sm.listeners.first.targetNodeIndex];
        expect(hitbox.visible, isTrue, reason: 'useDrawOrder=$useDrawOrder');
        expect(hitbox.opacity, closeTo(0.0, 1e-6),
            reason: 'useDrawOrder=$useDrawOrder');
        expect(hitbox.geometryIds, isNotEmpty,
            reason: 'useDrawOrder=$useDrawOrder');
        expect(
          comp.nodes
              .any((NodeData n) => data.stringAt(n.nameId) == 'DeadHidden'),
          isFalse,
          reason:
              'Unreferenced hidden shape should remain omitted (useDrawOrder=$useDrawOrder)',
        );
      }
    });

    test(
        'root-level NestedArtboardLeaf (451) and NestedArtboardLayout (452) with omitted parentId are preserved',
        () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        // Artboard 0 (Main)
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'Main',
          RivePropKey.width: 400.0,
          RivePropKey.height: 400.0,
        })
        // Root-level NestedArtboardLeaf (451) with OMITTED parentId (default 0)
        ..addObject(RiveTypeKey.nestedArtboardLeaf, <int, Object>{
          RivePropKey.name: 'RootLeaf',
          RivePropKey.nestedArtboardId: 1,
          RivePropKey.x: 50.0,
          RivePropKey.y: 60.0,
        })
        // Root-level NestedArtboardLayout (452) with OMITTED parentId (default 0)
        ..addObject(RiveTypeKey.nestedArtboardLayout, <int, Object>{
          RivePropKey.name: 'RootLayout',
          RivePropKey.nestedArtboardId: 1,
          RivePropKey.width: 120.0,
          RivePropKey.height: 80.0,
        })
        // Artboard 1 (Child)
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'Child',
          RivePropKey.width: 100.0,
          RivePropKey.height: 100.0,
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final CompositionData mainComp = data.compositions[0];
      final List<NodeData> precomps = mainComp.nodes
          .where((NodeData n) => n.kind == NodeKind.precomp)
          .toList();
      expect(precomps.length, 2);
      expect(precomps.map((NodeData n) => data.stringAt(n.nameId)).toSet(),
          equals(<String>{'RootLeaf', 'RootLayout'}));
      expect(precomps.every((NodeData n) => n.precompIndex == 1), isTrue);
    });

    test(
        'StateMachineFireEvent (tk=169), KeyFrameCallback events, same-artboard event listeners & nestedEvent VM actions compile cleanly',
        () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        // ViewModel 0 with 1 number property (0: "score")
        ..addObject(435, <int, Object>{
          557: 'VM',
        })
        ..addObject(431, <int, Object>{
          557: 'score',
        })
        ..addObject(437, <int, Object>{
          557: 'Default',
          566: 0,
        })
        ..addObject(442, <int, Object>{
          554: 0,
          575: 0.0,
        })
        // Artboard 0 (bound to VM 0)
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'EventsAB',
          RivePropKey.width: 200.0,
          RivePropKey.height: 200.0,
          583: 0,
        })
        // obj 1: Event "OnEnterEv"
        ..addObject(RiveTypeKey.event, <int, Object>{
          RivePropKey.name: 'OnEnterEv',
          RivePropKey.parentId: 0,
        })
        // obj 2: Event "OnExitEv"
        ..addObject(RiveTypeKey.event, <int, Object>{
          RivePropKey.name: 'OnExitEv',
          RivePropKey.parentId: 0,
        })
        // obj 3: Event "OnTransStart"
        ..addObject(RiveTypeKey.event, <int, Object>{
          RivePropKey.name: 'OnTransStart',
          RivePropKey.parentId: 0,
        })
        // obj 4: Event "OnTransEnd"
        ..addObject(RiveTypeKey.event, <int, Object>{
          RivePropKey.name: 'OnTransEnd',
          RivePropKey.parentId: 0,
        })
        // obj 5: Event "OnTimelineBeat"
        ..addObject(RiveTypeKey.event, <int, Object>{
          RivePropKey.name: 'OnTimelineBeat',
          RivePropKey.parentId: 0,
        })
        // Animation 0 with KeyFrameCallback on obj 5 at frame 15
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'A',
          RivePropKey.animFps: 60,
          RivePropKey.animDuration: 60,
          RivePropKey.animLoop: 0,
        })
        ..addObject(RiveTypeKey.keyedObject, <int, Object>{
          RivePropKey.keyedObjectId: 5,
        })
        ..addObject(RiveTypeKey.keyedProperty, <int, Object>{
          RivePropKey.keyedPropertyKey: 395, // Event.trigger callback
        })
        ..addObject(RiveTypeKey.keyFrameCallback, <int, Object>{
          RivePropKey.kfFrame: 15,
        })
        // Animation 1
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'B',
          RivePropKey.animFps: 60,
          RivePropKey.animDuration: 60,
        })
        // StateMachine
        ..addObject(RiveTypeKey.stateMachine, <int, Object>{
          RivePropKey.animName: 'SM',
        })
        ..addObject(RiveTypeKey.stateMachineTrigger, <int, Object>{
          RivePropKey.smName: 'Go',
        })
        ..addObject(RiveTypeKey.stateMachineBool, <int, Object>{
          RivePropKey.smName: 'BeatSeen',
          RivePropKey.smBoolValue: 0,
        })
        ..addObject(RiveTypeKey.stateMachineLayer, <int, Object>{
          RivePropKey.smName: 'L0',
        })
        // State 0: Entry -> State 1
        ..addObject(RiveTypeKey.entryState, <int, Object>{})
        ..addObject(RiveTypeKey.stateTransition, <int, Object>{
          RivePropKey.transitionStateToId: 1,
        })
        // State 1: Anim A with Enter + Exit StateMachineFireEvent, Transition -> State 2 with Start + End fire events
        ..addObject(RiveTypeKey.animationState, <int, Object>{
          RivePropKey.stateAnimationId: 0,
        })
        ..addObject(RiveTypeKey.stateMachineFireEvent, <int, Object>{
          RivePropKey.stateMachineFireEventId: 1,
          RivePropKey.fireActionOccurs: 0, // atStart / enter
        })
        ..addObject(RiveTypeKey.stateMachineFireEvent, <int, Object>{
          RivePropKey.stateMachineFireEventId: 2,
          RivePropKey.fireActionOccurs: 1, // atEnd / exit
        })
        ..addObject(RiveTypeKey.stateTransition, <int, Object>{
          RivePropKey.transitionStateToId: 2,
          RivePropKey.transitionDuration: 500, // 0.5s
        })
        ..addObject(RiveTypeKey.transitionTriggerCondition, <int, Object>{
          RivePropKey.conditionInputId: 0,
        })
        ..addObject(RiveTypeKey.stateMachineFireEvent, <int, Object>{
          RivePropKey.stateMachineFireEventId: 3,
          RivePropKey.fireActionOccurs: 0, // transition start
        })
        ..addObject(RiveTypeKey.stateMachineFireEvent, <int, Object>{
          RivePropKey.stateMachineFireEventId: 4,
          RivePropKey.fireActionOccurs: 1, // transition end
        })
        // State 2: Anim B
        ..addObject(RiveTypeKey.animationState, <int, Object>{
          RivePropKey.stateAnimationId: 1,
        })
        // Same-artboard event listener (listenerType=5, targetId=0) on OnTimelineBeat (obj 5)
        ..addObject(RiveTypeKey.stateMachineListener, <int, Object>{
          RivePropKey.listenerTargetId: 0,
          RivePropKey.listenerTypeValue: 5,
          RivePropKey.listenerEventId: 5,
        })
        ..addObject(RiveTypeKey.listenerBoolChange, <int, Object>{
          RivePropKey.listenerInputId: 1,
          RivePropKey.listenerBoolValue: 1,
        })
        ..addObject(RiveTypeKey.listenerVmNumberChange, <int, Object>{
          636: 42.0,
        })
        ..addObject(RiveTypeKey.dataBindContext, <int, Object>{
          587: 1, // targetToSource
          588: _vmPathBytes(<int>[0, 0]),
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      // Timeline event
      expect(data.animations[0].events, hasLength(1));
      expect(data.animations[0].events.first.frame, closeTo(15.0, 1e-4));
      expect(data.stringAt(data.animations[0].events.first.nameId),
          'OnTimelineBeat');

      // State & Transition fire events
      final StateMachineLayerData layer = data.stateMachines.first.layers.first;
      final StateData st1 = layer.states[1];
      expect(st1.enterEventNameIds.map(data.stringAt),
          equals(<String>['OnEnterEv']));
      expect(st1.exitEventNameIds.map(data.stringAt),
          equals(<String>['OnExitEv']));
      final StateTransitionData tr12 = layer.transitions[1];
      expect(tr12.startEventNameIds.map(data.stringAt),
          equals(<String>['OnTransStart']));
      expect(tr12.endEventNameIds.map(data.stringAt),
          equals(<String>['OnTransEnd']));

      // Same-artboard event listener (targetNodeIndex == 0)
      final StateMachineListenerData evListener =
          data.stateMachines.first.listeners.single;
      expect(evListener.targetNodeIndex, 0);
      expect(data.stringAt(evListener.listenEventNameId), 'OnTimelineBeat');
      expect(evListener.inputIndex, 1);

      // VM action wired as nestedEvent
      final VmListenerActionData vmAct = data.vmListenerActions.single;
      expect(vmAct.triggerKind, VmActionTriggerKind.nestedEvent);
      expect(vmAct.targetNodeIndex, 0);
      expect(data.stringAt(vmAct.animationIndex), 'OnTimelineBeat');
      expect(vmAct.numberValue, closeTo(42.0, 1e-4));
    });

    test(
        'NestedRemapAnimation (tk=98) scales normalized time by child target animation duration and honors animationId',
        () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        // Artboard 0 (Parent): 1s animation (60 frames @ 60fps)
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'Parent',
          RivePropKey.width: 300.0,
          RivePropKey.height: 300.0,
        })
        // obj 1: NestedArtboard -> AB 1
        ..addObject(RiveTypeKey.nestedArtboard, <int, Object>{
          RivePropKey.name: 'ChildHost',
          RivePropKey.parentId: 0,
          RivePropKey.nestedArtboardId: 1,
        })
        // obj 2: NestedRemapAnimation targeting child's SECOND animation (animationId = 1)
        ..addObject(RiveTypeKey.nestedRemapAnimation, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.nestedAnimationId: 1,
          RivePropKey.nestedRemapTime: 0.0,
        })
        // Parent LinearAnimation (dur = 60 frames @ 60fps = 1.0s) keying remapTime 0.0 -> 1.0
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
          RivePropKey.kfDoubleValue: 0.0,
        })
        ..addObject(RiveTypeKey.keyFrameDouble, <int, Object>{
          RivePropKey.kfFrame: 60,
          RivePropKey.kfInterpolationType: 1,
          RivePropKey.kfDoubleValue: 1.0,
        })
        // Artboard 1 (Child)
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'Child',
          RivePropKey.width: 100.0,
          RivePropKey.height: 100.0,
        })
        ..addObject(RiveTypeKey.node, <int, Object>{
          RivePropKey.name: 'Mover',
          RivePropKey.parentId: 0,
        })
        // Child Anim 0: 1.0s (30f @ 30fps)
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'Short',
          RivePropKey.animFps: 30,
          RivePropKey.animDuration: 30,
        })
        // Child Anim 1: 4.0s (120f @ 30fps) <- target of animationId = 1!
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'Long',
          RivePropKey.animFps: 30,
          RivePropKey.animDuration: 120,
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final NodeData precomp = data.compositions[0].nodes.firstWhere(
        (NodeData n) => n.kind == NodeKind.precomp,
      );
      // Child Anim 1 is global animation index 2 (0=Drive, 1=Short, 2=Long)
      expect(precomp.precompIndex, 1);
      expect(precomp.precompAnimationIndex, 2);
      expect(
          data.stringAt(data.animations[precomp.precompAnimationIndex].nameId),
          'Long');

      // timeRemap track must scale 1.0 by CHILD target duration (120 / 30 = 4.0s), NOT parent (1.0s)!
      final TrackData remapTrack = data.animations[0].tracks.singleWhere(
        (TrackData t) => t.property == AnimatedProperty.timeRemap,
      );
      expect(remapTrack.keyframes.first.scalarValue, closeTo(0.0, 1e-4));
      expect(remapTrack.keyframes.last.scalarValue, closeTo(4.0, 1e-4));
    });

    test(
        'BlendState1DViewModel (tk=528) preserves blendVmPath when enableExitTime is set',
        () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(435, <int, Object>{557: 'VM'})
        ..addObject(431, <int, Object>{
          557: 'progress',
        })
        ..addObject(437, <int, Object>{
          557: 'Default',
          566: 0,
        })
        ..addObject(442, <int, Object>{
          554: 0,
          575: 50.0,
        })
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'BlendVM',
          RivePropKey.width: 200.0,
          RivePropKey.height: 200.0,
          583: 0,
        })
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'A0',
          RivePropKey.animFps: 60,
          RivePropKey.animDuration: 60,
        })
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'A1',
          RivePropKey.animFps: 60,
          RivePropKey.animDuration: 60,
        })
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
        // State 1: BlendState1DViewModel with DataBind [0, 0] + exitTime transition!
        ..addObject(RiveTypeKey.blendState1DViewModel, <int, Object>{
          RivePropKey.name: 'ProgressBlend',
        })
        ..addObject(RiveTypeKey.dataBindContext, <int, Object>{
          587: 0,
          588: _vmPathBytes(<int>[0, 0]),
        })
        ..addObject(RiveTypeKey.blendAnimation1D, <int, Object>{
          RivePropKey.blendAnimationId: 0,
          RivePropKey.blendChildValue: 0.0,
        })
        ..addObject(RiveTypeKey.blendAnimation1D, <int, Object>{
          RivePropKey.blendAnimationId: 1,
          RivePropKey.blendChildValue: 100.0,
        })
        ..addObject(RiveTypeKey.blendStateTransition, <int, Object>{
          RivePropKey.transitionStateToId: 2,
          RivePropKey.transitionFlags: 4 | 8, // enableExitTime + exitTimeIsPct
          RivePropKey.transitionExitTime: 100,
        })
        ..addObject(RiveTypeKey.exitState, <int, Object>{});

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final StateData blendSt = data.stateMachines.first.layers.first.states[1];
      expect(blendSt.kind, StateKind.blend1D);
      expect(blendSt.blendVmPath, equals(<int>[0, 0]));
      expect(blendSt.blendChildren, hasLength(2));
    });
  });

  group(
      'T6.2 — Constraints (Transform TRS, Scale, Clamps, 3-Bone IK, Distance) & BlendDirect & Click',
      () {
    test(
        'baked TransformConstraint (tk=83) 180 deg at strength=0.5 preserves scale 1.0 and honors originX/originY',
        () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'TrsAB',
          RivePropKey.width: 400.0,
          RivePropKey.height: 400.0,
        })
        // obj 1: LayoutComponent target (100x50) rotated 180 deg at (100, 0)
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'Target',
          RivePropKey.parentId: 0,
          RivePropKey.x: 100.0,
          RivePropKey.y: 0.0,
          RivePropKey.width: 100.0,
          RivePropKey.height: 50.0,
          RivePropKey.rotation: math.pi,
          RivePropKey.scaleX: 1.0,
          RivePropKey.scaleY: 1.0,
        })
        // obj 2: Absolute positioning style so flex layout keeps Target at x=100
        ..addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
          RivePropKey.parentId: 1,
          597: 2, // positionType = absolute
          508: 100.0, // positionLeft = 100.0
        })
        // obj 3: Owner at (0, 0), rotation 0, scale 1
        ..addObject(RiveTypeKey.node, <int, Object>{
          RivePropKey.name: 'Owner',
          RivePropKey.parentId: 0,
          RivePropKey.x: 0.0,
          RivePropKey.y: 0.0,
          RivePropKey.rotation: 0.0,
          RivePropKey.scaleX: 1.0,
          RivePropKey.scaleY: 1.0,
        })
        // obj 4: TransformConstraint on Owner targeting Target at strength=0.5
        // with normalized originX=0.2 (0.2 * 100 = 20px)
        ..addObject(RiveTypeKey.transformConstraint, <int, Object>{
          RivePropKey.parentId: 3,
          RivePropKey.constraintTargetId: 1,
          RivePropKey.constraintStrength: 0.5,
          RivePropKey.constraintOriginX: 0.2,
          RivePropKey.constraintOriginY: 0.0,
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final NodeData owner = data.compositions.first.nodes.firstWhere(
        (NodeData n) => data.stringAt(n.nameId) == 'Owner',
      );
      // Scale MUST be preserved at 1.0 (not collapsed to 0 by raw matrix lerp!)
      expect(owner.transform.scaleX, closeTo(1.0, 1e-3));
      expect(owner.transform.scaleY, closeTo(1.0, 1e-3));
      // Shortest-angle midpoint between 0 and pi is +/- pi/2
      expect(owner.transform.rotation.abs(), closeTo(math.pi / 2.0, 1e-3));
      // Target rotated 180 deg shifts originX=+20 to x = 100 + (-1)*20 = 80;
      // strength=0.5 blends 0 -> 80 to 40.0!
      expect(owner.transform.posX, closeTo(40.0, 1e-3));
      expect(owner.transform.posY, closeTo(0.0, 1e-3));
    });

    test('baked DistanceConstraint handles coincident points without NaN', () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'DistAB',
          RivePropKey.width: 400.0,
          RivePropKey.height: 400.0,
        })
        // obj 1: Target at (50, 50)
        ..addObject(RiveTypeKey.node, <int, Object>{
          RivePropKey.name: 'Target',
          RivePropKey.parentId: 0,
          RivePropKey.x: 50.0,
          RivePropKey.y: 50.0,
        })
        // obj 2: Owner at EXACT same (50, 50)
        ..addObject(RiveTypeKey.node, <int, Object>{
          RivePropKey.name: 'Owner',
          RivePropKey.parentId: 0,
          RivePropKey.x: 50.0,
          RivePropKey.y: 50.0,
        })
        // obj 3: DistanceConstraint mode=2 (exact), dist=30
        ..addObject(RiveTypeKey.distanceConstraint, <int, Object>{
          RivePropKey.parentId: 2,
          RivePropKey.constraintTargetId: 1,
          RivePropKey.distanceConstraintDist: 30.0,
          RivePropKey.distanceConstraintMode: 2,
          RivePropKey.constraintStrength: 1.0,
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final NodeData owner = data.compositions.first.nodes.firstWhere(
        (NodeData n) => data.stringAt(n.nameId) == 'Owner',
      );
      expect(owner.transform.posX.isFinite, isTrue);
      expect(owner.transform.posY.isFinite, isTrue);
      final double dx = owner.transform.posX - 50.0;
      final double dy = owner.transform.posY - 50.0;
      expect(math.sqrt(dx * dx + dy * dy), closeTo(30.0, 1e-3));
    });

    test(
        'emits live Transform, Scale, clamped/negative Translation & Rotation, 3-bone IK, and space-flagged Distance constraints',
        () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'LiveConstraintsAB',
          RivePropKey.width: 400.0,
          RivePropKey.height: 400.0,
        })
        // obj 1: Cursor target LayoutComponent (24x16) aligned by ListenerAlignTarget
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'Cursor',
          RivePropKey.parentId: 0,
          RivePropKey.x: 100.0,
          RivePropKey.y: 100.0,
          RivePropKey.width: 24.0,
          RivePropKey.height: 16.0,
        })
        // obj 2: Owner for TransformConstraint
        ..addObject(RiveTypeKey.node, <int, Object>{
          RivePropKey.name: 'TrsOwner',
          RivePropKey.parentId: 0,
        })
        // obj 3: TransformConstraint (normalized originX=0.5 -> 12px, originY=-0.5 -> -8px)
        ..addObject(RiveTypeKey.transformConstraint, <int, Object>{
          RivePropKey.parentId: 2,
          RivePropKey.constraintTargetId: 1,
          RivePropKey.constraintStrength: 0.5,
          RivePropKey.constraintSourceSpace: 1,
          RivePropKey.constraintDestSpace: 1,
          RivePropKey.constraintOriginX: 0.5,
          RivePropKey.constraintOriginY: -0.5,
        })
        // obj 4: Owner for ScaleConstraint
        ..addObject(RiveTypeKey.node, <int, Object>{
          RivePropKey.name: 'ScaleOwner',
          RivePropKey.parentId: 0,
        })
        // obj 5: ScaleConstraint with clamps + negative strength
        ..addObject(RiveTypeKey.scaleConstraint, <int, Object>{
          RivePropKey.parentId: 4,
          RivePropKey.constraintTargetId: 1,
          RivePropKey.constraintStrength: -0.5,
          RivePropKey.constraintMin: 1,
          RivePropKey.constraintMax: 1,
          RivePropKey.constraintMinValue: 0.5,
          RivePropKey.constraintMaxValue: 2.0,
          RivePropKey.constraintMinMaxSpace: 1,
        })
        // obj 6: Owner for clamped/negative TranslationConstraint
        ..addObject(RiveTypeKey.node, <int, Object>{
          RivePropKey.name: 'TransOwner',
          RivePropKey.parentId: 0,
        })
        // obj 7: TranslationConstraint
        ..addObject(RiveTypeKey.translationConstraint, <int, Object>{
          RivePropKey.parentId: 6,
          RivePropKey.constraintTargetId: 1,
          RivePropKey.constraintStrength: -1.0,
          RivePropKey.constraintMin: 1,
          RivePropKey.constraintMax: 1,
          RivePropKey.constraintMinValue: -50.0,
          RivePropKey.constraintMaxValue: 50.0,
        })
        // obj 8: Owner for clamped/negative RotationConstraint
        ..addObject(RiveTypeKey.node, <int, Object>{
          RivePropKey.name: 'RotOwner',
          RivePropKey.parentId: 0,
        })
        // obj 9: RotationConstraint
        ..addObject(RiveTypeKey.rotationConstraint, <int, Object>{
          RivePropKey.parentId: 8,
          RivePropKey.constraintTargetId: 1,
          RivePropKey.constraintStrength: -0.75,
          RivePropKey.constraintMin: 1,
          RivePropKey.constraintMax: 1,
          RivePropKey.constraintMinValue: -0.5,
          RivePropKey.constraintMaxValue: 0.5,
        })
        // obj 10..12: 3-bone IK chain (RootBone -> Bone1 -> Bone2)
        ..addObject(RiveTypeKey.rootBone, <int, Object>{
          RivePropKey.name: 'B0',
          RivePropKey.parentId: 0,
          RivePropKey.boneLength: 40.0,
        })
        ..addObject(RiveTypeKey.bone, <int, Object>{
          RivePropKey.name: 'B1',
          RivePropKey.parentId: 10,
          RivePropKey.boneLength: 40.0,
        })
        ..addObject(RiveTypeKey.bone, <int, Object>{
          RivePropKey.name: 'B2',
          RivePropKey.parentId: 11,
          RivePropKey.boneLength: 40.0,
        })
        // obj 13: 3-bone IKConstraint (parentBoneCount = 2)
        ..addObject(RiveTypeKey.ikConstraint, <int, Object>{
          RivePropKey.parentId: 12,
          RivePropKey.constraintTargetId: 1,
          RivePropKey.ikParentBoneCount: 2,
          RivePropKey.constraintStrength: 1.0,
        })
        // obj 14: DistanceConstraint owner
        ..addObject(RiveTypeKey.node, <int, Object>{
          RivePropKey.name: 'DistOwner',
          RivePropKey.parentId: 0,
        })
        // obj 15: DistanceConstraint with sourceSpace=1, destSpace=1
        ..addObject(RiveTypeKey.distanceConstraint, <int, Object>{
          RivePropKey.parentId: 14,
          RivePropKey.constraintTargetId: 1,
          RivePropKey.distanceConstraintDist: 25.0,
          RivePropKey.distanceConstraintMode: 2,
          RivePropKey.constraintSourceSpace: 1,
          RivePropKey.constraintDestSpace: 1,
        })
        // StateMachine aligning Cursor (obj 1) on pointerMove so all 6 constraints become live!
        ..addObject(RiveTypeKey.stateMachine, <int, Object>{
          RivePropKey.animName: 'SM',
        })
        ..addObject(RiveTypeKey.stateMachineListener, <int, Object>{
          RivePropKey.listenerTargetId: 0,
          RivePropKey.listenerTypeValue: 4, // pointerMove
        })
        ..addObject(RiveTypeKey.listenerAlignTarget, <int, Object>{
          240: 1,
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final LiveConstraintData trsLc = data.liveConstraints.singleWhere(
        (LiveConstraintData c) => c.kind == LiveConstraintKind.transform,
      );
      expect(trsLc.param0, closeTo(0.5, 1e-4));
      expect(trsLc.param1, closeTo(12.0, 1e-4));
      expect(trsLc.param2, closeTo(-8.0, 1e-4));
      expect((trsLc.flags & 2) != 0, isTrue); // destLocal
      expect((trsLc.flags & 8) != 0, isTrue); // srcLocal

      final LiveConstraintData scaleLc = data.liveConstraints.singleWhere(
        (LiveConstraintData c) => c.kind == LiveConstraintKind.scale,
      );
      expect(scaleLc.param0, closeTo(-0.5, 1e-4));
      expect(scaleLc.clampFlags, 1 | 2 | 16);
      expect(scaleLc.minX, closeTo(0.5, 1e-4));
      expect(scaleLc.maxX, closeTo(2.0, 1e-4));

      final LiveConstraintData transLc = data.liveConstraints.singleWhere(
        (LiveConstraintData c) => c.kind == LiveConstraintKind.translation,
      );
      expect(transLc.param0, closeTo(-1.0, 1e-4));
      expect(transLc.clampFlags, 1 | 2);
      expect(transLc.minX, closeTo(-50.0, 1e-4));
      expect(transLc.maxX, closeTo(50.0, 1e-4));

      final LiveConstraintData rotLc = data.liveConstraints.singleWhere(
        (LiveConstraintData c) => c.kind == LiveConstraintKind.rotation,
      );
      expect(rotLc.param0, closeTo(-0.75, 1e-4));
      expect(rotLc.clampFlags, 1 | 2);
      expect(rotLc.minX, closeTo(-0.5, 1e-4));
      expect(rotLc.maxX, closeTo(0.5, 1e-4));

      final LiveConstraintData ikLc = data.liveConstraints.singleWhere(
        (LiveConstraintData c) => c.kind == LiveConstraintKind.ik,
      );
      expect(ikLc.param1, closeTo(2.0, 1e-4));

      final LiveConstraintData distLc = data.liveConstraints.singleWhere(
        (LiveConstraintData c) => c.kind == LiveConstraintKind.distance,
      );
      expect(distLc.flags & 3, 2); // exact
      expect((distLc.flags & 8) != 0, isTrue); // destLocal
      expect((distLc.flags & 16) != 0, isTrue); // srcLocal
    });

    test(
        'ListenerType.click (6) and BlendStateDirect additive bit + blendSource==2 VM mix compile and roundtrip',
        () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(435, <int, Object>{557: 'VM'})
        ..addObject(431, <int, Object>{
          557: 'mixA',
        })
        ..addObject(437, <int, Object>{
          557: 'Default',
          566: 0,
        })
        ..addObject(442, <int, Object>{
          554: 0,
          575: 50.0,
        })
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'DirectClickAB',
          RivePropKey.width: 200.0,
          RivePropKey.height: 200.0,
          583: 0,
        })
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'AddA',
          RivePropKey.animFps: 60,
          RivePropKey.animDuration: 60,
        })
        ..addObject(RiveTypeKey.stateMachine, <int, Object>{
          RivePropKey.animName: 'SM',
        })
        ..addObject(RiveTypeKey.stateMachineBool, <int, Object>{
          RivePropKey.smName: 'WasClicked',
          RivePropKey.smBoolValue: 0,
        })
        ..addObject(RiveTypeKey.stateMachineLayer, <int, Object>{
          RivePropKey.smName: 'L0',
        })
        ..addObject(RiveTypeKey.entryState, <int, Object>{})
        ..addObject(RiveTypeKey.stateTransition, <int, Object>{
          RivePropKey.transitionStateToId: 1,
        })
        ..addObject(RiveTypeKey.blendStateDirect, <int, Object>{
          RivePropKey.name: 'AdditiveDirect',
          RivePropKey.layerStateFlags: 1, // additive!
        })
        ..addObject(RiveTypeKey.blendAnimationDirect, <int, Object>{
          RivePropKey.blendAnimationId: 0,
          RivePropKey.blendDirectSource: 2, // ViewModel mix weight
        })
        ..addObject(RiveTypeKey.dataBindContext, <int, Object>{
          587: 0,
          588: _vmPathBytes(<int>[0, 0]),
        })
        ..addObject(RiveTypeKey.stateMachineListener, <int, Object>{
          RivePropKey.listenerTargetId: 0,
          RivePropKey.listenerTypeValue: 6, // click!
        })
        ..addObject(RiveTypeKey.listenerBoolChange, <int, Object>{
          RivePropKey.listenerInputId: 0,
          RivePropKey.listenerBoolValue: 1,
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final StateData bd = data.stateMachines.first.layers.first.states[1];
      expect(bd.kind, StateKind.blendDirect);
      expect(bd.blendAdditive, isTrue);
      expect(bd.blendChildren, hasLength(1));
      expect(bd.blendChildren.first.mixVmPath, equals(<int>[0, 0]));

      final StateMachineListenerData clickL =
          data.stateMachines.first.listeners.single;
      expect(clickL.event, PointerListenerEvent.click);
    });

    test(
        'unconfigured event listener (lType == 5 without eventId or empty name) is never miscompiled as pointerUp',
        () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'EvtAB',
          RivePropKey.width: 200.0,
          RivePropKey.height: 200.0,
        })
        ..addObject(RiveTypeKey.event, <int, Object>{
          RivePropKey.name: '', // empty event name
          RivePropKey.parentId: 0,
        })
        ..addObject(RiveTypeKey.stateMachine, <int, Object>{
          RivePropKey.animName: 'SM',
        })
        ..addObject(RiveTypeKey.stateMachineBool, <int, Object>{
          RivePropKey.smName: 'Flag',
          RivePropKey.smBoolValue: 0,
        })
        // Listener 1: lType == 5 with missing listenerEventId
        ..addObject(RiveTypeKey.stateMachineListener, <int, Object>{
          RivePropKey.listenerTargetId: 0,
          RivePropKey.listenerTypeValue: 5,
        })
        ..addObject(RiveTypeKey.listenerBoolChange, <int, Object>{
          RivePropKey.listenerInputId: 0,
          RivePropKey.listenerBoolValue: 1,
        })
        // Listener 2: lType == 5 referencing empty-named event obj 1
        ..addObject(RiveTypeKey.stateMachineListener, <int, Object>{
          RivePropKey.listenerTargetId: 0,
          RivePropKey.listenerTypeValue: 5,
          RivePropKey.listenerEventId: 1,
        })
        ..addObject(RiveTypeKey.listenerBoolChange, <int, Object>{
          RivePropKey.listenerInputId: 0,
          RivePropKey.listenerBoolValue: 1,
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      expect(
        data.stateMachines.first.listeners,
        isEmpty,
        reason:
            'Unconfigured event listeners must never emit pointerUp listeners',
      );
    });
  });
}
