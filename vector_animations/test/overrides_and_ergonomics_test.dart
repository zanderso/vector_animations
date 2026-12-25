// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';

Uint8List _encodeTimelineClip({
  double width = 64,
  double height = 64,
  double fps = 60,
  double outPoint = 60,
  int fillColor = 0xFFFF0000,
  String nodeName = 'box',
}) {
  final VectorAnimationData data = VectorAnimationData(
    width: width,
    height: height,
    fps: fps,
    inPoint: 0,
    outPoint: outPoint,
    flags: CodecFlags.none,
    strings: <String>['main', nodeName],
    images: const <ImageAssetData>[],
    geometries: <GeometryData>[
      GeometryData.rect(x: 0, y: 0, width: width, height: height),
    ],
    shaders: const <ShaderData>[],
    paints: <PaintData>[
      PaintData(style: CodecPaintStyle.fill, color: fillColor),
    ],
    textConfigs: const <TextConfigData>[],
    effects: const <EffectData>[],
    compositions: <CompositionData>[
      CompositionData(
        nameId: kNoResourceId,
        width: width,
        height: height,
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            nameId: 1,
            kind: NodeKind.shape,
            isStaticSubtree: true,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
        ],
      ),
    ],
    animations: <AnimationClipData>[
      AnimationClipData(
        nameId: 0,
        fps: fps,
        inPoint: 0,
        outPoint: outPoint,
        loopMode: AnimationLoopMode.loop,
        tracks: const <TrackData>[],
      ),
    ],
    stateMachines: const <StateMachineData>[],
  );
  return const VectorAnimationsCodec().encode(data);
}

Uint8List _encodeColorOverrideScene() {
  // 160x40 canvas with 4 40x40 tiles:
  //   [0..40]:   'heroRect' (solid red, isStaticSubtree: true)
  //   [40..80]:  'tintedGroup' (opacity 0.5) -> 'tintedChild' (solid red)
  //   [80..120]: 'gradRect' (linear gradient blue -> yellow)
  //   [120..160]: 'soloGroup' -> 'soloLeaf' (solid blue)
  final VectorAnimationData data = VectorAnimationData(
    width: 160,
    height: 40,
    fps: 30,
    inPoint: 0,
    outPoint: 30,
    flags: CodecFlags.none,
    strings: const <String>[
      'clip',
      'heroRect',
      'tintedGroup',
      'tintedChild',
      'gradRect',
      'soloGroup',
      'soloLeaf',
    ],
    images: const <ImageAssetData>[],
    geometries: <GeometryData>[
      GeometryData.rect(x: 0, y: 0, width: 40, height: 40),
      GeometryData.rect(x: 40, y: 0, width: 40, height: 40),
      GeometryData.rect(x: 80, y: 0, width: 40, height: 40),
      GeometryData.rect(x: 120, y: 0, width: 40, height: 40),
    ],
    shaders: <ShaderData>[
      ShaderData(
        kind: ShaderKind.linearGradient,
        tileMode: CodecTileMode.clamp,
        startX: 80,
        startY: 0,
        endX: 120,
        endY: 0,
        colors: Uint32List.fromList(<int>[0xFF0000FF, 0xFFFFFF00]),
        stops: Float32List.fromList(<double>[0.0, 1.0]),
      ),
    ],
    paints: const <PaintData>[
      PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
      PaintData(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
      PaintData(style: CodecPaintStyle.fill, color: 0xFF0000FF),
    ],
    textConfigs: const <TextConfigData>[],
    effects: const <EffectData>[],
    compositions: <CompositionData>[
      CompositionData(
        nameId: kNoResourceId,
        width: 160,
        height: 40,
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            nameId: 1,
            kind: NodeKind.shape,
            isStaticSubtree: true,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
          const NodeData(
            id: 1,
            parentIndex: -1,
            nameId: 2,
            kind: NodeKind.group,
            opacity: 0.5,
          ),
          NodeData(
            id: 2,
            parentIndex: 1,
            nameId: 3,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[1]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
          NodeData(
            id: 3,
            parentIndex: -1,
            nameId: 4,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[2]),
            paintIds: Uint16List.fromList(<int>[1]),
          ),
          const NodeData(
            id: 4,
            parentIndex: -1,
            nameId: 5,
            kind: NodeKind.solo,
            soloActiveChild: 0,
          ),
          NodeData(
            id: 5,
            parentIndex: 4,
            nameId: 6,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[3]),
            paintIds: Uint16List.fromList(<int>[2]),
          ),
        ],
      ),
    ],
    animations: const <AnimationClipData>[
      AnimationClipData(
        nameId: 0,
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        tracks: <TrackData>[],
      ),
    ],
    stateMachines: const <StateMachineData>[],
  );
  return const VectorAnimationsCodec().encode(data);
}

Uint8List _encodeTextScene() {
  final VectorAnimationData data = VectorAnimationData(
    width: 200,
    height: 100,
    fps: 30,
    inPoint: 0,
    outPoint: 30,
    flags: CodecFlags.none,
    strings: const <String>[
      'clip',
      'title',
      'Hello',
      'subtitle',
      'PartA',
      'PartB',
    ],
    images: const <ImageAssetData>[],
    geometries: const <GeometryData>[],
    shaders: const <ShaderData>[],
    paints: const <PaintData>[
      PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
    ],
    textConfigs: const <TextConfigData>[
      TextConfigData(
        textId: 2,
        fontSize: 28,
        fillPaintId: 0,
      ),
      TextConfigData(
        textId: 4,
        fontSize: 20,
        fillPaintId: 0,
        runs: <TextRunData>[
          TextRunData(textId: 4, fontSize: 20, fillPaintId: 0),
          TextRunData(textId: 5, fontSize: 20, fillPaintId: 0),
        ],
      ),
    ],
    effects: const <EffectData>[],
    compositions: const <CompositionData>[
      CompositionData(
        nameId: kNoResourceId,
        width: 200,
        height: 100,
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            nameId: 1,
            kind: NodeKind.text,
            isStaticSubtree: true,
            transform: TransformData(posX: 10, posY: 40),
            textConfigId: 0,
          ),
          NodeData(
            id: 1,
            parentIndex: -1,
            nameId: 3,
            kind: NodeKind.text,
            transform: TransformData(posX: 10, posY: 80),
            textConfigId: 1,
          ),
        ],
      ),
    ],
    animations: const <AnimationClipData>[
      AnimationClipData(
        nameId: 0,
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        tracks: <TrackData>[],
      ),
    ],
    stateMachines: const <StateMachineData>[],
  );
  return const VectorAnimationsCodec().encode(data);
}

Future<Uint8List> _renderToRgba(
  AnimationRenderer renderer,
  int width,
  int height, {
  Map<String, ui.Color>? colorOverrides,
}) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  renderer.paint(
    canvas,
    colorOverrides: colorOverrides,
  );
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(width, height);
  pic.dispose();
  final ByteData? bd =
      await img.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
  img.dispose();
  return bd!.buffer.asUint8List();
}

(int r, int g, int b, int a) _pixelAt(Uint8List rgba, int width, int x, int y) {
  final int i = (y * width + x) * 4;
  return (rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3]);
}

int _countOpaquePixels(Uint8List rgba) {
  int count = 0;
  for (int i = 3; i < rgba.length; i += 4) {
    if (rgba[i] > 16) count++;
  }
  return count;
}

final class _CountingAssetBundle extends CachingAssetBundle {
  _CountingAssetBundle(this.assets);

  final Map<String, Uint8List> assets;
  final Map<String, int> loadCounts = <String, int>{};
  Completer<void>? gate;

  @override
  Future<ByteData> load(String key) async {
    loadCounts[key] = (loadCounts[key] ?? 0) + 1;
    if (gate != null) {
      await gate!.future;
    }
    final Uint8List? bytes = assets[key];
    if (bytes == null) {
      throw FlutterError('Missing fake asset: $key');
    }
    return ByteData.sublistView(bytes);
  }
}

void main() {
  group('Dynamic text overrides (setText / clearTextOverrides)', () {
    test('setText applies across attach, multi-run nodes, and clears cleanly',
        () async {
      final Uint8List bytes = _encodeTextScene();
      final CompiledAnimation anim1 = CompiledAnimation.fromBytesSync(bytes);
      final CompiledAnimation anim2 = CompiledAnimation.fromBytesSync(bytes);
      final VectorAnimationController ctrl =
          VectorAnimationController(autoPlay: false);
      int notifications = 0;
      ctrl.addListener(() => notifications++);

      expect(ctrl.textOverrides, isEmpty);
      expect(
        () => ctrl.textOverrides['title'] = 'nope',
        throwsUnsupportedError,
      );

      // Setting before attach stores override and applies automatically on attach.
      ctrl.setText('title', 'PreAttached');
      expect(ctrl.textOverrides['title'], equals('PreAttached'));
      expect(notifications, equals(1));

      ctrl.attach(anim1);
      expect(
        ctrl.evaluator!.textRunOverrides[(0, 0)],
        equals('PreAttached'),
      );

      // Verify rendered output reacts to text override and bypasses static cache.
      final AnimationRenderer renderer = AnimationRenderer(
        animation: anim1,
        evaluator: ctrl.evaluator!,
      );
      final Uint8List withText = await _renderToRgba(renderer, 200, 100);
      final int pixelsWithText = _countOpaquePixels(withText);
      expect(pixelsWithText, greaterThan(0));

      // Multi-run node: run 0 gets replacement, subsequent runs become empty.
      ctrl.setText('subtitle', 'OnlyFirst');
      expect(ctrl.evaluator!.textRunOverrides[(1, 0)], equals('OnlyFirst'));
      expect(ctrl.evaluator!.textRunOverrides[(1, 1)], equals(''));

      // Clearing both nodes to empty string eliminates all drawn text pixels.
      ctrl
        ..setText('title', '')
        ..setText('subtitle', '');
      final Uint8List emptyRender = await _renderToRgba(renderer, 200, 100);
      expect(_countOpaquePixels(emptyRender), equals(0));

      // Re-attaching a second CompiledAnimation automatically re-applies overrides.
      ctrl.setText('title', 'Persisted');
      ctrl.attach(anim2);
      expect(ctrl.evaluator!.textRunOverrides[(0, 0)], equals('Persisted'));

      // Passing null removes a single override; unknown key is a no-op.
      final int beforeNoop = notifications;
      ctrl.setText('nonexistent', null);
      expect(notifications, equals(beforeNoop));

      ctrl.setText('title', null);
      expect(ctrl.textOverrides.containsKey('title'), isFalse);
      expect(ctrl.evaluator!.textRunOverrides.containsKey((0, 0)), isFalse);

      // clearTextOverrides clears remaining multi-run overrides cleanly.
      ctrl.clearTextOverrides();
      expect(ctrl.textOverrides, isEmpty);
      expect(ctrl.evaluator!.textRunOverrides, isEmpty);

      final int afterClear = notifications;
      ctrl.clearTextOverrides();
      expect(notifications, equals(afterClear));

      renderer.dispose();
      ctrl.dispose();
      anim1.dispose();
      anim2.dispose();
    });

    test('setColor also recolors solid text paints', () async {
      final CompiledAnimation anim =
          CompiledAnimation.fromBytesSync(_encodeTextScene());
      final VectorAnimationController ctrl =
          VectorAnimationController(autoPlay: false)..attach(anim);
      final AnimationRenderer renderer = AnimationRenderer(
        animation: anim,
        evaluator: ctrl.evaluator!,
      );

      final Uint8List redText = await _renderToRgba(renderer, 200, 100);
      ctrl.setColor('title', const ui.Color(0xFF00FF00));
      final Uint8List greenText = await _renderToRgba(
        renderer,
        200,
        100,
        colorOverrides: ctrl.colorOverrides,
      );

      int redDominantBefore = 0;
      int greenDominantAfter = 0;
      for (int y = 0; y < 55; y++) {
        for (int x = 0; x < 200; x++) {
          final (int r0, int g0, int _, int a0) = _pixelAt(redText, 200, x, y);
          if (a0 > 128 && r0 > g0 + 50) redDominantBefore++;
          final (int r1, int g1, int _, int a1) =
              _pixelAt(greenText, 200, x, y);
          if (a1 > 128 && g1 > r1 + 50) greenDominantAfter++;
        }
      }
      expect(redDominantBefore, greaterThan(0));
      expect(greenDominantAfter, greaterThan(0));

      renderer.dispose();
      ctrl.dispose();
      anim.dispose();
    });
  });

  group('Dynamic color overrides (setColor / clearColorOverrides)', () {
    test(
        'overrides solid shapes, group inheritance, opacity, and keeps shaders',
        () async {
      final CompiledAnimation anim =
          CompiledAnimation.fromBytesSync(_encodeColorOverrideScene());
      final VectorAnimationController ctrl =
          VectorAnimationController(autoPlay: false)..attach(anim);
      final AnimationRenderer renderer = AnimationRenderer(
        animation: anim,
        evaluator: ctrl.evaluator!,
      );

      expect(ctrl.colorOverrides, isEmpty);
      expect(
        () => ctrl.colorOverrides['heroRect'] = const ui.Color(0xFF00FF00),
        throwsUnsupportedError,
      );

      // Baseline render (also warms static subtree cache on heroRect).
      final Uint8List base = await _renderToRgba(renderer, 160, 40);
      expect(_pixelAt(base, 160, 20, 20), equals((255, 0, 0, 255)));
      final (int tr0, int tg0, int tb0, int ta0) = _pixelAt(base, 160, 60, 20);
      expect(tr0, greaterThan(200));
      expect(tg0, equals(0));
      expect(tb0, equals(0));
      expect(ta0, inInclusiveRange(120, 136));
      final (int gr0, int gg0, int gb0, int ga0) = _pixelAt(base, 160, 82, 20);
      expect(gb0, greaterThan(200));
      expect(ga0, equals(255));
      expect(_pixelAt(base, 160, 140, 20), equals((0, 0, 255, 255)));

      // Override heroRect, tintedGroup, gradRect, and soloGroup.
      int notifies = 0;
      ctrl.addListener(() => notifies++);
      ctrl
        ..setColor('heroRect', const ui.Color(0xFF00FF00))
        ..setColor('tintedGroup', const ui.Color(0xFF00FF00))
        ..setColor('gradRect', const ui.Color(0xFF00FF00))
        ..setColor('soloGroup', const ui.Color(0xFFFF00FF));
      expect(notifies, equals(4));
      // Setting identical color is a no-op.
      ctrl.setColor('heroRect', const ui.Color(0xFF00FF00));
      expect(notifies, equals(4));

      final Uint8List overridden = await _renderToRgba(
        renderer,
        160,
        40,
        colorOverrides: ctrl.colorOverrides,
      );
      // Solid node overridden despite static subtree caching.
      expect(_pixelAt(overridden, 160, 20, 20), equals((0, 255, 0, 255)));
      // Group inheritance preserves 0.5 group opacity modulation!
      final (int tr1, int tg1, int tb1, int ta1) =
          _pixelAt(overridden, 160, 60, 20);
      expect(tr1, equals(0));
      expect(tg1, greaterThan(200));
      expect(tb1, equals(0));
      expect(ta1, inInclusiveRange(120, 136));
      // Gradient shader remains intact (left side still blue, not solid green).
      expect(_pixelAt(overridden, 160, 82, 20), equals((gr0, gg0, gb0, ga0)));
      // Solo node propagates color override to its active child.
      expect(_pixelAt(overridden, 160, 140, 20), equals((255, 0, 255, 255)));

      // Child override takes precedence over ancestor group override.
      ctrl.setColor('tintedChild', const ui.Color(0xFF0000FF));
      final Uint8List childWin = await _renderToRgba(
        renderer,
        160,
        40,
        colorOverrides: ctrl.colorOverrides,
      );
      final (int cr, int cg, int cb, int ca) = _pixelAt(childWin, 160, 60, 20);
      expect(cr, equals(0));
      expect(cg, equals(0));
      expect(cb, greaterThan(200));
      expect(ca, inInclusiveRange(120, 136));

      // Clearing single key restores heroRect to red.
      ctrl.setColor('heroRect', null);
      final Uint8List restoredOne = await _renderToRgba(
        renderer,
        160,
        40,
        colorOverrides: ctrl.colorOverrides,
      );
      expect(_pixelAt(restoredOne, 160, 20, 20), equals((255, 0, 0, 255)));

      // clearColorOverrides restores all nodes.
      ctrl.clearColorOverrides();
      expect(ctrl.colorOverrides, isEmpty);
      final Uint8List restoredAll = await _renderToRgba(
        renderer,
        160,
        40,
        colorOverrides: ctrl.colorOverrides,
      );
      expect(_pixelAt(restoredAll, 160, 140, 20), equals((0, 0, 255, 255)));

      renderer.dispose();
      ctrl.dispose();
      anim.dispose();
    });

    testWidgets('VectorAnimation widget repaints live pixels on setColor',
        (WidgetTester tester) async {
      final Uint8List bytes = _encodeTimelineClip(
        width: 32,
        height: 32,
        fillColor: 0xFFFF0000,
        nodeName: 'badge',
      );
      final VectorAnimationController ctrl =
          VectorAnimationController(autoPlay: false);
      final GlobalKey boundaryKey = GlobalKey();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: VectorAnimation.memory(
                bytes,
                controller: ctrl,
                width: 32,
                height: 32,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      Future<(int, int, int, int)> sampleCenter() async {
        final RenderRepaintBoundary boundary = boundaryKey.currentContext!
            .findRenderObject()! as RenderRepaintBoundary;
        final ui.Image img =
            (await tester.runAsync<ui.Image>(() => boundary.toImage()))!;
        final ByteData bd = (await tester.runAsync<ByteData?>(
          () => img.toByteData(format: ui.ImageByteFormat.rawRgba),
        ))!;
        final int w = img.width;
        final int h = img.height;
        img.dispose();
        return _pixelAt(bd.buffer.asUint8List(), w, w ~/ 2, h ~/ 2);
      }

      expect(await sampleCenter(), equals((255, 0, 0, 255)));

      ctrl.setColor('badge', const ui.Color(0xFF00CC55));
      await tester.pump();
      expect(await sampleCenter(), equals((0, 204, 85, 255)));

      ctrl.clearColorOverrides();
      await tester.pump();
      expect(await sampleCenter(), equals((255, 0, 0, 255)));

      ctrl.dispose();
    });
  });

  group('Accessibility (respectReducedMotion)', () {
    testWidgets(
        'pauses ticker when disableAnimations is true and resumes when false or disabled',
        (WidgetTester tester) async {
      final Uint8List bytes = _encodeTimelineClip(fps: 60, outPoint: 60);
      final VectorAnimationController ctrl =
          VectorAnimationController(autoPlay: true);

      Widget buildApp({
        required bool disableAnimations,
        required bool respectReducedMotion,
      }) =>
          MediaQuery(
            data: MediaQueryData(disableAnimations: disableAnimations),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: VectorAnimation.memory(
                bytes,
                controller: ctrl,
                respectReducedMotion: respectReducedMotion,
                width: 64,
                height: 64,
              ),
            ),
          );

      // 1. Reduced motion ON + respectReducedMotion: true -> holds at frame 0.
      await tester.pumpWidget(
        buildApp(disableAnimations: true, respectReducedMotion: true),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 250));
      expect(ctrl.isLoaded, isTrue);
      expect(ctrl.currentFrame, equals(0.0));

      // 2. Reduced motion toggled OFF -> ticker resumes automatically!
      await tester.pumpWidget(
        buildApp(disableAnimations: false, respectReducedMotion: true),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      final double resumedFrame = ctrl.currentFrame;
      expect(resumedFrame, greaterThan(0.0));

      // 3. Reduced motion toggled ON again -> freezes at current frame.
      await tester.pumpWidget(
        buildApp(disableAnimations: true, respectReducedMotion: true),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));
      expect(ctrl.currentFrame, equals(resumedFrame));

      // 4. respectReducedMotion: false ignores disableAnimations: true.
      await tester.pumpWidget(
        buildApp(disableAnimations: true, respectReducedMotion: false),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(ctrl.currentFrame, greaterThan(resumedFrame));

      ctrl.dispose();
    });
  });

  group('Frame-rate throttling (maxFps)', () {
    test('controller validates maxFps assertions and notifies on change', () {
      expect(
        () => VectorAnimationController(maxFps: 0),
        throwsAssertionError,
      );
      expect(
        () => VectorAnimationController(maxFps: -15),
        throwsAssertionError,
      );
      expect(
        () => VectorAnimationController(maxFps: double.infinity),
        throwsAssertionError,
      );

      final VectorAnimationController ctrl =
          VectorAnimationController(maxFps: 15);
      int notifies = 0;
      ctrl.addListener(() => notifies++);
      expect(ctrl.maxFps, equals(15.0));

      ctrl.maxFps = 15;
      expect(notifies, equals(0));
      ctrl.maxFps = 30;
      expect(notifies, equals(1));
      expect(ctrl.maxFps, equals(30.0));
      expect(() => ctrl.maxFps = 0, throwsAssertionError);

      ctrl.maxFps = null;
      expect(ctrl.maxFps, isNull);
      expect(notifies, equals(2));
      ctrl.dispose();
    });

    testWidgets(
        'maxFps: 10 throttles tick advances while preserving wall-clock progress',
        (WidgetTester tester) async {
      final Uint8List bytes = _encodeTimelineClip(fps: 60, outPoint: 60);
      final VectorAnimationController ctrl = VectorAnimationController(
        autoPlay: true,
        maxFps: 10.0,
      );

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: VectorAnimation.memory(
            bytes,
            controller: ctrl,
            width: 64,
            height: 64,
          ),
        ),
      );
      // Finish async pool load and first tick baseline.
      await tester.pump();
      await tester.pump();
      expect(ctrl.isLoaded, isTrue);

      int advanceNotifications = 0;
      ctrl.addListener(() => advanceNotifications++);

      // Pump 25 display ticks of 20ms each = 500ms wall-clock time.
      // At maxFps = 10 (100ms per advance), expect ~5 advances instead of 25,
      // while currentFrame advances ~30 frames (500ms at 60fps).
      for (int i = 0; i < 25; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(advanceNotifications, inInclusiveRange(4, 6));
      expect(ctrl.currentFrame, closeTo(30.0, 2.0));

      // Clearing maxFps restores uncapped per-tick advances.
      ctrl.maxFps = null;
      advanceNotifications = 0;
      for (int i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(advanceNotifications, equals(5));

      ctrl.dispose();
    });

    testWidgets('widget maxFps configures and updates internal controller',
        (WidgetTester tester) async {
      final Uint8List bytes = _encodeTimelineClip(fps: 60, outPoint: 60);
      VectorAnimationController? internalCtrl;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: VectorAnimation.memory(
            bytes,
            maxFps: 12.0,
            onLoaded: (_, VectorAnimationController c) => internalCtrl = c,
            width: 64,
            height: 64,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(internalCtrl, isNotNull);
      expect(internalCtrl!.maxFps, equals(12.0));

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: VectorAnimation.memory(
            bytes,
            maxFps: 24.0,
            width: 64,
            height: 64,
          ),
        ),
      );
      expect(internalCtrl!.maxFps, equals(24.0));
    });
  });

  group('Precaching (precacheAsset) & bounded LRU idle pool', () {
    setUp(() {
      VectorAnimation.setMaxCachedIdleAnimations(0);
      VectorAnimation.clearAnimationCache();
    });

    tearDown(() {
      VectorAnimation.setMaxCachedIdleAnimations(0);
      VectorAnimation.clearAnimationCache();
    });

    testWidgets(
        'precacheAsset warms cache, coalesces in-flight loads, and avoids reload on mount',
        (WidgetTester tester) async {
      final Uint8List bytesA = _encodeTimelineClip(nodeName: 'a');
      final _CountingAssetBundle bundle = _CountingAssetBundle(
        <String, Uint8List>{'assets/a.vanim': bytesA},
      );

      // Coalesce concurrent in-flight precacheAsset calls.
      bundle.gate = Completer<void>();
      final Future<void> f1 =
          VectorAnimation.precacheAsset('assets/a.vanim', bundle: bundle);
      final Future<void> f2 =
          VectorAnimation.precacheAsset('assets/a.vanim', bundle: bundle);
      bundle.gate!.complete();
      bundle.gate = null;
      await Future.wait(<Future<void>>[f1, f2]);

      expect(bundle.loadCounts['assets/a.vanim'], equals(1));
      expect(VectorAnimation.debugPoolEntryCount, equals(1));

      // Mounting VectorAnimation.asset hits warm cache with zero extra loads.
      CompiledAnimation? loaded;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: VectorAnimation.asset(
            'assets/a.vanim',
            bundle: bundle,
            onLoaded: (CompiledAnimation anim, _) => loaded = anim,
            width: 64,
            height: 64,
          ),
        ),
      );
      await tester.pump();
      expect(loaded, isNotNull);
      expect(loaded!.isDisposed, isFalse);
      expect(bundle.loadCounts['assets/a.vanim'], equals(1));

      // clearAnimationCache leaves active mounted animations untouched.
      VectorAnimation.clearAnimationCache();
      expect(loaded!.isDisposed, isFalse);
      expect(VectorAnimation.debugPoolEntryCount, equals(1));

      // With default maxCachedIdleAnimations == 0, unmount disposes immediately.
      await tester.pumpWidget(const SizedBox.shrink());
      expect(loaded!.isDisposed, isTrue);
      expect(VectorAnimation.debugPoolEntryCount, equals(0));
    });

    testWidgets(
        'setMaxCachedIdleAnimations retains LRU entries, evicts oldest, and clearAnimationCache flushes',
        (WidgetTester tester) async {
      final _CountingAssetBundle bundle = _CountingAssetBundle(
        <String, Uint8List>{
          'assets/a.vanim': _encodeTimelineClip(nodeName: 'a'),
          'assets/b.vanim': _encodeTimelineClip(nodeName: 'b'),
          'assets/c.vanim': _encodeTimelineClip(nodeName: 'c'),
        },
      );

      expect(
        () => VectorAnimation.setMaxCachedIdleAnimations(-1),
        throwsAssertionError,
      );
      VectorAnimation.setMaxCachedIdleAnimations(2);
      expect(VectorAnimation.maxCachedIdleAnimations, equals(2));

      await VectorAnimation.precacheAsset('assets/a.vanim', bundle: bundle);
      await VectorAnimation.precacheAsset('assets/b.vanim', bundle: bundle);
      expect(VectorAnimation.debugPoolEntryCount, equals(2));

      // Touch 'a' so 'b' becomes least-recently-used.
      await VectorAnimation.precacheAsset('assets/a.vanim', bundle: bundle);
      expect(bundle.loadCounts['assets/a.vanim'], equals(1));

      // Precaching 'c' evicts 'b' (LRU) and keeps 'a' and 'c'.
      await VectorAnimation.precacheAsset('assets/c.vanim', bundle: bundle);
      expect(VectorAnimation.debugPoolEntryCount, equals(2));

      // Mounting 'a' is a cache hit (still 1 load); unmounting retains it idle.
      CompiledAnimation? animA;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: VectorAnimation.asset(
            'assets/a.vanim',
            bundle: bundle,
            onLoaded: (CompiledAnimation anim, _) => animA = anim,
            width: 32,
            height: 32,
          ),
        ),
      );
      await tester.pump();
      expect(bundle.loadCounts['assets/a.vanim'], equals(1));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(animA!.isDisposed, isFalse);
      expect(VectorAnimation.debugPoolEntryCount, equals(2));

      // Mounting 'b' is a cache miss (load count becomes 2) because it was evicted.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: VectorAnimation.asset(
            'assets/b.vanim',
            bundle: bundle,
            width: 32,
            height: 32,
          ),
        ),
      );
      await tester.pump();
      expect(bundle.loadCounts['assets/b.vanim'], equals(2));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(VectorAnimation.debugPoolEntryCount, equals(2));

      // Lowering maxCachedIdleAnimations immediately evicts excess idle entries.
      VectorAnimation.setMaxCachedIdleAnimations(1);
      expect(VectorAnimation.debugPoolEntryCount, equals(1));

      // clearAnimationCache flushes and disposes remaining idle entries.
      VectorAnimation.clearAnimationCache();
      expect(VectorAnimation.debugPoolEntryCount, equals(0));
      expect(animA!.isDisposed, isTrue);
    });
  });
}
