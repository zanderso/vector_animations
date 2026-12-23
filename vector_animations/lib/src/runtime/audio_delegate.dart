// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Pluggable audio playback delegate interface for VANIM animations.
///
/// `package:vector_animations` stays free of audio-plugin dependencies by
/// delegating decoding and mixing of embedded [AudioAssetData] blobs to a
/// user-supplied [VectorAnimationAudioDelegate] (for example backed by
/// `flutter_soloud`, `just_audio`, or `audioplayers`).
library;

import 'dart:async';

import 'package:vector_animations_codec/vector_animations_codec.dart';

/// Interface bridging VANIM audio assets and timed/event cues to an external
/// audio engine.
abstract interface class VectorAnimationAudioDelegate {
  /// Loads the [assets] declared by the currently attached [data].
  ///
  /// Asset indices passed to [play] correspond directly to indices in [assets].
  /// Implementations may resolve asset names via `data.stringAt(asset.nameId)`
  /// and skip or resolve externally-referenced assets (`asset.isExternal`).
  ///
  /// May complete synchronously or asynchronously; the controller waits for
  /// completion before scheduling ranged cues.
  FutureOr<void> loadAssets(
    List<AudioAssetData> assets,
    VectorAnimationData data,
  );

  /// Starts playback of the audio asset at [assetId].
  ///
  /// Returns an opaque playback handle used for subsequent [stop], [setPaused],
  /// [setVolume], [setSpeed], and [seek] calls, or `null` if playback could not
  /// be started (for example when muted or when an external asset is missing).
  Object? play(
    int assetId, {
    Duration offset = Duration.zero,
    double volume = 1.0,
    double speed = 1.0,
    bool loop = false,
  });

  /// Immediately stops and releases an active voice returned by [play].
  void stop(Object handle);

  /// Pauses or resumes an active voice returned by [play].
  void setPaused(Object handle, {required bool paused});

  /// Updates linear playback volume in `[0.0, 1.0]` for an active [handle].
  void setVolume(Object handle, double volume);

  /// Updates playback speed multiplier (`1.0` = normal) for an active [handle].
  void setSpeed(Object handle, double speed);

  /// Seeks an active voice [handle] to [position].
  void seek(Object handle, Duration position);

  /// Stops all active voices and releases buffers loaded by [loadAssets], while
  /// keeping the delegate reusable for subsequent animations.
  void unloadAssets();

  /// Permanently releases all engine resources owned by this delegate.
  void dispose();
}
