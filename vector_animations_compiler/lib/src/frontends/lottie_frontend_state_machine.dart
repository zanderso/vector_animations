// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'lottie_frontend.dart';

typedef _SmInputs = ({
  List<IrStateMachineInput> inputs,
  Map<String, int> indexByName,
  Map<String, Map<String, double>> stringCodes,
});

typedef _SmListenerSink = ({
  List<IrStateMachineListener> listeners,
  Set<(int, PointerListenerEvent, int)> registered,
  int primaryCompIndex,
});

typedef _SmBuiltStates = ({
  List<IrState> states,
  Map<String, int> indexByName,
  Map<int, int> loopCountByStateIdx,
  int? firstPlaybackIdx,
  int primaryCompIndex,
});

typedef _SmTransitionContext = ({
  IrDocument doc,
  _SmInputs inputs,
  _SmListenerSink listenerSink,
  Map<String, int> stateIndexByName,
  Map<int, int> loopCountByStateIdx,
});

PointerListenerEvent? _parseDotLottiePointerEvent(String? rawType) {
  if (rawType == null || rawType.isEmpty) return null;
  return switch (rawType.toLowerCase()) {
    'pointerdown' || 'onpointerdown' => PointerListenerEvent.pointerDown,
    'pointerup' || 'onpointerup' => PointerListenerEvent.pointerUp,
    'pointerenter' || 'onpointerenter' => PointerListenerEvent.pointerEnter,
    'pointerexit' || 'onpointerexit' => PointerListenerEvent.pointerExit,
    'pointermove' || 'onpointermove' => PointerListenerEvent.pointerMove,
    'click' || 'onclick' => PointerListenerEvent.click,
    _ => null,
  };
}

ConditionOp _parseDotLottieConditionOp(String? rawOp) =>
    switch ((rawOp ?? 'equal').toLowerCase()) {
      'notequal' || '!=' || 'neq' => ConditionOp.notEqual,
      'lessthan' || '<' || 'lt' => ConditionOp.lessThan,
      'lessthanorequal' || '<=' || 'lte' => ConditionOp.lessThanOrEqual,
      'greaterthan' || '>' || 'gt' => ConditionOp.greaterThan,
      'greaterthanorequal' || '>=' || 'gte' => ConditionOp.greaterThanOrEqual,
      _ => ConditionOp.equal,
    };

/// Lowers a dotLottie v2 state machine JSON (`s/<id>.json` / `states/<id>.json`)
/// into an [IrStateMachine].
IrStateMachine? _compileDotLottieStateMachine(
  IrDocument doc,
  String smId,
  Map<String, Object?> smJson,
  _DotLottieAnimIndexMaps indexMaps,
) {
  final List<Object?> rawStates = _list(smJson['states']);
  if (rawStates.isEmpty) return null;

  final _SmInputs smInputs = (
    inputs: <IrStateMachineInput>[],
    indexByName: <String, int>{},
    stringCodes: <String, Map<String, double>>{},
  );
  _smParseDeclaredInputs(smJson['inputs'], smInputs);

  final _SmBuiltStates built = _smBuildStates(doc, rawStates, indexMaps);
  final List<IrStateTransition> transitions = <IrStateTransition>[];
  int primaryCompIndex = built.primaryCompIndex;

  final String? initialName = smJson['initial']?.toString();
  final int? initialIdx =
      (initialName != null ? built.indexByName[initialName] : null) ??
          built.firstPlaybackIdx;
  if (initialIdx != null) {
    final int? initAnimIdx = built.states[initialIdx].animationIndex;
    if (initAnimIdx != null && initAnimIdx < doc.animations.length) {
      primaryCompIndex = doc.animations[initAnimIdx].compositionIndex;
    }
    transitions.add(
      IrStateTransition(fromStateIndex: 0, toStateIndex: initialIdx),
    );
  }

  final _SmListenerSink listenerSink = (
    listeners: <IrStateMachineListener>[],
    registered: <(int, PointerListenerEvent, int)>{},
    primaryCompIndex: primaryCompIndex,
  );
  final _SmTransitionContext trCtx = (
    doc: doc,
    inputs: smInputs,
    listenerSink: listenerSink,
    stateIndexByName: built.indexByName,
    loopCountByStateIdx: built.loopCountByStateIdx,
  );

  _smLowerAllTransitions(rawStates, smJson['transitions'], trCtx, transitions);
  _smLowerListeners(doc, smJson, smInputs, listenerSink);

  return IrStateMachine(
    name: (smJson['id'] as String?) ?? (smJson['name'] as String?) ?? smId,
    compositionIndex: primaryCompIndex,
    inputs: smInputs.inputs,
    layers: <IrStateMachineLayer>[
      IrStateMachineLayer(
        name: 'default',
        states: built.states,
        transitions: transitions,
      ),
    ],
    listeners: listenerSink.listeners,
  );
}

// ---------------------------------------------------------------------------
// Input registration helpers
// ---------------------------------------------------------------------------

double _smCodeForStringInput(
  _SmInputs smInputs,
  String inputName,
  String value,
) {
  final Map<String, double> table =
      smInputs.stringCodes.putIfAbsent(inputName, () => <String, double>{});
  return table.putIfAbsent(value, () => table.length.toDouble());
}

int _smEnsureInput(
  _SmInputs smInputs,
  String name,
  StateMachineInputKind kind, {
  bool defaultBool = false,
  double defaultNumber = 0.0,
}) {
  final int? existing = smInputs.indexByName[name];
  if (existing != null) return existing;
  final int idx = smInputs.inputs.length;
  smInputs.inputs.add(
    IrStateMachineInput(
      name: name,
      kind: kind,
      defaultBool: defaultBool,
      defaultNumber: defaultNumber,
    ),
  );
  smInputs.indexByName[name] = idx;
  return idx;
}

void _smParseDeclaredInputs(Object? rawInputs, _SmInputs smInputs) {
  final List<Map<String, Object?>> entries = <Map<String, Object?>>[];
  if (rawInputs is List<Object?>) {
    for (final Object? item in rawInputs) {
      if (item is Map<String, Object?>) entries.add(item);
    }
  } else if (rawInputs is Map<String, Object?>) {
    for (final MapEntry<String, Object?> e in rawInputs.entries) {
      if (e.value case final Map<String, Object?> val) {
        final Map<String, Object?> copy = Map<String, Object?>.of(val);
        copy.putIfAbsent('name', () => e.key);
        entries.add(copy);
      }
    }
  }
  for (final Map<String, Object?> inp in entries) {
    _smRegisterDeclaredInput(inp, smInputs);
  }
}

void _smRegisterDeclaredInput(Map<String, Object?> inp, _SmInputs smInputs) {
  final String name = (inp['name'] ?? inp['id'] ?? '').toString();
  if (name.isEmpty) return;
  final String type = (inp['type'] ?? '').toString().toLowerCase();
  final Object? v = inp['value'];
  switch (type) {
    case 'boolean' || 'bool':
      _smEnsureInput(
        smInputs,
        name,
        StateMachineInputKind.boolean,
        defaultBool: v == true || v == 1,
      );
    case 'numeric' || 'number':
      _smEnsureInput(
        smInputs,
        name,
        StateMachineInputKind.number,
        defaultNumber: _num(v, 0.0),
      );
    case 'string':
      _smEnsureInput(
        smInputs,
        name,
        StateMachineInputKind.number,
        defaultNumber:
            _smCodeForStringInput(smInputs, name, (v ?? '').toString()),
      );
    case 'event' || 'trigger':
      _smEnsureInput(smInputs, name, StateMachineInputKind.trigger);
    default:
      _smRegisterInferredInput(smInputs, name, v);
  }
}

void _smRegisterInferredInput(_SmInputs smInputs, String name, Object? v) {
  if (v is bool) {
    _smEnsureInput(
      smInputs,
      name,
      StateMachineInputKind.boolean,
      defaultBool: v,
    );
  } else if (v is num) {
    _smEnsureInput(
      smInputs,
      name,
      StateMachineInputKind.number,
      defaultNumber: v.toDouble(),
    );
  } else if (v is String) {
    _smEnsureInput(
      smInputs,
      name,
      StateMachineInputKind.number,
      defaultNumber: _smCodeForStringInput(smInputs, name, v),
    );
  } else {
    _smEnsureInput(smInputs, name, StateMachineInputKind.trigger);
  }
}

// ---------------------------------------------------------------------------
// State & animation resolution
// ---------------------------------------------------------------------------

_SmBuiltStates _smBuildStates(
  IrDocument doc,
  List<Object?> rawStates,
  _DotLottieAnimIndexMaps indexMaps,
) {
  final List<IrState> states = <IrState>[
    IrState(kind: StateKind.entry, name: 'Entry'),
  ];
  final Map<String, int> indexByName = <String, int>{};
  final Map<int, int> loopCountByStateIdx = <int, int>{};
  int? firstPlaybackIdx;
  int primaryCompIndex = 0;

  for (final Object? rawSt in rawStates) {
    if (rawSt is! Map<String, Object?>) continue;
    final int stateIdx = states.length;
    final String name = (rawSt['name'] ?? '').toString();
    if (name.isNotEmpty) indexByName[name] = stateIdx;
    final ({IrState state, int loopCount, int? playbackAnimIdx}) built =
        _smBuildSingleState(doc, rawSt, stateIdx, indexMaps);
    if (built.loopCount > 0) loopCountByStateIdx[stateIdx] = built.loopCount;
    final int? animIdx = built.playbackAnimIdx;
    if (animIdx != null && firstPlaybackIdx == null) {
      firstPlaybackIdx = stateIdx;
      if (animIdx < doc.animations.length) {
        primaryCompIndex = doc.animations[animIdx].compositionIndex;
      }
    }
    states.add(built.state);
  }
  return (
    states: states,
    indexByName: indexByName,
    loopCountByStateIdx: loopCountByStateIdx,
    firstPlaybackIdx: firstPlaybackIdx,
    primaryCompIndex: primaryCompIndex,
  );
}

({IrState state, int loopCount, int? playbackAnimIdx}) _smBuildSingleState(
  IrDocument doc,
  Map<String, Object?> rawSt,
  int stateIdx,
  _DotLottieAnimIndexMaps indexMaps,
) {
  final String name = (rawSt['name'] ?? '').toString();
  final String type =
      (rawSt['type'] ?? 'PlaybackState').toString().toLowerCase();
  final List<String> enterEvs = _smExtractActionEvents(rawSt['entryActions']);
  final List<String> exitEvs = _smExtractActionEvents(rawSt['exitActions']);

  if (type == 'globalstate' || type == 'any') {
    return (
      state: IrState(
        kind: StateKind.any,
        name: name.isNotEmpty ? name : 'GlobalState',
        enterEvents: enterEvs,
        exitEvents: exitEvs,
      ),
      loopCount: 0,
      playbackAnimIdx: null,
    );
  }
  if (type == 'finalstate' || type == 'exitstate' || type == 'exit') {
    return (
      state: IrState(
        kind: StateKind.exit,
        name: name.isNotEmpty ? name : 'Exit',
        enterEvents: enterEvs,
        exitEvents: exitEvs,
      ),
      loopCount: 0,
      playbackAnimIdx: null,
    );
  }
  final int animIdx = _smResolveAnimationForState(doc, rawSt, indexMaps);
  double spd = _num(rawSt['speed'], 1.0);
  final String modeStr = (rawSt['mode'] ?? '').toString().toLowerCase();
  if (modeStr == 'reverse' || modeStr == 'reversebounce') {
    spd = spd == 0.0 ? 0.0 : -spd.abs();
  }
  return (
    state: IrState(
      kind: StateKind.animation,
      name: name.isNotEmpty ? name : 'State_$stateIdx',
      animationIndex: animIdx,
      speed: spd,
      enterEvents: enterEvs,
      exitEvents: exitEvs,
    ),
    loopCount: _int(rawSt['loopCount'], 0),
    playbackAnimIdx: animIdx,
  );
}

List<String> _smExtractActionEvents(Object? rawActions) {
  final List<String> evs = <String>[];
  for (final Object? act in _list(rawActions)) {
    if (act is! Map<String, Object?>) continue;
    final String aType = (act['type'] ?? '').toString().toLowerCase();
    if (aType != 'firecustomevent' && aType != 'fireevent') continue;
    final String ev = (act['value'] ?? act['name'] ?? '').toString();
    if (ev.isNotEmpty) evs.add(ev);
  }
  return evs;
}

int _smResolveAnimationForState(
  IrDocument doc,
  Map<String, Object?> st,
  _DotLottieAnimIndexMaps indexMaps,
) {
  final (:int? animIdx, :int? compIdx) = _smLookupBaseAnimation(
    doc,
    (st['animation'] ?? st['animationId'])?.toString(),
    indexMaps,
  );
  int? resolvedAnim = animIdx;
  final String? markerName = (st['marker'] ?? st['segment'])?.toString();
  if (markerName != null && markerName.isNotEmpty) {
    final int? mIdx = (compIdx != null
            ? indexMaps.markerIndexByCompAndName[(compIdx, markerName)]
            : null) ??
        indexMaps.markerIndexByName[markerName];
    if (mIdx != null) resolvedAnim = mIdx;
  }
  resolvedAnim ??= doc.animations.isNotEmpty ? 0 : null;
  if (resolvedAnim == null || resolvedAnim >= doc.animations.length) return 0;

  final AnimationLoopMode? desiredLoop = _smDesiredLoopMode(st);
  final IrAnimation baseClip = doc.animations[resolvedAnim];
  if (desiredLoop == null || baseClip.loopMode == desiredLoop) {
    return resolvedAnim;
  }
  // Clone a lightweight clip variant so the primary clip is not mutated.
  final String stName = (st['name'] ?? 'state').toString();
  final int cloneIdx = doc.animations.length;
  doc.animations.add(
    IrAnimation(
      name: '${baseClip.name ?? 'clip'}_$stName',
      compositionIndex: baseClip.compositionIndex,
      fps: baseClip.fps,
      inPoint: baseClip.inPoint,
      outPoint: baseClip.outPoint,
      loopMode: desiredLoop,
      speed: baseClip.speed,
      tracks: _cloneTracks(baseClip.tracks),
    ),
  );
  return cloneIdx;
}

({int? animIdx, int? compIdx}) _smLookupBaseAnimation(
  IrDocument doc,
  String? animId,
  _DotLottieAnimIndexMaps indexMaps,
) {
  if (animId == null || animId.isEmpty) return (animIdx: null, compIdx: null);
  final int? cachedAnim = indexMaps.animIndexById[animId];
  if (cachedAnim != null) {
    return (animIdx: cachedAnim, compIdx: indexMaps.compIndexByAnimId[animId]);
  }
  for (int i = 0; i < doc.animations.length; i++) {
    if (doc.animations[i].name == animId) {
      return (animIdx: i, compIdx: doc.animations[i].compositionIndex);
    }
  }
  return (animIdx: null, compIdx: null);
}

AnimationLoopMode? _smDesiredLoopMode(Map<String, Object?> st) {
  final String modeStr = (st['mode'] ?? '').toString().toLowerCase();
  if (modeStr == 'bounce' || modeStr == 'reversebounce') {
    return AnimationLoopMode.pingPong;
  }
  final Object? loopRaw = st['loop'];
  final bool? loopFlag =
      loopRaw is bool ? loopRaw : (loopRaw is num ? loopRaw != 0 : null);
  if (loopFlag == false) return AnimationLoopMode.oneShot;
  if (loopFlag == true) return AnimationLoopMode.loop;
  return null;
}

// ---------------------------------------------------------------------------
// Transitions, guards & pointer trigger helpers
// ---------------------------------------------------------------------------

int _smResolveTargetNodeId(
  IrDocument doc,
  int primaryCompIndex,
  String? targetName,
) {
  if (primaryCompIndex >= doc.compositions.length ||
      targetName == null ||
      targetName.isEmpty) {
    return 0;
  }
  final List<IrNode> nodes = doc.compositions[primaryCompIndex].nodes;
  for (final IrNode n in nodes) {
    if (n.name == targetName) return n.id;
  }
  final String lower = targetName.toLowerCase();
  for (final IrNode n in nodes) {
    if (n.name?.toLowerCase() == lower) return n.id;
  }
  return 0;
}

IrTransitionCondition _smBuildEventTriggerCondition(
  _SmTransitionContext trCtx,
  String eventName,
  String? targetLayerName,
) {
  final PointerListenerEvent? ptrEv = _parseDotLottiePointerEvent(eventName);
  final int trigIdx;
  if (ptrEv != null) {
    final String name =
        eventName.isNotEmpty ? eventName : '__dotlottie_${ptrEv.name}';
    trigIdx = _smEnsureInput(trCtx.inputs, name, StateMachineInputKind.trigger);
    final int nodeId = _smResolveTargetNodeId(
      trCtx.doc,
      trCtx.listenerSink.primaryCompIndex,
      targetLayerName,
    );
    if (trCtx.listenerSink.registered.add((nodeId, ptrEv, trigIdx))) {
      trCtx.listenerSink.listeners.add(
        IrStateMachineListener(
          targetNodeId: nodeId,
          event: ptrEv,
          inputIndex: trigIdx,
        ),
      );
    }
  } else {
    trigIdx = _smEnsureInput(
      trCtx.inputs,
      eventName,
      StateMachineInputKind.trigger,
    );
  }
  return IrTransitionCondition(
    inputIndex: trigIdx,
    op: ConditionOp.equal,
    boolValue: true,
  );
}

void _smLowerAllTransitions(
  List<Object?> rawStates,
  Object? topLevelTransitions,
  _SmTransitionContext trCtx,
  List<IrStateTransition> transitions,
) {
  for (final Object? rawSt in rawStates) {
    if (rawSt is! Map<String, Object?>) continue;
    final int? fromIdx =
        trCtx.stateIndexByName[(rawSt['name'] ?? '').toString()];
    if (fromIdx == null) continue;
    for (final Object? rawTr in _list(rawSt['transitions'])) {
      if (rawTr is Map<String, Object?>) {
        _smLowerTransition(fromIdx, rawTr, trCtx, transitions);
      }
    }
  }
  for (final Object? rawTr in _list(topLevelTransitions)) {
    if (rawTr is! Map<String, Object?>) continue;
    final String fromName =
        (rawTr['fromState'] ?? rawTr['from'] ?? '').toString();
    final int? fromIdx = trCtx.stateIndexByName[fromName];
    if (fromIdx != null) {
      _smLowerTransition(fromIdx, rawTr, trCtx, transitions);
    }
  }
}

void _smLowerTransition(
  int fromIdx,
  Map<String, Object?> tr,
  _SmTransitionContext trCtx,
  List<IrStateTransition> transitions,
) {
  final String toName =
      (tr['toState'] ?? tr['target'] ?? tr['to'] ?? '').toString();
  final int? toIdx = trCtx.stateIndexByName[toName];
  if (toIdx == null) return;

  final List<IrTransitionCondition> conds = <IrTransitionCondition>[];
  final int stateLoopCount = trCtx.loopCountByStateIdx[fromIdx] ?? 0;
  final String? trTarget = (tr['target'] ?? tr['layerName'])?.toString();

  bool hasExitTime = _smApplyTransitionEvent(tr, trTarget, trCtx, conds);
  for (final Object? rawGuard in _list(tr['guards'])) {
    if (rawGuard is! Map<String, Object?>) continue;
    if (_smApplyTransitionGuard(rawGuard, trTarget, trCtx, conds)) {
      hasExitTime = true;
    }
  }

  final List<Object?> easing = _list(tr['easing']);
  final bool hasCubic = easing.length >= 4;
  transitions.add(
    IrStateTransition(
      fromStateIndex: fromIdx,
      toStateIndex: toIdx,
      durationSeconds: _num(tr['duration'], 0.0),
      hasExitTime: hasExitTime,
      exitTimeNormalized:
          hasExitTime && stateLoopCount > 0 ? stateLoopCount.toDouble() : 1.0,
      hasCubicEasing: hasCubic,
      easingX1: hasCubic ? _num(easing[0], 0.0) : 0.0,
      easingY1: hasCubic ? _num(easing[1], 0.0) : 0.0,
      easingX2: hasCubic ? _num(easing[2], 1.0) : 1.0,
      easingY2: hasCubic ? _num(easing[3], 1.0) : 1.0,
      conditions: conds,
    ),
  );
}

bool _smApplyTransitionEvent(
  Map<String, Object?> tr,
  String? trTarget,
  _SmTransitionContext trCtx,
  List<IrTransitionCondition> conds,
) {
  final String trType = (tr['type'] ?? '').toString();
  final String? trEvent = tr['event']?.toString();
  if (tr['onComplete'] == true ||
      trType.toLowerCase() == 'oncomplete' ||
      trEvent?.toLowerCase() == 'oncomplete') {
    return true;
  }
  if (trEvent != null && trEvent.isNotEmpty) {
    conds.add(_smBuildEventTriggerCondition(trCtx, trEvent, trTarget));
    return false;
  }
  if (_parseDotLottiePointerEvent(trType) != null) {
    conds.add(_smBuildEventTriggerCondition(trCtx, trType, trTarget));
  }
  return false;
}

bool _smApplyTransitionGuard(
  Map<String, Object?> rawGuard,
  String? trTarget,
  _SmTransitionContext trCtx,
  List<IrTransitionCondition> conds,
) {
  final String gType = (rawGuard['type'] ?? '').toString().toLowerCase();
  final String inputName =
      (rawGuard['inputName'] ?? rawGuard['input'] ?? rawGuard['event'] ?? '')
          .toString();
  final ConditionOp op = _parseDotLottieConditionOp(
    (rawGuard['conditionType'] ?? rawGuard['op'])?.toString(),
  );
  final Object? cmp = rawGuard['compareTo'] ?? rawGuard['value'];

  switch (gType) {
    case 'boolean' || 'bool' when inputName.isNotEmpty:
      conds.add(
        IrTransitionCondition(
          inputIndex: _smEnsureInput(
            trCtx.inputs,
            inputName,
            StateMachineInputKind.boolean,
          ),
          op: op == ConditionOp.notEqual
              ? ConditionOp.notEqual
              : ConditionOp.equal,
          boolValue: cmp == true || cmp == 1,
        ),
      );
    case 'numeric' || 'number' when inputName.isNotEmpty:
      conds.add(
        IrTransitionCondition(
          inputIndex: _smEnsureInput(
            trCtx.inputs,
            inputName,
            StateMachineInputKind.number,
          ),
          op: op,
          numberValue: _num(cmp, 0.0),
        ),
      );
    case 'string' when inputName.isNotEmpty:
      conds.add(
        IrTransitionCondition(
          inputIndex: _smEnsureInput(
            trCtx.inputs,
            inputName,
            StateMachineInputKind.number,
          ),
          op: op == ConditionOp.notEqual
              ? ConditionOp.notEqual
              : ConditionOp.equal,
          numberValue: _smCodeForStringInput(
              trCtx.inputs, inputName, (cmp ?? '').toString()),
        ),
      );
    case 'event' || 'trigger':
      final String evName =
          inputName.isNotEmpty ? inputName : (cmp?.toString() ?? '');
      if (evName.toLowerCase() == 'oncomplete') return true;
      if (evName.isNotEmpty) {
        conds.add(
          _smBuildEventTriggerCondition(
            trCtx,
            evName,
            (rawGuard['target'] ?? trTarget)?.toString(),
          ),
        );
      }
    default:
      break;
  }
  return false;
}

// ---------------------------------------------------------------------------
// Pointer listeners & interactions
// ---------------------------------------------------------------------------

void _smLowerListeners(
  IrDocument doc,
  Map<String, Object?> smJson,
  _SmInputs smInputs,
  _SmListenerSink sink,
) {
  final List<Object?> rawListeners = <Object?>[
    ..._list(smJson['listeners']),
    ..._list(smJson['interactions']),
  ];
  for (final Object? rawLst in rawListeners) {
    if (rawLst is Map<String, Object?>) {
      _smLowerListenerEntry(doc, rawLst, smInputs, sink);
    }
  }
}

void _smLowerListenerEntry(
  IrDocument doc,
  Map<String, Object?> rawLst,
  _SmInputs smInputs,
  _SmListenerSink sink,
) {
  final PointerListenerEvent? ptrEv =
      _parseDotLottiePointerEvent((rawLst['type'] ?? '').toString());
  if (ptrEv == null) return;
  final int nodeId = _smResolveTargetNodeId(
    doc,
    sink.primaryCompIndex,
    (rawLst['target'] ?? rawLst['layerName'])?.toString(),
  );

  final List<Object?> actions = _list(rawLst['actions']);
  if (actions.isEmpty) {
    final String inpName = (rawLst['inputName'] ?? '').toString();
    if (inpName.isEmpty) return;
    sink.listeners.add(
      IrStateMachineListener(
        targetNodeId: nodeId,
        event: ptrEv,
        inputIndex: _smEnsureInput(
          smInputs,
          inpName,
          StateMachineInputKind.trigger,
        ),
      ),
    );
    return;
  }
  for (final Object? rawAct in actions) {
    if (rawAct is! Map<String, Object?>) continue;
    final IrStateMachineListener? listener =
        _smLowerListenerAction(rawAct, nodeId, ptrEv, smInputs);
    if (listener != null) sink.listeners.add(listener);
  }
}

IrStateMachineListener? _smLowerListenerAction(
  Map<String, Object?> rawAct,
  int nodeId,
  PointerListenerEvent ptrEv,
  _SmInputs smInputs,
) {
  final String aType = (rawAct['type'] ?? '').toString().toLowerCase();
  final String inpName =
      (rawAct['inputName'] ?? rawAct['input'] ?? '').toString();
  switch (aType) {
    case 'toggle' when inpName.isNotEmpty:
      return IrStateMachineListener(
        targetNodeId: nodeId,
        event: ptrEv,
        inputIndex: _smEnsureInput(
          smInputs,
          inpName,
          StateMachineInputKind.boolean,
        ),
        toggleBool: true,
      );
    case 'setboolean' || 'setbool' when inpName.isNotEmpty:
      final Object? v = rawAct['value'];
      return IrStateMachineListener(
        targetNodeId: nodeId,
        event: ptrEv,
        inputIndex: _smEnsureInput(
          smInputs,
          inpName,
          StateMachineInputKind.boolean,
        ),
        boolValue: v == true || v == 1,
      );
    case 'setnumeric' || 'setnumber' when inpName.isNotEmpty:
      return IrStateMachineListener(
        targetNodeId: nodeId,
        event: ptrEv,
        inputIndex: _smEnsureInput(
          smInputs,
          inpName,
          StateMachineInputKind.number,
        ),
        numberValue: _num(rawAct['value'], 0.0),
      );
    case 'setstring' when inpName.isNotEmpty:
      return IrStateMachineListener(
        targetNodeId: nodeId,
        event: ptrEv,
        inputIndex: _smEnsureInput(
          smInputs,
          inpName,
          StateMachineInputKind.number,
        ),
        numberValue: _smCodeForStringInput(
          smInputs,
          inpName,
          (rawAct['value'] ?? '').toString(),
        ),
      );
    case 'firecustomevent' || 'fireevent':
      final String evName =
          (rawAct['value'] ?? rawAct['name'] ?? '').toString();
      if (evName.isEmpty) return null;
      return IrStateMachineListener(
        targetNodeId: nodeId,
        event: ptrEv,
        inputIndex: kNoResourceId,
        fireEventName: evName,
      );
    default:
      if (inpName.isEmpty) return null;
      return IrStateMachineListener(
        targetNodeId: nodeId,
        event: ptrEv,
        inputIndex: _smEnsureInput(
          smInputs,
          inpName,
          StateMachineInputKind.trigger,
        ),
      );
  }
}
