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

/// Paints an evaluated [CompiledAnimation] frame onto a Flutter [ui.Canvas].
final class AnimationRenderer {
  /// Creates an [AnimationRenderer].
  AnimationRenderer({
    required this.animation,
    required this.evaluator,
    this.enableStaticSubtreeCaching = true,
  })  : _canFoldOpacityByComp = _computeOpacityFoldability(animation),
        _canFoldBlendByComp = _computeBlendFoldability(animation),
        _canCacheBlurredShapeByComp =
            _computeBlurredShapeCacheability(animation),
        _staticSubtreeEligibleByComp =
            _computeStaticSubtreeEligibility(animation),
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

  AnimationRenderer._shared({
    required this.animation,
    required this.evaluator,
    required this.enableStaticSubtreeCaching,
    required List<List<bool>> canFoldOpacityByComp,
    required List<List<bool>> canFoldBlendByComp,
    required List<List<bool>> canCacheBlurredShapeByComp,
    required List<List<bool>> staticSubtreeEligibleByComp,
  })  : _canFoldOpacityByComp = canFoldOpacityByComp,
        _canFoldBlendByComp = canFoldBlendByComp,
        _canCacheBlurredShapeByComp = canCacheBlurredShapeByComp,
        _staticSubtreeEligibleByComp = staticSubtreeEligibleByComp,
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

  bool _disposed = false;

  /// Whether [dispose] has been called.
  bool get isDisposed => _disposed;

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
    _combinedStaticNodePaths.clear();
    _trimmedPathCache.clear();
    _motionPathCache.clear();
  }

  static List<List<bool>> _computeStaticSubtreeEligibility(
    CompiledAnimation anim,
  ) {
    final VectorAnimationData data = anim.data;
    double minIn = data.inPoint;
    double maxOut = data.outPoint;
    for (final AnimationClipData clip in data.animations) {
      if (clip.inPoint < minIn) minIn = clip.inPoint;
      if (clip.outPoint > maxOut) maxOut = clip.outPoint;
    }
    return List<List<bool>>.generate(data.compositions.length, (int ci) {
      final List<NodeData> nodes = data.compositions[ci].nodes;
      final List<List<int>> kidsByNode = anim.childrenByComp[ci];
      final List<bool> fullSpan = List<bool>.filled(nodes.length, false);
      final List<bool> visited = List<bool>.filled(nodes.length, false);

      bool checkFullSpan(int idx) {
        if (visited[idx]) return fullSpan[idx];
        visited[idx] = true;
        final NodeData n = nodes[idx];
        bool ok = n.inFrame <= minIn + 1e-4 && n.outFrame >= maxOut - 1e-4;
        if (ok) {
          for (final int kid in kidsByNode[idx]) {
            if (!checkFullSpan(kid)) {
              ok = false;
              break;
            }
          }
        }
        return fullSpan[idx] = ok;
      }

      return List<bool>.generate(
        nodes.length,
        (int i) => nodes[i].isStaticSubtree && checkFullSpan(i),
      );
    });
  }

  static List<List<bool>> _computeOpacityFoldability(CompiledAnimation anim) {
    final List<CompositionData> comps = anim.data.compositions;
    return List<List<bool>>.generate(comps.length, (int ci) {
      final List<NodeData> nodes = comps[ci].nodes;
      final List<List<int>> kidsByNode = anim.childrenByComp[ci];
      final List<bool> memo = List<bool>.filled(nodes.length, false);
      final List<bool> visited = List<bool>.filled(nodes.length, false);

      bool canFold(int idx) {
        if (visited[idx]) return memo[idx];
        visited[idx] = true;
        final NodeData n = nodes[idx];
        if (n.blendMode != CodecBlendMode.srcOver ||
            n.matteMode != MatteMode.none ||
            n.isMatteSource) {
          return memo[idx] = false;
        }
        for (final int fxId in n.effectIds) {
          if (fxId < anim.data.effects.length) {
            final EffectKind k = anim.data.effects[fxId].kind;
            if (k == EffectKind.gaussianBlur ||
                k == EffectKind.dropShadow ||
                k == EffectKind.colorMatrix ||
                k == EffectKind.tint ||
                k == EffectKind.fillOverlay ||
                k == EffectKind.repeater) {
              return memo[idx] = false;
            }
          }
        }
        final List<int> kids = kidsByNode[idx];
        if (n.kind == NodeKind.shape) {
          return memo[idx] = kids.isEmpty && n.paintIds.length == 1;
        }
        if (n.kind == NodeKind.image) {
          return memo[idx] = kids.isEmpty && n.geometryIds.isEmpty;
        }
        if (n.kind == NodeKind.group && kids.length == 1) {
          return memo[idx] = canFold(kids.first);
        }
        return memo[idx] = false;
      }

      for (int i = 0; i < nodes.length; i++) {
        canFold(i);
      }
      return memo;
    });
  }

  static List<List<bool>> _computeBlendFoldability(CompiledAnimation anim) {
    final List<CompositionData> comps = anim.data.compositions;
    return List<List<bool>>.generate(comps.length, (int ci) {
      final List<NodeData> nodes = comps[ci].nodes;
      final List<List<int>> kidsByNode = anim.childrenByComp[ci];
      final List<bool> memo = List<bool>.filled(nodes.length, false);
      final List<bool> visited = List<bool>.filled(nodes.length, false);

      bool canFold(int idx, {bool isRoot = true}) {
        if (isRoot && visited[idx]) return memo[idx];
        final NodeData n = nodes[idx];
        if ((!isRoot && n.blendMode != CodecBlendMode.srcOver) ||
            n.matteMode != MatteMode.none ||
            n.isMatteSource ||
            n.masks.isNotEmpty) {
          if (isRoot) {
            visited[idx] = true;
            memo[idx] = false;
          }
          return false;
        }
        for (final int fxId in n.effectIds) {
          if (fxId < anim.data.effects.length) {
            final EffectData fx = anim.data.effects[fxId];
            final EffectKind k = fx.kind;
            // Do not fold non-srcOver blend modes directly onto a `MaskFilter.blur`
            // `drawPath`: Impeller silently drops small/medium arbitrary Bezier
            // paths when advanced BlendModes (e.g. `lighten`, `softLight`) are
            // combined with `MaskFilter.blur` without a `saveLayer`.
            if (k == EffectKind.gaussianBlur ||
                k == EffectKind.dropShadow ||
                k == EffectKind.colorMatrix ||
                k == EffectKind.tint ||
                k == EffectKind.fillOverlay ||
                k == EffectKind.repeater) {
              if (isRoot) {
                visited[idx] = true;
                memo[idx] = false;
              }
              return false;
            }
          }
        }
        final List<int> kids = kidsByNode[idx];
        bool ok = false;
        if (n.kind == NodeKind.shape) {
          if (kids.isEmpty && n.paintIds.length == 1) {
            final int pid = n.paintIds.first;
            ok = pid < anim.data.paints.length &&
                anim.data.paints[pid].blendMode == CodecBlendMode.srcOver;
          }
        } else if (n.kind == NodeKind.image) {
          ok = kids.isEmpty && n.geometryIds.isEmpty;
        } else if (n.kind == NodeKind.group && kids.length == 1) {
          ok = canFold(kids.first, isRoot: false);
        }
        if (isRoot) {
          visited[idx] = true;
          memo[idx] = ok;
        }
        return ok;
      }

      for (int i = 0; i < nodes.length; i++) {
        canFold(i);
      }
      return memo;
    });
  }

  static List<List<bool>> _computeBlurredShapeCacheability(
    CompiledAnimation anim,
  ) {
    final VectorAnimationData data = anim.data;
    final List<CompositionData> comps = data.compositions;
    if (data.effects.isEmpty) {
      return List<List<bool>>.generate(
        comps.length,
        (int ci) => List<bool>.filled(comps[ci].nodes.length, false),
      );
    }

    final Set<int> animatedEffects = <int>{};
    final Set<int> animatedGeoms = <int>{
      for (final GeometrySkinData s in data.skins) s.geometryId,
    };
    final Set<int> animatedPaints = <int>{};
    final Set<int> animatedShaders = <int>{};
    final List<Set<int>> animTfNodesByComp = List<Set<int>>.generate(
      comps.length,
      (_) => <int>{},
    );

    for (final AnimationClipData clip in data.animations) {
      for (final TrackData tr in clip.tracks) {
        switch (tr.targetKind) {
          case TrackTargetKind.effect:
            animatedEffects.add(tr.targetId);
          case TrackTargetKind.geometry:
            animatedGeoms.add(tr.targetId);
          case TrackTargetKind.paint:
            animatedPaints.add(tr.targetId);
          case TrackTargetKind.shader:
            animatedShaders.add(tr.targetId);
          case TrackTargetKind.node:
            if (tr.compositionIndex < comps.length) {
              switch (tr.property) {
                case AnimatedProperty.positionX:
                case AnimatedProperty.positionY:
                case AnimatedProperty.position:
                case AnimatedProperty.anchor:
                case AnimatedProperty.scale:
                case AnimatedProperty.scaleX:
                case AnimatedProperty.scaleY:
                case AnimatedProperty.rotation:
                case AnimatedProperty.skew:
                case AnimatedProperty.skewAxis:
                case AnimatedProperty.affineMatrix:
                case AnimatedProperty.motionPathProgress:
                case AnimatedProperty.flexOffsetX:
                case AnimatedProperty.flexOffsetY:
                  animTfNodesByComp[tr.compositionIndex].add(tr.targetId);
                default:
                  break;
              }
            }
          default:
            break;
        }
      }
    }
    for (final FollowPathConstraintData fp in data.followPaths) {
      if (fp.compositionIndex < comps.length) {
        animTfNodesByComp[fp.compositionIndex].add(fp.ownerNodeIndex);
      }
    }
    for (final StateMachineData sm in data.stateMachines) {
      if (sm.compositionIndex < comps.length) {
        for (final StateMachineListenerData l in sm.listeners) {
          if (l.alignTargetNodeIndex != kNoResourceId) {
            animTfNodesByComp[sm.compositionIndex].add(l.alignTargetNodeIndex);
          }
        }
      }
    }
    for (final LiveConstraintData lc in data.liveConstraints) {
      if (lc.compositionIndex < comps.length) {
        animTfNodesByComp[lc.compositionIndex].add(lc.ownerNodeIndex);
        if (lc.kind != LiveConstraintKind.joystickHandle &&
            lc.secondaryNodeIndex != kNoResourceId) {
          animTfNodesByComp[lc.compositionIndex].add(lc.secondaryNodeIndex);
        }
      }
    }
    for (final LiveFlexNodeData lf in data.liveFlexNodes) {
      if (lf.compositionIndex < comps.length) {
        animTfNodesByComp[lf.compositionIndex].add(lf.nodeIndex);
        if (lf.textNodeIndex >= 0) {
          animTfNodesByComp[lf.compositionIndex].add(lf.textNodeIndex);
        }
      }
      if (lf.rectGeometryIndex != kNoResourceId) {
        animatedGeoms.add(lf.rectGeometryIndex);
      }
    }
    for (final DataBindData db in data.dataBindings) {
      switch (db.targetKind) {
        case DataBindTargetKind.layoutWidth:
          animatedGeoms.add(db.targetId);
        case DataBindTargetKind.paintColor:
        case DataBindTargetKind.paintOpacity:
        case DataBindTargetKind.strokeThickness:
          animatedPaints.add(db.targetId);
        case DataBindTargetKind.shaderGradStartX:
        case DataBindTargetKind.shaderGradStartY:
        case DataBindTargetKind.shaderGradEndX:
        case DataBindTargetKind.shaderGradEndY:
        case DataBindTargetKind.gradientStopColor:
        case DataBindTargetKind.gradientStopPos:
          animatedShaders.add(db.targetId);
        case DataBindTargetKind.nodeScaleX:
        case DataBindTargetKind.nodeScaleY:
        case DataBindTargetKind.nodePosX:
        case DataBindTargetKind.nodePosY:
        case DataBindTargetKind.nodeRotation:
        case DataBindTargetKind.nodeVisible:
        case DataBindTargetKind.soloActiveChild:
        case DataBindTargetKind.nestedInput:
          if (db.compositionIndex < comps.length) {
            animTfNodesByComp[db.compositionIndex].add(db.targetId);
          }
        case DataBindTargetKind.followPathDistance:
          if (db.targetId < data.followPaths.length) {
            final FollowPathConstraintData fp = data.followPaths[db.targetId];
            if (fp.compositionIndex < comps.length) {
              animTfNodesByComp[fp.compositionIndex].add(fp.ownerNodeIndex);
            }
          }
        case DataBindTargetKind.constraintStrength:
          if (db.targetId < data.liveConstraints.length) {
            final LiveConstraintData lc = data.liveConstraints[db.targetId];
            if (lc.compositionIndex < comps.length) {
              animTfNodesByComp[lc.compositionIndex].add(lc.ownerNodeIndex);
            }
          }
        default:
          break;
      }
    }

    return List<List<bool>>.generate(comps.length, (int ci) {
      final List<NodeData> nodes = comps[ci].nodes;
      final List<List<int>> kidsByNode = anim.childrenByComp[ci];
      final Set<int> animTfs = animTfNodesByComp[ci];
      final List<bool> out = List<bool>.filled(nodes.length, false);
      if (animTfs.isEmpty) return out;

      final List<bool> hasAnimAnc = List<bool>.filled(nodes.length, false);
      final List<bool> visited = List<bool>.filled(nodes.length, false);
      bool checkAnimAnc(int idx) {
        if (idx < 0 || idx >= nodes.length) return false;
        if (visited[idx]) return hasAnimAnc[idx];
        visited[idx] = true;
        if (animTfs.contains(idx)) return hasAnimAnc[idx] = true;
        return hasAnimAnc[idx] = checkAnimAnc(nodes[idx].parentIndex);
      }

      for (int ni = 0; ni < nodes.length; ni++) {
        if (!checkAnimAnc(ni)) continue;
        final NodeData n = nodes[ni];
        if (n.kind != NodeKind.shape ||
            kidsByNode[ni].isNotEmpty ||
            n.masks.isNotEmpty ||
            n.matteMode != MatteMode.none ||
            n.isMatteSource ||
            n.blendMode != CodecBlendMode.srcOver ||
            n.geometryIds.isEmpty ||
            n.paintIds.length != 1 ||
            n.effectIds.length != 1) {
          continue;
        }
        final int fxId = n.effectIds.first;
        if (fxId >= data.effects.length || animatedEffects.contains(fxId)) {
          continue;
        }
        final EffectData fx = data.effects[fxId];
        if (fx.kind != EffectKind.gaussianBlur ||
            _isLiveInnerFeatherEffect(fx) ||
            fx.params.length < 2 ||
            fx.params[0] <= 0.05 ||
            (fx.params[0] - fx.params[1]).abs() >= 0.01) {
          continue;
        }
        final int pid = n.paintIds.first;
        if (pid >= data.paints.length || animatedPaints.contains(pid)) {
          continue;
        }
        final PaintData pd = data.paints[pid];
        if (pd.style != CodecPaintStyle.fill) continue;
        if (pd.shaderId != kNoResourceId &&
            animatedShaders.contains(pd.shaderId)) {
          continue;
        }
        bool geomsStatic = true;
        for (final int gid in n.geometryIds) {
          if (gid >= data.geometries.length ||
              animatedGeoms.contains(gid) ||
              data.geometries[gid].kind == GeometryKind.morphPath ||
              data.geometries[gid].kind == GeometryKind.uvMesh) {
            geomsStatic = false;
            break;
          }
        }
        if (geomsStatic) {
          out[ni] = true;
        }
      }
      return out;
    });
  }

  /// Decoded animation asset.
  final CompiledAnimation animation;

  /// Active frame state evaluator.
  final AnimationEvaluator evaluator;

  /// Whether nodes marked `isStaticSubtree` are recorded once into a
  /// `ui.Picture` and replayed in $O(1)$ on subsequent frames.
  final bool enableStaticSubtreeCaching;

  final ui.Paint _scratchPaint = ui.Paint()..isAntiAlias = true;
  final ui.Paint _layerPaint = ui.Paint();
  final Float64List _mat4 = Float64List(16);
  final Map<int, _CachedMotionPath> _motionPathCache =
      <int, _CachedMotionPath>{};
  final Map<int, ui.Paragraph> _paragraphCache = <int, ui.Paragraph>{};
  final Map<AnimationEvaluator, AnimationRenderer> _nestedRenderers =
      <AnimationEvaluator, AnimationRenderer>{};

  AnimationRenderer _rendererForNested(AnimationEvaluator subEval) =>
      _nestedRenderers.putIfAbsent(
        subEval,
        () => AnimationRenderer._shared(
          animation: animation,
          evaluator: subEval,
          enableStaticSubtreeCaching: enableStaticSubtreeCaching,
          canFoldOpacityByComp: _canFoldOpacityByComp,
          canFoldBlendByComp: _canFoldBlendByComp,
          canCacheBlurredShapeByComp: _canCacheBlurredShapeByComp,
          staticSubtreeEligibleByComp: _staticSubtreeEligibleByComp,
        ),
      );

  final Map<StateMachineRunner, Set<int>> _hoveredNodesByRunner =
      <StateMachineRunner, Set<int>>{};
  final Map<StateMachineRunner, Set<int>> _pressedNodesByRunner =
      <StateMachineRunner, Set<int>>{};

  void _pruneStaleNestedState() {
    if (_nestedRenderers.isEmpty &&
        _hoveredNodesByRunner.isEmpty &&
        _pressedNodesByRunner.isEmpty) {
      return;
    }
    final Set<AnimationEvaluator> liveEvals = <AnimationEvaluator>{};
    final Set<StateMachineRunner> liveRunners = <StateMachineRunner>{};
    if (evaluator.stateMachine != null) {
      liveRunners.add(evaluator.stateMachine!);
    }
    for (int ci = 0; ci < animation.data.compositions.length; ci++) {
      final List<NodeData> nodes = animation.data.compositions[ci].nodes;
      for (int ni = 0; ni < nodes.length; ni++) {
        final NodeData n = nodes[ni];
        if (n.kind == NodeKind.precomp) {
          final NestedPrecompRuntime? nested =
              evaluator.nestedInstanceFor(ci, ni);
          if (nested != null) {
            liveEvals.add(nested.evaluator);
            liveRunners.add(nested.runner);
          }
        } else if (n.kind == NodeKind.group) {
          final List<NestedPrecompRuntime>? items =
              evaluator.artboardListItemsFor(ci, ni);
          if (items != null) {
            for (final NestedPrecompRuntime item in items) {
              liveEvals.add(item.evaluator);
              liveRunners.add(item.runner);
            }
          }
        }
      }
    }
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
  }

  /// Transforms composition-space `(px, py)` into [nodeIdx]'s local coordinate
  /// space by inverting the exact forward node transform chain (including
  /// `motionPath`, `affineMatrix`, `skew`/`skewAxis`, `rotation`, `scale`, and
  /// `anchor`).
  (double, double) _toNodeLocal(
    int compositionIndex,
    int nodeIdx,
    double px,
    double py,
  ) {
    final CompositionData comp = animation.data.compositions[compositionIndex];
    final List<EvaluatedNodeState> states =
        evaluator.nodeStatesByComp[compositionIndex];
    final List<int> chain = <int>[];
    int cur = nodeIdx;
    while (cur >= 0 && cur < comp.nodes.length) {
      chain.add(cur);
      cur = comp.nodes[cur].parentIndex;
    }
    double x = px, y = py;
    for (int i = chain.length - 1; i >= 0; i--) {
      final int idx = chain[i];
      final (double a, double b, double c, double d, double tx, double ty) =
          _nodeLocalAffine(comp.nodes[idx], states[idx]);
      final double det = a * d - b * c;
      if (det.abs() > 1e-8) {
        final double dx = x - tx;
        final double dy = y - ty;
        final double invDet = 1.0 / det;
        x = (d * dx - c * dy) * invDet;
        y = (-b * dx + a * dy) * invDet;
      }
    }
    return (x, y);
  }

  bool _isNodeActiveAtFrame(int compositionIndex, NodeData node) {
    final double frame = evaluator.lastEvaluatedFrame(compositionIndex);
    if (frame.isNaN) return true;
    final double effectiveOut = animation.data.outPoint;
    final bool pastOut = node.outFrame >= effectiveOut - 1e-4
        ? frame > node.outFrame + 1e-4
        : frame >= node.outFrame;
    return frame >= node.inFrame && !pastOut;
  }

  bool _isHitChainVisible(
    int compositionIndex,
    int nid,
    ui.Offset localPoint,
  ) {
    final CompositionData comp = animation.data.compositions[compositionIndex];
    final List<EvaluatedNodeState> states =
        evaluator.nodeStatesByComp[compositionIndex];
    int cur = nid;
    while (cur >= 0 && cur < comp.nodes.length) {
      final NodeData n = comp.nodes[cur];
      if (!states[cur].visible || !_isNodeActiveAtFrame(compositionIndex, n)) {
        return false;
      }
      // Enforce ancestor clip masks (when an ancestor has masks AND geometries/children).
      if (cur != nid && n.masks.isNotEmpty) {
        final (double lx, double ly) =
            _toNodeLocal(compositionIndex, cur, localPoint.dx, localPoint.dy);
        final ui.Offset lp = ui.Offset(lx, ly);
        bool insideMask = false;
        bool hasRestrictingMask = false;
        for (final MaskData m in n.masks) {
          if (m.mode == MaskMode.none) continue;
          hasRestrictingMask = true;
          final bool inPath = _resolveGeometryPath(m.geometryId).contains(lp);
          final bool hit = m.inverted ? !inPath : inPath;
          if (hit) {
            insideMask = true;
            break;
          }
        }
        if (hasRestrictingMask && !insideMask) return false;
      }
      final int parentIdx = n.parentIndex;
      if (parentIdx >= 0 &&
          parentIdx < comp.nodes.length &&
          comp.nodes[parentIdx].kind == NodeKind.solo) {
        final List<int> soloKids =
            animation.childrenByComp[compositionIndex][parentIdx];
        final int activeSlot = states[parentIdx].soloActiveChild;
        if (activeSlot < 0 ||
            activeSlot >= soloKids.length ||
            soloKids[activeSlot] != cur) {
          return false;
        }
      }
      cur = parentIdx;
    }
    return true;
  }

  bool _hitTestSubtree(
    int compositionIndex,
    int nid,
    ui.Offset localPoint,
  ) {
    final CompositionData comp = animation.data.compositions[compositionIndex];
    final List<EvaluatedNodeState> states =
        evaluator.nodeStatesByComp[compositionIndex];
    final NodeData node = comp.nodes[nid];
    if (!states[nid].visible || !_isNodeActiveAtFrame(compositionIndex, node)) {
      return false;
    }
    final (double lx, double ly) =
        _toNodeLocal(compositionIndex, nid, localPoint.dx, localPoint.dy);
    final ui.Offset localPt = ui.Offset(lx, ly);
    // If this node has both masks and geometries/children, require point inside mask.
    if (node.masks.isNotEmpty && node.geometryIds.isNotEmpty) {
      bool insideMask = false;
      bool hasRestricting = false;
      for (final MaskData m in node.masks) {
        if (m.mode == MaskMode.none) continue;
        hasRestricting = true;
        final bool inPath =
            _resolveGeometryPath(m.geometryId).contains(localPt);
        if (m.inverted ? !inPath : inPath) {
          insideMask = true;
          break;
        }
      }
      if (hasRestricting && !insideMask) return false;
    }
    for (final int gid in node.geometryIds) {
      if (_resolveGeometryPath(gid).contains(localPt)) return true;
    }
    // LayoutComponents with clip masks act as hitboxes for their layout rect.
    if (node.geometryIds.isEmpty && node.masks.isNotEmpty) {
      for (final MaskData m in node.masks) {
        if (m.mode == MaskMode.none) continue;
        final bool inPath =
            _resolveGeometryPath(m.geometryId).contains(localPt);
        if (m.inverted ? !inPath : inPath) {
          return true;
        }
      }
    }
    if (node.kind == NodeKind.image &&
        node.imageWidth > 0.0 &&
        node.imageHeight > 0.0 &&
        lx >= 0.0 &&
        ly >= 0.0 &&
        lx <= node.imageWidth &&
        ly <= node.imageHeight) {
      return true;
    }
    if (node.kind == NodeKind.precomp &&
        node.precompIndex < animation.data.compositions.length) {
      final CompositionData sub =
          animation.data.compositions[node.precompIndex];
      if (lx >= 0.0 && ly >= 0.0 && lx <= sub.width && ly <= sub.height) {
        return true;
      }
    }
    final List<int> kids = animation.childrenByComp[compositionIndex][nid];
    if (node.kind == NodeKind.solo) {
      final int activeSlot = states[nid].soloActiveChild;
      if (activeSlot >= 0 && activeSlot < kids.length) {
        if (_hitTestSubtree(compositionIndex, kids[activeSlot], localPoint)) {
          return true;
        }
      }
    } else {
      for (final int childId in kids) {
        if (_hitTestSubtree(compositionIndex, childId, localPoint)) return true;
      }
    }
    return false;
  }

  bool _matchesArtboardFallback(
    CompositionData comp,
    int nid,
    ui.Offset localPoint,
  ) {
    final bool inArtboard = localPoint.dx >= 0.0 &&
        localPoint.dy >= 0.0 &&
        localPoint.dx <= comp.width &&
        localPoint.dy <= comp.height;
    if (!inArtboard) return false;
    if (nid == kNoResourceId) return true;
    // Only apply the full-artboard fallback to node 0 when node 0 is an
    // artboard root container group (not a concrete shape with its own bounds).
    if (nid == 0 && comp.nodes.isNotEmpty) {
      final NodeData root = comp.nodes[0];
      return root.kind == NodeKind.group &&
          root.parentIndex == -1 &&
          root.geometryIds.isEmpty;
    }
    return false;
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
    final CompositionData comp = animation.data.compositions[compositionIndex];

    if (event == PointerListenerEvent.pointerExit) {
      bool handled = false;
      final Set<int>? prevHovered = _hoveredNodesByRunner[runner];
      if (prevHovered != null && prevHovered.isNotEmpty) {
        for (final int nid in prevHovered.toList()) {
          runner.handlePointerEvent(PointerListenerEvent.pointerExit, nid);
          handled = true;
        }
        prevHovered.clear();
      }
      _pressedNodesByRunner[runner]?.clear();
      for (int nid = 0; nid < comp.nodes.length; nid++) {
        final NodeData n = comp.nodes[nid];
        if (n.kind == NodeKind.precomp) {
          final NestedPrecompRuntime? nested =
              evaluator.nestedInstanceFor(compositionIndex, nid);
          if (nested == null) continue;
          final AnimationRenderer childRenderer =
              _rendererForNested(nested.evaluator);
          if (childRenderer.dispatchPointerEvent(
            PointerListenerEvent.pointerExit,
            localPoint,
            nested.runner,
            compositionIndex: nested.targetCompositionIndex,
          )) {
            handled = true;
          }
        } else if (n.kind == NodeKind.group) {
          final List<NestedPrecompRuntime>? items =
              evaluator.artboardListItemsFor(compositionIndex, nid);
          if (items == null) continue;
          for (final NestedPrecompRuntime item in items) {
            final AnimationRenderer itemRenderer =
                _rendererForNested(item.evaluator);
            if (itemRenderer.dispatchPointerEvent(
              PointerListenerEvent.pointerExit,
              localPoint,
              item.runner,
              compositionIndex: item.targetCompositionIndex,
            )) {
              handled = true;
            }
          }
        }
      }
      return handled;
    }

    bool handled = false;
    // 1. Collect all pointer target node indices for this state machine
    final Set<int> targetNodes = <int>{
      for (final StateMachineListenerData l in runner.machine.listeners)
        if (l.listenEventNameId == kNoResourceId) l.targetNodeIndex,
      for (final VmListenerActionData va in animation.data.vmListenerActions)
        if (va.triggerKind == VmActionTriggerKind.pointer &&
            va.stateMachineIndex == runner.stateMachineIndex)
          va.targetNodeIndex,
    };

    final Set<int> hitNodes = <int>{};
    for (final int nid in targetNodes) {
      if (nid == kNoResourceId) {
        if (_matchesArtboardFallback(comp, nid, localPoint)) {
          hitNodes.add(nid);
        }
        continue;
      }
      if (nid < 0 || nid >= comp.nodes.length) continue;
      if (!_isHitChainVisible(compositionIndex, nid, localPoint)) continue;
      final bool hit = _hitTestSubtree(compositionIndex, nid, localPoint) ||
          _matchesArtboardFallback(comp, nid, localPoint);
      if (hit) hitNodes.add(nid);
    }

    void applyAlignListeners(PointerListenerEvent ev, int hitNid) {
      for (final StateMachineListenerData l in runner.machine.listeners) {
        if (l.listenEventNameId != kNoResourceId) continue;
        if (l.alignTargetNodeIndex == kNoResourceId) continue;
        if (l.targetNodeIndex == hitNid && l.event == ev) {
          final int alignNid = l.alignTargetNodeIndex;
          if (alignNid >= 0 && alignNid < comp.nodes.length) {
            final int pIdx = comp.nodes[alignNid].parentIndex;
            final (double px, double py) = pIdx >= 0
                ? _toNodeLocal(
                    compositionIndex,
                    pIdx,
                    localPoint.dx,
                    localPoint.dy,
                  )
                : (localPoint.dx, localPoint.dy);
            evaluator.setAlignedNodePosition(
                compositionIndex, alignNid, px, py);
            handled = true;
          }
        }
      }
    }

    if (event == PointerListenerEvent.pointerMove ||
        event == PointerListenerEvent.pointerEnter) {
      final Set<int> hovered =
          _hoveredNodesByRunner.putIfAbsent(runner, () => <int>{});
      for (final int prev in hovered.toList()) {
        if (!hitNodes.contains(prev)) {
          hovered.remove(prev);
          runner.handlePointerEvent(PointerListenerEvent.pointerExit, prev);
          handled = true;
        }
      }
      for (final int nid in hitNodes) {
        if (hovered.add(nid)) {
          runner.handlePointerEvent(PointerListenerEvent.pointerEnter, nid);
          applyAlignListeners(PointerListenerEvent.pointerEnter, nid);
          handled = true;
        }
        if (event == PointerListenerEvent.pointerMove) {
          runner.handlePointerEvent(PointerListenerEvent.pointerMove, nid);
          applyAlignListeners(PointerListenerEvent.pointerMove, nid);
          handled = true;
        }
      }
    } else {
      if (event == PointerListenerEvent.pointerDown) {
        _pressedNodesByRunner[runner] = Set<int>.of(hitNodes);
        if (hitNodes.isNotEmpty) {
          _hoveredNodesByRunner
              .putIfAbsent(runner, () => <int>{})
              .addAll(hitNodes);
        }
      }
      final Set<int>? pressedOnUp = event == PointerListenerEvent.pointerUp
          ? Set<int>.of(_pressedNodesByRunner[runner] ?? const <int>{})
          : null;
      if (event == PointerListenerEvent.pointerUp) {
        _pressedNodesByRunner[runner]?.clear();
      }
      for (final int nid in hitNodes) {
        runner.handlePointerEvent(event, nid);
        applyAlignListeners(event, nid);
        if (pressedOnUp != null && pressedOnUp.contains(nid)) {
          runner.handlePointerEvent(PointerListenerEvent.click, nid);
          applyAlignListeners(PointerListenerEvent.click, nid);
        }
        handled = true;
      }
    }

    // 2. Forward into visible live nested precomp state machines & ArtboardList items
    for (int nid = 0; nid < comp.nodes.length; nid++) {
      final NodeData n = comp.nodes[nid];
      if (n.kind == NodeKind.precomp) {
        if (!_isHitChainVisible(compositionIndex, nid, localPoint)) continue;
        final NestedPrecompRuntime? nested =
            evaluator.nestedInstanceFor(compositionIndex, nid);
        if (nested == null) continue;
        final (double lx, double ly) =
            _toNodeLocal(compositionIndex, nid, localPoint.dx, localPoint.dy);
        final AnimationRenderer childRenderer =
            _rendererForNested(nested.evaluator);
        if (childRenderer.dispatchPointerEvent(
          event,
          ui.Offset(lx, ly),
          nested.runner,
          compositionIndex: nested.targetCompositionIndex,
        )) {
          handled = true;
        }
        if (nested.runner.hasPendingFiredEvents) {
          for (final String evName in nested.runner.drainFiredEvents()) {
            if (runner.handleNestedEvent(nid, evName, bubbleToHost: true)) {
              handled = true;
            }
          }
        }
      } else if (n.kind == NodeKind.group) {
        final List<NestedPrecompRuntime>? items =
            evaluator.artboardListItemsFor(compositionIndex, nid);
        if (items == null || items.isEmpty) continue;
        if (!_isHitChainVisible(compositionIndex, nid, localPoint)) continue;
        final (double lx, double ly) =
            _toNodeLocal(compositionIndex, nid, localPoint.dx, localPoint.dy);
        for (final NestedPrecompRuntime item in items) {
          final AnimationRenderer itemRenderer =
              _rendererForNested(item.evaluator);
          if (itemRenderer.dispatchPointerEvent(
            event,
            ui.Offset(lx, ly),
            item.runner,
            compositionIndex: item.targetCompositionIndex,
          )) {
            handled = true;
          }
          if (item.runner.hasPendingFiredEvents) {
            for (final String evName in item.runner.drainFiredEvents()) {
              if (runner.handleNestedEvent(nid, evName, bubbleToHost: true)) {
                handled = true;
              }
            }
          }
        }
      }
    }
    return handled;
  }

  Map<String, ui.Image>? _activeImageOverrides;
  Set<String>? _activeHiddenNodeNames;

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
    _activeImageOverrides =
        (imageOverrides != null && imageOverrides.isNotEmpty)
            ? imageOverrides
            : null;
    _activeHiddenNodeNames =
        (hiddenNodeNames != null && hiddenNodeNames.isNotEmpty)
            ? hiddenNodeNames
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
        _layerPaint
          ..color = ui.Color.fromARGB(
            (globalOpacity * 255).round().clamp(0, 255),
            255,
            255,
            255,
          )
          ..blendMode = ui.BlendMode.srcOver
          ..colorFilter = globalColorFilter
          ..imageFilter = null;
        canvas.saveLayer(
          ui.Rect.fromLTWH(0, 0, comp.width, comp.height),
          _layerPaint,
        );
      }

      final List<int> roots = animation.rootNodesByComp[compositionIndex];
      for (int i = 0; i < roots.length; i++) {
        _paintNode(
          canvas,
          compositionIndex,
          roots[i],
          currentFrame,
          effectiveOutPoint: effectiveOut,
        );
      }

      if (needsGlobalLayer) {
        canvas.restore();
      }
      canvas.restore();
    } finally {
      _paintDepth--;
      _activeImageOverrides = prevImageOverrides;
      _activeHiddenNodeNames = prevHiddenNodeNames;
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
    final CompositionData comp = animation.data.compositions[compositionIndex];
    final int smIdx = animation.data.stateMachines.indexOf(machine);
    final List<int> candidateIds = <int>[
      for (final StateMachineListenerData l in machine.listeners)
        if (l.listenEventNameId == kNoResourceId) l.targetNodeIndex,
      if (smIdx >= 0)
        for (final VmListenerActionData va in animation.data.vmListenerActions)
          if (va.triggerKind == VmActionTriggerKind.pointer &&
              va.stateMachineIndex == smIdx)
            va.targetNodeIndex,
    ];
    if (candidateIds.isEmpty) return const <int>[];

    final List<int> hits = <int>[];
    final Set<int> checked = <int>{};
    for (final int nid in candidateIds) {
      if (!checked.add(nid)) continue;
      if (nid == kNoResourceId) {
        if (_matchesArtboardFallback(comp, nid, localPoint)) {
          hits.add(nid);
        }
        continue;
      }
      if (nid < 0 || nid >= comp.nodes.length) continue;
      if (!_isHitChainVisible(compositionIndex, nid, localPoint)) continue;
      if (_hitTestSubtree(compositionIndex, nid, localPoint) ||
          _matchesArtboardFallback(comp, nid, localPoint)) {
        hits.add(nid);
      }
    }
    return hits;
  }

  void _paintNode(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    double frame, {
    required double effectiveOutPoint,
    bool drawingAsMatte = false,
    double inheritedOpacity = 1.0,
    CodecBlendMode inheritedBlendMode = CodecBlendMode.srcOver,
    double? inheritedMaskBlurSigma,
  }) {
    final CompositionData comp = animation.data.compositions[compIdx];
    final NodeData node = comp.nodes[nodeIdx];
    if (node.isMatteSource && !drawingAsMatte) return;
    // Nodes whose lifespan extends to (or beyond) the composition/clip outPoint
    // remain visible at the terminal frame (`progress == 1.0` / oneShot end),
    // matching Lottie (`endFrame = op - 0.01`), Rive, SVGA, and SMIL SVG.
    // Nodes with an earlier cutoff still hide strictly at `frame >= outFrame`.
    final bool pastOut = node.outFrame >= effectiveOutPoint - 1e-4
        ? frame > node.outFrame + 1e-4
        : frame >= node.outFrame;
    if (frame < node.inFrame || pastOut) return;

    final EvaluatedNodeState st = evaluator.nodeStatesByComp[compIdx][nodeIdx];
    if (!st.visible || st.opacity * inheritedOpacity <= 1e-4) return;
    if (_activeHiddenNodeNames != null) {
      final String? nName = animation.data.stringAt(node.nameId);
      if (nName != null && _activeHiddenNodeNames!.contains(nName)) return;
    }

    // Fast path: Replay cached ui.Picture for compiler-tagged static subtrees!
    final bool hasDynamicOverrides =
        _activeImageOverrides != null || _activeHiddenNodeNames != null;
    if (enableStaticSubtreeCaching &&
        !hasDynamicOverrides &&
        _staticSubtreeEligibleByComp[compIdx][nodeIdx] &&
        !drawingAsMatte &&
        inheritedOpacity >= 0.9999 &&
        inheritedBlendMode == CodecBlendMode.srcOver &&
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
          frame,
          effectiveOutPoint: effectiveOutPoint,
        );
        cached = rec.endRecording();
        animation.staticSubtreePictures[cacheKey] = cached;
      }
      canvas.drawPicture(cached);
      return;
    }

    _paintNodeUncached(
      canvas,
      compIdx,
      nodeIdx,
      frame,
      effectiveOutPoint: effectiveOutPoint,
      drawingAsMatte: drawingAsMatte,
      inheritedOpacity: inheritedOpacity,
      inheritedBlendMode: inheritedBlendMode,
      inheritedMaskBlurSigma: inheritedMaskBlurSigma,
    );
  }

  void _paintNodeUncached(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    double frame, {
    required double effectiveOutPoint,
    bool ignoreMatte = false,
    bool ignorePostEffects = false,
    bool ignoreBlendMode = false,
    bool drawingAsMatte = false,
    double inheritedOpacity = 1.0,
    CodecBlendMode inheritedBlendMode = CodecBlendMode.srcOver,
    double? inheritedMaskBlurSigma,
  }) {
    final CompositionData comp = animation.data.compositions[compIdx];
    final NodeData node = comp.nodes[nodeIdx];
    final EvaluatedNodeState st = evaluator.nodeStatesByComp[compIdx][nodeIdx];
    final ui.Rect compBounds = ui.Rect.fromLTWH(0, 0, comp.width, comp.height);

    // Live inner-feather nodes (`EffectKind.gaussianBlur` with `intParams[0] == 1`)
    // construct the exact `evenOdd` complement + clipPath directly from the
    // live geometry (or split-gradient matte source) at paint time, supporting
    // skinned/morphed meshes, resizing LayoutComponents, and multi-path matte
    // shapes with zero offscreen `saveLayer`s.
    final int? liveInnerFxId = _liveInnerFeatherEffectId(node);
    if (liveInnerFxId != null && !drawingAsMatte) {
      _paintLiveInnerFeatherNode(
        canvas,
        compIdx,
        nodeIdx,
        frame,
        liveInnerFxId,
        effectiveOutPoint: effectiveOutPoint,
        inheritedOpacity: inheritedOpacity,
        inheritedBlendMode: inheritedBlendMode,
        ignoreBlendMode: ignoreBlendMode,
      );
      return;
    }

    // Handle track mattes (Alpha, AlphaInverted, Luma, LumaInverted)
    if (!ignoreMatte &&
        node.matteMode != MatteMode.none &&
        node.matteSourceNodeIndex >= 0 &&
        node.matteSourceNodeIndex < comp.nodes.length) {
      _paintNodeWithMatte(
        canvas,
        compIdx,
        nodeIdx,
        frame,
        compBounds,
        effectiveOutPoint: effectiveOutPoint,
      );
      return;
    }

    // Handle GPU GLSL Tint Shader (`shaders/tint_effect.frag`) when loaded
    if (!ignorePostEffects && animation.tintEffectProgram != null) {
      final int? tintFxId = _findNodeEffect(node, EffectKind.tint);
      if (tintFxId != null) {
        if (_paintNodeWithGlslTint(
          canvas,
          compIdx,
          nodeIdx,
          frame,
          compBounds,
          tintFxId,
          effectiveOutPoint: effectiveOutPoint,
          inheritedOpacity: inheritedOpacity,
          inheritedBlendMode: inheritedBlendMode,
        )) {
          return;
        }
      }
    }

    // Handle Drop Shadow effect behind the node
    if (!ignorePostEffects) {
      final int? shadowFxId = _findNodeEffect(node, EffectKind.dropShadow);
      if (shadowFxId != null) {
        final EffectData fx = animation.data.effects[shadowFxId];
        final EvaluatedEffectState fxState = evaluator.effectStates[shadowFxId];
        final Float32List p = fxState.params;
        final double dx = p.isNotEmpty ? p[0] : 2.0;
        final double dy = p.length > 1 ? p[1] : 2.0;
        final double sigma = p.length > 2 ? p[2] : 2.0;
        final int shadowArgb =
            fxState.colorOverride ?? fx.intParams?.firstOrNull ?? 0x80000000;
        final ui.Rect? parentBounds = _estimateNodeParentSpaceBounds(
          compIdx,
          nodeIdx,
          frame,
          effectiveOutPoint,
        );
        final ui.Rect shadowLayerBounds = parentBounds != null
            ? parentBounds.inflate(sigma * 3.5 + 2.0)
            : compBounds.inflate(dx.abs() + dy.abs() + sigma * 3.5 + 4.0);
        final CodecBlendMode effectiveShadowBlend =
            node.blendMode != CodecBlendMode.srcOver
                ? node.blendMode
                : inheritedBlendMode;
        canvas.save();
        canvas.translate(dx, dy);
        canvas.saveLayer(
          shadowLayerBounds,
          ui.Paint()
            ..blendMode = _toUiBlendMode(effectiveShadowBlend)
            ..colorFilter = ui.ColorFilter.mode(
              ui.Color(shadowArgb),
              ui.BlendMode.srcIn,
            )
            ..imageFilter = sigma > 0.05
                ? ui.ImageFilter.blur(
                    sigmaX: sigma,
                    sigmaY: sigma,
                    tileMode: ui.TileMode.decal,
                  )
                : null,
        );
        _paintNodeUncached(
          canvas,
          compIdx,
          nodeIdx,
          frame,
          effectiveOutPoint: effectiveOutPoint,
          ignoreMatte: ignoreMatte,
          ignorePostEffects: true,
          ignoreBlendMode: true,
          drawingAsMatte: drawingAsMatte,
          inheritedOpacity: inheritedOpacity,
          inheritedMaskBlurSigma: inheritedMaskBlurSigma,
        );
        canvas.restore();
        canvas.restore();
      }
    }

    final CodecBlendMode ownBlendMode =
        ignoreBlendMode ? CodecBlendMode.srcOver : node.blendMode;
    final CodecBlendMode effectiveBlendMode =
        ownBlendMode != CodecBlendMode.srcOver
            ? ownBlendMode
            : inheritedBlendMode;

    // Pre-baked static blurred sprite cache: static-geometry, static-paint,
    // static-blur leaf fill shapes under animated transforms (e.g., Rive
    // Rewards closed chest Idle shadow) are rasterized once into a `ui.Image`
    // and drawn with hardware bilinear filtering so smooth ancestor scale
    // changes never cross Impeller's discrete blur-pass thresholds.
    final bool useCachedBlurredShape = inheritedMaskBlurSigma == null &&
        effectiveBlendMode == CodecBlendMode.srcOver &&
        _canCacheBlurredShapeByComp[compIdx][nodeIdx];

    // Fast path for single-fill isotropic Gaussian blur / Rive Feather (e.g.
    // Lottie BlurEffect or Rive Feather with gradient/blendMode): applying
    // `MaskFilter.blur` directly on the paint avoids offscreen viewport
    // pre-clipping of large-sigma blurs and matches Rive path-coverage
    // feathering.
    double? directMaskBlurSigma;
    if (!useCachedBlurredShape &&
        inheritedMaskBlurSigma == null &&
        node.effectIds.length == 1 &&
        node.masks.isEmpty &&
        (effectiveBlendMode == CodecBlendMode.srcOver ||
            node.kind == NodeKind.shape ||
            _canFoldBlendByComp[compIdx][nodeIdx])) {
      final int fxId = node.effectIds.first;
      if (fxId < animation.data.effects.length &&
          animation.data.effects[fxId].kind == EffectKind.gaussianBlur) {
        final Float32List p = evaluator.effectStates[fxId].params;
        if (p.length >= 2 && p[0] > 0.05 && (p[0] - p[1]).abs() < 0.01) {
          if (_isSolidFillSubtree(compIdx, nodeIdx)) {
            directMaskBlurSigma = p[0];
          }
        }
      }
    }
    final double? effectiveMaskBlurSigma =
        directMaskBlurSigma ?? inheritedMaskBlurSigma;

    // Determine whether an offscreen saveLayer is required.
    // Fast path (PGO): fold dynamic opacity and non-srcOver blendMode directly
    // through single-leaf groups straight into the leaf shape/image Paint to
    // eliminate Canvas.saveLayer allocations!
    final ui.ImageFilter? imgFilter =
        (useCachedBlurredShape || directMaskBlurSigma != null)
            ? null
            : _buildNodeImageFilter(node);
    final ui.ColorFilter? colFilter = _buildNodeColorFilter(node,
        skipTint: animation.tintEffectProgram != null);
    final bool canFoldOpacity = (_canFoldOpacityByComp[compIdx][nodeIdx] ||
            useCachedBlurredShape ||
            (directMaskBlurSigma != null && node.paintIds.length == 1)) &&
        imgFilter == null &&
        colFilter == null;
    final bool canFoldBlend = _canFoldBlendByComp[compIdx][nodeIdx] &&
        !useCachedBlurredShape &&
        imgFilter == null &&
        colFilter == null &&
        node.masks.isEmpty;
    final double combinedOpacity =
        (st.opacity * inheritedOpacity).clamp(0.0, 1.0);
    final bool needsLayer = (!canFoldOpacity && combinedOpacity < 0.9999) ||
        (!canFoldBlend && effectiveBlendMode != CodecBlendMode.srcOver) ||
        imgFilter != null ||
        colFilter != null;

    // Build combined vector mask path once so it can be applied BEFORE a
    // blur-carrying saveLayer (matching Rive ClippingShape clipping outside
    // feathered paints) or after a plain layer. When any active mask is
    // translucent (`mask.opacity < 0.9999`), use an alpha-matte layer instead
    // of binary `canvas.clipPath` so partial mask opacity is honored.
    bool hasTranslucentMask = false;
    for (final MaskData mask in node.masks) {
      if (mask.mode != MaskMode.none && mask.opacity < 0.9999) {
        hasTranslucentMask = true;
        break;
      }
    }

    ui.Rect localMaskUniverse(ui.Path maskPath) {
      final (double, double, double, double, double, double) localAff =
          _nodeLocalAffine(node, st);
      final ui.Rect invComp = _inverseTransformRect(compBounds, localAff);
      final ui.Rect mb = maskPath.getBounds();
      ui.Rect uni = compBounds.expandToInclude(invComp);
      if (mb.isFinite && !mb.isEmpty) {
        uni = uni.expandToInclude(mb);
      }
      return uni.inflate(512.0);
    }

    ui.Path? combinedMask;
    if (node.masks.isNotEmpty && !hasTranslucentMask) {
      for (final MaskData mask in node.masks) {
        if (mask.mode == MaskMode.none) continue;
        ui.Path maskPath = _resolveGeometryPath(mask.geometryId);
        if (mask.inverted) {
          maskPath = ui.Path.combine(
            ui.PathOperation.difference,
            ui.Path()..addRect(localMaskUniverse(maskPath)),
            maskPath,
          );
        }
        if (combinedMask == null) {
          combinedMask = mask.mode == MaskMode.subtract
              ? ui.Path.combine(
                  ui.PathOperation.difference,
                  ui.Path()..addRect(localMaskUniverse(maskPath)),
                  maskPath,
                )
              : maskPath;
        } else {
          final ui.PathOperation op = switch (mask.mode) {
            MaskMode.add => ui.PathOperation.union,
            MaskMode.subtract => ui.PathOperation.difference,
            MaskMode.intersect => ui.PathOperation.intersect,
            MaskMode.difference => ui.PathOperation.xor,
            MaskMode.none => ui.PathOperation.union,
          };
          combinedMask = ui.Path.combine(op, combinedMask, maskPath);
        }
      }
    }

    final bool isIdentityTransform = _isIdentityNodeTransform(node, st);
    final bool needsCanvasSave = !isIdentityTransform || combinedMask != null;
    if (needsCanvasSave) {
      canvas.save();
      if (!isIdentityTransform) {
        _applyNodeTransform(canvas, node, st);
      }
    }

    final bool clipBeforeLayer = combinedMask != null && imgFilter != null;
    if (clipBeforeLayer) {
      canvas.clipPath(combinedMask);
    }

    final bool effectiveNeedsLayer = needsLayer || hasTranslucentMask;
    ui.Rect? layerBounds;
    if (effectiveNeedsLayer) {
      layerBounds = _estimateNodeLocalBounds(
        compIdx,
        nodeIdx,
        frame,
        effectiveOutPoint,
        includeBlurInflation: imgFilter != null || directMaskBlurSigma != null,
      );
      _layerPaint
        ..color = ui.Color.fromARGB(
          (combinedOpacity * 255).round().clamp(0, 255),
          255,
          255,
          255,
        )
        ..blendMode = _toUiBlendMode(effectiveBlendMode)
        ..imageFilter = imgFilter
        ..colorFilter = colFilter;
      canvas.saveLayer(layerBounds, _layerPaint);
    }
    final double childInheritedOpacity =
        effectiveNeedsLayer ? 1.0 : (canFoldOpacity ? combinedOpacity : 1.0);
    final CodecBlendMode childInheritedBlendMode = effectiveNeedsLayer
        ? CodecBlendMode.srcOver
        : (canFoldBlend ? effectiveBlendMode : CodecBlendMode.srcOver);

    if (combinedMask != null && !clipBeforeLayer) {
      canvas.clipPath(combinedMask);
    }

    // Draw node payload
    switch (node.kind) {
      case NodeKind.shape:
        if (useCachedBlurredShape) {
          _paintCachedBlurredShape(
            canvas,
            compIdx,
            nodeIdx,
            node,
            opacityScale: childInheritedOpacity,
          );
        } else {
          _paintShapeNode(
            canvas,
            compIdx,
            nodeIdx,
            node,
            opacityScale: childInheritedOpacity,
            blendModeOverride: childInheritedBlendMode,
            maskBlurSigma: effectiveMaskBlurSigma,
          );
        }
      case NodeKind.image:
        _paintImageNode(
          canvas,
          node,
          opacityScale: childInheritedOpacity,
          blendModeOverride: childInheritedBlendMode,
        );
      case NodeKind.text:
        _paintTextNode(canvas, node, compIdx: compIdx, nodeIdx: nodeIdx);
      case NodeKind.precomp:
        if (node.precompIndex < animation.data.compositions.length) {
          final NestedPrecompRuntime? nested =
              evaluator.nestedInstanceFor(compIdx, nodeIdx);
          if (nested != null) {
            _rendererForNested(nested.evaluator).paint(
              canvas,
              compositionIndex: nested.targetCompositionIndex,
              currentFrame: 0.0,
              clipOutPoint: animation.data.outPoint,
              imageOverrides: _activeImageOverrides,
              hiddenNodeNames: _activeHiddenNodeNames,
            );
            break;
          }
          AnimationClipData? remapClip;
          int? remapAnimIdx;
          if (!st.timeRemapSeconds.isNaN) {
            if (node.precompAnimationIndex != kNoResourceId &&
                node.precompAnimationIndex >= 0 &&
                node.precompAnimationIndex < animation.data.animations.length) {
              remapAnimIdx = node.precompAnimationIndex;
              remapClip = animation.data.animations[remapAnimIdx];
            } else {
              for (int ci = 0; ci < animation.data.animations.length; ci++) {
                final AnimationClipData cand = animation.data.animations[ci];
                if (cand.compositionIndex == node.precompIndex) {
                  remapAnimIdx = ci;
                  remapClip = cand;
                  break;
                }
              }
            }
          }
          final double subFrame;
          if (st.timeRemapSeconds.isNaN) {
            subFrame = frame - node.precompStartTime;
          } else {
            final double childFps = (remapClip != null && remapClip.fps > 0.0)
                ? remapClip.fps
                : animation.data.fps;
            final double clipIn = remapClip?.inPoint ?? 0.0;
            final double rawRemap = clipIn + st.timeRemapSeconds * childFps;
            final double nearest = rawRemap.roundToDouble();
            subFrame = (rawRemap - nearest).abs() < 1e-4 ? nearest : rawRemap;
          }
          final double lastCompFrame =
              evaluator.lastEvaluatedFrame(node.precompIndex);
          final int lastCompAnim =
              evaluator.lastEvaluatedAnimation(node.precompIndex);
          if (lastCompFrame.isNaN ||
              (subFrame - lastCompFrame).abs() > 1e-4 ||
              (remapAnimIdx != null && lastCompAnim != remapAnimIdx)) {
            evaluator.evaluateComposition(
              node.precompIndex,
              subFrame,
              animationIndex: remapAnimIdx,
            );
          }
          paint(
            canvas,
            compositionIndex: node.precompIndex,
            currentFrame: subFrame,
            clipOutPoint: st.timeRemapSeconds.isNaN
                ? effectiveOutPoint - node.precompStartTime
                : (remapClip?.outPoint ?? animation.data.outPoint),
            imageOverrides: _activeImageOverrides,
            hiddenNodeNames: _activeHiddenNodeNames,
          );
        }
      case NodeKind.solo:
        final List<int> kids = animation.childrenByComp[compIdx][nodeIdx];
        if (st.soloActiveChild >= 0 && st.soloActiveChild < kids.length) {
          _paintNode(
            canvas,
            compIdx,
            kids[st.soloActiveChild],
            frame,
            effectiveOutPoint: effectiveOutPoint,
            drawingAsMatte: drawingAsMatte,
          );
        }
      case NodeKind.group:
        final List<NestedPrecompRuntime>? listItems =
            evaluator.artboardListItemsFor(compIdx, nodeIdx);
        if (listItems != null && listItems.isNotEmpty) {
          for (final NestedPrecompRuntime item in listItems) {
            _rendererForNested(item.evaluator).paint(
              canvas,
              compositionIndex: item.targetCompositionIndex,
              currentFrame: 0.0,
              clipOutPoint: animation.data.outPoint,
              imageOverrides: _activeImageOverrides,
              hiddenNodeNames: _activeHiddenNodeNames,
            );
          }
        }
      case NodeKind.nullNode:
      case NodeKind.bone:
        break;
    }

    // Recurse into children (except solo, which already drew its active child)
    if (node.kind != NodeKind.solo) {
      final List<int> kids = animation.childrenByComp[compIdx][nodeIdx];
      for (int i = 0; i < kids.length; i++) {
        _paintNode(
          canvas,
          compIdx,
          kids[i],
          frame,
          effectiveOutPoint: effectiveOutPoint,
          drawingAsMatte: drawingAsMatte,
          inheritedOpacity: childInheritedOpacity,
          inheritedBlendMode: childInheritedBlendMode,
          inheritedMaskBlurSigma: effectiveMaskBlurSigma,
        );
      }
    }

    if (hasTranslucentMask) {
      // Composite translucent vector masks via a dstIn alpha-matte layer.
      _matteLayerPaint
        ..blendMode = ui.BlendMode.dstIn
        ..colorFilter = null;
      canvas.saveLayer(layerBounds, _matteLayerPaint);
      bool firstMask = true;
      for (final MaskData mask in node.masks) {
        if (mask.mode == MaskMode.none) continue;
        ui.Path maskPath = _resolveGeometryPath(mask.geometryId);
        if (mask.inverted) {
          maskPath = ui.Path.combine(
            ui.PathOperation.difference,
            ui.Path()..addRect(localMaskUniverse(maskPath)),
            maskPath,
          );
        }
        final int alpha = (mask.opacity * 255.0).round().clamp(0, 255);
        final ui.BlendMode maskBlend = firstMask
            ? ui.BlendMode.srcOver
            : switch (mask.mode) {
                MaskMode.add => ui.BlendMode.srcOver,
                MaskMode.subtract => ui.BlendMode.dstOut,
                MaskMode.intersect => ui.BlendMode.dstIn,
                MaskMode.difference => ui.BlendMode.xor,
                MaskMode.none => ui.BlendMode.srcOver,
              };
        if (firstMask && mask.mode == MaskMode.subtract) {
          maskPath = ui.Path.combine(
            ui.PathOperation.difference,
            ui.Path()..addRect(localMaskUniverse(maskPath)),
            maskPath,
          );
        }
        _scratchPaint
          ..style = ui.PaintingStyle.fill
          ..color = ui.Color.fromARGB(alpha, 255, 255, 255)
          ..blendMode = maskBlend
          ..shader = null
          ..colorFilter = null
          ..imageFilter = null
          ..maskFilter = null;
        canvas.drawPath(maskPath, _scratchPaint);
        firstMask = false;
      }
      canvas.restore();
    }

    if (effectiveNeedsLayer) {
      canvas.restore();
    }
    if (needsCanvasSave) {
      canvas.restore();
    }
  }

  double _canvasCtmScale(ui.Canvas canvas) {
    final Float64List m = canvas.getTransform();
    final double sx = math.sqrt(m[0] * m[0] + m[1] * m[1]);
    final double sy = math.sqrt(m[4] * m[4] + m[5] * m[5]);
    final double s = math.max(sx, sy);
    return s.isFinite && s > 1e-4 ? s.clamp(1.0, 4.0) : 1.0;
  }

  bool _paintNodeWithGlslTint(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    double frame,
    ui.Rect compBounds,
    int tintFxId, {
    required double effectiveOutPoint,
    double inheritedOpacity = 1.0,
    CodecBlendMode inheritedBlendMode = CodecBlendMode.srcOver,
  }) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    final double baseW = math.max(1.0, compBounds.width);
    final double baseH = math.max(1.0, compBounds.height);
    final double ctmScale = _canvasCtmScale(canvas);
    final double maxDim = math.max(baseW, baseH);
    final double rasterScale =
        math.min(ctmScale, _kMaxGlslTextureDim / maxDim).clamp(0.1, 4.0);
    final int imgW = (baseW * rasterScale).ceil().clamp(1, _kMaxGlslTextureDim);
    final int imgH = (baseH * rasterScale).ceil().clamp(1, _kMaxGlslTextureDim);
    final double sx = imgW / baseW;
    final double sy = imgH / baseH;

    ui.Image? srcImg;
    ui.Image? outImg;
    ui.FragmentShader? shader;
    try {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      final ui.Canvas srcCanvas = ui.Canvas(
        rec,
        ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
      )..scale(sx, sy);
      _paintNodeUncached(
        srcCanvas,
        compIdx,
        nodeIdx,
        frame,
        effectiveOutPoint: effectiveOutPoint,
        ignorePostEffects: true,
        ignoreBlendMode: true,
      );
      final ui.Picture pic = rec.endRecording();
      try {
        srcImg = pic.toImageSync(imgW, imgH);
      } finally {
        pic.dispose();
      }

      final EffectData fx = animation.data.effects[tintFxId];
      final Float32List p = evaluator.effectStates[tintFxId].params;
      final double amount = p.isNotEmpty ? p[0].clamp(0.0, 1.0) : 1.0;
      final int blk = fx.intParams != null && fx.intParams!.isNotEmpty
          ? fx.intParams![0]
          : 0xFF000000;
      final int wht = fx.intParams != null && fx.intParams!.length > 1
          ? fx.intParams![1]
          : 0xFFFFFFFF;

      shader = animation.tintEffectProgram!.fragmentShader()
        // ignore: deprecated_member_use
        ..setFloat(0, imgW.toDouble())
        // ignore: deprecated_member_use
        ..setFloat(1, imgH.toDouble())
        // ignore: deprecated_member_use
        ..setFloat(2, ((blk >>> 16) & 0xFF) / 255.0)
        // ignore: deprecated_member_use
        ..setFloat(3, ((blk >>> 8) & 0xFF) / 255.0)
        // ignore: deprecated_member_use
        ..setFloat(4, (blk & 0xFF) / 255.0)
        // ignore: deprecated_member_use
        ..setFloat(5, ((blk >>> 24) & 0xFF) / 255.0)
        // ignore: deprecated_member_use
        ..setFloat(6, ((wht >>> 16) & 0xFF) / 255.0)
        // ignore: deprecated_member_use
        ..setFloat(7, ((wht >>> 8) & 0xFF) / 255.0)
        // ignore: deprecated_member_use
        ..setFloat(8, (wht & 0xFF) / 255.0)
        // ignore: deprecated_member_use
        ..setFloat(9, ((wht >>> 24) & 0xFF) / 255.0)
        // ignore: deprecated_member_use
        ..setFloat(10, amount)
        ..setImageSampler(0, srcImg);

      // Evaluate fragment shader in a 1:1 offscreen buffer so FlutterFragCoord()
      // matches exact local [0..imgW, 0..imgH] coordinates regardless of widget
      // offset, FittedBox scale, DPR, or ancestor transforms!
      final ui.PictureRecorder outRec = ui.PictureRecorder();
      final ui.Canvas outCanvas = ui.Canvas(
        outRec,
        ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
      );
      outCanvas.drawRect(
        ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
        ui.Paint()..shader = shader,
      );
      final ui.Picture outPic = outRec.endRecording();
      try {
        outImg = outPic.toImageSync(imgW, imgH);
      } finally {
        outPic.dispose();
      }
    } catch (_) {
      // Fall back gracefully to ColorFilter.matrix if toImageSync is unavailable.
      outImg?.dispose();
      return false;
    } finally {
      shader?.dispose();
      srcImg?.dispose();
    }

    _currFrameImages.add(outImg);
    final CodecBlendMode effectiveBlend =
        node.blendMode != CodecBlendMode.srcOver
            ? node.blendMode
            : inheritedBlendMode;
    final int alpha = (inheritedOpacity * 255.0).round().clamp(0, 255);
    _scratchPaint
      ..color = ui.Color.fromARGB(alpha, 255, 255, 255)
      ..blendMode = _toUiBlendMode(effectiveBlend)
      ..filterQuality = ui.FilterQuality.high
      ..shader = null
      ..colorFilter = null
      ..imageFilter = null
      ..maskFilter = null;
    canvas.drawImageRect(
      outImg,
      ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
      compBounds,
      _scratchPaint,
    );
    return true;
  }

  void _paintNodeWithMatte(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    double frame,
    ui.Rect compBounds, {
    required double effectiveOutPoint,
  }) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    final bool isLuma = node.matteMode == MatteMode.luma ||
        node.matteMode == MatteMode.lumaInverted;
    final bool isInverted = node.matteMode == MatteMode.alphaInverted ||
        node.matteMode == MatteMode.lumaInverted;

    // GPU GLSL shader path (`shaders/luminance_matte.frag`) for exact BT.709
    // alpha-modulated luminance mattes when the FragmentProgram is loaded.
    if (isLuma && animation.luminanceMatteProgram != null) {
      final double baseW = math.max(1.0, compBounds.width);
      final double baseH = math.max(1.0, compBounds.height);
      final double ctmScale = _canvasCtmScale(canvas);
      final double maxDim = math.max(baseW, baseH);
      final double rasterScale =
          math.min(ctmScale, _kMaxGlslTextureDim / maxDim).clamp(0.1, 4.0);
      final int imgW =
          (baseW * rasterScale).ceil().clamp(1, _kMaxGlslTextureDim);
      final int imgH =
          (baseH * rasterScale).ceil().clamp(1, _kMaxGlslTextureDim);
      final double sx = imgW / baseW;
      final double sy = imgH / baseH;

      ui.Image? srcImg;
      ui.Image? matteImg;
      ui.Image? outImg;
      ui.FragmentShader? shader;
      bool glslOk = false;
      try {
        final ui.PictureRecorder srcRec = ui.PictureRecorder();
        final ui.Canvas srcCanvas = ui.Canvas(
          srcRec,
          ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
        )..scale(sx, sy);
        _paintNodeUncached(
          srcCanvas,
          compIdx,
          nodeIdx,
          frame,
          effectiveOutPoint: effectiveOutPoint,
          ignoreMatte: true,
          ignoreBlendMode: true,
        );
        final ui.Picture srcPic = srcRec.endRecording();
        try {
          srcImg = srcPic.toImageSync(imgW, imgH);
        } finally {
          srcPic.dispose();
        }

        final ui.PictureRecorder matteRec = ui.PictureRecorder();
        final ui.Canvas matteCanvas = ui.Canvas(
          matteRec,
          ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
        )..scale(sx, sy);
        _paintNode(
          matteCanvas,
          compIdx,
          node.matteSourceNodeIndex,
          frame,
          effectiveOutPoint: effectiveOutPoint,
          drawingAsMatte: true,
        );
        final ui.Picture mattePic = matteRec.endRecording();
        try {
          matteImg = mattePic.toImageSync(imgW, imgH);
        } finally {
          mattePic.dispose();
        }

        shader = animation.luminanceMatteProgram!.fragmentShader()
          // ignore: deprecated_member_use
          ..setFloat(0, imgW.toDouble())
          // ignore: deprecated_member_use
          ..setFloat(1, imgH.toDouble())
          // ignore: deprecated_member_use
          ..setFloat(2, isInverted ? 1.0 : 0.0)
          ..setImageSampler(0, srcImg)
          ..setImageSampler(1, matteImg);

        final ui.PictureRecorder outRec = ui.PictureRecorder();
        final ui.Canvas outCanvas = ui.Canvas(
          outRec,
          ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
        );
        outCanvas.drawRect(
          ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
          ui.Paint()..shader = shader,
        );
        final ui.Picture outPic = outRec.endRecording();
        try {
          outImg = outPic.toImageSync(imgW, imgH);
          glslOk = true;
        } finally {
          outPic.dispose();
        }
      } catch (_) {
        outImg?.dispose();
        outImg = null;
        glslOk = false;
      } finally {
        shader?.dispose();
        srcImg?.dispose();
        matteImg?.dispose();
      }

      if (glslOk && outImg != null) {
        _currFrameImages.add(outImg);
        _scratchPaint
          ..color = const ui.Color(0xFFFFFFFF)
          ..blendMode = _toUiBlendMode(node.blendMode)
          ..filterQuality = ui.FilterQuality.high
          ..shader = null
          ..colorFilter = null
          ..imageFilter = null
          ..maskFilter = null;
        canvas.drawImageRect(
          outImg,
          ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
          compBounds,
          _scratchPaint,
        );
        return;
      }
    }

    // Fast path: non-inverted opaque solid-vector alpha matte -> canvas.clipPath!
    // Eliminates BOTH offscreen saveLayer passes (2 -> 0) with exact coverage
    // for Rive ClippingShapes and solid Lottie alpha mattes.
    if (node.matteMode == MatteMode.alpha) {
      final (bool ok, ui.Path? clipPath) = _tryExtractOpaqueVectorMattePath(
        compIdx,
        node.matteSourceNodeIndex,
        frame,
        effectiveOutPoint,
        _kIdentityAffine,
      );
      if (ok) {
        if (clipPath == null) {
          // Matte source is invisible at this frame -> matted node is empty.
          return;
        }
        canvas.save();
        canvas.clipPath(clipPath);
        _paintNodeUncached(
          canvas,
          compIdx,
          nodeIdx,
          frame,
          effectiveOutPoint: effectiveOutPoint,
          ignoreMatte: true,
        );
        canvas.restore();
        return;
      }
    }

    // Alpha matte path (or synchronous fallback when GLSL program is unavailable).
    // Compute a tight parent-space bounding rect when available so Impeller
    // allocates a minimal offscreen render target instead of full-viewport!
    final ui.Rect? contentBounds = _estimateNodeParentSpaceBounds(
      compIdx,
      nodeIdx,
      frame,
      effectiveOutPoint,
    );
    ui.Rect? matteLayerBounds = contentBounds;
    if (!isInverted && contentBounds != null) {
      final ui.Rect? srcMatteBounds = _estimateNodeParentSpaceBounds(
        compIdx,
        node.matteSourceNodeIndex,
        frame,
        effectiveOutPoint,
      );
      if (srcMatteBounds != null) {
        final ui.Rect inter = contentBounds.intersect(srcMatteBounds);
        if (inter.isEmpty) return;
        matteLayerBounds = inter;
      }
    }
    // Hoist `node.blendMode` onto the outer matte composite layer so modes like
    // `multiply` blend against the real backdrop after masking rather than
    // against a transparent offscreen buffer.
    final ui.Paint outerPaint = node.blendMode == CodecBlendMode.srcOver
        ? _plainLayerPaint
        : (ui.Paint()..blendMode = _toUiBlendMode(node.blendMode));
    canvas.saveLayer(matteLayerBounds, outerPaint);
    _paintNodeUncached(
      canvas,
      compIdx,
      nodeIdx,
      frame,
      effectiveOutPoint: effectiveOutPoint,
      ignoreMatte: true,
      ignoreBlendMode: true,
    );

    _matteLayerPaint
      ..blendMode = isInverted ? ui.BlendMode.dstOut : ui.BlendMode.dstIn
      ..colorFilter = isLuma
          ? const ui.ColorFilter.matrix(<double>[
              0,
              0,
              0,
              0,
              0,
              0,
              0,
              0,
              0,
              0,
              0,
              0,
              0,
              0,
              0,
              0.2126,
              0.7152,
              0.0722,
              0,
              0,
            ])
          : null;
    canvas.saveLayer(matteLayerBounds, _matteLayerPaint);
    _paintNode(
      canvas,
      compIdx,
      node.matteSourceNodeIndex,
      frame,
      effectiveOutPoint: effectiveOutPoint,
      drawingAsMatte: true,
    );
    canvas.restore();
    canvas.restore();
  }

  static const (
    double,
    double,
    double,
    double,
    double,
    double
  ) _kIdentityAffine = (1.0, 0.0, 0.0, 1.0, 0.0, 0.0);

  static (double, double, double, double, double, double) _mulAffine(
    (double, double, double, double, double, double) m1,
    (double, double, double, double, double, double) m2,
  ) {
    final (double a1, double b1, double c1, double d1, double tx1, double ty1) =
        m1;
    final (double a2, double b2, double c2, double d2, double tx2, double ty2) =
        m2;
    return (
      a1 * a2 + c1 * b2,
      b1 * a2 + d1 * b2,
      a1 * c2 + c1 * d2,
      b1 * c2 + d1 * d2,
      a1 * tx2 + c1 * ty2 + tx1,
      b1 * tx2 + d1 * ty2 + ty1,
    );
  }

  static Float64List _affineToMat4(
    (double, double, double, double, double, double) m,
  ) {
    final (double a, double b, double c, double d, double tx, double ty) = m;
    final Float64List out = Float64List(16);
    out[0] = a;
    out[1] = b;
    out[4] = c;
    out[5] = d;
    out[10] = 1.0;
    out[12] = tx;
    out[13] = ty;
    out[15] = 1.0;
    return out;
  }

  static ui.Rect _transformRect(
    ui.Rect r,
    (double, double, double, double, double, double) m,
  ) {
    final (double a, double b, double c, double d, double tx, double ty) = m;
    final double x0 = a * r.left + c * r.top + tx;
    final double y0 = b * r.left + d * r.top + ty;
    final double x1 = a * r.right + c * r.top + tx;
    final double y1 = b * r.right + d * r.top + ty;
    final double x2 = a * r.left + c * r.bottom + tx;
    final double y2 = b * r.left + d * r.bottom + ty;
    final double x3 = a * r.right + c * r.bottom + tx;
    final double y3 = b * r.right + d * r.bottom + ty;
    final double minX = math.min(math.min(x0, x1), math.min(x2, x3));
    final double maxX = math.max(math.max(x0, x1), math.max(x2, x3));
    final double minY = math.min(math.min(y0, y1), math.min(y2, y3));
    final double maxY = math.max(math.max(y0, y1), math.max(y2, y3));
    return ui.Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  static ui.Rect _inverseTransformRect(
    ui.Rect r,
    (double, double, double, double, double, double) m,
  ) {
    final (double a, double b, double c, double d, double tx, double ty) = m;
    final double det = a * d - b * c;
    if (det.abs() < 1e-8) return r;
    final double invDet = 1.0 / det;
    final double ia = d * invDet;
    final double ib = -b * invDet;
    final double ic = -c * invDet;
    final double id = a * invDet;
    final double itx = -(ia * tx + ic * ty);
    final double ity = -(ib * tx + id * ty);
    return _transformRect(r, (ia, ib, ic, id, itx, ity));
  }

  (double, double, double, double, double, double) _nodeLocalAffine(
    NodeData node,
    EvaluatedNodeState st,
  ) {
    (double, double, double, double, double, double) acc = _kIdentityAffine;
    if (node.motionPathGeometryId != kNoResourceId &&
        st.motionPathProgress >= 0.0) {
      final _CachedMotionPath cached = _motionPathCache.putIfAbsent(
        node.motionPathGeometryId,
        () => _CachedMotionPath.fromPath(
          _resolveGeometryPath(node.motionPathGeometryId),
        ),
      );
      final (double mx, double my, double angle) =
          cached.sample(st.motionPathProgress);
      acc = _mulAffine(acc, (1.0, 0.0, 0.0, 1.0, mx, my));
      if (node.motionAutoOrient) {
        final double cosA = math.cos(-angle);
        final double sinA = math.sin(-angle);
        acc = _mulAffine(acc, (cosA, sinA, -sinA, cosA, 0.0, 0.0));
      }
    }
    if (st.affineMatrix != null && st.affineMatrix!.length == 6) {
      final Float32List m = st.affineMatrix!;
      return _mulAffine(acc, (m[0], m[1], m[2], m[3], m[4], m[5]));
    }
    if (st.posX != 0.0 || st.posY != 0.0) {
      acc = _mulAffine(acc, (1.0, 0.0, 0.0, 1.0, st.posX, st.posY));
    }
    if (st.rotation != 0.0) {
      final double cosR = math.cos(st.rotation);
      final double sinR = math.sin(st.rotation);
      acc = _mulAffine(acc, (cosR, sinR, -sinR, cosR, 0.0, 0.0));
    }
    if (st.skew != 0.0) {
      final double angle = st.skewAxis;
      final double cosA = math.cos(angle);
      final double sinA = math.sin(angle);
      acc = _mulAffine(acc, (cosA, sinA, -sinA, cosA, 0.0, 0.0));
      acc = _mulAffine(acc, (1.0, 0.0, math.tan(st.skew), 1.0, 0.0, 0.0));
      acc = _mulAffine(acc, (cosA, -sinA, sinA, cosA, 0.0, 0.0));
    }
    if (st.scaleX != 1.0 || st.scaleY != 1.0) {
      acc = _mulAffine(acc, (st.scaleX, 0.0, 0.0, st.scaleY, 0.0, 0.0));
    }
    if (st.anchorX != 0.0 || st.anchorY != 0.0) {
      acc = _mulAffine(acc, (1.0, 0.0, 0.0, 1.0, -st.anchorX, -st.anchorY));
    }
    return acc;
  }

  /// Extracts a single clip [ui.Path] in parent coordinates when [nodeIdx] is
  /// an opaque, unblurred solid-vector matte source.
  ///
  /// Returns `(true, path)` when safe to clip directly, `(true, null)` when
  /// the matte is completely invisible at [frame], or `(false, null)` to fall
  /// back to the offscreen `saveLayer` path.
  (bool, ui.Path?) _tryExtractOpaqueVectorMattePath(
    int compIdx,
    int nodeIdx,
    double frame,
    double effectiveOutPoint,
    (double, double, double, double, double, double) parentMat,
  ) {
    final CompositionData comp = animation.data.compositions[compIdx];
    if (nodeIdx < 0 || nodeIdx >= comp.nodes.length) return (false, null);
    final NodeData node = comp.nodes[nodeIdx];
    final bool pastOut = node.outFrame >= effectiveOutPoint - 1e-4
        ? frame > node.outFrame + 1e-4
        : frame >= node.outFrame;
    if (frame < node.inFrame || pastOut) return (true, null);

    final EvaluatedNodeState st = evaluator.nodeStatesByComp[compIdx][nodeIdx];
    if (!st.visible || st.opacity <= 1e-4) return (true, null);
    if (_activeHiddenNodeNames != null) {
      final String? nName = animation.data.stringAt(node.nameId);
      if (nName != null && _activeHiddenNodeNames!.contains(nName)) {
        return (true, null);
      }
    }
    if (st.opacity < 0.9999 ||
        node.masks.isNotEmpty ||
        node.matteMode != MatteMode.none ||
        node.blendMode != CodecBlendMode.srcOver) {
      return (false, null);
    }

    int? trimFxId;
    int? roundFxId;
    for (final int fxId in node.effectIds) {
      if (fxId >= animation.data.effects.length) continue;
      final EffectKind k = animation.data.effects[fxId].kind;
      if (k == EffectKind.trimPath) {
        trimFxId = fxId;
      } else if (k == EffectKind.roundCorners) {
        roundFxId = fxId;
      } else {
        return (false, null);
      }
    }

    final (double, double, double, double, double, double) mat =
        _mulAffine(parentMat, _nodeLocalAffine(node, st));
    final List<int> kids = animation.childrenByComp[compIdx][nodeIdx];

    if (node.kind == NodeKind.shape) {
      if (kids.isNotEmpty ||
          node.geometryIds.isEmpty ||
          node.paintIds.isEmpty) {
        return (false, null);
      }
      bool hasOpaqueFill = false;
      for (final int pid in node.paintIds) {
        if (pid >= animation.data.paints.length) return (false, null);
        final PaintData pd = animation.data.paints[pid];
        final EvaluatedPaintState ps = evaluator.paintStates[pid];
        if (pd.style != CodecPaintStyle.fill) return (false, null);
        if (pd.blendMode != CodecBlendMode.srcOver) return (false, null);
        if (pd.shaderId != kNoResourceId) return (false, null);
        final int alpha = (ps.color >>> 24) & 0xFF;
        if (alpha == 255 && ps.opacity >= 0.9999) {
          hasOpaqueFill = true;
        } else if (ps.opacity > 1e-4 && alpha > 0) {
          return (false, null);
        }
      }
      if (!hasOpaqueFill) return (true, null);

      final double roundRadius = roundFxId != null &&
              evaluator.effectStates[roundFxId].params.isNotEmpty
          ? evaluator.effectStates[roundFxId].params[0]
          : 0.0;
      ui.Path path = _buildNodeCombinedShapePath(
        compIdx,
        nodeIdx,
        node,
        roundRadius: roundRadius,
        trimFxId: trimFxId,
      );
      if (mat != _kIdentityAffine) {
        path = path.transform(_affineToMat4(mat));
      }
      return (true, path);
    }

    if (node.kind == NodeKind.group) {
      final List<NestedPrecompRuntime>? listItems =
          evaluator.artboardListItemsFor(compIdx, nodeIdx);
      if (listItems != null && listItems.isNotEmpty) return (false, null);
      ui.Path? combined;
      for (int i = 0; i < kids.length; i++) {
        final (bool ok, ui.Path? childPath) = _tryExtractOpaqueVectorMattePath(
          compIdx,
          kids[i],
          frame,
          effectiveOutPoint,
          mat,
        );
        if (!ok) return (false, null);
        if (childPath != null) {
          combined = combined == null
              ? childPath
              : ui.Path.combine(ui.PathOperation.union, combined, childPath);
        }
      }
      return (true, combined);
    }

    return (false, null);
  }

  /// Estimates a conservative local-space bounding rect for [nodeIdx] so
  /// unavoidable `Canvas.saveLayer` calls allocate minimal offscreen textures.
  /// Returns `null` if bounds cannot be conservatively determined.
  ui.Rect? _estimateNodeLocalBounds(
    int compIdx,
    int nodeIdx,
    double frame,
    double effectiveOutPoint, {
    bool includeBlurInflation = true,
  }) {
    final CompositionData comp = animation.data.compositions[compIdx];
    if (nodeIdx < 0 || nodeIdx >= comp.nodes.length) return null;
    final NodeData node = comp.nodes[nodeIdx];
    final EvaluatedNodeState st = evaluator.nodeStatesByComp[compIdx][nodeIdx];
    if (!st.visible || st.opacity <= 1e-4) return ui.Rect.zero;

    double blurPad = 0.0;
    for (final int fxId in node.effectIds) {
      if (fxId >= animation.data.effects.length) continue;
      final EffectKind k = animation.data.effects[fxId].kind;
      if (k == EffectKind.repeater) return null;
      if (includeBlurInflation && k == EffectKind.gaussianBlur) {
        final Float32List p = evaluator.effectStates[fxId].params;
        if (p.isNotEmpty) {
          final double sx = p[0].abs();
          final double sy = p.length > 1 ? p[1].abs() : sx;
          blurPad = math.max(blurPad, math.max(sx, sy) * 3.5 + 2.0);
        }
      }
    }

    ui.Rect? bounds;
    void expand(ui.Rect r) {
      if (r.isEmpty) return;
      bounds = bounds == null ? r : bounds!.expandToInclude(r);
    }

    switch (node.kind) {
      case NodeKind.shape:
        if (_liveInnerFeatherEffectId(node) != null &&
            node.matteSourceNodeIndex >= 0 &&
            node.matteSourceNodeIndex < comp.nodes.length) {
          final ui.Rect? mb = _estimateNodeParentSpaceBounds(
            compIdx,
            node.matteSourceNodeIndex,
            frame,
            effectiveOutPoint,
          );
          if (mb != null) expand(mb);
        }
        double strokePad = 0.0;
        for (final int pid in node.paintIds) {
          if (pid >= animation.data.paints.length) continue;
          final PaintData pd = animation.data.paints[pid];
          if (pd.style == CodecPaintStyle.stroke) {
            final double sw = evaluator.paintStates[pid].strokeWidth;
            final double miterScale = pd.strokeJoin == CodecStrokeJoin.miter
                ? math.max(1.0, pd.miterLimit * 0.5)
                : 0.75;
            strokePad = math.max(strokePad, sw * miterScale + 2.0);
          }
        }
        for (final int gid in node.geometryIds) {
          final ui.Path path = _resolveGeometryPath(gid);
          final ui.Rect gb = path.getBounds();
          if (!gb.isFinite) continue;
          if (strokePad > 0.0) {
            // Horizontal/vertical stroked lines and round-cap dots have zero
            // width or height (`gb.isEmpty == true`) before stroke inflation!
            final bool hasGeometry = gid >= 0 &&
                gid < animation.data.geometries.length &&
                (animation.data.geometries[gid].kind !=
                        GeometryKind.staticPath ||
                    (animation.data.geometries[gid].verbs?.isNotEmpty ??
                        false));
            if (!gb.isEmpty || hasGeometry) {
              expand(gb.inflate(strokePad));
            }
          } else if (!gb.isEmpty) {
            expand(gb);
          }
        }
      case NodeKind.image:
        if (node.geometryIds.isNotEmpty) return null;
        final double w = node.imageWidth > 0
            ? node.imageWidth
            : (node.imageId != kNoResourceId &&
                    node.imageId < animation.decodedImages.length &&
                    animation.decodedImages[node.imageId] != null
                ? animation.decodedImages[node.imageId]!.width.toDouble()
                : 0.0);
        final double h = node.imageHeight > 0
            ? node.imageHeight
            : (node.imageId != kNoResourceId &&
                    node.imageId < animation.decodedImages.length &&
                    animation.decodedImages[node.imageId] != null
                ? animation.decodedImages[node.imageId]!.height.toDouble()
                : 0.0);
        if (w <= 0 || h <= 0) return null;
        expand(ui.Rect.fromLTWH(0, 0, w, h));
      case NodeKind.group:
        final List<NestedPrecompRuntime>? listItems =
            evaluator.artboardListItemsFor(compIdx, nodeIdx);
        if (listItems != null && listItems.isNotEmpty) return null;
      case NodeKind.solo:
        final List<int> kids = animation.childrenByComp[compIdx][nodeIdx];
        if (st.soloActiveChild >= 0 && st.soloActiveChild < kids.length) {
          final ui.Rect? cb = _estimateNodeParentSpaceBounds(
            compIdx,
            kids[st.soloActiveChild],
            frame,
            effectiveOutPoint,
          );
          if (cb == null) return null;
          expand(cb);
        }
      case NodeKind.nullNode:
      case NodeKind.bone:
        break;
      case NodeKind.text:
      case NodeKind.precomp:
        return null;
    }

    if (node.kind != NodeKind.solo) {
      final List<int> kids = animation.childrenByComp[compIdx][nodeIdx];
      for (int i = 0; i < kids.length; i++) {
        final int kid = kids[i];
        final NodeData kn = comp.nodes[kid];
        if (kn.isMatteSource) continue;
        final bool pastOut = kn.outFrame >= effectiveOutPoint - 1e-4
            ? frame > kn.outFrame + 1e-4
            : frame >= kn.outFrame;
        if (frame < kn.inFrame || pastOut) continue;
        final ui.Rect? cb = _estimateNodeParentSpaceBounds(
          compIdx,
          kid,
          frame,
          effectiveOutPoint,
        );
        if (cb == null) return null;
        expand(cb);
      }
    }

    if (bounds == null) return ui.Rect.zero;
    final double pad = blurPad + 2.0;
    return ui.Rect.fromLTRB(
      bounds!.left - pad,
      bounds!.top - pad,
      bounds!.right + pad,
      bounds!.bottom + pad,
    );
  }

  ui.Rect? _estimateNodeParentSpaceBounds(
    int compIdx,
    int nodeIdx,
    double frame,
    double effectiveOutPoint,
  ) {
    final ui.Rect? local = _estimateNodeLocalBounds(
      compIdx,
      nodeIdx,
      frame,
      effectiveOutPoint,
    );
    if (local == null) return null;
    if (local.isEmpty) return ui.Rect.zero;
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    final EvaluatedNodeState st = evaluator.nodeStatesByComp[compIdx][nodeIdx];
    ui.Rect parentRect = _transformRect(local, _nodeLocalAffine(node, st));
    // Drop shadow offset & blur are applied in parent space (before local transform).
    double shadowPadX = 0.0;
    double shadowPadY = 0.0;
    for (final int fxId in node.effectIds) {
      if (fxId >= animation.data.effects.length) continue;
      if (animation.data.effects[fxId].kind == EffectKind.dropShadow) {
        final Float32List p = evaluator.effectStates[fxId].params;
        final double dx = p.isNotEmpty ? p[0].abs() : 2.0;
        final double dy = p.length > 1 ? p[1].abs() : 2.0;
        final double s = p.length > 2 ? p[2].abs() : 2.0;
        shadowPadX = math.max(shadowPadX, dx + s * 3.5 + 2.0);
        shadowPadY = math.max(shadowPadY, dy + s * 3.5 + 2.0);
      }
    }
    if (shadowPadX > 0.0 || shadowPadY > 0.0) {
      parentRect = ui.Rect.fromLTRB(
        parentRect.left - shadowPadX,
        parentRect.top - shadowPadY,
        parentRect.right + shadowPadX,
        parentRect.bottom + shadowPadY,
      );
    }
    return parentRect;
  }

  static bool _isLiveInnerFeatherEffect(EffectData fx) =>
      fx.kind == EffectKind.gaussianBlur &&
      fx.intParams != null &&
      fx.intParams!.isNotEmpty &&
      fx.intParams![0] == 1;

  int? _liveInnerFeatherEffectId(NodeData node) {
    for (final int fxId in node.effectIds) {
      if (fxId < animation.data.effects.length &&
          _isLiveInnerFeatherEffect(animation.data.effects[fxId])) {
        return fxId;
      }
    }
    return null;
  }

  void _paintLiveInnerFeatherNode(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    double frame,
    int liveInnerFxId, {
    required double effectiveOutPoint,
    double inheritedOpacity = 1.0,
    CodecBlendMode inheritedBlendMode = CodecBlendMode.srcOver,
    bool ignoreBlendMode = false,
  }) {
    final CompositionData comp = animation.data.compositions[compIdx];
    final NodeData node = comp.nodes[nodeIdx];
    final EvaluatedNodeState st = evaluator.nodeStatesByComp[compIdx][nodeIdx];
    final double combinedOpacity =
        (st.opacity * inheritedOpacity).clamp(0.0, 1.0);
    if (combinedOpacity <= 1e-4 || node.paintIds.isEmpty) return;

    ui.Path? liveShapePath;
    if (node.matteSourceNodeIndex >= 0 &&
        node.matteSourceNodeIndex < comp.nodes.length) {
      final (bool ok, ui.Path? extracted) = _tryExtractOpaqueVectorMattePath(
        compIdx,
        node.matteSourceNodeIndex,
        frame,
        effectiveOutPoint,
        _kIdentityAffine,
      );
      if (!ok || extracted == null) return;
      liveShapePath = extracted;
    } else if (node.geometryIds.length == 1) {
      liveShapePath = _resolveGeometryPath(node.geometryIds.first);
    } else if (node.geometryIds.length > 1) {
      for (final int gid in node.geometryIds) {
        final ui.Path sub = _resolveGeometryPath(gid);
        liveShapePath = liveShapePath == null
            ? sub
            : ui.Path.combine(ui.PathOperation.union, liveShapePath, sub);
      }
    }
    if (liveShapePath == null) return;

    final ui.Rect sb = liveShapePath.getBounds();
    if (sb.isEmpty || !sb.isFinite) return;

    final Float32List p = evaluator.effectStates[liveInnerFxId].params;
    final double sigma = p.isNotEmpty ? p[0] : 0.0;
    final double offX = p.length >= 4 ? p[2] : 0.0;
    final double offY = p.length >= 4 ? p[3] : 0.0;
    final double pad =
        math.max(sigma * 3.5, 4.0) + math.max(offX.abs(), offY.abs()) + 4.0;
    final ui.Path compPath = ui.Path()
      ..fillType = ui.PathFillType.evenOdd
      ..addRect(sb.inflate(pad))
      ..addPath(liveShapePath, ui.Offset(offX, offY));

    final CodecBlendMode ownBlendMode =
        ignoreBlendMode ? CodecBlendMode.srcOver : node.blendMode;
    final CodecBlendMode effectiveBlendMode =
        ownBlendMode != CodecBlendMode.srcOver
            ? ownBlendMode
            : inheritedBlendMode;

    final bool isIdentityTransform = _isIdentityNodeTransform(node, st);
    canvas.save();
    if (!isIdentityTransform) {
      _applyNodeTransform(canvas, node, st);
    }
    canvas.clipPath(liveShapePath);
    if (effectiveBlendMode != CodecBlendMode.srcOver && sigma > 0.05) {
      // Impeller silently drops small/medium Bezier `drawPath` calls that
      // combine an advanced `BlendMode` with `MaskFilter.blur`; isolate the
      // blend onto a tight shape-bounded `saveLayer` and draw the blurred
      // complement with `srcOver` inside it.
      _layerPaint
        ..color = ui.Color.fromARGB(
          (combinedOpacity * 255.0).round().clamp(0, 255),
          255,
          255,
          255,
        )
        ..blendMode = _toUiBlendMode(effectiveBlendMode)
        ..imageFilter = null
        ..colorFilter = null;
      canvas.saveLayer(sb.inflate(2.0), _layerPaint);
      _drawPathWithPaints(
        canvas,
        compPath,
        node.paintIds,
        maskBlurSigma: sigma,
      );
      canvas.restore();
    } else {
      _drawPathWithPaints(
        canvas,
        compPath,
        node.paintIds,
        opacityScale: combinedOpacity,
        blendModeOverride: effectiveBlendMode,
        maskBlurSigma: sigma > 0.05 ? sigma : null,
      );
    }
    canvas.restore();
  }

  int? _findNodeEffect(NodeData node, EffectKind kind) {
    for (final int fxId in node.effectIds) {
      if (fxId < animation.data.effects.length &&
          animation.data.effects[fxId].kind == kind) {
        return fxId;
      }
    }
    return null;
  }

  bool _isIdentityNodeTransform(NodeData node, EvaluatedNodeState st) {
    if (node.motionPathGeometryId != kNoResourceId &&
        st.motionPathProgress >= 0.0) {
      return false;
    }
    final Float32List? m = st.affineMatrix;
    if (m != null && m.length == 6) {
      return (m[0] - 1.0).abs() <= 1e-6 &&
          m[1].abs() <= 1e-6 &&
          m[2].abs() <= 1e-6 &&
          (m[3] - 1.0).abs() <= 1e-6 &&
          m[4].abs() <= 1e-6 &&
          m[5].abs() <= 1e-6;
    }
    return st.posX.abs() <= 1e-6 &&
        st.posY.abs() <= 1e-6 &&
        st.rotation.abs() <= 1e-6 &&
        st.skew.abs() <= 1e-6 &&
        (st.scaleX - 1.0).abs() <= 1e-6 &&
        (st.scaleY - 1.0).abs() <= 1e-6 &&
        st.anchorX.abs() <= 1e-6 &&
        st.anchorY.abs() <= 1e-6;
  }

  void _applyNodeTransform(
    ui.Canvas canvas,
    NodeData node,
    EvaluatedNodeState st,
  ) {
    // Handle SVG <animateMotion> path positioning + optional auto-orient using
    // a pre-sampled 128-point arc-length LUT (avoids computeMetrics per frame!).
    if (node.motionPathGeometryId != kNoResourceId &&
        st.motionPathProgress >= 0.0) {
      final _CachedMotionPath cached = _motionPathCache.putIfAbsent(
        node.motionPathGeometryId,
        () => _CachedMotionPath.fromPath(
          _resolveGeometryPath(node.motionPathGeometryId),
        ),
      );
      final (double mx, double my, double angle) =
          cached.sample(st.motionPathProgress);
      canvas.translate(mx, my);
      if (node.motionAutoOrient) {
        canvas.rotate(-angle);
      }
    }

    if (st.affineMatrix != null && st.affineMatrix!.length == 6) {
      final Float32List m = st.affineMatrix!;
      _mat4[0] = m[0];
      _mat4[1] = m[1];
      _mat4[2] = 0;
      _mat4[3] = 0;
      _mat4[4] = m[2];
      _mat4[5] = m[3];
      _mat4[6] = 0;
      _mat4[7] = 0;
      _mat4[8] = 0;
      _mat4[9] = 0;
      _mat4[10] = 1;
      _mat4[11] = 0;
      _mat4[12] = m[4];
      _mat4[13] = m[5];
      _mat4[14] = 0;
      _mat4[15] = 1;
      canvas.transform(_mat4);
      return;
    }

    if (st.posX != 0.0 || st.posY != 0.0) {
      canvas.translate(st.posX, st.posY);
    }
    if (st.rotation != 0.0) {
      canvas.rotate(st.rotation);
    }
    if (st.skew != 0.0) {
      final double angle = st.skewAxis;
      canvas.rotate(angle);
      canvas.skew(math.tan(st.skew), 0.0);
      canvas.rotate(-angle);
    }
    if (st.scaleX != 1.0 || st.scaleY != 1.0) {
      canvas.scale(st.scaleX, st.scaleY);
    }
    if (st.anchorX != 0.0 || st.anchorY != 0.0) {
      canvas.translate(-st.anchorX, -st.anchorY);
    }
  }

  bool _isSolidFillSubtree(int compIdx, int nodeIdx) {
    final NodeData n = animation.data.compositions[compIdx].nodes[nodeIdx];
    final List<int> kids = animation.childrenByComp[compIdx][nodeIdx];
    if (n.kind == NodeKind.shape) {
      return kids.isEmpty &&
          n.paintIds.length == 1 &&
          n.paintIds.first < animation.data.paints.length &&
          animation.data.paints[n.paintIds.first].style == CodecPaintStyle.fill;
    }
    if (n.kind == NodeKind.group && kids.isNotEmpty) {
      for (final int k in kids) {
        final NodeData kn = animation.data.compositions[compIdx].nodes[k];
        if (kn.blendMode != CodecBlendMode.srcOver ||
            kn.masks.isNotEmpty ||
            kn.matteMode != MatteMode.none ||
            kn.effectIds.any(
              (int id) =>
                  id < animation.data.effects.length &&
                  animation.data.effects[id].kind == EffectKind.gaussianBlur,
            )) {
          return false;
        }
        if (!_isSolidFillSubtree(compIdx, k)) return false;
      }
      return true;
    }
    return false;
  }

  void _paintCachedBlurredShape(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    NodeData node, {
    double opacityScale = 1.0,
  }) {
    final int key = (compIdx << 20) | nodeIdx;
    final PaintData pd = animation.data.paints[node.paintIds.first];
    final double desiredScale =
        _canvasCtmScale(canvas).ceilToDouble().clamp(1.0, 4.0);
    ({ui.Image image, ui.Rect dstRect, double rasterScale})? entry =
        animation.cachedBlurredShapes[key];
    if (entry == null || entry.rasterScale < desiredScale - 1e-3) {
      final ui.Path path;
      if (node.geometryIds.length == 1) {
        path = _resolveGeometryPath(node.geometryIds.first);
      } else {
        path = _combinedStaticNodePaths.putIfAbsent(key, () {
          final ui.Path combined = ui.Path();
          for (final int gid in node.geometryIds) {
            combined.addPath(_resolveGeometryPath(gid), ui.Offset.zero);
          }
          return combined;
        });
      }
      final ui.Rect bounds = path.getBounds();
      final double sigma =
          animation.data.effects[node.effectIds.first].params[0];
      final double pad = (sigma * 3.0).ceilToDouble();
      final ui.Rect padded = bounds.inflate(pad);
      final double maxDim = math.max(padded.width, padded.height);
      if (bounds.isEmpty || !padded.isFinite || maxDim <= 0.0) {
        return;
      }
      final double maxAllowedScale = maxDim > 0.0 ? 1024.0 / maxDim : 1.0;
      final double rasterScale =
          math.min(desiredScale, maxAllowedScale).clamp(0.1, 4.0);
      if (entry != null && rasterScale <= entry.rasterScale + 1e-3) {
        // Already cached at the maximum resolution permitted by the 1024px cap.
      } else {
        final int imgW = (padded.width * rasterScale).ceil().clamp(1, 1024);
        final int imgH = (padded.height * rasterScale).ceil().clamp(1, 1024);
        final double dstW = imgW / rasterScale;
        final double dstH = imgH / rasterScale;
        final ui.Rect dstRect =
            ui.Rect.fromLTWH(padded.left, padded.top, dstW, dstH);

        final int baseAlpha = (pd.color >>> 24) & 0xFF;
        final int alpha = (baseAlpha * pd.opacity).round().clamp(0, 255);
        final int argb = (alpha << 24) | (pd.color & 0x00FFFFFF);
        final ui.Shader? resolvedShader = (pd.shaderId != kNoResourceId &&
                pd.shaderId < animation.staticShaders.length)
            ? animation.staticShaders[pd.shaderId]
            : null;

        ui.Image? img;
        try {
          final ui.PictureRecorder rec = ui.PictureRecorder();
          final ui.Canvas off = ui.Canvas(
            rec,
            ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
          );
          off
            ..scale(rasterScale, rasterScale)
            ..translate(-padded.left, -padded.top);
          final ui.Paint layerPaint = ui.Paint()
            ..imageFilter = ui.ImageFilter.blur(
              sigmaX: sigma,
              sigmaY: sigma,
              tileMode: ui.TileMode.decal,
            );
          off.saveLayer(dstRect, layerPaint);
          final ui.Paint fillPaint = ui.Paint()
            ..isAntiAlias = true
            ..style = ui.PaintingStyle.fill
            ..color = ui.Color(argb)
            ..shader = resolvedShader;
          off.drawPath(path, fillPaint);
          off.restore();
          final ui.Picture pic = rec.endRecording();
          try {
            img = pic.toImageSync(imgW, imgH);
          } finally {
            pic.dispose();
          }
        } catch (_) {
          img = null;
        }
        if (img == null) {
          // Graceful fallback to direct mask-filter blur when toImageSync fails.
          _paintShapeNode(
            canvas,
            compIdx,
            nodeIdx,
            node,
            opacityScale: opacityScale,
            maskBlurSigma: sigma,
          );
          return;
        }
        if (entry != null) {
          _prevFrameImages.add(entry.image);
        }
        entry = (image: img, dstRect: dstRect, rasterScale: rasterScale);
        animation.cachedBlurredShapes[key] = entry;
      }
    }

    final int alpha = (opacityScale * 255.0).round().clamp(0, 255);
    if (alpha <= 0) return;
    _scratchPaint
      ..color = ui.Color.fromARGB(alpha, 255, 255, 255)
      ..blendMode = _toUiBlendMode(pd.blendMode)
      ..filterQuality = ui.FilterQuality.high
      ..shader = null
      ..colorFilter = null
      ..imageFilter = null
      ..maskFilter = null;
    canvas.drawImageRect(
      entry.image,
      ui.Rect.fromLTWH(
        0,
        0,
        entry.image.width.toDouble(),
        entry.image.height.toDouble(),
      ),
      entry.dstRect,
      _scratchPaint,
    );
  }

  ui.Path _buildNodeCombinedShapePath(
    int compIdx,
    int nodeIdx,
    NodeData node, {
    required double roundRadius,
    required int? trimFxId,
  }) {
    ui.Path drawPath;
    if (node.geometryIds.length == 1) {
      drawPath = roundRadius > 0.05
          ? _resolveRoundedGeometryPath(node.geometryIds.first, roundRadius)
          : _resolveGeometryPath(node.geometryIds.first);
    } else {
      final int cacheKey = (compIdx << 20) | nodeIdx;
      final ui.Path? cachedCombined =
          roundRadius <= 0.05 ? _combinedStaticNodePaths[cacheKey] : null;
      if (cachedCombined != null) {
        drawPath = cachedCombined;
      } else {
        bool allStatic = roundRadius <= 0.05;
        if (allStatic) {
          for (final int gid in node.geometryIds) {
            if (gid < 0 ||
                gid >= animation.staticPaths.length ||
                animation.staticPaths[gid] == null) {
              allStatic = false;
              break;
            }
          }
        }
        bool anyEvenOdd = false;
        bool anyNonZero = false;
        for (final int gid in node.geometryIds) {
          if (gid < animation.data.geometries.length &&
              animation.data.geometries[gid].fillRule == PathFillRule.evenOdd) {
            anyEvenOdd = true;
          } else {
            anyNonZero = true;
          }
        }
        if (anyEvenOdd && anyNonZero) {
          // Preserve distinct winding rules when a shape combines mixed
          // nonZero and evenOdd geometries by unioning per-rule subpaths.
          final ui.Path nzPath = ui.Path()..fillType = ui.PathFillType.nonZero;
          final ui.Path eoPath = ui.Path()..fillType = ui.PathFillType.evenOdd;
          for (final int gid in node.geometryIds) {
            final ui.Path sub = roundRadius > 0.05
                ? _resolveRoundedGeometryPath(gid, roundRadius)
                : _resolveGeometryPath(gid);
            if (gid < animation.data.geometries.length &&
                animation.data.geometries[gid].fillRule ==
                    PathFillRule.evenOdd) {
              eoPath.addPath(sub, ui.Offset.zero);
            } else {
              nzPath.addPath(sub, ui.Offset.zero);
            }
          }
          drawPath = ui.Path.combine(ui.PathOperation.union, nzPath, eoPath);
        } else {
          drawPath = ui.Path();
          for (final int gid in node.geometryIds) {
            drawPath.addPath(
              roundRadius > 0.05
                  ? _resolveRoundedGeometryPath(gid, roundRadius)
                  : _resolveGeometryPath(gid),
              ui.Offset.zero,
            );
          }
          if (anyEvenOdd) {
            drawPath.fillType = ui.PathFillType.evenOdd;
          }
        }
        if (allStatic) {
          _combinedStaticNodePaths[cacheKey] = drawPath;
        }
      }
    }

    if (trimFxId != null) {
      final Float32List p = evaluator.effectStates[trimFxId].params;
      if (p.length >= 3) {
        final double start = p[0];
        final double end = p[1];
        final double offset = p[2];
        final bool sequential =
            (animation.data.effects[trimFxId].intParams?.firstOrNull ?? 0) ==
                TrimPathMode.individually.index;
        bool staticGeoms = true;
        for (final int gid in node.geometryIds) {
          if (gid < 0 ||
              gid >= animation.staticPaths.length ||
              animation.staticPaths[gid] == null ||
              evaluator.geometryCoordOverrides[gid] != null) {
            staticGeoms = false;
            break;
          }
        }
        if (staticGeoms) {
          final (int, int, int, int, bool, int) trimKey = (
            (compIdx << 20) | nodeIdx,
            (start * 10000.0).round(),
            (end * 10000.0).round(),
            (offset * 10000.0).round(),
            sequential,
            (roundRadius * 100.0).round(),
          );
          final ui.Path? cachedTrim = _trimmedPathCache[trimKey];
          if (cachedTrim != null) {
            return cachedTrim;
          }
          drawPath = _applyTrimPath(drawPath, start, end, offset, sequential);
          if (_trimmedPathCache.length >= _kMaxTrimmedPathCacheEntries) {
            _trimmedPathCache.remove(_trimmedPathCache.keys.first);
          }
          _trimmedPathCache[trimKey] = drawPath;
        } else {
          drawPath = _applyTrimPath(drawPath, start, end, offset, sequential);
        }
      }
    }
    return drawPath;
  }

  void _paintShapeNode(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    NodeData node, {
    double opacityScale = 1.0,
    CodecBlendMode blendModeOverride = CodecBlendMode.srcOver,
    double? maskBlurSigma,
  }) {
    if (node.geometryIds.isEmpty || node.paintIds.isEmpty) return;

    // Inspect shape-level modifier effects (trimPath, roundCorners, repeater)
    int? trimFxId;
    int? roundFxId;
    List<int>? repeaterFxIds;
    for (final int fxId in node.effectIds) {
      if (fxId >= animation.data.effects.length) continue;
      final EffectKind kind = animation.data.effects[fxId].kind;
      if (kind == EffectKind.trimPath) trimFxId = fxId;
      if (kind == EffectKind.roundCorners) roundFxId = fxId;
      if (kind == EffectKind.repeater) {
        (repeaterFxIds ??= <int>[]).add(fxId);
      }
    }

    // Build combined or individual paths (with optional roundCorners filleting)
    final double roundRadius =
        roundFxId != null && evaluator.effectStates[roundFxId].params.isNotEmpty
            ? evaluator.effectStates[roundFxId].params[0]
            : 0.0;

    final ui.Path drawPath = _buildNodeCombinedShapePath(
      compIdx,
      nodeIdx,
      node,
      roundRadius: roundRadius,
      trimFxId: trimFxId,
    );

    // Apply one or more stacked Repeater modifiers with proper anchor pivot
    // `(t -> a -> rot -> scale -> -a)`. Outer repeaters wrap inner repeaters
    // (matching After Effects / Lottie shape stack order).
    if (repeaterFxIds != null && repeaterFxIds.isNotEmpty) {
      final List<int> repeaters = repeaterFxIds;
      void drawRepeaterAt(int depth, double accOpacity) {
        if (depth < 0) {
          _drawPathWithPaints(
            canvas,
            drawPath,
            node.paintIds,
            opacityScale: accOpacity,
            blendModeOverride: blendModeOverride,
            maskBlurSigma: maskBlurSigma,
          );
          return;
        }
        final int rFxId = repeaters[depth];
        final Float32List rp = evaluator.effectStates[rFxId].params;
        if (rp.length < 11) {
          drawRepeaterAt(depth - 1, accOpacity);
          return;
        }
        final int copies = rp[0].round().clamp(0, 128);
        final double off = rp[1];
        final double ax = rp[2], ay = rp[3];
        final double px = rp[4], py = rp[5];
        final double sx = rp[6], sy = rp[7];
        final double rot = rp[8];
        final double startOp = rp[9], endOp = rp[10];
        for (int i = 0; i < copies; i++) {
          final double k = i + off;
          final double frac = copies > 0 ? i / copies : 0.0;
          final double op = startOp + (endOp - startOp) * frac;
          canvas.save();
          if (px != 0.0 || py != 0.0) canvas.translate(px * k, py * k);
          if (ax != 0.0 || ay != 0.0) canvas.translate(ax, ay);
          if (rot != 0.0) canvas.rotate(rot * k);
          if (sx != 1.0 || sy != 1.0) {
            canvas.scale(
                math.pow(sx, k).toDouble(), math.pow(sy, k).toDouble());
          }
          if (ax != 0.0 || ay != 0.0) canvas.translate(-ax, -ay);
          drawRepeaterAt(depth - 1, op * accOpacity);
          canvas.restore();
        }
      }

      drawRepeaterAt(repeaterFxIds.length - 1, opacityScale);
      return;
    }

    _drawPathWithPaints(
      canvas,
      drawPath,
      node.paintIds,
      opacityScale: opacityScale,
      blendModeOverride: blendModeOverride,
      maskBlurSigma: maskBlurSigma,
    );
  }

  void _drawPathWithPaints(
    ui.Canvas canvas,
    ui.Path path,
    List<int> paintIds, {
    double opacityScale = 1.0,
    CodecBlendMode blendModeOverride = CodecBlendMode.srcOver,
    double? maskBlurSigma,
  }) {
    for (int i = 0; i < paintIds.length; i++) {
      final int pid = paintIds[i];
      if (pid >= animation.data.paints.length) continue;
      final PaintData pd = animation.data.paints[pid];
      final EvaluatedPaintState ps = evaluator.paintStates[pid];
      final double effOpacity = (ps.opacity * opacityScale).clamp(0.0, 1.0);
      if (effOpacity <= 1e-4) continue;

      final int baseAlpha = (ps.color >>> 24) & 0xFF;
      final int finalAlpha = (baseAlpha * effOpacity).round().clamp(0, 255);
      final int argb = (finalAlpha << 24) | (ps.color & 0x00FFFFFF);

      ui.Shader? resolvedShader;
      if (pd.shaderId != kNoResourceId &&
          pd.shaderId < animation.staticShaders.length) {
        final EvaluatedShaderState ss = evaluator.shaderStates[pd.shaderId];
        if (ss.dirty) {
          final ShaderData base = animation.data.shaders[pd.shaderId];
          final bool pointsChanged = (ss.startX - base.startX).abs() > 1e-6 ||
              (ss.startY - base.startY).abs() > 1e-6 ||
              (ss.endX - base.endX).abs() > 1e-6 ||
              (ss.endY - base.endY).abs() > 1e-6;
          resolvedShader = buildShaderFromData(
            ShaderData(
              kind: base.kind,
              tileMode: base.tileMode,
              startX: ss.startX,
              startY: ss.startY,
              endX: ss.endX,
              endY: ss.endY,
              radius: (base.kind == ShaderKind.radialGradient && pointsChanged)
                  ? math.sqrt(
                      (ss.endX - ss.startX) * (ss.endX - ss.startX) +
                          (ss.endY - ss.startY) * (ss.endY - ss.startY),
                    )
                  : base.radius,
              focalX: base.focalX,
              focalY: base.focalY,
              focalRadius: base.focalRadius,
              colors: ss.colors ?? base.colors,
              stops: ss.stops ?? base.stops,
              transform: base.transform,
            ),
            data: animation.data,
            customShaderResolver: animation.customShaderResolver,
          );
          if (resolvedShader != null) {
            _currFrameShaders.add(resolvedShader);
          }
        } else {
          resolvedShader = animation.staticShaders[pd.shaderId];
        }
      }

      final CodecBlendMode effectivePaintBlend =
          blendModeOverride != CodecBlendMode.srcOver
              ? blendModeOverride
              : pd.blendMode;
      final bool isolateBlurBlend = maskBlurSigma != null &&
          effectivePaintBlend != CodecBlendMode.srcOver;
      _scratchPaint
        ..style = pd.style == CodecPaintStyle.stroke
            ? ui.PaintingStyle.stroke
            : ui.PaintingStyle.fill
        ..color = ui.Color(argb)
        ..blendMode = isolateBlurBlend
            ? ui.BlendMode.srcOver
            : _toUiBlendMode(effectivePaintBlend)
        ..shader = resolvedShader
        ..colorFilter = null
        ..imageFilter = null
        ..maskFilter = maskBlurSigma != null
            ? ui.MaskFilter.blur(ui.BlurStyle.normal, maskBlurSigma)
            : null;

      void drawTarget(ui.Path targetPath) {
        if (isolateBlurBlend) {
          final ui.Rect pb = targetPath.getBounds();
          final ui.Rect? layerRect =
              pb.isFinite ? pb.inflate(maskBlurSigma * 3.5 + 2.0) : null;
          _layerPaint
            ..color = const ui.Color(0xFFFFFFFF)
            ..blendMode = _toUiBlendMode(effectivePaintBlend)
            ..imageFilter = null
            ..colorFilter = null;
          canvas.saveLayer(layerRect, _layerPaint);
          canvas.drawPath(targetPath, _scratchPaint);
          canvas.restore();
        } else {
          canvas.drawPath(targetPath, _scratchPaint);
        }
      }

      if (pd.style == CodecPaintStyle.stroke) {
        if (ps.strokeWidth <= 1e-4) continue;
        _scratchPaint
          ..strokeWidth = ps.strokeWidth
          ..strokeCap = switch (pd.strokeCap) {
            CodecStrokeCap.butt => ui.StrokeCap.butt,
            CodecStrokeCap.round => ui.StrokeCap.round,
            CodecStrokeCap.square => ui.StrokeCap.square,
          }
          ..strokeJoin = switch (pd.strokeJoin) {
            CodecStrokeJoin.miter => ui.StrokeJoin.miter,
            CodecStrokeJoin.round => ui.StrokeJoin.round,
            CodecStrokeJoin.bevel => ui.StrokeJoin.bevel,
          }
          ..strokeMiterLimit = pd.miterLimit;

        final Float32List? dashArr = ps.dashArray ?? pd.dashArray;
        if (dashArr != null && dashArr.isNotEmpty) {
          final ui.Path dashed = _applyDashPath(path, dashArr, ps.dashOffset);
          drawTarget(dashed);
          continue;
        }
      }

      drawTarget(path);
    }
  }

  void _paintImageNode(
    ui.Canvas canvas,
    NodeData node, {
    double opacityScale = 1.0,
    CodecBlendMode blendModeOverride = CodecBlendMode.srcOver,
  }) {
    ui.Image? img;
    if (_activeImageOverrides != null) {
      final String? nName = animation.data.stringAt(node.nameId);
      if (nName != null) {
        img = _activeImageOverrides![nName];
      }
      if (img == null &&
          node.imageId != kNoResourceId &&
          node.imageId < animation.data.images.length) {
        final String? assetName =
            animation.data.stringAt(animation.data.images[node.imageId].nameId);
        if (assetName != null) {
          img = _activeImageOverrides![assetName];
        }
      }
    }
    if (img == null) {
      if (node.imageId == kNoResourceId ||
          node.imageId >= animation.decodedImages.length) {
        return;
      }
      img = animation.decodedImages[node.imageId];
    }
    if (img == null) return;

    // Deformable UV triangle mesh (`GeometryKind.uvMesh`, e.g. Rive `Mesh`)
    if (node.geometryIds.isNotEmpty) {
      final int gid = node.geometryIds.first;
      if (gid < animation.data.geometries.length) {
        final GeometryData geom = animation.data.geometries[gid];
        if (geom.kind == GeometryKind.uvMesh) {
          final Float32List? coords =
              evaluator.geometryCoordOverrides[gid] ?? geom.coordinates;
          final Float32List? uvs = geom.params;
          final Uint16List? indices = geom.indices;
          if (coords != null &&
              uvs != null &&
              indices != null &&
              coords.length >= 6 &&
              coords.length == uvs.length &&
              indices.length >= 3) {
            final ui.Vertices verts = ui.Vertices.raw(
              ui.VertexMode.triangles,
              coords,
              textureCoordinates: uvs,
              indices: indices,
            );
            final double invW = img.width > 0 ? 1.0 / img.width : 1.0;
            final double invH = img.height > 0 ? 1.0 / img.height : 1.0;
            final ui.ImageShader imgShader = ui.ImageShader(
              img,
              ui.TileMode.clamp,
              ui.TileMode.clamp,
              Float64List.fromList(<double>[
                invW,
                0.0,
                0.0,
                0.0,
                0.0,
                invH,
                0.0,
                0.0,
                0.0,
                0.0,
                1.0,
                0.0,
                0.0,
                0.0,
                0.0,
                1.0,
              ]),
            );
            _currFrameVertices.add(verts);
            _currFrameShaders.add(imgShader);
            final int meshAlpha = (opacityScale * 255.0).round().clamp(0, 255);
            _scratchPaint
              ..color = ui.Color.fromARGB(meshAlpha, 255, 255, 255)
              ..blendMode = _toUiBlendMode(blendModeOverride)
              ..maskFilter = null
              ..filterQuality = ui.FilterQuality.high
              ..shader = imgShader;
            canvas.drawVertices(verts, ui.BlendMode.srcOver, _scratchPaint);
            return;
          }
        }
      }
    }

    final ui.Rect src =
        ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
    final ui.Rect dst = ui.Rect.fromLTWH(
      0,
      0,
      node.imageWidth > 0 ? node.imageWidth : img.width.toDouble(),
      node.imageHeight > 0 ? node.imageHeight : img.height.toDouble(),
    );
    final int alpha = (opacityScale * 255.0).round().clamp(0, 255);
    _scratchPaint
      ..color = ui.Color.fromARGB(alpha, 255, 255, 255)
      ..blendMode = _toUiBlendMode(blendModeOverride)
      ..shader = null
      ..colorFilter = null
      ..imageFilter = null
      ..maskFilter = null
      ..filterQuality = ui.FilterQuality.high;
    canvas.drawImageRect(img, src, dst, _scratchPaint);
  }

  void _paintTextNode(
    ui.Canvas canvas,
    NodeData node, {
    required int compIdx,
    required int nodeIdx,
  }) {
    if (node.textConfigId == kNoResourceId ||
        node.textConfigId >= animation.data.textConfigs.length) {
      return;
    }
    final TextConfigData tc = animation.data.textConfigs[node.textConfigId];
    final ui.TextAlign align = switch (tc.textAlign) {
      1 => ui.TextAlign.center,
      2 => ui.TextAlign.right,
      _ => ui.TextAlign.left,
    };
    final double? liveBoxW = evaluator.liveTextBoxWidths[(compIdx, nodeIdx)];
    final double effectiveBoxW =
        (liveBoxW != null && liveBoxW > 0.0) ? liveBoxW : tc.boxWidth;
    final bool hasBox = effectiveBoxW > 0.0;
    final double layoutWidth = hasBox ? effectiveBoxW : double.infinity;
    final int layoutWidthQ = hasBox ? (layoutWidth * 10.0).round() : -1;
    final bool hasOverflowClip = (tc.overflow == 1 ||
            tc.overflow == 2 ||
            (tc.overflow == 3 && tc.boxHeight > 0.0)) &&
        (effectiveBoxW > 0.0 || tc.boxHeight > 0.0);
    final String? overflowEllipsis =
        (tc.overflow == 3 && hasBox) ? '\u2026' : null;
    final int? overflowMaxLines = overflowEllipsis != null
        ? (tc.boxHeight > 0.0
            ? math.max(
                1,
                (tc.boxHeight /
                        ((tc.lineHeight > 0.0 ? tc.lineHeight : 1.2) *
                            tc.fontSize))
                    .floor(),
              )
            : 1)
        : null;
    if (hasOverflowClip) {
      canvas.save();
      canvas.clipRect(
        ui.Rect.fromLTWH(
          0.0,
          0.0,
          effectiveBoxW > 0.0 ? effectiveBoxW : 1e6,
          tc.boxHeight > 0.0 ? tc.boxHeight : 1e6,
        ),
      );
    }
    try {
      int resolvePaintArgb(int paintId, int fallback) {
        if (paintId != kNoResourceId &&
            paintId < evaluator.paintStates.length) {
          final EvaluatedPaintState ps = evaluator.paintStates[paintId];
          final int a =
              (((ps.color >>> 24) & 0xFF) * ps.opacity).round().clamp(0, 255);
          return (a << 24) | (ps.color & 0x00FFFFFF);
        }
        return fallback;
      }

      (ui.Shader? shader, int shaderId, bool isDynamic) resolvePaintShader(
        int paintId,
      ) {
        if (paintId == kNoResourceId ||
            paintId >= animation.data.paints.length) {
          return (null, kNoResourceId, false);
        }
        final PaintData pd = animation.data.paints[paintId];
        if (pd.shaderId == kNoResourceId ||
            pd.shaderId >= animation.staticShaders.length) {
          return (null, kNoResourceId, false);
        }
        final EvaluatedShaderState ss = evaluator.shaderStates[pd.shaderId];
        if (ss.dirty) {
          final ShaderData base = animation.data.shaders[pd.shaderId];
          final bool pointsChanged = (ss.startX - base.startX).abs() > 1e-6 ||
              (ss.startY - base.startY).abs() > 1e-6 ||
              (ss.endX - base.endX).abs() > 1e-6 ||
              (ss.endY - base.endY).abs() > 1e-6;
          final ui.Shader? dyn = buildShaderFromData(
            ShaderData(
              kind: base.kind,
              tileMode: base.tileMode,
              startX: ss.startX,
              startY: ss.startY,
              endX: ss.endX,
              endY: ss.endY,
              radius: (base.kind == ShaderKind.radialGradient && pointsChanged)
                  ? math.sqrt(
                      (ss.endX - ss.startX) * (ss.endX - ss.startX) +
                          (ss.endY - ss.startY) * (ss.endY - ss.startY),
                    )
                  : base.radius,
              focalX: base.focalX,
              focalY: base.focalY,
              focalRadius: base.focalRadius,
              colors: ss.colors ?? base.colors,
              stops: ss.stops ?? base.stops,
              transform: base.transform,
            ),
            data: animation.data,
            customShaderResolver: animation.customShaderResolver,
          );
          if (dyn != null) {
            _currFrameShaders.add(dyn);
          }
          return (dyn, pd.shaderId, true);
        }
        return (animation.staticShaders[pd.shaderId], pd.shaderId, false);
      }

      (ui.FontWeight? weight, List<ui.FontVariation>? variations)
          resolveFontWeight(
        String? family,
        int rawWeight,
      ) =>
              animation.resolveFontWeight(family, rawWeight);

      String preserveTrailingSpaces(String s, {bool isLastRun = true}) =>
          CompiledAnimation.prepareRiveText(
            s,
            isRive: tc.baselineMode == 1,
            hasBox: hasBox,
            textAlign: tc.textAlign,
            isLastRun: isLastRun,
          );

      double computeRiveTopLead(ui.Paragraph p, String? fam) {
        final List<ui.LineMetrics> metrics = p.computeLineMetrics();
        if (metrics.isEmpty) return 0.0;
        final ui.LineMetrics m = metrics.first;
        final double? hbRatio =
            fam != null ? animation.fontAscentRatioByFamily[fam] : null;
        double targetBaseline =
            hbRatio != null ? hbRatio * tc.fontSize : m.unscaledAscent;
        // When an explicit custom lineHeight on unboxed (autoWidth) text is
        // tighter than the font's natural ascent (e.g. Amiri 1.124*79=88.8px
        // with 68px lineHeight in Treasure Valley), Rive anchors line 0 baseline
        // to lhPx; boxed text (hasBox) passes `height: tc.lineHeight` directly
        // to SkParagraph and uses natural `realAscent`.
        if (!hasBox && tc.lineHeight > 0.0) {
          final double lhPx = tc.lineHeight * tc.fontSize;
          if (targetBaseline > lhPx) {
            targetBaseline = lhPx;
          }
        }
        return m.baseline - targetBaseline;
      }

      double computeVerticalAlignDelta(ui.Paragraph p, double leadOffset) {
        if (tc.boxHeight <= 0.0 || tc.verticalAlign == 0) return 0.0;
        final List<ui.LineMetrics> vMetrics = p.computeLineMetrics();
        double contentH;
        if (vMetrics.isNotEmpty) {
          final ui.LineMetrics last = vMetrics.last;
          // When an explicit Rive lineHeight is larger than natural ascent+descent,
          // Rive computes line bottom as `realAscent + lineHeight * descRatio`
          // rather than inflating descent by the full line box height.
          final double rawSpan = last.unscaledAscent + last.descent;
          final double effectiveDescent =
              (tc.baselineMode == 1 && tc.lineHeight > 0.0 && rawSpan > 1e-3)
                  ? (tc.lineHeight * tc.fontSize * (last.descent / rawSpan))
                  : last.descent;
          contentH = last.baseline + effectiveDescent - leadOffset;
        } else {
          contentH = p.height - leadOffset;
        }
        final double extraH = tc.boxHeight - contentH;
        if (tc.verticalAlign == 1) return extraH * 0.5;
        if (tc.verticalAlign == 2) return extraH;
        return 0.0;
      }

      void applyPaintStyleAttributes(
        ui.Paint fg,
        int paintId, {
        bool isStroke = false,
        double strokeW = 0.0,
      }) {
        if (paintId != kNoResourceId &&
            paintId < animation.data.paints.length) {
          final PaintData pd = animation.data.paints[paintId];
          fg.blendMode = _toUiBlendMode(pd.blendMode);
          if (isStroke) {
            fg
              ..style = ui.PaintingStyle.stroke
              ..strokeWidth = strokeW
              ..strokeCap = switch (pd.strokeCap) {
                CodecStrokeCap.butt => ui.StrokeCap.butt,
                CodecStrokeCap.round => ui.StrokeCap.round,
                CodecStrokeCap.square => ui.StrokeCap.square,
              }
              ..strokeJoin = switch (pd.strokeJoin) {
                CodecStrokeJoin.miter => ui.StrokeJoin.miter,
                CodecStrokeJoin.round => ui.StrokeJoin.round,
                CodecStrokeJoin.bevel => ui.StrokeJoin.bevel,
              }
              ..strokeMiterLimit = pd.miterLimit;
          }
        } else if (isStroke) {
          fg
            ..style = ui.PaintingStyle.stroke
            ..strokeWidth = strokeW;
        }
      }

      // Multi-run styled text (e.g. Rive Text with multiple TextValueRun / TextStyle spans)
      if (tc.runs.isNotEmpty) {
        final List<String> runTexts = <String>[
          for (int ri = 0; ri < tc.runs.length; ri++)
            evaluator.textRunOverrides[(node.textConfigId, ri)] ??
                animation.data.stringAt(tc.runs[ri].textId) ??
                '',
        ];
        final List<int> runColors = <int>[
          for (final TextRunData r in tc.runs)
            resolvePaintArgb(
              r.fillPaintId != kNoResourceId ? r.fillPaintId : tc.fillPaintId,
              0xFF000000,
            ),
        ];
        final List<int> runStrokePaintIds = <int>[
          for (final TextRunData r in tc.runs)
            r.strokePaintId != kNoResourceId
                ? r.strokePaintId
                : tc.strokePaintId,
        ];
        bool hasActiveRunModifier = false;
        for (int ri = 0; ri < tc.runs.length; ri++) {
          final EvaluatedTextRunModifier? mod =
              evaluator.textRunModifiers[(node.textConfigId, ri)];
          if (mod != null && !mod.isIdentity) {
            hasActiveRunModifier = true;
            break;
          }
        }
        if (hasActiveRunModifier) {
          final List<ui.Paragraph?> runParas = List<ui.Paragraph?>.filled(
            tc.runs.length,
            null,
          );
          final List<List<(ui.Paragraph, bool)>> runExtraFillParas =
              List<List<(ui.Paragraph, bool)>>.generate(
            tc.runs.length,
            (_) => <(ui.Paragraph, bool)>[],
          );
          final List<ui.Paragraph?> runStrokeParas = List<ui.Paragraph?>.filled(
            tc.runs.length,
            null,
          );
          final List<bool> runParaIsDyn = List<bool>.filled(
            tc.runs.length,
            false,
          );
          final List<bool> runStrokeIsDyn = List<bool>.filled(
            tc.runs.length,
            false,
          );
          double totalWidth = 0.0;
          double baseDy = tc.baselineMode == 1 ? 0.0 : -tc.fontSize;
          double leadOffset = 0.0;
          bool computedBaseDy = false;
          ui.Paragraph? firstParaForAlign;
          for (int ri = 0; ri < tc.runs.length; ri++) {
            final String runText = runTexts[ri];
            if (runText.isEmpty) continue;
            final TextRunData r = tc.runs[ri];
            final int runPaintId =
                r.fillPaintId != kNoResourceId ? r.fillPaintId : tc.fillPaintId;
            final (ui.Shader? rShader, int rShaderId, bool rDynShader) =
                resolvePaintShader(runPaintId);
            final String? rFamily = animation.data.stringAt(
              r.fontFamilyId != kNoResourceId
                  ? r.fontFamilyId
                  : tc.fontFamilyId,
            );
            final (ui.FontWeight? rWeight, List<ui.FontVariation>? rVars) =
                resolveFontWeight(rFamily, r.fontWeight);
            final int rKey = Object.hash(
              node.textConfigId,
              0x52554E31, // 'RUN1'
              ri,
              runText,
              runColors[ri],
              rShaderId,
            );
            ui.Paragraph? rp = rDynShader ? null : _paragraphCache[rKey];
            if (rp == null) {
              final ui.Paint fg = ui.Paint()
                ..color = rShader != null
                    ? ui.Color.fromARGB(
                        (runColors[ri] >>> 24) & 0xFF,
                        255,
                        255,
                        255,
                      )
                    : ui.Color(runColors[ri])
                ..shader = rShader;
              applyPaintStyleAttributes(fg, runPaintId);
              if (r.blurSigma > 1e-3) {
                fg.maskFilter = ui.MaskFilter.blur(
                  ui.BlurStyle.normal,
                  r.blurSigma,
                );
              }
              final ui.ParagraphBuilder pb = ui.ParagraphBuilder(
                ui.ParagraphStyle(
                  textAlign: ui.TextAlign.left,
                  fontSize: r.fontSize,
                ),
              )
                ..pushStyle(
                  ui.TextStyle(
                    foreground: fg,
                    fontSize: r.fontSize,
                    fontFamily: rFamily,
                    fontWeight: rWeight,
                    fontVariations: rVars,
                    fontStyle:
                        r.italic ? ui.FontStyle.italic : ui.FontStyle.normal,
                    letterSpacing: r.letterSpacing,
                    height:
                        tc.lineHeight > 0.0 && (hasBox || tc.baselineMode == 0)
                            ? tc.lineHeight
                            : null,
                  ),
                )
                ..addText(runText)
                ..pop();
              rp = pb.build()
                ..layout(const ui.ParagraphConstraints(width: double.infinity));
              if (!rDynShader) {
                if (_paragraphCache.length >= 256) {
                  for (final ui.Paragraph p in _paragraphCache.values) {
                    p.dispose();
                  }
                  _paragraphCache.clear();
                }
                _paragraphCache[rKey] = rp;
              }
            }
            runParas[ri] = rp;
            runParaIsDyn[ri] = rDynShader;
            firstParaForAlign ??= rp;
            totalWidth += rp.maxIntrinsicWidth;
            if (!computedBaseDy && tc.baselineMode == 1) {
              computedBaseDy = true;
              leadOffset = computeRiveTopLead(
                rp,
                animation.data.stringAt(tc.fontFamilyId),
              );
              baseDy -= leadOffset;
            }

            // Multi-fill TextStyle extra stacked fill passes (`TextRunData.extraFillPaintIds`).
            for (int ei = 0; ei < r.extraFillPaintIds.length; ei++) {
              final int epid = r.extraFillPaintIds[ei];
              if (epid == kNoResourceId ||
                  epid >= evaluator.paintStates.length) {
                continue;
              }
              final int eArgb = resolvePaintArgb(epid, 0x00000000);
              final (ui.Shader? eShader, int eShaderId, bool eDynShader) =
                  resolvePaintShader(epid);
              final double eBlur = ei < r.extraFillBlurSigmas.length
                  ? r.extraFillBlurSigmas[ei]
                  : 0.0;
              final int eKey = Object.hash(
                node.textConfigId,
                0x52455831, // 'REX1'
                ri,
                ei,
                runText,
                eArgb,
                eShaderId,
                (eBlur * 100).round(),
              );
              ui.Paragraph? ep = eDynShader ? null : _paragraphCache[eKey];
              if (ep == null) {
                final ui.Paint efg = ui.Paint()
                  ..color = eShader != null
                      ? ui.Color.fromARGB((eArgb >>> 24) & 0xFF, 255, 255, 255)
                      : ui.Color(eArgb)
                  ..shader = eShader;
                applyPaintStyleAttributes(efg, epid);
                if (eBlur > 1e-3) {
                  efg.maskFilter = ui.MaskFilter.blur(
                    ui.BlurStyle.normal,
                    eBlur,
                  );
                }
                final ui.ParagraphBuilder epb = ui.ParagraphBuilder(
                  ui.ParagraphStyle(
                    textAlign: ui.TextAlign.left,
                    fontSize: r.fontSize,
                  ),
                )
                  ..pushStyle(
                    ui.TextStyle(
                      foreground: efg,
                      fontSize: r.fontSize,
                      fontFamily: rFamily,
                      fontWeight: rWeight,
                      fontVariations: rVars,
                      fontStyle:
                          r.italic ? ui.FontStyle.italic : ui.FontStyle.normal,
                      letterSpacing: r.letterSpacing,
                      height: tc.lineHeight > 0.0 &&
                              (hasBox || tc.baselineMode == 0)
                          ? tc.lineHeight
                          : null,
                    ),
                  )
                  ..addText(runText)
                  ..pop();
                ep = epb.build()
                  ..layout(
                      const ui.ParagraphConstraints(width: double.infinity));
                if (!eDynShader) {
                  if (_paragraphCache.length >= 256) {
                    for (final ui.Paragraph p in _paragraphCache.values) {
                      p.dispose();
                    }
                    _paragraphCache.clear();
                  }
                  _paragraphCache[eKey] = ep;
                }
              }
              runExtraFillParas[ri].add((ep, eDynShader));
            }

            final int spid = runStrokePaintIds[ri];
            if (spid != kNoResourceId &&
                spid < evaluator.paintStates.length &&
                evaluator.paintStates[spid].strokeWidth > 1e-4) {
              final double sw = evaluator.paintStates[spid].strokeWidth;
              final int sArgb = resolvePaintArgb(spid, 0xFF000000);
              final (ui.Shader? sShader, int sShaderId, bool sDynShader) =
                  resolvePaintShader(spid);
              final int sKey = Object.hash(
                node.textConfigId,
                0x52535431, // 'RST1'
                ri,
                runText,
                sArgb,
                sShaderId,
                (sw * 100).round(),
              );
              ui.Paragraph? sp = sDynShader ? null : _paragraphCache[sKey];
              if (sp == null) {
                final ui.Paint sfg = ui.Paint()
                  ..color = sShader != null
                      ? ui.Color.fromARGB((sArgb >>> 24) & 0xFF, 255, 255, 255)
                      : ui.Color(sArgb)
                  ..shader = sShader;
                applyPaintStyleAttributes(
                  sfg,
                  spid,
                  isStroke: true,
                  strokeW: sw,
                );
                final ui.ParagraphBuilder spb = ui.ParagraphBuilder(
                  ui.ParagraphStyle(
                    textAlign: ui.TextAlign.left,
                    fontSize: r.fontSize,
                  ),
                )
                  ..pushStyle(
                    ui.TextStyle(
                      foreground: sfg,
                      fontSize: r.fontSize,
                      fontFamily: rFamily,
                      fontWeight: rWeight,
                      fontVariations: rVars,
                      fontStyle:
                          r.italic ? ui.FontStyle.italic : ui.FontStyle.normal,
                      letterSpacing: r.letterSpacing,
                      height: tc.lineHeight > 0.0 &&
                              (hasBox || tc.baselineMode == 0)
                          ? tc.lineHeight
                          : null,
                    ),
                  )
                  ..addText(runText)
                  ..pop();
                sp = spb.build()
                  ..layout(
                      const ui.ParagraphConstraints(width: double.infinity));
                if (!sDynShader) {
                  if (_paragraphCache.length >= 256) {
                    for (final ui.Paragraph p in _paragraphCache.values) {
                      p.dispose();
                    }
                    _paragraphCache.clear();
                  }
                  _paragraphCache[sKey] = sp;
                }
              }
              runStrokeParas[ri] = sp;
              runStrokeIsDyn[ri] = sDynShader;
            }
          }
          if (firstParaForAlign != null) {
            baseDy += computeVerticalAlignDelta(firstParaForAlign, leadOffset);
          }
          double curX = hasBox
              ? switch (tc.textAlign) {
                  1 => (tc.boxWidth - totalWidth) * 0.5,
                  2 => tc.boxWidth - totalWidth,
                  _ => 0.0,
                }
              : switch (tc.textAlign) {
                  1 => -totalWidth / 2.0,
                  2 => -totalWidth,
                  _ => 0.0,
                };
          for (int ri = 0; ri < tc.runs.length; ri++) {
            final ui.Paragraph? rp = runParas[ri];
            final List<(ui.Paragraph, bool)> extraFills = runExtraFillParas[ri];
            final ui.Paragraph? sp = runStrokeParas[ri];
            if (rp == null) continue;
            final bool runStrokeFirst = tc.runs[ri].strokeFirst;
            void drawRunPasses(ui.Offset offset) {
              if (runStrokeFirst && sp != null) {
                canvas.drawParagraph(sp, offset);
              }
              canvas.drawParagraph(rp, offset);
              for (final (ui.Paragraph ep, bool _) in extraFills) {
                canvas.drawParagraph(ep, offset);
              }
              if (!runStrokeFirst && sp != null) {
                canvas.drawParagraph(sp, offset);
              }
            }

            final double rw = rp.maxIntrinsicWidth;
            final EvaluatedTextRunModifier? mod =
                evaluator.textRunModifiers[(node.textConfigId, ri)];
            if (mod == null || mod.isIdentity) {
              drawRunPasses(ui.Offset(curX, baseDy));
            } else if (mod.opacity > 1e-4) {
              final List<ui.LineMetrics> metrics = rp.computeLineMetrics();
              final double runBaseline =
                  metrics.isNotEmpty ? metrics.first.baseline : tc.fontSize;
              final double pivotX = rw * 0.5;
              final double pivotY = runBaseline;
              canvas.save();
              canvas.translate(
                  curX + pivotX + mod.dx, baseDy + pivotY + mod.dy);
              if (mod.rotation != 0.0) canvas.rotate(mod.rotation);
              if (mod.scaleX != 1.0 || mod.scaleY != 1.0) {
                canvas.scale(mod.scaleX, mod.scaleY);
              }
              canvas.translate(-pivotX, -pivotY);
              if (mod.opacity < 0.999) {
                final ui.Paint opPaint = ui.Paint()
                  ..color = ui.Color.fromARGB(
                    (mod.opacity * 255.0).round().clamp(0, 255),
                    255,
                    255,
                    255,
                  );
                canvas.saveLayer(null, opPaint);
                drawRunPasses(ui.Offset.zero);
                canvas.restore();
              } else {
                drawRunPasses(ui.Offset.zero);
              }
              canvas.restore();
            }
            curX += rw;
            if (runParaIsDyn[ri]) {
              rp.dispose();
            }
            for (final (ui.Paragraph ep, bool isDyn) in extraFills) {
              if (isDyn) ep.dispose();
            }
            if (sp != null && runStrokeIsDyn[ri]) {
              sp.dispose();
            }
          }
          return;
        }
        bool anyDynShader = false;
        final List<(ui.Shader?, int, bool)> runShaders =
            <(ui.Shader?, int, bool)>[
          for (final TextRunData r in tc.runs)
            resolvePaintShader(
              r.fillPaintId != kNoResourceId ? r.fillPaintId : tc.fillPaintId,
            ),
        ];
        for (final (_, _, bool dyn) in runShaders) {
          if (dyn) {
            anyDynShader = true;
            break;
          }
        }
        final int key = Object.hash(
          node.textConfigId,
          0x52554E53, // 'RUNS'
          layoutWidthQ,
          Object.hashAll(runTexts),
          Object.hashAll(runColors),
          Object.hashAll(<int>[for (final (_, int sid, _) in runShaders) sid]),
        );
        ui.Paragraph? paragraph = anyDynShader ? null : _paragraphCache[key];
        if (paragraph == null) {
          final ui.ParagraphBuilder pb = ui.ParagraphBuilder(
            ui.ParagraphStyle(
              textAlign: hasBox ? align : ui.TextAlign.left,
              fontSize: tc.fontSize,
              maxLines: overflowMaxLines,
              ellipsis: overflowEllipsis,
            ),
          );
          for (int ri = 0; ri < tc.runs.length; ri++) {
            final TextRunData r = tc.runs[ri];
            final String runText = runTexts[ri];
            if (runText.isEmpty) continue;
            final int runPaintId =
                r.fillPaintId != kNoResourceId ? r.fillPaintId : tc.fillPaintId;
            final ui.Shader? rShader = runShaders[ri].$1;
            final ui.Paint fg = ui.Paint()
              ..color = rShader != null
                  ? ui.Color.fromARGB(
                      (runColors[ri] >>> 24) & 0xFF,
                      255,
                      255,
                      255,
                    )
                  : ui.Color(runColors[ri])
              ..shader = rShader;
            applyPaintStyleAttributes(fg, runPaintId);
            if (r.blurSigma > 1e-3) {
              fg.maskFilter = ui.MaskFilter.blur(
                ui.BlurStyle.normal,
                r.blurSigma,
              );
            }
            final String? rFamily = animation.data.stringAt(
              r.fontFamilyId != kNoResourceId
                  ? r.fontFamilyId
                  : tc.fontFamilyId,
            );
            final (ui.FontWeight? rWeight, List<ui.FontVariation>? rVars) =
                resolveFontWeight(rFamily, r.fontWeight);
            final String effectiveRunText = (ri == tc.runs.length - 1)
                ? preserveTrailingSpaces(runText)
                : runText;
            pb
              ..pushStyle(
                ui.TextStyle(
                  foreground: fg,
                  fontSize: r.fontSize,
                  fontFamily: rFamily,
                  fontWeight: rWeight,
                  fontVariations: rVars,
                  fontStyle:
                      r.italic ? ui.FontStyle.italic : ui.FontStyle.normal,
                  letterSpacing: r.letterSpacing,
                  height:
                      tc.lineHeight > 0.0 && (hasBox || tc.baselineMode == 0)
                          ? tc.lineHeight
                          : null,
                ),
              )
              ..addText(effectiveRunText)
              ..pop();
          }
          paragraph = pb.build()
            ..layout(ui.ParagraphConstraints(width: layoutWidth));
          if (!anyDynShader) {
            if (_paragraphCache.length >= 256) {
              for (final ui.Paragraph p in _paragraphCache.values) {
                p.dispose();
              }
              _paragraphCache.clear();
            }
            _paragraphCache[key] = paragraph;
          }
        }
        final double dx = hasBox
            ? 0.0
            : switch (tc.textAlign) {
                1 => -paragraph.maxIntrinsicWidth / 2.0,
                2 => -paragraph.maxIntrinsicWidth,
                _ => 0.0,
              };
        double dy = tc.baselineMode == 1 ? 0.0 : -tc.fontSize;
        double leadOffset = 0.0;
        if (tc.baselineMode == 1) {
          leadOffset = computeRiveTopLead(
            paragraph,
            animation.data.stringAt(tc.fontFamilyId),
          );
          dy -= leadOffset;
        }
        dy += computeVerticalAlignDelta(paragraph, leadOffset);

        bool anyBackStroke = false;
        bool anyFrontStroke = false;
        for (int ri = 0; ri < tc.runs.length; ri++) {
          final int spid = runStrokePaintIds[ri];
          if (spid != kNoResourceId &&
              spid < evaluator.paintStates.length &&
              evaluator.paintStates[spid].strokeWidth > 1e-4) {
            if (tc.runs[ri].strokeFirst) {
              anyBackStroke = true;
            } else {
              anyFrontStroke = true;
            }
          }
        }

        void drawMultiRunStrokePass({required bool strokeFirstPass}) {
          bool anyDynStrokeShader = false;
          final List<int> runStrokeColors = <int>[
            for (int ri = 0; ri < tc.runs.length; ri++)
              (tc.runs[ri].strokeFirst == strokeFirstPass &&
                      runStrokePaintIds[ri] != kNoResourceId)
                  ? resolvePaintArgb(runStrokePaintIds[ri], 0x00000000)
                  : 0x00000000,
          ];
          final List<int> runStrokeWidthsQ = <int>[
            for (int ri = 0; ri < tc.runs.length; ri++)
              (tc.runs[ri].strokeFirst == strokeFirstPass &&
                      runStrokePaintIds[ri] != kNoResourceId &&
                      runStrokePaintIds[ri] < evaluator.paintStates.length)
                  ? (evaluator.paintStates[runStrokePaintIds[ri]].strokeWidth *
                          100)
                      .round()
                  : 0,
          ];
          final List<(ui.Shader?, int, bool)> runStrokeShaders =
              <(ui.Shader?, int, bool)>[
            for (int ri = 0; ri < tc.runs.length; ri++)
              tc.runs[ri].strokeFirst == strokeFirstPass
                  ? resolvePaintShader(runStrokePaintIds[ri])
                  : (null, kNoResourceId, false),
          ];
          for (final (_, _, bool dyn) in runStrokeShaders) {
            if (dyn) {
              anyDynStrokeShader = true;
              break;
            }
          }
          final int strokeKey = Object.hash(
            node.textConfigId,
            strokeFirstPass ? 0x52535442 : 0x52535452, // 'RSTB' / 'RSTR'
            layoutWidthQ,
            Object.hashAll(runTexts),
            Object.hashAll(runStrokeColors),
            Object.hashAll(runStrokeWidthsQ),
            Object.hashAll(
              <int>[for (final (_, int sid, _) in runStrokeShaders) sid],
            ),
          );
          ui.Paragraph? strokePara =
              anyDynStrokeShader ? null : _paragraphCache[strokeKey];
          if (strokePara == null) {
            final ui.ParagraphBuilder spb = ui.ParagraphBuilder(
              ui.ParagraphStyle(
                textAlign: hasBox ? align : ui.TextAlign.left,
                fontSize: tc.fontSize,
                maxLines: overflowMaxLines,
                ellipsis: overflowEllipsis,
              ),
            );
            for (int ri = 0; ri < tc.runs.length; ri++) {
              final TextRunData r = tc.runs[ri];
              final String runText = runTexts[ri];
              if (runText.isEmpty) continue;
              final int spid = runStrokePaintIds[ri];
              final bool hasRunStroke = r.strokeFirst == strokeFirstPass &&
                  spid != kNoResourceId &&
                  spid < evaluator.paintStates.length &&
                  evaluator.paintStates[spid].strokeWidth > 1e-4;
              final ui.Paint sfg = ui.Paint();
              if (hasRunStroke) {
                final ui.Shader? sShader = runStrokeShaders[ri].$1;
                sfg
                  ..color = sShader != null
                      ? ui.Color.fromARGB(
                          (runStrokeColors[ri] >>> 24) & 0xFF,
                          255,
                          255,
                          255,
                        )
                      : ui.Color(runStrokeColors[ri])
                  ..shader = sShader;
                applyPaintStyleAttributes(
                  sfg,
                  spid,
                  isStroke: true,
                  strokeW: evaluator.paintStates[spid].strokeWidth,
                );
              } else {
                sfg.color = const ui.Color(0x00000000);
              }
              final String? rFamily = animation.data.stringAt(
                r.fontFamilyId != kNoResourceId
                    ? r.fontFamilyId
                    : tc.fontFamilyId,
              );
              final (ui.FontWeight? rWeight, List<ui.FontVariation>? rVars) =
                  resolveFontWeight(rFamily, r.fontWeight);
              final String effectiveRunText = (ri == tc.runs.length - 1)
                  ? preserveTrailingSpaces(runText)
                  : runText;
              spb
                ..pushStyle(
                  ui.TextStyle(
                    foreground: sfg,
                    fontSize: r.fontSize,
                    fontFamily: rFamily,
                    fontWeight: rWeight,
                    fontVariations: rVars,
                    fontStyle:
                        r.italic ? ui.FontStyle.italic : ui.FontStyle.normal,
                    letterSpacing: r.letterSpacing,
                    height:
                        tc.lineHeight > 0.0 && (hasBox || tc.baselineMode == 0)
                            ? tc.lineHeight
                            : null,
                  ),
                )
                ..addText(effectiveRunText)
                ..pop();
            }
            strokePara = spb.build()
              ..layout(ui.ParagraphConstraints(width: layoutWidth));
            if (!anyDynStrokeShader) {
              if (_paragraphCache.length >= 256) {
                for (final ui.Paragraph p in _paragraphCache.values) {
                  p.dispose();
                }
                _paragraphCache.clear();
              }
              _paragraphCache[strokeKey] = strokePara;
            }
          }
          canvas.drawParagraph(strokePara, ui.Offset(dx, dy));
          if (anyDynStrokeShader) {
            strokePara.dispose();
          }
        }

        if (anyBackStroke) {
          drawMultiRunStrokePass(strokeFirstPass: true);
        }
        canvas.drawParagraph(paragraph, ui.Offset(dx, dy));

        // Multi-fill TextStyle extra stacked fill passes (`TextRunData.extraFillPaintIds`).
        int maxExtraFills = 0;
        for (final TextRunData r in tc.runs) {
          if (r.extraFillPaintIds.length > maxExtraFills) {
            maxExtraFills = r.extraFillPaintIds.length;
          }
        }
        for (int extraIdx = 0; extraIdx < maxExtraFills; extraIdx++) {
          bool extraDynShader = false;
          final List<int> extraColors = <int>[];
          final List<(ui.Shader?, int, bool)> extraShaders =
              <(ui.Shader?, int, bool)>[];
          for (final TextRunData r in tc.runs) {
            final int epid = extraIdx < r.extraFillPaintIds.length
                ? r.extraFillPaintIds[extraIdx]
                : kNoResourceId;
            if (epid != kNoResourceId) {
              extraColors.add(resolvePaintArgb(epid, 0x00000000));
              final (ui.Shader?, int, bool) sh = resolvePaintShader(epid);
              extraShaders.add(sh);
              if (sh.$3) extraDynShader = true;
            } else {
              extraColors.add(0x00000000);
              extraShaders.add((null, kNoResourceId, false));
            }
          }
          final int extraKey = Object.hash(
            node.textConfigId,
            0x45464C30 + extraIdx,
            layoutWidthQ,
            Object.hashAll(runTexts),
            Object.hashAll(extraColors),
            Object.hashAll(
                <int>[for (final (_, int sid, _) in extraShaders) sid]),
          );
          ui.Paragraph? extraPara =
              extraDynShader ? null : _paragraphCache[extraKey];
          if (extraPara == null) {
            final ui.ParagraphBuilder epb = ui.ParagraphBuilder(
              ui.ParagraphStyle(
                textAlign: hasBox ? align : ui.TextAlign.left,
                fontSize: tc.fontSize,
                maxLines: overflowMaxLines,
                ellipsis: overflowEllipsis,
              ),
            );
            for (int ri = 0; ri < tc.runs.length; ri++) {
              final TextRunData r = tc.runs[ri];
              final String runText = runTexts[ri];
              if (runText.isEmpty) continue;
              final int epid = extraIdx < r.extraFillPaintIds.length
                  ? r.extraFillPaintIds[extraIdx]
                  : kNoResourceId;
              final ui.Paint efg = ui.Paint();
              if (epid != kNoResourceId) {
                final ui.Shader? eShader = extraShaders[ri].$1;
                efg
                  ..color = eShader != null
                      ? ui.Color.fromARGB(
                          (extraColors[ri] >>> 24) & 0xFF,
                          255,
                          255,
                          255,
                        )
                      : ui.Color(extraColors[ri])
                  ..shader = eShader;
                applyPaintStyleAttributes(efg, epid);
                final double eBlur = extraIdx < r.extraFillBlurSigmas.length
                    ? r.extraFillBlurSigmas[extraIdx]
                    : 0.0;
                if (eBlur > 1e-3) {
                  efg.maskFilter = ui.MaskFilter.blur(
                    ui.BlurStyle.normal,
                    eBlur,
                  );
                }
              } else {
                efg.color = const ui.Color(0x00000000);
              }
              final String? rFamily = animation.data.stringAt(
                r.fontFamilyId != kNoResourceId
                    ? r.fontFamilyId
                    : tc.fontFamilyId,
              );
              final (ui.FontWeight? rWeight, List<ui.FontVariation>? rVars) =
                  resolveFontWeight(rFamily, r.fontWeight);
              final String effectiveRunText = (ri == tc.runs.length - 1)
                  ? preserveTrailingSpaces(runText)
                  : runText;
              epb
                ..pushStyle(
                  ui.TextStyle(
                    foreground: efg,
                    fontSize: r.fontSize,
                    fontFamily: rFamily,
                    fontWeight: rWeight,
                    fontVariations: rVars,
                    fontStyle:
                        r.italic ? ui.FontStyle.italic : ui.FontStyle.normal,
                    letterSpacing: r.letterSpacing,
                    height:
                        tc.lineHeight > 0.0 && (hasBox || tc.baselineMode == 0)
                            ? tc.lineHeight
                            : null,
                  ),
                )
                ..addText(effectiveRunText)
                ..pop();
            }
            extraPara = epb.build()
              ..layout(ui.ParagraphConstraints(width: layoutWidth));
            if (!extraDynShader) {
              if (_paragraphCache.length >= 256) {
                for (final ui.Paragraph p in _paragraphCache.values) {
                  p.dispose();
                }
                _paragraphCache.clear();
              }
              _paragraphCache[extraKey] = extraPara;
            }
          }
          canvas.drawParagraph(extraPara, ui.Offset(dx, dy));
          if (extraDynShader) {
            extraPara.dispose();
          }
        }

        if (anyFrontStroke) {
          drawMultiRunStrokePass(strokeFirstPass: false);
        }

        if (anyDynShader) {
          paragraph.dispose();
        }
        return;
      }

      final String text = evaluator.textRunOverrides[(node.textConfigId, 0)] ??
          animation.data.stringAt(tc.textId) ??
          '';
      if (text.isEmpty) return;

      final String? baseFamily = animation.data.stringAt(tc.fontFamilyId);
      final (ui.FontWeight? weight, List<ui.FontVariation>? variations) =
          resolveFontWeight(baseFamily, tc.fontWeight);

      void drawPass(
        int passTag,
        int argb, {
        int paintId = kNoResourceId,
        bool isStroke = false,
        double strokeW = 0.0,
      }) {
        final (ui.Shader? passShader, int passShaderId, bool passDynShader) =
            resolvePaintShader(paintId);
        final List<String> lines = hasBox ? <String>[text] : text.split('\n');
        final double lineStep =
            (tc.lineHeight > 0.0 ? tc.lineHeight : 1.2) * tc.fontSize;
        double leadOffset = 0.0;
        for (int li = 0; li < lines.length; li++) {
          final String lineText = lines[li];
          if (lineText.isEmpty) continue;
          final int key = Object.hash(
            node.textConfigId,
            passTag,
            li,
            layoutWidthQ,
            lineText,
            argb,
            passShaderId,
            isStroke ? (strokeW * 100).round() : 0,
          );
          ui.Paragraph? paragraph = passDynShader ? null : _paragraphCache[key];
          if (paragraph == null) {
            final ui.Paint fg = ui.Paint()
              ..color = passShader != null
                  ? ui.Color.fromARGB((argb >>> 24) & 0xFF, 255, 255, 255)
                  : ui.Color(argb)
              ..shader = passShader;
            applyPaintStyleAttributes(
              fg,
              paintId,
              isStroke: isStroke,
              strokeW: strokeW,
            );
            final ui.ParagraphBuilder pb = ui.ParagraphBuilder(
              ui.ParagraphStyle(
                textAlign: hasBox ? align : ui.TextAlign.left,
                fontSize: tc.fontSize,
                maxLines: overflowMaxLines,
                ellipsis: overflowEllipsis,
              ),
            )
              ..pushStyle(
                ui.TextStyle(
                  foreground: fg,
                  fontSize: tc.fontSize,
                  fontFamily: baseFamily,
                  fontWeight: weight,
                  fontVariations: variations,
                  fontStyle:
                      tc.italic ? ui.FontStyle.italic : ui.FontStyle.normal,
                  letterSpacing: tc.letterSpacing,
                  height: hasBox && tc.lineHeight > 0.0 ? tc.lineHeight : null,
                ),
              )
              ..addText(preserveTrailingSpaces(lineText));

            paragraph = pb.build()
              ..layout(ui.ParagraphConstraints(width: layoutWidth));
            // Bound cache size to avoid unbounded growth on dynamically color-animated text
            if (!passDynShader) {
              if (_paragraphCache.length >= 256) {
                for (final ui.Paragraph p in _paragraphCache.values) {
                  p.dispose();
                }
                _paragraphCache.clear();
              }
              _paragraphCache[key] = paragraph;
            }
          }

          final double dx = hasBox
              ? 0.0
              : switch (tc.textAlign) {
                  1 => -paragraph.maxIntrinsicWidth / 2.0,
                  2 => -paragraph.maxIntrinsicWidth,
                  _ => 0.0,
                };
          // Match Lottie's `-fontSize` baseline convention (baselineMode == 0),
          // or Rive's top-origin paragraph layout (`baseline = -realAscent`,
          // no extra top half-leading; baselineMode == 1).
          double dy;
          if (tc.baselineMode == 1) {
            if (li == 0) {
              leadOffset = computeRiveTopLead(
                paragraph,
                animation.data.stringAt(tc.fontFamilyId),
              );
            }
            dy = li * lineStep - leadOffset;
          } else {
            final double boxTopLead = hasBox && tc.lineHeight > 0.0
                ? (tc.lineHeight - 1.0) * tc.fontSize * 0.5
                : 0.0;
            dy = li * lineStep - tc.fontSize - boxTopLead;
          }
          if (hasBox) {
            dy += computeVerticalAlignDelta(paragraph, leadOffset);
          }
          canvas.drawParagraph(paragraph, ui.Offset(dx, dy));
          if (passDynShader) {
            paragraph.dispose();
          }
        }
      }

      void drawFill() {
        if (tc.fillPaintId != kNoResourceId &&
            tc.fillPaintId < evaluator.paintStates.length) {
          drawPass(
            0,
            resolvePaintArgb(tc.fillPaintId, 0xFF000000),
            paintId: tc.fillPaintId,
          );
        } else if (tc.strokePaintId == kNoResourceId) {
          drawPass(0, 0xFF000000);
        }
      }

      void drawStroke() {
        if (tc.strokePaintId != kNoResourceId &&
            tc.strokePaintId < evaluator.paintStates.length) {
          final EvaluatedPaintState ps =
              evaluator.paintStates[tc.strokePaintId];
          if (ps.strokeWidth > 1e-4) {
            drawPass(
              1,
              resolvePaintArgb(tc.strokePaintId, 0xFF000000),
              paintId: tc.strokePaintId,
              isStroke: true,
              strokeW: ps.strokeWidth,
            );
          }
        }
      }

      if (tc.strokeFirst) {
        drawStroke();
        drawFill();
      } else {
        drawFill();
        drawStroke();
      }
    } finally {
      if (hasOverflowClip) {
        canvas.restore();
      }
    }
  }

  ui.Path _resolveRoundedGeometryPath(int geomId, double radius) {
    if (geomId < 0 || geomId >= animation.data.geometries.length) {
      return ui.Path();
    }
    final GeometryData g = animation.data.geometries[geomId];
    if (g.kind == GeometryKind.rect) {
      final Float32List base = evaluator.geometryParamOverrides[geomId] ??
          g.params ??
          Float32List(6);
      if (base.length >= 4) {
        final Float32List rounded = Float32List.fromList(<double>[
          base[0],
          base[1],
          base[2],
          base[3],
          math.max(base.length > 4 ? base[4] : 0.0, radius),
          math.max(base.length > 5 ? base[5] : 0.0, radius),
        ]);
        return buildPathFromGeometry(g, overrideParams: rounded);
      }
    }
    if (g.kind == GeometryKind.polystar) {
      final Float32List? p =
          evaluator.geometryParamOverrides[geomId] ?? g.params;
      if (p != null && p.length >= 6) {
        final bool isStar = p[0] >= 0.5;
        final int numPts = math.max(3, p[1].round());
        final double cx = p[2], cy = p[3];
        final double outerR = p[4], innerR = p[5];
        final double outerRound = p.length > 6 ? p[6] : 0.0;
        final double innerRound = p.length > 7 ? p[7] : 0.0;
        final double rot = p.length > 8 ? p[8] : 0.0;
        if (outerRound.abs() <= 1e-4 && (!isStar || innerRound.abs() <= 1e-4)) {
          final int total = isStar ? numPts * 2 : numPts;
          final double step = (2 * math.pi) / total;
          final List<(double, double)> pts = <(double, double)>[
            for (int i = 0; i < total; i++)
              (
                cx +
                    math.cos(rot - math.pi / 2 + i * step) *
                        ((isStar && i.isOdd) ? innerR : outerR),
                cy +
                    math.sin(rot - math.pi / 2 + i * step) *
                        ((isStar && i.isOdd) ? innerR : outerR),
              ),
          ];
          return _roundPolygonPoints(pts, radius,
              closed: true, fillRule: g.fillRule);
        }
      }
    }
    if ((g.kind == GeometryKind.staticPath ||
            g.kind == GeometryKind.morphPath) &&
        g.verbs != null &&
        g.coordinates != null) {
      final Uint8List verbs = g.verbs!;
      final Float32List coords =
          evaluator.geometryCoordOverrides[geomId] ?? g.coordinates!;
      // Round polygonal vertices (moveTo + lineTo or straight cubicTo chains)
      // using Lottie's exact cubic fillet magic constant (0.5519).
      final List<(double, double)> pts = <(double, double)>[];
      bool closed = false;
      bool allPoly = true;
      int ci = 0;
      for (final int v in verbs) {
        if (v == PathVerb.moveTo || v == PathVerb.lineTo) {
          if (ci + 2 <= coords.length) pts.add((coords[ci], coords[ci + 1]));
          ci += 2;
        } else if (v == PathVerb.cubicTo) {
          if (ci + 6 <= coords.length && pts.isNotEmpty) {
            final (double prevX, double prevY) = pts.last;
            final double c1x = coords[ci], c1y = coords[ci + 1];
            final double c2x = coords[ci + 2], c2y = coords[ci + 3];
            final double ex = coords[ci + 4], ey = coords[ci + 5];
            if ((c1x - prevX).abs() < 1e-3 &&
                (c1y - prevY).abs() < 1e-3 &&
                (c2x - ex).abs() < 1e-3 &&
                (c2y - ey).abs() < 1e-3) {
              pts.add((ex, ey));
              ci += 6;
            } else {
              allPoly = false;
              break;
            }
          } else {
            allPoly = false;
            break;
          }
        } else if (v == PathVerb.close) {
          closed = true;
        } else {
          allPoly = false;
          break;
        }
      }
      if (closed && pts.length > 1) {
        final double dx = pts.first.$1 - pts.last.$1;
        final double dy = pts.first.$2 - pts.last.$2;
        if (dx * dx + dy * dy < 1e-6) {
          pts.removeLast();
        }
      }
      if (allPoly && pts.length >= 3) {
        return _roundPolygonPoints(
          pts,
          radius,
          closed: closed,
          fillRule: g.fillRule,
        );
      }
    }
    return _resolveGeometryPath(geomId);
  }

  static ui.Path _roundPolygonPoints(
    List<(double, double)> pts,
    double radius, {
    required bool closed,
    required PathFillRule fillRule,
  }) {
    const double kRoundMagic = 0.5519;
    final ui.Path out = ui.Path()
      ..fillType = fillRule == PathFillRule.evenOdd
          ? ui.PathFillType.evenOdd
          : ui.PathFillType.nonZero;
    final int n = pts.length;
    bool started = false;
    for (int i = 0; i < n; i++) {
      if (!closed && (i == 0 || i == n - 1)) {
        if (!started) {
          out.moveTo(pts[i].$1, pts[i].$2);
          started = true;
        } else {
          out.lineTo(pts[i].$1, pts[i].$2);
        }
        continue;
      }
      final (double px, double py) = pts[(i - 1 + n) % n];
      final (double cx, double cy) = pts[i];
      final (double nx, double ny) = pts[(i + 1) % n];
      final double d1x = px - cx, d1y = py - cy;
      final double d2x = nx - cx, d2y = ny - cy;
      final double len1 = math.sqrt(d1x * d1x + d1y * d1y);
      final double len2 = math.sqrt(d2x * d2x + d2y * d2y);
      if (len1 < 1e-4 || len2 < 1e-4) continue;
      final double r1 = math.min(radius, len1 * 0.5);
      final double r2 = math.min(radius, len2 * 0.5);
      final double s1x = cx + d1x / len1 * r1;
      final double s1y = cy + d1y / len1 * r1;
      final double s2x = cx + d2x / len2 * r2;
      final double s2y = cy + d2y / len2 * r2;
      if (!started) {
        out.moveTo(s1x, s1y);
        started = true;
      } else {
        out.lineTo(s1x, s1y);
      }
      final double c1x = s1x + (cx - s1x) * kRoundMagic;
      final double c1y = s1y + (cy - s1y) * kRoundMagic;
      final double c2x = s2x + (cx - s2x) * kRoundMagic;
      final double c2y = s2y + (cy - s2y) * kRoundMagic;
      out.cubicTo(c1x, c1y, c2x, c2y, s2x, s2y);
    }
    if (closed) out.close();
    return out;
  }

  ui.Path _resolveGeometryPath(int geomId) {
    if (geomId < 0 || geomId >= animation.data.geometries.length) {
      return ui.Path();
    }
    final ui.Path? staticPath = animation.staticPaths[geomId];
    if (staticPath != null) return staticPath;
    final ui.Path scratch = _dynamicGeomPaths[geomId] ??= ui.Path();
    return buildPathFromGeometry(
      animation.data.geometries[geomId],
      overrideCoords: evaluator.geometryCoordOverrides[geomId],
      overrideParams: evaluator.geometryParamOverrides[geomId],
      targetPath: scratch,
    );
  }

  ui.ImageFilter? _buildNodeImageFilter(NodeData node) {
    ui.ImageFilter? composed;
    int colorFxCount = 0;
    for (final int fxId in node.effectIds) {
      if (fxId >= animation.data.effects.length) continue;
      final EffectKind k = animation.data.effects[fxId].kind;
      if (k == EffectKind.colorMatrix ||
          k == EffectKind.fillOverlay ||
          k == EffectKind.tint) {
        colorFxCount++;
      }
    }
    final bool hasBlur = node.effectIds.any(
      (int id) =>
          id < animation.data.effects.length &&
          animation.data.effects[id].kind == EffectKind.gaussianBlur &&
          !_isLiveInnerFeatherEffect(animation.data.effects[id]),
    );
    // When multiple filter primitives (e.g., blur + colorMatrix or chained
    // color filters from SVG `<filter>` DAGs) are present, compose them in
    // document order using `ui.ImageFilter.compose`.
    final bool foldColorIntoImageFilter = hasBlur || colorFxCount > 1;

    for (final int fxId in node.effectIds) {
      if (fxId >= animation.data.effects.length) continue;
      final EffectData fx = animation.data.effects[fxId];
      if (_isLiveInnerFeatherEffect(fx)) continue;
      final EvaluatedEffectState fxState = evaluator.effectStates[fxId];
      final Float32List p = fxState.params;
      ui.ImageFilter? next;
      if (fx.kind == EffectKind.gaussianBlur && p.length >= 2) {
        if (p[0] > 0.05 || p[1] > 0.05) {
          next = ui.ImageFilter.blur(
            sigmaX: p[0],
            sigmaY: p[1],
            tileMode: ui.TileMode.decal,
          );
        }
      } else if (foldColorIntoImageFilter) {
        next = _buildSingleColorFilter(
          fx,
          p,
          colorOverride: fxState.colorOverride,
          skipTint: animation.tintEffectProgram != null,
        );
      }
      if (next != null) {
        composed = composed == null
            ? next
            : ui.ImageFilter.compose(outer: next, inner: composed);
      }
    }
    return composed;
  }

  ui.ColorFilter? _buildSingleColorFilter(
    EffectData fx,
    Float32List p, {
    int? colorOverride,
    bool skipTint = false,
  }) {
    if (fx.kind == EffectKind.colorMatrix && p.length == 20) {
      return ui.ColorFilter.matrix(p.toList());
    }
    if (fx.kind == EffectKind.fillOverlay &&
        (colorOverride != null ||
            (fx.intParams != null && fx.intParams!.isNotEmpty))) {
      final double op = p.isNotEmpty ? p[0].clamp(0.0, 1.0) : 1.0;
      final int c = colorOverride ?? fx.intParams!.first;
      final int a = (((c >>> 24) & 0xFF) * op).round().clamp(0, 255);
      return ui.ColorFilter.mode(
        ui.Color((a << 24) | (c & 0x00FFFFFF)),
        ui.BlendMode.srcATop,
      );
    }
    if (!skipTint &&
        fx.kind == EffectKind.tint &&
        p.isNotEmpty &&
        fx.intParams != null &&
        fx.intParams!.length >= 2) {
      final double amt = p[0].clamp(0.0, 1.0);
      if (amt <= 1e-4) return null;
      final int blk = fx.intParams![0];
      final int wht = fx.intParams![1];
      final double br = ((blk >>> 16) & 0xFF) / 255.0;
      final double bg = ((blk >>> 8) & 0xFF) / 255.0;
      final double bb = (blk & 0xFF) / 255.0;
      final double wr = ((wht >>> 16) & 0xFF) / 255.0;
      final double wg = ((wht >>> 8) & 0xFF) / 255.0;
      final double wb = (wht & 0xFF) / 255.0;
      final double dr = wr - br, dg = wg - bg, db = wb - bb;
      final double inv = 1.0 - amt;
      return ui.ColorFilter.matrix(<double>[
        inv + amt * 0.2126 * dr,
        amt * 0.7152 * dr,
        amt * 0.0722 * dr,
        0,
        amt * br * 255,
        amt * 0.2126 * dg,
        inv + amt * 0.7152 * dg,
        amt * 0.0722 * dg,
        0,
        amt * bg * 255,
        amt * 0.2126 * db,
        amt * 0.7152 * db,
        inv + amt * 0.0722 * db,
        0,
        amt * bb * 255,
        0,
        0,
        0,
        1,
        0,
      ]);
    }
    return null;
  }

  ui.ColorFilter? _buildNodeColorFilter(NodeData node,
      {bool skipTint = false}) {
    // If multi-effect composition folded color filters into `_buildNodeImageFilter`,
    // avoid double-applying them here.
    int colorFxCount = 0;
    bool hasBlur = false;
    for (final int fxId in node.effectIds) {
      if (fxId >= animation.data.effects.length) continue;
      final EffectKind k = animation.data.effects[fxId].kind;
      if (k == EffectKind.gaussianBlur) hasBlur = true;
      if (k == EffectKind.colorMatrix ||
          k == EffectKind.fillOverlay ||
          k == EffectKind.tint) {
        colorFxCount++;
      }
    }
    if (hasBlur || colorFxCount > 1) return null;

    for (final int fxId in node.effectIds) {
      if (fxId >= animation.data.effects.length) continue;
      final EffectData fx = animation.data.effects[fxId];
      final EvaluatedEffectState fxState = evaluator.effectStates[fxId];
      final ui.ColorFilter? cf = _buildSingleColorFilter(
        fx,
        fxState.params,
        colorOverride: fxState.colorOverride,
        skipTint: skipTint,
      );
      if (cf != null) return cf;
    }
    return null;
  }

  static ui.Path _applyTrimPath(
    ui.Path source,
    double rawStart,
    double rawEnd,
    double offset,
    bool sequential,
  ) {
    final double s = math.min(rawStart, rawEnd).clamp(0.0, 1.0);
    final double e = math.max(rawStart, rawEnd).clamp(0.0, 1.0);
    if ((e - s).abs() < 1e-5) return ui.Path();
    if (s <= 1e-5 && e >= 0.9999) {
      return source;
    }

    // Normalize [s + offset, e + offset] so ns lies in [0.0, 1.0) without
    // wrapping e == 1.0 to 0.0 (which would otherwise take the wrap-around
    // branch and extract a zero-length 0..0 subpath that paints a stray
    // round-cap dot at the path start!).
    double ns = s + offset;
    double ne = e + offset;
    final double shift = ns.floorToDouble();
    ns -= shift;
    ne -= shift;

    final ui.Path out = ui.Path();
    void extractSpan(ui.PathMetric m, double startFrac, double endFrac) {
      if (m.length <= 1e-5) return;
      if (endFrac <= 1.0 + 1e-6) {
        final double a = (m.length * startFrac).clamp(0.0, m.length);
        final double b =
            (m.length * math.min(endFrac, 1.0)).clamp(0.0, m.length);
        if (b - a > 1e-5) {
          out.addPath(m.extractPath(a, b), ui.Offset.zero);
        }
      } else {
        final double a = (m.length * startFrac).clamp(0.0, m.length);
        if (m.length - a > 1e-5) {
          out.addPath(m.extractPath(a, m.length), ui.Offset.zero);
        }
        final double wrapEnd =
            (m.length * (endFrac - 1.0)).clamp(0.0, m.length);
        if (wrapEnd > 1e-5) {
          out.addPath(m.extractPath(0.0, wrapEnd), ui.Offset.zero);
        }
      }
    }

    if (!sequential) {
      for (final ui.PathMetric m in source.computeMetrics()) {
        extractSpan(m, ns, ne);
      }
      return out;
    }

    final List<ui.PathMetric> metrics = source.computeMetrics().toList();
    if (metrics.isEmpty) return out;

    // Sequential mode concatenates lengths across all subpaths, including
    // wrap-around when offset pushes `ne > 1.0`.
    final double total =
        metrics.fold(0.0, (double acc, ui.PathMetric m) => acc + m.length);
    if (total <= 1e-5) return out;
    void extractRange(double startLen, double endLen) {
      double cursor = 0.0;
      for (final ui.PathMetric m in metrics) {
        final double next = cursor + m.length;
        final double a = math.max(startLen, cursor) - cursor;
        final double b = math.min(endLen, next) - cursor;
        if (b - a > 1e-5) {
          out.addPath(m.extractPath(a, b), ui.Offset.zero);
        }
        cursor = next;
      }
    }

    if (ne <= 1.0 + 1e-6) {
      extractRange(ns * total, math.min(ne, 1.0) * total);
    } else {
      extractRange(ns * total, total);
      final double wrapEnd = (ne - 1.0) * total;
      if (wrapEnd > 1e-5) {
        extractRange(0.0, wrapEnd);
      }
    }
    return out;
  }

  static ui.Path _applyDashPath(
    ui.Path source,
    Float32List dashArray,
    double dashOffset,
  ) {
    final ui.Path out = ui.Path();
    final int rawLen = dashArray.length;
    if (rawLen == 0) return source;
    // Per SVG/Canvas2D spec, an odd-length dasharray is repeated once so the
    // on/off parity wraps cleanly across the pattern period.
    final List<double> pattern =
        rawLen.isOdd ? <double>[...dashArray, ...dashArray] : dashArray;
    final int len = pattern.length;
    double totalPattern = 0.0;
    for (int i = 0; i < len; i++) {
      totalPattern += math.max(0.5, pattern[i]);
    }
    if (totalPattern <= 1e-3) return source;

    for (final ui.PathMetric metric in source.computeMetrics()) {
      double distance = -(dashOffset % totalPattern);
      int idx = 0;
      bool draw = true;
      while (distance < metric.length) {
        final double seg = math.max(0.5, pattern[idx % len]);
        final double next = distance + seg;
        if (draw && next > 0) {
          out.addPath(
            metric.extractPath(
              math.max(0.0, distance),
              math.min(metric.length, next),
            ),
            ui.Offset.zero,
          );
        }
        distance = next;
        draw = !draw;
        idx++;
      }
    }
    return out;
  }

  static ui.BlendMode _toUiBlendMode(CodecBlendMode m) => switch (m) {
        CodecBlendMode.srcOver => ui.BlendMode.srcOver,
        CodecBlendMode.multiply => ui.BlendMode.multiply,
        CodecBlendMode.screen => ui.BlendMode.screen,
        CodecBlendMode.overlay => ui.BlendMode.overlay,
        CodecBlendMode.darken => ui.BlendMode.darken,
        CodecBlendMode.lighten => ui.BlendMode.lighten,
        CodecBlendMode.colorDodge => ui.BlendMode.colorDodge,
        CodecBlendMode.colorBurn => ui.BlendMode.colorBurn,
        CodecBlendMode.hardLight => ui.BlendMode.hardLight,
        CodecBlendMode.softLight => ui.BlendMode.softLight,
        CodecBlendMode.difference => ui.BlendMode.difference,
        CodecBlendMode.exclusion => ui.BlendMode.exclusion,
        CodecBlendMode.hue => ui.BlendMode.hue,
        CodecBlendMode.saturation => ui.BlendMode.saturation,
        CodecBlendMode.color => ui.BlendMode.color,
        CodecBlendMode.luminosity => ui.BlendMode.luminosity,
        CodecBlendMode.plus => ui.BlendMode.plus,
        CodecBlendMode.dstIn => ui.BlendMode.dstIn,
        CodecBlendMode.dstOut => ui.BlendMode.dstOut,
        CodecBlendMode.srcIn => ui.BlendMode.srcIn,
        CodecBlendMode.srcATop => ui.BlendMode.srcATop,
        CodecBlendMode.clear => ui.BlendMode.clear,
      };
}

final class _CachedMotionPath {
  _CachedMotionPath(this._xs, this._ys, this._angles);

  factory _CachedMotionPath.fromPath(ui.Path path, {int samples = 128}) {
    final Float32List xs = Float32List(samples + 1);
    final Float32List ys = Float32List(samples + 1);
    final Float32List angles = Float32List(samples + 1);
    final List<ui.PathMetric> metrics = path.computeMetrics().toList();
    if (metrics.isEmpty) return _CachedMotionPath(xs, ys, angles);

    final double totalLen =
        metrics.fold(0.0, (double s, ui.PathMetric m) => s + m.length);
    for (int i = 0; i <= samples; i++) {
      double target = (i / samples) * totalLen;
      for (final ui.PathMetric m in metrics) {
        if (target <= m.length || identical(m, metrics.last)) {
          final ui.Tangent? tan =
              m.getTangentForOffset(target.clamp(0.0, m.length));
          if (tan != null) {
            xs[i] = tan.position.dx;
            ys[i] = tan.position.dy;
            angles[i] = tan.angle;
          }
          break;
        }
        target -= m.length;
      }
    }
    return _CachedMotionPath(xs, ys, angles);
  }

  final Float32List _xs;
  final Float32List _ys;
  final Float32List _angles;

  (double, double, double) sample(double progress) {
    final int n = _xs.length - 1;
    final double f = progress.clamp(0.0, 1.0) * n;
    final int i0 = f.floor().clamp(0, n);
    final int i1 = (i0 + 1).clamp(0, n);
    final double frac = f - i0;
    // Shortest-arc angle interpolation across the -pi/+pi discontinuity
    double dAngle = _angles[i1] - _angles[i0];
    while (dAngle > math.pi) {
      dAngle -= 2 * math.pi;
    }
    while (dAngle < -math.pi) {
      dAngle += 2 * math.pi;
    }
    return (
      _xs[i0] + (_xs[i1] - _xs[i0]) * frac,
      _ys[i0] + (_ys[i1] - _ys[i0]) * frac,
      _angles[i0] + dAngle * frac,
    );
  }
}
