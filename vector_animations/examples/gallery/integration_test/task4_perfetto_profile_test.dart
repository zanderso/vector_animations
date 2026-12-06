// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:developer' as dev;
import 'dart:math' as math;
import 'dart:ui' as ui;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_glsl/vector_animations_glsl.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';

/// Live profile-mode workload driving all 3 backends (VANIM, GLSL, Flutter GPU)
/// on actual screen frames so `adb shell perfetto` captures full CPU UI-thread,
/// Raster-thread, Impeller Vulkan, and GPU timings on Android `mokey`.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Task 4 Perfetto Multi-Backend Live Workload', (WidgetTester tester) async {
    final FlutterGpuPipelineCache gpuCache = await FlutterGpuPipelineCache.load();

    // Preload 4 diverse heavy animations across VANIM, GLSL, and Flutter GPU
    Future<Uint8List> loadBytes(String path) async {
      final ByteData bd = await rootBundle.load(path);
      return bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
    }

    final List<CompiledAnimation> vanimAnims = <CompiledAnimation>[
      await CompiledAnimation.fromBytes(await loadBytes('assets/lottie_happy2016_balanced.vanim')),
      await CompiledAnimation.fromBytes(await loadBytes('assets/vehicles_balanced.vanim')),
      await CompiledAnimation.fromBytes(await loadBytes('assets/complex_lottie_balanced.vanim')),
      await CompiledAnimation.fromBytes(await loadBytes('assets/rive_little_machine_balanced.vanim')),
    ];
    final List<FlutterGpuAnimation> gpuAnims = <FlutterGpuAnimation>[
      await FlutterGpuAnimation.fromBytes(await loadBytes('assets/lottie_happy2016.vgpu'), pipelines: gpuCache),
      await FlutterGpuAnimation.fromBytes(await loadBytes('assets/vehicles.vgpu'), pipelines: gpuCache),
      await FlutterGpuAnimation.fromBytes(await loadBytes('assets/complex_lottie.vgpu'), pipelines: gpuCache),
      await FlutterGpuAnimation.fromBytes(await loadBytes('assets/rive_off_road_car.vgpu'), pipelines: gpuCache),
    ];

    Future<void> runLivePhase(String label, Widget child, Duration dur) async {
      dev.Timeline.startSync('PHASE_$label');
      final List<ui.FrameTiming> timings = <ui.FrameTiming>[];
      void onTimings(List<ui.FrameTiming> t) => timings.addAll(t);
      WidgetsBinding.instance.addTimingsCallback(onTimings);

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(backgroundColor: Colors.black, body: Center(child: child)),
        ),
      );
      // Drive real wall-clock VSync frames (rather than synthetic 16 ms
      // `tester.pump` jumps) so Perfetto captures genuine display-paced UI,
      // Raster, and Impeller Vulkan timings.
      final Stopwatch sw = Stopwatch()..start();
      while (sw.elapsed < dur) {
        WidgetsBinding.instance.scheduleFrame();
        await WidgetsBinding.instance.endOfFrame;
      }
      WidgetsBinding.instance.removeTimingsCallback(onTimings);
      dev.Timeline.finishSync();

      if (timings.isNotEmpty) {
        final List<int> buildUs = timings.map((ui.FrameTiming t) => t.buildDuration.inMicroseconds).toList()..sort();
        final List<int> rasterUs = timings.map((ui.FrameTiming t) => t.rasterDuration.inMicroseconds).toList()..sort();
        final List<int> totalUs = timings.map((ui.FrameTiming t) => t.totalSpan.inMicroseconds).toList()..sort();
        int p(List<int> v, double q) => v[(v.length * q).floor().clamp(0, v.length - 1)];
        // ignore: avoid_print
        print(
          'LIVE\t$label\tframes=${timings.length}\t'
          'buildP50=${p(buildUs, 0.5)}\tbuildP95=${p(buildUs, 0.95)}\t'
          'rasterP50=${p(rasterUs, 0.5)}\trasterP95=${p(rasterUs, 0.95)}\t'
          'totalP50=${p(totalUs, 0.5)}\ttotalP95=${p(totalUs, 0.95)}',
        );
      }
    }

    // Phase 1: VANIM 2x2 live grid (4 heavy animations simultaneously!)
    await runLivePhase(
      'VANIM_2x2',
      _LiveGrid(
        children: <Widget>[
          VectorAnimation.asset('assets/lottie_happy2016_balanced.vanim'),
          VectorAnimation.asset('assets/vehicles_balanced.vanim'),
          VectorAnimation.asset('assets/complex_lottie_balanced.vanim'),
          VectorAnimation.asset('assets/rive_little_machine_balanced.vanim'),
        ],
      ),
      const Duration(seconds: 4),
    );

    // Phase 2: GLSL 2x2 live grid
    await runLivePhase(
      'GLSL_2x2',
      const _LiveGrid(
        children: <Widget>[
          VectorAnimationShader.asset('shaders/complex_lottie.frag', duration: Duration(seconds: 2), outPoint: 120),
          VectorAnimationShader.asset('shaders/complex_svg.frag', duration: Duration(seconds: 3), outPoint: 180),
          VectorAnimationShader.asset('shaders/rive_little_machine.frag', duration: Duration(seconds: 1), outPoint: 60),
          VectorAnimationShader.asset('shaders/svga_pin_jump.frag', duration: Duration(seconds: 3), outPoint: 93),
        ],
      ),
      const Duration(seconds: 4),
    );

    // Phase 3: Flutter GPU 2x2 live grid
    await runLivePhase(
      'VGPU_2x2',
      _LiveGrid(
        children: <Widget>[
          for (final FlutterGpuAnimation a in gpuAnims)
            FlutterGpuAnimationWidget(animation: a, loop: true),
        ],
      ),
      const Duration(seconds: 4),
    );

    // Phase 4: Tight per-animation CPU + GPU breakdown for baseline comparison
    dev.Timeline.startSync('PHASE_MICROBENCH');
    for (int i = 0; i < 4; i++) {
      final CompiledAnimation va = vanimAnims[i];
      final AnimationEvaluator ev = AnimationEvaluator(va);
      final AnimationRenderer rn = AnimationRenderer(animation: va, evaluator: ev, enableStaticSubtreeCaching: true);
      final AnimationClipData clip = va.data.animations.first;
      final double span = math.max(1.0, clip.outPoint - clip.inPoint);
      final List<int> evalSamples = <int>[];
      final List<int> paintSamples = <int>[];
      for (int f = 0; f < 40; f++) {
        final double fr = clip.inPoint + span * (f / 40);
        final Stopwatch s1 = Stopwatch()..start();
        ev.evaluateClip(0, fr);
        s1.stop();
        final Stopwatch s2 = Stopwatch()..start();
        final ui.PictureRecorder rec = ui.PictureRecorder();
        final ui.Canvas c = ui.Canvas(rec, const ui.Rect.fromLTWH(0, 0, 512, 512));
        rn.paint(c, currentFrame: fr);
        final ui.Picture pic = rec.endRecording();
        s2.stop();
        pic.dispose();
        if (f >= 5) {
          evalSamples.add(s1.elapsedMicroseconds);
          paintSamples.add(s2.elapsedMicroseconds);
        }
      }
      evalSamples.sort();
      paintSamples.sort();
      // ignore: avoid_print
      print(
        'MICRO_VANIM\tidx=$i\tevalP50=${evalSamples[evalSamples.length ~/ 2]}us\t'
        'paintP50=${paintSamples[paintSamples.length ~/ 2]}us',
      );
    }

    for (int i = 0; i < 4; i++) {
      final FlutterGpuAnimation ga = gpuAnims[i];
      final FlutterGpuRenderer gr = FlutterGpuRenderer(ga);
      final double span = math.max(1.0, ga.outPoint - ga.inPoint);
      final List<int> cpuSubmitSamples = <int>[];
      final List<int> fullGpuSamples = <int>[];
      for (int f = 0; f < 30; f++) {
        final double fr = ga.inPoint + span * (f / 30);
        final Stopwatch sFull = Stopwatch()..start();
        final Stopwatch sCpu = Stopwatch()..start();
        final Future<ui.Image?> fut = gr.renderFrameAsync(fr, 512, 512);
        sCpu.stop();
        await fut;
        sFull.stop();
        if (f >= 5) {
          cpuSubmitSamples.add(sCpu.elapsedMicroseconds);
          fullGpuSamples.add(sFull.elapsedMicroseconds);
        }
      }
      cpuSubmitSamples.sort();
      fullGpuSamples.sort();
      // ignore: avoid_print
      print(
        'MICRO_VGPU\tidx=$i\tcpuEncodeP50=${cpuSubmitSamples[cpuSubmitSamples.length ~/ 2]}us\t'
        'fullGpuP50=${fullGpuSamples[fullGpuSamples.length ~/ 2]}us',
      );
    }
    dev.Timeline.finishSync();

    for (final CompiledAnimation a in vanimAnims) {
      a.dispose();
    }
    for (final FlutterGpuAnimation a in gpuAnims) {
      a.dispose();
    }
    gpuCache.dispose();
  });
}

class _LiveGrid extends StatelessWidget {
  const _LiveGrid({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 1.0,
      child: GridView.count(
        crossAxisCount: 2,
        physics: const NeverScrollableScrollPhysics(),
        children: children
            .map((Widget w) => Padding(padding: const EdgeInsets.all(4), child: w))
            .toList(),
      ),
    );
  }
}
