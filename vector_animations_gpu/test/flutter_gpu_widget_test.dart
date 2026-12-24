// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';

const String _kTestSvgA = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128">
  <rect x="8" y="8" width="112" height="112" rx="12" fill="#2563EB"/>
  <circle cx="64" cy="64" r="32" fill="#FACC15">
    <animateTransform attributeName="transform" type="scale" values="0.8;1.2;0.8" dur="1s" repeatCount="indefinite"/>
  </circle>
</svg>
''';

const String _kTestSvgB = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 64">
  <rect x="0" y="0" width="128" height="64" fill="#16A34A"/>
</svg>
''';

final class _FakeAssetBundle extends CachingAssetBundle {
  _FakeAssetBundle({
    Map<String, Uint8List>? assets,
    Map<String, Completer<ByteData>>? pending,
  })  : _assets = assets ?? <String, Uint8List>{},
        _pending = pending ?? <String, Completer<ByteData>>{};

  final Map<String, Uint8List> _assets;
  final Map<String, Completer<ByteData>> _pending;
  final List<String> requestedKeys = <String>[];

  @override
  Future<ByteData> load(String key) async {
    requestedKeys.add(key);
    final Completer<ByteData>? comp = _pending[key];
    if (comp != null) {
      return comp.future;
    }
    final Uint8List? bytes = _assets[key];
    if (bytes == null) {
      throw FlutterError('Unable to load asset: "$key".');
    }
    return ByteData.sublistView(bytes);
  }
}

void main() {
  late Uint8List vgpuBytesA;
  late Uint8List vgpuBytesB;

  setUpAll(() {
    vgpuBytesA = const VectorAnimationCompiler()
        .compileBytesToFlutterGpu(
          Uint8List.fromList(utf8.encode(_kTestSvgA)),
          format: InputAnimationFormat.svg,
        )
        .bytes;
    vgpuBytesB = const VectorAnimationCompiler()
        .compileBytesToFlutterGpu(
          Uint8List.fromList(utf8.encode(_kTestSvgB)),
          format: InputAnimationFormat.svg,
        )
        .bytes;
  });

  testWidgets('FlutterGpuAnimationPainter.shouldRepaint and clip/empty paths', (
    WidgetTester tester,
  ) async {
    final (
      FlutterGpuAnimation anim1,
      FlutterGpuAnimation anim2,
      FlutterGpuRenderer r1,
      FlutterGpuRenderer r2,
    ) = await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      final FlutterGpuAnimation a1 = await FlutterGpuAnimation.fromBytes(
        vgpuBytesA,
        pipelines: pipelines,
      );
      final FlutterGpuAnimation a2 = await FlutterGpuAnimation.fromBytes(
        vgpuBytesB,
        pipelines: pipelines,
      );
      return (a1, a2, FlutterGpuRenderer(a1), FlutterGpuRenderer(a2));
    }) as (
      FlutterGpuAnimation,
      FlutterGpuAnimation,
      FlutterGpuRenderer,
      FlutterGpuRenderer,
    );

    final ValueNotifier<double> frameNotifier1 = ValueNotifier<double>(0.0);
    final ValueNotifier<double> frameNotifier2 = ValueNotifier<double>(0.0);

    final FlutterGpuAnimationPainter base = FlutterGpuAnimationPainter(
      renderer: r1,
      frame: 5.0,
      devicePixelRatio: 1.0,
      fit: BoxFit.contain,
      alignment: Alignment.center,
      textDirection: TextDirection.ltr,
    );
    expect(base.shouldRepaint(base), isFalse);
    expect(
      FlutterGpuAnimationPainter(
        renderer: r2,
        frame: 5.0,
        devicePixelRatio: 1.0,
        fit: BoxFit.contain,
        alignment: Alignment.center,
        textDirection: TextDirection.ltr,
      ).shouldRepaint(base),
      isTrue,
    );
    expect(
      FlutterGpuAnimationPainter(
        renderer: r1,
        frame: 5.0,
        frameListenable: frameNotifier1,
        devicePixelRatio: 1.0,
        fit: BoxFit.contain,
        alignment: Alignment.center,
        textDirection: TextDirection.ltr,
      ).shouldRepaint(base),
      isTrue,
    );
    expect(
      FlutterGpuAnimationPainter(
        renderer: r1,
        frame: 10.0,
        devicePixelRatio: 1.0,
        fit: BoxFit.contain,
        alignment: Alignment.center,
        textDirection: TextDirection.ltr,
      ).shouldRepaint(base),
      isTrue,
    );
    expect(
      FlutterGpuAnimationPainter(
        renderer: r1,
        frame: 5.0,
        devicePixelRatio: 2.0,
        fit: BoxFit.contain,
        alignment: Alignment.center,
        textDirection: TextDirection.ltr,
      ).shouldRepaint(base),
      isTrue,
    );
    expect(
      FlutterGpuAnimationPainter(
        renderer: r1,
        frame: 5.0,
        devicePixelRatio: 1.0,
        fit: BoxFit.fill,
        alignment: Alignment.center,
        textDirection: TextDirection.ltr,
      ).shouldRepaint(base),
      isTrue,
    );
    expect(
      FlutterGpuAnimationPainter(
        renderer: r1,
        frame: 5.0,
        devicePixelRatio: 1.0,
        fit: BoxFit.contain,
        alignment: Alignment.topRight,
        textDirection: TextDirection.ltr,
      ).shouldRepaint(base),
      isTrue,
    );
    expect(
      FlutterGpuAnimationPainter(
        renderer: r1,
        frame: 5.0,
        devicePixelRatio: 1.0,
        fit: BoxFit.contain,
        alignment: Alignment.center,
        textDirection: TextDirection.rtl,
      ).shouldRepaint(base),
      isTrue,
    );

    final FlutterGpuAnimationPainter listenBase = FlutterGpuAnimationPainter(
      renderer: r1,
      frame: 1.0,
      frameListenable: frameNotifier1,
    );
    expect(
      FlutterGpuAnimationPainter(
        renderer: r1,
        frame: 99.0,
        frameListenable: frameNotifier1,
      ).shouldRepaint(listenBase),
      isFalse,
    );
    expect(
      FlutterGpuAnimationPainter(
        renderer: r1,
        frame: 1.0,
        frameListenable: frameNotifier2,
      ).shouldRepaint(listenBase),
      isTrue,
    );

    // Paint directly with BoxFit.fitWidth on a wide/short target so dstSubRect
    // overflows vertically and exercises canvas.save()/clipRect()/restore().
    await tester.runAsync(() async {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      final Canvas canvas = Canvas(rec);

      // Size.zero early return
      base.paint(canvas, Size.zero);

      // Clipped paint: Alignment(2.0, 0.0) with BoxFit.contain shifts dstSubRect
      // beyond the widget right edge so needsClip is true and exercises
      // canvas.save()/clipRect()/restore().
      final FlutterGpuAnimationPainter clippedPainter =
          FlutterGpuAnimationPainter(
        renderer: r1,
        frame: 5.0,
        fit: BoxFit.contain,
        alignment: const Alignment(2.0, 0.0),
        textDirection: TextDirection.rtl,
      );
      clippedPainter.paint(canvas, const Size(200, 100));

      // Unclipped paint with BoxFit.fitHeight / BoxFit.fill / BoxFit.none / BoxFit.scaleDown
      for (final BoxFit fit in const <BoxFit>[
        BoxFit.fill,
        BoxFit.contain,
        BoxFit.cover,
        BoxFit.fitHeight,
        BoxFit.none,
        BoxFit.scaleDown,
      ]) {
        FlutterGpuAnimationPainter(
          renderer: r1,
          frame: 5.0,
          fit: fit,
          alignment: Alignment.bottomRight,
        ).paint(canvas, const Size(64, 160));
      }

      final ui.Picture pic = rec.endRecording();
      pic.dispose();

      // Disposed renderer early return
      r2.dispose();
      final ui.PictureRecorder rec2 = ui.PictureRecorder();
      FlutterGpuAnimationPainter(renderer: r2, frame: 0.0)
          .paint(Canvas(rec2), const Size(64, 64));
      rec2.endRecording().dispose();

      r1.dispose();
      anim1.dispose();
      anim2.dispose();
    });

    frameNotifier1.dispose();
    frameNotifier2.dispose();
  });

  testWidgets(
      'FlutterGpuAnimationWidget.asset loads with bundle, package, placeholder, error, and stale cancellation',
      (WidgetTester tester) async {
    final Completer<ByteData> slowCompleter = Completer<ByteData>();
    final _FakeAssetBundle bundle = _FakeAssetBundle(
      assets: <String, Uint8List>{
        'assets/a.vgpu': vgpuBytesA,
        'packages/my_pkg/assets/b.vgpu': vgpuBytesB,
      },
      pending: <String, Completer<ByteData>>{
        'assets/slow.vgpu': slowCompleter,
      },
    );

    // 1. Asset with custom bundle (package == null)
    FlutterGpuRenderer? captured;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget.asset(
          'assets/a.vgpu',
          bundle: bundle,
          width: 128,
          height: 128,
          placeholderBuilder: (_) => const Text('asset-loading'),
          onRendererReady: (FlutterGpuRenderer r) => captured = r,
        ),
      ),
    );
    expect(find.text('asset-loading'), findsOneWidget);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    expect(bundle.requestedKeys, contains('assets/a.vgpu'));
    expect(captured, isNotNull);
    expect(captured!.isDisposed, isFalse);

    // 2. Asset with package prefix -> requests 'packages/my_pkg/assets/b.vgpu'
    FlutterGpuRenderer? pkgRenderer;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget.asset(
          'assets/b.vgpu',
          package: 'my_pkg',
          bundle: bundle,
          width: 128,
          height: 64,
          onRendererReady: (FlutterGpuRenderer r) => pkgRenderer = r,
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    expect(bundle.requestedKeys, contains('packages/my_pkg/assets/b.vgpu'));
    expect(captured!.isDisposed, isTrue);
    expect(pkgRenderer, isNotNull);
    expect(pkgRenderer!.isDisposed, isFalse);

    // 3. Stale async load cancellation: start slow load, unmount before it completes,
    // then resolve completer so _loadSource disposes the orphaned animation cleanly.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget.asset(
          'assets/slow.vgpu',
          bundle: bundle,
          width: 64,
          height: 64,
        ),
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      slowCompleter.complete(ByteData.sublistView(vgpuBytesA));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });

    // 4. Asset load error WITHOUT errorBuilder -> logs & renders SizedBox fallback
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget.asset(
          'assets/missing.vgpu',
          bundle: bundle,
          width: 72,
          height: 48,
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    final SizedBox fallbackBox = tester.widget<SizedBox>(find.byType(SizedBox));
    expect(fallbackBox.width, equals(72));
    expect(fallbackBox.height, equals(48));

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'FlutterGpuAnimationWidget didUpdateWidget hot-swaps fixedFrame, autoplay, sampleCount, and source',
      (WidgetTester tester) async {
    final (FlutterGpuAnimation anim1, FlutterGpuAnimation anim2) =
        await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      final FlutterGpuAnimation a1 = await FlutterGpuAnimation.fromBytes(
        vgpuBytesA,
        pipelines: pipelines,
      );
      final FlutterGpuAnimation a2 = await FlutterGpuAnimation.fromBytes(
        vgpuBytesB,
        pipelines: pipelines,
      );
      return (a1, a2);
    }) as (FlutterGpuAnimation, FlutterGpuAnimation);

    final List<FlutterGpuRenderer> created = <FlutterGpuRenderer>[];

    Widget buildHost({
      required FlutterGpuAnimation animation,
      double? fixedFrame,
      bool autoplay = true,
      int sampleCount = 4,
      BoxFit fit = BoxFit.contain,
    }) =>
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: FlutterGpuAnimationWidget(
              animation: animation,
              fixedFrame: fixedFrame,
              autoplay: autoplay,
              sampleCount: sampleCount,
              fit: fit,
              width: 128,
              height: 64,
              onRendererReady: created.add,
            ),
          ),
        );

    // Mount pinned at fixedFrame = 5.0
    await tester.pumpWidget(
      buildHost(animation: anim1, fixedFrame: 5.0, autoplay: false),
    );
    await tester.pump();
    expect(created.length, equals(1));
    expect(created.first.sampleCount, equals(4));

    // Update fixedFrame 5.0 -> 15.0 (same source, same sampleCount)
    await tester.pumpWidget(
      buildHost(animation: anim1, fixedFrame: 15.0, autoplay: false),
    );
    await tester.pump();
    expect(created.length, equals(1));

    // Unpin fixedFrame and enable autoplay -> creates & starts ticker
    await tester.pumpWidget(
      buildHost(animation: anim1, fixedFrame: null, autoplay: true),
    );
    await tester.pump(const Duration(milliseconds: 50));

    // Pause autoplay -> stops ticker (keeping non-null inactive ticker)
    await tester.pumpWidget(
      buildHost(animation: anim1, fixedFrame: null, autoplay: false),
    );
    await tester.pump(const Duration(milliseconds: 50));

    // Resume autoplay -> restarts existing inactive ticker (_ticker!.start())
    await tester.pumpWidget(
      buildHost(animation: anim1, fixedFrame: null, autoplay: true),
    );
    await tester.pump(const Duration(milliseconds: 50));

    // Change sampleCount 4 -> 1 -> recreates renderer without changing source
    await tester.pumpWidget(
      buildHost(
        animation: anim1,
        fixedFrame: null,
        autoplay: true,
        sampleCount: 1,
        fit: BoxFit.fitWidth,
      ),
    );
    await tester.pump();
    expect(created.length, equals(2));
    expect(created[0].isDisposed, isTrue);
    expect(created[1].sampleCount, equals(1));
    expect(created[1].isDisposed, isFalse);

    // Hot-swap animation source anim1 -> anim2
    await tester.pumpWidget(
      buildHost(animation: anim2, fixedFrame: 0.0, sampleCount: 1),
    );
    await tester.pump();
    expect(created.length, equals(3));
    expect(created[1].isDisposed, isTrue);
    expect(created[2].animation, equals(anim2));

    // Hot-swap memory bytes -> exercises _ownedAnimation disposal in _sourceChanged
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget.memory(vgpuBytesA),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget.memory(vgpuBytesB),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();

    await tester.pumpWidget(const SizedBox.shrink());
    expect(created[2].isDisposed, isTrue);

    await tester.runAsync(() async {
      anim1.dispose();
      anim2.dispose();
    });
  });

  testWidgets(
      'FlutterGpuAnimationWidget playback handles loop wrap (forward/reverse), oneShot, and pingPong both edges',
      (WidgetTester tester) async {
    final FlutterGpuAnimation anim = await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      return FlutterGpuAnimation.fromBytes(vgpuBytesA, pipelines: pipelines);
    }) as FlutterGpuAnimation;

    // 1. Default loop (loop: true, loopMode: null) forward wrap (next >= outPoint)
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget(
          animation: anim,
          loop: true,
          speed: 1.5,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump(const Duration(milliseconds: 1200));

    // 2. Reverse loop (loop: true, loopMode: null, speed: -1.5) -> wraps next < inPoint
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget(
          animation: anim,
          loop: true,
          speed: -1.5,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump(const Duration(milliseconds: 1200));

    // 3. One-shot (loop: false, loopMode: null) -> clamps to outPoint
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget(
          animation: anim,
          loop: false,
          speed: 2.0,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump(const Duration(milliseconds: 1500));

    // 4. Ping-pong bouncing off BOTH outPoint and inPoint (exercises frame < inPoint)
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget(
          animation: anim,
          loopMode: AnimationLoopMode.pingPong,
          speed: 2.0,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 20));
    await tester
        .pump(const Duration(milliseconds: 700)); // passes outPoint -> dir=-1
    await tester
        .pump(const Duration(milliseconds: 900)); // passes inPoint -> dir=+1

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      anim.dispose();
    });
  });

  testWidgets(
      'FlutterGpuAnimationWidget invokes onStateMachineReady and ticks state machine',
      (WidgetTester tester) async {
    final Directory exAssets =
        Directory('../vector_animations/examples/gallery/assets').existsSync()
            ? Directory('../vector_animations/examples/gallery/assets')
            : Directory('vector_animations/examples/gallery/assets');
    final File lmFile = File('${exAssets.path}/rive_little_machine.riv');
    expect(lmFile.existsSync(), isTrue, reason: 'Missing ${lmFile.path}');

    final FlutterGpuAnimation anim = await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      final FlutterGpuCompilationResult compiled =
          const VectorAnimationCompiler().compileBytesToFlutterGpu(
        lmFile.readAsBytesSync(),
        format: InputAnimationFormat.rive,
        flutterGpuOptions: const FlutterGpuOptions(enableStateMachine: true),
      );
      return FlutterGpuAnimation.fromBytes(
        compiled.bytes,
        pipelines: pipelines,
      );
    }) as FlutterGpuAnimation;

    StateMachineRunner? readySm;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget(
          animation: anim,
          width: 128,
          height: 128,
          autoplay: true,
          speed: 1.0,
          onStateMachineReady: (StateMachineRunner sm, ViewModelRuntime? _) {
            readySm = sm;
          },
        ),
      ),
    );
    await tester.pump();
    expect(readySm, isNotNull);

    // Advance ticker -> invokes renderer.advanceStateMachine and notifies repaint
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 100));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      anim.dispose();
    });
  });

  testWidgets(
      'FlutterGpuAnimationWidget stops runaway ticker on static 0-frame and completed oneShot',
      (WidgetTester tester) async {
    final (FlutterGpuAnimation staticAnim, FlutterGpuAnimation anim) =
        await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      final IrDocument staticDoc = IrDocument(
        width: 64,
        height: 64,
        fps: 30,
        inPoint: 0,
        outPoint: 0,
        sourceFormat: 'test',
        geometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[0.0, 0.0, 64.0, 64.0, 0.0],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFF2563EB),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'main',
            width: 64,
            height: 64,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                name: 'box',
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(name: 'default', fps: 30, inPoint: 0, outPoint: 0),
        ],
      );
      final FlutterGpuOutput staticOut =
          const FlutterGpuBackend().emit(staticDoc);
      final FlutterGpuAnimation aStatic = await FlutterGpuAnimation.fromBytes(
        staticOut.bytes,
        pipelines: pipelines,
      );
      final FlutterGpuAnimation aAnim = await FlutterGpuAnimation.fromBytes(
        vgpuBytesA,
        pipelines: pipelines,
      );
      return (aStatic, aAnim);
    }) as (FlutterGpuAnimation, FlutterGpuAnimation);

    // 1. Static 0-frame animation stops its ticker immediately so pumpAndSettle succeeds.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget(
          animation: staticAnim,
          autoplay: true,
          loop: true,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.binding.transientCallbackCount, equals(0));
    await tester.pumpAndSettle();

    // 2. Forward oneShot stops its ticker upon reaching outPoint.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget(
          animation: anim,
          autoplay: true,
          loopMode: AnimationLoopMode.oneShot,
          speed: 2.0,
        ),
      ),
    );
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump(const Duration(milliseconds: 1500));
    expect(tester.binding.transientCallbackCount, equals(0));
    await tester.pumpAndSettle();

    // 3. Reversing speed restarts the stopped ticker and stops again at inPoint.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget(
          animation: anim,
          autoplay: true,
          loopMode: AnimationLoopMode.oneShot,
          speed: -2.0,
        ),
      ),
    );
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump(const Duration(milliseconds: 1500));
    expect(tester.binding.transientCallbackCount, equals(0));
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      staticAnim.dispose();
      anim.dispose();
    });
  });

  testWidgets(
      'FlutterGpuAnimationWidget.asset pools shared FlutterGpuAnimation, deduplicates in-flight loads, and recovers from errors',
      (WidgetTester tester) async {
    expect(FlutterGpuAnimationWidget.debugPoolEntryCount, equals(0));

    final Completer<ByteData> sharedPending = Completer<ByteData>();
    final _FakeAssetBundle bundle = _FakeAssetBundle(
      assets: <String, Uint8List>{'assets/shared.vgpu': vgpuBytesA},
      pending: <String, Completer<ByteData>>{
        'assets/inflight.vgpu': sharedPending,
      },
    );

    // 1. Two widgets mount simultaneously for the same in-flight asset:
    //    only ONE bundle.load() occurs and both share the same animation instance.
    FlutterGpuRenderer? r1;
    FlutterGpuRenderer? r2;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Row(
          children: <Widget>[
            FlutterGpuAnimationWidget.asset(
              'assets/inflight.vgpu',
              key: const ValueKey<String>('w1'),
              bundle: bundle,
              width: 64,
              height: 64,
              fixedFrame: 0.0,
              onRendererReady: (FlutterGpuRenderer r) => r1 = r,
            ),
            FlutterGpuAnimationWidget.asset(
              'assets/inflight.vgpu',
              key: const ValueKey<String>('w2'),
              bundle: bundle,
              width: 64,
              height: 64,
              fixedFrame: 0.0,
              onRendererReady: (FlutterGpuRenderer r) => r2 = r,
            ),
          ],
        ),
      ),
    );
    expect(
      bundle.requestedKeys.where((String k) => k == 'assets/inflight.vgpu'),
      hasLength(1),
    );

    await tester.runAsync(() async {
      sharedPending.complete(ByteData.sublistView(vgpuBytesA));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();

    expect(r1, isNotNull);
    expect(r2, isNotNull);
    expect(identical(r1!.animation, r2!.animation), isTrue);
    expect(FlutterGpuAnimationWidget.debugPoolEntryCount, equals(1));
    final FlutterGpuAnimation sharedAnim = r1!.animation;

    // 2. Unmounting w1 keeps the shared animation alive, and a newly mounted
    //    w3 hits the live pool without calling bundle.load again.
    FlutterGpuRenderer? r3;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Row(
          children: <Widget>[
            FlutterGpuAnimationWidget.asset(
              'assets/inflight.vgpu',
              key: const ValueKey<String>('w2'),
              bundle: bundle,
              width: 64,
              height: 64,
              fixedFrame: 0.0,
            ),
            FlutterGpuAnimationWidget.asset(
              'assets/inflight.vgpu',
              key: const ValueKey<String>('w3'),
              bundle: bundle,
              width: 64,
              height: 64,
              fixedFrame: 5.0,
              onRendererReady: (FlutterGpuRenderer r) => r3 = r,
            ),
          ],
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(sharedAnim.isDisposed, isFalse);
    expect(r3, isNotNull);
    expect(identical(r3!.animation, sharedAnim), isTrue);
    expect(
      bundle.requestedKeys.where((String k) => k == 'assets/inflight.vgpu'),
      hasLength(1),
    );

    // 3. Unmounting all consumers disposes the shared animation and clears pool.
    await tester.pumpWidget(const SizedBox.shrink());
    expect(sharedAnim.isDisposed, isTrue);
    expect(FlutterGpuAnimationWidget.debugPoolEntryCount, equals(0));

    // 4. In-flight race: widget A unmounts while load is pending, widget B stays
    //    mounted -> widget B still receives a live, non-disposed animation.
    final Completer<ByteData> racePending = Completer<ByteData>();
    final _FakeAssetBundle raceBundle = _FakeAssetBundle(
      pending: <String, Completer<ByteData>>{'assets/race.vgpu': racePending},
    );
    FlutterGpuRenderer? raceRendererB;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Row(
          children: <Widget>[
            FlutterGpuAnimationWidget.asset(
              'assets/race.vgpu',
              key: const ValueKey<String>('A'),
              bundle: raceBundle,
              fixedFrame: 0.0,
            ),
            FlutterGpuAnimationWidget.asset(
              'assets/race.vgpu',
              key: const ValueKey<String>('B'),
              bundle: raceBundle,
              fixedFrame: 0.0,
              onRendererReady: (FlutterGpuRenderer r) => raceRendererB = r,
            ),
          ],
        ),
      ),
    );
    // Unmount widget A before racePending completes.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Row(
          children: <Widget>[
            FlutterGpuAnimationWidget.asset(
              'assets/race.vgpu',
              key: const ValueKey<String>('B'),
              bundle: raceBundle,
              fixedFrame: 0.0,
              onRendererReady: (FlutterGpuRenderer r) => raceRendererB = r,
            ),
          ],
        ),
      ),
    );
    await tester.runAsync(() async {
      racePending.complete(ByteData.sublistView(vgpuBytesA));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    expect(raceRendererB, isNotNull);
    expect(raceRendererB!.animation.isDisposed, isFalse);
    expect(FlutterGpuAnimationWidget.debugPoolEntryCount, equals(1));
    final FlutterGpuAnimation raceAnim = raceRendererB!.animation;
    await tester.pumpWidget(const SizedBox.shrink());
    expect(raceAnim.isDisposed, isTrue);
    expect(FlutterGpuAnimationWidget.debugPoolEntryCount, equals(0));

    // 5. Load error does not poison the pool; a retry after asset becomes
    //    available succeeds cleanly.
    final Map<String, Uint8List> mutableAssets = <String, Uint8List>{};
    final _FakeAssetBundle flakyBundle =
        _FakeAssetBundle(assets: mutableAssets);
    Object? capturedError;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget.asset(
          'assets/flaky.vgpu',
          key: const ValueKey<String>('fail'),
          bundle: flakyBundle,
          fixedFrame: 0.0,
          errorBuilder: (_, Object err, __) {
            capturedError = err;
            return const Text('load-failed');
          },
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(capturedError, isNotNull);
    expect(find.text('load-failed'), findsOneWidget);
    expect(FlutterGpuAnimationWidget.debugPoolEntryCount, equals(0));

    mutableAssets['assets/flaky.vgpu'] = vgpuBytesB;
    FlutterGpuRenderer? recovered;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget.asset(
          'assets/flaky.vgpu',
          key: const ValueKey<String>('ok'),
          bundle: flakyBundle,
          fixedFrame: 0.0,
          onRendererReady: (FlutterGpuRenderer r) => recovered = r,
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    expect(recovered, isNotNull);
    expect(recovered!.animation.isDisposed, isFalse);
    expect(FlutterGpuAnimationWidget.debugPoolEntryCount, equals(1));

    await tester.pumpWidget(const SizedBox.shrink());
    expect(FlutterGpuAnimationWidget.debugPoolEntryCount, equals(0));
  });
}
