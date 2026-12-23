// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Internal scheduler synchronizing VANIM [AudioCueData] with a
/// [VectorAnimationAudioDelegate].
library;

import 'dart:async';

import 'package:vector_animations_codec/vector_animations_codec.dart';

import '../runtime/audio_delegate.dart';
import '../runtime/compiled_animation.dart';

/// Snapshot of controller playback state needed to sync audio cues.
typedef AudioPlaybackState = ({
  bool isPlaying,
  bool usingStateMachine,
  int compositionIndex,
  int animationIndex,
  double currentFrame,
  double fps,
  double speed,
});

/// Internal audio cue lifecycle manager owned by `VectorAnimationController`.
final class AudioCueScheduler {
  /// Creates an [AudioCueScheduler] with an optional [delegate].
  AudioCueScheduler({VectorAnimationAudioDelegate? delegate})
      : _delegate = delegate;

  static const int _kMaxTrackedOneShots = 32;

  VectorAnimationAudioDelegate? _delegate;
  CompiledAnimation? _animation;
  int _loadGeneration = 0;
  bool _assetsReady = false;
  final Map<int, Object> _activeRangedHandles = <int, Object>{};
  final List<({int assetId, Object handle})> _oneShotHandles =
      <({int assetId, Object handle})>[];
  final Map<String, List<AudioCueData>> _eventCuesByName =
      <String, List<AudioCueData>>{};

  /// Current audio playback delegate.
  VectorAnimationAudioDelegate? get delegate => _delegate;

  /// Replaces the active audio delegate, unloading assets from the previous
  /// delegate and loading into [value] if an animation is currently attached.
  void setDelegate(
    VectorAnimationAudioDelegate? value,
    AudioPlaybackState Function() readState,
  ) {
    if (identical(_delegate, value)) return;
    _stopAllVoices();
    _delegate?.unloadAssets();
    _loadGeneration++;
    _assetsReady = false;
    _delegate = value;
    final CompiledAnimation? anim = _animation;
    if (anim != null && value != null && anim.hasAudio) {
      _beginLoadAssets(anim, readState);
    }
  }

  /// Attaches [compiled] and begins loading its audio assets if a delegate is
  /// configured.
  void attach(
    CompiledAnimation compiled,
    AudioPlaybackState Function() readState,
  ) {
    _stopAllVoices();
    if (_animation != null && _animation!.hasAudio) {
      _delegate?.unloadAssets();
    }
    _loadGeneration++;
    _assetsReady = false;
    _animation = compiled;
    _rebuildEventIndex(compiled.data);
    if (_delegate != null && compiled.hasAudio) {
      _beginLoadAssets(compiled, readState);
    }
  }

  /// Detaches the current animation, stopping all audio and unloading buffers.
  void detach() {
    _loadGeneration++;
    _stopAllVoices();
    if (_animation != null && _animation!.hasAudio) {
      _delegate?.unloadAssets();
    }
    _assetsReady = false;
    _animation = null;
    _eventCuesByName.clear();
  }

  void _rebuildEventIndex(VectorAnimationData data) {
    _eventCuesByName.clear();
    for (final AudioCueData cue in data.audioCues) {
      if ((cue.kind != AudioCueKind.oneShot && cue.kind != AudioCueKind.stop) ||
          cue.eventNameId == kNoResourceId) {
        continue;
      }
      final String? name = data.stringAt(cue.eventNameId);
      if (name == null || name.isEmpty) continue;
      _eventCuesByName.putIfAbsent(name, () => <AudioCueData>[]).add(cue);
    }
  }

  void _beginLoadAssets(
    CompiledAnimation compiled,
    AudioPlaybackState Function() readState,
  ) {
    final VectorAnimationAudioDelegate? d = _delegate;
    if (d == null) return;
    final int gen = ++_loadGeneration;
    final FutureOr<void> result = d.loadAssets(
      compiled.audioAssets,
      compiled.data,
    );
    if (result is Future<void>) {
      unawaited(
        result.then<void>(
          (_) => _onAssetsLoaded(gen, readState),
          onError: (Object _) {},
        ),
      );
    } else {
      _onAssetsLoaded(gen, readState);
    }
  }

  void _onAssetsLoaded(int gen, AudioPlaybackState Function() readState) {
    if (gen != _loadGeneration || _delegate == null || _animation == null) {
      return;
    }
    _assetsReady = true;
    final AudioPlaybackState state = readState();
    if (state.isPlaying && !state.usingStateMachine) {
      syncRangedCues(state);
    }
  }

  /// Synchronizes all [AudioCueKind.ranged] cues against [state].
  void syncRangedCues(
    AudioPlaybackState state, {
    bool didSeekOrLoop = false,
  }) {
    final VectorAnimationAudioDelegate? d = _delegate;
    final CompiledAnimation? anim = _animation;
    if (!_assetsReady || d == null || anim == null) return;
    if (state.usingStateMachine) {
      _stopAllRangedVoices();
      return;
    }
    final List<AudioCueData> cues = anim.audioCues;
    final double absSpeed = state.speed.abs();
    final double fps = state.fps > 0.0 ? state.fps : 60.0;
    for (int i = 0; i < cues.length; i++) {
      final AudioCueData cue = cues[i];
      if (cue.kind != AudioCueKind.ranged) continue;
      final bool matches = cue.compositionIndex == state.compositionIndex &&
          (cue.animationIndex == kNoResourceId ||
              cue.animationIndex == state.animationIndex);
      final bool inRange = matches &&
          state.currentFrame >= cue.startFrame &&
          state.currentFrame < cue.endFrame;
      if (!inRange) {
        final Object? prev = _activeRangedHandles.remove(i);
        if (prev != null) d.stop(prev);
        continue;
      }
      _syncActiveRangedCue(
        d,
        i,
        cue,
        state,
        fps: fps,
        absSpeed: absSpeed,
        didSeekOrLoop: didSeekOrLoop,
      );
    }
  }

  void _syncActiveRangedCue(
    VectorAnimationAudioDelegate d,
    int cueIndex,
    AudioCueData cue,
    AudioPlaybackState state, {
    required double fps,
    required double absSpeed,
    required bool didSeekOrLoop,
  }) {
    final Duration pos = _rangedCuePosition(cue, state.currentFrame, fps);
    final Object? existing = _activeRangedHandles[cueIndex];
    if (existing == null) {
      if (!state.isPlaying || absSpeed < 1e-4) return;
      final Object? handle = d.play(
        cue.assetId,
        offset: pos,
        volume: cue.volume,
        speed: absSpeed,
        loop: cue.loop,
      );
      if (handle != null) {
        _activeRangedHandles[cueIndex] = handle;
      }
      return;
    }
    if (didSeekOrLoop) {
      d.seek(existing, pos);
    }
    d.setPaused(existing, paused: !state.isPlaying || absSpeed < 1e-4);
  }

  static Duration _rangedCuePosition(
    AudioCueData cue,
    double frame,
    double fps,
  ) {
    final int deltaUs = (((frame - cue.startFrame) / fps) * 1e6).round();
    final int totalUs = cue.clipOffsetMs * 1000 + (deltaUs > 0 ? deltaUs : 0);
    return Duration(microseconds: totalUs > 0 ? totalUs : 0);
  }

  /// Triggers any frame-scheduled [AudioCueKind.oneShot] cues crossed between
  /// [prevFrame] and [currFrame].
  void fireFrameOneShots(
    AudioPlaybackState state, {
    required double prevFrame,
    required double currFrame,
    required bool didLoop,
    required double inPoint,
    required double outPoint,
  }) {
    final VectorAnimationAudioDelegate? d = _delegate;
    final CompiledAnimation? anim = _animation;
    if (!_assetsReady || d == null || anim == null || !state.isPlaying) return;
    final double absSpeed = state.speed.abs();
    if (absSpeed < 1e-4) return;
    for (final AudioCueData cue in anim.audioCues) {
      if ((cue.kind != AudioCueKind.oneShot && cue.kind != AudioCueKind.stop) ||
          cue.eventNameId != kNoResourceId) {
        continue;
      }
      final bool matches = cue.compositionIndex == state.compositionIndex &&
          (cue.animationIndex == kNoResourceId ||
              cue.animationIndex == state.animationIndex);
      if (!matches) continue;
      if (_didCrossFrame(
        cue.startFrame,
        prevFrame: prevFrame,
        currFrame: currFrame,
        didLoop: didLoop,
        inPoint: inPoint,
        outPoint: outPoint,
      )) {
        _dispatchEventCue(d, cue, absSpeed);
      }
    }
  }

  /// Triggers any event-bound [AudioCueKind.oneShot] or [AudioCueKind.stop]
  /// cues registered for [eventName].
  void fireEvent(
    String eventName, {
    required int compositionIndex,
    required double speed,
  }) {
    final VectorAnimationAudioDelegate? d = _delegate;
    if (!_assetsReady || d == null) return;
    final List<AudioCueData>? cues = _eventCuesByName[eventName];
    if (cues == null || cues.isEmpty) return;
    final double absSpeed = speed.abs();
    bool matchedComp = false;
    for (final AudioCueData cue in cues) {
      if (cue.compositionIndex == compositionIndex) {
        matchedComp = true;
        _dispatchEventCue(d, cue, absSpeed);
      }
    }
    if (!matchedComp) {
      // Fallback for nested artboard events bubbled up to the root controller.
      for (final AudioCueData cue in cues) {
        _dispatchEventCue(d, cue, absSpeed);
      }
    }
  }

  void _dispatchEventCue(
    VectorAnimationAudioDelegate d,
    AudioCueData cue,
    double absSpeed,
  ) {
    if (cue.kind == AudioCueKind.stop) {
      _stopAssetVoices(d, cue.assetId);
      return;
    }
    if (absSpeed < 1e-4) return;
    _playOneShot(d, cue, absSpeed);
  }

  void _playOneShot(
    VectorAnimationAudioDelegate d,
    AudioCueData cue,
    double absSpeed,
  ) {
    final Object? handle = d.play(
      cue.assetId,
      offset: Duration(milliseconds: cue.clipOffsetMs),
      volume: cue.volume,
      speed: absSpeed,
      loop: cue.loop,
    );
    if (handle == null) return;
    if (_oneShotHandles.length >= _kMaxTrackedOneShots) {
      _oneShotHandles.removeAt(0);
    }
    _oneShotHandles.add((assetId: cue.assetId, handle: handle));
  }

  void _stopAssetVoices(VectorAnimationAudioDelegate d, int assetId) {
    if (assetId == kNoResourceId) {
      _stopAllVoices();
      return;
    }
    final CompiledAnimation? anim = _animation;
    if (anim != null && _activeRangedHandles.isNotEmpty) {
      final List<int> removeKeys = <int>[];
      for (final MapEntry<int, Object> entry in _activeRangedHandles.entries) {
        if (entry.key < anim.audioCues.length &&
            anim.audioCues[entry.key].assetId == assetId) {
          d.stop(entry.value);
          removeKeys.add(entry.key);
        }
      }
      for (final int k in removeKeys) {
        _activeRangedHandles.remove(k);
      }
    }
    _oneShotHandles.removeWhere((({int assetId, Object handle}) entry) {
      if (entry.assetId != assetId) return false;
      d.stop(entry.handle);
      return true;
    });
  }

  /// Pauses or resumes all currently active audio voices.
  void setPaused(AudioPlaybackState state, {required bool paused}) {
    final VectorAnimationAudioDelegate? d = _delegate;
    if (!_assetsReady || d == null) return;
    for (final Object handle in _activeRangedHandles.values) {
      d.setPaused(handle, paused: paused);
    }
    for (final ({int assetId, Object handle}) entry in _oneShotHandles) {
      d.setPaused(entry.handle, paused: paused);
    }
    if (!paused && !state.usingStateMachine) {
      syncRangedCues(state);
    }
  }

  /// Updates playback speed for all currently active ranged voices.
  void setSpeed(double speed) {
    final VectorAnimationAudioDelegate? d = _delegate;
    if (!_assetsReady || d == null) return;
    final double absSpeed = speed.abs();
    for (final Object handle in _activeRangedHandles.values) {
      if (absSpeed < 1e-4) {
        d.setPaused(handle, paused: true);
      } else {
        d.setSpeed(handle, absSpeed);
      }
    }
  }

  /// Stops all active ranged and one-shot voices.
  void stopAll() => _stopAllVoices();

  void _stopAllRangedVoices() {
    final VectorAnimationAudioDelegate? d = _delegate;
    if (d != null) {
      for (final Object handle in _activeRangedHandles.values) {
        d.stop(handle);
      }
    }
    _activeRangedHandles.clear();
  }

  void _stopAllVoices() {
    _stopAllRangedVoices();
    final VectorAnimationAudioDelegate? d = _delegate;
    if (d != null) {
      for (final ({int assetId, Object handle}) entry in _oneShotHandles) {
        d.stop(entry.handle);
      }
    }
    _oneShotHandles.clear();
  }

  /// Returns `true` when [targetFrame] lies in the forward interval stepped
  /// from [prevFrame] to [currFrame] (accounting for loop wrap-around).
  static bool didCrossFrame(
    double targetFrame, {
    required double prevFrame,
    required double currFrame,
    required bool didLoop,
    required double inPoint,
    required double outPoint,
  }) =>
      _didCrossFrame(
        targetFrame,
        prevFrame: prevFrame,
        currFrame: currFrame,
        didLoop: didLoop,
        inPoint: inPoint,
        outPoint: outPoint,
      );

  static bool _didCrossFrame(
    double targetFrame, {
    required double prevFrame,
    required double currFrame,
    required bool didLoop,
    required double inPoint,
    required double outPoint,
  }) {
    if (!didLoop) {
      return currFrame >= prevFrame
          ? (targetFrame > prevFrame && targetFrame <= currFrame)
          : (targetFrame < prevFrame && targetFrame >= currFrame);
    }
    // Loop wrap: check tail of old cycle and head of new cycle.
    return (targetFrame > prevFrame && targetFrame <= outPoint) ||
        (targetFrame >= inPoint && targetFrame <= currFrame);
  }
}
