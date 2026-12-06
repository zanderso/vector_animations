// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// ignore_for_file: avoid_print

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:rive/rive.dart' as rive;
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';
import 'package:vector_animations_example/canonical_rive.dart';

const int _kSize = 384;
final Directory _outDir = Directory('test/comparison_screenshots');

double _computeRms(Uint8List a, Uint8List b) {
  double sumSq = 0.0;
  final int n = a.length;
  for (int i = 0; i < n; i++) {
    final double d = (a[i] - b[i]) / 255.0;
    sumSq += d * d;
  }
  return math.sqrt(sumSq / n);
}

Future<Uint8List> _renderCanonical(rive.Artboard ab) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, _kSize.toDouble(), _kSize.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF000000),
  );
  final double sx = _kSize / ab.width;
  final double sy = _kSize / ab.height;
  final double s = math.min(sx, sy);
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
  int compIdx,
) async {
  final CompositionData comp = vanim.data.compositions[compIdx];
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, _kSize.toDouble(), _kSize.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF000000),
  );
  final double sx = _kSize / comp.width;
  final double sy = _kSize / comp.height;
  final double s = math.min(sx, sy);
  canvas.save();
  canvas.translate(
    (_kSize - comp.width * s) / 2,
    (_kSize - comp.height * s) / 2,
  );
  canvas.scale(s, s);
  renderer.paint(
    canvas,
    compositionIndex: compIdx,
  );
  canvas.restore();
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(_kSize, _kSize);
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  pic.dispose();
  return bd!.buffer.asUint8List();
}

Future<void> _saveSideBySide(
  String filename,
  Uint8List canonRgba,
  Uint8List vanimRgba,
) async {
  _outDir.createSync(recursive: true);
  final int w = _kSize * 3;
  final int h = _kSize;
  final Uint8List out = Uint8List(w * h * 4);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < _kSize; x++) {
      final int src = (y * _kSize + x) * 4;
      final int d0 = (y * w + x) * 4;
      final int d1 = (y * w + x + _kSize) * 4;
      final int d2 = (y * w + x + _kSize * 2) * 4;
      for (int c = 0; c < 4; c++) {
        out[d0 + c] = canonRgba[src + c];
        out[d1 + c] = vanimRgba[src + c];
      }
      out[d2 + 0] = math.min(255, (canonRgba[src + 0] - vanimRgba[src + 0]).abs() * 4);
      out[d2 + 1] = math.min(255, (canonRgba[src + 1] - vanimRgba[src + 1]).abs() * 4);
      out[d2 + 2] = math.min(255, (canonRgba[src + 2] - vanimRgba[src + 2]).abs() * 4);
      out[d2 + 3] = 255;
    }
  }
  final ui.ImmutableBuffer buf = await ui.ImmutableBuffer.fromUint8List(out);
  final ui.ImageDescriptor desc = ui.ImageDescriptor.raw(
    buf,
    width: w,
    height: h,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final ui.Codec codec = await desc.instantiateCodec();
  final ui.FrameInfo fi = await codec.getNextFrame();
  final ByteData? png = await fi.image.toByteData(format: ui.ImageByteFormat.png);
  File('${_outDir.path}/$filename').writeAsBytesSync(png!.buffer.asUint8List());
  fi.image.dispose();
  codec.dispose();
  desc.dispose();
  buf.dispose();
}

void _stepBoth(
  rive.Artboard canonAb,
  rive.StateMachine canonSm,
  rive.ViewModelInstance? canonVmi,
  AnimationEvaluator eval,
  double totalSec,
) {
  const double dt = 1.0 / 60.0;
  final int steps = (totalSec / dt).round();
  for (int i = 0; i < steps; i++) {
    canonSm.advanceAndApply(dt);
    canonVmi?.handleCallbacks();
    eval.advanceStateMachine(dt);
  }
}

/// Finds the current artboard-space center of a pill button node in VANIM by
/// locating the live world transform of the pill text or listener target node.
Offset _findVanimNodeCenter(
  AnimationEvaluator eval,
  CompiledAnimation vanim,
  int compIdx,
  int nodeIdx,
) {
  final CompositionData comp = vanim.data.compositions[compIdx];
  final List<EvaluatedNodeState> states = eval.nodeStatesByComp[compIdx];
  // Walk up parents to sum local positions (pill menu nodes are axis-aligned).
  double wx = 0.0;
  double wy = 0.0;
  int cur = nodeIdx;
  while (cur >= 0 && cur < comp.nodes.length) {
    wx += states[cur].posX;
    wy += states[cur].posY;
    cur = comp.nodes[cur].parentIndex;
  }
  // Find child rect geometry for center offset.
  double w = 100.0;
  double h = 50.0;
  for (final int gid in comp.nodes[nodeIdx].geometryIds) {
    final Float32List? p =
        eval.geometryParamOverrides[gid] ?? vanim.data.geometries[gid].params;
    if (p != null && p.length >= 4 && p[2] > 1.0 && p[3] > 1.0) {
      w = p[2];
      h = p[3];
      break;
    }
  }
  for (final int child in vanim.childrenByComp[compIdx][nodeIdx]) {
    for (final int gid in comp.nodes[child].geometryIds) {
      final Float32List? p =
          eval.geometryParamOverrides[gid] ?? vanim.data.geometries[gid].params;
      if (p != null && p.length >= 4 && p[2] > 1.0 && p[3] > 1.0) {
        w = p[2];
        h = p[3];
        break;
      }
    }
  }
  return Offset(wx + w * 0.5, wy + h * 0.5);
}

void main() {
  setUpAll(() async {
    await rive.RiveNative.init();
  });

  testWidgets(
    'Auto-Wrapping Pill Menu: opening 2, 3, and all 4 pill menus simultaneously matches Canonical in layout, card height, hit-testing, and row bounce',
    (WidgetTester tester) async {
      await tester.runAsync(() async {
        final Uint8List rivBytes = File(
          'assets/rive_mp_auto_wrapping_pill_menu.riv',
        ).readAsBytesSync();
        final Uint8List shippedVanimBytes = File(
          'assets/rive_mp_auto_wrapping_pill_menu_balanced.vanim',
        ).readAsBytesSync();
        final Uint8List freshVanimBytes = VectorAnimationCompiler()
            .compileRive(
              rivBytes,
              optimization: OptimizationConfig.balanced(),
            )
            .bytes;
        expect(
          shippedVanimBytes,
          equals(freshVanimBytes),
          reason: 'Shipped pill_menu_balanced.vanim must match fresh compile',
        );

        final rive.File? rivFile = await rive.File.decode(
          rivBytes,
          riveFactory: rive.Factory.flutter,
        );
        expect(rivFile, isNotNull);

        final CompiledAnimation vanim =
            await CompiledAnimation.fromBytes(freshVanimBytes);
        expect(
          vanim.data.liveFlexNodes,
          isNotEmpty,
          reason: 'Pill menu must compile live runtime Flexbox nodes',
        );

        final int compIdx = vanim.data.defaultCompositionIndex;
        final rive.Artboard canonAb = rivFile!.defaultArtboard()!;
        final rive.StateMachine canonSm = canonAb.defaultStateMachine()!;
        final rive.ViewModelInstance? canonVmi =
            bindDefaultViewModel(rivFile, canonAb, sm: canonSm);
        expect(canonVmi, isNotNull);

        final AnimationEvaluator eval = AnimationEvaluator(vanim);
        final StateMachineRunner runner = eval.createStateMachineRunner(0);
        eval.stateMachine = runner;
        final AnimationRenderer renderer = AnimationRenderer(
          animation: vanim,
          evaluator: eval,
        );

        canonSm.advanceAndApply(0.0);
        canonVmi!.handleCallbacks();
        eval.advanceStateMachine(0.0);

        // Locate the 4 top-level clickable pill hit targets from vmListenerActions
        // (pointerDown toggles bool, bool2, bool3, bool4).
        final Map<int, int> targetNodeByVmProp = <int, int>{};
        for (final VmListenerActionData act in vanim.data.vmListenerActions) {
          if (act.triggerKind == VmActionTriggerKind.pointer &&
              act.op == VmActionOp.toggleBool &&
              act.targetPath.length >= 2) {
            targetNodeByVmProp[act.targetPath[1]] = act.targetNodeIndex;
          }
        }
        // ViewModel properties: bool(14)=Activity, bool2(13)=Mood, bool3(12)=Workout, bool4(11)=Food
        final List<(String label, String vmPropName, int vmPropIdx)> menus =
            <(String, String, int)>[
          ('Activity', 'bool', 14),
          ('Mood', 'bool2', 13),
          ('Workout', 'bool3', 12),
          ('Food', 'bool4', 11),
        ];
        for (final (_, _, int pidx) in menus) {
          expect(
            targetNodeByVmProp.containsKey(pidx),
            isTrue,
            reason: 'Expected pointer toggle listener for VM prop $pidx',
          );
        }

        Future<double> clickAndVerify(String tag, int vmPropIdx) async {
          final int targetNode = targetNodeByVmProp[vmPropIdx]!;
          final Offset pt =
              _findVanimNodeCenter(eval, vanim, compIdx, targetNode);
          final rive.Vec2D rPt = rive.Vec2D.fromValues(pt.dx, pt.dy);

          canonSm.pointerMove(rPt);
          renderer.dispatchPointerEvent(
            PointerListenerEvent.pointerMove,
            pt,
            runner,
            compositionIndex: compIdx,
          );
          _stepBoth(canonAb, canonSm, canonVmi, eval, 0.05);

          canonSm.pointerDown(rPt);
          renderer.dispatchPointerEvent(
            PointerListenerEvent.pointerDown,
            pt,
            runner,
            compositionIndex: compIdx,
          );
          _stepBoth(canonAb, canonSm, canonVmi, eval, 0.05);

          canonSm.pointerUp(rPt);
          renderer.dispatchPointerEvent(
            PointerListenerEvent.pointerUp,
            pt,
            runner,
            compositionIndex: compIdx,
          );
          // Move pointer off pill so hover state does not skew comparison.
          const Offset offPt = Offset(-1000, -1000);
          canonSm.pointerMove(rive.Vec2D.fromValues(-1000, -1000));
          renderer.dispatchPointerEvent(
            PointerListenerEvent.pointerMove,
            offPt,
            runner,
            compositionIndex: compIdx,
          );
          // Let slide-in + row bounce settle completely (0.45s).
          _stepBoth(canonAb, canonSm, canonVmi, eval, 0.45);

          final Uint8List cRgba = await _renderCanonical(canonAb);
          final Uint8List vRgba = await _renderVanim(renderer, vanim, compIdx);
          final double rms = _computeRms(cRgba, vRgba);
          await _saveSideBySide('pill_multi_$tag.png', cRgba, vRgba);
          print('[PILL_MULTI] $tag click@(${pt.dx.toStringAsFixed(1)},${pt.dy.toStringAsFixed(1)}) RMS=${rms.toStringAsFixed(4)}');
          return rms;
        }

        // Open all 4 menus sequentially via live pointer clicks at reflowed positions!
        final double rms1 = await clickAndVerify('1_activity', 14);
        final double rms2 = await clickAndVerify('2_activity_mood', 13);
        final double rms3 = await clickAndVerify('3_activity_mood_workout', 12);
        final double rms4 = await clickAndVerify('4_all_four_open', 11);

        // Verify all 4 VM booleans are actually TRUE in both Canonical and VANIM!
        for (final (String label, String name, int pidx) in menus) {
          expect(
            findViewModelBoolean(canonVmi, name)?.value,
            isTrue,
            reason: 'Canonical $label ($name) must be open after reflowed click',
          );
          expect(
            eval.viewModelRuntime?.getBool(<int>[0, pidx]),
            isTrue,
            reason: 'VANIM $label ($name) must be open after reflowed click',
          );
        }

        // Close Activity & Mood while keeping Workout + Food open simultaneously!
        final double rms5 = await clickAndVerify('5_close_activity', 14);
        final double rms6 = await clickAndVerify('6_workout_food_only', 13);

        // Close Workout & Food to return to initial 2-row rest state!
        final double rms7 = await clickAndVerify('7_food_only', 12);
        final double rms8 = await clickAndVerify('8_all_closed', 11);

        // Assert tight visual parity across ALL single, multi-open, and close states!
        expect(rms1, lessThan(0.055), reason: '1 menu open (Activity)');
        expect(rms2, lessThan(0.060), reason: '2 menus open (Activity + Mood)');
        expect(rms3, lessThan(0.065), reason: '3 menus open (Activity + Mood + Workout)');
        expect(rms4, lessThan(0.070), reason: 'All 4 menus open simultaneously');
        expect(rms5, lessThan(0.065), reason: '3 menus open after closing Activity');
        expect(rms6, lessThan(0.060), reason: '2 bottom menus open (Workout + Food)');
        expect(rms7, lessThan(0.055), reason: '1 menu open (Food)');
        expect(rms8, lessThan(0.040), reason: 'All menus closed back to rest');

        canonSm.dispose();
        canonVmi.dispose();
        canonAb.dispose();
        rivFile.dispose();
      });
    },
  );
}
