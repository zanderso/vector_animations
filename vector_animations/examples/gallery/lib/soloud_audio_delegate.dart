// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// `package:flutter_soloud` implementation of [VectorAnimationAudioDelegate]
/// used by the gallery app to play embedded VANIM audio clips.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_soloud/flutter_soloud.dart';
import 'package:vector_animations/vector_animations.dart';

/// Opaque [Object] handle wrapping `flutter_soloud`'s [SoundHandle] extension
/// type.
final class _SoLoudVoice {
  _SoLoudVoice(this.handle, this.baseVolume);

  final SoundHandle handle;
  double baseVolume;
}

/// Plays VANIM [AudioAssetData] clips through `package:flutter_soloud`.
///
/// Initialization is lazy and fault-tolerant: when native audio libraries or
/// output devices are unavailable (for example in headless `flutter test`),
/// playback calls become safe no-ops without throwing.
final class SoLoudAudioDelegate extends ChangeNotifier
    implements VectorAnimationAudioDelegate {
  /// Creates a [SoLoudAudioDelegate].
  SoLoudAudioDelegate({bool muted = false}) : _muted = muted;

  bool _muted;
  bool _engineUnavailable = false;
  bool _disposed = false;
  Future<bool>? _initFuture;
  int _loadGeneration = 0;
  List<AudioSource?> _sources = const <AudioSource?>[];
  final Set<_SoLoudVoice> _activeVoices = <_SoLoudVoice>{};
  _SoLoudVoice? _previewVoice;

  /// Whether playback output is currently muted.
  bool get isMuted => _muted;

  /// Whether the native SoLoud audio engine is available on this host.
  bool get isEngineAvailable => !_engineUnavailable;

  /// Toggles mute state and updates all currently active voices immediately.
  set muted(bool value) {
    if (_muted == value) return;
    _muted = value;
    _applyMuteToActiveVoices();
    notifyListeners();
  }

  Future<bool> _ensureInitialized() async {
    if (_disposed || _engineUnavailable) return false;
    final SoLoud soloud = SoLoud.instance;
    if (soloud.isInitialized) return true;
    final Future<bool>? pending = _initFuture;
    if (pending != null) return pending;
    final Future<bool> initOp = _runInit(soloud);
    _initFuture = initOp;
    return initOp;
  }

  Future<bool> _runInit(SoLoud soloud) async {
    try {
      await soloud.init();
      return soloud.isInitialized;
    } on Object {
      _engineUnavailable = true;
      return false;
    } finally {
      _initFuture = null;
    }
  }

  @override
  Future<void> loadAssets(
    List<AudioAssetData> assets,
    VectorAnimationData data,
  ) async {
    _disposeLoadedSources();
    final int gen = ++_loadGeneration;
    if (assets.isEmpty) return;
    final bool ready = await _ensureInitialized();
    if (!ready || _disposed || gen != _loadGeneration) return;

    final SoLoud soloud = SoLoud.instance;
    final List<AudioSource?> loaded = List<AudioSource?>.filled(
      assets.length,
      null,
    );
    for (int i = 0; i < assets.length; i++) {
      if (_disposed || gen != _loadGeneration) {
        _disposeSourceList(loaded);
        return;
      }
      loaded[i] = await _loadSingleAsset(soloud, gen, i, assets[i], data);
    }
    if (_disposed || gen != _loadGeneration) {
      _disposeSourceList(loaded);
      return;
    }
    _sources = loaded;
    notifyListeners();
  }

  Future<AudioSource?> _loadSingleAsset(
    SoLoud soloud,
    int gen,
    int index,
    AudioAssetData asset,
    VectorAnimationData data,
  ) async {
    if (asset.isExternal) return null;
    final Uint8List? rawBytes = asset.bytes;
    if (rawBytes == null || rawBytes.isEmpty) return null;
    final String rawName = data.stringAt(asset.nameId) ?? 'clip_$index';
    final String safeName = rawName.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final String virtualPath =
        'vanim_${gen}_${index}_$safeName.${asset.format.extension}';
    try {
      return await soloud.loadMem(virtualPath, rawBytes);
    } on Object {
      return null;
    }
  }

  @override
  Object? play(
    int assetId, {
    Duration offset = Duration.zero,
    double volume = 1.0,
    double speed = 1.0,
    bool loop = false,
  }) {
    if (_disposed || _engineUnavailable) return null;
    if (assetId < 0 || assetId >= _sources.length) return null;
    final AudioSource? source = _sources[assetId];
    final SoLoud soloud = SoLoud.instance;
    if (source == null || !soloud.isInitialized) return null;
    final double clampedVol = volume.clamp(0.0, 1.0);
    final double effectiveVol = _muted ? 0.0 : clampedVol;
    try {
      final SoundHandle handle = soloud.play(
        source,
        volume: effectiveVol,
        looping: loop,
      );
      final _SoLoudVoice voice = _SoLoudVoice(handle, clampedVol);
      _activeVoices.add(voice);
      if ((speed - 1.0).abs() > 1e-3 && speed > 0.0) {
        soloud.setRelativePlaySpeed(handle, speed);
      }
      if (offset > Duration.zero) {
        unawaited(_safeSeek(soloud, handle, offset));
      }
      return voice;
    } on Object {
      return null;
    }
  }

  /// Auditions a single embedded clip at [assetId], replacing any previous
  /// preview voice.
  Object? previewAsset(int assetId) {
    final _SoLoudVoice? prev = _previewVoice;
    if (prev != null) {
      stop(prev);
      _previewVoice = null;
    }
    final Object? next = play(assetId);
    if (next is _SoLoudVoice) {
      _previewVoice = next;
    }
    return next;
  }

  @override
  void stop(Object handle) {
    if (handle is! _SoLoudVoice) return;
    _activeVoices.remove(handle);
    if (identical(_previewVoice, handle)) _previewVoice = null;
    final SoLoud soloud = SoLoud.instance;
    if (!soloud.isInitialized) return;
    unawaited(_safeStop(soloud, handle.handle));
  }

  @override
  void setPaused(Object handle, {required bool paused}) {
    if (handle is! _SoLoudVoice) return;
    final SoLoud soloud = SoLoud.instance;
    if (!soloud.isInitialized) return;
    try {
      soloud.setPause(handle.handle, paused);
    } on Object {
      _activeVoices.remove(handle);
    }
  }

  @override
  void setVolume(Object handle, double volume) {
    if (handle is! _SoLoudVoice) return;
    final double clamped = volume.clamp(0.0, 1.0);
    handle.baseVolume = clamped;
    final SoLoud soloud = SoLoud.instance;
    if (!soloud.isInitialized) return;
    try {
      soloud.setVolume(handle.handle, _muted ? 0.0 : clamped);
    } on Object {
      _activeVoices.remove(handle);
    }
  }

  @override
  void setSpeed(Object handle, double speed) {
    if (handle is! _SoLoudVoice || speed <= 0.0) return;
    final SoLoud soloud = SoLoud.instance;
    if (!soloud.isInitialized) return;
    try {
      soloud.setRelativePlaySpeed(handle.handle, speed);
    } on Object {
      _activeVoices.remove(handle);
    }
  }

  @override
  void seek(Object handle, Duration position) {
    if (handle is! _SoLoudVoice) return;
    final SoLoud soloud = SoLoud.instance;
    if (!soloud.isInitialized) return;
    unawaited(_safeSeek(soloud, handle.handle, position));
  }

  @override
  void unloadAssets() {
    _loadGeneration++;
    _disposeLoadedSources();
  }

  @override
  void dispose() {
    _disposed = true;
    unloadAssets();
    super.dispose();
  }

  void _applyMuteToActiveVoices() {
    final SoLoud soloud = SoLoud.instance;
    if (!soloud.isInitialized) return;
    final List<_SoLoudVoice> stale = <_SoLoudVoice>[];
    for (final _SoLoudVoice voice in _activeVoices) {
      try {
        soloud.setVolume(voice.handle, _muted ? 0.0 : voice.baseVolume);
      } on Object {
        stale.add(voice);
      }
    }
    _activeVoices.removeAll(stale);
  }

  void _disposeLoadedSources() {
    final SoLoud soloud = SoLoud.instance;
    if (soloud.isInitialized) {
      for (final _SoLoudVoice v in _activeVoices.toList()) {
        unawaited(_safeStop(soloud, v.handle));
      }
    }
    _activeVoices.clear();
    _previewVoice = null;
    final List<AudioSource?> prev = _sources;
    _sources = const <AudioSource?>[];
    _disposeSourceList(prev);
  }

  static void _disposeSourceList(List<AudioSource?> list) {
    final SoLoud soloud = SoLoud.instance;
    if (!soloud.isInitialized) return;
    for (final AudioSource? src in list) {
      if (src != null) {
        unawaited(_safeDisposeSource(soloud, src));
      }
    }
  }

  static Future<void> _safeStop(SoLoud soloud, SoundHandle handle) async {
    try {
      await soloud.stop(handle);
    } on Object {
      // Voice may already have completed naturally.
    }
  }

  static Future<void> _safeSeek(
    SoLoud soloud,
    SoundHandle handle,
    Duration pos,
  ) async {
    try {
      await soloud.seek(handle, pos);
    } on Object {
      // Ignore if voice already stopped.
    }
  }

  static Future<void> _safeDisposeSource(
    SoLoud soloud,
    AudioSource source,
  ) async {
    try {
      await soloud.disposeSource(source);
    } on Object {
      // Ignore if engine already deinitialized.
    }
  }
}
