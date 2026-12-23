// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'rive_frontend.dart';

ConditionOp _mapRiveConditionOp(int opRaw) => switch (opRaw) {
      0 => ConditionOp.equal,
      1 => ConditionOp.notEqual,
      2 => ConditionOp.lessThanOrEqual,
      3 => ConditionOp.greaterThanOrEqual,
      4 => ConditionOp.lessThan,
      5 => ConditionOp.greaterThan,
      _ => ConditionOp.equal,
    };

bool _tryHandleStateMachineStructureObject(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  int i,
  int tk,
) {
  final _RivObject o = ctx.ab.abObjs[i];
  switch (tk) {
    case RiveTypeKey.stateMachine:
      _beginStateMachine(ctx, cur, o);
      return true;
    case RiveTypeKey.stateMachineBool:
    case RiveTypeKey.stateMachineNumber:
    case RiveTypeKey.stateMachineTrigger:
      _addStateMachineInput(cur, o, tk);
      return true;
    case RiveTypeKey.stateMachineLayer:
      cur.currentLayer = IrStateMachineLayer(
        name: o.str(RivePropKey.smName) ?? o.str(RivePropKey.name),
      );
      cur.currentState = null;
      cur.currentTransition = null;
      cur.lastLayerBindableNumPath = null;
      cur.currentSm?.layers.add(cur.currentLayer!);
      return true;
    case RiveTypeKey.entryState:
    case RiveTypeKey.exitState:
    case RiveTypeKey.anyState:
    case RiveTypeKey.animationState:
    case RiveTypeKey.blendState1D:
    case RiveTypeKey.blendState1DViewModel:
    case RiveTypeKey.blendStateDirect:
      _addStateMachineState(ctx, cur, o, tk);
      return true;
    case RiveTypeKey.blendAnimation1D:
      _addBlendAnimation1D(ctx, cur, o);
      return true;
    case RiveTypeKey.blendAnimationDirect:
      _addBlendAnimationDirect(ctx, cur, o);
      return true;
    case RiveTypeKey.stateMachineFireEvent:
      _handleStateMachineFireEvent(ctx, cur, o);
      return true;
    case RiveTypeKey.stateTransition:
    case RiveTypeKey.blendStateTransition:
      _handleStateTransition(ctx, cur, o);
      return true;
    case RiveTypeKey.transitionCondition:
    case RiveTypeKey.transitionTriggerCondition:
    case RiveTypeKey.transitionValueCondition:
    case RiveTypeKey.transitionBoolCondition:
    case RiveTypeKey.transitionNumberCondition:
      _handleTransitionCondition(cur, o);
      return true;
    case RiveTypeKey.viewModelTransitionCondition:
      _handleViewModelTransitionCondition(ctx, cur, i, o);
      return true;
    default:
      return false;
  }
}

void _beginStateMachine(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  _RivObject o,
) {
  _flushPendingTrack(ctx, cur);
  _flushAnimationExtras(ctx, cur);
  cur.currentAnim = null;
  cur.currentLayer = null;
  cur.currentState = null;
  cur.currentTransition = null;
  cur.currentListenerTargetNodeIds = const <int>[];
  cur.currentListenerEvent = null;
  cur.currentListenerIsEventListener = false;
  final IrStateMachine sm = IrStateMachine(
    name: o.str(RivePropKey.animName) ??
        o.str(RivePropKey.smName) ??
        o.str(RivePropKey.name) ??
        'StateMachine',
    compositionIndex: ctx.ab.compIdx,
  );
  cur.currentSm = sm;
  ctx.ab.doc.stateMachines.add(sm);
}

void _addStateMachineInput(_AnimStreamCursor cur, _RivObject o, int tk) {
  final IrStateMachine? sm = cur.currentSm;
  if (sm == null) return;
  final String? authored = o.str(RivePropKey.smName) ?? o.str(RivePropKey.name);
  switch (tk) {
    case RiveTypeKey.stateMachineBool:
      sm.inputs.add(
        IrStateMachineInput(
          name: authored ?? 'bool_${sm.inputs.length}',
          kind: StateMachineInputKind.boolean,
          defaultBool: o.u32(RivePropKey.smBoolValue, 0) != 0,
        ),
      );
    case RiveTypeKey.stateMachineNumber:
      sm.inputs.add(
        IrStateMachineInput(
          name: authored ?? 'num_${sm.inputs.length}',
          kind: StateMachineInputKind.number,
          defaultNumber: o.flt(RivePropKey.smNumberValue, 0.0),
        ),
      );
    case RiveTypeKey.stateMachineTrigger:
      sm.inputs.add(
        IrStateMachineInput(
          name: authored ?? 'trig_${sm.inputs.length}',
          kind: StateMachineInputKind.trigger,
        ),
      );
  }
}

void _addStateMachineState(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  _RivObject o,
  int tk,
) {
  final IrState state = switch (tk) {
    RiveTypeKey.entryState => IrState(kind: StateKind.entry, name: 'Entry'),
    RiveTypeKey.exitState => IrState(kind: StateKind.exit, name: 'Exit'),
    RiveTypeKey.anyState => IrState(kind: StateKind.any, name: 'Any'),
    RiveTypeKey.animationState => _buildAnimationState(ctx, o),
    RiveTypeKey.blendState1D => IrState(
        kind: StateKind.blend1D,
        name: o.str(RivePropKey.name) ?? 'Blend1D',
        blendInputIndex: o.u32(RivePropKey.blendInputId, 0),
      ),
    RiveTypeKey.blendState1DViewModel => _buildBlend1DVmState(cur, o),
    _ => IrState(
        kind: StateKind.blendDirect,
        name: o.str(RivePropKey.name) ?? 'BlendDirect',
        blendAdditive: (o.u32(RivePropKey.layerStateFlags, 0) & 1) != 0,
      ),
  };
  cur.currentState = state;
  cur.currentTransition = null;
  cur.currentLayer?.states.add(state);
}

IrState _buildAnimationState(_AnimParseCtx ctx, _RivObject o) {
  final int resolvedAnimIdx =
      ctx.animBaseIdx + o.u32(RivePropKey.stateAnimationId, 0);
  final String? animClipName =
      resolvedAnimIdx >= 0 && resolvedAnimIdx < ctx.ab.doc.animations.length
          ? ctx.ab.doc.animations[resolvedAnimIdx].name
          : null;
  return IrState(
    kind: StateKind.animation,
    name: o.str(RivePropKey.name) ?? animClipName,
    animationIndex: resolvedAnimIdx,
    speed: o.flt(292, 1.0),
  );
}

IrState _buildBlend1DVmState(_AnimStreamCursor cur, _RivObject o) {
  List<int>? vmPath = _firstValidPathInDataBinds(o);
  vmPath ??= cur.lastLayerBindableNumPath;
  cur.lastLayerBindableNumPath = null;
  return IrState(
    kind: StateKind.blend1D,
    name: o.str(RivePropKey.name) ?? 'Blend1D',
    blendVmPath: vmPath,
  );
}

List<int>? _firstValidPathInDataBinds(_RivObject o) {
  for (final _RivObject db in o.dataBinds) {
    final List<int> p = db.pathIds(588);
    if (p.length >= 2) return p;
  }
  return null;
}

void _addBlendAnimation1D(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  _RivObject o,
) {
  final IrState? st = cur.currentState;
  if (st == null || st.kind != StateKind.blend1D) return;
  st.blendChildren.add(
    IrBlend1DChild(
      animationIndex: ctx.animBaseIdx +
          o.u32(
            RivePropKey.blendAnimationId,
            o.u32(RivePropKey.stateAnimationId, 0),
          ),
      value: o.flt(RivePropKey.blendChildValue, 0.0),
    ),
  );
  st.blendChildren
      .sort((IrBlend1DChild a, IrBlend1DChild b) => a.value.compareTo(b.value));
}

void _addBlendAnimationDirect(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  _RivObject o,
) {
  final IrState? st = cur.currentState;
  if (st == null || st.kind != StateKind.blendDirect) return;
  final int blendSource = o.u32(RivePropKey.blendDirectSource, 0);
  final List<int>? mixVmPath =
      blendSource == 2 ? _firstValidPathInDataBinds(o) : null;
  final double encodedVal = (blendSource == 1 || blendSource == 2)
      ? -(o.flt(RivePropKey.blendDirectMixValue, 100.0) + 1.0)
      : o.u32(RivePropKey.blendDirectInputId, 0).toDouble();
  st.blendChildren.add(
    IrBlend1DChild(
      animationIndex: ctx.animBaseIdx +
          o.u32(
            RivePropKey.blendAnimationId,
            o.u32(RivePropKey.stateAnimationId, 0),
          ),
      value: encodedVal,
      mixVmPath: mixVmPath,
    ),
  );
}

void _handleStateMachineFireEvent(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  _RivObject o,
) {
  if (cur.currentSm == null) return;
  final int evObjId =
      o.u32(RivePropKey.stateMachineFireEventId, o.u32(389, -1));
  final int occurs = o.u32(RivePropKey.fireActionOccurs, 0);
  final String? evName = ctx.ab.compIdx < ctx.artboardEventNames.length
      ? ctx.artboardEventNames[ctx.ab.compIdx][evObjId]
      : null;
  if (evName == null || evName.isEmpty) return;
  if (cur.currentTransition != null) {
    (occurs == 1
            ? cur.currentTransition!.endEvents
            : cur.currentTransition!.startEvents)
        .add(evName);
  } else if (cur.currentState != null) {
    (occurs == 1 ? cur.currentState!.exitEvents : cur.currentState!.enterEvents)
        .add(evName);
  }
}

void _handleStateTransition(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  _RivObject o,
) {
  final IrStateMachineLayer? layer = cur.currentLayer;
  if (layer == null || layer.states.isEmpty) return;
  final int flags = o.u32(RivePropKey.transitionFlags, 0);
  if ((flags & 1) != 0) {
    cur.currentTransition = null;
    return;
  }
  final int fromIdx = layer.states.length - 1;
  final IrState fromState = layer.states[fromIdx];
  final bool durationIsPct = (flags & 2) != 0;
  final bool enableExitTime = (flags & 4) != 0;
  final bool exitTimeIsPct = (flags & 8) != 0;
  final double fromAnimDurSec = _resolveTransitionFromAnimDuration(
    ctx,
    fromState,
    o,
    enableExitTime: enableExitTime,
  );
  final int durRaw = o.u32(RivePropKey.transitionDuration, 0);
  final int exitRaw = o.u32(RivePropKey.transitionExitTime, 0);
  final double durSec = fromState.kind == StateKind.entry
      ? 0.0
      : (durationIsPct ? (durRaw / 100.0) * fromAnimDurSec : durRaw / 1000.0);
  final double exitNorm = !enableExitTime
      ? 0.0
      : (exitTimeIsPct
          ? exitRaw / 100.0
          : (fromAnimDurSec > 1e-6
              ? (exitRaw / 1000.0) / fromAnimDurSec
              : 0.0));
  final easing = _resolveTransitionEasing(ctx.ab.abObjs, o);
  cur.currentTransition = IrStateTransition(
    fromStateIndex: fromIdx,
    toStateIndex: o.u32(RivePropKey.transitionStateToId, 0),
    durationSeconds: durSec,
    hasExitTime: enableExitTime,
    exitTimeNormalized: exitNorm,
    hasCubicEasing: easing.hasCubic,
    hasElasticEasing: easing.hasElastic,
    enableEarlyExit: (flags & 32) != 0,
    easingX1: easing.x1,
    easingY1: easing.y1,
    easingX2: easing.x2,
    easingY2: easing.y2,
  );
  layer.transitions.add(cur.currentTransition!);
}

double _resolveTransitionFromAnimDuration(
  _AnimParseCtx ctx,
  IrState fromState,
  _RivObject o, {
  required bool enableExitTime,
}) {
  int? exitAnimIdx;
  if (fromState.kind == StateKind.animation) {
    exitAnimIdx = fromState.animationIndex;
  } else if ((fromState.kind == StateKind.blendDirect ||
          fromState.kind == StateKind.blend1D) &&
      fromState.blendChildren.isNotEmpty) {
    exitAnimIdx = _resolveBlendExitAnimIdx(ctx, fromState, o);
    if (enableExitTime && fromState.animationIndex == null) {
      fromState.animationIndex = exitAnimIdx;
    }
  }
  if (exitAnimIdx == null ||
      exitAnimIdx < 0 ||
      exitAnimIdx >= ctx.ab.doc.animations.length) {
    return 0.0;
  }
  final IrAnimation a = ctx.ab.doc.animations[exitAnimIdx];
  return a.fps > 1e-4 ? math.max(0.0, a.outPoint - a.inPoint) / a.fps : 0.0;
}

int _resolveBlendExitAnimIdx(
  _AnimParseCtx ctx,
  IrState fromState,
  _RivObject o,
) {
  final int exitObjId = o.u32(RivePropKey.exitBlendAnimationId, -1);
  if (exitObjId >= 0 && exitObjId < ctx.ab.abObjs.length) {
    final int localA = ctx.ab.abObjs[exitObjId].u32(
      RivePropKey.blendAnimationId,
      ctx.ab.abObjs[exitObjId].u32(RivePropKey.stateAnimationId, -1),
    );
    if (localA >= 0 &&
        ctx.animBaseIdx + localA < ctx.ab.doc.animations.length) {
      return ctx.animBaseIdx + localA;
    }
  }
  return fromState.blendChildren.last.animationIndex;
}

({bool hasCubic, bool hasElastic, double x1, double y1, double x2, double y2})
    _resolveTransitionEasing(List<_RivObject> abObjs, _RivObject o) {
  final int trInterpType = o.u32(RivePropKey.transitionInterpolationType, 1);
  final int trInterpId = o.u32(RivePropKey.transitionInterpolatorId, -1);
  if (trInterpType == 4 &&
      trInterpId >= 0 &&
      trInterpId < abObjs.length &&
      abObjs[trInterpId].typeKey == RiveTypeKey.elasticInterpolator) {
    final _RivObject el = abObjs[trInterpId];
    return (
      hasCubic: false,
      hasElastic: true,
      x1: el.u32(RivePropKey.elasticEasingValue, 1).toDouble(),
      y1: el.flt(RivePropKey.elasticAmplitude, 1.0),
      x2: el.flt(RivePropKey.elasticPeriod, 1.0),
      y2: 0.0,
    );
  }
  final (
    InterpolationMode mode,
    double cx1,
    double cy1,
    double cx2,
    double cy2
  ) = _resolveRiveInterp(trInterpType, trInterpId, abObjs);
  return (
    hasCubic: mode == InterpolationMode.cubicBezier,
    hasElastic: false,
    x1: cx1,
    y1: cy1,
    x2: cx2,
    y2: cy2,
  );
}

void _handleTransitionCondition(_AnimStreamCursor cur, _RivObject o) {
  final IrStateTransition? tr = cur.currentTransition;
  if (tr == null) return;
  final int inputId = o.u32(RivePropKey.conditionInputId, 0);
  final ConditionOp op = _mapRiveConditionOp(o.u32(RivePropKey.conditionOp, 0));
  if (o.typeKey == RiveTypeKey.transitionBoolCondition) {
    tr.conditions.add(
      IrTransitionCondition(inputIndex: inputId, op: op, boolValue: true),
    );
    return;
  }
  final double val = o.flt(RivePropKey.conditionValue, 0.0);
  tr.conditions.add(
    IrTransitionCondition(
      inputIndex: inputId,
      op: op,
      boolValue: val != 0.0,
      numberValue: val,
    ),
  );
}

final class _VmCondOperands {
  List<int>? lhsPath;
  int lhsTk = -1;
  List<int>? rhsPath;
  int? rhsEnumVal;
  double? rhsNumVal;
  bool? rhsBoolVal;
  String? rhsStrVal;
  int? rhsColorVal;
  bool rhsIsListIdx = false;
}

void _handleViewModelTransitionCondition(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  int i,
  _RivObject o,
) {
  if (cur.currentSm == null ||
      cur.currentLayer == null ||
      cur.currentTransition == null) {
    return;
  }
  final int smIdx = ctx.ab.doc.stateMachines.length - 1;
  final int layerIdx = cur.currentSm!.layers.length - 1;
  final int trIdx = cur.currentLayer!.transitions.length - 1;
  final ConditionOp mappedOp = _mapRiveConditionOp(o.u32(650, 0));
  final _VmCondOperands ops = _scanVmConditionComparators(ctx.ab, i);
  final bool decoded = _tryEmitVmTransitionCondition(
    ctx.ab.doc,
    smIdx: smIdx,
    layerIdx: layerIdx,
    trIdx: trIdx,
    mappedOp: mappedOp,
    ops: ops,
  );
  if (!decoded) {
    ctx.vmGatedTransitions
        .add((cur.currentSm!, cur.currentLayer!, cur.currentTransition!));
  }
}

bool _isVmCondBoundaryType(int tk) => switch (tk) {
      RiveTypeKey.viewModelTransitionCondition ||
      RiveTypeKey.stateTransition ||
      RiveTypeKey.blendStateTransition ||
      RiveTypeKey.stateMachineLayer ||
      RiveTypeKey.stateMachineListener ||
      RiveTypeKey.animationState ||
      RiveTypeKey.entryState ||
      RiveTypeKey.exitState ||
      RiveTypeKey.anyState ||
      RiveTypeKey.blendState1D ||
      RiveTypeKey.blendState1DViewModel ||
      RiveTypeKey.blendStateDirect ||
      RiveTypeKey.stateMachine ||
      RiveTypeKey.linearAnimation =>
        true,
      _ => false,
    };

bool _isVmBindableComparatorType(int tk) => switch (tk) {
      471 || 472 || 473 || 474 || 475 || 479 || 503 => true,
      _ => false,
    };

int _resolveGenericVmComparatorType(IrDocument doc, List<int> path, int ctk) {
  if (ctk != 479 || !_isValidVmPath(doc, path)) return ctk;
  return switch (_resolveLeafVmProperty(doc, path)?.kind) {
    ViewModelPropertyKind.string => 471,
    ViewModelPropertyKind.boolean => 472,
    ViewModelPropertyKind.number => 473,
    ViewModelPropertyKind.enumVal => 474,
    ViewModelPropertyKind.color => 475,
    ViewModelPropertyKind.trigger => 503,
    _ => ctk,
  };
}

_VmCondOperands _scanVmConditionComparators(_ArtboardCtx ab, int startIdx) {
  final _VmCondOperands ops = _VmCondOperands();
  for (int k = startIdx + 1; k < ab.abObjs.length; k++) {
    final _RivObject co = ab.abObjs[k];
    if (_isVmCondBoundaryType(co.typeKey)) break;
    _applyVmComparatorObject(ab.doc, co, ops);
  }
  return ops;
}

void _applyVmComparatorObject(
  IrDocument doc,
  _RivObject co,
  _VmCondOperands ops,
) {
  final int ctk = co.typeKey;
  if (_isVmBindableComparatorType(ctk)) {
    _applyVmBindableComparator(doc, co, ctk, ops);
    return;
  }
  switch (ctk) {
    case 485:
      ops.rhsEnumVal = co.u32(653, 0);
    case 481:
      ops.rhsBoolVal = co.u32(647, 0) != 0;
    case 484:
    case 486:
      ops.rhsNumVal = co.flt(652, 0.0);
    case 487:
    case 483:
      ops.rhsStrVal = co.str(654) ?? co.str(635) ?? '';
    case 488:
      ops.rhsColorVal = co.u32(651, 0);
  }
}

void _applyVmBindableComparator(
  IrDocument doc,
  _RivObject co,
  int ctk,
  _VmCondOperands ops,
) {
  final List<int> foundPath = _firstValidPathInDataBinds(co) ?? const <int>[];
  if (ops.lhsPath == null) {
    ops.lhsPath = foundPath;
    ops.lhsTk = _resolveGenericVmComparatorType(doc, foundPath, ctk);
    return;
  }
  if (foundPath.length < 2) return;
  final IrViewModelProperty? rhsProp = _resolveLeafVmProperty(doc, foundPath);
  if (rhsProp?.kind == ViewModelPropertyKind.list) {
    ops.rhsIsListIdx = true;
  } else if (!_isValidVmPath(doc, foundPath)) {
    if (ops.lhsTk == 473) ops.rhsNumVal = 0.0;
  } else {
    ops.rhsPath = foundPath;
  }
}

bool _tryEmitVmTransitionCondition(
  IrDocument doc, {
  required int smIdx,
  required int layerIdx,
  required int trIdx,
  required ConditionOp mappedOp,
  required _VmCondOperands ops,
}) {
  final List<int>? lhsPath = ops.lhsPath;
  if (lhsPath == null ||
      !_isValidVmPath(doc, lhsPath) ||
      doc.viewModels.isEmpty) {
    return false;
  }
  final IrVmTransitionCondition? cond = _buildVmTransitionCondition(
    smIdx: smIdx,
    layerIdx: layerIdx,
    trIdx: trIdx,
    lhsPath: lhsPath,
    mappedOp: mappedOp,
    ops: ops,
  );
  if (cond == null) return false;
  doc.vmTransitionConditions.add(cond);
  return true;
}

IrVmTransitionCondition? _buildVmTransitionCondition({
  required int smIdx,
  required int layerIdx,
  required int trIdx,
  required List<int> lhsPath,
  required ConditionOp mappedOp,
  required _VmCondOperands ops,
}) {
  switch (ops.lhsTk) {
    case 474 when ops.rhsEnumVal != null || ops.rhsPath != null:
      return IrVmTransitionCondition(
        stateMachineIndex: smIdx,
        layerIndex: layerIdx,
        transitionIndex: trIdx,
        sourcePath: lhsPath,
        kind: VmConditionKind.enumCompare,
        op: mappedOp,
        compareInt: ops.rhsEnumVal ?? 0,
        rhsSourcePath: ops.rhsPath,
      );
    case 472 when ops.rhsBoolVal != null || ops.rhsPath != null:
      return IrVmTransitionCondition(
        stateMachineIndex: smIdx,
        layerIndex: layerIdx,
        transitionIndex: trIdx,
        sourcePath: lhsPath,
        kind: VmConditionKind.boolCompare,
        op: mappedOp,
        compareInt: (ops.rhsBoolVal ?? false) ? 1 : 0,
        rhsSourcePath: ops.rhsPath,
      );
    case 471 when ops.rhsStrVal != null || ops.rhsPath != null:
      return IrVmTransitionCondition(
        stateMachineIndex: smIdx,
        layerIndex: layerIdx,
        transitionIndex: trIdx,
        sourcePath: lhsPath,
        kind: VmConditionKind.stringCompare,
        op: mappedOp,
        compareString: ops.rhsStrVal,
        rhsSourcePath: ops.rhsPath,
      );
    case 475 when ops.rhsColorVal != null || ops.rhsPath != null:
      return IrVmTransitionCondition(
        stateMachineIndex: smIdx,
        layerIndex: layerIdx,
        transitionIndex: trIdx,
        sourcePath: lhsPath,
        kind: VmConditionKind.colorCompare,
        op: mappedOp,
        compareInt: ops.rhsColorVal ?? 0,
        rhsSourcePath: ops.rhsPath,
      );
    case 503:
      return IrVmTransitionCondition(
        stateMachineIndex: smIdx,
        layerIndex: layerIdx,
        transitionIndex: trIdx,
        sourcePath: lhsPath,
        kind: VmConditionKind.triggerFired,
        op: ConditionOp.equal,
      );
    case 473:
      return _buildVmNumberTransitionCondition(
        smIdx: smIdx,
        layerIdx: layerIdx,
        trIdx: trIdx,
        lhsPath: lhsPath,
        mappedOp: mappedOp,
        ops: ops,
      );
    default:
      return null;
  }
}

IrVmTransitionCondition _buildVmNumberTransitionCondition({
  required int smIdx,
  required int layerIdx,
  required int trIdx,
  required List<int> lhsPath,
  required ConditionOp mappedOp,
  required _VmCondOperands ops,
}) {
  if (ops.rhsPath != null) {
    return IrVmTransitionCondition(
      stateMachineIndex: smIdx,
      layerIndex: layerIdx,
      transitionIndex: trIdx,
      sourcePath: lhsPath,
      kind: VmConditionKind.numberCompare,
      op: mappedOp,
      rhsSourcePath: ops.rhsPath,
    );
  }
  if (ops.rhsIsListIdx) {
    return IrVmTransitionCondition(
      stateMachineIndex: smIdx,
      layerIndex: layerIdx,
      transitionIndex: trIdx,
      sourcePath: lhsPath,
      kind: VmConditionKind.numberCompare,
      op: mappedOp,
      compareToListIndex: true,
    );
  }
  if (ops.rhsNumVal != null) {
    return IrVmTransitionCondition(
      stateMachineIndex: smIdx,
      layerIndex: layerIdx,
      transitionIndex: trIdx,
      sourcePath: lhsPath,
      kind: VmConditionKind.numberCompare,
      op: mappedOp,
      compareValue: ops.rhsNumVal!,
    );
  }
  return IrVmTransitionCondition(
    stateMachineIndex: smIdx,
    layerIndex: layerIdx,
    transitionIndex: trIdx,
    sourcePath: lhsPath,
    kind: VmConditionKind.numberChanged,
    op: mappedOp,
  );
}

bool _tryHandleStateMachineListenerObject(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  int i,
  int tk,
) {
  final _RivObject o = ctx.ab.abObjs[i];
  switch (tk) {
    case RiveTypeKey.stateMachineListener:
      _handleStateMachineListener(ctx, cur, o);
      return true;
    case RiveTypeKey.listenerAlignTarget:
      _handleListenerAlignTarget(ctx, cur, o);
      return true;
    case RiveTypeKey.listenerFireEvent:
      _handleListenerFireEvent(ctx, cur, o);
      return true;
    case RiveTypeKey.listenerTriggerChange:
    case RiveTypeKey.listenerBoolChange:
    case RiveTypeKey.listenerNumberChange:
      _handleListenerInputChange(ctx, cur, o, tk);
      return true;
    case RiveTypeKey.listenerVmStringChange:
      _handleListenerVmSimpleChange(
        ctx,
        cur,
        o,
        defaultOp: VmActionOp.setString,
        stringValue: o.str(635) ?? '',
      );
      return true;
    case RiveTypeKey.listenerVmBoolChange:
      _handleListenerVmBoolChange(ctx, cur, o);
      return true;
    case RiveTypeKey.listenerVmNumberChange:
      _handleListenerVmNumberChange(ctx, cur, o);
      return true;
    case RiveTypeKey.listenerVmEnumChange:
      _handleListenerVmSimpleChange(
        ctx,
        cur,
        o,
        defaultOp: VmActionOp.setEnum,
        intValue: o.u32(637, 0),
      );
      return true;
    case RiveTypeKey.listenerVmColorChange:
      _handleListenerVmSimpleChange(
        ctx,
        cur,
        o,
        defaultOp: VmActionOp.setColor,
        intValue: o.u32(638, 0),
      );
      return true;
    case RiveTypeKey.listenerVmTriggerChange:
      _handleListenerVmTriggerChange(ctx, cur, o);
      return true;
    default:
      return false;
  }
}

void _handleStateMachineListener(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  _RivObject o,
) {
  cur.currentLayer = null;
  cur.currentState = null;
  cur.currentTransition = null;
  cur.currentListenerListenEventName = null;
  if (cur.currentSm == null) return;

  final int targetObj = o.u32(RivePropKey.listenerTargetId, 0);
  final List<int> nids = _resolveNonMatteTargetNodes(ctx.ab, targetObj);
  final int lType = o.u32(RivePropKey.listenerTypeValue, 0);
  final bool isEventL = lType == 5;
  cur.currentListenerIsEventListener = isEventL;
  cur.currentListenerEventObjId =
      (isEventL && o.props.containsKey(RivePropKey.listenerEventId))
          ? o.u32(RivePropKey.listenerEventId, -1)
          : -1;
  if (isEventL && cur.currentListenerEventObjId >= 0) {
    cur.currentListenerListenEventName = _resolveListenerEventName(
      ctx,
      targetObj,
      cur.currentListenerEventObjId,
    );
  }
  cur.currentListenerTargetNodeIds = nids;
  cur.currentListenerEvent = switch (lType) {
    0 => PointerListenerEvent.pointerEnter,
    1 => PointerListenerEvent.pointerExit,
    2 => PointerListenerEvent.pointerDown,
    3 => PointerListenerEvent.pointerUp,
    4 => PointerListenerEvent.pointerMove,
    5 => PointerListenerEvent.pointerUp,
    6 => PointerListenerEvent.click,
    9 => PointerListenerEvent.dragStart,
    10 => PointerListenerEvent.dragEnd,
    12 => PointerListenerEvent.drag,
    _ => null,
  };
}

List<int> _resolveNonMatteTargetNodes(_ArtboardCtx ab, int targetObj) {
  final List<int>? rawNids = ab.nodeIdsByObjIdx[targetObj];
  final List<int> nids = rawNids == null
      ? const <int>[]
      : rawNids
          .where((int id) => !_isNodeInMatteSubtree(ab.comp.nodes, id))
          .toList();
  return nids.isNotEmpty
      ? nids
      : (targetObj == 0 ? const <int>[0] : const <int>[]);
}

bool _isNodeInMatteSubtree(List<IrNode> compNodes, int nid) {
  int cur = nid;
  int guard = 0;
  while (cur >= 0 && cur < compNodes.length && guard++ < 64) {
    if (compNodes[cur].isMatteSource) return true;
    cur = compNodes[cur].parentId;
  }
  return false;
}

String? _resolveListenerEventName(
  _AnimParseCtx ctx,
  int targetObj,
  int eventObjId,
) {
  String? resolved;
  if (targetObj == 0) {
    if (ctx.ab.compIdx < ctx.artboardEventNames.length) {
      resolved = ctx.artboardEventNames[ctx.ab.compIdx][eventObjId];
    }
  } else if (targetObj > 0 &&
      targetObj < ctx.ab.sceneEnd &&
      _isNestedArtboardType(ctx.ab.abObjs[targetObj].typeKey)) {
    final int targetAb =
        ctx.ab.abObjs[targetObj].u32(RivePropKey.nestedArtboardId, 0);
    if (targetAb >= 0 && targetAb < ctx.artboardEventNames.length) {
      resolved = ctx.artboardEventNames[targetAb][eventObjId];
    }
  }
  return (resolved != null && resolved.isNotEmpty) ? resolved : null;
}

bool _canEmitSmListenerAction(_AnimStreamCursor cur) =>
    cur.currentSm != null &&
    (!cur.currentListenerIsEventListener ||
        cur.currentListenerListenEventName != null) &&
    cur.currentListenerTargetNodeIds.isNotEmpty &&
    cur.currentListenerEvent != null;

void _handleListenerAlignTarget(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  _RivObject o,
) {
  if (cur.currentSm == null ||
      cur.currentListenerIsEventListener ||
      cur.currentListenerTargetNodeIds.isEmpty ||
      cur.currentListenerEvent == null) {
    return;
  }
  final int alignObj = o.u32(240, -1);
  final List<int>? aNids = ctx.ab.nodeIdsByObjIdx[alignObj];
  if (aNids == null || aNids.isEmpty) return;
  for (final int tgtNid in cur.currentListenerTargetNodeIds) {
    cur.currentSm!.listeners.add(
      IrStateMachineListener(
        targetNodeId: tgtNid,
        event: cur.currentListenerEvent!,
        inputIndex: kNoResourceId,
        alignTargetNodeId: aNids.first,
      ),
    );
  }
}

void _handleListenerFireEvent(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  _RivObject o,
) {
  if (!_canEmitSmListenerAction(cur)) return;
  final int evObjId = o.u32(389, -1);
  final String? evName = ctx.ab.compIdx < ctx.artboardEventNames.length
      ? ctx.artboardEventNames[ctx.ab.compIdx][evObjId]
      : null;
  if (evName == null) return;
  for (final int tgtNid in cur.currentListenerTargetNodeIds) {
    cur.currentSm!.listeners.add(
      IrStateMachineListener(
        targetNodeId: tgtNid,
        event: cur.currentListenerEvent!,
        inputIndex: kNoResourceId,
        fireEventName: evName,
        listenEventName: cur.currentListenerListenEventName,
      ),
    );
  }
}

void _handleListenerInputChange(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  _RivObject o,
  int tk,
) {
  if (!_canEmitSmListenerAction(cur)) return;
  final int nestedInpObj = o.u32(400, -1);
  final (int, int, bool)? nestedTarget =
      nestedInpObj >= 0 ? ctx.ab.nestedInputByObjIdx[nestedInpObj] : null;
  final int inputIndex;
  final int? nestedPrecompNodeId;
  if (nestedTarget != null) {
    nestedPrecompNodeId = nestedTarget.$1;
    inputIndex = nestedTarget.$2;
  } else {
    final int inpId = o.u32(RivePropKey.listenerInputId, 0);
    if (inpId < 0 || inpId >= cur.currentSm!.inputs.length) return;
    nestedPrecompNodeId = null;
    inputIndex = inpId;
  }
  final int boolRaw = o.u32(RivePropKey.listenerBoolValue, 1);
  final double numVal = tk == RiveTypeKey.listenerNumberChange
      ? o.flt(RivePropKey.listenerNumberValue, 0.0)
      : 0.0;
  for (final int tgtNid in cur.currentListenerTargetNodeIds) {
    cur.currentSm!.listeners.add(
      IrStateMachineListener(
        targetNodeId: tgtNid,
        event: cur.currentListenerEvent!,
        inputIndex: inputIndex,
        boolValue: tk == RiveTypeKey.listenerBoolChange ? boolRaw == 1 : true,
        toggleBool: tk == RiveTypeKey.listenerBoolChange && boolRaw == 2,
        numberValue: numVal,
        nestedPrecompNodeId: nestedPrecompNodeId,
        listenEventName: cur.currentListenerListenEventName,
      ),
    );
  }
}

void _emitVmListenerAction(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur, {
  required VmActionOp op,
  required List<int> destPath,
  List<int>? valuePath,
  String? stringValue,
  int intValue = 0,
  double numberValue = 0.0,
}) {
  final int smIdx = ctx.ab.doc.stateMachines.length - 1;
  if (cur.currentListenerIsEventListener) {
    if (cur.currentListenerListenEventName != null &&
        cur.currentListenerTargetNodeIds.isNotEmpty) {
      for (final int tgtNid in cur.currentListenerTargetNodeIds) {
        ctx.ab.doc.vmListenerActions.add(
          IrVmListenerAction(
            triggerKind: VmActionTriggerKind.nestedEvent,
            op: op,
            targetPath: destPath,
            valuePath: valuePath,
            stateMachineIndex: smIdx,
            targetNodeId: tgtNid,
            eventName: cur.currentListenerListenEventName,
            stringValue: stringValue,
            intValue: intValue,
            numberValue: numberValue,
          ),
        );
      }
    } else {
      for (final (int animIdx, double evF)
          in ctx.eventFramesByEventObj[cur.currentListenerEventObjId] ??
              const <(int, double)>[]) {
        ctx.ab.doc.vmListenerActions.add(
          IrVmListenerAction(
            triggerKind: VmActionTriggerKind.animationEvent,
            op: op,
            targetPath: destPath,
            valuePath: valuePath,
            animationIndex: animIdx,
            eventFrame: evF,
            stringValue: stringValue,
            intValue: intValue,
            numberValue: numberValue,
          ),
        );
      }
    }
    return;
  }
  final PointerListenerEvent? ptrEv = cur.currentListenerEvent;
  if (cur.currentListenerTargetNodeIds.isEmpty || ptrEv == null) {
    return;
  }
  for (final int tgtNid in cur.currentListenerTargetNodeIds) {
    ctx.ab.doc.vmListenerActions.add(
      IrVmListenerAction(
        triggerKind: VmActionTriggerKind.pointer,
        op: op,
        targetPath: destPath,
        valuePath: valuePath,
        stateMachineIndex: smIdx,
        targetNodeId: tgtNid,
        pointerEvent: ptrEv,
        stringValue: stringValue,
        intValue: intValue,
        numberValue: numberValue,
      ),
    );
  }
}

bool _isVmListenerActionContext(_AnimParseCtx ctx, _AnimStreamCursor cur) =>
    cur.currentSm != null &&
    cur.currentLayer == null &&
    ctx.ab.doc.viewModels.isNotEmpty;

void _handleListenerVmSimpleChange(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  _RivObject o, {
  required VmActionOp defaultOp,
  String? stringValue,
  int intValue = 0,
}) {
  if (!_isVmListenerActionContext(ctx, cur)) return;
  List<int>? destPath;
  List<int>? copySrcPath;
  for (final _RivObject db in o.dataBinds) {
    final List<int> p = db.pathIds(588);
    if (!_isValidVmPath(ctx.ab.doc, p)) continue;
    if ((db.u32(587, 0) & 1) != 0) {
      destPath = p;
    } else {
      copySrcPath = p;
    }
  }
  if (destPath == null) return;
  _emitVmListenerAction(
    ctx,
    cur,
    op: copySrcPath != null ? VmActionOp.copyProperty : defaultOp,
    destPath: destPath,
    valuePath: copySrcPath,
    stringValue: stringValue,
    intValue: intValue,
  );
}

void _handleListenerVmBoolChange(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  _RivObject o,
) {
  if (!_isVmListenerActionContext(ctx, cur)) return;
  final parsed = _parseVmBoolListenerBinds(ctx.ab, o);
  if (parsed.destPath == null) return;
  final VmActionOp actOp = parsed.isToggle
      ? VmActionOp.toggleBool
      : (parsed.copySrcPath != null
          ? VmActionOp.copyProperty
          : VmActionOp.setBool);
  _emitVmListenerAction(
    ctx,
    cur,
    op: actOp,
    destPath: parsed.destPath!,
    valuePath: parsed.isToggle ? null : parsed.copySrcPath,
    intValue: o.u32(634, 0) != 0 ? 1 : 0,
  );
}

({List<int>? destPath, List<int>? copySrcPath, bool isToggle})
    _parseVmBoolListenerBinds(_ArtboardCtx ab, _RivObject o) {
  List<int>? destPath;
  List<int>? copySrcPath;
  bool isToggle = false;
  for (final _RivObject db in o.dataBinds) {
    final List<int> p = db.pathIds(588);
    if (!_isValidVmPath(ab.doc, p)) continue;
    final int cid = db.u32(660, -1);
    final bool hasNegate = cid >= 0 &&
        cid < ab.converters.length &&
        ab.converters[cid].typeKey == 535;
    if ((db.u32(587, 0) & 1) != 0) {
      destPath = p;
      if (hasNegate) isToggle = true;
    } else if (hasNegate) {
      isToggle = true;
    } else {
      copySrcPath = p;
    }
  }
  return (destPath: destPath, copySrcPath: copySrcPath, isToggle: isToggle);
}

void _handleListenerVmNumberChange(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  _RivObject o,
) {
  if (cur.currentSm != null && cur.currentLayer != null) {
    for (final _RivObject db in o.dataBinds) {
      final List<int> p = db.pathIds(588);
      if (_isValidVmPath(ctx.ab.doc, p)) {
        cur.lastLayerBindableNumPath = p;
        break;
      }
    }
  }
  if (!_isVmListenerActionContext(ctx, cur)) return;
  final parsed = _parseVmNumberListenerBinds(ctx.ab, o);
  if (parsed.destPath == null) return;
  _emitVmListenerAction(
    ctx,
    cur,
    op: parsed.actOp,
    destPath: parsed.destPath!,
    valuePath: parsed.operandPath,
    numberValue: parsed.litNum,
  );
}

({
  List<int>? destPath,
  List<int>? operandPath,
  VmActionOp actOp,
  double litNum,
}) _parseVmNumberListenerBinds(_ArtboardCtx ab, _RivObject o) {
  List<int>? destPath;
  List<int>? operandPath;
  VmActionOp actOp = VmActionOp.setNumber;
  double litNum = o.flt(636, 0.0);
  for (final _RivObject db in o.dataBinds) {
    final List<int> p = db.pathIds(588);
    if (!_isValidVmPath(ab.doc, p)) continue;
    if ((db.u32(587, 0) & 1) != 0) {
      destPath = p;
      continue;
    }
    final resolved = _resolveVmNumberSrcBind(ab, db, p, litNum);
    actOp = resolved.op;
    operandPath = resolved.operandPath;
    litNum = resolved.litNum;
  }
  return (
    destPath: destPath,
    operandPath: operandPath,
    actOp: actOp,
    litNum: litNum,
  );
}

({VmActionOp op, List<int>? operandPath, double litNum})
    _resolveVmNumberSrcBind(
  _ArtboardCtx ab,
  _RivObject db,
  List<int> p,
  double currentLit,
) {
  final int cid = db.u32(660, -1);
  if (cid < 0 || cid >= ab.converters.length) {
    return (op: VmActionOp.copyProperty, operandPath: p, litNum: currentLit);
  }
  final _RiveConverterInfo c = ab.converters[cid];
  if (c.typeKey == 500 || c.typeKey == 514 || c.typeKey == 515) {
    final int opType = c.opType ?? (c.typeKey == 500 ? 0 : 2);
    final VmActionOp op = _mapVmMathActionOp(opType);
    if (c.valuePath != null && _isValidVmPath(ab.doc, c.valuePath!)) {
      return (op: op, operandPath: c.valuePath, litNum: currentLit);
    }
    return (op: op, operandPath: null, litNum: c.scaleParam);
  }
  if (c.typeKey == 536) {
    final VmActionOp op = _mapVmMathActionOp(c.formulaOp);
    if (c.valuePath != null && _isValidVmPath(ab.doc, c.valuePath!)) {
      return (op: op, operandPath: c.valuePath, litNum: currentLit);
    }
    return (op: op, operandPath: null, litNum: c.formulaConst ?? currentLit);
  }
  return (op: VmActionOp.copyProperty, operandPath: p, litNum: currentLit);
}

VmActionOp _mapVmMathActionOp(int? opCode) => switch (opCode) {
      1 => VmActionOp.subNumberFromPath,
      2 => VmActionOp.mulNumberFromPath,
      _ => VmActionOp.addNumberFromPath,
    };

void _handleListenerVmTriggerChange(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  _RivObject o,
) {
  if (!_isVmListenerActionContext(ctx, cur)) return;
  List<int>? destPath;
  for (final _RivObject db in o.dataBinds) {
    final List<int> p = db.pathIds(588);
    if (!_isValidVmPath(ctx.ab.doc, p)) continue;
    if ((db.u32(587, 0) & 1) != 0) {
      destPath = p;
      break;
    }
    destPath ??= p;
  }
  if (destPath == null) return;
  _emitVmListenerAction(
    ctx,
    cur,
    op: VmActionOp.fireTrigger,
    destPath: destPath,
  );
}
