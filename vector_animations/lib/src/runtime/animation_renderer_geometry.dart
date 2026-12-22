// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'animation_renderer.dart';

typedef _Affine2D = (double, double, double, double, double, double);

const _Affine2D _kIdentityAffine = (1.0, 0.0, 0.0, 1.0, 0.0, 0.0);

Float64List _createIdentityMat4() => Float64List(16)
  ..[0] = 1.0
  ..[5] = 1.0
  ..[10] = 1.0
  ..[15] = 1.0;

_Affine2D _mulAffine(_Affine2D m1, _Affine2D m2) {
  final (double a1, double b1, double c1, double d1, double tx1, double ty1) =
      m1;
  final (double a2, double b2, double c2, double d2, double tx2, double ty2) =
      m2;
  return (
    a1 * a2 + c1 * b2,
    b1 * a2 + d1 * b2,
    a1 * c2 + c1 * d2,
    b1 * c2 + d1 * d2,
    a1 * tx2 + c1 * ty2 + tx1,
    b1 * tx2 + d1 * ty2 + ty1,
  );
}

Float64List _affineToMat4(_Affine2D m) {
  final (double a, double b, double c, double d, double tx, double ty) = m;
  return _createIdentityMat4()
    ..[0] = a
    ..[1] = b
    ..[4] = c
    ..[5] = d
    ..[12] = tx
    ..[13] = ty;
}

ui.Rect _transformRect(ui.Rect r, _Affine2D m) {
  final (double a, double b, double c, double d, double tx, double ty) = m;
  final double x0 = a * r.left + c * r.top + tx;
  final double y0 = b * r.left + d * r.top + ty;
  final double x1 = a * r.right + c * r.top + tx;
  final double y1 = b * r.right + d * r.top + ty;
  final double x2 = a * r.left + c * r.bottom + tx;
  final double y2 = b * r.left + d * r.bottom + ty;
  final double x3 = a * r.right + c * r.bottom + tx;
  final double y3 = b * r.right + d * r.bottom + ty;
  return ui.Rect.fromLTRB(
    math.min(math.min(x0, x1), math.min(x2, x3)),
    math.min(math.min(y0, y1), math.min(y2, y3)),
    math.max(math.max(x0, x1), math.max(x2, x3)),
    math.max(math.max(y0, y1), math.max(y2, y3)),
  );
}

ui.Rect _inverseTransformRect(ui.Rect r, _Affine2D m) {
  final (double a, double b, double c, double d, double tx, double ty) = m;
  final double det = a * d - b * c;
  if (det.abs() < 1e-8) return r;
  final double invDet = 1.0 / det;
  final double ia = d * invDet;
  final double ib = -b * invDet;
  final double ic = -c * invDet;
  final double id = a * invDet;
  return _transformRect(
    r,
    (ia, ib, ic, id, -(ia * tx + ic * ty), -(ib * tx + id * ty)),
  );
}

ui.Path? _tryRoundRectGeometry(
  GeometryData g,
  Float32List? overrideParams,
  double radius,
) {
  final Float32List base = overrideParams ?? g.params ?? Float32List(6);
  if (base.length < 4) return null;
  final Float32List rounded = Float32List.fromList(<double>[
    base[0],
    base[1],
    base[2],
    base[3],
    math.max(base.length > 4 ? base[4] : 0.0, radius),
    math.max(base.length > 5 ? base[5] : 0.0, radius),
  ]);
  return buildPathFromGeometry(g, overrideParams: rounded);
}

ui.Path? _tryRoundPolystarGeometry(
  GeometryData g,
  Float32List? overrideParams,
  double radius,
) {
  final Float32List? p = overrideParams ?? g.params;
  if (p == null || p.length < 6) return null;
  final bool isStar = p[0] >= 0.5;
  final double outerRound = p.length > 6 ? p[6] : 0.0;
  final double innerRound = p.length > 7 ? p[7] : 0.0;
  if (outerRound.abs() > 1e-4 || (isStar && innerRound.abs() > 1e-4)) {
    return null;
  }
  final int numPts = math.max(3, p[1].round());
  final double cx = p[2], cy = p[3];
  final double outerR = p[4], innerR = p[5];
  final double rot = p.length > 8 ? p[8] : 0.0;
  final int total = isStar ? numPts * 2 : numPts;
  final double step = (2 * math.pi) / total;
  final List<(double, double)> pts = <(double, double)>[];
  for (int i = 0; i < total; i++) {
    final double angle = rot - math.pi / 2 + i * step;
    final double r = (isStar && i.isOdd) ? innerR : outerR;
    pts.add((cx + math.cos(angle) * r, cy + math.sin(angle) * r));
  }
  return _roundPolygonPoints(pts, radius, closed: true, fillRule: g.fillRule);
}

bool _isStraightCubicSegment(
  Float32List coords,
  int ci,
  (double, double) prev,
) {
  final double ex = coords[ci + 4], ey = coords[ci + 5];
  return (coords[ci] - prev.$1).abs() < 1e-3 &&
      (coords[ci + 1] - prev.$2).abs() < 1e-3 &&
      (coords[ci + 2] - ex).abs() < 1e-3 &&
      (coords[ci + 3] - ey).abs() < 1e-3;
}

({List<(double, double)> pts, bool closed})? _extractPolygonalPoints(
  Uint8List verbs,
  Float32List coords,
) {
  // Round polygonal vertices (moveTo + lineTo or straight cubicTo chains)
  // using Lottie's exact cubic fillet magic constant (0.5519).
  final List<(double, double)> pts = <(double, double)>[];
  bool closed = false;
  int ci = 0;
  for (final int v in verbs) {
    switch (v) {
      case PathVerb.moveTo:
      case PathVerb.lineTo:
        if (ci + 2 <= coords.length) pts.add((coords[ci], coords[ci + 1]));
        ci += 2;
      case PathVerb.cubicTo:
        if (ci + 6 > coords.length ||
            pts.isEmpty ||
            !_isStraightCubicSegment(coords, ci, pts.last)) {
          return null;
        }
        pts.add((coords[ci + 4], coords[ci + 5]));
        ci += 6;
      case PathVerb.close:
        closed = true;
      default:
        return null;
    }
  }
  if (closed && pts.length > 1) {
    final double dx = pts.first.$1 - pts.last.$1;
    final double dy = pts.first.$2 - pts.last.$2;
    if (dx * dx + dy * dy < 1e-6) {
      pts.removeLast();
    }
  }
  return pts.length >= 3 ? (pts: pts, closed: closed) : null;
}

ui.Path _roundPolygonPoints(
  List<(double, double)> pts,
  double radius, {
  required bool closed,
  required PathFillRule fillRule,
}) {
  const double kRoundMagic = 0.5519;
  final ui.Path out = ui.Path()
    ..fillType = fillRule == PathFillRule.evenOdd
        ? ui.PathFillType.evenOdd
        : ui.PathFillType.nonZero;
  final int n = pts.length;
  if (n == 0) return out;
  bool started = false;
  if (!closed) {
    out.moveTo(pts.first.$1, pts.first.$2);
    started = true;
  }
  final int start = closed ? 0 : 1;
  final int end = closed ? n : n - 1;
  for (int i = start; i < end; i++) {
    final (double px, double py) = pts[(i - 1 + n) % n];
    final (double cx, double cy) = pts[i];
    final (double nx, double ny) = pts[(i + 1) % n];
    final double d1x = px - cx, d1y = py - cy;
    final double d2x = nx - cx, d2y = ny - cy;
    final double len1 = math.sqrt(d1x * d1x + d1y * d1y);
    final double len2 = math.sqrt(d2x * d2x + d2y * d2y);
    if (len1 < 1e-4 || len2 < 1e-4) continue;
    final double r1 = math.min(radius, len1 * 0.5);
    final double r2 = math.min(radius, len2 * 0.5);
    final double s1x = cx + d1x / len1 * r1;
    final double s1y = cy + d1y / len1 * r1;
    final double s2x = cx + d2x / len2 * r2;
    final double s2y = cy + d2y / len2 * r2;
    if (!started) {
      out.moveTo(s1x, s1y);
      started = true;
    } else {
      out.lineTo(s1x, s1y);
    }
    final double c1x = s1x + (cx - s1x) * kRoundMagic;
    final double c1y = s1y + (cy - s1y) * kRoundMagic;
    final double c2x = s2x + (cx - s2x) * kRoundMagic;
    final double c2y = s2y + (cy - s2y) * kRoundMagic;
    out.cubicTo(c1x, c1y, c2x, c2y, s2x, s2y);
  }
  if (closed) {
    out.close();
  } else if (n > 1) {
    out.lineTo(pts.last.$1, pts.last.$2);
  }
  return out;
}

void _extractTrimSpan(
  ui.Path out,
  ui.PathMetric metric,
  double startFrac,
  double endFrac,
) {
  final double len = metric.length;
  if (len <= 1e-5) return;
  final double a = (len * startFrac).clamp(0.0, len);
  if (endFrac <= 1.0 + 1e-6) {
    final double b = (len * math.min(endFrac, 1.0)).clamp(0.0, len);
    if (b - a > 1e-5) {
      out.addPath(metric.extractPath(a, b), ui.Offset.zero);
    }
    return;
  }
  if (len - a > 1e-5) {
    out.addPath(metric.extractPath(a, len), ui.Offset.zero);
  }
  final double wrapEnd = (len * (endFrac - 1.0)).clamp(0.0, len);
  if (wrapEnd > 1e-5) {
    out.addPath(metric.extractPath(0.0, wrapEnd), ui.Offset.zero);
  }
}

void _extractTrimRange(
  ui.Path out,
  List<ui.PathMetric> metrics,
  double startLen,
  double endLen,
) {
  double cursor = 0.0;
  for (final ui.PathMetric m in metrics) {
    final double next = cursor + m.length;
    final double a = math.max(startLen, cursor) - cursor;
    final double b = math.min(endLen, next) - cursor;
    if (b - a > 1e-5) {
      out.addPath(m.extractPath(a, b), ui.Offset.zero);
    }
    cursor = next;
  }
}

ui.Path _applySequentialTrimPath(ui.Path source, double ns, double ne) {
  final ui.Path out = ui.Path();
  final List<ui.PathMetric> metrics = source.computeMetrics().toList();
  if (metrics.isEmpty) return out;
  // Sequential mode concatenates lengths across all subpaths, including
  // wrap-around when offset pushes `ne > 1.0`.
  final double total =
      metrics.fold(0.0, (double acc, ui.PathMetric m) => acc + m.length);
  if (total <= 1e-5) return out;
  if (ne <= 1.0 + 1e-6) {
    _extractTrimRange(out, metrics, ns * total, math.min(ne, 1.0) * total);
    return out;
  }
  _extractTrimRange(out, metrics, ns * total, total);
  final double wrapEnd = (ne - 1.0) * total;
  if (wrapEnd > 1e-5) {
    _extractTrimRange(out, metrics, 0.0, wrapEnd);
  }
  return out;
}

ui.Path _applyTrimPath(
  ui.Path source,
  double rawStart,
  double rawEnd,
  double offset,
  bool sequential,
) {
  final double s = math.min(rawStart, rawEnd).clamp(0.0, 1.0);
  final double e = math.max(rawStart, rawEnd).clamp(0.0, 1.0);
  if ((e - s).abs() < 1e-5) return ui.Path();
  if (s <= 1e-5 && e >= 0.9999) return source;

  // Normalize [s + offset, e + offset] so ns lies in [0.0, 1.0) without
  // wrapping e == 1.0 to 0.0 (which would otherwise take the wrap-around
  // branch and extract a zero-length 0..0 subpath that paints a stray
  // round-cap dot at the path start!).
  double ns = s + offset;
  double ne = e + offset;
  final double shift = ns.floorToDouble();
  ns -= shift;
  ne -= shift;

  if (sequential) {
    return _applySequentialTrimPath(source, ns, ne);
  }
  final ui.Path out = ui.Path();
  for (final ui.PathMetric m in source.computeMetrics()) {
    _extractTrimSpan(out, m, ns, ne);
  }
  return out;
}

ui.Path _applyDashPath(
  ui.Path source,
  Float32List dashArray,
  double dashOffset,
) {
  final ui.Path out = ui.Path();
  final int rawLen = dashArray.length;
  if (rawLen == 0) return source;
  // Per SVG/Canvas2D spec, an odd-length dasharray is repeated once so the
  // on/off parity wraps cleanly across the pattern period.
  final List<double> pattern =
      rawLen.isOdd ? <double>[...dashArray, ...dashArray] : dashArray;
  final int len = pattern.length;
  double totalPattern = 0.0;
  for (int i = 0; i < len; i++) {
    totalPattern += math.max(0.5, pattern[i]);
  }
  if (totalPattern <= 1e-3) return source;

  for (final ui.PathMetric metric in source.computeMetrics()) {
    double distance = -(dashOffset % totalPattern);
    int idx = 0;
    bool draw = true;
    while (distance < metric.length) {
      final double seg = math.max(0.5, pattern[idx % len]);
      final double next = distance + seg;
      if (draw && next > 0) {
        out.addPath(
          metric.extractPath(
            math.max(0.0, distance),
            math.min(metric.length, next),
          ),
          ui.Offset.zero,
        );
      }
      distance = next;
      draw = !draw;
      idx++;
    }
  }
  return out;
}

extension _AnimationRendererGeometry on AnimationRenderer {
  (double, double, double)? _sampleNodeMotionPath(
    NodeData node,
    EvaluatedNodeState st,
  ) {
    if (node.motionPathGeometryId == kNoResourceId ||
        st.motionPathProgress < 0.0) {
      return null;
    }
    final _CachedMotionPath cached = _motionPathCache.putIfAbsent(
      node.motionPathGeometryId,
      () => _CachedMotionPath.fromPath(
        _resolveGeometryPath(node.motionPathGeometryId),
      ),
    );
    return cached.sample(st.motionPathProgress);
  }

  _Affine2D _nodeLocalAffine(NodeData node, EvaluatedNodeState st) {
    _Affine2D acc = _kIdentityAffine;
    final (double, double, double)? motion = _sampleNodeMotionPath(node, st);
    if (motion != null) {
      final (double mx, double my, double angle) = motion;
      acc = _mulAffine(acc, (1.0, 0.0, 0.0, 1.0, mx, my));
      if (node.motionAutoOrient) {
        final double cosA = math.cos(-angle);
        final double sinA = math.sin(-angle);
        acc = _mulAffine(acc, (cosA, sinA, -sinA, cosA, 0.0, 0.0));
      }
    }
    if (st.affineMatrix != null && st.affineMatrix!.length == 6) {
      final Float32List m = st.affineMatrix!;
      return _mulAffine(acc, (m[0], m[1], m[2], m[3], m[4], m[5]));
    }
    if (st.posX != 0.0 || st.posY != 0.0) {
      acc = _mulAffine(acc, (1.0, 0.0, 0.0, 1.0, st.posX, st.posY));
    }
    if (st.rotation != 0.0) {
      final double cosR = math.cos(st.rotation);
      final double sinR = math.sin(st.rotation);
      acc = _mulAffine(acc, (cosR, sinR, -sinR, cosR, 0.0, 0.0));
    }
    if (st.skew != 0.0) {
      final double angle = st.skewAxis;
      final double cosA = math.cos(angle);
      final double sinA = math.sin(angle);
      acc = _mulAffine(acc, (cosA, sinA, -sinA, cosA, 0.0, 0.0));
      acc = _mulAffine(acc, (1.0, 0.0, math.tan(st.skew), 1.0, 0.0, 0.0));
      acc = _mulAffine(acc, (cosA, -sinA, sinA, cosA, 0.0, 0.0));
    }
    if (st.scaleX != 1.0 || st.scaleY != 1.0) {
      acc = _mulAffine(acc, (st.scaleX, 0.0, 0.0, st.scaleY, 0.0, 0.0));
    }
    if (st.anchorX != 0.0 || st.anchorY != 0.0) {
      acc = _mulAffine(acc, (1.0, 0.0, 0.0, 1.0, -st.anchorX, -st.anchorY));
    }
    return acc;
  }

  bool _isIdentityNodeTransform(NodeData node, EvaluatedNodeState st) {
    if (node.motionPathGeometryId != kNoResourceId &&
        st.motionPathProgress >= 0.0) {
      return false;
    }
    final Float32List? m = st.affineMatrix;
    if (m != null && m.length == 6) {
      return (m[0] - 1.0).abs() <= 1e-6 &&
          m[1].abs() <= 1e-6 &&
          m[2].abs() <= 1e-6 &&
          (m[3] - 1.0).abs() <= 1e-6 &&
          m[4].abs() <= 1e-6 &&
          m[5].abs() <= 1e-6;
    }
    return st.posX.abs() <= 1e-6 &&
        st.posY.abs() <= 1e-6 &&
        st.rotation.abs() <= 1e-6 &&
        st.skew.abs() <= 1e-6 &&
        (st.scaleX - 1.0).abs() <= 1e-6 &&
        (st.scaleY - 1.0).abs() <= 1e-6 &&
        st.anchorX.abs() <= 1e-6 &&
        st.anchorY.abs() <= 1e-6;
  }

  void _applyNodeTransform(
    ui.Canvas canvas,
    NodeData node,
    EvaluatedNodeState st,
  ) {
    // Handle SVG <animateMotion> path positioning + optional auto-orient using
    // a pre-sampled 128-point arc-length LUT (avoids computeMetrics per frame!).
    final (double, double, double)? motion = _sampleNodeMotionPath(node, st);
    if (motion != null) {
      final (double mx, double my, double angle) = motion;
      canvas.translate(mx, my);
      if (node.motionAutoOrient) {
        canvas.rotate(-angle);
      }
    }
    if (st.affineMatrix != null && st.affineMatrix!.length == 6) {
      final Float32List m = st.affineMatrix!;
      _mat4[0] = m[0];
      _mat4[1] = m[1];
      _mat4[4] = m[2];
      _mat4[5] = m[3];
      _mat4[12] = m[4];
      _mat4[13] = m[5];
      canvas.transform(_mat4);
      return;
    }
    if (st.posX != 0.0 || st.posY != 0.0) {
      canvas.translate(st.posX, st.posY);
    }
    if (st.rotation != 0.0) {
      canvas.rotate(st.rotation);
    }
    if (st.skew != 0.0) {
      final double angle = st.skewAxis;
      canvas.rotate(angle);
      canvas.skew(math.tan(st.skew), 0.0);
      canvas.rotate(-angle);
    }
    if (st.scaleX != 1.0 || st.scaleY != 1.0) {
      canvas.scale(st.scaleX, st.scaleY);
    }
    if (st.anchorX != 0.0 || st.anchorY != 0.0) {
      canvas.translate(-st.anchorX, -st.anchorY);
    }
  }

  ui.Path _resolveGeometryPath(int geomId) {
    if (geomId < 0 || geomId >= animation.data.geometries.length) {
      return ui.Path();
    }
    final ui.Path? staticPath = animation.staticPaths[geomId];
    if (staticPath != null) return staticPath;
    final ui.Path scratch = _dynamicGeomPaths[geomId] ??= ui.Path();
    return buildPathFromGeometry(
      animation.data.geometries[geomId],
      overrideCoords: evaluator.geometryCoordOverrides[geomId],
      overrideParams: evaluator.geometryParamOverrides[geomId],
      targetPath: scratch,
    );
  }

  ui.Path _resolveMaybeRoundedPath(int geomId, double roundRadius) =>
      roundRadius > 0.05
          ? _resolveRoundedGeometryPath(geomId, roundRadius)
          : _resolveGeometryPath(geomId);

  ui.Path _resolveRoundedGeometryPath(int geomId, double radius) {
    if (geomId < 0 || geomId >= animation.data.geometries.length) {
      return ui.Path();
    }
    final GeometryData g = animation.data.geometries[geomId];
    final ui.Path? rounded = switch (g.kind) {
      GeometryKind.rect => _tryRoundRectGeometry(
          g,
          evaluator.geometryParamOverrides[geomId],
          radius,
        ),
      GeometryKind.polystar => _tryRoundPolystarGeometry(
          g,
          evaluator.geometryParamOverrides[geomId],
          radius,
        ),
      GeometryKind.staticPath || GeometryKind.morphPath => _tryRoundPathGeom(
          g,
          geomId,
          radius,
        ),
      _ => null,
    };
    return rounded ?? _resolveGeometryPath(geomId);
  }

  ui.Path? _tryRoundPathGeom(GeometryData g, int geomId, double radius) {
    if (g.verbs == null || g.coordinates == null) return null;
    final Float32List coords =
        evaluator.geometryCoordOverrides[geomId] ?? g.coordinates!;
    final ({List<(double, double)> pts, bool closed})? poly =
        _extractPolygonalPoints(g.verbs!, coords);
    if (poly == null) return null;
    return _roundPolygonPoints(
      poly.pts,
      radius,
      closed: poly.closed,
      fillRule: g.fillRule,
    );
  }

  bool _areAllStaticGeometries(
    List<int> geometryIds, {
    bool checkCoordOverrides = false,
  }) {
    for (final int gid in geometryIds) {
      if (gid < 0 ||
          gid >= animation.staticPaths.length ||
          animation.staticPaths[gid] == null ||
          (checkCoordOverrides &&
              evaluator.geometryCoordOverrides[gid] != null)) {
        return false;
      }
    }
    return true;
  }

  ({bool anyEvenOdd, bool anyNonZero}) _inspectGeometryFillRules(
    List<int> geometryIds,
  ) {
    bool anyEvenOdd = false;
    bool anyNonZero = false;
    for (final int gid in geometryIds) {
      if (gid < animation.data.geometries.length &&
          animation.data.geometries[gid].fillRule == PathFillRule.evenOdd) {
        anyEvenOdd = true;
      } else {
        anyNonZero = true;
      }
    }
    return (anyEvenOdd: anyEvenOdd, anyNonZero: anyNonZero);
  }

  ui.Path _buildMixedFillRulePath(NodeData node, double roundRadius) {
    // Preserve distinct winding rules when a shape combines mixed nonZero
    // and evenOdd geometries by unioning per-rule subpaths.
    final ui.Path nzPath = ui.Path()..fillType = ui.PathFillType.nonZero;
    final ui.Path eoPath = ui.Path()..fillType = ui.PathFillType.evenOdd;
    for (final int gid in node.geometryIds) {
      final ui.Path sub = _resolveMaybeRoundedPath(gid, roundRadius);
      final bool isEo = gid < animation.data.geometries.length &&
          animation.data.geometries[gid].fillRule == PathFillRule.evenOdd;
      (isEo ? eoPath : nzPath).addPath(sub, ui.Offset.zero);
    }
    return ui.Path.combine(ui.PathOperation.union, nzPath, eoPath);
  }

  ui.Path _combineMultiGeometryPaths(
    int cacheKey,
    NodeData node,
    double roundRadius,
  ) {
    if (roundRadius <= 0.05) {
      final ui.Path? cached = _combinedStaticNodePaths[cacheKey];
      if (cached != null) return cached;
    }
    final (:bool anyEvenOdd, :bool anyNonZero) =
        _inspectGeometryFillRules(node.geometryIds);
    final ui.Path drawPath;
    if (anyEvenOdd && anyNonZero) {
      drawPath = _buildMixedFillRulePath(node, roundRadius);
    } else {
      drawPath = ui.Path();
      for (final int gid in node.geometryIds) {
        drawPath.addPath(
          _resolveMaybeRoundedPath(gid, roundRadius),
          ui.Offset.zero,
        );
      }
      if (anyEvenOdd) drawPath.fillType = ui.PathFillType.evenOdd;
    }
    if (roundRadius <= 0.05 && _areAllStaticGeometries(node.geometryIds)) {
      _combinedStaticNodePaths[cacheKey] = drawPath;
    }
    return drawPath;
  }

  ui.Path _applyCachedTrim(
    int cacheKey,
    NodeData node,
    ui.Path drawPath,
    _ShapePathModifiers mods,
  ) {
    final int trimFxId = mods.trimFxId!;
    final Float32List p = evaluator.effectStates[trimFxId].params;
    if (p.length < 3) return drawPath;
    final double start = p[0], end = p[1], offset = p[2];
    final bool sequential =
        (animation.data.effects[trimFxId].intParams?.firstOrNull ?? 0) ==
            TrimPathMode.individually.index;
    if (!_areAllStaticGeometries(node.geometryIds, checkCoordOverrides: true)) {
      return _applyTrimPath(drawPath, start, end, offset, sequential);
    }
    final (int, int, int, int, bool, int) trimKey = (
      cacheKey,
      (start * 10000.0).round(),
      (end * 10000.0).round(),
      (offset * 10000.0).round(),
      sequential,
      (mods.roundRadius * 100.0).round(),
    );
    final ui.Path? cachedTrim = _trimmedPathCache[trimKey];
    if (cachedTrim != null) return cachedTrim;
    final ui.Path trimmed =
        _applyTrimPath(drawPath, start, end, offset, sequential);
    if (_trimmedPathCache.length >=
        AnimationRenderer._kMaxTrimmedPathCacheEntries) {
      _trimmedPathCache.remove(_trimmedPathCache.keys.first);
    }
    _trimmedPathCache[trimKey] = trimmed;
    return trimmed;
  }

  ui.Path _buildNodeCombinedShapePath(
    int compIdx,
    int nodeIdx,
    NodeData node,
    _ShapePathModifiers mods,
  ) {
    final int cacheKey = (compIdx << 20) | nodeIdx;
    final ui.Path drawPath = node.geometryIds.length == 1
        ? _resolveMaybeRoundedPath(node.geometryIds.first, mods.roundRadius)
        : _combineMultiGeometryPaths(cacheKey, node, mods.roundRadius);
    if (mods.trimFxId != null) {
      return _applyCachedTrim(cacheKey, node, drawPath, mods);
    }
    return drawPath;
  }
}

final class _ShapePathModifiers {
  const _ShapePathModifiers({
    this.roundRadius = 0.0,
    this.trimFxId,
    this.repeaterFxIds,
  });

  final double roundRadius;
  final int? trimFxId;
  final List<int>? repeaterFxIds;
}

final class _CachedMotionPath {
  _CachedMotionPath(this._xs, this._ys, this._angles);

  factory _CachedMotionPath.fromPath(ui.Path path, {int samples = 128}) {
    final Float32List xs = Float32List(samples + 1);
    final Float32List ys = Float32List(samples + 1);
    final Float32List angles = Float32List(samples + 1);
    final List<ui.PathMetric> metrics = path.computeMetrics().toList();
    if (metrics.isEmpty) return _CachedMotionPath(xs, ys, angles);

    final double totalLen =
        metrics.fold(0.0, (double s, ui.PathMetric m) => s + m.length);
    for (int i = 0; i <= samples; i++) {
      double target = (i / samples) * totalLen;
      for (final ui.PathMetric m in metrics) {
        if (target <= m.length || identical(m, metrics.last)) {
          final ui.Tangent? tan =
              m.getTangentForOffset(target.clamp(0.0, m.length));
          if (tan != null) {
            xs[i] = tan.position.dx;
            ys[i] = tan.position.dy;
            angles[i] = tan.angle;
          }
          break;
        }
        target -= m.length;
      }
    }
    return _CachedMotionPath(xs, ys, angles);
  }

  final Float32List _xs;
  final Float32List _ys;
  final Float32List _angles;

  (double, double, double) sample(double progress) {
    final int n = _xs.length - 1;
    final double f = progress.clamp(0.0, 1.0) * n;
    final int i0 = f.floor().clamp(0, n);
    final int i1 = (i0 + 1).clamp(0, n);
    final double frac = f - i0;
    // Shortest-arc angle interpolation across the -pi/+pi discontinuity
    double dAngle = _angles[i1] - _angles[i0];
    while (dAngle > math.pi) {
      dAngle -= 2 * math.pi;
    }
    while (dAngle < -math.pi) {
      dAngle += 2 * math.pi;
    }
    return (
      _xs[i0] + (_xs[i1] - _xs[i0]) * frac,
      _ys[i0] + (_ys[i1] - _ys[i0]) * frac,
      _angles[i0] + dAngle * frac,
    );
  }
}
