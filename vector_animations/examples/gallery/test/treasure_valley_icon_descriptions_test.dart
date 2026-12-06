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
import 'package:vector_animations_compiler/vector_animations_compiler.dart';
import 'package:vector_animations_example/canonical_rive.dart';

const double _kCropX = 1400.0;
const double _kCropY = 480.0;
const int _kCropW = 520;
const int _kCropH = 600;

Future<Uint8List> _renderCanonCrop(rive.Artboard ab) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, _kCropW.toDouble(), _kCropH.toDouble()),
    ui.Paint()..color = const ui.Color(0xFFFFFFFF),
  );
  canvas.save();
  canvas.translate(-_kCropX, -_kCropY);
  final rive.Renderer renderer = rive.Renderer.make(canvas);
  ab.draw(renderer);
  canvas.restore();
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(_kCropW, _kCropH);
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  pic.dispose();
  return bd!.buffer.asUint8List();
}

Future<Uint8List> _renderVanimCrop(
  AnimationRenderer renderer,
  int compIdx,
) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, _kCropW.toDouble(), _kCropH.toDouble()),
    ui.Paint()..color = const ui.Color(0xFFFFFFFF),
  );
  canvas.save();
  canvas.translate(-_kCropX, -_kCropY);
  renderer.paint(canvas, compositionIndex: compIdx, currentFrame: 0.0);
  canvas.restore();
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(_kCropW, _kCropH);
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  pic.dispose();
  return bd!.buffer.asUint8List();
}

double _rmsDiff(Uint8List a, Uint8List b) {
  double sumSq = 0.0;
  final int n = a.length ~/ 4;
  for (int i = 0; i < a.length; i += 4) {
    final double dr = (a[i] - b[i]) / 255.0;
    final double dg = (a[i + 1] - b[i + 1]) / 255.0;
    final double db = (a[i + 2] - b[i + 2]) / 255.0;
    sumSq += (dr * dr + dg * dg + db * db) / 3.0;
  }
  return math.sqrt(sumSq / n);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Treasure Valley IconDescriptions: all 61 POI cards wrap and reflow cleanly',
    (WidgetTester tester) async {
      await tester.runAsync(() async {
        final Uint8List rivBytes =
            File('assets/rive_mp_treasure_valley_interactive_map.riv')
                .readAsBytesSync();

        final Uint8List vanimBytes = const VectorAnimationCompiler()
            .compileBytes(
              rivBytes,
              format: InputAnimationFormat.rive,
            )
            .bytes;
        final CompiledAnimation vanim =
            await CompiledAnimation.fromBytes(vanimBytes);

        final rive.File? rivFile = await decodeCanonicalRiveFile(
          rivBytes,
          factory: rive.Factory.flutter,
        );
        expect(rivFile, isNotNull);

        final int defaultCompIdx = vanim.data.defaultCompositionIndex;
        int defaultSmIdx = -1;
        for (int i = 0; i < vanim.data.stateMachines.length; i++) {
          final StateMachineData sm = vanim.data.stateMachines[i];
          final String nm = vanim.data.stringAt(sm.nameId) ?? '';
          if (sm.compositionIndex == defaultCompIdx &&
              !nm.startsWith('__nested_simple_')) {
            defaultSmIdx = i;
            break;
          }
        }

        // Verify all 61 POI cards on a single live session (exercises text
        // wrapping, hyphen non-breaking parity, hug-height card growth,
        // sequential POI->POI transitions, and OFF->Exit unhover transitions).
        final rive.Artboard canonAb = rivFile!.defaultArtboard()!;
        final rive.StateMachine? canonSm = canonAb.defaultStateMachine();
        final rive.ViewModelInstance? canonVmi =
            bindDefaultViewModel(rivFile, canonAb, sm: canonSm);
        canonSm!.advanceAndApply(0.0);
        canonVmi?.handleCallbacks();

        final AnimationEvaluator eval = AnimationEvaluator(vanim);
        final StateMachineRunner runner =
            eval.createStateMachineRunner(defaultSmIdx);
        eval.stateMachine = runner;
        final int compIdx = runner.machine.compositionIndex;
        eval.advanceStateMachine(0.0);
        final AnimationRenderer renderer = AnimationRenderer(
          animation: vanim,
          evaluator: eval,
        );

        void stepBoth(double dt) {
          const double step = 1.0 / 60.0;
          int n = (dt / step).round();
          if (n < 1) n = 1;
          final double d = dt / n;
          for (int i = 0; i < n; i++) {
            canonSm.advanceAndApply(d);
            canonVmi?.handleCallbacks();
            eval.advanceStateMachine(d);
          }
        }

        stepBoth(0.1);
        double maxRms = 0.0;
        final List<String> outliers = <String>[];

        for (int iconNum = 1; iconNum <= 61; iconNum++) {
          findViewModelNumber(canonVmi, 'iconNum')!.value = iconNum.toDouble();
          eval.viewModelRuntime
              ?.setPropertyByName(compIdx, 'iconNum', iconNum.toDouble());
          stepBoth(0.75);

          final Uint8List canonRgba = await _renderCanonCrop(canonAb);
          final Uint8List vanimRgba = await _renderVanimCrop(renderer, compIdx);
          final double rms = _rmsDiff(canonRgba, vanimRgba);
          if (rms > maxRms) {
            maxRms = rms;
          }
          if (rms >= 0.035) {
            outliers.add('iconNum=$iconNum RMS=${rms.toStringAsFixed(4)}');
          }
        }

        // Unhover back to 0 and verify card hides cleanly in both.
        findViewModelNumber(canonVmi, 'iconNum')!.value = 0.0;
        eval.viewModelRuntime?.setPropertyByName(compIdx, 'iconNum', 0.0);
        stepBoth(0.75);
        final double offRms = _rmsDiff(
          await _renderCanonCrop(canonAb),
          await _renderVanimCrop(renderer, compIdx),
        );

        canonSm.dispose();
        canonVmi?.dispose();
        canonAb.dispose();
        rivFile.dispose();

        expect(
          outliers,
          isEmpty,
          reason: 'Outlier POI cards: $outliers',
        );
        expect(maxRms, lessThan(0.035));
        expect(offRms, lessThan(0.015));
      });
    },
  );
}
