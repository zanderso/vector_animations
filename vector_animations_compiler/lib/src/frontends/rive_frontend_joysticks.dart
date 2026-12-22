// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'rive_frontend.dart';

void _synthesizeVmGatedInputs(_AnimParseCtx ctx) {
  if (ctx.vmGatedTransitions.isEmpty) return;
  final Set<IrStateTransition> handled = <IrStateTransition>{};
  for (final (
        IrStateMachine sm,
        IrStateMachineLayer layer,
        IrStateTransition tr
      ) in ctx.vmGatedTransitions) {
    _synthesizeVmGatedTransition(ctx, sm, layer, tr, handled);
  }
}

void _synthesizeVmGatedTransition(
  _AnimParseCtx ctx,
  IrStateMachine sm,
  IrStateMachineLayer layer,
  IrStateTransition tr,
  Set<IrStateTransition> handled,
) {
  if (handled.contains(tr) || tr.conditions.isNotEmpty) return;
  if (tr.fromStateIndex < 0 ||
      tr.fromStateIndex >= layer.states.length ||
      tr.toStateIndex < 0 ||
      tr.toStateIndex >= layer.states.length) {
    return;
  }
  if (layer.states[tr.fromStateIndex].kind == StateKind.entry) return;
  final IrState toSt = layer.states[tr.toStateIndex];
  final String targetName = (toSt.name != null && toSt.name!.isNotEmpty)
      ? toSt.name!
      : 'State_${tr.toStateIndex}';
  final IrStateTransition? reverseTr =
      _findReverseVmGatedTransition(ctx, sm, layer, tr, handled);
  if (reverseTr != null) {
    final int inpIdx = _ensureSyntheticSmInput(
      sm,
      targetName,
      StateMachineInputKind.boolean,
    );
    tr.conditions.add(
      IrTransitionCondition(
        inputIndex: inpIdx,
        op: ConditionOp.equal,
        boolValue: true,
      ),
    );
    reverseTr.conditions.add(
      IrTransitionCondition(
        inputIndex: inpIdx,
        op: ConditionOp.notEqual,
        boolValue: true,
      ),
    );
    handled
      ..add(tr)
      ..add(reverseTr);
    return;
  }
  final int inpIdx = _ensureSyntheticSmInput(
    sm,
    targetName,
    StateMachineInputKind.trigger,
  );
  tr.conditions.add(
    IrTransitionCondition(
      inputIndex: inpIdx,
      op: ConditionOp.equal,
      boolValue: true,
    ),
  );
  handled.add(tr);
}

IrStateTransition? _findReverseVmGatedTransition(
  _AnimParseCtx ctx,
  IrStateMachine sm,
  IrStateMachineLayer layer,
  IrStateTransition tr,
  Set<IrStateTransition> handled,
) {
  for (final (
        IrStateMachine rsm,
        IrStateMachineLayer rlayer,
        IrStateTransition rtr
      ) in ctx.vmGatedTransitions) {
    if (identical(rsm, sm) &&
        identical(rlayer, layer) &&
        !handled.contains(rtr) &&
        rtr.conditions.isEmpty &&
        rtr.fromStateIndex == tr.toStateIndex &&
        rtr.toStateIndex == tr.fromStateIndex) {
      return rtr;
    }
  }
  return null;
}

int _ensureSyntheticSmInput(
  IrStateMachine sm,
  String name,
  StateMachineInputKind kind,
) {
  final int existing = sm.inputs
      .indexWhere((IrStateMachineInput i) => i.name == name && i.kind == kind);
  if (existing >= 0) return existing;
  final int idx = sm.inputs.length;
  sm.inputs.add(
    IrStateMachineInput(
      name: name,
      kind: kind,
      defaultBool: false,
    ),
  );
  return idx;
}

Set<int> _bakeKeyframedJoysticks(_AnimParseCtx ctx) {
  final Set<int> keyedJoystickObjs = <int>{};
  for (final MapEntry<IrAnimation, Map<int, Map<int, List<IrKeyframe>>>> ae
      in ctx.pendingJoystickTracksByAnim.entries) {
    final IrAnimation anim = ae.key;
    final List<double> sampleFrames = _joystickSampleFrames(anim);
    for (final MapEntry<int, Map<int, List<IrKeyframe>>> je
        in ae.value.entries) {
      keyedJoystickObjs.add(je.key);
      _bakeSingleJoystickOnAnim(ctx, anim, je.key, je.value, sampleFrames);
    }
  }
  return keyedJoystickObjs;
}

List<double> _joystickSampleFrames(IrAnimation anim) {
  final double fStart = anim.inPoint;
  final double fEnd = anim.outPoint > fStart ? anim.outPoint : fStart;
  final int steps = fEnd > fStart ? (fEnd - fStart).ceil().clamp(16, 60) : 0;
  if (steps == 0) return <double>[fStart];
  return <double>[
    for (int s = 0; s <= steps; s++) fStart + (fEnd - fStart) * (s / steps),
  ];
}

typedef _JoystickTrackKey = (
  TrackTargetKind kind,
  int compIdx,
  int targetId,
  AnimatedProperty prop
);

void _bakeSingleJoystickOnAnim(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int jIdx,
  Map<int, List<IrKeyframe>> axisTracks,
  List<double> sampleFrames,
) {
  final List<IrKeyframe>? txKfs = axisTracks[RivePropKey.joystickX];
  final List<IrKeyframe>? tyKfs = axisTracks[RivePropKey.joystickY];
  final bool hasX = txKfs != null && txKfs.isNotEmpty;
  final bool hasY = tyKfs != null && tyKfs.isNotEmpty;
  if (!hasX && !hasY) return;

  final _RivObject jo = ctx.ab.abObjs[jIdx];
  final int flags = jo.u32(RivePropKey.joystickFlags, 0);
  final IrAnimation? xAnim =
      hasX ? _resolveLocalAnim(ctx, jo.u32(RivePropKey.joystickXId, -1)) : null;
  final IrAnimation? yAnim =
      hasY ? _resolveLocalAnim(ctx, jo.u32(RivePropKey.joystickYId, -1)) : null;

  final Map<_JoystickTrackKey, IrTrack> xMap = _indexAnimTracks(xAnim);
  final Map<_JoystickTrackKey, IrTrack> yMap = _indexAnimTracks(yAnim);
  final Set<_JoystickTrackKey> allKeys = <_JoystickTrackKey>{
    ...xMap.keys,
    ...yMap.keys,
  };
  for (final _JoystickTrackKey key in allKeys) {
    _bakeJoystickTrackKey(
      ctx,
      anim,
      key,
      sampleFrames,
      xTr: xMap[key],
      yTr: yMap[key],
      xAnim: xAnim,
      yAnim: yAnim,
      txKfs: txKfs,
      tyKfs: tyKfs,
      invertX: (flags & 1) != 0,
      invertY: (flags & 2) != 0,
    );
  }
}

IrAnimation? _resolveLocalAnim(_AnimParseCtx ctx, int localAnimIdx) {
  if (localAnimIdx < 0) return null;
  final int idx = ctx.animBaseIdx + localAnimIdx;
  return idx < ctx.ab.doc.animations.length ? ctx.ab.doc.animations[idx] : null;
}

Map<_JoystickTrackKey, IrTrack> _indexAnimTracks(IrAnimation? anim) {
  final Map<_JoystickTrackKey, IrTrack> out = <_JoystickTrackKey, IrTrack>{};
  if (anim == null) return out;
  for (final IrTrack tr in anim.tracks) {
    out[(tr.targetKind, tr.compositionIndex, tr.targetId, tr.property)] = tr;
  }
  return out;
}

void _bakeJoystickTrackKey(
  _AnimParseCtx ctx,
  IrAnimation anim,
  _JoystickTrackKey key,
  List<double> sampleFrames, {
  required IrTrack? xTr,
  required IrTrack? yTr,
  required IrAnimation? xAnim,
  required IrAnimation? yAnim,
  required List<IrKeyframe>? txKfs,
  required List<IrKeyframe>? tyKfs,
  required bool invertX,
  required bool invertY,
}) {
  final (TrackTargetKind kind, int ci, int tid, AnimatedProperty prop) = key;
  final IrTrack template = yTr ?? xTr!;
  final List<double>? baseGeomCoords = (kind == TrackTargetKind.geometry &&
          prop == AnimatedProperty.pathVertices &&
          tid < ctx.ab.doc.geometries.length)
      ? ctx.ab.doc.geometries[tid].coordinates
      : null;

  final List<IrKeyframe> bakedKfs = <IrKeyframe>[];
  for (final double f in sampleFrames) {
    final IrKeyframe? xSampled = (xTr != null && xAnim != null && txKfs != null)
        ? _sampleJoystickAxisTrack(xTr, xAnim, txKfs, f, invert: invertX)
        : null;
    final IrKeyframe? ySampled = (yTr != null && yAnim != null && tyKfs != null)
        ? _sampleJoystickAxisTrack(yTr, yAnim, tyKfs, f, invert: invertY)
        : null;
    final IrKeyframe? merged =
        _combineJoystickSamples(f, xSampled, ySampled, baseGeomCoords);
    if (merged != null) bakedKfs.add(merged);
  }
  if (bakedKfs.isEmpty) return;
  anim.tracks.removeWhere(
    (IrTrack t) =>
        t.targetKind == kind &&
        t.compositionIndex == ci &&
        t.targetId == tid &&
        t.property == prop,
  );
  anim.tracks.add(
    IrTrack(
      targetKind: kind,
      compositionIndex: ci,
      targetId: tid,
      property: prop,
      valueType: template.valueType,
      keyframes: bakedKfs,
    ),
  );
}

IrKeyframe? _sampleJoystickAxisTrack(
  IrTrack axisTrack,
  IrAnimation axisAnim,
  List<IrKeyframe> axisKfs,
  double f, {
  required bool invert,
}) {
  final double raw = _evalScalarKfs(axisKfs, f);
  final double v = (invert ? -raw : raw).clamp(-1.0, 1.0);
  final double span = math.max(0.0, axisAnim.outPoint - axisAnim.inPoint);
  final double axisF = axisAnim.inPoint + (v + 1.0) * 0.5 * span;
  return _sampleIrTrackAt(axisTrack, axisF, f);
}

IrKeyframe? _combineJoystickSamples(
  double f,
  IrKeyframe? xSampled,
  IrKeyframe? ySampled,
  List<double>? baseGeomCoords,
) {
  if (xSampled != null &&
      ySampled != null &&
      baseGeomCoords != null &&
      xSampled.floatListValue != null &&
      ySampled.floatListValue != null &&
      xSampled.floatListValue!.length == baseGeomCoords.length &&
      ySampled.floatListValue!.length == baseGeomCoords.length) {
    final List<double> xv = xSampled.floatListValue!;
    final List<double> yv = ySampled.floatListValue!;
    return IrKeyframe(
      frame: f,
      valueType: KeyframeValueType.floatList,
      interpolation: InterpolationMode.linear,
      floatListValue: <double>[
        for (int k = 0; k < baseGeomCoords.length; k++)
          baseGeomCoords[k] +
              (xv[k] - baseGeomCoords[k]) +
              (yv[k] - baseGeomCoords[k]),
      ],
    );
  }
  return ySampled ?? xSampled;
}

Set<(int, int)> _lowerSingleAxisJoystickBlends(_AnimParseCtx ctx) {
  final Set<(int, int)> smBoundJoystickAxes = <(int, int)>{};
  final Map<int, (int jIdx, int axis, double joyVal)> singleAxisJoyMap =
      _collectConstantSingleAxisJoyClips(ctx);
  if (singleAxisJoyMap.isEmpty) return smBoundJoystickAxes;

  for (final IrStateMachine sm in ctx.ab.doc.stateMachines) {
    for (final IrStateMachineLayer layer in sm.layers) {
      for (int si = 0; si < layer.states.length; si++) {
        _tryLowerBlend1DToJoystickAxis(
          ctx,
          layer,
          si,
          singleAxisJoyMap,
          smBoundJoystickAxes,
        );
      }
    }
  }
  return smBoundJoystickAxes;
}

Map<int, (int jIdx, int axis, double joyVal)>
    _collectConstantSingleAxisJoyClips(
  _AnimParseCtx ctx,
) {
  final Map<int, (int, int, double)> out = <int, (int, int, double)>{};
  for (final MapEntry<IrAnimation, Map<int, Map<int, List<IrKeyframe>>>> ae
      in ctx.pendingJoystickTracksByAnim.entries) {
    if (ae.value.length != 1) continue;
    final int animIdx = ctx.ab.doc.animations.indexOf(ae.key);
    if (animIdx < ctx.animBaseIdx) continue;
    final MapEntry<int, Map<int, List<IrKeyframe>>> je = ae.value.entries.first;
    final List<IrKeyframe>? txKfs = je.value[RivePropKey.joystickX];
    final List<IrKeyframe>? tyKfs = je.value[RivePropKey.joystickY];
    final bool hasX = txKfs != null && txKfs.isNotEmpty;
    final bool hasY = tyKfs != null && tyKfs.isNotEmpty;
    if (hasX && !hasY && _isConstantScalarKfs(txKfs)) {
      out[animIdx] = (je.key, 0, txKfs.first.scalarValue);
    } else if (hasY && !hasX && _isConstantScalarKfs(tyKfs)) {
      out[animIdx] = (je.key, 1, tyKfs.first.scalarValue);
    }
  }
  return out;
}

bool _isConstantScalarKfs(List<IrKeyframe> kfs) {
  final double v0 = kfs.first.scalarValue;
  return kfs.every((IrKeyframe k) => (k.scalarValue - v0).abs() < 1e-4);
}

void _tryLowerBlend1DToJoystickAxis(
  _AnimParseCtx ctx,
  IrStateMachineLayer layer,
  int si,
  Map<int, (int, int, double)> singleAxisJoyMap,
  Set<(int, int)> smBoundJoystickAxes,
) {
  final IrState st = layer.states[si];
  if (st.kind != StateKind.blend1D || st.blendChildren.length != 2) return;
  final (int, int, double)? c0Info =
      singleAxisJoyMap[st.blendChildren[0].animationIndex];
  final (int, int, double)? c1Info =
      singleAxisJoyMap[st.blendChildren[1].animationIndex];
  if (c0Info == null ||
      c1Info == null ||
      c0Info.$1 != c1Info.$1 ||
      c0Info.$2 != c1Info.$2) {
    return;
  }
  final int jIdx = c0Info.$1;
  final int axis = c0Info.$2;
  final _RivObject jo = ctx.ab.abObjs[jIdx];
  final int flags = jo.u32(RivePropKey.joystickFlags, 0);
  final bool inv = axis == 0 ? ((flags & 1) != 0) : ((flags & 2) != 0);
  final int localAxisAnim = axis == 0
      ? jo.u32(RivePropKey.joystickXId, -1)
      : jo.u32(RivePropKey.joystickYId, -1);
  if (localAxisAnim < 0 ||
      ctx.animBaseIdx + localAxisAnim >= ctx.ab.doc.animations.length) {
    return;
  }
  final double j0 = inv ? -c0Info.$3 : c0Info.$3;
  final double j1 = inv ? -c1Info.$3 : c1Info.$3;
  if ((j1 - j0).abs() < 1e-4) return;
  final double sm0 = st.blendChildren[0].value;
  final double sm1 = st.blendChildren[1].value;
  final double slope = (sm1 - sm0) / (j1 - j0);
  final int axisAnimIdx = ctx.animBaseIdx + localAxisAnim;
  layer.states[si] = IrState(
    kind: StateKind.blend1D,
    name: st.name,
    animationIndex: st.animationIndex,
    speed: st.speed,
    blendInputIndex: st.blendInputIndex,
    blendVmPath: st.blendVmPath,
    blendAdditive: st.blendAdditive,
    enterEvents: List<String>.of(st.enterEvents),
    exitEvents: List<String>.of(st.exitEvents),
    blendChildren: <IrBlend1DChild>[
      IrBlend1DChild(
          animationIndex: axisAnimIdx, value: sm0 + (-1.0 - j0) * slope),
      IrBlend1DChild(
          animationIndex: axisAnimIdx, value: sm0 + (1.0 - j0) * slope),
    ],
  );
  smBoundJoystickAxes.add((jIdx, axis));
}

void _attachJoystick2DLayers(
  _AnimParseCtx ctx,
  Set<int> keyedJoystickObjs,
  Set<(int, int)> smBoundJoystickAxes,
) {
  if (ctx.ab.idx.joystickObjs.isEmpty) return;
  IrStateMachine sm;
  if (ctx.ab.doc.stateMachines.isNotEmpty) {
    sm = ctx.ab.doc.stateMachines.last;
  } else {
    sm = IrStateMachine(name: 'JoystickStateMachine');
    ctx.ab.doc.stateMachines.add(sm);
  }
  final int smIdx = ctx.ab.doc.stateMachines.indexOf(sm);
  final List<int> insertCursor = <int>[0];

  for (final int jIdx in ctx.ab.idx.joystickObjs) {
    final _RivObject jo = ctx.ab.abObjs[jIdx];
    final String jName = jo.str(RivePropKey.name) ?? 'joystick_$jIdx';
    final bool isKeyed = keyedJoystickObjs.contains(jIdx);
    final int xInpOut = _maybeAddJoystickAxisLayer(
      ctx,
      sm: sm,
      smIdx: smIdx,
      insertCursor: insertCursor,
      jIdx: jIdx,
      axis: 0,
      axisSuffix: 'x',
      jName: jName,
      localAnimIdx: jo.u32(RivePropKey.joystickXId, -1),
      defaultVal: jo.flt(RivePropKey.joystickX, 0.0),
      isKeyed: isKeyed,
      smBoundJoystickAxes: smBoundJoystickAxes,
    );
    final int yInpOut = _maybeAddJoystickAxisLayer(
      ctx,
      sm: sm,
      smIdx: smIdx,
      insertCursor: insertCursor,
      jIdx: jIdx,
      axis: 1,
      axisSuffix: 'y',
      jName: jName,
      localAnimIdx: jo.u32(RivePropKey.joystickYId, -1),
      defaultVal: jo.flt(RivePropKey.joystickY, 0.0),
      isKeyed: isKeyed,
      smBoundJoystickAxes: smBoundJoystickAxes,
    );
    _maybeEmitJoystickHandleConstraint(
      ctx.ab,
      jo,
      smIdx: smIdx,
      xInpOut: xInpOut,
      yInpOut: yInpOut,
    );
  }
}

int _maybeAddJoystickAxisLayer(
  _AnimParseCtx ctx, {
  required IrStateMachine sm,
  required int smIdx,
  required List<int> insertCursor,
  required int jIdx,
  required int axis,
  required String axisSuffix,
  required String jName,
  required int localAnimIdx,
  required double defaultVal,
  required bool isKeyed,
  required Set<(int, int)> smBoundJoystickAxes,
}) {
  if (smBoundJoystickAxes.contains((jIdx, axis)) ||
      localAnimIdx < 0 ||
      ctx.animBaseIdx + localAnimIdx >= ctx.ab.doc.animations.length) {
    return 0xFF;
  }
  final int inpIdx = sm.inputs.length;
  sm.inputs.add(
    IrStateMachineInput(
      name: '${jName}_$axisSuffix',
      kind: StateMachineInputKind.number,
      defaultNumber: defaultVal,
    ),
  );
  final IrStateMachineLayer layer = IrStateMachineLayer(
    name: '${jName}_${axisSuffix}_layer',
    states: <IrState>[
      IrState(kind: StateKind.entry, name: 'Entry'),
      IrState(
        kind: StateKind.blendDirect,
        name: '${jName}_${axisSuffix}_blend',
        blendChildren: <IrBlend1DChild>[
          IrBlend1DChild(
            animationIndex: ctx.animBaseIdx + localAnimIdx,
            value: inpIdx.toDouble(),
          ),
        ],
      ),
    ],
    transitions: <IrStateTransition>[
      IrStateTransition(fromStateIndex: 0, toStateIndex: 1),
    ],
  );
  if (isKeyed) {
    final int pos = insertCursor[0]++;
    sm.layers.insert(pos, layer);
    for (final IrVmTransitionCondition vc
        in ctx.ab.doc.vmTransitionConditions) {
      if (vc.stateMachineIndex == smIdx && vc.layerIndex >= pos) {
        vc.layerIndex++;
      }
    }
  } else {
    sm.layers.add(layer);
  }
  return inpIdx;
}

void _maybeEmitJoystickHandleConstraint(
  _ArtboardCtx ab,
  _RivObject jo, {
  required int smIdx,
  required int xInpOut,
  required int yInpOut,
}) {
  final int handleObj = jo.u32(313, -1);
  if (handleObj <= 0 ||
      handleObj >= ab.sceneEnd ||
      (xInpOut == 0xFF && yInpOut == 0xFF)) {
    return;
  }
  final List<int>? hNids = ab.nodeIdsByObjIdx[handleObj];
  if (hNids == null || hNids.isEmpty) return;
  final double jw = jo.flt(305, 100.0);
  final double jh = jo.flt(306, 100.0);
  final double cx = jo.flt(303, 0.0) + (0.5 - jo.flt(307, 0.5)) * jw;
  final double cy = jo.flt(304, 0.0) + (0.5 - jo.flt(308, 0.5)) * jh;
  final int jParent = jo.u32(RivePropKey.parentId, 0);
  final Affine2D jWorld = (jParent >= 0 && jParent < ab.staticWorld.length)
      ? ab.staticWorld[jParent]
      : Affine2D.identity;
  final double jSx = math.sqrt(jWorld.a * jWorld.a + jWorld.b * jWorld.b);
  final double jSy = math.sqrt(jWorld.c * jWorld.c + jWorld.d * jWorld.d);
  ab.doc.liveConstraints.add(
    IrLiveConstraint(
      kind: LiveConstraintKind.joystickHandle,
      compositionIndex: ab.compIdx,
      ownerNodeId: hNids.first,
      secondaryNodeId: smIdx,
      targetNodeId: (xInpOut << 8) | yInpOut,
      flags: jo.u32(RivePropKey.joystickFlags, 0) & 3,
      param0: jWorld.a * cx + jWorld.c * cy + jWorld.tx,
      param1: jWorld.b * cx + jWorld.d * cy + jWorld.ty,
      param2: (jw * 0.5) * (jSx > 1e-4 ? jSx : 1.0),
      param3: (jh * 0.5) * (jSy > 1e-4 ? jSy : 1.0),
    ),
  );
}
