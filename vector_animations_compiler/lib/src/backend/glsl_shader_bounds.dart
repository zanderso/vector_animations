// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'glsl_shader_backend.dart';

const List<AnimatedProperty> _kNodeTransformProps = <AnimatedProperty>[
  AnimatedProperty.affineMatrix,
  AnimatedProperty.position,
  AnimatedProperty.positionX,
  AnimatedProperty.positionY,
  AnimatedProperty.anchor,
  AnimatedProperty.scale,
  AnimatedProperty.scaleX,
  AnimatedProperty.scaleY,
  AnimatedProperty.rotation,
  AnimatedProperty.skew,
  AnimatedProperty.skewAxis,
];

// ---------------------------------------------------------------------------
// Conservative animated world-space AABB calculation (per pass!)
// ---------------------------------------------------------------------------

(double, double, double, double) _computeConservativeWorldBounds(
  IrComposition comp,
  _DrawPass pass,
  _EmitState st,
) {
  final (double lMinX0, double lMinY0, double lMaxX0, double lMaxY0) =
      _computeLocalPassBounds(comp, pass, st);
  if (!lMinX0.isFinite || !lMaxX0.isFinite) {
    return (0.0, 0.0, st.width, st.height);
  }
  final List<double> timesToEval = _collectTransformSampleTimes(comp, pass, st);
  final List<(double, double)> corners = <(double, double)>[
    (lMinX0, lMinY0),
    (lMaxX0, lMinY0),
    (lMaxX0, lMaxY0),
    (lMinX0, lMaxY0),
  ];
  (double, double, double, double) worldBox = (
    double.infinity,
    double.infinity,
    double.negativeInfinity,
    double.negativeInfinity,
  );
  for (final double f in timesToEval) {
    Affine2D world = Affine2D.identity;
    for (final _AncestorStep step in pass.chain) {
      world = world.multiply(
        _evalNodeAffineAtFrame(
            0, step.nodeIdx, comp.nodes[step.nodeIdx], f, st),
      );
    }
    for (final (double cx, double cy) in corners) {
      final double wx = world.a * cx + world.c * cy + world.tx;
      final double wy = world.b * cx + world.d * cy + world.ty;
      if (!wx.isFinite || !wy.isFinite) return (0.0, 0.0, st.width, st.height);
      worldBox = _includeBoundsPt(worldBox, wx, wy);
    }
  }

  final double safetyMargin = math.max(st.width, st.height) * 0.02 + 4.0;
  return (
    worldBox.$1 - safetyMargin,
    worldBox.$2 - safetyMargin,
    worldBox.$3 + safetyMargin,
    worldBox.$4 + safetyMargin,
  );
}

(double, double, double, double) _computeLocalPassBounds(
  IrComposition comp,
  _DrawPass pass,
  _EmitState st,
) {
  (double, double, double, double) box = (
    double.infinity,
    double.infinity,
    double.negativeInfinity,
    double.negativeInfinity,
  );
  for (final int gid in pass.geomIds) {
    if (gid >= st.doc.geometries.length) continue;
    box = _expandBoundsForGeometry(box, gid, st.doc.geometries[gid], st);
  }
  if (!box.$1.isFinite || !box.$3.isFinite) return box;

  final double localPad = 0.5 * _maxStrokeWidthForPass(pass.paintId, st) + 4.0;
  box = (
    box.$1 - localPad,
    box.$2 - localPad,
    box.$3 + localPad,
    box.$4 + localPad,
  );
  final IrNode leaf = comp.nodes[pass.chain.last.nodeIdx];
  return _expandBoundsForRepeaters(box, leaf, st);
}

(double, double, double, double) _includeBoundsPt(
  (double, double, double, double) box,
  double x,
  double y,
) {
  if (!x.isFinite || !y.isFinite) return box;
  return (
    x < box.$1 ? x : box.$1,
    y < box.$2 ? y : box.$2,
    x > box.$3 ? x : box.$3,
    y > box.$4 ? y : box.$4,
  );
}

(double, double, double, double) _includeCoordList(
  (double, double, double, double) box,
  List<double> coords,
) {
  (double, double, double, double) cur = box;
  for (int i = 0; i + 1 < coords.length; i += 2) {
    cur = _includeBoundsPt(cur, coords[i], coords[i + 1]);
  }
  return cur;
}

(double, double, double, double) _expandBoundsForGeometry(
  (double, double, double, double) box,
  int gid,
  IrGeometry g,
  _EmitState st,
) {
  switch (g.kind) {
    case GeometryKind.rect || GeometryKind.ellipse:
      return _expandBoundsForParametricBox(box, gid, g, st);
    case GeometryKind.polystar:
      return _includeCoordList(box, bakeParametricToPath(g).coordinates);
    case GeometryKind.staticPath:
      return _includeCoordList(box, g.coordinates);
    case GeometryKind.morphPath || GeometryKind.uvMesh:
      (double, double, double, double) cur =
          _includeCoordList(box, g.coordinates);
      final int? mTr = st.lookup(
        TrackTargetKind.geometry,
        0,
        gid,
        AnimatedProperty.pathVertices,
      );
      if (mTr == null) return cur;
      for (final IrKeyframe kf in st.tracks[mTr].keyframes) {
        final List<double>? coords = kf.floatListValue;
        if (coords != null) cur = _includeCoordList(cur, coords);
      }
      return cur;
  }
}

(double, double, double, double) _expandBoundsForParametricBox(
  (double, double, double, double) box,
  int gid,
  IrGeometry g,
  _EmitState st,
) {
  final (double x0, double x1) = _geomScalarBounds(
    gid,
    AnimatedProperty.positionX,
    g.params.isNotEmpty ? g.params[0] : 0.0,
    st,
    vec2Prop: AnimatedProperty.position,
    vec2Comp: 0,
  );
  final (double y0, double y1) = _geomScalarBounds(
    gid,
    AnimatedProperty.positionY,
    g.params.length > 1 ? g.params[1] : 0.0,
    st,
    vec2Prop: AnimatedProperty.position,
    vec2Comp: 1,
  );
  final (double _, double sxMax) = _geomScalarBounds(
    gid,
    AnimatedProperty.sizeX,
    g.params.length > 2 ? g.params[2] : 0.0,
    st,
  );
  final (double _, double syMax) = _geomScalarBounds(
    gid,
    AnimatedProperty.sizeY,
    g.params.length > 3 ? g.params[3] : 0.0,
    st,
  );
  if (g.kind == GeometryKind.rect) {
    final (double, double, double, double) b1 = _includeBoundsPt(box, x0, y0);
    return _includeBoundsPt(
      b1,
      x1 + math.max(0.0, sxMax),
      y1 + math.max(0.0, syMax),
    );
  }
  final (double, double, double, double) b1 =
      _includeBoundsPt(box, x0 - sxMax.abs(), y0 - syMax.abs());
  return _includeBoundsPt(b1, x1 + sxMax.abs(), y1 + syMax.abs());
}

double _maxStrokeWidthForPass(int paintId, _EmitState st) {
  final IrPaint p = st.doc.paints[paintId];
  if (p.style != CodecPaintStyle.stroke) return 0.0;
  double maxStroke = math.max(0.0, p.strokeWidth);
  final int? swTr = st.lookup(
    TrackTargetKind.paint,
    0,
    paintId,
    AnimatedProperty.strokeWidth,
  );
  if (swTr != null) {
    for (final IrKeyframe kf in st.tracks[swTr].keyframes) {
      maxStroke = math.max(maxStroke, kf.scalarValue.abs());
    }
  }
  return maxStroke;
}

(double, double, double, double) _expandBoundsForRepeaters(
  (double, double, double, double) box,
  IrNode leaf,
  _EmitState st,
) {
  (double, double, double, double) cur = box;
  for (final int fxId in leaf.effectIds) {
    if (fxId >= st.doc.effects.length) continue;
    final IrEffect fx = st.doc.effects[fxId];
    if (fx.kind != EffectKind.repeater || fx.params.length < 11) continue;
    final List<double> params = fx.params;
    final int copies = params[0].round().clamp(1, 32);
    final double off = params[1];
    final List<(double, double)> corners = <(double, double)>[
      (cur.$1, cur.$2),
      (cur.$3, cur.$2),
      (cur.$3, cur.$4),
      (cur.$1, cur.$4),
    ];
    for (int ci = 0; ci < copies; ci++) {
      final double idx = ci + off;
      final Affine2D repM = Affine2D.fromTransform(
        IrTransform(
          posX: params[2] * idx,
          posY: params[3] * idx,
          anchorX: params[4],
          anchorY: params[5],
          scaleX: math.pow(params[6], idx).toDouble(),
          scaleY: math.pow(params[7], idx).toDouble(),
          rotation: params[8] * idx,
        ),
      );
      for (final (double cx, double cy) in corners) {
        cur = _includeBoundsPt(
          cur,
          repM.a * cx + repM.c * cy + repM.tx,
          repM.b * cx + repM.d * cy + repM.ty,
        );
      }
    }
  }
  return cur;
}

List<double> _collectTransformSampleTimes(
  IrComposition comp,
  _DrawPass pass,
  _EmitState st,
) {
  final Set<double> sampleTimes = <double>{st.inPoint, st.outPoint};
  final double span = math.max(1.0, st.outPoint - st.inPoint);
  const int kUniformSamples = 48;
  for (int s = 0; s <= kUniformSamples; s++) {
    sampleTimes.add(st.inPoint + span * (s / kUniformSamples));
  }
  bool anyDynamic = false;
  for (final _AncestorStep step in pass.chain) {
    final IrNode n = comp.nodes[step.nodeIdx];
    if (n.motionPathGeometryId != null) anyDynamic = true;
    for (final AnimatedProperty prop in const <AnimatedProperty>[
      ..._kNodeTransformProps,
      AnimatedProperty.motionPathProgress,
    ]) {
      final int? tr = st.lookup(TrackTargetKind.node, 0, step.nodeIdx, prop);
      if (tr == null) continue;
      anyDynamic = true;
      for (final IrKeyframe kf in st.tracks[tr].keyframes) {
        sampleTimes.add(kf.frame);
      }
    }
  }
  return anyDynamic ? sampleTimes.toList() : <double>[st.inPoint];
}

(double, double) _geomScalarBounds(
  int gid,
  AnimatedProperty prop,
  double baseVal,
  _EmitState st, {
  AnimatedProperty? vec2Prop,
  int vec2Comp = 0,
}) {
  double lo = baseVal, hi = baseVal;
  void add(double v) {
    if (v < lo) lo = v;
    if (v > hi) hi = v;
  }

  final int? vTr = vec2Prop == null
      ? null
      : st.lookup(TrackTargetKind.geometry, 0, gid, vec2Prop);
  if (vTr != null) {
    for (final IrKeyframe kf in st.tracks[vTr].keyframes) {
      add(vec2Comp == 0 ? kf.vec2X : kf.vec2Y);
    }
  }
  final int? tr = st.lookup(TrackTargetKind.geometry, 0, gid, prop);
  if (tr != null) {
    for (final IrKeyframe kf in st.tracks[tr].keyframes) {
      add(kf.scalarValue);
    }
  }
  return (lo, hi);
}

Affine2D _evalNodeAffineAtFrame(
  int compIdx,
  int nodeIdx,
  IrNode node,
  double frame,
  _EmitState st,
) {
  final Affine2D motionM =
      _evalNodeMotionAtFrame(compIdx, nodeIdx, node, frame, st);

  final int? matTr = st.lookup(
    TrackTargetKind.node,
    compIdx,
    nodeIdx,
    AnimatedProperty.affineMatrix,
  );
  if (matTr != null) {
    final List<double> m = _evalMatTrackDart(st.tracks[matTr], frame);
    return motionM.multiply(Affine2D(m[0], m[1], m[2], m[3], m[4], m[5]));
  }

  final IrTransform tf = node.transform;
  if (tf.affineMatrix != null && tf.affineMatrix!.length == 6) {
    final List<double> m = tf.affineMatrix!;
    return motionM.multiply(Affine2D(m[0], m[1], m[2], m[3], m[4], m[5]));
  }

  return motionM.multiply(
    _evalNodeTrsAffineAtFrame(
        (compIdx: compIdx, nodeIdx: nodeIdx), tf, frame, st),
  );
}

Affine2D _evalNodeMotionAtFrame(
  int compIdx,
  int nodeIdx,
  IrNode node,
  double frame,
  _EmitState st,
) {
  final int? mpGid = node.motionPathGeometryId;
  if (mpGid == null || mpGid < 0 || mpGid >= st.doc.geometries.length) {
    return Affine2D.identity;
  }
  final int? mpTr = st.lookup(
    TrackTargetKind.node,
    compIdx,
    nodeIdx,
    AnimatedProperty.motionPathProgress,
  );
  if (mpTr == null) return Affine2D.identity;
  final double prog =
      _evalScalarTrackDart(st.tracks[mpTr], frame).clamp(0.0, 1.0);
  return _sampleMotionPathDart(
    st.doc.geometries[mpGid],
    prog,
    node.motionAutoOrient,
    st,
  );
}

(double, double) _evalNodePairPropAtFrame(
  ({int compIdx, int nodeIdx, double frame}) ref,
  ({
    AnimatedProperty vec2Prop,
    AnimatedProperty? xProp,
    AnimatedProperty? yProp,
  }) props,
  (double, double) fallback,
  _EmitState st,
) {
  final int? vTr =
      st.lookup(TrackTargetKind.node, ref.compIdx, ref.nodeIdx, props.vec2Prop);
  if (vTr != null) return _evalVec2TrackDart(st.tracks[vTr], ref.frame);
  double x = fallback.$1;
  double y = fallback.$2;
  if (props.xProp != null) {
    final int? xTr =
        st.lookup(TrackTargetKind.node, ref.compIdx, ref.nodeIdx, props.xProp!);
    if (xTr != null) x = _evalScalarTrackDart(st.tracks[xTr], ref.frame);
  }
  if (props.yProp != null) {
    final int? yTr =
        st.lookup(TrackTargetKind.node, ref.compIdx, ref.nodeIdx, props.yProp!);
    if (yTr != null) y = _evalScalarTrackDart(st.tracks[yTr], ref.frame);
  }
  return (x, y);
}

double _evalNodeScalarAtFrame(
  ({int compIdx, int nodeIdx, double frame}) ref,
  AnimatedProperty prop,
  double fallback,
  _EmitState st,
) {
  final int? tr =
      st.lookup(TrackTargetKind.node, ref.compIdx, ref.nodeIdx, prop);
  return tr != null ? _evalScalarTrackDart(st.tracks[tr], ref.frame) : fallback;
}

Affine2D _evalNodeTrsAffineAtFrame(
  ({int compIdx, int nodeIdx}) target,
  IrTransform tf,
  double frame,
  _EmitState st,
) {
  final ({int compIdx, int nodeIdx, double frame}) ref =
      (compIdx: target.compIdx, nodeIdx: target.nodeIdx, frame: frame);
  final (double posX, double posY) = _evalNodePairPropAtFrame(
    ref,
    (
      vec2Prop: AnimatedProperty.position,
      xProp: AnimatedProperty.positionX,
      yProp: AnimatedProperty.positionY,
    ),
    (tf.posX, tf.posY),
    st,
  );
  final (double ancX, double ancY) = _evalNodePairPropAtFrame(
    ref,
    (vec2Prop: AnimatedProperty.anchor, xProp: null, yProp: null),
    (tf.anchorX, tf.anchorY),
    st,
  );
  final (double sclX, double sclY) = _evalNodePairPropAtFrame(
    ref,
    (
      vec2Prop: AnimatedProperty.scale,
      xProp: AnimatedProperty.scaleX,
      yProp: AnimatedProperty.scaleY,
    ),
    (tf.scaleX, tf.scaleY),
    st,
  );
  final double rot =
      _evalNodeScalarAtFrame(ref, AnimatedProperty.rotation, tf.rotation, st);
  final double sk =
      _evalNodeScalarAtFrame(ref, AnimatedProperty.skew, tf.skew, st);
  final double ska =
      _evalNodeScalarAtFrame(ref, AnimatedProperty.skewAxis, tf.skewAxis, st);

  Affine2D local = Affine2D.translate(posX, posY);
  if (rot.abs() > 1e-6) local = local.multiply(Affine2D.rotate(rot));
  if (sk.abs() > 1e-6) {
    final double ang = ska - math.pi / 2.0;
    local = local
        .multiply(Affine2D.rotate(ang))
        .multiply(Affine2D(1.0, 0.0, math.tan(sk), 1.0, 0.0, 0.0))
        .multiply(Affine2D.rotate(-ang));
  }
  if ((sclX - 1.0).abs() > 1e-6 || (sclY - 1.0).abs() > 1e-6) {
    local = local.multiply(Affine2D.scale(sclX, sclY));
  }
  if (ancX.abs() > 1e-6 || ancY.abs() > 1e-6) {
    local = local.multiply(Affine2D.translate(-ancX, -ancY));
  }
  return local;
}

Affine2D? _tryStaticNodeAffine(
  int compIdx,
  int nodeIdx,
  IrNode node,
  _EmitState st,
) {
  if (node.motionPathGeometryId != null &&
      st.lookup(
            TrackTargetKind.node,
            compIdx,
            nodeIdx,
            AnimatedProperty.motionPathProgress,
          ) !=
          null) {
    return null;
  }
  for (final AnimatedProperty p in _kNodeTransformProps) {
    final int? tr = st.lookup(TrackTargetKind.node, compIdx, nodeIdx, p);
    if (tr != null && st.tracks[tr].keyframes.length > 1) {
      return null;
    }
  }
  return _evalNodeAffineAtFrame(compIdx, nodeIdx, node, st.inPoint, st);
}

Affine2D? _invertAffine(Affine2D m) {
  final double det = m.a * m.d - m.b * m.c;
  if (!det.isFinite || det.abs() < 1e-7) return null;
  final double inv = 1.0 / det;
  final double ia = m.d * inv;
  final double ib = -m.b * inv;
  final double ic = -m.c * inv;
  final double id = m.a * inv;
  return Affine2D(
    ia,
    ib,
    ic,
    id,
    -(ia * m.tx + ic * m.ty),
    -(ib * m.tx + id * m.ty),
  );
}

// ---------------------------------------------------------------------------
// Dart-side track & path evaluators (for exact compile-time tile AABBs)
// ---------------------------------------------------------------------------

(IrKeyframe a, IrKeyframe b, double t)? _findKeyframeSegment(
  List<IrKeyframe> kfs,
  double f,
) {
  for (int i = 0; i + 1 < kfs.length; i++) {
    final IrKeyframe a = kfs[i];
    final IrKeyframe b = kfs[i + 1];
    if (f < b.frame) return (a, b, _evalSegTDart(a, b, f));
  }
  return null;
}

double _evalScalarTrackDart(IrTrack track, double f) {
  final List<IrKeyframe> kfs = track.keyframes;
  if (kfs.isEmpty) return 0.0;
  if (f <= kfs.first.frame) return kfs.first.scalarValue;
  if (f >= kfs.last.frame) return kfs.last.scalarValue;
  final (IrKeyframe a, IrKeyframe b, double t)? seg =
      _findKeyframeSegment(kfs, f);
  return seg != null
      ? seg.$1.scalarValue + (seg.$2.scalarValue - seg.$1.scalarValue) * seg.$3
      : kfs.last.scalarValue;
}

(double, double) _evalVec2TrackDart(IrTrack track, double f) {
  final List<IrKeyframe> kfs = track.keyframes;
  if (kfs.isEmpty) return (0.0, 0.0);
  if (f <= kfs.first.frame) return (kfs.first.vec2X, kfs.first.vec2Y);
  if (f >= kfs.last.frame) return (kfs.last.vec2X, kfs.last.vec2Y);
  final (IrKeyframe a, IrKeyframe b, double t)? seg =
      _findKeyframeSegment(kfs, f);
  return seg != null
      ? _interpVec2Dart(seg.$1, seg.$2, seg.$3)
      : (kfs.last.vec2X, kfs.last.vec2Y);
}

(double, double) _interpVec2Dart(IrKeyframe a, IrKeyframe b, double t) {
  if (a.hasSpatialTangents) {
    final double u = 1.0 - t;
    final double p1x = a.vec2X + a.spatialOutX;
    final double p1y = a.vec2Y + a.spatialOutY;
    final double p2x = b.vec2X + a.spatialInX;
    final double p2y = b.vec2Y + a.spatialInY;
    return (
      u * u * u * a.vec2X +
          3 * u * u * t * p1x +
          3 * u * t * t * p2x +
          t * t * t * b.vec2X,
      u * u * u * a.vec2Y +
          3 * u * u * t * p1y +
          3 * u * t * t * p2y +
          t * t * t * b.vec2Y,
    );
  }
  return (
    a.vec2X + (b.vec2X - a.vec2X) * t,
    a.vec2Y + (b.vec2Y - a.vec2Y) * t,
  );
}

List<double> _evalMatTrackDart(IrTrack track, double f) {
  final List<IrKeyframe> kfs = track.keyframes;
  const List<double> id = <double>[1, 0, 0, 1, 0, 0];
  if (kfs.isEmpty) return id;
  if (f <= kfs.first.frame) return kfs.first.floatListValue ?? id;
  if (f >= kfs.last.frame) return kfs.last.floatListValue ?? id;
  final (IrKeyframe a, IrKeyframe b, double t)? seg =
      _findKeyframeSegment(kfs, f);
  if (seg == null) return kfs.last.floatListValue ?? id;
  final List<double> ma = seg.$1.floatListValue ?? id;
  final List<double> mb = seg.$2.floatListValue ?? id;
  return List<double>.generate(
    6,
    (int k) => ma[k] + (mb[k] - ma[k]) * seg.$3,
  );
}

double _evalSegTDart(IrKeyframe a, IrKeyframe b, double f) {
  if (a.interpolation == InterpolationMode.hold) return 0.0;
  final double span = math.max(1e-5, b.frame - a.frame);
  final double raw = ((f - a.frame) / span).clamp(0.0, 1.0);
  if (a.interpolation != InterpolationMode.cubicBezier) return raw;
  if (raw <= 0.0) return 0.0;
  if (raw >= 1.0) return 1.0;
  final double cx = 3.0 * a.easingX1;
  final double bx = 3.0 * (a.easingX2 - a.easingX1) - cx;
  final double ax = 1.0 - cx - bx;
  final double cy = 3.0 * a.easingY1;
  final double by = 3.0 * (a.easingY2 - a.easingY1) - cy;
  final double ay = 1.0 - cy - by;
  double t = raw;
  for (int i = 0; i < 8; i++) {
    final double ex = ((ax * t + bx) * t + cx) * t - raw;
    final double dx = (3.0 * ax * t + 2.0 * bx) * t + cx;
    if (dx.abs() < 1e-5) break;
    t = (t - ex / dx).clamp(0.0, 1.0);
  }
  return ((ay * t + by) * t + cy) * t;
}

({List<((double, double), (double, double), double)> segs, double totalLen})
    _collectMotionPathSegs(IrGeometry g, double tol, int maxSubdivs) {
  final List<List<(double, double)>> subpaths =
      _flattenPath(g.verbs, g.coordinates, tol, maxSubdivs);
  final List<((double, double), (double, double), double)> segs =
      <((double, double), (double, double), double)>[];
  double totalLen = 0.0;
  for (final List<(double, double)> poly in subpaths) {
    for (int i = 0; i + 1 < poly.length; i++) {
      final (double x0, double y0) = poly[i];
      final (double x1, double y1) = poly[i + 1];
      final double len =
          math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
      if (len > 1e-5) {
        segs.add(((x0, y0), (x1, y1), len));
        totalLen += len;
      }
    }
  }
  return (segs: segs, totalLen: totalLen);
}

(double px, double py, double dx, double dy) _sampleMotionSegsAt(
  List<((double, double), (double, double), double)> segs,
  double target,
) {
  double acc = 0.0;
  for (int si = 0; si < segs.length; si++) {
    final ((double, double) a, (double, double) b, double len) = segs[si];
    if (target <= acc + len || si == segs.length - 1) {
      final double frac = ((target - acc) / len).clamp(0.0, 1.0);
      return (
        a.$1 + (b.$1 - a.$1) * frac,
        a.$2 + (b.$2 - a.$2) * frac,
        (b.$1 - a.$1) / len,
        (b.$2 - a.$2) / len,
      );
    }
    acc += len;
  }
  return (segs.first.$1.$1, segs.first.$1.$2, 1.0, 0.0);
}

Affine2D _sampleMotionPathDart(
  IrGeometry g,
  double progress,
  bool autoOrient,
  _EmitState st,
) {
  final ({
    List<((double, double), (double, double), double)> segs,
    double totalLen,
  }) path = _collectMotionPathSegs(
    g,
    math.min(st.effectiveTolerance, 0.5),
    st.options.maxSubdivisionsPerCurve,
  );
  if (path.segs.isEmpty || path.totalLen <= 1e-5) return Affine2D.identity;
  final (double px, double py, double dx, double dy) =
      _sampleMotionSegsAt(path.segs, progress * path.totalLen);
  return autoOrient
      ? Affine2D(dx, dy, -dy, dx, px, py)
      : Affine2D.translate(px, py);
}
