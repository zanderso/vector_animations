// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:ui' as ui;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:lottie/lottie.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';
import 'package:vector_animations_example/gen/dotdart_lotties.g.dart';

/// Task 7 AOT `--profile` benchmark and accuracy comparison:
/// Canonical `package:lottie` vs `VANIM` (`size`/`balanced`/`speed`) vs
/// `Flutter GPU (.vgpu)` vs `package:dotdart` (`CustomPainter`).
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const int kRmsSize = 256;
  const int kBenchSize = 512;

  Future<Uint8List> loadAsset(String path) async {
    final ByteData bd = await rootBundle.load(path);
    return bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
  }

  double computeRms(Uint8List a, Uint8List b) {
    double sumSq = 0.0;
    final int n = math.min(a.length, b.length);
    for (int i = 0; i < n; i++) {
      final double d = (a[i] - b[i]) / 255.0;
      sumSq += d * d;
    }
    return n > 0 ? math.sqrt(sumSq / n) : 0.0;
  }

  Future<List<CustomPainter>> mountDotdartPainters(
    WidgetTester tester,
    List<Widget> widgets,
  ) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(children: widgets),
      ),
    );
    await tester.pump();
    return tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .where((CustomPaint c) => c.painter != null)
        .map((CustomPaint c) => c.painter!)
        .toList();
  }

  Future<Uint8List> renderToRgba(
    int size,
    void Function(ui.Canvas canvas) paint,
  ) async {
    final ui.PictureRecorder rec = ui.PictureRecorder();
    paint(ui.Canvas(rec));
    final ui.Picture pic = rec.endRecording();
    final ui.Image img = await pic.toImage(size, size);
    final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    pic.dispose();
    img.dispose();
    return bd!.buffer.asUint8List();
  }

  double median(List<int> xs) {
    final List<int> s = List<int>.of(xs)..sort();
    return s[s.length ~/ 2].toDouble();
  }

  testWidgets('Task 7 dotdart vs VANIM vs Canonical vs Flutter GPU AOT Benchmark', (
    WidgetTester tester,
  ) async {
    final FlutterGpuPipelineCache gpuCache = await FlutterGpuPipelineCache.load();

    final List<({String key, Widget Function(double p, double w, double h) dotdart})>
        items = <({String key, Widget Function(double p, double w, double h) dotdart})>[
      (
        key: 'lottie_nested_paints',
        dotdart: (double p, double w, double h) =>
            $DotdartLotties.lottieNestedPaints(width: w, height: h, progress: p),
      ),
      (
        key: 'lottie_2parents_matte',
        dotdart: (double p, double w, double h) =>
            $DotdartLotties.lottie2parentsMatte(width: w, height: h, progress: p),
      ),
      (
        key: 'lottie_animated_trim',
        dotdart: (double p, double w, double h) =>
            $DotdartLotties.lottieAnimatedTrim(width: w, height: h, progress: p),
      ),
      (
        key: 'complex_lottie',
        dotdart: (double p, double w, double h) =>
            $DotdartLotties.complexLottie(width: w, height: h, progress: p),
      ),
      (
        key: 'lottie_job_cards',
        dotdart: (double p, double w, double h) =>
            $DotdartLotties.lottieJobCards(width: w, height: h, progress: p),
      ),
    ];

    // 1. Pixel RMS comparison vs Canonical `package:lottie` at t=0, 25%, 50%, 75%
    for (final item in items) {
      final Uint8List rawJson = await loadAsset('assets/${item.key}.json');
      final LottieComposition comp = LottieComposition.parseJsonBytes(rawJson);
      final LottieDrawable drawable =
          LottieDrawable(comp, frameRate: FrameRate.max);

      final CompiledAnimation vanimBal = await CompiledAnimation.fromBytes(
        await loadAsset('assets/${item.key}_balanced.vanim'),
      );
      final AnimationEvaluator eval = AnimationEvaluator(vanimBal);
      final AnimationRenderer rend =
          AnimationRenderer(animation: vanimBal, evaluator: eval);

      final FlutterGpuAnimation vgpuAnim = await FlutterGpuAnimation.fromBytes(
        await loadAsset('assets/${item.key}.vgpu'),
        pipelines: gpuCache,
      );
      final FlutterGpuRenderer vgpuRend = FlutterGpuRenderer(vgpuAnim);

      double maxVanimRms = 0.0;
      double maxDotdartRms = 0.0;
      double maxGpuRms = 0.0;

      for (final double frac in const <double>[0.0, 0.25, 0.5, 0.75]) {
        final Uint8List refPx = await renderToRgba(kRmsSize, (ui.Canvas c) {
          drawable.setProgress(frac);
          drawable.draw(
            c,
            const ui.Rect.fromLTWH(0, 0, kRmsSize * 1.0, kRmsSize * 1.0),
            fit: BoxFit.contain,
            alignment: Alignment.center,
          );
        });

        final double frame =
            vanimBal.data.inPoint + (vanimBal.data.outPoint - vanimBal.data.inPoint) * frac;
        eval.evaluateClip(0, frame);
        final Uint8List vanimPx = await renderToRgba(kRmsSize, (ui.Canvas c) {
          final FittedSizes fit = applyBoxFit(
            BoxFit.contain,
            vanimBal.size,
            const ui.Size(kRmsSize * 1.0, kRmsSize * 1.0),
          );
          c.save();
          c.translate(
            (kRmsSize - fit.destination.width) * 0.5,
            (kRmsSize - fit.destination.height) * 0.5,
          );
          c.scale(
            fit.destination.width / vanimBal.size.width,
            fit.destination.height / vanimBal.size.height,
          );
          rend.paint(c, currentFrame: frame);
          c.restore();
        });

        final FittedSizes fit = applyBoxFit(
          BoxFit.contain,
          vanimBal.size,
          const ui.Size(kRmsSize * 1.0, kRmsSize * 1.0),
        );
        final List<CustomPainter> mountedDd = await mountDotdartPainters(
          tester,
          <Widget>[item.dotdart(frac, fit.destination.width, fit.destination.height)],
        );
        final CustomPainter ddPainter = mountedDd.first;
        final Uint8List ddPx = await renderToRgba(kRmsSize, (ui.Canvas c) {
          c.save();
          c.translate(
            (kRmsSize - fit.destination.width) * 0.5,
            (kRmsSize - fit.destination.height) * 0.5,
          );
          ddPainter.paint(c, fit.destination);
          c.restore();
        });

        final ui.Image? gpuImg = await vgpuRend.renderFrameAsync(
          vgpuAnim.inPoint + (vgpuAnim.outPoint - vgpuAnim.inPoint) * frac,
          kRmsSize,
          kRmsSize,
        );
        final ByteData? gpuBd =
            await gpuImg!.toByteData(format: ui.ImageByteFormat.rawRgba);

        maxVanimRms = math.max(maxVanimRms, computeRms(refPx, vanimPx));
        maxDotdartRms = math.max(maxDotdartRms, computeRms(refPx, ddPx));
        maxGpuRms =
            math.max(maxGpuRms, computeRms(refPx, gpuBd!.buffer.asUint8List()));
      }

      debugPrint(
        'T7_RMS\t${item.key}\tVANIM=${maxVanimRms.toStringAsFixed(4)}\t'
        'DOTDART=${maxDotdartRms.toStringAsFixed(4)}\t'
        'VGPU=${maxGpuRms.toStringAsFixed(4)}',
      );
      vanimBal.dispose();
    }

    // 2. Interleaved AOT CPU & GPU (512x512) timing across small/medium/XL assets
    for (final item in <({String key, Widget Function(double p, double w, double h) dotdart})>[
      items[2], // lottie_animated_trim (7.8 KB)
      items[3], // complex_lottie (22 KB)
      items[4], // lottie_job_cards (979 KB!)
    ]) {
      final Uint8List rawJson = await loadAsset('assets/${item.key}.json');
      final LottieComposition comp = LottieComposition.parseJsonBytes(rawJson);
      final LottieDrawable lottieDraw =
          LottieDrawable(comp, frameRate: FrameRate.max);

      final CompiledAnimation vanimBal = await CompiledAnimation.fromBytes(
        await loadAsset('assets/${item.key}_balanced.vanim'),
      );
      final AnimationEvaluator evalBal = AnimationEvaluator(vanimBal);
      final AnimationRenderer rendBal =
          AnimationRenderer(animation: vanimBal, evaluator: evalBal);

      final CompiledAnimation vanimSpd = await CompiledAnimation.fromBytes(
        await loadAsset('assets/${item.key}_speed.vanim'),
      );
      final AnimationEvaluator evalSpd = AnimationEvaluator(vanimSpd);
      final AnimationRenderer rendSpd =
          AnimationRenderer(animation: vanimSpd, evaluator: evalSpd);

      final FlutterGpuAnimation vgpuAnim = await FlutterGpuAnimation.fromBytes(
        await loadAsset('assets/${item.key}.vgpu'),
        pipelines: gpuCache,
      );
      final FlutterGpuRenderer vgpuRend = FlutterGpuRenderer(vgpuAnim);

      // Keep 20 live mounted dotdart painters spanning 0..1 progress so
      // TextPainter resources remain allocated throughout the benchmark!
      final FittedSizes benchFit = applyBoxFit(
        BoxFit.contain,
        vanimBal.size,
        const ui.Size(kBenchSize * 1.0, kBenchSize * 1.0),
      );
      final List<CustomPainter> ddPainters = await mountDotdartPainters(
        tester,
        List<Widget>.generate(
          20,
          (int i) => item.dotdart(
            i / 20.0,
            benchFit.destination.width,
            benchFit.destination.height,
          ),
        ),
      );

      const ui.Rect benchRect =
          ui.Rect.fromLTWH(0, 0, kBenchSize * 1.0, kBenchSize * 1.0);
      final ui.Size benchSize = benchFit.destination;

      Future<(double cpu, double gpu)> benchPainter(
        void Function(ui.Canvas c, int i) draw,
      ) async {
        for (int i = 0; i < 6; i++) {
          final ui.PictureRecorder rec = ui.PictureRecorder();
          draw(ui.Canvas(rec), i);
          final ui.Picture p = rec.endRecording();
          final ui.Image im = await p.toImage(kBenchSize, kBenchSize);
          im.dispose();
          p.dispose();
        }
        final List<int> cpuSamples = <int>[];
        final List<int> gpuSamples = <int>[];
        for (int i = 0; i < 30; i++) {
          final Stopwatch sw = Stopwatch()..start();
          final ui.PictureRecorder rec = ui.PictureRecorder();
          draw(ui.Canvas(rec), i);
          final ui.Picture p = rec.endRecording();
          final int cpuUs = sw.elapsedMicroseconds;
          final ui.Image im = await p.toImage(kBenchSize, kBenchSize);
          final int gpuUs = sw.elapsedMicroseconds;
          im.dispose();
          p.dispose();
          cpuSamples.add(cpuUs);
          gpuSamples.add(gpuUs);
        }
        return (median(cpuSamples), median(gpuSamples));
      }

      final (double lCpu, double lGpu) = await benchPainter((ui.Canvas c, int i) {
        lottieDraw.setProgress((i % 20) / 20.0);
        lottieDraw.draw(c, benchRect, fit: BoxFit.contain);
      });
      final (double vbCpu, double vbGpu) = await benchPainter((ui.Canvas c, int i) {
        final double f = vanimBal.data.inPoint +
            (vanimBal.data.outPoint - vanimBal.data.inPoint) * ((i % 20) / 20.0);
        evalBal.evaluateClip(0, f);
        rendBal.paint(c, currentFrame: f);
      });
      final (double vsCpu, double vsGpu) = await benchPainter((ui.Canvas c, int i) {
        final double f = vanimSpd.data.inPoint +
            (vanimSpd.data.outPoint - vanimSpd.data.inPoint) * ((i % 20) / 20.0);
        evalSpd.evaluateClip(0, f);
        rendSpd.paint(c, currentFrame: f);
      });
      final (double ddCpu, double ddGpu) = await benchPainter((ui.Canvas c, int i) {
        ddPainters[i % ddPainters.length].paint(c, benchSize);
      });

      final List<int> vgpuCpu = <int>[];
      final List<int> vgpuFull = <int>[];
      for (int i = 0; i < 6; i++) {
        await vgpuRend.renderFrameAsync(
          vgpuAnim.inPoint + (vgpuAnim.outPoint - vgpuAnim.inPoint) * ((i % 20) / 20.0),
          kBenchSize,
          kBenchSize,
        );
      }
      for (int i = 0; i < 30; i++) {
        final double f = vgpuAnim.inPoint +
            (vgpuAnim.outPoint - vgpuAnim.inPoint) * ((i % 20) / 20.0);
        final Stopwatch sw = Stopwatch()..start();
        final ui.Image? im = await vgpuRend.renderFrameAsync(f, kBenchSize, kBenchSize);
        final int fullUs = sw.elapsedMicroseconds;
        final Stopwatch sw2 = Stopwatch()..start();
        vgpuRend.renderFrame(f, kBenchSize, kBenchSize);
        final int encUs = sw2.elapsedMicroseconds;
        expect(im, isNotNull);
        vgpuCpu.add(encUs);
        vgpuFull.add(fullUs);
      }

      debugPrint(
        'T7_BENCH\t${item.key}\t'
        'LOTTIE=${lCpu.round()}/${lGpu.round()}us\t'
        'VANIM_BAL=${vbCpu.round()}/${vbGpu.round()}us\t'
        'VANIM_SPD=${vsCpu.round()}/${vsGpu.round()}us\t'
        'DOTDART=${ddCpu.round()}/${ddGpu.round()}us\t'
        'VGPU=${median(vgpuCpu).round()}/${median(vgpuFull).round()}us',
      );
      vanimBal.dispose();
      vanimSpd.dispose();
    }
  });
}
