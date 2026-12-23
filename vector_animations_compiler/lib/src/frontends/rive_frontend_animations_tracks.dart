// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'rive_frontend.dart';

bool _tryHandleAnimationObject(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  int i,
  int tk,
) {
  final _RivObject o = ctx.ab.abObjs[i];
  switch (tk) {
    case RiveTypeKey.linearAnimation:
      _beginLinearAnimation(ctx, cur, o);
      return true;
    case RiveTypeKey.keyedObject:
      _handleKeyedObject(ctx, cur, i, o);
      return true;
    case RiveTypeKey.keyedProperty:
      _flushPendingTrack(ctx, cur);
      cur.currentKeyedPropKey = o.u32(RivePropKey.keyedPropertyKey, -1);
      return true;
    case RiveTypeKey.keyFrameDouble:
      _appendInterpolatingKeyframe(ctx, o, isColor: false);
      return true;
    case RiveTypeKey.keyFrameColor:
      _appendInterpolatingKeyframe(ctx, o, isColor: true);
      return true;
    case RiveTypeKey.keyFrameBool:
      _appendHoldKeyframe(
        ctx,
        IrKeyframe(
          frame: o.u32(RivePropKey.kfFrame, 0).toDouble(),
          valueType: KeyframeValueType.boolVal,
          interpolation: InterpolationMode.hold,
          boolValue: o.u32(RivePropKey.kfBoolValue, 0) != 0,
        ),
      );
      return true;
    case RiveTypeKey.keyFrameId:
      _appendHoldKeyframe(
        ctx,
        IrKeyframe(
          frame: o.u32(RivePropKey.kfFrame, 0).toDouble(),
          valueType: KeyframeValueType.intVal,
          interpolation: InterpolationMode.hold,
          intValue: o.u32(RivePropKey.kfIdValue, -1),
        ),
      );
      return true;
    case RiveTypeKey.keyFrameUint:
      _appendHoldKeyframe(
        ctx,
        IrKeyframe(
          frame: o.u32(RivePropKey.kfFrame, 0).toDouble(),
          valueType: KeyframeValueType.intVal,
          interpolation: InterpolationMode.hold,
          intValue: o.u32(RivePropKey.kfUintValue, 0),
        ),
      );
      return true;
    case RiveTypeKey.keyFrameString:
      _appendHoldKeyframe(
        ctx,
        IrKeyframe(
          frame: o.u32(RivePropKey.kfFrame, 0).toDouble(),
          valueType: KeyframeValueType.intVal,
          interpolation: InterpolationMode.hold,
          stringValue: o.str(RivePropKey.kfStringValue) ?? '',
        ),
      );
      return true;
    case RiveTypeKey.keyFrameCallback:
      _handleKeyFrameCallback(ctx, cur, o);
      return true;
    default:
      return false;
  }
}

void _beginLinearAnimation(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  _RivObject o,
) {
  _flushPendingTrack(ctx, cur);
  _flushAnimationExtras(ctx, cur);
  cur.currentSm = null;
  final int fps = o.u32(RivePropKey.animFps, 60);
  final int dur = o.u32(RivePropKey.animDuration, 60);
  final bool useWork = o.u32(RivePropKey.animEnableWorkArea, 0) != 0;
  final int workStart = o.u32(RivePropKey.animWorkStart, 0);
  final int workEnd = o.u32(RivePropKey.animWorkEnd, dur);
  final int loopVal = o.u32(RivePropKey.animLoop, 0);
  final IrAnimation anim = IrAnimation(
    name: o.str(RivePropKey.animName) ??
        o.str(RivePropKey.name) ??
        'Animation_${ctx.ab.doc.animations.length}',
    compositionIndex: ctx.ab.compIdx,
    fps: fps.toDouble(),
    inPoint: useWork ? workStart.toDouble() : 0.0,
    outPoint: useWork ? workEnd.toDouble() : dur.toDouble(),
    speed: o.flt(RivePropKey.animSpeed, 1.0),
    loopMode: AnimationLoopMode.values[loopVal.clamp(0, 2)],
  );
  cur.currentAnim = anim;
  ctx.ab.doc.animations.add(anim);
}

void _handleKeyedObject(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  int i,
  _RivObject o,
) {
  _flushPendingTrack(ctx, cur);
  final bool valid = _isKeyedObjectValid(ctx.ab.abObjs, i);
  cur.currentKeyedObjId = valid ? o.u32(RivePropKey.keyedObjectId, -1) : -1;
}

bool _isKeyedObjectValid(List<_RivObject> abObjs, int startIdx) {
  for (int k = startIdx + 1; k < abObjs.length; k++) {
    final int ktk = abObjs[k].typeKey;
    if (ktk == RiveTypeKey.keyedObject ||
        ktk == RiveTypeKey.linearAnimation ||
        ktk == RiveTypeKey.stateMachine) {
      return true;
    }
    if (ktk != RiveTypeKey.keyFrameDouble && ktk != RiveTypeKey.keyFrameColor) {
      continue;
    }
    final int iid = abObjs[k].u32(RivePropKey.kfInterpolatorId, -1);
    if (iid < 0) continue;
    final int itk = (iid < abObjs.length) ? abObjs[iid].typeKey : -1;
    if (!_isValidRiveInterpolatorType(itk)) return false;
  }
  return true;
}

bool _isValidRiveInterpolatorType(int tk) =>
    tk == RiveTypeKey.cubicInterpolator ||
    tk == RiveTypeKey.cubicValueInterpolator ||
    tk == RiveTypeKey.cubicInterpolatorV2 ||
    tk == RiveTypeKey.elasticInterpolator;

void _appendInterpolatingKeyframe(
  _AnimParseCtx ctx,
  _RivObject o, {
  required bool isColor,
}) {
  final List<_RivObject> abObjs = ctx.ab.abObjs;
  final int frame = o.u32(RivePropKey.kfFrame, 0);
  final int interpType = o.u32(RivePropKey.kfInterpolationType, 0);
  final int interpId = o.u32(RivePropKey.kfInterpolatorId, -1);
  final bool validInterpObj =
      interpType >= 2 && interpId >= 0 && interpId < abObjs.length;
  final _RivObject? elasticObj = validInterpObj &&
          abObjs[interpId].typeKey == RiveTypeKey.elasticInterpolator
      ? abObjs[interpId]
      : null;
  final (
    InterpolationMode mode,
    double x1,
    double y1,
    double x2,
    double y2,
  ) = _resolveRiveInterp(interpType, interpId, abObjs);
  final bool isValInterp = !isColor &&
      validInterpObj &&
      abObjs[interpId].typeKey == RiveTypeKey.cubicValueInterpolator;

  ctx.pendingKeyframes.add(
    IrKeyframe(
      frame: frame.toDouble(),
      valueType: isColor ? KeyframeValueType.color : KeyframeValueType.scalar,
      interpolation: mode,
      easingX1: x1,
      easingY1: y1,
      easingX2: x2,
      easingY2: y2,
      scalarValue: isColor ? 0.0 : o.flt(RivePropKey.kfDoubleValue, 0.0),
      colorValue: isColor ? o.u32(RivePropKey.kfColorValue, 0x00000000) : 0,
    ),
  );
  ctx.pendingElastic.add(elasticObj);
  ctx.pendingValueInterp.add(isValInterp);
}

void _appendHoldKeyframe(_AnimParseCtx ctx, IrKeyframe kf) {
  ctx.pendingKeyframes.add(kf);
  ctx.pendingElastic.add(null);
  ctx.pendingValueInterp.add(false);
}

void _handleKeyFrameCallback(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  _RivObject o,
) {
  final IrAnimation? anim = cur.currentAnim;
  final int objId = cur.currentKeyedObjId;
  if (anim == null || objId < 0 || objId >= ctx.ab.sceneEnd) return;

  final double cbFrame = o.u32(RivePropKey.kfFrame, 0).toDouble();
  ctx.eventFramesByEventObj
      .putIfAbsent(objId, () => <(int, double)>[])
      .add((ctx.ab.doc.animations.length - 1, cbFrame));
  final String? evName = ctx.ab.compIdx < ctx.artboardEventNames.length
      ? ctx.artboardEventNames[ctx.ab.compIdx][objId]
      : null;
  if (evName != null && evName.isNotEmpty) {
    anim.events.add(IrAnimationEvent(frame: cbFrame, name: evName));
  }
  if (!ctx.ab.nestedTriggerObjIds.contains(objId)) return;
  final (int precompNid, int inpIdx, bool)? target =
      ctx.ab.nestedInputByObjIdx[objId];
  if (target == null) return;
  anim.tracks.add(
    IrTrack(
      targetKind: TrackTargetKind.nestedInput,
      compositionIndex: ctx.ab.compIdx,
      targetId: (target.$1 << 6) | (target.$2 & 0x3F),
      property: AnimatedProperty.nestedInputValue,
      valueType: KeyframeValueType.boolVal,
      keyframes: <IrKeyframe>[
        if (cbFrame > 0.0)
          IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.boolVal,
            interpolation: InterpolationMode.hold,
            boolValue: false,
          ),
        IrKeyframe(
          frame: cbFrame,
          valueType: KeyframeValueType.boolVal,
          interpolation: InterpolationMode.hold,
          boolValue: true,
        ),
        IrKeyframe(
          frame: cbFrame + 1.0,
          valueType: KeyframeValueType.boolVal,
          interpolation: InterpolationMode.hold,
          boolValue: false,
        ),
      ],
    ),
  );
}

void _clearPendingTrackBuffers(_AnimParseCtx ctx) {
  ctx.pendingKeyframes.clear();
  ctx.pendingElastic.clear();
  ctx.pendingValueInterp.clear();
}

void _flushPendingTrack(_AnimParseCtx ctx, _AnimStreamCursor cur) {
  final IrAnimation? anim = cur.currentAnim;
  if (anim == null || ctx.pendingKeyframes.isEmpty) {
    _clearPendingTrackBuffers(ctx);
    return;
  }
  _normalizePendingKeyframes(ctx);
  if (_recordRawObjAndConstraintTracks(ctx, cur, anim)) {
    ctx.pendingKeyframes.clear();
    return;
  }
  if (_tryFlushDeferredCollectionTrack(ctx, cur, anim) ||
      _tryFlushNestedOrConstraintTrack(ctx, cur, anim) ||
      _tryFlushPaintVisibilityOrDashTrack(ctx, cur, anim) ||
      _tryFlushLayoutTextOrGateTrack(ctx, cur, anim)) {
    ctx.pendingKeyframes.clear();
    return;
  }
  _flushStandardResolvedTracks(ctx, cur, anim);
  ctx.pendingKeyframes.clear();
}

void _normalizePendingKeyframes(_AnimParseCtx ctx) {
  final bool hasElastic = ctx.pendingElastic.any((_RivObject? e) => e != null);
  final bool hasValueInterp = ctx.pendingValueInterp.any((bool v) => v);
  if (!hasElastic && !hasValueInterp) {
    ctx.pendingElastic.clear();
    ctx.pendingValueInterp.clear();
    ctx.pendingKeyframes
        .sort((IrKeyframe a, IrKeyframe b) => a.frame.compareTo(b.frame));
    return;
  }
  final List<(IrKeyframe, _RivObject?, bool)> zipped = <(
    IrKeyframe,
    _RivObject?,
    bool
  )>[
    for (int i = 0; i < ctx.pendingKeyframes.length; i++)
      (
        ctx.pendingKeyframes[i],
        i < ctx.pendingElastic.length ? ctx.pendingElastic[i] : null,
        i < ctx.pendingValueInterp.length ? ctx.pendingValueInterp[i] : false,
      ),
  ]..sort(
      ((IrKeyframe, _RivObject?, bool) a, (IrKeyframe, _RivObject?, bool) b) =>
          a.$1.frame.compareTo(b.$1.frame));

  final List<IrKeyframe> expanded = <IrKeyframe>[];
  for (int i = 0; i < zipped.length; i++) {
    final IrKeyframe a = zipped[i].$1;
    final _RivObject? el = zipped[i].$2;
    final bool isValInterp = zipped[i].$3;
    if (el != null &&
        i + 1 < zipped.length &&
        _tryExpandElasticSpan(a, zipped[i + 1].$1, el, expanded)) {
      continue;
    }
    if (isValInterp &&
        i + 1 < zipped.length &&
        _tryExpandCubicValueSpan(a, zipped[i + 1].$1, expanded)) {
      continue;
    }
    expanded.add(a);
  }
  ctx.pendingKeyframes
    ..clear()
    ..addAll(expanded);
  ctx.pendingElastic.clear();
  ctx.pendingValueInterp.clear();
}

bool _tryExpandElasticSpan(
  IrKeyframe a,
  IrKeyframe b,
  _RivObject el,
  List<IrKeyframe> expanded,
) {
  final double span = b.frame - a.frame;
  if (span <= 1e-4 ||
      (a.valueType != KeyframeValueType.scalar &&
          a.valueType != KeyframeValueType.color)) {
    return false;
  }
  final int easing = el.u32(RivePropKey.elasticEasingValue, 1);
  final double amp = el.flt(RivePropKey.elasticAmplitude, 1.0);
  final double per = el.flt(RivePropKey.elasticPeriod, 1.0);
  final int sub = (span * 1.5).ceil().clamp(16, 48);
  for (int s = 0; s < sub; s++) {
    final double u = s / sub;
    final double f = a.frame + span * u;
    final double e = s == 0 ? 0.0 : _evalRiveElastic(u, easing, amp, per);
    if (a.valueType == KeyframeValueType.scalar) {
      expanded.add(
        IrKeyframe(
          frame: f,
          valueType: KeyframeValueType.scalar,
          interpolation: InterpolationMode.linear,
          scalarValue: a.scalarValue + (b.scalarValue - a.scalarValue) * e,
        ),
      );
    } else {
      expanded.add(
        IrKeyframe(
          frame: f,
          valueType: KeyframeValueType.color,
          interpolation: InterpolationMode.linear,
          colorValue: _lerpArgbColor(a.colorValue, b.colorValue, e),
        ),
      );
    }
  }
  return true;
}

bool _tryExpandCubicValueSpan(
  IrKeyframe a,
  IrKeyframe b,
  List<IrKeyframe> expanded,
) {
  if (a.valueType != KeyframeValueType.scalar ||
      a.interpolation != InterpolationMode.cubicBezier) {
    return false;
  }
  final double v0 = a.scalarValue;
  final double v1 = b.scalarValue;
  final double dv = v1 - v0;
  final double valY1 = a.easingY1;
  final double valY2 = a.easingY2;
  if (dv.abs() > 1e-4 &&
      (valY1 - v0).abs() <= dv.abs() * 10.0 &&
      (valY2 - v0).abs() <= dv.abs() * 10.0) {
    expanded.add(
      IrKeyframe(
        frame: a.frame,
        valueType: KeyframeValueType.scalar,
        interpolation: InterpolationMode.cubicBezier,
        easingX1: a.easingX1,
        easingY1: (valY1 - v0) / dv,
        easingX2: a.easingX2,
        easingY2: (valY2 - v0) / dv,
        scalarValue: v0,
      ),
    );
    return true;
  }
  final double span = b.frame - a.frame;
  if (span <= 1e-4) return false;
  final bool nonFlat =
      (valY1 - v0).abs() > 1e-4 || (valY2 - v0).abs() > 1e-4 || dv.abs() > 1e-4;
  if (!nonFlat) {
    expanded.add(
      IrKeyframe(
        frame: a.frame,
        valueType: KeyframeValueType.scalar,
        interpolation: InterpolationMode.linear,
        scalarValue: v0,
      ),
    );
    return true;
  }
  final int sub = (span * 0.5).ceil().clamp(6, 20);
  for (int s = 0; s < sub; s++) {
    final double frac = s / sub;
    final double u = _solveCubicX(frac, a.easingX1, a.easingX2);
    final double om = 1.0 - u;
    final double val = s == 0
        ? v0
        : (om * om * om * v0 +
            3.0 * om * om * u * valY1 +
            3.0 * om * u * u * valY2 +
            u * u * u * v1);
    expanded.add(
      IrKeyframe(
        frame: a.frame + span * frac,
        valueType: KeyframeValueType.scalar,
        interpolation: InterpolationMode.linear,
        scalarValue: val,
      ),
    );
  }
  return true;
}

bool _recordRawObjAndConstraintTracks(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  IrAnimation anim,
) {
  final int objId = cur.currentKeyedObjId;
  final int propKey = cur.currentKeyedPropKey;
  if (objId < 0 || objId >= ctx.ab.sceneEnd) return false;

  final AnimatedProperty? rawProp = switch (propKey) {
    RivePropKey.x || RivePropKey.rootBoneX => AnimatedProperty.positionX,
    RivePropKey.y || RivePropKey.rootBoneY => AnimatedProperty.positionY,
    RivePropKey.rotation => AnimatedProperty.rotation,
    RivePropKey.scaleX => AnimatedProperty.scaleX,
    RivePropKey.scaleY => AnimatedProperty.scaleY,
    RivePropKey.boneLength => AnimatedProperty.boneLength,
    _ => null,
  };
  if (rawProp != null) {
    ctx.pendingObjTracks[(objId, rawProp)] =
        List<IrKeyframe>.of(ctx.pendingKeyframes);
  }
  if (propKey == RivePropKey.constraintStrength ||
      propKey == RivePropKey.followPathDistance ||
      propKey == RivePropKey.followPathOrient ||
      propKey == RivePropKey.ikInvertDirection) {
    ctx.pendingConstraintTracks[(objId, propKey)] =
        List<IrKeyframe>.of(ctx.pendingKeyframes);
    if (propKey == RivePropKey.followPathDistance &&
        ctx.ab.liveFollowPathConstraintObjs.contains(objId)) {
      final int ownerObj = ctx.ab.abObjs[objId].u32(RivePropKey.parentId, 0);
      for (final int ownerNid
          in ctx.ab.nodeIdsByObjIdx[ownerObj] ?? const <int>[]) {
        anim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: ctx.ab.compIdx,
            targetId: ownerNid,
            property: AnimatedProperty.motionPathProgress,
            valueType: KeyframeValueType.scalar,
            keyframes: List<IrKeyframe>.of(ctx.pendingKeyframes),
          ),
        );
      }
      return true;
    }
  }
  return false;
}

bool _isVertexObjectType(int tk) =>
    tk == RiveTypeKey.straightVertex ||
    tk == RiveTypeKey.cubicDetachedVertex ||
    tk == RiveTypeKey.cubicMirroredVertex ||
    tk == RiveTypeKey.cubicAsymmetricVertex ||
    tk == RiveTypeKey.meshVertex ||
    tk == RiveTypeKey.contourMeshVertex;

bool _tryFlushDeferredCollectionTrack(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  IrAnimation anim,
) {
  final int objId = cur.currentKeyedObjId;
  final int propKey = cur.currentKeyedPropKey;
  if (objId >= 0 &&
      objId < ctx.ab.sceneEnd &&
      _tryBufferVertexStopOrJoystickTrack(ctx, anim, objId, propKey)) {
    return true;
  }
  if (ctx.ab.shaderIdByObjIdx.containsKey(objId) && _isGradCoordProp(propKey)) {
    ctx.pendingGradTracks
            .putIfAbsent(objId, () => <int, List<IrKeyframe>>{})[propKey] =
        List<IrKeyframe>.of(ctx.pendingKeyframes);
    return true;
  }
  return false;
}

bool _isGradCoordProp(int propKey) =>
    propKey == RivePropKey.gradStartX ||
    propKey == RivePropKey.gradStartY ||
    propKey == RivePropKey.gradEndX ||
    propKey == RivePropKey.gradEndY;

bool _tryBufferVertexStopOrJoystickTrack(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int objId,
  int propKey,
) {
  final int tk = ctx.ab.abObjs[objId].typeKey;
  if (_isVertexObjectType(tk)) {
    final int pathObj = ctx.ab.abObjs[objId].u32(RivePropKey.parentId, 0);
    if (ctx.ab.vertexAnimByPathObj.containsKey(pathObj)) {
      ctx.pendingVertexTracks
              .putIfAbsent(pathObj, () => <int, Map<int, List<IrKeyframe>>>{})
              .putIfAbsent(objId, () => <int, List<IrKeyframe>>{})[propKey] =
          List<IrKeyframe>.of(ctx.pendingKeyframes);
    }
    return true;
  }
  if (tk == RiveTypeKey.gradientStop &&
      (propKey == RivePropKey.stopColor ||
          propKey == RivePropKey.stopPosition)) {
    final int gradObj = ctx.ab.abObjs[objId].u32(RivePropKey.parentId, 0);
    if (ctx.ab.shaderIdByObjIdx.containsKey(gradObj)) {
      ctx.pendingGradStopTracks
              .putIfAbsent(gradObj, () => <int, Map<int, List<IrKeyframe>>>{})
              .putIfAbsent(objId, () => <int, List<IrKeyframe>>{})[propKey] =
          List<IrKeyframe>.of(ctx.pendingKeyframes);
    }
    return true;
  }
  if (tk == RiveTypeKey.joystick &&
      (propKey == RivePropKey.joystickX || propKey == RivePropKey.joystickY)) {
    ctx.pendingJoystickTracksByAnim
            .putIfAbsent(anim, () => <int, Map<int, List<IrKeyframe>>>{})
            .putIfAbsent(objId, () => <int, List<IrKeyframe>>{})[propKey] =
        List<IrKeyframe>.of(ctx.pendingKeyframes);
    return true;
  }
  return false;
}

bool _tryFlushNestedOrConstraintTrack(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  IrAnimation anim,
) {
  final int objId = cur.currentKeyedObjId;
  final int propKey = cur.currentKeyedPropKey;
  if (propKey == RivePropKey.nestedRemapTime &&
      ctx.ab.nestedRemapToPrecompNode.containsKey(objId)) {
    _flushNestedRemapTimeTrack(ctx, anim, objId);
    return true;
  }
  if ((propKey == RivePropKey.nestedSimpleSpeed || propKey == 201) &&
      ctx.ab.nestedSimpleAnimObjToPrecompNode.containsKey(objId)) {
    _emitNestedInputTrack(
      ctx,
      anim,
      ctx.ab.nestedSimpleAnimObjToPrecompNode[objId]!,
      propKey == 201 ? 1 : 0,
      isBool: propKey == 201,
    );
    return true;
  }
  if ((propKey == 239 || propKey == 238) &&
      ctx.ab.nestedInputByObjIdx.containsKey(objId)) {
    final (int precompNid, int inpIdx, bool isBool) =
        ctx.ab.nestedInputByObjIdx[objId]!;
    _emitNestedInputTrack(ctx, anim, precompNid, inpIdx, isBool: isBool);
    return true;
  }
  if (propKey == RivePropKey.constraintStrength &&
      ctx.ab.liveConstraintIdsByObjIdx.containsKey(objId)) {
    for (final int lcIdx in ctx.ab.liveConstraintIdsByObjIdx[objId]!) {
      anim.tracks.add(
        IrTrack(
          targetKind: TrackTargetKind.liveConstraint,
          compositionIndex: ctx.ab.compIdx,
          targetId: lcIdx,
          property: AnimatedProperty.constraintStrength,
          valueType: KeyframeValueType.scalar,
          keyframes: List<IrKeyframe>.of(ctx.pendingKeyframes),
        ),
      );
    }
    return true;
  }
  return false;
}

void _emitNestedInputTrack(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int precompNid,
  int inpIdx, {
  required bool isBool,
}) {
  anim.tracks.add(
    IrTrack(
      targetKind: TrackTargetKind.nestedInput,
      compositionIndex: ctx.ab.compIdx,
      targetId: (precompNid << 6) | (inpIdx & 0x3F),
      property: AnimatedProperty.nestedInputValue,
      valueType: isBool ? KeyframeValueType.boolVal : KeyframeValueType.scalar,
      keyframes: List<IrKeyframe>.of(ctx.pendingKeyframes),
    ),
  );
}

void _flushNestedRemapTimeTrack(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int objId,
) {
  final (int precompNid, int targetCompIdx, int localAnimIdx) =
      ctx.ab.nestedRemapToPrecompNode[objId]!;
  double durSec =
      anim.fps > 0 ? (anim.outPoint - anim.inPoint) / anim.fps : 1.0;
  if (targetCompIdx >= 0 &&
      targetCompIdx < ctx.artboardAnimDurationsSec.length) {
    final List<double> childDurs = ctx.artboardAnimDurationsSec[targetCompIdx];
    if (childDurs.isNotEmpty) {
      durSec = childDurs[localAnimIdx.clamp(0, childDurs.length - 1)];
    }
  }
  anim.tracks.add(
    IrTrack(
      targetKind: TrackTargetKind.node,
      compositionIndex: ctx.ab.compIdx,
      targetId: precompNid,
      property: AnimatedProperty.timeRemap,
      valueType: KeyframeValueType.scalar,
      keyframes: _scaleScalarKeyframes(ctx.pendingKeyframes, durSec),
    ),
  );
}

List<IrKeyframe> _scaleScalarKeyframes(List<IrKeyframe> src, double factor) =>
    <IrKeyframe>[
      for (final IrKeyframe kf in src)
        IrKeyframe(
          frame: kf.frame,
          valueType: kf.valueType,
          interpolation: kf.interpolation,
          easingX1: kf.easingX1,
          easingY1: kf.easingY1,
          easingX2: kf.easingX2,
          easingY2: kf.easingY2,
          scalarValue: kf.scalarValue * factor,
        ),
    ];

bool _tryFlushPaintVisibilityOrDashTrack(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  IrAnimation anim,
) {
  final int objId = cur.currentKeyedObjId;
  final int propKey = cur.currentKeyedPropKey;
  if (propKey == RivePropKey.clippingIsVisible &&
      ctx.ab.clipBypassNodeIdsByClipObj.containsKey(objId)) {
    _flushClipBypassTrack(ctx, anim, objId);
    return true;
  }
  if (objId >= 0 &&
      objId < ctx.ab.sceneEnd &&
      _tryFlushDashTrack(ctx, anim, objId, propKey)) {
    return true;
  }
  if (propKey == RivePropKey.paintIsVisible &&
      ctx.ab.paintIdByObjIdx.containsKey(objId)) {
    _flushPaintVisibleTrack(ctx, anim, objId);
    return true;
  }
  if (propKey == RivePropKey.drawableFlags &&
      ctx.ab.nodeIdsByObjIdx.containsKey(objId)) {
    _flushDrawableFlagsTrack(ctx, anim, objId);
    return true;
  }
  return false;
}

List<IrKeyframe> _buildHoldBoolKeyframes(
  List<IrKeyframe> src,
  bool Function(IrKeyframe kf) valueOf,
) =>
    <IrKeyframe>[
      for (final IrKeyframe kf in src)
        IrKeyframe(
          frame: kf.frame,
          valueType: KeyframeValueType.boolVal,
          interpolation: InterpolationMode.hold,
          boolValue: valueOf(kf),
        ),
    ];

List<IrKeyframe> _buildHoldScalarKeyframes(
  List<IrKeyframe> src,
  double Function(IrKeyframe kf) valueOf,
) =>
    <IrKeyframe>[
      for (final IrKeyframe kf in src)
        IrKeyframe(
          frame: kf.frame,
          valueType: KeyframeValueType.scalar,
          interpolation: InterpolationMode.hold,
          scalarValue: valueOf(kf),
        ),
    ];

void _flushClipBypassTrack(_AnimParseCtx ctx, IrAnimation anim, int objId) {
  final List<IrKeyframe> visKfs = _buildHoldBoolKeyframes(
      ctx.pendingKeyframes, (IrKeyframe kf) => !kf.boolValue);
  _emitNodeVisibleTrackForNids(
    anim,
    ctx.ab.compIdx,
    ctx.ab.clipBypassNodeIdsByClipObj[objId]!,
    visKfs,
  );
}

bool _tryFlushDashTrack(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int objId,
  int propKey,
) {
  final int tk = ctx.ab.abObjs[objId].typeKey;
  if (tk == 506 && propKey == 690) {
    _flushDashOffsetTrack(ctx, anim, objId);
    return true;
  }
  if (tk == 507 && propKey == 692) {
    final int effObj = ctx.ab.abObjs[objId].u32(RivePropKey.parentId, -1);
    if (effObj >= 0 &&
        effObj < ctx.ab.sceneEnd &&
        ctx.ab.abObjs[effObj].typeKey == 506) {
      ctx.pendingDashLengthTracks
              .putIfAbsent(effObj, () => <int, List<IrKeyframe>>{})[objId] =
          List<IrKeyframe>.of(ctx.pendingKeyframes);
    }
    return true;
  }
  return false;
}

void _flushPaintVisibleTrack(_AnimParseCtx ctx, IrAnimation anim, int objId) {
  final int pid = ctx.ab.paintIdByObjIdx[objId]!;
  final double baseOp = ctx.ab.doc.paints[pid].opacity > 1e-4
      ? ctx.ab.doc.paints[pid].opacity
      : 1.0;
  anim.tracks.add(
    IrTrack(
      targetKind: TrackTargetKind.paint,
      compositionIndex: ctx.ab.compIdx,
      targetId: pid,
      property: AnimatedProperty.opacity,
      valueType: KeyframeValueType.scalar,
      keyframes: _buildHoldScalarKeyframes(
        ctx.pendingKeyframes,
        (IrKeyframe kf) => kf.boolValue ? baseOp : 0.0,
      ),
    ),
  );
}

void _flushDashOffsetTrack(_AnimParseCtx ctx, IrAnimation anim, int objId) {
  final _RivObject de = ctx.ab.abObjs[objId];
  final int strokeObj = de.u32(RivePropKey.parentId, -1);
  final int? pid = ctx.ab.paintIdByObjIdx[strokeObj];
  if (pid == null) return;
  final bool offsetIsPct = de.u32(RivePropKey.dashOffsetIsPercentage, 0) != 0;
  final double pathLen = ctx.ab.dashPathLenByEffectObj[objId] ?? 0.0;
  final double scale = (offsetIsPct && pathLen > 1e-4) ? -pathLen : -1.0;
  anim.tracks.add(
    IrTrack(
      targetKind: TrackTargetKind.paint,
      compositionIndex: ctx.ab.compIdx,
      targetId: pid,
      property: AnimatedProperty.dashOffset,
      valueType: KeyframeValueType.scalar,
      keyframes: _scaleScalarKeyframes(ctx.pendingKeyframes, scale),
    ),
  );
}

void _flushDrawableFlagsTrack(_AnimParseCtx ctx, IrAnimation anim, int objId) {
  final List<int> nids = ctx.ab.nodeIdsByObjIdx[objId]!;
  final bool keepHitboxActive = ctx.listenerTargetHitboxObjIds.contains(objId);
  if (!keepHitboxActive) {
    final List<IrKeyframe> visKfs = _buildHoldBoolKeyframes(
      ctx.pendingKeyframes,
      (IrKeyframe kf) => (kf.intValue & 1) == 0,
    );
    _emitNodeVisibleTrackForNids(anim, ctx.ab.compIdx, nids, visKfs);
    return;
  }
  final double baseOp = ctx.ab.abObjs[objId].flt(RivePropKey.opacity, 1.0);
  final List<IrKeyframe> opKfs = _buildHoldScalarKeyframes(
    ctx.pendingKeyframes,
    (IrKeyframe kf) => (kf.intValue & 1) == 0 ? baseOp : 0.0,
  );
  for (final int nid in nids) {
    anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: ctx.ab.compIdx,
        targetId: nid,
        property: AnimatedProperty.opacity,
        valueType: KeyframeValueType.scalar,
        keyframes: List<IrKeyframe>.of(opKfs),
      ),
    );
  }
}

bool _isTrackedLayoutProp(int tk, int propKey) {
  if (tk == RiveTypeKey.layoutComponent) {
    return propKey == RivePropKey.width || propKey == RivePropKey.height;
  }
  if (tk != RiveTypeKey.layoutComponentStyle) return false;
  return switch (propKey) {
    RivePropKey.layoutDisplay ||
    RivePropKey.layoutWidthScaleType ||
    RivePropKey.layoutHeightScaleType ||
    RivePropKey.layoutPosLeft ||
    RivePropKey.layoutPosRight ||
    RivePropKey.layoutPosTop ||
    RivePropKey.layoutPosBottom ||
    498 ||
    499 ||
    508 ||
    509 ||
    510 ||
    511 ||
    RivePropKey.layoutCornerRadiusTL =>
      true,
    _ => false,
  };
}

bool _isParamPolyAnimProp(int propKey) => switch (propKey) {
      RivePropKey.paramWidth ||
      RivePropKey.paramHeight ||
      RivePropKey.width ||
      RivePropKey.height ||
      RivePropKey.polygonCornerRadius ||
      RivePropKey.starInnerRadius =>
        true,
      _ => false,
    };

bool _tryFlushLayoutTextOrGateTrack(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  IrAnimation anim,
) {
  final int objId = cur.currentKeyedObjId;
  final int propKey = cur.currentKeyedPropKey;
  if (objId >= 0 && objId < ctx.ab.sceneEnd) {
    final int tk = ctx.ab.abObjs[objId].typeKey;
    if (_isTrackedLayoutProp(tk, propKey)) {
      ctx.pendingLayoutTracks[(objId, propKey)] =
          List<IrKeyframe>.of(ctx.pendingKeyframes);
      return true;
    }
    if (ctx.ab.paramPolyAnimByPathObj.containsKey(objId) &&
        _isParamPolyAnimProp(propKey)) {
      ctx.pendingParamPolyTracks
              .putIfAbsent(objId, () => <int, List<IrKeyframe>>{})[propKey] =
          List<IrKeyframe>.of(ctx.pendingKeyframes);
      return true;
    }
    if (tk == RiveTypeKey.customPropertyNumber &&
        propKey == RivePropKey.customPropNumberValue &&
        ctx.ab.vmWriteBackByCustomPropObj.containsKey(objId)) {
      final (int vmIdx, int propIdx) =
          ctx.ab.vmWriteBackByCustomPropObj[objId]!;
      anim.tracks.add(
        IrTrack(
          targetKind: TrackTargetKind.viewModelProperty,
          compositionIndex: ctx.ab.compIdx,
          targetId: (vmIdx << 8) | (propIdx & 0xFF),
          property: AnimatedProperty.vmNumberValue,
          valueType: KeyframeValueType.scalar,
          keyframes: List<IrKeyframe>.of(ctx.pendingKeyframes),
        ),
      );
      return true;
    }
    if (tk == RiveTypeKey.textValueRun && propKey == RivePropKey.textRunText) {
      _flushTextValueRunTrack(ctx, anim, objId);
      return true;
    }
    if (tk == RiveTypeKey.textModifierGroup) {
      _flushTextModifierGroupTrack(ctx, anim, objId, propKey);
      return true;
    }
  }
  return _tryFlushFeatherOrGateTrack(ctx, anim, objId, propKey);
}

void _flushTextValueRunTrack(_AnimParseCtx ctx, IrAnimation anim, int objId) {
  final (int, int)? hit = ctx.ab.textConfigRunByRunObj[objId];
  if (hit != null) {
    anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.textRun,
        compositionIndex: ctx.ab.compIdx,
        targetId: (hit.$1 << 6) | (hit.$2 & 0x3F),
        property: AnimatedProperty.textValue,
        valueType: KeyframeValueType.intVal,
        keyframes: List<IrKeyframe>.of(ctx.pendingKeyframes),
      ),
    );
  }
  if (ctx.restFlexLayout.isEmpty) return;
  final int textObj = ctx.ab.abObjs[objId].u32(RivePropKey.parentId, 0);
  if (textObj <= 0 ||
      textObj >= ctx.ab.sceneEnd ||
      ctx.ab.abObjs[textObj].typeKey != RiveTypeKey.text) {
    return;
  }
  final int layoutParent = ctx.ab.abObjs[textObj].u32(RivePropKey.parentId, 0);
  if (layoutParent <= 0 ||
      layoutParent >= ctx.ab.sceneEnd ||
      ctx.ab.abObjs[layoutParent].typeKey != RiveTypeKey.layoutComponent) {
    return;
  }
  final int pStyleId = _layoutStyleIdFor(ctx.ab, layoutParent);
  final int pWMode = pStyleId > 0
      ? ctx.ab.abObjs[pStyleId].u32(RivePropKey.layoutWidthScaleType, 0)
      : 0;
  final int pHMode = pStyleId > 0
      ? ctx.ab.abObjs[pStyleId].u32(RivePropKey.layoutHeightScaleType, 0)
      : 0;
  if (pWMode != 2 && pHMode == 2) {
    ctx.pendingLayoutTracks[(objId, RivePropKey.textRunText)] =
        List<IrKeyframe>.of(ctx.pendingKeyframes);
  }
}

void _flushTextModifierGroupTrack(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int objId,
  int propKey,
) {
  final AnimatedProperty? modProp = switch (propKey) {
    RivePropKey.textModX => AnimatedProperty.positionX,
    RivePropKey.textModY => AnimatedProperty.positionY,
    RivePropKey.textModOpacity => AnimatedProperty.opacity,
    RivePropKey.textModRotation => AnimatedProperty.rotation,
    RivePropKey.textModScaleX => AnimatedProperty.scaleX,
    RivePropKey.textModScaleY => AnimatedProperty.scaleY,
    _ => null,
  };
  if (modProp == null) return;
  final List<(int, int)> targetedRuns =
      _collectTextModTargetedRuns(ctx.ab, objId);
  if (targetedRuns.isNotEmpty) {
    for (final (int cfgId, int runIdx) in targetedRuns) {
      anim.tracks.add(
        IrTrack(
          targetKind: TrackTargetKind.textRun,
          compositionIndex: ctx.ab.compIdx,
          targetId: (cfgId << 6) | (runIdx & 0x3F),
          property: modProp,
          valueType: KeyframeValueType.scalar,
          keyframes: List<IrKeyframe>.of(ctx.pendingKeyframes),
        ),
      );
    }
    return;
  }
  _emitWholeTextModTracks(ctx, anim, objId, modProp);
}

List<(int, int)> _collectTextModTargetedRuns(_ArtboardCtx ab, int objId) {
  final List<(int, int)> targetedRuns = <(int, int)>[];
  for (final int childIdx in ab.idx.childrenOf[objId] ?? const <int>[]) {
    if (ab.abObjs[childIdx].typeKey != RiveTypeKey.textModifierRange) continue;
    final int rObj = ab.abObjs[childIdx].u32(RivePropKey.textModRangeRunId, -1);
    final (int, int)? hit = ab.textConfigRunByRunObj[rObj];
    if (hit != null && !targetedRuns.contains(hit)) targetedRuns.add(hit);
  }
  return targetedRuns;
}

void _emitWholeTextModTracks(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int objId,
  AnimatedProperty modProp,
) {
  final int textObj = ctx.ab.abObjs[objId].u32(RivePropKey.parentId, 0);
  final List<int>? textNids = ctx.ab.nodeIdsByObjIdx[textObj];
  if (textNids == null || textNids.isEmpty) return;
  final bool isPosOffset = modProp == AnimatedProperty.positionX ||
      modProp == AnimatedProperty.positionY;
  for (final int nid in textNids) {
    final IrTransform baseTf = ctx.ab.comp.nodes[nid].transform;
    final double baseOffset = isPosOffset
        ? (modProp == AnimatedProperty.positionX ? baseTf.posX : baseTf.posY)
        : 0.0;
    anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: ctx.ab.compIdx,
        targetId: nid,
        property: modProp,
        valueType: KeyframeValueType.scalar,
        keyframes: <IrKeyframe>[
          for (final IrKeyframe kf in ctx.pendingKeyframes)
            IrKeyframe(
              frame: kf.frame,
              valueType: KeyframeValueType.scalar,
              interpolation: kf.interpolation,
              easingX1: kf.easingX1,
              easingY1: kf.easingY1,
              easingX2: kf.easingX2,
              easingY2: kf.easingY2,
              scalarValue: kf.scalarValue + baseOffset,
            ),
        ],
      ),
    );
  }
}

bool _tryFlushFeatherOrGateTrack(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int objId,
  int propKey,
) {
  if (propKey == RivePropKey.featherStrength &&
      ctx.ab.effectIdByObjIdx.containsKey(objId)) {
    final int fxId = ctx.ab.effectIdByObjIdx[objId]!;
    final List<IrKeyframe> sigmaKfs =
        _scaleScalarKeyframes(ctx.pendingKeyframes, 0.5);
    anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.effect,
        compositionIndex: ctx.ab.compIdx,
        targetId: fxId,
        property: AnimatedProperty.blurSigmaX,
        valueType: KeyframeValueType.scalar,
        keyframes: sigmaKfs,
      ),
    );
    anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.effect,
        compositionIndex: ctx.ab.compIdx,
        targetId: fxId,
        property: AnimatedProperty.blurSigmaY,
        valueType: KeyframeValueType.scalar,
        keyframes: List<IrKeyframe>.of(sigmaKfs),
      ),
    );
    return true;
  }
  if (propKey == RivePropKey.drawRulesTargetId &&
      ctx.ab.drawRuleGateNodesByRuleObj.containsKey(objId)) {
    _flushDrawRulesGateTracks(ctx, anim, objId);
    return true;
  }
  if (propKey == RivePropKey.soloActiveComponentId &&
      (ctx.ab.soloChildIndexBySoloObj.containsKey(objId) ||
          ctx.ab.soloGateNodesBySoloObj.containsKey(objId))) {
    _flushSoloActiveTracks(ctx, anim, objId);
    return true;
  }
  return false;
}

void _flushDrawRulesGateTracks(_AnimParseCtx ctx, IrAnimation anim, int objId) {
  final Map<int, List<int>> slots = ctx.ab.drawRuleGateNodesByRuleObj[objId]!;
  final int defaultTgt =
      ctx.ab.abObjs[objId].u32(RivePropKey.drawRulesTargetId, 0);
  for (final MapEntry<int, List<int>> slot in slots.entries) {
    final int slotTargetId = slot.key;
    final List<IrKeyframe> visKfs = _buildHoldBoolKeyframes(
      ctx.pendingKeyframes,
      (IrKeyframe kf) =>
          (kf.intValue < 0
              ? 0
              : (slots.containsKey(kf.intValue) ? kf.intValue : defaultTgt)) ==
          slotTargetId,
    );
    _emitNodeVisibleTrackForNids(anim, ctx.ab.compIdx, slot.value, visKfs);
  }
}

void _flushSoloActiveTracks(_AnimParseCtx ctx, IrAnimation anim, int objId) {
  final Map<int, int>? childMap = ctx.ab.soloChildIndexBySoloObj[objId];
  if (childMap != null) {
    final List<IrKeyframe> mappedKfs = <IrKeyframe>[
      for (final IrKeyframe kf in ctx.pendingKeyframes)
        IrKeyframe(
          frame: kf.frame,
          valueType: KeyframeValueType.intVal,
          interpolation: InterpolationMode.hold,
          intValue: childMap[kf.intValue] ?? 0,
        ),
    ];
    for (final int nid in ctx.ab.nodeIdsByObjIdx[objId] ?? const <int>[]) {
      anim.tracks.add(
        IrTrack(
          targetKind: TrackTargetKind.node,
          compositionIndex: ctx.ab.compIdx,
          targetId: nid,
          property: AnimatedProperty.soloActiveChild,
          valueType: KeyframeValueType.intVal,
          keyframes: List<IrKeyframe>.of(mappedKfs),
        ),
      );
    }
  }
  final Map<int, List<int>>? gateMap = ctx.ab.soloGateNodesBySoloObj[objId];
  if (gateMap == null) return;
  for (final MapEntry<int, List<int>> e in gateMap.entries) {
    final List<IrKeyframe> visKfs = _buildHoldBoolKeyframes(
      ctx.pendingKeyframes,
      (IrKeyframe kf) => kf.intValue == e.key,
    );
    _emitNodeVisibleTrackForNids(anim, ctx.ab.compIdx, e.value, visKfs);
  }
}

void _flushStandardResolvedTracks(
  _AnimParseCtx ctx,
  _AnimStreamCursor cur,
  IrAnimation anim,
) {
  final List<_RiveTrackTarget> targets = <_RiveTrackTarget>[
    ..._resolveTrackTargets(
      cur.currentKeyedObjId,
      cur.currentKeyedPropKey,
      ctx.ab.nodeIdsByObjIdx,
      ctx.ab.paintIdByObjIdx,
      ctx.ab.allGeomIdsByObjIdx,
      ctx.ab.effectIdByObjIdx,
    ),
  ];
  if (cur.currentKeyedPropKey == RivePropKey.boneLength) {
    _appendChildBonePosXTargets(ctx.ab, cur.currentKeyedObjId, targets);
  }
  for (final _RiveTrackTarget target in targets) {
    final double kfScale = _computeResolvedTrackScale(ctx.ab, target);
    anim.tracks.add(
      IrTrack(
        targetKind: target.kind,
        compositionIndex: ctx.ab.compIdx,
        targetId: target.id,
        property: target.property,
        valueType: ctx.pendingKeyframes.first.valueType,
        keyframes: kfScale == 1.0
            ? List<IrKeyframe>.of(ctx.pendingKeyframes)
            : _scaleScalarKeyframes(ctx.pendingKeyframes, kfScale),
      ),
    );
  }
}

void _appendChildBonePosXTargets(
  _ArtboardCtx ab,
  int parentBoneObjId,
  List<_RiveTrackTarget> targets,
) {
  for (int cObj = 0; cObj < ab.sceneEnd; cObj++) {
    if (ab.abObjs[cObj].typeKey != RiveTypeKey.bone ||
        ab.abObjs[cObj].u32(RivePropKey.parentId, 0) != parentBoneObjId) {
      continue;
    }
    for (final int cnid in ab.nodeIdsByObjIdx[cObj] ?? const <int>[]) {
      targets.add(
        _RiveTrackTarget(
            TrackTargetKind.node, cnid, AnimatedProperty.positionX),
      );
    }
  }
}

double _computeResolvedTrackScale(_ArtboardCtx ab, _RiveTrackTarget target) {
  final double swScale = target.kind == TrackTargetKind.paint &&
          target.property == AnimatedProperty.strokeWidth
      ? (ab.strokeWidthScaleByPaintId[target.id] ?? 1.0)
      : 1.0;
  final double geomScale = target.kind == TrackTargetKind.geometry &&
          (target.property == AnimatedProperty.sizeX ||
              target.property == AnimatedProperty.sizeY) &&
          target.id >= 0 &&
          target.id < ab.doc.geometries.length &&
          ab.doc.geometries[target.id].kind == GeometryKind.ellipse
      ? 0.5
      : 1.0;
  return swScale * geomScale;
}

void _flushAnimationExtras(_AnimParseCtx ctx, _AnimStreamCursor cur) {
  final IrAnimation? anim = cur.currentAnim;
  if (anim == null) return;

  _flushGradientVec2Tracks(ctx, anim);
  _flushGradientStopTracks(ctx, anim);
  _flushParamPolyMorphTracks(ctx, anim);
  _flushVertexMorphTracks(ctx, anim);
  _flushNestedSimpleSpeedRemaps(ctx, anim);
  _flushDashArrayTracks(ctx, anim);
  _flushAnimatedLayoutTracks(ctx, anim);

  if (ctx.ab.hasSkeletalOrConstraints) {
    final bool isPrimary = ctx.ab.doc.animations.length > ctx.animBaseIdx &&
        identical(anim, ctx.ab.doc.animations[ctx.animBaseIdx]);
    _invokeSkeletalBake(ctx, anim, isPrimaryAnim: isPrimary);
  }
  ctx.pendingVertexTracks.clear();
  ctx.pendingObjTracks.clear();
  ctx.pendingConstraintTracks.clear();

  if (!ctx.ab.hasSkeletalOrConstraints) {
    _bakeNonSkeletalClipSpaceInverseTracks(ctx, anim);
  }
}

void _invokeSkeletalBake(
  _AnimParseCtx ctx,
  IrAnimation anim, {
  required bool isPrimaryAnim,
}) {
  final _ArtboardCtx ab = ctx.ab;
  const RiveFrontend()._bakeSkeletalRigAndConstraints(
    abObjs: ab.abObjs,
    sceneEnd: ab.sceneEnd,
    compIdx: ab.compIdx,
    doc: ab.doc,
    anim: anim,
    isPrimaryAnim: isPrimaryAnim,
    nodeIdsByObjIdx: ab.nodeIdsByObjIdx,
    geomIdByObjIdx: ab.geomIdByObjIdx,
    vertexAnimByPathObj: ab.vertexAnimByPathObj,
    pendingVertexTracks: ctx.pendingVertexTracks,
    skinByPathObj: ab.idx.skinByPathObj,
    tendonsBySkinObj: ab.idx.tendonsBySkinObj,
    weightByVertexObj: ab.idx.weightByVertexObj,
    constraintsByOwnerObj: ab.idx.constraintsByOwnerObj,
    rawObjTracks: ctx.pendingObjTracks,
    rawConstraintTracks: ctx.pendingConstraintTracks,
    keyedTransformObjIds: ab.keyed.keyedTransformObjIds,
    keyedRadiusVertexObjIds: ab.keyed.keyedRadiusVertexObjIds,
    keyedActualVertexPaths: ab.keyed.keyedActualVertexPaths,
    pathsByShapeObj: ab.idx.pathsByShapeObj,
    verticesByPathObj: ab.idx.verticesByPathObj,
    clipSpaceNodes: ab.clipSpaceNodes,
    measuredPathLengthsOut: ctx.measuredPathLengthsOut,
    liveFollowPathConstraintObjs: ab.liveFollowPathConstraintObjs,
    liveFollowPathOwnerObjs: ab.liveFollowPathOwnerObjs,
    liveConstraintOwnerObjs: ab.liveConstraintOwnerObjs,
    nonScaledStrokePaints: ab.nonScaledStrokePaints,
    enableNativeSkins: ab.enableNativeSkins,
  );
}

List<double> _subdivideSortedFrames(
  List<double> sortedFrames, {
  required double minSpan,
  required double stepDivisor,
  required int minSteps,
  required int maxSteps,
  bool Function(double f0)? skipSpan,
}) {
  final List<double> out = <double>[];
  for (int fi = 0; fi < sortedFrames.length; fi++) {
    final double f0 = sortedFrames[fi];
    out.add(f0);
    if (fi + 1 >= sortedFrames.length) continue;
    if (skipSpan != null && skipSpan(f0)) continue;
    final double f1 = sortedFrames[fi + 1];
    if (f1 - f0 <= minSpan) continue;
    final int steps =
        ((f1 - f0) / stepDivisor).ceil().clamp(minSteps, maxSteps);
    for (int s = 1; s < steps; s++) {
      out.add(f0 + (f1 - f0) * (s / steps));
    }
  }
  return out;
}

bool _isNestedTrackSpanAllHold(
  Map<int, Map<int, List<IrKeyframe>>> byItem,
  double f0,
) {
  bool sawAny = false;
  for (final Map<int, List<IrKeyframe>> perProp in byItem.values) {
    for (final List<IrKeyframe> kfs in perProp.values) {
      final int status = _spanHoldStatusAt(kfs, f0);
      if (status == -1) return false;
      if (status == 1) sawAny = true;
    }
  }
  return sawAny;
}

int _spanHoldStatusAt(List<IrKeyframe> kfs, double f0) {
  int status = 0;
  for (int ki = 0; ki + 1 < kfs.length; ki++) {
    if (f0 >= kfs[ki].frame && f0 < kfs[ki + 1].frame) {
      if (kfs[ki].interpolation != InterpolationMode.hold) return -1;
      status = 1;
    }
  }
  return status;
}

void _flushGradientVec2Tracks(_AnimParseCtx ctx, IrAnimation anim) {
  for (final MapEntry<int, Map<int, List<IrKeyframe>>> entry
      in ctx.pendingGradTracks.entries) {
    final int? shaderId = ctx.ab.shaderIdByObjIdx[entry.key];
    if (shaderId == null) continue;
    final _RivObject go = ctx.ab.abObjs[entry.key];
    _emitCombinedGradVec2(
      ctx,
      anim,
      shaderId,
      entry.value,
      RivePropKey.gradStartX,
      RivePropKey.gradStartY,
      go.flt(RivePropKey.gradStartX, 0.0),
      go.flt(RivePropKey.gradStartY, 0.0),
      AnimatedProperty.gradientStart,
    );
    _emitCombinedGradVec2(
      ctx,
      anim,
      shaderId,
      entry.value,
      RivePropKey.gradEndX,
      RivePropKey.gradEndY,
      go.flt(RivePropKey.gradEndX, 0.0),
      go.flt(RivePropKey.gradEndY, 0.0),
      AnimatedProperty.gradientEnd,
    );
  }
  ctx.pendingGradTracks.clear();
}

void _emitCombinedGradVec2(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int shaderId,
  Map<int, List<IrKeyframe>> propTracks,
  int keyX,
  int keyY,
  double baseX,
  double baseY,
  AnimatedProperty prop,
) {
  final List<IrKeyframe>? tx = propTracks[keyX];
  final List<IrKeyframe>? ty = propTracks[keyY];
  if (tx == null && ty == null) return;
  final List<double> sortedFrames = <double>{
    if (tx != null) ...tx.map((IrKeyframe k) => k.frame),
    if (ty != null) ...ty.map((IrKeyframe k) => k.frame),
  }.toList()
    ..sort();
  final List<double> sampleFrames = _subdivideSortedFrames(
    sortedFrames,
    minSpan: -1.0,
    stepDivisor: 4.0,
    minSteps: 1,
    maxSteps: 8,
  );
  anim.tracks.add(
    IrTrack(
      targetKind: TrackTargetKind.shader,
      compositionIndex: ctx.ab.compIdx,
      targetId: shaderId,
      property: prop,
      valueType: KeyframeValueType.vec2,
      keyframes: <IrKeyframe>[
        for (final double f in sampleFrames)
          IrKeyframe(
            frame: f,
            valueType: KeyframeValueType.vec2,
            interpolation: InterpolationMode.linear,
            vec2X: tx != null ? _evalScalarKfs(tx, f) : baseX,
            vec2Y: ty != null ? _evalScalarKfs(ty, f) : baseY,
          ),
      ],
    ),
  );
}

void _flushGradientStopTracks(_AnimParseCtx ctx, IrAnimation anim) {
  for (final MapEntry<int, Map<int, Map<int, List<IrKeyframe>>>> entry
      in ctx.pendingGradStopTracks.entries) {
    final int? shaderId = ctx.ab.shaderIdByObjIdx[entry.key];
    final List<int> stopObjs =
        ctx.ab.idx.stopsByGradObj[entry.key] ?? const <int>[];
    if (shaderId == null || stopObjs.isEmpty) continue;
    _emitGradientStopTrack(ctx, anim, shaderId, stopObjs, entry.value);
  }
  ctx.pendingGradStopTracks.clear();
}

void _emitGradientStopTrack(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int shaderId,
  List<int> stopObjs,
  Map<int, Map<int, List<IrKeyframe>>> byStop,
) {
  final List<double> sortedFrames = _collectNestedKeyframeTimes(byStop);
  if (sortedFrames.isEmpty) return;
  final List<double> sampleFrames = _subdivideSortedFrames(
    sortedFrames,
    minSpan: -1.0,
    stepDivisor: 4.0,
    minSteps: 1,
    maxSteps: 8,
    skipSpan: (double f0) => _isNestedTrackSpanAllHold(byStop, f0),
  );
  final List<IrKeyframe> stopKfs = <IrKeyframe>[
    for (final double f in sampleFrames)
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.floatList,
        interpolation: _isNestedTrackSpanAllHold(byStop, f)
            ? InterpolationMode.hold
            : InterpolationMode.linear,
        floatListValue:
            _packEvaluatedGradStops(ctx.ab.abObjs, stopObjs, byStop, f),
      ),
  ];
  if (stopKfs.isNotEmpty) {
    anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.shader,
        compositionIndex: ctx.ab.compIdx,
        targetId: shaderId,
        property: AnimatedProperty.gradientStops,
        valueType: KeyframeValueType.floatList,
        keyframes: stopKfs,
      ),
    );
  }
}

List<double> _collectNestedKeyframeTimes(
  Map<int, Map<int, List<IrKeyframe>>> byItem,
) {
  final Set<double> rawFrames = <double>{};
  for (final Map<int, List<IrKeyframe>> perProp in byItem.values) {
    for (final List<IrKeyframe> kfs in perProp.values) {
      for (final IrKeyframe k in kfs) {
        rawFrames.add(k.frame);
      }
    }
  }
  return rawFrames.toList()..sort();
}

List<double> _packEvaluatedGradStops(
  List<_RivObject> abObjs,
  List<int> stopObjs,
  Map<int, Map<int, List<IrKeyframe>>> byStop,
  double f,
) {
  final List<(double, int)> evaluated = <(double, int)>[];
  for (final int sObj in stopObjs) {
    final _RivObject so = abObjs[sObj];
    final Map<int, List<IrKeyframe>>? stTracks = byStop[sObj];
    final List<IrKeyframe>? posKfs = stTracks?[RivePropKey.stopPosition];
    final List<IrKeyframe>? colKfs = stTracks?[RivePropKey.stopColor];
    final double pos = (posKfs != null && posKfs.isNotEmpty)
        ? _evalScalarKfs(posKfs, f).clamp(0.0, 1.0)
        : so.flt(RivePropKey.stopPosition, 0.0).clamp(0.0, 1.0);
    final int argb = (colKfs != null && colKfs.isNotEmpty)
        ? _evalColorKfs(colKfs, f)
        : so.u32(RivePropKey.stopColor, 0xFFFFFFFF);
    evaluated.add((pos, argb));
  }
  evaluated.sort(((double, int) a, (double, int) b) => a.$1.compareTo(b.$1));
  final List<double> packed = <double>[];
  for (final (double pos, int argb) in evaluated) {
    packed
      ..add(pos)
      ..add(((argb >>> 16) & 0xFF) / 255.0)
      ..add(((argb >>> 8) & 0xFF) / 255.0)
      ..add((argb & 0xFF) / 255.0)
      ..add(((argb >>> 24) & 0xFF) / 255.0);
  }
  return packed;
}

void _flushParamPolyMorphTracks(_AnimParseCtx ctx, IrAnimation anim) {
  for (final MapEntry<int, Map<int, List<IrKeyframe>>> entry
      in ctx.pendingParamPolyTracks.entries) {
    final (int, Affine2D, List<bool>?)? binding =
        ctx.ab.paramPolyAnimByPathObj[entry.key];
    if (binding == null) continue;
    _emitParamPolyMorphTrack(ctx, anim, entry.key, binding, entry.value);
  }
  ctx.pendingParamPolyTracks.clear();
}

void _emitParamPolyMorphTrack(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int pathObj,
  (int, Affine2D, List<bool>?) binding,
  Map<int, List<IrKeyframe>> pTracks,
) {
  final Set<double> rawFrames = <double>{
    for (final List<IrKeyframe> kfs in pTracks.values)
      for (final IrKeyframe k in kfs) k.frame,
  };
  if (rawFrames.isEmpty) return;
  final List<double> bakedFrames = _subdivideSortedFrames(
    rawFrames.toList()..sort(),
    minSpan: 4.0,
    stepDivisor: 4.0,
    minSteps: 1,
    maxSteps: 8,
  );
  final _RivObject po = ctx.ab.abObjs[pathObj];
  final List<IrKeyframe> morphKfs = <IrKeyframe>[];
  for (final double f in bakedFrames) {
    final List<_RiveVertex> verts = _buildParamPolyVertsAtFrame(po, pTracks, f);
    if (verts.isEmpty) continue;
    final (_, List<double> coords) = _buildUniformCubicVerticesPath(
      verts,
      true,
      filletMask: binding.$3,
    );
    if (!binding.$2.isIdentity) binding.$2.applyToCoordinates(coords);
    morphKfs.add(
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.floatList,
        interpolation: InterpolationMode.linear,
        floatListValue: coords,
      ),
    );
  }
  if (morphKfs.isNotEmpty) {
    anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.geometry,
        compositionIndex: ctx.ab.compIdx,
        targetId: binding.$1,
        property: AnimatedProperty.pathVertices,
        valueType: KeyframeValueType.floatList,
        keyframes: morphKfs,
      ),
    );
  }
}

double _evalPropOrDefault(
  Map<int, List<IrKeyframe>> pTracks,
  int key,
  double f,
  double def,
) {
  final List<IrKeyframe>? kfs = pTracks[key];
  return (kfs != null && kfs.isNotEmpty) ? _evalScalarKfs(kfs, f) : def;
}

List<_RiveVertex> _buildParamPolyVertsAtFrame(
  _RivObject po,
  Map<int, List<IrKeyframe>> pTracks,
  double f,
) {
  final double pw = _evalPropOrDefault(
    pTracks,
    RivePropKey.paramWidth,
    f,
    _evalPropOrDefault(
      pTracks,
      RivePropKey.width,
      f,
      po.flt(RivePropKey.paramWidth, po.flt(RivePropKey.width, 0.0)),
    ),
  );
  final double ph = _evalPropOrDefault(
    pTracks,
    RivePropKey.paramHeight,
    f,
    _evalPropOrDefault(
      pTracks,
      RivePropKey.height,
      f,
      po.flt(RivePropKey.paramHeight, po.flt(RivePropKey.height, 0.0)),
    ),
  );
  final double cr = _evalPropOrDefault(
    pTracks,
    RivePropKey.polygonCornerRadius,
    f,
    po.flt(RivePropKey.polygonCornerRadius, 0.0),
  );
  final double origX = po.flt(RivePropKey.paramOriginX, 0.5);
  final double origY = po.flt(RivePropKey.paramOriginY, 0.5);
  if (po.typeKey == RiveTypeKey.triangle) {
    final double ox = -origX * pw;
    final double oy = -origY * ph;
    return <_RiveVertex>[
      _RiveVertex.straight(ox + pw / 2.0, oy, 0.0),
      _RiveVertex.straight(ox + pw, oy + ph, 0.0),
      _RiveVertex.straight(ox, oy + ph, 0.0),
    ];
  }
  final double hw = pw / 2.0;
  final double hh = ph / 2.0;
  final double ox = -origX * pw + hw;
  final double oy = -origY * ph + hh;
  final int pts = po.u32(RivePropKey.polygonPoints, 5).clamp(3, 64);
  if (po.typeKey == RiveTypeKey.polygon) {
    return _buildRegularPolyRing(pts, ox, oy, hw, hh, cr);
  }
  if (po.typeKey == RiveTypeKey.star) {
    final double innerRatio = _evalPropOrDefault(
      pTracks,
      RivePropKey.starInnerRadius,
      f,
      po.flt(RivePropKey.starInnerRadius, 0.5),
    );
    return _buildStarPolyRing(pts, ox, oy, hw, hh, innerRatio, cr);
  }
  return const <_RiveVertex>[];
}

List<_RiveVertex> _buildRegularPolyRing(
  int pts,
  double ox,
  double oy,
  double hw,
  double hh,
  double cr,
) {
  final List<_RiveVertex> verts = <_RiveVertex>[];
  double angle = -math.pi / 2.0;
  final double inc = 2.0 * math.pi / pts;
  for (int k = 0; k < pts; k++) {
    verts.add(
      _RiveVertex.straight(
        ox + math.cos(angle) * hw,
        oy + math.sin(angle) * hh,
        cr,
      ),
    );
    angle += inc;
  }
  return verts;
}

List<_RiveVertex> _buildStarPolyRing(
  int pts,
  double ox,
  double oy,
  double hw,
  double hh,
  double innerRatio,
  double cr,
) {
  final List<_RiveVertex> verts = <_RiveVertex>[];
  final double ihw = hw * innerRatio;
  final double ihh = hh * innerRatio;
  double angle = -math.pi / 2.0;
  final double inc = math.pi / pts;
  for (int k = 0; k < pts; k++) {
    verts.add(
      _RiveVertex.straight(
        ox + math.cos(angle) * hw,
        oy + math.sin(angle) * hh,
        cr,
      ),
    );
    angle += inc;
    verts.add(
      _RiveVertex.straight(
        ox + math.cos(angle) * ihw,
        oy + math.sin(angle) * ihh,
        cr,
      ),
    );
    angle += inc;
  }
  return verts;
}

void _flushVertexMorphTracks(_AnimParseCtx ctx, IrAnimation anim) {
  for (final MapEntry<int, Map<int, Map<int, List<IrKeyframe>>>> entry
      in ctx.pendingVertexTracks.entries) {
    final _VertexAnimBinding? binding = ctx.ab.vertexAnimByPathObj[entry.key];
    if (binding == null) continue;
    _emitVertexMorphTrack(ctx, anim, entry.key, binding, entry.value);
  }
}

void _emitVertexMorphTrack(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int pathObj,
  _VertexAnimBinding binding,
  Map<int, Map<int, List<IrKeyframe>>> vTracks,
) {
  final List<double> sortedFrames = _collectNestedKeyframeTimes(vTracks);
  if (sortedFrames.isEmpty) return;
  final List<double> bakedFrames = _subdivideSortedFrames(
    sortedFrames,
    minSpan: 4.0,
    stepDivisor: 4.0,
    minSteps: 1,
    maxSteps: 8,
    skipSpan: (double f0) => _isNestedTrackSpanAllHold(vTracks, f0),
  );
  final bool isUvMesh = ctx.ab.abObjs[pathObj].typeKey == RiveTypeKey.mesh;
  final List<IrKeyframe> morphKfs = <IrKeyframe>[
    for (final double f in bakedFrames)
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.floatList,
        interpolation: _isNestedTrackSpanAllHold(vTracks, f)
            ? InterpolationMode.hold
            : InterpolationMode.linear,
        floatListValue: _sampleMorphVertsAtFrame(
          ctx.ab.abObjs,
          binding,
          vTracks,
          f,
          isUvMesh: isUvMesh,
        ),
      ),
  ];
  if (morphKfs.isNotEmpty) {
    anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.geometry,
        compositionIndex: ctx.ab.compIdx,
        targetId: binding.geometryId,
        property: AnimatedProperty.pathVertices,
        valueType: KeyframeValueType.floatList,
        keyframes: morphKfs,
      ),
    );
  }
}

List<double> _sampleMorphVertsAtFrame(
  List<_RivObject> abObjs,
  _VertexAnimBinding binding,
  Map<int, Map<int, List<IrKeyframe>>> vTracks,
  double f, {
  required bool isUvMesh,
}) {
  if (isUvMesh) {
    final List<double> coords = <double>[];
    for (final int vObjIdx in binding.vertexObjIdxs) {
      final _RiveVertex v =
          _vertexFromObjAtFrame(abObjs[vObjIdx], vTracks[vObjIdx], f);
      coords
        ..add(v.x)
        ..add(v.y);
    }
    return coords;
  }
  final List<_RiveVertex> frameVerts = <_RiveVertex>[
    for (final int vObjIdx in binding.vertexObjIdxs)
      _vertexFromObjAtFrame(abObjs[vObjIdx], vTracks[vObjIdx], f),
  ];
  final (_, List<double> coords) = _buildUniformCubicVerticesPath(
    frameVerts,
    binding.closed,
    filletMask: binding.filletMask,
  );
  if (!binding.transform.isIdentity) {
    binding.transform.applyToCoordinates(coords);
  }
  return coords;
}

void _flushNestedSimpleSpeedRemaps(_AnimParseCtx ctx, IrAnimation anim) {
  if (anim.fps <= 0) return;
  for (final MapEntry<int, double> e
      in ctx.ab.nestedSimpleSpeedByPrecompNode.entries) {
    final bool hasExplicitRemap = anim.tracks.any(
      (IrTrack t) =>
          t.targetKind == TrackTargetKind.node &&
          t.compositionIndex == ctx.ab.compIdx &&
          t.targetId == e.key &&
          t.property == AnimatedProperty.timeRemap,
    );
    if (hasExplicitRemap) continue;
    anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: ctx.ab.compIdx,
        targetId: e.key,
        property: AnimatedProperty.timeRemap,
        valueType: KeyframeValueType.scalar,
        keyframes: <IrKeyframe>[
          IrKeyframe(
            frame: anim.inPoint,
            valueType: KeyframeValueType.scalar,
            interpolation: InterpolationMode.linear,
            scalarValue: (anim.inPoint * e.value) / anim.fps,
          ),
          IrKeyframe(
            frame: anim.outPoint,
            valueType: KeyframeValueType.scalar,
            interpolation: InterpolationMode.linear,
            scalarValue: (anim.outPoint * e.value) / anim.fps,
          ),
        ],
      ),
    );
  }
}

void _flushDashArrayTracks(_AnimParseCtx ctx, IrAnimation anim) {
  for (final MapEntry<int, Map<int, List<IrKeyframe>>> de
      in ctx.pendingDashLengthTracks.entries) {
    final int effObj = de.key;
    final int strokeObj = ctx.ab.abObjs[effObj].u32(RivePropKey.parentId, -1);
    final int? pid = ctx.ab.paintIdByObjIdx[strokeObj];
    final List<int> dashObjs =
        ctx.ab.idx.dashesByEffectObj[effObj] ?? const <int>[];
    if (pid == null || dashObjs.isEmpty) continue;
    _emitDashArrayTrack(ctx, anim, effObj, pid, dashObjs, de.value);
  }
  ctx.pendingDashLengthTracks.clear();
}

void _emitDashArrayTrack(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int effObj,
  int pid,
  List<int> dashObjs,
  Map<int, List<IrKeyframe>> byDashObj,
) {
  final double pathLen = ctx.ab.dashPathLenByEffectObj[effObj] ?? 0.0;
  final List<double> sortedF = <double>{
    for (final List<IrKeyframe> kfs in byDashObj.values)
      for (final IrKeyframe kf in kfs) kf.frame,
  }.toList()
    ..sort();
  if (sortedF.isEmpty) return;

  final List<IrKeyframe> dashKfs = <IrKeyframe>[
    for (final double f in sortedF)
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.floatList,
        interpolation: InterpolationMode.linear,
        floatListValue: _evalDashLengthsAtFrame(
          ctx.ab.abObjs,
          dashObjs,
          byDashObj,
          f,
          pathLen,
        ),
      ),
  ];
  anim.tracks.add(
    IrTrack(
      targetKind: TrackTargetKind.paint,
      compositionIndex: ctx.ab.compIdx,
      targetId: pid,
      property: AnimatedProperty.dashArray,
      valueType: KeyframeValueType.floatList,
      keyframes: dashKfs,
    ),
  );
}

List<double> _evalDashLengthsAtFrame(
  List<_RivObject> abObjs,
  List<int> dashObjs,
  Map<int, List<IrKeyframe>> byDashObj,
  double f,
  double pathLen,
) {
  final List<double> vals = <double>[];
  for (final int dObj in dashObjs) {
    final List<IrKeyframe>? kfs = byDashObj[dObj];
    final double rawLen =
        kfs != null ? _evalScalarKfs(kfs, f) : abObjs[dObj].flt(692, 0.0);
    final bool isPct =
        abObjs[dObj].u32(RivePropKey.dashLengthIsPercentage, 0) != 0;
    final double len = (isPct && pathLen > 1e-4) ? rawLen * pathLen : rawLen;
    vals.add(math.max(0.001, len));
  }
  if (vals.length == 1) vals.add(vals.first);
  return vals;
}

typedef _LayoutBakeControl = ({
  Set<double> rawFrames,
  Set<int> visControlled,
  Set<int> posXControlled,
  Set<int> posYControlled,
});

void _flushAnimatedLayoutTracks(_AnimParseCtx ctx, IrAnimation anim) {
  if (ctx.pendingLayoutTracks.isEmpty) return;
  final _LayoutBakeControl ctrl =
      _collectLayoutDirectAndControlTracks(ctx, anim);
  final List<double> sampleFrames = _subdivideSortedFrames(
    ctrl.rawFrames.toList()..sort(),
    minSpan: 1.5,
    stepDivisor: 3.0,
    minSteps: 2,
    maxSteps: 10,
    skipSpan: (double f0) =>
        !_anyLayoutTrackNonHoldAt(ctx.pendingLayoutTracks, f0),
  );
  final sampled = _sampleAnimatedFlexBoxes(ctx, sampleFrames);
  final bool clipHasDiscreteLayout = ctx.pendingLayoutTracks.keys.any(
    ((int, int) k) =>
        k.$2 == RivePropKey.layoutDisplay ||
        k.$2 == RivePropKey.layoutWidthScaleType ||
        k.$2 == RivePropKey.layoutHeightScaleType,
  );
  for (final int objIdx in sampled.xKfs.keys) {
    _emitBakedLayoutTracksForObj(
      ctx,
      anim,
      objIdx,
      ctrl,
      sampled,
      clipHasDiscreteLayout: clipHasDiscreteLayout,
    );
  }
  ctx.pendingLayoutTracks.clear();
}

_LayoutBakeControl _collectLayoutDirectAndControlTracks(
  _AnimParseCtx ctx,
  IrAnimation anim,
) {
  final _LayoutBakeControl ctrl = (
    rawFrames: <double>{},
    visControlled: <int>{},
    posXControlled: <int>{},
    posYControlled: <int>{},
  );
  for (final MapEntry<(int, int), List<IrKeyframe>> e
      in ctx.pendingLayoutTracks.entries) {
    for (final IrKeyframe kf in e.value) {
      ctrl.rawFrames.add(kf.frame);
    }
    _recordDirectLayoutStyleOrSizeTrack(
        ctx, anim, e.key.$1, e.key.$2, e.value, ctrl);
  }
  return ctrl;
}

void _recordDirectLayoutStyleOrSizeTrack(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int objIdx,
  int propKey,
  List<IrKeyframe> kfs,
  _LayoutBakeControl ctrl,
) {
  final int tk = ctx.ab.abObjs[objIdx].typeKey;
  if (tk == RiveTypeKey.layoutComponentStyle) {
    _recordDirectLayoutStyleTrack(ctx, anim, objIdx, propKey, kfs, ctrl);
  } else if (tk == RiveTypeKey.layoutComponent) {
    _recordDirectLayoutSizeTrack(ctx, anim, objIdx, propKey, kfs);
  }
}

void _recordDirectLayoutStyleTrack(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int objIdx,
  int propKey,
  List<IrKeyframe> kfs,
  _LayoutBakeControl ctrl,
) {
  final int owner = ctx.ab.abObjs[objIdx].u32(RivePropKey.parentId, 0);
  if (owner <= 0 || owner >= ctx.ab.sceneEnd) return;
  _markLayoutOwnerAxisControl(owner, propKey, ctrl);
  if (propKey == RivePropKey.layoutCornerRadiusTL) {
    final int? rectGid = ctx.ab.layoutRectGeomIdByObjIdx[owner];
    if (rectGid != null) {
      anim.tracks.add(
        IrTrack(
          targetKind: TrackTargetKind.geometry,
          compositionIndex: ctx.ab.compIdx,
          targetId: rectGid,
          property: AnimatedProperty.cornerRadius,
          valueType: KeyframeValueType.scalar,
          keyframes: List<IrKeyframe>.of(kfs),
        ),
      );
    }
  }
  final int? lfIdx = ctx.liveFlexIndexByObjIdx[owner];
  if (lfIdx != null && (propKey == 498 || propKey == 499)) {
    anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.liveFlex,
        compositionIndex: ctx.ab.compIdx,
        targetId: lfIdx,
        property: propKey == 498
            ? AnimatedProperty.flexGapX
            : AnimatedProperty.flexGapY,
        valueType: KeyframeValueType.scalar,
        keyframes: List<IrKeyframe>.of(kfs),
      ),
    );
  }
}

void _markLayoutOwnerAxisControl(
  int owner,
  int propKey,
  _LayoutBakeControl ctrl,
) {
  switch (propKey) {
    case RivePropKey.layoutDisplay:
    case RivePropKey.layoutHeightScaleType:
    case RivePropKey.layoutWidthScaleType:
      ctrl.visControlled.add(owner);
    case RivePropKey.layoutPosLeft:
    case RivePropKey.layoutPosRight:
      ctrl.posXControlled.add(owner);
    case RivePropKey.layoutPosTop:
    case RivePropKey.layoutPosBottom:
      ctrl.posYControlled.add(owner);
  }
}

void _recordDirectLayoutSizeTrack(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int objIdx,
  int propKey,
  List<IrKeyframe> kfs,
) {
  final int? lfIdx = ctx.liveFlexIndexByObjIdx[objIdx];
  if (lfIdx == null) return;
  if (propKey != RivePropKey.width && propKey != RivePropKey.height) return;
  anim.tracks.add(
    IrTrack(
      targetKind: TrackTargetKind.liveFlex,
      compositionIndex: ctx.ab.compIdx,
      targetId: lfIdx,
      property: propKey == RivePropKey.width
          ? AnimatedProperty.sizeX
          : AnimatedProperty.sizeY,
      valueType: KeyframeValueType.scalar,
      keyframes: List<IrKeyframe>.of(kfs),
    ),
  );
}

bool _anyLayoutTrackNonHoldAt(
  Map<(int, int), List<IrKeyframe>> pendingLayoutTracks,
  double f0,
) {
  for (final List<IrKeyframe> kfs in pendingLayoutTracks.values) {
    for (int ki = 0; ki + 1 < kfs.length; ki++) {
      if (f0 >= kfs[ki].frame &&
          f0 < kfs[ki + 1].frame &&
          kfs[ki].interpolation != InterpolationMode.hold) {
        return true;
      }
    }
  }
  return false;
}

typedef _SampledFlexBoxes = ({
  Map<int, List<IrKeyframe>> xKfs,
  Map<int, List<IrKeyframe>> yKfs,
  Map<int, List<IrKeyframe>> wKfs,
  Map<int, List<IrKeyframe>> hKfs,
  Map<int, List<IrKeyframe>> visKfs,
});

_SampledFlexBoxes _sampleAnimatedFlexBoxes(
  _AnimParseCtx ctx,
  List<double> sampleFrames,
) {
  final _SampledFlexBoxes out = (
    xKfs: <int, List<IrKeyframe>>{},
    yKfs: <int, List<IrKeyframe>>{},
    wKfs: <int, List<IrKeyframe>>{},
    hKfs: <int, List<IrKeyframe>>{},
    visKfs: <int, List<IrKeyframe>>{},
  );
  final bool allLayoutDiscrete = ctx.pendingLayoutTracks.values.every(
    (List<IrKeyframe> kfs) =>
        kfs.isNotEmpty &&
        kfs.every(
          (IrKeyframe k) =>
              k.valueType == KeyframeValueType.intVal ||
              k.interpolation == InterpolationMode.hold,
        ),
  );
  final InterpolationMode layoutInterp =
      allLayoutDiscrete ? InterpolationMode.hold : InterpolationMode.linear;

  for (final double f in sampleFrames) {
    final Map<int, Map<int, Object>> ov =
        _evalLayoutOverridesAtFrame(ctx.pendingLayoutTracks, f);
    final Map<int, ({double x, double y, double w, double h, bool visible})>
        frameLayout = const RiveFrontend()._resolveRiveFlexLayout(
      abObjs: ctx.ab.abObjs,
      sceneEnd: ctx.ab.sceneEnd,
      childrenOf: ctx.ab.idx.childrenOf,
      artboardWidth: ctx.ab.w,
      artboardHeight: ctx.ab.h,
      artboardSizes: ctx.ab.artboardSizes,
      doc: ctx.ab.doc,
      fontMetricsByRiveAssetId: ctx.fontMetricsByRiveAssetId,
      baseProps: ctx.origLayoutProps,
      propOverrides: ov,
      writeBack: false,
    );
    _appendSampledFlexFrame(out, frameLayout, f, layoutInterp);
  }
  return out;
}

Map<int, Map<int, Object>> _evalLayoutOverridesAtFrame(
  Map<(int, int), List<IrKeyframe>> pendingLayoutTracks,
  double f,
) {
  final Map<int, Map<int, Object>> ov = <int, Map<int, Object>>{};
  for (final MapEntry<(int, int), List<IrKeyframe>> e
      in pendingLayoutTracks.entries) {
    final List<IrKeyframe> kfs = e.value;
    if (kfs.isEmpty) continue;
    final Map<int, Object> objOv =
        ov.putIfAbsent(e.key.$1, () => <int, Object>{});
    final int propKey = e.key.$2;
    if (propKey == RivePropKey.textRunText) {
      objOv[propKey] = _evalHoldKeyframeAt(kfs, f).stringValue ?? '';
    } else if (kfs.first.valueType == KeyframeValueType.intVal) {
      objOv[propKey] = _evalHoldKeyframeAt(kfs, f).intValue;
    } else {
      objOv[propKey] = _evalScalarKfs(kfs, f);
    }
  }
  return ov;
}

IrKeyframe _evalHoldKeyframeAt(List<IrKeyframe> kfs, double f) {
  IrKeyframe chosen = kfs.first;
  for (final IrKeyframe kf in kfs) {
    if (kf.frame <= f + 1e-4) {
      chosen = kf;
    } else {
      break;
    }
  }
  return chosen;
}

void _appendSampledFlexFrame(
  _SampledFlexBoxes out,
  Map<int, ({double x, double y, double w, double h, bool visible})>
      frameLayout,
  double f,
  InterpolationMode layoutInterp,
) {
  for (final MapEntry<int,
          ({double x, double y, double w, double h, bool visible})> fe
      in frameLayout.entries) {
    final int objIdx = fe.key;
    final box = fe.value;
    out.xKfs.putIfAbsent(objIdx, () => <IrKeyframe>[]).add(
          IrKeyframe(
            frame: f,
            valueType: KeyframeValueType.scalar,
            interpolation: layoutInterp,
            scalarValue: box.x,
          ),
        );
    out.yKfs.putIfAbsent(objIdx, () => <IrKeyframe>[]).add(
          IrKeyframe(
            frame: f,
            valueType: KeyframeValueType.scalar,
            interpolation: layoutInterp,
            scalarValue: box.y,
          ),
        );
    out.wKfs.putIfAbsent(objIdx, () => <IrKeyframe>[]).add(
          IrKeyframe(
            frame: f,
            valueType: KeyframeValueType.scalar,
            interpolation: layoutInterp,
            scalarValue: box.w,
          ),
        );
    out.hKfs.putIfAbsent(objIdx, () => <IrKeyframe>[]).add(
          IrKeyframe(
            frame: f,
            valueType: KeyframeValueType.scalar,
            interpolation: layoutInterp,
            scalarValue: box.h,
          ),
        );
    out.visKfs.putIfAbsent(objIdx, () => <IrKeyframe>[]).add(
          IrKeyframe(
            frame: f,
            valueType: KeyframeValueType.boolVal,
            interpolation: InterpolationMode.hold,
            boolValue: box.visible,
          ),
        );
  }
}

List<IrKeyframe> _finalizeLayoutScalarKfs(
  List<IrKeyframe> src, {
  required bool clipHasDiscreteLayout,
  double offset = 0.0,
}) {
  if (src.isEmpty) return const <IrKeyframe>[];
  final double firstVal = src.first.scalarValue;
  final bool isConst =
      src.every((IrKeyframe k) => (k.scalarValue - firstVal).abs() <= 1e-3);
  if (clipHasDiscreteLayout && isConst) {
    return <IrKeyframe>[
      IrKeyframe(
        frame: src.first.frame,
        valueType: KeyframeValueType.scalar,
        interpolation: InterpolationMode.hold,
        scalarValue: firstVal - offset,
      ),
    ];
  }
  if (offset == 0.0) return List<IrKeyframe>.of(src);
  return <IrKeyframe>[
    for (final IrKeyframe k in src)
      IrKeyframe(
        frame: k.frame,
        valueType: KeyframeValueType.scalar,
        interpolation: k.interpolation,
        scalarValue: k.scalarValue - offset,
      ),
  ];
}

void _emitBakedLayoutTracksForObj(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int objIdx,
  _LayoutBakeControl ctrl,
  _SampledFlexBoxes sampled, {
  required bool clipHasDiscreteLayout,
}) {
  final List<int>? nids = ctx.ab.nodeIdsByObjIdx[objIdx];
  if (nids == null || nids.isEmpty) return;
  final rest = ctx.restFlexLayout[objIdx];
  final double restX = rest?.x ?? 0.0;
  final double restY = rest?.y ?? 0.0;
  final bool restVis = rest?.visible ?? true;
  if (!restVis && !ctrl.visControlled.contains(objIdx)) return;

  final List<IrKeyframe> xKfs = sampled.xKfs[objIdx]!;
  final List<IrKeyframe> yKfs = sampled.yKfs[objIdx]!;
  final List<IrKeyframe> vKfs = sampled.visKfs[objIdx]!;
  final bool vChanged = ctrl.visControlled.contains(objIdx) ||
      vKfs.any((IrKeyframe k) => k.boolValue != restVis);

  if (ctx.liveFlexIndexByObjIdx.containsKey(objIdx)) {
    if (vChanged && ctrl.visControlled.contains(objIdx)) {
      _emitNodeVisibleTrackForNids(anim, ctx.ab.compIdx, nids, vKfs);
    }
    return;
  }

  _emitBakedLayoutRectSizeTracks(
    ctx,
    anim,
    objIdx,
    ctrl,
    wKfs: sampled.wKfs[objIdx]!,
    hKfs: sampled.hKfs[objIdx]!,
    restW: rest?.w ?? 0.0,
    restH: rest?.h ?? 0.0,
    clipHasDiscreteLayout: clipHasDiscreteLayout,
  );
  final bool xChanged =
      _layoutAxisChanged(ctrl.posXControlled, objIdx, xKfs, restX);
  final bool yChanged =
      _layoutAxisChanged(ctrl.posYControlled, objIdx, yKfs, restY);
  if (xChanged) {
    ctx.pendingObjTracks[(objIdx, AnimatedProperty.positionX)] =
        List<IrKeyframe>.of(xKfs);
  }
  if (yChanged) {
    ctx.pendingObjTracks[(objIdx, AnimatedProperty.positionY)] =
        List<IrKeyframe>.of(yKfs);
  }

  final bool useAdditiveFlex = ctx.hasMultiLayerSm &&
      !ctx.ab.keyed.keyedTransformObjIds.contains(objIdx);
  _emitBakedLayoutNodeTracks(
    anim,
    compIdx: ctx.ab.compIdx,
    nids: nids,
    xKfs: xChanged ? xKfs : null,
    yKfs: yChanged ? yKfs : null,
    vKfs: vChanged ? vKfs : null,
    restX: restX,
    restY: restY,
    useAdditiveFlex: useAdditiveFlex,
    clipHasDiscreteLayout: clipHasDiscreteLayout,
  );
}

bool _layoutAxisChanged(
  Set<int> controlled,
  int objIdx,
  List<IrKeyframe> kfs,
  double restVal,
) =>
    controlled.contains(objIdx) ||
    kfs.any((IrKeyframe k) => (k.scalarValue - restVal).abs() > 1e-3);

void _emitBakedLayoutNodeTracks(
  IrAnimation anim, {
  required int compIdx,
  required List<int> nids,
  required List<IrKeyframe>? xKfs,
  required List<IrKeyframe>? yKfs,
  required List<IrKeyframe>? vKfs,
  required double restX,
  required double restY,
  required bool useAdditiveFlex,
  required bool clipHasDiscreteLayout,
}) {
  final AnimatedProperty xProp = useAdditiveFlex
      ? AnimatedProperty.flexOffsetX
      : AnimatedProperty.positionX;
  final AnimatedProperty yProp = useAdditiveFlex
      ? AnimatedProperty.flexOffsetY
      : AnimatedProperty.positionY;
  final double xOff = useAdditiveFlex ? restX : 0.0;
  final double yOff = useAdditiveFlex ? restY : 0.0;
  for (final int nid in nids) {
    if (xKfs != null) {
      _addBakedLayoutScalarTrack(
        anim,
        compIdx,
        nid,
        xProp,
        xKfs,
        clipHasDiscreteLayout: clipHasDiscreteLayout,
        offset: xOff,
      );
    }
    if (yKfs != null) {
      _addBakedLayoutScalarTrack(
        anim,
        compIdx,
        nid,
        yProp,
        yKfs,
        clipHasDiscreteLayout: clipHasDiscreteLayout,
        offset: yOff,
      );
    }
    if (vKfs != null) {
      _emitNodeVisibleTrackForNids(anim, compIdx, <int>[nid], vKfs);
    }
  }
}

void _addBakedLayoutScalarTrack(
  IrAnimation anim,
  int compIdx,
  int nid,
  AnimatedProperty prop,
  List<IrKeyframe> kfs, {
  required bool clipHasDiscreteLayout,
  required double offset,
}) {
  anim.tracks.add(
    IrTrack(
      targetKind: TrackTargetKind.node,
      compositionIndex: compIdx,
      targetId: nid,
      property: prop,
      valueType: KeyframeValueType.scalar,
      keyframes: _finalizeLayoutScalarKfs(
        kfs,
        clipHasDiscreteLayout: clipHasDiscreteLayout,
        offset: offset,
      ),
    ),
  );
}

void _emitNodeVisibleTrackForNids(
  IrAnimation anim,
  int compIdx,
  List<int> nids,
  List<IrKeyframe> vKfs,
) {
  for (final int nid in nids) {
    anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: compIdx,
        targetId: nid,
        property: AnimatedProperty.visible,
        valueType: KeyframeValueType.boolVal,
        keyframes: List<IrKeyframe>.of(vKfs),
      ),
    );
  }
}

void _emitBakedLayoutRectSizeTracks(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int objIdx,
  _LayoutBakeControl ctrl, {
  required List<IrKeyframe> wKfs,
  required List<IrKeyframe> hKfs,
  required double restW,
  required double restH,
  required bool clipHasDiscreteLayout,
}) {
  final int? rectGid = ctx.ab.layoutRectGeomIdByObjIdx[objIdx];
  final bool skipMultiLayerDisplaySize = ctx.hasMultiLayerSm &&
      ctx.artboardDisplayControlledOwners.contains(objIdx) &&
      !ctrl.visControlled.contains(objIdx);
  if (rectGid == null || skipMultiLayerDisplaySize) return;
  final List<double>? rectParams = rectGid < ctx.ab.doc.geometries.length
      ? ctx.ab.doc.geometries[rectGid].params
      : null;
  final double initRectW =
      (rectParams != null && rectParams.length >= 4) ? rectParams[2] : restW;
  final double initRectH =
      (rectParams != null && rectParams.length >= 4) ? rectParams[3] : restH;
  _maybeAddRectSizeTrack(
    anim,
    ctx.ab.compIdx,
    rectGid,
    AnimatedProperty.sizeX,
    wKfs,
    restW,
    initRectW,
    clipHasDiscreteLayout: clipHasDiscreteLayout,
  );
  _maybeAddRectSizeTrack(
    anim,
    ctx.ab.compIdx,
    rectGid,
    AnimatedProperty.sizeY,
    hKfs,
    restH,
    initRectH,
    clipHasDiscreteLayout: clipHasDiscreteLayout,
  );
}

void _maybeAddRectSizeTrack(
  IrAnimation anim,
  int compIdx,
  int rectGid,
  AnimatedProperty prop,
  List<IrKeyframe> kfs,
  double restVal,
  double initRectVal, {
  required bool clipHasDiscreteLayout,
}) {
  if (!kfs.any(
    (IrKeyframe k) =>
        (k.scalarValue - restVal).abs() > 0.5 ||
        (k.scalarValue - initRectVal).abs() > 0.5,
  )) {
    return;
  }
  anim.tracks.add(
    IrTrack(
      targetKind: TrackTargetKind.geometry,
      compositionIndex: compIdx,
      targetId: rectGid,
      property: prop,
      valueType: KeyframeValueType.scalar,
      keyframes: _finalizeLayoutScalarKfs(
        kfs,
        clipHasDiscreteLayout: clipHasDiscreteLayout,
      ),
    ),
  );
}

void _bakeNonSkeletalClipSpaceInverseTracks(
  _AnimParseCtx ctx,
  IrAnimation anim,
) {
  for (final (int adjNodeId, int _, int _, List<int> chain)
      in ctx.ab.clipSpaceNodes) {
    if (!chain.any(ctx.ab.keyed.keyedObjIds.contains)) continue;
    _bakeSingleClipSpaceInverseTrack(ctx, anim, adjNodeId, chain);
  }
}

void _bakeSingleClipSpaceInverseTrack(
  _AnimParseCtx ctx,
  IrAnimation anim,
  int adjNodeId,
  List<int> chain,
) {
  final Map<int, List<IrTrack>> tracksByChainObj = <int, List<IrTrack>>{};
  final Set<double> sampleSet = <double>{};
  for (final int objIdx in chain) {
    final List<int> nids = ctx.ab.nodeIdsByObjIdx[objIdx] ?? const <int>[];
    if (nids.isEmpty) continue;
    final List<IrTrack> objTracks = _collectNodeTransformTracks(
        anim, ctx.ab.compIdx, nids.first, sampleSet);
    if (objTracks.isNotEmpty) tracksByChainObj[objIdx] = objTracks;
  }
  if (tracksByChainObj.isEmpty || sampleSet.isEmpty) return;

  final List<double> frames = _subdivideSortedFrames(
    sampleSet.toList()..sort(),
    minSpan: 1.5,
    stepDivisor: 3.0,
    minSteps: 2,
    maxSteps: 10,
  );
  final List<IrKeyframe> invKfs = <IrKeyframe>[
    for (final double f in frames)
      _buildClipChainInverseKeyframe(ctx.ab.abObjs, chain, tracksByChainObj, f),
  ];
  if (invKfs.isNotEmpty) {
    anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: ctx.ab.compIdx,
        targetId: adjNodeId,
        property: AnimatedProperty.affineMatrix,
        valueType: KeyframeValueType.floatList,
        keyframes: invKfs,
      ),
    );
  }
}

List<IrTrack> _collectNodeTransformTracks(
  IrAnimation anim,
  int compIdx,
  int primaryNid,
  Set<double> sampleSet,
) {
  final List<IrTrack> out = <IrTrack>[];
  for (final IrTrack t in anim.tracks) {
    if (t.targetKind != TrackTargetKind.node ||
        t.compositionIndex != compIdx ||
        t.targetId != primaryNid ||
        !_isTransformTrackProp(t.property)) {
      continue;
    }
    out.add(t);
    for (final IrKeyframe kf in t.keyframes) {
      sampleSet.add(kf.frame);
    }
  }
  return out;
}

bool _isTransformTrackProp(AnimatedProperty prop) => switch (prop) {
      AnimatedProperty.positionX ||
      AnimatedProperty.positionY ||
      AnimatedProperty.scaleX ||
      AnimatedProperty.scaleY ||
      AnimatedProperty.rotation ||
      AnimatedProperty.affineMatrix =>
        true,
      _ => false,
    };

IrKeyframe _buildClipChainInverseKeyframe(
  List<_RivObject> abObjs,
  List<int> chain,
  Map<int, List<IrTrack>> tracksByChainObj,
  double f,
) {
  Affine2D relLcaToParent = Affine2D.identity;
  for (int k = chain.length - 1; k >= 0; k--) {
    final int objIdx = chain[k];
    final Affine2D localM = _evalLocalAffineFromTracks(
      abObjs,
      objIdx,
      tracksByChainObj[objIdx] ?? const <IrTrack>[],
      f,
    );
    relLcaToParent = relLcaToParent.multiply(localM);
  }
  final Affine2D invM = relLcaToParent.invert() ?? Affine2D.identity;
  return IrKeyframe(
    frame: f,
    valueType: KeyframeValueType.floatList,
    interpolation: InterpolationMode.linear,
    floatListValue: <double>[
      invM.a,
      invM.b,
      invM.c,
      invM.d,
      invM.tx,
      invM.ty,
    ],
  );
}

Affine2D _evalLocalAffineFromTracks(
  List<_RivObject> abObjs,
  int objIdx,
  List<IrTrack> tracks,
  double f,
) {
  final IrTransform baseT = _extractBoneOrNodeTransform(objIdx, abObjs);
  double px = baseT.posX;
  double py = baseT.posY;
  double sx = baseT.scaleX;
  double sy = baseT.scaleY;
  double rot = baseT.rotation;
  Affine2D? overrideAffine;
  for (final IrTrack t in tracks) {
    switch (t.property) {
      case AnimatedProperty.positionX:
        px = _evalScalarKfs(t.keyframes, f);
      case AnimatedProperty.positionY:
        py = _evalScalarKfs(t.keyframes, f);
      case AnimatedProperty.scaleX:
        sx = _evalScalarKfs(t.keyframes, f);
      case AnimatedProperty.scaleY:
        sy = _evalScalarKfs(t.keyframes, f);
      case AnimatedProperty.rotation:
        rot = _evalScalarKfs(t.keyframes, f);
      case AnimatedProperty.affineMatrix:
        final List<double>? m =
            t.keyframes.isNotEmpty ? t.keyframes.first.floatListValue : null;
        if (m != null && m.length == 6) {
          overrideAffine = Affine2D(m[0], m[1], m[2], m[3], m[4], m[5]);
        }
      default:
        break;
    }
  }
  return overrideAffine ??
      Affine2D.fromTransform(
        IrTransform(
          posX: px,
          posY: py,
          scaleX: sx,
          scaleY: sy,
          rotation: rot,
          skew: baseT.skew,
        ),
      );
}
