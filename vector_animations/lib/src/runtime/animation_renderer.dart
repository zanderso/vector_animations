// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// High-performance `dart:ui` [ui.Canvas] renderer for [CompiledAnimation] and
/// [AnimationEvaluator].
///
/// Supports static subtree `ui.Picture` caching, trim paths, dashed strokes,
/// repeaters, vector masks, alpha & luminance track mattes (using custom GLSL
/// shaders when loaded), Gaussian blur, drop shadow, color matrix, tint
/// effects, text layers, raster images, nested compositions, and motion paths.
library;

import 'dart:developer' as dev;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show
        FlutterMemoryAllocations,
        kFlutterMemoryAllocationsEnabled,
        visibleForTesting;
import 'package:vector_animations_codec/vector_animations_codec.dart';

import 'animation_evaluator.dart';
import 'compiled_animation.dart';

part 'animation_renderer_analysis.dart';
part 'animation_renderer_effects.dart';
part 'animation_renderer_geometry.dart';
part 'animation_renderer_paint.dart';
part 'animation_renderer_pointer.dart';
part 'animation_renderer_text.dart';

bool _hasTranslucentMask(List<MaskData> masks) {
  for (final MaskData m in masks) {
    if (m.mode != MaskMode.none && m.opacity < 0.9999) return true;
  }
  return false;
}

CodecBlendMode _resolveEffectiveBlendMode(
  NodeData node,
  _NodePaintPass pass,
) {
  final CodecBlendMode own =
      pass.ignoreBlendMode ? CodecBlendMode.srcOver : node.blendMode;
  return own != CodecBlendMode.srcOver ? own : pass.inheritedBlendMode;
}

bool _isNodeFrameActive(
  NodeData node,
  double frame,
  double effectiveOutPoint,
) {
  // Nodes whose lifespan extends to (or beyond) the composition/clip outPoint
  // remain visible at the terminal frame (`progress == 1.0` / oneShot end),
  // matching Lottie (`endFrame = op - 0.01`), Rive, SVGA, and SMIL SVG.
  // Nodes with an earlier cutoff still hide strictly at `frame >= outFrame`.
  final bool pastOut = node.outFrame >= effectiveOutPoint - 1e-4
      ? frame > node.outFrame + 1e-4
      : frame >= node.outFrame;
  return frame >= node.inFrame && !pastOut;
}

final class _NodePaintPass {
  const _NodePaintPass({
    required this.frame,
    required this.effectiveOutPoint,
    this.ignoreMatte = false,
    this.ignorePostEffects = false,
    this.ignoreBlendMode = false,
    this.drawingAsMatte = false,
    this.inheritedOpacity = 1.0,
    this.inheritedBlendMode = CodecBlendMode.srcOver,
    this.inheritedMaskBlurSigma,
    this.inheritedColorOverride,
  });

  final double frame;
  final double effectiveOutPoint;
  final bool ignoreMatte;
  final bool ignorePostEffects;
  final bool ignoreBlendMode;
  final bool drawingAsMatte;
  final double inheritedOpacity;
  final CodecBlendMode inheritedBlendMode;
  final double? inheritedMaskBlurSigma;
  final ui.Color? inheritedColorOverride;

  bool matchesChild({
    required double inheritedOpacity,
    required CodecBlendMode inheritedBlendMode,
    required double? inheritedMaskBlurSigma,
    required ui.Color? inheritedColorOverride,
  }) =>
      !ignoreMatte &&
      !ignorePostEffects &&
      !ignoreBlendMode &&
      this.inheritedOpacity == inheritedOpacity &&
      this.inheritedBlendMode == inheritedBlendMode &&
      this.inheritedMaskBlurSigma == inheritedMaskBlurSigma &&
      this.inheritedColorOverride == inheritedColorOverride;

  _NodePaintPass copyWith({
    bool? ignoreMatte,
    bool? ignorePostEffects,
    bool? ignoreBlendMode,
    bool? drawingAsMatte,
    double? inheritedOpacity,
    CodecBlendMode? inheritedBlendMode,
    double? inheritedMaskBlurSigma,
    bool clearMaskBlurSigma = false,
    ui.Color? inheritedColorOverride,
  }) =>
      _NodePaintPass(
        frame: frame,
        effectiveOutPoint: effectiveOutPoint,
        ignoreMatte: ignoreMatte ?? this.ignoreMatte,
        ignorePostEffects: ignorePostEffects ?? this.ignorePostEffects,
        ignoreBlendMode: ignoreBlendMode ?? this.ignoreBlendMode,
        drawingAsMatte: drawingAsMatte ?? this.drawingAsMatte,
        inheritedOpacity: inheritedOpacity ?? this.inheritedOpacity,
        inheritedBlendMode: inheritedBlendMode ?? this.inheritedBlendMode,
        inheritedMaskBlurSigma: clearMaskBlurSigma
            ? null
            : (inheritedMaskBlurSigma ?? this.inheritedMaskBlurSigma),
        inheritedColorOverride:
            inheritedColorOverride ?? this.inheritedColorOverride,
      );
}

final class _NodeDrawPlan {
  const _NodeDrawPlan({
    required this.effectiveBlendMode,
    required this.useCachedBlurredShape,
    required this.directMaskBlurSigma,
    required this.effectiveMaskBlurSigma,
    required this.effectiveColorOverride,
    required this.imgFilter,
    required this.colFilter,
    required this.combinedOpacity,
    required this.effectiveNeedsLayer,
    required this.childInheritedOpacity,
    required this.childInheritedBlendMode,
    required this.hasTranslucentMask,
    required this.combinedMask,
  });

  final CodecBlendMode effectiveBlendMode;
  final bool useCachedBlurredShape;
  final double? directMaskBlurSigma;
  final double? effectiveMaskBlurSigma;
  final ui.Color? effectiveColorOverride;
  final ui.ImageFilter? imgFilter;
  final ui.ColorFilter? colFilter;
  final double combinedOpacity;
  final bool effectiveNeedsLayer;
  final double childInheritedOpacity;
  final CodecBlendMode childInheritedBlendMode;
  final bool hasTranslucentMask;
  final ui.Path? combinedMask;
}

/// Paints an evaluated [CompiledAnimation] frame onto a Flutter [ui.Canvas].
final class AnimationRenderer {
  /// Creates an [AnimationRenderer].
  AnimationRenderer({
    required CompiledAnimation animation,
    required AnimationEvaluator evaluator,
    bool enableStaticSubtreeCaching = true,
  }) : this._shared(
          animation: animation,
          evaluator: evaluator,
          enableStaticSubtreeCaching: enableStaticSubtreeCaching,
          analysis: animation.getOrComputeRendererAnalysis(
            _computeRendererAnalysisTables,
          ),
        );

  AnimationRenderer._shared({
    required this.animation,
    required this.evaluator,
    required this.enableStaticSubtreeCaching,
    required _RendererAnalysisBundle analysis,
  })  : _analysis = analysis,
        _canFoldOpacityByComp = analysis.canFoldOpacityByComp,
        _canFoldBlendByComp = analysis.canFoldBlendByComp,
        _canCacheBlurredShapeByComp = analysis.canCacheBlurredShapeByComp,
        _staticSubtreeEligibleByComp = analysis.staticSubtreeEligibleByComp,
        _dynamicGeomPaths =
            List<ui.Path?>.filled(animation.data.geometries.length, null) {
    if (kFlutterMemoryAllocationsEnabled) {
      FlutterMemoryAllocations.instance.dispatchObjectCreated(
        library: 'package:vector_animations/vector_animations.dart',
        className: '$AnimationRenderer',
        object: this,
      );
    }
  }

  final _RendererAnalysisBundle _analysis;

  /// Shared immutable scene-graph analysis tables owned by [animation].
  @visibleForTesting
  ({
    List<List<bool>> canFoldOpacityByComp,
    List<List<bool>> canFoldBlendByComp,
    List<List<bool>> canCacheBlurredShapeByComp,
    List<List<bool>> staticSubtreeEligibleByComp,
  }) get debugAnalysisTables => _analysis;

  /// Precomputed per-node flag: true when a node's dynamic opacity can be
  /// folded straight into a single single-paint leaf descendant (or leaf image)
  /// without an offscreen `Canvas.saveLayer` allocation!
  final List<List<bool>> _canFoldOpacityByComp;

  /// Precomputed per-node flag: true when a node's non-`srcOver` blend mode
  /// can be folded straight onto a single-paint leaf shape or leaf image
  /// `ui.Paint.blendMode` without an offscreen `Canvas.saveLayer` allocation!
  final List<List<bool>> _canFoldBlendByComp;

  /// Precomputed per-node flag: true when a static-geometry, static-paint,
  /// static-blur leaf fill shape sits under an animated transform and should
  /// be raster-cached once into `animation.cachedBlurredShapes` so smooth
  /// ancestor scale/translation never crosses Impeller blur-discretization
  /// thresholds.
  final List<List<bool>> _canCacheBlurredShapeByComp;

  /// Precomputed per-node flag: true when `node.isStaticSubtree` is safe to
  /// replay from a cached `ui.Picture` across all clips (no descendant has
  /// mid-clip `inFrame`/`outFrame` cutoffs).
  final List<List<bool>> _staticSubtreeEligibleByComp;

  /// Reusable per-geometry `ui.Path` scratch instances (reset in place) to
  /// avoid per-frame `NativeFieldWrapperClass1` weak-handle churn and
  /// `MournWeakHandles` GC pauses during animated morph/parametric playback.
  final List<ui.Path?> _dynamicGeomPaths;

  /// Cached combined `ui.Path` for static multi-geometry shape nodes, keyed by
  /// `(compIdx << 20) | nodeIdx`.
  final Map<int, ui.Path> _combinedStaticNodePaths = <int, ui.Path>{};

  /// Bounded cache of extracted trimmed `ui.Path`s for static geometries keyed
  /// by `(compNodeKey, qStart, qEnd, qOffset, sequential, qRound)` to eliminate
  /// per-frame `PathMetric.extractPath` native handle allocations.
  final Map<(int, int, int, int, bool, int), ui.Path> _trimmedPathCache =
      <(int, int, int, int, bool, int), ui.Path>{};
  static const int _kMaxTrimmedPathCacheEntries = 256;

  /// Bounded cache of extracted dashed `ui.Path`s for static geometries keyed
  /// by `(compNodeKey, paintId, dashPatternHash, qDashOffset, qRound)` to
  /// eliminate per-frame `Path.computeMetrics` and `PathMetric.extractPath`
  /// native handle allocations.
  final Map<(int, int, int, int, int), ui.Path> _dashedPathCache =
      <(int, int, int, int, int), ui.Path>{};
  static const int _kMaxDashedPathCacheEntries = 256;

  /// Cached `ui.ImageShader` instances for UV-mesh image nodes, keyed by
  /// `(compIdx << 20) | nodeIdx` and invalidated whenever the resolved
  /// `ui.Image` identity changes (e.g., via `imageOverrides`) or on [dispose].
  final Map<int, ({ui.Image image, ui.ImageShader shader})>
      _uvMeshImageShaders = <int, ({ui.Image image, ui.ImageShader shader})>{};
  final Float64List _uvMeshMat4 = _createIdentityMat4();

  int _lastNestedStateSig = 0;
  bool _hasNestedStateSig = false;
  int _lastNestedRendererCount = 0;
  int _lastRunnerMapTotal = 0;
  int _debugNestedPruneCount = 0;

  final ui.Paint _plainLayerPaint = ui.Paint();
  final ui.Paint _matteLayerPaint = ui.Paint();

  /// Per-frame transient native GPU objects (offscreen GLSL composite images,
  /// dynamic UV-mesh `ui.ImageShader`s / `ui.Vertices`) kept alive until the
  /// next frame begins (or [dispose]) so the host `Canvas` rasterizes safely
  /// without leaking native handles.
  final List<ui.Image> _prevFrameImages = <ui.Image>[];
  final List<ui.Image> _currFrameImages = <ui.Image>[];
  final List<ui.Shader> _prevFrameShaders = <ui.Shader>[];
  final List<ui.Shader> _currFrameShaders = <ui.Shader>[];
  final List<ui.Vertices> _prevFrameVertices = <ui.Vertices>[];
  final List<ui.Vertices> _currFrameVertices = <ui.Vertices>[];
  int _paintDepth = 0;

  static const int _kMaxGlslTextureDim = 2048;

  /// Decoded animation asset.
  final CompiledAnimation animation;

  /// Active frame state evaluator.
  final AnimationEvaluator evaluator;

  /// Whether nodes marked `isStaticSubtree` are recorded once into a
  /// `ui.Picture` and replayed in $O(1)$ on subsequent frames.
  final bool enableStaticSubtreeCaching;

  final ui.Paint _scratchPaint = ui.Paint()..isAntiAlias = true;
  final ui.Paint _layerPaint = ui.Paint();
  final Float64List _mat4 = _createIdentityMat4();
  final Map<int, _CachedMotionPath> _motionPathCache =
      <int, _CachedMotionPath>{};
  final Map<int, ui.Paragraph> _paragraphCache = <int, ui.Paragraph>{};
  final Map<AnimationEvaluator, AnimationRenderer> _nestedRenderers =
      <AnimationEvaluator, AnimationRenderer>{};
  final Map<StateMachineRunner, Set<int>> _hoveredNodesByRunner =
      <StateMachineRunner, Set<int>>{};
  final Map<StateMachineRunner, Set<int>> _pressedNodesByRunner =
      <StateMachineRunner, Set<int>>{};
  final Map<StateMachineRunner, Set<int>> _draggedNodesByRunner =
      <StateMachineRunner, Set<int>>{};
  final Map<StateMachineRunner, Set<(int, int)>> _dragAlignedNodesByRunner =
      <StateMachineRunner, Set<(int, int)>>{};

  Map<String, ui.Image>? _activeImageOverrides;
  Set<String>? _activeHiddenNodeNames;
  Map<String, ui.Color>? _activeColorOverrides;
  ui.Color? _activeTextColorOverride;
  bool _disposed = false;

  /// Whether [dispose] has been called.
  bool get isDisposed => _disposed;

  int get _dynamicGeomPathCount {
    int count = 0;
    for (int i = 0; i < _dynamicGeomPaths.length; i++) {
      if (_dynamicGeomPaths[i] != null) count++;
    }
    return count;
  }

  /// Number of non-null reusable dynamic geometry paths currently retained.
  @visibleForTesting
  int get debugDynamicGeomPathCount => _dynamicGeomPathCount;

  /// Number of cached static-geometry dashed `ui.Path` entries.
  @visibleForTesting
  int get debugDashedPathCacheSize => _dashedPathCache.length;

  /// Number of cached UV-mesh `ui.ImageShader` entries.
  @visibleForTesting
  int get debugUvMeshShaderCacheSize => _uvMeshImageShaders.length;

  /// Cached UV-mesh `ui.ImageShader` for `(compIdx, nodeIdx)`, if any.
  @visibleForTesting
  ui.ImageShader? debugUvMeshShaderFor(int compIdx, int nodeIdx) =>
      _uvMeshImageShaders[(compIdx << 20) | nodeIdx]?.shader;

  /// Number of cached nested child renderers currently retained.
  @visibleForTesting
  int get debugNestedRendererCount => _nestedRenderers.length;

  /// Number of full stale-nested-state prune passes executed by this renderer.
  @visibleForTesting
  int get debugNestedPruneCount => _debugNestedPruneCount;

  /// Number of cached GPU, paragraph, path, and nested-renderer entries
  /// currently retained by this renderer (expected to be `0` after [dispose]).
  @visibleForTesting
  int get debugActiveResourceCount =>
      _paragraphCache.length +
      _prevFrameImages.length +
      _currFrameImages.length +
      _prevFrameShaders.length +
      _currFrameShaders.length +
      _prevFrameVertices.length +
      _currFrameVertices.length +
      _nestedRenderers.length +
      _hoveredNodesByRunner.length +
      _pressedNodesByRunner.length +
      _combinedStaticNodePaths.length +
      _trimmedPathCache.length +
      _dashedPathCache.length +
      _uvMeshImageShaders.length +
      _dynamicGeomPathCount +
      _motionPathCache.length;

  /// Releases cached `ui.Paragraph`s, transient per-frame GPU resources, and
  /// nested renderers owned by this [AnimationRenderer].
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (kFlutterMemoryAllocationsEnabled) {
      FlutterMemoryAllocations.instance.dispatchObjectDisposed(object: this);
    }
    for (final ui.Paragraph p in _paragraphCache.values) {
      p.dispose();
    }
    _paragraphCache.clear();
    for (final ui.Image img in _prevFrameImages) {
      img.dispose();
    }
    _prevFrameImages.clear();
    for (final ui.Image img in _currFrameImages) {
      img.dispose();
    }
    _currFrameImages.clear();
    for (final ui.Shader s in _prevFrameShaders) {
      s.dispose();
    }
    _prevFrameShaders.clear();
    for (final ui.Shader s in _currFrameShaders) {
      s.dispose();
    }
    _currFrameShaders.clear();
    for (final ({ui.Image image, ui.ImageShader shader}) entry
        in _uvMeshImageShaders.values) {
      entry.shader.dispose();
    }
    _uvMeshImageShaders.clear();
    for (final ui.Vertices v in _prevFrameVertices) {
      v.dispose();
    }
    _prevFrameVertices.clear();
    for (final ui.Vertices v in _currFrameVertices) {
      v.dispose();
    }
    _currFrameVertices.clear();
    for (final AnimationRenderer child in _nestedRenderers.values) {
      child.dispose();
    }
    _nestedRenderers.clear();
    _hoveredNodesByRunner.clear();
    _pressedNodesByRunner.clear();
    _draggedNodesByRunner.clear();
    _dragAlignedNodesByRunner.clear();
    _hasNestedStateSig = false;
    _lastNestedRendererCount = 0;
    _lastRunnerMapTotal = 0;
    _dynamicGeomPaths.fillRange(0, _dynamicGeomPaths.length, null);
    _combinedStaticNodePaths.clear();
    _trimmedPathCache.clear();
    _dashedPathCache.clear();
    _motionPathCache.clear();
  }

  void _rotateTransientFrameResources() {
    for (final ui.Image img in _prevFrameImages) {
      img.dispose();
    }
    _prevFrameImages
      ..clear()
      ..addAll(_currFrameImages);
    _currFrameImages.clear();

    for (final ui.Shader s in _prevFrameShaders) {
      s.dispose();
    }
    _prevFrameShaders
      ..clear()
      ..addAll(_currFrameShaders);
    _currFrameShaders.clear();

    for (final ui.Vertices v in _prevFrameVertices) {
      v.dispose();
    }
    _prevFrameVertices
      ..clear()
      ..addAll(_currFrameVertices);
    _currFrameVertices.clear();
  }

  AnimationRenderer _rendererForNested(AnimationEvaluator subEval) =>
      _nestedRenderers.putIfAbsent(
        subEval,
        () => AnimationRenderer._shared(
          animation: animation,
          evaluator: subEval,
          enableStaticSubtreeCaching: enableStaticSubtreeCaching,
          analysis: _analysis,
        ),
      );

  int get _runnerMapEntryTotal =>
      _hoveredNodesByRunner.length +
      _pressedNodesByRunner.length +
      _draggedNodesByRunner.length +
      _dragAlignedNodesByRunner.length;

  void _pruneStaleNestedState() {
    final int runnerMapTotal = _runnerMapEntryTotal;
    if (_nestedRenderers.isEmpty && runnerMapTotal == 0) {
      _hasNestedStateSig = false;
      return;
    }
    final int liveSig = evaluator.computeNestedRuntimeSignature();
    if (_hasNestedStateSig &&
        liveSig == _lastNestedStateSig &&
        _nestedRenderers.length == _lastNestedRendererCount &&
        runnerMapTotal == _lastRunnerMapTotal) {
      return;
    }
    _debugNestedPruneCount++;
    final Set<AnimationEvaluator> liveEvals = <AnimationEvaluator>{};
    final Set<StateMachineRunner> liveRunners = <StateMachineRunner>{
      if (evaluator.stateMachine != null) evaluator.stateMachine!,
    };
    evaluator.forEachLiveNestedRuntime((NestedPrecompRuntime nested) {
      liveEvals.add(nested.evaluator);
      liveRunners.add(nested.runner);
    });
    final List<AnimationEvaluator> deadEvals = <AnimationEvaluator>[
      for (final AnimationEvaluator e in _nestedRenderers.keys)
        if (!liveEvals.contains(e)) e,
    ];
    for (final AnimationEvaluator e in deadEvals) {
      _nestedRenderers.remove(e)?.dispose();
    }
    _hoveredNodesByRunner.removeWhere(
      (StateMachineRunner r, _) => !liveRunners.contains(r),
    );
    _pressedNodesByRunner.removeWhere(
      (StateMachineRunner r, _) => !liveRunners.contains(r),
    );
    _draggedNodesByRunner.removeWhere(
      (StateMachineRunner r, _) => !liveRunners.contains(r),
    );
    _dragAlignedNodesByRunner.removeWhere(
      (StateMachineRunner r, _) => !liveRunners.contains(r),
    );
    _lastNestedStateSig = liveSig;
    _hasNestedStateSig = true;
    _lastNestedRendererCount = _nestedRenderers.length;
    _lastRunnerMapTotal = _runnerMapEntryTotal;
  }

  /// Dispatches a pointer [event] at composition-space [localPoint] to all
  /// matching listener nodes (both standard `StateMachineListenerData` and
  /// ViewModel `VmListenerActionData` pointer targets) on [runner] and
  /// recursively into any visible nested precomp state machines and
  /// `ArtboardList` items, tracking per-runner hover state so
  /// `pointerEnter`/`pointerExit` fire cleanly at every nesting depth.
  bool dispatchPointerEvent(
    PointerListenerEvent event,
    ui.Offset localPoint,
    StateMachineRunner runner, {
    int compositionIndex = 0,
  }) {
    if (compositionIndex < 0 ||
        compositionIndex >= animation.data.compositions.length) {
      return false;
    }
    final _PointerDispatchTarget target = _PointerDispatchTarget(
      compositionIndex: compositionIndex,
      localPoint: localPoint,
      runner: runner,
    );
    if (event == PointerListenerEvent.pointerExit) {
      return _dispatchPointerExit(target);
    }
    final Set<int> hitNodes = _collectHitListenerNodes(
      compositionIndex,
      localPoint,
      runner.machine,
      runner.stateMachineIndex,
    ).toSet();
    final bool handledSelf = (event == PointerListenerEvent.pointerMove ||
            event == PointerListenerEvent.pointerEnter)
        ? _dispatchHoverPointerEvent(target, event, hitNodes)
        : _dispatchButtonPointerEvent(target, event, hitNodes);
    final bool handledNested = _forwardPointerToNestedChildren(target, event);
    return handledSelf || handledNested;
  }

  /// Paints composition [compositionIndex] at [currentFrame] onto [canvas].
  void paint(
    ui.Canvas canvas, {
    int compositionIndex = 0,
    double currentFrame = 0.0,
    double? clipOutPoint,
    ui.ColorFilter? globalColorFilter,
    double globalOpacity = 1.0,
    bool clipViewbox = true,
    Map<String, ui.Image>? imageOverrides,
    Set<String>? hiddenNodeNames,
    Map<String, ui.Color>? colorOverrides,
  }) {
    final VectorAnimationData data = animation.data;
    if (compositionIndex < 0 || compositionIndex >= data.compositions.length) {
      return;
    }
    if (_paintDepth == 0) {
      _rotateTransientFrameResources();
      _pruneStaleNestedState();
    }
    final Map<String, ui.Image>? prevImageOverrides = _activeImageOverrides;
    final Set<String>? prevHiddenNodeNames = _activeHiddenNodeNames;
    final Map<String, ui.Color>? prevColorOverrides = _activeColorOverrides;
    _activeImageOverrides =
        (imageOverrides != null && imageOverrides.isNotEmpty)
            ? imageOverrides
            : null;
    _activeHiddenNodeNames =
        (hiddenNodeNames != null && hiddenNodeNames.isNotEmpty)
            ? hiddenNodeNames
            : null;
    _activeColorOverrides =
        (colorOverrides != null && colorOverrides.isNotEmpty)
            ? colorOverrides
            : null;
    _paintDepth++;
    dev.Timeline.startSync('VANIM.paint');
    try {
      final CompositionData comp = data.compositions[compositionIndex];
      final double effectiveOut = clipOutPoint ?? data.outPoint;
      final bool needsGlobalLayer =
          globalColorFilter != null || globalOpacity < 0.9999;

      canvas.save();
      if (clipViewbox && comp.clipToBounds) {
        canvas.clipRect(ui.Rect.fromLTWH(0, 0, comp.width, comp.height));
      }
      if (needsGlobalLayer) {
        _configureLayerPaint(
          globalOpacity,
          CodecBlendMode.srcOver,
          colorFilter: globalColorFilter,
        );
        canvas.saveLayer(
          ui.Rect.fromLTWH(0, 0, comp.width, comp.height),
          _layerPaint,
        );
      }

      final _NodePaintPass rootPass = _NodePaintPass(
        frame: currentFrame,
        effectiveOutPoint: effectiveOut,
      );
      final List<int> roots = animation.rootNodesByComp[compositionIndex];
      for (int i = 0; i < roots.length; i++) {
        _paintNode(canvas, compositionIndex, roots[i], rootPass);
      }

      if (needsGlobalLayer) {
        canvas.restore();
      }
      canvas.restore();
    } finally {
      _paintDepth--;
      _activeImageOverrides = prevImageOverrides;
      _activeHiddenNodeNames = prevHiddenNodeNames;
      _activeColorOverrides = prevColorOverrides;
      dev.Timeline.finishSync();
    }
  }

  /// Hit-tests pointer coordinates [localPoint] (in composition space) against
  /// state machine listener target nodes (including ancestor transforms and
  /// group hit targets) and returns the first matching node index, or `-1`.
  int hitTestListenerNodes(
    ui.Offset localPoint,
    StateMachineData machine, {
    int compositionIndex = 0,
  }) {
    final List<int> hits = hitTestAllListenerNodes(
      localPoint,
      machine,
      compositionIndex: compositionIndex,
    );
    return hits.isEmpty ? -1 : hits.first;
  }

  /// Hit-tests pointer coordinates [localPoint] (in composition space) against
  /// all state machine listener target nodes (including `VmListenerActionData`
  /// pointer targets, `solo` active children, `image`/`precomp` bounds, skew,
  /// motion paths, `inFrame`/`outFrame`, and masks) and returns every matching
  /// unique node index.
  List<int> hitTestAllListenerNodes(
    ui.Offset localPoint,
    StateMachineData machine, {
    int compositionIndex = 0,
  }) {
    if (compositionIndex < 0 ||
        compositionIndex >= animation.data.compositions.length) {
      return const <int>[];
    }
    final int smIdx = animation.data.stateMachines.indexOf(machine);
    return _collectHitListenerNodes(
      compositionIndex,
      localPoint,
      machine,
      smIdx,
    );
  }

  bool _isNodeHiddenByName(NodeData node) {
    final Set<String>? hidden = _activeHiddenNodeNames;
    if (hidden == null) return false;
    final String? nName = animation.data.stringAt(node.nameId);
    return nName != null && hidden.contains(nName);
  }

  ui.Color? _resolveNodeColorOverride(NodeData node) {
    final Map<String, ui.Color>? overrides = _activeColorOverrides;
    if (overrides == null) return null;
    final String? nName = animation.data.stringAt(node.nameId);
    return nName != null ? overrides[nName] : null;
  }

  void _paintNode(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
  ) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    if (node.isMatteSource && !pass.drawingAsMatte) return;
    if (!_isNodeFrameActive(node, pass.frame, pass.effectiveOutPoint)) return;

    final EvaluatedNodeState st = evaluator.nodeStatesByComp[compIdx][nodeIdx];
    if (!st.visible || st.opacity * pass.inheritedOpacity <= 1e-4) return;
    if (_isNodeHiddenByName(node)) return;

    // Fast path: Replay cached ui.Picture for compiler-tagged static subtrees!
    final bool hasDynamicOverrides = _activeImageOverrides != null ||
        _activeHiddenNodeNames != null ||
        _activeColorOverrides != null ||
        evaluator.textRunOverrides.isNotEmpty;
    if (enableStaticSubtreeCaching &&
        !hasDynamicOverrides &&
        _staticSubtreeEligibleByComp[compIdx][nodeIdx] &&
        !pass.drawingAsMatte &&
        pass.inheritedOpacity >= 0.9999 &&
        pass.inheritedBlendMode == CodecBlendMode.srcOver &&
        node.matteMode == MatteMode.none) {
      final int cacheKey = (compIdx << 20) | nodeIdx;
      ui.Picture? cached = animation.staticSubtreePictures[cacheKey];
      if (cached == null) {
        final ui.PictureRecorder rec = ui.PictureRecorder();
        final ui.Canvas recCanvas = ui.Canvas(rec);
        _paintNodeUncached(
          recCanvas,
          compIdx,
          nodeIdx,
          _NodePaintPass(
            frame: pass.frame,
            effectiveOutPoint: pass.effectiveOutPoint,
          ),
        );
        cached = rec.endRecording();
        animation.staticSubtreePictures[cacheKey] = cached;
      }
      canvas.drawPicture(cached);
      return;
    }

    _paintNodeUncached(canvas, compIdx, nodeIdx, pass);
  }

  ({
    bool useCachedBlurredShape,
    double? directMaskBlurSigma,
    ui.ImageFilter? imgFilter,
    ui.ColorFilter? colFilter,
  }) _resolveNodeFiltersAndBlur(
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
    CodecBlendMode effectiveBlendMode,
  ) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    // Pre-baked static blurred sprite cache: static-geometry, static-paint,
    // static-blur leaf fill shapes under animated transforms (e.g., Rive
    // Rewards closed chest Idle shadow) are rasterized once into a `ui.Image`
    // and drawn with hardware bilinear filtering so smooth ancestor scale
    // changes never cross Impeller's discrete blur-pass thresholds.
    final bool useCachedBlurredShape = pass.inheritedMaskBlurSigma == null &&
        effectiveBlendMode == CodecBlendMode.srcOver &&
        _activeColorOverrides == null &&
        _canCacheBlurredShapeByComp[compIdx][nodeIdx];

    // Fast path for single-fill isotropic Gaussian blur / Rive Feather.
    final double? directMaskBlurSigma = useCachedBlurredShape
        ? null
        : _resolveDirectMaskBlurSigma(
            compIdx,
            nodeIdx,
            pass,
            effectiveBlendMode,
          );
    final ui.ImageFilter? imgFilter =
        (useCachedBlurredShape || directMaskBlurSigma != null)
            ? null
            : _buildNodeImageFilter(node);
    final ui.ColorFilter? colFilter = _buildNodeColorFilter(
      node,
      skipTint: animation.tintEffectProgram != null,
    );
    return (
      useCachedBlurredShape: useCachedBlurredShape,
      directMaskBlurSigma: directMaskBlurSigma,
      imgFilter: imgFilter,
      colFilter: colFilter,
    );
  }

  _NodeDrawPlan _prepareNodeDrawPlan(
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
  ) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    final EvaluatedNodeState st = evaluator.nodeStatesByComp[compIdx][nodeIdx];
    final CodecBlendMode effectiveBlendMode =
        _resolveEffectiveBlendMode(node, pass);
    final (
      :bool useCachedBlurredShape,
      :double? directMaskBlurSigma,
      :ui.ImageFilter? imgFilter,
      :ui.ColorFilter? colFilter,
    ) = _resolveNodeFiltersAndBlur(compIdx, nodeIdx, pass, effectiveBlendMode);

    final bool hasFilter = imgFilter != null || colFilter != null;
    final bool canFoldOpacity = !hasFilter &&
        (_canFoldOpacityByComp[compIdx][nodeIdx] ||
            useCachedBlurredShape ||
            (directMaskBlurSigma != null && node.paintIds.length == 1));
    final bool canFoldBlend = !hasFilter &&
        !useCachedBlurredShape &&
        node.masks.isEmpty &&
        _canFoldBlendByComp[compIdx][nodeIdx];
    final double combinedOpacity =
        (st.opacity * pass.inheritedOpacity).clamp(0.0, 1.0);
    final bool hasTranslucentMask = _hasTranslucentMask(node.masks);
    final bool needsOpacityLayer = !canFoldOpacity && combinedOpacity < 0.9999;
    final bool needsBlendLayer =
        !canFoldBlend && effectiveBlendMode != CodecBlendMode.srcOver;
    final bool effectiveNeedsLayer =
        hasFilter || hasTranslucentMask || needsOpacityLayer || needsBlendLayer;

    return _NodeDrawPlan(
      effectiveBlendMode: effectiveBlendMode,
      useCachedBlurredShape: useCachedBlurredShape,
      directMaskBlurSigma: directMaskBlurSigma,
      effectiveMaskBlurSigma:
          directMaskBlurSigma ?? pass.inheritedMaskBlurSigma,
      effectiveColorOverride:
          _resolveNodeColorOverride(node) ?? pass.inheritedColorOverride,
      imgFilter: imgFilter,
      colFilter: colFilter,
      combinedOpacity: combinedOpacity,
      effectiveNeedsLayer: effectiveNeedsLayer,
      childInheritedOpacity:
          !effectiveNeedsLayer && canFoldOpacity ? combinedOpacity : 1.0,
      childInheritedBlendMode: !effectiveNeedsLayer && canFoldBlend
          ? effectiveBlendMode
          : CodecBlendMode.srcOver,
      hasTranslucentMask: hasTranslucentMask,
      combinedMask:
          hasTranslucentMask ? null : _buildCombinedMaskPath(compIdx, nodeIdx),
    );
  }

  bool _tryPaintRedirectedNode(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
  ) {
    final CompositionData comp = animation.data.compositions[compIdx];
    final NodeData node = comp.nodes[nodeIdx];
    if (_liveInnerFeatherEffectId(node) != null && !pass.drawingAsMatte) {
      _paintLiveInnerFeatherNode(canvas, compIdx, nodeIdx, pass);
      return true;
    }
    if (!pass.ignoreMatte &&
        node.matteMode != MatteMode.none &&
        node.matteSourceNodeIndex >= 0 &&
        node.matteSourceNodeIndex < comp.nodes.length) {
      _paintNodeWithMatte(canvas, compIdx, nodeIdx, pass);
      return true;
    }
    if (!pass.ignorePostEffects &&
        animation.tintEffectProgram != null &&
        _paintNodeWithGlslTint(canvas, compIdx, nodeIdx, pass)) {
      return true;
    }
    return false;
  }

  void _paintNodeUncached(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
  ) {
    if (_tryPaintRedirectedNode(canvas, compIdx, nodeIdx, pass)) return;
    if (!pass.ignorePostEffects) {
      _paintDropShadow(canvas, compIdx, nodeIdx, pass);
    }

    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    final EvaluatedNodeState st = evaluator.nodeStatesByComp[compIdx][nodeIdx];
    final _NodeDrawPlan plan = _prepareNodeDrawPlan(compIdx, nodeIdx, pass);
    final bool isIdentityTransform = _isIdentityNodeTransform(node, st);
    final bool needsCanvasSave =
        !isIdentityTransform || plan.combinedMask != null;
    if (needsCanvasSave) {
      canvas.save();
      if (!isIdentityTransform) {
        _applyNodeTransform(canvas, node, st);
      }
    }

    final bool clipBeforeLayer =
        plan.combinedMask != null && plan.imgFilter != null;
    if (clipBeforeLayer) {
      canvas.clipPath(plan.combinedMask!);
    }

    ui.Rect? layerBounds;
    if (plan.effectiveNeedsLayer) {
      layerBounds = _estimateNodeLocalBounds(
        compIdx,
        nodeIdx,
        pass,
        includeBlurInflation:
            plan.imgFilter != null || plan.directMaskBlurSigma != null,
      );
      _configureLayerPaint(
        plan.combinedOpacity,
        plan.effectiveBlendMode,
        imageFilter: plan.imgFilter,
        colorFilter: plan.colFilter,
      );
      canvas.saveLayer(layerBounds, _layerPaint);
    }

    if (plan.combinedMask != null && !clipBeforeLayer) {
      canvas.clipPath(plan.combinedMask!);
    }

    _paintNodePayload(canvas, compIdx, nodeIdx, pass, plan);
    _paintNodeChildren(canvas, compIdx, nodeIdx, pass, plan);

    if (plan.hasTranslucentMask) {
      _applyTranslucentMasks(canvas, compIdx, nodeIdx, layerBounds);
    }
    if (plan.effectiveNeedsLayer) {
      canvas.restore();
    }
    if (needsCanvasSave) {
      canvas.restore();
    }
  }

  void _paintNodeChildren(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
    _NodeDrawPlan plan,
  ) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    if (node.kind == NodeKind.solo) return;
    final List<int> kids = animation.childrenByComp[compIdx][nodeIdx];
    if (kids.isEmpty) return;
    final _NodePaintPass childPass = pass.matchesChild(
      inheritedOpacity: plan.childInheritedOpacity,
      inheritedBlendMode: plan.childInheritedBlendMode,
      inheritedMaskBlurSigma: plan.effectiveMaskBlurSigma,
      inheritedColorOverride: plan.effectiveColorOverride,
    )
        ? pass
        : _NodePaintPass(
            frame: pass.frame,
            effectiveOutPoint: pass.effectiveOutPoint,
            drawingAsMatte: pass.drawingAsMatte,
            inheritedOpacity: plan.childInheritedOpacity,
            inheritedBlendMode: plan.childInheritedBlendMode,
            inheritedMaskBlurSigma: plan.effectiveMaskBlurSigma,
            inheritedColorOverride: plan.effectiveColorOverride,
          );
    for (int i = 0; i < kids.length; i++) {
      _paintNode(canvas, compIdx, kids[i], childPass);
    }
  }

  void _paintNestedRuntime(ui.Canvas canvas, NestedPrecompRuntime nested) {
    _rendererForNested(nested.evaluator).paint(
      canvas,
      compositionIndex: nested.targetCompositionIndex,
      currentFrame: 0.0,
      clipOutPoint: animation.data.outPoint,
      imageOverrides: _activeImageOverrides,
      hiddenNodeNames: _activeHiddenNodeNames,
      colorOverrides: _activeColorOverrides,
    );
  }

  ({int? animIdx, AnimationClipData? clip}) _resolvePrecompRemapClip(
    NodeData node,
  ) {
    final List<AnimationClipData> anims = animation.data.animations;
    if (node.precompAnimationIndex != kNoResourceId &&
        node.precompAnimationIndex >= 0 &&
        node.precompAnimationIndex < anims.length) {
      return (
        animIdx: node.precompAnimationIndex,
        clip: anims[node.precompAnimationIndex],
      );
    }
    for (int ci = 0; ci < anims.length; ci++) {
      if (anims[ci].compositionIndex == node.precompIndex) {
        return (animIdx: ci, clip: anims[ci]);
      }
    }
    return (animIdx: null, clip: null);
  }

  void _paintPrecompNode(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
  ) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    if (node.precompIndex >= animation.data.compositions.length) return;
    final NestedPrecompRuntime? nested =
        evaluator.nestedInstanceFor(compIdx, nodeIdx);
    if (nested != null) {
      _paintNestedRuntime(canvas, nested);
      return;
    }
    final EvaluatedNodeState st = evaluator.nodeStatesByComp[compIdx][nodeIdx];
    final (:int? animIdx, :AnimationClipData? clip) = st.timeRemapSeconds.isNaN
        ? (animIdx: null, clip: null)
        : _resolvePrecompRemapClip(node);
    final double subFrame;
    if (st.timeRemapSeconds.isNaN) {
      subFrame = pass.frame - node.precompStartTime;
    } else {
      final double childFps =
          (clip != null && clip.fps > 0.0) ? clip.fps : animation.data.fps;
      final double rawRemap =
          (clip?.inPoint ?? 0.0) + st.timeRemapSeconds * childFps;
      final double nearest = rawRemap.roundToDouble();
      subFrame = (rawRemap - nearest).abs() < 1e-4 ? nearest : rawRemap;
    }
    final double lastCompFrame =
        evaluator.lastEvaluatedFrame(node.precompIndex);
    final int lastCompAnim =
        evaluator.lastEvaluatedAnimation(node.precompIndex);
    if (lastCompFrame.isNaN ||
        (subFrame - lastCompFrame).abs() > 1e-4 ||
        (animIdx != null && lastCompAnim != animIdx)) {
      evaluator.evaluateComposition(
        node.precompIndex,
        subFrame,
        animationIndex: animIdx,
      );
    }
    paint(
      canvas,
      compositionIndex: node.precompIndex,
      currentFrame: subFrame,
      clipOutPoint: st.timeRemapSeconds.isNaN
          ? pass.effectiveOutPoint - node.precompStartTime
          : (clip?.outPoint ?? animation.data.outPoint),
      imageOverrides: _activeImageOverrides,
      hiddenNodeNames: _activeHiddenNodeNames,
      colorOverrides: _activeColorOverrides,
    );
  }

  int? _activeSoloChild(int compIdx, int nodeIdx) {
    final List<int> kids = animation.childrenByComp[compIdx][nodeIdx];
    final int activeSlot =
        evaluator.nodeStatesByComp[compIdx][nodeIdx].soloActiveChild;
    return activeSlot >= 0 && activeSlot < kids.length
        ? kids[activeSlot]
        : null;
  }

  _ShapeDrawStyle _resolveShapeDrawStyle(_NodeDrawPlan plan) {
    if (plan.childInheritedOpacity == 1.0 &&
        plan.childInheritedBlendMode == CodecBlendMode.srcOver &&
        plan.effectiveMaskBlurSigma == null &&
        plan.effectiveColorOverride == null) {
      return _ShapeDrawStyle.kDefault;
    }
    return _ShapeDrawStyle(
      opacityScale: plan.childInheritedOpacity,
      blendModeOverride: plan.childInheritedBlendMode,
      maskBlurSigma: plan.effectiveMaskBlurSigma,
      colorOverride: plan.effectiveColorOverride,
    );
  }

  void _paintNodePayload(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
    _NodeDrawPlan plan,
  ) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    switch (node.kind) {
      case NodeKind.shape:
        if (plan.useCachedBlurredShape) {
          _paintCachedBlurredShape(
            canvas,
            compIdx,
            nodeIdx,
            plan.childInheritedOpacity,
          );
        } else {
          _paintShapeNode(
            canvas,
            compIdx,
            nodeIdx,
            _resolveShapeDrawStyle(plan),
          );
        }
      case NodeKind.image:
        _paintImageNode(
          canvas,
          compIdx,
          nodeIdx,
          node,
          _resolveShapeDrawStyle(plan),
        );
      case NodeKind.text:
        final ui.Color? prevTextColor = _activeTextColorOverride;
        _activeTextColorOverride = plan.effectiveColorOverride;
        try {
          _paintTextNode(canvas, node, compIdx, nodeIdx);
        } finally {
          _activeTextColorOverride = prevTextColor;
        }
      case NodeKind.precomp:
        _paintPrecompNode(canvas, compIdx, nodeIdx, pass);
      case NodeKind.solo:
        final int? activeChild = _activeSoloChild(compIdx, nodeIdx);
        if (activeChild != null) {
          final _NodePaintPass soloPass = pass.matchesChild(
            inheritedOpacity: 1.0,
            inheritedBlendMode: CodecBlendMode.srcOver,
            inheritedMaskBlurSigma: null,
            inheritedColorOverride: plan.effectiveColorOverride,
          )
              ? pass
              : _NodePaintPass(
                  frame: pass.frame,
                  effectiveOutPoint: pass.effectiveOutPoint,
                  drawingAsMatte: pass.drawingAsMatte,
                  inheritedColorOverride: plan.effectiveColorOverride,
                );
          _paintNode(canvas, compIdx, activeChild, soloPass);
        }
      case NodeKind.group:
        final List<NestedPrecompRuntime>? listItems =
            evaluator.artboardListItemsFor(compIdx, nodeIdx);
        if (listItems != null) {
          for (final NestedPrecompRuntime item in listItems) {
            _paintNestedRuntime(canvas, item);
          }
        }
      case NodeKind.nullNode:
      case NodeKind.bone:
        break;
    }
  }
}
