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

/// Counts bright white pixels (`R, G, B >= threshold && A >= 240`) inside a
/// sub-rectangle of an RGBA image of dimensions `[imgW x imgH]`.
int _countWhitePixels(
  Uint8List rgba,
  int imgW,
  int imgH, {
  int x0 = 0,
  int y0 = 0,
  int? x1,
  int? y1,
  int threshold = 235,
}) {
  final int maxX = (x1 ?? imgW).clamp(0, imgW);
  final int maxY = (y1 ?? imgH).clamp(0, imgH);
  int count = 0;
  for (int y = y0.clamp(0, imgH); y < maxY; y++) {
    for (int x = x0.clamp(0, imgW); x < maxX; x++) {
      final int idx = (y * imgW + x) * 4;
      if (rgba[idx] >= threshold &&
          rgba[idx + 1] >= threshold &&
          rgba[idx + 2] >= threshold &&
          rgba[idx + 3] >= 240) {
        count++;
      }
    }
  }
  return count;
}

double _regionRms(
  Uint8List a,
  Uint8List b,
  int imgW,
  int imgH, {
  required int x0,
  required int y0,
  required int x1,
  required int y1,
}) {
  double sumSq = 0.0;
  int n = 0;
  for (int y = y0.clamp(0, imgH); y < y1.clamp(0, imgH); y++) {
    for (int x = x0.clamp(0, imgW); x < x1.clamp(0, imgW); x++) {
      final int idx = (y * imgW + x) * 4;
      for (int c = 0; c < 4; c++) {
        final double d = (a[idx + c] - b[idx + c]) / 255.0;
        sumSq += d * d;
        n++;
      }
    }
  }
  return n > 0 ? math.sqrt(sumSq / n) : 0.0;
}

Future<Uint8List> _renderComp(
  CompiledAnimation anim,
  AnimationEvaluator eval,
  int compIdx,
  int outW,
  int outH,
) async {
  final CompositionData c = anim.data.compositions[compIdx];
  final AnimationRenderer r = AnimationRenderer(
    animation: anim,
    evaluator: eval,
  );
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  canvas.scale(outW / c.width, outH / c.height);
  r.paint(canvas, compositionIndex: compIdx, currentFrame: 0);
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(outW, outH);
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  r.dispose();
  pic.dispose();
  img.dispose();
  return bd!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Rive Rewards Interactive Button Text & Bounce Regression', () {
    testWidgets(
      'Clicking Rewards button renders crisp "You win 15 Gems" with actively bouncing number across shipped & freshly compiled assets',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          final Uint8List rawRiv =
              File('assets/rive_joystick_rewards.riv').readAsBytesSync();
          const VectorAnimationCompiler compiler = VectorAnimationCompiler();

          final List<(String, Uint8List)> variants = <(String, Uint8List)>[
            (
              'shipped_balanced',
              File('assets/rive_joystick_rewards_balanced.vanim')
                  .readAsBytesSync(),
            ),
            (
              'shipped_size',
              File('assets/rive_joystick_rewards_size.vanim').readAsBytesSync(),
            ),
            (
              'fresh_balanced',
              compiler
                  .compileBytes(
                    rawRiv,
                    format: InputAnimationFormat.rive,
                    goal: OptimizationGoal.balanced,
                  )
                  .bytes,
            ),
            (
              'fresh_size',
              compiler
                  .compileBytes(
                    rawRiv,
                    format: InputAnimationFormat.rive,
                    goal: OptimizationGoal.size,
                  )
                  .bytes,
            ),
          ];

          const int btnW = 426;
          const int btnH = 70;

          for (final (String label, Uint8List bytes) in variants) {
            final CompiledAnimation anim =
                await CompiledAnimation.fromBytes(bytes);
            final AnimationEvaluator eval = AnimationEvaluator(anim);
            eval.stateMachine = eval.createStateMachineRunner(0);
            final AnimationRenderer renderer = AnimationRenderer(
              animation: anim,
              evaluator: eval,
            );

            // Settle initial State_1 ("Continue").
            for (int i = 0; i < 6; i++) {
              eval.advanceStateMachine(0.016);
            }

            // Locate nested Button artboard instance.
            NestedPrecompRuntime? btn;
            for (int ci = 0; ci < anim.data.compositions.length && btn == null; ci++) {
              final CompositionData c = anim.data.compositions[ci];
              for (int ni = 0; ni < c.nodes.length; ni++) {
                final NestedPrecompRuntime? nested =
                    eval.nestedInstanceFor(ci, ni);
                if (nested != null) {
                  final String? name = anim.data.stringAt(
                    anim.data.compositions[nested.targetCompositionIndex].nameId,
                  );
                  if (name != null && name.contains('Button')) {
                    btn = nested;
                    break;
                  }
                }
              }
            }
            expect(btn, isNotNull, reason: '[$label] Missing nested Button');
            final int bci = btn!.targetCompositionIndex;

            // Verify "Continue" text is visible before clicking.
            final Uint8List beforePx = await _renderComp(
              anim,
              btn.evaluator,
              bci,
              btnW,
              btnH,
            );
            final int beforeWhite = _countWhitePixels(
              beforePx,
              btnW,
              btnH,
              x0: 100,
              y0: 10,
              x1: 326,
              y1: 60,
            );
            expect(
              beforeWhite,
              greaterThan(400),
              reason:
                  '[$label] Button must render "Continue" white text before click (got $beforeWhite px)',
            );

            // Click the button in Main artboard coordinates.
            final ui.Offset tapPos =
                ui.Offset(anim.size.width * 0.5, anim.size.height * 0.90);
            expect(
              renderer.dispatchPointerEvent(
                PointerListenerEvent.pointerDown,
                tapPos,
                eval.stateMachine!,
                compositionIndex: 0,
              ),
              isTrue,
              reason: '[$label] Button pointerDown must hit listener',
            );
            eval.advanceStateMachine(0.016);
            renderer.dispatchPointerEvent(
              PointerListenerEvent.pointerUp,
              tapPos,
              eval.stateMachine!,
              compositionIndex: 0,
            );

            // Advance into State_2 and capture two phases of the 40-frame bounce loop
            // (frame ~7 = squash at baseline; frame ~20 = peak bounce at y=-7, scaleY=1.15).
            for (int i = 0; i < 7; i++) {
              eval.advanceStateMachine(1.0 / 60.0);
            }
            expect(
              btn.evaluator.stateMachine!.activeStateNames,
              contains('State_2'),
              reason: '[$label] Button SM must transition to State_2 after click',
            );
            final Uint8List phaseA = await _renderComp(
              anim,
              btn.evaluator,
              bci,
              btnW,
              btnH,
            );

            for (int i = 0; i < 13; i++) {
              eval.advanceStateMachine(1.0 / 60.0);
            }
            final Uint8List phaseB = await _renderComp(
              anim,
              btn.evaluator,
              bci,
              btnW,
              btnH,
            );

            // 1. Text must actually be visible across ALL three spans:
            //    left ("You win"), center bouncing ("15"), right ("Gems").
            final int leftWhite = _countWhitePixels(
              phaseB,
              btnW,
              btnH,
              x0: 60,
              y0: 10,
              x1: 210,
              y1: 60,
            );
            final int centerCrispWhite = _countWhitePixels(
              phaseB,
              btnW,
              btnH,
              x0: 210,
              y0: 8,
              x1: 265,
              y1: 62,
              threshold: 245,
            );
            final int rightWhite = _countWhitePixels(
              phaseB,
              btnW,
              btnH,
              x0: 265,
              y0: 10,
              x1: 375,
              y1: 60,
            );
            expect(
              leftWhite,
              greaterThan(400),
              reason: '[$label] "You win" text missing after click ($leftWhite px)',
            );
            expect(
              centerCrispWhite,
              greaterThan(150),
              reason:
                  '[$label] Crisp white bouncing number "15" missing/blurry ($centerCrispWhite px)',
            );
            expect(
              rightWhite,
              greaterThan(300),
              reason: '[$label] "Gems" text missing after click ($rightWhite px)',
            );

            // 2. The bouncing number region MUST move between phaseA (f=7) and phaseB (f=20).
            final double bounceRms = _regionRms(
              phaseA,
              phaseB,
              btnW,
              btnH,
              x0: 205,
              y0: 5,
              x1: 270,
              y1: 65,
            );
            expect(
              bounceRms,
              greaterThan(0.03),
              reason:
                  '[$label] Bouncing number "15" must visibly animate between f=7 and f=20 (rms=$bounceRms)',
            );

            // 3. The text changed from "Continue" to "You win 15 Gems".
            final double stateChangeRms = _regionRms(
              beforePx,
              phaseB,
              btnW,
              btnH,
              x0: 60,
              y0: 10,
              x1: 375,
              y1: 60,
            );
            expect(
              stateChangeRms,
              greaterThan(0.10),
              reason: '[$label] Button label must change from Continue to You win 15 Gems',
            );

            renderer.dispose();
            anim.dispose();
          }
        });
      },
    );

    test(
      'Shipped compiled Rewards VANIM assets match fresh compilation (no stale-asset drift)',
      () {
        final Uint8List rawRiv =
            File('assets/rive_joystick_rewards.riv').readAsBytesSync();
        const VectorAnimationCompiler compiler = VectorAnimationCompiler();
        for (final (String file, OptimizationGoal goal) in <(String, OptimizationGoal)>[
          ('assets/rive_joystick_rewards_balanced.vanim', OptimizationGoal.balanced),
          ('assets/rive_joystick_rewards_size.vanim', OptimizationGoal.size),
          ('assets/rive_joystick_rewards_speed.vanim', OptimizationGoal.speed),
          ('assets/rive_joystick_rewards_none.vanim', OptimizationGoal.none),
        ]) {
          final Uint8List disk = File(file).readAsBytesSync();
          final Uint8List fresh = compiler
              .compileBytes(
                rawRiv,
                format: InputAnimationFormat.rive,
                goal: goal,
              )
              .bytes;
          expect(
            disk,
            equals(fresh),
            reason:
                '$file is stale relative to current compiler output — re-run tool/generate_assets.dart',
          );
        }
      },
    );
  });
}
