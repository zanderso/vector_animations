// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Main [VectorAnimation] Flutter widget for loading, decoding, controlling,
/// and displaying compiled VANIM animated vector graphics.
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';

import '../runtime/animation_renderer.dart';
import '../runtime/audio_delegate.dart';
import '../runtime/compiled_animation.dart';
import 'animation_loader.dart';
import 'vector_animation_controller.dart';

final class _SharedCompiledEntry {
  _SharedCompiledEntry(this.animation);

  final CompiledAnimation animation;
  int refCount = 0;
}

final class _InFlightEntry {
  _InFlightEntry({this.waiters = 1});

  late final Future<CompiledAnimation> future;
  int waiters;
}

/// Ref-counted active cache of [CompiledAnimation] instances keyed by
/// [AnimationBytesLoader.cacheKey] so multiple identical [VectorAnimation]
/// widgets share decoded `ui.Path`/`ui.Image`/`ui.Shader` assets while
/// releasing GPU resources immediately once the last consumer unmounts (or
/// retaining up to [maxCachedIdleEntries] idle animations under LRU eviction).
final class _CompiledAnimationPool {
  static int maxCachedIdleEntries = 0;

  static final Map<Object, _SharedCompiledEntry> _entries =
      <Object, _SharedCompiledEntry>{};
  static final Map<Object, _InFlightEntry> _inFlight =
      <Object, _InFlightEntry>{};
  static final Set<Object> _idleLru = <Object>{};

  static Future<CompiledAnimation> _startLoad(
    Object key,
    Future<Uint8List> Function() loadBytes, {
    required int initialWaiters,
  }) {
    final _InFlightEntry inFlight = _InFlightEntry(waiters: initialWaiters);
    _inFlight[key] = inFlight;
    inFlight.future = () async {
      try {
        final Uint8List bytes = await loadBytes();
        final CompiledAnimation compiled =
            await CompiledAnimation.fromBytes(bytes);
        final _SharedCompiledEntry entry = _SharedCompiledEntry(compiled)
          ..refCount = inFlight.waiters;
        _entries[key] = entry;
        if (entry.refCount == 0) {
          _idleLru
            ..remove(key)
            ..add(key);
          if (maxCachedIdleEntries > 0) {
            _evictIdleEntries();
          }
        }
        return compiled;
      } finally {
        if (identical(_inFlight[key], inFlight)) {
          _inFlight.remove(key);
        }
      }
    }();
    return inFlight.future;
  }

  static Future<CompiledAnimation> acquire(
    Object key,
    Future<Uint8List> Function() loadBytes,
  ) {
    final _SharedCompiledEntry? existing = _entries[key];
    if (existing != null && !existing.animation.isDisposed) {
      existing.refCount++;
      _idleLru.remove(key);
      return Future<CompiledAnimation>.value(existing.animation);
    }
    final _InFlightEntry? pending = _inFlight[key];
    if (pending != null) {
      pending.waiters++;
      return pending.future;
    }
    return _startLoad(key, loadBytes, initialWaiters: 1);
  }

  static Future<void> precache(
    Object key,
    Future<Uint8List> Function() loadBytes,
  ) async {
    final _SharedCompiledEntry? existing = _entries[key];
    if (existing != null && !existing.animation.isDisposed) {
      if (existing.refCount == 0) {
        _idleLru
          ..remove(key)
          ..add(key);
      }
      return;
    }
    final _InFlightEntry? pending = _inFlight[key];
    if (pending != null) {
      await pending.future;
      return;
    }
    await _startLoad(key, loadBytes, initialWaiters: 0);
  }

  static void release(Object? key, CompiledAnimation? anim) {
    if (anim == null) return;
    if (key != null) {
      final _SharedCompiledEntry? entry = _entries[key];
      if (entry != null && identical(entry.animation, anim)) {
        entry.refCount--;
        if (entry.refCount <= 0) {
          if (maxCachedIdleEntries > 0) {
            entry.refCount = 0;
            _idleLru
              ..remove(key)
              ..add(key);
            _evictIdleEntries();
          } else {
            _idleLru.remove(key);
            _entries.remove(key);
            anim.dispose();
          }
        }
        return;
      }
    }
    anim.dispose();
  }

  static void setMaxCachedIdleEntries(int maxEntries) {
    assert(maxEntries >= 0, 'maxCachedIdleEntries must be non-negative.');
    maxCachedIdleEntries = maxEntries;
    _evictIdleEntries();
  }

  static void _evictIdleEntries() {
    while (_idleLru.length > maxCachedIdleEntries) {
      final Object oldestKey = _idleLru.first;
      _idleLru.remove(oldestKey);
      final _SharedCompiledEntry? entry = _entries[oldestKey];
      if (entry != null && entry.refCount <= 0) {
        _entries.remove(oldestKey);
        entry.animation.dispose();
      }
    }
  }

  static void clearIdle() {
    if (_idleLru.isEmpty) return;
    final List<Object> keys = _idleLru.toList(growable: false);
    _idleLru.clear();
    for (final Object key in keys) {
      final _SharedCompiledEntry? entry = _entries[key];
      if (entry != null && entry.refCount <= 0) {
        _entries.remove(key);
        entry.animation.dispose();
      }
    }
  }
}

/// Builder invoked when loading or decoding a VANIM asset fails.
typedef VectorAnimationErrorBuilder = Widget Function(
  BuildContext context,
  Object error,
  StackTrace stackTrace,
);

/// Callback invoked once a [CompiledAnimation] finishes decoding.
typedef VectorAnimationLoadedCallback = void Function(
  CompiledAnimation animation,
  VectorAnimationController controller,
);

/// A Flutter widget that loads, decodes, controls, and renders a compiled
/// VANIM animated vector graphic.
///
/// Supports compiled Animated SVG (SMIL), SVGA 2.0, Lottie, and Rive assets
/// through a single unified renderer, complete with optional `ui.Picture`
/// static subtree caching, custom GLSL shaders, and interactive state-machine
/// pointer listeners.
///
/// Example:
/// ```dart
/// VectorAnimation(
///   loader: const AssetAnimationLoader('assets/hero.vanim'),
///   width: 240,
///   height: 240,
///   fit: BoxFit.contain,
/// )
/// ```
class VectorAnimation extends StatefulWidget {
  /// Creates a [VectorAnimation] widget driven by [loader].
  const VectorAnimation({
    super.key,
    required this.loader,
    this.controller,
    this.audioDelegate,
    this.animationName,
    this.stateMachineName,
    this.autoPlay = true,
    this.loopMode,
    this.speed = 1.0,
    this.maxFps,
    this.respectReducedMotion = true,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.clipBehavior = Clip.hardEdge,
    this.clipViewbox = true,
    this.colorFilter,
    this.opacity = 1.0,
    this.matchTextDirection = false,
    this.semanticsLabel,
    this.excludeFromSemantics = false,
    this.placeholderBuilder,
    this.errorBuilder,
    this.onLoaded,
    this.enableStaticSubtreeCaching = true,
    this.enablePointerListeners = true,
  }) : assert(
          maxFps == null || (maxFps > 0.0 && maxFps < double.infinity),
          'maxFps must be a positive finite number or null.',
        );

  /// Convenience constructor loading a compiled VANIM asset from the
  /// application's [AssetBundle].
  ///
  /// Works both with pre-compiled `.vanim` files and with raw `.svg`, `.json`,
  /// `.lottie`, `.tgs`, `.svga`, or `.riv` assets compiled at build time via
  /// `vector_animations_compiler` configured under `flutter: assets: transformers:`
  /// in `pubspec.yaml`.
  VectorAnimation.asset(
    String assetName, {
    super.key,
    String? package,
    AssetBundle? bundle,
    this.controller,
    this.audioDelegate,
    this.animationName,
    this.stateMachineName,
    this.autoPlay = true,
    this.loopMode,
    this.speed = 1.0,
    this.maxFps,
    this.respectReducedMotion = true,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.clipBehavior = Clip.hardEdge,
    this.clipViewbox = true,
    this.colorFilter,
    this.opacity = 1.0,
    this.matchTextDirection = false,
    this.semanticsLabel,
    this.excludeFromSemantics = false,
    this.placeholderBuilder,
    this.errorBuilder,
    this.onLoaded,
    this.enableStaticSubtreeCaching = true,
    this.enablePointerListeners = true,
  })  : assert(
          maxFps == null || (maxFps > 0.0 && maxFps < double.infinity),
          'maxFps must be a positive finite number or null.',
        ),
        loader = AssetAnimationLoader(
          assetName,
          packageName: package,
          assetBundle: bundle,
        );

  /// Convenience constructor loading a compiled `.vanim` animation from raw
  /// in-memory [bytes].
  VectorAnimation.memory(
    Uint8List bytes, {
    super.key,
    Object? cacheKey,
    this.controller,
    this.audioDelegate,
    this.animationName,
    this.stateMachineName,
    this.autoPlay = true,
    this.loopMode,
    this.speed = 1.0,
    this.maxFps,
    this.respectReducedMotion = true,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.clipBehavior = Clip.hardEdge,
    this.clipViewbox = true,
    this.colorFilter,
    this.opacity = 1.0,
    this.matchTextDirection = false,
    this.semanticsLabel,
    this.excludeFromSemantics = false,
    this.placeholderBuilder,
    this.errorBuilder,
    this.onLoaded,
    this.enableStaticSubtreeCaching = true,
    this.enablePointerListeners = true,
  })  : assert(
          maxFps == null || (maxFps > 0.0 && maxFps < double.infinity),
          'maxFps must be a positive finite number or null.',
        ),
        loader = MemoryAnimationLoader(bytes, key: cacheKey);

  /// Convenience constructor loading a compiled `.vanim` animation from a local
  /// filesystem [path] (platforms with `dart:io`).
  VectorAnimation.file(
    String path, {
    super.key,
    this.controller,
    this.audioDelegate,
    this.animationName,
    this.stateMachineName,
    this.autoPlay = true,
    this.loopMode,
    this.speed = 1.0,
    this.maxFps,
    this.respectReducedMotion = true,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.clipBehavior = Clip.hardEdge,
    this.clipViewbox = true,
    this.colorFilter,
    this.opacity = 1.0,
    this.matchTextDirection = false,
    this.semanticsLabel,
    this.excludeFromSemantics = false,
    this.placeholderBuilder,
    this.errorBuilder,
    this.onLoaded,
    this.enableStaticSubtreeCaching = true,
    this.enablePointerListeners = true,
  })  : assert(
          maxFps == null || (maxFps > 0.0 && maxFps < double.infinity),
          'maxFps must be a positive finite number or null.',
        ),
        loader = FileAnimationLoader.fromPath(path);

  /// Delegate that fetches raw VANIM binary bytes.
  final AnimationBytesLoader loader;

  /// Optional external controller for playback, seeking, and state machine
  /// inputs. If omitted, an internal controller is created and disposed
  /// automatically.
  final VectorAnimationController? controller;

  /// Optional audio playback delegate forwarded to the internal controller
  /// (ignored when an external [controller] is provided).
  final VectorAnimationAudioDelegate? audioDelegate;

  /// Optional named timeline clip to activate after loading.
  final String? animationName;

  /// Optional named interactive state machine to activate after loading.
  final String? stateMachineName;

  /// Whether playback starts automatically upon loading (ignored when an
  /// external [controller] is provided).
  final bool autoPlay;

  /// Optional loop mode override (ignored when an external [controller] is
  /// provided).
  final AnimationLoopMode? loopMode;

  /// Playback speed multiplier (ignored when an external [controller] is
  /// provided).
  final double speed;

  /// Optional maximum frames-per-second cap applied to the internal controller
  /// (ignored when an external [controller] is provided).
  final double? maxFps;

  /// Whether to pause ticker progression while [MediaQueryData.disableAnimations]
  /// is enabled in the enclosing [MediaQuery]. Defaults to `true`.
  final bool respectReducedMotion;

  /// Explicit layout width; defaults to the animation's intrinsic width if
  /// both [width] and [height] are omitted.
  final double? width;

  /// Explicit layout height; defaults to the animation's intrinsic height if
  /// both [width] and [height] are omitted.
  final double? height;

  /// How to inscribe the animation within its layout bounds.
  final BoxFit fit;

  /// How to align the animation within its layout bounds.
  final AlignmentGeometry alignment;

  /// Clipping behavior applied when fitting the animation into layout bounds.
  final Clip clipBehavior;

  /// Whether to clip drawing to the animation's declared logical viewbox.
  final bool clipViewbox;

  /// Optional global [ColorFilter] applied when painting the animation.
  final ColorFilter? colorFilter;

  /// Global opacity multiplier in `[0.0, 1.0]`.
  final double opacity;

  /// Whether to horizontally mirror the animation in [TextDirection.rtl]
  /// contexts.
  final bool matchTextDirection;

  /// Screen-reader description for accessibility semantics.
  final String? semanticsLabel;

  /// Whether to exclude this animation from the semantics tree.
  final bool excludeFromSemantics;

  /// Placeholder widget displayed while loading and decoding bytes.
  final WidgetBuilder? placeholderBuilder;

  /// Fallback widget displayed if loading or decoding throws an error.
  final VectorAnimationErrorBuilder? errorBuilder;

  /// Callback invoked after the animation finishes loading and attaches to its
  /// controller.
  final VectorAnimationLoadedCallback? onLoaded;

  /// Whether static subtrees tagged by the compiler are cached as `ui.Picture`s.
  final bool enableStaticSubtreeCaching;

  /// Whether pointer events are routed to interactive state machine listeners.
  final bool enablePointerListeners;

  /// Pre-loads, decodes, and caches a compiled VANIM asset (including images
  /// and embedded fonts) ahead of navigation or scrolling.
  ///
  /// The cached entry stays warm until consumed and released or flushed via
  /// [clearAnimationCache]. To retain idle animations automatically across
  /// unmount/remount cycles, also configure [setMaxCachedIdleAnimations].
  static Future<void> precacheAsset(
    String assetPath, {
    AssetBundle? bundle,
    String? package,
    BuildContext? context,
  }) {
    final AssetAnimationLoader loader = AssetAnimationLoader(
      assetPath,
      packageName: package,
      assetBundle: bundle,
    );
    final Object cacheKey = loader.cacheKey(context);
    return _CompiledAnimationPool.precache(
      cacheKey,
      () => loader.loadBytes(context),
    );
  }

  /// Maximum number of idle (unmounted) [CompiledAnimation] instances retained
  /// in the shared LRU cache pool (`0` by default).
  static int get maxCachedIdleAnimations =>
      _CompiledAnimationPool.maxCachedIdleEntries;

  /// Configures the maximum number of idle [CompiledAnimation] instances
  /// retained in the shared LRU pool after their last consumer unmounts.
  ///
  /// Defaults to `0` (immediate disposal on unmount). Lowering the limit
  /// immediately evicts and disposes the least-recently-used idle entries.
  static void setMaxCachedIdleAnimations(int maxEntries) {
    _CompiledAnimationPool.setMaxCachedIdleEntries(maxEntries);
  }

  /// Flushes and disposes all idle (unmounted) [CompiledAnimation] entries
  /// retained in the shared cache pool. Active mounted animations are untouched.
  static void clearAnimationCache() {
    _CompiledAnimationPool.clearIdle();
  }

  /// Number of active and idle entries currently retained in the shared
  /// [CompiledAnimation] cache pool.
  @visibleForTesting
  static int get debugPoolEntryCount => _CompiledAnimationPool._entries.length;

  /// Number of in-flight loads currently tracked by the shared
  /// [CompiledAnimation] cache pool.
  @visibleForTesting
  static int get debugPoolInFlightCount =>
      _CompiledAnimationPool._inFlight.length;

  @override
  State<VectorAnimation> createState() => _VectorAnimationState();
}

class _VectorAnimationState extends State<VectorAnimation>
    with SingleTickerProviderStateMixin {
  VectorAnimationController? _internalController;
  CompiledAnimation? _compiled;
  Object? _compiledCacheKey;
  AnimationRenderer? _renderer;
  Ticker? _ticker;
  Duration? _lastTick;
  double _pendingTickDt = 0.0;
  bool _platformDisableAnimations = false;
  Object? _error;
  StackTrace? _stackTrace;
  int _loadGeneration = 0;
  bool _isLoading = false;
  Object? _loadingCacheKey;
  bool _lastStateMachineActive = false;
  int _lastCompositionIndex = 0;
  bool _lastWillChange = false;

  VectorAnimationController get _controller =>
      widget.controller ?? _internalController!;

  bool get _reducedMotionActive =>
      widget.respectReducedMotion && _platformDisableAnimations;

  bool get _needsActiveTicker =>
      _compiled != null &&
      !_reducedMotionActive &&
      _controller.isPlaying &&
      (_controller.isStateMachineActive ||
          _controller.outPoint > _controller.inPoint + 1e-6);

  VectorAnimationController _createInternalController() =>
      VectorAnimationController(
        autoPlay: widget.autoPlay,
        speed: widget.speed,
        maxFps: widget.maxFps,
        loopMode: widget.loopMode,
        initialAnimationName: widget.animationName,
        initialStateMachineName: widget.stateMachineName,
        audioDelegate: widget.audioDelegate,
      );

  void _rebuildRenderer() {
    _renderer?.dispose();
    _renderer = AnimationRenderer(
      animation: _compiled!,
      evaluator: _controller.evaluator!,
      enableStaticSubtreeCaching: widget.enableStaticSubtreeCaching,
    );
  }

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) {
      _internalController = _createInternalController();
    }
    _controller.addListener(_onControllerChanged);
    _ticker = createTicker(_onTick);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _platformDisableAnimations =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _lastWillChange = _needsActiveTicker;
    _syncTicker();
    final Object cacheKey = widget.loader.cacheKey(context);
    if (_isLoading) {
      if (cacheKey != _loadingCacheKey) {
        unawaited(_load());
      }
      return;
    }
    final bool needsInitialLoad = _compiled == null && _error == null;
    final bool keyChanged = _compiled != null && cacheKey != _compiledCacheKey;
    if (needsInitialLoad || keyChanged) {
      unawaited(_load());
    }
  }

  @override
  void didUpdateWidget(covariant VectorAnimation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _replaceController(oldWidget);
    } else if (_internalController != null) {
      _syncInternalController(oldWidget);
    }
    if (oldWidget.respectReducedMotion != widget.respectReducedMotion) {
      _lastWillChange = _needsActiveTicker;
      _syncTicker();
    }
    if (oldWidget.loader != widget.loader) {
      unawaited(_load());
    }
    if (oldWidget.enableStaticSubtreeCaching !=
            widget.enableStaticSubtreeCaching &&
        _compiled != null &&
        _controller.evaluator != null) {
      _rebuildRenderer();
    }
  }

  void _replaceController(VectorAnimation oldWidget) {
    (oldWidget.controller ?? _internalController)
        ?.removeListener(_onControllerChanged);
    oldWidget.controller?.detach();
    if (widget.controller != null && _internalController != null) {
      _internalController!.dispose();
      _internalController = null;
    } else if (widget.controller == null && _internalController == null) {
      _internalController = _createInternalController();
    }
    _controller.addListener(_onControllerChanged);
    if (_compiled != null) {
      _controller.attach(_compiled!);
      _rebuildRenderer();
    }
    _lastStateMachineActive = _controller.isStateMachineActive;
    _lastCompositionIndex = _controller.activeCompositionIndex;
    _lastWillChange = _needsActiveTicker;
    _syncTicker();
  }

  void _syncInternalController(VectorAnimation oldWidget) {
    final VectorAnimationController ctrl = _internalController!;
    if (oldWidget.audioDelegate != widget.audioDelegate) {
      ctrl.audioDelegate = widget.audioDelegate;
    }
    if (oldWidget.speed != widget.speed) {
      ctrl.speed = widget.speed;
    }
    if (oldWidget.maxFps != widget.maxFps) {
      ctrl.maxFps = widget.maxFps;
    }
    if (oldWidget.autoPlay != widget.autoPlay) {
      widget.autoPlay ? ctrl.play() : ctrl.pause();
    }
    _syncInternalLoopAndSelection(ctrl, oldWidget);
  }

  void _syncInternalLoopAndSelection(
    VectorAnimationController ctrl,
    VectorAnimation oldWidget,
  ) {
    if (oldWidget.loopMode != widget.loopMode) {
      if (widget.loopMode != null) {
        ctrl.loopMode = widget.loopMode!;
      } else {
        ctrl.clearLoopModeOverride();
      }
    }
    if (oldWidget.stateMachineName != widget.stateMachineName) {
      if (widget.stateMachineName != null) {
        ctrl.activateStateMachine(widget.stateMachineName);
      } else {
        ctrl.deactivateStateMachine();
      }
    }
    if (oldWidget.animationName != widget.animationName &&
        widget.animationName != null) {
      ctrl.selectAnimationByName(widget.animationName!);
    }
  }

  @override
  void dispose() {
    _loadGeneration++;
    _isLoading = false;
    _loadingCacheKey = null;
    _ticker?.dispose();
    _controller.removeListener(_onControllerChanged);
    if (widget.controller != null) {
      widget.controller!.detach();
    }
    _internalController?.dispose();
    _renderer?.dispose();
    _renderer = null;
    _CompiledAnimationPool.release(_compiledCacheKey, _compiled);
    _compiled = null;
    _compiledCacheKey = null;
    super.dispose();
  }

  Future<void> _load() async {
    final int gen = ++_loadGeneration;
    final Object cacheKey = widget.loader.cacheKey(context);
    _isLoading = true;
    _loadingCacheKey = cacheKey;
    try {
      final CompiledAnimation compiled = await _CompiledAnimationPool.acquire(
        cacheKey,
        () => widget.loader.loadBytes(context),
      );
      if (!mounted || gen != _loadGeneration) {
        _CompiledAnimationPool.release(cacheKey, compiled);
        return;
      }
      _isLoading = false;
      _loadingCacheKey = null;
      _CompiledAnimationPool.release(_compiledCacheKey, _compiled);
      _compiled = compiled;
      _compiledCacheKey = cacheKey;
      _error = null;
      _stackTrace = null;
      _controller.attach(compiled);
      _rebuildRenderer();
      widget.onLoaded?.call(compiled, _controller);
      _lastStateMachineActive = _controller.isStateMachineActive;
      _lastCompositionIndex = _controller.activeCompositionIndex;
      _lastWillChange = _needsActiveTicker;
      _syncTicker();
      setState(() {});
    } catch (e, st) {
      if (!mounted || gen != _loadGeneration) return;
      _isLoading = false;
      _loadingCacheKey = null;
      _renderer?.dispose();
      _renderer = null;
      _controller.detach();
      _CompiledAnimationPool.release(_compiledCacheKey, _compiled);
      _compiled = null;
      _compiledCacheKey = null;
      _lastWillChange = false;
      _syncTicker();
      assert(() {
        if (widget.errorBuilder == null) {
          debugPrint(
            'VectorAnimation failed to load asset (${widget.loader}): $e',
          );
        }
        return true;
      }());
      setState(() {
        _error = e;
        _stackTrace = st;
      });
    }
  }

  void _onControllerChanged() {
    _syncTicker();
    final bool smActive = _controller.isStateMachineActive;
    final int compIdx = _controller.activeCompositionIndex;
    final bool willChange = _needsActiveTicker;
    if ((smActive != _lastStateMachineActive ||
            compIdx != _lastCompositionIndex ||
            willChange != _lastWillChange) &&
        mounted) {
      _lastStateMachineActive = smActive;
      _lastCompositionIndex = compIdx;
      _lastWillChange = willChange;
      setState(() {});
    }
  }

  void _syncTicker() {
    final Ticker? ticker = _ticker;
    if (ticker == null) return;
    if (_needsActiveTicker) {
      if (!ticker.isActive) {
        _lastTick = null;
        _pendingTickDt = 0.0;
        ticker.start();
      }
    } else if (ticker.isActive) {
      ticker.stop();
      _lastTick = null;
      _pendingTickDt = 0.0;
    }
  }

  void _onTick(Duration elapsed) {
    final double dt =
        _lastTick == null ? 0.0 : (elapsed - _lastTick!).inMicroseconds / 1e6;
    _lastTick = elapsed;
    if (dt <= 0.0) return;
    final double? maxFps = _controller.maxFps;
    if (maxFps == null) {
      final double step = _pendingTickDt + dt;
      _pendingTickDt = 0.0;
      _controller.advance(step);
      return;
    }
    _pendingTickDt += dt;
    final double minInterval = 1.0 / maxFps;
    if (_pendingTickDt + 1e-6 >= minInterval) {
      final double step = _pendingTickDt;
      _pendingTickDt = 0.0;
      _controller.advance(step);
    }
  }

  bool _hasAnyPointerListeners() {
    if (_compiled == null || !_controller.isStateMachineActive) return false;
    final StateMachineData? sm = _controller.evaluator?.stateMachine?.machine;
    if (sm == null) return false;
    return sm.listeners.isNotEmpty ||
        _compiled!.data.nestedStateMachines.isNotEmpty ||
        _compiled!.data.vmListenerActions.isNotEmpty ||
        _compiled!.data.artboardLists.isNotEmpty;
  }

  void _dispatchPointer(PointerListenerEvent event, Offset localPos) {
    if (!widget.enablePointerListeners ||
        !_controller.isStateMachineActive ||
        _renderer == null ||
        _compiled == null) {
      return;
    }
    if (!_hasAnyPointerListeners()) return;
    _controller.dispatchPointerEvent(event, localPos, _renderer!);
  }

  Widget _buildSizedAnimation(Widget fitted, ui.Size intrinsic) {
    double? w = widget.width;
    double? h = widget.height;
    if (w == null && h == null) {
      return LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final ui.Size resolved =
              _resolveConstrainedSize(constraints, intrinsic);
          return SizedBox(
            width: resolved.width,
            height: resolved.height,
            child: fitted,
          );
        },
      );
    }
    if (w != null && h == null && intrinsic.width > 0) {
      h = w * intrinsic.height / intrinsic.width;
    } else if (h != null && w == null && intrinsic.height > 0) {
      w = h * intrinsic.width / intrinsic.height;
    }
    return SizedBox(width: w, height: h, child: fitted);
  }

  @override
  Widget build(BuildContext context) {
    Widget child;
    if (_compiled != null && _renderer != null) {
      ui.Size intrinsic = _compiled!.size;
      final List<CompositionData> comps = _compiled!.data.compositions;
      if (comps.isNotEmpty) {
        final CompositionData comp = comps[
            _controller.activeCompositionIndex.clamp(0, comps.length - 1)];
        intrinsic = ui.Size(comp.width, comp.height);
      }

      Widget painted = CustomPaint(
        size: intrinsic,
        isComplex: true,
        willChange: _needsActiveTicker,
        painter: _VectorAnimationPainter(
          renderer: _renderer!,
          controller: _controller,
          colorFilter: widget.colorFilter,
          opacity: widget.opacity,
          clipViewbox: widget.clipViewbox,
          enablePointerListeners: widget.enablePointerListeners,
        ),
      );

      if (widget.enablePointerListeners && _hasAnyPointerListeners()) {
        painted = MouseRegion(
          opaque: false,
          hitTestBehavior: HitTestBehavior.translucent,
          onEnter: (PointerEnterEvent e) => _dispatchPointer(
              PointerListenerEvent.pointerEnter, e.localPosition),
          onExit: (PointerExitEvent e) => _dispatchPointer(
              PointerListenerEvent.pointerExit, e.localPosition),
          onHover: (PointerHoverEvent e) => _dispatchPointer(
              PointerListenerEvent.pointerMove, e.localPosition),
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (PointerDownEvent e) => _dispatchPointer(
                PointerListenerEvent.pointerDown, e.localPosition),
            onPointerMove: (PointerMoveEvent e) => _dispatchPointer(
                PointerListenerEvent.pointerMove, e.localPosition),
            onPointerUp: (PointerUpEvent e) => _dispatchPointer(
                PointerListenerEvent.pointerUp, e.localPosition),
            onPointerCancel: (PointerCancelEvent e) => _dispatchPointer(
                PointerListenerEvent.pointerExit, e.localPosition),
            child: painted,
          ),
        );
      }

      if (widget.matchTextDirection &&
          Directionality.maybeOf(context) == TextDirection.rtl) {
        painted = Transform(
          alignment: Alignment.center,
          transform: Matrix4.diagonal3Values(-1.0, 1.0, 1.0),
          child: painted,
        );
      }

      final Widget fitted = FittedBox(
        fit: widget.fit,
        alignment: widget.alignment,
        clipBehavior: widget.clipBehavior,
        child: SizedBox.fromSize(size: intrinsic, child: painted),
      );

      child = RepaintBoundary(child: _buildSizedAnimation(fitted, intrinsic));
    } else if (_error != null && widget.errorBuilder != null) {
      child = widget.errorBuilder!(
        context,
        _error!,
        _stackTrace ?? StackTrace.empty,
      );
    } else {
      child = widget.placeholderBuilder?.call(context) ??
          SizedBox(width: widget.width, height: widget.height);
    }

    if (!widget.excludeFromSemantics) {
      child = Semantics(
        container: widget.semanticsLabel != null,
        image: true,
        label: widget.semanticsLabel,
        child: child,
      );
    }

    return child;
  }
}

ui.Size _resolveConstrainedSize(
  BoxConstraints constraints,
  ui.Size intrinsic,
) {
  if (constraints.hasBoundedWidth &&
      !constraints.hasBoundedHeight &&
      intrinsic.width > 0) {
    final double w = _clampAxisToConstraint(
      intrinsic.width,
      constraints.minWidth,
      constraints.maxWidth,
      constraints.hasTightWidth,
    );
    return ui.Size(w, w * intrinsic.height / intrinsic.width);
  }
  if (constraints.hasBoundedHeight &&
      !constraints.hasBoundedWidth &&
      intrinsic.height > 0) {
    final double h = _clampAxisToConstraint(
      intrinsic.height,
      constraints.minHeight,
      constraints.maxHeight,
      constraints.hasTightHeight,
    );
    return ui.Size(h * intrinsic.width / intrinsic.height, h);
  }
  return intrinsic;
}

double _clampAxisToConstraint(
  double value,
  double min,
  double max,
  bool isTight,
) {
  if (isTight || value > max) return max;
  if (value < min) return min;
  return value;
}

final class _VectorAnimationPainter extends CustomPainter {
  _VectorAnimationPainter({
    required this.renderer,
    required this.controller,
    required this.colorFilter,
    required this.opacity,
    required this.clipViewbox,
    required this.enablePointerListeners,
  }) : super(repaint: controller);

  final AnimationRenderer renderer;
  final VectorAnimationController controller;
  final ColorFilter? colorFilter;
  final double opacity;
  final bool clipViewbox;
  final bool enablePointerListeners;

  @override
  bool? hitTest(Offset position) {
    if (!enablePointerListeners || !controller.isStateMachineActive) {
      return false;
    }
    final StateMachineData? sm = controller.evaluator?.stateMachine?.machine;
    if (sm == null) return false;
    return renderer.hitTestAllListenerNodes(position, sm).isNotEmpty;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final CompiledAnimation? anim = controller.animation;
    if (anim == null || anim.isDisposed) return;
    final int compIdx = controller.activeCompositionIndex.clamp(
      0,
      anim.data.compositions.isEmpty ? 0 : anim.data.compositions.length - 1,
    );
    renderer.paint(
      canvas,
      compositionIndex: compIdx,
      currentFrame: controller.currentFrame,
      clipOutPoint: controller.outPoint,
      globalColorFilter: colorFilter,
      globalOpacity: opacity,
      clipViewbox: clipViewbox,
      imageOverrides: controller.imageOverrides,
      hiddenNodeNames: controller.hiddenNodeNames,
      colorOverrides: controller.colorOverrides,
    );
  }

  @override
  bool shouldRepaint(covariant _VectorAnimationPainter oldDelegate) =>
      oldDelegate.renderer != renderer ||
      oldDelegate.colorFilter != colorFilter ||
      oldDelegate.opacity != opacity ||
      oldDelegate.clipViewbox != clipViewbox ||
      oldDelegate.enablePointerListeners != enablePointerListeners;
}
