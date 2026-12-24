// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';

Uint8List _encodeSimpleClip({
  double width = 100,
  double height = 50,
  double outPoint = 10,
  double clipSpeed = 1.0,
  AnimationLoopMode loopMode = AnimationLoopMode.loop,
  String animName = 'clip0',
  String? secondAnimName,
}) {
  final VectorAnimationData data = VectorAnimationData(
    width: width,
    height: height,
    fps: 10,
    inPoint: 0,
    outPoint: outPoint,
    flags: CodecFlags.none,
    strings: <String>[
      animName,
      if (secondAnimName != null) secondAnimName,
    ],
    images: const <ImageAssetData>[],
    geometries: <GeometryData>[
      GeometryData.rect(x: 0, y: 0, width: width, height: height),
    ],
    shaders: const <ShaderData>[],
    paints: <PaintData>[
      PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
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
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
        ],
      ),
    ],
    animations: <AnimationClipData>[
      AnimationClipData(
        nameId: 0,
        fps: 10,
        inPoint: 0,
        outPoint: outPoint,
        speed: clipSpeed,
        loopMode: loopMode,
        tracks: const <TrackData>[],
      ),
      if (secondAnimName != null)
        AnimationClipData(
          nameId: 1,
          fps: 10,
          inPoint: 0,
          outPoint: 20,
          loopMode: AnimationLoopMode.oneShot,
          tracks: const <TrackData>[],
        ),
    ],
    stateMachines: const <StateMachineData>[],
  );
  return const VectorAnimationsCodec().encode(data);
}

Uint8List _encodeInteractiveSm({bool node0IsSmallShape = false}) {
  // Interactive SM with boolean 'hovered', number 'level', trigger 'go',
  // states Idle -> Hover (hovered == true), and a pointer listener on a 40x40
  // box at (10,10)..(50,50).
  final VectorAnimationData data = VectorAnimationData(
    width: 100,
    height: 100,
    fps: 30,
    inPoint: 0,
    outPoint: 30,
    flags: CodecFlags.hasStateMachines,
    strings: const <String>[
      'Idle',
      'Hover',
      'MainSM',
      'hovered',
      'level',
      'go',
      'Layer0',
    ],
    images: const <ImageAssetData>[],
    geometries: <GeometryData>[
      GeometryData.rect(x: 10, y: 10, width: 40, height: 40),
    ],
    shaders: const <ShaderData>[],
    paints: <PaintData>[
      PaintData(style: CodecPaintStyle.fill, color: 0xFF00AAFF),
    ],
    textConfigs: const <TextConfigData>[],
    effects: const <EffectData>[],
    compositions: <CompositionData>[
      CompositionData(
        nameId: kNoResourceId,
        width: 100,
        height: 100,
        nodes: node0IsSmallShape
            ? <NodeData>[
                // Node 0 is a concrete shape (NOT an artboard root container!)
                NodeData(
                  id: 0,
                  parentIndex: -1,
                  kind: NodeKind.shape,
                  geometryIds: Uint16List.fromList(<int>[0]),
                  paintIds: Uint16List.fromList(<int>[0]),
                ),
              ]
            : <NodeData>[
                NodeData(id: 0, parentIndex: -1, kind: NodeKind.group),
                NodeData(
                  id: 1,
                  parentIndex: 0,
                  kind: NodeKind.shape,
                  geometryIds: Uint16List.fromList(<int>[0]),
                  paintIds: Uint16List.fromList(<int>[0]),
                ),
              ],
      ),
    ],
    animations: <AnimationClipData>[
      AnimationClipData(
        nameId: 0,
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        loopMode: AnimationLoopMode.loop,
        tracks: const <TrackData>[],
      ),
      AnimationClipData(
        nameId: 1,
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        loopMode: AnimationLoopMode.loop,
        tracks: const <TrackData>[],
      ),
    ],
    stateMachines: <StateMachineData>[
      StateMachineData(
        nameId: 2,
        inputs: <StateMachineInputData>[
          const StateMachineInputData(
            nameId: 3,
            kind: StateMachineInputKind.boolean,
            defaultBool: false,
          ),
          const StateMachineInputData(
            nameId: 4,
            kind: StateMachineInputKind.number,
            defaultNumber: 1.0,
          ),
          const StateMachineInputData(
            nameId: 5,
            kind: StateMachineInputKind.trigger,
          ),
        ],
        layers: <StateMachineLayerData>[
          StateMachineLayerData(
            nameId: 6,
            states: <StateData>[
              const StateData(kind: StateKind.entry),
              const StateData(
                nameId: 0,
                kind: StateKind.animation,
                animationIndex: 0,
              ),
              const StateData(
                nameId: 1,
                kind: StateKind.animation,
                animationIndex: 1,
              ),
            ],
            transitions: <StateTransitionData>[
              const StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
              StateTransitionData(
                fromStateIndex: 1,
                toStateIndex: 2,
                conditions: <TransitionConditionData>[
                  const TransitionConditionData(
                    inputIndex: 0,
                    op: ConditionOp.equal,
                    boolValue: true,
                  ),
                ],
              ),
              StateTransitionData(
                fromStateIndex: 2,
                toStateIndex: 1,
                conditions: <TransitionConditionData>[
                  const TransitionConditionData(
                    inputIndex: 0,
                    op: ConditionOp.equal,
                    boolValue: false,
                  ),
                ],
              ),
            ],
          ),
        ],
        listeners: <StateMachineListenerData>[
          StateMachineListenerData(
            targetNodeIndex: node0IsSmallShape ? 0 : 1,
            event: PointerListenerEvent.pointerDown,
            inputIndex: 0,
            boolValue: true,
          ),
          StateMachineListenerData(
            targetNodeIndex: node0IsSmallShape ? 0 : 1,
            event: PointerListenerEvent.pointerExit,
            inputIndex: 0,
            boolValue: false,
          ),
        ],
      ),
    ],
  );
  return const VectorAnimationsCodec().encode(data);
}

final class _CompleterLoader extends AnimationBytesLoader {
  const _CompleterLoader(this.completer, this.id);
  final Completer<Uint8List> completer;
  final String id;

  @override
  Future<Uint8List> loadBytes(BuildContext? context) => completer.future;

  @override
  Object cacheKey(BuildContext? context) => id;

  @override
  bool operator ==(Object other) => other is _CompleterLoader && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

final class _FakeBundle extends CachingAssetBundle {
  _FakeBundle(this.assets);
  final Map<String, Uint8List> assets;

  @override
  Future<ByteData> load(String key) async {
    final Uint8List? bytes = assets[key];
    if (bytes == null) throw FlutterError('Asset not found: $key');
    return ByteData.sublistView(bytes);
  }
}

final class _AsyncFakeBundle extends CachingAssetBundle {
  _AsyncFakeBundle(this.completers);
  final Map<String, Completer<Uint8List>> completers;
  int loadCalls = 0;

  @override
  Future<ByteData> load(String key) async {
    loadCalls++;
    final Completer<Uint8List>? c = completers[key];
    if (c == null) throw FlutterError('Asset not found: $key');
    final Uint8List bytes = await c.future;
    return ByteData.sublistView(bytes);
  }
}

final class _DependencyTrackingLoader extends AnimationBytesLoader {
  const _DependencyTrackingLoader(this.completer, this.id, this.onLoad);

  final Completer<Uint8List> completer;
  final String id;
  final VoidCallback onLoad;

  @override
  Future<Uint8List> loadBytes(BuildContext? context) {
    onLoad();
    return completer.future;
  }

  @override
  Object cacheKey(BuildContext? context) {
    if (context != null) {
      // Register a dependency on Directionality so flipping Directionality
      // reliably triggers didChangeDependencies while keeping cacheKey stable.
      Directionality.maybeOf(context);
    }
    return id;
  }

  @override
  bool operator ==(Object other) =>
      other is _DependencyTrackingLoader && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

void main() {
  group('T3.4 — Loaders, ref-counted cache, lifecycle & disposal', () {
    testWidgets(
        'shares CompiledAnimation across widgets with matching cacheKey and disposes on final unmount',
        (WidgetTester tester) async {
      final Uint8List bytes = _encodeSimpleClip();
      CompiledAnimation? loaded1;
      CompiledAnimation? loaded2;

      await tester.pumpWidget(
        MaterialApp(
          home: Column(
            children: <Widget>[
              VectorAnimation.memory(
                bytes,
                cacheKey: 'shared_hero',
                autoPlay: false,
                onLoaded: (CompiledAnimation a, _) => loaded1 = a,
              ),
              VectorAnimation.memory(
                bytes,
                cacheKey: 'shared_hero',
                autoPlay: false,
                onLoaded: (CompiledAnimation a, _) => loaded2 = a,
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(loaded1, isNotNull);
      expect(identical(loaded1, loaded2), isTrue);
      expect(loaded1!.isDisposed, isFalse);

      // Unmount first widget only -> shared animation remains alive!
      await tester.pumpWidget(
        MaterialApp(
          home: VectorAnimation.memory(
            bytes,
            cacheKey: 'shared_hero',
            autoPlay: false,
          ),
        ),
      );
      await tester.pump();
      expect(loaded1!.isDisposed, isFalse);

      // Unmount last widget -> refCount hits 0 -> disposed cleanly!
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(loaded1!.isDisposed, isTrue);
      // Idempotent double-dispose
      loaded1!.dispose();
    });

    testWidgets(
        'AssetAnimationLoader and VectorAnimation.file load real bytes cleanly',
        (WidgetTester tester) async {
      final Uint8List bytes = _encodeSimpleClip();
      final _FakeBundle bundle = _FakeBundle(<String, Uint8List>{
        'assets/test.vanim': bytes,
      });

      CompiledAnimation? assetAnim;
      await tester.pumpWidget(
        MaterialApp(
          home: VectorAnimation.asset(
            'assets/test.vanim',
            bundle: bundle,
            autoPlay: false,
            onLoaded: (CompiledAnimation a, _) => assetAnim = a,
          ),
        ),
      );
      await tester.pump();
      expect(assetAnim, isNotNull);

      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_file_t34');
      final File f = File('${tmp.path}/sample.vanim')..writeAsBytesSync(bytes);
      CompiledAnimation? fileAnim;
      try {
        await tester.runAsync(() async {
          await tester.pumpWidget(
            MaterialApp(
              home: VectorAnimation.file(
                f.path,
                autoPlay: false,
                onLoaded: (CompiledAnimation a, _) => fileAnim = a,
              ),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
        expect(fileAnim, isNotNull);
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        tmp.deleteSync(recursive: true);
      }
    });

    testWidgets(
        'shows placeholderBuilder during async load, survives mid-load unmount, and shows errorBuilder after failing loader swap',
        (WidgetTester tester) async {
      final Completer<Uint8List> c1 = Completer<Uint8List>();
      await tester.pumpWidget(
        MaterialApp(
          home: VectorAnimation(
            loader: _CompleterLoader(c1, 'async_1'),
            autoPlay: false,
            placeholderBuilder: (_) => const Text('LOADING_PLACEHOLDER'),
            errorBuilder: (_, Object e, StackTrace st) => Text('ERR: $e'),
          ),
        ),
      );
      expect(find.text('LOADING_PLACEHOLDER'), findsOneWidget);

      // Unmount BEFORE completer resolves -> no exception when it completes!
      await tester.pumpWidget(const SizedBox.shrink());
      c1.complete(_encodeSimpleClip());
      await tester.pump();

      // Mount valid asset, then swap to corrupt bytes -> errorBuilder MUST show!
      final Uint8List good = _encodeSimpleClip();
      final Uint8List bad = Uint8List.fromList(<int>[1, 2, 3, 4]);
      await tester.pumpWidget(
        MaterialApp(
          home: VectorAnimation.memory(
            good,
            cacheKey: 'swap_good',
            autoPlay: false,
            errorBuilder: (_, Object e, StackTrace st) =>
                const Text('LOAD_FAILED'),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('LOAD_FAILED'), findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          home: VectorAnimation.memory(
            bad,
            cacheKey: 'swap_bad',
            autoPlay: false,
            errorBuilder: (_, Object e, StackTrace st) =>
                const Text('LOAD_FAILED'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('LOAD_FAILED'), findsOneWidget);
    });

    testWidgets(
        'external controller swap detaches old controller and attaches new controller',
        (WidgetTester tester) async {
      final Uint8List bytes = _encodeSimpleClip();
      final VectorAnimationController c1 =
          VectorAnimationController(autoPlay: false);
      final VectorAnimationController c2 =
          VectorAnimationController(autoPlay: false);

      await tester.pumpWidget(
        MaterialApp(
          home: VectorAnimation.memory(
            bytes,
            cacheKey: 'ctrl_swap',
            controller: c1,
          ),
        ),
      );
      await tester.pump();
      expect(c1.isLoaded, isTrue);
      expect(c2.isLoaded, isFalse);

      await tester.pumpWidget(
        MaterialApp(
          home: VectorAnimation.memory(
            bytes,
            cacheKey: 'ctrl_swap',
            controller: c2,
          ),
        ),
      );
      await tester.pump();
      expect(c1.isLoaded, isFalse);
      expect(c2.isLoaded, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      c1.dispose();
      c2.dispose();
    });

    testWidgets(
        'didChangeDependencies during in-flight load does not invoke loadBytes twice and preserves loaded animation',
        (WidgetTester tester) async {
      final Completer<Uint8List> completer = Completer<Uint8List>();
      int loadCalls = 0;
      CompiledAnimation? loaded;

      final _DependencyTrackingLoader loader = _DependencyTrackingLoader(
        completer,
        'inflight_dep_change',
        () => loadCalls++,
      );

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: VectorAnimation(
            loader: loader,
            autoPlay: false,
            onLoaded: (CompiledAnimation a, _) => loaded = a,
          ),
        ),
      );
      expect(loadCalls, equals(1));
      expect(loaded, isNull);

      // Flip Directionality while load is still in flight -> triggers
      // didChangeDependencies with the same cacheKey; must NOT restart load.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.rtl,
          child: VectorAnimation(
            loader: loader,
            autoPlay: false,
            onLoaded: (CompiledAnimation a, _) => loaded = a,
          ),
        ),
      );
      expect(loadCalls, equals(1));

      completer.complete(_encodeSimpleClip());
      await tester.pump();
      await tester.pump();

      expect(loadCalls, equals(1));
      expect(loaded, isNotNull);
      expect(loaded!.isDisposed, isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
      expect(loaded!.isDisposed, isTrue);
    });

    testWidgets(
        'DefaultAssetBundle change mid-load and post-load reloads from new bundle without cache collision',
        (WidgetTester tester) async {
      final Completer<Uint8List> c1 = Completer<Uint8List>();
      final _AsyncFakeBundle bundle1 = _AsyncFakeBundle(
        <String, Completer<Uint8List>>{'assets/same.vanim': c1},
      );
      final _FakeBundle bundle2 = _FakeBundle(<String, Uint8List>{
        'assets/same.vanim': _encodeSimpleClip(width: 240, height: 120),
      });
      final _FakeBundle bundle3 = _FakeBundle(<String, Uint8List>{
        'assets/same.vanim': _encodeSimpleClip(width: 80, height: 40),
      });

      CompiledAnimation? latest;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: DefaultAssetBundle(
            bundle: bundle1,
            child: VectorAnimation.asset(
              'assets/same.vanim',
              autoPlay: false,
              onLoaded: (CompiledAnimation a, _) => latest = a,
            ),
          ),
        ),
      );
      expect(bundle1.loadCalls, equals(1));

      // Swap DefaultAssetBundle mid-load -> cacheKey changed -> loads bundle2!
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: DefaultAssetBundle(
            bundle: bundle2,
            child: VectorAnimation.asset(
              'assets/same.vanim',
              autoPlay: false,
              onLoaded: (CompiledAnimation a, _) => latest = a,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(latest, isNotNull);
      expect(latest!.size, equals(const Size(240, 120)));
      expect(latest!.isDisposed, isFalse);

      // Complete stale bundle1 load -> must be discarded cleanly without
      // overwriting bundle2's active animation.
      c1.complete(_encodeSimpleClip(width: 100, height: 50));
      await tester.pump();
      expect(latest!.size, equals(const Size(240, 120)));
      expect(latest!.isDisposed, isFalse);

      // Swap DefaultAssetBundle post-load -> cacheKey changed -> loads bundle3!
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: DefaultAssetBundle(
            bundle: bundle3,
            child: VectorAnimation.asset(
              'assets/same.vanim',
              autoPlay: false,
              onLoaded: (CompiledAnimation a, _) => latest = a,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(latest!.size, equals(const Size(80, 40)));
      expect(latest!.isDisposed, isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        'shared in-flight load stays alive for remaining widget if first waiter unmounts early',
        (WidgetTester tester) async {
      final Completer<Uint8List> c = Completer<Uint8List>();
      CompiledAnimation? secondLoaded;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: <Widget>[
              VectorAnimation(
                key: const ValueKey<String>('w1'),
                loader: _CompleterLoader(c, 'shared_inflight'),
                autoPlay: false,
              ),
              VectorAnimation(
                key: const ValueKey<String>('w2'),
                loader: _CompleterLoader(c, 'shared_inflight'),
                autoPlay: false,
                onLoaded: (CompiledAnimation a, _) => secondLoaded = a,
              ),
            ],
          ),
        ),
      );

      // Unmount w1 while load is still in flight; keep w2 mounted.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: <Widget>[
              VectorAnimation(
                key: const ValueKey<String>('w2'),
                loader: _CompleterLoader(c, 'shared_inflight'),
                autoPlay: false,
                onLoaded: (CompiledAnimation a, _) => secondLoaded = a,
              ),
            ],
          ),
        ),
      );

      c.complete(_encodeSimpleClip());
      await tester.pump();
      await tester.pump();

      expect(secondLoaded, isNotNull);
      expect(secondLoaded!.isDisposed, isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
      expect(secondLoaded!.isDisposed, isTrue);
    });

    testWidgets(
        'static 0-frame animation does not keep an active ticker spinning and starts ticker when switched to animated clip',
        (WidgetTester tester) async {
      final Uint8List bytes = _encodeSimpleClip(
        outPoint: 0,
        animName: 'static_clip',
        secondAnimName: 'animated_clip',
      );
      final VectorAnimationController ctrl =
          VectorAnimationController(autoPlay: true);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: VectorAnimation.memory(
            bytes,
            cacheKey: 'static_zero_frame_ticker',
            controller: ctrl,
          ),
        ),
      );
      await tester.pump();

      // Static 0-frame clip with autoPlay: true must NOT spin a ticker.
      expect(ctrl.isLoaded, isTrue);
      expect(ctrl.isPlaying, isTrue);
      expect(tester.binding.transientCallbackCount, equals(0));
      CustomPaint customPaint = tester.widget<CustomPaint>(
        find.descendant(
          of: find.byType(VectorAnimation),
          matching: find.byType(CustomPaint),
        ),
      );
      expect(customPaint.willChange, isFalse);

      // Switching to the animated 20-frame clip starts the ticker immediately
      // and updates willChange to true.
      ctrl.selectAnimation(1);
      await tester.pump();
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      customPaint = tester.widget<CustomPaint>(
        find.descendant(
          of: find.byType(VectorAnimation),
          matching: find.byType(CustomPaint),
        ),
      );
      expect(customPaint.willChange, isTrue);

      await tester.pump(const Duration(milliseconds: 200));
      expect(ctrl.currentFrame, greaterThan(0.0));

      // Switching back to static 0-frame clip stops the ticker again.
      ctrl.selectAnimation(0);
      await tester.pump();
      expect(tester.binding.transientCallbackCount, equals(0));
      customPaint = tester.widget<CustomPaint>(
        find.descendant(
          of: find.byType(VectorAnimation),
          matching: find.byType(CustomPaint),
        ),
      );
      expect(customPaint.willChange, isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
      ctrl.dispose();
    });

    testWidgets(
        'CustomPaint willChange is false when paused and true when playing',
        (WidgetTester tester) async {
      final Uint8List bytes = _encodeSimpleClip(outPoint: 10);
      final VectorAnimationController ctrl =
          VectorAnimationController(autoPlay: false);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: VectorAnimation.memory(
            bytes,
            cacheKey: 'will_change_toggle',
            controller: ctrl,
          ),
        ),
      );
      await tester.pump();

      CustomPaint findPaint() => tester.widget<CustomPaint>(
            find.descendant(
              of: find.byType(VectorAnimation),
              matching: find.byType(CustomPaint),
            ),
          );

      expect(findPaint().willChange, isFalse);
      expect(tester.binding.transientCallbackCount, equals(0));

      ctrl.play();
      await tester.pump();
      expect(findPaint().willChange, isTrue);
      expect(tester.binding.transientCallbackCount, greaterThan(0));

      await tester.pump(const Duration(milliseconds: 100));
      expect(ctrl.currentFrame, greaterThan(0.0));
      expect(findPaint().willChange, isTrue);

      ctrl.pause();
      await tester.pump();
      expect(findPaint().willChange, isFalse);
      expect(tester.binding.transientCallbackCount, equals(0));

      await tester.pumpWidget(const SizedBox.shrink());
      ctrl.dispose();
    });
  });

  group('T3.4 — Controller playback, callbacks, segments & overrides', () {
    test(
        'honors clip.speed, negative pingPong with large dt, segments, callbacks & stop() in SM mode',
        () {
      // 1. clip.speed == 2.0 + oneShot onComplete
      final CompiledAnimation fastAnim = CompiledAnimation.fromBytesSync(
        _encodeSimpleClip(clipSpeed: 2.0, loopMode: AnimationLoopMode.oneShot),
      );
      int completeCount = 0;
      final VectorAnimationController ctrl = VectorAnimationController(
        autoPlay: true,
        onComplete: () => completeCount++,
      )..attach(fastAnim);

      // 10 frames @ 10fps * clipSpeed 2.0 -> 0.25s advances 5 frames
      ctrl.advance(0.25);
      expect(ctrl.currentFrame, closeTo(5.0, 1e-4));
      expect(completeCount, equals(0));
      ctrl.advance(0.30);
      expect(ctrl.currentFrame, closeTo(10.0, 1e-4));
      expect(ctrl.isPlaying, isFalse);
      expect(completeCount, equals(1));

      // 2. Segments & clearLoopModeOverride
      ctrl.setSegment(2.0, 6.0);
      expect(ctrl.inPoint, equals(2.0));
      expect(ctrl.outPoint, equals(6.0));
      expect(ctrl.currentFrame, equals(6.0));
      ctrl.clearSegment();
      expect(ctrl.inPoint, equals(0.0));
      expect(ctrl.outPoint, equals(10.0));

      ctrl.loopMode = AnimationLoopMode.pingPong;
      expect(ctrl.loopMode, equals(AnimationLoopMode.pingPong));
      ctrl.clearLoopModeOverride();
      expect(ctrl.loopMode, equals(AnimationLoopMode.oneShot));

      // 3. Negative-speed pingPong with large dt modulo-folding + onLoop
      int loopCount = 0;
      ctrl.onLoop = () => loopCount++;
      ctrl
        ..loopMode = AnimationLoopMode.pingPong
        ..speed = -1.0 // effectiveSpeed = -2.0 -> -20 frames/sec
        ..seekToFrame(2.0)
        ..play();
      // dt=0.15s -> deltaFrames=-3 -> 2 - 3 = -1 -> bounces to 1.0, reverses direction
      ctrl.advance(0.15);
      expect(ctrl.currentFrame, closeTo(1.0, 1e-4));
      expect(loopCount, equals(1));
      // Next dt=0.1s -> now moving forward (+2 frames) -> 3.0!
      ctrl.advance(0.1);
      expect(ctrl.currentFrame, closeTo(3.0, 1e-4));
      // Large dt=1.2s -> +24 frames -> 27 -> phase = 7 -> 7.0!
      ctrl.advance(1.2);
      expect(ctrl.currentFrame, closeTo(7.0, 1e-4));
      expect(loopCount, equals(2));

      // setHidden / setImage
      ctrl.setHidden('foo', true);
      expect(ctrl.hiddenNodeNames, contains('foo'));
      ctrl.clearHiddenOverrides();
      expect(ctrl.hiddenNodeNames, isEmpty);

      ctrl.dispose();
      fastAnim.dispose();

      // 4. SM stop() resets back to entry state & fires onStateChanged
      final CompiledAnimation smAnim =
          CompiledAnimation.fromBytesSync(_encodeInteractiveSm());
      final List<List<String>> stateHistory = <List<String>>[];
      final VectorAnimationController smCtrl = VectorAnimationController(
        initialStateMachineName: 'MainSM',
        onStateChanged: (List<String> s) => stateHistory.add(s),
      )..attach(smAnim);
      expect(smCtrl.activeStateName, equals('Idle'));
      smCtrl.setBoolInput('hovered', true);
      expect(smCtrl.activeStateName, equals('Hover'));
      expect(stateHistory.last, equals(<String>['Hover']));
      smCtrl.stop();
      expect(smCtrl.isPlaying, isFalse);
      expect(smCtrl.activeStateName, equals('Idle'));
      smCtrl.dispose();
      smAnim.dispose();
    });
  });

  group('T3.4 — Pointer dispatch, Stack transparency, nid==0 & Controls UI',
      () {
    testWidgets(
        'widget dispatches pointer down/cancel, does not block Stack hits when disabled, and respects single-axis sizing',
        (WidgetTester tester) async {
      final Uint8List smBytes = _encodeInteractiveSm();
      final VectorAnimationController ctrl = VectorAnimationController(
        autoPlay: false,
        initialStateMachineName: 'MainSM',
      );
      int underTaps = 0;

      // 1. enablePointerListeners: false must not block taps on Stack sibling below
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 100,
              height: 100,
              child: Stack(
                children: <Widget>[
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => underTaps++,
                    child: const SizedBox.expand(),
                  ),
                  VectorAnimation.memory(
                    smBytes,
                    cacheKey: 'stack_test_disabled',
                    controller: ctrl,
                    enablePointerListeners: false,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tapAt(tester.getCenter(find.byType(VectorAnimation)));
      expect(underTaps, equals(1));

      // 2. enablePointerListeners: true dispatches pointerDown & pointerCancel
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 100,
              height: 100,
              child: VectorAnimation.memory(
                smBytes,
                cacheKey: 'pointer_test_enabled',
                controller: ctrl,
                enablePointerListeners: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final Offset topLeft = tester.getTopLeft(find.byType(VectorAnimation));
      final TestGesture g =
          await tester.startGesture(topLeft + const Offset(25, 25));
      await tester.pump();
      expect(ctrl.activeStateName, equals('Hover'));
      await g.cancel();
      await tester.pump();
      expect(ctrl.activeStateName, equals('Idle'));

      // 3. Single-axis constrained sizing inside ListView preserves 2:1 aspect ratio
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 200,
              height: 400,
              child: ListView(
                children: <Widget>[
                  VectorAnimation.memory(
                    _encodeSimpleClip(width: 100, height: 50),
                    cacheKey: 'aspect_2_1',
                    autoPlay: false,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final Size renderedSize = tester.getSize(find.byType(VectorAnimation));
      expect(renderedSize.width, closeTo(200.0, 0.5));
      expect(renderedSize.height, closeTo(100.0, 0.5));

      await tester.pumpWidget(const SizedBox.shrink());
      ctrl.dispose();
    });

    test('nid == 0 concrete shape does not falsely hit outside its bounds', () {
      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        _encodeInteractiveSm(node0IsSmallShape: true),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim)
        ..stateMachine = null;
      eval.evaluateClip(0, 0.0);
      final AnimationRenderer renderer = AnimationRenderer(
        animation: anim,
        evaluator: eval,
      );
      final StateMachineData sm = anim.data.stateMachines.first;

      // Inside shape (10..50, 10..50) -> hits node 0
      expect(
        renderer.hitTestAllListenerNodes(const ui.Offset(25, 25), sm),
        equals(<int>[0]),
      );
      // Outside shape at (80, 80) -> must NOT falsely hit node 0!
      expect(
        renderer.hitTestAllListenerNodes(const ui.Offset(80, 80), sm),
        isEmpty,
      );

      renderer.dispose();
      anim.dispose();
    });

    testWidgets(
        'VectorAnimationControls renders vertical layout, disables loop in SM mode, and caches SM meta',
        (WidgetTester tester) async {
      final CompiledAnimation smAnim =
          CompiledAnimation.fromBytesSync(_encodeInteractiveSm());
      final VectorAnimationController ctrl = VectorAnimationController(
        autoPlay: false,
        initialStateMachineName: 'MainSM',
      )..attach(smAnim);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VectorAnimationControls(
              controller: ctrl,
              verticalStateMachineLayout: true,
            ),
          ),
        ),
      );
      await tester.pump();

      // Shows 'SM' status instead of '0/30', and loop button is disabled
      expect(find.text('SM'), findsOneWidget);
      final IconButton loopBtn = tester.widget<IconButton>(
        find.ancestor(
          of: find.byTooltip('Loop mode (controlled by state machine)'),
          matching: find.byType(IconButton),
        ),
      );
      expect(loopBtn.onPressed, isNull);

      // Interactive controls work in vertical layout
      await tester.tap(find.byKey(const ValueKey<String>('sm_bool_hovered')));
      await tester.pump();
      expect(ctrl.getBoolInput('hovered'), isTrue);
      expect(find.textContaining('State: Hover'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      ctrl.dispose();
      smAnim.dispose();
    });
  });
}
