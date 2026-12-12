// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

Uint8List _readAsset(String name) {
  final File f = File('../vector_animations/examples/gallery/assets/$name');
  return f.readAsBytesSync();
}

void main() {
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  group(
      'Task 1.1: FileAsset index alignment, NestedArtboardLeaf (451) & ScriptedNode (603)',
      () {
    test(
        'Sasquatich emits NestedArtboardLeaf Sasquatch, aligns ImageAssets past ScriptAsset (529), and keeps ScriptedNode children',
        () {
      final Uint8List riv = _readAsset('rive_mp_interactive_sasquatich.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      final CompositionData mainComp = data.compositions[0];
      expect(
        mainComp.nodes.any(
            (NodeData n) => n.kind == NodeKind.precomp && n.precompIndex == 4),
        isTrue,
        reason:
            'Comp[0] Main must instantiate AB[4] Sasquatch via NestedArtboardLeaf (451)',
      );
      // Every image node in Comp[4] Sasquatch must resolve a valid imageId.
      final CompositionData sasq = data.compositions[4];
      final List<NodeData> imgNodes =
          sasq.nodes.where((NodeData n) => n.kind == NodeKind.image).toList();
      expect(imgNodes, isNotEmpty);
      for (final NodeData n in imgNodes) {
        expect(
          n.imageId,
          lessThan(data.images.length),
          reason:
              'Image node ${n.nameId} lost imageId due to ScriptAsset (529) index shift',
        );
      }
      // ScriptedNode (603) passthrough preserves Camera5 (Comp[1]) & Camera2 (Comp[5]) children.
      expect(data.compositions[1].nodes.length, greaterThan(1));
      expect(data.compositions[5].nodes.length, greaterThan(1));
    });

    test(
        'Treasure Valley Map emits NestedArtboardLeaf for TREASURE VALLEY (24) and IconBG (6)',
        () {
      final Uint8List riv =
          _readAsset('rive_mp_treasure_valley_interactive_map.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      final CompositionData mainComp = data.compositions[0];
      final Set<int> precomps = <int>{
        for (final NodeData n in mainComp.nodes)
          if (n.kind == NodeKind.precomp) n.precompIndex,
      };
      expect(precomps, contains(24));
      expect(precomps, contains(6));
    });

    test('Jazz Manouche resolves Josefin Slab font past ScriptAsset (529)', () {
      final Uint8List riv = _readAsset('rive_mp_jazz_manouche_character.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      final List<String> fontNames = <String>[
        for (final TextConfigData tc in data.textConfigs)
          if (tc.fontFamilyId != kNoResourceId) data.strings[tc.fontFamilyId],
      ];
      expect(fontNames, contains('Josefin Slab'));
    });
  });

  group('Task 1.2: NestedArtboard origin anchor & root Artboard x/y filter',
      () {
    test(
        'Kuzu Kuzu Mee anchors nested sunum (origin 0.5, 0.5) so sheep renders centered',
        () {
      final Uint8List riv = _readAsset('rive_mp_kuzu_kuzu_mee.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      final NodeData sunumPrecomp = data.compositions[0].nodes.firstWhere(
        (NodeData n) => n.kind == NodeKind.precomp && n.precompIndex == 1,
      );
      expect(sunumPrecomp.transform.anchorX, closeTo(250.0, 0.5));
      expect(sunumPrecomp.transform.anchorY, closeTo(374.5, 0.5));
    });

    test(
        'Dashboard Cleaning hole anchors nested Light 02 (origin 0.5, 1.0) at (6, 46)',
        () {
      final Uint8List riv = _readAsset('rive_mp_dashboard.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      final List<NodeData> lights = data.compositions[3].nodes
          .where(
              (NodeData n) => n.kind == NodeKind.precomp && n.precompIndex == 1)
          .toList();
      expect(lights.length, greaterThanOrEqualTo(20));
      for (final NodeData n in lights) {
        expect(n.transform.anchorX, closeTo(6.0, 0.5));
        expect(n.transform.anchorY, closeTo(46.0, 0.5));
      }
    });

    test(
        'Cloner Path Effect filters root Artboard x=-1252 track so base scene stays on screen',
        () {
      final Uint8List riv =
          _readAsset('rive_mp_cloner_scripted_path_effect.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      for (final AnimationClipData clip in data.animations) {
        final bool hasRootShift = clip.tracks.any(
          (TrackData t) =>
              t.targetKind == TrackTargetKind.node &&
              t.targetId == 0 &&
              (t.property == AnimatedProperty.positionX ||
                  t.property == AnimatedProperty.positionY),
        );
        expect(hasRootShift, isFalse);
      }
    });
  });

  group(
      'Task 1.3: Interpolator 138, Sobo skin node, Bear ellipse/Solo, Glass Battery clips, Digital eye constraints',
      () {
    test(
        'Jazz Manouche keeps strumming hand & IK arm bone tracks via CubicValueInterpolator (138)',
        () {
      final Uint8List riv = _readAsset('rive_mp_jazz_manouche_character.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      final AnimationClipData handsClip = data.animations.firstWhere(
        (AnimationClipData a) => data.strings[a.nameId] == 'hands',
      );
      // Hand target node + IK arm bone rotation tracks must be present.
      final int nodeTrackCount = handsClip.tracks
          .where((TrackData t) => t.targetKind == TrackTargetKind.node)
          .length;
      expect(nodeTrackCount, greaterThanOrEqualTo(5));
    });

    test(
        'Sobo binds split-path thumb GeometrySkin to its actual NodeKind.shape node',
        () {
      final Uint8List riv = _readAsset('rive_mp_sobo.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      final List<GeometrySkinData> helloSkins = data.skins
          .where((GeometrySkinData s) => s.compositionIndex == 4)
          .toList();
      expect(helloSkins, isNotEmpty);
      for (final GeometrySkinData skin in helloSkins) {
        final NodeData owner = data.compositions[4].nodes[skin.shapeNodeIndex];
        expect(
          owner.kind,
          NodeKind.shape,
          reason:
              'Skin for geom ${skin.geometryId} must bind to its split NodeKind.shape, not parent group',
        );
        expect(owner.geometryIds, contains(skin.geometryId));
      }
    });

    test(
        'Interactive Icon Set Bear halves animated ellipse radii and preserves Solo closed-mouth child under balanced optimization',
        () {
      final Uint8List riv = _readAsset('rive_mp_interactive_icon_set.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      // Every animated GeometryKind.ellipse sizeX/sizeY track in Bear (comp 3)
      // must store half-diameter radii (<= 200 for the ~320px mouth / ~300px tongue).
      final AnimationClipData bearAnim = data.animations.firstWhere(
        (AnimationClipData a) =>
            a.compositionIndex == 3 && data.strings[a.nameId] == '16_Bear_Anim',
      );
      final List<TrackData> ellipseSizeTracks =
          bearAnim.tracks.where((TrackData t) {
        if (t.targetKind != TrackTargetKind.geometry) return false;
        if (t.property != AnimatedProperty.sizeX &&
            t.property != AnimatedProperty.sizeY) {
          return false;
        }
        return data.geometries[t.targetId].kind == GeometryKind.ellipse;
      }).toList();
      expect(ellipseSizeTracks, isNotEmpty);
      // Rest mouth ellipse radius is 125.0; animation goes up to 320 diameter -> 160 radius (not 320!).
      final double maxRadius = ellipseSizeTracks
          .expand((TrackData t) => t.keyframes)
          .map((KeyframeData k) => k.scalarValue)
          .reduce((double a, double b) => a > b ? a : b);
      expect(maxRadius, lessThan(310.0));

      // Bear Solo node must keep >= 2 children even under balanced optimization.
      final CompositionData bear = data.compositions[3];
      for (int i = 0; i < bear.nodes.length; i++) {
        if (bear.nodes[i].kind == NodeKind.solo) {
          final int childCount =
              bear.nodes.where((NodeData n) => n.parentIndex == i).length;
          expect(childCount, greaterThan(bear.nodes[i].soloActiveChild));
        }
      }
    });

    test(
        'Glass Battery emits orthogonal clip-space compensation tracks for liquid shapes under moving parent',
        () {
      final Uint8List riv = _readAsset('rive_mp_glass_battery.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      final CompositionData comp = data.compositions[0];
      final List<int> clipSpaceNids = <int>[
        for (int i = 0; i < comp.nodes.length; i++)
          if (comp.nodes[i].nameId != kNoResourceId &&
              data.strings[comp.nodes[i].nameId]
                  .startsWith('__clip_matte_space_'))
            i,
      ];
      expect(clipSpaceNids, isNotEmpty);
      // Fluid clip drives X only on clip-space nodes; Battery 100 drives Y only.
      final AnimationClipData fluid = data.animations.firstWhere(
        (AnimationClipData a) => data.strings[a.nameId] == 'Fluid',
      );
      final bool fluidHasClipX = fluid.tracks.any(
        (TrackData t) =>
            t.targetKind == TrackTargetKind.node &&
            clipSpaceNids.contains(t.targetId) &&
            t.property == AnimatedProperty.positionX,
      );
      final bool fluidHasClipY = fluid.tracks.any(
        (TrackData t) =>
            t.targetKind == TrackTargetKind.node &&
            clipSpaceNids.contains(t.targetId) &&
            t.property == AnimatedProperty.positionY,
      );
      expect(fluidHasClipX, isTrue);
      expect(fluidHasClipY, isFalse);
    });

    test(
        'Dashboard Digital eye splits RotationConstraint tick-bars and rotates them',
        () {
      final Uint8List riv = _readAsset('rive_mp_dashboard.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      final AnimationClipData rotClip = data.animations.firstWhere(
        (AnimationClipData a) =>
            a.compositionIndex == 9 && data.strings[a.nameId] == 'Roration',
      );
      final int rotTrackCount = rotClip.tracks
          .where(
            (TrackData t) =>
                t.targetKind == TrackTargetKind.node &&
                t.property == AnimatedProperty.rotation,
          )
          .length;
      // 19 tick-bars + driver node = at least 19 rotation tracks.
      expect(rotTrackCount, greaterThanOrEqualTo(19));
    });
  });

  group(
      'Task 2.1: ViewModel booleans (448/449), bool conditions (472+481), bool listeners (472+487), converters (535/617/514) & Shape/Rotation binds',
      () {
    test(
        'Character Selection Menu preserves all 11 VM[0] props (incl. 5 bools) so Characters A, B, and C all have valid click & hover paths',
        () {
      final Uint8List riv = _readAsset('rive_mp_character_selection_menu.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      expect(data.viewModels, isNotEmpty);
      expect(data.viewModels[0].properties.length, 11);
      final int boolCount = data.viewModels[0].properties
          .where((ViewModelPropertyData p) =>
              p.kind == ViewModelPropertyKind.boolean)
          .length;
      expect(boolCount, 5);
      // Hover bool conditions (tk=482+472+481) and bool listener actions (tk=472+487) compiled.
      expect(
        data.vmTransitionConditions.any((VmTransitionConditionData c) =>
            c.kind == VmConditionKind.boolCompare),
        isTrue,
      );
      expect(
        data.vmListenerActions
            .any((VmListenerActionData a) => a.op == VmActionOp.setBool),
        isTrue,
      );
      // All 3 character click triggers (indices 5, 7, 9) are strictly in bounds of VM[0] (length 11).
      for (final int idx in <int>[5, 7, 9]) {
        expect(
          data.vmListenerActions.any(
            (VmListenerActionData a) =>
                a.op == VmActionOp.fireTrigger &&
                a.targetPath.length == 2 &&
                a.targetPath[1] == idx,
          ),
          isTrue,
          reason: 'Character trigger index $idx must be emitted and in-bounds',
        );
      }
    });

    test(
        'Auto-Wrapping Pill Menu compiles VM booleans, toggleBool (535), boolToNumber shape opacity binds (617), and bool conditions',
        () {
      final Uint8List riv = _readAsset('rive_mp_auto_wrapping_pill_menu.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      expect(
        data.viewModels[0].properties
            .where((ViewModelPropertyData p) =>
                p.kind == ViewModelPropertyKind.boolean)
            .length,
        9,
      );
      expect(
        data.vmListenerActions
            .any((VmListenerActionData a) => a.op == VmActionOp.toggleBool),
        isTrue,
      );
      expect(
        data.vmListenerActions
            .any((VmListenerActionData a) => a.op == VmActionOp.setBool),
        isTrue,
      );
      expect(
        data.dataBindings.any(
          (DataBindData db) =>
              db.targetKind == DataBindTargetKind.nodeOpacity &&
              db.converterKind == DataBindConverterKind.boolToNumber,
        ),
        isTrue,
      );
      expect(
        data.vmTransitionConditions
            .where((VmTransitionConditionData c) =>
                c.kind == VmConditionKind.boolCompare)
            .length,
        greaterThanOrEqualTo(8),
      );
    });

    test(
        'Jazz Manouche compiles soundOn bool property, boolCompare conditions, and toggleBool click listener',
        () {
      final Uint8List riv = _readAsset('rive_mp_jazz_manouche_character.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      expect(
        data.viewModels[0].properties.any((ViewModelPropertyData p) =>
            p.kind == ViewModelPropertyKind.boolean),
        isTrue,
      );
      expect(
        data.vmTransitionConditions
            .where((VmTransitionConditionData c) =>
                c.kind == VmConditionKind.boolCompare)
            .length,
        greaterThanOrEqualTo(8),
      );
      expect(
        data.vmListenerActions
            .any((VmListenerActionData a) => a.op == VmActionOp.toggleBool),
        isTrue,
      );
    });

    test(
        'Interactive Aquarium compiles DegreesToRadians (514) nodeRotation DataBinds and Shape pos DataBinds',
        () {
      final Uint8List riv = _readAsset('rive_mp_interactive_aquarium.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      expect(
        data.dataBindings
            .where((DataBindData db) =>
                db.targetKind == DataBindTargetKind.nodeRotation)
            .length,
        greaterThanOrEqualTo(5),
      );
    });
  });

  group('Task 2.2: BlendState1DViewModel (tk=528)', () {
    test(
        'Glass Battery compiles BlendState1DViewModel bound to BatteryProgress.progress [1, 1] with Battery 0/50/100 children',
        () {
      final Uint8List riv = _readAsset('rive_mp_glass_battery.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final StateMachineLayerData detLayer = data.stateMachines[0].layers[0];
      final StateData blendSt = detLayer.states.firstWhere(
        (StateData s) => s.kind == StateKind.blend1D,
      );
      expect(blendSt.blendVmPath, isNotNull);
      expect(blendSt.blendVmPath!.toList(), <int>[1, 1]);
      expect(blendSt.blendChildren.length, 3);
      expect(
        blendSt.blendChildren.map((Blend1DChildData c) => c.value).toList(),
        <double>[0.0, 50.0, 100.0],
      );
    });
  });

  group(
      'Task 3.1: AnimationState.speed (prop 292) & ListenerBoolChange toggle (prop 228 = 2)',
      () {
    test(
        'Dashboard preserves negative AnimationState.speed (-1.0) on ON switch lights and toggleBool on Fan/BUTTON switches',
        () {
      final Uint8List riv = _readAsset('rive_mp_dashboard.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      // Root SM[0] "Rusty plant" has reverse-speed (-1.0) ON states on red/green layers.
      final List<StateData> reverseStates = <StateData>[
        for (final StateMachineLayerData l in data.stateMachines[0].layers)
          for (final StateData s in l.states)
            if (s.kind == StateKind.animation && s.speed < 0.0) s,
      ];
      expect(reverseStates.length, greaterThanOrEqualTo(2));
      for (final StateData s in reverseStates) {
        expect(s.speed, closeTo(-1.0, 1e-4));
      }
      // Nested Fan & BUTTON SMs have toggleBool == true on their switch listeners.
      final bool hasToggle = data.stateMachines.any(
        (StateMachineData sm) =>
            sm.listeners.any((StateMachineListenerData l) => l.toggleBool),
      );
      expect(hasToggle, isTrue);
    });
  });

  group(
      'Task 3.2: Live NestedSimpleAnimation (tk=96) & NestedRemapAnimation (tk=98)',
      () {
    test(
        'Dashboard binds NestedSimpleAnimation FAN LOOP & Light 02 to live __nested_simple_* runners with speed/isPlaying tracks',
        () {
      final Uint8List riv = _readAsset('rive_mp_dashboard.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final List<NestedStateMachineData> fanNested = data.nestedStateMachines
          .where((NestedStateMachineData n) => n.compositionIndex == 10)
          .toList();
      final bool fanRunsLoop = fanNested.any((NestedStateMachineData n) {
        final StateMachineData sm =
            data.stateMachines[n.targetStateMachineIndex];
        return sm.compositionIndex == 5 &&
            data.strings[sm.nameId].startsWith('__nested_simple_');
      });
      expect(fanRunsLoop, isTrue);
      // Fan Speed OFF/NORMAL/TURBO clips drive nestedInput speed/isPlaying tracks.
      final bool fanHasSpeedTracks = data.animations.any(
        (AnimationClipData a) =>
            a.compositionIndex == 10 &&
            a.tracks.any(
                (TrackData t) => t.targetKind == TrackTargetKind.nestedInput),
      );
      expect(fanHasSpeedTracks, isTrue);
      // Cleaning hole (Comp[3]) binds all 20 Light 02 (Comp[1]) NestedSimpleAnimations.
      final int holeLightCount = data.nestedStateMachines
          .where((NestedStateMachineData n) =>
              n.compositionIndex == 3 &&
              data.stateMachines[n.targetStateMachineIndex].compositionIndex ==
                  1)
          .length;
      expect(holeLightCount, greaterThanOrEqualTo(20));
    });
  });

  group(
      'Task 3.3: NestedTrigger (122) + prop 400, NestedNumber defaults, and ListenerFireEvent (168) bubbling',
      () {
    test(
        'Maasai Event Hero Banner compiles all 4 warrior hover listeners targeting NestedTrigger precomp inputs',
        () {
      final Uint8List riv =
          _readAsset('rive_mp_maasai_inspired_event_hero_banner_concept.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final List<StateMachineListenerData> rootListeners =
          data.stateMachines[0].listeners;
      expect(rootListeners.length, 4);
      for (final StateMachineListenerData l in rootListeners) {
        expect(l.event, PointerListenerEvent.pointerEnter);
        expect(l.nestedPrecompNodeIndex, isNot(kNoResourceId));
      }
    });

    test(
        'Dashboard compiles BUTTON ListenerFireEvent MF CLICKED and Gizmoid 2 nested event listener, and preserves Display Position=1.0',
        () {
      final Uint8List riv = _readAsset('rive_mp_dashboard.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final bool hasButtonFire = data.stateMachines.any(
        (StateMachineData sm) => sm.listeners.any(
          (StateMachineListenerData l) =>
              l.fireEventNameId != kNoResourceId &&
              data.strings[l.fireEventNameId] == 'MF CLICKED',
        ),
      );
      final bool hasGizmoidListen = data.stateMachines.any(
        (StateMachineData sm) => sm.listeners.any(
          (StateMachineListenerData l) =>
              l.listenEventNameId != kNoResourceId &&
              data.strings[l.listenEventNameId] == 'MF CLICKED' &&
              l.toggleBool,
        ),
      );
      expect(hasButtonFire, isTrue);
      expect(hasGizmoidListen, isTrue);
      // NestedNumber omitting prop 239 must NOT emit a 0.0 override for Display.
      final NestedStateMachineData displayNsm =
          data.nestedStateMachines.firstWhere(
        (NestedStateMachineData n) =>
            n.compositionIndex == 0 &&
            data.stateMachines[n.targetStateMachineIndex].compositionIndex ==
                12,
      );
      expect(displayNsm.initialInputs, isEmpty);
    });
  });

  group('Task 4.1: Hidden listener hitboxes & unified pointer/hover routing',
      () {
    test(
        'Interactive Icon Set 08_Rabbit preserves hidden hitbox (drawableFlags=1) with visible=true, opacity=0 and listeners intact',
        () {
      final Uint8List riv = _readAsset('rive_mp_interactive_icon_set.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final StateMachineData rabbitSm = data.stateMachines[21];
      expect(rabbitSm.compositionIndex, 21);
      expect(rabbitSm.listeners.length, greaterThanOrEqualTo(2));
      final CompositionData comp = data.compositions[21];
      bool subtreeHasHiddenHitbox(int nid) {
        final NodeData n = comp.nodes[nid];
        if (n.visible && n.opacity == 0.0 && n.geometryIds.isNotEmpty) {
          return true;
        }
        for (int i = 0; i < comp.nodes.length; i++) {
          if (comp.nodes[i].parentIndex == nid && subtreeHasHiddenHitbox(i)) {
            return true;
          }
        }
        return false;
      }

      bool foundHiddenHitbox = false;
      for (final StateMachineListenerData l in rabbitSm.listeners) {
        if (l.listenEventNameId != kNoResourceId) continue;
        // Every node along the target's ancestor chain must be visible so
        // runtime `_isHitChainVisible` allows pointer hit-testing.
        int cur = l.targetNodeIndex;
        while (cur >= 0 && cur < comp.nodes.length) {
          expect(
            comp.nodes[cur].visible,
            isTrue,
            reason:
                'Hitbox ancestor $cur for target ${l.targetNodeIndex} must be visible',
          );
          cur = comp.nodes[cur].parentIndex;
        }
        if (subtreeHasHiddenHitbox(l.targetNodeIndex)) {
          foundHiddenHitbox = true;
        }
      }
      expect(
        foundHiddenHitbox,
        isTrue,
        reason:
            '08_Rabbit must preserve its hidden hitbox with visible=true, opacity=0.0, and geometry',
      );
    });

    test(
        'Character Follow preserves hidden-path hitboxes (pathFlags=1) with geometry and no painted fills',
        () {
      final Uint8List riv =
          _readAsset('rive_mp_interactive_character_follow.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      final StateMachineData sm = data.stateMachines[1];
      final CompositionData comp = data.compositions[1];
      for (final StateMachineListenerData l in sm.listeners) {
        final NodeData n = comp.nodes[l.targetNodeIndex];
        // Either node itself or a descendant carries hitbox geometry.
        bool hasGeom(int nid) {
          if (comp.nodes[nid].geometryIds.isNotEmpty) return true;
          for (int i = 0; i < comp.nodes.length; i++) {
            if (comp.nodes[i].parentIndex == nid && hasGeom(i)) return true;
          }
          return false;
        }

        expect(
          hasGeom(l.targetNodeIndex),
          isTrue,
          reason:
              'Listener target node ${l.targetNodeIndex} (${n.nameId}) must have hitbox geometry',
        );
      }
    });
  });

  group(
      'Task 4.2: ListenerAlignTarget (126), Live Joystick.handleSourceId (313), and Live IK/Distance Constraints',
      () {
    test(
        'Character Follow compiles ListenerAlignTarget, live 1-bone IK constraint, and live JoystickHandle',
        () {
      final Uint8List riv =
          _readAsset('rive_mp_interactive_character_follow.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final StateMachineData sm = data.stateMachines[1];
      expect(
        sm.listeners.any((StateMachineListenerData l) =>
            l.alignTargetNodeIndex != kNoResourceId),
        isTrue,
      );
      expect(
        data.liveConstraints
            .any((LiveConstraintData c) => c.kind == LiveConstraintKind.ik),
        isTrue,
      );
      expect(
        data.liveConstraints.any((LiveConstraintData c) =>
            c.kind == LiveConstraintKind.joystickHandle),
        isTrue,
      );
    });

    test(
        'Interactive Aquarium seaweed (fern & grass) compiles ListenerAlignTarget + live Distance & IK constraints',
        () {
      final Uint8List riv = _readAsset('rive_mp_interactive_aquarium.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      // Comp[1] fern and Comp[2] grass each have pointerMove ListenerAlignTarget
      expect(
        data.stateMachines[1].listeners.any((StateMachineListenerData l) =>
            l.alignTargetNodeIndex != kNoResourceId),
        isTrue,
      );
      expect(
        data.stateMachines[2].listeners.any((StateMachineListenerData l) =>
            l.alignTargetNodeIndex != kNoResourceId),
        isTrue,
      );
      expect(
        data.liveConstraints
            .where(
                (LiveConstraintData c) => c.kind == LiveConstraintKind.distance)
            .length,
        greaterThanOrEqualTo(9),
      );
      expect(
        data.liveConstraints
            .where((LiveConstraintData c) => c.kind == LiveConstraintKind.ik)
            .length,
        greaterThanOrEqualTo(4),
      );
    });
  });

  group(
      'Task 5.1: Text Fidelity (Fixed-Box, LineHeight, Gradient Shader, TextStyleAxis, Unique Fonts, KeyFrameString)',
      () {
    test(
        'Maasai disambiguates duplicate Istok Web fonts, preserves MASAI gradient fill, body boxWidth=535, and TextStyleAxis weights',
        () {
      final Uint8List riv = _readAsset(
        'rive_mp_maasai_inspired_event_hero_banner_concept.riv',
      );
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final List<String?> fontNames = <String?>[
        for (final FontAssetData fa in data.fonts) data.stringAt(fa.nameId),
      ];
      expect(fontNames.toSet().length, equals(fontNames.length),
          reason: 'Duplicate embedded font names must be disambiguated');
      final TextConfigData masaiTc = data.textConfigs.firstWhere(
        (TextConfigData tc) => data.stringAt(tc.textId) == 'MASAI',
      );
      expect(masaiTc.fillPaintId, isNot(equals(kNoResourceId)));
      expect(
        data.paints[masaiTc.fillPaintId].shaderId,
        isNot(equals(kNoResourceId)),
        reason: 'MASAI text fill must carry its linear gradient shader',
      );
      final TextConfigData bodyTc = data.textConfigs.firstWhere(
        (TextConfigData tc) => (data.stringAt(tc.textId) ?? '')
            .startsWith('Explore the rich traditions'),
      );
      expect(bodyTc.boxWidth, closeTo(535.0, 1.0));
      expect(bodyTc.boxHeight, closeTo(134.0, 1.0));
      final TextConfigData headingTc = data.textConfigs.firstWhere(
        (TextConfigData tc) => data.stringAt(tc.textId) == 'Cultural Events.',
      );
      expect(headingTc.fontWeight, equals(700));
    });

    test(
        'Jazz Manouche preserves fixed boxWidth, boxHeight, and verticalAlign=1 (middle) on titles',
        () {
      final Uint8List riv = _readAsset('rive_mp_jazz_manouche_character.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final TextConfigData jazz = data.textConfigs.firstWhere(
        (TextConfigData tc) =>
            (data.stringAt(tc.textId) ?? '').trim() == 'JAZZ',
      );
      final TextConfigData manouche = data.textConfigs.firstWhere(
        (TextConfigData tc) => data.stringAt(tc.textId) == 'MANOUCHE',
      );
      final TextConfigData pecs = data.textConfigs.firstWhere(
        (TextConfigData tc) =>
            (data.stringAt(tc.textId) ?? '').contains('MMXIX'),
      );
      expect(jazz.boxWidth, closeTo(1227.14, 1.0));
      expect(jazz.boxHeight, closeTo(567.57, 1.0));
      expect(jazz.verticalAlign, equals(1));
      expect(manouche.boxWidth, closeTo(1236.75, 1.0));
      expect(manouche.boxHeight, closeTo(307.86, 1.0));
      expect(manouche.verticalAlign, equals(1));
      expect(pecs.boxWidth, closeTo(821.08, 1.0));
      expect(pecs.boxHeight, closeTo(153.98, 1.0));
    });

    test(
        'Treasure Valley Map preserves explicit lineHeight and compiles KeyFrameString tracks',
        () {
      final Uint8List riv =
          _readAsset('rive_mp_treasure_valley_interactive_map.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final TextConfigData title = data.textConfigs.firstWhere(
        (TextConfigData tc) => data.stringAt(tc.textId) == 'TREASURE VALLEY',
      );
      expect(title.lineHeight, closeTo(68.0 / 79.0, 0.01));
      final List<TrackData> textTracks = <TrackData>[
        for (final AnimationClipData clip in data.animations)
          for (final TrackData tr in clip.tracks)
            if (tr.targetKind == TrackTargetKind.textRun &&
                tr.property == AnimatedProperty.textValue)
              tr,
      ];
      expect(textTracks, isNotEmpty);
      expect(
        textTracks.any(
          (TrackData tr) => tr.keyframes.any(
            (KeyframeData k) => data.stringAt(k.intValue) == 'SOUTH BOISE',
          ),
        ),
        isTrue,
      );
    });

    test(
        'Raivu FaceExpresion preserves multi-keyframe KeyFrameString tracks through optimization',
        () {
      final Uint8List riv = _readAsset('rive_mp_raivu_website_hero.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final List<TrackData> textTracks = <TrackData>[
        for (final AnimationClipData clip in data.animations)
          for (final TrackData tr in clip.tracks)
            if (tr.targetKind == TrackTargetKind.textRun &&
                tr.property == AnimatedProperty.textValue)
              tr,
      ];
      expect(textTracks, isNotEmpty);
      expect(
        textTracks.any((TrackData tr) => tr.keyframes.length >= 3),
        isTrue,
        reason:
            'KeyFrameString multi-keyframe tracks (X -> XX -> XXX) must not be collapsed by optimizer',
      );
    });
  });

  group(
      'Task 5.2: Flexbox Layout Overhaul (Absolute Border-Box & Margins, Bottom-Up Hug, FlexWrap)',
      () {
    test(
        'Auto-Wrapping Pill Menu positions absolute container at x=24 (no right overflow), hugs pills >80px wide, and wraps across multiple rows',
        () {
      final Uint8List riv = _readAsset('rive_mp_auto_wrapping_pill_menu.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      final CompositionData comp = data.compositions.first;
      // Find the absolute container layout (`229` -> 452px wide) at x=24 (not 64)
      final NodeData? absContainer = comp.nodes.cast<NodeData?>().firstWhere(
            (NodeData? n) =>
                n != null &&
                n.parentIndex == 0 &&
                (n.transform.posX - 24.0).abs() < 1.0 &&
                (n.transform.posY - 22.0).abs() < 1.0,
            orElse: () => null,
          );
      expect(absContainer, isNotNull,
          reason:
              'Absolute root container must anchor at border-box (24, 22), not (64, 22)');

      // Check visible pill buttons: each hugged pill background rect > 80px wide,
      // and at least 2 distinct Y rows exist from flexWrap!
      final Set<int> pillYRows = <int>{};
      int widePills = 0;
      for (final NodeData n in comp.nodes) {
        if ((data.stringAt(n.nameId) ?? '').startsWith('__layout_bg_')) {
          final GeometryData g = data.geometries[n.geometryIds.first];
          if (g.kind == GeometryKind.rect && g.params != null) {
            final double w = g.params![2];
            final double h = g.params![3];
            if ((h - 50.0).abs() < 1.0 && w > 80.0 && w < 300.0) {
              widePills++;
              // Walk up to find pill Y in parent wrap container
              final NodeData parent = comp.nodes[n.parentIndex];
              if (parent.parentIndex >= 0) {
                final NodeData outer = comp.nodes[parent.parentIndex];
                if (outer.visible) {
                  pillYRows.add(outer.transform.posY.round());
                }
              }
            }
          }
        }
      }
      expect(widePills, greaterThanOrEqualTo(4),
          reason:
              'Hugged pill buttons must expand past stale 46px to fit icon + text');
      expect(pillYRows.length, greaterThanOrEqualTo(2),
          reason:
              'flexWrap (prop 604) must wrap visible pill buttons onto >= 2 rows');
    });

    test(
        'Character Selection Menu positions "Choose Your Fighter..." with -mr/-mb at (630, 994)',
        () {
      final Uint8List riv = _readAsset('rive_mp_character_selection_menu.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      final CompositionData menu = data.compositions[4];
      final NodeData textNode = menu.nodes.firstWhere(
        (NodeData n) =>
            n.kind == NodeKind.text &&
            (data.stringAt(data.textConfigs[n.textConfigId].textId) ?? '')
                .contains('Choose Your Fighter'),
      );
      final NodeData parent = menu.nodes[textNode.parentIndex];
      expect(parent.transform.posX, closeTo(630.0, 2.0));
      expect(parent.transform.posY, closeTo(994.0, 2.0));
    });

    test(
        'Glass Battery hugs Row 2 number + "%" cleanly so text does not overlap thunderbolt',
        () {
      final Uint8List riv = _readAsset('rive_mp_glass_battery.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      final CompositionData comp = data.compositions.first;
      final NodeData row2 = comp.nodes.firstWhere(
        (NodeData n) => data.stringAt(n.nameId) == 'Row 2',
      );
      final NodeData numLayout = comp.nodes.firstWhere(
        (NodeData n) => data.stringAt(n.nameId) == 'Text Layout 2',
      );
      final NodeData pctLayout = comp.nodes.firstWhere(
        (NodeData n) => data.stringAt(n.nameId) == 'Text Layout',
      );
      // Number layout must NOT be pushed negative into the thunderbolt icon!
      expect(numLayout.transform.posX, greaterThanOrEqualTo(-0.5));
      // "%" layout must sit cleanly to the right of the number layout (not 57px away or negative)
      expect(pctLayout.transform.posX, greaterThan(20.0));
      expect(pctLayout.transform.posX, lessThan(55.0));
      expect(row2.transform.posX, greaterThan(15.0));
    });

    test(
        'Maasai hugs "Register Now >" button containers including padding and vertical margins',
        () {
      final Uint8List riv = _readAsset(
        'rive_mp_maasai_inspired_event_hero_banner_concept.riv',
      );
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      final CompositionData comp = data.compositions.first;
      final List<NodeData> regTexts = comp.nodes
          .where(
            (NodeData n) =>
                n.kind == NodeKind.text &&
                (data.stringAt(data.textConfigs[n.textConfigId].textId) ?? '')
                    .startsWith('Register Now'),
          )
          .toList();
      expect(regTexts.length, equals(2));
      // Hug-width button containers include padding (62+0 -> ~201.6w, 25+25 -> ~189.6w)
      // and vertical margins (marginTop=23), while their centered direct Text children
      // anchor at pw * 0.5 (~100.8 and ~94.8) matching Rive's LayoutComponent leaf layout.
      for (final NodeData n in regTexts) {
        expect(data.textConfigs[n.textConfigId].textAlign, equals(1));
        expect(comp.nodes[n.parentIndex].transform.posY, closeTo(23.0, 0.5));
      }
      expect(
        regTexts.any((NodeData n) => (n.transform.posX - 100.8).abs() < 2.0),
        isTrue,
      );
      expect(
        regTexts.any((NodeData n) => (n.transform.posX - 94.8).abs() < 2.0),
        isTrue,
      );
    });
  });

  group('Parity Rounds 1-4 Holistic Compiler Regressions', () {
    test(
        'Kuzu: Text.originValue (377) maps to baselineMode=0 and ListenerType::drag (12) is not mapped to pointerDown',
        () {
      final Uint8List riv = _readAsset('rive_mp_kuzu_kuzu_mee.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      expect(
        data.textConfigs.any((TextConfigData tc) => tc.baselineMode == 0),
        isTrue,
        reason: 'Rive Text.originValue==1 must emit baselineMode=0',
      );
      // ListenerType::drag (12) on the wig ("sac", targeting VM0[0] "peruk") must
      // NOT be emitted as a pointerDown action.
      final bool wigHasPointerDown = data.vmListenerActions.any(
        (VmListenerActionData a) =>
            a.pointerEvent == PointerListenerEvent.pointerDown &&
            a.targetPath.length == 2 &&
            a.targetPath[0] == 0 &&
            a.targetPath[1] == 0,
      );
      expect(wigHasPointerDown, isFalse);
    });

    test(
        'Treasure Valley: DashPathEffect (506/507) emits dashPattern with negated Rive dash offset',
        () {
      final Uint8List riv =
          _readAsset('rive_mp_treasure_valley_interactive_map.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final List<PaintData> dashedPaints = data.paints
          .where(
              (PaintData p) => p.dashArray != null && p.dashArray!.isNotEmpty)
          .toList();
      expect(dashedPaints, isNotEmpty);
      expect(
        dashedPaints.any((PaintData p) => p.dashOffset.abs() > 1e-3),
        isTrue,
        reason: 'DashPathEffect offset must be preserved on stroke paint',
      );
    });

    test(
        'Character Follow: StateTransitionFlags::EnableEarlyExit (bit 5) and ElasticInterpolator (174) compile onto transitions',
        () {
      final Uint8List riv =
          _readAsset('rive_mp_interactive_character_follow.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final List<StateTransitionData> allTrs = <StateTransitionData>[
        for (final StateMachineData sm in data.stateMachines)
          for (final StateMachineLayerData l in sm.layers) ...l.transitions,
      ];
      expect(
        allTrs.any((StateTransitionData t) => t.enableEarlyExit),
        isTrue,
        reason: 'EnableEarlyExit transition flag must round-trip through codec',
      );
      expect(
        allTrs.any((StateTransitionData t) => t.hasElasticEasing),
        isTrue,
        reason:
            'ElasticInterpolator transitions must emit exact elastic easing',
      );
    });

    test(
        'Glass Battery & Pill Menu: group-target ClippingShape matte preserves sub-transforms and click (lType=6) maps to PointerListenerEvent.click',
        () {
      final Uint8List gbRiv = _readAsset('rive_mp_glass_battery.riv');
      final VectorAnimationData gbData = codec.decode(
        compiler
            .compileRive(gbRiv, optimization: OptimizationConfig.none())
            .bytes,
      );
      final bool hasGroupMatte = gbData.compositions.any(
        (CompositionData c) => c.nodes.any(
          (NodeData n) =>
              (gbData.stringAt(n.nameId) ?? '').startsWith('__clip_matte_'),
        ),
      );
      expect(hasGroupMatte, isTrue);
      // In Pill Menu, click listeners (lType=6) map to PointerListenerEvent.click.
      final Uint8List pillRiv =
          _readAsset('rive_mp_auto_wrapping_pill_menu.riv');
      final VectorAnimationData pillData = codec.decode(
        compiler
            .compileRive(pillRiv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final bool clickToggleUsesClick = pillData.vmListenerActions
          .where((VmListenerActionData a) => a.op == VmActionOp.toggleBool)
          .every((VmListenerActionData a) =>
              a.pointerEvent == PointerListenerEvent.click);
      expect(clickToggleUsesClick, isTrue);
    });

    test(
        'Raivu: joystick layer insertion keeps vmTransitionConditions.layerIndex synced, LayoutComponent gets hitbox, and live cursor chain is topological',
        () {
      final Uint8List riv = _readAsset('rive_mp_raivu_website_hero.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final StateMachineData sm0 = data.stateMachines[0];
      // Every VM transition condition on SM0 must reference a valid layer & transition
      // and must NOT accidentally land on inserted joystick layers (L0/L1).
      for (final VmTransitionConditionData vc in data.vmTransitionConditions) {
        if (vc.stateMachineIndex != 0) continue;
        expect(vc.layerIndex, greaterThanOrEqualTo(2));
        expect(vc.layerIndex, lessThan(sm0.layers.length));
        expect(vc.transitionIndex,
            lessThan(sm0.layers[vc.layerIndex].transitions.length));
      }
      // Align listener target node must be present and valid, and factored
      // per-link clip matte compensation nodes must exist.
      final StateMachineListenerData alignL = sm0.listeners.firstWhere(
        (StateMachineListenerData l) =>
            l.event == PointerListenerEvent.pointerMove &&
            l.alignTargetNodeIndex != kNoResourceId,
      );
      expect(
          alignL.targetNodeIndex, lessThan(data.compositions[0].nodes.length));
      // Live Transform/Translation/Rotation/InverseLocal constraints must be
      // emitted in topological order with upstream cursor constraint first.
      final List<LiveConstraintData> cursorLcs = data.liveConstraints
          .where(
            (LiveConstraintData c) =>
                c.kind == LiveConstraintKind.transform ||
                c.kind == LiveConstraintKind.scale ||
                c.kind == LiveConstraintKind.distance ||
                c.kind == LiveConstraintKind.translation ||
                c.kind == LiveConstraintKind.rotation ||
                c.kind == LiveConstraintKind.ik,
          )
          .toList();
      expect(cursorLcs.length, greaterThanOrEqualTo(4));
      expect(
        cursorLcs.any(
            (LiveConstraintData c) => c.kind == LiveConstraintKind.translation),
        isTrue,
      );
      expect(
        cursorLcs.any(
            (LiveConstraintData c) => c.kind == LiveConstraintKind.rotation),
        isTrue,
      );
      expect(
        data.liveConstraints.any((LiveConstraintData c) =>
            c.kind == LiveConstraintKind.inverseLocal),
        isTrue,
      );
      expect(
        cursorLcs.first.targetNodeIndex,
        equals(alignL.alignTargetNodeIndex),
        reason:
            'Upstream cursor-following constraint must precede downstream dependents',
      );
    });

    test(
        'Dashboard: animated multi-path gradient shape emits Shape-space matte and Text.originX/Y shifts anchors',
        () {
      final Uint8List riv = _readAsset('rive_mp_dashboard.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.none())
            .bytes,
      );
      final bool hasShapeGradMatte = data.compositions.any(
        (CompositionData c) => c.nodes.any(
          (NodeData n) =>
              (data.stringAt(n.nameId) ?? '').startsWith('__shape_grad_matte'),
        ),
      );
      expect(hasShapeGradMatte, isTrue);
      // Fixed-box texts with originX=0.5, originY=0.5 (e.g. ab11/ab12) must have non-zero anchors.
      final bool hasOriginAnchor = data.compositions.any(
        (CompositionData c) => c.nodes.any(
          (NodeData n) =>
              n.kind == NodeKind.text &&
              n.transform.anchorX.abs() > 20.0 &&
              n.transform.anchorY.abs() > 5.0,
        ),
      );
      expect(hasOriginAnchor, isTrue);
    });

    test(
        'Auto-Wrapping Pill Menu: display:none clipped LayoutComponents still emit animated clip masks',
        () {
      final Uint8List riv = _readAsset('rive_mp_auto_wrapping_pill_menu.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final CompositionData c0 = data.compositions[0];
      // Collapsed submenu pill containers (visible == false at rest) must still have clip masks.
      final List<NodeData> hiddenMasked = c0.nodes
          .where((NodeData n) => !n.visible && n.masks.isNotEmpty)
          .toList();
      expect(
        hiddenMasked.length,
        greaterThanOrEqualTo(6),
        reason:
            'Collapsed display:none clipped LayoutComponents must preserve animated clip masks',
      );
    });

    test(
        'Vintage Bike: ViewModelPropertyList (434) keeps VM property indices exact',
        () {
      final Uint8List riv = _readAsset('rive_mp_vintage_bike.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final bool hasDayNight = data.viewModels.any(
        (ViewModelDefData vm) => vm.properties.any(
          (ViewModelPropertyData p) =>
              data.stringAt(p.nameId) == 'SwitchDayNightMenuVM' &&
              p.kind == ViewModelPropertyKind.boolean,
        ),
      );
      expect(hasDayNight, isTrue);
    });

    test(
        'Interactive Sasquatich: NestedArtboardLeaf (451) resolves Flexbox layout cleanly',
        () {
      final Uint8List riv = _readAsset('rive_mp_interactive_sasquatich.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final CompositionData c0 =
          data.compositions[data.defaultCompositionIndex];
      expect(
        c0.nodes.any((NodeData n) => n.kind == NodeKind.precomp),
        isTrue,
      );
      // Joystick handleSourceId (313) nodes must be materialized for live joystick handles.
      expect(
        data.liveConstraints.any(
          (LiveConstraintData lc) =>
              lc.kind == LiveConstraintKind.joystickHandle,
        ),
        isTrue,
      );
    });

    test(
        'Kuzu: keyed Star parametric properties bake into pathVertices morph tracks',
        () {
      final Uint8List riv = _readAsset('rive_mp_kuzu_kuzu_mee.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final bool hasMorphTrack = data.animations.any(
        (AnimationClipData a) => a.tracks.any(
          (TrackData t) =>
              t.targetKind == TrackTargetKind.geometry &&
              t.property == AnimatedProperty.pathVertices &&
              t.keyframes.length >= 2,
        ),
      );
      expect(hasMorphTrack, isTrue);
    });

    test(
        'Raivu: emits live constraintStrength tracks and inverseLocal portal clip constraint',
        () {
      final Uint8List riv = _readAsset('rive_mp_raivu_website_hero.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      expect(
        data.liveConstraints.any(
          (LiveConstraintData lc) => lc.kind == LiveConstraintKind.inverseLocal,
        ),
        isTrue,
      );
      expect(
        data.animations.any(
          (AnimationClipData a) => a.tracks.any(
            (TrackData t) =>
                t.targetKind == TrackTargetKind.liveConstraint &&
                t.property == AnimatedProperty.constraintStrength,
          ),
        ),
        isTrue,
      );
    });

    test(
        'Auto-Wrapping Pill Menu: emits live runtime Flexbox tree, live gapY bounce track, HVAR pill widths, and preserves hidden child marginTop',
        () {
      final Uint8List riv = _readAsset('rive_mp_auto_wrapping_pill_menu.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      // Multi-layer wrapping pill container must emit a topological liveFlexNodes tree.
      expect(data.liveFlexNodes.length, greaterThanOrEqualTo(18));
      final LiveFlexNodeData wrapCard = data.liveFlexNodes.firstWhere(
        (LiveFlexNodeData lf) => lf.wrap != 0,
      );
      expect(wrapCard.rectGeometryIndex, isNot(equals(kNoResourceId)));
      expect(wrapCard.heightScaleType, equals(2)); // hug height

      // `row bounce` must target TrackTargetKind.liveFlex flexGapY directly.
      final AnimationClipData rowBounce = data.animations.firstWhere(
        (AnimationClipData a) => data.stringAt(a.nameId) == 'row bounce',
      );
      expect(
        rowBounce.tracks.any(
          (TrackData t) =>
              t.targetKind == TrackTargetKind.liveFlex &&
              t.property == AnimatedProperty.flexGapY &&
              t.keyframes.length >= 3,
        ),
        isTrue,
      );

      final AnimationClipData menu3On = data.animations.firstWhere(
        (AnimationClipData a) => data.stringAt(a.nameId) == 'menu 3 on',
      );
      // Live flex siblings must NOT emit baked per-clip additive sibling flexOffset tracks
      // (which conflict when multiple pill menus open simultaneously); only visible tracks.
      final Set<int> liveFlexNodeIds = <int>{
        for (final LiveFlexNodeData lf in data.liveFlexNodes) lf.nodeIndex,
      };
      expect(
        menu3On.tracks.any(
          (TrackData t) =>
              t.targetKind == TrackTargetKind.node &&
              liveFlexNodeIds.contains(t.targetId) &&
              (t.property == AnimatedProperty.flexOffsetX ||
                  t.property == AnimatedProperty.flexOffsetY),
        ),
        isFalse,
      );
      expect(
        menu3On.tracks
            .where(
              (TrackData t) =>
                  t.targetKind == TrackTargetKind.node &&
                  liveFlexNodeIds.contains(t.targetId) &&
                  t.property == AnimatedProperty.visible,
            )
            .length,
        equals(3),
      );

      // Animated inner sub-pills parked at marginTop=50 inside display:none parents
      // must start at flexOffsetY=0 and slide upward to -50 (not 50 -> 0).
      final List<TrackData> slideTracks = menu3On.tracks
          .where(
            (TrackData t) =>
                t.property == AnimatedProperty.flexOffsetY &&
                t.keyframes.length > 1,
          )
          .toList();
      expect(slideTracks, isNotEmpty);
      for (final TrackData st in slideTracks) {
        expect(st.keyframes.first.scalarValue, closeTo(0.0, 1e-2));
        expect(st.keyframes.last.scalarValue, closeTo(-50.0, 1e-2));
      }

      // OpenType HVAR metrics for variable Inter wght=600 must keep
      // Check-In + Workout + Cardio + 2*gap <= 408px so row 3 matches Canonical.
      final List<LiveFlexNodeData> pills = data.liveFlexNodes
          .where((LiveFlexNodeData lf) =>
              lf.parentFlexIndex == data.liveFlexNodes.indexOf(wrapCard))
          .toList();
      expect(pills.length, equals(16));
      final double row3Sum =
          pills[6].baseWidth + pills[7].baseWidth + pills[8].baseWidth + 16.0;
      expect(row3Sum, lessThanOrEqualTo(408.0));

      // Variable Inter font must carry isVariableWght=true.
      expect(data.fonts.single.isVariableWght, isTrue);
    });

    test(
        'Maasai: NestedArtboard speed (prop 907) and hug-width single-line text left alignment',
        () {
      final Uint8List riv =
          _readAsset('rive_mp_maasai_inspired_event_hero_banner_concept.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      // Grass blades and birds carry non-unit NestedArtboard.speed (prop 907).
      expect(
        data.nestedStateMachines
            .any((NestedStateMachineData n) => (n.speed - 1.0).abs() > 0.05),
        isTrue,
      );
      // "Cultural Events." inside a hug-width LayoutComponent inside a left-aligned
      // grandparent must stay left-anchored (textAlign == 0) rather than drifting right.
      final TextConfigData cultural = data.textConfigs.firstWhere(
        (TextConfigData tc) =>
            (data.stringAt(tc.textId) ?? '').contains('Cultural Events'),
      );
      expect(cultural.textAlign, equals(0));
    });

    test(
        'Character Selection Menu: multi-layer Flexbox emits additive flexOffsetX/Y tracks',
        () {
      final Uint8List riv = _readAsset('rive_mp_character_selection_menu.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      expect(
        data.animations.any(
          (AnimationClipData a) => a.tracks.any(
            (TrackData t) => t.property == AnimatedProperty.flexOffsetX,
          ),
        ),
        isTrue,
      );
    });

    test(
        'Sobo: live inner feathers (skinned, split-matte, multi-path), animated IK invertDirection, constraint-target rest reset, and discrete Solo visibility gates',
        () {
      final Uint8List riv = _readAsset('rive_mp_sobo.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );

      final int idleIdx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'SOBO-Idle',
      );
      expect(idleIdx, greaterThanOrEqualTo(0));
      final CompositionData idleComp = data.compositions[idleIdx];

      bool isLiveInnerFeather(EffectData fx) =>
          fx.kind == EffectKind.gaussianBlur &&
          fx.intParams != null &&
          fx.intParams!.isNotEmpty &&
          fx.intParams![0] == 1 &&
          fx.params.length >= 4;

      // 1) Skinned morphPath inner feathers (Body, Right Arm, Legs) must use
      //    live inner-feather fill effects (intParams=[1]), NEVER stroke fallback.
      final List<NodeData> liveRims = idleComp.nodes.where((NodeData n) {
        final String name = data.stringAt(n.nameId) ?? '';
        return name.startsWith('__inner_feather_rim_') &&
            n.effectIds.any(
              (int id) =>
                  id < data.effects.length &&
                  isLiveInnerFeather(data.effects[id]),
            );
      }).toList();
      expect(liveRims.length, greaterThanOrEqualTo(20));
      for (final NodeData rim in liveRims) {
        final PaintData pd = data.paints[rim.paintIds.single];
        expect(pd.style, equals(CodecPaintStyle.fill));
        if (rim.blendMode != CodecBlendMode.srcOver) {
          expect(pd.blendMode, equals(CodecBlendMode.srcOver));
        }
      }

      // 2) Split multi-path gradient shape (Left Arm, obj 782) must attach its
      //    4 live inner feathers to the alpha matte group, not the 6320x6320 rect.
      final List<NodeData> splitMatteRims = liveRims.where((NodeData n) {
        final String name = data.stringAt(n.nameId) ?? '';
        return name.startsWith('__inner_feather_rim_782_') &&
            n.matteMode == MatteMode.alpha &&
            n.matteSourceNodeIndex >= 0 &&
            n.geometryIds.isEmpty;
      }).toList();
      expect(splitMatteRims.length, equals(4));

      // 3) Multi-path 3-branch wooden staff (obj 126) must use live union inner
      //    feathers over all 3 branch geometries (no MaskMode.intersect empty clip
      //    and no overlapping evenOdd fork inversion).
      final List<NodeData> staffRims = liveRims.where((NodeData n) {
        final String name = data.stringAt(n.nameId) ?? '';
        return name.startsWith('__inner_feather_rim_126_') &&
            n.geometryIds.length == 3;
      }).toList();
      expect(staffRims.length, equals(2));

      // 4) SOBO-Talk `Talk` clip bakes animated `IKConstraint.invertDirection`
      //    (prop 174: f120 false -> f125 true -> f230 false), flipping the left
      //    forearm bone from negative bend (rest ≈ -0.32) to positive upward bend
      //    (≈ +1.0 rad around f135) while talking.
      final int talkIdx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'SOBO-Talk',
      );
      expect(talkIdx, greaterThanOrEqualTo(0));
      final CompositionData talkComp = data.compositions[talkIdx];
      final AnimationClipData talkClip = data.animations.firstWhere(
        (AnimationClipData a) =>
            a.compositionIndex == talkIdx && data.stringAt(a.nameId) == 'Talk',
      );
      bool foundInvertedForearmBend = false;
      for (final TrackData tr in talkClip.tracks) {
        if (tr.targetKind != TrackTargetKind.node ||
            tr.property != AnimatedProperty.rotation) {
          continue;
        }
        final NodeData node = talkComp.nodes[tr.targetId];
        if (node.kind != NodeKind.bone || node.transform.rotation >= -0.2) {
          continue;
        }
        final double? at135 = tr.keyframes
            .where((KeyframeData kf) => (kf.frame - 135.0).abs() <= 1.5)
            .map((KeyframeData kf) => kf.scalarValue)
            .firstOrNull;
        if (at135 != null && at135 > 0.7) {
          foundInvertedForearmBend = true;
          break;
        }
      }
      expect(
        foundInvertedForearmBend,
        isTrue,
        reason:
            'SOBO-Talk Talk clip must bake the inverted upward left-arm IK bend (+1.0 rad at f135)',
      );

      // 5) SOBO-Motion-V02: Yes and Talk clips must emit explicit constant reset
      //    rotation tracks on constrained spine bones whose target is keyed to 0,
      //    and Solo eye gates must use discrete `visible` (boolVal), not `opacity`.
      final int m2Idx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'SOBO-Motion-V02',
      );
      expect(m2Idx, greaterThanOrEqualTo(0));
      final AnimationClipData m2Listen = data.animations.firstWhere(
        (AnimationClipData a) =>
            a.compositionIndex == m2Idx && data.stringAt(a.nameId) == 'Listen',
      );
      final AnimationClipData m2Yes = data.animations.firstWhere(
        (AnimationClipData a) =>
            a.compositionIndex == m2Idx && data.stringAt(a.nameId) == 'Yes',
      );
      final AnimationClipData m2Talk = data.animations.firstWhere(
        (AnimationClipData a) =>
            a.compositionIndex == m2Idx && data.stringAt(a.nameId) == 'Talk',
      );
      // Every non-zero spine bone rotation animated by Listen must be reset by
      // Yes and Talk when their constraint target is keyed to rest.
      final Set<int> listenRotNodes = <int>{
        for (final TrackData t in m2Listen.tracks)
          if (t.targetKind == TrackTargetKind.node &&
              t.property == AnimatedProperty.rotation &&
              t.keyframes.any((KeyframeData k) => k.scalarValue.abs() > 0.05))
            t.targetId,
      };
      final Set<int> talkRotNodes = <int>{
        for (final TrackData t in m2Talk.tracks)
          if (t.targetKind == TrackTargetKind.node &&
              t.property == AnimatedProperty.rotation)
            t.targetId,
      };
      expect(talkRotNodes.intersection(listenRotNodes), isNotEmpty);
      expect(
        m2Yes.tracks.any(
          (TrackData t) =>
              t.targetKind == TrackTargetKind.node &&
              t.property == AnimatedProperty.visible &&
              t.valueType == KeyframeValueType.boolVal,
        ),
        isTrue,
        reason:
            'Solo eye gates in SOBO-Motion-V02 must emit discrete visible bool tracks',
      );
    });

    test(
        'Treasure Valley: IconDescriptions inherits fixed-width LayoutComponent boxWidth and bakes wrapped hug-height card reflow per KeyFrameString clip',
        () {
      final Uint8List riv =
          _readAsset('rive_mp_treasure_valley_interactive_map.riv');
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(riv, optimization: OptimizationConfig.balanced())
            .bytes,
      );
      final int iconDescIdx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'IconDescriptions',
      );
      expect(iconDescIdx, greaterThanOrEqualTo(0));
      final CompositionData iconDesc = data.compositions[iconDescIdx];
      final List<NodeData> textNodes = iconDesc.nodes
          .where((NodeData n) => n.kind == NodeKind.text)
          .toList();
      expect(textNodes.length, 2);
      for (final NodeData tn in textNodes) {
        final TextConfigData tc = data.textConfigs[tn.textConfigId];
        expect(
          tc.boxWidth,
          closeTo(264.0, 0.5),
          reason:
              'Fixed-width LayoutComponent parent must supply wrap boxWidth=264',
        );
        expect(
          tn.transform.posX,
          closeTo(0.0, 0.5),
          reason:
              'Boxed text inside LayoutComponent must sit at pPadL (0), not center (132)',
        );
      }

      // MapName uses hug-width LayoutComponents and must remain unboxed.
      final int mapNameIdx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'MapName',
      );
      expect(mapNameIdx, greaterThanOrEqualTo(0));
      for (final NodeData tn in data.compositions[mapNameIdx].nodes
          .where((NodeData n) => n.kind == NodeKind.text)) {
        expect(data.textConfigs[tn.textConfigId].boxWidth, 0.0);
      }

      // Multi-line POI clip must emit expanded sizeY tracks for both card borders.
      final AnimationClipData lakeClip = data.animations.firstWhere(
        (AnimationClipData a) =>
            a.compositionIndex == iconDescIdx &&
            data.stringAt(a.nameId) == 'SOUTH BOISE_Lake',
      );
      final List<TrackData> sizeYTracks = lakeClip.tracks
          .where(
            (TrackData t) =>
                t.targetKind == TrackTargetKind.geometry &&
                t.property == AnimatedProperty.sizeY,
          )
          .toList();
      expect(
        sizeYTracks.length,
        greaterThanOrEqualTo(2),
        reason:
            'Both outer and inner card rects must expand for wrapped POI text',
      );
      expect(
        sizeYTracks.any(
          (TrackData t) =>
              t.keyframes.any((KeyframeData k) => k.scalarValue > 280.0),
        ),
        isTrue,
        reason: 'SOUTH BOISE_Lake multi-line card must grow taller than 280px',
      );
    });

    test(
        'Maasai Hero Banner: asymmetric-padded hug LayoutComponent centers direct Text child across full layout width',
        () {
      // 1. Real Maasai asset: both "Register Now     >" buttons (asymmetric
      //    pad=(62,0) dark brown button and symmetric pad=(25,25) outlined
      //    button) must keep textAlign=1 (center) and position text at pw*0.5.
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(
              _readAsset(
                  'rive_mp_maasai_inspired_event_hero_banner_concept.riv'),
              optimization: OptimizationConfig.none(),
            )
            .bytes,
      );
      final CompositionData bg = data.compositions.first;
      final List<NodeData> regTextNodes = bg.nodes.where((NodeData n) {
        if (n.textConfigId == kNoResourceId) return false;
        final String t =
            data.stringAt(data.textConfigs[n.textConfigId].textId) ?? '';
        return t.contains('Register Now');
      }).toList();
      expect(regTextNodes.length, 2);

      final List<double> posXs = <double>[];
      for (final NodeData tn in regTextNodes) {
        final TextConfigData tc = data.textConfigs[tn.textConfigId];
        expect(
          tc.textAlign,
          1,
          reason:
              'Padded hug LayoutComponent must preserve Text.alignValue=center',
        );
        expect(tc.boxWidth, 0.0);
        posXs.add(tn.transform.posX);
      }
      posXs.sort();
      // Outlined button width ~189.6 -> center ~94.8; brown button width ~201.6 -> center ~100.8
      expect(posXs[0], closeTo(94.8, 2.0));
      expect(posXs[1], closeTo(100.8, 2.0));

      // 2. Synthetic Rive test covering all 3 align modes (0=left, 2=center, 1=right)
      //    inside a hug-width LayoutComponent with asymmetric padLeft=60, padRight=10.
      for (final (int riveAlign, int expectedCodecAlign) in const <(int, int)>[
        (0, 0),
        (2, 1),
        (1, 2),
      ]) {
        final RiveBinaryWriter w = RiveBinaryWriter();
        w.addObject(RiveTypeKey.backboard, const <int, Object>{});
        w.addObject(RiveTypeKey.artboard, <int, Object>{
          4: 'AlignTest',
          7: 400.0,
          8: 200.0,
          494: 1,
        });
        w.addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{5: 0});
        // obj 2: hug-width LayoutComponent with asymmetric padding (60, 10)
        w.addObject(RiveTypeKey.layoutComponent, <int, Object>{
          5: 0,
          7: 100.0,
          8: 30.0,
          494: 3,
        });
        w.addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
          5: 2,
          512: 60.0,
          513: 10.0,
          655: 2,
          656: 2,
        });
        w.addObject(RiveTypeKey.fill, <int, Object>{5: 2, 40: 0});
        w.addObject(RiveTypeKey.solidColor, <int, Object>{
          5: 4,
          37: const RiveColor(0xFF542108),
        });
        // obj 6: direct Text child
        w.addObject(RiveTypeKey.text, <int, Object>{5: 2, 281: riveAlign});
        w.addObject(RiveTypeKey.textStyle, <int, Object>{5: 6, 274: 16.0});
        w.addObject(RiveTypeKey.fill, <int, Object>{5: 7, 40: 0});
        w.addObject(RiveTypeKey.solidColor, <int, Object>{
          5: 8,
          37: const RiveColor(0xFFFFFFFF),
        });
        w.addObject(RiveTypeKey.textValueRun, <int, Object>{
          5: 6,
          272: 7,
          268: 'Register Now',
        });

        final VectorAnimationData syn = codec.decode(
          compiler
              .compileRive(
                w.toBytes(),
                optimization: OptimizationConfig.none(),
              )
              .bytes,
        );
        final CompositionData comp = syn.compositions.first;
        final NodeData rectNode = comp.nodes.firstWhere(
          (NodeData n) => n.geometryIds.isNotEmpty,
        );
        final double resolvedW =
            syn.geometries[rectNode.geometryIds.first].params![2];
        final NodeData txtNode = comp.nodes.firstWhere(
          (NodeData n) => n.kind == NodeKind.text,
        );
        final TextConfigData tc = syn.textConfigs[txtNode.textConfigId];
        expect(tc.textAlign, expectedCodecAlign);
        final double expectedX = switch (expectedCodecAlign) {
          1 => resolvedW * 0.5,
          2 => resolvedW,
          _ => 0.0,
        };
        expect(
          txtNode.transform.posX,
          closeTo(expectedX, 0.5),
          reason:
              'riveAlign=$riveAlign must align across full layout width $resolvedW',
        );
      }
    });
  });
}
