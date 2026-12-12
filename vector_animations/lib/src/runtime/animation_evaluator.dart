// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// High-performance frame evaluator and interactive state machine runner for
/// decoded VANIM animations.
library;

import 'dart:developer' as dev;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_animations_codec/vector_animations_codec.dart';

import 'compiled_animation.dart';
import 'view_model_runtime.dart';

/// Mutable per-frame evaluated state for a single scene-graph node.
///
/// Pre-allocated once per [AnimationEvaluator] to guarantee near-zero GC
/// pressure during 60–120 FPS playback.
final class EvaluatedNodeState {
  /// Creates an [EvaluatedNodeState] initialized from [node].
  EvaluatedNodeState(NodeData node) {
    resetFrom(node);
  }

  /// Evaluated anchor X.
  double anchorX = 0.0;

  /// Evaluated anchor Y.
  double anchorY = 0.0;

  /// Evaluated position X.
  double posX = 0.0;

  /// Evaluated position Y.
  double posY = 0.0;

  /// Evaluated scale X.
  double scaleX = 1.0;

  /// Evaluated scale Y.
  double scaleY = 1.0;

  /// Evaluated rotation in radians.
  double rotation = 0.0;

  /// Evaluated skew in radians.
  double skew = 0.0;

  /// Evaluated skew axis in radians.
  double skewAxis = 0.0;

  /// Evaluated opacity in `[0.0, 1.0]`.
  double opacity = 1.0;

  /// Evaluated visibility flag.
  bool visible = true;

  /// Evaluated explicit 2D affine matrix `[a, b, c, d, tx, ty]`, if present.
  Float32List? affineMatrix;

  Float32List? _affineScratch;

  /// Lazily allocated scratch buffer for interpolated affine matrices (zero GC
  /// after first use, zero allocation for assets without affine matrix tracks).
  Float32List get affineScratch => _affineScratch ??= Float32List(6);

  /// Evaluated motion path progress `[0.0, 1.0]`, or `-1.0` if inactive.
  double motionPathProgress = -1.0;

  /// Evaluated precomp time remap in seconds (`double.nan` if none).
  double timeRemapSeconds = double.nan;

  /// Evaluated active child index for `NodeKind.solo`.
  int soloActiveChild = 0;

  /// Evaluated bone length.
  double boneLength = 0.0;

  /// Resets all fields to [node]'s static baseline.
  void resetFrom(NodeData node) {
    final TransformData t = node.transform;
    anchorX = t.anchorX;
    anchorY = t.anchorY;
    posX = t.posX;
    posY = t.posY;
    scaleX = t.scaleX;
    scaleY = t.scaleY;
    rotation = t.rotation;
    skew = t.skew;
    skewAxis = t.skewAxis;
    opacity = node.opacity;
    visible = node.visible;
    affineMatrix = t.affineMatrix;
    motionPathProgress = -1.0;
    timeRemapSeconds = double.nan;
    soloActiveChild = node.soloActiveChild;
    boneLength = node.boneLength;
  }
}

/// Mutable per-frame evaluated state for a paint entry.
final class EvaluatedPaintState {
  /// Creates an [EvaluatedPaintState] from [paint].
  EvaluatedPaintState(PaintData paint) {
    resetFrom(paint);
  }

  /// Evaluated ARGB32 color.
  int color = 0xFFFFFFFF;

  /// Evaluated paint opacity.
  double opacity = 1.0;

  /// Evaluated stroke width.
  double strokeWidth = 1.0;

  /// Evaluated stroke dash offset.
  double dashOffset = 0.0;

  /// Evaluated stroke dash pattern `[dash, gap, ...]`, if present.
  Float32List? dashArray;

  /// Reusable scratch buffer for interpolated dash arrays (zero GC).
  Float32List? _dashScratch;

  /// Resets fields to [paint]'s static baseline.
  void resetFrom(PaintData paint) {
    color = paint.color;
    opacity = paint.opacity;
    strokeWidth = paint.strokeWidth;
    dashOffset = paint.dashOffset;
    dashArray = paint.dashArray;
  }
}

/// Mutable per-frame evaluated state for an effect entry.
final class EvaluatedEffectState {
  /// Creates an [EvaluatedEffectState] from [effect].
  EvaluatedEffectState(EffectData effect)
      : params = Float32List.fromList(effect.params);

  /// Mutable parameter buffer matching [EffectData.params] layout.
  final Float32List params;

  /// Optional animated ARGB32 color override (e.g. Drop Shadow color+opacity).
  int? colorOverride;

  /// Resets [params] to [effect]'s baseline.
  void resetFrom(EffectData effect) {
    for (int i = 0; i < params.length && i < effect.params.length; i++) {
      params[i] = effect.params[i];
    }
    colorOverride = null;
  }
}

/// Mutable per-frame evaluated state for a gradient shader entry.
final class EvaluatedShaderState {
  /// Creates an [EvaluatedShaderState] from [shader].
  EvaluatedShaderState(ShaderData shader) {
    resetFrom(shader);
  }

  /// Evaluated gradient start X.
  double startX = 0.0;

  /// Evaluated gradient start Y.
  double startY = 0.0;

  /// Evaluated gradient end X.
  double endX = 0.0;

  /// Evaluated gradient end Y.
  double endY = 0.0;

  /// Evaluated animated gradient stop colors (ARGB32), or null if static.
  Uint32List? colors;

  /// Evaluated animated gradient stop offsets `[0..1]`, or null if static.
  Float32List? stops;

  Uint32List? _colorScratch;
  Float32List? _stopScratch;

  /// Whether any track modified this shader on the current frame.
  bool dirty = false;

  /// Resets fields to [shader]'s static baseline.
  void resetFrom(ShaderData shader) {
    startX = shader.startX;
    startY = shader.startY;
    endX = shader.endX;
    endY = shader.endY;
    colors = null;
    stops = null;
    dirty = false;
  }
}

/// Evaluates timeline tracks and optional interactive state machines for a
/// [CompiledAnimation] into pre-allocated state buffers.
final class AnimationEvaluator {
  /// Creates an [AnimationEvaluator] bound to [animation].
  ///
  /// When [scopedCompositionIndex] is provided (used for nested precomp state
  /// machine instances), node state buffers are allocated only for compositions
  /// reachable from [scopedCompositionIndex], avoiding $O(N_{\text{nested}} \times
  /// N_{\text{totalNodes}})$ allocations and reset overhead.
  factory AnimationEvaluator(
    CompiledAnimation animation, {
    ViewModelRuntime? sharedViewModelRuntime,
    LiveViewModelInstance? vmContext,
    bool isNestedInstance = false,
    int? scopedCompositionIndex,
  }) {
    final VectorAnimationData data = animation.data;
    final Set<int>? ownedComps = scopedCompositionIndex != null
        ? _collectOwnedComps(data, scopedCompositionIndex)
        : null;
    return AnimationEvaluator._internal(
      animation,
      sharedViewModelRuntime: sharedViewModelRuntime,
      vmContext: vmContext,
      isNestedInstance: isNestedInstance,
      ownedComps: ownedComps,
    );
  }

  static Set<int> _collectOwnedComps(VectorAnimationData data, int rootComp) {
    final Set<int> owned = <int>{};
    if (rootComp < 0 || rootComp >= data.compositions.length) return owned;
    final Set<(int, int)> nsmHosts = <(int, int)>{
      for (final NestedStateMachineData nsm in data.nestedStateMachines)
        (nsm.compositionIndex, nsm.precompNodeIndex),
    };
    final List<int> queue = <int>[rootComp];
    owned.add(rootComp);
    while (queue.isNotEmpty) {
      final int ci = queue.removeLast();
      final List<NodeData> nodes = data.compositions[ci].nodes;
      for (int ni = 0; ni < nodes.length; ni++) {
        final NodeData n = nodes[ni];
        if (n.kind == NodeKind.precomp &&
            n.precompIndex >= 0 &&
            n.precompIndex < data.compositions.length &&
            !nsmHosts.contains((ci, ni)) &&
            owned.add(n.precompIndex)) {
          queue.add(n.precompIndex);
        }
      }
    }
    return owned;
  }

  AnimationEvaluator._internal(
    this.animation, {
    ViewModelRuntime? sharedViewModelRuntime,
    this.vmContext,
    bool isNestedInstance = false,
    Set<int>? ownedComps,
  })  : _isNestedInstance = isNestedInstance,
        _ownedComps = ownedComps,
        _hasDataBindings = animation.data.dataBindings.isNotEmpty,
        _hasLiveConstraints = animation.data.liveConstraints.isNotEmpty,
        _hasLiveFlexLayouts = animation.data.liveFlexNodes.isNotEmpty,
        _hasSkins = animation.data.skins.isNotEmpty,
        _hasFollowPaths = animation.data.followPaths.isNotEmpty,
        _hasNestedRuntimes = animation.data.nestedStateMachines.isNotEmpty ||
            animation.data.artboardLists.isNotEmpty,
        _hasParametricGeoms =
            animation.data.geometries.any((GeometryData g) => g.params != null),
        viewModelRuntime = sharedViewModelRuntime ??
            (animation.data.viewModels.isNotEmpty
                ? ViewModelRuntime(animation.data)
                : null),
        nodeStatesByComp = List<List<EvaluatedNodeState>>.generate(
          animation.data.compositions.length,
          (int ci) => (ownedComps == null || ownedComps.contains(ci))
              ? animation.data.compositions[ci].nodes
                  .map((NodeData n) => EvaluatedNodeState(n))
                  .toList(growable: false)
              : const <EvaluatedNodeState>[],
          growable: false,
        ),
        paintStates = animation.data.paints
            .map((PaintData p) => EvaluatedPaintState(p))
            .toList(growable: false),
        shaderStates = animation.data.shaders
            .map((ShaderData s) => EvaluatedShaderState(s))
            .toList(growable: false),
        effectStates = animation.data.effects
            .map((EffectData e) => EvaluatedEffectState(e))
            .toList(growable: false),
        geometryCoordOverrides =
            List<Float32List?>.filled(animation.data.geometries.length, null),
        geometryParamOverrides = List<Float32List?>.generate(
          animation.data.geometries.length,
          (int i) => animation.data.geometries[i].params != null
              ? Float32List.fromList(animation.data.geometries[i].params!)
              : null,
        ),
        _useEasingLut =
            (animation.data.flags & CodecFlags.fastEasingHints) != 0,
        _trackCursors = animation.data.animations
            .map((AnimationClipData a) => Int32List(a.tracks.length))
            .toList(growable: false),
        _lastFrameByComp = List<double>.filled(
          animation.data.compositions.length,
          double.nan,
        ),
        _lastAnimByComp = Int32List(animation.data.compositions.length)
          ..fillRange(0, animation.data.compositions.length, -1) {
    _hasAnyRivePostPass = _hasDataBindings ||
        _hasLiveConstraints ||
        _hasLiveFlexLayouts ||
        _hasSkins ||
        _hasFollowPaths ||
        _hasNestedRuntimes;
    if (_hasLiveConstraints) {
      final List<LiveConstraintData> lcs = animation.data.liveConstraints;
      _liveConstraintStrengths = Float32List(lcs.length);
      _resetLiveConstraintStrengths();
    }
    if (_hasLiveFlexLayouts) {
      _initLiveFlexLayouts();
    }
    _initFlexOffsetNodes();
  }

  Float32List? _liveConstraintStrengths;
  Float32List? _snapLiveConstraintStrengths;
  List<List<int>>? _liveFlexRootsByComp;
  List<List<int>>? _liveFlexChildren;
  Float64List? _lfWidth;
  Float64List? _lfHeight;
  Float64List? _lfGapH;
  Float64List? _lfGapV;
  Float64List? _snapLfWidth;
  Float64List? _snapLfHeight;
  Float64List? _snapLfGapH;
  Float64List? _snapLfGapV;

  void _initLiveFlexLayouts() {
    final List<LiveFlexNodeData> nodes = animation.data.liveFlexNodes;
    final int n = nodes.length;
    final int compCount = animation.data.compositions.length;
    final List<List<int>> roots = List<List<int>>.generate(
      compCount,
      (_) => <int>[],
      growable: false,
    );
    final List<List<int>> kids = List<List<int>>.generate(
      n,
      (_) => <int>[],
      growable: false,
    );
    _lfWidth = Float64List(n);
    _lfHeight = Float64List(n);
    _lfGapH = Float64List(n);
    _lfGapV = Float64List(n);
    for (int i = 0; i < n; i++) {
      final LiveFlexNodeData lf = nodes[i];
      if (lf.parentFlexIndex < 0) {
        if (lf.compositionIndex < compCount) {
          roots[lf.compositionIndex].add(i);
        }
      } else if (lf.parentFlexIndex < n) {
        kids[lf.parentFlexIndex].add(i);
      }
    }
    _liveFlexRootsByComp = roots;
    _liveFlexChildren = kids;
    _resetLiveFlexParams();
  }

  void _resetLiveFlexParams() {
    final Float64List? w = _lfWidth;
    if (w == null) return;
    final Float64List h = _lfHeight!;
    final Float64List gh = _lfGapH!;
    final Float64List gv = _lfGapV!;
    final List<LiveFlexNodeData> nodes = animation.data.liveFlexNodes;
    for (int i = 0; i < nodes.length; i++) {
      final LiveFlexNodeData lf = nodes[i];
      w[i] = lf.baseWidth;
      h[i] = lf.baseHeight;
      gh[i] = lf.gapH;
      gv[i] = lf.gapV;
    }
  }

  bool _hasFlexOffsets = false;
  List<List<int>>? _flexOffsetXNodesByComp;
  List<List<int>>? _flexOffsetYNodesByComp;
  bool _deferFlexOffsets = false;
  Map<(int compIdx, int nodeIdx, bool isY), (double val, bool snap)>?
      _layerFlexAccum;

  void _resetLiveConstraintStrengths() {
    final Float32List? strengths = _liveConstraintStrengths;
    if (strengths == null) return;
    final List<LiveConstraintData> lcs = animation.data.liveConstraints;
    for (int i = 0; i < lcs.length; i++) {
      final LiveConstraintData lc = lcs[i];
      strengths[i] =
          lc.kind == LiveConstraintKind.distance ? lc.param1 : lc.param0;
    }
  }

  void _initFlexOffsetNodes() {
    final VectorAnimationData data = animation.data;
    final int numComps = data.compositions.length;
    List<Set<int>>? xSets;
    List<Set<int>>? ySets;
    for (final AnimationClipData clip in data.animations) {
      for (final TrackData tr in clip.tracks) {
        if (tr.targetKind != TrackTargetKind.node) continue;
        if (tr.compositionIndex < 0 || tr.compositionIndex >= numComps) {
          continue;
        }
        if (tr.property == AnimatedProperty.flexOffsetX) {
          xSets ??= List<Set<int>>.generate(numComps, (_) => <int>{});
          xSets[tr.compositionIndex].add(tr.targetId);
          _hasFlexOffsets = true;
        } else if (tr.property == AnimatedProperty.flexOffsetY) {
          ySets ??= List<Set<int>>.generate(numComps, (_) => <int>{});
          ySets[tr.compositionIndex].add(tr.targetId);
          _hasFlexOffsets = true;
        }
      }
    }
    if (xSets != null) {
      _flexOffsetXNodesByComp = <List<int>>[
        for (final Set<int> s in xSets) s.toList(growable: false),
      ];
    }
    if (ySets != null) {
      _flexOffsetYNodesByComp = <List<int>>[
        for (final Set<int> s in ySets) s.toList(growable: false),
      ];
    }
  }

  /// Source compiled animation.
  final CompiledAnimation animation;

  /// Live ViewModel runtime (null when the asset uses no ViewModels).
  final ViewModelRuntime? viewModelRuntime;

  /// Bound ViewModel instance for this evaluator (used for nested precomps).
  LiveViewModelInstance? vmContext;

  final bool _isNestedInstance;
  final Set<int>? _ownedComps;
  final bool _hasDataBindings;
  final bool _hasLiveConstraints;
  final bool _hasLiveFlexLayouts;
  final bool _hasSkins;
  final bool _hasFollowPaths;
  final bool _hasNestedRuntimes;
  final bool _hasParametricGeoms;
  late final bool _hasAnyRivePostPass;

  /// Per-textConfig / per-run string overrides populated by live DataBindings,
  /// `KeyFrameString` (`AnimatedProperty.textValue`) tracks, or host API calls.
  final Map<(int textConfigId, int runIdx), String> textRunOverrides =
      <(int, int), String>{};

  /// Persistent host-supplied text run overrides set via [setTextRunOverride]
  /// (survives per-frame track resets and re-triggers live Flexbox layout).
  final Map<(int textConfigId, int runIdx), String> _hostTextRunOverrides =
      <(int, int), String>{};

  /// Live runtime wrap-box widths `(compIdx, textNodeIdx) -> width` written by
  /// `_evaluateLiveFlexLayouts` for constrained-width text leaves (supporting
  /// responsive `Fit.layout`, `fill`-width, and animated-width containers).
  final Map<(int compIdx, int nodeIdx), double> liveTextBoxWidths =
      <(int, int), double>{};

  /// Optional per-composition responsive root size overrides `(width, height)`
  /// set via [setLiveFlexRootSize] (e.g. responsive `Fit.layout` viewports).
  final Map<int, ({double width, double height})> _liveFlexRootSizeOverrides =
      <int, ({double width, double height})>{};

  /// Bounded cache for live Flexbox text measurements so steady-state frames
  /// allocate zero `ui.Paragraph` instances.
  final Map<int, ({double width, double height, int lineCount})>
      _liveTextMeasureCache =
      <int, ({double width, double height, int lineCount})>{};

  /// Sets a persistent programmatic string override for [textConfigId] /
  /// [runIndex] and immediately re-solves live Flexbox layouts if present.
  void setTextRunOverride(
    int textConfigId,
    int runIndex,
    String value, {
    int? compositionIndex,
  }) {
    final (int, int) key = (textConfigId, runIndex);
    _hostTextRunOverrides[key] = value;
    textRunOverrides[key] = value;
    if (_hasLiveFlexLayouts) {
      if (compositionIndex != null) {
        _evaluateLiveFlexLayouts(compositionIndex);
      } else {
        for (int ci = 0; ci < animation.data.compositions.length; ci++) {
          _evaluateLiveFlexLayouts(ci);
        }
      }
    }
  }

  /// Removes a programmatic override previously installed via
  /// [setTextRunOverride] and re-solves live Flexbox layouts.
  void clearTextRunOverride(
    int textConfigId,
    int runIndex, {
    int? compositionIndex,
  }) {
    final (int, int) key = (textConfigId, runIndex);
    _hostTextRunOverrides.remove(key);
    textRunOverrides.remove(key);
    if (_hasLiveFlexLayouts) {
      if (compositionIndex != null) {
        _evaluateLiveFlexLayouts(compositionIndex);
      } else {
        for (int ci = 0; ci < animation.data.compositions.length; ci++) {
          _evaluateLiveFlexLayouts(ci);
        }
      }
    }
  }

  /// Sets a responsive viewport/root container size `(width, height)` for
  /// live Flexbox layouts in [compIdx] (e.g. Rive `Fit.layout`) and immediately
  /// reflows wrapped text and `hug`-sized containers.
  void setLiveFlexRootSize(int compIdx, double width, double height) {
    _liveFlexRootSizeOverrides[compIdx] = (width: width, height: height);
    if (_hasLiveFlexLayouts) {
      _evaluateLiveFlexLayouts(compIdx);
    }
  }

  /// Clears any responsive root size override previously installed for
  /// [compIdx] and restores authored root dimensions.
  void clearLiveFlexRootSize(int compIdx) {
    if (_liveFlexRootSizeOverrides.remove(compIdx) != null &&
        _hasLiveFlexLayouts) {
      _evaluateLiveFlexLayouts(compIdx);
    }
  }

  /// Text runs explicitly written by an `AnimatedProperty.textValue` track
  /// during the current evaluation tick; `applyDataBindings` will not overwrite
  /// these with a static/default ViewModel string.
  final Set<(int textConfigId, int runIdx)> _keyedTextRunsThisTick =
      <(int, int)>{};

  /// Per-textConfig / per-run transform & opacity modifiers populated by
  /// `TrackTargetKind.textRun` tracks (Rive `TextModifierRange.runId`).
  final Map<(int textConfigId, int runIdx), EvaluatedTextRunModifier>
      textRunModifiers = <(int, int), EvaluatedTextRunModifier>{};

  /// Per-precomp-node live nested state machine instances.
  final Map<(int compIdx, int nodeIdx), NestedPrecompRuntime> _nestedPrecomps =
      <(int, int), NestedPrecompRuntime>{};

  /// Per-nested-input scalar/bool overrides evaluated from parent
  /// `TrackTargetKind.nestedInput` tracks (`NestedNumber` / `NestedBool`).
  final Map<(int compIdx, int precompNodeIdx, int inputIdx),
          ({double? numVal, bool? boolVal})> _nestedInputOverrides =
      <(int, int, int), ({double? numVal, bool? boolVal})>{};

  /// Creates a [StateMachineRunner] for [smIndex] wired with this evaluator's
  /// [viewModelRuntime] and bound composition [vmContext].
  StateMachineRunner createStateMachineRunner(int smIndex) {
    final VectorAnimationData data = animation.data;
    final StateMachineData sm = data.stateMachines[smIndex];
    final int compIdx = (sm.compositionIndex >= 0 &&
            sm.compositionIndex < data.compositions.length)
        ? sm.compositionIndex
        : data.defaultCompositionIndex;
    final LiveViewModelInstance? ctx =
        viewModelRuntime?.defaultInstanceForComposition(compIdx);
    vmContext = ctx;
    return StateMachineRunner(
      data,
      sm,
      stateMachineIndex: smIndex,
      vmRuntime: viewModelRuntime,
      vmContext: ctx,
    );
  }

  /// Per-host-node dynamic `ArtboardList` item instances.
  final Map<(int compIdx, int hostNodeIdx), List<NestedPrecompRuntime>>
      _artboardListItems = <(int, int), List<NestedPrecompRuntime>>{};

  /// Returns the live [NestedPrecompRuntime] for `(compIdx, nodeIdx)`, if any.
  NestedPrecompRuntime? nestedInstanceFor(int compIdx, int nodeIdx) =>
      _nestedPrecomps[(compIdx, nodeIdx)];

  /// Returns the dynamic `ArtboardList` item instances hosted at
  /// `(compIdx, hostNodeIdx)`, if any.
  List<NestedPrecompRuntime>? artboardListItemsFor(
          int compIdx, int hostNodeIdx) =>
      _artboardListItems[(compIdx, hostNodeIdx)];

  /// Ensures per-instance nested state machines and `ArtboardList` items exist
  /// for [compIdx] and advances them by [dtSeconds].
  void advanceNestedForComposition(
    int compIdx,
    double dtSeconds, {
    Set<int>? visitedComps,
  }) {
    final VectorAnimationData data = animation.data;
    if (data.nestedStateMachines.isEmpty && data.artboardLists.isEmpty) return;
    final Set<int> visited = visitedComps ?? <int>{compIdx};
    final LiveViewModelInstance? parentCtx =
        vmContext ?? viewModelRuntime?.defaultInstanceForComposition(compIdx);

    // Helper: check if `nodeIdx` is hidden behind an inactive `NodeKind.solo`
    // ancestor. In Rive (`Solo::advanceComponent`), inactive Solo children do
    // not advance and restart fresh when the Solo switches to them.
    bool isHiddenBySolo(int nodeIdx) {
      final List<NodeData> nodes = data.compositions[compIdx].nodes;
      final List<EvaluatedNodeState> states = nodeStatesByComp[compIdx];
      final List<List<int>> childrenByNode = animation.childrenByComp[compIdx];
      int cur = nodeIdx;
      int guard = 0;
      while (cur >= 0 && cur < nodes.length && guard++ < 64) {
        final int p = nodes[cur].parentIndex;
        if (p < 0 || p >= nodes.length) break;
        if (nodes[p].kind == NodeKind.solo) {
          final List<int> kids = childrenByNode[p];
          if (kids.isNotEmpty) {
            final int activeIdx =
                states[p].soloActiveChild.clamp(0, kids.length - 1);
            if (kids[activeIdx] != cur) return true;
          }
        }
        cur = p;
      }
      return false;
    }

    // 1. Live NestedStateMachines attached to precomp nodes in `compIdx`
    for (final NestedStateMachineData nsm in data.nestedStateMachines) {
      if (nsm.compositionIndex != compIdx) continue;
      if (nsm.targetStateMachineIndex >= data.stateMachines.length) continue;
      final StateMachineData childSmData =
          data.stateMachines[nsm.targetStateMachineIndex];
      final int targetComp = childSmData.compositionIndex;
      if (visited.contains(targetComp)) continue;

      final (int, int) key = (compIdx, nsm.precompNodeIndex);
      if (isHiddenBySolo(nsm.precompNodeIndex)) {
        _nestedPrecomps.remove(key);
        continue;
      }
      NestedPrecompRuntime? inst = _nestedPrecomps[key];
      if (inst == null) {
        LiveViewModelInstance? childCtx;
        if (viewModelRuntime != null) {
          if (nsm.boundVmPath != null && nsm.boundVmPath!.length >= 2) {
            final LiveViewModelInstance? resolved = viewModelRuntime!
                .resolveNestedInstance(nsm.boundVmPath!, context: parentCtx);
            final int expectedVm =
                targetComp < data.compositionViewModelIds.length
                    ? data.compositionViewModelIds[targetComp]
                    : kNoResourceId;
            if (resolved != null &&
                (expectedVm == kNoResourceId ||
                    resolved.viewModelIndex == expectedVm)) {
              childCtx = resolved;
            }
          }
          childCtx ??=
              viewModelRuntime!.defaultInstanceForComposition(targetComp);
        }
        final AnimationEvaluator subEval = AnimationEvaluator(
          animation,
          sharedViewModelRuntime: viewModelRuntime,
          vmContext: childCtx,
          isNestedInstance: true,
          scopedCompositionIndex: targetComp,
        );
        final StateMachineRunner childRunner = StateMachineRunner(
          data,
          childSmData,
          stateMachineIndex: nsm.targetStateMachineIndex,
          vmRuntime: viewModelRuntime,
          vmContext: childCtx,
        );
        for (final NestedInputInitData init in nsm.initialInputs) {
          childRunner.setInputByIndex(
            init.inputIndex,
            numberValue: init.numberValue,
            boolValue: init.boolValue,
          );
        }
        subEval.stateMachine = childRunner;
        inst = NestedPrecompRuntime(
          targetCompositionIndex: targetComp,
          evaluator: subEval,
          runner: childRunner,
          isSimpleAnimation: childRunner.isNestedSimpleAnimation,
        );
        _nestedPrecomps[key] = inst;
      }
      if (_nestedInputOverrides.isNotEmpty) {
        for (final MapEntry<(int, int, int),
                ({double? numVal, bool? boolVal})> entry
            in _nestedInputOverrides.entries) {
          if (entry.key.$1 == compIdx && entry.key.$2 == nsm.precompNodeIndex) {
            inst.runner.setInputByIndex(
              entry.key.$3,
              numberValue: entry.value.numVal,
              boolValue: entry.value.boolVal,
            );
          }
        }
      }
      final Set<int> childVisited = <int>{...visited, targetComp};
      inst.evaluator.advanceStateMachine(
        dtSeconds * nsm.speed,
        visitedComps: childVisited,
      );
      if (inst.runner.hasPendingFiredEvents && stateMachine != null) {
        for (final String evName in inst.runner.drainPendingEvents()) {
          stateMachine!.handleNestedEvent(
            nsm.precompNodeIndex,
            evName,
            bubbleToHost: true,
          );
        }
      }
    }

    // 2. Dynamic ArtboardList items hosted in `compIdx`
    for (final ArtboardListData al in data.artboardLists) {
      if (al.compositionIndex != compIdx) continue;
      if (al.itemCompositionIndex >= data.compositions.length) continue;
      if (visited.contains(al.itemCompositionIndex)) continue;
      final int itemSmIdx = data.stateMachines.indexWhere(
        (StateMachineData sm) => sm.compositionIndex == al.itemCompositionIndex,
      );
      final StateMachineData itemSmData = itemSmIdx >= 0
          ? data.stateMachines[itemSmIdx]
          : StateMachineData(
              nameId: kNoResourceId,
              compositionIndex: al.itemCompositionIndex,
              inputs: const <StateMachineInputData>[],
              layers: const <StateMachineLayerData>[],
              listeners: const <StateMachineListenerData>[],
            );

      final ViewModelRuntime? vm = viewModelRuntime;
      final ViewModelPropertyKind? srcKind =
          vm?.propertyKindAt(al.sourcePath, context: parentCtx);
      final List<LiveViewModelInstance>? listBacking =
          srcKind == ViewModelPropertyKind.list
              ? vm!.getList(al.sourcePath, context: parentCtx)
              : null;
      final int rawCount = listBacking != null
          ? listBacking.length
          : (vm != null
              ? vm.getNumber(al.sourcePath, context: parentCtx).round()
              : 0);
      final int desiredCount = rawCount.clamp(0, al.maxItems);
      final (int, int) key = (compIdx, al.hostNodeIndex);
      final List<NestedPrecompRuntime> list =
          _artboardListItems.putIfAbsent(key, () => <NestedPrecompRuntime>[]);
      while (list.length > desiredCount) {
        list.removeLast();
      }

      NestedPrecompRuntime buildListItem(
        int itemIdx,
        LiveViewModelInstance? itemCtx,
      ) {
        final AnimationEvaluator subEval = AnimationEvaluator(
          animation,
          sharedViewModelRuntime: vm,
          vmContext: itemCtx,
          isNestedInstance: true,
          scopedCompositionIndex: al.itemCompositionIndex,
        );
        final StateMachineRunner childRunner = StateMachineRunner(
          data,
          itemSmData,
          stateMachineIndex: itemSmIdx,
          vmRuntime: vm,
          vmContext: itemCtx,
          listIndex: itemIdx,
        );
        subEval.stateMachine = childRunner;
        return NestedPrecompRuntime(
          targetCompositionIndex: al.itemCompositionIndex,
          evaluator: subEval,
          runner: childRunner,
          listIndex: itemIdx,
        );
      }

      for (int i = 0; i < desiredCount; i++) {
        final LiveViewModelInstance? desiredCtx = listBacking != null
            ? listBacking[i]
            : vm?.defaultInstanceForComposition(al.itemCompositionIndex);
        if (i < list.length) {
          if (listBacking != null &&
              !identical(list[i].evaluator.vmContext, desiredCtx)) {
            // List element at slot `i` changed (e.g., listRemoveAt / listSwap):
            // rebind slot to the new per-item LiveViewModelInstance.
            list[i] = buildListItem(i, desiredCtx);
          }
        } else {
          list.add(buildListItem(i, desiredCtx));
        }
      }
      final Set<int> childVisited = <int>{...visited, al.itemCompositionIndex};
      for (final NestedPrecompRuntime item in list) {
        item.evaluator.advanceStateMachine(
          dtSeconds,
          visitedComps: childVisited,
        );
        if (item.runner.hasPendingFiredEvents && stateMachine != null) {
          for (final String evName in item.runner.drainPendingEvents()) {
            stateMachine!.handleNestedEvent(
              al.hostNodeIndex,
              evName,
              bubbleToHost: true,
            );
          }
        }
      }
    }

    if (!_isNestedInstance) {
      viewModelRuntime?.consumeTriggers();
    }
  }

  /// Per-(DataBind, step) time-based interpolator state (`DataConverterInterpolator`).
  final Map<int, DataBindInterpolatorState> _dbInterpolators =
      <int, DataBindInterpolatorState>{};

  /// Resets all `DataConverterInterpolator` states so subsequent updates snap
  /// cleanly before re-settling.
  void resetDataBindInterpolators() {
    for (final DataBindInterpolatorState st in _dbInterpolators.values) {
      st.reset();
    }
  }

  /// Applies live ViewModel [DataBindData] entries for [compIdx].
  void applyDataBindings(int compIdx, {double dtSeconds = 0.0}) {
    final ViewModelRuntime? vm = viewModelRuntime;
    if (vm == null || animation.data.dataBindings.isEmpty) return;
    final LiveViewModelInstance? ctx =
        vmContext ?? vm.defaultInstanceForComposition(compIdx);
    final List<DataBindData> dbs = animation.data.dataBindings;
    for (int dbIdx = 0; dbIdx < dbs.length; dbIdx++) {
      final DataBindData db = dbs[dbIdx];
      if (db.compositionIndex != compIdx) continue;
      DataBindInterpolatorState interpForStep(int stepIdx, double initVal) =>
          _dbInterpolators.putIfAbsent(
            (dbIdx << 8) | (stepIdx & 0xFF),
            () => DataBindInterpolatorState(initVal),
          );

      double evalNum() {
        if (db.converterChain.isNotEmpty) {
          return vm.evalNumberBinding(
            db,
            context: ctx,
            interpolatorForStep: interpForStep,
            dtSeconds: dtSeconds,
          );
        }
        final double raw = vm.evalNumberBinding(db, context: ctx);
        if (db.converterKind == DataBindConverterKind.interpolate ||
            db.converterKind == DataBindConverterKind.interpolateToStringInt) {
          final DataBindInterpolatorState st = interpForStep(0, raw);
          return st.step(raw, db.converterParam, dtSeconds);
        }
        return raw;
      }

      switch (db.targetKind) {
        case DataBindTargetKind.textRun:
          if (_hostTextRunOverrides
                  .containsKey((db.targetId, db.targetSubId)) ||
              _keyedTextRunsThisTick.contains((db.targetId, db.targetSubId))) {
            break;
          }
          if (db.converterChain.isNotEmpty) {
            textRunOverrides[(db.targetId, db.targetSubId)] =
                vm.evalStringBinding(
              db,
              context: ctx,
              interpolatorForStep: interpForStep,
              dtSeconds: dtSeconds,
            );
          } else if (db.converterKind ==
              DataBindConverterKind.interpolateToStringInt) {
            textRunOverrides[(db.targetId, db.targetSubId)] =
                evalNum().round().toString();
          } else {
            textRunOverrides[(db.targetId, db.targetSubId)] =
                vm.evalStringBinding(db, context: ctx);
          }
        case DataBindTargetKind.paintColor:
          if (db.targetId < paintStates.length) {
            paintStates[db.targetId].color =
                vm.getColor(db.sourcePath, context: ctx);
          }
        case DataBindTargetKind.paintOpacity:
          if (db.targetId < paintStates.length) {
            paintStates[db.targetId].opacity = evalNum().clamp(0.0, 1.0);
          }
        case DataBindTargetKind.strokeThickness:
          if (db.targetId < paintStates.length) {
            paintStates[db.targetId].strokeWidth = math.max(0.0, evalNum());
          }
        case DataBindTargetKind.trimStart:
          if (db.targetId < effectStates.length &&
              effectStates[db.targetId].params.isNotEmpty) {
            effectStates[db.targetId].params[0] = evalNum();
          }
        case DataBindTargetKind.trimEnd:
          if (db.targetId < effectStates.length &&
              effectStates[db.targetId].params.length > 1) {
            effectStates[db.targetId].params[1] = evalNum();
          }
        case DataBindTargetKind.trimOffset:
          if (db.targetId < effectStates.length &&
              effectStates[db.targetId].params.length > 2) {
            effectStates[db.targetId].params[2] = evalNum();
          }
        case DataBindTargetKind.gradientStopColor:
          if (db.targetId < shaderStates.length) {
            final ShaderData base = animation.data.shaders[db.targetId];
            final Uint32List? baseColors = base.colors;
            final EvaluatedShaderState ss = shaderStates[db.targetId];
            final int stopIdx = db.targetSubId;
            if (baseColors != null &&
                stopIdx >= 0 &&
                stopIdx < baseColors.length) {
              if (ss.colors == null) {
                ss._colorScratch ??= Uint32List(baseColors.length);
                if (ss._colorScratch!.length != baseColors.length) {
                  ss._colorScratch = Uint32List(baseColors.length);
                }
                ss._colorScratch!.setAll(0, baseColors);
                ss.colors = ss._colorScratch;
              }
              ss.colors![stopIdx] = vm.getColor(db.sourcePath, context: ctx);
              ss.dirty = true;
            }
          }
        case DataBindTargetKind.gradientStopPos:
          if (db.targetId < shaderStates.length) {
            final ShaderData base = animation.data.shaders[db.targetId];
            final Float32List? baseStops = base.stops;
            final EvaluatedShaderState ss = shaderStates[db.targetId];
            final int stopIdx = db.targetSubId;
            if (baseStops != null &&
                stopIdx >= 0 &&
                stopIdx < baseStops.length) {
              if (ss.stops == null) {
                ss._stopScratch ??= Float32List(baseStops.length);
                if (ss._stopScratch!.length != baseStops.length) {
                  ss._stopScratch = Float32List(baseStops.length);
                }
                ss._stopScratch!.setAll(0, baseStops);
                ss.stops = ss._stopScratch;
              }
              ss.stops![stopIdx] = evalNum().clamp(0.0, 1.0);
              ss.dirty = true;
            }
          }
        case DataBindTargetKind.shaderGradStartX:
          if (db.targetId < shaderStates.length) {
            shaderStates[db.targetId].startX = evalNum();
            shaderStates[db.targetId].dirty = true;
          }
        case DataBindTargetKind.shaderGradStartY:
          if (db.targetId < shaderStates.length) {
            shaderStates[db.targetId].startY = evalNum();
            shaderStates[db.targetId].dirty = true;
          }
        case DataBindTargetKind.shaderGradEndX:
          if (db.targetId < shaderStates.length) {
            shaderStates[db.targetId].endX = evalNum();
            shaderStates[db.targetId].dirty = true;
          }
        case DataBindTargetKind.shaderGradEndY:
          if (db.targetId < shaderStates.length) {
            shaderStates[db.targetId].endY = evalNum();
            shaderStates[db.targetId].dirty = true;
          }
        case DataBindTargetKind.layoutWidth:
          if (db.targetId < geometryParamOverrides.length) {
            final Float32List? params = geometryParamOverrides[db.targetId];
            if (params != null && params.length >= 4 && db.targetSubId > 0) {
              final double pct = evalNum().clamp(0.0, 100.0);
              params[2] = db.targetSubId * (pct / 100.0);
            }
          }
        case DataBindTargetKind.nodeScaleX:
          if (db.targetId < nodeStatesByComp[compIdx].length) {
            nodeStatesByComp[compIdx][db.targetId].scaleX = evalNum();
          }
        case DataBindTargetKind.nodeScaleY:
          if (db.targetId < nodeStatesByComp[compIdx].length) {
            nodeStatesByComp[compIdx][db.targetId].scaleY = evalNum();
          }
        case DataBindTargetKind.nodePosX:
          if (db.targetId < nodeStatesByComp[compIdx].length) {
            nodeStatesByComp[compIdx][db.targetId].posX = evalNum();
          }
        case DataBindTargetKind.nodePosY:
          if (db.targetId < nodeStatesByComp[compIdx].length) {
            nodeStatesByComp[compIdx][db.targetId].posY = evalNum();
          }
        case DataBindTargetKind.nodeOpacity:
          if (db.targetId < nodeStatesByComp[compIdx].length) {
            nodeStatesByComp[compIdx][db.targetId].opacity =
                evalNum().clamp(0.0, 1.0);
          }
        case DataBindTargetKind.nodeRotation:
          if (db.targetId < nodeStatesByComp[compIdx].length) {
            nodeStatesByComp[compIdx][db.targetId].rotation = evalNum();
          }
        case DataBindTargetKind.nodeVisible:
          if (db.targetId < nodeStatesByComp[compIdx].length) {
            nodeStatesByComp[compIdx][db.targetId].visible =
                vm.evalBoolBinding(db, context: ctx);
          }
        case DataBindTargetKind.soloActiveChild:
          if (db.targetId < nodeStatesByComp[compIdx].length) {
            nodeStatesByComp[compIdx][db.targetId].soloActiveChild =
                vm.evalIntBinding(db, context: ctx);
          }
        case DataBindTargetKind.constraintStrength:
          if (_liveConstraintStrengths != null &&
              db.targetId < _liveConstraintStrengths!.length) {
            _liveConstraintStrengths![db.targetId] = evalNum();
          }
        case DataBindTargetKind.followPathDistance:
          if (db.targetId < animation.data.followPaths.length) {
            final int ownerNid =
                animation.data.followPaths[db.targetId].ownerNodeIndex;
            if (ownerNid < nodeStatesByComp[compIdx].length) {
              nodeStatesByComp[compIdx][ownerNid].motionPathProgress =
                  evalNum();
            }
          }
        case DataBindTargetKind.nestedInput:
          final ViewModelPropertyKind? pKind =
              vm.propertyKindAt(db.sourcePath, context: ctx);
          final NestedPrecompRuntime? nested =
              _nestedPrecomps[(compIdx, db.targetId)];
          final (int, int, int) nKey = (compIdx, db.targetId, db.targetSubId);
          if (pKind == ViewModelPropertyKind.trigger) {
            if (vm.isTriggerFired(db.sourcePath, context: ctx)) {
              nested?.runner.setInputByIndex(db.targetSubId, boolValue: true);
            }
          } else if (pKind == ViewModelPropertyKind.boolean &&
              db.converterKind == DataBindConverterKind.none &&
              db.converterChain.isEmpty) {
            final bool bv = vm.evalBoolBinding(db, context: ctx);
            _nestedInputOverrides[nKey] = (numVal: null, boolVal: bv);
            nested?.runner.setInputByIndex(db.targetSubId, boolValue: bv);
          } else {
            final double nv = evalNum();
            final bool bv = nv != 0.0;
            _nestedInputOverrides[nKey] = (numVal: nv, boolVal: bv);
            nested?.runner.setInputByIndex(
              db.targetSubId,
              numberValue: nv,
              boolValue: bv,
            );
          }
        case DataBindTargetKind.vmNumber:
          final int destVm = db.targetId >> 8;
          final int destProp = db.targetId & 0xFF;
          final double val = evalNum();
          vm.setNumber(<int>[destVm, destProp], val, context: ctx);
        case DataBindTargetKind.vmPathLength:
          // Evaluated post-skinning in `_applyVmPathLengthBindings`.
          break;
        case DataBindTargetKind.vmNodePosX:
          if (db.targetSubId < nodeStatesByComp[compIdx].length) {
            final int destVm = db.targetId >> 8;
            final int destProp = db.targetId & 0xFF;
            vm.setNumber(
              <int>[destVm, destProp],
              nodeStatesByComp[compIdx][db.targetSubId].posX,
              context: ctx,
            );
          }
        case DataBindTargetKind.vmNodePosY:
          if (db.targetSubId < nodeStatesByComp[compIdx].length) {
            final int destVm = db.targetId >> 8;
            final int destProp = db.targetId & 0xFF;
            vm.setNumber(
              <int>[destVm, destProp],
              nodeStatesByComp[compIdx][db.targetSubId].posY,
              context: ctx,
            );
          }
      }
    }
  }

  Map<int, int>? _skinShapeNodeByGeomId;

  /// Measures live deformed world arc lengths for `DataBindTargetKind.vmPathLength`
  /// bindings after `_evaluateSkins()` and writes them into the ViewModel.
  void _applyVmPathLengthBindings(int compIdx) {
    final ViewModelRuntime? vm = viewModelRuntime;
    if (vm == null || animation.data.dataBindings.isEmpty) return;
    final List<DataBindData> dbs = animation.data.dataBindings;
    bool hasAny = false;
    for (int i = 0; i < dbs.length; i++) {
      final DataBindData db = dbs[i];
      if (db.compositionIndex == compIdx &&
          db.targetKind == DataBindTargetKind.vmPathLength) {
        hasAny = true;
        break;
      }
    }
    if (!hasAny) return;
    if (_skinWorldMatsByComp == null) {
      _initSkinScratch();
    }
    final Float64List? worlds = compIdx < _skinWorldMatsByComp!.length
        ? _skinWorldMatsByComp![compIdx]
        : null;
    final Uint8List? done = compIdx < _skinWorldDoneByComp!.length
        ? _skinWorldDoneByComp![compIdx]
        : null;
    _skinShapeNodeByGeomId ??= <int, int>{
      for (final GeometrySkinData s in animation.data.skins)
        s.geometryId: s.shapeNodeIndex,
    };
    final LiveViewModelInstance? ctx =
        vmContext ?? vm.defaultInstanceForComposition(compIdx);
    for (int i = 0; i < dbs.length; i++) {
      final DataBindData db = dbs[i];
      if (db.compositionIndex != compIdx ||
          db.targetKind != DataBindTargetKind.vmPathLength) {
        continue;
      }
      final int gid = db.targetSubId;
      if (gid == kNoResourceId || gid >= animation.data.geometries.length) {
        continue;
      }
      final GeometryData geom = animation.data.geometries[gid];
      final Uint8List? verbs = geom.verbs;
      final Float32List? coords =
          geometryCoordOverrides[gid] ?? geom.coordinates;
      if (verbs == null || coords == null || verbs.isEmpty) continue;

      double sa = 1.0, sb = 0.0, sc = 0.0, sd = 1.0, stx = 0.0, sty = 0.0;
      final int? shapeNid = _skinShapeNodeByGeomId![gid];
      if (shapeNid != null &&
          worlds != null &&
          done != null &&
          shapeNid >= 0 &&
          shapeNid < done.length) {
        _computeSkinNodeWorld(compIdx, shapeNid, worlds, done);
        final int so = shapeNid * 6;
        sa = worlds[so];
        sb = worlds[so + 1];
        sc = worlds[so + 2];
        sd = worlds[so + 3];
        stx = worlds[so + 4];
        sty = worlds[so + 5];
      }

      double totalLen = 0.0;
      double cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0;
      int ci = 0;
      for (int vi = 0; vi < verbs.length; vi++) {
        switch (verbs[vi]) {
          case PathVerb.moveTo:
            if (ci + 2 <= coords.length) {
              final double lx = coords[ci], ly = coords[ci + 1];
              cx = sx = sa * lx + sc * ly + stx;
              cy = sy = sb * lx + sd * ly + sty;
            }
            ci += 2;
          case PathVerb.lineTo:
            if (ci + 2 <= coords.length) {
              final double lx = coords[ci], ly = coords[ci + 1];
              final double nx = sa * lx + sc * ly + stx;
              final double ny = sb * lx + sd * ly + sty;
              totalLen +=
                  math.sqrt((nx - cx) * (nx - cx) + (ny - cy) * (ny - cy));
              cx = nx;
              cy = ny;
            }
            ci += 2;
          case PathVerb.quadTo:
            if (ci + 4 <= coords.length) {
              final double qx = sa * coords[ci] + sc * coords[ci + 1] + stx;
              final double qy = sb * coords[ci] + sd * coords[ci + 1] + sty;
              final double x2 = sa * coords[ci + 2] + sc * coords[ci + 3] + stx;
              final double y2 = sb * coords[ci + 2] + sd * coords[ci + 3] + sty;
              double px = cx, py = cy;
              const int segs = 12;
              for (int s = 1; s <= segs; s++) {
                final double t = s / segs;
                final double mt = 1.0 - t;
                final double bx = mt * mt * cx + 2.0 * mt * t * qx + t * t * x2;
                final double by = mt * mt * cy + 2.0 * mt * t * qy + t * t * y2;
                totalLen +=
                    math.sqrt((bx - px) * (bx - px) + (by - py) * (by - py));
                px = bx;
                py = by;
              }
              cx = x2;
              cy = y2;
            }
            ci += 4;
          case PathVerb.cubicTo:
            if (ci + 6 <= coords.length) {
              final double x1 = sa * coords[ci] + sc * coords[ci + 1] + stx;
              final double y1 = sb * coords[ci] + sd * coords[ci + 1] + sty;
              final double x2 = sa * coords[ci + 2] + sc * coords[ci + 3] + stx;
              final double y2 = sb * coords[ci + 2] + sd * coords[ci + 3] + sty;
              final double x3 = sa * coords[ci + 4] + sc * coords[ci + 5] + stx;
              final double y3 = sb * coords[ci + 4] + sd * coords[ci + 5] + sty;
              double px = cx, py = cy;
              const int segs = 16;
              for (int s = 1; s <= segs; s++) {
                final double t = s / segs;
                final double mt = 1.0 - t;
                final double bx = mt * mt * mt * cx +
                    3.0 * mt * mt * t * x1 +
                    3.0 * mt * t * t * x2 +
                    t * t * t * x3;
                final double by = mt * mt * mt * cy +
                    3.0 * mt * mt * t * y1 +
                    3.0 * mt * t * t * y2 +
                    t * t * t * y3;
                totalLen +=
                    math.sqrt((bx - px) * (bx - px) + (by - py) * (by - py));
                px = bx;
                py = by;
              }
              cx = x3;
              cy = y3;
            }
            ci += 6;
          case PathVerb.close:
            totalLen +=
                math.sqrt((sx - cx) * (sx - cx) + (sy - cy) * (sy - cy));
            cx = sx;
            cy = sy;
        }
      }
      if (totalLen > 1e-3) {
        final int destVm = db.targetId >> 8;
        final int destProp = db.targetId & 0xFF;
        vm.setNumber(<int>[destVm, destProp], totalLen, context: ctx);
      }
    }
  }

  /// Evaluated node states indexed by `[compositionIndex][nodeIndex]`.
  final List<List<EvaluatedNodeState>> nodeStatesByComp;

  /// Evaluated paint states indexed by `paintId`.
  final List<EvaluatedPaintState> paintStates;

  /// Evaluated shader states indexed by `shaderId`.
  final List<EvaluatedShaderState> shaderStates;

  /// Evaluated effect states indexed by `effectId`.
  final List<EvaluatedEffectState> effectStates;

  /// Dynamic vertex arrays for animated morph paths (indexed by `geometryId`).
  final List<Float32List?> geometryCoordOverrides;

  /// Dynamic parameter buffers for animated parametric shapes.
  final List<Float32List?> geometryParamOverrides;

  /// Whether to accelerate cubic Bézier easing with a precomputed 65-entry LUT
  /// (enabled when `CodecFlags.fastEasingHints` is set in the VANIM header).
  final bool _useEasingLut;

  /// Maximum number of cached cubic Bézier easing LUTs per evaluator.
  static const int maxEasingLutEntries = 256;

  /// Bounded, collision-free cache of 65-entry cubic Bézier easing LUTs keyed
  /// by quantized control points `(x1, y1, x2, y2)`.
  final Map<(int, int, int, int), Float32List> _easingLutCache =
      <(int, int, int, int), Float32List>{};

  /// Number of entries currently stored in the cubic Bézier easing LUT cache.
  int get easingLutCacheSize => _easingLutCache.length;

  /// Per-track cached keyframe cursor indices for $O(1)$ sequential advance.
  final List<Int32List> _trackCursors;

  /// Last evaluated clip index (used for precomp `subFrame` re-evaluation).
  int _activeClipIndex = 0;

  /// Fast-path state for simple clip playback (no SM / no Rive post-passes):
  /// tracks which clip is currently at a clean static baseline so subsequent
  /// frames only reset targets touched by that clip's tracks (instead of
  /// resetting every static node, paint, shader, effect, and geometry).
  int _fastClipIndex = -1;
  double _fastClipFrame = double.nan;
  List<_ClipDirtyTargets?>? _dirtyTargetsByClip;

  _ClipDirtyTargets _dirtyTargetsForClip(int animationIndex) {
    final List<_ClipDirtyTargets?> cache = _dirtyTargetsByClip ??=
        List<_ClipDirtyTargets?>.filled(animation.data.animations.length, null);
    final _ClipDirtyTargets? existing = cache[animationIndex];
    if (existing != null) return existing;
    final VectorAnimationData data = animation.data;
    final AnimationClipData clip = data.animations[animationIndex];
    final Set<int> nodeKeys = <int>{};
    final List<int> nodeComps = <int>[];
    final List<int> nodeIds = <int>[];
    final Set<int> paints = <int>{};
    final Set<int> shaders = <int>{};
    final Set<int> effects = <int>{};
    final Set<int> geoms = <int>{};
    bool hasTextRuns = false;
    bool hasNestedInputs = false;
    for (final TrackData tr in clip.tracks) {
      switch (tr.targetKind) {
        case TrackTargetKind.node:
          final int ci = tr.compositionIndex;
          final int ni = tr.targetId;
          if (ci >= 0 &&
              ci < data.compositions.length &&
              ni >= 0 &&
              ni < data.compositions[ci].nodes.length &&
              (_ownedComps == null || _ownedComps.contains(ci))) {
            final int key = (ci << 20) | ni;
            if (nodeKeys.add(key)) {
              nodeComps.add(ci);
              nodeIds.add(ni);
            }
          }
        case TrackTargetKind.paint:
          if (tr.targetId >= 0 && tr.targetId < data.paints.length) {
            paints.add(tr.targetId);
          }
        case TrackTargetKind.shader:
          if (tr.targetId >= 0 && tr.targetId < data.shaders.length) {
            shaders.add(tr.targetId);
          }
        case TrackTargetKind.effect:
          if (tr.targetId >= 0 && tr.targetId < data.effects.length) {
            effects.add(tr.targetId);
          }
        case TrackTargetKind.geometry:
          if (tr.targetId >= 0 && tr.targetId < data.geometries.length) {
            geoms.add(tr.targetId);
          }
        case TrackTargetKind.textRun:
          hasTextRuns = true;
        case TrackTargetKind.nestedInput:
          hasNestedInputs = true;
        case TrackTargetKind.viewModelProperty:
        case TrackTargetKind.liveConstraint:
        case TrackTargetKind.liveFlex:
          break;
      }
    }
    final _ClipDirtyTargets built = _ClipDirtyTargets(
      nodeComps: Int32List.fromList(nodeComps),
      nodeIds: Int32List.fromList(nodeIds),
      paintIds: Int32List.fromList(paints.toList(growable: false)),
      shaderIds: Int32List.fromList(shaders.toList(growable: false)),
      effectIds: Int32List.fromList(effects.toList(growable: false)),
      geomIds: Int32List.fromList(geoms.toList(growable: false)),
      hasTextRuns: hasTextRuns,
      hasNestedInputs: hasNestedInputs,
    );
    cache[animationIndex] = built;
    return built;
  }

  void _resetDirtyTargetsForClip(int animationIndex) {
    final VectorAnimationData data = animation.data;
    final _ClipDirtyTargets dirty = _dirtyTargetsForClip(animationIndex);
    final Int32List nComps = dirty.nodeComps;
    final Int32List nIds = dirty.nodeIds;
    for (int i = 0; i < nIds.length; i++) {
      final int ci = nComps[i];
      final int ni = nIds[i];
      nodeStatesByComp[ci][ni].resetFrom(data.compositions[ci].nodes[ni]);
    }
    final Int32List pIds = dirty.paintIds;
    for (int i = 0; i < pIds.length; i++) {
      final int pid = pIds[i];
      paintStates[pid].resetFrom(data.paints[pid]);
    }
    final Int32List sIds = dirty.shaderIds;
    for (int i = 0; i < sIds.length; i++) {
      final int sid = sIds[i];
      shaderStates[sid].resetFrom(data.shaders[sid]);
    }
    final Int32List eIds = dirty.effectIds;
    for (int i = 0; i < eIds.length; i++) {
      final int eid = eIds[i];
      effectStates[eid].resetFrom(data.effects[eid]);
    }
    final Int32List gIds = dirty.geomIds;
    for (int i = 0; i < gIds.length; i++) {
      final int gid = gIds[i];
      geometryCoordOverrides[gid] = null;
      final Float32List? base = data.geometries[gid].params;
      final Float32List? dst = geometryParamOverrides[gid];
      if (base != null && dst != null) {
        dst.setAll(0, base);
      }
    }
    if (dirty.hasNestedInputs && _nestedInputOverrides.isNotEmpty) {
      _nestedInputOverrides.clear();
    }
    if (dirty.hasTextRuns) {
      if (textRunOverrides.isNotEmpty) textRunOverrides.clear();
      if (_hostTextRunOverrides.isNotEmpty) {
        textRunOverrides.addAll(_hostTextRunOverrides);
      }
      if (_keyedTextRunsThisTick.isNotEmpty) _keyedTextRunsThisTick.clear();
      if (textRunModifiers.isNotEmpty) textRunModifiers.clear();
    }
  }

  /// Last frame at which each composition's tracks were evaluated.
  final List<double> _lastFrameByComp;
  final Int32List _lastAnimByComp;

  /// Returns the frame at which [compIdx] was most recently evaluated.
  double lastEvaluatedFrame(int compIdx) =>
      (compIdx >= 0 && compIdx < _lastFrameByComp.length)
          ? _lastFrameByComp[compIdx]
          : double.nan;

  /// Returns the animation clip index most recently evaluated for [compIdx],
  /// or `-1` if none.
  int lastEvaluatedAnimation(int compIdx) =>
      (compIdx >= 0 && compIdx < _lastAnimByComp.length)
          ? _lastAnimByComp[compIdx]
          : -1;

  /// Optional per-clip, per-composition track index map (populated only when
  /// >1 composition exists). Indexed by `[clipIndex][compositionIndex]`.
  late final List<List<List<int>>>? _compTrackIndicesByClip =
      _buildCompTrackIndicesByClip();

  List<List<List<int>>>? _buildCompTrackIndicesByClip() {
    final VectorAnimationData data = animation.data;
    if (data.compositions.length <= 1 || data.animations.isEmpty) return null;
    final int numComps = data.compositions.length;
    final List<Set<int>> geomsByComp =
        List<Set<int>>.generate(numComps, (_) => <int>{});
    final List<Set<int>> paintsByComp =
        List<Set<int>>.generate(numComps, (_) => <int>{});
    final List<Set<int>> effectsByComp =
        List<Set<int>>.generate(numComps, (_) => <int>{});
    final List<Set<int>> shadersByComp =
        List<Set<int>>.generate(numComps, (_) => <int>{});
    for (int ci = 0; ci < numComps; ci++) {
      for (final NodeData n in data.compositions[ci].nodes) {
        geomsByComp[ci].addAll(n.geometryIds);
        for (final MaskData m in n.masks) {
          geomsByComp[ci].add(m.geometryId);
        }
        paintsByComp[ci].addAll(n.paintIds);
        for (final int pid in n.paintIds) {
          if (pid < data.paints.length) {
            final int sid = data.paints[pid].shaderId;
            if (sid >= 0) shadersByComp[ci].add(sid);
          }
        }
        effectsByComp[ci].addAll(n.effectIds);
      }
    }
    return List<List<List<int>>>.generate(
      data.animations.length,
      (int animIdx) {
        final List<TrackData> tracks = data.animations[animIdx].tracks;
        return List<List<int>>.generate(
          numComps,
          (int ci) {
            final List<int> list = <int>[];
            for (int ti = 0; ti < tracks.length; ti++) {
              final TrackData tr = tracks[ti];
              final bool belongs = switch (tr.targetKind) {
                TrackTargetKind.node => tr.compositionIndex == ci,
                TrackTargetKind.geometry =>
                  geomsByComp[ci].contains(tr.targetId),
                TrackTargetKind.paint => paintsByComp[ci].contains(tr.targetId),
                TrackTargetKind.effect =>
                  effectsByComp[ci].contains(tr.targetId),
                TrackTargetKind.shader =>
                  shadersByComp[ci].contains(tr.targetId),
                TrackTargetKind.nestedInput => tr.compositionIndex == ci,
                TrackTargetKind.viewModelProperty => tr.compositionIndex == ci,
                TrackTargetKind.textRun => tr.compositionIndex == ci,
                TrackTargetKind.liveConstraint => tr.compositionIndex == ci,
                TrackTargetKind.liveFlex => tr.compositionIndex == ci,
              };
              if (belongs) list.add(ti);
            }
            return list;
          },
          growable: false,
        );
      },
      growable: false,
    );
  }

  /// Active state machine runner, if bound.
  StateMachineRunner? stateMachine;
  StateMachineRunner? _boundSm;
  int _lastCrossfadeGen = -1;
  List<List<Float64List>>? _snapNodeScalars;
  List<List<int>>? _snapNodeInts;
  List<List<bool>>? _snapNodeBools;
  List<List<Float32List?>>? _snapNodeAffines;
  List<Float64List>? _snapPaintScalars;
  List<int>? _snapPaintColors;
  List<Float32List?>? _snapPaintDashArrays;
  List<Float32List?>? _snapGeomCoords;
  List<Float32List?>? _snapGeomParams;
  List<Float32List>? _snapEffectParams;
  List<int?>? _snapEffectColors;
  List<Float64List>? _snapShaderEndpoints;
  List<Uint32List?>? _snapShaderColors;
  List<Float32List?>? _snapShaderStops;
  Map<(int, int, int), ({double? numVal, bool? boolVal})>? _snapNestedInputs;
  Map<(int, int), Float64List>? _snapTextRunModifiers;

  void _captureStateSnapshot() {
    final VectorAnimationData data = animation.data;
    _snapNodeScalars = List<List<Float64List>>.generate(
      nodeStatesByComp.length,
      (int ci) => List<Float64List>.generate(
        nodeStatesByComp[ci].length,
        (int ni) {
          final EvaluatedNodeState s = nodeStatesByComp[ci][ni];
          return Float64List.fromList(<double>[
            s.posX,
            s.posY,
            s.anchorX,
            s.anchorY,
            s.scaleX,
            s.scaleY,
            s.rotation,
            s.skew,
            s.skewAxis,
            s.opacity,
            s.boneLength,
            s.motionPathProgress,
            s.timeRemapSeconds,
          ]);
        },
      ),
    );
    _snapNodeInts = List<List<int>>.generate(
      nodeStatesByComp.length,
      (int ci) => <int>[
        for (final EvaluatedNodeState s in nodeStatesByComp[ci])
          s.soloActiveChild,
      ],
    );
    _snapNodeBools = List<List<bool>>.generate(
      nodeStatesByComp.length,
      (int ci) => <bool>[
        for (final EvaluatedNodeState s in nodeStatesByComp[ci]) s.visible,
      ],
    );
    _snapNodeAffines = List<List<Float32List?>>.generate(
      nodeStatesByComp.length,
      (int ci) => <Float32List?>[
        for (final EvaluatedNodeState s in nodeStatesByComp[ci])
          s.affineMatrix != null ? Float32List.fromList(s.affineMatrix!) : null,
      ],
    );
    _snapPaintScalars = List<Float64List>.generate(
      paintStates.length,
      (int i) => Float64List.fromList(<double>[
        paintStates[i].opacity,
        paintStates[i].strokeWidth,
        paintStates[i].dashOffset,
      ]),
    );
    _snapPaintColors = <int>[
      for (final EvaluatedPaintState p in paintStates) p.color
    ];
    _snapPaintDashArrays = <Float32List?>[
      for (final EvaluatedPaintState p in paintStates)
        p.dashArray != null ? Float32List.fromList(p.dashArray!) : null,
    ];
    _snapGeomCoords = List<Float32List?>.generate(
      data.geometries.length,
      (int i) => geometryCoordOverrides[i] != null
          ? Float32List.fromList(geometryCoordOverrides[i]!)
          : null,
    );
    _snapGeomParams = List<Float32List?>.generate(
      data.geometries.length,
      (int i) => geometryParamOverrides[i] != null
          ? Float32List.fromList(geometryParamOverrides[i]!)
          : null,
    );
    _snapEffectParams = List<Float32List>.generate(
      effectStates.length,
      (int i) => Float32List.fromList(effectStates[i].params),
    );
    _snapEffectColors = <int?>[
      for (final EvaluatedEffectState e in effectStates) e.colorOverride,
    ];
    _snapShaderEndpoints = List<Float64List>.generate(
      shaderStates.length,
      (int i) => Float64List.fromList(<double>[
        shaderStates[i].startX,
        shaderStates[i].startY,
        shaderStates[i].endX,
        shaderStates[i].endY,
      ]),
    );
    _snapShaderColors = <Uint32List?>[
      for (final EvaluatedShaderState s in shaderStates)
        s.colors != null ? Uint32List.fromList(s.colors!) : null,
    ];
    _snapShaderStops = <Float32List?>[
      for (final EvaluatedShaderState s in shaderStates)
        s.stops != null ? Float32List.fromList(s.stops!) : null,
    ];
    _snapNestedInputs =
        Map<(int, int, int), ({double? numVal, bool? boolVal})>.of(
      _nestedInputOverrides,
    );
    _snapTextRunModifiers = textRunModifiers.isEmpty
        ? null
        : <(int, int), Float64List>{
            for (final MapEntry<(int, int), EvaluatedTextRunModifier> e
                in textRunModifiers.entries)
              e.key: Float64List.fromList(<double>[
                e.value.dx,
                e.value.dy,
                e.value.scaleX,
                e.value.scaleY,
                e.value.rotation,
                e.value.opacity,
              ]),
          };
    _snapLiveConstraintStrengths = _liveConstraintStrengths != null
        ? Float32List.fromList(_liveConstraintStrengths!)
        : null;
    if (_lfWidth != null) {
      _snapLfWidth = Float64List.fromList(_lfWidth!);
      _snapLfHeight = Float64List.fromList(_lfHeight!);
      _snapLfGapH = Float64List.fromList(_lfGapH!);
      _snapLfGapV = Float64List.fromList(_lfGapV!);
    }
  }

  void _restoreClipTargetsFromSnapshot(int animIndex) {
    if (_snapNodeScalars == null ||
        animIndex < 0 ||
        animIndex >= animation.data.animations.length) {
      return;
    }
    final AnimationClipData clip = animation.data.animations[animIndex];
    for (final TrackData tr in clip.tracks) {
      switch (tr.targetKind) {
        case TrackTargetKind.node:
          if (tr.compositionIndex >= nodeStatesByComp.length) continue;
          if (tr.targetId >= nodeStatesByComp[tr.compositionIndex].length) {
            continue;
          }
          final EvaluatedNodeState st =
              nodeStatesByComp[tr.compositionIndex][tr.targetId];
          final Float64List sc =
              _snapNodeScalars![tr.compositionIndex][tr.targetId];
          switch (tr.property) {
            case AnimatedProperty.positionX:
              st.posX = sc[0];
            case AnimatedProperty.positionY:
              st.posY = sc[1];
            case AnimatedProperty.position:
              st.posX = sc[0];
              st.posY = sc[1];
            case AnimatedProperty.anchor:
              st.anchorX = sc[2];
              st.anchorY = sc[3];
            case AnimatedProperty.scale:
              st.scaleX = sc[4];
              st.scaleY = sc[5];
            case AnimatedProperty.scaleX:
              st.scaleX = sc[4];
            case AnimatedProperty.scaleY:
              st.scaleY = sc[5];
            case AnimatedProperty.rotation:
              st.rotation = sc[6];
            case AnimatedProperty.skew:
              st.skew = sc[7];
            case AnimatedProperty.skewAxis:
              st.skewAxis = sc[8];
            case AnimatedProperty.opacity:
              st.opacity = sc[9];
            case AnimatedProperty.boneLength:
              st.boneLength = sc[10];
            case AnimatedProperty.motionPathProgress:
              st.motionPathProgress = sc[11];
            case AnimatedProperty.timeRemap:
              st.timeRemapSeconds = sc[12];
            case AnimatedProperty.flexOffsetX:
              st.posX = sc[0];
            case AnimatedProperty.flexOffsetY:
              st.posY = sc[1];
            case AnimatedProperty.visible:
              st.visible = _snapNodeBools![tr.compositionIndex][tr.targetId];
            case AnimatedProperty.soloActiveChild:
              st.soloActiveChild =
                  _snapNodeInts![tr.compositionIndex][tr.targetId];
            case AnimatedProperty.affineMatrix:
              final Float32List? a =
                  _snapNodeAffines![tr.compositionIndex][tr.targetId];
              if (a != null) {
                st.affineScratch.setAll(0, a);
                st.affineMatrix = st.affineScratch;
              } else {
                st.affineMatrix = null;
              }
            default:
              break;
          }
        case TrackTargetKind.paint:
          if (tr.targetId >= paintStates.length) continue;
          final EvaluatedPaintState p = paintStates[tr.targetId];
          final Float64List sc = _snapPaintScalars![tr.targetId];
          switch (tr.property) {
            case AnimatedProperty.color:
              p.color = _snapPaintColors![tr.targetId];
            case AnimatedProperty.opacity:
              p.opacity = sc[0];
            case AnimatedProperty.strokeWidth:
              p.strokeWidth = sc[1];
            case AnimatedProperty.dashOffset:
              p.dashOffset = sc[2];
            case AnimatedProperty.dashArray:
              final Float32List? snap = _snapPaintDashArrays?[tr.targetId];
              if (snap != null) {
                Float32List? dst = p._dashScratch;
                if (dst == null || dst.length != snap.length) {
                  dst = Float32List(snap.length);
                  p._dashScratch = dst;
                }
                dst.setAll(0, snap);
                p.dashArray = dst;
              } else {
                p.dashArray = null;
              }
            default:
              break;
          }
        case TrackTargetKind.geometry:
          if (tr.targetId >= geometryCoordOverrides.length) continue;
          if (tr.property == AnimatedProperty.pathVertices) {
            final Float32List? snap = _snapGeomCoords![tr.targetId];
            if (snap == null) {
              geometryCoordOverrides[tr.targetId] = null;
            } else {
              geometryCoordOverrides[tr.targetId] ??= Float32List(snap.length);
              geometryCoordOverrides[tr.targetId]!.setAll(0, snap);
            }
          } else {
            final Float32List? snap = _snapGeomParams![tr.targetId];
            final Float32List? dst = geometryParamOverrides[tr.targetId];
            if (snap != null && dst != null && snap.length == dst.length) {
              dst.setAll(0, snap);
            }
          }
        case TrackTargetKind.effect:
          if (tr.targetId >= effectStates.length) continue;
          effectStates[tr.targetId]
              .params
              .setAll(0, _snapEffectParams![tr.targetId]);
          effectStates[tr.targetId].colorOverride =
              _snapEffectColors![tr.targetId];
        case TrackTargetKind.shader:
          if (tr.targetId >= shaderStates.length) continue;
          final EvaluatedShaderState s = shaderStates[tr.targetId];
          final Float64List ep = _snapShaderEndpoints![tr.targetId];
          s.startX = ep[0];
          s.startY = ep[1];
          s.endX = ep[2];
          s.endY = ep[3];
          final Uint32List? sc = _snapShaderColors![tr.targetId];
          final Float32List? ss = _snapShaderStops![tr.targetId];
          if (sc != null && ss != null) {
            s.colors = Uint32List.fromList(sc);
            s.stops = Float32List.fromList(ss);
          } else {
            s.colors = null;
            s.stops = null;
          }
          s.dirty = true;
        case TrackTargetKind.nestedInput:
          final int precompNodeIdx = tr.targetId >> 6;
          final int inputIdx = tr.targetId & 0x3F;
          final (int, int, int) nKey =
              (tr.compositionIndex, precompNodeIdx, inputIdx);
          final ({double? numVal, bool? boolVal})? snapVal =
              _snapNestedInputs?[nKey];
          if (snapVal != null) {
            _nestedInputOverrides[nKey] = snapVal;
          } else {
            _nestedInputOverrides.remove(nKey);
          }
        case TrackTargetKind.viewModelProperty:
          break;
        case TrackTargetKind.textRun:
          final (int, int) tKey = (tr.targetId >> 6, tr.targetId & 0x3F);
          if (tr.property == AnimatedProperty.textValue) {
            textRunOverrides.remove(tKey);
          } else {
            final Float64List? snap = _snapTextRunModifiers?[tKey];
            if (snap != null) {
              final EvaluatedTextRunModifier mod = textRunModifiers.putIfAbsent(
                tKey,
                EvaluatedTextRunModifier.new,
              );
              switch (tr.property) {
                case AnimatedProperty.positionX:
                  mod.dx = snap[0];
                case AnimatedProperty.positionY:
                  mod.dy = snap[1];
                case AnimatedProperty.scaleX:
                  mod.scaleX = snap[2];
                case AnimatedProperty.scaleY:
                  mod.scaleY = snap[3];
                case AnimatedProperty.rotation:
                  mod.rotation = snap[4];
                case AnimatedProperty.opacity:
                  mod.opacity = snap[5];
                default:
                  break;
              }
            } else {
              final EvaluatedTextRunModifier? mod = textRunModifiers[tKey];
              if (mod != null) {
                switch (tr.property) {
                  case AnimatedProperty.positionX:
                    mod.dx = 0.0;
                  case AnimatedProperty.positionY:
                    mod.dy = 0.0;
                  case AnimatedProperty.scaleX:
                    mod.scaleX = 1.0;
                  case AnimatedProperty.scaleY:
                    mod.scaleY = 1.0;
                  case AnimatedProperty.rotation:
                    mod.rotation = 0.0;
                  case AnimatedProperty.opacity:
                    mod.opacity = 1.0;
                  default:
                    break;
                }
              }
            }
          }
        case TrackTargetKind.liveConstraint:
          if (_liveConstraintStrengths != null &&
              _snapLiveConstraintStrengths != null &&
              tr.targetId < _liveConstraintStrengths!.length) {
            _liveConstraintStrengths![tr.targetId] =
                _snapLiveConstraintStrengths![tr.targetId];
          }
        case TrackTargetKind.liveFlex:
          if (_lfWidth != null &&
              _snapLfWidth != null &&
              tr.targetId < _lfWidth!.length) {
            switch (tr.property) {
              case AnimatedProperty.flexGapX:
                _lfGapH![tr.targetId] = _snapLfGapH![tr.targetId];
              case AnimatedProperty.flexGapY:
                _lfGapV![tr.targetId] = _snapLfGapV![tr.targetId];
              case AnimatedProperty.sizeX:
                _lfWidth![tr.targetId] = _snapLfWidth![tr.targetId];
              case AnimatedProperty.sizeY:
                _lfHeight![tr.targetId] = _snapLfHeight![tr.targetId];
              default:
                break;
            }
          }
      }
    }
  }

  /// Resets all evaluated state buffers to the asset's static baseline.
  void resetToStatic() {
    _fastClipIndex = -1;
    _fastClipFrame = double.nan;
    final VectorAnimationData data = animation.data;
    final Set<int>? owned = _ownedComps;
    if (owned == null) {
      for (int ci = 0; ci < data.compositions.length; ci++) {
        final List<NodeData> nodes = data.compositions[ci].nodes;
        final List<EvaluatedNodeState> states = nodeStatesByComp[ci];
        for (int ni = 0; ni < nodes.length; ni++) {
          states[ni].resetFrom(nodes[ni]);
        }
      }
    } else {
      for (final int ci in owned) {
        final List<NodeData> nodes = data.compositions[ci].nodes;
        final List<EvaluatedNodeState> states = nodeStatesByComp[ci];
        for (int ni = 0; ni < nodes.length; ni++) {
          states[ni].resetFrom(nodes[ni]);
        }
      }
    }
    for (int i = 0; i < data.paints.length; i++) {
      paintStates[i].resetFrom(data.paints[i]);
    }
    for (int i = 0; i < data.shaders.length; i++) {
      shaderStates[i].resetFrom(data.shaders[i]);
    }
    for (int i = 0; i < data.effects.length; i++) {
      effectStates[i].resetFrom(data.effects[i]);
    }
    if (_hasParametricGeoms) {
      for (int i = 0; i < data.geometries.length; i++) {
        geometryCoordOverrides[i] = null;
        final Float32List? base = data.geometries[i].params;
        final Float32List? dst = geometryParamOverrides[i];
        if (base != null && dst != null) {
          dst.setAll(0, base);
        }
      }
    } else {
      for (int i = 0; i < data.geometries.length; i++) {
        geometryCoordOverrides[i] = null;
      }
    }
    if (_nestedInputOverrides.isNotEmpty) _nestedInputOverrides.clear();
    if (textRunOverrides.isNotEmpty) textRunOverrides.clear();
    if (_hostTextRunOverrides.isNotEmpty) {
      textRunOverrides.addAll(_hostTextRunOverrides);
    }
    if (_keyedTextRunsThisTick.isNotEmpty) _keyedTextRunsThisTick.clear();
    if (textRunModifiers.isNotEmpty) textRunModifiers.clear();
    if (_dbInterpolators.isNotEmpty) _dbInterpolators.clear();
    _resetLiveConstraintStrengths();
    _resetLiveFlexParams();
  }

  /// Evaluates clip [animationIndex] at [frame] with full weight (`1.0`).
  void evaluateClip(
    int animationIndex,
    double frame, {
    double nestedDtSeconds = 0.0,
  }) {
    dev.Timeline.startSync('VANIM.evaluateClip');
    try {
      final bool validClip = animationIndex >= 0 &&
          animationIndex < animation.data.animations.length;
      final bool canUseFastPath = validClip &&
          !_hasAnyRivePostPass &&
          _boundSm == null &&
          _fastClipIndex == animationIndex;
      if (canUseFastPath) {
        if ((frame - _fastClipFrame).abs() <= 1e-9) {
          return;
        }
        _activeClipIndex = animationIndex;
        _resetDirtyTargetsForClip(animationIndex);
        for (int ci = 0; ci < _lastFrameByComp.length; ci++) {
          _lastFrameByComp[ci] = frame;
        }
        _applyClip(animationIndex, frame, 1.0);
        _fastClipFrame = frame;
        return;
      }

      _activeClipIndex = animationIndex;
      resetToStatic();
      for (int ci = 0; ci < _lastFrameByComp.length; ci++) {
        _lastFrameByComp[ci] = frame;
      }
      if (!validClip) {
        return;
      }
      _applyClip(animationIndex, frame, 1.0);
      if (_hasAnyRivePostPass) {
        final int compIdx =
            animation.data.animations[animationIndex].compositionIndex;
        if (_hasDataBindings) {
          applyDataBindings(compIdx, dtSeconds: nestedDtSeconds);
        }
        if (_hasLiveFlexLayouts) {
          _evaluateLiveFlexLayouts(compIdx);
        }
        if (_hasLiveConstraints) {
          _evaluateLiveConstraints(compIdx);
        }
        if (_hasSkins) {
          _evaluateSkins();
        }
        if (_hasDataBindings) {
          _applyVmPathLengthBindings(compIdx);
        }
        if (_hasFollowPaths) {
          _evaluateFollowPaths(compIdx);
        }
        if (_hasLiveConstraints) {
          _evaluateInverseLocalConstraints(compIdx);
        }
        if (_hasNestedRuntimes) {
          advanceNestedForComposition(compIdx, nestedDtSeconds);
        }
      } else if (_boundSm == null) {
        _fastClipIndex = animationIndex;
        _fastClipFrame = frame;
      }
    } finally {
      dev.Timeline.finishSync();
    }
  }

  /// Re-evaluates only the tracks belonging to precomposition [compIdx] at its
  /// local time-remapped / offset [subFrame].
  ///
  /// When [animationIndex] is provided and belongs to [compIdx], evaluates that
  /// specific clip directly (honoring `Rive NestedRemapAnimation.animationId`),
  /// and executes child `dataBindings`, `liveConstraints`, `skins`, and
  /// `followPaths`.
  void evaluateComposition(
    int compIdx,
    double subFrame, {
    int? animationIndex,
  }) {
    _fastClipIndex = -1;
    _fastClipFrame = double.nan;
    final VectorAnimationData data = animation.data;
    if (compIdx <= 0 || compIdx >= data.compositions.length) return;
    final List<EvaluatedNodeState> states = nodeStatesByComp[compIdx];
    if (states.isEmpty) return;
    _lastFrameByComp[compIdx] = subFrame;
    _lastAnimByComp[compIdx] = animationIndex ?? -1;
    final List<NodeData> nodes = data.compositions[compIdx].nodes;
    for (int ni = 0; ni < nodes.length; ni++) {
      states[ni].resetFrom(nodes[ni]);
    }
    if (animationIndex != null &&
        animationIndex >= 0 &&
        animationIndex < data.animations.length &&
        data.animations[animationIndex].compositionIndex == compIdx) {
      final AnimationClipData clip = data.animations[animationIndex];
      final Int32List cursors = _trackCursors[animationIndex];
      for (int ti = 0; ti < clip.tracks.length; ti++) {
        _evaluateSingleTrack(clip.tracks[ti], ti, cursors, subFrame, 1.0);
      }
    } else {
      final List<List<List<int>>>? mapByClip = _compTrackIndicesByClip;
      final int animIndex = _activeClipIndex;
      final List<int>? compTracks = (mapByClip != null &&
              animIndex >= 0 &&
              animIndex < mapByClip.length &&
              compIdx < mapByClip[animIndex].length)
          ? mapByClip[animIndex][compIdx]
          : null;
      if (compTracks != null && compTracks.isNotEmpty) {
        final AnimationClipData clip = data.animations[animIndex];
        final Int32List cursors = _trackCursors[animIndex];
        for (final int ti in compTracks) {
          final TrackData track = clip.tracks[ti];
          _evaluateSingleTrack(track, ti, cursors, subFrame, 1.0);
        }
      } else {
        // Fallback for `NestedRemapAnimation` (`tk=98`) when the host runs in
        // StateMachine mode or the active root clip has no tracks for `compIdx`:
        // evaluate `compIdx`'s own primary animation clip directly at `subFrame`.
        for (int ci = 0; ci < data.animations.length; ci++) {
          final AnimationClipData clip = data.animations[ci];
          if (clip.compositionIndex != compIdx) continue;
          final Int32List cursors = _trackCursors[ci];
          for (int ti = 0; ti < clip.tracks.length; ti++) {
            _evaluateSingleTrack(clip.tracks[ti], ti, cursors, subFrame, 1.0);
          }
          break;
        }
      }
    }
    if (_hasDataBindings) {
      applyDataBindings(compIdx);
    }
    if (_hasLiveFlexLayouts) {
      _evaluateLiveFlexLayouts(compIdx);
    }
    if (_hasLiveConstraints) {
      _evaluateLiveConstraints(compIdx);
    }
    _evaluateSkins(compFilter: compIdx);
    if (_hasDataBindings) {
      _applyVmPathLengthBindings(compIdx);
    }
    _evaluateFollowPaths(compIdx);
    if (_hasLiveConstraints) {
      _evaluateInverseLocalConstraints(compIdx);
    }
  }

  /// Advances the bound [stateMachine] by [dtSeconds] and blends active state
  /// animations into the scene state buffers, preserving Rive's stateful
  /// property retention across transitions and linear crossfade resets.
  void advanceStateMachine(
    double dtSeconds, {
    Set<int>? visitedComps,
  }) {
    _fastClipIndex = -1;
    _fastClipFrame = double.nan;
    final StateMachineRunner? sm = stateMachine;
    if (sm == null) return;
    if (!identical(_boundSm, sm)) {
      resetToStatic();
      _boundSm = sm;
      _lastCrossfadeGen = -1;
      _snapNodeScalars = null;
      sm.onNestedInputChange =
          (int precompNodeIdx, StateMachineListenerData l) {
        final NestedPrecompRuntime? nested =
            nestedInstanceFor(sm.machine.compositionIndex, precompNodeIdx);
        if (nested == null) return;
        final StateMachineRunner childRunner = nested.runner;
        if (l.inputIndex >= childRunner.machine.inputs.length) return;
        switch (childRunner.machine.inputs[l.inputIndex].kind) {
          case StateMachineInputKind.boolean:
            final bool cur = childRunner._boolValues[l.inputIndex];
            childRunner._boolValues[l.inputIndex] =
                l.toggleBool ? !cur : l.boolValue;
          case StateMachineInputKind.number:
            childRunner._numberValues[l.inputIndex] = l.numberValue;
          case StateMachineInputKind.trigger:
            childRunner._triggers[l.inputIndex] = true;
        }
      };
    }
    final int compIdx = sm.machine.compositionIndex;
    _applyAlignedNodePositions(compIdx);
    if (_hasDataBindings && _hasLiveConstraints) {
      _peekJoystickHandleDataBindings(compIdx);
    }
    _updateLiveJoystickHandles(compIdx, sm);
    final int genBefore = sm.crossfadeGeneration;
    final List<(int animIdx, double frame, double weight)> active =
        sm.advance(dtSeconds);
    if (sm.hasActiveCrossfade) {
      if (sm.crossfadeGeneration != genBefore ||
          _lastCrossfadeGen != sm.crossfadeGeneration) {
        _captureStateSnapshot();
        _lastCrossfadeGen = sm.crossfadeGeneration;
      }
      for (final int cfAnimIdx in sm.crossfadeTargetClipIndices) {
        _restoreClipTargetsFromSnapshot(cfAnimIdx);
      }
    } else if (_snapNodeScalars != null) {
      _snapNodeScalars = null;
      _snapPaintDashArrays = null;
      _snapNestedInputs = null;
      _snapTextRunModifiers = null;
      _lastCrossfadeGen = -1;
    }
    if (_hasLiveConstraints) {
      _resetLiveConstraintTargetsToStatic(compIdx);
    }
    if (sm._hasAdditiveSamples) {
      final List<bool> addFlags = sm._lastSampleAdditive;
      for (int si = 0; si < active.length; si++) {
        if (si < addFlags.length && addFlags[si]) {
          _resetDirtyTargetsForClip(active[si].$1);
        }
      }
    }
    if (_keyedTextRunsThisTick.isNotEmpty) {
      _keyedTextRunsThisTick.clear();
    }
    if (_hasFlexOffsets) {
      final List<NodeData> cNodes = animation.data.compositions[compIdx].nodes;
      final List<EvaluatedNodeState> cStates = nodeStatesByComp[compIdx];
      final List<int>? fxNodes = _flexOffsetXNodesByComp?[compIdx];
      if (fxNodes != null) {
        for (final int ni in fxNodes) {
          cStates[ni].posX = cNodes[ni].transform.posX;
        }
      }
      final List<int>? fyNodes = _flexOffsetYNodesByComp?[compIdx];
      if (fyNodes != null) {
        for (final int ni in fyNodes) {
          cStates[ni].posY = cNodes[ni].transform.posY;
        }
      }
      final List<_LayerSamplePair> pairs = sm._lastLayerPairs;
      _deferFlexOffsets = true;
      for (final _LayerSamplePair pair in pairs) {
        final Map<(int, int, bool), (double val, bool snap)> prevFlex =
            <(int, int, bool), (double, bool)>{};
        if (pair.prevSamples.isNotEmpty) {
          _layerFlexAccum = prevFlex;
          for (int pi = 0; pi < pair.prevSamples.length; pi++) {
            final (int animIdx, double frame, double weight) =
                pair.prevSamples[pi];
            final bool isAdd =
                pi < pair.prevAdditive.length && pair.prevAdditive[pi];
            _applyClip(animIdx, frame, weight, additive: isAdd);
          }
        }
        final Map<(int, int, bool), (double val, bool snap)> curFlex =
            <(int, int, bool), (double, bool)>{};
        if (pair.curSamples.isNotEmpty) {
          _layerFlexAccum = curFlex;
          for (int ci = 0; ci < pair.curSamples.length; ci++) {
            final (int animIdx, double frame, double weight) =
                pair.curSamples[ci];
            final bool isAdd =
                ci < pair.curAdditive.length && pair.curAdditive[ci];
            _applyClip(animIdx, frame, weight, additive: isAdd);
          }
        }
        if (prevFlex.isNotEmpty || curFlex.isNotEmpty) {
          final double w = pair.curWeight;
          final Set<(int, int, bool)> keys = <(int, int, bool)>{
            ...prevFlex.keys,
            ...curFlex.keys,
          };
          for (final (int ci, int ni, bool isY) in keys) {
            if (ci >= nodeStatesByComp.length ||
                ni >= nodeStatesByComp[ci].length) {
              continue;
            }
            final (double val, bool snap)? pEntry = prevFlex[(ci, ni, isY)];
            final (double val, bool snap)? cEntry = curFlex[(ci, ni, isY)];
            final double pVal = pEntry?.$1 ?? 0.0;
            final double cVal = cEntry?.$1 ?? 0.0;
            final bool isSnap = cEntry?.$2 ?? false;
            final double effW = isSnap ? 1.0 : w;
            final double delta = pair.prevSamples.isEmpty
                ? (cVal * effW)
                : (pVal + (cVal - pVal) * effW);
            if (isY) {
              nodeStatesByComp[ci][ni].posY += delta;
            } else {
              nodeStatesByComp[ci][ni].posX += delta;
            }
          }
        }
      }
      _deferFlexOffsets = false;
      _layerFlexAccum = null;
    } else {
      final List<bool> addFlags = sm._lastSampleAdditive;
      for (int si = 0; si < active.length; si++) {
        final (int animIdx, double frame, double weight) = active[si];
        final bool isAdd = si < addFlags.length && addFlags[si];
        _applyClip(animIdx, frame, weight, additive: isAdd);
      }
    }
    if (_alignedNodePositions.isNotEmpty) {
      _applyAlignedNodePositions(compIdx);
    }
    if (_hasAnyRivePostPass) {
      if (_hasDataBindings) {
        applyDataBindings(compIdx, dtSeconds: dtSeconds);
      }
      if (_hasLiveFlexLayouts) {
        _evaluateLiveFlexLayouts(compIdx);
      }
      if (_hasLiveConstraints) {
        _evaluateLiveConstraints(compIdx);
      }
      if (_hasSkins) {
        _evaluateSkins(compFilter: compIdx);
      }
      if (_hasDataBindings) {
        _applyVmPathLengthBindings(compIdx);
      }
      if (_hasFollowPaths) {
        _evaluateFollowPaths(compIdx);
      }
      if (_hasLiveConstraints) {
        _evaluateInverseLocalConstraints(compIdx);
      }
      if (_hasNestedRuntimes) {
        advanceNestedForComposition(
          compIdx,
          dtSeconds,
          visitedComps: visitedComps,
        );
      }
    }
  }

  final Map<(int compIdx, int nodeIdx), (double x, double y)>
      _alignedNodePositions = <(int, int), (double, double)>{};

  /// Updates a pointer-aligned target node's local position (`ListenerAlignTarget`, `tk=126`).
  void setAlignedNodePosition(int compIdx, int nodeIdx, double x, double y) {
    _fastClipIndex = -1;
    _fastClipFrame = double.nan;
    if (compIdx < 0 || compIdx >= nodeStatesByComp.length) return;
    if (nodeIdx < 0 || nodeIdx >= nodeStatesByComp[compIdx].length) return;
    _alignedNodePositions[(compIdx, nodeIdx)] = (x, y);
    nodeStatesByComp[compIdx][nodeIdx].posX = x;
    nodeStatesByComp[compIdx][nodeIdx].posY = y;
  }

  void _applyAlignedNodePositions(int compIdx) {
    if (_alignedNodePositions.isEmpty) return;
    final List<EvaluatedNodeState> states = nodeStatesByComp[compIdx];
    for (final MapEntry<(int, int), (double, double)> e
        in _alignedNodePositions.entries) {
      if (e.key.$1 == compIdx && e.key.$2 < states.length) {
        states[e.key.$2].posX = e.value.$1;
        states[e.key.$2].posY = e.value.$2;
      }
    }
  }

  /// Evaluates `nodePosX`/`nodePosY` DataBindings without advancing interpolator
  /// timers so live `JoystickHandle` constraints see current DataBound handle
  /// positions at `t=0` and on the exact tick a ViewModel property mutates.
  void _peekJoystickHandleDataBindings(int compIdx) {
    final ViewModelRuntime? vm = viewModelRuntime;
    if (vm == null) return;
    final List<LiveConstraintData> lcs = animation.data.liveConstraints;
    bool hasHandle = false;
    for (final LiveConstraintData lc in lcs) {
      if (lc.kind == LiveConstraintKind.joystickHandle &&
          lc.compositionIndex == compIdx) {
        hasHandle = true;
        break;
      }
    }
    if (!hasHandle) return;
    final LiveViewModelInstance? ctx =
        vmContext ?? vm.defaultInstanceForComposition(compIdx);
    final List<DataBindData> dbs = animation.data.dataBindings;
    final List<EvaluatedNodeState> states = nodeStatesByComp[compIdx];
    for (int dbIdx = 0; dbIdx < dbs.length; dbIdx++) {
      final DataBindData db = dbs[dbIdx];
      if (db.compositionIndex != compIdx) continue;
      if (db.targetKind != DataBindTargetKind.nodePosX &&
          db.targetKind != DataBindTargetKind.nodePosY) {
        continue;
      }
      if (db.targetId >= states.length) continue;
      final double v;
      if (db.converterChain.isNotEmpty) {
        v = vm.evalNumberBinding(
          db,
          context: ctx,
          interpolatorForStep: (int si, double initVal) =>
              _dbInterpolators[(dbIdx << 8) | (si & 0xFF)] ??
              DataBindInterpolatorState(initVal),
        );
      } else {
        final double raw = vm.evalNumberBinding(db, context: ctx);
        if (db.converterKind == DataBindConverterKind.interpolate ||
            db.converterKind == DataBindConverterKind.interpolateToStringInt) {
          final DataBindInterpolatorState? st = _dbInterpolators[dbIdx << 8];
          v = st != null ? st.currentValue : raw;
        } else {
          v = raw;
        }
      }
      if (db.targetKind == DataBindTargetKind.nodePosX) {
        states[db.targetId].posX = v;
      } else {
        states[db.targetId].posY = v;
      }
    }
  }

  void _updateLiveJoystickHandles(int compIdx, StateMachineRunner sm) {
    final List<LiveConstraintData> lcs = animation.data.liveConstraints;
    if (lcs.isEmpty) return;
    if (_skinWorldMatsByComp == null) _initSkinScratch();
    final Float64List? worlds = _skinWorldMatsByComp![compIdx];
    final Uint8List? done = _skinWorldDoneByComp![compIdx];
    if (worlds == null || done == null) return;
    bool computed = false;
    for (final LiveConstraintData lc in lcs) {
      if (lc.kind != LiveConstraintKind.joystickHandle ||
          lc.compositionIndex != compIdx) {
        continue;
      }
      if (lc.secondaryNodeIndex != sm.stateMachineIndex) continue;
      if (lc.ownerNodeIndex >= done.length) continue;
      if (!computed) {
        done.fillRange(0, done.length, 0);
        computed = true;
      }
      _computeSkinNodeWorld(compIdx, lc.ownerNodeIndex, worlds, done);
      final int wo = lc.ownerNodeIndex * 6;
      final double wx = worlds[wo + 4];
      final double wy = worlds[wo + 5];
      final double hw = lc.param2.abs() > 1e-4 ? lc.param2 : 50.0;
      final double hh = lc.param3.abs() > 1e-4 ? lc.param3 : 50.0;
      double nx = ((wx - lc.param0) / hw).clamp(-1.0, 1.0);
      double ny = ((wy - lc.param1) / hh).clamp(-1.0, 1.0);
      if ((lc.flags & 1) != 0) nx = -nx;
      if ((lc.flags & 2) != 0) ny = -ny;
      final int xInp = (lc.targetNodeIndex >> 8) & 0xFF;
      final int yInp = lc.targetNodeIndex & 0xFF;
      if (xInp != 0xFF) sm.setInputByIndex(xInp, numberValue: nx);
      if (yInp != 0xFF) sm.setInputByIndex(yInp, numberValue: ny);
    }
  }

  void _resetLiveConstraintTargetsToStatic(int compIdx) {
    final List<LiveConstraintData> lcs = animation.data.liveConstraints;
    if (lcs.isEmpty) return;
    final List<NodeData> nodes = animation.data.compositions[compIdx].nodes;
    final List<EvaluatedNodeState> states = nodeStatesByComp[compIdx];
    for (final LiveConstraintData lc in lcs) {
      if (lc.compositionIndex != compIdx) continue;
      if (lc.kind == LiveConstraintKind.ik) {
        if (lc.ownerNodeIndex < nodes.length) {
          states[lc.ownerNodeIndex].rotation =
              nodes[lc.ownerNodeIndex].transform.rotation;
        }
        if (lc.secondaryNodeIndex != kNoResourceId &&
            lc.secondaryNodeIndex < nodes.length) {
          states[lc.secondaryNodeIndex].rotation =
              nodes[lc.secondaryNodeIndex].transform.rotation;
        }
        final int parentBoneCount = lc.param1.round();
        if (parentBoneCount >= 2 && lc.ownerNodeIndex < nodes.length) {
          int cur = nodes[lc.ownerNodeIndex].parentIndex;
          for (int step = 0;
              step < parentBoneCount && cur >= 0 && cur < nodes.length;
              step++) {
            states[cur].rotation = nodes[cur].transform.rotation;
            cur = nodes[cur].parentIndex;
          }
        }
      } else if (lc.kind == LiveConstraintKind.distance ||
          lc.kind == LiveConstraintKind.translation) {
        if ((lc.flags & 4) != 0 && _alignedNodePositions.isEmpty) continue;
        if (lc.ownerNodeIndex < nodes.length) {
          states[lc.ownerNodeIndex].posX =
              nodes[lc.ownerNodeIndex].transform.posX;
          states[lc.ownerNodeIndex].posY =
              nodes[lc.ownerNodeIndex].transform.posY;
        }
      } else if (lc.kind == LiveConstraintKind.rotation) {
        if ((lc.flags & 4) != 0 && _alignedNodePositions.isEmpty) continue;
        if (lc.ownerNodeIndex < nodes.length) {
          states[lc.ownerNodeIndex].rotation =
              nodes[lc.ownerNodeIndex].transform.rotation;
        }
      } else if (lc.kind == LiveConstraintKind.scale) {
        if ((lc.flags & 4) != 0 && _alignedNodePositions.isEmpty) continue;
        if (lc.ownerNodeIndex < nodes.length) {
          states[lc.ownerNodeIndex].scaleX =
              nodes[lc.ownerNodeIndex].transform.scaleX;
          states[lc.ownerNodeIndex].scaleY =
              nodes[lc.ownerNodeIndex].transform.scaleY;
        }
      } else if (lc.kind == LiveConstraintKind.transform) {
        if ((lc.flags & 4) != 0 && _alignedNodePositions.isEmpty) continue;
        if (lc.ownerNodeIndex < nodes.length) {
          final TransformData t = nodes[lc.ownerNodeIndex].transform;
          final EvaluatedNodeState st = states[lc.ownerNodeIndex];
          st
            ..posX = t.posX
            ..posY = t.posY
            ..scaleX = t.scaleX
            ..scaleY = t.scaleY
            ..rotation = t.rotation
            ..skew = t.skew;
        }
      }
    }
  }

  void _evaluateInverseLocalConstraints(int compIdx) {
    final List<LiveConstraintData> lcs = animation.data.liveConstraints;
    if (lcs.isEmpty) return;
    final List<EvaluatedNodeState> states = nodeStatesByComp[compIdx];
    if (states.isEmpty) return;
    for (final LiveConstraintData lc in lcs) {
      if (lc.compositionIndex != compIdx ||
          lc.kind != LiveConstraintKind.inverseLocal) {
        continue;
      }
      if (lc.ownerNodeIndex >= states.length ||
          lc.targetNodeIndex >= states.length) {
        continue;
      }
      final EvaluatedNodeState t = states[lc.targetNodeIndex];
      double a, b, c, d, tx, ty;
      final Float32List? m = t.affineMatrix;
      if (m != null && m.length == 6) {
        a = m[0];
        b = m[1];
        c = m[2];
        d = m[3];
        tx = m[4];
        ty = m[5];
      } else {
        final double rot = t.rotation;
        final double cr = rot == 0.0 ? 1.0 : math.cos(rot);
        final double sr = rot == 0.0 ? 0.0 : math.sin(rot);
        a = cr;
        b = sr;
        c = -sr;
        d = cr;
        if (t.skew != 0.0) {
          final double ang = t.skewAxis;
          final double ca = math.cos(ang);
          final double sa = math.sin(ang);
          final double ts = math.tan(t.skew);
          final double m00 = ca * ca - ca * sa * ts + sa * sa;
          final double m10 = sa * ca - sa * sa * ts - ca * sa;
          final double m01 = -ca * sa + ca * ca * ts + sa * ca;
          final double m11 = -sa * sa + sa * ca * ts + ca * ca;
          final double na = a * m00 + c * m10;
          final double nb = b * m00 + d * m10;
          final double nc = a * m01 + c * m11;
          final double nd = b * m01 + d * m11;
          a = na;
          b = nb;
          c = nc;
          d = nd;
        }
        a *= t.scaleX;
        b *= t.scaleX;
        c *= t.scaleY;
        d *= t.scaleY;
        tx = t.posX - (a * t.anchorX + c * t.anchorY);
        ty = t.posY - (b * t.anchorX + d * t.anchorY);
      }
      final double det = a * d - b * c;
      if (det.abs() < 1e-8) continue;
      final double invDet = 1.0 / det;
      final Float32List out = states[lc.ownerNodeIndex].affineScratch;
      out[0] = d * invDet;
      out[1] = -b * invDet;
      out[2] = -c * invDet;
      out[3] = a * invDet;
      out[4] = (c * ty - d * tx) * invDet;
      out[5] = (b * tx - a * ty) * invDet;
      states[lc.ownerNodeIndex].affineMatrix = out;
    }
  }

  void _evaluateLiveConstraints(int compIdx) {
    final List<LiveConstraintData> lcs = animation.data.liveConstraints;
    if (lcs.isEmpty) return;
    if (_skinWorldMatsByComp == null) _initSkinScratch();
    final Float64List? worlds = _skinWorldMatsByComp![compIdx];
    final Uint8List? done = _skinWorldDoneByComp![compIdx];
    if (worlds == null || done == null) return;
    final List<NodeData> nodes = animation.data.compositions[compIdx].nodes;
    final List<EvaluatedNodeState> states = nodeStatesByComp[compIdx];

    void recompute(int nid) {
      done.fillRange(0, done.length, 0);
      _computeSkinNodeWorld(compIdx, nid, worlds, done);
    }

    (double, double) worldToParentLocal(int nodeIdx, double wx, double wy) {
      final int pIdx = nodes[nodeIdx].parentIndex;
      if (pIdx < 0 || pIdx >= nodes.length) return (wx, wy);
      _computeSkinNodeWorld(compIdx, pIdx, worlds, done);
      final int po = pIdx * 6;
      final double a = worlds[po];
      final double b = worlds[po + 1];
      final double c = worlds[po + 2];
      final double d = worlds[po + 3];
      final double tx = worlds[po + 4];
      final double ty = worlds[po + 5];
      final double det = a * d - b * c;
      if (det.abs() < 1e-8) return (wx - tx, wy - ty);
      final double invDet = 1.0 / det;
      final double dx = wx - tx;
      final double dy = wy - ty;
      return ((d * dx - c * dy) * invDet, (-b * dx + a * dy) * invDet);
    }

    double wrapAngle(double from, double to) {
      double diff = (to - from) % (math.pi * 2.0);
      if (diff > math.pi) diff -= math.pi * 2.0;
      if (diff < -math.pi) diff += math.pi * 2.0;
      return diff;
    }

    (double a, double b, double c, double d, double tx, double ty)
        parentWorldMat(int nodeIdx) {
      final int pIdx = nodes[nodeIdx].parentIndex;
      if (pIdx < 0 || pIdx >= nodes.length) {
        return (1.0, 0.0, 0.0, 1.0, 0.0, 0.0);
      }
      _computeSkinNodeWorld(compIdx, pIdx, worlds, done);
      final int po = pIdx * 6;
      return (
        worlds[po],
        worlds[po + 1],
        worlds[po + 2],
        worlds[po + 3],
        worlds[po + 4],
        worlds[po + 5],
      );
    }

    (double a, double b, double c, double d, double tx, double ty)? invert2D(
      double a,
      double b,
      double c,
      double d,
      double tx,
      double ty,
    ) {
      final double det = a * d - b * c;
      if (det.abs() < 1e-8) return null;
      final double inv = 1.0 / det;
      return (
        d * inv,
        -b * inv,
        -c * inv,
        a * inv,
        (c * ty - d * tx) * inv,
        (b * tx - a * ty) * inv,
      );
    }

    (double a, double b, double c, double d, double tx, double ty) mul2D(
      double a0,
      double b0,
      double c0,
      double d0,
      double tx0,
      double ty0,
      double a1,
      double b1,
      double c1,
      double d1,
      double tx1,
      double ty1,
    ) =>
        (
          a0 * a1 + c0 * b1,
          b0 * a1 + d0 * b1,
          a0 * c1 + c0 * d1,
          b0 * c1 + d0 * d1,
          a0 * tx1 + c0 * ty1 + tx0,
          b0 * tx1 + d0 * ty1 + ty0,
        );

    ({double x, double y, double sx, double sy, double rot, double skew})
        decompose2D(
      double a,
      double b,
      double c,
      double d,
      double tx,
      double ty,
    ) {
      final double rot = math.atan2(b, a);
      final double denom = a * a + b * b;
      final double sx = math.sqrt(denom);
      final double sy = sx == 0.0 ? 0.0 : (a * d - c * b) / sx;
      final double skew = math.atan2(a * c + b * d, denom);
      return (x: tx, y: ty, sx: sx, sy: sy, rot: rot, skew: skew);
    }

    (double a, double b, double c, double d, double tx, double ty) compose2D({
      required double x,
      required double y,
      required double sx,
      required double sy,
      required double rot,
      double skew = 0.0,
    }) {
      final double cs = rot == 0.0 ? 1.0 : math.cos(rot);
      final double sn = rot == 0.0 ? 0.0 : math.sin(rot);
      final double a = cs * sx;
      final double b = sn * sx;
      double c = -sn * sy;
      double d = cs * sy;
      if (skew != 0.0) {
        c = a * skew + c;
        d = b * skew + d;
      }
      return (a, b, c, d, x, y);
    }

    final Float32List? liveStrengths = _liveConstraintStrengths;
    for (int lcIdx = 0; lcIdx < lcs.length; lcIdx++) {
      final LiveConstraintData lc = lcs[lcIdx];
      if (lc.compositionIndex != compIdx) continue;
      if (lc.kind == LiveConstraintKind.joystickHandle ||
          lc.kind == LiveConstraintKind.inverseLocal) {
        continue;
      }
      if (lc.ownerNodeIndex >= nodes.length ||
          lc.targetNodeIndex >= nodes.length) {
        continue;
      }
      final double liveStr = (liveStrengths != null &&
              lcIdx < liveStrengths.length)
          ? liveStrengths[lcIdx]
          : (lc.kind == LiveConstraintKind.distance ? lc.param1 : lc.param0);
      if (liveStr.abs() <= 1e-4) continue;
      done.fillRange(0, done.length, 0);
      _computeSkinNodeWorld(compIdx, lc.ownerNodeIndex, worlds, done);
      _computeSkinNodeWorld(compIdx, lc.targetNodeIndex, worlds, done);

      if (lc.kind == LiveConstraintKind.translation) {
        if ((lc.flags & 4) != 0 && _alignedNodePositions.isEmpty) continue;
        final double strength = liveStr;
        final double copyX = lc.param1;
        final double copyY = lc.param2;
        final bool useOffset = (lc.flags & 1) != 0;
        final bool destLocal = (lc.flags & 2) != 0;
        final bool srcLocal = (lc.flags & 8) != 0;
        final bool doesCopyX =
            (lc.flags & 16) == 0 && (copyX != 0.0 || lc.clampFlags != 0);
        final bool doesCopyY =
            (lc.flags & 32) == 0 && (copyY != 0.0 || lc.clampFlags != 0);
        final int oo = lc.ownerNodeIndex * 6;
        final double ax = worlds[oo + 4];
        final double ay = worlds[oo + 5];
        double sx, sy;
        if (srcLocal) {
          sx = states[lc.targetNodeIndex].posX;
          sy = states[lc.targetNodeIndex].posY;
        } else {
          sx = worlds[lc.targetNodeIndex * 6 + 4];
          sy = worlds[lc.targetNodeIndex * 6 + 5];
        }
        double bx, by;
        if (destLocal) {
          final double ox = states[lc.ownerNodeIndex].posX;
          final double oy = states[lc.ownerNodeIndex].posY;
          bx = doesCopyX ? (sx * copyX + (useOffset ? ox : 0.0)) : ox;
          by = doesCopyY ? (sy * copyY + (useOffset ? oy : 0.0)) : oy;
          final (pa, pb, pc, pd, ptx, pty) = parentWorldMat(lc.ownerNodeIndex);
          final double wx = pa * bx + pc * by + ptx;
          final double wy = pb * bx + pd * by + pty;
          bx = wx;
          by = wy;
        } else {
          bx = doesCopyX ? (sx * copyX + (useOffset ? ax : 0.0)) : ax;
          by = doesCopyY ? (sy * copyY + (useOffset ? ay : 0.0)) : ay;
        }
        if (lc.clampFlags != 0) {
          final bool minMaxLocal = (lc.clampFlags & 16) != 0;
          if (minMaxLocal) {
            (bx, by) = worldToParentLocal(lc.ownerNodeIndex, bx, by);
          }
          if ((lc.clampFlags & 2) != 0 && bx > lc.maxX) bx = lc.maxX;
          if ((lc.clampFlags & 1) != 0 && bx < lc.minX) bx = lc.minX;
          if ((lc.clampFlags & 8) != 0 && by > lc.maxY) by = lc.maxY;
          if ((lc.clampFlags & 4) != 0 && by < lc.minY) by = lc.minY;
          if (minMaxLocal) {
            final (pa, pb, pc, pd, ptx, pty) =
                parentWorldMat(lc.ownerNodeIndex);
            final double wx = pa * bx + pc * by + ptx;
            final double wy = pb * bx + pd * by + pty;
            bx = wx;
            by = wy;
          }
        }
        final double nx = ax + (bx - ax) * strength;
        final double ny = ay + (by - ay) * strength;
        final (double lx, double ly) =
            worldToParentLocal(lc.ownerNodeIndex, nx, ny);
        states[lc.ownerNodeIndex].posX = lx;
        states[lc.ownerNodeIndex].posY = ly;
      } else if (lc.kind == LiveConstraintKind.rotation) {
        if ((lc.flags & 4) != 0 && _alignedNodePositions.isEmpty) continue;
        final double strength = liveStr;
        final double copyFactor = lc.param1;
        final bool useOffset = (lc.flags & 1) != 0;
        final bool destLocal = (lc.flags & 2) != 0;
        final bool srcLocal = (lc.flags & 8) != 0;
        final bool doesCopy = (lc.flags & 16) == 0;
        final int oo = lc.ownerNodeIndex * 6;
        final double curWorld = math.atan2(worlds[oo + 1], worlds[oo]);
        final double srcAngle = srcLocal
            ? states[lc.targetNodeIndex].rotation
            : math.atan2(
                worlds[lc.targetNodeIndex * 6 + 1],
                worlds[lc.targetNodeIndex * 6],
              );
        double rotB;
        if (!doesCopy) {
          rotB = destLocal ? 0.0 : curWorld;
        } else {
          rotB = srcAngle * copyFactor;
          if (useOffset) {
            rotB += destLocal ? states[lc.ownerNodeIndex].rotation : curWorld;
          }
        }
        if (destLocal) {
          final (pa, pb, pc, pd, ptx, pty) = parentWorldMat(lc.ownerNodeIndex);
          final (ra, rb, rc, rd, rtx, rty) = compose2D(
            x: 0.0,
            y: 0.0,
            sx: 1.0,
            sy: 1.0,
            rot: rotB,
          );
          final (wa, wb, _, _, _, _) =
              mul2D(pa, pb, pc, pd, ptx, pty, ra, rb, rc, rd, rtx, rty);
          rotB = math.atan2(wb, wa);
        }
        if (lc.clampFlags != 0) {
          final bool minMaxLocal = (lc.clampFlags & 16) != 0;
          if (minMaxLocal) {
            final (pa, pb, pc, pd, ptx, pty) =
                parentWorldMat(lc.ownerNodeIndex);
            final invP = invert2D(pa, pb, pc, pd, ptx, pty);
            if (invP != null) {
              final (ra, rb, rc, rd, rtx, rty) = compose2D(
                x: 0.0,
                y: 0.0,
                sx: 1.0,
                sy: 1.0,
                rot: rotB,
              );
              final (la, lb, _, _, _, _) = mul2D(
                invP.$1,
                invP.$2,
                invP.$3,
                invP.$4,
                invP.$5,
                invP.$6,
                ra,
                rb,
                rc,
                rd,
                rtx,
                rty,
              );
              rotB = math.atan2(lb, la);
            }
          }
          if ((lc.clampFlags & 2) != 0 && rotB > lc.maxX) rotB = lc.maxX;
          if ((lc.clampFlags & 1) != 0 && rotB < lc.minX) rotB = lc.minX;
          if (minMaxLocal) {
            final (pa, pb, pc, pd, ptx, pty) =
                parentWorldMat(lc.ownerNodeIndex);
            final (ra, rb, rc, rd, rtx, rty) = compose2D(
              x: 0.0,
              y: 0.0,
              sx: 1.0,
              sy: 1.0,
              rot: rotB,
            );
            final (wa, wb, _, _, _, _) =
                mul2D(pa, pb, pc, pd, ptx, pty, ra, rb, rc, rd, rtx, rty);
            rotB = math.atan2(wb, wa);
          }
        }
        final double delta = wrapAngle(curWorld, rotB) * strength;
        states[lc.ownerNodeIndex].rotation =
            states[lc.ownerNodeIndex].rotation + delta;
      } else if (lc.kind == LiveConstraintKind.scale) {
        if ((lc.flags & 4) != 0 && _alignedNodePositions.isEmpty) continue;
        final double strength = liveStr;
        final double copyX = lc.param1;
        final double copyY = lc.param2;
        final bool useOffset = (lc.flags & 1) != 0;
        final bool destLocal = (lc.flags & 2) != 0;
        final bool srcLocal = (lc.flags & 8) != 0;
        final bool doesCopyX = (lc.flags & 16) == 0;
        final bool doesCopyY = (lc.flags & 32) == 0;
        final int oo = lc.ownerNodeIndex * 6;
        final int to = lc.targetNodeIndex * 6;
        final compA = decompose2D(
          worlds[oo],
          worlds[oo + 1],
          worlds[oo + 2],
          worlds[oo + 3],
          worlds[oo + 4],
          worlds[oo + 5],
        );
        final double srcSx;
        final double srcSy;
        if (srcLocal) {
          srcSx = states[lc.targetNodeIndex].scaleX;
          srcSy = states[lc.targetNodeIndex].scaleY;
        } else {
          final compT = decompose2D(
            worlds[to],
            worlds[to + 1],
            worlds[to + 2],
            worlds[to + 3],
            worlds[to + 4],
            worlds[to + 5],
          );
          srcSx = compT.sx;
          srcSy = compT.sy;
        }
        double sxB = doesCopyX
            ? (srcSx *
                copyX *
                (useOffset ? states[lc.ownerNodeIndex].scaleX : 1.0))
            : (destLocal ? 1.0 : compA.sx);
        double syB = doesCopyY
            ? (srcSy *
                copyY *
                (useOffset ? states[lc.ownerNodeIndex].scaleY : 1.0))
            : (destLocal ? 1.0 : compA.sy);
        if (destLocal) {
          final (pa, pb, pc, pd, ptx, pty) = parentWorldMat(lc.ownerNodeIndex);
          final (sa, sb, sc, sd, stx, sty) = compose2D(
            x: 0.0,
            y: 0.0,
            sx: sxB,
            sy: syB,
            rot: states[lc.ownerNodeIndex].rotation,
          );
          final (wa, wb, wc, wd, wtx, wty) =
              mul2D(pa, pb, pc, pd, ptx, pty, sa, sb, sc, sd, stx, sty);
          final compW = decompose2D(wa, wb, wc, wd, wtx, wty);
          sxB = compW.sx;
          syB = compW.sy;
        }
        if (lc.clampFlags != 0) {
          final bool minMaxLocal = (lc.clampFlags & 16) != 0;
          if (minMaxLocal) {
            final (pa, pb, pc, pd, ptx, pty) =
                parentWorldMat(lc.ownerNodeIndex);
            final invP = invert2D(pa, pb, pc, pd, ptx, pty);
            if (invP != null) {
              final (sa, sb, sc, sd, stx, sty) = compose2D(
                x: compA.x,
                y: compA.y,
                sx: sxB,
                sy: syB,
                rot: compA.rot,
                skew: compA.skew,
              );
              final (la, lb, lcM, ld, ltx, lty) = mul2D(
                invP.$1,
                invP.$2,
                invP.$3,
                invP.$4,
                invP.$5,
                invP.$6,
                sa,
                sb,
                sc,
                sd,
                stx,
                sty,
              );
              final compL = decompose2D(la, lb, lcM, ld, ltx, lty);
              sxB = compL.sx;
              syB = compL.sy;
            }
          }
          if ((lc.clampFlags & 2) != 0 && sxB > lc.maxX) sxB = lc.maxX;
          if ((lc.clampFlags & 1) != 0 && sxB < lc.minX) sxB = lc.minX;
          if ((lc.clampFlags & 8) != 0 && syB > lc.maxY) syB = lc.maxY;
          if ((lc.clampFlags & 4) != 0 && syB < lc.minY) syB = lc.minY;
          if (minMaxLocal) {
            final (pa, pb, pc, pd, ptx, pty) =
                parentWorldMat(lc.ownerNodeIndex);
            final (sa, sb, sc, sd, stx, sty) = compose2D(
              x: 0.0,
              y: 0.0,
              sx: sxB,
              sy: syB,
              rot: 0.0,
            );
            final (wa, wb, wc, wd, wtx, wty) =
                mul2D(pa, pb, pc, pd, ptx, pty, sa, sb, sc, sd, stx, sty);
            final compW = decompose2D(wa, wb, wc, wd, wtx, wty);
            sxB = compW.sx;
            syB = compW.sy;
          }
        }
        final double resSxW = compA.sx + (sxB - compA.sx) * strength;
        final double resSyW = compA.sy + (syB - compA.sy) * strength;
        final (pa, pb, pc, pd, ptx, pty) = parentWorldMat(lc.ownerNodeIndex);
        final invP = invert2D(pa, pb, pc, pd, ptx, pty);
        if (invP != null) {
          final (wa, wb, wc, wd, wtx, wty) = compose2D(
            x: compA.x,
            y: compA.y,
            sx: resSxW,
            sy: resSyW,
            rot: compA.rot,
            skew: compA.skew,
          );
          final (la, lb, lcM, ld, ltx, lty) = mul2D(
            invP.$1,
            invP.$2,
            invP.$3,
            invP.$4,
            invP.$5,
            invP.$6,
            wa,
            wb,
            wc,
            wd,
            wtx,
            wty,
          );
          final compL = decompose2D(la, lb, lcM, ld, ltx, lty);
          states[lc.ownerNodeIndex].scaleX = compL.sx;
          states[lc.ownerNodeIndex].scaleY = compL.sy;
        } else {
          states[lc.ownerNodeIndex].scaleX = resSxW;
          states[lc.ownerNodeIndex].scaleY = resSyW;
        }
      } else if (lc.kind == LiveConstraintKind.transform) {
        if ((lc.flags & 4) != 0 && _alignedNodePositions.isEmpty) continue;
        final double strength = liveStr;
        final bool destLocal = (lc.flags & 2) != 0;
        final bool srcLocal = (lc.flags & 8) != 0;
        final double originX = lc.param1;
        final double originY = lc.param2;
        final int oo = lc.ownerNodeIndex * 6;
        final int to = lc.targetNodeIndex * 6;
        double ba = worlds[to];
        double bb = worlds[to + 1];
        double bc = worlds[to + 2];
        double bd = worlds[to + 3];
        double btx = worlds[to + 4];
        double bty = worlds[to + 5];
        if (originX != 0.0 || originY != 0.0) {
          btx += ba * originX + bc * originY;
          bty += bb * originX + bd * originY;
        }
        if (srcLocal) {
          final (tpa, tpb, tpc, tpd, tptx, tpty) =
              parentWorldMat(lc.targetNodeIndex);
          final invTp = invert2D(tpa, tpb, tpc, tpd, tptx, tpty);
          if (invTp != null) {
            (ba, bb, bc, bd, btx, bty) = mul2D(
              invTp.$1,
              invTp.$2,
              invTp.$3,
              invTp.$4,
              invTp.$5,
              invTp.$6,
              ba,
              bb,
              bc,
              bd,
              btx,
              bty,
            );
          }
        }
        final (opa, opb, opc, opd, optx, opty) =
            parentWorldMat(lc.ownerNodeIndex);
        if (destLocal) {
          (ba, bb, bc, bd, btx, bty) = mul2D(
            opa,
            opb,
            opc,
            opd,
            optx,
            opty,
            ba,
            bb,
            bc,
            bd,
            btx,
            bty,
          );
        }
        final compA = decompose2D(
          worlds[oo],
          worlds[oo + 1],
          worlds[oo + 2],
          worlds[oo + 3],
          worlds[oo + 4],
          worlds[oo + 5],
        );
        final compB = decompose2D(ba, bb, bc, bd, btx, bty);
        final double ti = 1.0 - strength;
        final double rx = compA.x * ti + compB.x * strength;
        final double ry = compA.y * ti + compB.y * strength;
        final double rsx = compA.sx * ti + compB.sx * strength;
        final double rsy = compA.sy * ti + compB.sy * strength;
        final double rrot =
            compA.rot + wrapAngle(compA.rot, compB.rot) * strength;
        final double rskew = compA.skew * ti + compB.skew * strength;
        final (wa, wb, wc, wd, wtx, wty) = compose2D(
          x: rx,
          y: ry,
          sx: rsx,
          sy: rsy,
          rot: rrot,
          skew: rskew,
        );
        final invOp = invert2D(opa, opb, opc, opd, optx, opty);
        final EvaluatedNodeState st = states[lc.ownerNodeIndex];
        if (invOp != null) {
          final (la, lb, lcM, ld, ltx, lty) = mul2D(
            invOp.$1,
            invOp.$2,
            invOp.$3,
            invOp.$4,
            invOp.$5,
            invOp.$6,
            wa,
            wb,
            wc,
            wd,
            wtx,
            wty,
          );
          final compL = decompose2D(la, lb, lcM, ld, ltx, lty);
          st
            ..posX = compL.x
            ..posY = compL.y
            ..scaleX = compL.sx
            ..scaleY = compL.sy
            ..rotation = compL.rot
            ..skew = compL.skew;
        } else {
          st
            ..posX = rx
            ..posY = ry
            ..scaleX = rsx
            ..scaleY = rsy
            ..rotation = rrot
            ..skew = rskew;
        }
      } else if (lc.kind == LiveConstraintKind.distance) {
        if ((lc.flags & 4) != 0 && _alignedNodePositions.isEmpty) continue;
        final double desiredD = lc.param0;
        final double strength = liveStr;
        final int mode = lc.flags & 3;
        final bool destLocal = (lc.flags & 8) != 0;
        final bool srcLocal = (lc.flags & 16) != 0;
        final int oo = lc.ownerNodeIndex * 6;
        final int to = lc.targetNodeIndex * 6;
        final double ox =
            destLocal ? states[lc.ownerNodeIndex].posX : worlds[oo + 4];
        final double oy =
            destLocal ? states[lc.ownerNodeIndex].posY : worlds[oo + 5];
        final double tx =
            srcLocal ? states[lc.targetNodeIndex].posX : worlds[to + 4];
        final double ty =
            srcLocal ? states[lc.targetNodeIndex].posY : worlds[to + 5];
        final double dx = ox - tx, dy = oy - ty;
        final double curD = math.sqrt(dx * dx + dy * dy);
        double nextD = curD;
        if (mode == 0 && curD > desiredD) nextD = desiredD; // limit
        if (mode == 1 && curD < desiredD) nextD = desiredD; // min
        if (mode == 2) nextD = desiredD; // exact
        if ((nextD - curD).abs() > 1e-4) {
          final double ux = curD > 1e-5 ? dx / curD : 1.0;
          final double uy = curD > 1e-5 ? dy / curD : 0.0;
          final double nx = ox + ((tx + ux * nextD) - ox) * strength;
          final double ny = oy + ((ty + uy * nextD) - oy) * strength;
          if (destLocal) {
            states[lc.ownerNodeIndex].posX = nx;
            states[lc.ownerNodeIndex].posY = ny;
          } else {
            final (double lx, double ly) =
                worldToParentLocal(lc.ownerNodeIndex, nx, ny);
            states[lc.ownerNodeIndex].posX = lx;
            states[lc.ownerNodeIndex].posY = ly;
          }
        }
      } else if (lc.kind == LiveConstraintKind.ik) {
        final double strength = liveStr;
        final bool invert = (lc.flags & 1) != 0;
        final int to = lc.targetNodeIndex * 6;
        final double twx = worlds[to + 4], twy = worlds[to + 5];
        final int parentBoneCount = lc.param1.round();

        if (parentBoneCount >= 2) {
          // Multi-bone (> 2) chain CCD solver: walk ancestors from tip bone.
          final List<int> revChain = <int>[lc.ownerNodeIndex];
          int cur = nodes[lc.ownerNodeIndex].parentIndex;
          for (int step = 0;
              step < parentBoneCount && cur >= 0 && cur < nodes.length;
              step++) {
            revChain.add(cur);
            cur = nodes[cur].parentIndex;
          }
          final List<int> chain = revChain.reversed.toList(growable: false);
          if (chain.length > 2) {
            final int tipNode = chain.last;
            final double tipLen = states[tipNode].boneLength;
            final Float64List origRots = Float64List(chain.length);
            for (int i = 0; i < chain.length; i++) {
              origRots[i] = states[chain[i]].rotation;
            }
            // Break exact 180-degree collinear singularities using `invert`.
            recompute(tipNode);
            final int ro = chain.first * 6;
            final int tipO = tipNode * 6;
            final double rwx = worlds[ro + 4], rwy = worlds[ro + 5];
            final double initEx = worlds[tipO] * tipLen + worlds[tipO + 4];
            final double initEy = worlds[tipO + 1] * tipLen + worlds[tipO + 5];
            final double cross =
                (initEx - rwx) * (twy - rwy) - (initEy - rwy) * (twx - rwx);
            if (cross.abs() < 1e-3) {
              final double nudge = invert ? -0.15 : 0.15;
              for (int i = 1; i < chain.length; i++) {
                states[chain[i]].rotation += nudge;
              }
            }
            const int maxIters = 12;
            for (int iter = 0; iter < maxIters; iter++) {
              recompute(tipNode);
              final double ex0 = worlds[tipO] * tipLen + worlds[tipO + 4];
              final double ey0 = worlds[tipO + 1] * tipLen + worlds[tipO + 5];
              final double errSq =
                  (twx - ex0) * (twx - ex0) + (twy - ey0) * (twy - ey0);
              if (errSq < 1e-6) break;
              for (int bi = chain.length - 1; bi >= 0; bi--) {
                recompute(tipNode);
                final int bNode = chain[bi];
                final int bo = bNode * 6;
                final double jx = worlds[bo + 4], jy = worlds[bo + 5];
                final double ex = worlds[tipO] * tipLen + worlds[tipO + 4];
                final double ey = worlds[tipO + 1] * tipLen + worlds[tipO + 5];
                final double edx = ex - jx, edy = ey - jy;
                final double tdx = twx - jx, tdy = twy - jy;
                if (edx * edx + edy * edy < 1e-8 ||
                    tdx * tdx + tdy * tdy < 1e-8) {
                  continue;
                }
                final double angEnd = math.atan2(edy, edx);
                final double angTgt = math.atan2(tdy, tdx);
                double delta = wrapAngle(angEnd, angTgt);
                final double det = worlds[bo] * worlds[bo + 3] -
                    worlds[bo + 1] * worlds[bo + 2];
                if (det < 0.0) delta = -delta;
                states[bNode].rotation += delta;
              }
            }
            if ((strength - 1.0).abs() > 1e-4) {
              for (int i = 0; i < chain.length; i++) {
                final double solved = states[chain[i]].rotation;
                states[chain[i]].rotation =
                    origRots[i] + wrapAngle(origRots[i], solved) * strength;
              }
            }
            continue;
          }
        }

        if (lc.secondaryNodeIndex != kNoResourceId &&
            lc.secondaryNodeIndex < nodes.length) {
          // 2-bone analytic IK (`secondaryNodeIndex` -> `ownerNodeIndex`)
          final int b1 = lc.secondaryNodeIndex;
          final int b2 = lc.ownerNodeIndex;
          _computeSkinNodeWorld(compIdx, b1, worlds, done);
          final (double pAx, double pAy) =
              worldToParentLocal(b1, worlds[b1 * 6 + 4], worlds[b1 * 6 + 5]);
          final (double pCx, double pCy) =
              worldToParentLocal(b1, worlds[b2 * 6 + 4], worlds[b2 * 6 + 5]);
          final double b2Len = states[b2].boneLength;
          final int b2o = b2 * 6;
          final double tipWx = worlds[b2o] * b2Len + worlds[b2o + 4];
          final double tipWy = worlds[b2o + 1] * b2Len + worlds[b2o + 5];
          final (double pBx, double pBy) = worldToParentLocal(b1, tipWx, tipWy);
          final (double pBTx, double pBTy) = worldToParentLocal(b1, twx, twy);

          final double b1Len =
              math.sqrt((pCx - pAx) * (pCx - pAx) + (pCy - pAy) * (pCy - pAy));
          final double b2Eff =
              math.sqrt((pBx - pCx) * (pBx - pCx) + (pBy - pCy) * (pBy - pCy));
          final double d = math.sqrt(
            (pBTx - pAx) * (pBTx - pAx) + (pBTy - pAy) * (pBTy - pAy),
          );
          if (b1Len > 1e-4 && b2Eff > 1e-4 && d > 1e-4) {
            final double targetAngle = math.atan2(pBTy - pAy, pBTx - pAx);
            double cosA =
                (b1Len * b1Len + d * d - b2Eff * b2Eff) / (2.0 * b1Len * d);
            cosA = cosA.clamp(-1.0, 1.0);
            final double angleA = math.acos(cosA);
            final double r1 =
                invert ? (targetAngle - angleA) : (targetAngle + angleA);
            final double cur1 = states[b1].rotation;
            states[b1].rotation = cur1 + wrapAngle(cur1, r1) * strength;
            recompute(b2);
            final (double t2x, double t2y) = worldToParentLocal(b2, twx, twy);
            final double r2 = math.atan2(
              t2y - states[b2].posY,
              t2x - states[b2].posX,
            );
            final double cur2 = states[b2].rotation;
            states[b2].rotation = cur2 + wrapAngle(cur2, r2) * strength;
          }
        } else {
          // 1-bone IK aim (`ownerNodeIndex` points at `targetNodeIndex`)
          final int b1 = lc.ownerNodeIndex;
          final (double tx, double ty) = worldToParentLocal(b1, twx, twy);
          final double dx = tx - states[b1].posX;
          final double dy = ty - states[b1].posY;
          if (dx * dx + dy * dy > 1e-6) {
            final double targetRot = math.atan2(dy, dx);
            final double curRot = states[b1].rotation;
            states[b1].rotation =
                curRot + wrapAngle(curRot, targetRot) * strength;
          }
        }
      }
    }
  }

  // Zero-allocation runtime 2D affine Linear Blend Skinning (LBS) scratch
  // buffers, lazily allocated once only when `animation.data.skins.isNotEmpty`.
  List<Float32List>? _skinOutCoords;
  List<Float64List?>? _skinWorldMatsByComp;
  List<Uint8List?>? _skinWorldDoneByComp;
  Float64List? _skinBoneMatScratch;

  void _initSkinScratch() {
    final List<GeometrySkinData> skins = animation.data.skins;
    _skinOutCoords = List<Float32List>.generate(
      skins.length,
      (int i) => Float32List(skins[i].baseCoords.length),
      growable: false,
    );
    final int numComps = animation.data.compositions.length;
    final List<bool> compHasSkin = List<bool>.filled(numComps, false);
    int maxTendons = 1;
    for (final GeometrySkinData s in skins) {
      if (s.compositionIndex < numComps) {
        compHasSkin[s.compositionIndex] = true;
      }
      if (s.tendonBoneNodeIndices.length > maxTendons) {
        maxTendons = s.tendonBoneNodeIndices.length;
      }
    }
    for (final FollowPathConstraintData fp in animation.data.followPaths) {
      if (fp.compositionIndex < numComps) {
        compHasSkin[fp.compositionIndex] = true;
      }
    }
    for (final LiveConstraintData lc in animation.data.liveConstraints) {
      if (lc.compositionIndex < numComps) {
        compHasSkin[lc.compositionIndex] = true;
      }
    }
    _skinWorldMatsByComp = List<Float64List?>.generate(
      numComps,
      (int ci) => compHasSkin[ci]
          ? Float64List(animation.data.compositions[ci].nodes.length * 6)
          : null,
      growable: false,
    );
    _skinWorldDoneByComp = List<Uint8List?>.generate(
      numComps,
      (int ci) => compHasSkin[ci]
          ? Uint8List(animation.data.compositions[ci].nodes.length)
          : null,
      growable: false,
    );
    _skinBoneMatScratch = Float64List(maxTendons * 6);
  }

  void _computeSkinNodeWorld(
    int compIdx,
    int nodeIdx,
    Float64List worlds,
    Uint8List done,
  ) {
    if (done[nodeIdx] != 0) return;
    done[nodeIdx] = 1;
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    final EvaluatedNodeState st = nodeStatesByComp[compIdx][nodeIdx];

    double la, lb, lc, ld, ltx, lty;
    final Float32List? am = st.affineMatrix;
    if (am != null && am.length == 6) {
      la = am[0];
      lb = am[1];
      lc = am[2];
      ld = am[3];
      ltx = am[4];
      lty = am[5];
    } else {
      final double rot = st.rotation;
      final double c = rot == 0.0 ? 1.0 : math.cos(rot);
      final double s = rot == 0.0 ? 0.0 : math.sin(rot);
      la = c;
      lb = s;
      lc = -s;
      ld = c;
      if (st.skew != 0.0) {
        final double ang = st.skewAxis;
        final double ca = math.cos(ang);
        final double sa = math.sin(ang);
        final double t = math.tan(st.skew);
        final double m00 = ca * ca - ca * sa * t + sa * sa;
        final double m10 = sa * ca - sa * sa * t - ca * sa;
        final double m01 = -ca * sa + ca * ca * t + sa * ca;
        final double m11 = -sa * sa + sa * ca * t + ca * ca;
        final double na = la * m00 + lc * m10;
        final double nb = lb * m00 + ld * m10;
        final double nc = la * m01 + lc * m11;
        final double nd = lb * m01 + ld * m11;
        la = na;
        lb = nb;
        lc = nc;
        ld = nd;
      }
      la *= st.scaleX;
      lb *= st.scaleX;
      lc *= st.scaleY;
      ld *= st.scaleY;
      ltx = st.posX - (la * st.anchorX + lc * st.anchorY);
      lty = st.posY - (lb * st.anchorX + ld * st.anchorY);
    }

    final int pIdx = node.parentIndex;
    final int off = nodeIdx * 6;
    if (pIdx >= 0 && pIdx < done.length) {
      _computeSkinNodeWorld(compIdx, pIdx, worlds, done);
      final int po = pIdx * 6;
      final double pa = worlds[po];
      final double pb = worlds[po + 1];
      final double pc = worlds[po + 2];
      final double pd = worlds[po + 3];
      final double ptx = worlds[po + 4];
      final double pty = worlds[po + 5];
      worlds[off] = pa * la + pc * lb;
      worlds[off + 1] = pb * la + pd * lb;
      worlds[off + 2] = pa * lc + pc * ld;
      worlds[off + 3] = pb * lc + pd * ld;
      worlds[off + 4] = pa * ltx + pc * lty + ptx;
      worlds[off + 5] = pb * ltx + pd * lty + pty;
    } else {
      worlds[off] = la;
      worlds[off + 1] = lb;
      worlds[off + 2] = lc;
      worlds[off + 3] = ld;
      worlds[off + 4] = ltx;
      worlds[off + 5] = lty;
    }
  }

  void _evaluateSkins({int? compFilter}) {
    final List<GeometrySkinData> skins = animation.data.skins;
    if (skins.isEmpty) return;
    if (_skinOutCoords == null) {
      _initSkinScratch();
    }
    final List<Float32List> outBufs = _skinOutCoords!;
    final List<Float64List?> worldsByComp = _skinWorldMatsByComp!;
    final List<Uint8List?> doneByComp = _skinWorldDoneByComp!;
    final Float64List boneMats = _skinBoneMatScratch!;

    for (int ci = 0; ci < doneByComp.length; ci++) {
      if (compFilter != null && ci != compFilter) continue;
      doneByComp[ci]?.fillRange(0, doneByComp[ci]!.length, 0);
    }

    for (int si = 0; si < skins.length; si++) {
      final GeometrySkinData skin = skins[si];
      final int ci = skin.compositionIndex;
      if (compFilter != null && ci != compFilter) continue;
      if (ci < 0 || ci >= worldsByComp.length) continue;
      final Float64List? worlds = worldsByComp[ci];
      final Uint8List? done = doneByComp[ci];
      if (worlds == null || done == null) continue;
      if (skin.geometryId >= geometryCoordOverrides.length) continue;

      // Invert owning shape's world matrix to map skinned world coords into
      // shape-local coordinate space.
      double isa = 1.0, isb = 0.0, isc = 0.0, isd = 1.0, istx = 0.0, isty = 0.0;
      final int shapeNid = skin.shapeNodeIndex;
      if (shapeNid >= 0 && shapeNid < done.length) {
        _computeSkinNodeWorld(ci, shapeNid, worlds, done);
        final int so = shapeNid * 6;
        final double sa = worlds[so];
        final double sb = worlds[so + 1];
        final double sc = worlds[so + 2];
        final double sd = worlds[so + 3];
        final double stx = worlds[so + 4];
        final double sty = worlds[so + 5];
        final double det = sa * sd - sb * sc;
        if (det.abs() > 1e-12) {
          final double invDet = 1.0 / det;
          isa = sd * invDet;
          isb = -sb * invDet;
          isc = -sc * invDet;
          isd = sa * invDet;
          istx = -(isa * stx + isc * sty);
          isty = -(isb * stx + isd * sty);
        }
      }

      // Compute `boneMat[t] = world[bone_t] * invBind_t * skinMat`
      final Uint16List tendonBones = skin.tendonBoneNodeIndices;
      final Float32List invBinds = skin.tendonInvBindMatrices;
      final int tendonCount = tendonBones.length;
      for (int t = 0; t < tendonCount; t++) {
        final int bNode = tendonBones[t];
        final int bo = t * 6;
        final double ba = invBinds[bo];
        final double bb = invBinds[bo + 1];
        final double bc = invBinds[bo + 2];
        final double bd = invBinds[bo + 3];
        final double btx = invBinds[bo + 4];
        final double bty = invBinds[bo + 5];
        if (bNode != kNoResourceId && bNode < done.length) {
          _computeSkinNodeWorld(ci, bNode, worlds, done);
          final int wo = bNode * 6;
          final double wa = worlds[wo];
          final double wb = worlds[wo + 1];
          final double wc = worlds[wo + 2];
          final double wd = worlds[wo + 3];
          final double wtx = worlds[wo + 4];
          final double wty = worlds[wo + 5];
          boneMats[bo] = wa * ba + wc * bb;
          boneMats[bo + 1] = wb * ba + wd * bb;
          boneMats[bo + 2] = wa * bc + wc * bd;
          boneMats[bo + 3] = wb * bc + wd * bd;
          boneMats[bo + 4] = wa * btx + wc * bty + wtx;
          boneMats[bo + 5] = wb * btx + wd * bty + wty;
        } else {
          boneMats[bo] = ba;
          boneMats[bo + 1] = bb;
          boneMats[bo + 2] = bc;
          boneMats[bo + 3] = bd;
          boneMats[bo + 4] = btx;
          boneMats[bo + 5] = bty;
        }
      }

      // Apply 4-bone affine LBS per point into pre-allocated output buffer
      final Float32List baseCoords = skin.baseCoords;
      final Uint32List packedIdxs = skin.packedBoneIndices;
      final Uint32List packedVals = skin.packedWeights;
      final Float32List out = outBufs[si];
      final int pointCount = packedIdxs.length;
      const double inv255 = 1.0 / 255.0;
      for (int p = 0; p < pointCount; p++) {
        final int p2 = p * 2;
        final double x = baseCoords[p2];
        final double y = baseCoords[p2 + 1];
        final int pIdxs = packedIdxs[p];
        final int pVals = packedVals[p];
        double xx = 0.0, xy = 0.0, yx = 0.0, yy = 0.0, tx = 0.0, ty = 0.0;
        double wSum = 0.0;
        for (int k = 0; k < 4; k++) {
          final int shift = k * 8;
          final int wByte = (pVals >>> shift) & 0xFF;
          if (wByte == 0) continue;
          final int bIdx = (pIdxs >>> shift) & 0xFF;
          if (bIdx >= tendonCount) continue;
          final double w = wByte * inv255;
          final int bo = bIdx * 6;
          xx += boneMats[bo] * w;
          xy += boneMats[bo + 1] * w;
          yx += boneMats[bo + 2] * w;
          yy += boneMats[bo + 3] * w;
          tx += boneMats[bo + 4] * w;
          ty += boneMats[bo + 5] * w;
          wSum += w;
        }
        if (wSum < 1e-4) {
          out[p2] = x;
          out[p2 + 1] = y;
        } else {
          final double wx = xx * x + yx * y + tx;
          final double wy = xy * x + yy * y + ty;
          out[p2] = isa * wx + isc * wy + istx;
          out[p2 + 1] = isb * wx + isd * wy + isty;
        }
      }
      geometryCoordOverrides[skin.geometryId] = out;
    }
  }

  /// Evaluates live runtime [FollowPathConstraintData] bindings for [compIdx]
  /// after `_evaluateSkins()` so constrained nodes track runtime-skinned paths.
  void _evaluateFollowPaths(int compIdx) {
    final List<FollowPathConstraintData> fps = animation.data.followPaths;
    if (fps.isEmpty) return;
    if (_skinWorldMatsByComp == null) {
      _initSkinScratch();
    }
    if (compIdx < 0 || compIdx >= _skinWorldMatsByComp!.length) return;
    final Float64List? worlds = _skinWorldMatsByComp![compIdx];
    final Uint8List? done = _skinWorldDoneByComp![compIdx];
    if (worlds == null || done == null) return;
    final List<NodeData> nodes = animation.data.compositions[compIdx].nodes;
    final List<EvaluatedNodeState> states = nodeStatesByComp[compIdx];

    // If this composition had no skins evaluated on this frame, ensure world
    // cache is clean before querying path/parent transforms.
    if (animation.data.skins.isEmpty) {
      done.fillRange(0, done.length, 0);
    }

    for (int fi = 0; fi < fps.length; fi++) {
      final FollowPathConstraintData fp = fps[fi];
      if (fp.compositionIndex != compIdx) continue;
      if (fp.strength.abs() <= 1e-4) continue;
      if (fp.ownerNodeIndex >= nodes.length ||
          fp.pathGeometryId >= animation.data.geometries.length) {
        continue;
      }
      final GeometryData geom = animation.data.geometries[fp.pathGeometryId];
      final Uint8List? verbs = geom.verbs;
      final Float32List? coords =
          geometryCoordOverrides[fp.pathGeometryId] ?? geom.coordinates;
      if (verbs == null || coords == null || verbs.isEmpty) continue;

      double sa = 1.0, sb = 0.0, sc = 0.0, sd = 1.0, stx = 0.0, sty = 0.0;
      if (fp.pathShapeNodeIndex >= 0 && fp.pathShapeNodeIndex < done.length) {
        _computeSkinNodeWorld(compIdx, fp.pathShapeNodeIndex, worlds, done);
        final int so = fp.pathShapeNodeIndex * 6;
        sa = worlds[so];
        sb = worlds[so + 1];
        sc = worlds[so + 2];
        sd = worlds[so + 3];
        stx = worlds[so + 4];
        sty = worlds[so + 5];
      }

      // Flatten deformed path into world-space polyline with cumulative lengths.
      final List<double> ptX = <double>[];
      final List<double> ptY = <double>[];
      final List<double> cumLen = <double>[];
      double totalLen = 0.0;
      double cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0;
      void addWorldPt(double wx, double wy) {
        if (ptX.isNotEmpty) {
          final double dx = wx - ptX.last;
          final double dy = wy - ptY.last;
          final double d = math.sqrt(dx * dx + dy * dy);
          if (d <= 1e-7) return;
          totalLen += d;
        }
        ptX.add(wx);
        ptY.add(wy);
        cumLen.add(totalLen);
      }

      int ci = 0;
      for (int vi = 0; vi < verbs.length; vi++) {
        switch (verbs[vi]) {
          case PathVerb.moveTo:
            if (ci + 2 <= coords.length) {
              final double lx = coords[ci], ly = coords[ci + 1];
              cx = sx = sa * lx + sc * ly + stx;
              cy = sy = sb * lx + sd * ly + sty;
              addWorldPt(cx, cy);
            }
            ci += 2;
          case PathVerb.lineTo:
            if (ci + 2 <= coords.length) {
              final double lx = coords[ci], ly = coords[ci + 1];
              cx = sa * lx + sc * ly + stx;
              cy = sb * lx + sd * ly + sty;
              addWorldPt(cx, cy);
            }
            ci += 2;
          case PathVerb.quadTo:
            if (ci + 4 <= coords.length) {
              final double qx = sa * coords[ci] + sc * coords[ci + 1] + stx;
              final double qy = sb * coords[ci] + sd * coords[ci + 1] + sty;
              final double x2 = sa * coords[ci + 2] + sc * coords[ci + 3] + stx;
              final double y2 = sb * coords[ci + 2] + sd * coords[ci + 3] + sty;
              const int segs = 12;
              for (int s = 1; s <= segs; s++) {
                final double t = s / segs;
                final double mt = 1.0 - t;
                addWorldPt(
                  mt * mt * cx + 2.0 * mt * t * qx + t * t * x2,
                  mt * mt * cy + 2.0 * mt * t * qy + t * t * y2,
                );
              }
              cx = x2;
              cy = y2;
            }
            ci += 4;
          case PathVerb.cubicTo:
            if (ci + 6 <= coords.length) {
              final double x1 = sa * coords[ci] + sc * coords[ci + 1] + stx;
              final double y1 = sb * coords[ci] + sd * coords[ci + 1] + sty;
              final double x2 = sa * coords[ci + 2] + sc * coords[ci + 3] + stx;
              final double y2 = sb * coords[ci + 2] + sd * coords[ci + 3] + sty;
              final double x3 = sa * coords[ci + 4] + sc * coords[ci + 5] + stx;
              final double y3 = sb * coords[ci + 4] + sd * coords[ci + 5] + sty;
              const int segs = 16;
              for (int s = 1; s <= segs; s++) {
                final double t = s / segs;
                final double mt = 1.0 - t;
                addWorldPt(
                  mt * mt * mt * cx +
                      3.0 * mt * mt * t * x1 +
                      3.0 * mt * t * t * x2 +
                      t * t * t * x3,
                  mt * mt * mt * cy +
                      3.0 * mt * mt * t * y1 +
                      3.0 * mt * t * t * y2 +
                      t * t * t * y3,
                );
              }
              cx = x3;
              cy = y3;
            }
            ci += 6;
          case PathVerb.close:
            addWorldPt(sx, sy);
            cx = sx;
            cy = sy;
        }
      }
      if (ptX.length < 2) continue;

      final NodeData ownerNode = nodes[fp.ownerNodeIndex];
      final EvaluatedNodeState ownerSt = states[fp.ownerNodeIndex];
      final double rawDist = ownerSt.motionPathProgress >= 0.0
          ? ownerSt.motionPathProgress
          : fp.defaultDistance;
      final double frac = rawDist == 1.0
          ? 1.0
          : (rawDist < 0.0 || rawDist > 1.0)
              ? ((rawDist % 1.0) + 1.0) % 1.0
              : rawDist;
      final double targetDist = frac * totalLen;
      int seg = 0;
      while (seg + 1 < ptX.length - 1 && cumLen[seg + 1] < targetDist) {
        seg++;
      }
      final double segLen = cumLen[seg + 1] - cumLen[seg];
      final double u = segLen > 1e-6
          ? ((targetDist - cumLen[seg]) / segLen).clamp(0.0, 1.0)
          : 0.0;
      final double wx = ptX[seg] + (ptX[seg + 1] - ptX[seg]) * u;
      final double wy = ptY[seg] + (ptY[seg + 1] - ptY[seg]) * u;
      final double tanX = ptX[seg + 1] - ptX[seg];
      final double tanY = ptY[seg + 1] - ptY[seg];

      // Compute parent world matrix and its inverse.
      double pa = 1.0, pb = 0.0, pc = 0.0, pd = 1.0, ptx = 0.0, pty = 0.0;
      final int pIdx = ownerNode.parentIndex;
      if (pIdx >= 0 && pIdx < done.length) {
        _computeSkinNodeWorld(compIdx, pIdx, worlds, done);
        final int po = pIdx * 6;
        pa = worlds[po];
        pb = worlds[po + 1];
        pc = worlds[po + 2];
        pd = worlds[po + 3];
        ptx = worlds[po + 4];
        pty = worlds[po + 5];
      }
      // Compute owner's current world matrix from parentWorld * ownerLocal.
      final double baseRot = ownerSt.rotation;
      final double cr0 = baseRot == 0.0 ? 1.0 : math.cos(baseRot);
      final double sr0 = baseRot == 0.0 ? 0.0 : math.sin(baseRot);
      final double la0 = cr0 * ownerSt.scaleX;
      final double lb0 = sr0 * ownerSt.scaleX;
      final double lc0 = -sr0 * ownerSt.scaleY;
      final double ld0 = cr0 * ownerSt.scaleY;
      final double ltx0 =
          ownerSt.posX - (la0 * ownerSt.anchorX + lc0 * ownerSt.anchorY);
      final double lty0 =
          ownerSt.posY - (lb0 * ownerSt.anchorX + ld0 * ownerSt.anchorY);
      final double owa = pa * la0 + pc * lb0;
      final double owb = pb * la0 + pd * lb0;
      final double owc = pa * lc0 + pc * ld0;
      final double owd = pb * lc0 + pd * ld0;
      final double owtx = pa * ltx0 + pc * lty0 + ptx;
      final double owty = pb * ltx0 + pd * lty0 + pty;

      final double dstX = fp.offset ? wx + ownerNode.transform.posX : wx;
      final double dstY = fp.offset ? wy + ownerNode.transform.posY : wy;
      final double strength = fp.strength;
      final double outX = owtx + (dstX - owtx) * strength;
      final double outY = owty + (dstY - owty) * strength;

      double nwa = owa, nwb = owb, nwc = owc, nwd = owd;
      if (fp.orient && (tanX * tanX + tanY * tanY) > 1e-8) {
        final double wRot0 = math.atan2(owb, owa);
        final double denom = owa * owa + owb * owb;
        final double wSx = math.sqrt(denom);
        final double wSy = wSx == 0.0 ? 0.0 : (owa * owd - owc * owb) / wSx;
        final double wSkew = math.atan2(owa * owc + owb * owd, denom);
        final double targetRot = math.atan2(tanY, tanX);
        const double pi2 = math.pi * 2.0;
        double diff = (targetRot % pi2) - (wRot0 % pi2);
        if (diff > math.pi) diff -= pi2;
        if (diff < -math.pi) diff += pi2;
        final double rot = wRot0 + diff * strength;
        final double cr = math.cos(rot);
        final double sr = math.sin(rot);
        nwa = cr * wSx;
        nwb = sr * wSx;
        nwc = -sr * wSy + (wSkew != 0.0 ? nwa * wSkew : 0.0);
        nwd = cr * wSy + (wSkew != 0.0 ? nwb * wSkew : 0.0);
      }

      // Convert target world matrix back into parent-local transform.
      double ipa = 1.0, ipb = 0.0, ipc = 0.0, ipd = 1.0, iptx = 0.0, ipty = 0.0;
      final double pDet = pa * pd - pb * pc;
      if (pDet.abs() > 1e-12) {
        final double invDet = 1.0 / pDet;
        ipa = pd * invDet;
        ipb = -pb * invDet;
        ipc = -pc * invDet;
        ipd = pa * invDet;
        iptx = -(ipa * ptx + ipc * pty);
        ipty = -(ipb * ptx + ipd * pty);
      }
      final double nla = ipa * nwa + ipc * nwb;
      final double nlb = ipb * nwa + ipd * nwb;
      final double nlc = ipa * nwc + ipc * nwd;
      final double nld = ipb * nwc + ipd * nwd;
      final double nltx = ipa * outX + ipc * outY + iptx;
      final double nlty = ipb * outX + ipd * outY + ipty;

      ownerSt.posX = nltx + nla * ownerSt.anchorX + nlc * ownerSt.anchorY;
      ownerSt.posY = nlty + nlb * ownerSt.anchorX + nld * ownerSt.anchorY;
      ownerSt.rotation = math.atan2(nlb, nla);
      ownerSt.affineMatrix = null;

      // Update world cache entry for this owner node.
      final int oo = fp.ownerNodeIndex * 6;
      worlds[oo] = nwa;
      worlds[oo + 1] = nwb;
      worlds[oo + 2] = nwc;
      worlds[oo + 3] = nwd;
      worlds[oo + 4] = outX;
      worlds[oo + 5] = outY;
      done[fp.ownerNodeIndex] = 1;
    }
  }

  void _applyClip(
    int animIndex,
    double frame,
    double mixWeight, {
    bool additive = false,
  }) {
    if (animIndex < 0 || animIndex >= animation.data.animations.length) return;
    final AnimationClipData clip = animation.data.animations[animIndex];
    final Int32List cursors = _trackCursors[animIndex];

    for (int ti = 0; ti < clip.tracks.length; ti++) {
      _evaluateSingleTrack(
        clip.tracks[ti],
        ti,
        cursors,
        frame,
        mixWeight,
        additive: additive,
      );
    }
  }

  void _evaluateSingleTrack(
    TrackData track,
    int ti,
    Int32List cursors,
    double frame,
    double mixWeight, {
    bool additive = false,
  }) {
    final List<KeyframeData> kfs = track.keyframes;
    if (kfs.isEmpty) return;

    // Locate bounding keyframes [idx, idx + 1] using cached cursor
    int idx = cursors[ti];
    if (idx >= kfs.length) idx = 0;

    if (frame <= kfs.first.frame) {
      cursors[ti] = 0;
      _applyKeyframeValue(
        track,
        kfs.first,
        kfs.first,
        0.0,
        mixWeight,
        additive: additive,
      );
      return;
    }
    if (frame >= kfs.last.frame) {
      cursors[ti] = kfs.length - 1;
      _applyKeyframeValue(
        track,
        kfs.last,
        kfs.last,
        0.0,
        mixWeight,
        additive: additive,
      );
      return;
    }

    // Fast forward/backward scan from cached cursor
    while (idx + 1 < kfs.length && kfs[idx + 1].frame <= frame) {
      idx++;
    }
    while (idx > 0 && kfs[idx].frame > frame) {
      idx--;
    }
    cursors[ti] = idx;

    final KeyframeData a = kfs[idx];
    final KeyframeData b = kfs[idx + 1];
    double t = 0.0;
    if (a.interpolation != InterpolationMode.hold) {
      final double span = b.frame - a.frame;
      final double rawT =
          span > 1e-6 ? ((frame - a.frame) / span).clamp(0.0, 1.0) : 0.0;
      t = a.interpolation == InterpolationMode.cubicBezier
          ? _sampleCubicEasing(
              rawT, a.easingX1, a.easingY1, a.easingX2, a.easingY2)
          : rawT;
    }
    _applyKeyframeValue(track, a, b, t, mixWeight, additive: additive);
  }

  void _applyKeyframeValue(
    TrackData track,
    KeyframeData a,
    KeyframeData b,
    double t,
    double mix, {
    bool additive = false,
  }) {
    double blendScalar(double base, double target) =>
        (mix - 1.0).abs() < 1e-4 ? target : base + (target - base) * mix;

    double blendProp(double current, double target, double rest) => additive
        ? current + (target - rest) * mix
        : blendScalar(current, target);

    switch (track.targetKind) {
      case TrackTargetKind.node:
        if (track.compositionIndex >= nodeStatesByComp.length) return;
        final List<EvaluatedNodeState> nodes =
            nodeStatesByComp[track.compositionIndex];
        if (track.targetId >= nodes.length) return;
        final EvaluatedNodeState st = nodes[track.targetId];
        final NodeData restNode = animation
            .data.compositions[track.compositionIndex].nodes[track.targetId];

        switch (track.property) {
          case AnimatedProperty.positionX:
            final double v =
                a.scalarValue + (b.scalarValue - a.scalarValue) * t;
            st.posX = blendProp(st.posX, v, restNode.transform.posX);
          case AnimatedProperty.positionY:
            final double v =
                a.scalarValue + (b.scalarValue - a.scalarValue) * t;
            st.posY = blendProp(st.posY, v, restNode.transform.posY);
          case AnimatedProperty.position:
            double x, y;
            if (a.hasSpatialTangents && t > 0.0 && t < 1.0) {
              (x, y) = _evalSpatialCubic(a, b, t);
            } else {
              x = a.vec2X + (b.vec2X - a.vec2X) * t;
              y = a.vec2Y + (b.vec2Y - a.vec2Y) * t;
            }
            st.posX = blendProp(st.posX, x, restNode.transform.posX);
            st.posY = blendProp(st.posY, y, restNode.transform.posY);
          case AnimatedProperty.anchor:
            st.anchorX = blendProp(
              st.anchorX,
              a.vec2X + (b.vec2X - a.vec2X) * t,
              restNode.transform.anchorX,
            );
            st.anchorY = blendProp(
              st.anchorY,
              a.vec2Y + (b.vec2Y - a.vec2Y) * t,
              restNode.transform.anchorY,
            );
          case AnimatedProperty.scale:
            st.scaleX = blendProp(
              st.scaleX,
              a.vec2X + (b.vec2X - a.vec2X) * t,
              restNode.transform.scaleX,
            );
            st.scaleY = blendProp(
              st.scaleY,
              a.vec2Y + (b.vec2Y - a.vec2Y) * t,
              restNode.transform.scaleY,
            );
          case AnimatedProperty.scaleX:
            st.scaleX = blendProp(
              st.scaleX,
              a.scalarValue + (b.scalarValue - a.scalarValue) * t,
              restNode.transform.scaleX,
            );
          case AnimatedProperty.scaleY:
            st.scaleY = blendProp(
              st.scaleY,
              a.scalarValue + (b.scalarValue - a.scalarValue) * t,
              restNode.transform.scaleY,
            );
          case AnimatedProperty.rotation:
            st.rotation = blendProp(
              st.rotation,
              a.scalarValue + (b.scalarValue - a.scalarValue) * t,
              restNode.transform.rotation,
            );
          case AnimatedProperty.skew:
            st.skew = blendProp(
              st.skew,
              a.scalarValue + (b.scalarValue - a.scalarValue) * t,
              restNode.transform.skew,
            );
          case AnimatedProperty.skewAxis:
            st.skewAxis = blendProp(
              st.skewAxis,
              a.scalarValue + (b.scalarValue - a.scalarValue) * t,
              restNode.transform.skewAxis,
            );
          case AnimatedProperty.opacity:
            st.opacity = blendProp(
              st.opacity,
              (a.scalarValue + (b.scalarValue - a.scalarValue) * t)
                  .clamp(0.0, 1.0),
              restNode.opacity,
            ).clamp(0.0, 1.0);
          case AnimatedProperty.visible:
            st.visible = t < 1.0 ? a.boolValue : b.boolValue;
          case AnimatedProperty.motionPathProgress:
            final double v =
                a.scalarValue + (b.scalarValue - a.scalarValue) * t;
            final double base =
                st.motionPathProgress >= 0.0 ? st.motionPathProgress : v;
            st.motionPathProgress = blendScalar(base, v);
          case AnimatedProperty.timeRemap:
            st.timeRemapSeconds =
                a.scalarValue + (b.scalarValue - a.scalarValue) * t;
          case AnimatedProperty.soloActiveChild:
            st.soloActiveChild = t < 1.0 ? a.intValue : b.intValue;
          case AnimatedProperty.boneLength:
            st.boneLength = blendScalar(st.boneLength,
                a.scalarValue + (b.scalarValue - a.scalarValue) * t);
          case AnimatedProperty.flexOffsetX:
            final double v =
                a.scalarValue + (b.scalarValue - a.scalarValue) * t;
            final bool snap = track.keyframes.length == 1 &&
                a.interpolation == InterpolationMode.hold;
            if (_deferFlexOffsets && _layerFlexAccum != null) {
              _layerFlexAccum![(
                track.compositionIndex,
                track.targetId,
                false
              )] = (v, snap);
            } else {
              st.posX += v * (snap ? 1.0 : mix);
            }
          case AnimatedProperty.flexOffsetY:
            final double v =
                a.scalarValue + (b.scalarValue - a.scalarValue) * t;
            final bool snap = track.keyframes.length == 1 &&
                a.interpolation == InterpolationMode.hold;
            if (_deferFlexOffsets && _layerFlexAccum != null) {
              _layerFlexAccum![(track.compositionIndex, track.targetId, true)] =
                  (v, snap);
            } else {
              st.posY += v * (snap ? 1.0 : mix);
            }
          case AnimatedProperty.affineMatrix:
            if (mix.abs() <= 1e-6) return;
            final Float32List? av = a.floatListValue;
            final Float32List? bv = b.floatListValue;
            if (av != null && bv != null && av.length == 6 && bv.length == 6) {
              final Float32List out = st.affineScratch;
              final (
                double ta,
                double tb,
                double tc,
                double td,
                double ttx,
                double tty,
              ) = _blendAffine2D(
                av[0],
                av[1],
                av[2],
                av[3],
                av[4],
                av[5],
                bv[0],
                bv[1],
                bv[2],
                bv[3],
                bv[4],
                bv[5],
                t,
              );
              if ((mix - 1.0).abs() < 1e-4) {
                out[0] = ta;
                out[1] = tb;
                out[2] = tc;
                out[3] = td;
                out[4] = ttx;
                out[5] = tty;
              } else {
                final Float32List? prev = st.affineMatrix;
                final (
                  double ba,
                  double bb,
                  double bc,
                  double bd,
                  double btx,
                  double bty,
                ) = (prev != null && prev.length == 6)
                    ? (prev[0], prev[1], prev[2], prev[3], prev[4], prev[5])
                    : _nodeStateLocalAffine(st);
                final (
                  double ma,
                  double mb,
                  double mc,
                  double md,
                  double mtx,
                  double mty,
                ) = _blendAffine2D(
                  ba,
                  bb,
                  bc,
                  bd,
                  btx,
                  bty,
                  ta,
                  tb,
                  tc,
                  td,
                  ttx,
                  tty,
                  mix.clamp(0.0, 1.0),
                );
                out[0] = ma;
                out[1] = mb;
                out[2] = mc;
                out[3] = md;
                out[4] = mtx;
                out[5] = mty;
              }
              st.affineMatrix = out;
            }
          default:
            break;
        }

      case TrackTargetKind.paint:
        if (mix.abs() <= 1e-6 || track.targetId >= paintStates.length) return;
        final EvaluatedPaintState p = paintStates[track.targetId];
        final bool fullMix = (mix - 1.0).abs() < 1e-4;
        switch (track.property) {
          case AnimatedProperty.color:
            final int interp = _lerpArgb(a.colorValue, b.colorValue, t);
            p.color = fullMix
                ? interp
                : _lerpArgb(p.color, interp, mix.clamp(0.0, 1.0));
          case AnimatedProperty.opacity:
            p.opacity = blendScalar(
              p.opacity,
              (a.scalarValue + (b.scalarValue - a.scalarValue) * t)
                  .clamp(0.0, 1.0),
            ).clamp(0.0, 1.0);
          case AnimatedProperty.strokeWidth:
            p.strokeWidth = math.max(
              0.0,
              blendScalar(
                p.strokeWidth,
                math.max(
                    0.0, a.scalarValue + (b.scalarValue - a.scalarValue) * t),
              ),
            );
          case AnimatedProperty.dashOffset:
            p.dashOffset = blendScalar(p.dashOffset,
                a.scalarValue + (b.scalarValue - a.scalarValue) * t);
          case AnimatedProperty.dashArray:
            final Float32List? av = a.floatListValue;
            final Float32List? bv = b.floatListValue;
            if (av != null && av.isNotEmpty) {
              final int n = (bv != null && bv.isNotEmpty)
                  ? math.min(av.length, bv.length)
                  : av.length;
              final Float32List? prev = p.dashArray;
              Float32List? out = p._dashScratch;
              if (out == null || out.length != n) {
                out = Float32List(n);
                p._dashScratch = out;
              }
              for (int i = 0; i < n; i++) {
                final double bVal =
                    (bv != null && i < bv.length) ? bv[i] : av[i];
                final double v = math.max(0.0, av[i] + (bVal - av[i]) * t);
                if (fullMix) {
                  out[i] = v;
                } else {
                  final double baseVal = (prev != null && prev.isNotEmpty)
                      ? (i < prev.length ? prev[i] : prev[i % prev.length])
                      : 0.0;
                  out[i] = math.max(0.0, baseVal + (v - baseVal) * mix);
                }
              }
              p.dashArray = out;
            }
          default:
            break;
        }

      case TrackTargetKind.geometry:
        final bool geomSnapHold = track.keyframes.length == 1 &&
            a.interpolation == InterpolationMode.hold &&
            (track.property == AnimatedProperty.sizeX ||
                track.property == AnimatedProperty.sizeY);
        if ((!geomSnapHold && mix.abs() <= 1e-6) ||
            track.targetId >= animation.data.geometries.length) {
          return;
        }
        final double effGeomMix = geomSnapHold ? 1.0 : mix;
        final bool fullMix = (effGeomMix - 1.0).abs() < 1e-4;
        double blendGeom(double base, double target) =>
            fullMix ? target : base + (target - base) * effGeomMix;
        if (track.property == AnimatedProperty.pathVertices) {
          final Float32List? av = a.floatListValue;
          final Float32List? bv = b.floatListValue;
          if (av != null && bv != null && av.length == bv.length) {
            Float32List? dst = geometryCoordOverrides[track.targetId];
            if (dst == null || dst.length != av.length) {
              dst = Float32List(av.length);
              if (!fullMix) {
                final Float32List? baseCoords =
                    animation.data.geometries[track.targetId].coordinates;
                if (baseCoords != null && baseCoords.length == av.length) {
                  dst.setAll(0, baseCoords);
                } else {
                  dst.setAll(0, av);
                }
              }
              geometryCoordOverrides[track.targetId] = dst;
            }
            if (fullMix) {
              for (int i = 0; i < av.length; i++) {
                dst[i] = av[i] + (bv[i] - av[i]) * t;
              }
            } else {
              for (int i = 0; i < av.length; i++) {
                final double v = av[i] + (bv[i] - av[i]) * t;
                dst[i] = dst[i] + (v - dst[i]) * mix;
              }
            }
          }
        } else {
          final Float32List? params = geometryParamOverrides[track.targetId];
          if (params == null) return;
          final GeometryKind kind =
              animation.data.geometries[track.targetId].kind;
          if (track.property == AnimatedProperty.position) {
            final double x = a.vec2X + (b.vec2X - a.vec2X) * t;
            final double y = a.vec2Y + (b.vec2Y - a.vec2Y) * t;
            if (kind == GeometryKind.polystar) {
              if (params.length >= 4) {
                params[2] = blendScalar(params[2], x);
                params[3] = blendScalar(params[3], y);
              }
            } else if (params.length >= 2) {
              params[0] = blendScalar(params[0], x);
              params[1] = blendScalar(params[1], y);
            }
          } else {
            final double v =
                a.scalarValue + (b.scalarValue - a.scalarValue) * t;
            if (kind == GeometryKind.rect && params.length >= 6) {
              if (track.property == AnimatedProperty.positionX) {
                params[0] = blendScalar(params[0], v);
              }
              if (track.property == AnimatedProperty.positionY) {
                params[1] = blendScalar(params[1], v);
              }
              if (track.property == AnimatedProperty.sizeX) {
                params[2] = blendGeom(params[2], v);
              }
              if (track.property == AnimatedProperty.sizeY) {
                params[3] = blendGeom(params[3], v);
              }
              if (track.property == AnimatedProperty.cornerRadius) {
                params[4] = blendScalar(params[4], v);
                params[5] = blendScalar(params[5], v);
              }
            } else if (kind == GeometryKind.ellipse && params.length >= 4) {
              if (track.property == AnimatedProperty.positionX) {
                params[0] = blendScalar(params[0], v);
              }
              if (track.property == AnimatedProperty.positionY) {
                params[1] = blendScalar(params[1], v);
              }
              if (track.property == AnimatedProperty.sizeX) {
                params[2] = blendScalar(params[2], v);
              }
              if (track.property == AnimatedProperty.sizeY) {
                params[3] = blendScalar(params[3], v);
              }
            } else if (kind == GeometryKind.polystar && params.length >= 6) {
              if (track.property == AnimatedProperty.starPoints) {
                params[1] = blendScalar(params[1], v);
              }
              if (track.property == AnimatedProperty.positionX) {
                params[2] = blendScalar(params[2], v);
              }
              if (track.property == AnimatedProperty.positionY) {
                params[3] = blendScalar(params[3], v);
              }
              if (track.property == AnimatedProperty.outerRadius) {
                params[4] = blendScalar(params[4], v);
              }
              if (track.property == AnimatedProperty.innerRadius) {
                params[5] = blendScalar(params[5], v);
              }
              if (track.property == AnimatedProperty.starRotation &&
                  params.length > 8) {
                params[8] = blendScalar(params[8], v);
              }
            }
          }
        }

      case TrackTargetKind.effect:
        if (mix.abs() <= 1e-6 || track.targetId >= effectStates.length) return;
        final EffectData fx = animation.data.effects[track.targetId];
        final EvaluatedEffectState fxState = effectStates[track.targetId];
        final Float32List params = fxState.params;
        final double v = a.scalarValue + (b.scalarValue - a.scalarValue) * t;
        final bool fullMix = (mix - 1.0).abs() < 1e-4;
        switch (track.property) {
          case AnimatedProperty.trimStart:
            if (params.isNotEmpty) params[0] = blendScalar(params[0], v);
          case AnimatedProperty.trimEnd:
            if (params.length > 1) params[1] = blendScalar(params[1], v);
          case AnimatedProperty.trimOffset:
            if (params.length > 2) params[2] = blendScalar(params[2], v);
          case AnimatedProperty.blurSigmaX:
            if (fx.kind == EffectKind.dropShadow) {
              if (params.length > 2) params[2] = blendScalar(params[2], v);
            } else if (params.isNotEmpty) {
              params[0] = blendScalar(params[0], v);
            }
          case AnimatedProperty.blurSigmaY:
            if (params.length > 1) params[1] = blendScalar(params[1], v);
          case AnimatedProperty.position:
            if (params.length > 1) {
              params[0] =
                  blendScalar(params[0], a.vec2X + (b.vec2X - a.vec2X) * t);
              params[1] =
                  blendScalar(params[1], a.vec2Y + (b.vec2Y - a.vec2Y) * t);
            }
          case AnimatedProperty.color:
            final int interp = _lerpArgb(a.colorValue, b.colorValue, t);
            final int? baseColor = fxState.colorOverride ??
                ((fx.intParams != null && fx.intParams!.isNotEmpty)
                    ? fx.intParams!.first
                    : null);
            fxState.colorOverride = (fullMix || baseColor == null)
                ? interp
                : _lerpArgb(
                    baseColor,
                    interp,
                    mix.clamp(0.0, 1.0),
                  );
          case AnimatedProperty.opacity:
            final double targetOp = v.clamp(0.0, 1.0);
            if (fx.kind == EffectKind.dropShadow) {
              final int baseColor = fxState.colorOverride ??
                  ((fx.intParams != null && fx.intParams!.isNotEmpty)
                      ? fx.intParams!.first
                      : 0xFF000000);
              final double curOp = ((baseColor >>> 24) & 0xFF) / 255.0;
              final double nextOp =
                  blendScalar(curOp, targetOp).clamp(0.0, 1.0);
              final int aByte = (nextOp * 255.0).round().clamp(0, 255);
              fxState.colorOverride = (aByte << 24) | (baseColor & 0x00FFFFFF);
            } else if (params.isNotEmpty) {
              params[0] = blendScalar(params[0], targetOp).clamp(0.0, 1.0);
            }
          case AnimatedProperty.repeaterCopies:
            if (params.isNotEmpty) params[0] = blendScalar(params[0], v);
          case AnimatedProperty.repeaterOffset:
            if (params.length > 1) params[1] = blendScalar(params[1], v);
          case AnimatedProperty.roundRadius:
            if (params.isNotEmpty) params[0] = blendScalar(params[0], v);
          default:
            break;
        }

      case TrackTargetKind.shader:
        if (mix.abs() <= 1e-6 || track.targetId >= shaderStates.length) return;
        final EvaluatedShaderState s = shaderStates[track.targetId];
        final bool fullMix = (mix - 1.0).abs() < 1e-4;
        if (track.property == AnimatedProperty.gradientStart) {
          s.startX = blendScalar(s.startX, a.vec2X + (b.vec2X - a.vec2X) * t);
          s.startY = blendScalar(s.startY, a.vec2Y + (b.vec2Y - a.vec2Y) * t);
          s.dirty = true;
        } else if (track.property == AnimatedProperty.gradientEnd) {
          s.endX = blendScalar(s.endX, a.vec2X + (b.vec2X - a.vec2X) * t);
          s.endY = blendScalar(s.endY, a.vec2Y + (b.vec2Y - a.vec2Y) * t);
          s.dirty = true;
        } else if (track.property == AnimatedProperty.gradientStops) {
          final Float32List? av = a.floatListValue;
          final Float32List? bv = b.floatListValue;
          if (av != null && av.length >= 5) {
            final int n = (bv != null && bv.length >= 5)
                ? math.min(av.length, bv.length) ~/ 5
                : av.length ~/ 5;
            if (n > 0) {
              final ShaderData baseShader =
                  animation.data.shaders[track.targetId];
              final Uint32List? prevColors = s.colors ?? baseShader.colors;
              final Float32List? prevStops = s.stops ?? baseShader.stops;
              final bool hasPrev =
                  !fullMix && prevColors != null && prevColors.isNotEmpty;
              final bool canBlendDirect = hasPrev &&
                  prevColors.length == n &&
                  (prevStops == null || prevStops.length == n);
              Uint32List? cOut = s._colorScratch;
              Float32List? sOut = s._stopScratch;
              if (cOut == null || cOut.length != n) {
                cOut = Uint32List(n);
                sOut = Float32List(n);
                s._colorScratch = cOut;
                s._stopScratch = sOut;
              }
              final double clampedMix = mix.clamp(0.0, 1.0);
              for (int i = 0; i < n; i++) {
                final int o = i * 5;
                final bool hasB = bv != null && o + 4 < bv.length;
                final double off =
                    (av[o] + ((hasB ? bv[o] : av[o]) - av[o]) * t)
                        .clamp(0.0, 1.0);
                final double rf = (av[o + 1] +
                        ((hasB ? bv[o + 1] : av[o + 1]) - av[o + 1]) * t)
                    .clamp(0.0, 1.0);
                final double gf = (av[o + 2] +
                        ((hasB ? bv[o + 2] : av[o + 2]) - av[o + 2]) * t)
                    .clamp(0.0, 1.0);
                final double bf = (av[o + 3] +
                        ((hasB ? bv[o + 3] : av[o + 3]) - av[o + 3]) * t)
                    .clamp(0.0, 1.0);
                final double af = (av[o + 4] +
                        ((hasB ? bv[o + 4] : av[o + 4]) - av[o + 4]) * t)
                    .clamp(0.0, 1.0);
                final int ri = (rf * 255.0).round().clamp(0, 255);
                final int gi = (gf * 255.0).round().clamp(0, 255);
                final int bi = (bf * 255.0).round().clamp(0, 255);
                final int ai = (af * 255.0).round().clamp(0, 255);
                final int argb = (ai << 24) | (ri << 16) | (gi << 8) | bi;
                if (canBlendDirect) {
                  final double pStop = prevStops != null
                      ? prevStops[i]
                      : (n > 1 ? i / (n - 1) : 0.0);
                  final int pCol = prevColors[i];
                  sOut![i] = (pStop + (off - pStop) * mix).clamp(0.0, 1.0);
                  cOut[i] = _lerpArgb(pCol, argb, clampedMix);
                } else if (hasPrev) {
                  final int pCol = _sampleGradientColorAt(
                    prevColors,
                    prevStops,
                    off,
                  );
                  sOut![i] = off;
                  cOut[i] = _lerpArgb(pCol, argb, clampedMix);
                } else {
                  sOut![i] = off;
                  cOut[i] = argb;
                }
              }
              s.colors = cOut;
              s.stops = sOut;
              s.dirty = true;
            }
          }
        }
      case TrackTargetKind.nestedInput:
        final int precompNodeIdx = track.targetId >> 6;
        final int inputIdx = track.targetId & 0x3F;
        final (int, int, int) nKey =
            (track.compositionIndex, precompNodeIdx, inputIdx);
        if (track.valueType == KeyframeValueType.boolVal) {
          final bool v = t >= 0.5 ? b.boolValue : a.boolValue;
          _nestedInputOverrides[nKey] = (numVal: null, boolVal: v);
        } else {
          if (mix.abs() <= 1e-6) return;
          final double raw =
              a.scalarValue + (b.scalarValue - a.scalarValue) * t;
          final double prev = _nestedInputOverrides[nKey]?.numVal ??
              _defaultNestedInputNumber(
                track.compositionIndex,
                precompNodeIdx,
                inputIdx,
              ) ??
              raw;
          _nestedInputOverrides[nKey] = (
            numVal: blendScalar(prev, raw),
            boolVal: null,
          );
        }
      case TrackTargetKind.viewModelProperty:
        if (mix.abs() <= 1e-6) return;
        final ViewModelRuntime? vm = viewModelRuntime;
        if (vm == null) return;
        final int vmIdx = track.targetId >> 8;
        final int propIdx = track.targetId & 0xFF;
        final double raw = a.scalarValue + (b.scalarValue - a.scalarValue) * t;
        final List<int> path = <int>[vmIdx, propIdx];
        final double prev = vm.getNumber(path, context: vmContext);
        vm.setNumber(path, blendScalar(prev, raw), context: vmContext);
      case TrackTargetKind.textRun:
        final int cfgId = track.targetId >> 6;
        final int runIdx = track.targetId & 0x3F;
        if (track.property == AnimatedProperty.textValue) {
          final String? s = animation.data.stringAt(a.intValue);
          if (s != null) {
            textRunOverrides[(cfgId, runIdx)] = s;
            _keyedTextRunsThisTick.add((cfgId, runIdx));
          }
          return;
        }
        if (mix.abs() <= 1e-6) return;
        final EvaluatedTextRunModifier mod = textRunModifiers.putIfAbsent(
          (cfgId, runIdx),
          EvaluatedTextRunModifier.new,
        );
        final double v = a.scalarValue + (b.scalarValue - a.scalarValue) * t;
        switch (track.property) {
          case AnimatedProperty.positionX:
            mod.dx = blendScalar(mod.dx, v);
          case AnimatedProperty.positionY:
            mod.dy = blendScalar(mod.dy, v);
          case AnimatedProperty.scaleX:
            mod.scaleX = blendScalar(mod.scaleX, v);
          case AnimatedProperty.scaleY:
            mod.scaleY = blendScalar(mod.scaleY, v);
          case AnimatedProperty.rotation:
            mod.rotation = blendScalar(mod.rotation, v);
          case AnimatedProperty.opacity:
            mod.opacity =
                blendScalar(mod.opacity, v.clamp(0.0, 1.0)).clamp(0.0, 1.0);
          default:
            break;
        }
      case TrackTargetKind.liveConstraint:
        if (mix.abs() <= 1e-6) return;
        final Float32List? strengths = _liveConstraintStrengths;
        if (strengths == null || track.targetId >= strengths.length) return;
        final double v = a.scalarValue + (b.scalarValue - a.scalarValue) * t;
        strengths[track.targetId] =
            blendScalar(strengths[track.targetId], v).clamp(0.0, 1.0);
      case TrackTargetKind.liveFlex:
        if (mix.abs() <= 1e-6) return;
        final Float64List? widths = _lfWidth;
        if (widths == null || track.targetId >= widths.length) return;
        final double v = a.scalarValue + (b.scalarValue - a.scalarValue) * t;
        switch (track.property) {
          case AnimatedProperty.flexGapX:
            _lfGapH![track.targetId] = blendScalar(_lfGapH![track.targetId], v);
          case AnimatedProperty.flexGapY:
            _lfGapV![track.targetId] = blendScalar(_lfGapV![track.targetId], v);
          case AnimatedProperty.sizeX:
            widths[track.targetId] = blendScalar(widths[track.targetId], v);
          case AnimatedProperty.sizeY:
            _lfHeight![track.targetId] =
                blendScalar(_lfHeight![track.targetId], v);
          default:
            break;
        }
    }
  }

  /// Computes the 2x3 local affine matrix `(a, b, c, d, tx, ty)` for [st] from
  /// its TRS+skew+anchor fields (used as the baseline when blending an
  /// `AnimatedProperty.affineMatrix` track over a node with no active matrix).
  static (double, double, double, double, double, double) _nodeStateLocalAffine(
    EvaluatedNodeState st,
  ) {
    final double rot = st.rotation;
    final double c = rot == 0.0 ? 1.0 : math.cos(rot);
    final double s = rot == 0.0 ? 0.0 : math.sin(rot);
    double la = c;
    double lb = s;
    double lc = -s;
    double ld = c;
    if (st.skew != 0.0) {
      final double ang = st.skewAxis;
      final double ca = math.cos(ang);
      final double sa = math.sin(ang);
      final double tn = math.tan(st.skew);
      final double m00 = ca * ca - ca * sa * tn + sa * sa;
      final double m10 = sa * ca - sa * sa * tn - ca * sa;
      final double m01 = -ca * sa + ca * ca * tn + sa * ca;
      final double m11 = -sa * sa + sa * ca * tn + ca * ca;
      final double na = la * m00 + lc * m10;
      final double nb = lb * m00 + ld * m10;
      final double nc = la * m01 + lc * m11;
      final double nd = lb * m01 + ld * m11;
      la = na;
      lb = nb;
      lc = nc;
      ld = nd;
    }
    la *= st.scaleX;
    lb *= st.scaleX;
    lc *= st.scaleY;
    ld *= st.scaleY;
    final double ltx = st.posX - (la * st.anchorX + lc * st.anchorY);
    final double lty = st.posY - (lb * st.anchorX + ld * st.anchorY);
    return (la, lb, lc, ld, ltx, lty);
  }

  /// Blends two 2x3 affine matrices `(a0..ty0)` -> `(a1..ty1)` at factor [w]
  /// using exact QR/polar shear decomposition with shortest-arc rotation
  /// interpolation so crossfades never shrink or collapse under large angles.
  static (double, double, double, double, double, double) _blendAffine2D(
    double a0,
    double b0,
    double c0,
    double d0,
    double tx0,
    double ty0,
    double a1,
    double b1,
    double c1,
    double d1,
    double tx1,
    double ty1,
    double w,
  ) {
    if (w <= 1e-6) return (a0, b0, c0, d0, tx0, ty0);
    if (w >= 1.0 - 1e-6) return (a1, b1, c1, d1, tx1, ty1);
    final double denom0 = a0 * a0 + b0 * b0;
    final double denom1 = a1 * a1 + b1 * b1;
    if (denom0 <= 1e-12 || denom1 <= 1e-12) {
      return (
        a0 + (a1 - a0) * w,
        b0 + (b1 - b0) * w,
        c0 + (c1 - c0) * w,
        d0 + (d1 - d0) * w,
        tx0 + (tx1 - tx0) * w,
        ty0 + (ty1 - ty0) * w,
      );
    }
    final double sx0 = math.sqrt(denom0);
    final double sx1 = math.sqrt(denom1);
    final double sy0 = (a0 * d0 - b0 * c0) / sx0;
    final double sy1 = (a1 * d1 - b1 * c1) / sx1;
    final double rot0 = math.atan2(b0, a0);
    final double rot1 = math.atan2(b1, a1);
    double dRot = rot1 - rot0;
    while (dRot > math.pi) {
      dRot -= 2.0 * math.pi;
    }
    while (dRot < -math.pi) {
      dRot += 2.0 * math.pi;
    }
    final double shear0 = (a0 * c0 + b0 * d0) / denom0;
    final double shear1 = (a1 * c1 + b1 * d1) / denom1;
    final double sx = sx0 + (sx1 - sx0) * w;
    final double sy = sy0 + (sy1 - sy0) * w;
    final double rot = rot0 + dRot * w;
    final double shear = shear0 + (shear1 - shear0) * w;
    final double cs = math.cos(rot);
    final double sn = math.sin(rot);
    final double a = cs * sx;
    final double b = sn * sx;
    final double c = a * shear - sn * sy;
    final double d = b * shear + cs * sy;
    return (
      a,
      b,
      c,
      d,
      tx0 + (tx1 - tx0) * w,
      ty0 + (ty1 - ty0) * w,
    );
  }

  /// Solves all live runtime Flexbox layout trees in [compIdx] using each
  /// child's live evaluated `visible` state (`layoutDisplay`) and animated
  /// `gapH`/`gapV`/`width`/`height` parameters, updating node `(posX, posY)`
  /// and `rectGeometryIndex` `(sizeX, sizeY)` in lockstep.
  void _evaluateLiveFlexLayouts(int compIdx) {
    final List<List<int>>? rootsByComp = _liveFlexRootsByComp;
    if (rootsByComp == null || compIdx < 0 || compIdx >= rootsByComp.length) {
      return;
    }
    final List<int> roots = rootsByComp[compIdx];
    if (roots.isEmpty) return;

    final CompositionData comp = animation.data.compositions[compIdx];
    final List<LiveFlexNodeData> flexNodes = animation.data.liveFlexNodes;
    final List<List<int>> childrenByFlex = _liveFlexChildren!;
    final List<EvaluatedNodeState> states = nodeStatesByComp[compIdx];
    final Float64List lfW = _lfWidth!;
    final Float64List lfH = _lfHeight!;
    final Float64List lfGapH = _lfGapH!;
    final Float64List lfGapV = _lfGapV!;

    void updateRectGeom(int rectGid, double w, double h) {
      if (rectGid == kNoResourceId ||
          rectGid >= geometryParamOverrides.length) {
        return;
      }
      final Float32List? params = geometryParamOverrides[rectGid];
      if (params != null && params.length >= 4) {
        params[2] = w;
        params[3] = h;
      }
    }

    ({double width, double height, int lineCount}) measureFlexText(
      int textNodeIdx, {
      double? wrapWidth,
    }) {
      if (textNodeIdx < 0 || textNodeIdx >= comp.nodes.length) {
        return (width: 0.0, height: 0.0, lineCount: 0);
      }
      final int tcId = comp.nodes[textNodeIdx].textConfigId;
      if (tcId == kNoResourceId || tcId >= animation.data.textConfigs.length) {
        return (width: 0.0, height: 0.0, lineCount: 0);
      }
      final TextConfigData tc = animation.data.textConfigs[tcId];
      final int textSig;
      if (tc.runs.isNotEmpty) {
        textSig = Object.hashAll(<String>[
          for (int ri = 0; ri < tc.runs.length; ri++)
            textRunOverrides[(tcId, ri)] ??
                animation.data.stringAt(tc.runs[ri].textId) ??
                '',
        ]);
      } else {
        textSig = (textRunOverrides[(tcId, 0)] ??
                animation.data.stringAt(tc.textId) ??
                '')
            .hashCode;
      }
      final int wrapQ = (wrapWidth != null && wrapWidth > 0.0)
          ? (wrapWidth * 10.0).round()
          : -1;
      final int cacheKey = Object.hash(compIdx, textNodeIdx, textSig, wrapQ);
      final ({double width, double height, int lineCount})? cached =
          _liveTextMeasureCache[cacheKey];
      if (cached != null) return cached;
      final ({double width, double height, int lineCount}) measured =
          animation.measureLiveText(
        tc,
        textRunOverrides,
        tcId,
        wrapWidth: wrapWidth,
      );
      if (_liveTextMeasureCache.length >= 256) {
        _liveTextMeasureCache.clear();
      }
      _liveTextMeasureCache[cacheKey] = measured;
      return measured;
    }

    (double w, double h) measureHugSize(
      int fi, {
      double? availW,
      double? availH,
    }) {
      final LiveFlexNodeData lf = flexNodes[fi];
      final List<int> allKids = childrenByFlex[fi];
      if (allKids.isEmpty) {
        if (lf.textNodeIndex >= 0) {
          final double? wrapW;
          if (lf.widthScaleType != 2) {
            final double containerW =
                (lf.widthScaleType == 1 && availW != null && availW > 0.0)
                    ? availW
                    : lfW[fi];
            final double inner = containerW - lf.padLeft - lf.padRight;
            wrapW = inner > 1e-3 ? inner : null;
          } else {
            wrapW = null;
          }
          // When an asset was loaded synchronously (`fromBytesSync`) without
          // awaiting embedded font registration, preserve the exact
          // compile-time TTF-measured size for unchanged text so platform
          // fallback fonts (e.g. Ahem in headless tests) don't skew layout.
          bool skipUnloadedFontMeasure = false;
          if (lf.textNodeIndex < comp.nodes.length) {
            final int tcId = comp.nodes[lf.textNodeIndex].textConfigId;
            if (tcId != kNoResourceId &&
                tcId < animation.data.textConfigs.length) {
              final TextConfigData tc = animation.data.textConfigs[tcId];
              bool fontsReady = animation.isFontReadyForMeasurement(
                animation.data.stringAt(tc.fontFamilyId),
              );
              if (fontsReady && tc.runs.isNotEmpty) {
                for (int ri = 0; ri < tc.runs.length; ri++) {
                  if (!animation.isFontReadyForMeasurement(
                    animation.data.stringAt(tc.runs[ri].fontFamilyId),
                  )) {
                    fontsReady = false;
                    break;
                  }
                }
              }
              if (!fontsReady) {
                bool textChanged = false;
                if (tc.runs.isNotEmpty) {
                  for (int ri = 0; ri < tc.runs.length; ri++) {
                    final String? ov = textRunOverrides[(tcId, ri)];
                    if (ov != null &&
                        ov !=
                            (animation.data.stringAt(tc.runs[ri].textId) ??
                                '')) {
                      textChanged = true;
                      break;
                    }
                  }
                } else {
                  final String? ov = textRunOverrides[(tcId, 0)];
                  if (ov != null &&
                      ov != (animation.data.stringAt(tc.textId) ?? '')) {
                    textChanged = true;
                  }
                }
                final bool widthUnchanged = wrapW == null ||
                    (lf.padLeft + lf.padRight + wrapW - lfW[fi]).abs() < 0.5;
                if (!textChanged && widthUnchanged) {
                  skipUnloadedFontMeasure = true;
                }
              }
            }
          }
          if (!skipUnloadedFontMeasure) {
            final ({double width, double height, int lineCount}) m =
                measureFlexText(lf.textNodeIndex, wrapWidth: wrapW);
            if (m.width > 0.0 || m.height > 0.0) {
              double outW = lf.widthScaleType == 2
                  ? lf.padLeft + lf.padRight + m.width
                  : (wrapW != null
                      ? lf.padLeft + lf.padRight + wrapW
                      : lfW[fi]);
              double outH = lf.heightScaleType == 2
                  ? ((wrapW == null &&
                          m.lineCount == 1 &&
                          lfH[fi] > 0.0 &&
                          (lfH[fi] - (lf.padTop + lf.padBottom + m.height))
                                  .abs() <
                              4.0)
                      ? lfH[fi]
                      : (lf.padTop + lf.padBottom + m.height))
                  : lfH[fi];
              if (lf.maxWidth > 0.0 && outW > lf.maxWidth) outW = lf.maxWidth;
              if (lf.maxHeight > 0.0 && outH > lf.maxHeight) {
                outH = lf.maxHeight;
              }
              return (outW, outH);
            }
          }
        }
        return (lfW[fi], lfH[fi]);
      }
      final List<int> visKids = <int>[];
      for (final int c in allKids) {
        final LiveFlexNodeData clf = flexNodes[c];
        if (!clf.isAbsolute &&
            clf.nodeIndex < states.length &&
            states[clf.nodeIndex].visible) {
          visKids.add(c);
        }
      }
      if (visKids.isEmpty) {
        return (lf.padLeft + lf.padRight, lf.padTop + lf.padBottom);
      }

      final bool isCol = lf.direction == 0 || lf.direction == 1;
      final double cGapH = lfGapH[fi];
      final double cGapV = lfGapV[fi];
      final double? effAvailW = availW ??
          (lf.widthScaleType == 0 && lfW[fi] > 0.0
              ? lfW[fi]
              : (lf.maxWidth > 0.0 ? lf.maxWidth : null));
      final double? effAvailH = availH ??
          (lf.heightScaleType == 0 && lfH[fi] > 0.0
              ? lfH[fi]
              : (lf.maxHeight > 0.0 ? lf.maxHeight : null));
      final double? innerMaxW = effAvailW != null
          ? math.max(0.0, effAvailW - lf.padLeft - lf.padRight)
          : null;
      final double? innerMaxH = effAvailH != null
          ? math.max(0.0, effAvailH - lf.padTop - lf.padBottom)
          : null;

      final List<double> kws = <double>[];
      final List<double> khs = <double>[];
      for (final int k in visKids) {
        final LiveFlexNodeData klf = flexNodes[k];
        final bool khugW = klf.widthScaleType == 2;
        final bool khugH = klf.heightScaleType == 2;
        final bool kfillW = klf.widthScaleType == 1;
        final bool kfillH = klf.heightScaleType == 1;
        double kw = lfW[k];
        double kh = lfH[k];
        if (khugW || khugH || kfillW || kfillH) {
          final (double subW, double subH) = measureHugSize(
            k,
            availW: (kfillW && innerMaxW != null)
                ? math.max(0.0, innerMaxW - klf.marginLeft - klf.marginRight)
                : null,
            availH: (kfillH && innerMaxH != null)
                ? math.max(0.0, innerMaxH - klf.marginTop - klf.marginBottom)
                : null,
          );
          if (khugW) {
            kw = subW;
          } else if (kfillW && subW > 0.0) {
            kw = subW;
          }
          if (khugH) {
            kh = subH;
          } else if (kfillH && subH > 0.0) {
            kh = subH;
          }
        }
        kws.add(kw);
        khs.add(kh);
      }

      final double mainGap = isCol ? cGapV : cGapH;
      final double crossGap = isCol ? cGapH : cGapV;
      final double? maxMain = isCol ? innerMaxH : innerMaxW;
      double hw;
      double hh;
      if (lf.wrap != 0 &&
          maxMain != null &&
          maxMain > 1e-3 &&
          visKids.length > 1) {
        double curMain = 0.0;
        double curCross = 0.0;
        double maxLineMain = 0.0;
        double totalCross = 0.0;
        int lineCount = 0;
        int lineItems = 0;
        for (int ki = 0; ki < visKids.length; ki++) {
          final LiveFlexNodeData klf = flexNodes[visKids[ki]];
          final double im = isCol
              ? (khs[ki] + klf.marginTop + klf.marginBottom)
              : (kws[ki] + klf.marginLeft + klf.marginRight);
          final double ic = isCol
              ? (kws[ki] + klf.marginLeft + klf.marginRight)
              : (khs[ki] + klf.marginTop + klf.marginBottom);
          final double addMain = lineItems == 0 ? im : (mainGap + im);
          if (lineItems > 0 && curMain + addMain > maxMain + 0.5) {
            if (curMain > maxLineMain) maxLineMain = curMain;
            totalCross += curCross + (lineCount > 0 ? crossGap : 0.0);
            lineCount++;
            curMain = im;
            curCross = ic;
            lineItems = 1;
          } else {
            curMain += addMain;
            if (ic > curCross) curCross = ic;
            lineItems++;
          }
        }
        if (lineItems > 0) {
          if (curMain > maxLineMain) maxLineMain = curMain;
          totalCross += curCross + (lineCount > 0 ? crossGap : 0.0);
        }
        hw = lf.padLeft + lf.padRight + (isCol ? totalCross : maxLineMain);
        hh = lf.padTop + lf.padBottom + (isCol ? maxLineMain : totalCross);
      } else {
        double sumW = 0.0;
        double maxW = 0.0;
        double sumH = 0.0;
        double maxH = 0.0;
        for (int ki = 0; ki < visKids.length; ki++) {
          final LiveFlexNodeData klf = flexNodes[visKids[ki]];
          final double ow = kws[ki] + klf.marginLeft + klf.marginRight;
          final double oh = khs[ki] + klf.marginTop + klf.marginBottom;
          sumW += ow;
          if (ow > maxW) maxW = ow;
          sumH += oh;
          if (oh > maxH) maxH = oh;
        }
        if (isCol) {
          hw = lf.padLeft + lf.padRight + maxW;
          hh = lf.padTop + lf.padBottom + sumH + cGapV * (visKids.length - 1);
        } else {
          hw = lf.padLeft + lf.padRight + sumW + cGapH * (visKids.length - 1);
          hh = lf.padTop + lf.padBottom + maxH;
        }
      }
      if (lf.maxWidth > 0.0 && hw > lf.maxWidth) hw = lf.maxWidth;
      if (lf.maxHeight > 0.0 && hh > lf.maxHeight) hh = lf.maxHeight;
      return (hw, hh);
    }

    late final void Function(int fi, double cw, double ch) layoutContainer;

    void layoutAbsoluteBox(
      int fi,
      double parentW,
      double parentH, {
      double parentPadL = 0.0,
      double parentPadR = 0.0,
      double parentPadT = 0.0,
      double parentPadB = 0.0,
      int parentHAlign = 0,
      int parentVAlign = 0,
    }) {
      final LiveFlexNodeData lf = flexNodes[fi];
      final double ml = lf.marginLeft;
      final double mr = lf.marginRight;
      final double mt = lf.marginTop;
      final double mb = lf.marginBottom;
      final int uL = lf.posEdgeUnits & 3;
      final int uR = (lf.posEdgeUnits >>> 2) & 3;
      final int uT = (lf.posEdgeUnits >>> 4) & 3;
      final int uB = (lf.posEdgeUnits >>> 6) & 3;
      final bool hasPL = uL == 1 || uL == 2;
      final bool hasPR = uR == 1 || uR == 2;
      final bool hasPT = uT == 1 || uT == 2;
      final bool hasPB = uB == 1 || uB == 2;
      final double pL = uL == 2 ? parentW * (lf.posLeft / 100.0) : lf.posLeft;
      final double pR = uR == 2 ? parentW * (lf.posRight / 100.0) : lf.posRight;
      final double pT = uT == 2 ? parentH * (lf.posTop / 100.0) : lf.posTop;
      final double pB =
          uB == 2 ? parentH * (lf.posBottom / 100.0) : lf.posBottom;
      final double innerParentW =
          math.max(0.0, parentW - parentPadL - parentPadR);
      final double innerParentH =
          math.max(0.0, parentH - parentPadT - parentPadB);

      double rw;
      if (hasPL && hasPR && (lf.widthUnit == 3 || lf.widthScaleType == 1)) {
        rw = math.max(0.0, parentW - pL - pR - ml - mr);
      } else if (lf.widthScaleType == 1) {
        rw = math.max(0.0, innerParentW - ml - mr);
      } else if (lf.widthUnit == 2 && lfW[fi] > 0.0) {
        rw = parentW * (lfW[fi] / 100.0);
      } else if (lf.widthScaleType == 2) {
        final (double hw, double _) = measureHugSize(
          fi,
          availW: parentW > 0.0 ? parentW : null,
        );
        rw = hw > 0.0 ? hw : lfW[fi];
      } else {
        rw = lfW[fi];
      }
      if (lf.maxWidth > 0.0 && rw > lf.maxWidth) rw = lf.maxWidth;

      double rh;
      if (hasPT && hasPB && (lf.heightUnit == 3 || lf.heightScaleType == 1)) {
        rh = math.max(0.0, parentH - pT - pB - mt - mb);
      } else if (lf.heightScaleType == 1) {
        rh = math.max(0.0, innerParentH - mt - mb);
      } else if (lf.heightUnit == 2 && lfH[fi] > 0.0) {
        rh = parentH * (lfH[fi] / 100.0);
      } else if (lf.heightScaleType == 2) {
        final (double _, double hh) = measureHugSize(
          fi,
          availW: rw > 0.0 ? rw : (parentW > 0.0 ? parentW : null),
          availH: parentH > 0.0 ? parentH : null,
        );
        rh = hh > 0.0 ? hh : lfH[fi];
      } else {
        rh = lfH[fi];
      }
      if (lf.maxHeight > 0.0 && rh > lf.maxHeight) rh = lf.maxHeight;

      if (hasPR && !hasPL) {
        states[lf.nodeIndex].posX = parentW - pR - rw - mr;
      } else if (hasPL) {
        states[lf.nodeIndex].posX = pL + ml;
      } else if (lf.parentFlexIndex >= 0) {
        states[lf.nodeIndex].posX = parentPadL +
            ml +
            switch (parentHAlign) {
              1 => (innerParentW - ml - mr - rw) * 0.5,
              2 => innerParentW - ml - mr - rw,
              _ => 0.0,
            };
      }
      if (hasPB && !hasPT) {
        states[lf.nodeIndex].posY = parentH - pB - rh - mb;
      } else if (hasPT) {
        states[lf.nodeIndex].posY = pT + mt;
      } else if (lf.parentFlexIndex >= 0) {
        states[lf.nodeIndex].posY = parentPadT +
            mt +
            switch (parentVAlign) {
              1 => (innerParentH - mt - mb - rh) * 0.5,
              2 => innerParentH - mt - mb - rh,
              _ => 0.0,
            };
      }
      layoutContainer(fi, rw, rh);
    }

    layoutContainer = (int fi, double cw, double ch) {
      final LiveFlexNodeData lf = flexNodes[fi];
      updateRectGeom(lf.rectGeometryIndex, cw, ch);

      if (lf.textNodeIndex >= 0 && lf.textNodeIndex < states.length) {
        final int tcId = comp.nodes[lf.textNodeIndex].textConfigId;
        if (tcId != kNoResourceId && tcId < animation.data.textConfigs.length) {
          final TextConfigData tc = animation.data.textConfigs[tcId];
          final double innerW = math.max(0.0, cw - lf.padLeft - lf.padRight);
          final bool isBoxed = lf.widthScaleType != 2 || tc.boxWidth > 0.0;
          if (isBoxed && innerW > 1e-3) {
            liveTextBoxWidths[(compIdx, lf.textNodeIndex)] = innerW;
            states[lf.textNodeIndex].posX = lf.padLeft;
          } else {
            liveTextBoxWidths.remove((compIdx, lf.textNodeIndex));
            states[lf.textNodeIndex].posX = switch (tc.textAlign) {
              1 => cw * 0.5,
              2 => cw,
              _ => 0.0,
            };
          }
        }
      }

      final List<int> allKids = childrenByFlex[fi];
      if (allKids.isEmpty) return;

      final List<int> visKids = <int>[];
      final List<int> absKids = <int>[];
      for (final int c in allKids) {
        final LiveFlexNodeData clf = flexNodes[c];
        if (clf.nodeIndex >= states.length) continue;
        if (!states[clf.nodeIndex].visible) {
          if (clf.clipToBounds) {
            updateRectGeom(clf.rectGeometryIndex, 0.0, 0.0);
          }
          continue;
        }
        if (clf.isAbsolute) {
          absKids.add(c);
        } else {
          visKids.add(c);
        }
      }
      if (visKids.isEmpty && absKids.isEmpty) return;

      final double padL = lf.padLeft;
      final double padR = lf.padRight;
      final double padT = lf.padTop;
      final double padB = lf.padBottom;

      if (visKids.isNotEmpty) {
        final bool isCol = lf.direction == 0 || lf.direction == 1;
        final bool isReverse = lf.direction == 1 || lf.direction == 3;
        final double gapH = lfGapH[fi];
        final double gapV = lfGapV[fi];
        final double innerW = math.max(0.0, cw - padL - padR);
        final double innerH = math.max(0.0, ch - padT - padB);
        final double gap = isCol ? gapV : gapH;
        final double crossGap = isCol ? gapH : gapV;
        final double availMain = isCol ? innerH : innerW;
        final double availCross = isCol ? innerW : innerH;
        final double totalGap = gap * math.max(0, visKids.length - 1);

        final List<double> mws = <double>[];
        final List<double> mhs = <double>[];
        final List<double> flexGrows = <double>[];
        double baseMainSum = 0.0;
        double totalGrow = 0.0;

        for (final int c in visKids) {
          final LiveFlexNodeData clf = flexNodes[c];
          final double ml = clf.marginLeft;
          final double mr = clf.marginRight;
          final double mt = clf.marginTop;
          final double mb = clf.marginBottom;
          final double availW = math.max(0.0, innerW - ml - mr);
          final double availH = math.max(0.0, innerH - mt - mb);
          final bool isFillW = clf.widthScaleType == 1;
          final bool isFillH = clf.heightScaleType == 1;
          final bool isHugW = clf.widthScaleType == 2;
          final bool isHugH = clf.heightScaleType == 2;
          final double rawW = lfW[c];
          final double rawH = lfH[c];

          double mw;
          if (isFillW) {
            mw = availW;
          } else if (clf.widthUnit == 2) {
            mw = rawW > 0.0 ? innerW * (rawW / 100.0) : 0.0;
          } else if (isHugW) {
            final (double hw, double _) = measureHugSize(
              c,
              availW: availW > 0.0 ? availW : null,
            );
            mw = hw > 0.0 ? hw : (rawW > 0.0 ? rawW : availW);
          } else {
            mw = rawW;
          }

          double mh;
          if (isFillH) {
            mh = availH;
          } else if (clf.heightUnit == 2) {
            mh = rawH > 0.0 ? innerH * (rawH / 100.0) : 0.0;
          } else if (isHugH) {
            final (double _, double hh) = measureHugSize(
              c,
              availW: mw > 0.0 ? mw : (availW > 0.0 ? availW : null),
              availH: availH > 0.0 ? availH : null,
            );
            mh = hh > 0.0 ? hh : rawH;
          } else {
            mh = rawH;
          }

          final bool mainFill = isCol ? isFillH : isFillW;
          final double effGrow = mainFill
              ? (clf.flexGrow > 0.0 ? clf.flexGrow : 1.0)
              : clf.flexGrow;
          mws.add(mainFill && !isCol ? 0.0 : mw);
          mhs.add(mainFill && isCol ? 0.0 : mh);
          flexGrows.add(effGrow);
          totalGrow += effGrow;
          if (mainFill) {
            baseMainSum += isCol ? (mt + mb) : (ml + mr);
          } else {
            baseMainSum += isCol ? (mh + mt + mb) : (mw + ml + mr);
          }
        }

        if (totalGrow > 1e-6) {
          final double freeMain =
              math.max(0.0, availMain - totalGap - baseMainSum);
          for (int idx = 0; idx < visKids.length; idx++) {
            final double g = flexGrows[idx];
            if (g <= 1e-6) continue;
            final double add = freeMain * (g / totalGrow);
            if (isCol) {
              mhs[idx] += add;
            } else {
              mws[idx] += add;
            }
          }
        }

        if (lf.wrap == 0 && availMain > 1e-3) {
          double curMainTotal = totalGap;
          double weightedShrink = 0.0;
          for (int idx = 0; idx < visKids.length; idx++) {
            final LiveFlexNodeData clf = flexNodes[visKids[idx]];
            final double sz = isCol ? mhs[idx] : mws[idx];
            final double marg = isCol
                ? (clf.marginTop + clf.marginBottom)
                : (clf.marginLeft + clf.marginRight);
            curMainTotal += sz + marg;
            if (clf.flexShrink > 1e-6 && sz > 1e-6) {
              weightedShrink += clf.flexShrink * sz;
            }
          }
          final double overflow = curMainTotal - availMain;
          if (overflow > 1e-3 && weightedShrink > 1e-6) {
            for (int idx = 0; idx < visKids.length; idx++) {
              final double sh = flexNodes[visKids[idx]].flexShrink;
              if (sh <= 1e-6) continue;
              final double sz = isCol ? mhs[idx] : mws[idx];
              if (sz <= 1e-6) continue;
              final double delta = overflow * (sh * sz / weightedShrink);
              final double shrunk = math.max(0.0, sz - delta);
              if (isCol) {
                mhs[idx] = shrunk;
              } else {
                mws[idx] = shrunk;
              }
            }
          }
        }

        (double cursor, double stepGap) computeLineJustify(
          int count,
          double rawMainSum,
          double totalMainWithGap,
          int mainAlign,
        ) {
          if (lf.justifyMode == 1 && count > 1 && availMain > rawMainSum) {
            return (0.0, (availMain - rawMainSum) / (count - 1));
          }
          if (lf.justifyMode == 2 && count >= 1 && availMain > rawMainSum) {
            final double slot = (availMain - rawMainSum) / count;
            return (slot * 0.5, slot);
          }
          if (lf.justifyMode == 3 && count >= 1 && availMain > rawMainSum) {
            final double slot = (availMain - rawMainSum) / (count + 1);
            return (slot, slot);
          }
          final double cur = switch (mainAlign) {
            1 => (availMain - totalMainWithGap) * 0.5,
            2 => availMain - totalMainWithGap,
            _ => 0.0,
          };
          return (cur, gap);
        }

        int resolveCrossAlign(int alignSelf, int defaultCrossAlign) {
          return switch (alignSelf) {
            1 => 0,
            2 => 1,
            3 => 2,
            4 => 0,
            _ => defaultCrossAlign,
          };
        }

        if (lf.wrap != 0 && visKids.length > 1 && availMain > 1e-3) {
          final List<List<int>> lines = <List<int>>[];
          final List<double> lineMainSums = <double>[];
          final List<double> lineCrossMaxes = <double>[];
          List<int> curLine = <int>[];
          double curMain = 0.0;
          double curCross = 0.0;
          for (int idx = 0; idx < visKids.length; idx++) {
            final LiveFlexNodeData clf = flexNodes[visKids[idx]];
            final double im = isCol
                ? (mhs[idx] + clf.marginTop + clf.marginBottom)
                : (mws[idx] + clf.marginLeft + clf.marginRight);
            final double ic = isCol
                ? (mws[idx] + clf.marginLeft + clf.marginRight)
                : (mhs[idx] + clf.marginTop + clf.marginBottom);
            final double addMain = curLine.isEmpty ? im : (gap + im);
            if (curLine.isNotEmpty && curMain + addMain > availMain + 0.5) {
              lines.add(curLine);
              lineMainSums.add(curMain);
              lineCrossMaxes.add(curCross);
              curLine = <int>[idx];
              curMain = im;
              curCross = ic;
            } else {
              curLine.add(idx);
              curMain += addMain;
              if (ic > curCross) curCross = ic;
            }
          }
          if (curLine.isNotEmpty) {
            lines.add(curLine);
            lineMainSums.add(curMain);
            lineCrossMaxes.add(curCross);
          }

          double totalCross = 0.0;
          for (int li = 0; li < lines.length; li++) {
            totalCross += lineCrossMaxes[li];
            if (li > 0) totalCross += crossGap;
          }
          final int crossAlign = isCol ? lf.hAlign : lf.vAlign;
          double crossCursor = switch (crossAlign) {
            1 => (availCross - totalCross) * 0.5,
            2 => availCross - totalCross,
            _ => 0.0,
          };

          for (int li = 0; li < lines.length; li++) {
            final List<int> line = lines[li];
            final double lineCross = lineCrossMaxes[li];
            double rawItemMainSum = 0.0;
            for (final int idx in line) {
              final LiveFlexNodeData clf = flexNodes[visKids[idx]];
              rawItemMainSum += isCol
                  ? (mhs[idx] + clf.marginTop + clf.marginBottom)
                  : (mws[idx] + clf.marginLeft + clf.marginRight);
            }
            final int mainAlign = isCol ? lf.vAlign : lf.hAlign;
            double lineCursor;
            final double lineStepGap;
            (lineCursor, lineStepGap) = computeLineJustify(
              line.length,
              rawItemMainSum,
              lineMainSums[li],
              mainAlign,
            );
            for (final int idx in line) {
              final int c = visKids[idx];
              final LiveFlexNodeData clf = flexNodes[c];
              double mw = mws[idx];
              double mh = mhs[idx];
              final double ml = clf.marginLeft;
              final double mr = clf.marginRight;
              final double mt = clf.marginTop;
              final double mb = clf.marginBottom;
              if (clf.alignSelf == 4) {
                if (isCol) {
                  mw = math.max(0.0, lineCross - ml - mr);
                } else {
                  mh = math.max(0.0, lineCross - mt - mb);
                }
              }
              final double cx;
              final double cy;
              if (isCol) {
                cy = isReverse
                    ? padT + (availMain - lineCursor - mb - mh)
                    : padT + lineCursor + mt;
                final int effH = resolveCrossAlign(clf.alignSelf, lf.hAlign);
                cx = padL +
                    crossCursor +
                    ml +
                    switch (effH) {
                      1 => (lineCross - ml - mr - mw) * 0.5,
                      2 => lineCross - ml - mr - mw,
                      _ => 0.0,
                    };
                lineCursor += mh + mt + mb + lineStepGap;
              } else {
                cx = isReverse
                    ? padL + (availMain - lineCursor - mr - mw)
                    : padL + lineCursor + ml;
                final int effV = resolveCrossAlign(clf.alignSelf, lf.vAlign);
                cy = padT +
                    crossCursor +
                    mt +
                    switch (effV) {
                      1 => (lineCross - mt - mb - mh) * 0.5,
                      2 => lineCross - mt - mb - mh,
                      _ => 0.0,
                    };
                lineCursor += mw + ml + mr + lineStepGap;
              }
              states[clf.nodeIndex].posX = cx;
              states[clf.nodeIndex].posY = cy;
              layoutContainer(c, mw, mh);
            }
            crossCursor += lineCross + crossGap;
          }
        } else {
          double mainSum = 0.0;
          for (int idx = 0; idx < visKids.length; idx++) {
            final LiveFlexNodeData clf = flexNodes[visKids[idx]];
            mainSum += isCol
                ? (mhs[idx] + clf.marginTop + clf.marginBottom)
                : (mws[idx] + clf.marginLeft + clf.marginRight);
          }
          final double totalMain = mainSum + totalGap;
          final int mainAlign = isCol ? lf.vAlign : lf.hAlign;
          double cursor;
          final double stepGap;
          (cursor, stepGap) = computeLineJustify(
            visKids.length,
            mainSum,
            totalMain,
            mainAlign,
          );
          for (int idx = 0; idx < visKids.length; idx++) {
            final int c = visKids[idx];
            final LiveFlexNodeData clf = flexNodes[c];
            double mw = mws[idx];
            double mh = mhs[idx];
            final double ml = clf.marginLeft;
            final double mr = clf.marginRight;
            final double mt = clf.marginTop;
            final double mb = clf.marginBottom;
            if (clf.alignSelf == 4) {
              if (isCol) {
                mw = math.max(0.0, innerW - ml - mr);
              } else {
                mh = math.max(0.0, innerH - mt - mb);
              }
            }
            final double cx;
            final double cy;
            if (isCol) {
              cy = isReverse
                  ? padT + (availMain - cursor - mb - mh)
                  : padT + cursor + mt;
              final int effH = resolveCrossAlign(clf.alignSelf, lf.hAlign);
              cx = padL +
                  ml +
                  switch (effH) {
                    1 => (innerW - ml - mr - mw) * 0.5,
                    2 => innerW - ml - mr - mw,
                    _ => 0.0,
                  };
              cursor += mh + mt + mb + stepGap;
            } else {
              cx = isReverse
                  ? padL + (availMain - cursor - mr - mw)
                  : padL + cursor + ml;
              final int effV = resolveCrossAlign(clf.alignSelf, lf.vAlign);
              cy = padT +
                  mt +
                  switch (effV) {
                    1 => (innerH - mt - mb - mh) * 0.5,
                    2 => innerH - mt - mb - mh,
                    _ => 0.0,
                  };
              cursor += mw + ml + mr + stepGap;
            }
            states[clf.nodeIndex].posX = cx;
            states[clf.nodeIndex].posY = cy;
            layoutContainer(c, mw, mh);
          }
        }
      }

      for (final int c in absKids) {
        layoutAbsoluteBox(
          c,
          cw,
          ch,
          parentPadL: padL,
          parentPadR: padR,
          parentPadT: padT,
          parentPadB: padB,
          parentHAlign: lf.hAlign,
          parentVAlign: lf.vAlign,
        );
      }
    };

    final ({double width, double height})? rootSizeOv =
        _liveFlexRootSizeOverrides[compIdx];
    final double artW = rootSizeOv?.width ?? comp.width;
    final double artH = rootSizeOv?.height ?? comp.height;

    for (final int rootFlexIdx in roots) {
      final LiveFlexNodeData rlf = flexNodes[rootFlexIdx];
      if (rlf.isAbsolute && rlf.posEdgeUnits != 0) {
        layoutAbsoluteBox(rootFlexIdx, artW, artH);
        continue;
      }
      double rw;
      if (rootSizeOv != null && rlf.widthScaleType != 2) {
        rw = rootSizeOv.width;
      } else if (rlf.widthScaleType == 2) {
        final (double hw, double _) = measureHugSize(
          rootFlexIdx,
          availW: artW > 0.0 ? artW : null,
        );
        rw = hw > 0.0 ? hw : lfW[rootFlexIdx];
      } else if (rlf.widthScaleType == 1 && artW > 0.0) {
        rw = artW;
      } else {
        rw = lfW[rootFlexIdx];
      }
      if (rlf.maxWidth > 0.0 && rw > rlf.maxWidth) rw = rlf.maxWidth;

      double rh;
      if (rootSizeOv != null && rlf.heightScaleType != 2) {
        rh = rootSizeOv.height;
      } else if (rlf.heightScaleType == 2) {
        final (double _, double hh) = measureHugSize(
          rootFlexIdx,
          availW: rw > 0.0 ? rw : (artW > 0.0 ? artW : null),
          availH: artH > 0.0 ? artH : null,
        );
        rh = hh > 0.0 ? hh : lfH[rootFlexIdx];
      } else if (rlf.heightScaleType == 1 && artH > 0.0) {
        rh = artH;
      } else {
        rh = lfH[rootFlexIdx];
      }
      if (rlf.maxHeight > 0.0 && rh > rlf.maxHeight) rh = rlf.maxHeight;

      layoutContainer(rootFlexIdx, rw, rh);
    }
  }

  double? _defaultNestedInputNumber(
    int compIdx,
    int precompNodeIdx,
    int inputIdx,
  ) {
    final VectorAnimationData data = animation.data;
    for (final NestedStateMachineData nsm in data.nestedStateMachines) {
      if (nsm.compositionIndex != compIdx ||
          nsm.precompNodeIndex != precompNodeIdx) {
        continue;
      }
      for (final NestedInputInitData init in nsm.initialInputs) {
        if (init.inputIndex == inputIdx) {
          return init.numberValue;
        }
      }
      if (nsm.targetStateMachineIndex < data.stateMachines.length) {
        final StateMachineData smData =
            data.stateMachines[nsm.targetStateMachineIndex];
        if (inputIdx >= 0 && inputIdx < smData.inputs.length) {
          return smData.inputs[inputIdx].defaultNumber;
        }
      }
    }
    return null;
  }

  double _sampleCubicEasing(
    double x,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {
    if (!_useEasingLut ||
        !x1.isFinite ||
        !y1.isFinite ||
        !x2.isFinite ||
        !y2.isFinite) {
      return solveCubicBezierY(x, x1, y1, x2, y2);
    }
    final (int, int, int, int) key = (
      (x1 * 1000.0).round(),
      (y1 * 1000.0).round(),
      (x2 * 1000.0).round(),
      (y2 * 1000.0).round(),
    );
    Float32List? lut = _easingLutCache[key];
    if (lut == null) {
      if (_easingLutCache.length >= maxEasingLutEntries) {
        _easingLutCache.remove(_easingLutCache.keys.first);
      }
      const int n = 64;
      lut = Float32List(n + 1);
      for (int i = 0; i <= n; i++) {
        lut[i] = solveCubicBezierY(i / n, x1, y1, x2, y2);
      }
      _easingLutCache[key] = lut;
    }
    final double pos = x.clamp(0.0, 1.0) * 64.0;
    final int i0 = pos.floor().clamp(0, 64);
    final int i1 = (i0 + 1).clamp(0, 64);
    return lut[i0] + (lut[i1] - lut[i0]) * (pos - i0);
  }

  static int _sampleGradientColorAt(
    Uint32List colors,
    Float32List? stops,
    double offset,
  ) {
    final int n = colors.length;
    if (n == 1) return colors[0];
    double stopAt(int i) =>
        (stops != null && i < stops.length) ? stops[i] : (i / (n - 1));
    if (offset <= stopAt(0)) return colors[0];
    if (offset >= stopAt(n - 1)) return colors[n - 1];
    for (int i = 0; i < n - 1; i++) {
      final double s0 = stopAt(i);
      final double s1 = stopAt(i + 1);
      if (offset <= s1) {
        final double span = s1 - s0;
        final double f =
            span > 1e-6 ? ((offset - s0) / span).clamp(0.0, 1.0) : 0.0;
        return _lerpArgb(colors[i], colors[i + 1], f);
      }
    }
    return colors[n - 1];
  }

  static (double, double) _evalSpatialCubic(
    KeyframeData a,
    KeyframeData b,
    double t,
  ) {
    final double ct = t.clamp(0.0, 1.0);
    final double p0x = a.vec2X, p0y = a.vec2Y;
    final double p1x = p0x + a.spatialOutX, p1y = p0y + a.spatialOutY;
    final double p3x = b.vec2X, p3y = b.vec2Y;
    final double p2x = p3x + a.spatialInX, p2y = p3y + a.spatialInY;
    final double u = 1.0 - ct;
    final double u2 = u * u;
    final double t2 = ct * ct;
    final double x =
        u2 * u * p0x + 3 * u2 * ct * p1x + 3 * u * t2 * p2x + t2 * ct * p3x;
    final double y =
        u2 * u * p0y + 3 * u2 * ct * p1y + 3 * u * t2 * p2y + t2 * ct * p3y;
    return (x, y);
  }

  static int _lerpArgb(int a, int b, double t) {
    final int aa = (a >>> 24) & 0xFF,
        ar = (a >>> 16) & 0xFF,
        ag = (a >>> 8) & 0xFF,
        ab = a & 0xFF;
    final int ba = (b >>> 24) & 0xFF,
        br = (b >>> 16) & 0xFF,
        bg = (b >>> 8) & 0xFF,
        bb = b & 0xFF;
    final int oa = (aa + (ba - aa) * t).round().clamp(0, 255);
    final int or = (ar + (br - ar) * t).round().clamp(0, 255);
    final int og = (ag + (bg - ag) * t).round().clamp(0, 255);
    final int ob = (ab + (bb - ab) * t).round().clamp(0, 255);
    return (oa << 24) | (or << 16) | (og << 8) | ob;
  }

  /// Evaluates a standard CSS/Lottie/Rive cubic Bézier easing curve
  /// `(0, 0) -> (x1, y1) -> (x2, y2) -> (1, 1)` at normalized time [x].
  static double solveCubicBezierY(
    double x,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {
    if (x <= 0.0) return 0.0;
    if (x >= 1.0) return 1.0;

    final double cx = 3.0 * x1;
    final double bx = 3.0 * (x2 - x1) - cx;
    final double ax = 1.0 - cx - bx;

    final double cy = 3.0 * y1;
    final double by = 3.0 * (y2 - y1) - cy;
    final double ay = 1.0 - cy - by;

    double sampleX(double t) => ((ax * t + bx) * t + cx) * t;
    double sampleDX(double t) => (3.0 * ax * t + 2.0 * bx) * t + cx;
    double sampleY(double t) => ((ay * t + by) * t + cy) * t;

    // Fast Newton-Raphson iterations
    double t = x;
    for (int i = 0; i < 6; i++) {
      final double err = sampleX(t) - x;
      if (err.abs() < 1e-5) return sampleY(t);
      final double d = sampleDX(t);
      if (d.abs() < 1e-6) break;
      t = (t - err / d).clamp(0.0, 1.0);
    }

    // Bisection fallback for steep curves
    double lo = 0.0, hi = 1.0;
    t = x;
    for (int i = 0; i < 12; i++) {
      final double cur = sampleX(t);
      if ((cur - x).abs() < 1e-5) break;
      if (cur < x) {
        lo = t;
      } else {
        hi = t;
      }
      t = (lo + hi) * 0.5;
    }
    return sampleY(t);
  }
}

/// Mutable evaluated transform & opacity modifier for a single run of a
/// multi-run [TextConfigData] (Rive `TextModifierGroup` + `TextModifierRange`).
final class EvaluatedTextRunModifier {
  /// Creates an identity [EvaluatedTextRunModifier].
  EvaluatedTextRunModifier();

  /// Horizontal offset delta in artboard units.
  double dx = 0.0;

  /// Vertical offset delta in artboard units.
  double dy = 0.0;

  /// Horizontal scale factor around the run's baseline center.
  double scaleX = 1.0;

  /// Vertical scale factor around the run's baseline center.
  double scaleY = 1.0;

  /// Rotation in radians around the run's baseline center.
  double rotation = 0.0;

  /// Run opacity multiplier in `[0.0, 1.0]`.
  double opacity = 1.0;

  /// Whether this modifier is currently an identity transform.
  bool get isIdentity =>
      dx.abs() < 1e-4 &&
      dy.abs() < 1e-4 &&
      (scaleX - 1.0).abs() < 1e-4 &&
      (scaleY - 1.0).abs() < 1e-4 &&
      rotation.abs() < 1e-4 &&
      (opacity - 1.0).abs() < 1e-4;
}

/// Per-instance runtime state for a live nested precomp or `ArtboardList` item.
final class NestedPrecompRuntime {
  /// Creates a [NestedPrecompRuntime].
  NestedPrecompRuntime({
    required this.targetCompositionIndex,
    required this.evaluator,
    required this.runner,
    this.listIndex = 0,
    this.isSimpleAnimation = false,
  });

  /// Target composition index rendered for this instance.
  final int targetCompositionIndex;

  /// Isolated evaluator for this precomp instance.
  final AnimationEvaluator evaluator;

  /// Live child state machine runner.
  final StateMachineRunner runner;

  /// 0-based item index when instantiated by an `ArtboardList`.
  final int listIndex;

  /// Whether this nested instance drives a synthesized simple-animation runner
  /// controlled by `speed` and `isPlaying` inputs.
  final bool isSimpleAnimation;
}

/// Interactive runtime execution engine for a [StateMachineData].
final class StateMachineRunner {
  /// Maximum number of unread Rive Events retained in the pending queue before
  /// the oldest unread events are dropped.
  static const int maxPendingEvents = 256;

  /// Creates a [StateMachineRunner] for [machine] inside [data].
  ///
  /// Optional [isNestedSimpleAnimation] overrides structural detection of
  /// synthesized nested simple-animation drivers (`speed`/`isPlaying` inputs).
  /// Optional [joystickAxisInputIndices] explicitly marks input indices whose
  /// single-child [StateKind.blendDirect] states scrub timelines in `[-1, 1]`.
  StateMachineRunner(
    this.data,
    this.machine, {
    int? stateMachineIndex,
    this.vmRuntime,
    this.vmContext,
    this.listIndex = 0,
    bool? isNestedSimpleAnimation,
    Set<int>? joystickAxisInputIndices,
  })  : stateMachineIndex =
            stateMachineIndex ?? data.stateMachines.indexOf(machine),
        isNestedSimpleAnimation = isNestedSimpleAnimation ??
            _detectNestedSimpleAnimation(
              data,
              machine,
              stateMachineIndex ?? data.stateMachines.indexOf(machine),
            ) {
    for (int i = 0; i < machine.inputs.length; i++) {
      final StateMachineInputData inp = machine.inputs[i];
      final String name = data.stringAt(inp.nameId) ?? 'input_$i';
      _inputIndexByName[name] = i;
      _boolValues.add(inp.defaultBool);
      _numberValues.add(inp.defaultNumber);
      _triggers.add(false);
    }
    if (this.isNestedSimpleAnimation) {
      int spdIdx = -1;
      int playIdx = -1;
      for (int i = 0; i < machine.inputs.length; i++) {
        final StateMachineInputData inp = machine.inputs[i];
        if (spdIdx < 0 && inp.kind == StateMachineInputKind.number) {
          spdIdx = i;
        } else if (playIdx < 0 && inp.kind == StateMachineInputKind.boolean) {
          playIdx = i;
        }
      }
      _nestedSimpleSpeedInputIndex = spdIdx;
      _nestedSimplePlayingInputIndex = playIdx;
    }
    if (data.vmTransitionConditions.isNotEmpty && this.stateMachineIndex >= 0) {
      for (int ci = 0; ci < data.vmTransitionConditions.length; ci++) {
        final VmTransitionConditionData vc = data.vmTransitionConditions[ci];
        if (vc.stateMachineIndex == this.stateMachineIndex) {
          _vmCondsByLayerTrans.putIfAbsent((vc.layerIndex, vc.transitionIndex),
              () => <(int, VmTransitionConditionData)>[]).add((ci, vc));
        }
      }
    }
    if (data.vmListenerActions.isNotEmpty) {
      for (final VmListenerActionData va in data.vmListenerActions) {
        if (va.triggerKind == VmActionTriggerKind.animationEvent) {
          _vmEventActionsByAnim
              .putIfAbsent(va.animationIndex, () => <VmListenerActionData>[])
              .add(va);
        }
      }
    }

    // Build structural joystick axis input metadata once at construction time:
    // 1. Explicit caller-provided `joystickAxisInputIndices`
    // 2. Structural `LiveConstraintKind.joystickHandle` bindings targeting this SM
    // 3. Structural paired `<base>_x` / `<base>_y` numeric inputs on dedicated
    //    `Entry -> single-child blendDirect` layers
    // 4. Backward-compatible fallback for legacy `*_x_blend` / `*_y_blend` names
    final Set<int> joystickAxisInputs = <int>{};
    if (joystickAxisInputIndices != null) {
      for (final int idx in joystickAxisInputIndices) {
        if (idx >= 0 && idx < machine.inputs.length) {
          joystickAxisInputs.add(idx);
          _joystickGroupByInput.putIfAbsent(idx, () => <int>{}).add(idx);
        }
      }
    }
    if (this.stateMachineIndex >= 0) {
      for (final LiveConstraintData lc in data.liveConstraints) {
        if (lc.kind != LiveConstraintKind.joystickHandle ||
            lc.secondaryNodeIndex != this.stateMachineIndex) {
          continue;
        }
        final int xInp = (lc.targetNodeIndex >> 8) & 0xFF;
        final int yInp = lc.targetNodeIndex & 0xFF;
        final Set<int> grp = <int>{};
        if (xInp != 0xFF && xInp < machine.inputs.length) {
          joystickAxisInputs.add(xInp);
          grp.add(xInp);
        }
        if (yInp != 0xFF && yInp < machine.inputs.length) {
          joystickAxisInputs.add(yInp);
          grp.add(yInp);
        }
        for (final int idx in grp) {
          _joystickGroupByInput.putIfAbsent(idx, () => <int>{}).addAll(grp);
        }
      }
    }
    final Map<String, Set<int>> legacyBaseGroups = <String, Set<int>>{};
    for (final MapEntry<String, int> entry in _inputIndexByName.entries) {
      final String nm = entry.key;
      final int idx = entry.value;
      if (machine.inputs[idx].kind != StateMachineInputKind.number) continue;
      if (nm.endsWith('_x') || nm.endsWith('_y')) {
        final String base = nm.substring(0, nm.length - 2);
        final String mate = nm.endsWith('_x') ? '${base}_y' : '${base}_x';
        final int? mateIdx = _inputIndexByName[mate];
        if (mateIdx != null &&
            machine.inputs[mateIdx].kind == StateMachineInputKind.number) {
          final Set<int> grp = <int>{idx, mateIdx};
          _joystickGroupByInput.putIfAbsent(idx, () => <int>{}).addAll(grp);
          _joystickGroupByInput.putIfAbsent(mateIdx, () => <int>{}).addAll(grp);
          // Mark paired numeric axes as structural joystick inputs when driven
          // by a dedicated `Entry -> single-child blendDirect` layer.
          for (final StateMachineLayerData layer in machine.layers) {
            if (_isDedicatedSingleBlendDirectLayer(layer, idx) ||
                _isDedicatedSingleBlendDirectLayer(layer, mateIdx)) {
              joystickAxisInputs.add(idx);
              joystickAxisInputs.add(mateIdx);
              break;
            }
          }
        }
      }
    }
    for (final StateMachineLayerData layer in machine.layers) {
      for (final StateData st in layer.states) {
        if (st.kind != StateKind.blendDirect) continue;
        final String? stName = data.stringAt(st.nameId);
        if (stName != null &&
            (stName.endsWith('_x_blend') || stName.endsWith('_y_blend'))) {
          final String base = stName.substring(0, stName.length - 8);
          final Set<int> grp =
              legacyBaseGroups.putIfAbsent(base, () => <int>{});
          for (final Blend1DChildData child in st.blendChildren) {
            if (child.value >= 0.0) {
              final int inpIdx = child.value.round();
              if (inpIdx >= 0 && inpIdx < machine.inputs.length) {
                joystickAxisInputs.add(inpIdx);
                grp.add(inpIdx);
              }
            }
          }
        }
      }
    }
    for (final Set<int> grp in legacyBaseGroups.values) {
      for (final int idx in grp) {
        _joystickGroupByInput.putIfAbsent(idx, () => <int>{}).addAll(grp);
      }
    }

    for (final StateMachineLayerData layer in machine.layers) {
      int startState = 0;
      for (int i = 0; i < layer.states.length; i++) {
        if (layer.states[i].kind == StateKind.entry) {
          startState = i;
          break;
        }
      }
      _layers.add(
        _LayerRuntime(
          data,
          layer,
          startState,
          joystickAxisInputs,
          _joystickGroupByInput,
        ),
      );
    }
    // Immediately follow entry transitions
    advance(0.0);
  }

  static bool _isDedicatedSingleBlendDirectLayer(
    StateMachineLayerData layer,
    int inputIdx,
  ) {
    if (layer.states.length != 2 || layer.transitions.length != 1) return false;
    final StateTransitionData tr = layer.transitions.first;
    if (tr.conditions.isNotEmpty || tr.hasExitTime) return false;
    if (tr.fromStateIndex < 0 ||
        tr.fromStateIndex >= layer.states.length ||
        tr.toStateIndex < 0 ||
        tr.toStateIndex >= layer.states.length) {
      return false;
    }
    if (layer.states[tr.fromStateIndex].kind != StateKind.entry) return false;
    final StateData dst = layer.states[tr.toStateIndex];
    if (dst.kind != StateKind.blendDirect || dst.blendChildren.length != 1) {
      return false;
    }
    final Blend1DChildData child = dst.blendChildren.first;
    return child.value >= 0.0 && child.value.round() == inputIdx;
  }

  static bool _detectNestedSimpleAnimation(
    VectorAnimationData data,
    StateMachineData machine,
    int stateMachineIndex,
  ) {
    final String? mName = data.stringAt(machine.nameId);
    if (mName != null && mName.startsWith('__nested_simple_')) {
      return true;
    }
    if (machine.layers.length != 1 ||
        machine.listeners.isNotEmpty ||
        machine.inputs.length != 2) {
      return false;
    }
    final StateMachineLayerData layer = machine.layers.first;
    if (layer.states.length != 2 || layer.transitions.length != 1) {
      return false;
    }
    final StateTransitionData tr = layer.transitions.first;
    if (tr.conditions.isNotEmpty || tr.hasExitTime) return false;
    if (tr.fromStateIndex < 0 ||
        tr.fromStateIndex >= layer.states.length ||
        tr.toStateIndex < 0 ||
        tr.toStateIndex >= layer.states.length) {
      return false;
    }
    if (layer.states[tr.fromStateIndex].kind != StateKind.entry ||
        layer.states[tr.toStateIndex].kind != StateKind.animation) {
      return false;
    }
    final bool hasSpeedInput =
        machine.inputs[0].kind == StateMachineInputKind.number &&
            data.stringAt(machine.inputs[0].nameId) == 'speed';
    final bool hasPlayingInput =
        machine.inputs[1].kind == StateMachineInputKind.boolean &&
            data.stringAt(machine.inputs[1].nameId) == 'isPlaying';
    if (!hasSpeedInput || !hasPlayingInput) return false;
    return stateMachineIndex >= 0 &&
        data.nestedStateMachines.any(
          (NestedStateMachineData nsm) =>
              nsm.targetStateMachineIndex == stateMachineIndex,
        );
  }

  /// Owning animation data.
  final VectorAnimationData data;

  /// State machine schema.
  final StateMachineData machine;

  /// Index of [machine] within `data.stateMachines`.
  final int stateMachineIndex;

  /// Whether this runner acts as a nested simple-animation driver whose `dt`
  /// is scaled by its numeric `speed` input and gated by its boolean
  /// `isPlaying` input.
  final bool isNestedSimpleAnimation;

  int _nestedSimpleSpeedInputIndex = -1;
  int _nestedSimplePlayingInputIndex = -1;

  /// Optional live ViewModel runtime for VM transition conditions & actions.
  final ViewModelRuntime? vmRuntime;

  /// Optional bound ViewModel instance for this state machine's composition.
  final LiveViewModelInstance? vmContext;

  /// 0-based `ArtboardList` item index (for `Counter > List Index` conditions).
  final int listIndex;

  final Map<(int layerIdx, int trIdx),
          List<(int condKey, VmTransitionConditionData)>> _vmCondsByLayerTrans =
      <(int, int), List<(int, VmTransitionConditionData)>>{};
  final Map<int, List<VmListenerActionData>> _vmEventActionsByAnim =
      <int, List<VmListenerActionData>>{};
  final Map<int, double> _prevVmNumbers = <int, double>{};
  final Map<int, double> _lastAnimFrameByLayer = <int, double>{};
  List<_LayerSamplePair> _lastLayerPairs = const <_LayerSamplePair>[];

  /// Sets an input directly by numeric index (used for `NestedNumber`/`NestedBool`).
  void setInputByIndex(
    int inputIndex, {
    double? numberValue,
    bool? boolValue,
  }) {
    if (inputIndex < 0 || inputIndex >= machine.inputs.length) return;
    switch (machine.inputs[inputIndex].kind) {
      case StateMachineInputKind.number:
        if (numberValue != null) _numberValues[inputIndex] = numberValue;
      case StateMachineInputKind.boolean:
        if (boolValue != null) _boolValues[inputIndex] = boolValue;
      case StateMachineInputKind.trigger:
        if (boolValue == true) _triggers[inputIndex] = true;
    }
  }

  final Map<String, int> _inputIndexByName = <String, int>{};
  final List<bool> _boolValues = <bool>[];
  final List<double> _numberValues = <double>[];
  final List<bool> _triggers = <bool>[];
  final Set<String> _userControlledJoysticks = <String>{};
  final Map<int, Set<int>> _joystickGroupByInput = <int, Set<int>>{};
  final Set<int> _userControlledJoystickInputs = <int>{};
  final List<_LayerRuntime> _layers = <_LayerRuntime>[];
  List<(int, double, double)> _lastSamples = const <(int, double, double)>[];
  List<bool> _lastSampleAdditive = const <bool>[];
  bool _hasAdditiveSamples = false;
  int _crossfadeGeneration = 0;

  /// Monotonic counter incremented whenever any layer begins a crossfade.
  int get crossfadeGeneration => _crossfadeGeneration;

  /// Whether any layer is currently executing a timed crossfade transition.
  bool get hasActiveCrossfade {
    for (final _LayerRuntime lr in _layers) {
      if (lr.blendDuration > 0.0) return true;
    }
    return false;
  }

  /// Whether layer [layerIndex] is currently stopped in a [StateKind.exit]
  /// state with no active crossfade.
  bool isLayerExited(int layerIndex) {
    if (layerIndex < 0 || layerIndex >= _layers.length) return false;
    final _LayerRuntime lr = _layers[layerIndex];
    return lr.blendDuration <= 0.0 &&
        lr.currentStateIndex >= 0 &&
        lr.currentStateIndex < lr.layer.states.length &&
        lr.layer.states[lr.currentStateIndex].kind == StateKind.exit;
  }

  /// Whether all layers of this state machine are currently in [StateKind.exit]
  /// with no active crossfade.
  bool get isExited {
    if (_layers.isEmpty) return false;
    for (int i = 0; i < _layers.length; i++) {
      if (!isLayerExited(i)) return false;
    }
    return true;
  }

  /// Clip indices targeted by the incoming state of any currently crossfading
  /// layer (for Rive `AnimationReset`-style pre-blend restoration).
  Iterable<int> get crossfadeTargetClipIndices sync* {
    for (final _LayerRuntime lr in _layers) {
      if (lr.blendDuration <= 0.0) continue;
      if (lr.currentStateIndex < 0 ||
          lr.currentStateIndex >= lr.layer.states.length) {
        continue;
      }
      final StateData st = lr.layer.states[lr.currentStateIndex];
      if (st.kind == StateKind.animation &&
          st.animationIndex < data.animations.length) {
        yield st.animationIndex;
      } else if (st.kind == StateKind.blend1D ||
          st.kind == StateKind.blendDirect) {
        for (final Blend1DChildData c in st.blendChildren) {
          if (c.animationIndex < data.animations.length) {
            yield c.animationIndex;
          }
        }
      }
    }
  }

  /// Most recent `(animationIndex, frame, weight)` blend tuples emitted by
  /// [advance].
  List<(int, double, double)> get lastSamples => _lastSamples;

  /// All declared input names in declaration order.
  List<String> get inputNames => _inputIndexByName.keys.toList(growable: false);

  /// Sets a boolean input by [name].
  void setBool(String name, bool value) {
    final int? idx = _inputIndexByName[name];
    if (idx != null) _boolValues[idx] = value;
  }

  /// Gets the current boolean value of input [name].
  bool? getBool(String name) {
    final int? idx = _inputIndexByName[name];
    return idx != null ? _boolValues[idx] : null;
  }

  /// Whether any 2D joystick input has been explicitly set by user interaction
  /// since this runner was created.
  bool get hasUserControlledJoystick =>
      _userControlledJoysticks.isNotEmpty ||
      _userControlledJoystickInputs.isNotEmpty;

  /// Sets a numeric input by [name].
  void setNumber(String name, double value) {
    final int? idx = _inputIndexByName[name];
    if (idx != null) {
      _numberValues[idx] = value;
      final Set<int>? grp = _joystickGroupByInput[idx];
      if (grp != null) {
        _userControlledJoystickInputs.addAll(grp);
      }
      if (name.endsWith('_x') || name.endsWith('_y')) {
        _userControlledJoysticks.add(name.substring(0, name.length - 2));
      }
    }
  }

  /// Gets the current numeric value of input [name].
  double? getNumber(String name) {
    final int? idx = _inputIndexByName[name];
    return idx != null ? _numberValues[idx] : null;
  }

  /// Sets a 2D joystick's `(x, y)` numeric inputs (`${name}_x`, `${name}_y`).
  void setJoystick(String name, double x, double y) {
    setNumber('${name}_x', x.clamp(-1.0, 1.0));
    setNumber('${name}_y', y.clamp(-1.0, 1.0));
  }

  /// Fires a one-shot trigger input by [name].
  void fireTrigger(String name) {
    final int? idx = _inputIndexByName[name];
    if (idx != null) _triggers[idx] = true;
  }

  /// Returns the name of the currently active state on layer 0, if any.
  String? get activeStateName {
    if (_layers.isEmpty) return null;
    final _LayerRuntime lr = _layers.first;
    if (lr.currentStateIndex < 0 ||
        lr.currentStateIndex >= lr.layer.states.length) {
      return null;
    }
    return data.stringAt(lr.layer.states[lr.currentStateIndex].nameId);
  }

  /// Returns the active state names across all layers (deduplicating repeated
  /// names and skipping Entry/Any/Exit placeholder states when real states are
  /// active).
  List<String> get activeStateNames {
    final List<String> names = <String>[];
    for (final _LayerRuntime lr in _layers) {
      if (lr.currentStateIndex < 0 ||
          lr.currentStateIndex >= lr.layer.states.length) {
        continue;
      }
      final StateData st = lr.layer.states[lr.currentStateIndex];
      if (st.kind == StateKind.entry ||
          st.kind == StateKind.any ||
          st.kind == StateKind.exit) {
        continue;
      }
      final String? nm = data.stringAt(st.nameId);
      if (nm != null && nm.isNotEmpty && !names.contains(nm)) {
        names.add(nm);
      }
    }
    if (names.isEmpty) {
      final String? first = activeStateName;
      if (first != null && first.isNotEmpty) names.add(first);
    }
    return names;
  }

  /// Optional callback invoked when a listener targets a child nested state
  /// machine input (`nestedPrecompNodeIndex != kNoResourceId`).
  void Function(int precompNodeIndex, StateMachineListenerData listener)?
      onNestedInputChange;

  /// Optional callback invoked immediately whenever a Rive Event
  /// (`ListenerFireEvent`) is fired on this state machine.
  void Function(String eventName)? onEvent;

  final List<String> _pendingFiredEvents = <String>[];

  /// Whether any Rive Events (`ListenerFireEvent`) were fired since the last drain.
  bool get hasPendingFiredEvents => _pendingFiredEvents.isNotEmpty;

  /// Drains and returns all pending Rive Event names fired on this state
  /// machine since the last drain.
  List<String> drainPendingEvents() {
    if (_pendingFiredEvents.isEmpty) return const <String>[];
    final List<String> out = List<String>.of(_pendingFiredEvents);
    _pendingFiredEvents.clear();
    return out;
  }

  /// Drains all pending Rive Event names fired on this state machine.
  ///
  /// Equivalent to [drainPendingEvents].
  List<String> drainFiredEvents() => drainPendingEvents();

  void _recordFiredEvent(String evName) {
    onEvent?.call(evName);
    if (_pendingFiredEvents.length >= maxPendingEvents) {
      _pendingFiredEvents.removeAt(0);
    }
    _pendingFiredEvents.add(evName);
  }

  void _fireRiveEvent(String evName, {int depth = 0}) {
    _recordFiredEvent(evName);
    if (depth < 4) {
      handleNestedEvent(0, evName, eventDepth: depth + 1);
    }
  }

  void _fireEventIds(List<int> nameIds, {int depth = 0}) {
    for (final int id in nameIds) {
      if (id == kNoResourceId) continue;
      final String? evName = data.stringAt(id);
      if (evName != null && evName.isNotEmpty) {
        _fireRiveEvent(evName, depth: depth);
      }
    }
  }

  bool _nestedSmPrecompMatches(int nsmIdx, int precompNodeIndex) {
    if (nsmIdx < 0 || nsmIdx >= data.nestedStateMachines.length) return false;
    final NestedStateMachineData nsm = data.nestedStateMachines[nsmIdx];
    return nsm.compositionIndex == machine.compositionIndex &&
        nsm.precompNodeIndex == precompNodeIndex;
  }

  /// Applies a [StateMachineListenerData] input mutation to this runner.
  void applyListenerAction(
    StateMachineListenerData l, {
    int eventDepth = 0,
  }) {
    if (l.fireEventNameId != kNoResourceId) {
      final String? evName = data.stringAt(l.fireEventNameId);
      if (evName != null && evName.isNotEmpty) {
        _fireRiveEvent(evName, depth: eventDepth);
      }
    }
    if (l.nestedPrecompNodeIndex != kNoResourceId) {
      onNestedInputChange?.call(l.nestedPrecompNodeIndex, l);
      return;
    }
    if (l.inputIndex >= machine.inputs.length) return;
    switch (machine.inputs[l.inputIndex].kind) {
      case StateMachineInputKind.boolean:
        _boolValues[l.inputIndex] =
            l.toggleBool ? !_boolValues[l.inputIndex] : l.boolValue;
      case StateMachineInputKind.number:
        _numberValues[l.inputIndex] = l.numberValue;
      case StateMachineInputKind.trigger:
        _triggers[l.inputIndex] = true;
    }
  }

  /// Processes a nested child artboard or same-artboard Rive Event (`eventName`)
  /// emitted from [precompNodeIndex] (`0` for same-artboard root;
  /// `StateMachineListener`, `listenerType = 5`).
  bool handleNestedEvent(
    int precompNodeIndex,
    String eventName, {
    int eventDepth = 0,
    bool bubbleToHost = false,
  }) {
    bool handled = false;
    for (final StateMachineListenerData l in machine.listeners) {
      if (l.listenEventNameId == kNoResourceId) continue;
      if (l.targetNodeIndex == precompNodeIndex &&
          data.stringAt(l.listenEventNameId) == eventName) {
        applyListenerAction(l, eventDepth: eventDepth);
        handled = true;
      }
    }
    final ViewModelRuntime? vm = vmRuntime;
    if (vm != null && data.vmListenerActions.isNotEmpty) {
      for (final VmListenerActionData act in data.vmListenerActions) {
        if (act.triggerKind != VmActionTriggerKind.nestedEvent) continue;
        if (act.stateMachineIndex != stateMachineIndex) continue;
        if (data.stringAt(act.animationIndex) != eventName) continue;
        final bool targetMatches = act.targetNodeIndex == precompNodeIndex ||
            act.targetNodeIndex == kNoResourceId ||
            (act.eventFrame >= 1.0 &&
                _nestedSmPrecompMatches(
                  act.eventFrame.round() - 1,
                  precompNodeIndex,
                ));
        if (targetMatches) {
          vm.executeAction(act, context: vmContext);
          handled = true;
        }
      }
    }
    if (!handled && bubbleToHost) {
      _recordFiredEvent(eventName);
    }
    return handled;
  }

  /// Processes a pointer listener event on [hitNodeIndex].
  void handlePointerEvent(PointerListenerEvent event, int hitNodeIndex) {
    for (final StateMachineListenerData l in machine.listeners) {
      if (l.listenEventNameId != kNoResourceId) continue;
      if (l.targetNodeIndex == hitNodeIndex && l.event == event) {
        applyListenerAction(l);
      }
    }
    final ViewModelRuntime? vm = vmRuntime;
    if (vm != null && data.vmListenerActions.isNotEmpty) {
      for (final VmListenerActionData act in data.vmListenerActions) {
        if (act.triggerKind == VmActionTriggerKind.pointer &&
            act.stateMachineIndex == stateMachineIndex &&
            act.targetNodeIndex == hitNodeIndex &&
            act.pointerEvent == event) {
          vm.executeAction(act, context: vmContext);
        }
      }
    }
  }

  bool _hasRetriggerableGuard(
    StateTransitionData tr,
    List<(int, VmTransitionConditionData)>? vmConds,
  ) {
    if (tr.hasExitTime) return true;
    for (final TransitionConditionData c in tr.conditions) {
      if (c.inputIndex < machine.inputs.length &&
          machine.inputs[c.inputIndex].kind == StateMachineInputKind.trigger) {
        return true;
      }
    }
    if (vmConds != null) {
      for (final (int _, VmTransitionConditionData vc) in vmConds) {
        if (vc.kind == VmConditionKind.triggerFired ||
            vc.kind == VmConditionKind.numberChanged) {
          return true;
        }
      }
    }
    return false;
  }

  static bool _didPeriodicIntervalCross(
    double start,
    double end,
    double period,
    double offset, {
    required bool includeStart,
  }) {
    if (period <= 1e-6) return false;
    final int kHi = ((end + 1e-6 - offset) / period).floor();
    if (kHi < 0) return false;
    final double hit = kHi * period + offset;
    return includeStart ? (hit >= start - 1e-6) : (hit > start + 1e-6);
  }

  static bool _didClipCrossEventFrame(
    AnimationClipData clip,
    double startTimeSec,
    double endTimeSec,
    double eventFrame, {
    required double stateSpeed,
    required bool isFirstStep,
  }) {
    final double dur = clip.durationFrames;
    final double effSpeed = clip.speed * stateSpeed;
    if (clip.fps <= 0.0 || effSpeed.abs() <= 1e-6) return false;
    if (dur <= 1e-6) {
      return isFirstStep && (eventFrame - clip.inPoint).abs() <= 1e-4;
    }
    final double evRel = eventFrame - clip.inPoint;
    if (evRel < -1e-4 || evRel > dur + 1e-4) return false;
    final double clampedEv = evRel.clamp(0.0, dur);
    final double absSpeed = effSpeed.abs();
    final double dist0 = math.max(0.0, startTimeSec) * clip.fps * absSpeed;
    final double dist1 = math.max(0.0, endTimeSec) * clip.fps * absSpeed;
    if (dist1 < dist0 - 1e-9) return false;

    if (effSpeed > 0.0) {
      return switch (clip.loopMode) {
        AnimationLoopMode.oneShot => () {
            final double d0 = dist0.clamp(0.0, dur);
            final double d1 = dist1.clamp(0.0, dur);
            return isFirstStep
                ? (clampedEv >= d0 - 1e-6 && clampedEv <= d1 + 1e-6)
                : (clampedEv > d0 + 1e-6 && clampedEv <= d1 + 1e-6);
          }(),
        AnimationLoopMode.loop => _didPeriodicIntervalCross(
            dist0,
            dist1,
            dur,
            clampedEv,
            includeStart: isFirstStep,
          ),
        AnimationLoopMode.pingPong => _didPeriodicIntervalCross(
              dist0,
              dist1,
              dur * 2.0,
              clampedEv,
              includeStart: isFirstStep,
            ) ||
            _didPeriodicIntervalCross(
              dist0,
              dist1,
              dur * 2.0,
              dur * 2.0 - clampedEv,
              includeStart: isFirstStep,
            ),
      };
    }

    // Negative effective speed: playback starts at `outPoint` (`evFromEnd = 0`)
    // and advances backward toward `inPoint` (`evFromEnd = dur`).
    final double evFromEnd = dur - clampedEv;
    return switch (clip.loopMode) {
      AnimationLoopMode.oneShot => () {
          final double d0 = dist0.clamp(0.0, dur);
          final double d1 = dist1.clamp(0.0, dur);
          return isFirstStep
              ? (evFromEnd >= d0 - 1e-6 && evFromEnd <= d1 + 1e-6)
              : (evFromEnd > d0 + 1e-6 && evFromEnd <= d1 + 1e-6);
        }(),
      AnimationLoopMode.loop => _didPeriodicIntervalCross(
          dist0,
          dist1,
          dur,
          evFromEnd,
          includeStart: isFirstStep,
        ),
      AnimationLoopMode.pingPong => _didPeriodicIntervalCross(
            dist0,
            dist1,
            dur * 2.0,
            evFromEnd,
            includeStart: isFirstStep,
          ) ||
          _didPeriodicIntervalCross(
            dist0,
            dist1,
            dur * 2.0,
            dur + clampedEv,
            includeStart: isFirstStep,
          ),
    };
  }

  /// Advances all layers by [dtSeconds] and returns `(animIndex, frame, weight)`
  /// tuples to blend into the scene graph.
  List<(int, double, double)> advance(double dtSeconds) {
    if (isNestedSimpleAnimation) {
      final bool playing = _nestedSimplePlayingInputIndex >= 0
          ? _boolValues[_nestedSimplePlayingInputIndex]
          : true;
      final double spd = _nestedSimpleSpeedInputIndex >= 0
          ? _numberValues[_nestedSimpleSpeedInputIndex]
          : 1.0;
      dtSeconds = playing ? dtSeconds * spd : 0.0;
    }
    final List<(int, double, double)> out = <(int, double, double)>[];
    final List<bool> outAdditive = <bool>[];
    final List<(int, double, double)> deferredJoysticks =
        <(int, double, double)>[];
    final List<bool> deferredAdditive = <bool>[];
    final List<_LayerSamplePair> pairs = <_LayerSamplePair>[];
    final List<_LayerSamplePair> deferredPairs = <_LayerSamplePair>[];
    bool hasAnyAdditive = false;

    for (int li = 0; li < _layers.length; li++) {
      final _LayerRuntime lr = _layers[li];
      final double prevTime = lr.stateTimeSeconds;
      final bool inSteadyExit = lr.blendDuration <= 0.0 &&
          lr.currentStateIndex >= 0 &&
          lr.currentStateIndex < lr.layer.states.length &&
          lr.layer.states[lr.currentStateIndex].kind == StateKind.exit;
      if (!inSteadyExit) {
        lr.stateTimeSeconds += dtSeconds;
      }
      double spilledTime = 0.0;
      if (lr.currentStateIndex >= 0 &&
          lr.currentStateIndex < lr.layer.states.length) {
        final StateData curSt = lr.layer.states[lr.currentStateIndex];
        if (curSt.kind == StateKind.animation &&
            curSt.animationIndex < data.animations.length) {
          final AnimationClipData clip = data.animations[curSt.animationIndex];
          final double effSpeed = clip.speed * curSt.speed;
          final double absSpeed = effSpeed.abs();
          if (clip.loopMode == AnimationLoopMode.oneShot &&
              clip.fps > 0 &&
              absSpeed > 1e-6) {
            final double durSec = clip.durationFrames / (clip.fps * absSpeed);
            if (prevTime < durSec && lr.stateTimeSeconds > durSec) {
              spilledTime = lr.stateTimeSeconds - durSec;
              if (spilledTime < 0.0) spilledTime = 0.0;
            }
          }
          // Fire timeline callback events (`KeyFrameCallback`, `tk=171`) and
          // ViewModel animation-event actions when clip crosses event frames.
          final List<VmListenerActionData>? evActs =
              _vmEventActionsByAnim[curSt.animationIndex];
          final bool hasTimelineEvents = clip.events.isNotEmpty;
          final bool hasVmActs = evActs != null && vmRuntime != null;
          if ((hasTimelineEvents || hasVmActs) && dtSeconds > 0.0) {
            final bool isFirstStep = !_lastAnimFrameByLayer.containsKey(li);
            final double startT = isFirstStep ? 0.0 : prevTime;
            if (hasTimelineEvents) {
              for (final AnimationEventData ev in clip.events) {
                if (_didClipCrossEventFrame(
                  clip,
                  startT,
                  lr.stateTimeSeconds,
                  ev.frame,
                  stateSpeed: curSt.speed,
                  isFirstStep: isFirstStep,
                )) {
                  final String? evName = data.stringAt(ev.nameId);
                  if (evName != null && evName.isNotEmpty) {
                    _fireRiveEvent(evName);
                  }
                }
              }
            }
            if (hasVmActs) {
              for (final VmListenerActionData act in evActs) {
                if (_didClipCrossEventFrame(
                  clip,
                  startT,
                  lr.stateTimeSeconds,
                  act.eventFrame,
                  stateSpeed: curSt.speed,
                  isFirstStep: isFirstStep,
                )) {
                  vmRuntime!.executeAction(act, context: vmContext);
                }
              }
            }
            _lastAnimFrameByLayer[li] = _mapTimeToClipFrame(
              clip,
              lr.stateTimeSeconds,
              stateSpeed: curSt.speed,
            );
          }
        }
      }
      if (lr.blendDuration > 0.0) {
        lr.blendElapsed += dtSeconds;
        // Accumulate transition mix in float32 matching Rive C++
        // `StateMachineInstance::advance` (`m_mix = min(1.0f, m_mix + dt / dur)`).
        _f32Scratch[0] = dtSeconds;
        final double dtF32 = _f32Scratch[0];
        _f32Scratch[0] = lr.blendDuration;
        final double durF32 = _f32Scratch[0];
        _f32Scratch[0] = dtF32 / durF32;
        final double stepF32 = _f32Scratch[0];
        _f32Scratch[0] = lr.blendMix + stepF32;
        lr.blendMix = _f32Scratch[0];
        if (lr.blendMix >= 1.0) {
          lr.previousStateIndex = -1;
          lr.blendDuration = 0.0;
          lr.blendElapsed = 0.0;
          lr.blendMix = 0.0;
          lr.blendHasCubic = false;
          lr.blendHasElastic = false;
          if (lr.pendingTransitionEndEventNameIds.isNotEmpty) {
            final List<int> endEvs = lr.pendingTransitionEndEventNameIds;
            lr.pendingTransitionEndEventNameIds = const <int>[];
            _fireEventIds(endEvs);
          }
        }
      }

      // Evaluate outgoing transitions from AnyState first, then current state,
      // chaining immediate transitions just like Rive `LayerController.apply`
      // (ignoring trigger conditions on chained hops `hop > 0`).
      for (int hop = 0; hop < 8; hop++) {
        if (lr.blendDuration > 0.0 && !lr.blendAllowEarlyExit) break;
        final bool ignoreTriggers = hop > 0;
        final StateKind curKind = (lr.currentStateIndex >= 0 &&
                lr.currentStateIndex < lr.layer.states.length)
            ? lr.layer.states[lr.currentStateIndex].kind
            : StateKind.entry;

        StateTransitionData? chosen;
        for (int pass = 0; pass < 2 && chosen == null; pass++) {
          final bool checkAny = pass == 0;
          for (int trIdx = 0; trIdx < lr.layer.transitions.length; trIdx++) {
            final StateTransitionData tr = lr.layer.transitions[trIdx];
            final bool isAny = tr.fromStateIndex < lr.layer.states.length &&
                lr.layer.states[tr.fromStateIndex].kind == StateKind.any;
            if (checkAny != isAny) continue;
            final List<(int, VmTransitionConditionData)>? vmConds =
                _vmCondsByLayerTrans[(li, trIdx)];
            final bool isSelfTarget = tr.toStateIndex == lr.currentStateIndex;
            final bool fromMatches;
            if (checkAny) {
              fromMatches = !isSelfTarget ||
                  (hop == 0 && _hasRetriggerableGuard(tr, vmConds));
            } else {
              fromMatches = tr.fromStateIndex == lr.currentStateIndex &&
                  (!isSelfTarget ||
                      hop == 0 ||
                      _hasRetriggerableGuard(tr, vmConds));
            }
            if (!fromMatches) continue;

            if (tr.hasExitTime) {
              if (!_exitTimeMet(lr, prevTime, tr.exitTimeNormalized)) continue;
            }
            if (!_conditionsMet(
              tr.conditions,
              ignoreTriggers: ignoreTriggers,
            )) {
              continue;
            }
            if (vmConds != null) {
              if (vmRuntime == null) continue;
              bool allVmOk = true;
              for (final (int cKey, VmTransitionConditionData vc) in vmConds) {
                if (!vmRuntime!.evaluateCondition(
                  vc,
                  ignoreTriggers: ignoreTriggers,
                  context: vmContext,
                  listIndex: listIndex,
                  prevNumberCache: _prevVmNumbers,
                  conditionKey: cKey,
                )) {
                  allVmOk = false;
                  break;
                }
              }
              if (!allVmOk) continue;
            }
            chosen = tr;
            break;
          }
        }
        if (chosen == null) break;
        _lastAnimFrameByLayer.remove(li);

        final int exitingStateIdx = lr.currentStateIndex;
        if (exitingStateIdx >= 0 && exitingStateIdx < lr.layer.states.length) {
          final StateData oldSt = lr.layer.states[exitingStateIdx];
          if (oldSt.exitEventNameIds.isNotEmpty) {
            _fireEventIds(oldSt.exitEventNameIds);
          }
        }
        if (chosen.startEventNameIds.isNotEmpty) {
          _fireEventIds(chosen.startEventNameIds);
        }

        final bool canCrossfade = curKind != StateKind.any &&
            curKind != StateKind.exit &&
            chosen.durationSeconds > 1e-4;
        if (canCrossfade) {
          lr.previousStateIndex = lr.currentStateIndex;
          lr.previousStateTime = lr.stateTimeSeconds;
          lr.blendDuration = chosen.durationSeconds;
          lr.blendElapsed = 0.0;
          lr.blendMix = 0.0;
          lr.blendAllowEarlyExit = chosen.enableEarlyExit;
          lr.blendHasCubic = chosen.hasCubicEasing;
          lr.blendHasElastic = chosen.hasElasticEasing;
          lr.blendX1 = chosen.easingX1;
          lr.blendY1 = chosen.easingY1;
          lr.blendX2 = chosen.easingX2;
          lr.blendY2 = chosen.easingY2;
          lr.pendingTransitionEndEventNameIds = chosen.endEventNameIds;
          _crossfadeGeneration++;
        } else {
          lr.previousStateIndex = -1;
          lr.blendDuration = 0.0;
          lr.blendElapsed = 0.0;
          lr.blendMix = 0.0;
          lr.blendAllowEarlyExit = false;
          lr.blendHasCubic = false;
          lr.blendHasElastic = false;
          lr.pendingTransitionEndEventNameIds = const <int>[];
          if (chosen.endEventNameIds.isNotEmpty) {
            _fireEventIds(chosen.endEventNameIds);
          }
        }
        lr.currentStateIndex = chosen.toStateIndex;
        lr.stateTimeSeconds =
            (hop == 0 && curKind == StateKind.animation) ? spilledTime : 0.0;
        spilledTime = 0.0;
        if (lr.currentStateIndex >= 0 &&
            lr.currentStateIndex < lr.layer.states.length) {
          final StateData enteredSt = lr.layer.states[lr.currentStateIndex];
          if (enteredSt.enterEventNameIds.isNotEmpty) {
            _fireEventIds(enteredSt.enterEventNameIds);
          }
          if (enteredSt.kind == StateKind.exit) {
            lr.stateTimeSeconds = 0.0;
            break;
          }
        }
      }

      final double rawWeight =
          lr.blendDuration > 0.0 ? lr.blendMix.clamp(0.0, 1.0) : 1.0;
      final double curWeight = lr.blendDuration > 0.0
          ? (lr.blendHasElastic
              ? _evalRiveElastic(
                  rawWeight,
                  lr.blendX1.round(),
                  lr.blendY1,
                  lr.blendX2,
                )
              : lr.blendHasCubic
                  ? AnimationEvaluator.solveCubicBezierY(
                      rawWeight,
                      lr.blendX1,
                      lr.blendY1,
                      lr.blendX2,
                      lr.blendY2,
                    )
                  : rawWeight)
          : 1.0;

      List<(int, double, double)> targetOut = out;
      List<bool> targetOutAdditive = outAdditive;
      if (lr.currentStateIndex >= 0 &&
          lr.currentStateIndex < lr.isJoystickAxisState.length &&
          lr.isJoystickAxisState[lr.currentStateIndex]) {
        final Set<int>? jInputs = lr.joystickStateInputs[lr.currentStateIndex];
        if (jInputs != null &&
            jInputs.any(_userControlledJoystickInputs.contains)) {
          // Once the user interacts with a joystick, apply both of its axis
          // mixers AFTER regular animation layers so interactive dragging
          // overrides any keyframed joystick loop (e.g. Coyote).
          targetOut = deferredJoysticks;
          targetOutAdditive = deferredAdditive;
        }
      }

      final List<(int, double, double)> layerPrev = <(int, double, double)>[];
      final List<bool> layerPrevAdd = <bool>[];
      final List<(int, double, double)> layerCur = <(int, double, double)>[];
      final List<bool> layerCurAdd = <bool>[];
      if (lr.previousStateIndex >= 0 && rawWeight < 1.0) {
        _emitStateSamples(
          lr,
          lr.previousStateIndex,
          lr.previousStateTime + lr.blendElapsed,
          1.0,
          layerPrev,
          layerPrevAdd,
        );
        targetOut.addAll(layerPrev);
        targetOutAdditive.addAll(layerPrevAdd);
        if (layerPrevAdd.any((bool b) => b)) hasAnyAdditive = true;
      }
      if (lr.currentStateIndex >= 0 &&
          lr.currentStateIndex < lr.layer.states.length) {
        _emitStateSamples(
          lr,
          lr.currentStateIndex,
          lr.stateTimeSeconds,
          curWeight,
          layerCur,
          layerCurAdd,
          allowZeroWeight: lr.blendDuration > 0.0,
        );
        targetOut.addAll(layerCur);
        targetOutAdditive.addAll(layerCurAdd);
        if (layerCurAdd.any((bool b) => b)) hasAnyAdditive = true;
      }
      if (layerPrev.isNotEmpty || layerCur.isNotEmpty) {
        final _LayerSamplePair pair = _LayerSamplePair(
          layerPrev,
          layerCur,
          curWeight,
          prevAdditive: layerPrevAdd,
          curAdditive: layerCurAdd,
        );
        if (identical(targetOut, deferredJoysticks)) {
          deferredPairs.add(pair);
        } else {
          pairs.add(pair);
        }
      }
    }

    if (deferredJoysticks.isNotEmpty) {
      out.addAll(deferredJoysticks);
      outAdditive.addAll(deferredAdditive);
    }
    if (deferredPairs.isNotEmpty) {
      pairs.addAll(deferredPairs);
    }
    _lastLayerPairs = pairs;
    _lastSampleAdditive = outAdditive;
    _hasAdditiveSamples = hasAnyAdditive;

    // Reset one-shot triggers after all layers consume them
    for (int i = 0; i < _triggers.length; i++) {
      _triggers[i] = false;
    }

    _lastSamples = out;
    return out;
  }

  bool _exitTimeMet(
    _LayerRuntime lr,
    double prevTime,
    double exitTimeNormalized,
  ) {
    if (lr.currentStateIndex < 0 ||
        lr.currentStateIndex >= lr.layer.states.length) {
      return true;
    }
    final StateData st = lr.layer.states[lr.currentStateIndex];
    int animIdx = -1;
    if (st.kind == StateKind.animation &&
        st.animationIndex < data.animations.length) {
      animIdx = st.animationIndex;
    } else if (st.kind == StateKind.blendDirect ||
        st.kind == StateKind.blend1D) {
      if (st.animationIndex < data.animations.length) {
        animIdx = st.animationIndex;
      } else if (st.blendChildren.isNotEmpty) {
        // Fallback when binary codec did not store blend state's exit clip:
        // pick the child animation with the longest duration (matching Rive's
        // primary timeline driver, e.g. `Determinate` in `rive_liquid_download`).
        double bestDur = -1.0;
        for (final Blend1DChildData c in st.blendChildren) {
          if (c.animationIndex >= data.animations.length) continue;
          final AnimationClipData cand = data.animations[c.animationIndex];
          final double d = cand.fps > 0 ? cand.durationFrames / cand.fps : 0.0;
          if (d > bestDur) {
            bestDur = d;
            animIdx = c.animationIndex;
          }
        }
      }
    }
    if (animIdx < 0 || animIdx >= data.animations.length) return true;
    final AnimationClipData clip = data.animations[animIdx];
    final double absSpeed = (clip.speed * st.speed).abs();
    if (absSpeed <= 1e-6) return exitTimeNormalized <= 1e-6;
    final double durSec =
        clip.fps > 0 ? clip.durationFrames / (clip.fps * absSpeed) : 0.0;
    if (durSec <= 1e-6) return true;
    double exitSec = exitTimeNormalized * durSec;
    if (clip.loopMode != AnimationLoopMode.oneShot && exitSec <= durSec) {
      // Exact Rive `StateTransition.allowed` looping exit-time semantics:
      // anchor `exitSec` to the loop iteration containing `prevTime`.
      final int loopIdx = (prevTime / durSec).floor();
      exitSec += loopIdx * durSec;
    }
    return lr.stateTimeSeconds >= exitSec - 1e-6;
  }

  bool _conditionsMet(
    List<TransitionConditionData> conditions, {
    bool ignoreTriggers = false,
  }) {
    for (final TransitionConditionData c in conditions) {
      if (c.inputIndex >= machine.inputs.length) return false;
      final StateMachineInputData inp = machine.inputs[c.inputIndex];
      switch (inp.kind) {
        case StateMachineInputKind.trigger:
          if (ignoreTriggers || !_triggers[c.inputIndex]) return false;
        case StateMachineInputKind.boolean:
          final bool v = _boolValues[c.inputIndex];
          final bool ok = c.op == ConditionOp.notEqual
              ? v != c.boolValue
              : v == c.boolValue;
          if (!ok) return false;
        case StateMachineInputKind.number:
          final double v = _numberValues[c.inputIndex];
          final bool ok = switch (c.op) {
            ConditionOp.equal => (v - c.numberValue).abs() < 1e-4,
            ConditionOp.notEqual => (v - c.numberValue).abs() >= 1e-4,
            ConditionOp.lessThan => v < c.numberValue,
            ConditionOp.lessThanOrEqual => v <= c.numberValue,
            ConditionOp.greaterThan => v > c.numberValue,
            ConditionOp.greaterThanOrEqual => v >= c.numberValue,
          };
          if (!ok) return false;
      }
    }
    return true;
  }

  static final Float32List _f32Scratch = Float32List(1);

  /// Exact Rive `ElasticEase` (`ElasticInterpolator`, `tk=174`) evaluation.
  /// [easing]: `0 = easeIn`, `1 = easeOut`, `2 = easeInOut`.
  static double _evalRiveElastic(
    double factor,
    int easing,
    double amplitude,
    double period,
  ) {
    if (factor <= 0.0) return 0.0;
    if (factor >= 1.0) return 1.0;
    final double p = period > 1e-5 ? period : 0.5;
    final double s = amplitude < 1.0
        ? p / 4.0
        : p / (2.0 * math.pi) * math.asin(1.0 / amplitude);
    double actualAmp(double time) {
      if (amplitude < 1.0) {
        final double t = s.abs();
        if (time.abs() < t) {
          final double l = time.abs() / t;
          return (amplitude * l) + (1.0 - l);
        }
      }
      return amplitude;
    }

    switch (easing) {
      case 0: // easeIn
        final double t = factor - 1.0;
        final double a = actualAmp(t);
        return -a *
            math.pow(2.0, 10.0 * t) *
            math.sin((-t - s) * (2.0 * math.pi) / p);
      case 2: // easeInOut
        final double t = factor * 2.0 - 1.0;
        final double a = actualAmp(t);
        if (t < 0.0) {
          return -0.5 *
              a *
              math.pow(2.0, 10.0 * t) *
              math.sin((-t - s) * (2.0 * math.pi) / p);
        }
        return 0.5 *
                a *
                math.pow(2.0, -10.0 * t) *
                math.sin((t - s) * (2.0 * math.pi) / p) +
            1.0;
      default: // 1 = easeOut
        final double a = actualAmp(factor);
        return a *
                math.pow(2.0, -10.0 * factor) *
                math.sin((factor - s) * (2.0 * math.pi) / p) +
            1.0;
    }
  }

  void _emitStateSamples(
    _LayerRuntime lr,
    int stateIndex,
    double timeSec,
    double weight,
    List<(int, double, double)> out,
    List<bool> outAdditive, {
    bool allowZeroWeight = false,
  }) {
    if (!allowZeroWeight && weight.abs() <= 1e-4) return;
    final StateData state = lr.layer.states[stateIndex];
    void addSample(int aIdx, double frame, double w, {bool additive = false}) {
      out.add((aIdx, frame, w));
      outAdditive.add(additive);
    }

    switch (state.kind) {
      case StateKind.animation:
        if (state.animationIndex < data.animations.length) {
          final double frame = _mapTimeToClipFrame(
            data.animations[state.animationIndex],
            timeSec,
            stateSpeed: state.speed,
          );
          addSample(state.animationIndex, frame, weight);
        }
      case StateKind.blend1D:
        if (state.blendChildren.isEmpty) return;
        final double val = (state.blendVmPath != null &&
                state.blendVmPath!.isNotEmpty &&
                vmRuntime != null)
            ? vmRuntime!.getNumber(state.blendVmPath!, context: vmContext)
            : (state.blendInputIndex < _numberValues.length
                ? _numberValues[state.blendInputIndex]
                : 0.0);
        // Direct single-axis joystick timeline scrubbing: when a BlendState1D
        // maps an input range `[c0.value, c1.value]` onto a single joystick
        // axis animation, scrub the axis timeline directly instead of linearly
        // interpolating the two endpoint poses.
        if (state.blendChildren.length == 2 &&
            state.blendChildren[0].animationIndex ==
                state.blendChildren[1].animationIndex) {
          final int aIdx = state.blendChildren[0].animationIndex;
          if (aIdx < data.animations.length) {
            final AnimationClipData clip = data.animations[aIdx];
            final double v0 = state.blendChildren[0].value;
            final double v1 = state.blendChildren[1].value;
            final double span = v1 - v0;
            final double norm =
                span.abs() > 1e-6 ? ((val - v0) / span).clamp(0.0, 1.0) : 0.0;
            final double frame = clip.inPoint + clip.durationFrames * norm;
            addSample(aIdx, frame, weight);
          }
          return;
        }
        final List<Blend1DChildData> kids =
            lr.sortedBlendChildren[stateIndex] ?? state.blendChildren;
        if (kids.length == 1 || val <= kids.first.value) {
          final int aIdx = kids.first.animationIndex;
          if (aIdx < data.animations.length) {
            addSample(
              aIdx,
              _mapTimeToClipFrame(
                data.animations[aIdx],
                timeSec,
                stateSpeed: state.speed,
              ),
              weight,
            );
          }
          return;
        }
        if (val >= kids.last.value) {
          final int aIdx = kids.last.animationIndex;
          if (aIdx < data.animations.length) {
            addSample(
              aIdx,
              _mapTimeToClipFrame(
                data.animations[aIdx],
                timeSec,
                stateSpeed: state.speed,
              ),
              weight,
            );
          }
          return;
        }
        for (int i = 0; i < kids.length - 1; i++) {
          if (val >= kids[i].value && val <= kids[i + 1].value) {
            final double span = kids[i + 1].value - kids[i].value;
            final double frac =
                span > 1e-6 ? (val - kids[i].value) / span : 0.0;
            final int a0 = kids[i].animationIndex;
            final int a1 = kids[i + 1].animationIndex;
            if (a0 < data.animations.length) {
              addSample(
                a0,
                _mapTimeToClipFrame(
                  data.animations[a0],
                  timeSec,
                  stateSpeed: state.speed,
                ),
                weight,
              );
            }
            if (a1 < data.animations.length && frac > 1e-4) {
              addSample(
                a1,
                _mapTimeToClipFrame(
                  data.animations[a1],
                  timeSec,
                  stateSpeed: state.speed,
                ),
                weight * frac,
              );
            }
            return;
          }
        }
      case StateKind.blendDirect:
        // Joystick axis layers use their input in `[-1, 1]` to time-sample the
        // axis animation at `(val + 1) / 2 * dur` with full weight (`1.0`),
        // matching Rive `Joystick.apply()`.
        if (lr.isJoystickAxisState[stateIndex]) {
          for (final Blend1DChildData child in state.blendChildren) {
            final int aIdx = child.animationIndex;
            if (aIdx >= data.animations.length) continue;
            final int inpIdx = child.value.round();
            final double raw = (inpIdx >= 0 && inpIdx < _numberValues.length)
                ? _numberValues[inpIdx]
                : 0.0;
            final AnimationClipData clip = data.animations[aIdx];
            final double norm = ((raw.clamp(-1.0, 1.0)) + 1.0) * 0.5;
            final double frame = clip.inPoint + clip.durationFrames * norm;
            addSample(aIdx, frame, weight);
          }
          return;
        }
        // Regular Rive `BlendStateDirect`: each child's mix weight comes from
        // a ViewModel property (`mixVmPath`, `blendSource == 2`), a SM number
        // input (`value >= 0`, `blendSource == 0`), or a static mix value
        // `-(mixPercent + 1)` (`blendSource == 1`).
        final bool isAdditive = state.blendAdditive;
        for (final Blend1DChildData child in state.blendChildren) {
          final int aIdx = child.animationIndex;
          if (aIdx >= data.animations.length) continue;
          double rawMix;
          if (child.mixVmPath != null &&
              child.mixVmPath!.isNotEmpty &&
              vmRuntime != null) {
            rawMix = vmRuntime!.getNumber(child.mixVmPath!, context: vmContext);
          } else if (child.value >= 0.0) {
            final int inpIdx = child.value.round();
            rawMix = (inpIdx >= 0 && inpIdx < _numberValues.length)
                ? _numberValues[inpIdx]
                : 0.0;
          } else {
            rawMix = -(child.value + 1.0);
          }
          final double w =
              isAdditive ? (rawMix / 100.0) : (rawMix / 100.0).clamp(0.0, 1.0);
          if ((w * weight).abs() > 1e-4) {
            addSample(
              aIdx,
              _mapTimeToClipFrame(
                data.animations[aIdx],
                timeSec,
                stateSpeed: state.speed,
              ),
              weight * w,
              additive: isAdditive,
            );
          }
        }
      case StateKind.entry:
      case StateKind.exit:
      case StateKind.any:
        break;
    }
  }

  static double _mapTimeToClipFrame(
    AnimationClipData clip,
    double timeSec, {
    double stateSpeed = 1.0,
  }) {
    final double dur = clip.durationFrames;
    if (dur <= 0.0) return clip.inPoint;
    final double effSpeed = clip.speed * stateSpeed;
    if (effSpeed < 0.0) {
      final double raw = dur + timeSec * clip.fps * effSpeed;
      return switch (clip.loopMode) {
        AnimationLoopMode.oneShot => clip.inPoint + raw.clamp(0.0, dur),
        AnimationLoopMode.loop => clip.inPoint + (((raw % dur) + dur) % dur),
        AnimationLoopMode.pingPong => () {
            final double period = dur * 2.0;
            final double cycle = ((raw % period) + period) % period;
            return clip.inPoint + (cycle <= dur ? cycle : (period - cycle));
          }(),
      };
    }
    final double raw = timeSec * clip.fps * effSpeed;
    return switch (clip.loopMode) {
      AnimationLoopMode.oneShot => clip.inPoint + raw.clamp(0.0, dur),
      AnimationLoopMode.loop => clip.inPoint + (raw % dur),
      AnimationLoopMode.pingPong => () {
          final double cycle = raw % (dur * 2.0);
          return clip.inPoint + (cycle <= dur ? cycle : (dur * 2.0 - cycle));
        }(),
    };
  }
}

final class _LayerSamplePair {
  _LayerSamplePair(
    this.prevSamples,
    this.curSamples,
    this.curWeight, {
    this.prevAdditive = const <bool>[],
    this.curAdditive = const <bool>[],
  });
  final List<(int, double, double)> prevSamples;
  final List<(int, double, double)> curSamples;
  final double curWeight;
  final List<bool> prevAdditive;
  final List<bool> curAdditive;
}

final class _LayerRuntime {
  _LayerRuntime(
    VectorAnimationData data,
    this.layer,
    this.currentStateIndex,
    Set<int> joystickAxisInputs,
    Map<int, Set<int>> joystickGroupByInput,
  )   : sortedBlendChildren = List<List<Blend1DChildData>?>.generate(
          layer.states.length,
          (int si) {
            final StateData st = layer.states[si];
            if (st.kind != StateKind.blend1D || st.blendChildren.isEmpty) {
              return null;
            }
            final List<Blend1DChildData> sorted =
                List<Blend1DChildData>.of(st.blendChildren, growable: false);
            sorted.sort(
              (Blend1DChildData a, Blend1DChildData b) =>
                  a.value.compareTo(b.value),
            );
            return sorted;
          },
          growable: false,
        ),
        isJoystickAxisState = List<bool>.generate(
          layer.states.length,
          (int si) {
            final StateData st = layer.states[si];
            if (st.kind != StateKind.blendDirect) return false;
            final String? stName = data.stringAt(st.nameId);
            if (stName != null &&
                (stName.endsWith('_x_blend') || stName.endsWith('_y_blend'))) {
              return true;
            }
            return st.blendChildren.length == 1 &&
                st.blendChildren.first.value >= 0.0 &&
                joystickAxisInputs
                    .contains(st.blendChildren.first.value.round());
          },
          growable: false,
        ),
        joystickStateInputs = List<Set<int>?>.generate(
          layer.states.length,
          (int si) {
            final StateData st = layer.states[si];
            if (st.kind != StateKind.blendDirect) return null;
            Set<int>? inputs;
            for (final Blend1DChildData child in st.blendChildren) {
              if (child.value < 0.0) continue;
              final int inpIdx = child.value.round();
              final Set<int>? grp = joystickGroupByInput[inpIdx];
              if (grp != null) {
                inputs ??= <int>{};
                inputs.addAll(grp);
              } else if (joystickAxisInputs.contains(inpIdx)) {
                inputs ??= <int>{};
                inputs.add(inpIdx);
              }
            }
            return inputs;
          },
          growable: false,
        );

  final StateMachineLayerData layer;
  final List<List<Blend1DChildData>?> sortedBlendChildren;
  final List<bool> isJoystickAxisState;
  final List<Set<int>?> joystickStateInputs;
  int currentStateIndex;
  int previousStateIndex = -1;
  double stateTimeSeconds = 0.0;
  double previousStateTime = 0.0;
  double blendDuration = 0.0;
  double blendElapsed = 0.0;
  double blendMix = 0.0;
  bool blendAllowEarlyExit = false;
  bool blendHasCubic = false;
  bool blendHasElastic = false;
  double blendX1 = 0.0;
  double blendY1 = 0.0;
  double blendX2 = 1.0;
  double blendY2 = 1.0;
  List<int> pendingTransitionEndEventNameIds = const <int>[];
}

final class _ClipDirtyTargets {
  const _ClipDirtyTargets({
    required this.nodeComps,
    required this.nodeIds,
    required this.paintIds,
    required this.shaderIds,
    required this.effectIds,
    required this.geomIds,
    required this.hasTextRuns,
    required this.hasNestedInputs,
  });

  final Int32List nodeComps;
  final Int32List nodeIds;
  final Int32List paintIds;
  final Int32List shaderIds;
  final Int32List effectIds;
  final Int32List geomIds;
  final bool hasTextRuns;
  final bool hasNestedInputs;
}
