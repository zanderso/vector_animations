// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'flutter_gpu_backend.dart';

// -----------------------------------------------------------------------------
// GEOMETRY FLATTENING, ROUNDING & TRIANGULATION (EAR-CLIPPING)
// -----------------------------------------------------------------------------

extension _GpuEmitterGeometry on _GpuEmitter {
  List<_Contour> _flattenGeometry(IrGeometry g, {double roundRadius = 0.0}) {
    switch (g.kind) {
      case GeometryKind.rect:
        return _flattenRect(g.params, extraRound: roundRadius);
      case GeometryKind.ellipse:
        return _flattenEllipse(g.params);
      case GeometryKind.polystar:
        return roundRadius > 0.05
            ? _roundContours(_flattenPolystar(g.params), roundRadius)
            : _flattenPolystar(g.params);
      case GeometryKind.staticPath:
      case GeometryKind.morphPath:
        if (roundRadius > 0.05) {
          final List<_Contour>? rounded =
              _tryRoundPolygonalPath(g.verbs, g.coordinates, roundRadius);
          if (rounded != null) return rounded;
        }
        return _flattenPathVerbs(g.verbs, g.coordinates);
      case GeometryKind.uvMesh:
        return const <_Contour>[];
    }
  }

  /// Rounds polygonal `staticPath`/`morphPath` corners using Lottie's exact
  /// cubic fillet constant (`0.5519`), returning `null` if the path contains
  /// curved segments.
  List<_Contour>? _tryRoundPolygonalPath(
    List<int> verbs,
    List<double> coords,
    double radius,
  ) {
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
          final (double, double)? endPt = _tryStraightCubicEnd(pts, coords, ci);
          if (endPt == null) return null;
          pts.add(endPt);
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
      if (dx * dx + dy * dy < 1e-6) pts.removeLast();
    }
    if (pts.length < 3) return null;
    return _roundContours(<_Contour>[_Contour(pts, closed: closed)], radius);
  }

  List<_Contour> _roundContours(List<_Contour> contours, double radius) {
    if (radius <= 0.05) return contours;
    return <_Contour>[
      for (final _Contour c in contours)
        c.points.length < 3 ? c : _roundSingleContour(c, radius),
    ];
  }

  List<_Contour> _flattenRect(List<double> p, {double extraRound = 0.0}) {
    if (p.length < 4) return const <_Contour>[];
    final double x = p[0], y = p[1], w = p[2], h = p[3];
    final double rx = math
        .max(p.length > 4 ? p[4] : 0.0, extraRound)
        .clamp(0.0, w.abs() * 0.5);
    final double ry = math
        .max(p.length > 5 ? p[5] : rx, extraRound)
        .clamp(0.0, h.abs() * 0.5);

    if (rx <= 1e-4 && ry <= 1e-4) {
      return <_Contour>[
        _Contour(
          <(double, double)>[
            (x, y),
            (x + w, y),
            (x + w, y + h),
            (x, y + h),
          ],
          closed: true,
        ),
      ];
    }

    final int segs = math.max(6, (math.max(rx, ry) * 0.5).ceil().clamp(6, 20));
    final List<(double, double)> pts = _buildRoundedRectPoints(
      (x: x, y: y, w: w, h: h, rx: rx, ry: ry),
      segs,
    );
    return <_Contour>[_Contour(_dedupPoints(pts), closed: true)];
  }

  List<_Contour> _flattenEllipse(List<double> p) {
    if (p.length < 4) return const <_Contour>[];
    final double cx = p[0], cy = p[1], rx = p[2].abs(), ry = p[3].abs();
    if (rx <= 1e-5 || ry <= 1e-5) return const <_Contour>[];
    final double maxR = math.max(rx, ry);
    final int rawSegs = (math.pi /
            math
                .acos((maxR - _effectiveTol).clamp(0.0, maxR) / maxR)
                .clamp(0.03, 0.5))
        .ceil()
        .clamp(36, 96);
    final int segs = ((rawSegs + 3) & ~3).clamp(36, 96);
    return <_Contour>[
      _Contour(_sampleEllipsePoints(cx, cy, rx, ry, segs), closed: true),
    ];
  }

  List<_Contour> _flattenPolystar(List<double> p) {
    if (p.length < 6) return const <_Contour>[];
    final bool isStar = p[0] >= 0.5;
    final int points = p[1].round().clamp(3, 64);
    final double cx = p[2], cy = p[3];
    final double outerR = p[4];
    final double innerR = p[5];
    final double outerRound = p.length > 6 ? p[6] : 0.0;
    final double innerRound = p.length > 7 ? p[7] : 0.0;
    final double rot = p.length > 8 ? p[8] : 0.0;
    final bool hasRound =
        outerRound.abs() > 1e-4 || (isStar && innerRound.abs() > 1e-4);
    final int count = isStar ? points * 2 : points;
    if (!hasRound) {
      final List<(double, double)> pts = <(double, double)>[];
      for (int i = 0; i < count; i++) {
        final double r = (isStar && i.isOdd) ? innerR : outerR;
        final double ang = rot - math.pi / 2.0 + (2.0 * math.pi * i) / count;
        pts.add((cx + math.cos(ang) * r, cy + math.sin(ang) * r));
      }
      return <_Contour>[_Contour(pts, closed: true)];
    }
    return _flattenRoundedPolystar((
      isStar: isStar,
      points: points,
      count: count,
      cx: cx,
      cy: cy,
      outerR: outerR,
      innerR: innerR,
      outerRound: outerRound,
      innerRound: innerRound,
      rot: rot,
    ));
  }

  List<_Contour> _flattenPathVerbs(
    List<int> verbs,
    List<double> coords, {
    List<int>? fixedSubdivsPerVerb,
  }) {
    final List<_Contour> contours = <_Contour>[];
    final bool dedup = fixedSubdivsPerVerb == null;
    List<(double, double)>? cur;
    double cx = 0.0, cy = 0.0;
    double sx = 0.0, sy = 0.0;
    int ci = 0;

    for (int vi = 0; vi < verbs.length; vi++) {
      switch (verbs[vi]) {
        case PathVerb.moveTo:
          _flushFlattenedContour(contours, cur, closed: false, dedup: dedup);
          cur = null;
          if (ci + 1 < coords.length) {
            cx = sx = coords[ci++];
            cy = sy = coords[ci++];
            cur = <(double, double)>[(cx, cy)];
          }
        case PathVerb.lineTo:
          if (ci + 1 < coords.length) {
            final double x = coords[ci++];
            final double y = coords[ci++];
            (cur ??= <(double, double)>[(cx, cy)]).add((x, y));
            cx = x;
            cy = y;
          }
        case PathVerb.quadTo:
          if (ci + 3 >= coords.length) break;
          final int n = fixedSubdivsPerVerb?[vi] ??
              _quadSubdivCount(
                cx,
                cy,
                coords[ci],
                coords[ci + 1],
                coords[ci + 2],
                coords[ci + 3],
              );
          cur ??= <(double, double)>[(cx, cy)];
          _appendQuadSubdivs(cur, coords, ci, n);
          cx = coords[ci + 2];
          cy = coords[ci + 3];
          ci += 4;
        case PathVerb.cubicTo:
          if (ci + 5 >= coords.length) break;
          final int n = fixedSubdivsPerVerb?[vi] ??
              _cubicSubdivCount(
                cx,
                cy,
                coords[ci],
                coords[ci + 1],
                coords[ci + 2],
                coords[ci + 3],
                coords[ci + 4],
                coords[ci + 5],
              );
          cur ??= <(double, double)>[(cx, cy)];
          _appendCubicSubdivs(cur, coords, ci, n);
          cx = coords[ci + 4];
          cy = coords[ci + 5];
          ci += 6;
        case PathVerb.close:
          _flushFlattenedContour(contours, cur, closed: true, dedup: dedup);
          cur = null;
          cx = sx;
          cy = sy;
      }
    }
    _flushFlattenedContour(contours, cur, closed: false, dedup: dedup);
    return contours;
  }

  int _quadSubdivCount(
    double x0,
    double y0,
    double cx,
    double cy,
    double x1,
    double y1,
  ) {
    final double ex = 0.5 * (x0 + x1) - cx;
    final double ey = 0.5 * (y0 + y1) - cy;
    final double err = 0.5 * math.sqrt(ex * ex + ey * ey);
    return _subdivCountForError(err);
  }

  int _cubicSubdivCount(
    double x0,
    double y0,
    double c1x,
    double c1y,
    double c2x,
    double c2y,
    double x1,
    double y1,
  ) {
    final double d1x = 3.0 * c1x - 2.0 * x0 - x1;
    final double d1y = 3.0 * c1y - 2.0 * y0 - y1;
    final double d2x = 3.0 * c2x - x0 - 2.0 * x1;
    final double d2y = 3.0 * c2y - y0 - 2.0 * y1;
    final double err = math.sqrt(
          math.max(d1x * d1x + d1y * d1y, d2x * d2x + d2y * d2y),
        ) /
        4.0;
    return _subdivCountForError(err);
  }

  int _subdivCountForError(double err) {
    if (err <= 1e-4) return 1;
    if (err <= _effectiveTol) return 4;
    return math
        .sqrt(err / _effectiveTol)
        .ceil()
        .clamp(4, options.maxSubdivisionsPerCurve);
  }

  bool _isConvexPolygon(List<(double, double)> pts) {
    final int n = pts.length;
    if (n < 3) return false;
    double sign = 0.0;
    for (int i = 0; i < n; i++) {
      final (double x0, double y0) = pts[i];
      final (double x1, double y1) = pts[(i + 1) % n];
      final (double x2, double y2) = pts[(i + 2) % n];
      final double cross = (x1 - x0) * (y2 - y1) - (y1 - y0) * (x2 - x1);
      if (cross.abs() <= 1e-4) continue;
      if (sign == 0.0) {
        sign = cross;
      } else if (sign * cross < 0.0) {
        return false;
      }
    }
    return sign != 0.0;
  }

  /// Generalizes AOT ear-clipping to shapes with multiple contours:
  /// partitions non-overlapping contours into disjoint `(outer, holes[])`
  /// components, bridges each component's holes into its outer ring along
  /// mutually visible diagonals, ear-clips each component, and concatenates
  /// their triangle meshes (`H-GPU-3`).
  /// Returns `null` (falling back safely to stencil-cover) if contours overlap,
  /// nest >1 level, or have same winding under `PathFillRule.nonZero`.
  (List<(double, double)>, List<int>)? _earClipContoursWithHoles(
    List<_Contour> contours,
    PathFillRule fillRule,
  ) {
    if (contours.length < 2) return null;
    final ({List<double> areas, List<_Bounds2D> bboxes})? validated =
        _validateContoursForEarClip(contours);
    if (validated == null) return null;

    final Map<int, List<int>>? holesByOuter = _partitionContoursByOuter(
      contours,
      validated.bboxes,
      validated.areas,
      fillRule,
    );
    if (holesByOuter == null) return null;

    final List<(double, double)> outVerts = <(double, double)>[];
    final List<int> outTris = <int>[];

    for (final MapEntry<int, List<int>> entry in holesByOuter.entries) {
      final int outerIdx = entry.key;
      final List<int> holeIndices = entry.value;
      final List<(double, double)> outerPts = validated.areas[outerIdx] > 0
          ? List<(double, double)>.of(contours[outerIdx].points)
          : contours[outerIdx].points.reversed.toList();

      final List<(double, double)>? merged = _bridgeHolesIntoOuter(
        outerPts,
        contours,
        holeIndices,
        validated.areas,
      );
      if (merged == null) return null;

      final List<int>? tris = _earClipSimplePolygon(
        merged,
        skipSelfIntersectionCheck: holeIndices.isNotEmpty,
      );
      if (tris == null) return null;
      final int vBase = outVerts.length;
      outVerts.addAll(merged);
      for (final int idx in tris) {
        outTris.add(vBase + idx);
      }
    }

    return outTris.isNotEmpty ? (outVerts, outTris) : null;
  }

  /// AOT ear-clipping triangulator for simple non-self-intersecting concave
  /// polygons. Returns `3 * (n - 2)` local vertex indices or `null` if the
  /// polygon is self-intersecting, degenerate, or exceeds the vertex cap
  /// (falling back safely to hardware stencil-then-cover).
  List<int>? _earClipSimplePolygon(
    List<(double, double)> pts, {
    bool skipSelfIntersectionCheck = false,
  }) {
    final int n = pts.length;
    if (n < 3 || n > 384) return null;

    final double area2 = _polygonSignedArea(pts) * 2.0;
    if (area2.abs() < 1e-4) return null;
    final double orient = area2 > 0.0 ? 1.0 : -1.0;

    if (!skipSelfIntersectionCheck && _polygonHasSelfIntersection(pts)) {
      return null;
    }

    final List<int> ring = List<int>.generate(n, (int i) => i);
    final List<int> tris = <int>[];

    int guard = n * n;
    while (ring.length > 3 && guard-- > 0) {
      final int earIdx = _findNextEarIndex(pts, ring, orient);
      if (earIdx >= 0) {
        final int m = ring.length;
        tris
          ..add(ring[(earIdx - 1 + m) % m])
          ..add(ring[earIdx])
          ..add(ring[(earIdx + 1) % m]);
        ring.removeAt(earIdx);
      } else if (!_tryRemoveCollinearVertex(pts, ring)) {
        return null;
      }
    }
    if (ring.length == 3) {
      tris
        ..add(ring[0])
        ..add(ring[1])
        ..add(ring[2]);
    }
    return tris.length >= 3 ? tris : null;
  }

  (int indexOff, int indexCnt) _emitDirectTriangulatedFillMesh(
    List<(double, double)> pts,
    List<int> tris,
  ) {
    if (pts.length < 3 || tris.length < 3) return (0, 0);
    final int baseV = fillVerts.length ~/ 2;
    for (final (double x, double y) in pts) {
      fillVerts
        ..add(x)
        ..add(y);
    }
    final int idxOff = fillIndices.length;
    for (final int idx in tris) {
      fillIndices.add(baseV + idx);
    }
    return (idxOff, fillIndices.length - idxOff);
  }

  (int indexOff, int indexCnt) _emitDirectConvexFillMesh(
    List<(double, double)> pts,
  ) {
    if (pts.length < 3) return (0, 0);
    final int baseV = fillVerts.length ~/ 2;
    final (double cx, double cy) = _polygonCentroid(pts);
    fillVerts
      ..add(cx)
      ..add(cy);
    for (final (double x, double y) in pts) {
      fillVerts
        ..add(x)
        ..add(y);
    }
    final int idxOff = fillIndices.length;
    final int n = pts.length;
    for (int i = 0; i < n; i++) {
      fillIndices
        ..add(baseV)
        ..add(baseV + 1 + i)
        ..add(baseV + 1 + ((i + 1) % n));
    }
    return (idxOff, n * 3);
  }

  _StencilMeshInfo _emitStencilFillMesh(List<_Contour> contours) {
    final _Bounds2D bounds = _Bounds2D();
    final int fanIdxOff = fillIndices.length;

    for (final _Contour c in contours) {
      final List<(double, double)> pts = c.points;
      if (pts.length < 3) continue;
      final int anchorV = fillVerts.length ~/ 2;
      for (final (double x, double y) in pts) {
        bounds.include(x, y);
        fillVerts
          ..add(x)
          ..add(y);
      }
      // Triangle fan from first vertex of contour (exact for any winding!)
      for (int i = 1; i + 1 < pts.length; i++) {
        fillIndices
          ..add(anchorV)
          ..add(anchorV + i)
          ..add(anchorV + i + 1);
      }
    }

    final int fanIdxCnt = fillIndices.length - fanIdxOff;
    if (fanIdxCnt == 0) {
      return const _StencilMeshInfo(
        fanIndexOff: 0,
        fanIndexCnt: 0,
        coverIndexOff: 0,
        coverIndexCnt: 0,
      );
    }

    // Pad cover quad by 1.0 unit for AA / MSAA safety
    final (int coverOff, int coverCnt) = _emitCoverQuad(
      bounds.minX - 1.0,
      bounds.minY - 1.0,
      bounds.maxX + 1.0,
      bounds.maxY + 1.0,
    );
    return _StencilMeshInfo(
      fanIndexOff: fanIdxOff,
      fanIndexCnt: fanIdxCnt,
      coverIndexOff: coverOff,
      coverIndexCnt: coverCnt,
    );
  }

  (int coverOff, int coverCnt) _emitCoverQuad(
    double minX,
    double minY,
    double maxX,
    double maxY,
  ) {
    final int baseV = fillVerts.length ~/ 2;
    fillVerts.addAll(<double>[
      minX,
      minY,
      maxX,
      minY,
      maxX,
      maxY,
      minX,
      maxY,
    ]);
    final int idxOff = fillIndices.length;
    fillIndices.addAll(<int>[
      baseV,
      baseV + 1,
      baseV + 2,
      baseV,
      baseV + 2,
      baseV + 3,
    ]);
    return (idxOff, 6);
  }
}

// -----------------------------------------------------------------------------
// PURE GEOMETRY HELPERS
// -----------------------------------------------------------------------------

(double, double)? _tryStraightCubicEnd(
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

_Contour _roundSingleContour(_Contour c, double radius) {
  const double kRoundMagic = 0.5519;
  const int kCornerSegs = 8;
  final List<(double, double)> pts = c.points;
  final int n = pts.length;
  final List<(double, double)> rPts = <(double, double)>[];
  for (int i = 0; i < n; i++) {
    if (!c.closed && (i == 0 || i == n - 1)) {
      rPts.add(pts[i]);
      continue;
    }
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
    final double c1x = s1x + (cx - s1x) * kRoundMagic;
    final double c1y = s1y + (cy - s1y) * kRoundMagic;
    final double c2x = s2x + (cx - s2x) * kRoundMagic;
    final double c2y = s2y + (cy - s2y) * kRoundMagic;
    for (int k = 0; k <= kCornerSegs; k++) {
      final double t = k / kCornerSegs;
      final double mt = 1.0 - t;
      final double bx = mt * mt * mt * s1x +
          3.0 * mt * mt * t * c1x +
          3.0 * mt * t * t * c2x +
          t * t * t * s2x;
      final double by = mt * mt * mt * s1y +
          3.0 * mt * mt * t * c1y +
          3.0 * mt * t * t * c2y +
          t * t * t * s2y;
      rPts.add((bx, by));
    }
  }
  return _Contour(_dedupPoints(rPts), closed: c.closed);
}

List<(double, double)> _sampleEllipsePoints(
  double cx,
  double cy,
  double rx,
  double ry,
  int segs,
) =>
    List<(double, double)>.generate(
      segs,
      (int i) {
        final double ang = -math.pi * 0.5 + (2.0 * math.pi * i) / segs;
        return (cx + math.cos(ang) * rx, cy + math.sin(ang) * ry);
      },
      growable: false,
    );

(double, double) _polygonCentroid(List<(double, double)> pts) {
  double cx = 0.0, cy = 0.0;
  for (final (double x, double y) in pts) {
    cx += x;
    cy += y;
  }
  return (cx / pts.length, cy / pts.length);
}

List<(double, double)> _buildRoundedRectPoints(
  ({double x, double y, double w, double h, double rx, double ry}) r,
  int segs,
) {
  final List<(double, double)> pts = <(double, double)>[];
  final List<(double cx, double cy, double a0, double a1)> corners =
      <(double, double, double, double)>[
    (r.x + r.w - r.rx, r.y + r.ry, -math.pi * 0.5, 0.0),
    (r.x + r.w - r.rx, r.y + r.h - r.ry, 0.0, math.pi * 0.5),
    (r.x + r.rx, r.y + r.h - r.ry, math.pi * 0.5, math.pi),
    (r.x + r.rx, r.y + r.ry, math.pi, math.pi * 1.5),
  ];
  for (final (double cx, double cy, double a0, double a1) in corners) {
    for (int i = 0; i <= segs; i++) {
      final double ang = a0 + (a1 - a0) * (i / segs);
      pts.add((cx + math.cos(ang) * r.rx, cy + math.sin(ang) * r.ry));
    }
  }
  return pts;
}

List<_Contour> _flattenRoundedPolystar(
  ({
    bool isStar,
    int points,
    int count,
    double cx,
    double cy,
    double outerR,
    double innerR,
    double outerRound,
    double innerRound,
    double rot,
  }) spec,
) {
  final List<(double x, double y, double tx, double ty)> verts =
      <(double, double, double, double)>[];
  for (int i = 0; i < spec.count; i++) {
    final bool isInner = spec.isStar && i.isOdd;
    final double r = isInner ? spec.innerR : spec.outerR;
    final double round = isInner ? spec.innerRound : spec.outerRound;
    final double ang =
        spec.rot - math.pi / 2.0 + (2.0 * math.pi * i) / spec.count;
    final double vx = spec.cx + math.cos(ang) * r;
    final double vy = spec.cy + math.sin(ang) * r;
    final double tLen = (math.pi * r / spec.points) * (round / 100.0) * 0.5;
    verts.add((vx, vy, -math.sin(ang) * tLen, math.cos(ang) * tLen));
  }
  final List<(double, double)> pts = <(double, double)>[];
  const int kSub = 10;
  for (int i = 0; i < spec.count; i++) {
    final (double x0, double y0, double tx0, double ty0) = verts[i];
    final (double x1, double y1, double tx1, double ty1) =
        verts[(i + 1) % spec.count];
    final double c1x = x0 + tx0, c1y = y0 + ty0;
    final double c2x = x1 - tx1, c2y = y1 - ty1;
    for (int s = 0; s < kSub; s++) {
      final double t = s / kSub;
      final double mt = 1.0 - t;
      final double mt2 = mt * mt;
      final double t2 = t * t;
      pts.add((
        mt2 * mt * x0 + 3 * mt2 * t * c1x + 3 * mt * t2 * c2x + t2 * t * x1,
        mt2 * mt * y0 + 3 * mt2 * t * c1y + 3 * mt * t2 * c2y + t2 * t * y1,
      ));
    }
  }
  return <_Contour>[_Contour(pts, closed: true)];
}

void _flushFlattenedContour(
  List<_Contour> contours,
  List<(double, double)>? cur, {
  required bool closed,
  required bool dedup,
}) {
  if (cur == null || cur.length < 2) return;
  final List<(double, double)> pts = dedup ? _dedupPoints(cur) : cur;
  if (pts.length >= 2) {
    contours.add(_Contour(pts, closed: closed));
  }
}

void _appendQuadSubdivs(
  List<(double, double)> cur,
  List<double> coords,
  int ci,
  int n,
) {
  final (double cx, double cy) = cur.last;
  final double qx = coords[ci], qy = coords[ci + 1];
  final double x = coords[ci + 2], y = coords[ci + 3];
  for (int k = 1; k <= n; k++) {
    final double t = k / n;
    final double mt = 1.0 - t;
    cur.add((
      mt * mt * cx + 2.0 * mt * t * qx + t * t * x,
      mt * mt * cy + 2.0 * mt * t * qy + t * t * y,
    ));
  }
}

void _appendCubicSubdivs(
  List<(double, double)> cur,
  List<double> coords,
  int ci,
  int n,
) {
  final (double cx, double cy) = cur.last;
  final double c1x = coords[ci], c1y = coords[ci + 1];
  final double c2x = coords[ci + 2], c2y = coords[ci + 3];
  final double x = coords[ci + 4], y = coords[ci + 5];
  for (int k = 1; k <= n; k++) {
    final double t = k / n;
    final double mt = 1.0 - t;
    final double mt2 = mt * mt;
    final double t2 = t * t;
    cur.add((
      mt2 * mt * cx + 3.0 * mt2 * t * c1x + 3.0 * mt * t2 * c2x + t2 * t * x,
      mt2 * mt * cy + 3.0 * mt2 * t * c1y + 3.0 * mt * t2 * c2y + t2 * t * y,
    ));
  }
}

List<(double, double)> _dedupPoints(List<(double, double)> pts) {
  if (pts.length <= 2) return pts;
  final List<(double, double)> out = <(double, double)>[pts.first];
  for (int i = 1; i < pts.length; i++) {
    final (double px, double py) = out.last;
    final (double x, double y) = pts[i];
    if ((x - px).abs() + (y - py).abs() > 1e-4) {
      out.add((x, y));
    }
  }
  if (out.length > 2) {
    final (double fx, double fy) = out.first;
    final (double lx, double ly) = out.last;
    if ((lx - fx).abs() + (ly - fy).abs() <= 1e-4) {
      out.removeLast();
    }
  }
  return out;
}

double _polygonSignedArea(List<(double, double)> p) {
  double a = 0.0;
  for (int i = 0; i < p.length; i++) {
    final (double x0, double y0) = p[i];
    final (double x1, double y1) = p[(i + 1) % p.length];
    a += x0 * y1 - x1 * y0;
  }
  return a * 0.5;
}

bool _pointInPolygon(double px, double py, List<(double, double)> poly) {
  bool inside = false;
  for (int i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    final (double xi, double yi) = poly[i];
    final (double xj, double yj) = poly[j];
    if (((yi > py) != (yj > py)) &&
        (px <
            (xj - xi) * (py - yi) / ((yj - yi) == 0 ? 1e-12 : (yj - yi)) +
                xi)) {
      inside = !inside;
    }
  }
  return inside;
}

int _rightmostVertexIndex(List<(double, double)> p) {
  int best = 0;
  for (int i = 1; i < p.length; i++) {
    if (p[i].$1 > p[best].$1) best = i;
  }
  return best;
}

bool _contoursEdgesIntersect(
  List<(double, double)> ra,
  List<(double, double)> rb,
) {
  for (int i = 0; i < ra.length; i++) {
    final (double x0, double y0) = ra[i];
    final (double x1, double y1) = ra[(i + 1) % ra.length];
    for (int j = 0; j < rb.length; j++) {
      final (double x2, double y2) = rb[j];
      final (double x3, double y3) = rb[(j + 1) % rb.length];
      if (_segmentsIntersect(x0, y0, x1, y1, x2, y2, x3, y3)) {
        return true;
      }
    }
  }
  return false;
}

({List<double> areas, List<_Bounds2D> bboxes})? _validateContoursForEarClip(
  List<_Contour> contours,
) {
  final int count = contours.length;
  int totalVerts = 0;
  final List<double> areas = List<double>.filled(count, 0.0);
  final List<_Bounds2D> bboxes = <_Bounds2D>[];
  for (int i = 0; i < count; i++) {
    final List<(double, double)> p = contours[i].points;
    if (p.length < 3 || _polygonHasSelfIntersection(p)) return null;
    totalVerts += p.length;
    if (totalVerts > 640) return null;
    final double a = _polygonSignedArea(p);
    if (a.abs() < 1e-4) return null;
    areas[i] = a;
    bboxes.add(_Bounds2D()..includePoints(p));
  }

  if (_anyContoursPairIntersect(contours, bboxes)) return null;
  return (areas: areas, bboxes: bboxes);
}

bool _anyContoursPairIntersect(
  List<_Contour> contours,
  List<_Bounds2D> bboxes,
) {
  for (int a = 0; a < contours.length; a++) {
    for (int b = a + 1; b < contours.length; b++) {
      if (!bboxes[a].overlaps(bboxes[b])) continue;
      if (_contoursEdgesIntersect(contours[a].points, contours[b].points)) {
        return true;
      }
    }
  }
  return false;
}

int? _findDirectContainerOuter(
  List<_Contour> contours,
  List<_Bounds2D> bboxes,
  int targetIdx,
) {
  final (double px, double py) = contours[targetIdx].points.first;
  int depth = 0;
  int container = -1;
  for (int j = 0; j < contours.length; j++) {
    if (targetIdx == j || !bboxes[j].contains(px, py)) continue;
    if (_pointInPolygon(px, py, contours[j].points)) {
      depth++;
      container = j;
      if (depth > 1) return null; // Reject nesting >= 2 levels
    }
  }
  return container;
}

Map<int, List<int>>? _partitionContoursByOuter(
  List<_Contour> contours,
  List<_Bounds2D> bboxes,
  List<double> areas,
  PathFillRule fillRule,
) {
  final int count = contours.length;
  final List<int> parentOuter = List<int>.filled(count, -1);
  for (int i = 0; i < count; i++) {
    final int? container = _findDirectContainerOuter(contours, bboxes, i);
    if (container == null) return null;
    parentOuter[i] = container;
  }

  final Map<int, List<int>> holesByOuter = <int, List<int>>{
    for (int i = 0; i < count; i++)
      if (parentOuter[i] < 0) i: <int>[],
  };
  for (int i = 0; i < count; i++) {
    final int p = parentOuter[i];
    if (p < 0) continue;
    final List<int>? holeList = holesByOuter[p];
    if (holeList == null) return null;
    if (fillRule == PathFillRule.nonZero && (areas[i] * areas[p]) > 0.0) {
      // Same winding under nonZero -> overlapping positive island, not a hole.
      return null;
    }
    holeList.add(i);
  }
  return holesByOuter;
}

bool _isDiagonalBlockedByPolygon(
  (double, double) hPt,
  (double, double) oPt,
  List<(double, double)> poly,
  int skipIdx,
) {
  for (int e = 0; e < poly.length; e++) {
    final int eNext = (e + 1) % poly.length;
    if (e == skipIdx || eNext == skipIdx) continue;
    if (_segmentsIntersect(
      hPt.$1,
      hPt.$2,
      oPt.$1,
      oPt.$2,
      poly[e].$1,
      poly[e].$2,
      poly[eNext].$1,
      poly[eNext].$2,
    )) {
      return true;
    }
  }
  return false;
}

List<(double, double)>? _bridgeHolesIntoOuter(
  List<(double, double)> outerPts,
  List<_Contour> contours,
  List<int> holeIndices,
  List<double> areas,
) {
  if (holeIndices.isEmpty) return outerPts;
  final List<List<(double, double)>> holes = <List<(double, double)>>[
    for (final int hi in holeIndices)
      areas[hi] < 0
          ? List<(double, double)>.of(contours[hi].points)
          : contours[hi].points.reversed.toList(),
  ];

  holes.sort(
    (List<(double, double)> a, List<(double, double)> b) =>
        b[_rightmostVertexIndex(b)].$1.compareTo(
              a[_rightmostVertexIndex(a)].$1,
            ),
  );

  List<(double, double)> merged = List<(double, double)>.of(outerPts);
  for (final List<(double, double)> hole in holes) {
    final List<(double, double)>? next = _spliceSingleHole(merged, hole);
    if (next == null) return null;
    merged = next;
  }
  return merged;
}

List<(double, double)>? _spliceSingleHole(
  List<(double, double)> merged,
  List<(double, double)> hole,
) {
  final int hi = _rightmostVertexIndex(hole);
  final (double hx, double hy) = hole[hi];
  int bestOuter = -1;
  double bestDist2 = double.infinity;

  for (int oi = 0; oi < merged.length; oi++) {
    final (double ox, double oy) = merged[oi];
    final double dx = ox - hx;
    final double dy = oy - hy;
    final double d2 = dx * dx + dy * dy;
    if (d2 <= 1e-6 || d2 >= bestDist2) continue;
    if (_isDiagonalBlockedByPolygon((hx, hy), (ox, oy), merged, oi) ||
        _isDiagonalBlockedByPolygon((hx, hy), (ox, oy), hole, hi)) {
      continue;
    }
    final double mx = (hx + ox) * 0.5;
    final double my = (hy + oy) * 0.5;
    if (!_pointInPolygon(mx, my, merged) || _pointInPolygon(mx, my, hole)) {
      continue;
    }
    bestDist2 = d2;
    bestOuter = oi;
  }

  if (bestOuter < 0) return null;
  return <(double, double)>[
    for (int k = 0; k <= bestOuter; k++) merged[k],
    for (int k = 0; k <= hole.length; k++) hole[(hi + k) % hole.length],
    for (int k = bestOuter; k < merged.length; k++) merged[k],
  ];
}

double _triCross(List<(double, double)> pts, int ia, int ib, int ic) {
  final (double ax, double ay) = pts[ia];
  final (double bx, double by) = pts[ib];
  final (double cx, double cy) = pts[ic];
  return (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
}

// cognitive_complexity:ignore Hot polygon ear-clipping inner scan; keep inline to avoid per-vertex call overhead.
int _findNextEarIndex(
  List<(double, double)> pts,
  List<int> ring,
  double orient,
) {
  final int m = ring.length;
  for (int i = 0; i < m; i++) {
    final int prev = ring[(i - 1 + m) % m];
    final int curr = ring[i];
    final int next = ring[(i + 1) % m];
    if (_triCross(pts, prev, curr, next) * orient <= 1e-7) continue;
    final (double px0, double py0) = pts[prev];
    final (double px1, double py1) = pts[curr];
    final (double px2, double py2) = pts[next];
    bool containsOther = false;
    for (int j = 0; j < m; j++) {
      final int cand = ring[j];
      if (cand == prev || cand == curr || cand == next) continue;
      final (double cx, double cy) = pts[cand];
      if (((cx - px0).abs() < 1e-7 && (cy - py0).abs() < 1e-7) ||
          ((cx - px1).abs() < 1e-7 && (cy - py1).abs() < 1e-7) ||
          ((cx - px2).abs() < 1e-7 && (cy - py2).abs() < 1e-7)) {
        continue;
      }
      final double c0 =
          ((px1 - px0) * (cy - py0) - (py1 - py0) * (cx - px0)) * orient;
      final double c1 =
          ((px2 - px1) * (cy - py1) - (py2 - py1) * (cx - px1)) * orient;
      final double c2 =
          ((px0 - px2) * (cy - py2) - (py0 - py2) * (cx - px2)) * orient;
      if (c0 >= -1e-6 && c1 >= -1e-6 && c2 >= -1e-6) {
        containsOther = true;
        break;
      }
    }
    if (!containsOther) return i;
  }
  return -1;
}

bool _tryRemoveCollinearVertex(List<(double, double)> pts, List<int> ring) {
  final int m = ring.length;
  for (int i = 0; i < m; i++) {
    final int prev = ring[(i - 1 + m) % m];
    final int curr = ring[i];
    final int next = ring[(i + 1) % m];
    if (_triCross(pts, prev, curr, next).abs() <= 1e-5) {
      ring.removeAt(i);
      return true;
    }
  }
  return false;
}

bool _polygonHasSelfIntersection(List<(double, double)> pts) {
  final int n = pts.length;
  for (int i = 0; i < n; i++) {
    final (double ax, double ay) = pts[i];
    final (double bx, double by) = pts[(i + 1) % n];
    final double aMinX = math.min(ax, bx), aMaxX = math.max(ax, bx);
    final double aMinY = math.min(ay, by), aMaxY = math.max(ay, by);
    for (int j = i + 2; j < n; j++) {
      if (i == 0 && j == n - 1) continue; // adjacent wrap-around edges
      final (double cx, double cy) = pts[j];
      final (double dx, double dy) = pts[(j + 1) % n];
      if (math.max(cx, dx) < aMinX ||
          math.min(cx, dx) > aMaxX ||
          math.max(cy, dy) < aMinY ||
          math.min(cy, dy) > aMaxY) {
        continue;
      }
      if (_segmentsIntersect(ax, ay, bx, by, cx, cy, dx, dy)) return true;
    }
  }
  return false;
}

bool _segmentsIntersect(
  double ax,
  double ay,
  double bx,
  double by,
  double cx,
  double cy,
  double dx,
  double dy,
) {
  final double d1 = (dx - cx) * (ay - cy) - (dy - cy) * (ax - cx);
  final double d2 = (dx - cx) * (by - cy) - (dy - cy) * (bx - cx);
  final double d3 = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
  final double d4 = (bx - ax) * (dy - ay) - (by - ay) * (dx - ax);
  return ((d1 > 1e-6 && d2 < -1e-6) || (d1 < -1e-6 && d2 > 1e-6)) &&
      ((d3 > 1e-6 && d4 < -1e-6) || (d3 < -1e-6 && d4 > 1e-6));
}
