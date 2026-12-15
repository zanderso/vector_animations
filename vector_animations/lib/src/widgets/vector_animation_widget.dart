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
import '../runtime/compiled_animation.dart';
import 'animation_loader.dart';
import 'vector_animation_controller.dart';

final class _SharedCompiledEntry {
  _SharedCompiledEntry(this.animation);

  final CompiledAnimation animation;
  int refCount = 0;
}

/// Ref-counted active cache of [CompiledAnimation] instances keyed by
/// [AnimationBytesLoader.cacheKey] so multiple identical [VectorAnimation]
/// widgets share decoded `ui.Path`/`ui.Image`/`ui.Shader` assets while
/// releasing GPU resources immediately once the last consumer unmounts.
final class _CompiledAnimationPool {
  static final Map<Object, _SharedCompiledEntry> _entries =
      <Object, _SharedCompiledEntry>{};
  static final Map<Object, Future<CompiledAnimation>> _inFlight =
      <Object, Future<CompiledAnimation>>{};

  static Future<CompiledAnimation> acquire(
    Object key,
    Future<Uint8List> Function() loadBytes,
  ) async {
    final _SharedCompiledEntry? existing = _entries[key];
    if (existing != null && !existing.animation.isDisposed) {
      existing.refCount++;
      return existing.animation;
    }
    Future<CompiledAnimation>? pending = _inFlight[key];
    if (pending == null) {
      pending = () async {
        final Uint8List bytes = await loadBytes();
        return CompiledAnimation.fromBytes(bytes);
      }();
      _inFlight[key] = pending;
      try {
        final CompiledAnimation compiled = await pending;
        final _SharedCompiledEntry entry = _SharedCompiledEntry(compiled)
          ..refCount = 1;
        _entries[key] = entry;
        return compiled;
      } finally {
        if (identical(_inFlight[key], pending)) {
          _inFlight.remove(key);
        }
      }
    }
    final CompiledAnimation compiled = await pending;
    final _SharedCompiledEntry? nowExisting = _entries[key];
    if (nowExisting != null && identical(nowExisting.animation, compiled)) {
      nowExisting.refCount++;
      return compiled;
    }
    final _SharedCompiledEntry entry = _SharedCompiledEntry(compiled)
      ..refCount = 1;
    _entries[key] = entry;
    return compiled;
  }

  static void release(Object? key, CompiledAnimation? anim) {
    if (anim == null) return;
    if (key != null) {
      final _SharedCompiledEntry? entry = _entries[key];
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
    this.animationName,
    this.stateMachineName,
    this.autoPlay = true,
    this.loopMode,
    this.speed = 1.0,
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
  });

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
    this.animationName,
    this.stateMachineName,
    this.autoPlay = true,
    this.loopMode,
    this.speed = 1.0,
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
  }) : loader = AssetAnimationLoader(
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
    this.animationName,
    this.stateMachineName,
    this.autoPlay = true,
    this.loopMode,
    this.speed = 1.0,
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
  }) : loader = MemoryAnimationLoader(bytes, key: cacheKey);

  /// Convenience constructor loading a compiled `.vanim` animation from a local
  /// filesystem [path] (platforms with `dart:io`).
  VectorAnimation.file(
    String path, {
    super.key,
    this.controller,
    this.animationName,
    this.stateMachineName,
    this.autoPlay = true,
    this.loopMode,
    this.speed = 1.0,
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
  }) : loader = FileAnimationLoader.fromPath(path);

  /// Delegate that fetches raw VANIM binary bytes.
  final AnimationBytesLoader loader;

  /// Optional external controller for playback, seeking, and state machine
  /// inputs. If omitted, an internal controller is created and disposed
  /// automatically.
  final VectorAnimationController? controller;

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

  /// Number of active entries currently retained in the shared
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
  Object? _error;
  StackTrace? _stackTrace;
  int _loadGeneration = 0;
  bool _lastStateMachineActive = false;
  int _lastCompositionIndex = 0;

  VectorAnimationController get _controller =>
      widget.controller ?? _internalController!;

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) {
      _internalController = VectorAnimationController(
        autoPlay: widget.autoPlay,
        speed: widget.speed,
        loopMode: widget.loopMode,
        initialAnimationName: widget.animationName,
        initialStateMachineName: widget.stateMachineName,
      );
    }
    _controller.addListener(_onControllerChanged);
    _ticker = createTicker(_onTick);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_compiled == null && _error == null) {
      unawaited(_load());
    }
  }

  @override
  void didUpdateWidget(covariant VectorAnimation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      (oldWidget.controller ?? _internalController)
          ?.removeListener(_onControllerChanged);
      if (oldWidget.controller != null) {
        oldWidget.controller!.detach();
      }
      if (widget.controller != null && _internalController != null) {
        _internalController!.dispose();
        _internalController = null;
      } else if (widget.controller == null && _internalController == null) {
        _internalController = VectorAnimationController(
          autoPlay: widget.autoPlay,
          speed: widget.speed,
          loopMode: widget.loopMode,
          initialAnimationName: widget.animationName,
          initialStateMachineName: widget.stateMachineName,
        );
      }
      _controller.addListener(_onControllerChanged);
      if (_compiled != null) {
        _controller.attach(_compiled!);
        _renderer?.dispose();
        _renderer = AnimationRenderer(
          animation: _compiled!,
          evaluator: _controller.evaluator!,
          enableStaticSubtreeCaching: widget.enableStaticSubtreeCaching,
        );
      }
      _lastStateMachineActive = _controller.isStateMachineActive;
      _syncTicker();
    } else if (_internalController != null) {
      if (oldWidget.speed != widget.speed) {
        _internalController!.speed = widget.speed;
      }
      if (oldWidget.loopMode != widget.loopMode) {
        if (widget.loopMode != null) {
          _internalController!.loopMode = widget.loopMode!;
        } else {
          _internalController!.clearLoopModeOverride();
        }
      }
      if (oldWidget.autoPlay != widget.autoPlay) {
        if (widget.autoPlay) {
          _internalController!.play();
        } else {
          _internalController!.pause();
        }
      }
      if (oldWidget.stateMachineName != widget.stateMachineName) {
        if (widget.stateMachineName != null) {
          _internalController!.activateStateMachine(widget.stateMachineName);
        } else {
          _internalController!.deactivateStateMachine();
        }
      }
      if (oldWidget.animationName != widget.animationName &&
          widget.animationName != null) {
        _internalController!.selectAnimationByName(widget.animationName!);
      }
    }
    if (oldWidget.loader != widget.loader) {
      unawaited(_load());
    }
    if (oldWidget.enableStaticSubtreeCaching !=
            widget.enableStaticSubtreeCaching &&
        _compiled != null &&
        _controller.evaluator != null) {
      _renderer?.dispose();
      _renderer = AnimationRenderer(
        animation: _compiled!,
        evaluator: _controller.evaluator!,
        enableStaticSubtreeCaching: widget.enableStaticSubtreeCaching,
      );
    }
  }

  @override
  void dispose() {
    _loadGeneration++;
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
    try {
      final CompiledAnimation compiled = await _CompiledAnimationPool.acquire(
        cacheKey,
        () => widget.loader.loadBytes(context),
      );
      if (!mounted || gen != _loadGeneration) {
        _CompiledAnimationPool.release(cacheKey, compiled);
        return;
      }
      _renderer?.dispose();
      _CompiledAnimationPool.release(_compiledCacheKey, _compiled);
      _compiled = compiled;
      _compiledCacheKey = cacheKey;
      _error = null;
      _stackTrace = null;
      _controller.attach(compiled);
      _renderer = AnimationRenderer(
        animation: compiled,
        evaluator: _controller.evaluator!,
        enableStaticSubtreeCaching: widget.enableStaticSubtreeCaching,
      );
      widget.onLoaded?.call(compiled, _controller);
      _syncTicker();
      setState(() {});
    } catch (e, st) {
      if (!mounted || gen != _loadGeneration) return;
      _renderer?.dispose();
      _renderer = null;
      _controller.detach();
      _CompiledAnimationPool.release(_compiledCacheKey, _compiled);
      _compiled = null;
      _compiledCacheKey = null;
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
    if ((smActive != _lastStateMachineActive ||
            compIdx != _lastCompositionIndex) &&
        mounted) {
      _lastStateMachineActive = smActive;
      _lastCompositionIndex = compIdx;
      setState(() {});
    }
  }

  void _syncTicker() {
    final Ticker? ticker = _ticker;
    if (ticker == null) return;
    if (_compiled != null && _controller.isPlaying) {
      if (!ticker.isActive) {
        _lastTick = null;
        ticker.start();
      }
    } else if (ticker.isActive) {
      ticker.stop();
      _lastTick = null;
    }
  }

  void _onTick(Duration elapsed) {
    final double dt =
        _lastTick == null ? 0.0 : (elapsed - _lastTick!).inMicroseconds / 1e6;
    _lastTick = elapsed;
    if (dt > 0.0) {
      _controller.advance(dt);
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

  @override
  Widget build(BuildContext context) {
    Widget child;
    if (_compiled != null && _renderer != null) {
      final int compIdx = _controller.activeCompositionIndex.clamp(
        0,
        _compiled!.data.compositions.isEmpty
            ? 0
            : _compiled!.data.compositions.length - 1,
      );
      final ui.Size intrinsic = _compiled!.data.compositions.isNotEmpty
          ? ui.Size(
              _compiled!.data.compositions[compIdx].width,
              _compiled!.data.compositions[compIdx].height,
            )
          : _compiled!.size;

      Widget painted = CustomPaint(
        size: intrinsic,
        isComplex: true,
        willChange: true,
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

      double? w = widget.width;
      double? h = widget.height;
      if (w == null && h == null) {
        child = LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            double resolvedW = intrinsic.width;
            double resolvedH = intrinsic.height;
            if (constraints.hasBoundedWidth &&
                !constraints.hasBoundedHeight &&
                intrinsic.width > 0) {
              if (constraints.hasTightWidth ||
                  intrinsic.width > constraints.maxWidth) {
                resolvedW = constraints.maxWidth;
                resolvedH = resolvedW * intrinsic.height / intrinsic.width;
              } else if (intrinsic.width < constraints.minWidth) {
                resolvedW = constraints.minWidth;
                resolvedH = resolvedW * intrinsic.height / intrinsic.width;
              }
            } else if (constraints.hasBoundedHeight &&
                !constraints.hasBoundedWidth &&
                intrinsic.height > 0) {
              if (constraints.hasTightHeight ||
                  intrinsic.height > constraints.maxHeight) {
                resolvedH = constraints.maxHeight;
                resolvedW = resolvedH * intrinsic.width / intrinsic.height;
              } else if (intrinsic.height < constraints.minHeight) {
                resolvedH = constraints.minHeight;
                resolvedW = resolvedH * intrinsic.width / intrinsic.height;
              }
            }
            return SizedBox(width: resolvedW, height: resolvedH, child: fitted);
          },
        );
      } else {
        if (w != null && h == null && intrinsic.width > 0) {
          h = w * intrinsic.height / intrinsic.width;
        } else if (h != null && w == null && intrinsic.height > 0) {
          w = h * intrinsic.width / intrinsic.height;
        }
        child = SizedBox(width: w, height: h, child: fitted);
      }
      child = RepaintBoundary(child: child);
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
