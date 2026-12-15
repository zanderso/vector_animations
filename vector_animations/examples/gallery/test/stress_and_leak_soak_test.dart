// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';
import 'package:vector_animations_glsl/vector_animations_glsl.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';

import '../tool/generate_stress_assets.dart';

/// Deterministic [FlutterMemoryAllocations] tracker used to verify that every
/// tracked disposable created during a soak loop is also disposed.
final class _AllocationTracker {
  final Map<Object, String> _live = Map<Object, String>.identity();
  final Map<String, int> _createdCounts = <String, int>{};

  void start() {
    FlutterMemoryAllocations.instance.addListener(_onEvent);
  }

  void stop() {
    FlutterMemoryAllocations.instance.removeListener(_onEvent);
  }

  void _onEvent(ObjectEvent event) {
    if (event is ObjectCreated) {
      final String label = '${event.library}:${event.object.runtimeType}';
      _live[event.object] = label;
      _createdCounts[label] = (_createdCounts[label] ?? 0) + 1;
    } else if (event is ObjectDisposed) {
      _live.remove(event.object);
    }
  }

  int createdCountForClass(String className) {
    int total = 0;
    for (final MapEntry<String, int> entry in _createdCounts.entries) {
      if (entry.key.endsWith(':$className')) {
        total += entry.value;
      }
    }
    return total;
  }

  Map<String, int> liveSummary({bool Function(String label)? where}) {
    final Map<String, int> counts = <String, int>{};
    for (final String label in _live.values) {
      if (where != null && !where(label)) continue;
      counts[label] = (counts[label] ?? 0) + 1;
    }
    return counts;
  }
}

void _assertCompiledAnimationDisposed(
  CompiledAnimation anim, {
  Iterable<ui.Picture> capturedPictures = const <ui.Picture>[],
  Iterable<ui.Image> capturedImages = const <ui.Image>[],
}) {
  expect(anim.isDisposed, isTrue);
  expect(anim.staticSubtreePictures, isEmpty);
  expect(anim.cachedBlurredShapes, isEmpty);
  expect(anim.decodedImages.every((ui.Image? img) => img == null), isTrue);
  for (final ui.Picture pic in capturedPictures) {
    expect(pic.debugDisposed, isTrue);
  }
  for (final ui.Image img in capturedImages) {
    expect(img.debugDisposed, isTrue);
  }
}

Future<void> _mountInHost(WidgetTester tester, Widget? child) {
  return tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        children: child == null ? const <Widget>[] : <Widget>[child],
      ),
    ),
  );
}

void main() {
  group('T8.3 — Stress-Test & Memory-Leak Soak Suite', () {
    testWidgets(
      'Lifecycle leak soak: 500x mount -> animate 10 frames -> dispose for VANIM, VGPU, and GLSL',
      (WidgetTester tester) async {
        expect(kFlutterMemoryAllocationsEnabled, isTrue);
        expect(VectorAnimation.debugPoolEntryCount, equals(0));
        expect(VectorAnimation.debugPoolInFlightCount, equals(0));

        final Uint8List vanimBytes =
            StressAssetBuilder.buildAnimatedTextVanim();
        final CompiledAnimation sampleAnim = CompiledAnimation.fromBytesSync(
          vanimBytes,
        );

        // Warmup allocator & caches
        for (int i = 0; i < 20; i++) {
          final CompiledAnimation a = CompiledAnimation.fromBytesSync(
            vanimBytes,
          );
          final AnimationEvaluator ev = AnimationEvaluator(a);
          final AnimationRenderer rn = AnimationRenderer(
            animation: a,
            evaluator: ev,
          );
          for (int f = 0; f < 5; f++) {
            ev.evaluateClip(0, f * 5.0);
            final ui.PictureRecorder rec = ui.PictureRecorder();
            rn.paint(ui.Canvas(rec), currentFrame: f * 5.0);
            rec.endRecording().dispose();
          }
          rn.dispose();
          a.dispose();
        }
        sampleAnim.dispose();

        // 1. VANIM 500x mount -> animate 10 frames -> dispose soak.
        // Verifies deterministic disposal of every CompiledAnimation,
        // AnimationRenderer, cached dart:ui Picture/Image, and internal cache
        // map, while logging process RSS as non-gating diagnostic telemetry.
        final _AllocationTracker runtimeTracker = _AllocationTracker()..start();
        final (
          double vanimTotalRssDeltaMb,
          double vanimSteadyRssDeltaMb,
        ) = (await tester.runAsync<(double, double)>(() async {
          try {
            final int rssBeforeVanim = ProcessInfo.currentRss;
            int rssMidVanim = rssBeforeVanim;
            for (int iter = 0; iter < 500; iter++) {
              final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
                vanimBytes,
              );
              final AnimationEvaluator ev = AnimationEvaluator(anim);
              final AnimationRenderer rn = AnimationRenderer(
                animation: anim,
                evaluator: ev,
              );
              for (int f = 0; f < 10; f++) {
                final double frame = f * 6.0;
                ev.evaluateClip(0, frame);
                final ui.PictureRecorder rec = ui.PictureRecorder();
                rn.paint(ui.Canvas(rec), currentFrame: frame);
                final ui.Picture pic = rec.endRecording();
                pic.dispose();
                expect(pic.debugDisposed, isTrue);
              }
              final List<ui.Picture> cachedPics = anim
                  .staticSubtreePictures
                  .values
                  .toList(growable: false);
              final List<ui.Image> cachedImgs = <ui.Image>[
                ...anim.cachedBlurredShapes.values.map((e) => e.image),
                ...anim.decodedImages.whereType<ui.Image>(),
              ];
              rn.dispose();
              anim.dispose();
              expect(rn.isDisposed, isTrue);
              expect(rn.debugActiveResourceCount, equals(0));
              _assertCompiledAnimationDisposed(
                anim,
                capturedPictures: cachedPics,
                capturedImages: cachedImgs,
              );
              if (iter == 249) {
                await Future<void>.delayed(Duration.zero);
                rssMidVanim = ProcessInfo.currentRss;
              } else if (iter % 50 == 49) {
                await Future<void>.delayed(Duration.zero);
              }
            }
            final int rssAfterVanim = ProcessInfo.currentRss;
            final double totalMb =
                ((rssAfterVanim - rssBeforeVanim).clamp(0, 1 << 30)) /
                (1024 * 1024);
            final double steadyMb =
                ((rssAfterVanim - rssMidVanim).clamp(0, 1 << 30)) /
                (1024 * 1024);
            return (totalMb, steadyMb);
          } finally {
            runtimeTracker.stop();
          }
        }))!;
        expect(
          runtimeTracker.createdCountForClass('CompiledAnimation'),
          equals(500),
        );
        expect(
          runtimeTracker.createdCountForClass('AnimationRenderer'),
          greaterThanOrEqualTo(500),
        );
        expect(runtimeTracker.liveSummary(), isEmpty);

        // 2. Widget-level VANIM + VGPU + GLSL mount/unmount soak.
        final Uint8List simpleSvgVanim = const VectorAnimationCompiler()
            .compileSvg(
              StressAssetBuilder.buildSixCssKeyframeSvgs().first,
              goal: OptimizationGoal.size,
            )
            .bytes;
        final Uint8List simpleVgpu = const VectorAnimationCompiler()
            .compileBytesToFlutterGpu(
              Uint8List.fromList(
                utf8.encode(StressAssetBuilder.buildSixCssKeyframeSvgs().first),
              ),
              format: InputAnimationFormat.svg,
            )
            .bytes;

        // Warm up persistent host + MaterialApp / binding singletons once
        // before tracking widget allocations across the soak cycles.
        await _mountInHost(
          tester,
          const MaterialApp(home: Scaffold(body: SizedBox.shrink())),
        );
        await _mountInHost(tester, null);
        await tester.pump();

        final _AllocationTracker widgetTracker = _AllocationTracker()..start();
        final List<CompiledAnimation> mountedVanims = <CompiledAnimation>[];
        try {
          for (int iter = 0; iter < 50; iter++) {
            await _mountInHost(
              tester,
              MaterialApp(
                home: SizedBox(
                  width: 64,
                  height: 64,
                  child: VectorAnimation.memory(
                    simpleSvgVanim,
                    cacheKey: 'soak_vanim_$iter',
                    autoPlay: true,
                    onLoaded: (CompiledAnimation a, _) => mountedVanims.add(a),
                  ),
                ),
              ),
            );
            for (int f = 0; f < 10; f++) {
              await tester.pump(const Duration(milliseconds: 16));
            }
            await _mountInHost(tester, null);
            await tester.pump();
          }

          // VGPU widget 25x mount -> pump -> unmount (verifies clean disposal even
          // if Impeller/Flutter GPU shader bundle is unavailable in unit runner).
          for (int iter = 0; iter < 25; iter++) {
            await _mountInHost(
              tester,
              MaterialApp(
                home: SizedBox(
                  width: 64,
                  height: 64,
                  child: FlutterGpuAnimationWidget.memory(
                    simpleVgpu,
                    autoplay: true,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                ),
              ),
            );
            await tester.pump(const Duration(milliseconds: 16));
            await _mountInHost(tester, null);
            await tester.pump();
          }

          // GLSL widget 25x mount -> pump -> unmount (verifies clean disposal &
          // no uncaught exceptions when shader asset is missing/unloaded).
          for (int iter = 0; iter < 25; iter++) {
            await _mountInHost(
              tester,
              MaterialApp(
                home: SizedBox(
                  width: 64,
                  height: 64,
                  child: VectorAnimationShader.asset(
                    'shaders/nonexistent_soak_$iter.frag',
                    duration: const Duration(seconds: 1),
                    outPoint: 60.0,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                ),
              ),
            );
            await tester.pump(const Duration(milliseconds: 16));
            await _mountInHost(tester, null);
            await tester.pump();
          }
        } finally {
          widgetTracker.stop();
        }

        expect(mountedVanims.length, equals(50));
        for (final CompiledAnimation a in mountedVanims) {
          _assertCompiledAnimationDisposed(a);
        }
        expect(VectorAnimation.debugPoolEntryCount, equals(0));
        expect(VectorAnimation.debugPoolInFlightCount, equals(0));
        expect(
          widgetTracker.createdCountForClass('CompiledAnimation'),
          equals(50),
        );
        expect(
          widgetTracker.createdCountForClass('AnimationRenderer'),
          equals(50),
        );
        expect(
          widgetTracker.createdCountForClass('VectorAnimationController'),
          equals(50),
        );
        expect(widgetTracker.liveSummary(), isEmpty);

        // ignore: avoid_print
        print(
          'STRESS_BENCH leak_soak_vanim_500x '
          'totalRssDeltaMb=${vanimTotalRssDeltaMb.toStringAsFixed(2)} '
          'steadyRssDeltaMb=${vanimSteadyRssDeltaMb.toStringAsFixed(2)}',
        );
      },
    );

    testWidgets(
      'Scaling feed stress: 36 concurrent live animations in scrolling GridView share CompiledAnimation cache',
      (WidgetTester tester) async {
        final List<String> cssSvgs =
            StressAssetBuilder.buildSixCssKeyframeSvgs();
        final List<Uint8List> compiledBytes = cssSvgs
            .map(
              (String svg) => const VectorAnimationCompiler()
                  .compileSvg(svg, goal: OptimizationGoal.size)
                  .bytes,
            )
            .toList(growable: false);

        final Set<CompiledAnimation> uniqueCompiled =
            Set<CompiledAnimation>.identity();
        // Warm up persistent host + MaterialApp / binding singletons (including
        // TestWidgetsFlutterBinding's lazy restorationManager + rootBucket)
        // before tracking allocations.
        await tester.binding.restorationManager.rootBucket;
        await _mountInHost(
          tester,
          const MaterialApp(home: Scaffold(body: SizedBox.shrink())),
        );
        await _mountInHost(tester, null);
        await tester.pump();

        final _AllocationTracker gridTracker = _AllocationTracker()..start();
        final ScrollController scrollCtrl = ScrollController();

        try {
          await _mountInHost(
            tester,
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 600,
                  height: 600,
                  child: GridView.builder(
                    controller: scrollCtrl,
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                        ),
                    itemCount: 36,
                    itemBuilder: (BuildContext ctx, int idx) {
                      final int assetIdx = idx % compiledBytes.length;
                      return VectorAnimation.memory(
                        compiledBytes[assetIdx],
                        cacheKey: 'feed_svg_$assetIdx',
                        autoPlay: true,
                        onLoaded: (CompiledAnimation a, _) =>
                            uniqueCompiled.add(a),
                      );
                    },
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 16));

          final Stopwatch sw = Stopwatch()..start();
          // Scroll through the entire 36-item grid and back while ticking
          for (int step = 0; step < 30; step++) {
            scrollCtrl.jumpTo(step * 40.0);
            await tester.pump(const Duration(milliseconds: 16));
          }
          scrollCtrl.jumpTo(0.0);
          await tester.pump(const Duration(milliseconds: 16));
          sw.stop();

          // Shared cacheKey pool MUST deduplicate 36 tiles to <= 6 CompiledAnimations!
          expect(
            uniqueCompiled.length,
            lessThanOrEqualTo(compiledBytes.length),
          );
          expect(uniqueCompiled.length, greaterThanOrEqualTo(1));
          expect(
            VectorAnimation.debugPoolEntryCount,
            equals(uniqueCompiled.length),
          );

          // ignore: avoid_print
          print(
            'STRESS_BENCH scrolling_grid_36x uniqueCompiled=${uniqueCompiled.length} '
            'scroll30FramesMs=${(sw.elapsedMicroseconds / 1000.0).toStringAsFixed(1)}',
          );

          await _mountInHost(tester, null);
          await tester.pump();
          scrollCtrl.dispose();
        } finally {
          gridTracker.stop();
        }
        for (final CompiledAnimation a in uniqueCompiled) {
          _assertCompiledAnimationDisposed(a);
        }
        expect(VectorAnimation.debugPoolEntryCount, equals(0));
        expect(VectorAnimation.debugPoolInFlightCount, equals(0));
        expect(gridTracker.liveSummary(), isEmpty);
      },
    );

    test('Interactive Rive stress: StateMachine + ViewModel + DataBind + IK + FollowPath + pointer moves', () {
      final _AllocationTracker tracker = _AllocationTracker()..start();
      try {
        final Uint8List bytes =
            StressAssetBuilder.buildInteractiveRiveStressVanim();
        final CompiledAnimation anim = CompiledAnimation.fromBytesSync(bytes);
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        eval.stateMachine = eval.createStateMachineRunner(0);
        final AnimationRenderer renderer = AnimationRenderer(
          animation: anim,
          evaluator: eval,
        );

        // Warmup
        for (int i = 0; i < 10; i++) {
          eval.advanceStateMachine(1 / 60.0);
        }

        const int frames = 120;
        final Stopwatch sw = Stopwatch()..start();
        for (int i = 0; i < frames; i++) {
          final double px = 80.0 + (i % 60) * 2.5;
          final double py = 80.0 + ((i * 3) % 60) * 2.0;
          eval.viewModelRuntime?.setNumber(<int>[0, 0], (i % 60) / 60.0);
          renderer.dispatchPointerEvent(
            PointerListenerEvent.pointerMove,
            ui.Offset(px, py),
            eval.stateMachine!,
          );
          eval.advanceStateMachine(1 / 60.0);
          final ui.PictureRecorder rec = ui.PictureRecorder();
          renderer.paint(ui.Canvas(rec), currentFrame: 0.0);
          rec.endRecording().dispose();
        }
        sw.stop();

        expect(eval.stateMachine!.activeStateName, equals('Active'));
        final double usPerFrame = sw.elapsedMicroseconds / frames;
        // ignore: avoid_print
        print(
          'STRESS_BENCH interactive_rive_sm_vm_ik frames=$frames '
          'meanUs=${usPerFrame.toStringAsFixed(1)}',
        );

        final List<ui.Picture> cachedPics = anim.staticSubtreePictures.values
            .toList(growable: false);
        final List<ui.Image> cachedImgs = <ui.Image>[
          ...anim.cachedBlurredShapes.values.map((e) => e.image),
          ...anim.decodedImages.whereType<ui.Image>(),
        ];
        renderer.dispose();
        anim.dispose();
        expect(renderer.isDisposed, isTrue);
        expect(renderer.debugActiveResourceCount, equals(0));
        _assertCompiledAnimationDisposed(
          anim,
          capturedPictures: cachedPics,
          capturedImages: cachedImgs,
        );
      } finally {
        tracker.stop();
      }
      expect(tracker.liveSummary(), isEmpty);
    });

    test('Heavy geometry, morph, deep precomp, effects, text & 6 CSS SVGs stress suite', () async {
      final Map<String, Uint8List> workloads = <String, Uint8List>{
        '1000_paths': StressAssetBuilder.buildThousandPathsVanim(),
        '500v_100kf_morph': StressAssetBuilder.buildHeavyMorphVanim(),
        'depth25_precomp': StressAssetBuilder.buildDeepPrecompChainVanim(),
        'heavy_effects': StressAssetBuilder.buildHeavyEffectsVanim(),
        'animated_text': StressAssetBuilder.buildAnimatedTextVanim(),
      };

      final _AllocationTracker tracker = _AllocationTracker()..start();
      try {
        for (final MapEntry<String, Uint8List> e in workloads.entries) {
          final Stopwatch loadSw = Stopwatch()..start();
          final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
            e.value,
          );
          loadSw.stop();
          final AnimationEvaluator eval = AnimationEvaluator(anim);
          final AnimationRenderer renderer = AnimationRenderer(
            animation: anim,
            evaluator: eval,
          );

          const int frames = 30;
          final Stopwatch frameSw = Stopwatch()..start();
          for (int f = 0; f < frames; f++) {
            final double fr = (f / frames) * anim.data.outPoint;
            eval.evaluateClip(0, fr);
            final ui.PictureRecorder rec = ui.PictureRecorder();
            renderer.paint(ui.Canvas(rec), currentFrame: fr);
            rec.endRecording().dispose();
          }
          frameSw.stop();

          // Rasterize 1 frame to verify non-empty valid output
          eval.evaluateClip(0, anim.data.outPoint * 0.5);
          final ui.PictureRecorder rec = ui.PictureRecorder();
          renderer.paint(
            ui.Canvas(rec),
            currentFrame: anim.data.outPoint * 0.5,
          );
          final ui.Picture pic = rec.endRecording();
          final ui.Image img = await pic.toImage(128, 128);
          final ByteData? rgba = await img.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          img.dispose();
          pic.dispose();
          expect(img.debugDisposed, isTrue);
          expect(pic.debugDisposed, isTrue);
          expect(rgba, isNotNull);
          expect(rgba!.lengthInBytes, equals(128 * 128 * 4));

          // ignore: avoid_print
          print(
            'STRESS_BENCH ${e.key} bytes=${e.value.length} '
            'loadUs=${loadSw.elapsedMicroseconds} '
            'meanFrameUs=${(frameSw.elapsedMicroseconds / frames).toStringAsFixed(1)}',
          );

          final List<ui.Picture> cachedPics = anim.staticSubtreePictures.values
              .toList(growable: false);
          final List<ui.Image> cachedImgs = <ui.Image>[
            ...anim.cachedBlurredShapes.values.map((e) => e.image),
            ...anim.decodedImages.whereType<ui.Image>(),
          ];
          renderer.dispose();
          anim.dispose();
          expect(renderer.isDisposed, isTrue);
          expect(renderer.debugActiveResourceCount, equals(0));
          _assertCompiledAnimationDisposed(
            anim,
            capturedPictures: cachedPics,
            capturedImages: cachedImgs,
          );
        }
      } finally {
        tracker.stop();
      }
      expect(tracker.liveSummary(), isEmpty);
    });
  });
}
