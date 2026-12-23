// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'animation_evaluator.dart';

typedef _SampleSink = ({
  double weight,
  List<(int, double, double)> out,
  List<bool> outAdditive,
  bool allowZeroWeight,
});

typedef _AdvanceAccum = ({
  List<(int, double, double)> out,
  List<bool> outAdditive,
  List<(int, double, double)> deferredJoysticks,
  List<bool> deferredAdditive,
  List<_LayerSamplePair> pairs,
  List<_LayerSamplePair> deferredPairs,
});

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
    _initInputs();
    _initVmLookupTables();
    final Set<int> joystickAxisInputs =
        _collectJoystickAxisInputs(joystickAxisInputIndices);
    _initLayers(joystickAxisInputs);
    // Immediately follow entry transitions
    advance(0.0);
  }

  void _initInputs() {
    for (int i = 0; i < machine.inputs.length; i++) {
      final StateMachineInputData inp = machine.inputs[i];
      final String name = data.stringAt(inp.nameId) ?? 'input_$i';
      _inputIndexByName[name] = i;
      _boolValues.add(inp.defaultBool);
      _numberValues.add(inp.defaultNumber);
      _triggers.add(false);
    }
    if (!isNestedSimpleAnimation) return;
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

  void _initVmLookupTables() {
    if (stateMachineIndex >= 0) {
      for (int ci = 0; ci < data.vmTransitionConditions.length; ci++) {
        final VmTransitionConditionData vc = data.vmTransitionConditions[ci];
        if (vc.stateMachineIndex == stateMachineIndex) {
          _vmCondsByLayerTrans.putIfAbsent(
            (vc.layerIndex, vc.transitionIndex),
            () => <(int, VmTransitionConditionData)>[],
          ).add((ci, vc));
        }
      }
    }
    for (final VmListenerActionData va in data.vmListenerActions) {
      if (va.triggerKind == VmActionTriggerKind.animationEvent) {
        _vmEventActionsByAnim
            .putIfAbsent(va.animationIndex, () => <VmListenerActionData>[])
            .add(va);
      }
    }
  }

  Set<int> _collectJoystickAxisInputs(Set<int>? explicitIndices) {
    final Set<int> joystickAxisInputs = <int>{};
    if (explicitIndices != null) {
      for (final int idx in explicitIndices) {
        if (idx >= 0 && idx < machine.inputs.length) {
          joystickAxisInputs.add(idx);
          _joystickGroupByInput.putIfAbsent(idx, () => <int>{}).add(idx);
        }
      }
    }
    _collectConstraintJoystickAxes(joystickAxisInputs);
    _collectPairedNameJoystickAxes(joystickAxisInputs);
    _collectLegacyBlendJoystickAxes(joystickAxisInputs);
    return joystickAxisInputs;
  }

  void _collectConstraintJoystickAxes(Set<int> joystickAxisInputs) {
    if (stateMachineIndex < 0) return;
    for (final LiveConstraintData lc in data.liveConstraints) {
      if (lc.kind != LiveConstraintKind.joystickHandle ||
          lc.secondaryNodeIndex != stateMachineIndex) {
        continue;
      }
      final Set<int> grp = <int>{};
      for (final int inp in <int>[
        (lc.targetNodeIndex >> 8) & 0xFF,
        lc.targetNodeIndex & 0xFF,
      ]) {
        if (inp != 0xFF && inp < machine.inputs.length) {
          joystickAxisInputs.add(inp);
          grp.add(inp);
        }
      }
      _registerJoystickGroup(grp);
    }
  }

  void _collectPairedNameJoystickAxes(Set<int> joystickAxisInputs) {
    for (final MapEntry<String, int> entry in _inputIndexByName.entries) {
      final String nm = entry.key;
      final int idx = entry.value;
      if (machine.inputs[idx].kind != StateMachineInputKind.number) continue;
      if (!nm.endsWith('_x') && !nm.endsWith('_y')) continue;
      final String base = nm.substring(0, nm.length - 2);
      final String mate = nm.endsWith('_x') ? '${base}_y' : '${base}_x';
      final int? mateIdx = _inputIndexByName[mate];
      if (mateIdx == null ||
          machine.inputs[mateIdx].kind != StateMachineInputKind.number) {
        continue;
      }
      _registerJoystickGroup(<int>{idx, mateIdx});
      if (_hasDedicatedJoystickLayer(idx, mateIdx)) {
        joystickAxisInputs.add(idx);
        joystickAxisInputs.add(mateIdx);
      }
    }
  }

  bool _hasDedicatedJoystickLayer(int idx, int mateIdx) {
    for (final StateMachineLayerData layer in machine.layers) {
      if (_isDedicatedSingleBlendDirectLayer(layer, idx) ||
          _isDedicatedSingleBlendDirectLayer(layer, mateIdx)) {
        return true;
      }
    }
    return false;
  }

  void _collectLegacyBlendJoystickAxes(Set<int> joystickAxisInputs) {
    final Map<String, Set<int>> legacyBaseGroups = <String, Set<int>>{};
    for (final StateMachineLayerData layer in machine.layers) {
      for (final StateData st in layer.states) {
        if (st.kind == StateKind.blendDirect) {
          _collectLegacyStateJoystickAxes(
            st,
            joystickAxisInputs,
            legacyBaseGroups,
          );
        }
      }
    }
    for (final Set<int> grp in legacyBaseGroups.values) {
      _registerJoystickGroup(grp);
    }
  }

  void _collectLegacyStateJoystickAxes(
    StateData st,
    Set<int> joystickAxisInputs,
    Map<String, Set<int>> legacyBaseGroups,
  ) {
    final String? stName = data.stringAt(st.nameId);
    if (stName == null ||
        (!stName.endsWith('_x_blend') && !stName.endsWith('_y_blend'))) {
      return;
    }
    final Set<int> grp = legacyBaseGroups.putIfAbsent(
      stName.substring(0, stName.length - 8),
      () => <int>{},
    );
    for (final Blend1DChildData child in st.blendChildren) {
      if (child.value < 0.0) continue;
      final int inpIdx = child.value.round();
      if (inpIdx >= 0 && inpIdx < machine.inputs.length) {
        joystickAxisInputs.add(inpIdx);
        grp.add(inpIdx);
      }
    }
  }

  void _registerJoystickGroup(Set<int> grp) {
    for (final int idx in grp) {
      _joystickGroupByInput.putIfAbsent(idx, () => <int>{}).addAll(grp);
    }
  }

  void _initLayers(Set<int> joystickAxisInputs) {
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
  }

  static StateData? _singleEntryTransitionTarget(StateMachineLayerData layer) {
    if (layer.states.length != 2 || layer.transitions.length != 1) return null;
    final StateTransitionData tr = layer.transitions.first;
    if (tr.conditions.isNotEmpty || tr.hasExitTime) return null;
    if (tr.fromStateIndex < 0 ||
        tr.fromStateIndex >= layer.states.length ||
        tr.toStateIndex < 0 ||
        tr.toStateIndex >= layer.states.length) {
      return null;
    }
    if (layer.states[tr.fromStateIndex].kind != StateKind.entry) return null;
    return layer.states[tr.toStateIndex];
  }

  static bool _isDedicatedSingleBlendDirectLayer(
    StateMachineLayerData layer,
    int inputIdx,
  ) {
    final StateData? dst = _singleEntryTransitionTarget(layer);
    if (dst == null ||
        dst.kind != StateKind.blendDirect ||
        dst.blendChildren.length != 1) {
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
    if (mName != null && mName.startsWith('__nested_simple_')) return true;
    if (machine.layers.length != 1 ||
        machine.listeners.isNotEmpty ||
        machine.inputs.length != 2) {
      return false;
    }
    final StateData? dst = _singleEntryTransitionTarget(machine.layers.first);
    if (dst == null || dst.kind != StateKind.animation) return false;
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
    return _layers[layerIndex].isInSteadyExit;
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
      final StateData? st = lr.currentState;
      if (st == null) continue;
      yield* _clipIndicesForState(st, data.animations.length);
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
    if (idx == null) return;
    _numberValues[idx] = value;
    final Set<int>? grp = _joystickGroupByInput[idx];
    if (grp != null) _userControlledJoystickInputs.addAll(grp);
    if (name.endsWith('_x') || name.endsWith('_y')) {
      _userControlledJoysticks.add(name.substring(0, name.length - 2));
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
    final StateData? st = _layers.first.currentState;
    return st != null ? data.stringAt(st.nameId) : null;
  }

  /// Returns the active state names across all layers (deduplicating repeated
  /// names and skipping Entry/Any/Exit placeholder states when real states are
  /// active).
  List<String> get activeStateNames {
    final List<String> names = <String>[];
    for (final _LayerRuntime lr in _layers) {
      final StateData? st = lr.currentState;
      if (st == null ||
          st.kind == StateKind.entry ||
          st.kind == StateKind.any ||
          st.kind == StateKind.exit) {
        continue;
      }
      final String? nm = data.stringAt(st.nameId);
      if (nm != null && nm.isNotEmpty && !names.contains(nm)) names.add(nm);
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
      if (l.listenEventNameId != kNoResourceId &&
          l.targetNodeIndex == precompNodeIndex &&
          data.stringAt(l.listenEventNameId) == eventName) {
        applyListenerAction(l, eventDepth: eventDepth);
        handled = true;
      }
    }
    if (_handleNestedVmEventActions(precompNodeIndex, eventName)) {
      handled = true;
    }
    if (!handled && bubbleToHost) _recordFiredEvent(eventName);
    return handled;
  }

  bool _handleNestedVmEventActions(int precompNodeIndex, String eventName) {
    final ViewModelRuntime? vm = vmRuntime;
    if (vm == null || data.vmListenerActions.isEmpty) return false;
    bool handled = false;
    for (final VmListenerActionData act in data.vmListenerActions) {
      if (act.triggerKind != VmActionTriggerKind.nestedEvent ||
          act.stateMachineIndex != stateMachineIndex ||
          data.stringAt(act.animationIndex) != eventName) {
        continue;
      }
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
    return handled;
  }

  /// Processes a pointer listener event on [hitNodeIndex].
  void handlePointerEvent(PointerListenerEvent event, int hitNodeIndex) {
    for (final StateMachineListenerData l in machine.listeners) {
      if (l.listenEventNameId == kNoResourceId &&
          l.targetNodeIndex == hitNodeIndex &&
          l.event == event) {
        applyListenerAction(l);
      }
    }
    final ViewModelRuntime? vm = vmRuntime;
    if (vm == null || data.vmListenerActions.isEmpty) return;
    for (final VmListenerActionData act in data.vmListenerActions) {
      if (act.triggerKind == VmActionTriggerKind.pointer &&
          act.stateMachineIndex == stateMachineIndex &&
          act.targetNodeIndex == hitNodeIndex &&
          act.pointerEvent == event) {
        vm.executeAction(act, context: vmContext);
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

    final double evPos = effSpeed > 0.0 ? clampedEv : dur - clampedEv;
    final double pingMirror =
        effSpeed > 0.0 ? dur * 2.0 - clampedEv : dur + clampedEv;
    return switch (clip.loopMode) {
      AnimationLoopMode.oneShot => _didOneShotCross(
          dist0.clamp(0.0, dur),
          dist1.clamp(0.0, dur),
          evPos,
          isFirstStep,
        ),
      AnimationLoopMode.loop => _didPeriodicIntervalCross(
          dist0,
          dist1,
          dur,
          evPos,
          includeStart: isFirstStep,
        ),
      AnimationLoopMode.pingPong => _didPeriodicIntervalCross(
            dist0,
            dist1,
            dur * 2.0,
            evPos,
            includeStart: isFirstStep,
          ) ||
          _didPeriodicIntervalCross(
            dist0,
            dist1,
            dur * 2.0,
            pingMirror,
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
    final _AdvanceAccum acc = (
      out: <(int, double, double)>[],
      outAdditive: <bool>[],
      deferredJoysticks: <(int, double, double)>[],
      deferredAdditive: <bool>[],
      pairs: <_LayerSamplePair>[],
      deferredPairs: <_LayerSamplePair>[],
    );
    bool hasAnyAdditive = false;
    for (int li = 0; li < _layers.length; li++) {
      if (_advanceLayer(li, dtSeconds, acc)) hasAnyAdditive = true;
    }
    if (acc.deferredJoysticks.isNotEmpty) {
      acc.out.addAll(acc.deferredJoysticks);
      acc.outAdditive.addAll(acc.deferredAdditive);
    }
    if (acc.deferredPairs.isNotEmpty) acc.pairs.addAll(acc.deferredPairs);
    _lastLayerPairs = acc.pairs;
    _lastSampleAdditive = acc.outAdditive;
    _hasAdditiveSamples = hasAnyAdditive;
    for (int i = 0; i < _triggers.length; i++) {
      _triggers[i] = false;
    }
    _lastSamples = acc.out;
    return acc.out;
  }

  bool _advanceLayer(int li, double dtSeconds, _AdvanceAccum acc) {
    final _LayerRuntime lr = _layers[li];
    final double prevTime = lr.stateTimeSeconds;
    if (!lr.isInSteadyExit) lr.stateTimeSeconds += dtSeconds;
    final double spilledTime =
        _advanceActiveAnimationState(li, lr, prevTime, dtSeconds);
    _stepLayerBlend(lr, dtSeconds);
    _evaluateLayerTransitions(li, lr, prevTime, spilledTime);
    return _collectLayerSamples(lr, acc);
  }

  double _advanceActiveAnimationState(
    int li,
    _LayerRuntime lr,
    double prevTime,
    double dtSeconds,
  ) {
    final StateData? curSt = lr.currentState;
    if (curSt == null ||
        curSt.kind != StateKind.animation ||
        curSt.animationIndex >= data.animations.length) {
      return 0.0;
    }
    final AnimationClipData clip = data.animations[curSt.animationIndex];
    double spilledTime = 0.0;
    final double absSpeed = (clip.speed * curSt.speed).abs();
    if (clip.loopMode == AnimationLoopMode.oneShot &&
        clip.fps > 0 &&
        absSpeed > 1e-6) {
      final double durSec = clip.durationFrames / (clip.fps * absSpeed);
      if (prevTime < durSec && lr.stateTimeSeconds > durSec) {
        spilledTime = lr.stateTimeSeconds - durSec;
        if (spilledTime < 0.0) spilledTime = 0.0;
      }
    }
    if (dtSeconds > 0.0) {
      _fireClipTimelineEvents(li, lr, curSt, prevTime);
    }
    return spilledTime;
  }

  void _fireClipTimelineEvents(
    int li,
    _LayerRuntime lr,
    StateData curSt,
    double prevTime,
  ) {
    final AnimationClipData clip = data.animations[curSt.animationIndex];
    final List<VmListenerActionData>? evActs =
        _vmEventActionsByAnim[curSt.animationIndex];
    final bool hasVmActs = evActs != null && vmRuntime != null;
    if (clip.events.isEmpty && !hasVmActs) return;
    final bool isFirstStep = !_lastAnimFrameByLayer.containsKey(li);
    final double startT = isFirstStep ? 0.0 : prevTime;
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
        if (evName != null && evName.isNotEmpty) _fireRiveEvent(evName);
      }
    }
    for (final VmListenerActionData act
        in hasVmActs ? evActs : const <VmListenerActionData>[]) {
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
    _lastAnimFrameByLayer[li] =
        _mapTimeToClipFrame(clip, lr.stateTimeSeconds, stateSpeed: curSt.speed);
  }

  void _stepLayerBlend(_LayerRuntime lr, double dtSeconds) {
    if (lr.blendDuration <= 0.0) return;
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
    if (lr.blendMix < 1.0) return;
    lr.clearBlend();
    if (lr.pendingTransitionEndEventNameIds.isNotEmpty) {
      final List<int> endEvs = lr.pendingTransitionEndEventNameIds;
      lr.pendingTransitionEndEventNameIds = const <int>[];
      _fireEventIds(endEvs);
    }
  }

  void _evaluateLayerTransitions(
    int li,
    _LayerRuntime lr,
    double prevTime,
    double spilledTime,
  ) {
    for (int hop = 0; hop < 8; hop++) {
      if (lr.blendDuration > 0.0 && !lr.blendAllowEarlyExit) break;
      final StateTransitionData? chosen =
          _findTriggeredTransition(li, lr, prevTime, hop);
      if (chosen == null) break;
      _lastAnimFrameByLayer.remove(li);
      final bool enteredExit =
          _applyChosenTransition(lr, chosen, hop, spilledTime);
      spilledTime = 0.0;
      if (enteredExit) break;
    }
  }

  StateTransitionData? _findTriggeredTransition(
    int li,
    _LayerRuntime lr,
    double prevTime,
    int hop,
  ) {
    for (int pass = 0; pass < 2; pass++) {
      final bool checkAny = pass == 0;
      for (int trIdx = 0; trIdx < lr.layer.transitions.length; trIdx++) {
        final StateTransitionData tr = lr.layer.transitions[trIdx];
        if (_isTransitionTriggered(
          (
            li: li,
            trIdx: trIdx,
            prevTime: prevTime,
            hop: hop,
            checkAny: checkAny
          ),
          lr,
          tr,
        )) {
          return tr;
        }
      }
    }
    return null;
  }

  bool _isTransitionTriggered(
    ({int li, int trIdx, double prevTime, int hop, bool checkAny}) cfg,
    _LayerRuntime lr,
    StateTransitionData tr,
  ) {
    final bool isAny = tr.fromStateIndex < lr.layer.states.length &&
        lr.layer.states[tr.fromStateIndex].kind == StateKind.any;
    if (cfg.checkAny != isAny) return false;
    final List<(int, VmTransitionConditionData)>? vmConds =
        _vmCondsByLayerTrans[(cfg.li, cfg.trIdx)];
    final bool isSelfTarget = tr.toStateIndex == lr.currentStateIndex;
    final bool fromMatches = cfg.checkAny
        ? (!isSelfTarget ||
            (cfg.hop == 0 && _hasRetriggerableGuard(tr, vmConds)))
        : (tr.fromStateIndex == lr.currentStateIndex &&
            (!isSelfTarget ||
                cfg.hop == 0 ||
                _hasRetriggerableGuard(tr, vmConds)));
    if (!fromMatches) return false;
    if (tr.hasExitTime &&
        !_exitTimeMet(lr, cfg.prevTime, tr.exitTimeNormalized)) {
      return false;
    }
    final bool ignoreTriggers = cfg.hop > 0;
    if (!_conditionsMet(tr.conditions, ignoreTriggers: ignoreTriggers)) {
      return false;
    }
    return _vmConditionsMet(vmConds, ignoreTriggers: ignoreTriggers);
  }

  bool _vmConditionsMet(
    List<(int, VmTransitionConditionData)>? vmConds, {
    required bool ignoreTriggers,
  }) {
    if (vmConds == null) return true;
    final ViewModelRuntime? vm = vmRuntime;
    if (vm == null) return false;
    for (final (int cKey, VmTransitionConditionData vc) in vmConds) {
      if (!vm.evaluateCondition(
        vc,
        ignoreTriggers: ignoreTriggers,
        context: vmContext,
        listIndex: listIndex,
        prevNumberCache: _prevVmNumbers,
        conditionKey: cKey,
      )) {
        return false;
      }
    }
    return true;
  }

  bool _applyChosenTransition(
    _LayerRuntime lr,
    StateTransitionData chosen,
    int hop,
    double spilledTime,
  ) {
    final StateData? oldSt = lr.currentState;
    final StateKind curKind = oldSt?.kind ?? StateKind.entry;
    if (oldSt != null && oldSt.exitEventNameIds.isNotEmpty) {
      _fireEventIds(oldSt.exitEventNameIds);
    }
    if (chosen.startEventNameIds.isNotEmpty) {
      _fireEventIds(chosen.startEventNameIds);
    }
    final bool canCrossfade = curKind != StateKind.any &&
        curKind != StateKind.exit &&
        chosen.durationSeconds > 1e-4;
    if (canCrossfade) {
      lr.startCrossfade(chosen);
      _crossfadeGeneration++;
    } else {
      lr.clearBlend();
      lr.blendAllowEarlyExit = false;
      lr.pendingTransitionEndEventNameIds = const <int>[];
      if (chosen.endEventNameIds.isNotEmpty) {
        _fireEventIds(chosen.endEventNameIds);
      }
    }
    lr.currentStateIndex = chosen.toStateIndex;
    lr.stateTimeSeconds =
        (hop == 0 && curKind == StateKind.animation) ? spilledTime : 0.0;
    final StateData? enteredSt = lr.currentState;
    if (enteredSt == null) return false;
    if (enteredSt.enterEventNameIds.isNotEmpty) {
      _fireEventIds(enteredSt.enterEventNameIds);
    }
    if (enteredSt.kind == StateKind.exit) {
      lr.stateTimeSeconds = 0.0;
      return true;
    }
    return false;
  }

  bool _collectLayerSamples(_LayerRuntime lr, _AdvanceAccum acc) {
    final double rawWeight =
        lr.blendDuration > 0.0 ? lr.blendMix.clamp(0.0, 1.0) : 1.0;
    final double curWeight = _resolveLayerBlendWeight(lr, rawWeight);
    final bool deferJoystick = _isUserControlledJoystickLayer(lr);
    final List<(int, double, double)> targetOut =
        deferJoystick ? acc.deferredJoysticks : acc.out;
    final List<bool> targetOutAdditive =
        deferJoystick ? acc.deferredAdditive : acc.outAdditive;

    final List<(int, double, double)> layerPrev = <(int, double, double)>[];
    final List<bool> layerPrevAdd = <bool>[];
    final List<(int, double, double)> layerCur = <(int, double, double)>[];
    final List<bool> layerCurAdd = <bool>[];
    bool hasAdditive = false;

    if (lr.previousStateIndex >= 0 && rawWeight < 1.0) {
      _emitStateSamples(
        lr,
        lr.previousStateIndex,
        lr.previousStateTime + lr.blendElapsed,
        (
          weight: 1.0,
          out: layerPrev,
          outAdditive: layerPrevAdd,
          allowZeroWeight: false
        ),
      );
      targetOut.addAll(layerPrev);
      targetOutAdditive.addAll(layerPrevAdd);
      if (layerPrevAdd.any((bool b) => b)) hasAdditive = true;
    }
    if (lr.currentState != null) {
      _emitStateSamples(
        lr,
        lr.currentStateIndex,
        lr.stateTimeSeconds,
        (
          weight: curWeight,
          out: layerCur,
          outAdditive: layerCurAdd,
          allowZeroWeight: lr.blendDuration > 0.0,
        ),
      );
      targetOut.addAll(layerCur);
      targetOutAdditive.addAll(layerCurAdd);
      if (layerCurAdd.any((bool b) => b)) hasAdditive = true;
    }
    if (layerPrev.isNotEmpty || layerCur.isNotEmpty) {
      final _LayerSamplePair pair = _LayerSamplePair(
        layerPrev,
        layerCur,
        curWeight,
        prevAdditive: layerPrevAdd,
        curAdditive: layerCurAdd,
      );
      (deferJoystick ? acc.deferredPairs : acc.pairs).add(pair);
    }
    return hasAdditive;
  }

  bool _isUserControlledJoystickLayer(_LayerRuntime lr) {
    if (lr.currentStateIndex < 0 ||
        lr.currentStateIndex >= lr.isJoystickAxisState.length ||
        !lr.isJoystickAxisState[lr.currentStateIndex]) {
      return false;
    }
    final Set<int>? jInputs = lr.joystickStateInputs[lr.currentStateIndex];
    return jInputs != null &&
        jInputs.any(_userControlledJoystickInputs.contains);
  }

  bool _exitTimeMet(
    _LayerRuntime lr,
    double prevTime,
    double exitTimeNormalized,
  ) {
    final StateData? st = lr.currentState;
    if (st == null) return true;
    final int animIdx = _resolveExitTimeAnimIndex(st);
    if (animIdx < 0 || animIdx >= data.animations.length) return true;
    final AnimationClipData clip = data.animations[animIdx];
    final double absSpeed = (clip.speed * st.speed).abs();
    if (absSpeed <= 1e-6) return exitTimeNormalized <= 1e-6;
    final double durSec =
        clip.fps > 0 ? clip.durationFrames / (clip.fps * absSpeed) : 0.0;
    if (durSec <= 1e-6) return true;
    double exitSec = exitTimeNormalized * durSec;
    if (clip.loopMode != AnimationLoopMode.oneShot && exitSec <= durSec) {
      final int loopIdx = (prevTime / durSec).floor();
      exitSec += loopIdx * durSec;
    }
    return lr.stateTimeSeconds >= exitSec - 1e-6;
  }

  int _resolveExitTimeAnimIndex(StateData st) {
    if (st.kind == StateKind.animation) {
      return st.animationIndex < data.animations.length
          ? st.animationIndex
          : -1;
    }
    if (st.kind != StateKind.blendDirect && st.kind != StateKind.blend1D) {
      return -1;
    }
    if (st.animationIndex < data.animations.length) return st.animationIndex;
    int bestIdx = -1;
    double bestDur = -1.0;
    for (final Blend1DChildData c in st.blendChildren) {
      if (c.animationIndex >= data.animations.length) continue;
      final AnimationClipData cand = data.animations[c.animationIndex];
      final double d = cand.fps > 0 ? cand.durationFrames / cand.fps : 0.0;
      if (d > bestDur) {
        bestDur = d;
        bestIdx = c.animationIndex;
      }
    }
    return bestIdx;
  }

  bool _conditionsMet(
    List<TransitionConditionData> conditions, {
    bool ignoreTriggers = false,
  }) {
    for (final TransitionConditionData c in conditions) {
      if (c.inputIndex >= machine.inputs.length) return false;
      if (!_singleConditionMet(c, ignoreTriggers: ignoreTriggers)) return false;
    }
    return true;
  }

  bool _singleConditionMet(
    TransitionConditionData c, {
    required bool ignoreTriggers,
  }) {
    switch (machine.inputs[c.inputIndex].kind) {
      case StateMachineInputKind.trigger:
        return !ignoreTriggers && _triggers[c.inputIndex];
      case StateMachineInputKind.boolean:
        final bool v = _boolValues[c.inputIndex];
        return c.op == ConditionOp.notEqual
            ? v != c.boolValue
            : v == c.boolValue;
      case StateMachineInputKind.number:
        final double v = _numberValues[c.inputIndex];
        return switch (c.op) {
          ConditionOp.equal => (v - c.numberValue).abs() < 1e-4,
          ConditionOp.notEqual => (v - c.numberValue).abs() >= 1e-4,
          ConditionOp.lessThan => v < c.numberValue,
          ConditionOp.lessThanOrEqual => v <= c.numberValue,
          ConditionOp.greaterThan => v > c.numberValue,
          ConditionOp.greaterThanOrEqual => v >= c.numberValue,
        };
    }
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
      if (amplitude < 1.0 && time.abs() < s.abs()) {
        final double l = time.abs() / s.abs();
        return (amplitude * l) + (1.0 - l);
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
    _SampleSink sink,
  ) {
    if (!sink.allowZeroWeight && sink.weight.abs() <= 1e-4) return;
    final StateData state = lr.layer.states[stateIndex];
    switch (state.kind) {
      case StateKind.animation:
        _emitClipSample(
          state.animationIndex,
          timeSec,
          state.speed,
          (
            weight: sink.weight,
            out: sink.out,
            outAdditive: sink.outAdditive,
            additive: false,
          ),
        );
      case StateKind.blend1D:
        _emitBlend1DSamples(lr, stateIndex, timeSec, sink);
      case StateKind.blendDirect:
        if (lr.isJoystickAxisState[stateIndex]) {
          _emitJoystickAxisSamples(state, sink);
        } else {
          _emitBlendDirectSamples(state, timeSec, sink);
        }
      case StateKind.entry || StateKind.exit || StateKind.any:
        break;
    }
  }

  void _emitClipSample(
    int animIdx,
    double timeSec,
    double stateSpeed,
    ({
      double weight,
      List<(int, double, double)> out,
      List<bool> outAdditive,
      bool additive,
    }) sink,
  ) {
    if (animIdx >= data.animations.length) return;
    sink.out.add((
      animIdx,
      _mapTimeToClipFrame(
        data.animations[animIdx],
        timeSec,
        stateSpeed: stateSpeed,
      ),
      sink.weight,
    ));
    sink.outAdditive.add(sink.additive);
  }

  double _resolveBlend1DInputValue(StateData state) {
    if (state.blendVmPath != null &&
        state.blendVmPath!.isNotEmpty &&
        vmRuntime != null) {
      return vmRuntime!.getNumber(state.blendVmPath!, context: vmContext);
    }
    return state.blendInputIndex < _numberValues.length
        ? _numberValues[state.blendInputIndex]
        : 0.0;
  }

  void _emitBlend1DSamples(
    _LayerRuntime lr,
    int stateIndex,
    double timeSec,
    _SampleSink sink,
  ) {
    final StateData state = lr.layer.states[stateIndex];
    if (state.blendChildren.isEmpty) return;
    final double val = _resolveBlend1DInputValue(state);

    if (state.blendChildren.length == 2 &&
        state.blendChildren[0].animationIndex ==
            state.blendChildren[1].animationIndex) {
      _emitSingleAxisScrubSample(state, val, sink);
      return;
    }
    final List<Blend1DChildData> kids =
        lr.sortedBlendChildren[stateIndex] ?? state.blendChildren;
    if (kids.length == 1 || val <= kids.first.value) {
      _emitClipSample(
        kids.first.animationIndex,
        timeSec,
        state.speed,
        (
          weight: sink.weight,
          out: sink.out,
          outAdditive: sink.outAdditive,
          additive: false,
        ),
      );
      return;
    }
    if (val >= kids.last.value) {
      _emitClipSample(
        kids.last.animationIndex,
        timeSec,
        state.speed,
        (
          weight: sink.weight,
          out: sink.out,
          outAdditive: sink.outAdditive,
          additive: false,
        ),
      );
      return;
    }
    for (int i = 0; i < kids.length - 1; i++) {
      if (val < kids[i].value || val > kids[i + 1].value) continue;
      final double span = kids[i + 1].value - kids[i].value;
      final double frac = span > 1e-6 ? (val - kids[i].value) / span : 0.0;
      _emitClipSample(
        kids[i].animationIndex,
        timeSec,
        state.speed,
        (
          weight: sink.weight,
          out: sink.out,
          outAdditive: sink.outAdditive,
          additive: false,
        ),
      );
      if (frac > 1e-4) {
        _emitClipSample(
          kids[i + 1].animationIndex,
          timeSec,
          state.speed,
          (
            weight: sink.weight * frac,
            out: sink.out,
            outAdditive: sink.outAdditive,
            additive: false,
          ),
        );
      }
      return;
    }
  }

  void _emitSingleAxisScrubSample(
    StateData state,
    double val,
    _SampleSink sink,
  ) {
    final int aIdx = state.blendChildren[0].animationIndex;
    if (aIdx >= data.animations.length) return;
    final AnimationClipData clip = data.animations[aIdx];
    final double v0 = state.blendChildren[0].value;
    final double span = state.blendChildren[1].value - v0;
    final double norm =
        span.abs() > 1e-6 ? ((val - v0) / span).clamp(0.0, 1.0) : 0.0;
    sink.out
        .add((aIdx, clip.inPoint + clip.durationFrames * norm, sink.weight));
    sink.outAdditive.add(false);
  }

  void _emitJoystickAxisSamples(StateData state, _SampleSink sink) {
    for (final Blend1DChildData child in state.blendChildren) {
      final int aIdx = child.animationIndex;
      if (aIdx >= data.animations.length) continue;
      final int inpIdx = child.value.round();
      final double raw = (inpIdx >= 0 && inpIdx < _numberValues.length)
          ? _numberValues[inpIdx]
          : 0.0;
      final AnimationClipData clip = data.animations[aIdx];
      final double norm = ((raw.clamp(-1.0, 1.0)) + 1.0) * 0.5;
      sink.out
          .add((aIdx, clip.inPoint + clip.durationFrames * norm, sink.weight));
      sink.outAdditive.add(false);
    }
  }

  void _emitBlendDirectSamples(
    StateData state,
    double timeSec,
    _SampleSink sink,
  ) {
    final bool isAdditive = state.blendAdditive;
    for (final Blend1DChildData child in state.blendChildren) {
      final int aIdx = child.animationIndex;
      if (aIdx >= data.animations.length) continue;
      final double rawMix = _resolveDirectChildMix(child);
      final double w =
          isAdditive ? (rawMix / 100.0) : (rawMix / 100.0).clamp(0.0, 1.0);
      if ((w * sink.weight).abs() > 1e-4) {
        _emitClipSample(
          aIdx,
          timeSec,
          state.speed,
          (
            weight: sink.weight * w,
            out: sink.out,
            outAdditive: sink.outAdditive,
            additive: isAdditive,
          ),
        );
      }
    }
  }

  double _resolveDirectChildMix(Blend1DChildData child) {
    if (child.mixVmPath != null &&
        child.mixVmPath!.isNotEmpty &&
        vmRuntime != null) {
      return vmRuntime!.getNumber(child.mixVmPath!, context: vmContext);
    }
    if (child.value >= 0.0) {
      final int inpIdx = child.value.round();
      return (inpIdx >= 0 && inpIdx < _numberValues.length)
          ? _numberValues[inpIdx]
          : 0.0;
    }
    return -(child.value + 1.0);
  }

  static double _mapTimeToClipFrame(
    AnimationClipData clip,
    double timeSec, {
    double stateSpeed = 1.0,
  }) {
    final double dur = clip.durationFrames;
    if (dur <= 0.0) return clip.inPoint;
    final double effSpeed = clip.speed * stateSpeed;
    final bool reverse = effSpeed < 0.0;
    final double raw = (reverse ? dur : 0.0) + timeSec * clip.fps * effSpeed;
    switch (clip.loopMode) {
      case AnimationLoopMode.oneShot:
        return clip.inPoint + raw.clamp(0.0, dur);
      case AnimationLoopMode.loop:
        return clip.inPoint +
            (reverse ? (((raw % dur) + dur) % dur) : (raw % dur));
      case AnimationLoopMode.pingPong:
        final double period = dur * 2.0;
        final double cycle =
            reverse ? (((raw % period) + period) % period) : (raw % period);
        return clip.inPoint + (cycle <= dur ? cycle : (period - cycle));
    }
  }
}

bool _didOneShotCross(
  double d0,
  double d1,
  double evPos,
  bool isFirstStep,
) =>
    isFirstStep
        ? (evPos >= d0 - 1e-6 && evPos <= d1 + 1e-6)
        : (evPos > d0 + 1e-6 && evPos <= d1 + 1e-6);

double _resolveLayerBlendWeight(_LayerRuntime lr, double rawWeight) {
  if (lr.blendDuration <= 0.0) return 1.0;
  if (lr.blendHasElastic) {
    return StateMachineRunner._evalRiveElastic(
      rawWeight,
      lr.blendX1.round(),
      lr.blendY1,
      lr.blendX2,
    );
  }
  if (lr.blendHasCubic) {
    return AnimationEvaluator.solveCubicBezierY(
      rawWeight,
      lr.blendX1,
      lr.blendY1,
      lr.blendX2,
      lr.blendY2,
    );
  }
  return rawWeight;
}

Iterable<int> _clipIndicesForState(StateData st, int animCount) sync* {
  if (st.kind == StateKind.animation && st.animationIndex < animCount) {
    yield st.animationIndex;
  } else if (st.kind == StateKind.blend1D || st.kind == StateKind.blendDirect) {
    for (final Blend1DChildData c in st.blendChildren) {
      if (c.animationIndex < animCount) yield c.animationIndex;
    }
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
  )   : sortedBlendChildren = _buildSortedBlendChildren(layer),
        isJoystickAxisState =
            _buildJoystickAxisStates(data, layer, joystickAxisInputs),
        joystickStateInputs = _buildJoystickStateInputs(
          layer,
          joystickAxisInputs,
          joystickGroupByInput,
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

  StateData? get currentState =>
      (currentStateIndex >= 0 && currentStateIndex < layer.states.length)
          ? layer.states[currentStateIndex]
          : null;

  bool get isInSteadyExit =>
      blendDuration <= 0.0 && currentState?.kind == StateKind.exit;

  void startCrossfade(StateTransitionData chosen) {
    previousStateIndex = currentStateIndex;
    previousStateTime = stateTimeSeconds;
    blendDuration = chosen.durationSeconds;
    blendElapsed = 0.0;
    blendMix = 0.0;
    blendAllowEarlyExit = chosen.enableEarlyExit;
    blendHasCubic = chosen.hasCubicEasing;
    blendHasElastic = chosen.hasElasticEasing;
    blendX1 = chosen.easingX1;
    blendY1 = chosen.easingY1;
    blendX2 = chosen.easingX2;
    blendY2 = chosen.easingY2;
    pendingTransitionEndEventNameIds = chosen.endEventNameIds;
  }

  void clearBlend() {
    previousStateIndex = -1;
    blendDuration = 0.0;
    blendElapsed = 0.0;
    blendMix = 0.0;
    blendHasCubic = false;
    blendHasElastic = false;
  }
}

List<List<Blend1DChildData>?> _buildSortedBlendChildren(
  StateMachineLayerData layer,
) =>
    List<List<Blend1DChildData>?>.generate(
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
    );

List<bool> _buildJoystickAxisStates(
  VectorAnimationData data,
  StateMachineLayerData layer,
  Set<int> joystickAxisInputs,
) =>
    List<bool>.generate(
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
            joystickAxisInputs.contains(st.blendChildren.first.value.round());
      },
      growable: false,
    );

List<Set<int>?> _buildJoystickStateInputs(
  StateMachineLayerData layer,
  Set<int> joystickAxisInputs,
  Map<int, Set<int>> joystickGroupByInput,
) =>
    List<Set<int>?>.generate(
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
