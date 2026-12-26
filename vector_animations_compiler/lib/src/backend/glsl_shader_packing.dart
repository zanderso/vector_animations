// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'glsl_shader_backend.dart';

// ---------------------------------------------------------------------------
// Packed path table builders (`PATH_BBOX`, `PATH_META`, `SEGS`, `SEG_LENS`)
// ---------------------------------------------------------------------------

int _packCachedPath(String key, _EmitState st, int Function() pack) {
  final int? cached = st.packedPathIds[key];
  if (cached != null) return cached;
  return st.packedPathIds[key] = pack();
}

void _appendClosedFillSubpaths(
  List<List<(double, double)>> rawSubpaths,
  List<List<(double, double)>> out,
) {
  for (final List<(double, double)> poly in rawSubpaths) {
    if (poly.length < 3) continue;
    final List<(double, double)> closed = List<(double, double)>.of(poly);
    final (double fx, double fy) = closed.first;
    final (double lx, double ly) = closed.last;
    if ((fx - lx).abs() > 1e-4 || (fy - ly).abs() > 1e-4) {
      closed.add((fx, fy));
    }
    if (closed.length >= 4) out.add(closed);
  }
}

String _segListKey(List<(double, double, double, double)> segs) {
  final StringBuffer sb = StringBuffer();
  for (final (double ax, double ay, double bx, double by) in segs) {
    sb
      ..write(_f(ax))
      ..write(',')
      ..write(_f(ay))
      ..write(',')
      ..write(_f(bx))
      ..write(',')
      ..write(_f(by))
      ..write(';');
  }
  return sb.toString();
}

int _packSimplePolylines(
  List<List<(double, double)>> subpaths,
  int metaZ,
  _EmitState st,
) {
  final List<(double, double, double, double)> segList =
      <(double, double, double, double)>[];
  for (final List<(double, double)> poly in subpaths) {
    for (int i = 0; i + 1 < poly.length; i++) {
      final (double ax, double ay) = poly[i];
      final (double bx, double by) = poly[i + 1];
      if ((ax - bx).abs() < 1e-4 && (ay - by).abs() < 1e-4) continue;
      segList.add((ax, ay, bx, by));
    }
  }
  if (segList.isEmpty) return -1;
  final (int segStart, int segEnd) =
      st.packedSegRanges.putIfAbsent(_segListKey(segList), () {
    final int s = st.segs.length;
    st.segs.addAll(segList);
    st.totalSegments += segList.length;
    return (s, st.segs.length);
  });
  return _registerPackedPath(subpaths, (segStart, segEnd, metaZ, 0), st);
}

int _registerPackedPath(
  List<List<(double, double)>> subpaths,
  (int, int, int, int) meta,
  _EmitState st,
) {
  final int pid = st.pathBBox.length;
  st.pathBBox.add(_subpathsBounds(subpaths));
  st.pathMeta.add(meta);
  return pid;
}

List<List<(double, double)>> _flattenGeometry(IrGeometry g, _EmitState st) =>
    _flattenPath(
      g.verbs,
      g.coordinates,
      st.effectiveTolerance,
      st.options.maxSubdivisionsPerCurve,
    );

String _roundKeySuffix(double roundRadius) =>
    roundRadius > 0.05 ? ':r${(roundRadius * 100.0).round()}' : '';

String _roundFnSuffix(double roundRadius) =>
    roundRadius > 0.05 ? '_r${(roundRadius * 100.0).round()}' : '';

IrGeometry _preparePathGeometry(IrGeometry g, {double roundRadius = 0.0}) {
  if (roundRadius <= 0.05) return _asPathGeometry(g);
  switch (g.kind) {
    case GeometryKind.rect:
      final List<double> p = List<double>.of(g.params);
      while (p.length < 6) {
        p.add(0.0);
      }
      final double rx = math.max(p[4], roundRadius);
      final double ry = math.max(p[5] > 0.0 ? p[5] : p[4], roundRadius);
      p[4] = rx;
      p[5] = ry;
      return bakeParametricToPath(
        IrGeometry(kind: GeometryKind.rect, fillRule: g.fillRule, params: p),
      );
    case GeometryKind.polystar:
      return _roundPolygonalPathGeometry(bakeParametricToPath(g), roundRadius);
    case GeometryKind.staticPath || GeometryKind.morphPath:
      return _roundPolygonalPathGeometry(g, roundRadius);
    case GeometryKind.ellipse || GeometryKind.uvMesh:
      return _asPathGeometry(g);
  }
}

(double, double)? _tryStraightCubicEndpoint(
  List<(double, double)> pts,
  List<double> coords,
  int ci,
) {
  if (ci + 6 > coords.length || pts.isEmpty) return null;
  final (double prevX, double prevY) = pts.last;
  final double c1x = coords[ci], c1y = coords[ci + 1];
  final double c2x = coords[ci + 2], c2y = coords[ci + 3];
  final double ex = coords[ci + 4], ey = coords[ci + 5];
  if ((c1x - prevX).abs() < 1e-3 &&
      (c1y - prevY).abs() < 1e-3 &&
      (c2x - ex).abs() < 1e-3 &&
      (c2y - ey).abs() < 1e-3) {
    return (ex, ey);
  }
  return null;
}

void _flushPolySubpath(
  List<({List<(double, double)> pts, bool closed})> out,
  List<(double, double)>? pts, {
  required bool closed,
}) {
  if (pts == null || pts.isEmpty) return;
  if (closed && pts.length > 1) {
    final double dx = pts.first.$1 - pts.last.$1;
    final double dy = pts.first.$2 - pts.last.$2;
    if (dx * dx + dy * dy < 1e-6) pts.removeLast();
  }
  out.add((pts: pts, closed: closed));
}

(int nextCi, List<(double, double)>? cur)? _stepPolyVerb(
  int verb,
  List<double> coords,
  int ci,
  List<(double, double)>? cur,
  List<({List<(double, double)> pts, bool closed})> subpaths,
) {
  switch (verb) {
    case PathVerb.moveTo:
      _flushPolySubpath(subpaths, cur, closed: false);
      if (ci + 2 > coords.length) return null;
      return (ci + 2, <(double, double)>[(coords[ci], coords[ci + 1])]);
    case PathVerb.lineTo:
      if (ci + 2 > coords.length) return null;
      final List<(double, double)> pts = cur ?? <(double, double)>[];
      pts.add((coords[ci], coords[ci + 1]));
      return (ci + 2, pts);
    case PathVerb.cubicTo:
      final (double, double)? endPt =
          cur == null ? null : _tryStraightCubicEndpoint(cur, coords, ci);
      if (endPt == null) return null;
      cur!.add(endPt);
      return (ci + 6, cur);
    case PathVerb.close:
      _flushPolySubpath(subpaths, cur, closed: true);
      return (ci, null);
    default:
      return null;
  }
}

List<({List<(double, double)> pts, bool closed})>? _extractPolygonalSubpaths(
  List<int> verbs,
  List<double> coords,
) {
  final List<({List<(double, double)> pts, bool closed})> subpaths =
      <({List<(double, double)> pts, bool closed})>[];
  List<(double, double)>? cur;
  int ci = 0;

  for (final int v in verbs) {
    final (int nextCi, List<(double, double)>? nextCur)? step =
        _stepPolyVerb(v, coords, ci, cur, subpaths);
    if (step == null) return null;
    ci = step.$1;
    cur = step.$2;
  }
  _flushPolySubpath(subpaths, cur, closed: false);
  return subpaths;
}

bool _appendCornerFillet(
  (double, double) prev,
  (double, double) curr,
  (double, double) next, {
  required double radius,
  required bool started,
  required List<int> outVerbs,
  required List<double> outCoords,
}) {
  const double kRoundMagic = 0.5519;
  final double d1x = prev.$1 - curr.$1, d1y = prev.$2 - curr.$2;
  final double d2x = next.$1 - curr.$1, d2y = next.$2 - curr.$2;
  final double len1 = math.sqrt(d1x * d1x + d1y * d1y);
  final double len2 = math.sqrt(d2x * d2x + d2y * d2y);
  if (len1 < 1e-4 || len2 < 1e-4) return started;
  final double r1 = math.min(radius, len1 * 0.5);
  final double r2 = math.min(radius, len2 * 0.5);
  final double s1x = curr.$1 + d1x / len1 * r1;
  final double s1y = curr.$2 + d1y / len1 * r1;
  final double s2x = curr.$1 + d2x / len2 * r2;
  final double s2y = curr.$2 + d2y / len2 * r2;
  final double c1x = s1x + (curr.$1 - s1x) * kRoundMagic;
  final double c1y = s1y + (curr.$2 - s1y) * kRoundMagic;
  final double c2x = s2x + (curr.$1 - s2x) * kRoundMagic;
  final double c2y = s2y + (curr.$2 - s2y) * kRoundMagic;
  outVerbs.add(started ? PathVerb.lineTo : PathVerb.moveTo);
  outCoords.addAll(<double>[s1x, s1y]);
  outVerbs.add(PathVerb.cubicTo);
  outCoords.addAll(<double>[c1x, c1y, c2x, c2y, s2x, s2y]);
  return true;
}

void _appendRoundedSubpathVerbs(
  List<(double, double)> pts,
  bool closed,
  double radius,
  List<int> outVerbs,
  List<double> outCoords,
) {
  final int n = pts.length;
  if (n < 3) {
    outVerbs.add(PathVerb.moveTo);
    outCoords.addAll(<double>[pts.first.$1, pts.first.$2]);
    for (int i = 1; i < n; i++) {
      outVerbs.add(PathVerb.lineTo);
      outCoords.addAll(<double>[pts[i].$1, pts[i].$2]);
    }
    if (closed) outVerbs.add(PathVerb.close);
    return;
  }

  bool started = false;
  for (int i = 0; i < n; i++) {
    if (!closed && (i == 0 || i == n - 1)) {
      outVerbs.add(started ? PathVerb.lineTo : PathVerb.moveTo);
      outCoords.addAll(<double>[pts[i].$1, pts[i].$2]);
      started = true;
      continue;
    }
    started = _appendCornerFillet(
      pts[(i - 1 + n) % n],
      pts[i],
      pts[(i + 1) % n],
      radius: radius,
      started: started,
      outVerbs: outVerbs,
      outCoords: outCoords,
    );
  }
  if (closed && started) outVerbs.add(PathVerb.close);
}

IrGeometry _roundPolygonalPathGeometry(IrGeometry g, double radius) {
  if (radius <= 0.05) return g;
  final List<({List<(double, double)> pts, bool closed})>? subpaths =
      _extractPolygonalSubpaths(g.verbs, g.coordinates);
  if (subpaths == null || subpaths.isEmpty) return g;
  final List<int> outVerbs = <int>[];
  final List<double> outCoords = <double>[];
  for (final ({List<(double, double)> pts, bool closed}) sp in subpaths) {
    _appendRoundedSubpathVerbs(sp.pts, sp.closed, radius, outVerbs, outCoords);
  }
  if (outVerbs.isEmpty) return g;
  return IrGeometry(
    kind: GeometryKind.staticPath,
    fillRule: g.fillRule,
    verbs: outVerbs,
    coordinates: outCoords,
  );
}

bool _isFourCubicClosedPath(IrGeometry g) =>
    g.kind == GeometryKind.staticPath &&
    g.verbs.length == 6 &&
    g.coordinates.length == 26 &&
    g.verbs[0] == PathVerb.moveTo &&
    g.verbs[1] == PathVerb.cubicTo &&
    g.verbs[2] == PathVerb.cubicTo &&
    g.verbs[3] == PathVerb.cubicTo &&
    g.verbs[4] == PathVerb.cubicTo &&
    g.verbs[5] == PathVerb.close;

/// Detects whether [g] is a standard 4-cubic axis-aligned ellipse/circle
/// `staticPath` (`[moveTo, cubicTo*4, close]`), returning `(cx, cy, rx, ry)`.
(double cx, double cy, double rx, double ry)? _tryDetectStaticEllipse(
  IrGeometry g,
) {
  if (!_isFourCubicClosedPath(g)) return null;
  final List<double> c = g.coordinates;
  if ((c[24] - c[0]).abs() > 1e-2 || (c[25] - c[1]).abs() > 1e-2) return null;
  final List<(double, double)> pts = <(double, double)>[
    (c[0], c[1]),
    (c[6], c[7]),
    (c[12], c[13]),
    (c[18], c[19]),
  ];
  final double cx = 0.5 * (pts[0].$1 + pts[2].$1);
  final double cy = 0.5 * (pts[0].$2 + pts[2].$2);
  final double rx = math.max((pts[0].$1 - cx).abs(), (pts[1].$1 - cx).abs());
  final double ry = math.max((pts[0].$2 - cy).abs(), (pts[1].$2 - cy).abs());
  if (rx <= 1e-2 || ry <= 1e-2) return null;
  final double tolX = math.max(0.05, 0.015 * rx);
  final double tolY = math.max(0.05, 0.015 * ry);
  if ((0.5 * (pts[1].$1 + pts[3].$1) - cx).abs() > tolX ||
      (0.5 * (pts[1].$2 + pts[3].$2) - cy).abs() > tolY) {
    return null;
  }
  final bool horizFirst =
      (pts[0].$2 - cy).abs() <= tolY && (pts[1].$1 - cx).abs() <= tolX;
  final bool vertFirst =
      (pts[0].$1 - cx).abs() <= tolX && (pts[1].$2 - cy).abs() <= tolY;
  if (!horizFirst && !vertFirst) return null;
  if (!_matchEllipseCubicHandles(
      c, pts, (cx: cx, cy: cy, tolX: tolX, tolY: tolY))) {
    return null;
  }
  return (cx, cy, rx, ry);
}

bool _matchEllipseCubicHandles(
  List<double> c,
  List<(double, double)> pts,
  ({double cx, double cy, double tolX, double tolY}) spec,
) {
  const double k = 0.55228475;
  for (int seg = 0; seg < 4; seg++) {
    final (double ax, double ay) = pts[seg];
    final (double bx, double by) = pts[(seg + 1) & 3];
    final int base = 2 + seg * 6;
    final double expH1x = ax + (bx - spec.cx) * k;
    final double expH1y = ay + (by - spec.cy) * k;
    final double expH2x = bx + (ax - spec.cx) * k;
    final double expH2y = by + (ay - spec.cy) * k;
    if ((c[base] - expH1x).abs() > spec.tolX ||
        (c[base + 1] - expH1y).abs() > spec.tolY ||
        (c[base + 2] - expH2x).abs() > spec.tolX ||
        (c[base + 3] - expH2y).abs() > spec.tolY) {
      return false;
    }
  }
  return true;
}

int _packFillPath(
  int gid,
  IrGeometry g,
  _EmitState st, {
  double roundRadius = 0.0,
}) =>
    _packCachedPath('fill:$gid${_roundKeySuffix(roundRadius)}', st, () {
      final IrGeometry pathG =
          _preparePathGeometry(g, roundRadius: roundRadius);
      final List<List<(double, double)>> subpaths = <List<(double, double)>>[];
      _appendClosedFillSubpaths(_flattenGeometry(pathG, st), subpaths);
      return _packSimplePolylines(
        subpaths,
        g.fillRule == PathFillRule.evenOdd ? 1 : 0,
        st,
      );
    });

int _packCompoundFillPath(
  List<int> geomIds,
  PathFillRule fillRule,
  _EmitState st, {
  double roundRadius = 0.0,
}) {
  final int eo = fillRule == PathFillRule.evenOdd ? 1 : 0;
  return _packCachedPath(
      'comp:${geomIds.join("_")}:$eo${_roundKeySuffix(roundRadius)}', st, () {
    final List<List<(double, double)>> subpaths = <List<(double, double)>>[];
    for (final int gid in geomIds) {
      if (gid >= st.doc.geometries.length) continue;
      final IrGeometry g = _preparePathGeometry(st.doc.geometries[gid],
          roundRadius: roundRadius);
      _appendClosedFillSubpaths(_flattenGeometry(g, st), subpaths);
    }
    return _packSimplePolylines(subpaths, eo, st);
  });
}

int _packStrokePath(
  int gid,
  IrGeometry g,
  _EmitState st, {
  double roundRadius = 0.0,
}) =>
    _packCachedPath('stroke:$gid${_roundKeySuffix(roundRadius)}', st, () {
      final IrGeometry pathG =
          _preparePathGeometry(g, roundRadius: roundRadius);
      return _packSimplePolylines(_flattenGeometry(pathG, st), 0, st);
    });

int _packArcLengthPath(
  String key,
  IrGeometry g,
  _EmitState st, {
  required bool normalizeTotal,
}) {
  final int? cached = st.packedPathIds[key];
  if (cached != null) return cached;

  final List<List<(double, double)>> subpaths = _flattenGeometry(g, st);
  final int segStart = st.segs.length;
  final int lenBase = st.segLens.length;
  final double totalLen = _appendArcLengthSegs(
    subpaths,
    st,
    normalizeTotal: normalizeTotal,
  );
  if (st.segs.length == segStart || (normalizeTotal && totalLen <= 1e-4)) {
    return st.packedPathIds[key] = -1;
  }
  if (normalizeTotal) {
    for (int i = lenBase; i < st.segLens.length; i++) {
      final (double l0, double l1) = st.segLens[i];
      st.segLens[i] = (l0 / totalLen, l1 / totalLen);
    }
  }
  return st.packedPathIds[key] = _registerPackedPath(
    subpaths,
    (segStart, st.segs.length, lenBase, 0),
    st,
  );
}

double _appendArcLengthSegs(
  List<List<(double, double)>> subpaths,
  _EmitState st, {
  required bool normalizeTotal,
}) {
  double totalLen = 0.0;
  for (final List<(double, double)> poly in subpaths) {
    double accLen = normalizeTotal ? totalLen : 0.0;
    for (int i = 0; i + 1 < poly.length; i++) {
      final (double ax, double ay) = poly[i];
      final (double bx, double by) = poly[i + 1];
      final double segLen =
          math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
      if (segLen < 1e-4) continue;
      st.segs.add((ax, ay, bx, by));
      st.segLens.add((accLen, accLen + segLen));
      st.totalSegments++;
      accLen += segLen;
    }
    if (normalizeTotal) totalLen = accLen;
  }
  return totalLen;
}

int _packTrimPath(
  int gid,
  IrGeometry g,
  _EmitState st, {
  double roundRadius = 0.0,
}) =>
    _packArcLengthPath(
      'trim:$gid${_roundKeySuffix(roundRadius)}',
      _preparePathGeometry(g, roundRadius: roundRadius),
      st,
      normalizeTotal: true,
    );

int _packDashPath(
  int gid,
  IrGeometry g,
  _EmitState st, {
  double roundRadius = 0.0,
}) =>
    _packArcLengthPath(
      'dash:$gid${_roundKeySuffix(roundRadius)}',
      _preparePathGeometry(g, roundRadius: roundRadius),
      st,
      normalizeTotal: false,
    );

int _packMorphPath(int gid, IrGeometry g, IrTrack track, _EmitState st) {
  final String key = 'morph:$gid';
  final int? cached = st.packedPathIds[key];
  if (cached != null) return cached;

  final List<IrKeyframe> rawKfs = track.keyframes;
  if (rawKfs.isEmpty) {
    return st.packedPathIds[key] = _packFillPath(gid, g, st);
  }

  final List<int> verbSubdivs = _computeMorphVerbSubdivs(
    g.verbs,
    rawKfs.map((IrKeyframe k) => k.floatListValue ?? g.coordinates).toList(),
    st.effectiveTolerance * 1.5,
    st.options.maxSubdivisionsPerCurve,
  );
  final List<List<(double, double)>> rawPolys = <List<(double, double)>>[
    for (final IrKeyframe kf in rawKfs)
      _flattenPathByVerbSubdivs(
        g.verbs,
        kf.floatListValue ?? g.coordinates,
        verbSubdivs,
      ),
  ];

  final List<int> keptIndices =
      _selectDecimatedMorphIndices(gid, rawKfs, rawPolys, st);
  final List<IrKeyframe> kfs = <IrKeyframe>[
    for (final int i in keptIndices) rawKfs[i],
  ];
  final List<List<(double, double)>> kfPolys = <List<(double, double)>>[
    for (final int i in keptIndices) rawPolys[i],
  ];

  final int nVerts = kfPolys.first.length;
  if (nVerts < 2) return st.packedPathIds[key] = -1;

  final int kfStart = st.kfMorph.length;
  for (int ki = 0; ki < kfs.length; ki++) {
    final IrKeyframe kf = kfs[ki];
    final List<(double, double)> pose = kfPolys[ki];
    final StringBuffer poseKey = StringBuffer();
    for (final (double x, double y) in pose) {
      poseKey
        ..write(_f(x))
        ..write(',')
        ..write(_f(y))
        ..write(';');
    }
    final int vOff = st.morphPoseOffsets.putIfAbsent(poseKey.toString(), () {
      final int off = st.morphVerts.length;
      st.morphVerts.addAll(pose);
      return off;
    });
    st.kfMorph.add((
      kf.frame,
      _interpCode(kf.interpolation).toDouble(),
      _internKfEase(kf, st).toDouble(),
      vOff.toDouble(),
    ));
  }
  st.totalSegments += nVerts - 1;
  final int evenOddBit = g.fillRule == PathFillRule.evenOdd ? 1 : 0;
  final int closedBit = g.verbs.contains(PathVerb.close) ? 2 : 0;
  return st.packedPathIds[key] = _registerPackedPath(
    kfPolys,
    (kfStart, kfs.length, 0, (nVerts << 2) | closedBit | evenOddBit),
    st,
  );
}

List<int> _selectDecimatedMorphIndices(
  int gid,
  List<IrKeyframe> rawKfs,
  List<List<(double, double)>> rawPolys,
  _EmitState st,
) {
  final (double minX, double minY, double maxX, double maxY) =
      _subpathsBounds(rawPolys);
  final double localSpan =
      rawPolys.any((List<(double, double)> p) => p.isNotEmpty)
          ? math.max(maxX - minX, maxY - minY)
          : math.max(st.width, st.height);
  double morphRdpTol = rawKfs.length > 24
      ? math.max(0.20, localSpan * 0.002)
      : math.max(0.15, st.effectiveTolerance);
  final double initialRdpTol = morphRdpTol;
  List<int> keptIndices =
      _decimateMorphKeyframes(rawKfs, rawPolys, morphRdpTol);

  final int vertsPerPose = rawPolys.isNotEmpty ? rawPolys.first.length : 0;
  int loosenSteps = 0;
  while (vertsPerPose > 0 &&
      keptIndices.length > 16 &&
      keptIndices.length * vertsPerPose > 1024 &&
      morphRdpTol < localSpan * 0.05) {
    morphRdpTol *= 1.6;
    loosenSteps++;
    keptIndices = _decimateMorphKeyframes(rawKfs, rawPolys, morphRdpTol);
  }
  if (loosenSteps > 0) {
    st.warnings.add(
      'Morph geometry #$gid (${rawKfs.length} keyframes x $vertsPerPose '
      'vertices) underwent aggressive RDP decimation (tolerance '
      '${initialRdpTol.toStringAsFixed(2)} -> ${morphRdpTol.toStringAsFixed(2)}, '
      'kept ${keptIndices.length}/${rawKfs.length} keyframes) to fit GPU '
      'constant table budgets; visual fidelity may degrade.',
    );
  }
  return keptIndices;
}

List<int> _computeMorphVerbSubdivs(
  List<int> verbs,
  List<List<double>> allCoords,
  double tol,
  int maxSubdivisionsPerCurve,
) {
  final int maxSub = allCoords.length > 24
      ? math.min(5, maxSubdivisionsPerCurve)
      : math.min(8, maxSubdivisionsPerCurve);
  final List<int> subdivs = List<int>.filled(verbs.length, 1);
  for (final List<double> coords in allCoords) {
    _updateVerbSubdivsForPose(
      verbs,
      coords,
      subdivs,
      (tol: tol, maxSub: maxSub, optMax: maxSubdivisionsPerCurve),
    );
  }
  return subdivs;
}

void _updateVerbSubdivsForPose(
  List<int> verbs,
  List<double> coords,
  List<int> subdivs,
  ({double tol, int maxSub, int optMax}) cfg,
) {
  double cx = 0, cy = 0, sx = 0, sy = 0;
  int ci = 0;
  for (int vi = 0; vi < verbs.length; vi++) {
    switch (verbs[vi]) {
      case PathVerb.moveTo:
        cx = sx = coords[ci++];
        cy = sy = coords[ci++];
      case PathVerb.lineTo:
        cx = coords[ci++];
        cy = coords[ci++];
      case PathVerb.quadTo:
        final double qx = coords[ci++], qy = coords[ci++];
        final double ex = coords[ci++], ey = coords[ci++];
        final int s =
            _quadSteps((cx, cy), (qx, qy), (ex, ey), cfg.tol, cfg.optMax)
                .clamp(2, cfg.maxSub);
        if (s > subdivs[vi]) subdivs[vi] = s;
        cx = ex;
        cy = ey;
      case PathVerb.cubicTo:
        final double x1 = coords[ci++], y1 = coords[ci++];
        final double x2 = coords[ci++], y2 = coords[ci++];
        final double ex = coords[ci++], ey = coords[ci++];
        final int s = _cubicSteps(
          (cx, cy),
          (x1, y1),
          (x2, y2),
          (ex, ey),
          (tol: cfg.tol, maxSub: cfg.optMax),
        ).clamp(2, cfg.maxSub);
        if (s > subdivs[vi]) subdivs[vi] = s;
        cx = ex;
        cy = ey;
      case PathVerb.close:
        cx = sx;
        cy = sy;
    }
  }
}

List<(double, double)> _flattenPathByVerbSubdivs(
  List<int> verbs,
  List<double> coords,
  List<int> verbSubdivs,
) {
  final List<(double, double)> pts = <(double, double)>[];
  double cx = 0, cy = 0, sx = 0, sy = 0;
  int ci = 0;
  for (int vi = 0; vi < verbs.length; vi++) {
    final int subdivs = verbSubdivs[vi];
    switch (verbs[vi]) {
      case PathVerb.moveTo:
        cx = sx = coords[ci++];
        cy = sy = coords[ci++];
        pts.add((cx, cy));
      case PathVerb.lineTo:
        cx = coords[ci++];
        cy = coords[ci++];
        pts.add((cx, cy));
      case PathVerb.quadTo:
        (cx, cy) = _appendQuadFromCoords(pts, (cx, cy), coords, ci, subdivs);
        ci += 4;
      case PathVerb.cubicTo:
        (cx, cy) = _appendCubicFromCoords(pts, (cx, cy), coords, ci, subdivs);
        ci += 6;
      case PathVerb.close:
        pts.add((sx, sy));
        cx = sx;
        cy = sy;
    }
  }
  return pts;
}

List<bool> _decimateLinearSpans(
  List<IrKeyframe> kfs,
  double threshold,
  double Function(int a, int b, int i, double t) errorAt,
) {
  final int n = kfs.length;
  final List<bool> keep = List<bool>.filled(n, false);
  keep[0] = true;
  keep[n - 1] = true;
  for (int i = 0; i < n; i++) {
    if (kfs[i].interpolation != InterpolationMode.linear) {
      keep[i] = true;
      if (i + 1 < n) keep[i + 1] = true;
    }
  }
  int runStart = 0;
  for (int i = 1; i < n; i++) {
    if (keep[i]) {
      _rdpGenericSpan(
        (kfs: kfs, threshold: threshold, errorAt: errorAt),
        keep,
        runStart,
        i,
      );
      runStart = i;
    }
  }
  return keep;
}

void _rdpGenericSpan(
  ({
    List<IrKeyframe> kfs,
    double threshold,
    double Function(int a, int b, int i, double t) errorAt,
  }) ctx,
  List<bool> keep,
  int a,
  int b,
) {
  if (b <= a + 1) return;
  final double fA = ctx.kfs[a].frame;
  final double fSpan = math.max(1e-5, ctx.kfs[b].frame - fA);
  double maxErr = 0.0;
  int split = -1;
  for (int i = a + 1; i < b; i++) {
    final double t = ((ctx.kfs[i].frame - fA) / fSpan).clamp(0.0, 1.0);
    final double err = ctx.errorAt(a, b, i, t);
    if (err > maxErr) {
      maxErr = err;
      split = i;
    }
  }
  if (maxErr > ctx.threshold && split > a && split < b) {
    keep[split] = true;
    _rdpGenericSpan(ctx, keep, a, split);
    _rdpGenericSpan(ctx, keep, split, b);
  }
}

List<int> _decimateMorphKeyframes(
  List<IrKeyframe> kfs,
  List<List<(double, double)>> polys,
  double tol,
) {
  final int n = kfs.length;
  if (n <= 3) return List<int>.generate(n, (int i) => i);
  final List<bool> keep = _decimateLinearSpans(
    kfs,
    tol,
    (int a, int b, int i, double t) =>
        _morphPoseInterpError(polys[a], polys[b], polys[i], t),
  );
  return <int>[
    for (int i = 0; i < n; i++)
      if (keep[i]) i,
  ];
}

double _morphPoseInterpError(
  List<(double, double)> pA,
  List<(double, double)> pB,
  List<(double, double)> pI,
  double t,
) {
  double err = 0.0;
  for (int v = 0; v < pI.length; v++) {
    final double ex = pA[v].$1 + (pB[v].$1 - pA[v].$1) * t;
    final double ey = pA[v].$2 + (pB[v].$2 - pA[v].$2) * t;
    final double d = math.max((pI[v].$1 - ex).abs(), (pI[v].$2 - ey).abs());
    if (d > err) err = d;
  }
  return err;
}

List<IrKeyframe> _decimateMatKeyframes(
  List<IrKeyframe> kfs, {
  required double posTol,
  required double linTol,
}) {
  final int n = kfs.length;
  if (n <= 8) return kfs;
  const List<double> id = <double>[1, 0, 0, 1, 0, 0];
  final List<bool> keep =
      _decimateLinearSpans(kfs, 1.0, (int a, int b, int i, double t) {
    final List<double> mA = kfs[a].floatListValue ?? id;
    final List<double> mB = kfs[b].floatListValue ?? id;
    final List<double> mI = kfs[i].floatListValue ?? id;
    double norm = 0.0;
    for (int c = 0; c < 6; c++) {
      final double tol = c < 4 ? linTol : posTol;
      final double d = (mI[c] - (mA[c] + (mB[c] - mA[c]) * t)).abs() / tol;
      if (d > norm) norm = d;
    }
    return norm;
  });
  return <IrKeyframe>[
    for (int i = 0; i < n; i++)
      if (keep[i]) kfs[i],
  ];
}

// ---------------------------------------------------------------------------
// Path flattening helpers
// ---------------------------------------------------------------------------

List<List<(double, double)>> _flattenPath(
  List<int> verbs,
  List<double> coords,
  double tol,
  int maxSubdivisionsPerCurve,
) {
  final List<List<(double, double)>> subpaths = <List<(double, double)>>[];
  List<(double, double)>? cur;
  double cx = 0, cy = 0, sx = 0, sy = 0;
  int ci = 0;
  for (final int v in verbs) {
    switch (v) {
      case PathVerb.moveTo:
        if (cur != null && cur.length >= 2) subpaths.add(cur);
        cx = sx = coords[ci++];
        cy = sy = coords[ci++];
        cur = <(double, double)>[(cx, cy)];
      case PathVerb.lineTo:
        cx = coords[ci++];
        cy = coords[ci++];
        (cur ??= <(double, double)>[(0, 0)]).add((cx, cy));
      case PathVerb.quadTo:
        cur ??= <(double, double)>[(cx, cy)];
        final int steps = _quadSteps(
          (cx, cy),
          (coords[ci], coords[ci + 1]),
          (coords[ci + 2], coords[ci + 3]),
          tol,
          maxSubdivisionsPerCurve,
        );
        (cx, cy) = _appendQuadFromCoords(cur, (cx, cy), coords, ci, steps);
        ci += 4;
      case PathVerb.cubicTo:
        cur ??= <(double, double)>[(cx, cy)];
        final int steps = _cubicSteps(
          (cx, cy),
          (coords[ci], coords[ci + 1]),
          (coords[ci + 2], coords[ci + 3]),
          (coords[ci + 4], coords[ci + 5]),
          (tol: tol, maxSub: maxSubdivisionsPerCurve),
        );
        (cx, cy) = _appendCubicFromCoords(cur, (cx, cy), coords, ci, steps);
        ci += 6;
      case PathVerb.close:
        if (cur != null && ((cx - sx).abs() > 1e-4 || (cy - sy).abs() > 1e-4)) {
          cur.add((sx, sy));
        }
        cx = sx;
        cy = sy;
    }
  }
  if (cur != null && cur.length >= 2) subpaths.add(cur);
  return subpaths;
}

(double, double) _appendQuadFromCoords(
  List<(double, double)> out,
  (double, double) p0,
  List<double> coords,
  int ci,
  int steps,
) {
  final double qx = coords[ci], qy = coords[ci + 1];
  final double ex = coords[ci + 2], ey = coords[ci + 3];
  for (int s = 1; s <= steps; s++) {
    final double t = s / steps;
    final double mt = 1 - t;
    out.add((
      mt * mt * p0.$1 + 2 * mt * t * qx + t * t * ex,
      mt * mt * p0.$2 + 2 * mt * t * qy + t * t * ey,
    ));
  }
  return (ex, ey);
}

(double, double) _appendCubicFromCoords(
  List<(double, double)> out,
  (double, double) p0,
  List<double> coords,
  int ci,
  int steps,
) {
  final double x1 = coords[ci], y1 = coords[ci + 1];
  final double x2 = coords[ci + 2], y2 = coords[ci + 3];
  final double ex = coords[ci + 4], ey = coords[ci + 5];
  for (int s = 1; s <= steps; s++) {
    final double t = s / steps;
    final double mt = 1 - t;
    out.add((
      mt * mt * mt * p0.$1 +
          3 * mt * mt * t * x1 +
          3 * mt * t * t * x2 +
          t * t * t * ex,
      mt * mt * mt * p0.$2 +
          3 * mt * mt * t * y1 +
          3 * mt * t * t * y2 +
          t * t * t * ey,
    ));
  }
  return (ex, ey);
}

int _quadSteps(
  (double, double) p0,
  (double, double) p1,
  (double, double) p2,
  double tol,
  int maxSub,
) {
  final double d = _pointLineDist(p1, p0, p2);
  final int n = math.sqrt(d / math.max(0.01, tol)).ceil();
  return n.clamp(2, maxSub);
}

int _cubicSteps(
  (double, double) p0,
  (double, double) p1,
  (double, double) p2,
  (double, double) p3,
  ({double tol, int maxSub}) cfg,
) {
  final double d1 = _pointLineDist(p1, p0, p3);
  final double d2 = _pointLineDist(p2, p0, p3);
  final double d = math.max(d1, d2);
  final int n = (math.sqrt(d / math.max(0.01, cfg.tol)) * 1.5).ceil();
  return n.clamp(2, cfg.maxSub);
}

double _pointLineDist(
  (double, double) p,
  (double, double) a,
  (double, double) b,
) {
  final double dx = b.$1 - a.$1;
  final double dy = b.$2 - a.$2;
  final double len = math.sqrt(dx * dx + dy * dy);
  if (len < 1e-5) {
    return math.sqrt(
      (p.$1 - a.$1) * (p.$1 - a.$1) + (p.$2 - a.$2) * (p.$2 - a.$2),
    );
  }
  return ((p.$1 - a.$1) * dy - (p.$2 - a.$2) * dx).abs() / len;
}

(double, double, double, double) _polyBounds(List<(double, double)> poly) {
  double minX = double.infinity, minY = double.infinity;
  double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
  for (final (double x, double y) in poly) {
    if (x < minX) minX = x;
    if (y < minY) minY = y;
    if (x > maxX) maxX = x;
    if (y > maxY) maxY = y;
  }
  return (minX, minY, maxX, maxY);
}

(double, double, double, double) _subpathsBounds(
  List<List<(double, double)>> subpaths,
) {
  double minX = double.infinity, minY = double.infinity;
  double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
  for (final List<(double, double)> poly in subpaths) {
    if (poly.isEmpty) continue;
    final (double x0, double y0, double x1, double y1) = _polyBounds(poly);
    if (x0 < minX) minX = x0;
    if (y0 < minY) minY = y0;
    if (x1 > maxX) maxX = x1;
    if (y1 > maxY) maxY = y1;
  }
  if (!minX.isFinite) return (0, 0, 0, 0);
  return (minX, minY, maxX, maxY);
}
