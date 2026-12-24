// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// High-performance frame evaluator and interactive state machine runner for
/// decoded VANIM animations.
library;

import 'dart:developer' as dev;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart' show internal;
import 'package:vector_animations_codec/vector_animations_codec.dart';

import 'compiled_animation.dart';
import 'view_model_runtime.dart';

part 'animation_evaluator_bindings.dart';
part 'animation_evaluator_constraints.dart';
part 'animation_evaluator_flex.dart';
part 'animation_evaluator_snapshots.dart';
part 'animation_evaluator_state_machine.dart';
part 'animation_evaluator_states.dart';
part 'animation_evaluator_tracks.dart';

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
      _liveConstraintStrengths =
          Float32List(animation.data.liveConstraints.length);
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

  final Map<(int textConfigId, int runIdx), String> _hostTextRunOverrides =
      <(int, int), String>{};

  /// Live runtime wrap-box widths `(compIdx, textNodeIdx) -> width` written by
  /// `_evaluateLiveFlexLayouts` for constrained-width text leaves (supporting
  /// responsive `Fit.layout`, `fill`-width, and animated-width containers).
  final Map<(int compIdx, int nodeIdx), double> liveTextBoxWidths =
      <(int, int), double>{};

  final Map<int, ({double width, double height})> _liveFlexRootSizeOverrides =
      <int, ({double width, double height})>{};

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
    _refreshLiveFlexLayouts(compositionIndex);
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
    _refreshLiveFlexLayouts(compositionIndex);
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

  final Set<(int textConfigId, int runIdx)> _keyedTextRunsThisTick =
      <(int, int)>{};

  /// Per-textConfig / per-run transform & opacity modifiers populated by
  /// `TrackTargetKind.textRun` tracks (Rive `TextModifierRange.runId`).
  final Map<(int textConfigId, int runIdx), EvaluatedTextRunModifier>
      textRunModifiers = <(int, int), EvaluatedTextRunModifier>{};

  final Map<(int compIdx, int nodeIdx), NestedPrecompRuntime> _nestedPrecomps =
      <(int, int), NestedPrecompRuntime>{};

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

  final Map<(int compIdx, int hostNodeIdx), List<NestedPrecompRuntime>>
      _artboardListItems = <(int, int), List<NestedPrecompRuntime>>{};

  /// Returns the live [NestedPrecompRuntime] for `(compIdx, nodeIdx)`, if any.
  NestedPrecompRuntime? nestedInstanceFor(int compIdx, int nodeIdx) =>
      _nestedPrecomps[(compIdx, nodeIdx)];

  /// Returns the dynamic `ArtboardList` item instances hosted at
  /// `(compIdx, hostNodeIdx)`, if any.
  List<NestedPrecompRuntime>? artboardListItemsFor(
    int compIdx,
    int hostNodeIdx,
  ) =>
      _artboardListItems[(compIdx, hostNodeIdx)];

  /// Computes a zero-allocation identity/count signature of the currently
  /// active nested runtimes and [stateMachine] so `AnimationRenderer` can skip
  /// stale-nested-state pruning when nothing has changed.
  @internal
  int computeNestedRuntimeSignature() {
    int hash = identityHashCode(stateMachine);
    if (_nestedPrecomps.isNotEmpty) {
      hash = Object.hash(hash, _nestedPrecomps.length);
      for (final NestedPrecompRuntime nested in _nestedPrecomps.values) {
        hash = Object.hash(hash, identityHashCode(nested));
      }
    }
    if (_artboardListItems.isNotEmpty) {
      hash = Object.hash(hash, _artboardListItems.length);
      for (final List<NestedPrecompRuntime> items
          in _artboardListItems.values) {
        hash = Object.hash(hash, items.length);
        for (int i = 0; i < items.length; i++) {
          hash = Object.hash(hash, identityHashCode(items[i]));
        }
      }
    }
    return hash;
  }

  /// Visits every live [NestedPrecompRuntime] owned by this evaluator without
  /// scanning non-host scene-graph nodes.
  @internal
  void forEachLiveNestedRuntime(
    void Function(NestedPrecompRuntime runtime) visit,
  ) {
    for (final NestedPrecompRuntime nested in _nestedPrecomps.values) {
      visit(nested);
    }
    for (final List<NestedPrecompRuntime> items in _artboardListItems.values) {
      for (int i = 0; i < items.length; i++) {
        visit(items[i]);
      }
    }
  }

  /// Ensures per-instance nested state machines and `ArtboardList` items exist
  /// for [compIdx] and advances them by [dtSeconds].
  void advanceNestedForComposition(
    int compIdx,
    double dtSeconds, {
    Set<int>? visitedComps,
  }) =>
      _advanceNestedForCompositionImpl(
        compIdx,
        dtSeconds,
        visitedComps: visitedComps,
      );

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
  void applyDataBindings(int compIdx, {double dtSeconds = 0.0}) =>
      _applyDataBindingsImpl(compIdx, dtSeconds: dtSeconds);

  Map<int, int>? _skinShapeNodeByGeomId;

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

  final bool _useEasingLut;

  /// Maximum number of cached cubic Bézier easing LUTs per evaluator.
  static const int maxEasingLutEntries = 256;

  final Map<int, Float32List> _easingLutCache = <int, Float32List>{};

  /// Number of entries currently stored in the cubic Bézier easing LUT cache.
  int get easingLutCacheSize => _easingLutCache.length;

  final List<Int32List> _trackCursors;
  int _activeClipIndex = 0;
  int _fastClipIndex = -1;
  double _fastClipFrame = double.nan;
  List<_ClipDirtyTargets?>? _dirtyTargetsByClip;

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

  late final List<List<List<int>>>? _compTrackIndicesByClip =
      _buildCompTrackIndicesByClip();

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

  final Map<(int compIdx, int nodeIdx), (double x, double y)>
      _alignedNodePositions = <(int, int), (double, double)>{};

  List<Float32List>? _skinOutCoords;
  List<Float64List?>? _skinWorldMatsByComp;
  List<Uint8List?>? _skinWorldDoneByComp;
  Float64List? _skinBoneMatScratch;

  /// Resets all evaluated state buffers to the asset's static baseline.
  void resetToStatic() {
    _fastClipIndex = -1;
    _fastClipFrame = double.nan;
    final VectorAnimationData data = animation.data;
    final Set<int>? owned = _ownedComps;
    if (owned == null) {
      for (int ci = 0; ci < data.compositions.length; ci++) {
        _resetCompNodes(ci);
      }
    } else {
      for (final int ci in owned) {
        _resetCompNodes(ci);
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
        _resetGeometryOverride(i);
      }
    } else {
      geometryCoordOverrides.fillRange(0, geometryCoordOverrides.length, null);
    }
    if (_nestedInputOverrides.isNotEmpty) _nestedInputOverrides.clear();
    _resetTextRunState();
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
      if (validClip &&
          !_hasAnyRivePostPass &&
          _boundSm == null &&
          _fastClipIndex == animationIndex) {
        _evaluateClipFastPath(animationIndex, frame);
        return;
      }

      _activeClipIndex = animationIndex;
      resetToStatic();
      _lastFrameByComp.fillRange(0, _lastFrameByComp.length, frame);
      if (!validClip) return;
      _applyClip(animationIndex, frame, 1.0);
      if (_hasAnyRivePostPass) {
        final int compIdx =
            animation.data.animations[animationIndex].compositionIndex;
        _runRivePostPasses(compIdx, nestedDtSeconds);
      } else if (_boundSm == null) {
        _fastClipIndex = animationIndex;
        _fastClipFrame = frame;
      }
    } finally {
      dev.Timeline.finishSync();
    }
  }

  void _evaluateClipFastPath(int animationIndex, double frame) {
    if ((frame - _fastClipFrame).abs() <= 1e-9) return;
    _activeClipIndex = animationIndex;
    _resetDirtyTargetsForClip(animationIndex);
    _lastFrameByComp.fillRange(0, _lastFrameByComp.length, frame);
    _applyClip(animationIndex, frame, 1.0);
    _fastClipFrame = frame;
  }

  void _runRivePostPasses(
    int compIdx,
    double dtSeconds, {
    int? skinCompFilter,
    bool advanceNested = true,
    Set<int>? visitedComps,
  }) {
    if (_hasDataBindings) applyDataBindings(compIdx, dtSeconds: dtSeconds);
    if (_hasLiveFlexLayouts) _evaluateLiveFlexLayouts(compIdx);
    if (_hasLiveConstraints) _evaluateLiveConstraints(compIdx);
    if (_hasSkins) _evaluateSkins(compFilter: skinCompFilter);
    if (_hasDataBindings) _applyVmPathLengthBindings(compIdx);
    if (_hasFollowPaths) _evaluateFollowPaths(compIdx);
    if (_hasLiveConstraints) _evaluateInverseLocalConstraints(compIdx);
    if (advanceNested && _hasNestedRuntimes) {
      advanceNestedForComposition(
        compIdx,
        dtSeconds,
        visitedComps: visitedComps,
      );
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
    if (nodeStatesByComp[compIdx].isEmpty) return;
    _lastFrameByComp[compIdx] = subFrame;
    _lastAnimByComp[compIdx] = animationIndex ?? -1;
    _resetCompNodes(compIdx);
    _evaluateCompositionTracks(compIdx, subFrame, animationIndex);
    _runRivePostPasses(
      compIdx,
      0.0,
      skinCompFilter: compIdx,
      advanceNested: false,
    );
  }

  void _evaluateCompositionTracks(
    int compIdx,
    double subFrame,
    int? animationIndex,
  ) {
    final VectorAnimationData data = animation.data;
    if (animationIndex != null &&
        animationIndex >= 0 &&
        animationIndex < data.animations.length &&
        data.animations[animationIndex].compositionIndex == compIdx) {
      _applyClip(animationIndex, subFrame, 1.0);
      return;
    }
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
        _evaluateSingleTrack(clip.tracks[ti], ti, cursors, subFrame, 1.0);
      }
      return;
    }
    for (int ci = 0; ci < data.animations.length; ci++) {
      if (data.animations[ci].compositionIndex == compIdx) {
        _applyClip(ci, subFrame, 1.0);
        return;
      }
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
      _bindStateMachine(sm);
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
    _syncCrossfadeSnapshot(sm, genBefore);
    if (_hasLiveConstraints) _resetLiveConstraintTargetsToStatic(compIdx);
    _resetAdditiveSampleTargets(sm, active);
    if (_keyedTextRunsThisTick.isNotEmpty) _keyedTextRunsThisTick.clear();

    if (_hasFlexOffsets) {
      _applyDeferredFlexOffsets(compIdx, sm._lastLayerPairs);
    } else {
      final List<bool> addFlags = sm._lastSampleAdditive;
      for (int si = 0; si < active.length; si++) {
        final (int animIdx, double frame, double weight) = active[si];
        final bool isAdd = si < addFlags.length && addFlags[si];
        _applyClip(animIdx, frame, weight, additive: isAdd);
      }
    }
    if (_alignedNodePositions.isNotEmpty) _applyAlignedNodePositions(compIdx);
    if (_hasAnyRivePostPass) {
      _runRivePostPasses(
        compIdx,
        dtSeconds,
        skinCompFilter: compIdx,
        visitedComps: visitedComps,
      );
    }
  }

  void _bindStateMachine(StateMachineRunner sm) {
    resetToStatic();
    _boundSm = sm;
    _lastCrossfadeGen = -1;
    _snapNodeScalars = null;
    sm.onNestedInputChange = (int precompNodeIdx, StateMachineListenerData l) =>
        _handleNestedInputChange(sm, precompNodeIdx, l);
  }

  void _handleNestedInputChange(
    StateMachineRunner sm,
    int precompNodeIdx,
    StateMachineListenerData l,
  ) {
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
  }

  void _syncCrossfadeSnapshot(StateMachineRunner sm, int genBefore) {
    if (sm.hasActiveCrossfade) {
      if (sm.crossfadeGeneration != genBefore ||
          _lastCrossfadeGen != sm.crossfadeGeneration) {
        _captureStateSnapshot();
        _lastCrossfadeGen = sm.crossfadeGeneration;
      }
      for (final int cfAnimIdx in sm.crossfadeTargetClipIndices) {
        _restoreClipTargetsFromSnapshot(cfAnimIdx);
      }
      return;
    }
    if (_snapNodeScalars != null) {
      _snapNodeScalars = null;
      _snapPaintDashArrays = null;
      _snapNestedInputs = null;
      _snapTextRunModifiers = null;
      _lastCrossfadeGen = -1;
    }
  }

  void _resetAdditiveSampleTargets(
    StateMachineRunner sm,
    List<(int animIdx, double frame, double weight)> active,
  ) {
    if (!sm._hasAdditiveSamples) return;
    final List<bool> addFlags = sm._lastSampleAdditive;
    for (int si = 0; si < active.length; si++) {
      if (si < addFlags.length && addFlags[si]) {
        _resetDirtyTargetsForClip(active[si].$1);
      }
    }
  }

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

  /// Releases a pointer-aligned target node's persistent override while
  /// preserving its current evaluated coordinates for subsequent crossfades.
  void clearAlignedNodePosition(int compIdx, int nodeIdx) {
    _alignedNodePositions.remove((compIdx, nodeIdx));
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

    // Fast Newton-Raphson iterations
    double t = x;
    for (int i = 0; i < 6; i++) {
      final double err = ((ax * t + bx) * t + cx) * t - x;
      if (err.abs() < 1e-5) return ((ay * t + by) * t + cy) * t;
      final double d = (3.0 * ax * t + 2.0 * bx) * t + cx;
      if (d.abs() < 1e-6) break;
      t = (t - err / d).clamp(0.0, 1.0);
    }

    // Bisection fallback for steep curves
    double lo = 0.0, hi = 1.0;
    t = x;
    for (int i = 0; i < 12; i++) {
      final double cur = ((ax * t + bx) * t + cx) * t;
      if ((cur - x).abs() < 1e-5) break;
      if (cur < x) {
        lo = t;
      } else {
        hi = t;
      }
      t = (lo + hi) * 0.5;
    }
    return ((ay * t + by) * t + cy) * t;
  }
}
