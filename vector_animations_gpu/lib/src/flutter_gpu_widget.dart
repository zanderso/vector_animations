// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Flutter [CustomPainter] and [Widget] for rendering `.vgpu` animations
/// via Flutter GPU (`package:flutter_gpu/gpu.dart`).
library;

import 'dart:developer' as dev;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:vector_animations/vector_animations.dart';

import 'flutter_gpu_animation.dart';
import 'gpu_shader_cache.dart';

typedef _GpuPoolKey = (
  AssetBundle bundle,
  String assetKey,
  FlutterGpuPipelineCache? pipelines,
);

final class _SharedGpuEntry {
  _SharedGpuEntry(this.animation, {required this.refCount});

  final FlutterGpuAnimation animation;
  int refCount;
}

final class _InFlightGpuLoad {
  _InFlightGpuLoad(this.future);

  final Future<FlutterGpuAnimation> future;
  int waiters = 1;
}

/// Ref-counted active cache of [FlutterGpuAnimation] instances keyed by
/// `(bundle, assetKey, pipelines)` so multiple identical
/// [FlutterGpuAnimationWidget.asset] widgets share GPU buffers and textures
/// while disposing them as soon as the last consumer unmounts.
final class _GpuAnimationPool {
  static final Map<Object, _SharedGpuEntry> _entries =
      <Object, _SharedGpuEntry>{};
  static final Map<Object, _InFlightGpuLoad> _inFlight =
      <Object, _InFlightGpuLoad>{};

  static Future<FlutterGpuAnimation> acquire(
    Object key,
    Future<FlutterGpuAnimation> Function() loadAnimation,
  ) async {
    final _SharedGpuEntry? existing = _entries[key];
    if (existing != null && !existing.animation.isDisposed) {
      existing.refCount++;
      return existing.animation;
    }
    final _InFlightGpuLoad? pending = _inFlight[key];
    if (pending != null) {
      pending.waiters++;
      return pending.future;
    }
    final Future<FlutterGpuAnimation> future = loadAnimation();
    final _InFlightGpuLoad load = _InFlightGpuLoad(future);
    _inFlight[key] = load;
    try {
      final FlutterGpuAnimation anim = await future;
      _entries[key] = _SharedGpuEntry(anim, refCount: load.waiters);
      return anim;
    } finally {
      if (identical(_inFlight[key], load)) {
        _inFlight.remove(key);
      }
    }
  }

  static void release(Object? key, FlutterGpuAnimation? anim) {
    if (anim == null) return;
    if (key != null) {
      final _SharedGpuEntry? entry = _entries[key];
      if (entry != null && identical(entry.animation, anim)) {
        entry.refCount--;
        if (entry.refCount <= 0) {
          _entries.remove(key);
          anim.dispose();
        }
        return;
      }
    }
    anim.dispose();
  }
}

/// Builder invoked when loading or decoding a `.vgpu` animation fails.
typedef FlutterGpuErrorBuilder = Widget Function(
  BuildContext context,
  Object error,
  StackTrace stackTrace,
);

/// Callback invoked once a [FlutterGpuRenderer] with an active
/// [StateMachineRunner] is ready.
typedef FlutterGpuStateMachineReadyCallback = void Function(
  StateMachineRunner stateMachine,
  ViewModelRuntime? viewModel,
);

/// Paints a single frame of a [FlutterGpuRenderer] onto a Flutter [Canvas].
final class FlutterGpuAnimationPainter extends CustomPainter {
  /// Creates a [FlutterGpuAnimationPainter].
  const FlutterGpuAnimationPainter({
    required this.renderer,
    required this.frame,
    this.frameListenable,
    this.devicePixelRatio = 1.0,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.textDirection,
    this.colorFilter,
    this.opacity = 1.0,
    Listenable? repaint,
  }) : super(repaint: repaint ?? frameListenable);

  /// Stateful GPU renderer.
  final FlutterGpuRenderer renderer;

  /// Current animation frame (used when [frameListenable] is null).
  final double frame;

  /// Optional live frame notifier avoiding widget-tree rebuilds on every tick.
  final ValueListenable<double>? frameListenable;

  /// Target pixel ratio for crisp Retina rendering.
  final double devicePixelRatio;

  /// How the animation's design bounds are inscribed into the widget box.
  final BoxFit fit;

  /// How the fitted animation is aligned within the widget box.
  final AlignmentGeometry alignment;

  /// Text direction used to resolve directional [alignment]s.
  final TextDirection? textDirection;

  /// Optional global [ColorFilter] applied when compositing the frame.
  final ColorFilter? colorFilter;

  /// Global opacity multiplier clamped to `[0.0, 1.0]`.
  final double opacity;

  static final Paint _blitPaint = Paint()..filterQuality = FilterQuality.low;

  static Paint _resolveBlitPaint(ColorFilter? colorFilter, double opacity) {
    if (colorFilter == null && opacity >= 1.0) return _blitPaint;
    return Paint()
      ..filterQuality = FilterQuality.low
      ..colorFilter = colorFilter
      ..color = Color.from(alpha: opacity, red: 1.0, green: 1.0, blue: 1.0);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final double clampedOpacity = opacity.clamp(0.0, 1.0);
    if (renderer.isDisposed || size.isEmpty || clampedOpacity <= 0.0) return;

    final Size animSize = renderer.animation.size;
    final double srcW = animSize.width > 0 ? animSize.width : size.width;
    final double srcH = animSize.height > 0 ? animSize.height : size.height;
    final Size safeAnimSize = Size(srcW, srcH);

    final FittedSizes fitted = applyBoxFit(fit, safeAnimSize, size);
    final Alignment resolvedAlign = alignment.resolve(textDirection);
    final Rect srcSubRect =
        resolvedAlign.inscribe(fitted.source, Offset.zero & safeAnimSize);
    final Rect dstSubRect =
        resolvedAlign.inscribe(fitted.destination, Offset.zero & size);

    final double scaleX = fitted.source.width > 0
        ? fitted.destination.width / fitted.source.width
        : 1.0;
    final double scaleY = fitted.source.height > 0
        ? fitted.destination.height / fitted.source.height
        : 1.0;
    final double desiredScale = math.max(scaleX, scaleY) * devicePixelRatio;
    final double maxSafeScale = math.min(4096.0 / srcW, 4096.0 / srcH);
    final double renderScale = math.min(
      math.max(desiredScale, 1.0 / math.max(srcW, srcH)),
      maxSafeScale,
    );

    final int pw = (srcW * renderScale).round().clamp(1, 4096);
    final int ph = (srcH * renderScale).round().clamp(1, 4096);

    final double curFrame = frameListenable?.value ?? frame;
    final ui.Image? img = renderer.renderFrame(curFrame, pw, ph);
    if (img == null) return;
    try {
      // Account for any 1px rounding padding inside renderFrame's internal contain viewport.
      final double imgW = img.width.toDouble();
      final double imgH = img.height.toDouble();
      final double internalScale = math.min(imgW / srcW, imgH / srcH);
      final double internalPadX = (imgW - srcW * internalScale) * 0.5;
      final double internalPadY = (imgH - srcH * internalScale) * 0.5;

      final Rect imgSrcRect = Rect.fromLTWH(
        internalPadX + srcSubRect.left * internalScale,
        internalPadY + srcSubRect.top * internalScale,
        srcSubRect.width * internalScale,
        srcSubRect.height * internalScale,
      );

      final Paint blitPaint = _resolveBlitPaint(colorFilter, clampedOpacity);
      final bool needsClip = dstSubRect.left < -0.5 ||
          dstSubRect.top < -0.5 ||
          dstSubRect.right > size.width + 0.5 ||
          dstSubRect.bottom > size.height + 0.5;
      if (needsClip) {
        canvas.save();
        canvas.clipRect(Offset.zero & size);
        canvas.drawImageRect(img, imgSrcRect, dstSubRect, blitPaint);
        canvas.restore();
      } else {
        canvas.drawImageRect(img, imgSrcRect, dstSubRect, blitPaint);
      }
    } finally {
      img.dispose();
    }
  }

  @override
  bool shouldRepaint(covariant FlutterGpuAnimationPainter oldDelegate) =>
      oldDelegate.renderer != renderer ||
      oldDelegate.frameListenable != frameListenable ||
      (frameListenable == null && oldDelegate.frame != frame) ||
      oldDelegate.devicePixelRatio != devicePixelRatio ||
      oldDelegate.fit != fit ||
      oldDelegate.alignment != alignment ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.colorFilter != colorFilter ||
      oldDelegate.opacity != opacity;
}

/// Interactive Flutter widget that plays a `.vgpu` animation using
/// GPU compute evaluation + hardware MSAA/stencil rendering.
final class FlutterGpuAnimationWidget extends StatefulWidget {
  /// Creates a [FlutterGpuAnimationWidget] from an already-loaded [animation].
  ///
  /// The caller retains ownership of [animation] (this widget will dispose its
  /// internal [FlutterGpuRenderer], not [animation]).
  const FlutterGpuAnimationWidget({
    required FlutterGpuAnimation this.animation,
    this.controller,
    this.autoplay = true,
    this.loop = true,
    this.loopMode,
    this.speed = 1.0,
    this.maxFps,
    this.sampleCount = 4,
    this.fixedFrame,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.colorFilter,
    this.opacity = 1.0,
    this.matchTextDirection = false,
    this.semanticsLabel,
    this.excludeFromSemantics = false,
    this.respectReducedMotion = true,
    this.onComplete,
    this.onLoop,
    this.placeholderBuilder,
    this.errorBuilder,
    this.onStateMachineReady,
    this.onRendererReady,
    this.onImageDecodeError,
    this.onStateMachineDecodeError,
    super.key,
  })  : assert(maxFps == null || maxFps > 0, 'maxFps must be positive'),
        assetName = null,
        bundle = null,
        package = null,
        bytes = null,
        pipelines = null;

  /// Loads and plays a compiled `.vgpu` animation from a Flutter asset bundle.
  ///
  /// Works both with pre-compiled `.vgpu` files and with raw `.svg`, `.json`,
  /// `.lottie`, `.tgs`, `.svga`, or `.riv` assets compiled at build time via
  /// `vector_animations_compiler` (`args: ['--output-format=flutter_gpu']`) in
  /// `pubspec.yaml`.
  ///
  /// Multiple [FlutterGpuAnimationWidget.asset] widgets loading the same
  /// `(bundle, assetName, package, pipelines)` share one ref-counted
  /// [FlutterGpuAnimation] and dispose it once the last consumer unmounts or
  /// switches sources.
  const FlutterGpuAnimationWidget.asset(
    String this.assetName, {
    this.bundle,
    this.package,
    this.pipelines,
    this.controller,
    this.autoplay = true,
    this.loop = true,
    this.loopMode,
    this.speed = 1.0,
    this.maxFps,
    this.sampleCount = 4,
    this.fixedFrame,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.colorFilter,
    this.opacity = 1.0,
    this.matchTextDirection = false,
    this.semanticsLabel,
    this.excludeFromSemantics = false,
    this.respectReducedMotion = true,
    this.onComplete,
    this.onLoop,
    this.placeholderBuilder,
    this.errorBuilder,
    this.onStateMachineReady,
    this.onRendererReady,
    this.onImageDecodeError,
    this.onStateMachineDecodeError,
    super.key,
  })  : assert(maxFps == null || maxFps > 0, 'maxFps must be positive'),
        animation = null,
        bytes = null;

  /// Decodes and plays a compiled `.vgpu` animation from in-memory [bytes].
  ///
  /// The widget owns the decoded [FlutterGpuAnimation] and disposes it when
  /// unmounted or when [bytes] changes.
  const FlutterGpuAnimationWidget.memory(
    Uint8List this.bytes, {
    this.pipelines,
    this.controller,
    this.autoplay = true,
    this.loop = true,
    this.loopMode,
    this.speed = 1.0,
    this.maxFps,
    this.sampleCount = 4,
    this.fixedFrame,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.colorFilter,
    this.opacity = 1.0,
    this.matchTextDirection = false,
    this.semanticsLabel,
    this.excludeFromSemantics = false,
    this.respectReducedMotion = true,
    this.onComplete,
    this.onLoop,
    this.placeholderBuilder,
    this.errorBuilder,
    this.onStateMachineReady,
    this.onRendererReady,
    this.onImageDecodeError,
    this.onStateMachineDecodeError,
    super.key,
  })  : assert(maxFps == null || maxFps > 0, 'maxFps must be positive'),
        animation = null,
        assetName = null,
        bundle = null,
        package = null;

  /// Pre-loaded GPU-resident `.vgpu` animation asset (when using default ctor).
  final FlutterGpuAnimation? animation;

  /// Asset path (when using [FlutterGpuAnimationWidget.asset]).
  final String? assetName;

  /// Optional asset bundle override for [FlutterGpuAnimationWidget.asset].
  final AssetBundle? bundle;

  /// Optional package prefix for [FlutterGpuAnimationWidget.asset].
  final String? package;

  /// Raw `.vgpu` bytes (when using [FlutterGpuAnimationWidget.memory]).
  final Uint8List? bytes;

  /// Optional shared pipeline cache override for `.asset`/`.memory` constructors.
  final FlutterGpuPipelineCache? pipelines;

  /// Optional external playback controller driving play/pause, speed, loop
  /// mode, and seeking. When omitted, standalone widget properties control
  /// playback.
  final VectorAnimationController? controller;

  /// Whether playback starts automatically (ignored when [controller] is set).
  final bool autoplay;

  /// Whether playback loops continuously (used when [loopMode] and [controller]
  /// are both `null`).
  final bool loop;

  /// Playback loop mode (`oneShot`, `loop`, or `pingPong`). Overrides [loop]
  /// (ignored when [controller] is set).
  final AnimationLoopMode? loopMode;

  /// Playback speed multiplier (ignored when [controller] is set).
  final double speed;

  /// Optional maximum GPU render rate in frames per second.
  ///
  /// When non-null, throttles ticker updates to at most [maxFps] frames/sec
  /// while preserving exact elapsed animation time.
  final double? maxFps;

  /// Hardware MSAA sample count (`4` or `1`).
  final int sampleCount;

  /// Optional pinned frame (disables ticker when non-null).
  final double? fixedFrame;

  /// Optional explicit layout width.
  final double? width;

  /// Optional explicit layout height.
  final double? height;

  /// How to inscribe the animation into the space allocated during layout.
  final BoxFit fit;

  /// How to align the animation within its bounds.
  final AlignmentGeometry alignment;

  /// Optional global [ColorFilter] applied when painting the animation.
  final ColorFilter? colorFilter;

  /// Global opacity multiplier clamped to `[0.0, 1.0]`.
  final double opacity;

  /// Whether to horizontally mirror the animation in [TextDirection.rtl]
  /// contexts.
  final bool matchTextDirection;

  /// Screen-reader description for accessibility semantics.
  final String? semanticsLabel;

  /// Whether to exclude this animation from the semantics tree.
  final bool excludeFromSemantics;

  /// Whether to pause playback when the ambient [MediaQuery] has
  /// `disableAnimations` enabled, resuming automatically when disabled.
  final bool respectReducedMotion;

  /// Invoked when playback finishes in [AnimationLoopMode.oneShot].
  final VoidCallback? onComplete;

  /// Invoked when playback wraps in [AnimationLoopMode.loop] or bounces at an
  /// edge in [AnimationLoopMode.pingPong].
  final VoidCallback? onLoop;

  /// Optional placeholder shown while `.asset()` or `.memory()` is decoding.
  final WidgetBuilder? placeholderBuilder;

  /// Optional error builder shown if loading or decoding fails.
  final FlutterGpuErrorBuilder? errorBuilder;

  /// Invoked when the renderer has an interactive [StateMachineRunner] ready.
  final FlutterGpuStateMachineReadyCallback? onStateMachineReady;

  /// Invoked whenever a [FlutterGpuRenderer] is created for this widget.
  final void Function(FlutterGpuRenderer renderer)? onRendererReady;

  /// Optional callback invoked when an embedded image inside `.vgpu` fails to decode.
  final VgpuImageDecodeErrorCallback? onImageDecodeError;

  /// Optional callback invoked when `stateMachineBytes` fails to decode.
  final VgpuStateMachineDecodeErrorCallback? onStateMachineDecodeError;

  /// Number of active entries currently retained in the shared
  /// [FlutterGpuAnimation] asset pool.
  @visibleForTesting
  static int get debugPoolEntryCount => _GpuAnimationPool._entries.length;

  @override
  State<FlutterGpuAnimationWidget> createState() =>
      _FlutterGpuAnimationWidgetState();
}

final class _FlutterGpuAnimationWidgetState
    extends State<FlutterGpuAnimationWidget>
    with SingleTickerProviderStateMixin {
  FlutterGpuAnimation? _ownedAnimation;
  Object? _ownedPoolKey;
  FlutterGpuAnimation? _activeAnimation;
  FlutterGpuRenderer? _renderer;
  late final ValueNotifier<double> _frameNotifier;
  late final ValueNotifier<int> _repaintNotifier;
  late final Listenable _mergedRepaint =
      Listenable.merge(<Listenable>[_frameNotifier, _repaintNotifier]);
  Ticker? _ticker;
  Duration _lastElapsed = Duration.zero;
  double _accumulatedDt = 0.0;
  int _pingPongDir = 1;
  int _loadGeneration = 0;
  bool _dependenciesReady = false;
  bool _disableAnimations = false;
  bool _lastControllerPlaying = false;
  double _lastControllerSpeed = 1.0;
  AnimationLoopMode _lastControllerLoopMode = AnimationLoopMode.loop;
  int _lastControllerResetSeq = 0;
  double _lastControllerFrame = 0.0;
  Object? _error;
  StackTrace? _stackTrace;

  AnimationLoopMode get _effectiveLoopMode =>
      widget.controller?.loopMode ??
      widget.loopMode ??
      (widget.loop ? AnimationLoopMode.loop : AnimationLoopMode.oneShot);

  double get _effectiveSpeed => widget.controller?.speed ?? widget.speed;

  bool get _effectivePlaying => widget.controller?.isPlaying ?? widget.autoplay;

  bool get _isReducedMotionPaused =>
      widget.respectReducedMotion && _disableAnimations;

  bool get _shouldRunTicker =>
      _activeAnimation != null &&
      widget.fixedFrame == null &&
      _effectivePlaying &&
      !_isReducedMotionPaused;

  @override
  void initState() {
    super.initState();
    _attachController(widget.controller);
    _frameNotifier = ValueNotifier<double>(_initialFrame(widget.animation));
    _repaintNotifier = ValueNotifier<int>(0);
    _initSource();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool disableAnimations =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final bool changed =
        !_dependenciesReady || disableAnimations != _disableAnimations;
    _dependenciesReady = true;
    _disableAnimations = disableAnimations;
    if (changed) {
      _syncTicker();
    }
  }

  void _attachController(VectorAnimationController? controller) {
    if (controller == null) return;
    _snapshotController(controller);
    controller.addListener(_onControllerChanged);
  }

  void _snapshotController(VectorAnimationController controller) {
    _lastControllerPlaying = controller.isPlaying;
    _lastControllerSpeed = controller.speed;
    _lastControllerLoopMode = controller.loopMode;
    _lastControllerResetSeq = controller.resetSequence;
    _lastControllerFrame = controller.currentFrame;
  }

  double _initialFrame(FlutterGpuAnimation? anim) {
    if (widget.fixedFrame != null) return widget.fixedFrame!;
    final VectorAnimationController? ctrl = widget.controller;
    if (anim == null) return ctrl?.currentFrame ?? 0.0;
    if (ctrl != null) {
      return ctrl.currentFrame.clamp(anim.inPoint, anim.outPoint);
    }
    return anim.inPoint;
  }

  void _onControllerChanged() {
    final VectorAnimationController? ctrl = widget.controller;
    if (ctrl == null) return;

    final bool playingChanged = ctrl.isPlaying != _lastControllerPlaying;
    final bool speedChanged = ctrl.speed != _lastControllerSpeed;
    final bool loopModeChanged = ctrl.loopMode != _lastControllerLoopMode;
    final bool resetChanged = ctrl.resetSequence != _lastControllerResetSeq;
    final bool frameChanged = ctrl.currentFrame != _lastControllerFrame;
    _snapshotController(ctrl);

    final FlutterGpuAnimation? anim = _activeAnimation;
    if (anim != null && widget.fixedFrame == null) {
      if (resetChanged) {
        _pingPongDir = 1;
        _frameNotifier.value = anim.inPoint;
      } else if (frameChanged ||
          (!playingChanged && !speedChanged && !loopModeChanged)) {
        _frameNotifier.value =
            ctrl.currentFrame.clamp(anim.inPoint, anim.outPoint);
      }
    }
    _syncTicker();
  }

  void _releaseOwnedAnimation() {
    final FlutterGpuAnimation? anim = _ownedAnimation;
    final Object? poolKey = _ownedPoolKey;
    _ownedAnimation = null;
    _ownedPoolKey = null;
    if (anim == null) return;
    if (poolKey != null) {
      _GpuAnimationPool.release(poolKey, anim);
    } else {
      anim.dispose();
    }
  }

  void _initSource() {
    _loadGeneration++;
    _error = null;
    _stackTrace = null;
    _pingPongDir = 1;

    final FlutterGpuAnimation? anim = widget.animation;
    final Uint8List? bytes = widget.bytes;
    final String? assetName = widget.assetName;
    if (anim != null) {
      _attachAnimation(anim, owned: false);
    } else if (bytes != null) {
      _loadMemory(bytes);
    } else if (assetName != null) {
      _loadAsset(assetName);
    }
  }

  Future<void> _loadMemory(Uint8List raw) async {
    final int gen = _loadGeneration;
    try {
      final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
        raw,
        pipelines: widget.pipelines,
        onImageDecodeError: widget.onImageDecodeError,
      );
      if (!mounted || gen != _loadGeneration) {
        anim.dispose();
        return;
      }
      setState(() {
        _attachAnimation(anim, owned: true);
      });
    } catch (error, stackTrace) {
      if (!mounted || gen != _loadGeneration) return;
      _handleLoadError(error, stackTrace);
    }
  }

  Future<void> _loadAsset(String assetName) async {
    final int gen = _loadGeneration;
    final String resolvedKey = widget.package != null
        ? 'packages/${widget.package}/$assetName'
        : assetName;
    final AssetBundle effectiveBundle = widget.bundle ?? rootBundle;
    final FlutterGpuPipelineCache? pipelines = widget.pipelines;
    final VgpuImageDecodeErrorCallback? onImageDecodeError =
        widget.onImageDecodeError;
    final _GpuPoolKey poolKey = (effectiveBundle, resolvedKey, pipelines);

    try {
      final FlutterGpuAnimation anim = await _GpuAnimationPool.acquire(
        poolKey,
        () async {
          final ByteData bd = await effectiveBundle.load(resolvedKey);
          final Uint8List raw =
              bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
          return FlutterGpuAnimation.fromBytes(
            raw,
            pipelines: pipelines,
            onImageDecodeError: onImageDecodeError,
          );
        },
      );
      if (!mounted || gen != _loadGeneration) {
        _GpuAnimationPool.release(poolKey, anim);
        return;
      }
      setState(() {
        _attachAnimation(anim, owned: true, poolKey: poolKey);
      });
    } catch (error, stackTrace) {
      if (!mounted || gen != _loadGeneration) return;
      _handleLoadError(error, stackTrace);
    }
  }

  void _handleLoadError(Object error, StackTrace stackTrace) {
    _stopTicker();
    _renderer?.dispose();
    _renderer = null;
    _releaseOwnedAnimation();
    _activeAnimation = null;
    if (widget.errorBuilder == null) {
      dev.log(
        'FlutterGpuAnimationWidget failed to load animation: $error',
        name: 'vector_animations_gpu',
        error: error,
        stackTrace: stackTrace,
      );
    }
    setState(() {
      _error = error;
      _stackTrace = stackTrace;
    });
  }

  void _attachAnimation(
    FlutterGpuAnimation anim, {
    required bool owned,
    Object? poolKey,
  }) {
    _renderer?.dispose();
    if (_ownedAnimation != null && !identical(_ownedAnimation, anim)) {
      _releaseOwnedAnimation();
    }
    _ownedAnimation = owned ? anim : null;
    _ownedPoolKey = owned ? poolKey : null;
    _activeAnimation = anim;
    _error = null;
    _stackTrace = null;
    final FlutterGpuRenderer renderer = FlutterGpuRenderer(
      anim,
      sampleCount: widget.sampleCount,
      onStateMachineDecodeError: widget.onStateMachineDecodeError,
    );
    _renderer = renderer;
    _frameNotifier.value = _initialFrame(anim);
    _pingPongDir = 1;
    _syncTicker();

    widget.onRendererReady?.call(renderer);
    final StateMachineRunner? sm = renderer.stateMachine;
    if (sm != null) {
      widget.onStateMachineReady?.call(sm, renderer.viewModelRuntime);
    }
  }

  void _syncTicker() {
    if (!_dependenciesReady) return;
    if (_shouldRunTicker) {
      if (_ticker == null) {
        _lastElapsed = Duration.zero;
        _accumulatedDt = 0.0;
        _ticker = createTicker(_onTick)..start();
      } else if (!_ticker!.isActive) {
        _lastElapsed = Duration.zero;
        _accumulatedDt = 0.0;
        _ticker!.start();
      }
    } else {
      _stopTicker();
    }
  }

  void _stopTicker() {
    _ticker?.stop();
    _lastElapsed = Duration.zero;
    _accumulatedDt = 0.0;
  }

  bool _sourceChanged(FlutterGpuAnimationWidget oldWidget) =>
      oldWidget.animation != widget.animation ||
      oldWidget.assetName != widget.assetName ||
      oldWidget.package != widget.package ||
      oldWidget.bundle != widget.bundle ||
      !identical(oldWidget.bytes, widget.bytes) ||
      oldWidget.pipelines != widget.pipelines;

  bool _playbackConfigChanged(FlutterGpuAnimationWidget oldWidget) =>
      oldWidget.controller != widget.controller ||
      oldWidget.fixedFrame != widget.fixedFrame ||
      oldWidget.autoplay != widget.autoplay ||
      oldWidget.loop != widget.loop ||
      oldWidget.loopMode != widget.loopMode ||
      oldWidget.speed != widget.speed ||
      oldWidget.respectReducedMotion != widget.respectReducedMotion ||
      oldWidget.maxFps != widget.maxFps;

  void _syncControllerChange(FlutterGpuAnimationWidget oldWidget) {
    if (oldWidget.controller == widget.controller) return;
    oldWidget.controller?.removeListener(_onControllerChanged);
    _attachController(widget.controller);
    final FlutterGpuAnimation? anim = _activeAnimation;
    if (widget.controller != null &&
        anim != null &&
        widget.fixedFrame == null) {
      _frameNotifier.value =
          widget.controller!.currentFrame.clamp(anim.inPoint, anim.outPoint);
    }
  }

  @override
  void didUpdateWidget(covariant FlutterGpuAnimationWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncControllerChange(oldWidget);
    if (_sourceChanged(oldWidget)) {
      _stopTicker();
      _renderer?.dispose();
      _renderer = null;
      _releaseOwnedAnimation();
      _activeAnimation = null;
      _initSource();
      return;
    }

    if (oldWidget.sampleCount != widget.sampleCount &&
        _activeAnimation != null) {
      _attachAnimation(
        _activeAnimation!,
        owned: identical(_ownedAnimation, _activeAnimation),
        poolKey: _ownedPoolKey,
      );
      return;
    }

    if (widget.fixedFrame != null) {
      _frameNotifier.value = widget.fixedFrame!;
    }
    if (_playbackConfigChanged(oldWidget)) {
      _syncTicker();
    }
  }

  void _onTick(Duration elapsed) {
    final FlutterGpuAnimation? anim = _activeAnimation;
    final FlutterGpuRenderer? renderer = _renderer;
    if (anim == null || renderer == null || renderer.isDisposed) return;

    final StateMachineRunner? sm = renderer.stateMachine;
    if (sm == null && anim.outPoint - anim.inPoint <= 0.0) {
      _stopTicker();
      return;
    }

    final double rawDt = (elapsed - _lastElapsed).inMicroseconds /
        Duration.microsecondsPerSecond;
    _lastElapsed = elapsed;
    if (rawDt <= 0.0) return;

    _accumulatedDt += rawDt;
    final double? maxFps = widget.maxFps;
    if (maxFps != null && _accumulatedDt + 1e-9 < 1.0 / maxFps) {
      return;
    }
    final double dt = _accumulatedDt;
    _accumulatedDt = 0.0;

    if (sm != null) {
      renderer.advanceStateMachine(dt * _effectiveSpeed);
      _repaintNotifier.value = _repaintNotifier.value + 1;
      return;
    }

    final ({double frame, bool didLoop, bool reachedEnd}) step =
        _stepTimelineFrame(anim, dt);
    // Notify CustomPainter directly without triggering widget tree rebuilds!
    _frameNotifier.value = step.frame;
    _handleStepEvents(didLoop: step.didLoop, reachedEnd: step.reachedEnd);
  }

  void _handleStepEvents({required bool didLoop, required bool reachedEnd}) {
    final VectorAnimationController? ctrl = widget.controller;
    if (reachedEnd) {
      _stopTicker();
      if (ctrl != null && ctrl.isPlaying) {
        ctrl.pause();
      }
      widget.onComplete?.call();
      if (mounted && ctrl != null && !ctrl.isLoaded) {
        ctrl.onComplete?.call();
      }
    } else if (didLoop) {
      widget.onLoop?.call();
      if (mounted && ctrl != null && !ctrl.isLoaded) {
        ctrl.onLoop?.call();
      }
    }
  }

  ({double frame, bool didLoop, bool reachedEnd}) _stepTimelineFrame(
    FlutterGpuAnimation anim,
    double dt,
  ) {
    final double span = anim.outPoint - anim.inPoint;
    final double speed = _effectiveSpeed;
    final double delta = dt * anim.fps * speed;
    double next = _frameNotifier.value + delta;
    switch (_effectiveLoopMode) {
      case AnimationLoopMode.loop:
        bool didLoop = false;
        if (next >= anim.outPoint) {
          next = anim.inPoint + ((next - anim.inPoint) % span);
          didLoop = true;
        } else if (next < anim.inPoint) {
          next = anim.outPoint - ((anim.inPoint - next) % span);
          didLoop = true;
        }
        return (frame: next, didLoop: didLoop, reachedEnd: false);
      case AnimationLoopMode.oneShot:
        next = next.clamp(anim.inPoint, anim.outPoint);
        final bool done =
            speed >= 0.0 ? next >= anim.outPoint : next <= anim.inPoint;
        return (frame: next, didLoop: false, reachedEnd: done);
      case AnimationLoopMode.pingPong:
        final (double bounced, int nextDir, bool didBounce) = _stepPingPong(
          _frameNotifier.value + delta * _pingPongDir,
          anim.inPoint,
          anim.outPoint,
          _pingPongDir,
        );
        _pingPongDir = nextDir;
        return (frame: bounced, didLoop: didBounce, reachedEnd: false);
    }
  }

  @override
  void dispose() {
    _loadGeneration++;
    widget.controller?.removeListener(_onControllerChanged);
    _ticker?.dispose();
    _renderer?.dispose();
    _renderer = null;
    _releaseOwnedAnimation();
    _activeAnimation = null;
    _frameNotifier.dispose();
    _repaintNotifier.dispose();
    super.dispose();
  }

  Widget _wrapSemantics(Widget child) {
    if (widget.excludeFromSemantics) return child;
    return Semantics(
      container: widget.semanticsLabel != null,
      image: true,
      label: widget.semanticsLabel,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      final Widget errorChild = widget.errorBuilder?.call(
            context,
            _error!,
            _stackTrace ?? StackTrace.empty,
          ) ??
          SizedBox(width: widget.width, height: widget.height);
      return _wrapSemantics(errorChild);
    }

    final FlutterGpuAnimation? anim = _activeAnimation;
    final FlutterGpuRenderer? renderer = _renderer;
    if (anim == null || renderer == null) {
      final Widget placeholder = widget.placeholderBuilder?.call(context) ??
          SizedBox(width: widget.width, height: widget.height);
      return _wrapSemantics(placeholder);
    }

    final double dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    final TextDirection? textDirection = Directionality.maybeOf(context);
    final Size targetSize = Size(
      widget.width ?? anim.size.width,
      widget.height ?? anim.size.height,
    );

    final Listenable? repaint =
        widget.fixedFrame == null ? _mergedRepaint : null;

    Widget child = CustomPaint(
      painter: FlutterGpuAnimationPainter(
        renderer: renderer,
        frame: widget.fixedFrame ?? _frameNotifier.value,
        frameListenable: widget.fixedFrame == null ? _frameNotifier : null,
        devicePixelRatio: dpr,
        fit: widget.fit,
        alignment: widget.alignment,
        textDirection: textDirection,
        colorFilter: widget.colorFilter,
        opacity: widget.opacity,
        repaint: repaint,
      ),
      size: targetSize,
      isComplex: true,
      willChange: _shouldRunTicker,
    );

    if (widget.matchTextDirection && textDirection == TextDirection.rtl) {
      child = Transform(
        alignment: Alignment.center,
        transform: Matrix4.diagonal3Values(-1.0, 1.0, 1.0),
        child: child,
      );
    }

    child = RepaintBoundary(child: child);

    if (widget.width != null || widget.height != null) {
      child = SizedBox(
        width: widget.width,
        height: widget.height,
        child: child,
      );
    }

    return _wrapSemantics(child);
  }
}

(double frame, int dir, bool bounced) _stepPingPong(
  double next,
  double inPoint,
  double outPoint,
  int dir,
) {
  double frame = next;
  int nextDir = dir;
  bool bounced = false;
  for (int guard = 0; guard < 16; guard++) {
    if (frame > outPoint) {
      frame = outPoint - (frame - outPoint);
    } else if (frame < inPoint) {
      frame = inPoint + (inPoint - frame);
    } else {
      break;
    }
    bounced = true;
    nextDir = -nextDir;
  }
  return (frame.clamp(inPoint, outPoint), nextDir, bounced);
}
