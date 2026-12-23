// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'rive_frontend.dart';

/// Builds a deformable UV triangle mesh geometry (`GeometryKind.uvMesh`) from
/// a Rive `Mesh` (`109`) object and its `MeshVertex`/`ContourMeshVertex` children.
int? _buildUvMeshGeometry({
  required int meshObjIdx,
  required List<_RivObject> abObjs,
  required Map<int, List<int>> meshVertsByMeshObj,
  required IrDocument doc,
  required Map<int, _VertexAnimBinding> vertexAnimByPathObj,
}) {
  final List<int> vObjs = meshVertsByMeshObj[meshObjIdx] ?? const <int>[];
  if (vObjs.isEmpty) return null;
  final Object? rawIdxBytes =
      abObjs[meshObjIdx].props[RivePropKey.meshTriangleIndices];
  if (rawIdxBytes is! Uint8List || rawIdxBytes.isEmpty) return null;
  final _RivReader idxReader = _RivReader(rawIdxBytes);
  final List<int> triIndices = <int>[];
  while (idxReader.hasMore) {
    triIndices.add(idxReader.readVarUint());
  }
  if (triIndices.length < 3 || triIndices.length % 3 != 0) return null;
  for (final int idx in triIndices) {
    if (idx < 0 || idx >= vObjs.length) return null;
  }

  final List<double> coords = <double>[];
  final List<double> uvs = <double>[];
  for (final int vObjIdx in vObjs) {
    final _RivObject vo = abObjs[vObjIdx];
    coords
      ..add(vo.flt(RivePropKey.vertexX, 0.0))
      ..add(vo.flt(RivePropKey.vertexY, 0.0));
    uvs
      ..add(vo.flt(RivePropKey.meshVertexU, 0.0))
      ..add(vo.flt(RivePropKey.meshVertexV, 0.0));
  }

  final int gid = doc.geometries.length;
  doc.geometries.add(
    IrGeometry(
      kind: GeometryKind.uvMesh,
      coordinates: coords,
      params: uvs,
      indices: triIndices,
    ),
  );
  vertexAnimByPathObj[meshObjIdx] = _VertexAnimBinding(
    geometryId: gid,
    vertexObjIdxs: vObjs,
    closed: false,
    transform: Affine2D.identity,
  );
  return gid;
}

bool _isRiveDrawableType(int tk) => switch (tk) {
      RiveTypeKey.shape ||
      RiveTypeKey.image ||
      RiveTypeKey.text ||
      RiveTypeKey.nestedArtboard ||
      RiveTypeKey.nestedArtboardLeaf ||
      RiveTypeKey.nestedArtboardLayout ||
      RiveTypeKey.artboardList =>
        true,
      _ => false,
    };

bool _isRiveDrawableContainerType(int tk) =>
    _isRiveDrawableType(tk) ||
    switch (tk) {
      RiveTypeKey.node ||
      RiveTypeKey.bone ||
      RiveTypeKey.rootBone ||
      RiveTypeKey.solo ||
      RiveTypeKey.nSlicer ||
      RiveTypeKey.layoutComponent ||
      RiveTypeKey.scriptedNode =>
        true,
      _ => false,
    };

int? _resolveDrawRuleTarget(
  int? ruleObjIdx,
  List<_RivObject> abObjs,
  int sceneEnd,
  Map<int, int>? ruleTargetOverrides,
) {
  if (ruleObjIdx == null) return null;
  final int targetId =
      ruleTargetOverrides != null && ruleTargetOverrides.containsKey(ruleObjIdx)
          ? ruleTargetOverrides[ruleObjIdx]!
          : abObjs[ruleObjIdx].u32(RivePropKey.drawRulesTargetId, -1);
  if (targetId >= 0 &&
      targetId < sceneEnd &&
      abObjs[targetId].typeKey == RiveTypeKey.drawTarget) {
    return targetId;
  }
  return null;
}

enum _DrawTargetSpliceAction { inserted, skippedEmpty, deferred }

_DrawTargetSpliceAction _trySpliceDrawTarget(
  int tgt,
  List<int> ordered,
  Map<int, List<int>> bucketByTarget,
  List<_RivObject> abObjs,
) {
  final List<int>? bucket = bucketByTarget[tgt];
  if (bucket == null || bucket.isEmpty) {
    return _DrawTargetSpliceAction.skippedEmpty;
  }
  final int anchor = abObjs[tgt].u32(RivePropKey.drawTargetDrawableId, -1);
  final int anchorIdx = ordered.indexOf(anchor);
  if (anchorIdx == -1) return _DrawTargetSpliceAction.deferred;
  final int placement = abObjs[tgt].u32(RivePropKey.drawTargetPlacement, 0);
  // 0 = before (front of anchor), 1 = after (behind anchor)
  final int insertAt = placement == 0 ? anchorIdx : anchorIdx + 1;
  ordered.insertAll(insertAt, bucket);
  return _DrawTargetSpliceAction.inserted;
}

void _spliceDrawTargetBuckets(
  List<int> ordered,
  List<int> allTargets,
  Map<int, List<int>> bucketByTarget,
  List<_RivObject> abObjs,
) {
  final Set<int> insertedTargets = <int>{};
  bool progress = true;
  while (progress) {
    progress = false;
    for (final int tgt in allTargets) {
      if (insertedTargets.contains(tgt)) continue;
      switch (_trySpliceDrawTarget(tgt, ordered, bucketByTarget, abObjs)) {
        case _DrawTargetSpliceAction.inserted:
          insertedTargets.add(tgt);
          progress = true;
        case _DrawTargetSpliceAction.skippedEmpty:
          insertedTargets.add(tgt);
        case _DrawTargetSpliceAction.deferred:
          break;
      }
    }
  }
  for (final int tgt in allTargets) {
    if (insertedTargets.contains(tgt)) continue;
    final List<int>? bucket = bucketByTarget[tgt];
    if (bucket != null) ordered.addAll(bucket);
  }
}

/// Reproduces `Artboard.buildDrawOrder` + `Artboard.sortDrawOrder` + reverse
/// draw traversal from `rive-runtime`, returning `Shape` object indices in
/// exact back-to-front draw order.
List<int> _computeRiveBackToFrontDrawOrder({
  required List<_RivObject> abObjs,
  required int sceneEnd,
  required Map<int, List<int>> childrenOf,
  required Map<int, int> drawRulesByNodeObj,
  required Map<int, List<int>> drawTargetsByRulesObj,
  Map<int, int>? ruleTargetOverrides,
  Map<int, int?>? effectiveRuleByDrawableOut,
}) {
  final List<int> drawables = <int>[];
  final Map<int, int?> activeTargetOfDrawable = <int, int?>{};
  final List<int> allRuleObjs = <int>[];

  void walk(int objIdx, int? inheritedRule) {
    final int? ownRule = drawRulesByNodeObj[objIdx];
    if (ownRule != null && !allRuleObjs.contains(ownRule)) {
      allRuleObjs.add(ownRule);
    }
    final int? effectiveRule = ownRule ?? inheritedRule;
    if (_isRiveDrawableType(abObjs[objIdx].typeKey)) {
      drawables.add(objIdx);
      activeTargetOfDrawable[objIdx] = _resolveDrawRuleTarget(
        effectiveRule,
        abObjs,
        sceneEnd,
        ruleTargetOverrides,
      );
      effectiveRuleByDrawableOut?[objIdx] = effectiveRule;
    }
    for (final int child in childrenOf[objIdx] ?? const <int>[]) {
      if (_isRiveDrawableContainerType(abObjs[child].typeKey)) {
        walk(child, effectiveRule);
      }
    }
  }

  walk(0, null);

  final List<int> baseOrder = <int>[];
  final Map<int, List<int>> bucketByTarget = <int, List<int>>{};
  for (final int d in drawables) {
    final int? tgt = activeTargetOfDrawable[d];
    if (tgt != null) {
      bucketByTarget.putIfAbsent(tgt, () => <int>[]).add(d);
    } else {
      baseOrder.add(d);
    }
  }

  final List<int> allTargets = <int>[
    for (final int r in allRuleObjs) ...?drawTargetsByRulesObj[r],
  ];
  final List<int> ordered = List<int>.of(baseOrder);
  _spliceDrawTargetBuckets(ordered, allTargets, bucketByTarget, abObjs);

  // Rive draws `firstDrawable (= lastDrawable)` backwards via `.prev`.
  return ordered.reversed.toList(growable: false);
}

({
  double x,
  double y,
  double scaleX,
  double scaleY,
  double rotation,
  double skew,
}) _decomposeAffine(Affine2D m) {
  final double m0 = m.a, m1 = m.b, m2 = m.c, m3 = m.d;
  final double rotation = math.atan2(m1, m0);
  final double denom = m0 * m0 + m1 * m1;
  final double scaleX = math.sqrt(denom);
  final double scaleY = scaleX == 0.0 ? 0.0 : (m0 * m3 - m2 * m1) / scaleX;
  final double skew = math.atan2(m0 * m2 + m1 * m3, denom);
  return (
    x: m.tx,
    y: m.ty,
    scaleX: scaleX,
    scaleY: scaleY,
    rotation: rotation,
    skew: skew,
  );
}

Affine2D _composeAffine({
  required double x,
  required double y,
  required double scaleX,
  required double scaleY,
  required double rotation,
  double skew = 0.0,
}) {
  final double cs = rotation == 0.0 ? 1.0 : math.cos(rotation);
  final double sn = rotation == 0.0 ? 0.0 : math.sin(rotation);
  final double a = cs * scaleX;
  final double b = sn * scaleX;
  double c = -sn * scaleY;
  double d = cs * scaleY;
  if (skew != 0.0) {
    c = a * skew + c;
    d = b * skew + d;
  }
  return Affine2D(a, b, c, d, x, y);
}

double _wrapAngleDiff(double fromAngle, double toAngle) {
  const double pi2 = math.pi * 2.0;
  double diff = (toAngle % pi2) - (fromAngle % pi2);
  if (diff > math.pi) diff -= pi2;
  if (diff < -math.pi) diff += pi2;
  return diff;
}

AnimatedProperty? _mapNodeTrackProp(int propKey) => switch (propKey) {
      RivePropKey.x || RivePropKey.rootBoneX => AnimatedProperty.positionX,
      RivePropKey.y || RivePropKey.rootBoneY => AnimatedProperty.positionY,
      RivePropKey.rotation => AnimatedProperty.rotation,
      RivePropKey.scaleX => AnimatedProperty.scaleX,
      RivePropKey.scaleY => AnimatedProperty.scaleY,
      RivePropKey.opacity => AnimatedProperty.opacity,
      RivePropKey.boneLength => AnimatedProperty.boneLength,
      _ => null,
    };

AnimatedProperty? _mapPaintTrackProp(int propKey) => switch (propKey) {
      RivePropKey.colorValue => AnimatedProperty.color,
      RivePropKey.thickness => AnimatedProperty.strokeWidth,
      RivePropKey.opacity ||
      RivePropKey.paintOpacity =>
        AnimatedProperty.opacity,
      _ => null,
    };

AnimatedProperty? _mapGeometryTrackProp(int propKey) => switch (propKey) {
      RivePropKey.width || RivePropKey.paramWidth => AnimatedProperty.sizeX,
      RivePropKey.height || RivePropKey.paramHeight => AnimatedProperty.sizeY,
      RivePropKey.cornerRadius => AnimatedProperty.cornerRadius,
      _ => null,
    };

AnimatedProperty? _mapEffectTrackProp(int propKey) => switch (propKey) {
      RivePropKey.trimStart => AnimatedProperty.trimStart,
      RivePropKey.trimEnd => AnimatedProperty.trimEnd,
      RivePropKey.trimOffset => AnimatedProperty.trimOffset,
      _ => null,
    };

List<_RiveTrackTarget>? _expandTrackTargets(
  List<int>? ids,
  TrackTargetKind kind,
  AnimatedProperty? prop,
) {
  if (ids == null || ids.isEmpty || prop == null) return null;
  return <_RiveTrackTarget>[
    for (final int id in ids) _RiveTrackTarget(kind, id, prop),
  ];
}

List<_RiveTrackTarget> _resolveTrackTargets(
  int objIdx,
  int propKey,
  Map<int, List<int>> nodeIdsByObjIdx,
  Map<int, int> paints,
  Map<int, List<int>> geoms,
  Map<int, int> effects,
) {
  if (objIdx == 0 && (propKey == RivePropKey.x || propKey == RivePropKey.y)) {
    return const <_RiveTrackTarget>[];
  }
  final List<_RiveTrackTarget>? nodeTargets = _expandTrackTargets(
    nodeIdsByObjIdx[objIdx],
    TrackTargetKind.node,
    _mapNodeTrackProp(propKey),
  );
  if (nodeTargets != null) return nodeTargets;
  final int? pid = paints[objIdx];
  final AnimatedProperty? paintProp =
      pid != null ? _mapPaintTrackProp(propKey) : null;
  if (paintProp != null) {
    return <_RiveTrackTarget>[
      _RiveTrackTarget(TrackTargetKind.paint, pid!, paintProp),
    ];
  }
  final List<_RiveTrackTarget>? geomTargets = _expandTrackTargets(
    geoms[objIdx],
    TrackTargetKind.geometry,
    _mapGeometryTrackProp(propKey),
  );
  if (geomTargets != null) return geomTargets;
  final int? fxId = effects[objIdx];
  final AnimatedProperty? fxProp =
      fxId != null ? _mapEffectTrackProp(propKey) : null;
  if (fxProp != null) {
    return <_RiveTrackTarget>[
      _RiveTrackTarget(TrackTargetKind.effect, fxId!, fxProp),
    ];
  }
  return const <_RiveTrackTarget>[];
}

(InterpolationMode, double, double, double, double) _resolveRiveInterp(
  int type,
  int interpId,
  List<_RivObject> abObjs,
) {
  if (type == 0) return (InterpolationMode.hold, 0, 0, 1, 1);
  if (interpId < 0 || interpId >= abObjs.length) {
    return (InterpolationMode.linear, 0, 0, 1, 1);
  }
  final _RivObject obj = abObjs[interpId];
  if ((type == 2 || type == 3) &&
      (obj.typeKey == RiveTypeKey.cubicInterpolator ||
          obj.typeKey == RiveTypeKey.cubicValueInterpolator ||
          obj.typeKey == RiveTypeKey.cubicInterpolatorV2)) {
    return (
      InterpolationMode.cubicBezier,
      obj.flt(RivePropKey.interpX1, 0.42),
      obj.flt(RivePropKey.interpY1, 0.0),
      obj.flt(RivePropKey.interpX2, 0.58),
      obj.flt(RivePropKey.interpY2, 1.0),
    );
  }
  if (type == 4 && obj.typeKey == RiveTypeKey.elasticInterpolator) {
    // Approximate Rive ElasticInterpolator (0=easeIn, 1=easeOut, 2=easeInOut)
    // for StateMachine transition mix curves.
    return switch (obj.u32(405, 1)) {
      0 => (InterpolationMode.cubicBezier, 0.80, 0.0, 0.95, 0.05),
      2 => (InterpolationMode.cubicBezier, 0.45, 0.0, 0.55, 1.0),
      _ => (InterpolationMode.cubicBezier, 0.05, 0.95, 0.20, 1.0),
    };
  }
  return (InterpolationMode.linear, 0, 0, 1, 1);
}

double _solveCubicX(double x, double x1, double x2) {
  if (x <= 0.0) return 0.0;
  if (x >= 1.0) return 1.0;
  final double cx = 3.0 * x1;
  final double bx = 3.0 * (x2 - x1) - cx;
  final double ax = 1.0 - cx - bx;
  double sampleX(double t) => ((ax * t + bx) * t + cx) * t;
  double sampleDX(double t) => (3.0 * ax * t + 2.0 * bx) * t + cx;
  double t = x;
  for (int i = 0; i < 6; i++) {
    final double err = sampleX(t) - x;
    if (err.abs() < 1e-5) return t;
    final double d = sampleDX(t);
    if (d.abs() < 1e-6) break;
    t = (t - err / d).clamp(0.0, 1.0);
  }
  double lo = 0.0, hi = 1.0;
  for (int i = 0; i < 12; i++) {
    final double mid = 0.5 * (lo + hi);
    if (sampleX(mid) < x) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return 0.5 * (lo + hi);
}

/// Evaluates Rive's `ElasticInterpolator` (`typeKey = 174`) easing curve,
/// matching `rive-runtime`'s `ElasticEase` (`0`=easeIn, `1`=easeOut, `2`=easeInOut).
double _evalRiveElastic(
  double value,
  int easing,
  double amplitude,
  double period,
) {
  final double p = period == 0.0 ? 0.5 : period;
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

  double dampOut(double time) =>
      actualAmp(time) *
      math.pow(2.0, 10.0 * -time) *
      math.sin((time - s) * (2.0 * math.pi) / p);
  double dampIn(double time) =>
      actualAmp(time) *
      math.pow(2.0, 10.0 * time) *
      math.sin((-time - s) * (2.0 * math.pi) / p);

  return switch (easing) {
    0 => -dampIn(value - 1.0),
    2 => value * 2.0 - 1.0 < 0.0
        ? -0.5 * dampIn(value * 2.0 - 1.0)
        : 0.5 * dampOut(value * 2.0 - 1.0) + 1.0,
    _ => dampOut(value) + 1.0,
  };
}

({IrKeyframe a, IrKeyframe b, double t}) _findKeyframeSegment(
  List<IrKeyframe> kfs,
  double frame,
) {
  if (frame <= kfs.first.frame) {
    return (a: kfs.first, b: kfs.first, t: 0.0);
  }
  if (frame >= kfs.last.frame) {
    return (a: kfs.last, b: kfs.last, t: 0.0);
  }
  for (int i = 0; i + 1 < kfs.length; i++) {
    final IrKeyframe a = kfs[i];
    final IrKeyframe b = kfs[i + 1];
    if (frame < a.frame || frame >= b.frame) continue;
    if (a.interpolation == InterpolationMode.hold) {
      return (a: a, b: b, t: 0.0);
    }
    final double span = b.frame - a.frame;
    final double rawT = span > 1e-6 ? ((frame - a.frame) / span) : 0.0;
    final double t = a.interpolation == InterpolationMode.cubicBezier
        ? _sampleCubicBezierY(
            rawT,
            a.easingX1,
            a.easingY1,
            a.easingX2,
            a.easingY2,
          )
        : rawT;
    return (a: a, b: b, t: t);
  }
  return (a: kfs.last, b: kfs.last, t: 0.0);
}

int _lerpArgbColor(int ca, int cb, double t) {
  int lerpCh(int shift) {
    final int va = (ca >>> shift) & 0xFF;
    final int vb = (cb >>> shift) & 0xFF;
    return (va + (vb - va) * t).round().clamp(0, 255);
  }

  return (lerpCh(24) << 24) | (lerpCh(16) << 16) | (lerpCh(8) << 8) | lerpCh(0);
}

int _evalColorKfs(List<IrKeyframe> kfs, double frame) {
  if (kfs.isEmpty) return 0xFFFFFFFF;
  final seg = _findKeyframeSegment(kfs, frame);
  if (seg.t == 0.0) return seg.a.colorValue;
  return _lerpArgbColor(seg.a.colorValue, seg.b.colorValue, seg.t);
}

IrKeyframe? _sampleIrTrackAt(IrTrack tr, double srcFrame, double dstFrame) {
  final List<IrKeyframe> kfs = tr.keyframes;
  if (kfs.isEmpty) return null;
  final (:IrKeyframe a, :IrKeyframe b, :double t) =
      _findKeyframeSegment(kfs, srcFrame);
  switch (tr.valueType) {
    case KeyframeValueType.scalar:
      return IrKeyframe(
        frame: dstFrame,
        valueType: KeyframeValueType.scalar,
        interpolation: InterpolationMode.linear,
        scalarValue: a.scalarValue + (b.scalarValue - a.scalarValue) * t,
      );
    case KeyframeValueType.vec2:
      return IrKeyframe(
        frame: dstFrame,
        valueType: KeyframeValueType.vec2,
        interpolation: InterpolationMode.linear,
        vec2X: a.vec2X + (b.vec2X - a.vec2X) * t,
        vec2Y: a.vec2Y + (b.vec2Y - a.vec2Y) * t,
      );
    case KeyframeValueType.color:
      return IrKeyframe(
        frame: dstFrame,
        valueType: KeyframeValueType.color,
        interpolation: InterpolationMode.linear,
        colorValue: t == 0.0
            ? a.colorValue
            : _lerpArgbColor(a.colorValue, b.colorValue, t),
      );
    case KeyframeValueType.floatList:
      final List<double>? av = a.floatListValue;
      final List<double>? bv = b.floatListValue;
      if (av == null || bv == null || av.length != bv.length) return null;
      return IrKeyframe(
        frame: dstFrame,
        valueType: KeyframeValueType.floatList,
        interpolation: InterpolationMode.linear,
        floatListValue: <double>[
          for (int i = 0; i < av.length; i++) av[i] + (bv[i] - av[i]) * t,
        ],
      );
    case KeyframeValueType.boolVal:
      return IrKeyframe(
        frame: dstFrame,
        valueType: KeyframeValueType.boolVal,
        interpolation: InterpolationMode.hold,
        boolValue: t < 1.0 ? a.boolValue : b.boolValue,
      );
    case KeyframeValueType.intVal:
      return IrKeyframe(
        frame: dstFrame,
        valueType: KeyframeValueType.intVal,
        interpolation: InterpolationMode.hold,
        intValue: t < 1.0 ? a.intValue : b.intValue,
      );
  }
}

double _evalScalarKfs(List<IrKeyframe> kfs, double frame) {
  if (kfs.isEmpty) return 0.0;
  final seg = _findKeyframeSegment(kfs, frame);
  if (seg.t == 0.0) return seg.a.scalarValue;
  return seg.a.scalarValue + (seg.b.scalarValue - seg.a.scalarValue) * seg.t;
}

double _sampleCubicBezierY(
  double x,
  double x1,
  double y1,
  double x2,
  double y2,
) {
  if (x <= 0.0) return 0.0;
  if (x >= 1.0) return 1.0;
  double lo = 0.0, hi = 1.0;
  double t = x;
  for (int i = 0; i < 12; i++) {
    final double mt = 1.0 - t;
    final double bx = 3 * mt * mt * t * x1 + 3 * mt * t * t * x2 + t * t * t;
    if ((bx - x).abs() < 1e-5) break;
    if (bx < x) {
      lo = t;
    } else {
      hi = t;
    }
    t = (lo + hi) * 0.5;
  }
  final double mt = 1.0 - t;
  return 3 * mt * mt * t * y1 + 3 * mt * t * t * y2 + t * t * t;
}

_RiveVertex _vertexFromObj(_RivObject v) => _vertexFromObjAtFrame(v, null, 0);

_RiveVertex _vertexFromObjAtFrame(
  _RivObject v,
  Map<int, List<IrKeyframe>>? propMap,
  double frame,
) {
  double prop(int key, double fallback) {
    final List<IrKeyframe>? kfs = propMap?[key];
    if (kfs != null && kfs.isNotEmpty) return _evalScalarKfs(kfs, frame);
    return v.flt(key, fallback);
  }

  final double x = prop(RivePropKey.vertexX, v.flt(RivePropKey.x, 0.0));
  final double y = prop(RivePropKey.vertexY, v.flt(RivePropKey.y, 0.0));

  if (v.typeKey == RiveTypeKey.cubicDetachedVertex) {
    final double inR = prop(RivePropKey.inRotation, 0.0);
    final double inD = prop(RivePropKey.inDistance, 0.0);
    final double outR = prop(RivePropKey.outRotation, 0.0);
    final double outD = prop(RivePropKey.outDistance, 0.0);
    return _RiveVertex.cubic(
      x,
      y,
      x + math.cos(inR) * inD,
      y + math.sin(inR) * inD,
      x + math.cos(outR) * outD,
      y + math.sin(outR) * outD,
    );
  }
  if (v.typeKey == RiveTypeKey.cubicAsymmetricVertex) {
    final double r = prop(RivePropKey.asymRotation, 0.0);
    final double inD = prop(RivePropKey.asymInDistance, 0.0);
    final double outD = prop(RivePropKey.asymOutDistance, 0.0);
    return _RiveVertex.cubic(
      x,
      y,
      x - math.cos(r) * inD,
      y - math.sin(r) * inD,
      x + math.cos(r) * outD,
      y + math.sin(r) * outD,
    );
  }
  if (v.typeKey == RiveTypeKey.cubicMirroredVertex) {
    final double r = prop(RivePropKey.mirrorRotation, 0.0);
    final double d = prop(RivePropKey.mirrorDistance, 0.0);
    return _RiveVertex.cubic(
      x,
      y,
      x - math.cos(r) * d,
      y - math.sin(r) * d,
      x + math.cos(r) * d,
      y + math.sin(r) * d,
    );
  }
  final double radius = prop(RivePropKey.vertexRadius, 0.0);
  return _RiveVertex.straight(x, y, radius);
}

typedef _CornerFillet = ({
  double enX,
  double enY,
  double fc1X,
  double fc1Y,
  double fc2X,
  double fc2Y,
  double exX,
  double exY,
});

_CornerFillet? _computeCornerFillet(
  _RiveVertex v,
  _RiveVertex prev,
  _RiveVertex next,
) {
  double toPrevX = (prev.isCubic ? prev.outX : prev.x) - v.x;
  double toPrevY = (prev.isCubic ? prev.outY : prev.y) - v.y;
  final double toPrevLen = math.sqrt(toPrevX * toPrevX + toPrevY * toPrevY);
  double toNextX = (next.isCubic ? next.inX : next.x) - v.x;
  double toNextY = (next.isCubic ? next.inY : next.y) - v.y;
  final double toNextLen = math.sqrt(toNextX * toNextX + toNextY * toNextY);
  if (toPrevLen <= 1e-6 || toNextLen <= 1e-6) return null;
  toPrevX /= toPrevLen;
  toPrevY /= toPrevLen;
  toNextX /= toNextLen;
  toNextY /= toNextLen;
  final double r =
      math.min(toPrevLen / 2.0, math.min(toNextLen / 2.0, v.radius));
  final double ideal = _computeIdealControlPointDistance(
    toPrevX,
    toPrevY,
    toNextX,
    toNextY,
    r,
  );
  return (
    enX: v.x + toPrevX * r,
    enY: v.y + toPrevY * r,
    fc1X: v.x + toPrevX * (r - ideal),
    fc1Y: v.y + toPrevY * (r - ideal),
    fc2X: v.x + toNextX * (r - ideal),
    fc2Y: v.y + toNextY * (r - ideal),
    exX: v.x + toNextX * r,
    exY: v.y + toNextY * r,
  );
}

void _appendEdgeToPoint(
  List<int> verbs,
  List<double> coords,
  ({bool prevIsCubic, double outX, double outY}) prev,
  double targetX,
  double targetY,
) {
  if (prev.prevIsCubic) {
    verbs.add(PathVerb.cubicTo);
    coords.addAll(<double>[
      prev.outX,
      prev.outY,
      targetX,
      targetY,
      targetX,
      targetY,
    ]);
  } else {
    verbs.add(PathVerb.lineTo);
    coords.addAll(<double>[targetX, targetY]);
  }
}

({
  bool startIsCubic,
  double startX,
  double startY,
  double startInX,
  double startInY,
  double outX,
  double outY,
}) _emitFirstExactVertex(
  List<_RiveVertex> vertices,
  bool isClosed,
  List<int> verbs,
  List<double> coords,
) {
  final _RiveVertex first = vertices[0];
  final _CornerFillet? fillet = (!first.isCubic && first.radius > 0 && isClosed)
      ? _computeCornerFillet(first, vertices[vertices.length - 1], vertices[1])
      : null;
  if (fillet != null) {
    verbs.add(PathVerb.moveTo);
    coords.addAll(<double>[fillet.enX, fillet.enY]);
    verbs.add(PathVerb.cubicTo);
    coords.addAll(<double>[
      fillet.fc1X,
      fillet.fc1Y,
      fillet.fc2X,
      fillet.fc2Y,
      fillet.exX,
      fillet.exY,
    ]);
    return (
      startIsCubic: false,
      startX: fillet.enX,
      startY: fillet.enY,
      startInX: fillet.enX,
      startInY: fillet.enY,
      outX: fillet.exX,
      outY: fillet.exY,
    );
  }
  verbs.add(PathVerb.moveTo);
  coords.addAll(<double>[first.x, first.y]);
  return (
    startIsCubic: first.isCubic,
    startX: first.x,
    startY: first.y,
    startInX: first.isCubic ? first.inX : first.x,
    startInY: first.isCubic ? first.inY : first.y,
    outX: first.isCubic ? first.outX : first.x,
    outY: first.isCubic ? first.outY : first.y,
  );
}

/// Exact port of `rive-runtime`'s `Path.buildPath` (`shapes/path.dart:130-290`),
/// including `StraightVertex.radius` rounded-corner fillets.
(List<int>, List<double>) _buildExactRiveVerticesPath(
  List<_RiveVertex> vertices,
  bool isClosed,
) {
  final List<int> verbs = <int>[];
  final List<double> coords = <double>[];
  final int length = vertices.length;
  if (length < 2) return (verbs, coords);

  final start = _emitFirstExactVertex(vertices, isClosed, verbs, coords);
  bool prevIsCubic = start.startIsCubic;
  double outX = start.outX;
  double outY = start.outY;

  for (int i = 1; i < length; i++) {
    final _RiveVertex v = vertices[i];
    if (v.isCubic) {
      verbs.add(PathVerb.cubicTo);
      coords.addAll(<double>[outX, outY, v.inX, v.inY, v.x, v.y]);
      prevIsCubic = true;
      outX = v.outX;
      outY = v.outY;
      continue;
    }
    final _CornerFillet? fillet = (v.radius > 0 && (isClosed || i < length - 1))
        ? _computeCornerFillet(v, vertices[i - 1], vertices[(i + 1) % length])
        : null;
    if (fillet != null) {
      _appendEdgeToPoint(
        verbs,
        coords,
        (prevIsCubic: prevIsCubic, outX: outX, outY: outY),
        fillet.enX,
        fillet.enY,
      );
      outX = fillet.exX;
      outY = fillet.exY;
      verbs.add(PathVerb.cubicTo);
      coords.addAll(<double>[
        fillet.fc1X,
        fillet.fc1Y,
        fillet.fc2X,
        fillet.fc2Y,
        outX,
        outY,
      ]);
      prevIsCubic = false;
      continue;
    }
    _appendEdgeToPoint(
      verbs,
      coords,
      (prevIsCubic: prevIsCubic, outX: outX, outY: outY),
      v.x,
      v.y,
    );
    prevIsCubic = false;
    outX = v.x;
    outY = v.y;
  }

  if (isClosed) {
    if (prevIsCubic || start.startIsCubic) {
      verbs.add(PathVerb.cubicTo);
      coords.addAll(<double>[
        outX,
        outY,
        start.startInX,
        start.startInY,
        start.startX,
        start.startY,
      ]);
    }
    verbs.add(PathVerb.close);
  }
  return (verbs, coords);
}

typedef _UniformVertexGeom = ({
  double enX,
  double enY,
  double exX,
  double exY,
  double fc1X,
  double fc1Y,
  double fc2X,
  double fc2Y,
  double inHX,
  double inHY,
  double outHX,
  double outHY,
});

_UniformVertexGeom _computeUniformVertexGeom(
  List<_RiveVertex> vertices,
  int i,
  bool isClosed,
  bool wantFillet,
) {
  final int n = vertices.length;
  final _RiveVertex v = vertices[i];
  if (wantFillet &&
      !v.isCubic &&
      v.radius > 0 &&
      (isClosed || (i > 0 && i < n - 1))) {
    final _CornerFillet? f = _computeCornerFillet(
      v,
      vertices[(i - 1 + n) % n],
      vertices[(i + 1) % n],
    );
    if (f != null) {
      return (
        enX: f.enX,
        enY: f.enY,
        exX: f.exX,
        exY: f.exY,
        fc1X: f.fc1X,
        fc1Y: f.fc1Y,
        fc2X: f.fc2X,
        fc2Y: f.fc2Y,
        inHX: f.enX,
        inHY: f.enY,
        outHX: f.exX,
        outHY: f.exY,
      );
    }
  }
  return (
    enX: v.x,
    enY: v.y,
    exX: v.x,
    exY: v.y,
    fc1X: v.x,
    fc1Y: v.y,
    fc2X: v.x,
    fc2Y: v.y,
    inHX: v.isCubic ? v.inX : v.x,
    inHY: v.isCubic ? v.inY : v.y,
    outHX: v.isCubic ? v.outX : v.x,
    outHY: v.isCubic ? v.outY : v.y,
  );
}

void _appendUniformEdge(
  List<int> verbs,
  List<double> coords,
  bool eitherCubic,
  _UniformVertexGeom prev,
  _UniformVertexGeom next,
) {
  if (eitherCubic) {
    verbs.add(PathVerb.cubicTo);
    coords.addAll(<double>[
      prev.outHX,
      prev.outHY,
      next.inHX,
      next.inHY,
      next.enX,
      next.enY,
    ]);
  } else {
    verbs.add(PathVerb.lineTo);
    coords.addAll(<double>[next.enX, next.enY]);
  }
}

/// Uniform morphable path representation with stable verb topology across
/// all keyframes: emits `PathVerb.lineTo` (2 floats) for straight-to-straight
/// edges and only emits corner-fillet `PathVerb.cubicTo` verbs on vertices
/// enabled in [filletMask] (those with non-zero or animated corner radius).
(List<int>, List<double>) _buildUniformCubicVerticesPath(
  List<_RiveVertex> vertices,
  bool isClosed, {
  List<bool>? filletMask,
}) {
  final List<int> verbs = <int>[];
  final List<double> coords = <double>[];
  final int n = vertices.length;
  if (n < 2) return (verbs, coords);

  final List<bool> useFillet = (filletMask != null && filletMask.length == n)
      ? filletMask
      : List<bool>.generate(
          n,
          (int i) =>
              !vertices[i].isCubic &&
              vertices[i].radius > 0 &&
              (isClosed || (i > 0 && i < n - 1)),
          growable: false,
        );
  final List<_UniformVertexGeom> geom = List<_UniformVertexGeom>.generate(
    n,
    (int i) => _computeUniformVertexGeom(vertices, i, isClosed, useFillet[i]),
    growable: false,
  );

  verbs.add(PathVerb.moveTo);
  coords.addAll(<double>[geom[0].enX, geom[0].enY]);
  if (useFillet[0]) {
    verbs.add(PathVerb.cubicTo);
    coords.addAll(<double>[
      geom[0].fc1X,
      geom[0].fc1Y,
      geom[0].fc2X,
      geom[0].fc2Y,
      geom[0].exX,
      geom[0].exY,
    ]);
  }

  for (int i = 1; i < n; i++) {
    _appendUniformEdge(
      verbs,
      coords,
      vertices[i - 1].isCubic || vertices[i].isCubic,
      geom[i - 1],
      geom[i],
    );
    if (useFillet[i]) {
      verbs.add(PathVerb.cubicTo);
      coords.addAll(<double>[
        geom[i].fc1X,
        geom[i].fc1Y,
        geom[i].fc2X,
        geom[i].fc2Y,
        geom[i].exX,
        geom[i].exY,
      ]);
    }
  }

  if (isClosed) {
    _appendUniformEdge(
      verbs,
      coords,
      vertices[n - 1].isCubic || vertices[0].isCubic,
      geom[n - 1],
      geom[0],
    );
    verbs.add(PathVerb.close);
  }
  return (verbs, coords);
}

double _computeIdealControlPointDistance(
  double toPrevX,
  double toPrevY,
  double toNextX,
  double toNextY,
  double radius,
) {
  final double angle = math
      .atan2(
        toPrevX * toNextY - toPrevY * toNextX,
        toPrevX * toNextX + toPrevY * toNextY,
      )
      .abs();
  if (angle < 1e-6 || (math.pi - angle).abs() < 1e-6) return 0.0;
  return math.min(
    radius,
    (4.0 / 3.0) *
        math.tan(math.pi / (2.0 * ((2.0 * math.pi) / angle))) *
        radius *
        (angle < math.pi / 2.0 ? 1.0 + math.cos(angle) : 2.0 - math.sin(angle)),
  );
}

IrTransform _extractTransform(_RivObject o) => IrTransform(
      posX: o.flt(RivePropKey.x, 0.0),
      posY: o.flt(RivePropKey.y, 0.0),
      rotation: o.flt(RivePropKey.rotation, 0.0),
      scaleX: o.flt(RivePropKey.scaleX, 1.0),
      scaleY: o.flt(RivePropKey.scaleY, 1.0),
    );

IrTransform _extractBoneOrNodeTransform(int objIdx, List<_RivObject> abObjs) {
  final _RivObject o = abObjs[objIdx];
  if (o.typeKey == RiveTypeKey.rootBone) {
    return IrTransform(
      posX: o.flt(RivePropKey.rootBoneX, o.flt(RivePropKey.x, 0.0)),
      posY: o.flt(RivePropKey.rootBoneY, o.flt(RivePropKey.y, 0.0)),
      rotation: o.flt(RivePropKey.rotation, 0.0),
      scaleX: o.flt(RivePropKey.scaleX, 1.0),
      scaleY: o.flt(RivePropKey.scaleY, 1.0),
    );
  }
  if (o.typeKey == RiveTypeKey.bone) {
    final int parentObj = o.u32(RivePropKey.parentId, 0);
    final double parentLen = (parentObj >= 0 && parentObj < abObjs.length)
        ? abObjs[parentObj].flt(RivePropKey.boneLength, 0.0)
        : 0.0;
    return IrTransform(
      posX: parentLen,
      posY: 0.0,
      rotation: o.flt(RivePropKey.rotation, 0.0),
      scaleX: o.flt(RivePropKey.scaleX, 1.0),
      scaleY: o.flt(RivePropKey.scaleY, 1.0),
    );
  }
  return _extractTransform(o);
}

bool _isTransformableRiveObjectType(int tk) =>
    _isRiveDrawableContainerType(tk) && tk != RiveTypeKey.artboardList ||
    switch (tk) {
      RiveTypeKey.pointsPath ||
      RiveTypeKey.rectangle ||
      RiveTypeKey.ellipse ||
      RiveTypeKey.triangle ||
      RiveTypeKey.polygon ||
      RiveTypeKey.star =>
        true,
      _ => false,
    };

Affine2D _objectLocalAffine(int objIdx, List<_RivObject> abObjs) {
  if (_isTransformableRiveObjectType(abObjs[objIdx].typeKey)) {
    return Affine2D.fromTransform(_extractBoneOrNodeTransform(objIdx, abObjs));
  }
  return Affine2D.identity;
}

List<int> _resolveNestedEntryAnimIndices(
  IrDocument doc,
  List<int> sms,
  int nestedSmLocalIdx,
) {
  if (sms.isEmpty) return const <int>[];
  final int smDocIdx = nestedSmLocalIdx >= 0 && nestedSmLocalIdx < sms.length
      ? sms[nestedSmLocalIdx]
      : sms.first;
  final IrStateMachine sm = doc.stateMachines[smDocIdx];
  final List<int> animIdxs = <int>[];
  for (final IrStateMachineLayer layer in sm.layers) {
    final int? animIdx = _findLayerUnconditionalEntryAnim(doc, layer);
    if (animIdx != null && !animIdxs.contains(animIdx)) {
      animIdxs.add(animIdx);
    }
  }
  return animIdxs;
}

int? _findLayerUnconditionalEntryAnim(
  IrDocument doc,
  IrStateMachineLayer layer,
) {
  final int entryIdx =
      layer.states.indexWhere((IrState s) => s.kind == StateKind.entry);
  if (entryIdx < 0) return null;
  for (final IrStateTransition tr in layer.transitions) {
    if (tr.fromStateIndex != entryIdx || tr.conditions.isNotEmpty) continue;
    if (tr.toStateIndex < 0 || tr.toStateIndex >= layer.states.length) {
      return null;
    }
    final IrState dst = layer.states[tr.toStateIndex];
    final int? animIdx = dst.animationIndex;
    if (dst.kind == StateKind.animation &&
        animIdx != null &&
        animIdx >= 0 &&
        animIdx < doc.animations.length) {
      return animIdx;
    }
    return null;
  }
  return null;
}

void _copyNestedEntryTracksIntoParentAnim(
  IrDocument doc,
  IrAnimation parentAnim,
  int targetCompIdx,
  List<int> entryAnims,
) {
  if (parentAnim.tracks
      .any((IrTrack t) => t.compositionIndex == targetCompIdx)) {
    return;
  }
  final Set<(TrackTargetKind, int, AnimatedProperty)> covered =
      <(TrackTargetKind, int, AnimatedProperty)>{};
  // Later layers override earlier layers (iterate in reverse so the
  // highest-priority layer's track wins for any duplicate target).
  for (int ei = entryAnims.length - 1; ei >= 0; ei--) {
    final IrAnimation srcAnim = doc.animations[entryAnims[ei]];
    for (final IrTrack tr in srcAnim.tracks) {
      if (tr.compositionIndex != targetCompIdx) continue;
      if (!covered.add((tr.targetKind, tr.targetId, tr.property))) continue;
      // Clone `IrTrack` so later optimizer passes that mutate `targetId`
      // in-place (node/geometry/paint remapping) never double-remap a shared
      // track instance.
      parentAnim.tracks.add(
        IrTrack(
          targetKind: tr.targetKind,
          compositionIndex: tr.compositionIndex,
          targetId: tr.targetId,
          property: tr.property,
          valueType: tr.valueType,
          keyframes: List<IrKeyframe>.of(tr.keyframes),
        ),
      );
    }
  }
}

/// Propagates Entry-state animation tracks of `NestedStateMachine` (95)
/// children into their host artboard's animations so nested precomps render
/// in their active initial state (e.g. `Chest` Idle, `Button` State_1/Idle).
void _propagateNestedStateMachineEntryPoses({
  required IrDocument doc,
  required List<(int parentCompIdx, int targetCompIdx, int nestedSmIdx)>
      nestedStateMachines,
  required Map<int, (int start, int end)> animRangeByComp,
  required Map<int, List<int>> smIndicesByComp,
}) {
  if (nestedStateMachines.isEmpty) return;
  final Set<(int, int)> seenPairs = <(int, int)>{};
  for (final (int parentCompIdx, int targetCompIdx, int nestedSmIdx)
      in nestedStateMachines) {
    if (!seenPairs.add((parentCompIdx, targetCompIdx))) continue;
    final List<int> entryAnims = _resolveNestedEntryAnimIndices(
      doc,
      smIndicesByComp[targetCompIdx] ?? const <int>[],
      nestedSmIdx,
    );
    if (entryAnims.isEmpty) continue;
    final (int pStart, int pEnd) = animRangeByComp[parentCompIdx] ?? (0, 0);
    for (int pAi = pStart; pAi < pEnd; pAi++) {
      _copyNestedEntryTracksIntoParentAnim(
        doc,
        doc.animations[pAi],
        targetCompIdx,
        entryAnims,
      );
    }
  }
}

/// Validates a Rive `[vmIdx, propIdx, ...]` path against `doc.viewModels`
/// schema bounds (eliminating hardcoded deleted-property sentinels).
bool _isValidVmPath(IrDocument doc, List<int> path) {
  if (path.length < 2) return false;
  int vmIdx = path[0];
  if (vmIdx < 0 || vmIdx >= doc.viewModels.length) return false;
  for (int i = 1; i < path.length; i++) {
    final int pi = path[i];
    final List<IrViewModelProperty> props = doc.viewModels[vmIdx].properties;
    if (pi < 0 || pi >= props.length) return false;
    if (i < path.length - 1) {
      final IrViewModelProperty p = props[pi];
      if (p.kind != ViewModelPropertyKind.viewModel ||
          p.refIndex >= doc.viewModels.length) {
        return false;
      }
      vmIdx = p.refIndex;
    }
  }
  return true;
}

/// Resolves the leaf [IrViewModelProperty] for a valid [path], or `null`.
IrViewModelProperty? _resolveLeafVmProperty(IrDocument doc, List<int> path) {
  if (!_isValidVmPath(doc, path)) return null;
  int vmIdx = path[0];
  for (int i = 1; i < path.length - 1; i++) {
    vmIdx = doc.viewModels[vmIdx].properties[path[i]].refIndex;
  }
  return doc.viewModels[vmIdx].properties[path.last];
}

/// Builds an exact rounded-rectangle `staticPath` geometry for a
/// `LayoutComponent` with distinct per-corner radii (`TL`, `TR`, `BR`, `BL`).
IrGeometry _buildIndividualCornerRectGeometry(
  double w,
  double h, {
  required double tl,
  required double tr,
  required double br,
  required double bl,
}) {
  double rTL = math.max(0.0, tl);
  double rTR = math.max(0.0, tr);
  double rBR = math.max(0.0, br);
  double rBL = math.max(0.0, bl);
  double scale = 1.0;
  for (final (double sum, double limit) in <(double, double)>[
    (rTL + rTR, w),
    (rBL + rBR, w),
    (rTL + rBL, h),
    (rTR + rBR, h),
  ]) {
    if (sum > limit && sum > 1e-6) {
      scale = math.min(scale, limit / sum);
    }
  }
  rTL *= scale;
  rTR *= scale;
  rBR *= scale;
  rBL *= scale;
  const double k = 0.5522847498;
  final List<int> verbs = <int>[PathVerb.moveTo];
  final List<double> coords = <double>[rTL, 0.0];
  // Top edge + TR corner
  verbs.add(PathVerb.lineTo);
  coords.addAll(<double>[w - rTR, 0.0]);
  if (rTR > 1e-4) {
    verbs.add(PathVerb.cubicTo);
    coords.addAll(
      <double>[w - rTR * (1.0 - k), 0.0, w, rTR * (1.0 - k), w, rTR],
    );
  }
  // Right edge + BR corner
  verbs.add(PathVerb.lineTo);
  coords.addAll(<double>[w, h - rBR]);
  if (rBR > 1e-4) {
    verbs.add(PathVerb.cubicTo);
    coords.addAll(
      <double>[w, h - rBR * (1.0 - k), w - rBR * (1.0 - k), h, w - rBR, h],
    );
  }
  // Bottom edge + BL corner
  verbs.add(PathVerb.lineTo);
  coords.addAll(<double>[rBL, h]);
  if (rBL > 1e-4) {
    verbs.add(PathVerb.cubicTo);
    coords.addAll(
      <double>[rBL * (1.0 - k), h, 0.0, h - rBL * (1.0 - k), 0.0, h - rBL],
    );
  }
  // Left edge + TL corner
  verbs.add(PathVerb.lineTo);
  coords.addAll(<double>[0.0, rTL]);
  if (rTL > 1e-4) {
    verbs.add(PathVerb.cubicTo);
    coords.addAll(
      <double>[0.0, rTL * (1.0 - k), rTL * (1.0 - k), 0.0, rTL, 0.0],
    );
  }
  verbs.add(PathVerb.close);
  return IrGeometry(
    kind: GeometryKind.staticPath,
    verbs: verbs,
    coordinates: coords,
  );
}

double _sampledCurveArcLength(
  double cx,
  double cy,
  int steps,
  (double, double) Function(double t, double inv) evalPt,
) {
  double px = cx, py = cy;
  double length = 0.0;
  for (int s = 1; s <= steps; s++) {
    final double t = s / steps;
    final (double ex, double ey) = evalPt(t, 1.0 - t);
    length += math.sqrt((ex - px) * (ex - px) + (ey - py) * (ey - py));
    px = ex;
    py = ey;
  }
  return length;
}

double _quadBezierArcLength(
  double cx,
  double cy,
  List<double> coords,
  int ci,
) {
  final double qx = coords[ci], qy = coords[ci + 1];
  final double nx = coords[ci + 2], ny = coords[ci + 3];
  return _sampledCurveArcLength(
    cx,
    cy,
    12,
    (double t, double inv) => (
      inv * inv * cx + 2 * inv * t * qx + t * t * nx,
      inv * inv * cy + 2 * inv * t * qy + t * t * ny,
    ),
  );
}

double _cubicBezierArcLength(
  double cx,
  double cy,
  List<double> coords,
  int ci,
) {
  final double c1x = coords[ci], c1y = coords[ci + 1];
  final double c2x = coords[ci + 2], c2y = coords[ci + 3];
  final double nx = coords[ci + 4], ny = coords[ci + 5];
  return _sampledCurveArcLength(
    cx,
    cy,
    16,
    (double t, double inv) => (
      inv * inv * inv * cx +
          3 * inv * inv * t * c1x +
          3 * inv * t * t * c2x +
          t * t * t * nx,
      inv * inv * inv * cy +
          3 * inv * inv * t * c1y +
          3 * inv * t * t * c2y +
          t * t * t * ny,
    ),
  );
}

double _estimatePathArcLength(List<int> verbs, List<double> coords) {
  if (verbs.isEmpty || coords.isEmpty) return 0.0;
  double total = 0.0;
  double cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0;
  int ci = 0;
  for (final int v in verbs) {
    final int need = switch (v) {
      PathVerb.moveTo || PathVerb.lineTo => 2,
      PathVerb.quadTo => 4,
      PathVerb.cubicTo => 6,
      _ => 0,
    };
    if (ci + need > coords.length) continue;
    switch (v) {
      case PathVerb.moveTo:
        sx = cx = coords[ci];
        sy = cy = coords[ci + 1];
      case PathVerb.lineTo:
        final double nx = coords[ci];
        final double ny = coords[ci + 1];
        total += math.sqrt((nx - cx) * (nx - cx) + (ny - cy) * (ny - cy));
        cx = nx;
        cy = ny;
      case PathVerb.quadTo:
        total += _quadBezierArcLength(cx, cy, coords, ci);
        cx = coords[ci + 2];
        cy = coords[ci + 3];
      case PathVerb.cubicTo:
        total += _cubicBezierArcLength(cx, cy, coords, ci);
        cx = coords[ci + 4];
        cy = coords[ci + 5];
      case PathVerb.close:
        total += math.sqrt((sx - cx) * (sx - cx) + (sy - cy) * (sy - cy));
        cx = sx;
        cy = sy;
    }
    ci += need;
  }
  return total;
}

double _estimateSingleGeometryArcLength(IrGeometry g) {
  final List<double> p = g.params;
  switch (g.kind) {
    case GeometryKind.rect:
      if (p.length < 4) return 0.0;
      final double rw = p[2].abs();
      final double rh = p[3].abs();
      final double r =
          p.length >= 5 ? p[4].abs().clamp(0.0, math.min(rw, rh) * 0.5) : 0.0;
      return 2.0 * (rw + rh) - 8.0 * r + 2.0 * math.pi * r;
    case GeometryKind.ellipse:
      if (p.length < 4) return 0.0;
      final double a = p[2].abs();
      final double b = p[3].abs();
      if (a + b <= 1e-6) return 0.0;
      return math.pi *
          (3.0 * (a + b) - math.sqrt((3.0 * a + b) * (a + 3.0 * b)));
    case GeometryKind.staticPath:
    case GeometryKind.morphPath:
      return _estimatePathArcLength(g.verbs, g.coordinates);
    case GeometryKind.polystar:
    case GeometryKind.uvMesh:
      return 0.0;
  }
}

/// Estimates total arc length of [geomIds] in [doc] for Rive percentage
/// `Dash.length` / `DashPathEffect.offset` conversion.
double _estimateGeometriesArcLength(IrDocument doc, List<int> geomIds) {
  double total = 0.0;
  for (final int gid in geomIds) {
    if (gid < 0 || gid >= doc.geometries.length) continue;
    total += _estimateSingleGeometryArcLength(doc.geometries[gid]);
  }
  return total;
}

/// Maps Rive `blendModeValue` (matching Flutter `ui.BlendMode.values` index)
/// to [CodecBlendMode].
CodecBlendMode _mapRiveBlendMode(int v) => switch (v) {
      12 => CodecBlendMode.plus,
      14 => CodecBlendMode.screen,
      15 => CodecBlendMode.overlay,
      16 => CodecBlendMode.darken,
      17 => CodecBlendMode.lighten,
      18 => CodecBlendMode.colorDodge,
      19 => CodecBlendMode.colorBurn,
      20 => CodecBlendMode.hardLight,
      21 => CodecBlendMode.softLight,
      22 => CodecBlendMode.difference,
      23 => CodecBlendMode.exclusion,
      24 => CodecBlendMode.multiply,
      25 => CodecBlendMode.hue,
      26 => CodecBlendMode.saturation,
      27 => CodecBlendMode.color,
      28 => CodecBlendMode.luminosity,
      _ => CodecBlendMode.srcOver,
    };

/// Identifies modern Rive out-of-band objects (Data-Binding / ViewModel
/// `433..455` excluding `KeyFrameUint` `450`, `NestedArtboardLeaf` `451`,
/// `NestedArtboardLayout` `452`, Feather `533`, etc.) that do not occupy a
/// slot in `artboard.objects`.
bool _isNonArtboardRuntimeObject(_RivObject obj) =>
    (((obj.typeKey >= 433 && obj.typeKey <= 455) &&
            obj.typeKey != RiveTypeKey.keyFrameUint &&
            obj.typeKey != RiveTypeKey.nestedArtboardLeaf &&
            obj.typeKey != RiveTypeKey.nestedArtboardLayout) ||
        obj.typeKey == RiveTypeKey.feather) &&
    !obj.props.containsKey(RivePropKey.parentId);
