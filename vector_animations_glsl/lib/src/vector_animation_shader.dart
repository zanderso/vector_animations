// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Flutter widget and [CustomPainter] for rendering vector animations compiled
/// to custom GLSL fragment shaders via `GlslShaderBackend`.
///
/// Consumes a standard Flutter `ui.FragmentProgram` (compiled ahead of time by
/// `impellerc` from a `.frag` asset declared under `flutter: shaders:` in
/// `pubspec.yaml`) and renders the entire animation in a single
/// `canvas.drawRect` call with four float uniforms (`uSize.xy`, `uFrame`,
/// `uDpr`).
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'package:vector_animations/vector_animations.dart';

final class _FrameRepaintNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}

/// Paints a single frame of a GLSL-compiled vector animation using Flutter's
/// `ui.FragmentProgram` / `ui.FragmentShader` API.
///
/// If [shader] is provided, the caller owns its lifecycle. Otherwise, the
/// painter lazily creates and caches a single [ui.FragmentShader] instance
/// across [paint] calls; call [dispose] when the painter is no longer needed
/// to deterministically release the native shader handle.
final class VectorAnimationShaderPainter extends CustomPainter {
  /// Creates a [VectorAnimationShaderPainter].
  ///
  /// Supply either a static [frame] or a dynamic [frameProvider] (typically
  /// paired with a [repaint] listenable so animation ticks repaint the
  /// [CustomPaint] directly without rebuilding the widget tree).
  VectorAnimationShaderPainter({
    required this.program,
    double frame = 0.0,
    this.frameProvider,
    this.repaint,
    this.shader,
    this.devicePixelRatio = 1.0,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.designSize,
    this.textDirection,
    this.colorFilter,
    this.opacity = 1.0,
  })  : _frame = frame,
        super(repaint: repaint);

  /// Loaded Flutter fragment shader program.
  final ui.FragmentProgram program;

  final double _frame;

  /// Optional callback that computes the current animation frame on demand at
  /// paint time (in `[inPoint, outPoint]`).
  ///
  /// When non-null, [frame] evaluates this callback so animation ticks driven
  /// via [repaint] paint updated frames without rebuilding the widget tree.
  final double Function()? frameProvider;

  /// Optional [Listenable] forwarded to [CustomPainter] so animation ticks
  /// schedule repaints directly on the render object without widget rebuilds.
  final Listenable? repaint;

  /// Current animation frame (in `[inPoint, outPoint]`).
  ///
  /// Evaluates [frameProvider] if supplied; otherwise returns the static frame
  /// passed to the constructor.
  double get frame => frameProvider?.call() ?? _frame;

  /// Optional pre-allocated [ui.FragmentShader] instance owned by the caller.
  ///
  /// When omitted, this painter lazily allocates and reuses an internal shader
  /// instance that should be released via [dispose].
  final ui.FragmentShader? shader;

  /// Physical-to-logical pixel ratio (e.g. `2.0` on Retina displays) so SDF
  /// antialiasing matches exact physical pixel pitch.
  final double devicePixelRatio;

  /// How the shader artboard should be inscribed into the paint bounds.
  final BoxFit fit;

  /// How to align the shader artboard within the paint bounds.
  final AlignmentGeometry alignment;

  /// Optional intrinsic design size of the compiled shader artboard (in logical
  /// artboard units) used for exact [fit] and [alignment] layout.
  final Size? designSize;

  /// Optional text direction for resolving directional [alignment] values.
  final TextDirection? textDirection;

  /// Optional [ColorFilter] applied directly to the shader paint.
  final ColorFilter? colorFilter;

  /// Global opacity multiplier in `[0.0, 1.0]`.
  final double opacity;

  final Paint _paint = Paint();
  final Paint _layerPaint = Paint();
  ui.FragmentShader? _ownedShader;
  bool _disposed = false;

  /// The cached [ui.FragmentShader] lazily allocated by this painter when
  /// [shader] was not supplied, or `null` if none has been created or after
  /// [dispose].
  ui.FragmentShader? get ownedShader => _ownedShader;

  /// Whether [dispose] has been called on this painter.
  bool get isDisposed => _disposed;

  /// Deterministically disposes any [ui.FragmentShader] allocated internally
  /// by this painter.
  ///
  /// Does not dispose an externally supplied [shader].
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _paint.shader = null;
    _ownedShader?.dispose();
    _ownedShader = null;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final double clampedOpacity = opacity.clamp(0.0, 1.0);
    if (size.isEmpty || _disposed || clampedOpacity <= 0.0) return;
    final ui.FragmentShader s =
        shader ?? (_ownedShader ??= program.fragmentShader());
    final double currentFrame = frame;
    _paint
      ..shader = s
      ..colorFilter = colorFilter
      ..color = const Color(0xFFFFFFFF);

    // Impeller ignores Paint.color alpha on FragmentShader draws, so wrap in a
    // saveLayer when opacity < 1.0 to apply opacity consistently across both
    // Impeller and Skia without double-multiplying.
    final bool needsOpacityLayer = clampedOpacity < 1.0;
    if (needsOpacityLayer) {
      _layerPaint.color = Color.fromARGB(
        (clampedOpacity * 255.0).round().clamp(0, 255),
        255,
        255,
        255,
      );
      canvas.saveLayer(Offset.zero & size, _layerPaint);
    }
    try {
      _paintShader(canvas, size, s, currentFrame);
    } finally {
      if (needsOpacityLayer) {
        canvas.restore();
      }
    }
  }

  void _paintShader(
    Canvas canvas,
    Size size,
    ui.FragmentShader s,
    double currentFrame,
  ) {
    final bool defaultLayout = designSize == null &&
        fit == BoxFit.contain &&
        (alignment == Alignment.center ||
            alignment == AlignmentDirectional.center);

    if (defaultLayout) {
      s
        // ignore: deprecated_member_use
        ..setFloat(0, size.width)
        // ignore: deprecated_member_use
        ..setFloat(1, size.height)
        // ignore: deprecated_member_use
        ..setFloat(2, currentFrame)
        // ignore: deprecated_member_use
        ..setFloat(3, devicePixelRatio);
      canvas.drawRect(Offset.zero & size, _paint);
      return;
    }

    final Size sourceSize = (designSize != null && !designSize!.isEmpty)
        ? designSize!
        : Size.square(math.min(size.width, size.height));
    final FittedSizes fitted = applyBoxFit(fit, sourceSize, size);
    final Alignment resolvedAlignment = alignment.resolve(textDirection);
    final Rect src = resolvedAlignment.inscribe(
      fitted.source,
      Offset.zero & sourceSize,
    );
    final Rect dst = resolvedAlignment.inscribe(
      fitted.destination,
      Offset.zero & size,
    );
    if (src.isEmpty || dst.isEmpty) return;

    final double scaleX = dst.width / src.width;
    final double scaleY = dst.height / src.height;
    final double scaleDpr =
        devicePixelRatio * math.sqrt(0.5 * (scaleX * scaleX + scaleY * scaleY));

    s
      // ignore: deprecated_member_use
      ..setFloat(0, sourceSize.width)
      // ignore: deprecated_member_use
      ..setFloat(1, sourceSize.height)
      // ignore: deprecated_member_use
      ..setFloat(2, currentFrame)
      // ignore: deprecated_member_use
      ..setFloat(3, scaleDpr);

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(dst.left - src.left * scaleX, dst.top - src.top * scaleY);
    canvas.scale(scaleX, scaleY);
    canvas.drawRect(Offset.zero & sourceSize, _paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant VectorAnimationShaderPainter oldDelegate) =>
      oldDelegate._frame != _frame ||
      oldDelegate.frameProvider != frameProvider ||
      oldDelegate.repaint != repaint ||
      oldDelegate.program != program ||
      oldDelegate.shader != shader ||
      oldDelegate.devicePixelRatio != devicePixelRatio ||
      oldDelegate.fit != fit ||
      oldDelegate.alignment != alignment ||
      oldDelegate.designSize != designSize ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.colorFilter != colorFilter ||
      oldDelegate.opacity != opacity;
}

/// Loader callback override for resolving a [ui.FragmentProgram] from an asset
/// path (defaults to [ui.FragmentProgram.fromAsset]).
typedef FragmentProgramLoader = Future<ui.FragmentProgram> Function(
  String assetKey,
);

/// Renders a vector animation that was compiled to a Flutter GLSL fragment
/// shader (`.frag`) via `vector_animations_compiler --output-format=glsl`.
///
/// Unlike `VectorAnimation` (which decodes a `.vanim` binary and records
/// `dart:ui` `Path`/`Canvas` commands on the CPU each frame),
/// [VectorAnimationShader] offloads keyframe interpolation, transform math,
/// path SDF evaluation, gradients, and compositing to the GPU via a single
/// `canvas.drawRect` call per frame.
class VectorAnimationShader extends StatefulWidget {
  /// Creates a [VectorAnimationShader] loading [shaderAsset] via
  /// `ui.FragmentProgram.fromAsset` (or [programLoader] if supplied).
  const VectorAnimationShader.asset(
    String this.shaderAsset, {
    required this.duration,
    this.inPoint = 0.0,
    required this.outPoint,
    this.controller,
    this.width,
    this.height,
    this.designSize,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.repeat = true,
    this.loopMode = AnimationLoopMode.loop,
    this.speed = 1.0,
    this.autoPlay = true,
    this.progress,
    this.onComplete,
    this.onLoop,
    this.colorFilter,
    this.opacity = 1.0,
    this.matchTextDirection = false,
    this.semanticsLabel,
    this.excludeFromSemantics = false,
    this.respectReducedMotion = true,
    this.maxFps,
    this.placeholderBuilder,
    this.errorBuilder,
    this.programLoader,
    super.key,
  }) : program = null;

  /// Creates a [VectorAnimationShader] from a pre-loaded [ui.FragmentProgram].
  ///
  /// Renders immediately on the first frame without an async asset load.
  const VectorAnimationShader.program(
    ui.FragmentProgram this.program, {
    super.key,
    this.width,
    this.height,
    this.designSize,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.colorFilter,
    this.opacity = 1.0,
    this.matchTextDirection = false,
    this.semanticsLabel,
    this.excludeFromSemantics = false,
    this.respectReducedMotion = true,
    this.maxFps,
    required this.duration,
    this.inPoint = 0.0,
    required this.outPoint,
    this.controller,
    this.autoPlay = true,
    this.repeat = true,
    this.loopMode = AnimationLoopMode.loop,
    this.speed = 1.0,
    this.progress,
    this.onComplete,
    this.onLoop,
    this.placeholderBuilder,
    this.errorBuilder,
  })  : shaderAsset = null,
        programLoader = null;

  static final Map<String, Future<ui.FragmentProgram>> _programCache =
      <String, Future<ui.FragmentProgram>>{};

  /// Clears all cached [ui.FragmentProgram] entries loaded by
  /// [VectorAnimationShader.asset].
  static void clearProgramCache() {
    _programCache.clear();
  }

  static Future<ui.FragmentProgram> _loadCachedProgram(
    String assetKey,
    FragmentProgramLoader? customLoader,
  ) {
    final Future<ui.FragmentProgram>? existing = _programCache[assetKey];
    if (existing != null) return existing;
    final FragmentProgramLoader loader =
        customLoader ?? ui.FragmentProgram.fromAsset;
    late final Future<ui.FragmentProgram> future;
    future = Future<ui.FragmentProgram>.sync(() => loader(assetKey)).catchError(
      (Object error, StackTrace stack) {
        if (identical(_programCache[assetKey], future)) {
          _programCache.remove(assetKey);
        }
        Error.throwWithStackTrace(error, stack);
      },
    );
    _programCache[assetKey] = future;
    return future;
  }

  /// Asset path of the compiled `.frag` shader declared in `pubspec.yaml`, or
  /// `null` when constructed via [VectorAnimationShader.program].
  final String? shaderAsset;

  /// Pre-loaded [ui.FragmentProgram], or `null` when constructed via
  /// [VectorAnimationShader.asset].
  final ui.FragmentProgram? program;

  /// Full animation cycle duration (used when [controller] and [progress] are
  /// omitted).
  final Duration duration;

  /// Timeline start frame (`uFrame` at `progress == 0.0`).
  final double inPoint;

  /// Timeline end frame (`uFrame` at `progress == 1.0`).
  final double outPoint;

  /// Optional external [VectorAnimationController] to synchronize playback,
  /// pausing, speed, loop mode, and scrubbing with a `VectorAnimation` or
  /// `VectorAnimationControls`.
  final VectorAnimationController? controller;

  /// Optional explicit width.
  final double? width;

  /// Optional explicit height.
  final double? height;

  /// Optional intrinsic design size of the compiled shader artboard used for
  /// exact [fit] and [alignment] layout.
  final Size? designSize;

  /// How the shader artboard is inscribed into the widget's bounds.
  final BoxFit fit;

  /// How to align the shader artboard within the widget's bounds.
  final AlignmentGeometry alignment;

  /// Whether playback loops indefinitely when [autoPlay] is true and neither
  /// [controller] nor [progress] is supplied.
  ///
  /// When `false` and [loopMode] is left at its default
  /// ([AnimationLoopMode.loop]), playback runs as [AnimationLoopMode.oneShot].
  final bool repeat;

  /// Playback loop mode for internal playback (`loop`, `pingPong`, or
  /// `oneShot`).
  final AnimationLoopMode loopMode;

  /// Playback speed multiplier (`1.0` = normal speed, negative = reverse).
  final double speed;

  /// Whether playback starts automatically on mount (ignored if [controller] or
  /// [progress] is set).
  final bool autoPlay;

  /// Optional static normalized progress in `[0.0, 1.0]` for deterministic
  /// scrubbing or screenshot testing.
  final double? progress;

  /// Callback invoked when [AnimationLoopMode.oneShot] reaches the end of the
  /// timeline.
  final VoidCallback? onComplete;

  /// Callback invoked each time [AnimationLoopMode.loop] wraps or
  /// [AnimationLoopMode.pingPong] bounces at a boundary.
  final VoidCallback? onLoop;

  /// Optional global [ColorFilter] applied when painting the shader.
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

  /// Whether to pause internal playback when the platform requests reduced
  /// motion (`MediaQuery.disableAnimationsOf(context)`).
  final bool respectReducedMotion;

  /// Optional frame-rate cap (in updates per second) throttling internal
  /// ticker updates.
  final double? maxFps;

  /// Optional widget rendered while [shaderAsset] is loading.
  final WidgetBuilder? placeholderBuilder;

  /// Optional widget rendered if loading [shaderAsset] fails.
  ///
  /// When omitted, a safe empty box (requiring neither `Directionality` nor
  /// `DefaultTextStyle`) is rendered and the error is logged via [debugPrint]
  /// in debug mode.
  final VectorAnimationErrorBuilder? errorBuilder;

  /// Optional loader override for [VectorAnimationShader.asset] (defaults to
  /// [ui.FragmentProgram.fromAsset]).
  final FragmentProgramLoader? programLoader;

  @override
  State<VectorAnimationShader> createState() => _VectorAnimationShaderState();
}

({double progress, bool didLoop, bool reverse}) _foldPingPongProgress(
  double next,
  bool reverse,
) {
  if (next >= 0.0 && next <= 1.0) {
    return (progress: next, didLoop: false, reverse: reverse);
  }
  double phase = next % 2.0;
  if (phase < 0.0) phase += 2.0;
  final int bounces = next > 1.0 ? next.floor() : ((-next).floor() + 1);
  return (
    progress: phase <= 1.0 ? phase : 2.0 - phase,
    didLoop: true,
    reverse: bounces.isOdd ? !reverse : reverse,
  );
}

class _VectorAnimationShaderState extends State<VectorAnimationShader>
    with SingleTickerProviderStateMixin {
  ui.FragmentProgram? _program;
  ui.FragmentShader? _shader;
  Object? _error;
  StackTrace? _stackTrace;
  int _loadGeneration = 0;
  Ticker? _ticker;
  Duration _lastTick = Duration.zero;
  double _progress = 0.0;
  bool _pingPongReverse = false;
  bool _completed = false;
  bool _disableAnimations = false;
  final _FrameRepaintNotifier _repaintNotifier = _FrameRepaintNotifier();
  double Function()? _frameProvider;

  bool get _usesInternalController =>
      widget.controller == null && widget.progress == null;

  AnimationLoopMode get _effectiveLoopMode =>
      widget.loopMode == AnimationLoopMode.loop && !widget.repeat
          ? AnimationLoopMode.oneShot
          : widget.loopMode;

  bool get _shouldAnimate =>
      _usesInternalController &&
      widget.autoPlay &&
      !_completed &&
      !(widget.respectReducedMotion && _disableAnimations) &&
      widget.duration > Duration.zero &&
      widget.speed != 0.0;

  @override
  void initState() {
    super.initState();
    _progress = widget.speed < 0.0 ? 1.0 : 0.0;
    _ticker = createTicker(_onTick);
    _updateFrameProvider();
    if (widget.program != null) {
      _program = widget.program;
      _shader = widget.program!.fragmentShader();
    } else {
      unawaited(_loadProgram());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disableAnimations = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _syncTicker();
  }

  void _updateFrameProvider() {
    if (widget.progress != null) {
      _frameProvider = null;
      return;
    }
    final double inPoint = widget.inPoint;
    final double range = widget.outPoint - inPoint;
    final VectorAnimationController? externalCtrl = widget.controller;
    if (externalCtrl != null) {
      _frameProvider =
          () => inPoint + range * externalCtrl.progress.clamp(0.0, 1.0);
    } else {
      _frameProvider = () => inPoint + range * _progress.clamp(0.0, 1.0);
    }
  }

  void _syncFrameProvider(VectorAnimationShader oldWidget) {
    if (oldWidget.inPoint != widget.inPoint ||
        oldWidget.outPoint != widget.outPoint ||
        oldWidget.controller != widget.controller ||
        oldWidget.progress != widget.progress) {
      _updateFrameProvider();
    }
  }

  void _syncTicker() {
    final Ticker? ticker = _ticker;
    if (ticker == null) return;
    if (_shouldAnimate) {
      if (!ticker.isActive) {
        _lastTick = Duration.zero;
        ticker.start();
      }
    } else if (ticker.isActive) {
      ticker.stop();
      _lastTick = Duration.zero;
    }
  }

  void _onTick(Duration elapsed) {
    final int deltaUs = (elapsed - _lastTick).inMicroseconds;
    if (deltaUs <= 0) return;
    final double? cap = widget.maxFps;
    if (cap != null && cap > 0.0) {
      final double minIntervalUs = 1e6 / cap;
      if (deltaUs + 1e-3 < minIntervalUs) return;
    }
    _lastTick = elapsed;
    _stepProgress(deltaUs / 1e6);
  }

  void _stepProgress(double dtSeconds) {
    final double totalSec = widget.duration.inMicroseconds / 1e6;
    if (totalSec <= 1e-6 || widget.speed == 0.0) return;
    final double delta =
        (dtSeconds / totalSec) * widget.speed * (_pingPongReverse ? -1.0 : 1.0);
    final double next = _progress + delta;
    switch (_effectiveLoopMode) {
      case AnimationLoopMode.oneShot:
        _stepOneShot(next, delta);
      case AnimationLoopMode.loop:
        _stepLoop(next);
      case AnimationLoopMode.pingPong:
        _stepPingPong(next);
    }
  }

  void _stepOneShot(double next, double delta) {
    if (delta >= 0.0 && next >= 1.0) {
      _progress = 1.0;
      _completed = true;
      _syncTicker();
      _repaintNotifier.notify();
      widget.onComplete?.call();
      return;
    }
    if (delta < 0.0 && next <= 0.0) {
      _progress = 0.0;
      _completed = true;
      _syncTicker();
      _repaintNotifier.notify();
      widget.onComplete?.call();
      return;
    }
    _progress = next;
    _repaintNotifier.notify();
  }

  void _stepLoop(double next) {
    final bool didLoop = next >= 1.0 || next < 0.0;
    double wrapped = next % 1.0;
    if (wrapped < 0.0) wrapped += 1.0;
    _progress = wrapped;
    _repaintNotifier.notify();
    if (didLoop) widget.onLoop?.call();
  }

  void _stepPingPong(double next) {
    final ({double progress, bool didLoop, bool reverse}) folded =
        _foldPingPongProgress(next, _pingPongReverse);
    _progress = folded.progress;
    _pingPongReverse = folded.reverse;
    _repaintNotifier.notify();
    if (folded.didLoop) widget.onLoop?.call();
  }

  Future<void> _loadProgram() async {
    final String? asset = widget.shaderAsset;
    if (asset == null) return;
    final int gen = ++_loadGeneration;
    try {
      final ui.FragmentProgram prog =
          await VectorAnimationShader._loadCachedProgram(
        asset,
        widget.programLoader,
      );
      if (!mounted || gen != _loadGeneration) return;
      _shader?.dispose();
      setState(() {
        _program = prog;
        _shader = prog.fragmentShader();
        _error = null;
        _stackTrace = null;
      });
    } catch (e, st) {
      if (!mounted || gen != _loadGeneration) return;
      _shader?.dispose();
      _shader = null;
      _program = null;
      assert(() {
        if (widget.errorBuilder == null) {
          debugPrint(
            'VectorAnimationShader failed to load "$asset": $e',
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

  @override
  void didUpdateWidget(covariant VectorAnimationShader oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool sourceChanged = oldWidget.program != widget.program ||
        oldWidget.shaderAsset != widget.shaderAsset ||
        oldWidget.programLoader != widget.programLoader;
    if (sourceChanged) {
      _handleSourceChanged();
    }
    _syncPlaybackConfig(oldWidget);
    _syncFrameProvider(oldWidget);
  }

  void _handleSourceChanged() {
    _loadGeneration++;
    _shader?.dispose();
    _shader = null;
    _error = null;
    _stackTrace = null;
    if (widget.program != null) {
      _program = widget.program;
      _shader = widget.program!.fragmentShader();
    } else {
      _program = null;
      unawaited(_loadProgram());
    }
  }

  void _syncPlaybackConfig(VectorAnimationShader oldWidget) {
    final AnimationLoopMode oldMode =
        oldWidget.loopMode == AnimationLoopMode.loop && !oldWidget.repeat
            ? AnimationLoopMode.oneShot
            : oldWidget.loopMode;
    final AnimationLoopMode newMode = _effectiveLoopMode;
    if (newMode != AnimationLoopMode.pingPong) {
      _pingPongReverse = false;
    }
    if (oldMode != newMode) {
      _completed = false;
      if (newMode == AnimationLoopMode.loop && _progress >= 1.0) {
        _progress = 0.0;
      }
    }
    if ((oldWidget.speed >= 0.0) != (widget.speed >= 0.0) && _completed) {
      _completed = false;
    }
    _syncTicker();
  }

  @override
  void dispose() {
    _loadGeneration++;
    _ticker?.dispose();
    _ticker = null;
    _repaintNotifier.dispose();
    _shader?.dispose();
    _shader = null;
    super.dispose();
  }

  double _frameForProgress(double p) =>
      widget.inPoint + (widget.outPoint - widget.inPoint) * p.clamp(0.0, 1.0);

  Widget _buildCanvas(BuildContext context, ui.FragmentProgram prog) {
    final double dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    final TextDirection? textDirection = Directionality.maybeOf(context);
    final double? fixedProgress = widget.progress;
    final Listenable? repaint =
        fixedProgress != null ? null : (widget.controller ?? _repaintNotifier);
    final double staticFrame =
        fixedProgress != null ? _frameForProgress(fixedProgress) : 0.0;
    Widget painted = CustomPaint(
      size: widget.designSize ?? Size.zero,
      isComplex: true,
      willChange: widget.progress == null &&
          (widget.controller != null || _shouldAnimate),
      painter: VectorAnimationShaderPainter(
        program: prog,
        shader: _shader,
        frame: staticFrame,
        frameProvider: _frameProvider,
        repaint: repaint,
        devicePixelRatio: dpr,
        fit: widget.fit,
        alignment: widget.alignment,
        designSize: widget.designSize,
        textDirection: textDirection,
        colorFilter: widget.colorFilter,
        opacity: widget.opacity,
      ),
    );
    if (widget.matchTextDirection && textDirection == TextDirection.rtl) {
      painted = Transform(
        alignment: Alignment.center,
        transform: Matrix4.diagonal3Values(-1.0, 1.0, 1.0),
        child: painted,
      );
    }
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: RepaintBoundary(child: painted),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget child;
    if (_error != null) {
      child = widget.errorBuilder?.call(
            context,
            _error!,
            _stackTrace ?? StackTrace.empty,
          ) ??
          SizedBox(width: widget.width, height: widget.height);
    } else if (_program == null) {
      child = widget.placeholderBuilder?.call(context) ??
          SizedBox(width: widget.width, height: widget.height);
    } else {
      child = _buildCanvas(context, _program!);
    }
    if (widget.excludeFromSemantics) return child;
    return Semantics(
      container: widget.semanticsLabel != null,
      image: true,
      label: widget.semanticsLabel,
      textDirection: widget.semanticsLabel != null
          ? (Directionality.maybeOf(context) ?? TextDirection.ltr)
          : null,
      child: child,
    );
  }
}
