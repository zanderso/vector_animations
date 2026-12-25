// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';

/// Builds a minimal valid `.vgpu` binary via [VgpuCodec.encode] containing a
/// solid red 64x64 quad covering the full viewport.
Uint8List _buildMinimalVgpuBytes({
  double width = 64.0,
  double height = 64.0,
  double fps = 60.0,
  double inPoint = 0.0,
  double outPoint = 60.0,
}) {
  final VgpuData data = VgpuData(
    width: width,
    height: height,
    fps: fps,
    inPoint: inPoint,
    outPoint: outPoint,
    nodeCount: 1,
    instanceCount: 1,
    repeaterCount: 0,
    morphVertCount: 0,
    gradLutRows: 1,
    trackHeaders: Uint32List(0),
    keyframeFloats: Float32List(0),
    motionSamples: Float32List(0),
    nodeStatics: Float32List(40),
    drawDefs: Float32List(36),
    repeaterDefs: Float32List(0),
    morphGroups: Uint32List(0),
    morphVertMap: Uint32List(0),
    morphPoses: Float32List(0),
    fillVertices: Float32List(0),
    fillIndices: Uint32List(0),
    staticFillVertices: Float32List.fromList(<double>[
      0.0,
      0.0,
      1.0,
      0.0,
      0.0,
      1.0,
      width,
      0.0,
      1.0,
      0.0,
      0.0,
      1.0,
      width,
      height,
      1.0,
      0.0,
      0.0,
      1.0,
      0.0,
      height,
      1.0,
      0.0,
      0.0,
      1.0,
    ]),
    staticFillIndices: Uint32List.fromList(<int>[0, 1, 2, 0, 2, 3]),
    strokeVertices: Float32List(0),
    strokeIndices: Uint32List(0),
    imageVertices: Float32List(0),
    imageIndices: Uint32List(0),
    gradLutRgba: Uint8List(256 * 4)..fillRange(0, 256 * 4, 255),
    commands: Int32List.fromList(<int>[
      VgpuCmdOp.drawStaticBatch,
      0,
      6,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
    ]),
    images: const <VgpuImageAsset>[],
  );
  return VgpuCodec.encode(data, compress: false);
}

final class _TestAssetBundle extends CachingAssetBundle {
  _TestAssetBundle(this._assets);

  final Map<String, Uint8List> _assets;

  @override
  Future<ByteData> load(String key) async {
    final Uint8List? bytes = _assets[key];
    if (bytes == null) {
      throw FlutterError('Missing asset "$key".');
    }
    return ByteData.sublistView(bytes);
  }
}

FlutterGpuAnimationPainter _findPainter(WidgetTester tester) {
  final CustomPaint customPaint = tester.widget<CustomPaint>(
    find.descendant(
      of: find.byType(FlutterGpuAnimationWidget),
      matching: find.byType(CustomPaint),
    ),
  );
  return customPaint.painter! as FlutterGpuAnimationPainter;
}

Future<Uint8List> _renderPainterRgba(
  FlutterGpuAnimationPainter painter, {
  Size size = const Size(32, 32),
}) async {
  // Synchronously flush GPU rendering before painting so software Vulkan
  // backends (e.g. Lavapipe in Linux CI) have completed drawing into the
  // surface texture before `Picture.toImage` reads it back.
  final int targetW =
      (size.width * painter.devicePixelRatio).round().clamp(1, 4096);
  final int targetH =
      (size.height * painter.devicePixelRatio).round().clamp(1, 4096);
  final ui.Image? gpuFrame = await painter.renderer.renderFrameAsync(
    painter.frameListenable?.value ?? painter.frame,
    targetW,
    targetH,
  );
  gpuFrame?.dispose();

  final ui.PictureRecorder rec = ui.PictureRecorder();
  painter.paint(Canvas(rec), size);
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(
    size.width.round(),
    size.height.round(),
  );
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  pic.dispose();
  img.dispose();
  return bd!.buffer.asUint8List();
}

void main() {
  late Uint8List vgpu60Bytes;
  late Uint8List vgpu120Bytes;

  setUpAll(() {
    vgpu60Bytes = _buildMinimalVgpuBytes(outPoint: 60.0);
    vgpu120Bytes = _buildMinimalVgpuBytes(outPoint: 120.0);
  });

  Future<FlutterGpuAnimation> loadAnim(
    WidgetTester tester,
    Uint8List bytes,
  ) async {
    return (await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      return FlutterGpuAnimation.fromBytes(bytes, pipelines: pipelines);
    }))!;
  }

  group('Accessibility & Reduced Motion', () {
    testWidgets('semanticsLabel and excludeFromSemantics configure Semantics', (
      WidgetTester tester,
    ) async {
      final FlutterGpuAnimation anim = await loadAnim(tester, vgpu60Bytes);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FlutterGpuAnimationWidget(
            animation: anim,
            autoplay: false,
            semanticsLabel: 'Hero GPU animation',
          ),
        ),
      );
      expect(find.bySemanticsLabel('Hero GPU animation'), findsOneWidget);
      final Semantics sem = tester.widget<Semantics>(
        find.descendant(
          of: find.byType(FlutterGpuAnimationWidget),
          matching: find.byType(Semantics),
        ),
      );
      expect(sem.container, isTrue);
      expect(sem.properties.image, isTrue);
      expect(sem.properties.label, equals('Hero GPU animation'));

      // excludeFromSemantics: true suppresses Semantics even with a label.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FlutterGpuAnimationWidget(
            animation: anim,
            autoplay: false,
            semanticsLabel: 'Hidden GPU animation',
            excludeFromSemantics: true,
          ),
        ),
      );
      expect(find.bySemanticsLabel('Hidden GPU animation'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(FlutterGpuAnimationWidget),
          matching: find.byType(Semantics),
        ),
        findsNothing,
      );

      // Default semantics (excludeFromSemantics: false, semanticsLabel: null).
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FlutterGpuAnimationWidget(
            animation: anim,
            autoplay: false,
          ),
        ),
      );
      final Semantics defaultSem = tester.widget<Semantics>(
        find.descendant(
          of: find.byType(FlutterGpuAnimationWidget),
          matching: find.byType(Semantics),
        ),
      );
      expect(defaultSem.container, isFalse);
      expect(defaultSem.properties.image, isTrue);
      expect(defaultSem.properties.label, isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync<void>(() async => anim.dispose());
    });

    testWidgets(
      'respectReducedMotion pauses under disableAnimations and resumes dynamically',
      (WidgetTester tester) async {
        final FlutterGpuAnimation anim = await loadAnim(tester, vgpu120Bytes);

        Widget buildHost({
          required bool disableAnimations,
          required bool respectReducedMotion,
        }) =>
            MediaQuery(
              data: MediaQueryData(disableAnimations: disableAnimations),
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: FlutterGpuAnimationWidget(
                  animation: anim,
                  autoplay: true,
                  respectReducedMotion: respectReducedMotion,
                ),
              ),
            );

        // 1. respectReducedMotion: true + disableAnimations: true -> paused.
        await tester.pumpWidget(
          buildHost(disableAnimations: true, respectReducedMotion: true),
        );
        expect(tester.binding.transientCallbackCount, equals(0));
        final ValueListenable<double> frameListenable =
            _findPainter(tester).frameListenable!;
        await tester.pump(const Duration(milliseconds: 250));
        expect(frameListenable.value, equals(0.0));

        // 2. Flipping MediaQuery.disableAnimations to false resumes ticker.
        await tester.pumpWidget(
          buildHost(disableAnimations: false, respectReducedMotion: true),
        );
        expect(tester.binding.transientCallbackCount, greaterThan(0));
        await tester.pump(const Duration(milliseconds: 20));
        await tester.pump(const Duration(milliseconds: 200));
        final double resumedFrame = frameListenable.value;
        expect(resumedFrame, greaterThan(0.0));

        // 3. Flipping disableAnimations back to true pauses at current frame.
        await tester.pumpWidget(
          buildHost(disableAnimations: true, respectReducedMotion: true),
        );
        expect(tester.binding.transientCallbackCount, equals(0));
        await tester.pump(const Duration(milliseconds: 200));
        expect(frameListenable.value, equals(resumedFrame));

        // 4. Setting respectReducedMotion: false ignores disableAnimations: true.
        await tester.pumpWidget(
          buildHost(disableAnimations: true, respectReducedMotion: false),
        );
        expect(tester.binding.transientCallbackCount, greaterThan(0));
        await tester.pump(const Duration(milliseconds: 20));
        await tester.pump(const Duration(milliseconds: 200));
        expect(frameListenable.value, greaterThan(resumedFrame));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync<void>(() async => anim.dispose());
      },
    );
  });

  group('Frame-rate throttling (maxFps)', () {
    testWidgets('asserts maxFps > 0 across all constructors', (
      WidgetTester tester,
    ) async {
      final FlutterGpuAnimation anim = await loadAnim(tester, vgpu60Bytes);
      expect(
        () => FlutterGpuAnimationWidget(animation: anim, maxFps: 0.0),
        throwsAssertionError,
      );
      expect(
        () => FlutterGpuAnimationWidget(animation: anim, maxFps: -5.0),
        throwsAssertionError,
      );
      expect(
        () => FlutterGpuAnimationWidget.asset('a.vgpu', maxFps: 0.0),
        throwsAssertionError,
      );
      expect(
        () => FlutterGpuAnimationWidget.memory(vgpu60Bytes, maxFps: -1.0),
        throwsAssertionError,
      );
      await tester.runAsync<void>(() async => anim.dispose());
    });

    testWidgets(
      'throttles frame updates to maxFps while preserving exact elapsed time',
      (WidgetTester tester) async {
        final FlutterGpuAnimation anim = await loadAnim(tester, vgpu120Bytes);

        // Measure uncapped updates over 1.0s (50 ticks x 20ms).
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: FlutterGpuAnimationWidget(
              key: const ValueKey<String>('uncapped'),
              animation: anim,
              autoplay: true,
            ),
          ),
        );
        int uncappedUpdates = 0;
        final ValueListenable<double> uncappedFrames =
            _findPainter(tester).frameListenable!;
        uncappedFrames.addListener(() => uncappedUpdates++);
        await tester.pump(); // initial tick at elapsed = 0
        for (int i = 0; i < 50; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        final double uncappedFinalFrame = uncappedFrames.value;
        expect(uncappedUpdates, equals(50));
        expect(uncappedFinalFrame, closeTo(60.0, 1e-4));

        // Measure capped updates at maxFps = 10 over the exact same 1.0s.
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: FlutterGpuAnimationWidget(
              key: const ValueKey<String>('capped'),
              animation: anim,
              autoplay: true,
              maxFps: 10.0,
            ),
          ),
        );
        int cappedUpdates = 0;
        final ValueListenable<double> cappedFrames =
            _findPainter(tester).frameListenable!;
        cappedFrames.addListener(() => cappedUpdates++);
        await tester.pump(); // initial tick at elapsed = 0
        for (int i = 0; i < 50; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(cappedUpdates, equals(10));
        expect(cappedUpdates, lessThan(uncappedUpdates));
        expect(cappedFrames.value, closeTo(uncappedFinalFrame, 1e-4));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync<void>(() async => anim.dispose());
      },
    );
  });

  group('Visual modifiers (colorFilter, opacity, matchTextDirection)', () {
    testWidgets(
      'applies colorFilter and opacity in painter and respects shouldRepaint',
      (WidgetTester tester) async {
        final FlutterGpuAnimation anim = await loadAnim(tester, vgpu60Bytes);
        const ColorFilter greenTint = ColorFilter.mode(
          Color(0xFF00FF00),
          BlendMode.srcIn,
        );

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: FlutterGpuAnimationWidget(
              animation: anim,
              fixedFrame: 0.0,
              width: 32,
              height: 32,
              colorFilter: greenTint,
              opacity: 0.5,
            ),
          ),
        );
        final FlutterGpuAnimationPainter painter = _findPainter(tester);
        expect(painter.colorFilter, equals(greenTint));
        expect(painter.opacity, equals(0.5));

        final FlutterGpuAnimationPainter same = FlutterGpuAnimationPainter(
          renderer: painter.renderer,
          frame: 0.0,
          colorFilter: greenTint,
          opacity: 0.5,
        );
        expect(same.shouldRepaint(same), isFalse);
        expect(
          FlutterGpuAnimationPainter(
            renderer: painter.renderer,
            frame: 0.0,
            colorFilter: null,
            opacity: 0.5,
          ).shouldRepaint(same),
          isTrue,
        );
        expect(
          FlutterGpuAnimationPainter(
            renderer: painter.renderer,
            frame: 0.0,
            colorFilter: greenTint,
            opacity: 1.0,
          ).shouldRepaint(same),
          isTrue,
        );

        // Verify actual painted pixels with colorFilter + opacity + clamping.
        await tester.runAsync(() async {
          final Uint8List tintedRgba = await _renderPainterRgba(same);
          final int centerOff = (16 * 32 + 16) * 4;
          // Green channel dominates red channel thanks to green srcIn filter,
          // and alpha is ~50% (127-128).
          expect(tintedRgba[centerOff + 1], greaterThan(tintedRgba[centerOff]));
          expect(tintedRgba[centerOff + 3], inInclusiveRange(110, 145));

          // Zero and negative opacity skip painting cleanly (alpha == 0).
          final Uint8List zeroRgba = await _renderPainterRgba(
            FlutterGpuAnimationPainter(
              renderer: painter.renderer,
              frame: 0.0,
              opacity: -0.5,
            ),
          );
          expect(zeroRgba[centerOff + 3], equals(0));

          // Opacity > 1.0 clamps cleanly to 1.0 (opaque red).
          final Uint8List clampedRgba = await _renderPainterRgba(
            FlutterGpuAnimationPainter(
              renderer: painter.renderer,
              frame: 0.0,
              opacity: 2.0,
            ),
          );
          expect(clampedRgba[centerOff], greaterThan(200));
          expect(clampedRgba[centerOff + 3], equals(255));
        });

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync<void>(() async => anim.dispose());
      },
    );

    testWidgets(
      'matchTextDirection mirrors horizontally only in RTL contexts',
      (WidgetTester tester) async {
        final FlutterGpuAnimation anim = await loadAnim(tester, vgpu60Bytes);

        // RTL + matchTextDirection: true -> horizontal flip Transform.
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.rtl,
            child: FlutterGpuAnimationWidget(
              animation: anim,
              fixedFrame: 0.0,
              matchTextDirection: true,
              width: 64,
              height: 64,
            ),
          ),
        );
        final Finder transformFinder = find.descendant(
          of: find.byType(FlutterGpuAnimationWidget),
          matching: find.byType(Transform),
        );
        expect(transformFinder, findsOneWidget);
        final Transform rtlTransform = tester.widget<Transform>(
          transformFinder,
        );
        expect(rtlTransform.alignment, equals(Alignment.center));
        expect(
          rtlTransform.transform,
          equals(Matrix4.diagonal3Values(-1.0, 1.0, 1.0)),
        );

        // LTR + matchTextDirection: true -> no Transform.
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: FlutterGpuAnimationWidget(
              animation: anim,
              fixedFrame: 0.0,
              matchTextDirection: true,
              width: 64,
              height: 64,
            ),
          ),
        );
        expect(transformFinder, findsNothing);

        // RTL + matchTextDirection: false -> no Transform.
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.rtl,
            child: FlutterGpuAnimationWidget(
              animation: anim,
              fixedFrame: 0.0,
              matchTextDirection: false,
              width: 64,
              height: 64,
            ),
          ),
        );
        expect(transformFinder, findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync<void>(() async => anim.dispose());
      },
    );
  });

  group('Playback callbacks (onComplete, onLoop)', () {
    testWidgets('onComplete fires once for oneShot and stops ticker', (
      WidgetTester tester,
    ) async {
      final FlutterGpuAnimation anim = await loadAnim(tester, vgpu60Bytes);
      int completeCount = 0;
      int loopCount = 0;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FlutterGpuAnimationWidget(
            animation: anim,
            loopMode: AnimationLoopMode.oneShot,
            speed: 2.0,
            onComplete: () => completeCount++,
            onLoop: () => loopCount++,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(completeCount, equals(0));
      await tester.pump(const Duration(milliseconds: 400));
      expect(completeCount, equals(1));
      expect(loopCount, equals(0));
      expect(tester.binding.transientCallbackCount, equals(0));

      // Additional pumps do not fire onComplete again.
      await tester.pump(const Duration(milliseconds: 500));
      expect(completeCount, equals(1));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync<void>(() async => anim.dispose());
    });

    testWidgets('onLoop fires on loop wraps (forward and reverse)', (
      WidgetTester tester,
    ) async {
      final FlutterGpuAnimation anim = await loadAnim(tester, vgpu60Bytes);
      int loopCount = 0;
      int completeCount = 0;

      // Forward wraps (1s per cycle at speed 1.0).
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FlutterGpuAnimationWidget(
            animation: anim,
            loopMode: AnimationLoopMode.loop,
            speed: 1.0,
            onLoop: () => loopCount++,
            onComplete: () => completeCount++,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(loopCount, equals(0));
      await tester.pump(const Duration(milliseconds: 600));
      expect(loopCount, equals(1));
      await tester.pump(const Duration(milliseconds: 1000));
      expect(loopCount, equals(2));
      expect(completeCount, equals(0));

      // Reverse wrap (speed < 0 crosses below inPoint).
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FlutterGpuAnimationWidget(
            animation: anim,
            loopMode: AnimationLoopMode.loop,
            speed: -2.0,
            onLoop: () => loopCount++,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(loopCount, greaterThanOrEqualTo(3));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync<void>(() async => anim.dispose());
    });

    testWidgets('onLoop fires on pingPong bounces at both boundaries', (
      WidgetTester tester,
    ) async {
      final FlutterGpuAnimation anim = await loadAnim(tester, vgpu60Bytes);
      int bounceCount = 0;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FlutterGpuAnimationWidget(
            animation: anim,
            loopMode: AnimationLoopMode.pingPong,
            speed: 2.0, // 500ms per half-cycle
            onLoop: () => bounceCount++,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(bounceCount, equals(0));
      // Bounce off outPoint (~600ms total > 500ms).
      await tester.pump(const Duration(milliseconds: 300));
      expect(bounceCount, equals(1));
      // Bounce off inPoint (~1100ms total > 1000ms).
      await tester.pump(const Duration(milliseconds: 500));
      expect(bounceCount, equals(2));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync<void>(() async => anim.dispose());
    });
  });

  group('VectorAnimationController integration', () {
    testWidgets(
      'pause, play, speed, loopMode, seekToFrame, seek, and reset drive widget',
      (WidgetTester tester) async {
        final FlutterGpuAnimation anim = await loadAnim(tester, vgpu60Bytes);
        final VectorAnimationController controller = VectorAnimationController(
          autoPlay: false,
          speed: 1.0,
          loopMode: AnimationLoopMode.loop,
        );
        int widgetCompleteCount = 0;
        int controllerCompleteCount = 0;
        int controllerLoopCount = 0;
        controller.onComplete = () => controllerCompleteCount++;
        controller.onLoop = () => controllerLoopCount++;

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: FlutterGpuAnimationWidget(
              animation: anim,
              controller: controller,
              onComplete: () => widgetCompleteCount++,
            ),
          ),
        );
        final ValueListenable<double> frameListenable =
            _findPainter(tester).frameListenable!;

        // Starts paused because controller.isPlaying is false.
        expect(tester.binding.transientCallbackCount, equals(0));
        expect(frameListenable.value, equals(0.0));

        // play() starts the ticker and advances frames.
        controller.play();
        expect(tester.binding.transientCallbackCount, greaterThan(0));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        final double after250ms = frameListenable.value;
        expect(after250ms, closeTo(15.0, 0.5));

        // pause() stops the ticker and keeps the current frame intact.
        controller.pause();
        expect(tester.binding.transientCallbackCount, equals(0));
        await tester.pump(const Duration(milliseconds: 250));
        expect(frameListenable.value, equals(after250ms));

        // speed change multiplies playback rate without losing current frame.
        controller.speed = 2.0;
        expect(frameListenable.value, equals(after250ms));
        controller.play();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        // 15 + 0.25 * 60 * 2.0 = 45.0
        expect(frameListenable.value, closeTo(45.0, 0.5));

        // Loop wrap invokes controller.onLoop.
        await tester.pump(const Duration(milliseconds: 250));
        expect(controllerLoopCount, equals(1));

        // seekToFrame syncs _frameNotifier immediately.
        controller.pause();
        controller.seekToFrame(24.0);
        expect(frameListenable.value, equals(24.0));

        // seek(progress) syncs _frameNotifier immediately (0.5 of 60 = 30.0).
        controller.seek(0.5);
        expect(frameListenable.value, equals(30.0));

        // Seeking back to 0.0 works even after ticking forward from 0.0.
        controller.seekToFrame(0.0);
        expect(frameListenable.value, equals(0.0));
        controller.play();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(frameListenable.value, greaterThan(0.0));
        controller.seekToFrame(0.0);
        expect(frameListenable.value, equals(0.0));

        // reset() rewinds to inPoint.
        controller.seekToFrame(20.0);
        expect(frameListenable.value, equals(20.0));
        controller.reset();
        expect(frameListenable.value, equals(0.0));

        // Switching controller.loopMode to oneShot completes & pauses controller.
        controller.loopMode = AnimationLoopMode.oneShot;
        controller.speed = 2.0;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(frameListenable.value, equals(60.0));
        expect(controller.isPlaying, isFalse);
        expect(tester.binding.transientCallbackCount, equals(0));
        expect(widgetCompleteCount, equals(1));
        expect(controllerCompleteCount, equals(1));

        // Swapping to a second pre-seeked controller syncs frame & listener.
        final VectorAnimationController ctrl2 = VectorAnimationController(
          autoPlay: false,
        )..seekToFrame(18.0);
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: FlutterGpuAnimationWidget(
              animation: anim,
              controller: ctrl2,
            ),
          ),
        );
        expect(frameListenable.value, equals(18.0));
        ctrl2.seekToFrame(42.0);
        expect(frameListenable.value, equals(42.0));

        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
        ctrl2.dispose();
        await tester.runAsync<void>(() async => anim.dispose());
      },
    );

    testWidgets(
      'all parity options work with .memory and .asset constructors',
      (WidgetTester tester) async {
        final VectorAnimationController ctrl = VectorAnimationController(
          autoPlay: false,
        )..seekToFrame(12.0);
        final _TestAssetBundle bundle = _TestAssetBundle(
          <String, Uint8List>{'assets/parity.vgpu': vgpu60Bytes},
        );
        const ColorFilter tint = ColorFilter.mode(
          Color(0xFF0000FF),
          BlendMode.srcIn,
        );

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.rtl,
            child: Column(
              children: <Widget>[
                FlutterGpuAnimationWidget.memory(
                  vgpu60Bytes,
                  controller: ctrl,
                  maxFps: 30.0,
                  colorFilter: tint,
                  opacity: 0.75,
                  matchTextDirection: true,
                  semanticsLabel: 'Memory parity anim',
                  respectReducedMotion: true,
                  width: 48,
                  height: 48,
                ),
                FlutterGpuAnimationWidget.asset(
                  'assets/parity.vgpu',
                  bundle: bundle,
                  controller: ctrl,
                  maxFps: 30.0,
                  colorFilter: tint,
                  opacity: 0.75,
                  matchTextDirection: true,
                  semanticsLabel: 'Asset parity anim',
                  respectReducedMotion: true,
                  width: 48,
                  height: 48,
                ),
              ],
            ),
          ),
        );
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pump();

        expect(find.bySemanticsLabel('Memory parity anim'), findsOneWidget);
        expect(find.bySemanticsLabel('Asset parity anim'), findsOneWidget);
        expect(find.byType(Transform), findsNWidgets(2));

        await tester.pumpWidget(const SizedBox.shrink());
        ctrl.dispose();
      },
    );
  });
}
