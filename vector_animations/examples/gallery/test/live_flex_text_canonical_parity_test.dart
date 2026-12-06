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

const int _kSize = 512;

Future<Uint8List> _renderCanon(rive.Artboard ab) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, _kSize.toDouble(), _kSize.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF000000),
  );
  drawCanonicalArtboardToCanvas(
    canvas,
    ab,
    ui.Size(_kSize.toDouble(), _kSize.toDouble()),
  );
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(_kSize, _kSize);
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  pic.dispose();
  return bd!.buffer.asUint8List();
}

Future<Uint8List> _renderVanim(
  CompiledAnimation anim,
  AnimationRenderer renderer,
  int compIdx,
) async {
  final CompositionData c = anim.data.compositions[compIdx];
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, _kSize.toDouble(), _kSize.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF000000),
  );
  final double scale = math.min(_kSize / c.width, _kSize / c.height);
  final double ox = (_kSize - c.width * scale) * 0.5;
  final double oy = (_kSize - c.height * scale) * 0.5;
  canvas.save();
  canvas.translate(ox, oy);
  canvas.scale(scale, scale);
  renderer.paint(canvas, compositionIndex: compIdx, currentFrame: 0.0);
  canvas.restore();
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(_kSize, _kSize);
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
    'Auto-Wrapping Pill Menu: live ViewModel string mutations resize hug pills and re-wrap rows matching Canonical Rive',
    (WidgetTester tester) async {
      await tester.runAsync(() async {
        final Uint8List rivBytes =
            File('assets/rive_mp_auto_wrapping_pill_menu.riv').readAsBytesSync();
        final Uint8List vanimBytes = const VectorAnimationCompiler()
            .compileBytes(rivBytes, format: InputAnimationFormat.rive)
            .bytes;
        final CompiledAnimation vanim =
            await CompiledAnimation.fromBytes(vanimBytes);

        final rive.File? rivFile = await decodeCanonicalRiveFile(
          rivBytes,
          factory: rive.Factory.flutter,
        );
        expect(rivFile, isNotNull);

        final int defaultCompIdx = vanim.data.defaultCompositionIndex;
        int defaultSmIdx = 0;
        for (int i = 0; i < vanim.data.stateMachines.length; i++) {
          if (vanim.data.stateMachines[i].compositionIndex == defaultCompIdx) {
            defaultSmIdx = i;
            break;
          }
        }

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
          const int steps = 6;
          for (int i = 0; i < steps; i++) {
            canonSm.advanceAndApply(dt / steps);
            canonVmi?.handleCallbacks();
            eval.advanceStateMachine(dt / steps);
          }
        }

        void setStringBoth(String name, String value) {
          canonVmi!.string(name)!.value = value;
          eval.viewModelRuntime?.setPropertyByName(compIdx, name, value);
        }

        stepBoth(0.1);
        final Uint8List baseVanim = await _renderVanim(vanim, renderer, compIdx);

        // Case 1: Lengthen strings to trigger dynamic pill growth + row re-wrap
        setStringBoth('string2', 'Healthy Recipes');
        setStringBoth('string4', 'Mindfulness');
        stepBoth(0.1);
        final Uint8List cLong = await _renderCanon(canonAb);
        final Uint8List vLong = await _renderVanim(vanim, renderer, compIdx);
        final double rmsLong = _rmsDiff(cLong, vLong);
        final double deltaFromBase = _rmsDiff(baseVanim, vLong);

        expect(
          deltaFromBase,
          greaterThan(0.03),
          reason: 'Mutating ViewModel pill strings must visibly reflow layout',
        );
        expect(
          rmsLong,
          lessThan(0.045),
          reason:
              'Long dynamic pill strings RMS=${rmsLong.toStringAsFixed(4)} vs Canonical Rive',
        );

        // Case 2: Shorten all 5 strings so all 5 pills collapse onto 1 row
        setStringBoth('string1', 'A');
        setStringBoth('string2', 'B');
        setStringBoth('string3', 'C');
        setStringBoth('string4', 'D');
        setStringBoth('string5', 'E');
        stepBoth(0.1);
        final Uint8List cShort = await _renderCanon(canonAb);
        final Uint8List vShort = await _renderVanim(vanim, renderer, compIdx);
        final double rmsShort = _rmsDiff(cShort, vShort);
        expect(
          rmsShort,
          lessThan(0.045),
          reason:
              'Short collapsed single-row pill strings RMS=${rmsShort.toStringAsFixed(4)} vs Canonical Rive',
        );

        canonSm.dispose();
        canonVmi?.dispose();
        canonAb.dispose();
        rivFile.dispose();
      });
    },
  );

  testWidgets(
    'Glass Battery: live progress 0 -> 100 reflows hug-width digit container next to "%"',
    (WidgetTester tester) async {
      await tester.runAsync(() async {
        final Uint8List rivBytes =
            File('assets/rive_mp_glass_battery.riv').readAsBytesSync();
        final Uint8List vanimBytes = const VectorAnimationCompiler()
            .compileBytes(rivBytes, format: InputAnimationFormat.rive)
            .bytes;
        final CompiledAnimation vanim =
            await CompiledAnimation.fromBytes(vanimBytes);

        final int compIdx = vanim.data.defaultCompositionIndex;
        final AnimationEvaluator eval = AnimationEvaluator(vanim);
        eval.stateMachine = eval.createStateMachineRunner(0);
        eval.advanceStateMachine(0.0);

        // Find the "%" sibling node inside Row 2 (next to the bound digit node)
        final LiveFlexNodeData digitLf = vanim.data.liveFlexNodes.firstWhere(
          (LiveFlexNodeData lf) => lf.textNodeIndex >= 0 && lf.parentFlexIndex >= 0,
        );
        final List<LiveFlexNodeData> siblings = vanim.data.liveFlexNodes
            .where(
              (LiveFlexNodeData lf) =>
                  lf.parentFlexIndex == digitLf.parentFlexIndex &&
                  lf.nodeIndex != digitLf.nodeIndex,
            )
            .toList();
        expect(siblings, isNotEmpty);
        final int pctNodeIdx = siblings.first.nodeIndex;

        eval.viewModelRuntime?.setPropertyByName(compIdx, 'progress', 5.0);
        for (int i = 0; i < 60; i++) {
          eval.advanceStateMachine(1.0 / 60.0);
        }
        final double pctX1Digit = eval.nodeStatesByComp[compIdx][pctNodeIdx].posX;

        eval.viewModelRuntime?.setPropertyByName(compIdx, 'progress', 100.0);
        for (int i = 0; i < 60; i++) {
          eval.advanceStateMachine(1.0 / 60.0);
        }
        final double pctX3Digit = eval.nodeStatesByComp[compIdx][pctNodeIdx].posX;

        expect(
          pctX3Digit,
          greaterThan(pctX1Digit + 20.0),
          reason: '"%" sibling must shift right live as "5" grows to "100"',
        );
      });
    },
  );

  testWidgets(
    'Maasai Hero Banner: Register Now button text centering matches Canonical Rive at 1:1 scale',
    (WidgetTester tester) async {
      await tester.runAsync(() async {
        const int cropW = 260;
        const int cropH = 110;
        const double offY = 540.0;
        final Uint8List rivBytes = File(
          'assets/rive_mp_maasai_inspired_event_hero_banner_concept.riv',
        ).readAsBytesSync();

        // Render Canonical Rive at 1:1 artboard scale around the brown button
        final rive.File f = (await rive.File.decode(
          rivBytes,
          riveFactory: rive.Factory.flutter,
        ))!;
        final rive.Artboard ab = f.defaultArtboard()!;
        final rive.StateMachine? sm = ab.defaultStateMachine();
        sm?.advanceAndApply(0.0);
        final ui.PictureRecorder cRec = ui.PictureRecorder();
        final ui.Canvas cCanvas = ui.Canvas(cRec);
        cCanvas.drawRect(
          const ui.Rect.fromLTWH(0, 0, 260, 110),
          ui.Paint()..color = const ui.Color(0xFF000000),
        );
        cCanvas.translate(0.0, -offY);
        ab.draw(rive.Renderer.make(cCanvas));
        final ui.Image cImg = await cRec.endRecording().toImage(cropW, cropH);
        final Uint8List cPx =
            (await cImg.toByteData(format: ui.ImageByteFormat.rawRgba))!
                .buffer
                .asUint8List();
        cImg.dispose();
        sm?.dispose();
        ab.dispose();
        f.dispose();

        // Compile & render VANIM at 1:1 artboard scale
        final Uint8List vanimBytes = const VectorAnimationCompiler()
            .compileBytes(rivBytes, format: InputAnimationFormat.rive)
            .bytes;
        final CompiledAnimation vanim =
            await CompiledAnimation.fromBytes(vanimBytes);
        final AnimationEvaluator eval = AnimationEvaluator(vanim);
        eval.stateMachine = eval.createStateMachineRunner(0);
        eval.advanceStateMachine(0.0);
        final AnimationRenderer ren =
            AnimationRenderer(animation: vanim, evaluator: eval);
        final ui.PictureRecorder vRec = ui.PictureRecorder();
        final ui.Canvas vCanvas = ui.Canvas(vRec);
        vCanvas.drawRect(
          const ui.Rect.fromLTWH(0, 0, 260, 110),
          ui.Paint()..color = const ui.Color(0xFF000000),
        );
        vCanvas.translate(0.0, -offY);
        ren.paint(vCanvas, compositionIndex: 0, currentFrame: 0.0);
        final ui.Image vImg = await vRec.endRecording().toImage(cropW, cropH);
        final Uint8List vPx =
            (await vImg.toByteData(format: ui.ImageByteFormat.rawRgba))!
                .buffer
                .asUint8List();
        vImg.dispose();
        vanim.dispose();

        ({int bgMinX, int bgMaxX, int txtMinX, int txtMaxX}) scan(Uint8List px) {
          int bgMinX = cropW, bgMaxX = -1, txtMinX = cropW, txtMaxX = -1;
          for (int y = 0; y < cropH; y++) {
            for (int x = 40; x < cropW; x++) {
              final int o = (y * cropW + x) * 4;
              final int r = px[o], g = px[o + 1], b = px[o + 2];
              if ((r - 84).abs() <= 4 &&
                  (g - 33).abs() <= 4 &&
                  (b - 8).abs() <= 4) {
                if (x < bgMinX) bgMinX = x;
                if (x > bgMaxX) bgMaxX = x;
              }
              if (r > 150 && g > 140 && b > 120) {
                if (x < txtMinX) txtMinX = x;
                if (x > txtMaxX) txtMaxX = x;
              }
            }
          }
          return (
            bgMinX: bgMinX,
            bgMaxX: bgMaxX,
            txtMinX: txtMinX,
            txtMaxX: txtMaxX,
          );
        }

        final cBox = scan(cPx);
        final vBox = scan(vPx);
        expect(vBox.bgMinX, closeTo(cBox.bgMinX, 2));
        expect(vBox.bgMaxX, closeTo(cBox.bgMaxX, 2));
        expect(
          vBox.txtMinX,
          closeTo(cBox.txtMinX, 2),
          reason: 'Register Now text left edge must match Canonical Rive',
        );
        expect(
          vBox.txtMaxX,
          closeTo(cBox.txtMaxX, 2),
          reason: 'Register Now text right edge must match Canonical Rive',
        );
        final int vLeftGap = vBox.txtMinX - vBox.bgMinX;
        final int vRightGap = vBox.bgMaxX - vBox.txtMaxX;
        expect(
          (vLeftGap - vRightGap).abs(),
          lessThanOrEqualTo(3),
          reason: 'Register Now text must be horizontally centered inside brown button',
        );
      });
    },
  );
}
