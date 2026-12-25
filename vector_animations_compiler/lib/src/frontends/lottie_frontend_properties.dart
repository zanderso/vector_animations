// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'lottie_frontend.dart';

typedef _EasingSpec = ({
  InterpolationMode mode,
  double x1,
  double y1,
  double x2,
  double y2,
});

typedef _RawKeyframeEntry = ({
  int index,
  double frame,
  Object? src,
  Map<String, Object?> item,
});

typedef _AutoOrientTracks = ({
  IrTrack? posTrack,
  IrTrack? posXTrack,
  IrTrack? posYTrack,
  IrTrack? rotTrack,
});

typedef _TrackTarget = ({
  TrackTargetKind kind,
  int id,
  int compIdx,
});

sealed class _PropKeyframeSample {
  const _PropKeyframeSample();
}

final class _PropKeyframeEmpty extends _PropKeyframeSample {
  const _PropKeyframeEmpty();
}

final class _PropKeyframeSingle extends _PropKeyframeSample {
  const _PropKeyframeSingle(this.src);
  final Object? src;
}

final class _PropKeyframeSpan extends _PropKeyframeSample {
  const _PropKeyframeSpan({
    required this.aSrc,
    required this.bSrc,
    required this.aItem,
    required this.t0,
    required this.t1,
  });

  final Object? aSrc;
  final Object? bSrc;
  final Map<String, Object?> aItem;
  final double t0;
  final double t1;
}

sealed class _TrackSample {
  const _TrackSample();
}

final class _TrackSampleEmpty extends _TrackSample {
  const _TrackSampleEmpty();
}

final class _TrackSampleKeyframe extends _TrackSample {
  const _TrackSampleKeyframe(this.kf);
  final IrKeyframe kf;
}

final class _TrackSampleSpan extends _TrackSample {
  const _TrackSampleSpan({
    required this.a,
    required this.b,
    required this.u,
  });

  final IrKeyframe a;
  final IrKeyframe b;

  /// Eased interpolation parameter in `[0, 1]`, or `null` for hold keyframes.
  final double? u;
}

// ---------------------------------------------------------------------------
// Raw Lottie keyframe & easing helpers
// ---------------------------------------------------------------------------

Object? _rawKeyframeSrc(List<Object?> rawKfs, int i) {
  final Map<String, Object?> item = rawKfs[i]! as Map<String, Object?>;
  final Object? s = item['s'];
  if (s != null) return s;
  if (i > 0 && rawKfs[i - 1] is Map<String, Object?>) {
    return (rawKfs[i - 1]! as Map<String, Object?>)['e'];
  }
  return null;
}

List<Object?>? _animatedRawKeyframes(Object? rawProp) {
  if (rawProp is! Map<String, Object?> ||
      !_isAnimatedProp(rawProp) ||
      rawProp['k'] is! List<Object?>) {
    return null;
  }
  return rawProp['k']! as List<Object?>;
}

Iterable<_RawKeyframeEntry> _iterRawKeyframes(
  List<Object?> rawKfs, {
  bool allowPrevNullFallback = false,
}) sync* {
  for (int i = 0; i < rawKfs.length; i++) {
    final Object? item = rawKfs[i];
    if (item is! Map<String, Object?>) continue;
    final Object? src = _rawKeyframeSrc(rawKfs, i);
    if (src == null) {
      if (!allowPrevNullFallback ||
          i == 0 ||
          rawKfs[i - 1] is! Map<String, Object?>) {
        continue;
      }
    }
    yield (
      index: i,
      frame: _num(item['t'], 0.0),
      src: src,
      item: item,
    );
  }
}

_PropKeyframeSample _findPropKeyframeSpan(List<Object?> kfs, double frame) {
  double? prevT;
  Object? prevSrc;
  Map<String, Object?>? prevItem;
  for (int i = 0; i < kfs.length; i++) {
    final Object? item = kfs[i];
    if (item is! Map<String, Object?>) continue;
    final double t = _num(item['t'], 0.0);
    final Object? src = _rawKeyframeSrc(kfs, i);
    if (prevT == null) {
      if (frame <= t) return _PropKeyframeSingle(src);
    } else if (frame <= t) {
      return _PropKeyframeSpan(
        aSrc: prevSrc,
        bSrc: src,
        aItem: prevItem!,
        t0: prevT,
        t1: t,
      );
    }
    prevT = t;
    prevSrc = src;
    prevItem = item;
  }
  return prevT == null
      ? const _PropKeyframeEmpty()
      : _PropKeyframeSingle(prevSrc);
}

double? _evalRawEasingU(
  Map<String, Object?> item,
  double frame,
  double t0,
  double t1, {
  int axis = 0,
}) {
  final _EasingSpec e = _parseEasingSpec(item, axis: axis);
  if (e.mode == InterpolationMode.hold) return null;
  final double span = t1 - t0;
  final double u = span > 1e-6 ? ((frame - t0) / span).clamp(0.0, 1.0) : 0.0;
  return e.mode == InterpolationMode.cubicBezier
      ? sampleCubicEasingCurve(u, e.x1, e.y1, e.x2, e.y2)
      : u;
}

_TrackSample _sampleTrackSegment(List<IrKeyframe> kfs, double frame) {
  if (kfs.isEmpty) return const _TrackSampleEmpty();
  if (frame <= kfs.first.frame) return _TrackSampleKeyframe(kfs.first);
  if (frame >= kfs.last.frame) return _TrackSampleKeyframe(kfs.last);
  for (int i = 0; i + 1 < kfs.length; i++) {
    final IrKeyframe a = kfs[i];
    final IrKeyframe b = kfs[i + 1];
    if (frame > b.frame) continue;
    if (a.interpolation == InterpolationMode.hold) {
      return _TrackSampleSpan(a: a, b: b, u: null);
    }
    final double span = b.frame - a.frame;
    double u = span > 1e-6 ? ((frame - a.frame) / span).clamp(0.0, 1.0) : 0.0;
    if (a.interpolation == InterpolationMode.cubicBezier) {
      u = sampleCubicEasingCurve(
        u,
        a.easingX1,
        a.easingY1,
        a.easingX2,
        a.easingY2,
      );
    }
    return _TrackSampleSpan(a: a, b: b, u: u);
  }
  return _TrackSampleKeyframe(kfs.last);
}

// ---------------------------------------------------------------------------
// Animated Lottie property sampling
// ---------------------------------------------------------------------------

T _sampleAnimatedProp<T>(
  Map<String, Object?>? prop,
  double frame,
  T fallback, {
  required T Function(Object? raw) parse,
  required T Function(T a, T b, double u) lerp,
}) {
  if (prop == null) return fallback;
  final List<Object?>? rawKfs = _animatedRawKeyframes(prop);
  if (rawKfs == null) return parse(_staticPropValue(prop));
  switch (_findPropKeyframeSpan(rawKfs, frame)) {
    case _PropKeyframeEmpty():
      return fallback;
    case _PropKeyframeSingle(:final Object? src):
      return parse(src);
    case _PropKeyframeSpan(
        :final Object? aSrc,
        :final Object? bSrc,
        :final Map<String, Object?> aItem,
        :final double t0,
        :final double t1,
      ):
      final T a = parse(aSrc);
      final double? u = _evalRawEasingU(aItem, frame, t0, t1);
      return u == null ? a : lerp(a, parse(bSrc), u);
  }
}

double _sampleAnimatedScalar(
  Map<String, Object?>? prop,
  double frame,
  double fallback,
) =>
    _sampleAnimatedProp<double>(
      prop,
      frame,
      fallback,
      parse: (Object? src) => _extractFirstNum(src, fallback),
      lerp: (double a, double b, double u) => a + (b - a) * u,
    );

(double, double) _sampleAnimatedVec2(
  Map<String, Object?>? prop,
  double frame,
  double fallbackX,
  double fallbackY,
) {
  if (prop == null) return (fallbackX, fallbackY);
  if (_isSplitVec2(prop)) {
    final Object? rawX = prop['x'];
    final Object? rawY = prop['y'];
    return (
      rawX is Map<String, Object?>
          ? _sampleAnimatedScalar(rawX, frame, fallbackX)
          : _staticScalar(rawX, fallbackX),
      rawY is Map<String, Object?>
          ? _sampleAnimatedScalar(rawY, frame, fallbackY)
          : _staticScalar(rawY, fallbackY),
    );
  }
  final List<Object?>? rawKfs = _animatedRawKeyframes(prop);
  if (rawKfs == null) return _staticVec2(prop, fallbackX, fallbackY);
  return switch (_findPropKeyframeSpan(rawKfs, frame)) {
    _PropKeyframeEmpty() => (fallbackX, fallbackY),
    _PropKeyframeSingle(:final Object? src) =>
      _extractVec2(src, fallbackX, fallbackY),
    final _PropKeyframeSpan span => _lerpVec2Span(
        span,
        frame,
        (fallbackX, fallbackY),
      ),
  };
}

(double, double) _lerpVec2Span(
  _PropKeyframeSpan span,
  double frame,
  (double, double) fallback,
) {
  final (double fx, double fy) = fallback;
  final (double ax, double ay) = _extractVec2(span.aSrc, fx, fy);
  final double? ux =
      _evalRawEasingU(span.aItem, frame, span.t0, span.t1, axis: 0);
  final double? uy =
      _evalRawEasingU(span.aItem, frame, span.t0, span.t1, axis: 1);
  if (ux == null && uy == null) return (ax, ay);
  final (double bx, double by) = _extractVec2(span.bSrc, fx, fy);
  return (
    ux == null ? ax : ax + (bx - ax) * ux,
    uy == null ? ay : ay + (by - ay) * uy,
  );
}

int _sampleAnimatedColor(
  Map<String, Object?>? prop,
  double frame,
  int fallback,
) =>
    _sampleAnimatedProp<int>(
      prop,
      frame,
      fallback,
      parse: (Object? src) => _colorFromArray(src, fallback),
      lerp: _lerpArgbColor,
    );

int _lerpArgbColor(int a, int b, double u) {
  int ch(int sh) {
    final int ca = (a >>> sh) & 0xFF;
    final int cb = (b >>> sh) & 0xFF;
    return (ca + (cb - ca) * u).round().clamp(0, 255);
  }

  return (ch(24) << 24) | (ch(16) << 16) | (ch(8) << 8) | ch(0);
}

double _maxScalarKeyframe(Map<String, Object?> prop, double fallback) {
  double maxV = fallback;
  final Object? rawK = prop['k'];
  if (rawK is! List<Object?>) return maxV;
  for (final _RawKeyframeEntry kf in _iterRawKeyframes(rawK)) {
    final double v = _extractFirstNum(kf.src, fallback);
    if (v > maxV) maxV = v;
  }
  return maxV;
}

// ---------------------------------------------------------------------------
// IR track & geometry sampling
// ---------------------------------------------------------------------------

bool _isGeometryAnimated(int gid, _LottieContext ctx) {
  if (gid < 0 || gid >= ctx.doc.geometries.length) return false;
  if (ctx.doc.geometries[gid].kind == GeometryKind.morphPath) return true;
  return ctx.anim.tracks.any(
    (IrTrack t) =>
        t.targetKind == TrackTargetKind.geometry && t.targetId == gid,
  );
}

void _collectGeometryTrackKnots(
  int gid,
  _LottieContext ctx,
  Set<double> knots,
) {
  for (final IrTrack t in ctx.anim.tracks) {
    if (t.targetKind != TrackTargetKind.geometry || t.targetId != gid) {
      continue;
    }
    for (final IrKeyframe kf in t.keyframes) {
      knots.add(kf.frame);
    }
  }
}

void _removeGeometryTracks(int gid, _LottieContext ctx) {
  ctx.anim.tracks.removeWhere(
    (IrTrack t) =>
        t.targetKind == TrackTargetKind.geometry && t.targetId == gid,
  );
}

double _evalScalarTrackAt(IrTrack tr, double frame, double fallback) =>
    switch (_sampleTrackSegment(tr.keyframes, frame)) {
      _TrackSampleEmpty() => fallback,
      _TrackSampleKeyframe(:final IrKeyframe kf) => kf.scalarValue,
      _TrackSampleSpan(
        :final IrKeyframe a,
        :final IrKeyframe b,
        :final double? u,
      ) =>
        u == null
            ? a.scalarValue
            : a.scalarValue + (b.scalarValue - a.scalarValue) * u,
    };

(double, double) _evalVec2TrackAt(
  IrTrack tr,
  double frame,
  double fx,
  double fy,
) =>
    _evalVec2KeyframesAt(tr.keyframes, frame, fx, fy);

(double, double) _evalVec2KeyframesAt(
  List<IrKeyframe> kfs,
  double frame,
  double fx,
  double fy,
) =>
    switch (_sampleTrackSegment(kfs, frame)) {
      _TrackSampleEmpty() => (fx, fy),
      _TrackSampleKeyframe(:final IrKeyframe kf) => (kf.vec2X, kf.vec2Y),
      _TrackSampleSpan(
        :final IrKeyframe a,
        :final IrKeyframe b,
        :final double? u,
      ) =>
        _evalVec2Span(a, b, u),
    };

(double, double) _evalVec2Span(IrKeyframe a, IrKeyframe b, double? u) {
  if (u == null) return (a.vec2X, a.vec2Y);
  if (a.hasSpatialTangents) {
    final double mu = 1.0 - u;
    final double c1x = a.vec2X + a.spatialOutX;
    final double c1y = a.vec2Y + a.spatialOutY;
    final double c2x = b.vec2X + a.spatialInX;
    final double c2y = b.vec2Y + a.spatialInY;
    return (
      mu * mu * mu * a.vec2X +
          3 * mu * mu * u * c1x +
          3 * mu * u * u * c2x +
          u * u * u * b.vec2X,
      mu * mu * mu * a.vec2Y +
          3 * mu * mu * u * c1y +
          3 * mu * u * u * c2y +
          u * u * u * b.vec2Y,
    );
  }
  return (
    a.vec2X + (b.vec2X - a.vec2X) * u,
    a.vec2Y + (b.vec2Y - a.vec2Y) * u,
  );
}

List<double>? _evalFloatListTrackAt(IrTrack tr, double frame) =>
    switch (_sampleTrackSegment(tr.keyframes, frame)) {
      _TrackSampleEmpty() => null,
      _TrackSampleKeyframe(:final IrKeyframe kf) => kf.floatListValue,
      _TrackSampleSpan(
        :final IrKeyframe a,
        :final IrKeyframe b,
        :final double? u,
      ) =>
        _evalFloatListSpan(a, b, u),
    };

List<double>? _evalFloatListSpan(IrKeyframe a, IrKeyframe b, double? u) {
  final List<double>? av = a.floatListValue;
  final List<double>? bv = b.floatListValue;
  if (av == null) return bv;
  if (bv == null || u == null) return av;
  final int n = math.min(av.length, bv.length);
  return List<double>.generate(
    n,
    (int idx) => av[idx] + (bv[idx] - av[idx]) * u,
  );
}

/// Evaluates geometry [gid] (static path, morphPath, or animated parametric
/// primitive) at composition [frame].
IrGeometry _sampleGeometryAtFrame(int gid, double frame, _LottieContext ctx) {
  final IrGeometry base = ctx.doc.geometries[gid];
  final List<IrTrack> tracks = ctx.anim.tracks
      .where(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.geometry && t.targetId == gid,
      )
      .toList();
  if (tracks.isEmpty) return base;

  if (base.kind == GeometryKind.morphPath ||
      base.kind == GeometryKind.staticPath) {
    return _samplePathGeometryAtFrame(base, tracks, frame);
  }

  final List<double> p = List<double>.of(base.params);
  for (final IrTrack tr in tracks) {
    _applyGeometryParamTrack(base.kind, tr, frame, p);
  }
  return IrGeometry(kind: base.kind, fillRule: base.fillRule, params: p);
}

IrGeometry _samplePathGeometryAtFrame(
  IrGeometry base,
  List<IrTrack> tracks,
  double frame,
) {
  for (final IrTrack tr in tracks) {
    if (tr.property != AnimatedProperty.pathVertices) continue;
    final List<double>? coords = _evalFloatListTrackAt(tr, frame);
    if (coords != null && coords.isNotEmpty) {
      return IrGeometry(
        kind: GeometryKind.staticPath,
        fillRule: base.fillRule,
        verbs: List<int>.of(base.verbs),
        coordinates: List<double>.of(coords),
      );
    }
  }
  return base;
}

void _applyGeometryParamTrack(
  GeometryKind kind,
  IrTrack tr,
  double frame,
  List<double> p,
) {
  final int? posIdx = switch (kind) {
    GeometryKind.rect when p.length >= 6 => 0,
    GeometryKind.ellipse when p.length >= 4 => 0,
    GeometryKind.polystar when p.length >= 9 => 2,
    _ => null,
  };
  if (posIdx == null) return;

  switch (tr.property) {
    case AnimatedProperty.position:
      final (double x, double y) =
          _evalVec2TrackAt(tr, frame, p[posIdx], p[posIdx + 1]);
      p[posIdx] = x;
      p[posIdx + 1] = y;
    case AnimatedProperty.positionX:
      p[posIdx] = _evalScalarTrackAt(tr, frame, p[posIdx]);
    case AnimatedProperty.positionY:
      p[posIdx + 1] = _evalScalarTrackAt(tr, frame, p[posIdx + 1]);
    case AnimatedProperty.sizeX when kind != GeometryKind.polystar:
      p[2] = _evalScalarTrackAt(tr, frame, p[2]);
    case AnimatedProperty.sizeY when kind != GeometryKind.polystar:
      p[3] = _evalScalarTrackAt(tr, frame, p[3]);
    case AnimatedProperty.cornerRadius when kind == GeometryKind.rect:
      final double cr = _evalScalarTrackAt(tr, frame, p[4]);
      p[4] = cr;
      p[5] = cr;
    case AnimatedProperty.starPoints when kind == GeometryKind.polystar:
      p[1] = _evalScalarTrackAt(tr, frame, p[1]);
    case AnimatedProperty.outerRadius when kind == GeometryKind.polystar:
      p[4] = _evalScalarTrackAt(tr, frame, p[4]);
    case AnimatedProperty.innerRadius when kind == GeometryKind.polystar:
      p[5] = _evalScalarTrackAt(tr, frame, p[5]);
    case AnimatedProperty.starRotation when kind == GeometryKind.polystar:
      p[8] = _evalScalarTrackAt(tr, frame, p[8]);
    default:
      break;
  }
}

// ---------------------------------------------------------------------------
// Transform & Auto-Orient parsing
// ---------------------------------------------------------------------------

void _parseTransform(
  Map<String, Object?> ks,
  IrNode node,
  int compIdx,
  _LottieContext ctx, {
  bool includeOpacity = true,
}) {
  final (double ax, double ay) = _staticVec2(ks['a'], 0, 0);
  node.transform.anchorX = ax;
  node.transform.anchorY = ay;

  // Position: may be split (`s: true` with `x` and `y`) or combined `vec2`
  if (ks['p'] case final Map<String, Object?> pMap) {
    if (_isSplitVec2(pMap)) {
      node.transform.posX = _staticScalar(pMap['x'], 0.0);
      node.transform.posY = _staticScalar(pMap['y'], 0.0);
      _parseScalarProperty(
        pMap['x'],
        TrackTargetKind.node,
        node.id,
        AnimatedProperty.positionX,
        compIdx: compIdx,
        ctx: ctx,
      );
      _parseScalarProperty(
        pMap['y'],
        TrackTargetKind.node,
        node.id,
        AnimatedProperty.positionY,
        compIdx: compIdx,
        ctx: ctx,
      );
    } else {
      final (double px, double py) = _staticVec2(pMap, 0, 0);
      node.transform.posX = px;
      node.transform.posY = py;
      _parseVec2Property(
        pMap,
        TrackTargetKind.node,
        node.id,
        AnimatedProperty.position,
        compIdx: compIdx,
        ctx: ctx,
      );
    }
  }

  _parseVec2Property(
    ks['a'],
    TrackTargetKind.node,
    node.id,
    AnimatedProperty.anchor,
    compIdx: compIdx,
    ctx: ctx,
  );

  final (double sx, double sy) = _staticVec2(ks['s'], 100, 100);
  node.transform.scaleX = sx / 100.0;
  node.transform.scaleY = sy / 100.0;
  if (ks['s'] case final Map<String, Object?> sMap) {
    if (_isSplitVec2(sMap) || _hasDistinctPerAxisEasing(sMap)) {
      _parseVec2AsScalarTracks(
        sMap,
        TrackTargetKind.node,
        node.id,
        AnimatedProperty.scaleX,
        AnimatedProperty.scaleY,
        scale: 0.01,
        compIdx: compIdx,
        ctx: ctx,
      );
    } else {
      _parseVec2Property(
        sMap,
        TrackTargetKind.node,
        node.id,
        AnimatedProperty.scale,
        scale: 0.01,
        compIdx: compIdx,
        ctx: ctx,
      );
    }
  }

  // Support 3D Z-rotation (`ks['rz']`) fallback when 2D `ks['r']` is absent.
  final Object? rotRaw = ks['r'] ?? ks['rz'];
  node.transform.rotation = _staticScalar(rotRaw, 0.0) * math.pi / 180.0;
  _parseScalarProperty(
    rotRaw,
    TrackTargetKind.node,
    node.id,
    AnimatedProperty.rotation,
    scale: math.pi / 180.0,
    compIdx: compIdx,
    ctx: ctx,
  );

  node.transform.skew = -_staticScalar(ks['sk'], 0.0) * math.pi / 180.0;
  node.transform.skewAxis = -_staticScalar(ks['sa'], 0.0) * math.pi / 180.0;
  _parseScalarProperty(
    ks['sk'],
    TrackTargetKind.node,
    node.id,
    AnimatedProperty.skew,
    scale: -math.pi / 180.0,
    compIdx: compIdx,
    ctx: ctx,
  );
  _parseScalarProperty(
    ks['sa'],
    TrackTargetKind.node,
    node.id,
    AnimatedProperty.skewAxis,
    scale: -math.pi / 180.0,
    compIdx: compIdx,
    ctx: ctx,
  );

  if (includeOpacity) {
    node.opacity = _staticScalar(ks['o'], 100.0) / 100.0;
    _parseScalarProperty(
      ks['o'],
      TrackTargetKind.node,
      node.id,
      AnimatedProperty.opacity,
      scale: 0.01,
      compIdx: compIdx,
      ctx: ctx,
    );
  }
}

/// Synthesizes an auto-orient rotation track (`ao == 1`) by sampling the
/// tangent direction `atan2(dy, dx)` of the node's animated position track
/// and adding it to any existing base/animated rotation on [node].
void _applyAutoOrient(
  IrNode node,
  int compIdx,
  _LottieContext ctx,
) {
  final _AutoOrientTracks tracks =
      _findAutoOrientTracks(ctx.anim.tracks, compIdx, node.id);
  if (tracks.posTrack == null &&
      tracks.posXTrack == null &&
      tracks.posYTrack == null) {
    return;
  }

  final Set<double> knotSet = <double>{};
  for (final IrTrack? tr in <IrTrack?>[
    tracks.posTrack,
    tracks.posXTrack,
    tracks.posYTrack,
    tracks.rotTrack,
  ]) {
    if (tr == null) continue;
    for (final IrKeyframe k in tr.keyframes) {
      knotSet.add(k.frame);
    }
  }
  if (knotSet.length < 2) return;

  // Subdivide spans between position/rotation keyframes once to sample
  // tangent orientation smoothly along curved or eased motion paths.
  final List<double> sampleTimes = _buildSubdividedSampleFrames(
    knotSet,
    stepFrames: 2.0,
    maxSteps: 48,
  );
  if (sampleTimes.length < 2) return;

  final List<IrKeyframe> rotKfs = _sampleAutoOrientKeyframes(
    sampleTimes,
    node,
    tracks,
  );
  if (rotKfs.isEmpty) return;

  node.transform.rotation = rotKfs.first.scalarValue;
  final IrTrack? rotTrack = tracks.rotTrack;
  if (rotTrack != null) {
    rotTrack.keyframes
      ..clear()
      ..addAll(rotKfs);
    return;
  }
  ctx.anim.tracks.add(
    IrTrack(
      targetKind: TrackTargetKind.node,
      compositionIndex: compIdx,
      targetId: node.id,
      property: AnimatedProperty.rotation,
      valueType: KeyframeValueType.scalar,
      keyframes: rotKfs,
    ),
  );
}

_AutoOrientTracks _findAutoOrientTracks(
  List<IrTrack> tracks,
  int compIdx,
  int nodeId,
) {
  IrTrack? posTrack;
  IrTrack? posXTrack;
  IrTrack? posYTrack;
  IrTrack? rotTrack;
  for (final IrTrack tr in tracks) {
    if (tr.targetKind != TrackTargetKind.node ||
        tr.compositionIndex != compIdx ||
        tr.targetId != nodeId) {
      continue;
    }
    switch (tr.property) {
      case AnimatedProperty.position:
        posTrack = tr;
      case AnimatedProperty.positionX:
        posXTrack = tr;
      case AnimatedProperty.positionY:
        posYTrack = tr;
      case AnimatedProperty.rotation:
        rotTrack = tr;
      default:
        break;
    }
  }
  return (
    posTrack: posTrack,
    posXTrack: posXTrack,
    posYTrack: posYTrack,
    rotTrack: rotTrack,
  );
}

List<IrKeyframe> _sampleAutoOrientKeyframes(
  List<double> sampleTimes,
  IrNode node,
  _AutoOrientTracks tracks,
) {
  final IrTrack? posTrack = tracks.posTrack;
  final IrTrack? posXTrack = tracks.posXTrack;
  final IrTrack? posYTrack = tracks.posYTrack;
  final IrTrack? rotTrack = tracks.rotTrack;

  (double, double) evalPos(double f) {
    if (posTrack != null && posTrack.keyframes.isNotEmpty) {
      return _evalVec2TrackAt(
        posTrack,
        f,
        node.transform.posX,
        node.transform.posY,
      );
    }
    return (
      posXTrack != null
          ? _evalScalarTrackAt(posXTrack, f, node.transform.posX)
          : node.transform.posX,
      posYTrack != null
          ? _evalScalarTrackAt(posYTrack, f, node.transform.posY)
          : node.transform.posY,
    );
  }

  final List<IrKeyframe> rotKfs = <IrKeyframe>[];
  double lastAng = 0.0;
  bool hasLast = false;
  final double tMin = sampleTimes.first;
  final double tMax = sampleTimes.last;
  for (final double t in sampleTimes) {
    const double eps = 0.05;
    final (double ax, double ay) = evalPos((t - eps).clamp(tMin, tMax));
    final (double bx, double by) = evalPos((t + eps).clamp(tMin, tMax));
    final double dx = bx - ax;
    final double dy = by - ay;
    double orient = lastAng;
    if (dx * dx + dy * dy > 1e-8) {
      orient = math.atan2(dy, dx);
      if (hasLast) orient = _unwrapAngle(orient, lastAng);
      lastAng = orient;
      hasLast = true;
    }
    final double baseRot = rotTrack != null
        ? _evalScalarTrackAt(rotTrack, t, node.transform.rotation)
        : node.transform.rotation;
    rotKfs.add(
      IrKeyframe(
        frame: t,
        valueType: KeyframeValueType.scalar,
        interpolation: InterpolationMode.linear,
        scalarValue: baseRot + orient,
      ),
    );
  }
  return rotKfs;
}

double _unwrapAngle(double angle, double reference) {
  double a = angle;
  while (a - reference > math.pi) {
    a -= 2.0 * math.pi;
  }
  while (a - reference < -math.pi) {
    a += 2.0 * math.pi;
  }
  return a;
}

// ---------------------------------------------------------------------------
// Property track parsers (scalar, vec2, color)
// ---------------------------------------------------------------------------

void _addIrTrack(
  _LottieContext ctx,
  _TrackTarget target,
  AnimatedProperty property,
  KeyframeValueType valueType,
  List<IrKeyframe> keyframes,
) {
  if (keyframes.length <= 1) return;
  ctx.anim.tracks.add(
    IrTrack(
      targetKind: target.kind,
      compositionIndex: target.compIdx,
      targetId: target.id,
      property: property,
      valueType: valueType,
      keyframes: keyframes,
    ),
  );
}

IrKeyframe _scalarKeyframe(double frame, _EasingSpec e, double value) =>
    IrKeyframe(
      frame: frame,
      valueType: KeyframeValueType.scalar,
      interpolation: e.mode,
      easingX1: e.x1,
      easingY1: e.y1,
      easingX2: e.x2,
      easingY2: e.y2,
      scalarValue: value,
    );

IrKeyframe _vec2Keyframe(
  double frame,
  _EasingSpec e,
  double x,
  double y,
) =>
    IrKeyframe(
      frame: frame,
      valueType: KeyframeValueType.vec2,
      interpolation: e.mode,
      easingX1: e.x1,
      easingY1: e.y1,
      easingX2: e.x2,
      easingY2: e.y2,
      vec2X: x,
      vec2Y: y,
    );

List<IrKeyframe> _extractVec2Keyframes(Map<String, Object?> prop) {
  if (_isSplitVec2(prop)) {
    return _extractSplitVec2Keyframes(prop);
  }
  final List<Object?>? rawKfs = _animatedRawKeyframes(prop);
  if (rawKfs == null) return <IrKeyframe>[];
  return <IrKeyframe>[
    for (final _RawKeyframeEntry kf in _iterRawKeyframes(rawKfs))
      () {
        final (double vx, double vy) = _extractVec2(kf.src, 0, 0);
        return _vec2Keyframe(kf.frame, _parseEasingSpec(kf.item), vx, vy);
      }(),
  ];
}

List<IrKeyframe> _extractSplitVec2Keyframes(Map<String, Object?> prop) {
  final Map<String, Object?>? xProp = prop['x'] is Map<String, Object?>
      ? prop['x']! as Map<String, Object?>
      : null;
  final Map<String, Object?>? yProp = prop['y'] is Map<String, Object?>
      ? prop['y']! as Map<String, Object?>
      : null;
  final bool xAnim = xProp != null && _isAnimatedProp(xProp);
  final bool yAnim = yProp != null && _isAnimatedProp(yProp);
  if (!xAnim && !yAnim) return <IrKeyframe>[];
  final double staticX = _staticScalar(prop['x'], 0.0);
  final double staticY = _staticScalar(prop['y'], 0.0);

  if (xAnim && !yAnim && xProp['k'] is List<Object?>) {
    return _extractSingleAxisSplitVec2Keyframes(
      xProp['k']! as List<Object?>,
      animateX: true,
      staticX: staticX,
      staticY: staticY,
    );
  }
  if (yAnim && !xAnim && yProp['k'] is List<Object?>) {
    return _extractSingleAxisSplitVec2Keyframes(
      yProp['k']! as List<Object?>,
      animateX: false,
      staticX: staticX,
      staticY: staticY,
    );
  }

  // Both X and Y animated: sample across the union of knot times.
  final Set<double> knots = <double>{};
  _collectPropKnots(xProp, knots);
  _collectPropKnots(yProp, knots);
  final List<double> sampleTimes = knots.length >= 2
      ? _buildSubdividedSampleFrames(knots, stepFrames: 2.0, maxSteps: 24)
      : knots.toList();
  return <IrKeyframe>[
    for (final double t in sampleTimes)
      IrKeyframe(
        frame: t,
        valueType: KeyframeValueType.vec2,
        interpolation: InterpolationMode.linear,
        vec2X: _sampleAnimatedScalar(xProp, t, staticX),
        vec2Y: _sampleAnimatedScalar(yProp, t, staticY),
      ),
  ];
}

List<IrKeyframe> _extractSingleAxisSplitVec2Keyframes(
  List<Object?> rawKfs, {
  required bool animateX,
  required double staticX,
  required double staticY,
}) =>
    <IrKeyframe>[
      for (final _RawKeyframeEntry kf in _iterRawKeyframes(rawKfs))
        _vec2Keyframe(
          kf.frame,
          _parseEasingSpec(kf.item),
          animateX ? _extractFirstNum(kf.src, staticX) : staticX,
          animateX ? staticY : _extractFirstNum(kf.src, staticY),
        ),
    ];

void _parseScalarProperty(
  Object? rawProp,
  TrackTargetKind targetKind,
  int targetId,
  AnimatedProperty property, {
  double scale = 1.0,
  double offset = 0.0,
  int compIdx = 0,
  required _LottieContext ctx,
}) {
  if (rawProp is Map<String, Object?> && _propExpression(rawProp) != null) {
    final List<IrKeyframe>? baked = _tryBakeScalarExpression(
      rawProp,
      scale: scale,
      offset: offset,
      seedSalt: _exprSeedSalt(targetKind, targetId, property, compIdx),
      ctx: ctx,
    );
    if (baked != null) {
      _addIrTrack(
        ctx,
        (kind: targetKind, id: targetId, compIdx: compIdx),
        property,
        KeyframeValueType.scalar,
        baked,
      );
      return;
    }
  }
  final List<Object?>? rawKfs = _animatedRawKeyframes(rawProp);
  if (rawKfs == null) return;
  final List<IrKeyframe> kfs = <IrKeyframe>[
    for (final _RawKeyframeEntry kf
        in _iterRawKeyframes(rawKfs, allowPrevNullFallback: true))
      _scalarKeyframe(
        kf.frame,
        _parseEasingSpec(kf.item),
        offset + _extractFirstNum(kf.src, 0.0) * scale,
      ),
  ];
  _addIrTrack(
    ctx,
    (kind: targetKind, id: targetId, compIdx: compIdx),
    property,
    KeyframeValueType.scalar,
    kfs,
  );
}

void _parseVec2Property(
  Object? rawProp,
  TrackTargetKind targetKind,
  int targetId,
  AnimatedProperty property, {
  double scale = 1.0,
  int compIdx = 0,
  required _LottieContext ctx,
}) {
  if (rawProp is! Map<String, Object?>) return;
  final _TrackTarget target = (
    kind: targetKind,
    id: targetId,
    compIdx: compIdx,
  );
  if (_isSplitVec2(rawProp)) {
    _parseSplitVec2Property(
      rawProp,
      target,
      property,
      scale: scale,
      ctx: ctx,
    );
    return;
  }
  if (_tryEmitBakedVec2Track(rawProp, target, property, scale, ctx)) {
    return;
  }
  final List<Object?>? rawKfs = _animatedRawKeyframes(rawProp);
  if (rawKfs == null) return;
  final List<IrKeyframe> kfs = <IrKeyframe>[];
  for (final _RawKeyframeEntry kf in _iterRawKeyframes(rawKfs)) {
    final (double vx, double vy) = _extractVec2(kf.src, 0, 0);
    final _EasingSpec e = _parseEasingSpec(kf.item);
    final (
      :bool hasSpatial,
      :double outX,
      :double outY,
      :double inX,
      :double inY,
    ) = _resolveSpatialTangents(kf.item, rawKfs, kf.index, (vx, vy));
    kfs.add(
      IrKeyframe(
        frame: kf.frame,
        valueType: KeyframeValueType.vec2,
        interpolation: e.mode,
        easingX1: e.x1,
        easingY1: e.y1,
        easingX2: e.x2,
        easingY2: e.y2,
        vec2X: vx * scale,
        vec2Y: vy * scale,
        hasSpatialTangents: hasSpatial,
        spatialOutX: hasSpatial ? outX * scale : 0.0,
        spatialOutY: hasSpatial ? outY * scale : 0.0,
        spatialInX: hasSpatial ? inX * scale : 0.0,
        spatialInY: hasSpatial ? inY * scale : 0.0,
      ),
    );
  }
  if (kfs.length > 1) {
    // H-IR-4: Resample genuinely curved spatial Bézier motion paths into
    // uniform arc-length linear sub-keyframes so all 3 backends match AE/Lottie
    // PathMetric speed at zero runtime cost.
    _addIrTrack(
      ctx,
      target,
      property,
      KeyframeValueType.vec2,
      resampleSpatialBezierKeyframes(kfs),
    );
  }
}

void _parseSplitVec2Property(
  Map<String, Object?> prop,
  _TrackTarget target,
  AnimatedProperty property, {
  required double scale,
  required _LottieContext ctx,
}) {
  if (target.kind == TrackTargetKind.node &&
      (property == AnimatedProperty.position ||
          property == AnimatedProperty.scale)) {
    final bool isPos = property == AnimatedProperty.position;
    _parseVec2AsScalarTracks(
      prop,
      target.kind,
      target.id,
      isPos ? AnimatedProperty.positionX : AnimatedProperty.scaleX,
      isPos ? AnimatedProperty.positionY : AnimatedProperty.scaleY,
      scale: scale,
      compIdx: target.compIdx,
      ctx: ctx,
    );
    return;
  }
  final List<IrKeyframe> splitKfs = _extractVec2Keyframes(prop);
  for (final IrKeyframe kf in splitKfs) {
    kf.vec2X *= scale;
    kf.vec2Y *= scale;
  }
  _addIrTrack(ctx, target, property, KeyframeValueType.vec2, splitKfs);
}

({bool hasSpatial, double outX, double outY, double inX, double inY})
    _resolveSpatialTangents(
  Map<String, Object?> item,
  List<Object?> rawKfs,
  int i,
  (double, double) val,
) {
  final (double vx, double vy) = val;
  final List<Object?> toList = _list(item['to']);
  final List<Object?> tiList = _list(item['ti']);
  if (toList.length < 2 || tiList.length < 2) {
    return (hasSpatial: false, outX: 0.0, outY: 0.0, inX: 0.0, inY: 0.0);
  }
  final double toX = _num(toList[0], 0.0);
  final double toY = _num(toList[1], 0.0);
  final double tiX = _num(tiList[0], 0.0);
  final double tiY = _num(tiList[1], 0.0);
  bool hasSpatial = toX.abs() > 1e-4 ||
      toY.abs() > 1e-4 ||
      tiX.abs() > 1e-4 ||
      tiY.abs() > 1e-4;
  if (!hasSpatial) {
    return (hasSpatial: false, outX: 0.0, outY: 0.0, inX: 0.0, inY: 0.0);
  }
  // After Effects emits collinear `to = +delta/6, ti = -delta/6` spatial
  // handles on straight-line motion keyframes. Under arc-length
  // parameterization (Lottie/AE spec), a collinear cubic Bezier is an exact
  // linear segment; keeping `hasSpatial = true` would distort uniform speed
  // by cubic parameter u != arc-length s.
  final Object? nextSrc = item['e'] ??
      (i + 1 < rawKfs.length && rawKfs[i + 1] is Map<String, Object?>
          ? (rawKfs[i + 1]! as Map<String, Object?>)['s']
          : null);
  if (nextSrc != null) {
    final (double nx, double ny) = _extractVec2(nextSrc, vx, vy);
    final double dx = nx - vx;
    final double dy = ny - vy;
    final double segLen = math.sqrt(dx * dx + dy * dy);
    if (segLen > 1e-4) {
      final double crossOut = (dx * toY - dy * toX).abs() / segLen;
      final double crossIn = (dx * tiY - dy * tiX).abs() / segLen;
      if (crossOut < 0.05 && crossIn < 0.05) {
        hasSpatial = false;
      }
    }
  }
  return (hasSpatial: hasSpatial, outX: toX, outY: toY, inX: tiX, inY: tiY);
}

/// Splits an animated 2D Lottie property (such as ellipse/rect `s` or split
/// `s: true` vec2) into two scalar tracks ([propX], [propY]) with optional
/// [scale] multiplier and per-axis cubic easing (`o.x`/`i.x` arrays).
void _parseVec2AsScalarTracks(
  Map<String, Object?> prop,
  TrackTargetKind targetKind,
  int targetId,
  AnimatedProperty propX,
  AnimatedProperty propY, {
  double scale = 1.0,
  double offsetX = 0.0,
  double offsetY = 0.0,
  int compIdx = 0,
  required _LottieContext ctx,
}) {
  if (_isSplitVec2(prop)) {
    _parseScalarProperty(
      prop['x'],
      targetKind,
      targetId,
      propX,
      scale: scale,
      offset: offsetX,
      compIdx: compIdx,
      ctx: ctx,
    );
    _parseScalarProperty(
      prop['y'],
      targetKind,
      targetId,
      propY,
      scale: scale,
      offset: offsetY,
      compIdx: compIdx,
      ctx: ctx,
    );
    return;
  }
  if (_propExpression(prop) != null) {
    final (List<IrKeyframe>, List<IrKeyframe>)? baked =
        _tryBakeVec2AsScalarExpressions(
      prop,
      scale: scale,
      offsetX: offsetX,
      offsetY: offsetY,
      seedSalt: _exprSeedSalt(targetKind, targetId, propX, compIdx),
      ctx: ctx,
    );
    if (baked != null) {
      final _TrackTarget target = (
        kind: targetKind,
        id: targetId,
        compIdx: compIdx,
      );
      _addIrTrack(ctx, target, propX, KeyframeValueType.scalar, baked.$1);
      _addIrTrack(ctx, target, propY, KeyframeValueType.scalar, baked.$2);
      return;
    }
  }
  final List<Object?>? rawKfs = _animatedRawKeyframes(prop);
  if (rawKfs == null) return;
  final List<IrKeyframe> xKfs = <IrKeyframe>[];
  final List<IrKeyframe> yKfs = <IrKeyframe>[];
  for (final _RawKeyframeEntry kf in _iterRawKeyframes(rawKfs)) {
    final (double vx, double vy) = _extractVec2(kf.src, 0, 0);
    xKfs.add(
      _scalarKeyframe(
        kf.frame,
        _parseEasingSpec(kf.item, axis: 0),
        offsetX + vx * scale,
      ),
    );
    yKfs.add(
      _scalarKeyframe(
        kf.frame,
        _parseEasingSpec(kf.item, axis: 1),
        offsetY + vy * scale,
      ),
    );
  }
  final _TrackTarget target = (
    kind: targetKind,
    id: targetId,
    compIdx: compIdx,
  );
  _addIrTrack(ctx, target, propX, KeyframeValueType.scalar, xKfs);
  _addIrTrack(ctx, target, propY, KeyframeValueType.scalar, yKfs);
}

void _parseColorProperty(
  Object? rawProp,
  TrackTargetKind targetKind,
  int targetId,
  _LottieContext ctx,
) {
  if (rawProp is Map<String, Object?> && _propExpression(rawProp) != null) {
    final List<IrKeyframe>? baked = _tryBakeColorExpression(
      rawProp,
      seedSalt: _exprSeedSalt(targetKind, targetId, AnimatedProperty.color, 0),
      ctx: ctx,
    );
    if (baked != null) {
      _addIrTrack(
        ctx,
        (kind: targetKind, id: targetId, compIdx: 0),
        AnimatedProperty.color,
        KeyframeValueType.color,
        baked,
      );
      return;
    }
  }
  final List<Object?>? rawKfs = _animatedRawKeyframes(rawProp);
  if (rawKfs == null) return;
  // After Effects / Lottie spec (and dotlottie-rs / ThorVG / lottie-web)
  // interpolate color keyframes linearly in sRGB component space using the
  // keyframe's exact temporal easing curve.
  final List<IrKeyframe> kfs = <IrKeyframe>[
    for (final _RawKeyframeEntry kf in _iterRawKeyframes(rawKfs))
      () {
        final _EasingSpec e = _parseEasingSpec(kf.item);
        return IrKeyframe(
          frame: kf.frame,
          valueType: KeyframeValueType.color,
          interpolation: e.mode,
          easingX1: e.x1,
          easingY1: e.y1,
          easingX2: e.x2,
          easingY2: e.y2,
          colorValue: _colorFromArray(kf.src, 0xFFFFFFFF),
        );
      }(),
  ];
  _addIrTrack(
    ctx,
    (kind: targetKind, id: targetId, compIdx: 0),
    AnimatedProperty.color,
    KeyframeValueType.color,
    kfs,
  );
}

bool _hasDistinctPerAxisEasing(Map<String, Object?> prop) {
  if (_isSplitVec2(prop)) return false;
  final List<Object?>? rawKfs = _animatedRawKeyframes(prop);
  if (rawKfs == null) return false;
  for (final Object? item in rawKfs) {
    if (item is! Map<String, Object?>) continue;
    final _EasingSpec e0 = _parseEasingSpec(item, axis: 0);
    final _EasingSpec e1 = _parseEasingSpec(item, axis: 1);
    if (e0.mode != e1.mode ||
        (e0.x1 - e1.x1).abs() > 1e-4 ||
        (e0.y1 - e1.y1).abs() > 1e-4 ||
        (e0.x2 - e1.x2).abs() > 1e-4 ||
        (e0.y2 - e1.y2).abs() > 1e-4) {
      return true;
    }
  }
  return false;
}

_EasingSpec _parseEasingSpec(Map<String, Object?> kf, {int axis = 0}) {
  if (_int(kf['h'], 0) == 1) {
    return (
      mode: InterpolationMode.hold,
      x1: 0.0,
      y1: 0.0,
      x2: 1.0,
      y2: 1.0,
    );
  }
  final Map<String, Object?>? o = kf['o'] as Map<String, Object?>?;
  final Map<String, Object?>? i = kf['i'] as Map<String, Object?>?;
  if (o != null && i != null) {
    final double x1 = _extractAxisNum(o['x'], axis, 0.0).clamp(0.0, 1.0);
    final double y1 = _extractAxisNum(o['y'], axis, 0.0);
    final double x2 = _extractAxisNum(i['x'], axis, 1.0).clamp(0.0, 1.0);
    final double y2 = _extractAxisNum(i['y'], axis, 1.0);
    if ((x1 - y1).abs() > 1e-4 || (x2 - y2).abs() > 1e-4) {
      return (
        mode: InterpolationMode.cubicBezier,
        x1: x1,
        y1: y1,
        x2: x2,
        y2: y2,
      );
    }
  }
  return (
    mode: InterpolationMode.linear,
    x1: 0.0,
    y1: 0.0,
    x2: 1.0,
    y2: 1.0,
  );
}

// ---------------------------------------------------------------------------
// Static JSON, color, knot & blend utilities
// ---------------------------------------------------------------------------

CodecBlendMode _mapBlendMode(int bm) => switch (bm) {
      1 => CodecBlendMode.multiply,
      2 => CodecBlendMode.screen,
      3 => CodecBlendMode.overlay,
      4 => CodecBlendMode.darken,
      5 => CodecBlendMode.lighten,
      6 => CodecBlendMode.colorDodge,
      7 => CodecBlendMode.colorBurn,
      8 => CodecBlendMode.hardLight,
      9 => CodecBlendMode.softLight,
      10 => CodecBlendMode.difference,
      11 => CodecBlendMode.exclusion,
      12 => CodecBlendMode.hue,
      13 => CodecBlendMode.saturation,
      14 => CodecBlendMode.color,
      15 => CodecBlendMode.luminosity,
      16 => CodecBlendMode.plus,
      _ => CodecBlendMode.srcOver,
    };

Uint8List? _decodeDataUri(String uri) {
  final int idx = uri.indexOf('base64,');
  if (idx < 0) return null;
  try {
    return base64Decode(uri.substring(idx + 7));
  } catch (_) {
    return null;
  }
}

double _num(Object? v, double fallback) => v is num ? v.toDouble() : fallback;

int _int(Object? v, int fallback) => v is num ? v.round() : fallback;

List<Object?> _list(Object? v) => v is List<Object?> ? v : const <Object?>[];

double _extractFirstNum(Object? v, double fallback) {
  if (v is num) return v.toDouble();
  if (v is List<Object?> && v.isNotEmpty) return _num(v.first, fallback);
  return fallback;
}

double _extractAxisNum(Object? v, int axis, double fallback) {
  if (v is num) return v.toDouble();
  if (v is List<Object?> && v.isNotEmpty) {
    final int idx = axis >= 0 && axis < v.length ? axis : 0;
    return _num(v[idx], fallback);
  }
  return fallback;
}

(double, double) _extractVec2(Object? v, double fx, double fy) {
  if (v is List<Object?> && v.length >= 2) {
    return (_num(v[0], fx), _num(v[1], fy));
  }
  return (fx, fy);
}

bool _isSplitVec2(Map<String, Object?> prop) =>
    (prop['s'] == true || prop['s'] == 1) &&
    (prop.containsKey('x') || prop.containsKey('y'));

bool _isAnimatedProp(Map<String, Object?> prop) {
  if (_isSplitVec2(prop)) {
    final Object? x = prop['x'];
    final Object? y = prop['y'];
    return (x is Map<String, Object?> && _isAnimatedProp(x)) ||
        (y is Map<String, Object?> && _isAnimatedProp(y));
  }
  if (_int(prop['a'], 0) == 1) return true;
  final Object? k = prop['k'];
  return k is List<Object?> && k.isNotEmpty && k.first is Map<String, Object?>;
}

void _collectPropKnots(Object? prop, Set<double> knots) {
  if (prop is! Map<String, Object?>) return;
  if (_isSplitVec2(prop)) {
    _collectPropKnots(prop['x'], knots);
    _collectPropKnots(prop['y'], knots);
    return;
  }
  final List<Object?>? rawKfs = _animatedRawKeyframes(prop);
  if (rawKfs == null) return;
  for (final Object? item in rawKfs) {
    if (item is Map<String, Object?> && item['t'] is num) {
      knots.add((item['t']! as num).toDouble());
    }
  }
}

List<double> _buildSubdividedSampleFrames(
  Set<double> knots, {
  double stepFrames = 3.0,
  int minSteps = 2,
  int maxSteps = 24,
}) {
  final List<double> sorted = knots.toList()..sort();
  if (sorted.length < 2) return sorted;
  final List<double> out = <double>[];
  for (int i = 0; i < sorted.length; i++) {
    out.add(sorted[i]);
    if (i + 1 >= sorted.length) continue;
    final double t0 = sorted[i];
    final double span = sorted[i + 1] - t0;
    if (span <= 1e-4) continue;
    final int steps = (span / stepFrames).ceil().clamp(minSteps, maxSteps);
    for (int s = 1; s < steps; s++) {
      out.add(t0 + span * (s / steps));
    }
  }
  return out;
}

Object? _staticPropValue(Map<String, Object?> prop) {
  final Object? k = prop['k'];
  if (_isAnimatedProp(prop) && k is List<Object?> && k.isNotEmpty) {
    final Object? first = k.first;
    if (first is Map<String, Object?>) return first['s'];
  }
  return k;
}

double _staticScalar(Object? prop, double fallback) {
  if (prop is num) return prop.toDouble();
  if (prop is! Map<String, Object?>) return fallback;
  return _extractFirstNum(_staticPropValue(prop), fallback);
}

(double, double) _staticVec2(Object? prop, double fx, double fy) {
  if (prop is! Map<String, Object?>) return (fx, fy);
  if (_isSplitVec2(prop)) {
    return (_staticScalar(prop['x'], fx), _staticScalar(prop['y'], fy));
  }
  return _extractVec2(_staticPropValue(prop), fx, fy);
}

int _staticColor(Object? prop, int fallback) {
  if (prop is! Map<String, Object?>) return fallback;
  return _colorFromArray(_staticPropValue(prop), fallback);
}

int _colorFromArray(Object? raw, int fallback) {
  if (raw is! List<Object?> || raw.length < 3) return fallback;
  double r = _num(raw[0], 0);
  double g = _num(raw[1], 0);
  double b = _num(raw[2], 0);
  double a = raw.length >= 4 ? _num(raw[3], 1.0) : 1.0;
  // Handle both 0..1 and 0..255 legacy Lottie color & alpha ranges
  if (r > 1.0 || g > 1.0 || b > 1.0) {
    r /= 255.0;
    g /= 255.0;
    b /= 255.0;
  }
  if (a > 1.0) {
    a /= 255.0;
  }
  final int ai = (a * 255).round().clamp(0, 255);
  final int ri = (r * 255).round().clamp(0, 255);
  final int gi = (g * 255).round().clamp(0, 255);
  final int bi = (b * 255).round().clamp(0, 255);
  return (ai << 24) | (ri << 16) | (gi << 8) | bi;
}

List<double> _staticFloatList(Object? prop) {
  if (prop is! Map<String, Object?>) return const <double>[];
  final Object? raw = _staticPropValue(prop);
  if (raw is List<Object?>) {
    return raw.map((Object? e) => _num(e, 0.0)).toList();
  }
  return const <double>[];
}

double _snapFrame(double v) {
  final double r = v.roundToDouble();
  return (v - r).abs() < 1e-3 ? r : v;
}
