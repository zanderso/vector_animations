// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';

CompiledAnimation _loadAsset(String name) {
  final List<String> candidates = <String>[
    'examples/gallery/assets/${name}_balanced.vanim',
    'vector_animations/examples/gallery/assets/${name}_balanced.vanim',
  ];
  for (final String path in candidates) {
    final File f = File(path);
    if (f.existsSync()) {
      return CompiledAnimation.fromBytesSync(f.readAsBytesSync());
    }
  }
  fail(
    'Missing compiled asset ${name}_balanced.vanim '
    '(checked: ${candidates.join(', ')})',
  );
}

List<int> _vmPath(VectorAnimationData data, String vmName, String propName) {
  for (int vi = 0; vi < data.viewModels.length; vi++) {
    final ViewModelDefData vm = data.viewModels[vi];
    if (data.stringAt(vm.nameId) == vmName) {
      for (int pi = 0; pi < vm.properties.length; pi++) {
        if (data.stringAt(vm.properties[pi].nameId) == propName) {
          return <int>[vi, pi];
        }
      }
    }
  }
  fail('Could not find ViewModel property $vmName.$propName');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Rive Marketplace Runtime Regression Tests', () {
    test(
      'Glass Battery: BlendState1DViewModel updates liquid level cleanly',
      () {
        final CompiledAnimation anim = _loadAsset('rive_mp_glass_battery');
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        eval.stateMachine = eval.createStateMachineRunner(0);
        final ViewModelRuntime vm = eval.viewModelRuntime!;
        final List<int> progressPath = _vmPath(
          anim.data,
          'BatteryProgress',
          'progress',
        );

        // Locate a node driven by the BlendState1DViewModel's Battery 0/100 positionY tracks
        final StateData blendState = anim.data.stateMachines.first.layers
            .expand((StateMachineLayerData l) => l.states)
            .firstWhere((StateData s) => s.blendVmPath != null);
        final AnimationClipData clip0 =
            anim.data.animations[blendState.blendChildren.first.animationIndex];
        final TrackData yTrack = clip0.tracks.firstWhere(
          (TrackData t) =>
              t.targetKind == TrackTargetKind.node &&
              t.property == AnimatedProperty.positionY,
        );
        final int fluidIdx = yTrack.targetId;

        vm.setNumber(progressPath, 0.0);
        eval.advanceStateMachine(0.05);
        final double yAt0 = eval.nodeStatesByComp[0][fluidIdx].posY;

        vm.setNumber(progressPath, 100.0);
        eval.advanceStateMachine(0.05);
        final double yAt100 = eval.nodeStatesByComp[0][fluidIdx].posY;

        // Liquid position changes substantially from 0% to 100%
        expect((yAt100 - yAt0).abs(), greaterThan(40.0));
      },
    );

    test(
      'Dashboard: live NestedSimpleAnimation FAN LOOP advances continuously in SM mode',
      () {
        final CompiledAnimation anim = _loadAsset('rive_mp_dashboard');
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        eval.stateMachine = eval.createStateMachineRunner(0);
        eval.advanceStateMachine(0.016);

        // Locate the NestedStateMachineData entry whose synthetic SM drives `FAN LOOP`
        final NestedStateMachineData fanNsm =
            anim.data.nestedStateMachines.firstWhere(
          (NestedStateMachineData nsm) {
            final StateMachineData sm =
                anim.data.stateMachines[nsm.targetStateMachineIndex];
            final String smName = anim.data.stringAt(sm.nameId) ?? '';
            if (!smName.startsWith('__nested_simple_')) return false;
            final String compName = anim.data.stringAt(
                    anim.data.compositions[sm.compositionIndex].nameId) ??
                '';
            return compName.contains('FAN');
          },
        );
        // Walk root -> nested evaluators to find the live FAN LOOP runner
        NestedPrecompRuntime? fanInst = eval.nestedInstanceFor(
          fanNsm.compositionIndex,
          fanNsm.precompNodeIndex,
        );
        if (fanInst == null) {
          for (final NestedStateMachineData rootNsm
              in anim.data.nestedStateMachines) {
            final NestedPrecompRuntime? pInst = eval.nestedInstanceFor(
              rootNsm.compositionIndex,
              rootNsm.precompNodeIndex,
            );
            final NestedPrecompRuntime? child =
                pInst?.evaluator.nestedInstanceFor(
              fanNsm.compositionIndex,
              fanNsm.precompNodeIndex,
            );
            if (child != null) {
              fanInst = child;
              break;
            }
          }
        }
        expect(fanInst, isNotNull);
        final int fanCompIdx = fanInst!.runner.machine.compositionIndex;
        // Measure fan blade node rotation before and after advancing 0.25s
        final List<double> rot0 = <double>[
          for (final EvaluatedNodeState st
              in fanInst.evaluator.nodeStatesByComp[fanCompIdx])
            st.rotation,
        ];
        eval.advanceStateMachine(0.25);
        final List<double> rot1 = <double>[
          for (final EvaluatedNodeState st
              in fanInst.evaluator.nodeStatesByComp[fanCompIdx])
            st.rotation,
        ];
        bool anyRotated = false;
        for (int i = 0; i < rot0.length; i++) {
          if ((rot1[i] - rot0[i]).abs() > 1e-3) {
            anyRotated = true;
            break;
          }
        }
        expect(
          anyRotated,
          isTrue,
          reason: 'FAN LOOP blades must rotate continuously in SM mode',
        );
      },
    );

    test(
      'Character Selection Menu: firing ViewModel trigger clickTrigger_A transitions VIEWER from Selection Menu to Character A',
      () {
        final CompiledAnimation anim = _loadAsset(
          'rive_mp_character_selection_menu',
        );
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        eval.stateMachine = eval.createStateMachineRunner(0);
        final ViewModelRuntime vm = eval.viewModelRuntime!;
        // Advance past Entry -> BLANK -> Selection Menu.
        for (int i = 0; i < 4; i++) {
          eval.advanceStateMachine(0.1);
        }
        final String? initialState = eval.stateMachine!.activeStateName;
        expect(initialState, equals('Selection Menu'));

        final List<int> clickAPath =
            _vmPath(anim.data, 'Menu', 'clickTrigger_A');
        final List<int> hoverAPath = _vmPath(anim.data, 'Menu', 'hoverBoole_A');
        vm.setBool(hoverAPath, true);
        vm.fireTrigger(clickAPath);
        // Advance enough to exit Selection Menu -> BLANK -> Character A.
        for (int i = 0; i < 12; i++) {
          eval.advanceStateMachine(0.1);
        }
        expect(vm.getBool(hoverAPath), isTrue);
        final List<String> afterStates = eval.stateMachine!.activeStateNames;
        expect(
          afterStates.any((String s) => s != initialState) ||
              eval.stateMachine!.activeStateName != initialState,
          isTrue,
          reason:
              'Firing clickTrigger_A must transition SM out of $initialState '
              '(activeStates=$afterStates)',
        );
        expect(
          eval.stateMachine!.activeStateName,
          equals('Character A'),
          reason: 'VIEWER SM should arrive in Character A after clickTrigger_A',
        );
      },
    );

    test(
      'Character Follow: pointerMove aligns ListenerAlignTarget across artboard',
      () {
        final CompiledAnimation anim = _loadAsset(
          'rive_mp_interactive_character_follow',
        );
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        final int smIdx = anim.data.stateMachines.indexWhere(
          (StateMachineData sm) => sm.listeners.any(
            (StateMachineListenerData l) =>
                l.alignTargetNodeIndex != kNoResourceId,
          ),
        );
        expect(smIdx, greaterThanOrEqualTo(0));
        eval.stateMachine = eval.createStateMachineRunner(smIdx);
        final int compIdx = eval.stateMachine!.machine.compositionIndex;
        eval.advanceStateMachine(0.016);
        final AnimationRenderer renderer = AnimationRenderer(
          animation: anim,
          evaluator: eval,
        );

        final int alignNodeIdx = eval.stateMachine!.machine.listeners
            .firstWhere(
              (StateMachineListenerData l) =>
                  l.alignTargetNodeIndex != kNoResourceId,
            )
            .alignTargetNodeIndex;

        renderer.dispatchPointerEvent(
          PointerListenerEvent.pointerMove,
          const ui.Offset(80.0, 120.0),
          eval.stateMachine!,
          compositionIndex: compIdx,
        );
        eval.advanceStateMachine(0.016);
        final double x1 = eval.nodeStatesByComp[compIdx][alignNodeIdx].posX;

        renderer.dispatchPointerEvent(
          PointerListenerEvent.pointerMove,
          const ui.Offset(420.0, 380.0),
          eval.stateMachine!,
          compositionIndex: compIdx,
        );
        eval.advanceStateMachine(0.016);
        final double x2 = eval.nodeStatesByComp[compIdx][alignNodeIdx].posX;

        expect(
          (x2 - x1).abs(),
          greaterThan(50.0),
          reason: 'ListenerAlignTarget must follow pointerMove across artboard',
        );
      },
    );

    test(
      'Maasai Event Hero Banner: MASAI text fill resolves linear gradient shader and paints cleanly',
      () {
        final CompiledAnimation anim = _loadAsset(
          'rive_mp_maasai_inspired_event_hero_banner_concept',
        );
        final TextConfigData masaiTc = anim.data.textConfigs.firstWhere(
          (TextConfigData tc) => anim.data.stringAt(tc.textId) == 'MASAI',
        );
        final PaintData pd = anim.data.paints[masaiTc.fillPaintId];
        expect(pd.shaderId, isNot(equals(kNoResourceId)));
        expect(anim.staticShaders[pd.shaderId], isNotNull);

        final AnimationEvaluator eval = AnimationEvaluator(anim);
        eval.stateMachine = eval.createStateMachineRunner(0);
        eval.advanceStateMachine(0.016);
        final AnimationRenderer renderer = AnimationRenderer(
          animation: anim,
          evaluator: eval,
        );
        final ui.PictureRecorder rec = ui.PictureRecorder();
        final ui.Canvas canvas = ui.Canvas(rec);
        renderer.paint(canvas, compositionIndex: 0);
        rec.endRecording().dispose();
      },
    );

    test(
      'Raivu FaceExpresion: KeyFrameString tracks update textRunOverrides across frames',
      () {
        final CompiledAnimation rv = _loadAsset('rive_mp_raivu_website_hero');
        final AnimationEvaluator eval = AnimationEvaluator(rv);
        final int clipIdx = rv.data.animations.indexWhere(
          (AnimationClipData c) => c.tracks.any(
            (TrackData t) =>
                t.targetKind == TrackTargetKind.textRun &&
                t.property == AnimatedProperty.textValue &&
                t.keyframes.length >= 3,
          ),
        );
        expect(clipIdx, greaterThanOrEqualTo(0));
        final TrackData tr = rv.data.animations[clipIdx].tracks.firstWhere(
          (TrackData t) =>
              t.targetKind == TrackTargetKind.textRun &&
              t.property == AnimatedProperty.textValue &&
              t.keyframes.length >= 3,
        );
        final (int, int) key = (tr.targetId >> 6, tr.targetId & 0x3F);

        eval.evaluateClip(clipIdx, tr.keyframes.first.frame);
        final String? s0 = eval.textRunOverrides[key];
        eval.evaluateClip(clipIdx, tr.keyframes.last.frame);
        final String? sLast = eval.textRunOverrides[key];

        expect(s0, isNotNull);
        expect(sLast, isNotNull);
        expect(
          sLast,
          isNot(equals(s0)),
          reason: 'KeyFrameString must update textRunOverrides across frames',
        );
      },
    );

    test(
      'All 17 compiled marketplace .vanim assets decode, advance, and paint without throwing',
      () {
        const List<String> assets = <String>[
          'rive_mp_auto_wrapping_pill_menu',
          'rive_mp_character_selection_menu',
          'rive_mp_cloner_scripted_path_effect',
          'rive_mp_dashboard',
          'rive_mp_glass_battery',
          'rive_mp_interactive_aquarium',
          'rive_mp_interactive_character_follow',
          'rive_mp_interactive_icon_set',
          'rive_mp_interactive_sasquatich',
          'rive_mp_jazz_manouche_character',
          'rive_mp_kuzu_kuzu_mee',
          'rive_mp_maasai_inspired_event_hero_banner_concept',
          'rive_mp_raivu_website_hero',
          'rive_mp_snake_raster_animation',
          'rive_mp_sobo',
          'rive_mp_treasure_valley_interactive_map',
          'rive_mp_vintage_bike',
        ];
        for (final String name in assets) {
          final CompiledAnimation anim = _loadAsset(name);
          final AnimationEvaluator eval = AnimationEvaluator(anim);
          int compIdx = anim.data.defaultCompositionIndex;
          if (anim.data.stateMachines.isNotEmpty) {
            eval.stateMachine = eval.createStateMachineRunner(0);
            compIdx = eval.stateMachine!.machine.compositionIndex;
            eval.advanceStateMachine(0.016);
            eval.advanceStateMachine(0.1);
          } else if (anim.data.animations.isNotEmpty) {
            eval.evaluateClip(0, 0.0);
            compIdx = anim.data.animations.first.compositionIndex;
          }
          final AnimationRenderer renderer = AnimationRenderer(
            animation: anim,
            evaluator: eval,
          );
          final ui.PictureRecorder rec = ui.PictureRecorder();
          final ui.Canvas canvas = ui.Canvas(rec);
          renderer.paint(canvas, compositionIndex: compIdx);
          rec.endRecording().dispose();
        }
      },
    );

    test(
      'Character Follow: fractional live constraint strength does not compound across frames',
      () {
        final CompiledAnimation anim = _loadAsset(
          'rive_mp_interactive_character_follow',
        );
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        final int smIdx = anim.data.stateMachines.indexWhere(
          (StateMachineData sm) => sm.listeners.any(
            (StateMachineListenerData l) =>
                l.alignTargetNodeIndex != kNoResourceId,
          ),
        );
        eval.stateMachine = eval.createStateMachineRunner(smIdx);
        final int compIdx = eval.stateMachine!.machine.compositionIndex;
        eval.advanceStateMachine(0.0);
        final AnimationRenderer renderer = AnimationRenderer(
          animation: anim,
          evaluator: eval,
        );
        renderer.dispatchPointerEvent(
          PointerListenerEvent.pointerMove,
          const ui.Offset(1280.0, 864.0),
          eval.stateMachine!,
          compositionIndex: compIdx,
        );
        eval.advanceStateMachine(0.016);
        final List<LiveConstraintData> ikLcs = anim.data.liveConstraints
            .where((LiveConstraintData lc) =>
                lc.compositionIndex == compIdx &&
                lc.kind == LiveConstraintKind.ik)
            .toList();
        expect(ikLcs, isNotEmpty);
        final int ownerIdx = ikLcs.first.ownerNodeIndex;
        final double r1 = eval.nodeStatesByComp[compIdx][ownerIdx].rotation;
        // Advance 30 more frames with stationary pointer — rotation must remain stable (no compounding).
        for (int i = 0; i < 30; i++) {
          eval.advanceStateMachine(0.016);
        }
        final double r31 = eval.nodeStatesByComp[compIdx][ownerIdx].rotation;
        expect((r31 - r1).abs(), lessThan(0.05));
      },
    );

    test(
      'Treasure Valley: pointer hit-testing ignores inactive Solo children',
      () {
        final CompiledAnimation anim = _loadAsset(
          'rive_mp_treasure_valley_interactive_map',
        );
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        eval.stateMachine = eval.createStateMachineRunner(0);
        eval.advanceStateMachine(0.0);
        eval.advanceStateMachine(0.1);
        final AnimationRenderer renderer = AnimationRenderer(
          animation: anim,
          evaluator: eval,
        );
        final ViewModelRuntime vm = eval.viewModelRuntime!;
        // indexNum starts at 0 (overview). Clicking Garden City area when cities
        // Solo is inactive must not switch indexNum out of overview.
        final List<int> indexPath = _vmPath(anim.data, 'MainVM', 'indexNum');
        final double before = vm.getNumber(indexPath);
        renderer.dispatchPointerEvent(
          PointerListenerEvent.pointerDown,
          const ui.Offset(1246.0, 441.0),
          eval.stateMachine!,
          compositionIndex: 0,
        );
        eval.advanceStateMachine(0.05);
        renderer.dispatchPointerEvent(
          PointerListenerEvent.pointerUp,
          const ui.Offset(1246.0, 441.0),
          eval.stateMachine!,
          compositionIndex: 0,
        );
        eval.advanceStateMachine(0.1);
        expect(vm.getNumber(indexPath), equals(before));
      },
    );

    test(
      'Kuzu: clicking sheep wig does not trigger drag-only ListenerType::drag (12) action',
      () {
        final CompiledAnimation anim = _loadAsset('rive_mp_kuzu_kuzu_mee');
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        eval.stateMachine = eval.createStateMachineRunner(0);
        eval.advanceStateMachine(0.0);
        eval.advanceStateMachine(0.1);
        final AnimationRenderer renderer = AnimationRenderer(
          animation: anim,
          evaluator: eval,
        );
        final ViewModelRuntime vm = eval.viewModelRuntime!;
        renderer.dispatchPointerEvent(
          PointerListenerEvent.pointerDown,
          const ui.Offset(592.0, 308.0),
          eval.stateMachine!,
          compositionIndex: 0,
        );
        eval.advanceStateMachine(0.05);
        renderer.dispatchPointerEvent(
          PointerListenerEvent.pointerUp,
          const ui.Offset(592.0, 308.0),
          eval.stateMachine!,
          compositionIndex: 0,
        );
        eval.advanceStateMachine(0.1);
        // VM0[0] ("peruk") must stay false on click because its listener is drag-only (lType=12).
        expect(vm.getBool(const <int>[0, 0]), isFalse);
      },
    );

    test(
      'Vintage Bike: KeyFrameString overrides static empty DataBind on same tick',
      () {
        final CompiledAnimation anim = _loadAsset('rive_mp_vintage_bike');
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        eval.stateMachine = eval.createStateMachineRunner(0);
        eval.advanceStateMachine(0.0);
        eval.advanceStateMachine(0.1);
        bool hasNonEmptyOverride = eval.textRunOverrides.values.any(
          (String v) => v.trim().isNotEmpty,
        );
        // Also check nested precomp evaluators where the title text runs live.
        if (!hasNonEmptyOverride) {
          for (final NestedStateMachineData nsm
              in anim.data.nestedStateMachines) {
            final NestedPrecompRuntime? inst = eval.nestedInstanceFor(
              nsm.compositionIndex,
              nsm.precompNodeIndex,
            );
            if (inst != null &&
                inst.evaluator.textRunOverrides.values
                    .any((String v) => v.trim().isNotEmpty)) {
              hasNonEmptyOverride = true;
              break;
            }
          }
        }
        expect(
          hasNonEmptyOverride,
          isTrue,
          reason:
              'KeyFrameString text runs must not be clobbered by empty DataBind defaults',
        );
      },
    );

    test(
      'Auto-Wrapping Pill Menu: live runtime Flexbox grows card height cleanly and prevents pill overlap when all 4 menus open simultaneously',
      () {
        final CompiledAnimation anim =
            _loadAsset('rive_mp_auto_wrapping_pill_menu');
        expect(anim.data.liveFlexNodes, isNotEmpty);
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        eval.stateMachine = eval.createStateMachineRunner(0);
        eval.advanceStateMachine(0.0);

        final LiveFlexNodeData cardLf = anim.data.liveFlexNodes.firstWhere(
          (LiveFlexNodeData lf) => lf.wrap != 0,
        );
        final int cardFlexIdx = anim.data.liveFlexNodes.indexOf(cardLf);
        final List<LiveFlexNodeData> pillLfs = anim.data.liveFlexNodes
            .where((LiveFlexNodeData lf) => lf.parentFlexIndex == cardFlexIdx)
            .toList();
        expect(pillLfs.length, equals(16));

        double cardHeight() =>
            eval.geometryParamOverrides[cardLf.rectGeometryIndex]![3];

        void settle() {
          for (int i = 0; i < 30; i++) {
            eval.advanceStateMachine(1.0 / 60.0);
          }
        }

        final double h0 = cardHeight();
        expect(h0, closeTo(164.0, 1.0)); // 2 rows at rest

        // Open all 4 menus simultaneously via ViewModel booleans (bool=14, bool2=13, bool3=12, bool4=11)
        final ViewModelRuntime vm = eval.viewModelRuntime!;
        vm.setBool(const <int>[0, 14], true);
        settle();
        final double h1 = cardHeight();
        expect(h1, closeTo(222.0, 1.0)); // 3 rows

        vm.setBool(const <int>[0, 13], true);
        settle();
        final double h2 = cardHeight();
        expect(h2, closeTo(280.0, 1.0)); // 4 rows

        vm.setBool(const <int>[0, 12], true);
        settle();
        final double h3 = cardHeight();
        expect(h3, closeTo(338.0, 1.0)); // 5 rows

        vm.setBool(const <int>[0, 11], true);
        settle();
        final double h4 = cardHeight();
        expect(h4, closeTo(396.0, 1.0)); // 6 rows

        // Verify ALL 16 pills are visible, inside card bounds, and pairwise non-overlapping!
        final List<EvaluatedNodeState> states = eval.nodeStatesByComp[0];
        final List<ui.Rect> rects = <ui.Rect>[];
        for (final LiveFlexNodeData p in pillLfs) {
          final EvaluatedNodeState st = states[p.nodeIndex];
          expect(st.visible, isTrue);
          final ui.Rect r =
              ui.Rect.fromLTWH(st.posX, st.posY, p.baseWidth, p.baseHeight);
          expect(r.left, greaterThanOrEqualTo(21.0));
          expect(r.right, lessThanOrEqualTo(431.0));
          expect(r.top, greaterThanOrEqualTo(27.0));
          expect(r.bottom, lessThanOrEqualTo(h4 - 27.0));
          for (final ui.Rect prev in rects) {
            expect(
              r.overlaps(prev),
              isFalse,
              reason:
                  'Pills $r and $prev must never overlap when all 4 menus are open',
            );
          }
          rects.add(r);
        }

        // Close all 4 menus and verify exact return to 2-row rest height!
        for (final int prop in const <int>[14, 13, 12, 11]) {
          vm.setBool(<int>[0, prop], false);
        }
        settle();
        expect(cardHeight(), closeTo(164.0, 1.0));
      },
    );

    test(
      'Sobo: affineMatrix crossfades preserve rest rotation/scale (leaf shadows), spine resets across Listen -> Yes -> Talk, and Solo eye gates snap immediately',
      () {
        final CompiledAnimation anim = _loadAsset('rive_mp_sobo');
        final int m2Idx = anim.data.compositions.indexWhere(
          (CompositionData c) =>
              anim.data.stringAt(c.nameId) == 'SOBO-Motion-V02',
        );
        expect(m2Idx, greaterThanOrEqualTo(0));
        final int smIdx = anim.data.stateMachines.indexWhere(
          (StateMachineData sm) =>
              sm.compositionIndex == m2Idx &&
              anim.data.stringAt(sm.nameId) == 'State Machine',
        );
        expect(smIdx, greaterThanOrEqualTo(0));

        final AnimationEvaluator eval = AnimationEvaluator(anim);
        eval.stateMachine = eval.createStateMachineRunner(smIdx);
        final ViewModelRuntime vm = eval.viewModelRuntime!;
        eval.advanceStateMachine(0.0);

        // Identify all `__clip_matte_space_*` nodes that have an affineMatrix
        // track in `Hello` but NOT in `Idle` (the 3 leaf-shadow inverse mattes).
        final CompositionData comp = anim.data.compositions[m2Idx];
        final AnimationClipData helloClip = anim.data.animations.firstWhere(
          (AnimationClipData a) =>
              a.compositionIndex == m2Idx &&
              anim.data.stringAt(a.nameId) == 'Hello',
        );
        final Set<int> helloAffineNodes = <int>{
          for (final TrackData tr in helloClip.tracks)
            if (tr.targetKind == TrackTargetKind.node &&
                tr.property == AnimatedProperty.affineMatrix)
              tr.targetId,
        };
        expect(helloAffineNodes, isNotEmpty);

        // Transition Idle (0) -> Hello (1) over 0.5s: every affineMatrix node
        // must keep |det| ≈ 1.0 (no collapse through identity during crossfade!).
        vm.setNumber(const <int>[0, 1], 1.0);
        for (int i = 0; i < 36; i++) {
          eval.advanceStateMachine(1.0 / 60.0);
          for (final int nid in helloAffineNodes) {
            final Float32List? m =
                eval.nodeStatesByComp[m2Idx][nid].affineMatrix;
            if (m != null) {
              final double det = (m[0] * m[3] - m[1] * m[2]).abs();
              expect(
                det,
                inInclusiveRange(0.7, 1.3),
                reason:
                    'Leaf-shadow clip-space affineMatrix n$nid collapsed (det=$det) at step $i',
              );
            }
          }
        }

        // Transition Hello -> Listen (2) -> Yes (3) -> Talk (4):
        // 1) In Yes, Yes-eye solo gate becomes visible; on the very first frame
        //    of Talk, normal-eye solo gate must snap back to visible immediately.
        // 2) Settled Talk must not retain Listen's spine lean rotation.
        vm.setNumber(const <int>[0, 1], 2.0);
        for (int i = 0; i < 40; i++) {
          eval.advanceStateMachine(1.0 / 60.0);
        }
        vm.setNumber(const <int>[0, 1], 3.0);
        for (int i = 0; i < 36; i++) {
          eval.advanceStateMachine(1.0 / 60.0);
        }
        // Locate the two Solo eye gate nodes toggled by Yes vs Talk.
        final AnimationClipData yesClip = anim.data.animations.firstWhere(
          (AnimationClipData a) =>
              a.compositionIndex == m2Idx &&
              anim.data.stringAt(a.nameId) == 'Yes',
        );
        final AnimationClipData talkClip = anim.data.animations.firstWhere(
          (AnimationClipData a) =>
              a.compositionIndex == m2Idx &&
              anim.data.stringAt(a.nameId) == 'Talk',
        );
        final int normalEyeGate = talkClip.tracks
            .firstWhere(
              (TrackData t) =>
                  t.targetKind == TrackTargetKind.node &&
                  t.property == AnimatedProperty.visible &&
                  t.keyframes.first.boolValue == true,
            )
            .targetId;
        final int yesEyeGate = yesClip.tracks
            .firstWhere(
              (TrackData t) =>
                  t.targetKind == TrackTargetKind.node &&
                  t.property == AnimatedProperty.visible &&
                  t.keyframes.first.boolValue == true,
            )
            .targetId;
        expect(eval.nodeStatesByComp[m2Idx][yesEyeGate].visible, isTrue);
        expect(eval.nodeStatesByComp[m2Idx][normalEyeGate].visible, isFalse);

        // Switch Yes -> Talk: normalEyeGate snaps visible on frame 1!
        vm.setNumber(const <int>[0, 1], 4.0);
        eval.advanceStateMachine(1.0 / 60.0);
        expect(eval.nodeStatesByComp[m2Idx][normalEyeGate].visible, isTrue);
        expect(eval.nodeStatesByComp[m2Idx][yesEyeGate].visible, isFalse);

        // Settle Talk and confirm rest-reset spine bone rotation matches a fresh Talk run!
        for (int i = 0; i < 45; i++) {
          eval.advanceStateMachine(1.0 / 60.0);
        }
        final AnimationEvaluator freshEval = AnimationEvaluator(anim);
        freshEval.stateMachine = freshEval.createStateMachineRunner(smIdx);
        freshEval.advanceStateMachine(0.0);
        freshEval.viewModelRuntime!.setNumber(const <int>[0, 1], 4.0);
        for (int i = 0; i < 46; i++) {
          freshEval.advanceStateMachine(1.0 / 60.0);
        }
        for (int ni = 0; ni < comp.nodes.length; ni++) {
          if (comp.nodes[ni].kind == NodeKind.bone) {
            expect(
              eval.nodeStatesByComp[m2Idx][ni].rotation,
              closeTo(freshEval.nodeStatesByComp[m2Idx][ni].rotation, 0.05),
              reason: 'Bone n$ni retained stale rotation from Listen into Talk',
            );
          }
        }
      },
    );
  });
}
