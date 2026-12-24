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

import 'package:flutter/widgets.dart';

import 'package:vector_animations/vector_animations.dart';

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

  final Paint _paint = Paint();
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
    if (size.isEmpty || _disposed) return;
    final ui.FragmentShader s =
        shader ?? (_ownedShader ??= program.fragmentShader());
    final double currentFrame = frame;
    _paint.shader = s;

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
      oldDelegate.textDirection != textDirection;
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
    this.autoPlay = true,
    this.progress,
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
    this.autoPlay = true,
    this.progress,
    this.placeholderBuilder,
    this.errorBuilder,
    super.key,
  })  : shaderAsset = null,
        programLoader = null;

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
  final bool repeat;

  /// Whether playback starts automatically on mount (ignored if [controller] or
  /// [progress] is set).
  final bool autoPlay;

  /// Optional static normalized progress in `[0.0, 1.0]` for deterministic
  /// scrubbing or screenshot testing.
  final double? progress;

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

class _VectorAnimationShaderState extends State<VectorAnimationShader>
    with SingleTickerProviderStateMixin {
  ui.FragmentProgram? _program;
  ui.FragmentShader? _shader;
  Object? _error;
  StackTrace? _stackTrace;
  int _loadGeneration = 0;
  late final AnimationController _internalController;
  double Function()? _frameProvider;

  bool get _usesInternalController =>
      widget.controller == null && widget.progress == null;

  @override
  void initState() {
    super.initState();
    _internalController = AnimationController(
      vsync: this,
      duration: widget.duration,
    );
    _syncInternalController();
    _updateFrameProvider();
    if (widget.program != null) {
      _program = widget.program;
      _shader = widget.program!.fragmentShader();
    } else {
      unawaited(_loadProgram());
    }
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
      _frameProvider =
          () => inPoint + range * _internalController.value.clamp(0.0, 1.0);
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

  void _syncInternalController({bool repeatChanged = false}) {
    if (_usesInternalController && widget.autoPlay) {
      if (!_internalController.isAnimating || repeatChanged) {
        if (widget.repeat) {
          _internalController.repeat();
        } else {
          _internalController.forward();
        }
      }
    } else if (_internalController.isAnimating) {
      _internalController.stop();
    }
  }

  Future<void> _loadProgram() async {
    final String? asset = widget.shaderAsset;
    if (asset == null) return;
    final int gen = ++_loadGeneration;
    try {
      final FragmentProgramLoader loader =
          widget.programLoader ?? ui.FragmentProgram.fromAsset;
      final ui.FragmentProgram prog = await loader(asset);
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
    if (oldWidget.duration != widget.duration) {
      _internalController.duration = widget.duration;
      if (_usesInternalController && widget.autoPlay) {
        if (widget.repeat) {
          _internalController.repeat();
        } else if (_internalController.isAnimating) {
          _internalController.forward();
        }
      }
    }
    final bool repeatChanged = oldWidget.repeat != widget.repeat;
    if (oldWidget.controller != widget.controller ||
        oldWidget.progress != widget.progress ||
        oldWidget.autoPlay != widget.autoPlay ||
        repeatChanged) {
      _syncInternalController(repeatChanged: repeatChanged);
    }
    _syncFrameProvider(oldWidget);
  }

  @override
  void dispose() {
    _loadGeneration++;
    _shader?.dispose();
    _shader = null;
    _internalController.dispose();
    super.dispose();
  }

  double _frameForProgress(double p) =>
      widget.inPoint + (widget.outPoint - widget.inPoint) * p.clamp(0.0, 1.0);

  Widget _buildCanvas(BuildContext context, ui.FragmentProgram prog) {
    final double dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    final TextDirection? textDirection = Directionality.maybeOf(context);
    final double? fixedProgress = widget.progress;
    final Listenable? repaint = fixedProgress != null
        ? null
        : (widget.controller ?? _internalController);
    final double staticFrame =
        fixedProgress != null ? _frameForProgress(fixedProgress) : 0.0;
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: RepaintBoundary(
        child: CustomPaint(
          size: widget.designSize ?? Size.zero,
          isComplex: true,
          willChange: widget.progress == null &&
              (widget.controller != null || widget.autoPlay),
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
          ),
        ),
      ),
    );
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
    final ui.FragmentProgram? prog = _program;
    if (prog == null) {
      if (widget.placeholderBuilder != null) {
        return widget.placeholderBuilder!(context);
      }
      return SizedBox(width: widget.width, height: widget.height);
    }
    return _buildCanvas(context, prog);
  }
}
