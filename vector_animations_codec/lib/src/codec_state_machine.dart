// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'codec.dart';

void _writeStateMachinesSection(
  AnimationWriteBuffer out,
  List<StateMachineData> stateMachines,
) {
  if (stateMachines.isEmpty) return;
  out
    ..putUint8(SectionTag.stateMachines)
    ..putVarUint(stateMachines.length);
  for (final StateMachineData sm in stateMachines) {
    _writeStateMachine(out, sm);
  }
}

List<StateMachineData> _readStateMachinesSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 6);
  return List<StateMachineData>.generate(
    count,
    (_) => _readStateMachine(buf),
  );
}

void _writeStateMachine(AnimationWriteBuffer out, StateMachineData sm) {
  out
    ..putUint16(sm.nameId)
    ..putVarUint(sm.compositionIndex)
    ..putVarUint(sm.inputs.length);

  for (final StateMachineInputData input in sm.inputs) {
    out
      ..putUint16(input.nameId)
      ..putUint8(input.kind.index);
    switch (input.kind) {
      case StateMachineInputKind.boolean:
        out.putBool(input.defaultBool);
      case StateMachineInputKind.number:
        out.putFloat32(input.defaultNumber);
      case StateMachineInputKind.trigger:
        break;
    }
  }

  out.putVarUint(sm.layers.length);
  for (final StateMachineLayerData layer in sm.layers) {
    out
      ..putUint16(layer.nameId)
      ..putVarUint(layer.states.length);
    for (final StateData st in layer.states) {
      _writeStateMachineState(out, st);
    }
    out.putVarUint(layer.transitions.length);
    for (final StateTransitionData tr in layer.transitions) {
      _writeStateMachineTransition(out, tr);
    }
  }

  out.putVarUint(sm.listeners.length);
  for (final StateMachineListenerData listener in sm.listeners) {
    _writeStateMachineListener(out, listener);
  }
}

int _computeStateExtFlags(StateData st) {
  final bool hasChildVmPaths = st.blendChildren.any(
    (Blend1DChildData c) => c.mixVmPath != null && c.mixVmPath!.isNotEmpty,
  );
  return (st.blendAdditive ? 1 : 0) |
      (st.enterEventNameIds.isNotEmpty ? 2 : 0) |
      (st.exitEventNameIds.isNotEmpty ? 4 : 0) |
      (hasChildVmPaths ? 8 : 0);
}

void _writeStateMachineState(AnimationWriteBuffer out, StateData st) {
  final bool hasSpeed =
      st.kind == StateKind.animation && (st.speed - 1.0).abs() > 1e-5;
  final Uint16List? blendVmPath = st.blendVmPath;
  final bool hasBlendVmPath = blendVmPath != null && blendVmPath.isNotEmpty;
  final int stateExtFlags = _computeStateExtFlags(st);
  final int kindByte = st.kind.index |
      (hasSpeed ? 0x20 : 0) |
      (hasBlendVmPath ? 0x40 : 0) |
      (stateExtFlags != 0 ? 0x80 : 0);
  out
    ..putUint8(kindByte)
    ..putUint16(st.nameId);
  switch (st.kind) {
    case StateKind.animation:
      out.putUint16(st.animationIndex);
      if (hasSpeed) {
        out.putFloat32(st.speed);
      }
    case StateKind.blend1D:
    case StateKind.blendDirect:
      out
        ..putUint16(st.blendInputIndex)
        ..putVarUint(st.blendChildren.length);
      for (final Blend1DChildData child in st.blendChildren) {
        out
          ..putUint16(child.animationIndex)
          ..putFloat32(child.value);
      }
      if (hasBlendVmPath) {
        _writeUint16List(out, blendVmPath);
      }
    case StateKind.entry:
    case StateKind.exit:
    case StateKind.any:
      break;
  }
  if (stateExtFlags != 0) {
    _writeStateExt(out, st, stateExtFlags);
  }
}

void _writeStateExt(
  AnimationWriteBuffer out,
  StateData st,
  int stateExtFlags,
) {
  out.putUint8(stateExtFlags);
  if ((stateExtFlags & 2) != 0) {
    _writeUint16IntList(out, st.enterEventNameIds);
  }
  if ((stateExtFlags & 4) != 0) {
    _writeUint16IntList(out, st.exitEventNameIds);
  }
  if ((stateExtFlags & 8) != 0) {
    for (final Blend1DChildData child in st.blendChildren) {
      final Uint16List? p = child.mixVmPath;
      if (p != null) {
        _writeUint16List(out, p);
      } else {
        out.putVarUint(0);
      }
    }
  }
}

void _writeStateMachineTransition(
  AnimationWriteBuffer out,
  StateTransitionData tr,
) {
  final int trFlags = (tr.hasExitTime ? 1 : 0) |
      (tr.hasCubicEasing ? 2 : 0) |
      (tr.enableEarlyExit ? 4 : 0) |
      (tr.hasElasticEasing ? 8 : 0) |
      (tr.startEventNameIds.isNotEmpty ? 16 : 0) |
      (tr.endEventNameIds.isNotEmpty ? 32 : 0);
  out
    ..putVarUint(tr.fromStateIndex)
    ..putVarUint(tr.toStateIndex)
    ..putFloat32(tr.durationSeconds)
    ..putUint8(trFlags)
    ..putFloat32(tr.exitTimeNormalized);
  if (tr.hasCubicEasing || tr.hasElasticEasing) {
    out
      ..putFloat32(tr.easingX1)
      ..putFloat32(tr.easingY1)
      ..putFloat32(tr.easingX2)
      ..putFloat32(tr.easingY2);
  }
  out.putVarUint(tr.conditions.length);
  for (final TransitionConditionData cond in tr.conditions) {
    out
      ..putVarUint(cond.inputIndex)
      ..putUint8(cond.op.index)
      ..putBool(cond.boolValue)
      ..putFloat32(cond.numberValue);
  }
  if (tr.startEventNameIds.isNotEmpty) {
    _writeUint16IntList(out, tr.startEventNameIds);
  }
  if (tr.endEventNameIds.isNotEmpty) {
    _writeUint16IntList(out, tr.endEventNameIds);
  }
}

void _writeStateMachineListener(
  AnimationWriteBuffer out,
  StateMachineListenerData listener,
) {
  int extFlags = 0;
  if (listener.nestedPrecompNodeIndex != kNoResourceId) extFlags |= 1 << 0;
  if (listener.fireEventNameId != kNoResourceId) extFlags |= 1 << 1;
  if (listener.listenEventNameId != kNoResourceId) extFlags |= 1 << 2;
  if (listener.alignTargetNodeIndex != kNoResourceId) extFlags |= 1 << 3;
  final int evByte = listener.event.index |
      (listener.toggleBool ? 0x10 : 0) |
      (extFlags != 0 ? 0x20 : 0);
  out
    ..putVarUint(listener.targetNodeIndex)
    ..putUint8(evByte)
    ..putVarUint(listener.inputIndex)
    ..putBool(listener.boolValue)
    ..putFloat32(listener.numberValue);
  if (extFlags == 0) return;
  out.putUint8(extFlags);
  if ((extFlags & (1 << 0)) != 0) {
    out.putVarUint(listener.nestedPrecompNodeIndex);
  }
  if ((extFlags & (1 << 1)) != 0) {
    out.putUint16(listener.fireEventNameId);
  }
  if ((extFlags & (1 << 2)) != 0) {
    out.putUint16(listener.listenEventNameId);
  }
  if ((extFlags & (1 << 3)) != 0) {
    out.putVarUint(listener.alignTargetNodeIndex);
  }
}

StateMachineData _readStateMachine(AnimationReadBuffer buf) {
  final int nameId = buf.getUint16();
  final int compIndex = buf.getVarUint();
  final int inputCount = buf.getVarUint();
  buf.requireCount(inputCount, minBytesPerItem: 3);
  final List<StateMachineInputData> inputs =
      List<StateMachineInputData>.generate(inputCount, (_) {
    final int inNameId = buf.getUint16();
    final StateMachineInputKind kind =
        _readEnum(buf, StateMachineInputKind.values, 'StateMachineInputKind');
    bool defaultBool = false;
    double defaultNumber = 0.0;
    switch (kind) {
      case StateMachineInputKind.boolean:
        defaultBool = buf.getBool();
      case StateMachineInputKind.number:
        defaultNumber = buf.getFloat32();
      case StateMachineInputKind.trigger:
        break;
    }
    return StateMachineInputData(
      nameId: inNameId,
      kind: kind,
      defaultBool: defaultBool,
      defaultNumber: defaultNumber,
    );
  });

  final int layerCount = buf.getVarUint();
  buf.requireCount(layerCount, minBytesPerItem: 4);
  final List<StateMachineLayerData> layers =
      List<StateMachineLayerData>.generate(
    layerCount,
    (_) => _readStateMachineLayer(buf),
  );

  final int listenerCount = buf.getVarUint();
  buf.requireCount(listenerCount, minBytesPerItem: 8);
  final List<StateMachineListenerData> listeners =
      List<StateMachineListenerData>.generate(
    listenerCount,
    (_) => _readStateMachineListener(buf),
  );

  return StateMachineData(
    nameId: nameId,
    compositionIndex: compIndex,
    inputs: inputs,
    layers: layers,
    listeners: listeners,
  );
}

StateMachineLayerData _readStateMachineLayer(AnimationReadBuffer buf) {
  final int layerNameId = buf.getUint16();
  final int stateCount = buf.getVarUint();
  buf.requireCount(stateCount, minBytesPerItem: 3);
  final List<StateData> states = List<StateData>.generate(
    stateCount,
    (_) => _readStateMachineState(buf),
  );
  final int trCount = buf.getVarUint();
  buf.requireCount(trCount, minBytesPerItem: 12);
  final List<StateTransitionData> transitions =
      List<StateTransitionData>.generate(
    trCount,
    (_) => _readStateMachineTransition(buf),
  );
  return StateMachineLayerData(
    nameId: layerNameId,
    states: states,
    transitions: transitions,
  );
}

StateData _readStateMachineState(AnimationReadBuffer buf) {
  final int kindByte = buf.getUint8();
  final StateKind kind =
      _enumAt(kindByte & 0x1F, StateKind.values, 'StateKind');
  final bool hasSpeed = (kindByte & 0x20) != 0;
  final bool hasBlendVmPath = (kindByte & 0x40) != 0;
  final bool hasStateExt = (kindByte & 0x80) != 0;
  final int stateNameId = buf.getUint16();
  int animIdx = kNoResourceId;
  double stateSpeed = 1.0;
  int blendInputIdx = kNoResourceId;
  List<Blend1DChildData> blendChildren = const <Blend1DChildData>[];
  Uint16List? blendVmPath;
  bool blendAdditive = false;
  List<int> enterEventIds = const <int>[];
  List<int> exitEventIds = const <int>[];
  switch (kind) {
    case StateKind.animation:
      animIdx = buf.getUint16();
      if (hasSpeed) {
        stateSpeed = buf.getFloat32();
      }
    case StateKind.blend1D:
    case StateKind.blendDirect:
      blendInputIdx = buf.getUint16();
      final int bc = buf.getVarUint();
      buf.requireCount(bc, minBytesPerItem: 6);
      blendChildren = List<Blend1DChildData>.generate(
        bc,
        (_) => Blend1DChildData(
          animationIndex: buf.getUint16(),
          value: buf.getFloat32(),
        ),
      );
      if (hasBlendVmPath) {
        blendVmPath = _readUint16List(buf);
      }
    case StateKind.entry:
    case StateKind.exit:
    case StateKind.any:
      break;
  }
  if (hasStateExt) {
    final int extFlags = buf.getUint8();
    blendAdditive = (extFlags & 1) != 0;
    if ((extFlags & 2) != 0) enterEventIds = _readUint16IntList(buf);
    if ((extFlags & 4) != 0) exitEventIds = _readUint16IntList(buf);
    if ((extFlags & 8) != 0 && blendChildren.isNotEmpty) {
      blendChildren = List<Blend1DChildData>.generate(
        blendChildren.length,
        (int ci) {
          final Blend1DChildData base = blendChildren[ci];
          return Blend1DChildData(
            animationIndex: base.animationIndex,
            value: base.value,
            mixVmPath: _readOptionalUint16List(buf),
          );
        },
      );
    }
  }
  return StateData(
    kind: kind,
    nameId: stateNameId,
    animationIndex: animIdx,
    speed: stateSpeed,
    blendInputIndex: blendInputIdx,
    blendChildren: blendChildren,
    blendVmPath: blendVmPath,
    blendAdditive: blendAdditive,
    enterEventNameIds: enterEventIds,
    exitEventNameIds: exitEventIds,
  );
}

StateTransitionData _readStateMachineTransition(AnimationReadBuffer buf) {
  final int fromIdx = buf.getVarUint();
  final int toIdx = buf.getVarUint();
  final double dur = buf.getFloat32();
  final int trFlags = buf.getUint8();
  final bool hasCubic = (trFlags & 2) != 0;
  final bool hasElastic = (trFlags & 8) != 0;
  final double exitTime = buf.getFloat32();
  double ex1 = 0.0, ey1 = 0.0, ex2 = 1.0, ey2 = 1.0;
  if (hasCubic || hasElastic) {
    ex1 = buf.getFloat32();
    ey1 = buf.getFloat32();
    ex2 = buf.getFloat32();
    ey2 = buf.getFloat32();
  }
  final int condCount = buf.getVarUint();
  buf.requireCount(condCount, minBytesPerItem: 7);
  final List<TransitionConditionData> conds =
      List<TransitionConditionData>.generate(
    condCount,
    (_) => TransitionConditionData(
      inputIndex: buf.getVarUint(),
      op: _readEnum(buf, ConditionOp.values, 'ConditionOp'),
      boolValue: buf.getBool(),
      numberValue: buf.getFloat32(),
    ),
  );
  final List<int> startEventIds =
      (trFlags & 16) != 0 ? _readUint16IntList(buf) : const <int>[];
  final List<int> endEventIds =
      (trFlags & 32) != 0 ? _readUint16IntList(buf) : const <int>[];
  return StateTransitionData(
    fromStateIndex: fromIdx,
    toStateIndex: toIdx,
    durationSeconds: dur,
    hasExitTime: (trFlags & 1) != 0,
    exitTimeNormalized: exitTime,
    hasCubicEasing: hasCubic,
    hasElasticEasing: hasElastic,
    enableEarlyExit: (trFlags & 4) != 0,
    easingX1: ex1,
    easingY1: ey1,
    easingX2: ex2,
    easingY2: ey2,
    conditions: conds,
    startEventNameIds: startEventIds,
    endEventNameIds: endEventIds,
  );
}

StateMachineListenerData _readStateMachineListener(AnimationReadBuffer buf) {
  final int targetNode = buf.getVarUint();
  final int evByte = buf.getUint8();
  final int inputIndex = buf.getVarUint();
  final bool boolVal = buf.getBool();
  final double numVal = buf.getFloat32();
  int nestedPrecomp = kNoResourceId;
  int fireEvent = kNoResourceId;
  int listenEvent = kNoResourceId;
  int alignTarget = kNoResourceId;
  if ((evByte & 0x20) != 0) {
    final int extFlags = buf.getUint8();
    if ((extFlags & (1 << 0)) != 0) nestedPrecomp = buf.getVarUint();
    if ((extFlags & (1 << 1)) != 0) fireEvent = buf.getUint16();
    if ((extFlags & (1 << 2)) != 0) listenEvent = buf.getUint16();
    if ((extFlags & (1 << 3)) != 0) alignTarget = buf.getVarUint();
  }
  return StateMachineListenerData(
    targetNodeIndex: targetNode,
    event: _enumAt(
      evByte & 0x0F,
      PointerListenerEvent.values,
      'PointerListenerEvent',
    ),
    inputIndex: inputIndex,
    boolValue: boolVal,
    toggleBool: (evByte & 0x10) != 0,
    numberValue: numVal,
    nestedPrecompNodeIndex: nestedPrecomp,
    fireEventNameId: fireEvent,
    listenEventNameId: listenEvent,
    alignTargetNodeIndex: alignTarget,
  );
}
