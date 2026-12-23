// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';

File? _findGalleryAsset(String name) {
  for (final String prefix in const <String>[
    'examples/gallery/assets/',
    'vector_animations/examples/gallery/assets/',
  ]) {
    final File f = File('$prefix$name');
    if (f.existsSync()) return f;
  }
  return null;
}

final class _RecordingAudioDelegate implements VectorAnimationAudioDelegate {
  _RecordingAudioDelegate({this.asyncLoad});

  Completer<void>? asyncLoad;
  int loadCount = 0;
  int unloadCount = 0;
  int nextHandleId = 1;
  final List<String> log = <String>[];
  List<AudioAssetData> loadedAssets = const <AudioAssetData>[];

  @override
  FutureOr<void> loadAssets(
    List<AudioAssetData> assets,
    VectorAnimationData data,
  ) {
    loadCount++;
    loadedAssets = assets;
    log.add('load(${assets.length})');
    final Completer<void>? c = asyncLoad;
    if (c != null) return c.future;
    return null;
  }

  @override
  Object? play(
    int assetId, {
    Duration offset = Duration.zero,
    double volume = 1.0,
    double speed = 1.0,
    bool loop = false,
  }) {
    final int handle = nextHandleId++;
    log.add(
      'play(h$handle, asset=$assetId, off=${offset.inMilliseconds}ms, '
      'vol=${volume.toStringAsFixed(2)}, spd=${speed.toStringAsFixed(2)}, '
      'loop=$loop)',
    );
    return handle;
  }

  @override
  void stop(Object handle) => log.add('stop(h$handle)');

  @override
  void setPaused(Object handle, {required bool paused}) =>
      log.add('pause(h$handle, $paused)');

  @override
  void setVolume(Object handle, double volume) =>
      log.add('vol(h$handle, ${volume.toStringAsFixed(2)})');

  @override
  void setSpeed(Object handle, double speed) =>
      log.add('speed(h$handle, ${speed.toStringAsFixed(2)})');

  @override
  void seek(Object handle, Duration position) =>
      log.add('seek(h$handle, ${position.inMilliseconds}ms)');

  @override
  void unloadAssets() {
    unloadCount++;
    log.add('unload');
  }

  @override
  void dispose() => log.add('dispose');
}

Uint8List _encodeTestAnimation({
  List<String> strings = const <String>[
    'clip0',
    'sfx_bgm',
    'sfx_click',
    'on_click'
  ],
  List<AudioAssetData>? audioAssets,
  List<AudioCueData> audioCues = const <AudioCueData>[],
  List<AnimationEventData> clipEvents = const <AnimationEventData>[],
  List<StateMachineData> stateMachines = const <StateMachineData>[],
}) {
  final VectorAnimationData data = VectorAnimationData(
    width: 100.0,
    height: 100.0,
    fps: 30.0,
    inPoint: 0.0,
    outPoint: 60.0,
    flags: CodecFlags.compressed,
    strings: strings,
    images: const <ImageAssetData>[],
    geometries: const <GeometryData>[],
    shaders: const <ShaderData>[],
    paints: const <PaintData>[],
    textConfigs: const <TextConfigData>[],
    effects: const <EffectData>[],
    compositions: const <CompositionData>[
      CompositionData(
        nameId: 0,
        width: 100.0,
        height: 100.0,
        nodes: <NodeData>[],
      ),
    ],
    animations: <AnimationClipData>[
      AnimationClipData(
        nameId: 0,
        fps: 30.0,
        inPoint: 0.0,
        outPoint: 60.0,
        tracks: const <TrackData>[],
        events: clipEvents,
      ),
    ],
    stateMachines: stateMachines,
    audioAssets: audioAssets ??
        <AudioAssetData>[
          AudioAssetData(
            format: CodecAudioFormat.mp3,
            bytes: Uint8List.fromList(<int>[0x49, 0x44, 0x33, 3, 0, 0, 0, 0]),
            nameId: 1,
            durationMs: 2000,
          ),
          AudioAssetData(
            format: CodecAudioFormat.flac,
            bytes:
                Uint8List.fromList(<int>[0x66, 0x4C, 0x61, 0x43, 0, 0, 0, 0]),
            nameId: 2,
            durationMs: 200,
          ),
        ],
    audioCues: audioCues,
  );
  return const VectorAnimationsCodec().encode(data);
}

void main() {
  group('VectorAnimationAudioDelegate & controller synchronization', () {
    test('ranged cue enters, seeks, changes speed, pauses, exits, and unloads',
        () {
      final Uint8List bytes = _encodeTestAnimation(
        audioCues: const <AudioCueData>[
          AudioCueData(
            assetId: 0,
            kind: AudioCueKind.ranged,
            animationIndex: 0,
            startFrame: 10.0,
            endFrame: 40.0,
            clipOffsetMs: 500,
            volume: 0.8,
          ),
        ],
      );
      final CompiledAnimation compiled = CompiledAnimation.fromBytesSync(bytes);
      final _RecordingAudioDelegate delegate = _RecordingAudioDelegate();
      final VectorAnimationController ctrl = VectorAnimationController(
        audioDelegate: delegate,
      )..attach(compiled);

      expect(ctrl.hasAudio, isTrue);
      expect(ctrl.audioAssets, hasLength(2));
      expect(delegate.log, <String>['load(2)']);

      // Advance to frame 15 (0.5s @ 30fps): enters range [10, 40) at 500ms + 5/30s (167ms) = 667ms.
      ctrl.advance(0.5);
      expect(
        delegate.log,
        contains(
          'play(h1, asset=0, off=666ms, vol=0.80, spd=1.00, loop=false)',
        ),
      );

      // Pause & resume.
      ctrl.pause();
      expect(delegate.log.last, 'pause(h1, true)');
      ctrl.play();
      expect(delegate.log, contains('pause(h1, false)'));

      // Speed change.
      ctrl.speed = 1.5;
      expect(delegate.log.last, 'speed(h1, 1.50)');

      // Seek inside active range -> seeks existing handle to 500ms + 10/30s (333ms) = 833ms.
      ctrl.seekToFrame(20.0);
      expect(delegate.log, contains('seek(h1, 833ms)'));

      // Seek outside active range -> stops handle.
      ctrl.seekToFrame(45.0);
      expect(delegate.log.last, 'stop(h1)');

      // Detach unloads assets.
      ctrl.dispose();
      expect(delegate.unloadCount, 1);
      compiled.dispose();
    });

    test('frame-bound and event-bound one-shot cues fire in linear timeline',
        () {
      final Uint8List bytes = _encodeTestAnimation(
        clipEvents: const <AnimationEventData>[
          AnimationEventData(frame: 15.0, nameId: 3),
        ],
        audioCues: const <AudioCueData>[
          AudioCueData(
            assetId: 1,
            kind: AudioCueKind.oneShot,
            animationIndex: 0,
            startFrame: 6.0,
            volume: 0.6,
          ),
          AudioCueData(
            assetId: 1,
            kind: AudioCueKind.oneShot,
            eventNameId: 3,
            volume: 0.9,
          ),
        ],
      );
      final CompiledAnimation compiled = CompiledAnimation.fromBytesSync(bytes);
      final _RecordingAudioDelegate delegate = _RecordingAudioDelegate();
      final List<String> firedEvents = <String>[];
      final VectorAnimationController ctrl = VectorAnimationController(
        audioDelegate: delegate,
        onEvent: firedEvents.add,
      )..attach(compiled);

      // Step to frame 10 -> crosses frame-bound one-shot at frame 6.
      ctrl.advance(10.0 / 30.0);
      expect(
        delegate.log,
        contains(
          'play(h1, asset=1, off=0ms, vol=0.60, spd=1.00, loop=false)',
        ),
      );
      expect(firedEvents, isEmpty);

      // Step to frame 20 -> crosses clip event 'on_click' at frame 15.
      ctrl.advance(10.0 / 30.0);
      expect(firedEvents, <String>['on_click']);
      expect(
        delegate.log,
        contains(
          'play(h2, asset=1, off=0ms, vol=0.90, spd=1.00, loop=false)',
        ),
      );

      ctrl.dispose();
      compiled.dispose();
    });

    test(
        'async loadAssets starts active ranged cue once ready and guards detach',
        () async {
      final Uint8List bytes = _encodeTestAnimation(
        audioCues: const <AudioCueData>[
          AudioCueData(
            assetId: 0,
            kind: AudioCueKind.ranged,
            animationIndex: 0,
            startFrame: 0.0,
            endFrame: 60.0,
          ),
        ],
      );
      final CompiledAnimation compiled = CompiledAnimation.fromBytesSync(bytes);
      final Completer<void> loadCompleter = Completer<void>();
      final _RecordingAudioDelegate delegate =
          _RecordingAudioDelegate(asyncLoad: loadCompleter);
      final VectorAnimationController ctrl = VectorAnimationController(
        audioDelegate: delegate,
      )..attach(compiled);

      // Not ready yet: advance to frame 6 should not play yet.
      ctrl.advance(0.2);
      expect(delegate.log, <String>['load(2)']);

      // Complete async load: starts immediately at current frame 6 (200ms).
      loadCompleter.complete();
      await Future<void>.delayed(Duration.zero);
      expect(
        delegate.log,
        contains(
          'play(h1, asset=0, off=200ms, vol=1.00, spd=1.00, loop=false)',
        ),
      );

      ctrl.dispose();
      compiled.dispose();
    });

    testWidgets(
        'VectorAnimation.memory forwards audioDelegate to internal controller',
        (WidgetTester tester) async {
      final Uint8List bytes = _encodeTestAnimation(
        audioCues: const <AudioCueData>[
          AudioCueData(
            assetId: 0,
            kind: AudioCueKind.ranged,
            animationIndex: 0,
            startFrame: 0.0,
            endFrame: 60.0,
          ),
        ],
      );
      final _RecordingAudioDelegate delegate = _RecordingAudioDelegate();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: VectorAnimation.memory(
            bytes,
            width: 100,
            height: 100,
            audioDelegate: delegate,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(delegate.loadCount, 1);
      expect(
        delegate.log.any((String s) => s.startsWith('play(h1, asset=0')),
        isTrue,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      expect(delegate.unloadCount, 1);
    });

    test('AudioCueKind.stop stops active voices for its target asset', () {
      final Uint8List bytes = _encodeTestAnimation(
        strings: const <String>['bgm', 'sfx', 'anim', 'play_bgm', 'stop_bgm'],
        clipEvents: const <AnimationEventData>[
          AnimationEventData(frame: 5.0, nameId: 3),
          AnimationEventData(frame: 15.0, nameId: 4),
        ],
        audioCues: const <AudioCueData>[
          AudioCueData(
            assetId: 0,
            kind: AudioCueKind.oneShot,
            eventNameId: 3,
          ),
          AudioCueData(
            assetId: 0,
            kind: AudioCueKind.stop,
            eventNameId: 4,
          ),
        ],
      );
      final CompiledAnimation compiled = CompiledAnimation.fromBytesSync(bytes);
      final _RecordingAudioDelegate delegate = _RecordingAudioDelegate();
      final VectorAnimationController ctrl = VectorAnimationController(
        audioDelegate: delegate,
      )..attach(compiled);

      ctrl.advance(10.0 / 30.0);
      expect(
        delegate.log,
        contains(
          'play(h1, asset=0, off=0ms, vol=1.00, spd=1.00, loop=false)',
        ),
      );
      ctrl.advance(10.0 / 30.0);
      expect(delegate.log, contains('stop(h1)'));

      ctrl.dispose();
      compiled.dispose();
    });

    test('Vintage Bike light switch drag triggers Switchok audio event', () {
      final File? file =
          _findGalleryAsset('rive_mp_vintage_bike_balanced.vanim');
      if (file == null) return;
      final CompiledAnimation compiled =
          CompiledAnimation.fromBytesSync(file.readAsBytesSync());
      final _RecordingAudioDelegate delegate = _RecordingAudioDelegate();
      final List<String> firedEvents = <String>[];
      final VectorAnimationController ctrl = VectorAnimationController(
        initialStateMachineName: 'State Machine 1',
        audioDelegate: delegate,
        onEvent: firedEvents.add,
      )..attach(compiled);
      final AnimationRenderer renderer = AnimationRenderer(
        animation: compiled,
        evaluator: ctrl.evaluator!,
      );

      // Initial advance populates nested artboard state machines (Ui_dark_light).
      ctrl.advance(1.0 / 60.0);
      // Light switch handle sits inside Ui_dark_light (577.8, 41.0, scale 0.18).
      const Offset switchPos = Offset(675.2, 138.2);
      const Offset pulledPos = Offset(675.2, 165.0);

      ctrl.dispatchPointerEvent(
        PointerListenerEvent.pointerDown,
        switchPos,
        renderer,
      );
      ctrl.dispatchPointerEvent(
        PointerListenerEvent.pointerMove,
        pulledPos,
        renderer,
      );
      ctrl.advance(1.0 / 60.0);

      expect(firedEvents, contains('Switchok'));
      expect(
        delegate.log.any((String s) => s.startsWith('play(h1, asset=0,')),
        isTrue,
        reason: 'Pulling the light switch must trigger Switchok (asset 0)',
      );

      ctrl.dispatchPointerEvent(
        PointerListenerEvent.pointerUp,
        pulledPos,
        renderer,
      );
      ctrl.advance(0.6);

      renderer.dispose();
      ctrl.dispose();
      compiled.dispose();
    });

    test('Jazz Manouche click starts and stops the embedded song', () {
      final File? file = _findGalleryAsset(
        'rive_mp_jazz_manouche_character_balanced.vanim',
      );
      if (file == null) return;
      final CompiledAnimation compiled =
          CompiledAnimation.fromBytesSync(file.readAsBytesSync());
      final _RecordingAudioDelegate delegate = _RecordingAudioDelegate();
      final List<String> firedEvents = <String>[];
      final VectorAnimationController ctrl = VectorAnimationController(
        initialStateMachineName: 'State Machine 1',
        audioDelegate: delegate,
        onEvent: firedEvents.add,
      )..attach(compiled);
      final AnimationRenderer renderer = AnimationRenderer(
        animation: compiled,
        evaluator: ctrl.evaluator!,
      );

      ctrl.advance(1.0 / 60.0);
      expect(delegate.log.where((String s) => s.startsWith('play(')), isEmpty);

      // First click on musician toggles soundOn=true -> starts song.
      const Offset center = Offset(540.0, 720.0);
      ctrl.dispatchPointerEvent(
        PointerListenerEvent.pointerDown,
        center,
        renderer,
      );
      ctrl.dispatchPointerEvent(
        PointerListenerEvent.pointerUp,
        center,
        renderer,
      );
      ctrl.advance(1.0 / 60.0);

      expect(firedEvents, contains('The BaldyBrothers - Gypsy Serenade'));
      expect(
        delegate.log.any((String s) => s.startsWith('play(h1, asset=0,')),
        isTrue,
        reason: 'Clicking the musician must start the embedded song',
      );

      // Second click toggles soundOn=false -> stops song.
      ctrl.dispatchPointerEvent(
        PointerListenerEvent.pointerDown,
        center,
        renderer,
      );
      ctrl.dispatchPointerEvent(
        PointerListenerEvent.pointerUp,
        center,
        renderer,
      );
      ctrl.advance(1.0 / 60.0);

      expect(
        delegate.log,
        contains('stop(h1)'),
        reason: 'Clicking the musician again must stop the embedded song',
      );

      renderer.dispose();
      ctrl.dispose();
      compiled.dispose();
    });
  });
}
