// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'animation_evaluator.dart';

/// 2x3 column-major 2D affine matrix `(a, b, c, d, tx, ty)`.
typedef _Mat2D = (double, double, double, double, double, double);

/// Decomposed 2D affine transform `(x, y, sx, sy, rot, skew)`.
typedef _Decomposed2D = ({
  double x,
  double y,
  double sx,
  double sy,
  double rot,
  double skew,
});

const _Mat2D _kIdentityMat2D = (1.0, 0.0, 0.0, 1.0, 0.0, 0.0);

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

/// Computes the 2x3 local affine matrix `(a, b, c, d, tx, ty)` for [st] from
/// its TRS+skew+anchor fields.
_Mat2D _nodeStateLocalAffine(EvaluatedNodeState st) {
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

/// Returns [st]'s explicit affine matrix if valid, else its TRS local affine.
_Mat2D _nodeStateEffectiveLocalAffine(EvaluatedNodeState st) {
  final Float32List? am = st.affineMatrix;
  if (am != null && am.length == 6) {
    return (am[0], am[1], am[2], am[3], am[4], am[5]);
  }
  return _nodeStateLocalAffine(st);
}

_Mat2D _readMat2D(Float64List buf, int nodeIdx) {
  final int o = nodeIdx * 6;
  return (buf[o], buf[o + 1], buf[o + 2], buf[o + 3], buf[o + 4], buf[o + 5]);
}

_Mat2D? _invert2D(_Mat2D m, {double detEps = 1e-8}) {
  final (double a, double b, double c, double d, double tx, double ty) = m;
  final double det = a * d - b * c;
  if (det.abs() < detEps) return null;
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

_Mat2D _mul2D(_Mat2D m0, _Mat2D m1) => (
      m0.$1 * m1.$1 + m0.$3 * m1.$2,
      m0.$2 * m1.$1 + m0.$4 * m1.$2,
      m0.$1 * m1.$3 + m0.$3 * m1.$4,
      m0.$2 * m1.$3 + m0.$4 * m1.$4,
      m0.$1 * m1.$5 + m0.$3 * m1.$6 + m0.$5,
      m0.$2 * m1.$5 + m0.$4 * m1.$6 + m0.$6,
    );

(double, double) _transformPoint2D(_Mat2D m, double x, double y) =>
    (m.$1 * x + m.$3 * y + m.$5, m.$2 * x + m.$4 * y + m.$6);

_Decomposed2D _decompose2D(_Mat2D m) {
  final (double a, double b, double c, double d, double tx, double ty) = m;
  final double rot = math.atan2(b, a);
  final double denom = a * a + b * b;
  final double sx = math.sqrt(denom);
  final double sy = sx == 0.0 ? 0.0 : (a * d - c * b) / sx;
  final double skew = math.atan2(a * c + b * d, denom);
  return (x: tx, y: ty, sx: sx, sy: sy, rot: rot, skew: skew);
}

_Mat2D _compose2D(_Decomposed2D d) {
  final double cs = d.rot == 0.0 ? 1.0 : math.cos(d.rot);
  final double sn = d.rot == 0.0 ? 0.0 : math.sin(d.rot);
  final double a = cs * d.sx;
  final double b = sn * d.sx;
  double c = -sn * d.sy;
  double dd = cs * d.sy;
  if (d.skew != 0.0) {
    c = a * d.skew + c;
    dd = b * d.skew + dd;
  }
  return (a, b, c, dd, d.x, d.y);
}

_Mat2D _rotMat2D(double rot) =>
    _compose2D((x: 0.0, y: 0.0, sx: 1.0, sy: 1.0, rot: rot, skew: 0.0));

double _wrapAngle(double from, double to) {
  double diff = (to - from) % (math.pi * 2.0);
  if (diff > math.pi) diff -= math.pi * 2.0;
  if (diff < -math.pi) diff += math.pi * 2.0;
  return diff;
}

/// Blends two 2x3 affine matrices [m0] -> [m1] at factor [w] using exact
/// QR/polar shear decomposition with shortest-arc rotation interpolation so
/// crossfades never shrink or collapse under large angles.
_Mat2D _blendAffine2D(_Mat2D m0, _Mat2D m1, double w) {
  final (double a0, double b0, double c0, double d0, double tx0, double ty0) =
      m0;
  final (double a1, double b1, double c1, double d1, double tx1, double ty1) =
      m1;
  if (w <= 1e-6) return m0;
  if (w >= 1.0 - 1e-6) return m1;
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
  return (a, b, c, d, tx0 + (tx1 - tx0) * w, ty0 + (ty1 - ty0) * w);
}

double _blendScalar(double base, double target, double mix) =>
    (mix - 1.0).abs() < 1e-4 ? target : base + (target - base) * mix;

int _lerpArgb(int a, int b, double t) {
  final int aa = (a >>> 24) & 0xFF;
  final int ar = (a >>> 16) & 0xFF;
  final int ag = (a >>> 8) & 0xFF;
  final int ab = a & 0xFF;
  final int ba = (b >>> 24) & 0xFF;
  final int br = (b >>> 16) & 0xFF;
  final int bg = (b >>> 8) & 0xFF;
  final int bb = b & 0xFF;
  final int oa = (aa + (ba - aa) * t).round().clamp(0, 255);
  final int or = (ar + (br - ar) * t).round().clamp(0, 255);
  final int og = (ag + (bg - ag) * t).round().clamp(0, 255);
  final int ob = (ab + (bb - ab) * t).round().clamp(0, 255);
  return (oa << 24) | (or << 16) | (og << 8) | ob;
}

int _sampleGradientColorAt(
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

typedef _PathVisitor = ({
  _Mat2D mat,
  Float32List coords,
  void Function(double x, double y, bool isMove) onPoint,
});

/// Flattens a path `(verbs, coords)` transformed by [mat] into world-space
/// points, invoking [onPoint] for every move (`isMove: true`) and segment
/// endpoint (`isMove: false`).
void _visitWorldPath(
  Uint8List verbs,
  Float32List coords,
  _Mat2D mat,
  void Function(double x, double y, bool isMove) onPoint,
) {
  final _PathVisitor visitor = (mat: mat, coords: coords, onPoint: onPoint);
  double cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0;
  int ci = 0;
  for (int vi = 0; vi < verbs.length; vi++) {
    switch (verbs[vi]) {
      case PathVerb.moveTo:
        if (ci + 2 <= coords.length) {
          (cx, cy) = _transformPoint2D(mat, coords[ci], coords[ci + 1]);
          sx = cx;
          sy = cy;
          onPoint(cx, cy, true);
        }
        ci += 2;
      case PathVerb.lineTo:
        if (ci + 2 <= coords.length) {
          (cx, cy) = _transformPoint2D(mat, coords[ci], coords[ci + 1]);
          onPoint(cx, cy, false);
        }
        ci += 2;
      case PathVerb.quadTo:
        if (ci + 4 <= coords.length) {
          (cx, cy) = _emitQuadSegments(visitor, ci, (cx, cy));
        }
        ci += 4;
      case PathVerb.cubicTo:
        if (ci + 6 <= coords.length) {
          (cx, cy) = _emitCubicSegments(visitor, ci, (cx, cy));
        }
        ci += 6;
      case PathVerb.close:
        onPoint(sx, sy, false);
        cx = sx;
        cy = sy;
    }
  }
}

(double, double) _emitQuadSegments(
  _PathVisitor v,
  int ci,
  (double, double) cur,
) {
  final (double cx, double cy) = cur;
  final (double qx, double qy) =
      _transformPoint2D(v.mat, v.coords[ci], v.coords[ci + 1]);
  final (double x2, double y2) =
      _transformPoint2D(v.mat, v.coords[ci + 2], v.coords[ci + 3]);
  for (int s = 1; s <= 12; s++) {
    final double t = s / 12;
    final double mt = 1.0 - t;
    v.onPoint(
      mt * mt * cx + 2.0 * mt * t * qx + t * t * x2,
      mt * mt * cy + 2.0 * mt * t * qy + t * t * y2,
      false,
    );
  }
  return (x2, y2);
}

(double, double) _emitCubicSegments(
  _PathVisitor v,
  int ci,
  (double, double) cur,
) {
  final (double cx, double cy) = cur;
  final (double x1, double y1) =
      _transformPoint2D(v.mat, v.coords[ci], v.coords[ci + 1]);
  final (double x2, double y2) =
      _transformPoint2D(v.mat, v.coords[ci + 2], v.coords[ci + 3]);
  final (double x3, double y3) =
      _transformPoint2D(v.mat, v.coords[ci + 4], v.coords[ci + 5]);
  for (int s = 1; s <= 16; s++) {
    final double t = s / 16;
    final double mt = 1.0 - t;
    final double mt2 = mt * mt;
    final double t2 = t * t;
    v.onPoint(
      mt2 * mt * cx + 3.0 * mt2 * t * x1 + 3.0 * mt * t2 * x2 + t2 * t * x3,
      mt2 * mt * cy + 3.0 * mt2 * t * y1 + 3.0 * mt * t2 * y2 + t2 * t * y3,
      false,
    );
  }
  return (x3, y3);
}
