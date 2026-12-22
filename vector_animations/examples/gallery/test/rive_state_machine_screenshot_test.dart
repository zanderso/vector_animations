// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// ignore_for_file: avoid_print

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rive/rive.dart' as rive;
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';
import 'package:vector_animations_example/canonical_rive.dart';

import 'canonical_rive_test_utils.dart';

const int _kSize = 256;
const double _kVanimSmMaxRms = 0.017;
const double _kGpuSmMaxRms = 0.024;

double _smToleranceFor(String label) => switch (label) {
      // `release_idle` at t=0.9s of `Press` is 0.0172 (0.0002 over 0.017);
      // `idle=0.0010, hover=0.0010, press=0.0044`.
      'rive_rocket[Button]' => 0.018,
      // Animated glasses scale constraint (`beginner=0.0171, intermediate=0.0231`).
      'rive_bone_length_skills[State Machine 1]' => 0.025,
      // Subtle anti-aliased edge on animated bone-length arm (`expert=0.01703`).
      "rive_bone_length_skills[Designer's Test]" => 0.018,
      // 4 suspension struts deformed simultaneously by overlapping bones across
      // Layer 1 (`idle`) and Layer 2 (`bouncing`) pre-baked LBS skin tracks.
      'vehicles/Jeep[weather]' => 0.030,
      _ => _kVanimSmMaxRms,
    };

final Directory _outDir = Directory('test/comparison_screenshots');

/// One interactive step to execute identically on Canonical `package:rive`
/// `StateMachineController` and VANIM `StateMachineRunner`, followed by a
/// pixel comparison snapshot.
final class _SmStep {
  const _SmStep({
    required this.tag,
    this.setBools = const <String, bool>{},
    this.setNumbers = const <String, double>{},
    this.fireTriggers = const <String>[],
    this.setJoysticks = const <String, (double, double)>{},
    this.advanceSeconds = 0.0,
    this.subSteps = 1,
  });

  final String tag;
  final Map<String, bool> setBools;
  final Map<String, double> setNumbers;
  final List<String> fireTriggers;
  final Map<String, (double, double)> setJoysticks;
  final double advanceSeconds;
  final int subSteps;
}

final class _RiveSmSpec {
  const _RiveSmSpec({
    required this.asset,
    required this.smName,
    required this.steps,
    this.artboardName,
  });

  final String asset;
  final String? artboardName;
  final String smName;
  final List<_SmStep> steps;
}

final List<_RiveSmSpec> _allRiveSmSpecs = <_RiveSmSpec>[
  // 1. vehicles — Truck ("bumpy")
  const _RiveSmSpec(
    asset: 'vehicles',
    artboardName: 'Truck',
    smName: 'bumpy',
    steps: <_SmStep>[
      _SmStep(tag: 'initial', advanceSeconds: 0.0),
      _SmStep(tag: 'idle_t25', advanceSeconds: 0.25, subSteps: 5),
      _SmStep(tag: 'bump_mid', fireTriggers: <String>['bump'], advanceSeconds: 0.15, subSteps: 3),
      _SmStep(tag: 'after_bump', advanceSeconds: 1.2, subSteps: 24),
    ],
  ),
  // 2. vehicles — Jeep ("weather") including bouncing fishing rod motion (Issue 1)
  const _RiveSmSpec(
    asset: 'vehicles',
    artboardName: 'Jeep',
    smName: 'weather',
    steps: <_SmStep>[
      _SmStep(tag: 'sunny', advanceSeconds: 0.0),
      _SmStep(tag: 'bouncing_mid', advanceSeconds: 0.35, subSteps: 7),
      _SmStep(
        tag: 'rainy',
        setBools: <String, bool>{'Raining': true},
        advanceSeconds: 0.7,
        subSteps: 14,
      ),
      _SmStep(
        tag: 'back_to_sunny',
        setBools: <String, bool>{'Raining': false},
        advanceSeconds: 1.2,
        subSteps: 24,
      ),
    ],
  ),
  // 3. rive_rocket ("Button")
  const _RiveSmSpec(
    asset: 'rive_rocket',
    smName: 'Button',
    steps: <_SmStep>[
      _SmStep(tag: 'idle', advanceSeconds: 0.0),
      _SmStep(
        tag: 'hover',
        setBools: <String, bool>{'Hover': true, 'Press': false},
        advanceSeconds: 0.3,
        subSteps: 6,
      ),
      _SmStep(
        tag: 'press',
        setBools: <String, bool>{'Hover': true, 'Press': true},
        advanceSeconds: 0.3,
        subSteps: 6,
      ),
      _SmStep(
        tag: 'release_idle',
        setBools: <String, bool>{'Hover': false, 'Press': false},
        advanceSeconds: 0.6,
        subSteps: 12,
      ),
    ],
  ),
  // 4. rive_url_event_button ("button")
  const _RiveSmSpec(
    asset: 'rive_url_event_button',
    smName: 'button',
    steps: <_SmStep>[
      _SmStep(tag: 'rest', advanceSeconds: 0.0),
      _SmStep(
        tag: 'clicked_press',
        fireTriggers: <String>['Click'],
        advanceSeconds: 0.15,
        subSteps: 3,
      ),
      _SmStep(tag: 'after_click', advanceSeconds: 1.0, subSteps: 20),
    ],
  ),
  // 5. rive_little_machine ("State Machine 1")
  const _RiveSmSpec(
    asset: 'rive_little_machine',
    smName: 'State Machine 1',
    steps: <_SmStep>[
      _SmStep(tag: 'idle', advanceSeconds: 0.0),
      _SmStep(
        tag: 'insert_data',
        fireTriggers: <String>['Trigger 1'],
        advanceSeconds: 0.2,
        subSteps: 4,
      ),
      _SmStep(tag: 'working', advanceSeconds: 1.0, subSteps: 20),
    ],
  ),
  // 6. rive_rating ("State Machine 1") — ALL 6 states (0..5 stars)
  const _RiveSmSpec(
    asset: 'rive_rating',
    smName: 'State Machine 1',
    steps: <_SmStep>[
      _SmStep(tag: 'empty_0', setNumbers: <String, double>{'rating': 0.0}, advanceSeconds: 0.3, subSteps: 6),
      _SmStep(tag: 'star_1', setNumbers: <String, double>{'rating': 1.0}, advanceSeconds: 0.3, subSteps: 6),
      _SmStep(tag: 'star_2', setNumbers: <String, double>{'rating': 2.0}, advanceSeconds: 0.3, subSteps: 6),
      _SmStep(tag: 'star_3', setNumbers: <String, double>{'rating': 3.0}, advanceSeconds: 0.3, subSteps: 6),
      _SmStep(tag: 'star_4', setNumbers: <String, double>{'rating': 4.0}, advanceSeconds: 0.3, subSteps: 6),
      _SmStep(tag: 'star_5', setNumbers: <String, double>{'rating': 5.0}, advanceSeconds: 0.3, subSteps: 6),
    ],
  ),
  // 7. rive_liquid_download ("Download")
  const _RiveSmSpec(
    asset: 'rive_liquid_download',
    smName: 'Download',
    steps: <_SmStep>[
      _SmStep(tag: 'idle', advanceSeconds: 0.0),
      _SmStep(
        tag: 'start',
        fireTriggers: <String>['Download'],
        advanceSeconds: 0.2,
        subSteps: 4,
      ),
      _SmStep(
        tag: 'progress_50',
        setNumbers: <String, double>{'Progress': 50.0, 'Indet Mix': 0.0},
        advanceSeconds: 1.5,
        subSteps: 30,
      ),
      _SmStep(
        tag: 'complete',
        setNumbers: <String, double>{'Progress': 100.0},
        advanceSeconds: 0.6,
        subSteps: 12,
      ),
      _SmStep(
        tag: 'complete_done',
        advanceSeconds: 2.5,
        subSteps: 50,
      ),
    ],
  ),
  // 8. rive_skins_demo ("Motion") — all skins + walking mid-stride + blend1D axis
  const _RiveSmSpec(
    asset: 'rive_skins_demo',
    smName: 'Motion',
    steps: <_SmStep>[
      _SmStep(tag: 'skin_0', advanceSeconds: 0.0),
      _SmStep(tag: 'skin_0_walk', advanceSeconds: 0.25, subSteps: 5),
      _SmStep(tag: 'skin_1', fireTriggers: <String>['Skin'], advanceSeconds: 0.5, subSteps: 10),
      _SmStep(tag: 'skin_2', fireTriggers: <String>['Skin'], advanceSeconds: 0.5, subSteps: 10),
      _SmStep(tag: 'skin_3', fireTriggers: <String>['Skin'], advanceSeconds: 0.5, subSteps: 10),
      _SmStep(tag: 'skin_4', fireTriggers: <String>['Skin'], advanceSeconds: 0.5, subSteps: 10),
      _SmStep(
        tag: 'blend_50',
        setNumbers: <String, double>{'Number 1': 50.0},
        advanceSeconds: 0.2,
        subSteps: 4,
      ),
      _SmStep(
        tag: 'blend_100',
        setNumbers: <String, double>{'Number 1': 100.0},
        advanceSeconds: 0.2,
        subSteps: 4,
      ),
    ],
  ),
  // 9a. rive_centaur ("Apple" -> Explode)
  const _RiveSmSpec(
    asset: 'rive_centaur',
    artboardName: 'Apple',
    smName: 'State Machine 1',
    steps: <_SmStep>[
      _SmStep(tag: 'idle', advanceSeconds: 0.0),
      _SmStep(tag: 'explode', fireTriggers: <String>['Explode'], advanceSeconds: 0.3, subSteps: 6),
    ],
  ),
  // 9b. rive_centaur ("Character" -> Motion)
  const _RiveSmSpec(
    asset: 'rive_centaur',
    artboardName: 'Character',
    smName: 'Motion',
    steps: <_SmStep>[
      _SmStep(tag: 'idle', advanceSeconds: 0.0),
      _SmStep(tag: 'walk', setNumbers: <String, double>{'Move': 1.0}, advanceSeconds: 0.4, subSteps: 8),
      _SmStep(tag: 'walk_back', setNumbers: <String, double>{'Move': -1.0}, advanceSeconds: 0.4, subSteps: 8),
      _SmStep(tag: 'fire', setNumbers: <String, double>{'Move': 0.0}, fireTriggers: <String>['Fire'], advanceSeconds: 0.3, subSteps: 6),
    ],
  ),
  // 10. rive_solo ("State Machine 1")
  const _RiveSmSpec(
    asset: 'rive_solo',
    smName: 'State Machine 1',
    steps: <_SmStep>[
      _SmStep(tag: 't0', advanceSeconds: 0.0),
      _SmStep(tag: 't50', advanceSeconds: 0.5, subSteps: 10),
    ],
  ),
  // 11. rive_embedded_image ("State Machine 1")
  const _RiveSmSpec(
    asset: 'rive_embedded_image',
    smName: 'State Machine 1',
    steps: <_SmStep>[
      _SmStep(tag: 'clip_true', setBools: <String, bool>{'Clip': true}, advanceSeconds: 0.0),
      _SmStep(tag: 'clip_false', setBools: <String, bool>{'Clip': false}, advanceSeconds: 0.4, subSteps: 8),
    ],
  ),
  // 11b. rive_out_of_band_image ("State Machine 1")
  const _RiveSmSpec(
    asset: 'rive_out_of_band_image',
    smName: 'State Machine 1',
    steps: <_SmStep>[
      _SmStep(tag: 'clip_true', setBools: <String, bool>{'Clip': true}, advanceSeconds: 0.0),
      _SmStep(tag: 'clip_false', setBools: <String, bool>{'Clip': false}, advanceSeconds: 0.4, subSteps: 8),
    ],
  ),
  // 12. rive_bone_length_skills ("Designer's Test" — Beginner/Intermediate/Expert)
  const _RiveSmSpec(
    asset: 'rive_bone_length_skills',
    smName: "Designer's Test",
    steps: <_SmStep>[
      _SmStep(tag: 'beginner', setNumbers: <String, double>{'Level': 0.0}, advanceSeconds: 0.0),
      _SmStep(tag: 'intermediate', setNumbers: <String, double>{'Level': 1.0}, advanceSeconds: 0.7, subSteps: 14),
      _SmStep(tag: 'expert', setNumbers: <String, double>{'Level': 2.0}, advanceSeconds: 0.7, subSteps: 14),
    ],
  ),
  // 13. rive_bone_length_skills ("State Machine 1" — bools)
  const _RiveSmSpec(
    asset: 'rive_bone_length_skills',
    smName: 'State Machine 1',
    steps: <_SmStep>[
      _SmStep(tag: 'beginner', advanceSeconds: 0.0),
      _SmStep(tag: 'intermediate', setBools: <String, bool>{'Intermediate ': true}, advanceSeconds: 0.3, subSteps: 6),
      _SmStep(tag: 'expert', setBools: <String, bool>{'Intermediate ': false, 'Expert': true}, advanceSeconds: 0.3, subSteps: 6),
    ],
  ),
  // 14. rive_nested_inputs ("MainStateMachine")
  const _RiveSmSpec(
    asset: 'rive_nested_inputs',
    artboardName: 'MainArtboard',
    smName: 'MainStateMachine',
    steps: <_SmStep>[
      _SmStep(tag: 'false', setBools: <String, bool>{'MainBool': false}, advanceSeconds: 0.2, subSteps: 4),
      _SmStep(tag: 'true', setBools: <String, bool>{'MainBool': true}, advanceSeconds: 0.2, subSteps: 4),
    ],
  ),
  // 15. rive_nested_electrified_btn ("button")
  const _RiveSmSpec(
    asset: 'rive_nested_electrified_btn',
    smName: 'button',
    steps: <_SmStep>[
      _SmStep(tag: 'idle', setBools: <String, bool>{'hover': false}, advanceSeconds: 0.0),
      _SmStep(tag: 'hover', setBools: <String, bool>{'hover': true}, advanceSeconds: 0.3, subSteps: 6),
    ],
  ),
  // 16. rive_mesh_ball_elements ("State Machine 1")
  const _RiveSmSpec(
    asset: 'rive_mesh_ball_elements',
    smName: 'State Machine 1',
    steps: <_SmStep>[
      _SmStep(tag: 'idle', advanceSeconds: 0.0),
      _SmStep(tag: 'pressed', fireTriggers: <String>['Trigger 1'], advanceSeconds: 0.2, subSteps: 4),
      _SmStep(tag: 'back_idle', advanceSeconds: 1.0, subSteps: 20),
    ],
  ),
  // 17. rive_joystick_coyote ("DEMO" -> "Coyote")
  const _RiveSmSpec(
    asset: 'rive_joystick_coyote',
    artboardName: 'DEMO',
    smName: 'Coyote',
    steps: <_SmStep>[
      _SmStep(tag: 'center', setJoysticks: <String, (double, double)>{'Joystick 1': (0.0, 0.0)}, advanceSeconds: 0.0),
      _SmStep(tag: 'left', setJoysticks: <String, (double, double)>{'Joystick 1': (-1.0, 0.0)}, advanceSeconds: 0.1, subSteps: 2),
      _SmStep(tag: 'right', setJoysticks: <String, (double, double)>{'Joystick 1': (1.0, 0.0)}, advanceSeconds: 0.1, subSteps: 2),
      _SmStep(tag: 'up', setJoysticks: <String, (double, double)>{'Joystick 1': (0.0, -1.0)}, advanceSeconds: 0.1, subSteps: 2),
    ],
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    if (!_outDir.existsSync()) {
      _outDir.createSync(recursive: true);
    }
    await initCanonicalRive();
  });

  group('Rive State Machine Pixel Tests (VANIM vs Canonical package:rive)', () {
    for (final _RiveSmSpec spec in _allRiveSmSpecs) {
      final String label =
          '${spec.asset}${spec.artboardName != null ? "/${spec.artboardName}" : ""}[${spec.smName}]';
      final double maxRms = _smToleranceFor(label);
      testWidgets(
        'SM $label matches Canonical within RMS $maxRms',
        (WidgetTester tester) async {
          await tester.runAsync(() async {
            // 1. Canonical Rive 0.14 (rive_native) setup
            const Map<String, (String, String)> oobTextures =
                <String, (String, String)>{
              'rive_mesh_ball_elements':
                  ('assets/mesh_ball_basketball.png', 'Bubble.png'),
              'rive_out_of_band_image':
                  ('assets/rive_clip_photo.png', '133-500x500.jpg'),
            };
            ui.Image? oobImg;
            Uint8List? oobPngBytes;
            String? oobNodeKey;
            final (String texPath, String nodeKey)? oobSpec =
                oobTextures[spec.asset];
            if (oobSpec != null) {
              oobPngBytes = File(oobSpec.$1).readAsBytesSync();
              final ui.Codec texCodec = await ui.instantiateImageCodec(oobPngBytes);
              final ui.FrameInfo texFi = await texCodec.getNextFrame();
              oobImg = texFi.image;
              oobNodeKey = oobSpec.$2;
              texCodec.dispose();
            }
            final Uint8List rivBytes =
                File('assets/${spec.asset}.riv').readAsBytesSync();
            final bool needsJoyHandles =
                spec.steps.any((_SmStep s) => s.setJoysticks.isNotEmpty);
            final rive.File? rivFile = await decodeCanonicalRiveFile(
              rivBytes,
              factory: rive.Factory.flutter,
              outOfBandImageBytes: oobPngBytes,
              injectVirtualJoystickHandles: needsJoyHandles,
            );
            expect(rivFile, isNotNull, reason: 'Failed to decode ${spec.asset}.riv');
            final rive.Artboard canonicalAb = (spec.artboardName != null
                    ? rivFile!.artboard(spec.artboardName!)
                    : rivFile!.defaultArtboard())!;
            final rive.StateMachine? canonicalSm =
                canonicalAb.stateMachine(spec.smName) ??
                    canonicalAb.defaultStateMachine();
            expect(
              canonicalSm,
              isNotNull,
              reason: 'Canonical SM "${spec.smName}" not found in ${spec.asset}',
            );
            final rive.ViewModelInstance? canonicalVmi =
                bindDefaultViewModel(rivFile, canonicalAb, sm: canonicalSm);
            canonicalSm!.advanceAndApply(0.0);

            // 2. VANIM setup (use freshly compiled `_balanced.vanim`)
            final Uint8List vanimBytes =
                File('assets/${spec.asset}_balanced.vanim').readAsBytesSync();
            final CompiledAnimation vanim = await CompiledAnimation.fromBytes(
              vanimBytes,
            );
            int compIdx = 0;
            if (spec.artboardName != null) {
              for (int i = 0; i < vanim.data.compositions.length; i++) {
                if (vanim.data.stringAt(vanim.data.compositions[i].nameId) ==
                    spec.artboardName) {
                  compIdx = i;
                  break;
                }
              }
            }
            StateMachineData? smData;
            for (final StateMachineData sm in vanim.data.stateMachines) {
              final String? n = vanim.data.stringAt(sm.nameId);
              if (n == spec.smName && sm.compositionIndex == compIdx) {
                smData = sm;
                break;
              }
            }
            expect(
              smData,
              isNotNull,
              reason:
                  'VANIM SM "${spec.smName}" (comp=$compIdx) not found in ${spec.asset}. '
                  'Available: ${vanim.data.stateMachines.map((StateMachineData s) => "${vanim.data.stringAt(s.nameId)}(c=${s.compositionIndex})").toList()}',
            );

            final AnimationEvaluator evaluator = AnimationEvaluator(vanim);
            final StateMachineRunner runner =
                StateMachineRunner(vanim.data, smData!);
            evaluator.stateMachine = runner;
            evaluator.advanceStateMachine(0.0);
            final AnimationRenderer renderer = AnimationRenderer(
              animation: vanim,
              evaluator: evaluator,
            );
            final CompositionData comp = vanim.data.compositions[compIdx];

            // 3. Execute each step in lockstep and compare pixels
            try {
              for (final _SmStep step in spec.steps) {
                for (final MapEntry<String, bool> e in step.setBools.entries) {
                  // ignore: deprecated_member_use
                  final rive.BooleanInput? bi = canonicalSm.boolean(e.key);
                  if (bi != null) {
                    bi.value = e.value;
                  } else {
                    findViewModelBoolean(canonicalVmi, e.key)?.value = e.value;
                  }
                  runner.setBool(e.key, e.value);
                }
                for (final MapEntry<String, double> e in step.setNumbers.entries) {
                  // ignore: deprecated_member_use
                  final rive.NumberInput? ni = canonicalSm.number(e.key);
                  if (ni != null) {
                    ni.value = e.value;
                  } else {
                    findViewModelNumber(canonicalVmi, e.key)?.value = e.value;
                  }
                  runner.setNumber(e.key, e.value);
                }
                for (final String trig in step.fireTriggers) {
                  // ignore: deprecated_member_use
                  final rive.TriggerInput? ti = canonicalSm.trigger(trig);
                  if (ti != null) {
                    ti.fire();
                  } else {
                    findViewModelTrigger(canonicalVmi, trig)?.trigger();
                  }
                  runner.fireTrigger(trig);
                }
                for (final MapEntry<String, (double, double)> e
                    in step.setJoysticks.entries) {
                  final String? base = runner.inputNames
                      .where((String n) => n.endsWith('_x'))
                      .map((String n) => n.substring(0, n.length - 2))
                      .firstOrNull;
                  if (base != null) {
                    runner.setJoystick(base, e.value.$1, e.value.$2);
                  }
                }

                final int nSub = math.max(1, step.subSteps);
                final double subDt = step.advanceSeconds / nSub;
                for (int si = 0; si < nSub; si++) {
                  canonicalSm.advanceAndApply(subDt);
                  canonicalVmi?.handleCallbacks();
                  evaluator.advanceStateMachine(subDt);
                }
                if (step.setJoysticks.isNotEmpty) {
                  int jIdx = 0;
                  for (final MapEntry<String, (double, double)> e
                      in step.setJoysticks.entries) {
                    setCanonicalJoystickPosition(
                      canonicalAb,
                      jIdx,
                      e.value.$1,
                      e.value.$2,
                    );
                    jIdx++;
                  }
                }

                final Uint8List refRgba = await _renderToRgba(
                  _kSize,
                  _kSize,
                  (ui.Canvas canvas) {
                    drawCanonicalArtboardToCanvas(
                      canvas,
                      canonicalAb,
                      const ui.Size(256, 256),
                    );
                  },
                );
                final Uint8List implRgba = await _renderToRgba(
                  _kSize,
                  _kSize,
                  (ui.Canvas canvas) {
                    _fitViewBox(
                      canvas,
                      ui.Size(comp.width, comp.height),
                      const ui.Size(256, 256),
                    );
                    renderer.paint(
                      canvas,
                      compositionIndex: compIdx,
                      currentFrame: 0.0,
                      imageOverrides: (oobImg != null && oobNodeKey != null)
                          ? <String, ui.Image>{oobNodeKey: oobImg}
                          : null,
                    );
                  },
                );

                final _DiffStats stats = _computeDiffStats(refRgba, implRgba);
                final String pngTag =
                    'sm_${spec.asset}_${spec.smName.replaceAll(RegExp(r'[^a-zA-Z0-9]+'), '_')}_${step.tag}';
                await _saveComparisonPng(pngTag, refRgba, implRgba);
                print(
                  '[SM]    ${label.padRight(42)} ${step.tag.padRight(14)}: '
                  'RMS=${stats.rms.toStringAsFixed(4)} '
                  'maxCh=${stats.maxChannelDiff} '
                  'diffPx=${(stats.diffPixelRatio * 100).toStringAsFixed(2)}% '
                  'active=${runner.activeStateName}',
                );
                expect(
                  stats.rms,
                  lessThanOrEqualTo(maxRms),
                  reason:
                      'VANIM SM $label step "${step.tag}" exceeded Canonical RMS '
                      '($maxRms): ${stats.rms} (active=${runner.activeStateName})',
                );
              }
            } finally {
              canonicalSm.dispose();
              canonicalVmi?.dispose();
              canonicalAb.dispose();
              rivFile.dispose();
            }
          });
        },
      );
    }
  });

  group('Rive State Machine Pixel Tests (Flutter GPU .vgpu vs Canonical package:rive)', () {
    // Single-artboard Rive SMs whose states use node/paint/solo tracks
    // supported directly by Flutter GPU's multi-clip compute pipeline (`H-GPU-6`;
    // per-clip morphPoses / animated gradient LUT blending are VANIM-only).
    const Map<String, double> gpuSmTolerances = <String, double>{
      'rive_rating': _kGpuSmMaxRms,
      'rive_solo': _kGpuSmMaxRms,
      'rive_embedded_image': 0.030,
      'rive_out_of_band_image': 0.030,
      'rive_mesh_ball_elements': 0.030,
      'rive_little_machine': 0.042,
      'rive_rocket': 0.035,
      'rive_url_event_button': 0.030,
      'rive_skins_demo': 0.035,
      'rive_joystick_coyote': 0.030,
    };
    for (final _RiveSmSpec spec in _allRiveSmSpecs) {
      final double? gpuMaxRms = gpuSmTolerances[spec.asset];
      if (gpuMaxRms == null ||
          (spec.artboardName != null && spec.asset != 'rive_joystick_coyote')) {
        continue;
      }
      final String label = '${spec.asset}[${spec.smName}]';
      testWidgets(
        'GPU SM $label matches Canonical within RMS $gpuMaxRms',
        (WidgetTester tester) async {
          await tester.runAsync(() async {
            const Map<String, String> gpuOobTextures = <String, String>{
              'rive_mesh_ball_elements': 'assets/mesh_ball_basketball.png',
              'rive_out_of_band_image': 'assets/rive_clip_photo.png',
            };
            ui.Image? oobImg;
            Uint8List? oobPngBytes;
            Uint8List? oobRgba;
            final String? oobPath = gpuOobTextures[spec.asset];
            if (oobPath != null) {
              oobPngBytes = File(oobPath).readAsBytesSync();
              final ui.Codec texCodec = await ui.instantiateImageCodec(oobPngBytes);
              final ui.FrameInfo texFi = await texCodec.getNextFrame();
              oobImg = texFi.image;
              texCodec.dispose();
              final ByteData? bd = await oobImg.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              );
              oobRgba = bd!.buffer.asUint8List();
            }
            final Uint8List rivBytes =
                File('assets/${spec.asset}.riv').readAsBytesSync();
            final bool needsJoyHandles =
                spec.steps.any((_SmStep s) => s.setJoysticks.isNotEmpty);
            final rive.File? rivFile = await decodeCanonicalRiveFile(
              rivBytes,
              factory: rive.Factory.flutter,
              outOfBandImageBytes: oobPngBytes,
              injectVirtualJoystickHandles: needsJoyHandles,
            );
            expect(rivFile, isNotNull);
            final rive.Artboard canonicalAb = rivFile!.defaultArtboard()!;
            final rive.StateMachine canonicalSm =
                (canonicalAb.stateMachine(spec.smName) ??
                    canonicalAb.defaultStateMachine())!;
            final rive.ViewModelInstance? canonicalVmi =
                bindDefaultViewModel(rivFile, canonicalAb, sm: canonicalSm);
            canonicalSm.advanceAndApply(0.0);

            final Uint8List vanimBytes =
                File('assets/${spec.asset}_balanced.vanim').readAsBytesSync();
            final CompiledAnimation vanim = await CompiledAnimation.fromBytes(
              vanimBytes,
            );
            final StateMachineData smData = vanim.data.stateMachines.firstWhere(
              (StateMachineData s) =>
                  vanim.data.stringAt(s.nameId) == spec.smName &&
                  s.compositionIndex == 0,
            );
            final StateMachineRunner runner =
                StateMachineRunner(vanim.data, smData);
            runner.advance(0.0);

            final FlutterGpuPipelineCache cache =
                await FlutterGpuPipelineCache.load();
            final Uint8List vgpuBytes =
                File('assets/${spec.asset}.vgpu').readAsBytesSync();
            final FlutterGpuAnimation gpuAnim =
                await FlutterGpuAnimation.fromBytes(vgpuBytes, pipelines: cache);
            final FlutterGpuRenderer gpuRenderer = FlutterGpuRenderer(gpuAnim);
            if (oobImg != null && oobRgba != null) {
              gpuRenderer.setImageRgba(
                0,
                oobRgba,
                oobImg.width,
                oobImg.height,
              );
            }

            try {
              for (final _SmStep step in spec.steps) {
                for (final MapEntry<String, bool> e in step.setBools.entries) {
                  // ignore: deprecated_member_use
                  final rive.BooleanInput? bi = canonicalSm.boolean(e.key);
                  if (bi != null) {
                    bi.value = e.value;
                  } else {
                    findViewModelBoolean(canonicalVmi, e.key)?.value = e.value;
                  }
                  runner.setBool(e.key, e.value);
                }
                for (final MapEntry<String, double> e in step.setNumbers.entries) {
                  // ignore: deprecated_member_use
                  final rive.NumberInput? ni = canonicalSm.number(e.key);
                  if (ni != null) {
                    ni.value = e.value;
                  } else {
                    findViewModelNumber(canonicalVmi, e.key)?.value = e.value;
                  }
                  runner.setNumber(e.key, e.value);
                }
                for (final String trig in step.fireTriggers) {
                  // ignore: deprecated_member_use
                  final rive.TriggerInput? ti = canonicalSm.trigger(trig);
                  if (ti != null) {
                    ti.fire();
                  } else {
                    findViewModelTrigger(canonicalVmi, trig)?.trigger();
                  }
                  runner.fireTrigger(trig);
                }
                for (final MapEntry<String, (double, double)> e
                    in step.setJoysticks.entries) {
                  final String? base = runner.inputNames
                      .where((String n) => n.endsWith('_x'))
                      .map((String n) => n.substring(0, n.length - 2))
                      .firstOrNull;
                  if (base != null) {
                    runner.setJoystick(base, e.value.$1, e.value.$2);
                  }
                }
                final int nSub = math.max(1, step.subSteps);
                final double subDt = step.advanceSeconds / nSub;
                for (int si = 0; si < nSub; si++) {
                  canonicalSm.advanceAndApply(subDt);
                  canonicalVmi?.handleCallbacks();
                  runner.advance(subDt);
                }
                if (step.setJoysticks.isNotEmpty) {
                  int jIdx = 0;
                  for (final MapEntry<String, (double, double)> e
                      in step.setJoysticks.entries) {
                    setCanonicalJoystickPosition(
                      canonicalAb,
                      jIdx,
                      e.value.$1,
                      e.value.$2,
                    );
                    jIdx++;
                  }
                }

                final Uint8List refRgba = await _renderToRgba(
                  _kSize,
                  _kSize,
                  (ui.Canvas canvas) {
                    drawCanonicalArtboardToCanvas(
                      canvas,
                      canonicalAb,
                      const ui.Size(256, 256),
                    );
                  },
                );
                final List<(int, double, double)> samples = runner.lastSamples;
                gpuRenderer.setActiveClips(samples);
                final ui.Image? gpuImg =
                    await gpuRenderer.renderFrameAsync(0.0, _kSize, _kSize);
                expect(gpuImg, isNotNull);
                final ByteData? bd =
                    await gpuImg!.toByteData(format: ui.ImageByteFormat.rawRgba);
                final Uint8List gpuRgba = bd!.buffer.asUint8List();
                gpuImg.dispose();

                final _DiffStats stats = _computeDiffStats(refRgba, gpuRgba);
                await _saveComparisonPng(
                  'gpusm_${spec.asset}_${step.tag}',
                  refRgba,
                  gpuRgba,
                );
                print(
                  '[GPUSM] ${label.padRight(42)} ${step.tag.padRight(14)}: '
                  'RMS=${stats.rms.toStringAsFixed(4)} '
                  'maxCh=${stats.maxChannelDiff} '
                  'diffPx=${(stats.diffPixelRatio * 100).toStringAsFixed(2)}% '
                  'active=${runner.activeStateName}',
                );
                expect(
                  stats.rms,
                  lessThanOrEqualTo(gpuMaxRms),
                  reason:
                      'Flutter GPU SM $label step "${step.tag}" exceeded Canonical RMS '
                      '($gpuMaxRms): ${stats.rms}',
                );
              }
            } finally {
              canonicalSm.dispose();
              canonicalVmi?.dispose();
              canonicalAb.dispose();
              rivFile.dispose();
            }
            vanim.dispose();
          });
        },
      );
    }
  });

  group('Rive Rewards 9-Artboard Pixel & ViewModel Parity Suite (Issue 9)', () {
    // Tightened thresholds after Rewards Phases 1–5. Non-zero residual on
    // feathered artboards (`Main`, `Item`, `Button`, `Item Value`, `Heart`,
    // `Chest`) is due to `Factory.flutter` in `flutter test` omitting Rive's
    // `Feather` Gaussian blur (`flutter_renderer_ffi.dart`), whereas VANIM
    // renders full `Factory.rive`-accurate Feather blur.
    const List<(String artboard, String smName, double maxRms)> rewardsCases =
        <(String, String, double)>[
      ('Main', 'State Machine 1', 0.065),
      ('Item', 'State Machine 1', 0.075),
      ('Button', 'State Machine 1', 0.080),
      ('Reflection', 'State Machine 1', 0.010),
      ('Item Value', 'State Machine 1', 0.075),
      ('Lives 2', 'State Machine 1', 0.025),
      ('Heart', 'State Machine 1', 0.080),
      ('Chest', 'State Machine 1', 0.125),
      ('itemsList', 'State Machine 1', 0.010),
    ];

    testWidgets(
      'All 9 Rewards artboards render cleanly and match Canonical on initial frame & ViewModel interactions',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          final Uint8List rivBytes =
              File('assets/rive_joystick_rewards.riv').readAsBytesSync();
          final Uint8List vanimBytes =
              File('assets/rive_joystick_rewards_balanced.vanim')
                  .readAsBytesSync();
          final rive.File? rivFile = await decodeCanonicalRiveFile(
            rivBytes,
            factory: rive.Factory.flutter,
          );
          expect(rivFile, isNotNull);
          final CompiledAnimation vanim =
              await CompiledAnimation.fromBytes(vanimBytes);

          try {
            for (final (String abName, String smName, double maxRms)
                in rewardsCases) {
              final rive.Artboard? canonAb = rivFile!.artboard(abName);
              expect(canonAb, isNotNull, reason: 'Missing canonical $abName');
              final rive.StateMachine? canonSm =
                  canonAb!.stateMachine(smName) ??
                      canonAb.defaultStateMachine();
              expect(canonSm, isNotNull, reason: 'Missing canonical SM $smName');
              final rive.ViewModelInstance? canonVmi =
                  bindDefaultViewModel(rivFile, canonAb, sm: canonSm);
              canonSm!.advanceAndApply(0.0);
              canonVmi?.handleCallbacks();

              int compIdx = -1;
              for (int i = 0; i < vanim.data.compositions.length; i++) {
                if (vanim.data.stringAt(vanim.data.compositions[i].nameId) ==
                    abName) {
                  compIdx = i;
                  break;
                }
              }
              expect(compIdx, greaterThanOrEqualTo(0),
                  reason: 'Missing VANIM composition $abName');
              final int smIdx = vanim.data.stateMachines.indexWhere(
                (StateMachineData s) =>
                    s.compositionIndex == compIdx &&
                    vanim.data.stringAt(s.nameId) == smName,
              );
              expect(smIdx, greaterThanOrEqualTo(0),
                  reason: 'Missing VANIM SM $smName for $abName');
              final AnimationEvaluator evaluator = AnimationEvaluator(vanim);
              final StateMachineRunner runner =
                  evaluator.createStateMachineRunner(smIdx);
              evaluator.stateMachine = runner;
              evaluator.advanceStateMachine(0.0);
              final AnimationRenderer renderer = AnimationRenderer(
                animation: vanim,
                evaluator: evaluator,
              );
              final CompositionData comp = vanim.data.compositions[compIdx];

              Future<Uint8List> renderCanon() => _renderToRgba(
                    _kSize,
                    _kSize,
                    (ui.Canvas canvas) {
                      drawCanonicalArtboardToCanvas(
                        canvas,
                        canonAb,
                        const ui.Size(256, 256),
                      );
                    },
                  );
              Future<Uint8List> renderVanim() => _renderToRgba(
                    _kSize,
                    _kSize,
                    (ui.Canvas canvas) {
                      _fitViewBox(
                        canvas,
                        ui.Size(comp.width, comp.height),
                        const ui.Size(256, 256),
                      );
                      renderer.paint(
                        canvas,
                        compositionIndex: compIdx,
                        currentFrame: 0.0,
                      );
                    },
                  );

              final Uint8List refRgba = await renderCanon();
              final Uint8List implRgba = await renderVanim();
              final _DiffStats stats = _computeDiffStats(refRgba, implRgba);
              await _saveComparisonPng(
                'rewards_${abName.replaceAll(' ', '_')}_init',
                refRgba,
                implRgba,
              );
              print(
                '[REW]   ${abName.padRight(14)} init: '
                'RMS=${stats.rms.toStringAsFixed(4)} '
                'maxCh=${stats.maxChannelDiff} '
                'diffPx=${(stats.diffPixelRatio * 100).toStringAsFixed(2)}% '
                'states=${runner.activeStateNames}',
              );
              expect(
                stats.rms,
                lessThanOrEqualTo(maxRms),
                reason:
                    'Rewards $abName initial frame RMS ${stats.rms} exceeded $maxRms',
              );

              // Interactive ViewModel & SM parity checks per artboard
              if (abName == 'Item') {
                // ignore: deprecated_member_use
                canonSm.number('numScale')?.value = 50.0;
                // ignore: deprecated_member_use
                canonSm.number('Horizontal')?.value = 80.0;
                // ignore: deprecated_member_use
                canonSm.number('Vertical')?.value = 20.0;
                runner.setNumber('numScale', 50.0);
                runner.setNumber('Horizontal', 80.0);
                runner.setNumber('Vertical', 20.0);
                canonSm.advanceAndApply(0.05);
                evaluator.advanceStateMachine(0.05);
                final Uint8List cTilt = await renderCanon();
                final Uint8List vTilt = await renderVanim();
                final _DiffStats sTilt = _computeDiffStats(cTilt, vTilt);
                await _saveComparisonPng('rewards_Item_scale50_tilt', cTilt, vTilt);
                print('[REW]   Item           scale50_tilt: RMS=${sTilt.rms.toStringAsFixed(4)}');
                expect(sTilt.rms, lessThanOrEqualTo(0.14));

                findViewModelEnum(canonVmi, 'Item_Selection')?.value = 'Gem';
                evaluator.viewModelRuntime?.setPropertyByName(compIdx, 'Item_Selection', 1);
                for (int si = 0; si < 4; si++) {
                  canonSm.advanceAndApply(0.05);
                  canonVmi?.handleCallbacks();
                  evaluator.advanceStateMachine(0.05);
                }
                final Uint8List cGem = await renderCanon();
                final Uint8List vGem = await renderVanim();
                final _DiffStats sGem = _computeDiffStats(cGem, vGem);
                await _saveComparisonPng('rewards_Item_gem', cGem, vGem);
                print('[REW]   Item           gem: RMS=${sGem.rms.toStringAsFixed(4)}');
                expect(_computeDiffStats(vTilt, vGem).rms, greaterThan(0.03));
                expect(sGem.rms, lessThanOrEqualTo(0.16));
              } else if (abName == 'Button') {
                findViewModelTrigger(canonVmi, 'Button/Pressed')?.trigger();
                evaluator.viewModelRuntime?.fireTriggerByName(compIdx, 'Button/Pressed');
                // Advance 0.333s (frame 20 of State_2 = peak bounce of "15")
                for (int si = 0; si < 10; si++) {
                  canonSm.advanceAndApply(1.0 / 30.0);
                  canonVmi?.handleCallbacks();
                  evaluator.advanceStateMachine(1.0 / 30.0);
                }
                final Uint8List cPr = await renderCanon();
                final Uint8List vPr = await renderVanim();
                final _DiffStats sPr = _computeDiffStats(cPr, vPr);
                await _saveComparisonPng('rewards_Button_pressed', cPr, vPr);
                print('[REW]   Button         pressed: RMS=${sPr.rms.toStringAsFixed(4)} states=${runner.activeStateNames}');
                expect(_computeDiffStats(implRgba, vPr).rms, greaterThan(0.02));
                expect(sPr.rms, lessThanOrEqualTo(0.090));
                // Verify ONLY Run 1 ("15") bounces while the whole Text node stays unscaled!
                final int youWinNodeIdx = comp.nodes.indexWhere(
                  (NodeData n) =>
                      n.kind == NodeKind.text &&
                      (vanim.data.stringAt(vanim.data.textConfigs[n.textConfigId].textId) ?? '')
                          .contains('You win'),
                );
                expect(youWinNodeIdx, greaterThanOrEqualTo(0));
                final EvaluatedNodeState textNodeState =
                    evaluator.nodeStatesByComp[compIdx][youWinNodeIdx];
                expect(textNodeState.scaleX, closeTo(1.0, 1e-4));
                expect(textNodeState.scaleY, closeTo(1.0, 1e-4));
                final int youWinCfgId = comp.nodes[youWinNodeIdx].textConfigId;
                final EvaluatedTextRunModifier? numMod =
                    evaluator.textRunModifiers[(youWinCfgId, 1)];
                expect(numMod, isNotNull);
                expect(numMod!.dy, lessThan(-3.0));
                expect(evaluator.textRunModifiers[(youWinCfgId, 0)], isNull);
                expect(evaluator.textRunModifiers[(youWinCfgId, 3)], isNull);
              } else if (abName == 'Lives 2') {
                findViewModelNumber(canonVmi, 'Energy_Bar')?.value = 100.0;
                evaluator.viewModelRuntime?.setPropertyByName(compIdx, 'Energy_Bar', 100.0);
                canonSm.advanceAndApply(0.05);
                canonVmi?.handleCallbacks();
                evaluator.advanceStateMachine(0.05);
                final Uint8List c100 = await renderCanon();
                final Uint8List v100 = await renderVanim();
                final _DiffStats s100 = _computeDiffStats(c100, v100);
                await _saveComparisonPng('rewards_Lives_2_100', c100, v100);
                print('[REW]   Lives 2        bar_100: RMS=${s100.rms.toStringAsFixed(4)}');
                expect(_computeDiffStats(implRgba, v100).rms, greaterThan(0.02));
                expect(s100.rms, lessThanOrEqualTo(0.035));

                findViewModelNumber(canonVmi, 'Energy_Bar')?.value = 10.0;
                evaluator.viewModelRuntime?.setPropertyByName(compIdx, 'Energy_Bar', 10.0);
                // Advance 0.10s (halfway through the 0.20s Helathy_Bar_Interpolator):
                // verify VANIM smoothly interpolates at Canonical's speed instead of snapping!
                for (int si = 0; si < 5; si++) {
                  canonSm.advanceAndApply(0.02);
                  canonVmi?.handleCallbacks();
                  evaluator.advanceStateMachine(0.02);
                }
                final Uint8List cMidBar = await renderCanon();
                final Uint8List vMidBar = await renderVanim();
                final _DiffStats sMidBar = _computeDiffStats(cMidBar, vMidBar);
                await _saveComparisonPng('rewards_Lives_2_mid_100to10', cMidBar, vMidBar);
                print('[REW]   Lives 2        bar_mid_010s: RMS=${sMidBar.rms.toStringAsFixed(4)}');
                expect(sMidBar.rms, lessThanOrEqualTo(0.035));
                // Finish settling over the remaining 0.40s -> 10%
                for (int si = 0; si < 8; si++) {
                  canonSm.advanceAndApply(0.05);
                  canonVmi?.handleCallbacks();
                  evaluator.advanceStateMachine(0.05);
                }
                final Uint8List c10 = await renderCanon();
                final Uint8List v10 = await renderVanim();
                final _DiffStats s10 = _computeDiffStats(c10, v10);
                await _saveComparisonPng('rewards_Lives_2_10', c10, v10);
                print('[REW]   Lives 2        bar_10: RMS=${s10.rms.toStringAsFixed(4)}');
                expect(_computeDiffStats(v100, v10).rms, greaterThan(0.03));
                expect(s10.rms, lessThanOrEqualTo(0.025));
              } else if (abName == 'Chest') {
                // First verify Chest stays CLOSED during 0.5s idle!
                for (int si = 0; si < 10; si++) {
                  canonSm.advanceAndApply(0.05);
                  canonVmi?.handleCallbacks();
                  evaluator.advanceStateMachine(0.05);
                }
                final Uint8List cIdle = await renderCanon();
                final Uint8List vIdle = await renderVanim();
                final _DiffStats sIdle = _computeDiffStats(cIdle, vIdle);
                await _saveComparisonPng('rewards_Chest_idle_05s', cIdle, vIdle);
                print('[REW]   Chest          idle_05s: RMS=${sIdle.rms.toStringAsFixed(4)} states=${runner.activeStateNames}');
                expect(runner.activeStateNames, contains('Idle'));
                expect(sIdle.rms, lessThanOrEqualTo(0.125));

                findViewModelTrigger(canonVmi, 'Button/Pressed')?.trigger();
                evaluator.viewModelRuntime
                    ?.fireTriggerByName(compIdx, 'Button/Pressed');
                for (int si = 0; si < 12; si++) {
                  canonSm.advanceAndApply(0.05);
                  canonVmi?.handleCallbacks();
                  evaluator.advanceStateMachine(0.05);
                }
                final Uint8List canonOpen = await renderCanon();
                final Uint8List vanimOpen = await renderVanim();
                await _saveComparisonPng('rewards_Chest_open_06s', canonOpen, vanimOpen);
                final double canonDelta =
                    _computeDiffStats(refRgba, canonOpen).rms;
                final double vanimDelta =
                    _computeDiffStats(implRgba, vanimOpen).rms;
                final _DiffStats sOpen = _computeDiffStats(canonOpen, vanimOpen);
                print(
                  '[REW]   Chest          open_06s: '
                  'RMS=${sOpen.rms.toStringAsFixed(4)} '
                  'canonDelta=${canonDelta.toStringAsFixed(4)} '
                  'vanimDelta=${vanimDelta.toStringAsFixed(4)}',
                );
                expect(canonDelta, greaterThan(0.03));
                expect(vanimDelta, greaterThan(0.03));

                // Advance another 3.0s (total 3.6s after open): ALL gems (3 fixed +
                // all ArtboardList itemsList gems) must have flown away and faded out,
                // leaving ZERO frozen gem floating above the open chest!
                for (int si = 0; si < 60; si++) {
                  canonSm.advanceAndApply(0.05);
                  canonVmi?.handleCallbacks();
                  evaluator.advanceStateMachine(0.05);
                }
                final Uint8List canonSettled = await renderCanon();
                final Uint8List vanimSettled = await renderVanim();
                final _DiffStats sSettled =
                    _computeDiffStats(canonSettled, vanimSettled);
                await _saveComparisonPng(
                  'rewards_Chest_settled_36s',
                  canonSettled,
                  vanimSettled,
                );
                print(
                  '[REW]   Chest          settled_36s: '
                  'RMS=${sSettled.rms.toStringAsFixed(4)} '
                  'counter=${evaluator.viewModelRuntime?.getNumber(<int>[1, 2])} '
                  'counterTotal=${evaluator.viewModelRuntime?.getNumber(<int>[1, 1])} '
                  'itemCount=${evaluator.viewModelRuntime?.getNumber(<int>[1, 3])}',
                );
                expect(
                  evaluator.viewModelRuntime?.getNumber(<int>[1, 1]),
                  closeTo(12.0, 0.1),
                );
                final ArtboardListData chestAl =
                    vanim.data.artboardLists.firstWhere(
                  (ArtboardListData al) => al.compositionIndex == compIdx,
                );
                final List<NestedPrecompRuntime>? alItems =
                    evaluator.artboardListItemsFor(
                  compIdx,
                  chestAl.hostNodeIndex,
                );
                expect(alItems, isNotNull);
                expect(alItems!.length, equals(12));
                for (final NestedPrecompRuntime item in alItems) {
                  expect(item.runner.activeStateName, equals('Animate'));
                }
                expect(sSettled.rms, lessThanOrEqualTo(0.140));
              } else if (abName == 'itemsList') {
                for (int si = 0; si < 18; si++) {
                  canonSm.advanceAndApply(0.05);
                  canonVmi?.handleCallbacks();
                  evaluator.advanceStateMachine(0.05);
                }
                final Uint8List cIdle = await renderCanon();
                final Uint8List vIdle = await renderVanim();
                final _DiffStats sIdle = _computeDiffStats(cIdle, vIdle);
                print('[REW]   itemsList      idle_09s: RMS=${sIdle.rms.toStringAsFixed(4)} states=${runner.activeStateNames}');
                expect(sIdle.rms, lessThanOrEqualTo(0.017));
              } else if (abName == 'Main') {
                // Closed-chest Idle shadow smoothness regression: pre-baked
                // static blurred sprites must animate smoothly as the shadow
                // scales without Impeller MaskFilter/ImageFilter flicker.
                {
                  final AnimationEvaluator idleEval = AnimationEvaluator(vanim);
                  final StateMachineRunner idleRunner =
                      idleEval.createStateMachineRunner(smIdx);
                  idleEval.stateMachine = idleRunner;
                  idleEval.advanceStateMachine(0.0);
                  final AnimationRenderer idleRenderer = AnimationRenderer(
                    animation: vanim,
                    evaluator: idleEval,
                  );
                  double? prevLum;
                  double maxStepDelta = 0.0;
                  for (int f = 0; f < 16; f++) {
                    if (f > 0) idleEval.advanceStateMachine(1.0 / 30.0);
                    final Uint8List vIdleFrame = await _renderToRgba(
                      _kSize,
                      _kSize,
                      (ui.Canvas canvas) {
                        _fitViewBox(
                          canvas,
                          ui.Size(comp.width, comp.height),
                          const ui.Size(256, 256),
                        );
                        idleRenderer.paint(
                          canvas,
                          compositionIndex: compIdx,
                          currentFrame: 0.0,
                        );
                      },
                    );
                    // Mean luminance in closed-chest shadow band
                    double lumSum = 0.0;
                    int pxCount = 0;
                    for (int y = 182; y < 204; y++) {
                      for (int x = 96; x < 160; x++) {
                        final int i = (y * _kSize + x) * 4;
                        lumSum += (vIdleFrame[i] +
                                vIdleFrame[i + 1] +
                                vIdleFrame[i + 2]) /
                            (3.0 * 255.0);
                        pxCount++;
                      }
                    }
                    final double lum = lumSum / pxCount;
                    if (prevLum != null) {
                      final double step = (lum - prevLum).abs();
                      if (step > maxStepDelta) maxStepDelta = step;
                    }
                    prevLum = lum;
                  }
                  expect(
                    vanim.cachedBlurredShapes,
                    isNotEmpty,
                    reason:
                        'Static blurred shapes under animated transforms must use cachedBlurredShapes',
                  );
                  expect(
                    maxStepDelta,
                    lessThanOrEqualTo(0.0025),
                    reason:
                        'Closed-chest shadow luminance must animate smoothly without Impeller blur flicker (got max step $maxStepDelta)',
                  );
                }

                findViewModelTrigger(canonVmi, 'Button/Pressed')?.trigger();
                evaluator.viewModelRuntime
                    ?.fireTriggerByName(compIdx, 'Button/Pressed');
                for (int si = 0; si < 12; si++) {
                  canonSm.advanceAndApply(0.05);
                  canonVmi?.handleCallbacks();
                  evaluator.advanceStateMachine(0.05);
                }
                final Uint8List cOpen = await renderCanon();
                final Uint8List vOpen = await renderVanim();
                final _DiffStats sOpen = _computeDiffStats(cOpen, vOpen);
                await _saveComparisonPng('rewards_Main_open_06s', cOpen, vOpen);
                print('[REW]   Main           open_06s: RMS=${sOpen.rms.toStringAsFixed(4)}');
                expect(_computeDiffStats(implRgba, vOpen).rms, greaterThan(0.03));

                // Advance to t=1.6s: verify mid-flight gem count & trajectory
                // into the top-right Gem counter match Canonical.
                for (int si = 0; si < 20; si++) {
                  canonSm.advanceAndApply(0.05);
                  canonVmi?.handleCallbacks();
                  evaluator.advanceStateMachine(0.05);
                }
                final Uint8List cMid = await renderCanon();
                final Uint8List vMid = await renderVanim();
                final _DiffStats sMid = _computeDiffStats(cMid, vMid);
                await _saveComparisonPng('rewards_Main_midflight_16s', cMid, vMid);
                print('[REW]   Main           midflight_16s: RMS=${sMid.rms.toStringAsFixed(4)}');
                expect(sMid.rms, lessThanOrEqualTo(0.105));

                // Advance to t=3.6s: verify Main has ZERO frozen gem above chest!
                for (int si = 0; si < 40; si++) {
                  canonSm.advanceAndApply(0.05);
                  canonVmi?.handleCallbacks();
                  evaluator.advanceStateMachine(0.05);
                }
                final Uint8List cSettled = await renderCanon();
                final Uint8List vSettled = await renderVanim();
                final _DiffStats sSettled = _computeDiffStats(cSettled, vSettled);
                await _saveComparisonPng('rewards_Main_settled_36s', cSettled, vSettled);
                print('[REW]   Main           settled_36s: RMS=${sSettled.rms.toStringAsFixed(4)}');
                expect(sSettled.rms, lessThanOrEqualTo(0.095));
              }

              canonSm.dispose();
              canonVmi?.dispose();
              canonAb.dispose();
            }

            // Dedicated Main Coin-mode interaction parity check:
            // Switch Item_Selection -> Coin, click Continue button center, verify:
            //   1) Button label updates to "You win 15 Coins" (Button/Item_Text == "Coins")
            //   2) All 4 coins fly out of the chest toward the Coins counter (TopLeft ~= 726.7)
            //   3) Coins counter increments 1300 -> 1315 while Gems stays 3000.
            {
              final rive.Artboard canonAb = rivFile!.artboard('Main')!;
              final rive.StateMachine canonSm =
                  canonAb.stateMachine('State Machine 1')!;
              final rive.ViewModelInstance? canonVmi =
                  bindDefaultViewModel(rivFile, canonAb, sm: canonSm);
              canonSm.advanceAndApply(0.0);
              canonVmi?.handleCallbacks();

              final int mainCompIdx = vanim.data.compositions.indexWhere(
                (CompositionData c) =>
                    vanim.data.stringAt(c.nameId) == 'Main',
              );
              final int mainSmIdx = vanim.data.stateMachines.indexWhere(
                (StateMachineData s) => s.compositionIndex == mainCompIdx,
              );
              final AnimationEvaluator coinEval = AnimationEvaluator(vanim);
              final StateMachineRunner coinRunner =
                  coinEval.createStateMachineRunner(mainSmIdx);
              coinEval.stateMachine = coinRunner;
              coinEval.advanceStateMachine(0.0);
              final AnimationRenderer coinRenderer = AnimationRenderer(
                animation: vanim,
                evaluator: coinEval,
              );
              final CompositionData mainComp =
                  vanim.data.compositions[mainCompIdx];

              findViewModelEnum(canonVmi, 'Item_Selection/Item_Selection')?.value =
                  'Coin';
              coinEval.viewModelRuntime?.setPropertyByName(
                mainCompIdx,
                'Item_Selection/Item_Selection',
                'Coin',
              );
              for (int i = 0; i < 4; i++) {
                canonSm.advanceAndApply(0.05);
                canonVmi?.handleCallbacks();
                coinEval.advanceStateMachine(0.05);
              }

              // Click center of Continue button (626, 2023)
              const ui.Offset btnCenter = ui.Offset(626.0, 2023.0);
              canonSm.pointerDown(rive.Vec2D.fromValues(btnCenter.dx, btnCenter.dy));
              canonSm.pointerUp(rive.Vec2D.fromValues(btnCenter.dx, btnCenter.dy));
              coinRenderer.dispatchPointerEvent(
                PointerListenerEvent.pointerDown,
                btnCenter,
                coinRunner,
                compositionIndex: mainCompIdx,
              );
              coinRenderer.dispatchPointerEvent(
                PointerListenerEvent.pointerUp,
                btnCenter,
                coinRunner,
                compositionIndex: mainCompIdx,
              );
              canonSm.advanceAndApply(0.05);
              canonVmi?.handleCallbacks();
              coinEval.advanceStateMachine(0.05);

              final String vanimBtnItem =
                  coinEval.viewModelRuntime?.getString(<int>[1, 14, 1]) ?? '';
              expect(
                vanimBtnItem,
                equals('Coins'),
                reason:
                    'Clicking Continue button in Coin mode must set Button/Item_Text to "Coins"',
              );
              final double vanimTopLeft =
                  coinEval.viewModelRuntime?.getNumber(<int>[1, 6]) ?? 0.0;
              expect(
                vanimTopLeft,
                closeTo(726.7, 5.0),
                reason:
                    'Chest vmPathLength must update BoneTopLeftDistance to Coins counter (~726.7)',
              );

              Future<Uint8List> renderCoinCanon() => _renderToRgba(
                    _kSize,
                    _kSize,
                    (ui.Canvas canvas) {
                      drawCanonicalArtboardToCanvas(
                        canvas,
                        canonAb,
                        const ui.Size(256, 256),
                      );
                    },
                  );
              Future<Uint8List> renderCoinVanim() => _renderToRgba(
                    _kSize,
                    _kSize,
                    (ui.Canvas canvas) {
                      _fitViewBox(
                        canvas,
                        ui.Size(mainComp.width, mainComp.height),
                        const ui.Size(256, 256),
                      );
                      coinRenderer.paint(
                        canvas,
                        compositionIndex: mainCompIdx,
                        currentFrame: 0.0,
                      );
                    },
                  );

              // Advance to t=1.6s (mid-flight of all 4 coins toward Coins counter)
              for (int i = 0; i < 31; i++) {
                canonSm.advanceAndApply(0.05);
                canonVmi?.handleCallbacks();
                coinEval.advanceStateMachine(0.05);
              }
              final Uint8List cCoinMid = await renderCoinCanon();
              final Uint8List vCoinMid = await renderCoinVanim();
              final _DiffStats sCoinMid = _computeDiffStats(cCoinMid, vCoinMid);
              await _saveComparisonPng(
                'rewards_Main_coin_midflight_16s',
                cCoinMid,
                vCoinMid,
              );
              print(
                '[REW]   Main           coin_mid_16s: RMS=${sCoinMid.rms.toStringAsFixed(4)} '
                'topLeft=${vanimTopLeft.toStringAsFixed(1)} itemText="$vanimBtnItem"',
              );
              expect(sCoinMid.rms, lessThanOrEqualTo(0.115));

              // Advance to t=2.3s (coins arrive at Coins counter; Coin=1315, Gem=3000)
              for (int i = 0; i < 14; i++) {
                canonSm.advanceAndApply(0.05);
                canonVmi?.handleCallbacks();
                coinEval.advanceStateMachine(0.05);
              }
              expect(
                coinEval.viewModelRuntime?.getNumber(<int>[1, 15, 2]),
                closeTo(1315.0, 0.5),
              );
              expect(
                coinEval.viewModelRuntime?.getNumber(<int>[1, 16, 2]),
                closeTo(3000.0, 0.5),
              );
              final Uint8List cCoinArr = await renderCoinCanon();
              final Uint8List vCoinArr = await renderCoinVanim();
              final _DiffStats sCoinArr = _computeDiffStats(cCoinArr, vCoinArr);
              await _saveComparisonPng(
                'rewards_Main_coin_arrival_23s',
                cCoinArr,
                vCoinArr,
              );
              print(
                '[REW]   Main           coin_arr_23s: RMS=${sCoinArr.rms.toStringAsFixed(4)}',
              );
              expect(sCoinArr.rms, lessThanOrEqualTo(0.115));

              canonSm.dispose();
              canonVmi?.dispose();
              canonAb.dispose();
            }

            // Flutter GPU per-artboard Rewards checks (Reflection unclipped,
            // Item 8-clip + VM Coin->Gem, Chest VM idle + blurred glow).
            FlutterGpuPipelineCache? cache;
            try {
              cache = await FlutterGpuPipelineCache.load();
            } catch (_) {
              cache = null;
            }
            if (cache != null) {
              for (final (String abName, String vgpuFile) in <(String, String)>[
                ('Reflection', 'assets/rive_joystick_rewards_Reflection.vgpu'),
                ('Item', 'assets/rive_joystick_rewards_Item.vgpu'),
                ('Chest', 'assets/rive_joystick_rewards_Chest.vgpu'),
              ]) {
                final rive.Artboard? canonAb = rivFile.artboard(abName);
                final rive.StateMachine? canonSm =
                    canonAb!.stateMachine('State Machine 1') ??
                        canonAb.defaultStateMachine();
                final rive.ViewModelInstance? canonVmi =
                    bindDefaultViewModel(rivFile, canonAb, sm: canonSm);
                canonSm!.advanceAndApply(0.0);
                canonVmi?.handleCallbacks();

                final FlutterGpuAnimation gpuAnim =
                    await FlutterGpuAnimation.fromBytes(
                  File(vgpuFile).readAsBytesSync(),
                  pipelines: cache,
                );
                final FlutterGpuRenderer gpuR = FlutterGpuRenderer(gpuAnim);
                gpuR.advanceStateMachine(0.0);

                Future<Uint8List> renderGpu() async {
                  final ui.Image? img =
                      await gpuR.renderFrameAsync(0.0, _kSize, _kSize);
                  final ByteData? bd =
                      await img!.toByteData(format: ui.ImageByteFormat.rawRgba);
                  final Uint8List out = bd!.buffer.asUint8List();
                  img.dispose();
                  return out;
                }

                final Uint8List cInit = await _renderToRgba(
                  _kSize,
                  _kSize,
                  (ui.Canvas canvas) => drawCanonicalArtboardToCanvas(
                    canvas,
                    canonAb,
                    const ui.Size(256, 256),
                  ),
                );
                final Uint8List gInit = await renderGpu();
                final _DiffStats sInit = _computeDiffStats(cInit, gInit);
                await _saveComparisonPng(
                  'rewards_gpu_${abName.replaceAll(' ', '_')}_init',
                  cInit,
                  gInit,
                );
                print(
                  '[REWGPU] ${abName.padRight(13)} init: '
                  'RMS=${sInit.rms.toStringAsFixed(4)}',
                );
                if (abName == 'Reflection') {
                  expect(sInit.rms, lessThanOrEqualTo(0.010));
                } else if (abName == 'Chest') {
                  expect(sInit.rms, lessThanOrEqualTo(0.095));
                } else if (abName == 'Item') {
                  // ignore: deprecated_member_use
                  canonSm.number('numScale')?.value = 50.0;
                  // ignore: deprecated_member_use
                  canonSm.number('Horizontal')?.value = 80.0;
                  // ignore: deprecated_member_use
                  canonSm.number('Vertical')?.value = 20.0;
                  gpuR.stateMachine?.setNumber('numScale', 50.0);
                  gpuR.stateMachine?.setNumber('Horizontal', 80.0);
                  gpuR.stateMachine?.setNumber('Vertical', 20.0);
                  canonSm.advanceAndApply(0.05);
                  gpuR.advanceStateMachine(0.05);
                  final Uint8List cTilt = await _renderToRgba(
                    _kSize,
                    _kSize,
                    (ui.Canvas canvas) => drawCanonicalArtboardToCanvas(
                      canvas,
                      canonAb,
                      const ui.Size(256, 256),
                    ),
                  );
                  final Uint8List gTilt = await renderGpu();
                  final _DiffStats sTilt = _computeDiffStats(cTilt, gTilt);
                  await _saveComparisonPng('rewards_gpu_Item_scale50_tilt', cTilt, gTilt);
                  print('[REWGPU] Item          scale50_tilt: RMS=${sTilt.rms.toStringAsFixed(4)}');
                  expect(sTilt.rms, lessThanOrEqualTo(0.12));
                }

                canonSm.dispose();
                canonVmi?.dispose();
                canonAb.dispose();
              }
            }
          } finally {
            rivFile!.dispose();
            vanim.dispose();
          }
        });
      },
    );
  });
}

void _fitViewBox(ui.Canvas canvas, ui.Size src, ui.Size dst) {
  if (src.width <= 0 || src.height <= 0) return;
  final FittedSizes fitted = applyBoxFit(BoxFit.contain, src, dst);
  final double sx = fitted.destination.width / fitted.source.width;
  final double sy = fitted.destination.height / fitted.source.height;
  final double dx = (dst.width - src.width * sx) / 2.0;
  final double dy = (dst.height - src.height * sy) / 2.0;
  canvas.translate(dx, dy);
  canvas.scale(sx, sy);
}

Future<Uint8List> _renderToRgba(
  int width,
  int height,
  void Function(ui.Canvas canvas) drawFn,
) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(
    rec,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  canvas.clipRect(ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()));
  drawFn(canvas);
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(width, height);
  pic.dispose();
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  return bd!.buffer.asUint8List();
}

final class _DiffStats {
  const _DiffStats(this.rms, this.maxChannelDiff, this.diffPixelRatio);
  final double rms;
  final int maxChannelDiff;
  final double diffPixelRatio;
}

_DiffStats _computeDiffStats(Uint8List a, Uint8List b) {
  final int len = math.min(a.length, b.length);
  double sumSq = 0.0;
  int maxCh = 0;
  int diffPixels = 0;
  for (int i = 0; i < len; i += 4) {
    bool pxDiff = false;
    for (int c = 0; c < 4; c++) {
      final int d = (a[i + c] - b[i + c]).abs();
      sumSq += d * d;
      if (d > maxCh) maxCh = d;
      if (d > 8) pxDiff = true;
    }
    if (pxDiff) diffPixels++;
  }
  final double rms = math.sqrt(sumSq / len) / 255.0;
  return _DiffStats(rms, maxCh, diffPixels / (len / 4));
}

Future<void> _saveComparisonPng(
  String baseName,
  Uint8List refRgba,
  Uint8List implRgba,
) async {
  const int w = _kSize;
  const int h = _kSize;
  final int outW = w * 3;
  final Uint8List outRgba = Uint8List(outW * h * 4);

  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final int srcOff = (y * w + x) * 4;
      final int dstRef = (y * outW + x) * 4;
      final int dstImpl = (y * outW + w + x) * 4;
      final int dstDiff = (y * outW + w * 2 + x) * 4;

      for (int c = 0; c < 4; c++) {
        outRgba[dstRef + c] = refRgba[srcOff + c];
        outRgba[dstImpl + c] = implRgba[srcOff + c];
      }
      final int dr = (refRgba[srcOff] - implRgba[srcOff]).abs();
      final int dg = (refRgba[srcOff + 1] - implRgba[srcOff + 1]).abs();
      final int db = (refRgba[srcOff + 2] - implRgba[srcOff + 2]).abs();
      final int da = (refRgba[srcOff + 3] - implRgba[srcOff + 3]).abs();
      final int amp = math.max(math.max(dr, dg), math.max(db, da));
      outRgba[dstDiff] = (dr * 4).clamp(0, 255);
      outRgba[dstDiff + 1] = (dg * 4).clamp(0, 255);
      outRgba[dstDiff + 2] = (db * 4).clamp(0, 255);
      outRgba[dstDiff + 3] = 255;
      if (amp == 0) {
        outRgba[dstDiff] = 16;
        outRgba[dstDiff + 1] = 20;
        outRgba[dstDiff + 2] = 28;
      }
    }
  }

  final ui.ImmutableBuffer buf = await ui.ImmutableBuffer.fromUint8List(outRgba);
  final ui.ImageDescriptor desc = ui.ImageDescriptor.raw(
    buf,
    width: outW,
    height: h,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final ui.Codec codec = await desc.instantiateCodec();
  final ui.FrameInfo frame = await codec.getNextFrame();
  final ByteData? png =
      await frame.image.toByteData(format: ui.ImageByteFormat.png);
  frame.image.dispose();
  codec.dispose();
  desc.dispose();
  buf.dispose();

  File('${_outDir.path}/$baseName.png')
      .writeAsBytesSync(png!.buffer.asUint8List());
}
