// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

void main() {
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  group('Codec StateTransitionData cubic easing round-trip', () {
    test('round-trips linear and cubic transition easing flags cleanly', () {
      final VectorAnimationData data = VectorAnimationData(
        flags: 0,
        width: 100,
        height: 100,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        strings: const <String>['main', 'sm', 'layer', 's0', 's1', 'trig'],
        geometries: const <GeometryData>[],
        paints: const <PaintData>[],
        effects: const <EffectData>[],
        images: const <ImageAssetData>[],
        shaders: const <ShaderData>[],
        textConfigs: const <TextConfigData>[],
        compositions: const <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 100,
            height: 100,
            nodes: <NodeData>[],
          ),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
            nameId: 3,
            compositionIndex: 0,
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[],
          ),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 1,
            compositionIndex: 0,
            inputs: <StateMachineInputData>[
              StateMachineInputData(
                nameId: 5,
                kind: StateMachineInputKind.trigger,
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
                      kind: StateKind.animation, nameId: 4, animationIndex: 0),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(
                    fromStateIndex: 0,
                    toStateIndex: 1,
                    durationSeconds: 0.0,
                    hasExitTime: false,
                  ),
                  StateTransitionData(
                    fromStateIndex: 1,
                    toStateIndex: 2,
                    durationSeconds: 0.5,
                    hasExitTime: true,
                    exitTimeNormalized: 0.75,
                    hasCubicEasing: true,
                    easingX1: 0.25,
                    easingY1: 0.1,
                    easingX2: 0.25,
                    easingY2: 1.0,
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final Uint8List bytes = codec.encode(data);
      final VectorAnimationData decoded = codec.decode(bytes);
      final List<StateTransitionData> trs =
          decoded.stateMachines.single.layers.single.transitions;
      expect(trs, hasLength(2));
      expect(trs[0].hasExitTime, isFalse);
      expect(trs[0].hasCubicEasing, isFalse);
      expect(trs[1].hasExitTime, isTrue);
      expect(trs[1].exitTimeNormalized, closeTo(0.75, 1e-5));
      expect(trs[1].hasCubicEasing, isTrue);
      expect(trs[1].easingX1, closeTo(0.25, 1e-5));
      expect(trs[1].easingY1, closeTo(0.1, 1e-5));
      expect(trs[1].easingX2, closeTo(0.25, 1e-5));
      expect(trs[1].easingY2, closeTo(1.0, 1e-5));
    });
  });

  group('Lottie outer-paint subgroup baking', () {
    test(
        'bakes transformed static sh subgroup into morphPath for outer stroke/gradient',
        () {
      final Map<String, Object?> lottieJson = <String, Object?>{
        'v': '5.7.4',
        'fr': 60,
        'ip': 0,
        'op': 60,
        'w': 200,
        'h': 200,
        'layers': <Object?>[
          <String, Object?>{
            'ty': 4,
            'ind': 1,
            'nm': 'coin',
            'ip': 0,
            'op': 60,
            'st': 0,
            'ks': <String, Object?>{
              'o': <String, Object?>{'a': 0, 'k': 100},
              'r': <String, Object?>{'a': 0, 'k': 0},
              'p': <String, Object?>{
                'a': 0,
                'k': <num>[100, 100, 0]
              },
              'a': <String, Object?>{
                'a': 0,
                'k': <num>[0, 0, 0]
              },
              's': <String, Object?>{
                'a': 0,
                'k': <num>[100, 100, 100]
              },
            },
            'shapes': <Object?>[
              <String, Object?>{
                'ty': 'gr',
                'nm': 'outer',
                'it': <Object?>[
                  <String, Object?>{
                    'ty': 'gr',
                    'nm': 'inner',
                    'it': <Object?>[
                      <String, Object?>{
                        'ty': 'sh',
                        'ks': <String, Object?>{
                          'a': 0,
                          'k': <String, Object?>{
                            'c': true,
                            'v': <Object?>[
                              <num>[-40, -40],
                              <num>[40, -40],
                              <num>[40, 40],
                              <num>[-40, 40],
                            ],
                            'i': <Object?>[
                              <num>[0, 0],
                              <num>[0, 0],
                              <num>[0, 0],
                              <num>[0, 0],
                            ],
                            'o': <Object?>[
                              <num>[0, 0],
                              <num>[0, 0],
                              <num>[0, 0],
                              <num>[0, 0],
                            ],
                          },
                        },
                      },
                      <String, Object?>{
                        'ty': 'tr',
                        'p': <String, Object?>{
                          'a': 0,
                          'k': <num>[0, 0]
                        },
                        'a': <String, Object?>{
                          'a': 0,
                          'k': <num>[0, 0]
                        },
                        's': <String, Object?>{
                          'a': 1,
                          'k': <Object?>[
                            <String, Object?>{
                              't': 0,
                              's': <num>[100, 100],
                            },
                            <String, Object?>{
                              't': 60,
                              's': <num>[0, 100],
                            },
                          ],
                        },
                        'r': <String, Object?>{'a': 0, 'k': 0},
                        'o': <String, Object?>{'a': 0, 'k': 100},
                      },
                    ],
                  },
                  <String, Object?>{
                    'ty': 'st',
                    'c': <String, Object?>{
                      'a': 0,
                      'k': <num>[0.2, 0.1, 0.0, 1.0]
                    },
                    'o': <String, Object?>{'a': 0, 'k': 100},
                    'w': <String, Object?>{'a': 0, 'k': 10},
                  },
                  <String, Object?>{
                    'ty': 'tr',
                    'p': <String, Object?>{
                      'a': 0,
                      'k': <num>[0, 0]
                    },
                    'a': <String, Object?>{
                      'a': 0,
                      'k': <num>[0, 0]
                    },
                    's': <String, Object?>{
                      'a': 0,
                      'k': <num>[100, 100]
                    },
                    'r': <String, Object?>{'a': 0, 'k': 0},
                    'o': <String, Object?>{'a': 0, 'k': 100},
                  },
                ],
              },
            ],
          },
        ],
      };

      final Uint8List bytes =
          Uint8List.fromList(utf8.encode(jsonEncode(lottieJson)));
      final CompilationResult out = compiler.compileBytes(
        bytes,
        format: InputAnimationFormat.lottieJson,
      );
      final VectorAnimationData data = codec.decode(out.bytes);
      expect(
        data.geometries
            .any((GeometryData g) => g.kind == GeometryKind.morphPath),
        isTrue,
        reason:
            'Inner scaled sh with outer stroke should bake into morphPath in outer space',
      );
      expect(
        data.animations.first.tracks.any(
          (TrackData t) => t.property == AnimatedProperty.pathVertices,
        ),
        isTrue,
      );
    });
  });

  group('Rive compiler SM & rigging regressions', () {
    final Directory exAssets =
        Directory('../vector_animations/examples/gallery/assets');

    test(
        'parses cubic transition easing & animated GradientStops on rive_url_event_button',
        () {
      final File f = File('${exAssets.path}/rive_url_event_button.riv');
      if (!f.existsSync()) return;
      final CompilationResult out = compiler.compileBytes(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(out.bytes);
      final List<StateTransitionData> trs =
          data.stateMachines.single.layers.single.transitions;
      expect(
        trs.any((StateTransitionData tr) => tr.hasCubicEasing),
        isTrue,
        reason:
            'press -> base transition should preserve Rive CubicInterpolator',
      );
      expect(
        data.animations.any(
          (AnimationClipData a) => a.tracks.any(
            (TrackData t) => t.property == AnimatedProperty.gradientStops,
          ),
        ),
        isTrue,
      );
    });

    test(
        'parses BlendAnimation IDs & BlendStateTransition exitTime on rive_liquid_download',
        () {
      final File f = File('${exAssets.path}/rive_liquid_download.riv');
      if (!f.existsSync()) return;
      final CompilationResult out = compiler.compileBytes(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(out.bytes);
      final StateMachineLayerData layer =
          data.stateMachines.single.layers.single;
      final StateData blend = layer.states.firstWhere(
        (StateData s) => s.kind == StateKind.blendDirect,
      );
      expect(blend.blendChildren, isNotEmpty);
      expect(
        blend.blendChildren
            .map((Blend1DChildData c) => c.animationIndex)
            .toSet()
            .length,
        greaterThan(1),
        reason:
            'BlendAnimation children should resolve distinct animationId (165) targets',
      );
    });

    test('emits animated clip-space inverse affine track for rive_rocket', () {
      final File f = File('${exAssets.path}/rive_rocket.riv');
      if (!f.existsSync()) return;
      final CompilationResult out = compiler.compileBytes(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(out.bytes);
      final AnimationClipData press = data.animations.firstWhere(
        (AnimationClipData a) => data.stringAt(a.nameId) == 'Press',
      );
      expect(
        press.tracks
            .any((TrackData t) => t.property == AnimatedProperty.affineMatrix),
        isTrue,
        reason:
            'Moving parent of clipped shape should emit inverse clip-space affine track',
      );
    });

    test(
        'propagates animated boneLength onto child bone positionX on rive_bone_length_skills',
        () {
      final File f = File('${exAssets.path}/rive_bone_length_skills.riv');
      if (!f.existsSync()) return;
      final CompilationResult out = compiler.compileBytes(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(out.bytes);
      expect(data.stateMachines.length, greaterThanOrEqualTo(2));
      expect(
        data.animations.any(
          (AnimationClipData a) => a.tracks.any(
            (TrackData t) => t.property == AnimatedProperty.boneLength,
          ),
        ),
        isTrue,
      );
    });

    test('bakes keyframed joystick layers on rive_joystick_coyote', () {
      final File f = File('${exAssets.path}/rive_joystick_coyote.riv');
      if (!f.existsSync()) return;
      final CompilationResult out = compiler.compileBytes(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(out.bytes);
      final StateMachineData sm = data.stateMachines.firstWhere(
        (StateMachineData s) => data.stringAt(s.nameId) == 'Coyote',
      );
      expect(
        sm.inputs.any((StateMachineInputData i) =>
            (data.stringAt(i.nameId) ?? '').endsWith('_x')),
        isTrue,
      );
    });

    test(
        'emits native skins and distinct Walk & WalkBack bone tracks for IK legs on rive_centaur',
        () {
      final File f = File('${exAssets.path}/rive_centaur.riv');
      if (!f.existsSync()) return;
      final CompilationResult out = compiler.compileBytes(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(out.bytes);
      expect(data.skins.length, greaterThanOrEqualTo(10));
      final AnimationClipData walk = data.animations.firstWhere(
        (AnimationClipData a) => data.stringAt(a.nameId) == 'Walk',
      );
      final AnimationClipData walkBack = data.animations.firstWhere(
        (AnimationClipData a) => data.stringAt(a.nameId) == 'WalkBack',
      );
      final Set<int> boneIds = <int>{
        for (final GeometrySkinData s in data.skins)
          for (final int b in s.tendonBoneNodeIndices)
            if (b != kNoResourceId && b > 0) b,
      };
      double maxBoneRotAmplitude(AnimationClipData clip) {
        double best = 0.0;
        for (final TrackData tr in clip.tracks) {
          if (tr.targetKind != TrackTargetKind.node ||
              !boneIds.contains(tr.targetId) ||
              tr.property != AnimatedProperty.rotation ||
              tr.keyframes.length < 2) {
            continue;
          }
          final double f0 = tr.keyframes.first.scalarValue;
          for (int i = 1; i < tr.keyframes.length; i++) {
            final double d = (tr.keyframes[i].scalarValue - f0).abs();
            if (d > best) best = d;
          }
        }
        return best;
      }

      // Striding IK leg bones must rotate substantially (> 0.4 rad)
      expect(maxBoneRotAmplitude(walk), greaterThan(0.4));
      expect(maxBoneRotAmplitude(walkBack), greaterThan(0.4));
      // Walk and WalkBack must produce distinct bone rotation trajectories
      double maxBetweenClips = 0.0;
      for (final TrackData wt in walk.tracks) {
        if (wt.targetKind != TrackTargetKind.node ||
            !boneIds.contains(wt.targetId) ||
            wt.property != AnimatedProperty.rotation ||
            wt.keyframes.length < 3) {
          continue;
        }
        final TrackData? bt = walkBack.tracks
            .where(
              (TrackData t) =>
                  t.targetKind == TrackTargetKind.node &&
                  t.targetId == wt.targetId &&
                  t.property == AnimatedProperty.rotation,
            )
            .firstOrNull;
        if (bt == null) continue;
        final int n = wt.keyframes.length < bt.keyframes.length
            ? wt.keyframes.length
            : bt.keyframes.length;
        for (int ki = 0; ki < n; ki++) {
          final double d =
              (wt.keyframes[ki].scalarValue - bt.keyframes[ki].scalarValue)
                  .abs();
          if (d > maxBetweenClips) maxBetweenClips = d;
        }
      }
      expect(maxBetweenClips, greaterThan(0.3));
    });

    test(
        'does not emit no-op skin morphs on opacity/root-scale layers in rive_skins_demo',
        () {
      final File f = File('${exAssets.path}/rive_skins_demo.riv');
      if (!f.existsSync()) return;
      final CompilationResult out = compiler.compileBytes(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(out.bytes);
      expect(data.skins.length, greaterThanOrEqualTo(20));
      for (final String nonRigClip in <String>[
        'Bouncing',
        'NoBouncing',
        'Skin_0',
        'Skin_1',
        'Skin_2',
        'Skin_3',
        'Skin_4',
      ]) {
        final AnimationClipData clip = data.animations.firstWhere(
          (AnimationClipData a) => data.stringAt(a.nameId) == nonRigClip,
        );
        expect(
          clip.tracks.where(
              (TrackData t) => t.property == AnimatedProperty.pathVertices),
          isEmpty,
          reason:
              '$nonRigClip only keys opacity/root scale and must not clobber Layer 0 Idle/Run morphs',
        );
      }
      final AnimationClipData idle = data.animations.firstWhere(
        (AnimationClipData a) => data.stringAt(a.nameId) == 'Idle',
      );
      final AnimationClipData run = data.animations.firstWhere(
        (AnimationClipData a) => data.stringAt(a.nameId) == 'Run',
      );
      expect(
        idle.tracks
            .where((TrackData t) => t.targetKind == TrackTargetKind.node)
            .length,
        greaterThan(10),
      );
      expect(
        run.tracks
            .where((TrackData t) => t.targetKind == TrackTargetKind.node)
            .length,
        greaterThan(10),
      );
    });

    test(
        'compiles deformable UV triangle mesh, out-of-band images, and ElasticInterpolator on rive_mesh_ball_elements',
        () {
      final File f = File('${exAssets.path}/rive_mesh_ball_elements.riv');
      if (!f.existsSync()) return;
      final CompilationResult out = compiler.compileBytes(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(out.bytes);
      expect(data.images.length, 1);
      expect(data.stringAt(data.images.first.nameId), 'Basketball');

      final NodeData imgNode = data.compositions.first.nodes.firstWhere(
        (NodeData n) => n.kind == NodeKind.image,
      );
      expect(data.stringAt(imgNode.nameId), 'Bubble.png');
      expect(imgNode.imageId, 0);
      expect(imgNode.geometryIds, hasLength(1));

      final GeometryData mesh = data.geometries[imgNode.geometryIds.single];
      expect(mesh.kind, GeometryKind.uvMesh);
      expect(mesh.coordinates!.length, 290 * 2);
      expect(mesh.params!.length, 290 * 2);
      expect(mesh.indices!.length, 529 * 3);

      // Native runtime LBS skinning drives the 290-vertex UV mesh via bones
      expect(data.skins, hasLength(1));
      expect(data.skins.single.geometryId, imgNode.geometryIds.single);
      expect(data.skins.single.baseCoords.length, 290 * 2);

      final AnimationClipData pressed = data.animations.firstWhere(
        (AnimationClipData a) => data.stringAt(a.nameId) == 'Pressed',
      );
      final int maxBoneKfs = pressed.tracks
          .where((TrackData t) => t.targetKind == TrackTargetKind.node)
          .fold<int>(
              0,
              (int m, TrackData t) =>
                  t.keyframes.length > m ? t.keyframes.length : m);
      expect(
        maxBoneKfs,
        greaterThan(10),
        reason:
            'ElasticInterpolator (tk=174) bounce must preserve non-linear bone oscillation keyframes',
      );

      final FlutterGpuCompilationResult gpu = compiler.compileBytesToFlutterGpu(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
      );
      final VgpuData vgpu = VgpuCodec.decode(gpu.bytes);
      expect(vgpu.morphVertCount, 290);
      expect(vgpu.skinVertCount, 290);
      expect(vgpu.skinGroups.length, 4);
      expect(vgpu.imageIndices.length, 529 * 3);
      bool foundMorphedImageDraw = false;
      for (int i = 0; i < vgpu.commandCount; i++) {
        final int off = i * kVgpuCommandStride;
        if (vgpu.commands[off] == VgpuCmdOp.drawImage &&
            vgpu.commands[off + 8] == 1) {
          foundMorphedImageDraw = true;
          expect(vgpu.commands[off + 2], 529 * 3);
        }
      }
      expect(foundMorphedImageDraw, isTrue);
    });

    test(
        'preserves DrawableAsset declared 500x500 dimensions on out-of-band image and decodes embedded PNG',
        () {
      final File oobFile = File('${exAssets.path}/rive_out_of_band_image.riv');
      if (oobFile.existsSync()) {
        final VectorAnimationData oobData = codec.decode(
          compiler
              .compileBytes(
                oobFile.readAsBytesSync(),
                format: InputAnimationFormat.rive,
              )
              .bytes,
        );
        final NodeData imgNode = oobData.compositions.first.nodes.firstWhere(
          (NodeData n) => n.kind == NodeKind.image,
        );
        expect(imgNode.imageWidth, 500.0);
        expect(imgNode.imageHeight, 500.0);
        expect(imgNode.transform.anchorX, closeTo(250.0, 0.1));
        expect(imgNode.transform.anchorY, closeTo(250.0, 0.1));
      }

      final File embFile = File('${exAssets.path}/rive_embedded_image.riv');
      if (embFile.existsSync()) {
        final VectorAnimationData embData = codec.decode(
          compiler
              .compileBytes(
                embFile.readAsBytesSync(),
                format: InputAnimationFormat.rive,
                goal: OptimizationGoal.none,
              )
              .bytes,
        );
        expect(embData.images, hasLength(1));
        expect(embData.images.single.format, CodecImageFormat.png);
        expect(embData.images.single.width, 500);
        expect(embData.images.single.height, 500);
        expect(embData.images.single.bytes.length, greaterThan(5000));
      }
    });

    test(
        'Rive Rewards (LayoutComponent, NSlicer, Feather, ViewModel SM) compiles all artboards',
        () {
      final File rewardsFile =
          File('${exAssets.path}/rive_joystick_rewards.riv');
      if (!rewardsFile.existsSync()) return;
      final VectorAnimationData data = codec.decode(
        compiler
            .compileBytes(
              rewardsFile.readAsBytesSync(),
              format: InputAnimationFormat.rive,
            )
            .bytes,
      );

      CompositionData compNamed(String name) => data.compositions.firstWhere(
            (CompositionData c) => data.stringAt(c.nameId) == name,
          );

      final CompositionData mainComp = compNamed('Main');
      final int mainPrecomps = mainComp.nodes
          .where((NodeData n) => n.kind == NodeKind.precomp)
          .length;
      expect(mainPrecomps, greaterThanOrEqualTo(5));

      final CompositionData chestComp = compNamed('Chest');
      final int chestShapes = chestComp.nodes
          .where((NodeData n) => n.kind == NodeKind.shape)
          .length;
      expect(chestShapes, greaterThan(40));
      final int chestIdx = data.compositions.indexOf(chestComp);
      final StateMachineData chestSm = data.stateMachines.firstWhere(
        (StateMachineData sm) => sm.compositionIndex == chestIdx,
      );
      final int chestSmIdx = data.stateMachines.indexOf(chestSm);
      final List<VmTransitionConditionData> chestVmConds = data
          .vmTransitionConditions
          .where((VmTransitionConditionData c) =>
              c.stateMachineIndex == chestSmIdx)
          .toList();
      expect(
        chestVmConds.any((VmTransitionConditionData c) =>
            c.kind == VmConditionKind.triggerFired),
        isTrue,
      );
      expect(
        chestVmConds.any((VmTransitionConditionData c) =>
            c.kind == VmConditionKind.enumCompare),
        isTrue,
      );

      final CompositionData buttonComp = compNamed('Button');
      expect(
        buttonComp.nodes.where((NodeData n) => n.kind == NodeKind.shape).length,
        greaterThanOrEqualTo(3),
        reason: 'Button NSlicer (508) children must emit visual shapes',
      );
      expect(
        buttonComp.nodes.any((NodeData n) => n.kind == NodeKind.text),
        isTrue,
        reason: 'Button Rive Text (134) must emit text node',
      );

      final CompositionData livesComp = compNamed('Lives 2');
      expect(
        livesComp.nodes.where((NodeData n) => n.kind == NodeKind.shape).length,
        greaterThanOrEqualTo(4),
        reason:
            'Lives 2 LayoutComponent (409) fills must emit energy bar shapes',
      );

      // Feather (533) effects must lower to GaussianBlur effects
      expect(
        data.effects.any((EffectData e) => e.kind == EffectKind.gaussianBlur),
        isTrue,
      );
    });

    test('preserves lineTo and omits degenerate fillets on morph/skinned paths',
        () {
      final File f = File('${exAssets.path}/rive_skins_demo.riv');
      if (!f.existsSync()) return;
      final CompilationResult out = compiler.compileBytes(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(out.bytes);
      bool sawLineToInMorph = false;
      for (final GeometryData g in data.geometries) {
        if (g.kind != GeometryKind.morphPath) continue;
        final Uint8List verbs = g.verbs ?? Uint8List(0);
        int expectedCoords = 0;
        for (final int v in verbs) {
          if (v == PathVerb.lineTo) sawLineToInMorph = true;
          expectedCoords += PathVerb.coordinateCount(v);
        }
        expect(g.coordinates?.length, equals(expectedCoords));
      }
      expect(
        sawLineToInMorph,
        isTrue,
        reason:
            'Straight edges on skinned morph paths should emit PathVerb.lineTo',
      );
      for (final AnimationClipData a in data.animations) {
        for (final TrackData t in a.tracks) {
          if (t.property != AnimatedProperty.pathVertices) continue;
          final GeometryData g = data.geometries[t.targetId];
          final int restLen = g.coordinates?.length ?? 0;
          for (final KeyframeData kf in t.keyframes) {
            expect(kf.floatListValue?.length, equals(restLen));
          }
        }
      }
    });

    test(
        'Task 4.1: pruneUnusedArtboards drops unused secondary artboards and unreferenced images on rive_joystick_coyote',
        () {
      final File f = File('${exAssets.path}/rive_joystick_coyote.riv');
      if (!f.existsSync()) return;
      final Uint8List raw = f.readAsBytesSync();

      // Default balanced preserves all artboards (safe multi-artboard default)
      final CompilationResult unpruned = compiler.compileBytes(
        raw,
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData dUnpruned = codec.decode(unpruned.bytes);
      expect(dUnpruned.compositions.length, greaterThan(1));
      expect(dUnpruned.images.length, greaterThan(0));

      // Pruned drops `" Design"` and its 1.165 MB reference PNGs cleanly
      final CompilationResult pruned = compiler.compileBytes(
        raw,
        format: InputAnimationFormat.rive,
        pruneUnusedArtboards: true,
      );
      final VectorAnimationData dPruned = codec.decode(pruned.bytes);
      expect(dPruned.compositions, hasLength(1));
      expect(dPruned.images, isEmpty);
      expect(pruned.bytes.length, lessThan(40000));

      // Flutter GPU automatically prunes unused sibling artboards + images
      final FlutterGpuCompilationResult gpu = compiler.compileBytesToFlutterGpu(
        raw,
        format: InputAnimationFormat.rive,
      );
      final VgpuData vgpu = VgpuCodec.decode(gpu.bytes);
      expect(vgpu.images, isEmpty);
      expect(gpu.bytes.length, lessThan(150000));
    });

    test(
        'Task 4.1: pruneUnusedArtboards retains transitively nested artboards on rive_joystick_rewards',
        () {
      final File f = File('${exAssets.path}/rive_joystick_rewards.riv');
      if (!f.existsSync()) return;
      final CompilationResult pruned = compiler.compileBytes(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
        pruneUnusedArtboards: true,
      );
      final VectorAnimationData data = codec.decode(pruned.bytes);
      final Set<String> compNames = <String>{
        for (final CompositionData c in data.compositions)
          data.stringAt(c.nameId) ?? '',
      };
      expect(compNames, contains('Main'));
      expect(compNames, contains('Chest'));
      expect(compNames, contains('Button'));
      expect(data.compositions.length, greaterThanOrEqualTo(5));
    });

    test(
        'Task 4.1: artboardName selects a specific artboard and rejects unknown names',
        () {
      final File f = File('${exAssets.path}/vehicles.riv');
      if (!f.existsSync()) return;
      final Uint8List raw = f.readAsBytesSync();

      final CompilationResult jeep = compiler.compileBytes(
        raw,
        format: InputAnimationFormat.rive,
        artboardName: 'Jeep',
      );
      final VectorAnimationData dJeep = codec.decode(jeep.bytes);
      expect(dJeep.compositions, hasLength(1));
      expect(dJeep.stringAt(dJeep.compositions.first.nameId), equals('Jeep'));

      expect(
        () => compiler.compileBytes(
          raw,
          format: InputAnimationFormat.rive,
          artboardName: 'NoSuchArtboard',
        ),
        throwsArgumentError,
      );
    });

    test(
        'Task 4.2: opt-in WebP re-encoding and rawImageTrailer shrink image-bearing Rive assets cleanly',
        () {
      final File f = File('${exAssets.path}/rive_embedded_image.riv');
      if (!f.existsSync()) return;
      final Uint8List raw = f.readAsBytesSync();

      final CompilationResult orig = compiler.compileBytes(
        raw,
        format: InputAnimationFormat.rive,
        optimization: OptimizationConfig.balanced().copyWith(
          embeddedImageFormat: EmbeddedImageFormat.original,
        ),
      );
      final VectorAnimationData dOrig = codec.decode(orig.bytes);
      expect(dOrig.flags & CodecFlags.rawImageTrailer, isNonZero);
      expect(dOrig.images, hasLength(1));
      expect(dOrig.images.single.format, CodecImageFormat.png);

      final CompilationResult webp = compiler.compileBytes(
        raw,
        format: InputAnimationFormat.rive,
        optimization: OptimizationConfig.balanced().copyWith(
          embeddedImageFormat: EmbeddedImageFormat.webp,
          embeddedImageQuality: 85,
        ),
      );
      final VectorAnimationData dWebp = codec.decode(webp.bytes);
      expect(dWebp.images, hasLength(1));
      expect(dWebp.images.single.format, CodecImageFormat.webp);
      expect(webp.bytes.length, lessThan(orig.bytes.length));
    });
  });

  group('Flutter GPU & GLSL backend regressions', () {
    final Directory exAssets =
        Directory('../vector_animations/examples/gallery/assets');

    test('GLSL morph stroke deduplicates collapsed vertices before join disks',
        () {
      final File f = File('${exAssets.path}/lottie_diff_points_morph.json');
      if (!f.existsSync()) return;
      final GlslCompilationResult glsl = compiler.compileBytesToGlsl(
        f.readAsBytesSync(),
        format: InputAnimationFormat.lottieJson,
      );
      expect(
          glsl.shader.glslSource, contains('dot(lastDir, firstDir) > -0.95'));
    });

    test(
        'Flutter GPU compiles dense morphed round strokes on tgs_lightning_bug',
        () {
      final File f = File('${exAssets.path}/tgs_lightning_bug.tgs');
      if (!f.existsSync()) return;
      final FlutterGpuCompilationResult gpu = compiler.compileBytesToFlutterGpu(
        f.readAsBytesSync(),
        format: InputAnimationFormat.tgs,
      );
      final VgpuData decoded = VgpuCodec.decode(gpu.bytes);
      expect(decoded.morphVertCount, greaterThan(1000));
      expect(decoded.commandCount, greaterThan(20));
    });
  });

  group(
      'Phase 1 Rive clipping, mattes, paint order, clipToBounds & animated DrawRules regressions',
      () {
    final Directory exAssets =
        Directory('../vector_animations/examples/gallery/assets');

    test(
        'Task 1.1 & 1.6 (Issue 3): rive_rocket clip matte shares animated width geometry and swaps drawRulesTargetId at Press f=16',
        () {
      final File f = File('${exAssets.path}/rive_rocket.riv');
      if (!f.existsSync()) return;
      final CompilationResult res = compiler.compileBytes(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(res.bytes);
      final CompositionData comp = data.compositions.first;

      // Find Press animation
      final AnimationClipData press = data.animations.firstWhere(
        (AnimationClipData a) => data.stringAt(a.nameId) == 'Press',
      );
      final Set<int> animatedMatteCandidateGeoms = <int>{
        for (final TrackData t in press.tracks)
          if (t.targetKind == TrackTargetKind.geometry &&
              (t.property == AnimatedProperty.pathVertices ||
                  t.property == AnimatedProperty.sizeX))
            t.targetId,
      };
      expect(animatedMatteCandidateGeoms, isNotEmpty);

      // Every matte node for a multiply-blended shadow must reference a geometry
      // that is actually animated by Press's geometry track (no orphaned static copy!).
      bool foundAnimatedMatteGeom = false;
      for (final NodeData n in comp.nodes) {
        if (n.matteMode != MatteMode.none && n.matteSourceNodeIndex >= 0) {
          final NodeData matte = comp.nodes[n.matteSourceNodeIndex];
          final List<int> matteGeoms = <int>[
            ...matte.geometryIds,
            for (final NodeData child in comp.nodes)
              if (child.parentIndex == n.matteSourceNodeIndex)
                ...child.geometryIds,
          ];
          if (matteGeoms.any(animatedMatteCandidateGeoms.contains)) {
            foundAnimatedMatteGeom = true;
          }
        }
      }
      expect(
        foundAnimatedMatteGeom,
        isTrue,
        reason: 'Rocket clip matte must reuse the animated width geometry ID',
      );

      // Task 1.6: Animated drawRulesTargetId emits mutually exclusive visible gate nodes
      final List<NodeData> drawRuleGates = <NodeData>[
        for (final NodeData n in comp.nodes)
          if ((data.stringAt(n.nameId) ?? '').startsWith('__drawrule_gate_')) n,
      ];
      expect(
        drawRuleGates.length,
        greaterThanOrEqualTo(2),
        reason:
            'Rocket animated drawRulesTargetId must emit z-order gate slots',
      );
      final List<TrackData> gateVisTracks = <TrackData>[
        for (final TrackData t in press.tracks)
          if (t.targetKind == TrackTargetKind.node &&
              t.property == AnimatedProperty.visible &&
              drawRuleGates.any((NodeData g) => g.id == t.targetId))
            t,
      ];
      expect(gateVisTracks.length, greaterThanOrEqualTo(2));
    });

    test(
        'Task 1.1 (Issue 10b): rive_bone_length_skills multi-path Glasses matte animates child path scale to 0 in Beginner/Intermediate',
        () {
      final File f = File('${exAssets.path}/rive_bone_length_skills.riv');
      if (!f.existsSync()) return;
      final CompilationResult res = compiler.compileBytes(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(res.bytes);
      final CompositionData comp = data.compositions.first;

      final List<NodeData> mattePathChildren = <NodeData>[
        for (final NodeData n in comp.nodes)
          if ((data.stringAt(n.nameId) ?? '').startsWith('__clip_matte_path_'))
            n,
      ];
      expect(
        mattePathChildren.length,
        greaterThanOrEqualTo(2),
        reason:
            'Multi-path Glasses clip matte must create child path nodes for both lenses',
      );

      final AnimationClipData beginner = data.animations.firstWhere(
        (AnimationClipData a) => data.stringAt(a.nameId) == 'Beginner',
      );
      final Set<int> scaledMattePaths = <int>{
        for (final TrackData t in beginner.tracks)
          if (t.targetKind == TrackTargetKind.node &&
              (t.property == AnimatedProperty.scaleX ||
                  t.property == AnimatedProperty.scaleY) &&
              mattePathChildren.any((NodeData m) => m.id == t.targetId))
            t.targetId,
      };
      expect(
        scaledMattePaths.length,
        greaterThanOrEqualTo(2),
        reason:
            'Both Glasses matte lens paths must receive Beginner scale=(0,0) tracks',
      );
    });

    test(
        'Task 1.2 (Issue 4): rive_centaur Character belly clip-matte space nodes get post-IK affineMatrix tracks',
        () {
      final File f = File('${exAssets.path}/rive_centaur.riv');
      if (!f.existsSync()) return;
      final CompilationResult res = compiler.compileBytes(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(res.bytes);
      final int charIdx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'Character',
      );
      expect(charIdx, greaterThanOrEqualTo(0));
      final CompositionData charComp = data.compositions[charIdx];

      final List<NodeData> clipSpaces = <NodeData>[
        for (final NodeData n in charComp.nodes)
          if ((data.stringAt(n.nameId) ?? '').startsWith('__clip_matte_space_'))
            n,
      ];
      expect(clipSpaces, isNotEmpty);

      final AnimationClipData walk = data.animations.firstWhere(
        (AnimationClipData a) =>
            a.compositionIndex == charIdx && data.stringAt(a.nameId) == 'Walk',
      );
      final int affineTracksOnClipSpaces = walk.tracks
          .where(
            (TrackData t) =>
                t.targetKind == TrackTargetKind.node &&
                t.property == AnimatedProperty.affineMatrix &&
                clipSpaces.any((NodeData cs) => cs.id == t.targetId),
          )
          .length;
      expect(
        affineTracksOnClipSpaces,
        greaterThanOrEqualTo(2),
        reason:
            'Centaur belly clip-matte space nodes must emit dynamic post-IK affineMatrix tracks in Walk',
      );
    });

    test(
        'Task 1.4 & 1.5 (Issue 9 RC4/RC6/RC11): Rewards preserves feathered fill order, animates featherStrength, honors clipToBounds, and skips hidden NestedArtboards',
        () {
      final File f = File('${exAssets.path}/rive_joystick_rewards.riv');
      if (!f.existsSync()) return;
      final CompilationResult res = compiler.compileBytes(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(res.bytes);

      CompositionData compByName(String name) => data.compositions.firstWhere(
            (CompositionData c) => data.stringAt(c.nameId) == name,
          );

      // Task 1.5 (RC6): Artboard.clip (prop 196) -> CompositionData.clipToBounds
      expect(compByName('Main').clipToBounds, isTrue);
      expect(compByName('Reflection').clipToBounds, isFalse);
      expect(compByName('Heart').clipToBounds, isFalse);
      expect(compByName('Button').clipToBounds, isFalse);
      expect(compByName('Chest').clipToBounds, isFalse);

      // Task 1.5 (RC11): Lives 2 skips statically hidden duplicate Heart precomp
      final CompositionData lives2 = compByName('Lives 2');
      final int heartCompIdx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'Heart',
      );
      final int visibleHeartPrecomps = lives2.nodes
          .where(
            (NodeData n) =>
                n.kind == NodeKind.precomp && n.precompIndex == heartCompIdx,
          )
          .length;
      expect(
        visibleHeartPrecomps,
        equals(1),
        reason:
            'Lives 2 must skip statically hidden Heart NestedArtboard (drawableFlags & 1)',
      );

      // Task 1.4 (RC4): Heart feathered dark glow draws BEFORE bright pink base fill
      final CompositionData heart = compByName('Heart');
      final int outerFeatherIdx = heart.nodes.indexWhere(
        (NodeData n) =>
            (data.stringAt(n.nameId) ?? '').startsWith('__outer_feather_'),
      );
      final int orderedFillIdx = heart.nodes.indexWhere(
        (NodeData n) =>
            (data.stringAt(n.nameId) ?? '').startsWith('__fill_ordered_'),
      );
      expect(outerFeatherIdx, greaterThanOrEqualTo(0));
      expect(orderedFillIdx, greaterThan(outerFeatherIdx));

      // Task 1.4: Animated featherStrength produces blurSigmaX/Y tracks on Button
      final int btnIdx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'Button',
      );
      final bool hasAnimatedFeatherBlur = data.animations.any(
        (AnimationClipData a) =>
            a.compositionIndex == btnIdx &&
            a.tracks.any(
              (TrackData t) =>
                  t.targetKind == TrackTargetKind.effect &&
                  t.property == AnimatedProperty.blurSigmaX,
            ),
      );
      expect(hasAnimatedFeatherBlur, isTrue);
    });
  });

  group(
      'Phase 2 Rive skeletal skinning, IK unwrapping, Joystick & FollowPathConstraint regressions',
      () {
    final Directory exAssets =
        Directory('../vector_animations/examples/gallery/assets');

    test(
        'Task 2.2 (Issue 1): vehicles Jeep fishing rod compiles as native GeometrySkinData and wiper clips emit zero pathVertices tracks',
        () {
      final File f = File('${exAssets.path}/vehicles.riv');
      if (!f.existsSync()) return;
      final CompilationResult res = compiler.compileBytes(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(res.bytes);
      final int jeepIdx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'Jeep',
      );
      expect(jeepIdx, greaterThanOrEqualTo(0));
      final Set<int> jeepSkinGeoms = <int>{
        for (final GeometrySkinData s in data.skins)
          if (s.compositionIndex == jeepIdx) s.geometryId,
      };
      expect(
        jeepSkinGeoms.length,
        greaterThanOrEqualTo(2),
        reason:
            'Both Jeep fishing line AND filleted fishing rod must compile as native skins',
      );

      for (final String wiperClip in const <String>[
        'no_wipers',
        'windshield_wipers',
      ]) {
        final AnimationClipData clip = data.animations.firstWhere(
          (AnimationClipData a) =>
              a.compositionIndex == jeepIdx &&
              data.stringAt(a.nameId) == wiperClip,
        );
        final int skinMorphTracks = clip.tracks
            .where(
              (TrackData t) =>
                  t.property == AnimatedProperty.pathVertices &&
                  jeepSkinGeoms.contains(t.targetId),
            )
            .length;
        expect(
          skinMorphTracks,
          equals(0),
          reason:
              '$wiperClip must not emit frozen rest-pose pathVertices tracks on skinned fishing rod/line',
        );
      }
    });

    test(
        'Task 2.1 & 2.2 (Issue 5): rive_skins_demo unwraps IK rotations consistently across Idle/Run and compiles non-deforming skins natively',
        () {
      final File f = File('${exAssets.path}/rive_skins_demo.riv');
      if (!f.existsSync()) return;
      final CompilationResult res = compiler.compileBytes(
        f.readAsBytesSync(),
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(res.bytes);
      expect(
        data.skins.length,
        greaterThanOrEqualTo(33),
        reason:
            'All rigid-corner & cubic skins must compile natively while multi-bone deforming fillets bake post-skinning corners accurately',
      );
      final CompositionData comp = data.compositions.first;
      final AnimationClipData idle = data.animations.firstWhere(
        (AnimationClipData a) => data.stringAt(a.nameId) == 'Idle',
      );
      final AnimationClipData run = data.animations.firstWhere(
        (AnimationClipData a) => data.stringAt(a.nameId) == 'Run',
      );
      // Every bone animated in both Idle and Run must share the same 2π branch!
      int checkedBones = 0;
      for (final NodeData n in comp.nodes) {
        if (n.kind != NodeKind.bone) continue;
        final Iterable<TrackData> iTracks = idle.tracks.where(
          (TrackData t) =>
              t.targetKind == TrackTargetKind.node &&
              t.targetId == n.id &&
              t.property == AnimatedProperty.rotation,
        );
        final Iterable<TrackData> rTracks = run.tracks.where(
          (TrackData t) =>
              t.targetKind == TrackTargetKind.node &&
              t.targetId == n.id &&
              t.property == AnimatedProperty.rotation,
        );
        if (iTracks.isEmpty || rTracks.isEmpty) continue;
        checkedBones++;
        final double diff = (iTracks.first.keyframes.first.scalarValue -
                rTracks.first.keyframes.first.scalarValue)
            .abs();
        expect(
          diff,
          lessThan(3.2),
          reason:
              'Idle and Run on bone ${data.stringAt(n.nameId)} (n[${n.id}]) must share the same 2π branch (no 180° flip at Number 1 = 50)',
        );
      }
      expect(checkedBones, greaterThanOrEqualTo(4));
    });

    test(
        'Task 2.3 & 2.4 (Issue 9 RC3 & RC5): Rewards Item lowers BlendState1D joysticks cleanly, Chest/itemsList bake FollowPathConstraint, and Coyote joystick stays intact',
        () {
      final File rewardsFile =
          File('${exAssets.path}/rive_joystick_rewards.riv');
      if (rewardsFile.existsSync()) {
        final CompilationResult res = compiler.compileBytes(
          rewardsFile.readAsBytesSync(),
          format: InputAnimationFormat.rive,
        );
        final VectorAnimationData data = codec.decode(res.bytes);
        final int itemIdx = data.compositions.indexWhere(
          (CompositionData c) => data.stringAt(c.nameId) == 'Item',
        );
        expect(itemIdx, greaterThanOrEqualTo(0));

        // Find Item's StateMachine (layers referencing Item animations)
        final StateMachineData itemSm = data.stateMachines.firstWhere(
          (StateMachineData sm) => sm.inputs.any(
            (StateMachineInputData inp) =>
                data.stringAt(inp.nameId) == 'Horizontal',
          ),
        );
        final List<StateData> directJoyBlendStates = <StateData>[
          for (final StateMachineLayerData layer in itemSm.layers)
            for (final StateData st in layer.states)
              if (st.kind == StateKind.blend1D &&
                  st.blendChildren.length == 2 &&
                  st.blendChildren[0].animationIndex ==
                      st.blendChildren[1].animationIndex)
                st,
        ];
        expect(
          directJoyBlendStates.length,
          greaterThanOrEqualTo(2),
          reason:
              'Item Horizontal & Vertical BlendState1D must lower to direct joystick-axis timeline scrubbing',
        );

        // Task 2.4: itemsList Animate clip must drive FollowPath motion (via
        // live FollowPathConstraintData + motionPathProgress, or baked pos).
        final int itemsListIdx = data.compositions.indexWhere(
          (CompositionData c) => data.stringAt(c.nameId) == 'itemsList',
        );
        if (itemsListIdx >= 0) {
          final AnimationClipData animClip = data.animations.firstWhere(
            (AnimationClipData a) =>
                a.compositionIndex == itemsListIdx &&
                data.stringAt(a.nameId) == 'Animate',
          );
          final bool hasLiveFollowPath = data.followPaths.any(
                (FollowPathConstraintData fp) =>
                    fp.compositionIndex == itemsListIdx,
              ) &&
              animClip.tracks.any(
                (TrackData t) =>
                    t.property == AnimatedProperty.motionPathProgress &&
                    t.keyframes.length >= 2 &&
                    (t.keyframes.first.scalarValue -
                                t.keyframes.last.scalarValue)
                            .abs() >
                        0.5,
              );
          final bool hasBakedMotion = animClip.tracks.any(
            (TrackData t) =>
                (t.property == AnimatedProperty.positionX ||
                    t.property == AnimatedProperty.positionY) &&
                t.keyframes.length >= 2 &&
                (t.keyframes.first.scalarValue - t.keyframes.last.scalarValue)
                        .abs() >
                    1.0,
          );
          expect(
            hasLiveFollowPath || hasBakedMotion,
            isTrue,
            reason:
                'itemsList Animate must emit FollowPathConstraint motion along hidden/skinned guide path',
          );
        }
      }

      // Verify Coyote joystick was NOT broken by Item's BlendState1D lowering
      final File coyoteFile = File('${exAssets.path}/rive_joystick_coyote.riv');
      if (coyoteFile.existsSync()) {
        final CompilationResult res = compiler.compileBytes(
          coyoteFile.readAsBytesSync(),
          format: InputAnimationFormat.rive,
        );
        final VectorAnimationData data = codec.decode(res.bytes);
        final Set<String> inputNames = <String>{
          for (final StateMachineData sm in data.stateMachines)
            for (final StateMachineInputData inp in sm.inputs)
              data.stringAt(inp.nameId) ?? '',
        };
        expect(inputNames, contains('joystick_1_x'));
        expect(inputNames, contains('joystick_1_y'));
      }
    });
  });

  group(
      'Phase 4 Rive layout, listeners, animated layout/text & embedded fonts regressions',
      () {
    final Directory exAssets =
        Directory('../vector_animations/examples/gallery/assets');

    test(
        'Tasks 4.1–4.4 (Issue 9 RC2/RC7/RC8/RC9): Rewards Fit.layout, SMListener, KeyFrameUint/layout/TextModifierGroup, embedded fonts & multi-run text',
        () {
      final File f = File('${exAssets.path}/rive_joystick_rewards.riv');
      if (!f.existsSync()) return;
      final Uint8List raw = f.readAsBytesSync();
      final CompilationResult res = compiler.compileBytes(
        raw,
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(res.bytes);

      // Task 4.1 & Rewards Task 2.2: Main's specialized Chest (`__fit_Chest_1252x2223`)
      // and specialized Button (`__fit_Button_852x140`) use Fit.layout (scale == 1.0)
      final CompositionData mainComp = data.compositions.first;
      final int fitChestIdx = data.compositions.indexWhere(
        (CompositionData c) =>
            (data.stringAt(c.nameId) ?? '').startsWith('__fit_Chest_'),
      );
      expect(fitChestIdx, greaterThanOrEqualTo(0));
      expect(data.compositions[fitChestIdx].width, closeTo(1252.0, 1.0));
      final NodeData chestPrecomp = mainComp.nodes.firstWhere(
        (NodeData n) =>
            n.kind == NodeKind.precomp && n.precompIndex == fitChestIdx,
      );
      final int fitButtonIdx = data.compositions.indexWhere(
        (CompositionData c) =>
            (data.stringAt(c.nameId) ?? '').startsWith('__fit_Button_'),
      );
      expect(fitButtonIdx, greaterThanOrEqualTo(0));
      expect(data.compositions[fitButtonIdx].width, closeTo(852.0, 1.0));
      final NodeData buttonPrecomp = mainComp.nodes.firstWhere(
        (NodeData n) =>
            n.kind == NodeKind.precomp && n.precompIndex == fitButtonIdx,
      );
      expect(chestPrecomp.transform.scaleX, closeTo(1.0, 1e-4));
      expect(chestPrecomp.transform.scaleY, closeTo(1.0, 1e-4));
      expect(buttonPrecomp.transform.scaleX, closeTo(1.0, 1e-4));
      expect(buttonPrecomp.transform.scaleY, closeTo(1.0, 1e-4));

      // Task 4.3: KeyFrameUint + animated LayoutComponentStyle + TextModifierGroup
      final int buttonIdx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'Button',
      );
      expect(buttonIdx, greaterThanOrEqualTo(0));
      for (final String clipName in <String>[
        'HitboxGems',
        'HitboxCoins',
        'State_1',
        'State_2',
      ]) {
        final AnimationClipData clip = data.animations.firstWhere(
          (AnimationClipData a) =>
              a.compositionIndex == buttonIdx &&
              data.stringAt(a.nameId) == clipName,
        );
        expect(
          clip.tracks,
          isNotEmpty,
          reason:
              'Button clip "$clipName" must compile with real animated layout/text tracks',
        );
      }

      // Button "You win 00 items" text node and fillPaintId survive Optimizer
      final CompositionData buttonComp = data.compositions[buttonIdx];
      final Iterable<NodeData> buttonTextNodes =
          buttonComp.nodes.where((NodeData n) => n.kind == NodeKind.text);
      expect(buttonTextNodes.length, greaterThanOrEqualTo(2));
      final TextConfigData youWinTc = data.textConfigs.firstWhere(
        (TextConfigData tc) =>
            (data.stringAt(tc.textId) ?? '').contains('You win'),
      );
      expect(youWinTc.fillPaintId, isNot(equals(kNoResourceId)));
      expect(youWinTc.runs.length, equals(4));
      expect(youWinTc.baselineMode, equals(1));
      expect(youWinTc.fontWeight, equals(400));
      expect(data.stringAt(youWinTc.fontFamilyId), equals('Mochiy Pop One'));

      // Item Value jump clip must animate Text scaleY via TextModifierGroup
      final int itemValIdx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'Item Value',
      );
      final AnimationClipData jumpClip = data.animations.firstWhere(
        (AnimationClipData a) =>
            a.compositionIndex == itemValIdx &&
            data.stringAt(a.nameId) == 'jump',
      );
      final Set<int> itemValTextNodeIds = <int>{
        for (final NodeData n in data.compositions[itemValIdx].nodes)
          if (n.kind == NodeKind.text) n.id,
      };
      expect(
        jumpClip.tracks.any(
          (TrackData t) =>
              t.targetKind == TrackTargetKind.node &&
              itemValTextNodeIds.contains(t.targetId) &&
              t.property == AnimatedProperty.scaleY,
        ),
        isTrue,
        reason:
            'Item Value jump must animate Text node scaleY via TextModifierGroup',
      );

      // Chest Coin & Gem clips must animate layout positionX via positionRight (prop 517)
      final int chestIdx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'Chest',
      );
      for (final String clipName in <String>['Coin', 'Gem']) {
        final AnimationClipData clip = data.animations.firstWhere(
          (AnimationClipData a) =>
              a.compositionIndex == chestIdx &&
              data.stringAt(a.nameId) == clipName,
        );
        expect(
          clip.tracks,
          isNotEmpty,
          reason:
              'Chest clip "$clipName" must animate LayoutComponent positionX from prop 517',
        );
      }

      // Task 4.4: All 3 embedded FontAssets extract cleanly with DCE disabled,
      // while balanced/size DCE keeps the 2 referenced fonts and prunes unused
      // 'Oxanium'.
      final VectorAnimationData rawData = codec.decode(
        compiler
            .compileBytes(
              raw,
              format: InputAnimationFormat.rive,
              goal: OptimizationGoal.none,
            )
            .bytes,
      );
      final Set<String> rawFontNames = <String>{
        for (final FontAssetData fa in rawData.fonts)
          rawData.stringAt(fa.nameId) ?? '',
      };
      expect(
        rawFontNames,
        containsAll(<String>['Mochiy Pop One', 'Oxanium', 'Do Hyeon']),
      );

      final Set<String> fontNames = <String>{
        for (final FontAssetData fa in data.fonts)
          data.stringAt(fa.nameId) ?? '',
      };
      expect(fontNames, containsAll(<String>['Mochiy Pop One', 'Do Hyeon']));
      expect(fontNames, isNot(contains('Oxanium')));

      // Task 4.2 / Task 5.2: Button SM compiles real ViewModel pointer & event actions
      final StateMachineData buttonSm = data.stateMachines.firstWhere(
        (StateMachineData sm) => sm.compositionIndex == buttonIdx,
      );
      expect(
        buttonSm.listeners.isNotEmpty ||
            data.vmListenerActions.any(
              (VmListenerActionData a) =>
                  a.triggerKind == VmActionTriggerKind.pointer &&
                  a.stateMachineIndex == data.stateMachines.indexOf(buttonSm),
            ),
        isTrue,
        reason:
            'Button SM must emit pointer listener or VM pointer actions for click interaction',
      );
    });

    test(
        'Task 5.2 (Issue 9 RC1/RC10): Rewards lowers all 6 ViewModels, real VM conditions (0 fake triggers), live NestedStateMachines, DataBindings & ArtboardList',
        () {
      final File f = File('${exAssets.path}/rive_joystick_rewards.riv');
      if (!f.existsSync()) return;
      final Uint8List raw = f.readAsBytesSync();

      final CompilationResult res = compiler.compileBytes(
        raw,
        format: InputAnimationFormat.rive,
        optimization: OptimizationConfig.size(),
      );
      final VectorAnimationData data = codec.decode(res.bytes);

      // All 9 authored artboards (+ 4 Fit.layout specialized clones: Lives 2,
      // Button, Chest, and Chest's hosted itemsList) retained even under
      // OptimizationGoal.size
      final int authoredComps = data.compositions
          .where((CompositionData c) =>
              !(data.stringAt(c.nameId) ?? '').startsWith('__fit_'))
          .length;
      expect(authoredComps, equals(9));
      expect(data.compositions.length, equals(13));
      expect(data.stateMachines.length, equals(13));

      // All 6 ViewModels + Item_Selection enum
      expect(data.viewModels.length, equals(6));
      expect(data.viewModelEnums.length, equals(1));
      expect(data.viewModelInstances.length, greaterThanOrEqualTo(6));

      // Zero fake synthesized triggers on Button / Chest / Item Value / itemsList
      for (final StateMachineData sm in data.stateMachines) {
        final String compName =
            data.stringAt(data.compositions[sm.compositionIndex].nameId) ?? '';
        if (compName != 'Item') {
          expect(
            sm.inputs,
            isEmpty,
            reason:
                'Artboard "$compName" must use real VM conditions instead of fake synthesized inputs',
          );
        } else {
          // Item has its 3 authored number inputs (numScale, Vertical, Horizontal) and 0 fake triggers
          expect(sm.inputs.length, equals(3));
          expect(
            sm.inputs.every(
              (StateMachineInputData i) =>
                  i.kind == StateMachineInputKind.number,
            ),
            isTrue,
          );
        }
      }

      // Real VM transition conditions, DataBindings, VM actions, NestedStateMachines & ArtboardList
      expect(data.vmTransitionConditions.length, greaterThanOrEqualTo(15));
      expect(data.dataBindings.length, greaterThanOrEqualTo(8));
      expect(data.vmListenerActions.length, greaterThanOrEqualTo(5));
      expect(data.nestedStateMachines.length, greaterThanOrEqualTo(9));
      expect(data.artboardLists, hasLength(2));
      expect(
        data.artboardLists
            .map((ArtboardListData al) => data
                .stringAt(data.compositions[al.itemCompositionIndex].nameId))
            .toList(),
        containsAll(<String>['itemsList', '__fit_itemsList_1252x2223']),
      );
    });

    test(
        'Rewards Phase 2 regressions (Tasks 2.1–2.7): Yoga auto-stretch, Fit.layout specialization, multi-layer flex non-clobbering, NestedInput tracks, Inner Feather complement & RootBone bindings',
        () {
      final File f = File('${exAssets.path}/rive_joystick_rewards.riv');
      if (!f.existsSync()) return;
      final Uint8List raw = f.readAsBytesSync();
      final CompilationResult res = compiler.compileBytes(
        raw,
        format: InputAnimationFormat.rive,
      );
      final VectorAnimationData data = codec.decode(res.bytes);

      // Task 2.1: Chest root layout child must be centered at (+348.1, +367.0),
      // NOT shifted to (0, 0).
      final int chestIdx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'Chest',
      );
      expect(chestIdx, greaterThanOrEqualTo(0));
      final CompositionData chestComp = data.compositions[chestIdx];
      expect(
        chestComp.nodes.any(
          (NodeData n) =>
              (n.transform.posX - 348.1).abs() < 2.0 &&
              (n.transform.posY - 367.0).abs() < 2.0,
        ),
        isTrue,
        reason:
            'Chest inner container must be centered via Yoga YGUnitAuto stretch',
      );

      // Task 2.2: Main specializes Fit.layout Button (852x140) and Lives 2 (398x86)
      final CompositionData fitButton = data.compositions.firstWhere(
        (CompositionData c) =>
            (data.stringAt(c.nameId) ?? '').startsWith('__fit_Button_'),
      );
      expect(fitButton.width, closeTo(852.0, 1.0));
      expect(fitButton.height, closeTo(140.0, 1.0));
      final CompositionData fitLives = data.compositions.firstWhere(
        (CompositionData c) =>
            (data.stringAt(c.nameId) ?? '').startsWith('__fit_Lives 2_'),
      );
      expect(fitLives.width, closeTo(397.6, 2.0));
      expect(fitLives.height, closeTo(86.0, 1.0));

      // Task 2.3: Button `Idle`/`Pressed` clips must NOT emit clobbering
      // `visible`/`positionY` tracks for collapsed `State_2` text container.
      final int buttonIdx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'Button',
      );
      final AnimationClipData btnIdle = data.animations.firstWhere(
        (AnimationClipData a) =>
            a.compositionIndex == buttonIdx &&
            data.stringAt(a.nameId) == 'Idle',
      );
      final AnimationClipData btnState2 = data.animations.firstWhere(
        (AnimationClipData a) =>
            a.compositionIndex == buttonIdx &&
            data.stringAt(a.nameId) == 'State_2',
      );
      final Set<int> state2VisTargets = <int>{
        for (final TrackData t in btnState2.tracks)
          if (t.property == AnimatedProperty.visible) t.targetId,
      };
      expect(state2VisTargets, isNotEmpty);
      expect(
        btnIdle.tracks.any(
          (TrackData t) =>
              t.property == AnimatedProperty.visible &&
              state2VisTargets.contains(t.targetId),
        ),
        isFalse,
        reason: 'Button Idle clip must not clobber State_2 visibility target',
      );

      // Task 2.4 + Optimizer remap: Item Value `Idle` emits TrackTargetKind.nestedInput
      // (`numScale=100`) whose packed precompNodeIndex matches Item Value's
      // remapped NestedStateMachineData even after dead-node pruning!
      final int itemValIdx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'Item Value',
      );
      final AnimationClipData ivIdle = data.animations.firstWhere(
        (AnimationClipData a) =>
            a.compositionIndex == itemValIdx &&
            data.stringAt(a.nameId) == 'Idle',
      );
      final List<TrackData> ivNestedTracks = ivIdle.tracks
          .where((TrackData t) => t.targetKind == TrackTargetKind.nestedInput)
          .toList();
      expect(ivNestedTracks, isNotEmpty);
      expect(ivNestedTracks.first.property,
          equals(AnimatedProperty.nestedInputValue));
      expect(ivNestedTracks.first.keyframes.first.scalarValue,
          closeTo(100.0, 1e-3));
      final NestedStateMachineData ivNsm = data.nestedStateMachines.firstWhere(
        (NestedStateMachineData nsm) => nsm.compositionIndex == itemValIdx,
      );
      expect(
        ivNestedTracks.first.targetId >> 6,
        equals(ivNsm.precompNodeIndex),
        reason:
            'Optimizer dead-node pruning must remap packed nestedInput precompNodeIndex',
      );

      // Task 2.5: Heart inner feather emits an evenOdd complement fill geometry
      // (NOT a stroke!) with world-space scaled offset baked in, and sigma = strength * 0.5.
      final int heartIdx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'Heart',
      );
      final CompositionData heartComp = data.compositions[heartIdx];
      final NodeData heartInnerRim = heartComp.nodes.firstWhere(
        (NodeData n) =>
            (data.stringAt(n.nameId) ?? '').startsWith('__inner_feather_rim_'),
      );
      final GeometryData rimGeom =
          data.geometries[heartInnerRim.geometryIds.single];
      expect(rimGeom.kind, equals(GeometryKind.staticPath));
      expect(rimGeom.fillRule, equals(PathFillRule.evenOdd));
      final PaintData rimPaint = data.paints[heartInnerRim.paintIds.single];
      expect(rimPaint.style, equals(CodecPaintStyle.fill));
      // Heart's scale is ~0.29 so world offsetY=-4 becomes ~-13.8 local;
      // identity node transform because offset is baked into the hole path.
      expect(heartInnerRim.transform.posY, closeTo(0.0, 1e-4));

      // Task 2.7: Chest ArtboardList host sits BEFORE chest front panels (node > host)
      // and both standalone Chest and Main-fitted Chest compile cleanly.
      final ArtboardListData chestAl = data.artboardLists.firstWhere(
        (ArtboardListData al) => al.compositionIndex == chestIdx,
      );
      expect(chestAl.hostNodeIndex, lessThan(chestComp.nodes.length - 10));

      // Follow-up fixes (round 2):
      // 3) Main specializes Chest -> __fit_Chest_1252x2223 AND its ArtboardList
      //    item -> __fit_itemsList_1252x2223 with measured path-length target
      //    x ≈ 1003.0 (counter center) instead of 1435.0 (off upper-right edge).
      final int fitChestIdx = data.compositions.indexWhere(
        (CompositionData c) =>
            (data.stringAt(c.nameId) ?? '').startsWith('__fit_Chest_'),
      );
      expect(fitChestIdx, greaterThanOrEqualTo(0));
      final ArtboardListData fitChestAl = data.artboardLists.firstWhere(
        (ArtboardListData al) => al.compositionIndex == fitChestIdx,
      );
      final int fitItemsIdx = fitChestAl.itemCompositionIndex;
      expect(
        data.stringAt(data.compositions[fitItemsIdx].nameId),
        startsWith('__fit_itemsList_'),
      );
      final AnimationClipData fitItemsAnim = data.animations.firstWhere(
        (AnimationClipData a) =>
            a.compositionIndex == fitItemsIdx &&
            data.stringAt(a.nameId) == 'Animate',
      );
      final FollowPathConstraintData fitItemsFp = data.followPaths.firstWhere(
        (FollowPathConstraintData fp) => fp.compositionIndex == fitItemsIdx,
      );
      final TrackData fitDistTrack = fitItemsAnim.tracks.firstWhere(
        (TrackData t) =>
            t.targetKind == TrackTargetKind.node &&
            t.targetId == fitItemsFp.ownerNodeIndex &&
            t.property == AnimatedProperty.motionPathProgress,
      );
      expect(fitDistTrack.keyframes.first.scalarValue, closeTo(0.0, 1e-4));
      expect(fitDistTrack.keyframes.last.scalarValue, closeTo(1.0, 1e-4));
      final Float32List fitPathCoords =
          data.geometries[fitItemsFp.pathGeometryId].coordinates!;
      final double shapeOffsetX = data.compositions[fitItemsIdx]
          .nodes[fitItemsFp.pathShapeNodeIndex].transform.posX;
      expect(
        shapeOffsetX + fitPathCoords[fitPathCoords.length - 2],
        closeTo(1003.0, 10.0),
        reason:
            '__fit_itemsList rest FollowPath must end at the Gem counter (~1003), not off-screen (1435)',
      );

      // 4) Unresolved `[0, 127]` transition RHS on itemsList evaluates to 0.0
      //    (compareToListIndex == false) matching Canonical rive_native so all
      //    ArtboardList items launch synchronously instead of 12 staggered gems.
      final int fitItemsSmIdx = data.stateMachines.indexWhere(
        (StateMachineData sm) => sm.compositionIndex == fitItemsIdx,
      );
      final VmTransitionConditionData itemsCond =
          data.vmTransitionConditions.firstWhere(
        (VmTransitionConditionData c) => c.stateMachineIndex == fitItemsSmIdx,
      );
      expect(itemsCond.compareToListIndex, isFalse);
      expect(itemsCond.compareValue, closeTo(0.0, 1e-4));

      // 5) Lives 2 dynamic-width bar (`layoutWidth`) inner-feather rim uses the
      //    live resizing rect geometry directly instead of a statically baked
      //    evenOdd complement cutout (which caused dark seam artifacts > 50%).
      final int livesIdx = data.compositions.indexWhere(
        (CompositionData c) => data.stringAt(c.nameId) == 'Lives 2',
      );
      expect(livesIdx, greaterThanOrEqualTo(0));
      final DataBindData livesWidthDb = data.dataBindings.firstWhere(
        (DataBindData db) =>
            db.compositionIndex == livesIdx &&
            db.targetKind == DataBindTargetKind.layoutWidth,
      );
      final NodeData livesRim = data.compositions[livesIdx].nodes.firstWhere(
        (NodeData n) =>
            (data.stringAt(n.nameId) ?? '').contains('__inner_feather_rim_'),
      );
      expect(livesRim.geometryIds, contains(livesWidthDb.targetId));
      expect(
        data.geometries[livesRim.geometryIds.first].kind,
        equals(GeometryKind.rect),
      );
      // 6) DataConverterInterpolator (`tk=534`, `prop 756 = duration`):
      //    Lives 2 `Energy_Bar` interpolates over 0.2s, and Item Value counter
      //    interpolates over 0.5s before formatting as integer string.
      expect(livesWidthDb.converterKind,
          equals(DataBindConverterKind.interpolate));
      expect(livesWidthDb.converterParam, closeTo(0.2, 1e-3));
      final DataBindData itemValDb = data.dataBindings.firstWhere(
        (DataBindData db) =>
            db.compositionIndex == itemValIdx &&
            db.targetKind == DataBindTargetKind.textRun,
      );
      if (itemValDb.converterChain.isNotEmpty) {
        final DataConverterStepData interpStep =
            itemValDb.converterChain.firstWhere(
          (DataConverterStepData s) =>
              s.kind == DataConverterStepKind.interpolate,
        );
        expect(interpStep.p0, closeTo(0.5, 1e-3));
        expect(
          itemValDb.converterChain.any(
            (DataConverterStepData s) =>
                s.kind == DataConverterStepKind.toStringFmt,
          ),
          isTrue,
        );
      } else {
        expect(
          itemValDb.converterKind,
          equals(DataBindConverterKind.interpolateToStringInt),
        );
        expect(itemValDb.converterParam, closeTo(0.5, 1e-3));
      }

      // Follow-up fixes:
      // 1) Button State_2 lowers TextModifierRange(runId) onto TrackTargetKind.textRun
      //    for run 1 ("15") ONLY, NOT the whole Text node.
      expect(
        btnState2.tracks.any(
          (TrackData t) =>
              t.targetKind == TrackTargetKind.textRun &&
              (t.targetId & 0x3F) == 1 &&
              t.property == AnimatedProperty.positionY,
        ),
        isTrue,
        reason:
            'Button State_2 must target ONLY run 1 ("15") via TrackTargetKind.textRun',
      );
      expect(
        btnState2.tracks.any(
          (TrackData t) =>
              t.targetKind == TrackTargetKind.node &&
              (t.property == AnimatedProperty.scaleX ||
                  t.property == AnimatedProperty.scaleY),
        ),
        isFalse,
        reason: 'Button State_2 must NOT scale the whole Text node',
      );
      // 2) Button State_2 text container clip mask preserves its non-zero
      //    flex width (never collapsed to 0 x 75) and bouncing run 1 retains
      //    valid remapped `extraFillPaintIds` after optimization.
      final CompositionData btnComp =
          data.compositions[btnState2.compositionIndex];
      final NodeData winTextNode = btnComp.nodes.firstWhere(
        (NodeData n) =>
            n.kind == NodeKind.text &&
            n.textConfigId != kNoResourceId &&
            data.textConfigs[n.textConfigId].runs.length >= 4,
      );
      final NodeData winTextClipParent = btnComp.nodes[winTextNode.parentIndex];
      expect(winTextClipParent.masks, isNotEmpty);
      final GeometryData winClipGeom =
          data.geometries[winTextClipParent.masks.first.geometryId];
      expect(
        winClipGeom.params![2],
        greaterThan(300.0),
        reason:
            'Vertically-collapsed Button State_2 clip container must retain its real flex width',
      );
      final TextRunData bouncingNumRun =
          data.textConfigs[winTextNode.textConfigId].runs[1];
      expect(bouncingNumRun.extraFillPaintIds, isNotEmpty);
      for (final int epid in bouncingNumRun.extraFillPaintIds) {
        expect(
          epid,
          inInclusiveRange(0, data.paints.length - 1),
          reason:
              'extraFillPaintIds must be retained & remapped by IrOptimizer',
        );
      }

      // 2) Chest Items_Move lowers CustomPropertyNumber target-to-source Counter
      //    onto TrackTargetKind.viewModelProperty + derived ItemCount & CounterToTotalNumber
      //    vmNumber DataBindings so ArtboardList items all launch and disappear.
      final AnimationClipData itemsMove = data.animations.firstWhere(
        (AnimationClipData a) =>
            a.compositionIndex == chestIdx &&
            data.stringAt(a.nameId) == 'Items_Move',
      );
      expect(
        itemsMove.tracks.any(
          (TrackData t) =>
              t.targetKind == TrackTargetKind.viewModelProperty &&
              t.targetId == ((1 << 8) | 2),
        ),
        isTrue,
        reason:
            'Chest Items_Move must animate Rewards.Counter ([1, 2]) via viewModelProperty track',
      );
      expect(
        data.dataBindings.any(
          (DataBindData db) =>
              db.compositionIndex == chestIdx &&
              db.targetKind == DataBindTargetKind.vmNumber &&
              db.converterKind == DataBindConverterKind.rangeMapToVm &&
              db.targetId == ((1 << 8) | 1),
        ),
        isTrue,
        reason:
            'Chest must derive Rewards.CounterToTotalNumber ([1, 1]) via rangeMapToVm DataBind',
      );

      // 3) Coin mode parity:
      //    - __fit_Button_852x140 CoinHitbox/GemHitbox rectangles stretch to 852x140.
      //    - __fit_Chest_1252x2223 emits 3 live FollowPathConstraintData bindings +
      //      3 vmPathLength bindings, and its Coin clip does NOT clobber the 3 fixed
      //      item nodes with rest-pose position tracks.
      final int fitBtnIdx = data.compositions.indexWhere(
        (CompositionData c) =>
            (data.stringAt(c.nameId) ?? '').startsWith('__fit_Button_'),
      );
      expect(fitBtnIdx, greaterThanOrEqualTo(0));
      final int fitBtnSmIdx = data.stateMachines.indexWhere(
        (StateMachineData sm) => sm.compositionIndex == fitBtnIdx,
      );
      expect(fitBtnSmIdx, greaterThanOrEqualTo(0));
      final List<VmListenerActionData> coinGemSetStrs = data.vmListenerActions
          .where(
            (VmListenerActionData va) =>
                va.triggerKind == VmActionTriggerKind.pointer &&
                va.stateMachineIndex == fitBtnSmIdx &&
                va.op == VmActionOp.setString,
          )
          .toList();
      expect(coinGemSetStrs, hasLength(2));
      for (final VmListenerActionData va in coinGemSetStrs) {
        final NodeData hitNode =
            data.compositions[fitBtnIdx].nodes[va.targetNodeIndex];
        expect(hitNode.geometryIds, isNotEmpty);
        final GeometryData hitGeom = data.geometries[hitNode.geometryIds.first];
        final Float32List coords = hitGeom.coordinates!;
        double maxX = double.negativeInfinity;
        double maxY = double.negativeInfinity;
        for (int i = 0; i + 1 < coords.length; i += 2) {
          if (coords[i] > maxX) maxX = coords[i];
          if (coords[i + 1] > maxY) maxY = coords[i + 1];
        }
        expect(maxX, closeTo(852.0, 2.0));
        expect(maxY, closeTo(140.0, 2.0));
      }

      final int coinChestIdx = data.compositions.indexWhere(
        (CompositionData c) =>
            (data.stringAt(c.nameId) ?? '').startsWith('__fit_Chest_'),
      );
      expect(coinChestIdx, greaterThanOrEqualTo(0));
      final List<FollowPathConstraintData> fitChestFps = data.followPaths
          .where((FollowPathConstraintData fp) =>
              fp.compositionIndex == coinChestIdx)
          .toList();
      expect(fitChestFps, hasLength(3));
      final List<DataBindData> fitChestLenBinds = data.dataBindings
          .where(
            (DataBindData db) =>
                db.compositionIndex == coinChestIdx &&
                db.targetKind == DataBindTargetKind.vmPathLength,
          )
          .toList();
      expect(fitChestLenBinds, hasLength(3));
      final AnimationClipData fitCoinClip = data.animations.firstWhere(
        (AnimationClipData a) =>
            a.compositionIndex == coinChestIdx &&
            data.stringAt(a.nameId) == 'Coin',
      );
      final Set<int> fpOwners = fitChestFps
          .map((FollowPathConstraintData fp) => fp.ownerNodeIndex)
          .toSet();
      expect(
        fitCoinClip.tracks.any(
          (TrackData t) =>
              t.targetKind == TrackTargetKind.node &&
              fpOwners.contains(t.targetId),
        ),
        isFalse,
        reason:
            'Chest Coin clip must not emit clobbering tracks on live FollowPath item nodes',
      );
    });

    test(
        'Task 4.2: SMListener compiles trigger, bool, and number pointer listeners on Rive corpus assets',
        () {
      for (final (String file, int minListeners) in <(String, int)>[
        ('rive_url_event_button.riv', 1),
        ('rive_embedded_image.riv', 2),
        ('rive_rating.riv', 5),
        ('rive_skins_demo.riv', 1),
      ]) {
        final File f = File('${exAssets.path}/$file');
        if (!f.existsSync()) continue;
        final CompilationResult res = compiler.compileBytes(
          f.readAsBytesSync(),
          format: InputAnimationFormat.rive,
        );
        final VectorAnimationData data = codec.decode(res.bytes);
        final int totalListeners = data.stateMachines.fold<int>(
          0,
          (int s, StateMachineData sm) => s + sm.listeners.length,
        );
        expect(
          totalListeners,
          greaterThanOrEqualTo(minListeners),
          reason: '$file must compile >= $minListeners SMListeners',
        );
      }
    });
  });
}
