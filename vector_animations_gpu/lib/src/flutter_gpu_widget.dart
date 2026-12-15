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

  static final Paint _blitPaint = Paint()..filterQuality = FilterQuality.low;

  @override
  void paint(Canvas canvas, Size size) {
    if (renderer.isDisposed || size.isEmpty) return;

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

      final bool needsClip = dstSubRect.left < -0.5 ||
          dstSubRect.top < -0.5 ||
          dstSubRect.right > size.width + 0.5 ||
          dstSubRect.bottom > size.height + 0.5;
      if (needsClip) {
        canvas.save();
        canvas.clipRect(Offset.zero & size);
        canvas.drawImageRect(img, imgSrcRect, dstSubRect, _blitPaint);
        canvas.restore();
      } else {
        canvas.drawImageRect(img, imgSrcRect, dstSubRect, _blitPaint);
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
      oldDelegate.textDirection != textDirection;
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
    this.autoplay = true,
    this.loop = true,
    this.loopMode,
    this.speed = 1.0,
    this.sampleCount = 4,
    this.fixedFrame,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.placeholderBuilder,
    this.errorBuilder,
    this.onStateMachineReady,
    this.onRendererReady,
    this.onImageDecodeError,
    this.onStateMachineDecodeError,
    super.key,
  })  : assetName = null,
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
  /// The widget owns the decoded [FlutterGpuAnimation] and disposes it when
  /// unmounted or when [assetName] changes.
  const FlutterGpuAnimationWidget.asset(
    String this.assetName, {
    this.bundle,
    this.package,
    this.pipelines,
    this.autoplay = true,
    this.loop = true,
    this.loopMode,
    this.speed = 1.0,
    this.sampleCount = 4,
    this.fixedFrame,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.placeholderBuilder,
    this.errorBuilder,
    this.onStateMachineReady,
    this.onRendererReady,
    this.onImageDecodeError,
    this.onStateMachineDecodeError,
    super.key,
  })  : animation = null,
        bytes = null;

  /// Decodes and plays a compiled `.vgpu` animation from in-memory [bytes].
  ///
  /// The widget owns the decoded [FlutterGpuAnimation] and disposes it when
  /// unmounted or when [bytes] changes.
  const FlutterGpuAnimationWidget.memory(
    Uint8List this.bytes, {
    this.pipelines,
    this.autoplay = true,
    this.loop = true,
    this.loopMode,
    this.speed = 1.0,
    this.sampleCount = 4,
    this.fixedFrame,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.placeholderBuilder,
    this.errorBuilder,
    this.onStateMachineReady,
    this.onRendererReady,
    this.onImageDecodeError,
    this.onStateMachineDecodeError,
    super.key,
  })  : animation = null,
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

  /// Whether playback starts automatically.
  final bool autoplay;

  /// Whether playback loops continuously (used when [loopMode] is `null`).
  final bool loop;

  /// Playback loop mode (`oneShot`, `loop`, or `pingPong`). Overrides [loop].
  final AnimationLoopMode? loopMode;

  /// Playback speed multiplier.
  final double speed;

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

  @override
  State<FlutterGpuAnimationWidget> createState() =>
      _FlutterGpuAnimationWidgetState();
}

final class _FlutterGpuAnimationWidgetState
    extends State<FlutterGpuAnimationWidget>
    with SingleTickerProviderStateMixin {
  FlutterGpuAnimation? _ownedAnimation;
  FlutterGpuAnimation? _activeAnimation;
  FlutterGpuRenderer? _renderer;
  late final ValueNotifier<double> _frameNotifier;
  late final ValueNotifier<int> _repaintNotifier;
  Ticker? _ticker;
  Duration _lastElapsed = Duration.zero;
  int _pingPongDir = 1;
  int _loadGeneration = 0;
  Object? _error;
  StackTrace? _stackTrace;

  AnimationLoopMode get _effectiveLoopMode =>
      widget.loopMode ??
      (widget.loop ? AnimationLoopMode.loop : AnimationLoopMode.oneShot);

  @override
  void initState() {
    super.initState();
    _frameNotifier = ValueNotifier<double>(
      widget.fixedFrame ?? widget.animation?.inPoint ?? 0.0,
    );
    _repaintNotifier = ValueNotifier<int>(0);
    _initSource();
  }

  void _initSource() {
    _loadGeneration++;
    _error = null;
    _stackTrace = null;
    _pingPongDir = 1;

    if (widget.animation != null) {
      _attachAnimation(widget.animation!, owned: false);
    } else if (widget.bytes != null) {
      _loadFromBytes(widget.bytes!);
    } else if (widget.assetName != null) {
      _loadFromAsset(widget.assetName!);
    }
  }

  Future<void> _loadFromBytes(Uint8List bytes) async {
    final int gen = _loadGeneration;
    try {
      final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
        bytes,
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

  Future<void> _loadFromAsset(String assetName) async {
    final int gen = _loadGeneration;
    try {
      final String key = widget.package != null
          ? 'packages/${widget.package}/$assetName'
          : assetName;
      final AssetBundle effectiveBundle = widget.bundle ?? rootBundle;
      final ByteData bd = await effectiveBundle.load(key);
      final Uint8List raw = bd.buffer.asUint8List(
        bd.offsetInBytes,
        bd.lengthInBytes,
      );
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

  void _handleLoadError(Object error, StackTrace stackTrace) {
    _stopTicker();
    _renderer?.dispose();
    _renderer = null;
    _ownedAnimation?.dispose();
    _ownedAnimation = null;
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

  void _attachAnimation(FlutterGpuAnimation anim, {required bool owned}) {
    _renderer?.dispose();
    if (_ownedAnimation != null && !identical(_ownedAnimation, anim)) {
      _ownedAnimation!.dispose();
    }
    _ownedAnimation = owned ? anim : null;
    _activeAnimation = anim;
    _error = null;
    _stackTrace = null;
    final FlutterGpuRenderer renderer = FlutterGpuRenderer(
      anim,
      sampleCount: widget.sampleCount,
      onStateMachineDecodeError: widget.onStateMachineDecodeError,
    );
    _renderer = renderer;
    _frameNotifier.value = widget.fixedFrame ?? anim.inPoint;
    _pingPongDir = 1;
    _syncTicker();

    widget.onRendererReady?.call(renderer);
    final StateMachineRunner? sm = renderer.stateMachine;
    if (sm != null) {
      widget.onStateMachineReady?.call(sm, renderer.viewModelRuntime);
    }
  }

  void _syncTicker() {
    final bool shouldRun = _activeAnimation != null &&
        widget.fixedFrame == null &&
        widget.autoplay;
    if (shouldRun) {
      if (_ticker == null) {
        _lastElapsed = Duration.zero;
        _ticker = createTicker(_onTick)..start();
      } else if (!_ticker!.isActive) {
        _lastElapsed = Duration.zero;
        _ticker!.start();
      }
    } else {
      _stopTicker();
    }
  }

  void _stopTicker() {
    _ticker?.stop();
    _lastElapsed = Duration.zero;
  }

  bool _sourceChanged(FlutterGpuAnimationWidget oldWidget) =>
      oldWidget.animation != widget.animation ||
      oldWidget.assetName != widget.assetName ||
      oldWidget.package != widget.package ||
      oldWidget.bundle != widget.bundle ||
      !identical(oldWidget.bytes, widget.bytes) ||
      oldWidget.pipelines != widget.pipelines;

  @override
  void didUpdateWidget(covariant FlutterGpuAnimationWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_sourceChanged(oldWidget)) {
      _stopTicker();
      _renderer?.dispose();
      _renderer = null;
      _ownedAnimation?.dispose();
      _ownedAnimation = null;
      _activeAnimation = null;
      _initSource();
      return;
    }

    if (oldWidget.sampleCount != widget.sampleCount &&
        _activeAnimation != null) {
      _attachAnimation(
        _activeAnimation!,
        owned: identical(_ownedAnimation, _activeAnimation),
      );
      return;
    }

    if (widget.fixedFrame != null) {
      _frameNotifier.value = widget.fixedFrame!;
    }
    if (oldWidget.fixedFrame != widget.fixedFrame ||
        oldWidget.autoplay != widget.autoplay) {
      _syncTicker();
    }
  }

  void _onTick(Duration elapsed) {
    final FlutterGpuAnimation? anim = _activeAnimation;
    final FlutterGpuRenderer? renderer = _renderer;
    if (anim == null || renderer == null || renderer.isDisposed) return;

    final double dt = (elapsed - _lastElapsed).inMicroseconds /
        Duration.microsecondsPerSecond;
    _lastElapsed = elapsed;
    if (dt <= 0.0) return;

    final StateMachineRunner? sm = renderer.stateMachine;
    if (sm != null) {
      renderer.advanceStateMachine(dt * widget.speed);
      _repaintNotifier.value = _repaintNotifier.value + 1;
      return;
    }

    final double span = anim.outPoint - anim.inPoint;
    if (span <= 0.0) return;
    final AnimationLoopMode mode = _effectiveLoopMode;
    final double dir =
        mode == AnimationLoopMode.pingPong ? _pingPongDir.toDouble() : 1.0;
    double next = _frameNotifier.value + dt * anim.fps * widget.speed * dir;
    switch (mode) {
      case AnimationLoopMode.loop:
        if (next >= anim.outPoint) {
          next = anim.inPoint + ((next - anim.inPoint) % span);
        } else if (next < anim.inPoint) {
          next = anim.outPoint - ((anim.inPoint - next) % span);
        }
      case AnimationLoopMode.oneShot:
        next = next.clamp(anim.inPoint, anim.outPoint);
      case AnimationLoopMode.pingPong:
        int guard = 0;
        while ((next > anim.outPoint || next < anim.inPoint) && guard++ < 16) {
          if (next > anim.outPoint) {
            next = anim.outPoint - (next - anim.outPoint);
            _pingPongDir = -_pingPongDir;
          } else if (next < anim.inPoint) {
            next = anim.inPoint + (anim.inPoint - next);
            _pingPongDir = -_pingPongDir;
          }
        }
        next = next.clamp(anim.inPoint, anim.outPoint);
    }
    // Notify CustomPainter directly without triggering widget tree rebuilds!
    _frameNotifier.value = next;
  }

  @override
  void dispose() {
    _loadGeneration++;
    _ticker?.dispose();
    _renderer?.dispose();
    _renderer = null;
    _ownedAnimation?.dispose();
    _ownedAnimation = null;
    _activeAnimation = null;
    _frameNotifier.dispose();
    _repaintNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      if (widget.errorBuilder != null) {
        return widget.errorBuilder!(
          context,
          _error!,
          _stackTrace ?? StackTrace.empty,
        );
      }
      return SizedBox(width: widget.width, height: widget.height);
    }

    final FlutterGpuAnimation? anim = _activeAnimation;
    final FlutterGpuRenderer? renderer = _renderer;
    if (anim == null || renderer == null) {
      if (widget.placeholderBuilder != null) {
        return widget.placeholderBuilder!(context);
      }
      return SizedBox(width: widget.width, height: widget.height);
    }

    final double dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    final TextDirection? textDirection = Directionality.maybeOf(context);
    final Size targetSize = Size(
      widget.width ?? anim.size.width,
      widget.height ?? anim.size.height,
    );

    final Listenable? repaint = widget.fixedFrame == null
        ? Listenable.merge(<Listenable>[_frameNotifier, _repaintNotifier])
        : null;

    Widget child = RepaintBoundary(
      child: CustomPaint(
        painter: FlutterGpuAnimationPainter(
          renderer: renderer,
          frame: widget.fixedFrame ?? _frameNotifier.value,
          frameListenable: widget.fixedFrame == null ? _frameNotifier : null,
          devicePixelRatio: dpr,
          fit: widget.fit,
          alignment: widget.alignment,
          textDirection: textDirection,
          repaint: repaint,
        ),
        size: targetSize,
        isComplex: true,
        willChange: widget.fixedFrame == null && widget.autoplay,
      ),
    );

    if (widget.width != null || widget.height != null) {
      child = SizedBox(
        width: widget.width,
        height: widget.height,
        child: child,
      );
    }

    return child;
  }
}
