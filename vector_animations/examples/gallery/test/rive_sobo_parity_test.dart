// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:rive/rive.dart' as rive;
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_example/canonical_rive.dart';

const int _kSize = 256;

double _computeRms(Uint8List a, Uint8List b) {
  double sumSq = 0.0;
  for (int i = 0; i < a.length; i++) {
    final double d = (a[i] - b[i]) / 255.0;
    sumSq += d * d;
  }
  return math.sqrt(sumSq / a.length);
}

Future<Uint8List> _renderCanonical(rive.Artboard ab) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, _kSize.toDouble(), _kSize.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF000000),
  );
  final double s = math.min(_kSize / ab.width, _kSize / ab.height);
  canvas.save();
  canvas.translate((_kSize - ab.width * s) / 2, (_kSize - ab.height * s) / 2);
  canvas.scale(s, s);
  ab.draw(rive.Renderer.make(canvas));
  canvas.restore();
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(_kSize, _kSize);
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  pic.dispose();
  return bd!.buffer.asUint8List();
}

Future<Uint8List> _renderVanim(
  AnimationRenderer renderer,
  CompiledAnimation vanim,
  int compIdx, {
  Set<String>? hiddenNodeNames,
  ui.Color background = const ui.Color(0xFF000000),
  int size = _kSize,
}) async {
  final CompositionData comp = vanim.data.compositions[compIdx];
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
    ui.Paint()..color = background,
  );
  final double s = math.min(size / comp.width, size / comp.height);
  canvas.save();
  canvas.translate(
    (size - comp.width * s) / 2,
    (size - comp.height * s) / 2,
  );
  canvas.scale(s, s);
  renderer.paint(
    canvas,
    compositionIndex: compIdx,
    hiddenNodeNames: hiddenNodeNames,
  );
  canvas.restore();
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(size, size);
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  pic.dispose();
  return bd!.buffer.asUint8List();
}

void main() {
  setUpAll(() async {
    await rive.RiveNative.init();
  });

  testWidgets(
    'Sobo multi-artboard & interactive state-transition visual parity',
    (WidgetTester tester) async {
      await tester.runAsync(() async {
        final Uint8List rivBytes =
            File('assets/rive_mp_sobo.riv').readAsBytesSync();
        final Uint8List vanimBytes =
            File('assets/rive_mp_sobo_balanced.vanim')
                .readAsBytesSync();

        final rive.File? rivFile = await rive.File.decode(
          rivBytes,
          riveFactory: rive.Factory.flutter,
        );
        expect(rivFile, isNotNull);
        final CompiledAnimation vanim =
            await CompiledAnimation.fromBytes(vanimBytes);

        // 1. Multi-artboard & state-machine parity across primary Sobo scenes
        const List<(String artboard, String sm, double maxRms)> scenes =
            <(String, String, double)>[
          ('SOBO-Marketplace', 'State Machine 1', 0.025),
          ('SOBO-Talk', 'State Machine', 0.032),
          ('SOBO-Idle', 'State Machine', 0.030),
          ('SOBO-Hello', 'State Machine', 0.035),
          ('SOBO-Yes', 'State Machine', 0.038),
          ('SOBO-Listen', 'State Machine', 0.032),
        ];
        const List<double> sampleTimes = <double>[
          0.0,
          0.03,
          0.08,
          0.35,
          0.75,
          1.25,
          2.0,
        ];

        for (final (String abName, String smName, double maxRms) in scenes) {
          final int compIdx = vanim.data.compositions.indexWhere(
            (CompositionData c) => vanim.data.stringAt(c.nameId) == abName,
          );
          expect(compIdx, greaterThanOrEqualTo(0), reason: 'Missing $abName');
          final int smIdx = vanim.data.stateMachines.indexWhere(
            (StateMachineData s) =>
                s.compositionIndex == compIdx &&
                vanim.data.stringAt(s.nameId) == smName,
          );
          expect(smIdx, greaterThanOrEqualTo(0), reason: 'Missing $abName/$smName');

          final rive.Artboard cAb = rivFile!.artboard(abName)!;
          final rive.StateMachine cSm = cAb.stateMachine(smName)!;
          bindDefaultViewModel(rivFile, cAb, sm: cSm);

          final AnimationEvaluator eval = AnimationEvaluator(vanim);
          eval.stateMachine = eval.createStateMachineRunner(smIdx);
          final AnimationRenderer renderer = AnimationRenderer(
            animation: vanim,
            evaluator: eval,
          );

          double tCur = 0.0;
          const double dt = 1.0 / 60.0;
          for (final double targetT in sampleTimes) {
            if (targetT == 0.0) {
              cSm.advanceAndApply(0.0);
              advanceCanonicalArtboard(cAb, 0.0);
              eval.advanceStateMachine(0.0);
            } else {
              while (tCur + dt * 0.5 < targetT) {
                cSm.advanceAndApply(dt);
                advanceCanonicalArtboard(cAb, 0.0);
                eval.advanceStateMachine(dt);
                tCur += dt;
              }
            }
            final Uint8List cPx = await _renderCanonical(cAb);
            final Uint8List vPx = await _renderVanim(renderer, vanim, compIdx);
            final double rms = _computeRms(cPx, vPx);
            expect(
              rms,
              lessThan(maxRms),
              reason: '$abName / $smName RMS=$rms at t=$targetT exceeded $maxRms',
            );
          }
          renderer.dispose();
          cSm.dispose();
          cAb.dispose();
        }

        // 2. Interactive ViewModel transitions on SOBO-Motion-V02:
        //    Idle -> Hello (verify leaf shadows never vanish mid-crossfade) ->
        //    Listen -> Yes -> Talk (verify zero sideways drift & crisp eye snap) ->
        //    Bump trigger -> mouthOpen.
        final int m2Comp = vanim.data.compositions.indexWhere(
          (CompositionData c) =>
              vanim.data.stringAt(c.nameId) == 'SOBO-Motion-V02',
        );
        final int m2Sm = vanim.data.stateMachines.indexWhere(
          (StateMachineData s) =>
              s.compositionIndex == m2Comp &&
              vanim.data.stringAt(s.nameId) == 'State Machine',
        );
        final rive.Artboard m2Ab = rivFile!.artboard('SOBO-Motion-V02')!;
        final rive.StateMachine m2CSm = m2Ab.stateMachine('State Machine')!;
        final rive.ViewModelInstance m2Vmi =
            bindDefaultViewModel(rivFile, m2Ab, sm: m2CSm)!;
        final AnimationEvaluator m2Eval = AnimationEvaluator(vanim);
        m2Eval.stateMachine = m2Eval.createStateMachineRunner(m2Sm);
        final AnimationRenderer m2Renderer = AnimationRenderer(
          animation: vanim,
          evaluator: m2Eval,
        );
        final ViewModelRuntime m2Vm = m2Eval.viewModelRuntime!;

        Future<void> stepCheck(String label, double dur, double maxRms) async {
          const double dt = 1.0 / 60.0;
          final int steps = (dur / dt).round();
          if (steps == 0) {
            m2CSm.advanceAndApply(0.0);
            advanceCanonicalArtboard(m2Ab, 0.0);
            m2Eval.advanceStateMachine(0.0);
          } else {
            for (int i = 0; i < steps; i++) {
              m2CSm.advanceAndApply(dt);
              advanceCanonicalArtboard(m2Ab, 0.0);
              m2Eval.advanceStateMachine(dt);
            }
          }
          final Uint8List cPx = await _renderCanonical(m2Ab);
          final Uint8List vPx = await _renderVanim(m2Renderer, vanim, m2Comp);
          final double rms = _computeRms(cPx, vPx);
          expect(
            rms,
            lessThan(maxRms),
            reason: 'SOBO-Motion-V02 "$label" RMS=$rms exceeded $maxRms',
          );
        }

        await stepCheck('idle_t0', 0.0, 0.030);
        await stepCheck('idle_t05', 0.50, 0.030);

        // Idle -> Hello (numState = 1): leaf shadows must remain stable mid-crossfade
        m2Vmi.number('numState')!.value = 1;
        m2Vm.setNumber(const <int>[0, 1], 1);
        await stepCheck('toHello_015', 0.15, 0.032);
        await stepCheck('toHello_025', 0.10, 0.042);
        await stepCheck('toHello_040', 0.15, 0.035);
        await stepCheck('toHello_060', 0.20, 0.032);

        // Hello -> Listen (numState = 2)
        m2Vmi.number('numState')!.value = 2;
        m2Vm.setNumber(const <int>[0, 1], 2);
        await stepCheck('toListen_060', 0.60, 0.032);

        // Listen -> Yes (numState = 3)
        m2Vmi.number('numState')!.value = 3;
        m2Vm.setNumber(const <int>[0, 1], 3);
        await stepCheck('toYes_015', 0.15, 0.032);
        await stepCheck('toYes_060', 0.45, 0.036);

        // Yes -> Talk (numState = 4): Solo eye snap at +0.05s & zero spine drift at +0.70s
        m2Vmi.number('numState')!.value = 4;
        m2Vm.setNumber(const <int>[0, 1], 4);
        await stepCheck('toTalk_005', 0.05, 0.032);
        await stepCheck('toTalk_070', 0.65, 0.030);

        // Bump trigger + mouthOpen
        m2Vmi.trigger('trigState')!.trigger();
        m2Vm.fireTrigger(const <int>[0, 2]);
        await stepCheck('bump_025', 0.25, 0.032);
        m2Vmi.number('mouthOpen')!.value = 1;
        m2Vm.setNumber(const <int>[0, 0], 1);
        await stepCheck('mouthOpen_030', 0.30, 0.032);

        // 3. Explicit Impeller pixel regression checks for Sobo's small blurred
        //    advanced-blend highlights:
        //    (a) Reflected light spot above the character's left eye (n407,
        //        lighten + gaussianBlur(2.5))
        //    (b) Glowing softLight halos around all 3 stick tips (n428, n430,
        //        n432, softLight + gaussianBlur(10.0)) over a non-black backdrop.
        final int idleComp = vanim.data.compositions.indexWhere(
          (CompositionData c) => vanim.data.stringAt(c.nameId) == 'SOBO-Idle',
        );
        final int idleSm = vanim.data.stateMachines.indexWhere(
          (StateMachineData s) =>
              s.compositionIndex == idleComp &&
              vanim.data.stringAt(s.nameId) == 'State Machine',
        );
        final AnimationEvaluator idleEval = AnimationEvaluator(vanim);
        idleEval.stateMachine = idleEval.createStateMachineRunner(idleSm);
        final AnimationRenderer idleRenderer = AnimationRenderer(
          animation: vanim,
          evaluator: idleEval,
        );
        idleEval.advanceStateMachine(0.0);
        const int sz = 512;
        const ui.Color greenBg = ui.Color(0xFF4C725D); // RGB (76, 114, 93)
        final Uint8List idlePx = await _renderVanim(
          idleRenderer,
          vanim,
          idleComp,
          background: greenBg,
          size: sz,
        );

        // (a) Forehead specular light spot above character's left eye
        //     (viewer's right eye, around x=284..304, y=210..228 on 512x512).
        int eyeSpotBrightPx = 0;
        for (int y = 210; y <= 228; y++) {
          for (int x = 284; x <= 304; x++) {
            final int i = (y * sz + x) * 4;
            if (idlePx[i] > 220 && idlePx[i + 1] > 230 && idlePx[i + 2] > 210) {
              eyeSpotBrightPx++;
            }
          }
        }
        expect(
          eyeSpotBrightPx,
          greaterThanOrEqualTo(12),
          reason:
              'Reflected light spot above character left eye (lighten + blur) '
              'must render visibly under Impeller (found $eyeSpotBrightPx px)',
        );

        // (b) Outer softLight glow halos around all 3 stick branch tips
        //     (sampled just outside each wood tip against the green backdrop:
        //     top tip ~(400, 184), left fork ~(360, 212), right fork ~(405, 258)).
        const List<(String name, int cx, int cy)> stickHalos =
            <(String, int, int)>[
          ('top_tip', 400, 184),
          ('left_fork', 360, 212),
          ('right_fork', 405, 258),
        ];
        for (final (String tipName, int cx, int cy) in stickHalos) {
          int haloPx = 0;
          for (int y = cy - 10; y <= cy + 10; y++) {
            for (int x = cx - 10; x <= cx + 10; x++) {
              final int i = (y * sz + x) * 4;
              // Green backdrop is (76, 114, 93); softLight yellow halo raises
              // R and G clearly above backdrop without hitting opaque white wood.
              if (idlePx[i] > 96 &&
                  idlePx[i + 1] > 134 &&
                  idlePx[i] < 210) {
                haloPx++;
              }
            }
          }
          expect(
            haloPx,
            greaterThanOrEqualTo(25),
            reason:
                'Glowing stick tip "$tipName" softLight halo must render visibly '
                'under Impeller (found $haloPx px)',
          );
        }

        idleRenderer.dispose();
        m2Renderer.dispose();
        m2CSm.dispose();
        m2Ab.dispose();
        vanim.dispose();
        rivFile.dispose();
      });
    },
  );
}
