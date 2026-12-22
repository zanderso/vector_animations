// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'flutter_gpu_backend.dart';

// -----------------------------------------------------------------------------
// STROKE RIBBON TESSELLATION, TRIMMING, DASHING & OUTLINES
// -----------------------------------------------------------------------------

extension _GpuEmitterStrokes on _GpuEmitter {
  _StrokeMeshInfo _emitStrokeMesh(
    List<_Contour> contours, {
    required double baseWidth,
    required CodecStrokeCap cap,
    required CodecStrokeJoin join,
    required double miterLimit,
    required bool trimSequential,
  }) {
    final int idxOff = strokeIndices.length;
    final (double minX, double minY, double maxX, double maxY) =
        _tessellateStrokeInto(
      contours: contours,
      halfWidth: baseWidth * 0.5,
      cap: cap,
      join: join,
      miterLimit: miterLimit,
      trimSequential: trimSequential,
      outVerts: strokeVerts,
      outIndices: strokeIndices,
    );
    final int idxCnt = strokeIndices.length - idxOff;
    if (idxCnt == 0) {
      return const _StrokeMeshInfo(
        indexOff: 0,
        indexCnt: 0,
        coverIndexOff: 0,
        coverIndexCnt: 0,
      );
    }
    final double pad = baseWidth * math.max(miterLimit, 1.5) + 2.0;
    final (int coverOff, int coverCnt) =
        _emitCoverQuad(minX - pad, minY - pad, maxX + pad, maxY + pad);
    return _StrokeMeshInfo(
      indexOff: idxOff,
      indexCnt: idxCnt,
      coverIndexOff: coverOff,
      coverIndexCnt: coverCnt,
    );
  }

  (double minX, double minY, double maxX, double maxY) _tessellateStrokeInto({
    required List<_Contour> contours,
    required double halfWidth,
    required CodecStrokeCap cap,
    required CodecStrokeJoin join,
    required double miterLimit,
    required bool trimSequential,
    required List<double> outVerts,
    required List<int> outIndices,
  }) {
    final _Bounds2D bounds = _Bounds2D();
    final ({List<double> lens, double total}) arcLens =
        _computeContourArcLengths(contours);
    final _StrokeTessStyle style = (
      halfWidth: halfWidth,
      cap: cap,
      join: join,
      miterLimit: miterLimit,
      trimSequential: trimSequential,
    );
    final _StrokeTessBuffers bufs = (
      verts: outVerts,
      indices: outIndices,
      bounds: bounds,
    );

    double globalArcStart = 0.0;
    for (int ci = 0; ci < contours.length; ci++) {
      final double cLen = arcLens.lens[ci];
      final _Contour c = contours[ci];
      if (c.points.length >= 2 && cLen > 1e-6) {
        _tessellateStrokeContour(
          c,
          (cLen: cLen, totalAllLen: arcLens.total, globalStart: globalArcStart),
          style,
          bufs,
        );
      }
      globalArcStart += cLen;
    }

    return (bounds.minX, bounds.minY, bounds.maxX, bounds.maxY);
  }
}

typedef _StrokeTessStyle = ({
  double halfWidth,
  CodecStrokeCap cap,
  CodecStrokeJoin join,
  double miterLimit,
  bool trimSequential,
});

typedef _StrokeTessBuffers = ({
  List<double> verts,
  List<int> indices,
  _Bounds2D bounds,
});

typedef _StrokeArcState = ({
  double normArc,
  double rawArc,
  double normDenom,
  double isClosed,
});

typedef _StrokeSeg = ({
  double nx,
  double ny,
  double tx,
  double ty,
  double len,
});

/// Immutable arc-length parameterized polyline shared by trimming, dashing,
/// and closed-contour slicing/resampling.
final class _ArcLengthPolyline {
  _ArcLengthPolyline._(this.ring, this.cum, this.totalLength);

  factory _ArcLengthPolyline.from(
    List<(double, double)> pts, {
    required bool closed,
  }) {
    final List<(double, double)> ring =
        closed ? <(double, double)>[...pts, pts.first] : pts;
    final List<double> cum = <double>[0.0];
    for (int i = 1; i < ring.length; i++) {
      final double dx = ring[i].$1 - ring[i - 1].$1;
      final double dy = ring[i].$2 - ring[i - 1].$2;
      cum.add(cum.last + math.sqrt(dx * dx + dy * dy));
    }
    return _ArcLengthPolyline._(ring, cum, cum.last);
  }

  final List<(double, double)> ring;
  final List<double> cum;
  final double totalLength;

  (double, double) pointAt(double dist) {
    final double d = dist.clamp(0.0, totalLength);
    int lo = 0;
    int hi = cum.length - 1;
    while (lo + 1 < hi) {
      final int mid = (lo + hi) >> 1;
      if (cum[mid] <= d) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final double segLen = cum[lo + 1] - cum[lo];
    final double t =
        segLen > 1e-6 ? ((d - cum[lo]) / segLen).clamp(0.0, 1.0) : 0.0;
    final (double x0, double y0) = ring[lo];
    final (double x1, double y1) = ring[lo + 1];
    return (x0 + (x1 - x0) * t, y0 + (y1 - y0) * t);
  }

  List<(double, double)>? sliceRange(double a, double b) {
    if (b - a <= 1e-3) return null;
    final List<(double, double)> sub = <(double, double)>[pointAt(a)];
    for (int i = 1; i < cum.length - 1; i++) {
      if (cum[i] > a + 1e-4 && cum[i] < b - 1e-4) {
        sub.add(ring[i]);
      }
    }
    sub.add(pointAt(b));
    return sub;
  }
}

/// Deduplicates consecutive near-identical stroke vertices (squared dist <= 1e-8)
/// and seam-closing repeats so normals and round caps stay numerically stable.
List<(double, double)> _dedupStrokePoints(
  List<(double, double)> rawPts, {
  required bool closed,
}) {
  if (rawPts.length < 2) return const <(double, double)>[];
  final List<(double, double)> pts = <(double, double)>[rawPts.first];
  for (int i = 1; i < rawPts.length; i++) {
    final (double px, double py) = pts.last;
    final (double x, double y) = rawPts[i];
    if ((x - px) * (x - px) + (y - py) * (y - py) > 1e-8) {
      pts.add((x, y));
    }
  }
  if (closed && pts.length > 2) {
    final (double fx, double fy) = pts.first;
    final (double lx, double ly) = pts.last;
    if ((lx - fx) * (lx - fx) + (ly - fy) * (ly - fy) <= 1e-8) {
      pts.removeLast();
    }
  }
  return pts;
}

/// Uniformly resamples a closed polygon perimeter to exactly [targetCount]
/// vertices so morph pose slots match vertex counts cleanly (`H-GPU-4`).
List<(double, double)> _resamplePolygon(
  List<(double, double)> poly,
  int targetCount,
) {
  if (poly.isEmpty || targetCount <= 0) return const <(double, double)>[];
  if (poly.length == targetCount) return poly;
  final _ArcLengthPolyline arc = _ArcLengthPolyline.from(poly, closed: true);
  if (arc.totalLength <= 1e-6) {
    return List<(double, double)>.filled(targetCount, poly.first);
  }
  return List<(double, double)>.generate(
    targetCount,
    (int k) => arc.pointAt((k / targetCount) * arc.totalLength),
    growable: false,
  );
}

/// Resamples a closed polygon by uniform index spacing.
List<(double, double)> _resampleClosed(
  List<(double, double)> pts,
  int targetCount,
) {
  if (pts.isEmpty) {
    return List<(double, double)>.filled(targetCount, (0.0, 0.0));
  }
  if (pts.length == targetCount) return pts;
  return List<(double, double)>.generate(targetCount, (int i) {
    final double f = (i / targetCount) * pts.length;
    final int i0 = f.floor() % pts.length;
    final int i1 = (i0 + 1) % pts.length;
    final double u = f - f.floor();
    return (
      pts[i0].$1 + (pts[i1].$1 - pts[i0].$1) * u,
      pts[i0].$2 + (pts[i1].$2 - pts[i0].$2) * u,
    );
  });
}

/// Slices a polyline by normalized trim `[trimStart, trimEnd]` + [trimOffset]
/// into 0..2 visible sub-polylines matching `animation_renderer.dart`.
List<List<(double, double)>> _trimPolyline(
  List<(double, double)> pts,
  bool closed,
  double trimStart,
  double trimEnd,
  double trimOffset,
) {
  if (pts.length < 2) return <List<(double, double)>>[];
  final double tMin = math.min(trimStart, trimEnd).clamp(0.0, 1.0);
  final double tMax = math.max(trimStart, trimEnd).clamp(0.0, 1.0);
  final double span = tMax - tMin;
  if (span <= 1e-4) return <List<(double, double)>>[];
  if (span >= 0.9999) {
    return <List<(double, double)>>[
      closed ? <(double, double)>[...pts, pts.first] : pts,
    ];
  }
  final _ArcLengthPolyline arc = _ArcLengthPolyline.from(pts, closed: closed);
  if (arc.totalLength <= 1e-4) return <List<(double, double)>>[];

  double ns = tMin + trimOffset;
  double ne = tMax + trimOffset;
  final double shift = ns.floorToDouble();
  ns -= shift;
  ne -= shift;

  final List<(double, double)> intervals = ne <= 1.00001
      ? <(double, double)>[(ns, math.min(ne, 1.0))]
      : <(double, double)>[(ns, 1.0), (0.0, ne - 1.0)];
  final List<List<(double, double)>> out = <List<(double, double)>>[];
  for (final (double n0, double n1) in intervals) {
    final List<(double, double)>? sub = arc.sliceRange(
      n0.clamp(0.0, 1.0) * arc.totalLength,
      n1.clamp(0.0, 1.0) * arc.totalLength,
    );
    if (sub != null) out.add(sub);
  }
  return out;
}

/// Slices a polyline by arc-length using [dashArray] and [dashOffset] into
/// visible dash sub-polylines (`H-GPU-4`).
List<List<(double, double)>> _dashPolyline(
  List<(double, double)> pts,
  bool closed,
  List<double> dashArray,
  double dashOffset,
) {
  final List<List<(double, double)>> out = <List<(double, double)>>[];
  if (pts.length < 2 || dashArray.isEmpty) return out;
  final List<double> pattern =
      dashArray.length.isOdd ? <double>[...dashArray, ...dashArray] : dashArray;
  double period = 0.0;
  for (final double v in pattern) {
    period += math.max(0.5, v);
  }
  if (period <= 1e-4) return out;

  final _ArcLengthPolyline arc = _ArcLengthPolyline.from(pts, closed: closed);
  if (arc.totalLength <= 1e-4) return out;

  double offset = dashOffset % period;
  if (offset < 0.0) offset += period;
  double cur = -offset;
  int pi = 0;
  bool draw = true;
  int guard = 0;
  while (cur < arc.totalLength && guard++ < 256) {
    final double next = cur + math.max(0.5, pattern[pi % pattern.length]);
    if (draw && next > 0.0) {
      final List<(double, double)>? sub = arc.sliceRange(
        math.max(0.0, cur),
        math.min(arc.totalLength, next),
      );
      if (sub != null) out.add(sub);
    }
    cur = next;
    draw = !draw;
    pi++;
  }
  return out;
}

/// Extracts an arc-length-parameterized open polyline slice `[startFrac, endFrac]`
/// (with cyclic wrap-around) from closed contour [pts].
List<(double, double)> _sliceTrimmedClosedContour(
  List<(double, double)> pts,
  double startFrac,
  double endFrac,
) {
  if (pts.length < 2) return pts;
  final _ArcLengthPolyline arc = _ArcLengthPolyline.from(pts, closed: true);
  if (arc.totalLength < 1e-6) return pts;
  const int steps = 40;
  return List<(double, double)>.generate(steps + 1, (int i) {
    double f = (startFrac + (endFrac - startFrac) * (i / steps)) % 1.0;
    if (f < 0.0) f += 1.0;
    return arc.pointAt(f * arc.totalLength);
  });
}

/// Expands a round-capped stroke polyline into convex per-segment quads and
/// round disks (uniform CCW winding) so sharp bends never self-intersect or
/// cancel out under `nonZero` stencil-then-cover rendering.
List<List<(double, double)>> _buildConvexRoundStrokePolygons(
  List<(double, double)> rawPts,
  double hw, {
  required bool closed,
}) {
  if (hw <= 1e-4) return const <List<(double, double)>>[];
  final List<(double, double)> pts = _dedupStrokePoints(rawPts, closed: closed);
  final int n = pts.length;
  if (n < 2) return const <List<(double, double)>>[];

  final List<List<(double, double)>> polys = <List<(double, double)>>[];
  final int segCount = closed ? n : n - 1;
  for (int i = 0; i < segCount; i++) {
    final (double x0, double y0) = pts[i];
    final (double x1, double y1) = pts[(i + 1) % n];
    final double dx = x1 - x0;
    final double dy = y1 - y0;
    final double len = math.sqrt(dx * dx + dy * dy);
    if (len <= 1e-5) continue;
    final double nx = (-dy / len) * hw;
    final double ny = (dx / len) * hw;
    polys.add(<(double, double)>[
      (x0 - nx, y0 - ny),
      (x1 - nx, y1 - ny),
      (x1 + nx, y1 + ny),
      (x0 + nx, y0 + ny),
    ]);
  }
  const int diskSegs = 10;
  for (int i = 0; i < n; i++) {
    final (double cx, double cy) = pts[i];
    polys.add(
      List<(double, double)>.generate(
        diskSegs,
        (int k) {
          final double a = (2.0 * math.pi * k) / diskSegs;
          return (cx + math.cos(a) * hw, cy + math.sin(a) * hw);
        },
        growable: false,
      ),
    );
  }
  return polys;
}

/// Builds a clean closed stroke outline ribbon (outer + reversed inner loop)
/// with proper miter clamping for closed or open contours.
List<(double, double)> _buildClosedStrokeOutline(
  List<(double, double)> rawPts,
  double hw, {
  required bool closed,
  CodecStrokeCap cap = CodecStrokeCap.butt,
}) {
  final List<(double, double)> pts = _dedupStrokePoints(rawPts, closed: closed);
  final int n = pts.length;
  if (n < 2) return const <(double, double)>[];

  final List<(double, double)> left = <(double, double)>[];
  final List<(double, double)> right = <(double, double)>[];
  double startNx = 0.0, startNy = 1.0;
  double endNx = 0.0, endNy = 1.0;

  for (int i = 0; i < n; i++) {
    final (double x, double y) = pts[i];
    final (double ox, double oy) =
        _computeStrokeVertexOffsetNormal(pts, i, closed, cap);
    if (i == 0) {
      startNx = ox;
      startNy = oy;
    }
    if (i == n - 1) {
      endNx = ox;
      endNy = oy;
    }
    left.add((x + ox * hw, y + oy * hw));
    right.add((x - ox * hw, y - oy * hw));
  }

  if (closed) {
    left.add(left.first);
    right.add(right.first);
    return <(double, double)>[...left, ...right.reversed];
  }
  if (cap == CodecStrokeCap.round) {
    const int capSegs = 6;
    final (double ex, double ey) = pts.last;
    final double endAng = math.atan2(endNy, endNx);
    final List<(double, double)> endCap = <(double, double)>[
      for (int k = 1; k < capSegs; k++)
        (
          ex + math.cos(endAng - math.pi * (k / capSegs)) * hw,
          ey + math.sin(endAng - math.pi * (k / capSegs)) * hw,
        ),
    ];
    final (double sx, double sy) = pts.first;
    final double startAng = math.atan2(-startNy, -startNx);
    final List<(double, double)> startCap = <(double, double)>[
      for (int k = 1; k < capSegs; k++)
        (
          sx + math.cos(startAng - math.pi * (k / capSegs)) * hw,
          sy + math.sin(startAng - math.pi * (k / capSegs)) * hw,
        ),
    ];
    return <(double, double)>[
      ...left,
      ...endCap,
      ...right.reversed,
      ...startCap
    ];
  }
  if (cap == CodecStrokeCap.square) {
    final double stx = startNy, sty = -startNx;
    final double etx = endNy, ety = -endNx;
    left[0] = (left[0].$1 - stx * hw, left[0].$2 - sty * hw);
    right[0] = (right[0].$1 - stx * hw, right[0].$2 - sty * hw);
    left[left.length - 1] = (left.last.$1 + etx * hw, left.last.$2 + ety * hw);
    right[right.length - 1] =
        (right.last.$1 + etx * hw, right.last.$2 + ety * hw);
  }
  return <(double, double)>[...left, ...right.reversed];
}

(double, double) _computeStrokeVertexOffsetNormal(
  List<(double, double)> pts,
  int i,
  bool closed,
  CodecStrokeCap cap,
) {
  final int n = pts.length;
  final (double x, double y) = pts[i];
  final (double, double)? prev =
      i > 0 ? pts[i - 1] : (closed ? pts[n - 1] : null);
  final (double, double)? next =
      i + 1 < n ? pts[i + 1] : (closed ? pts[0] : null);
  final (double, double)? n0 =
      prev != null ? _unitLeftNormal(x - prev.$1, y - prev.$2) : null;
  final (double, double)? n1 =
      next != null ? _unitLeftNormal(next.$1 - x, next.$2 - y) : null;

  if (n0 != null && n1 != null) {
    final double mx = n0.$1 + n1.$1;
    final double my = n0.$2 + n1.$2;
    final double mLen = math.sqrt(mx * mx + my * my);
    if (mLen <= 1e-4) return n1;
    final double ux = mx / mLen;
    final double uy = my / mLen;
    final double minDenom = cap == CodecStrokeCap.round ? 0.85 : 0.45;
    final double denom = (ux * n0.$1 + uy * n0.$2).clamp(minDenom, 1.0);
    return (ux / denom, uy / denom);
  }
  return n1 ?? n0 ?? (0.0, 1.0);
}

(double, double)? _unitLeftNormal(double dx, double dy) {
  final double len = math.sqrt(dx * dx + dy * dy);
  if (len <= 1e-5) return null;
  return (-dy / len, dx / len);
}

typedef _StrokeOutlineSpec = ({
  double halfWidth,
  CodecStrokeCap cap,
  List<double>? dashArray,
  double dashOffset,
  bool hasTrim,
  double trimStart,
  double trimEnd,
  double trimOffset,
});

/// Shared contour-to-stroke-outlines expansion used by both single-morph and
/// multi-morph stroked paths (`H-GPU-4`), updating [bounds] in place.
void _appendContourStrokeOutlines(
  _Contour c,
  _StrokeOutlineSpec spec,
  List<List<(double, double)>> outOutlines,
  _Bounds2D bounds,
) {
  final List<(double, double)> pts = c.points;
  if (pts.length < 2 || spec.halfWidth <= 1e-4) return;
  final List<(List<(double, double)> subPts, bool subClosed)> segments =
      spec.hasTrim
          ? _trimPolyline(
              pts,
              c.closed,
              spec.trimStart,
              spec.trimEnd,
              spec.trimOffset,
            ).map((List<(double, double)> sp) => (sp, false)).toList()
          : <(List<(double, double)>, bool)>[(pts, c.closed)];
  final bool hasDash = spec.dashArray != null && spec.dashArray!.isNotEmpty;

  for (final (List<(double, double)> segPts, bool segClosed) in segments) {
    if (segPts.length < 2) continue;
    for (final List<(double, double)> poly
        in _expandStrokeSegmentPolys(segPts, segClosed, spec, hasDash)) {
      if (poly.length < 3) continue;
      bounds.includePoints(poly);
      outOutlines.add(poly);
    }
  }
}

List<List<(double, double)>> _expandStrokeSegmentPolys(
  List<(double, double)> segPts,
  bool segClosed,
  _StrokeOutlineSpec spec,
  bool hasDash,
) {
  if (hasDash) return _buildDashedSegmentOutlines(segPts, segClosed, spec);
  if (spec.cap == CodecStrokeCap.round) {
    return _buildConvexRoundStrokePolygons(
      segPts,
      spec.halfWidth,
      closed: segClosed,
    );
  }
  return <List<(double, double)>>[
    _buildClosedStrokeOutline(
      segPts,
      spec.halfWidth,
      closed: segClosed,
      cap: spec.cap,
    ),
  ];
}

List<List<(double, double)>> _buildDashedSegmentOutlines(
  List<(double, double)> segPts,
  bool segClosed,
  _StrokeOutlineSpec spec,
) {
  final List<List<(double, double)>> dashes =
      _dashPolyline(segPts, segClosed, spec.dashArray!, spec.dashOffset);
  return <List<(double, double)>>[
    for (final List<(double, double)> dPts in dashes)
      if (dPts.length >= 2)
        _buildClosedStrokeOutline(
          dPts,
          spec.halfWidth,
          closed: false,
          cap: spec.cap,
        ),
  ];
}

// -----------------------------------------------------------------------------
// PURE STROKE RIBBON TESSELLATION HELPERS
// -----------------------------------------------------------------------------

({List<double> lens, double total}) _computeContourArcLengths(
  List<_Contour> contours,
) {
  double total = 0.0;
  final List<double> lens = <double>[];
  for (final _Contour c in contours) {
    double clen = 0.0;
    final List<(double, double)> pts = c.points;
    final int segCount = c.closed ? pts.length : pts.length - 1;
    for (int i = 0; i < segCount; i++) {
      final (double x0, double y0) = pts[i];
      final (double x1, double y1) = pts[(i + 1) % pts.length];
      final double dx = x1 - x0;
      final double dy = y1 - y0;
      clen += math.sqrt(dx * dx + dy * dy);
    }
    lens.add(clen);
    total += clen;
  }
  return (lens: lens, total: total);
}

List<_StrokeSeg> _computeContourSegments(
  List<(double, double)> pts,
  int segCount,
) {
  final List<_StrokeSeg> segs = <_StrokeSeg>[];
  for (int i = 0; i < segCount; i++) {
    final (double x0, double y0) = pts[i];
    final (double x1, double y1) = pts[(i + 1) % pts.length];
    final double dx = x1 - x0;
    final double dy = y1 - y0;
    final double len = math.sqrt(dx * dx + dy * dy);
    if (len > 1e-6) {
      final double tx = dx / len;
      final double ty = dy / len;
      segs.add((nx: -ty, ny: tx, tx: tx, ty: ty, len: len));
    } else {
      segs.add((nx: 0.0, ny: 1.0, tx: 1.0, ty: 0.0, len: 0.0));
    }
  }
  return segs;
}

int _addStrokeVert(
  _StrokeTessBuffers bufs,
  (double, double) base,
  (double, double) offset,
  _StrokeArcState arc,
) {
  final int idx = bufs.verts.length ~/ 8;
  bufs.verts
    ..add(base.$1)
    ..add(base.$2)
    ..add(offset.$1)
    ..add(offset.$2)
    ..add(arc.normArc)
    ..add(arc.rawArc)
    ..add(arc.normDenom)
    ..add(arc.isClosed);
  bufs.bounds.include(base.$1 + offset.$1, base.$2 + offset.$2);
  return idx;
}

void _tessellateStrokeContour(
  _Contour c,
  ({double cLen, double totalAllLen, double globalStart}) arcInfo,
  _StrokeTessStyle style,
  _StrokeTessBuffers bufs,
) {
  final List<(double, double)> pts = c.points;
  final int segCount = c.closed ? pts.length : pts.length - 1;
  final List<_StrokeSeg> segs = _computeContourSegments(pts, segCount);
  final double normDenom = style.trimSequential
      ? math.max(arcInfo.totalAllLen, 1e-6)
      : math.max(arcInfo.cLen, 1e-6);
  final double closedFlag = (!style.trimSequential && c.closed) ? 1.0 : 0.0;
  double localArc = 0.0;
  if (!c.closed && segs.first.len > 1e-6) {
    _tessellateOpenContourCap(
      bufs,
      (pt: pts.first, seg: segs.first, isStart: true),
      (
        normArc: style.trimSequential ? arcInfo.globalStart / normDenom : 0.0,
        rawArc: 0.0,
        normDenom: normDenom,
        isClosed: closedFlag,
      ),
      style,
    );
  }

  for (int i = 0; i < segCount; i++) {
    localArc = _tessellateStrokeSegment(
      bufs,
      c,
      segs,
      (
        i: i,
        localArc: localArc,
        globalStart: arcInfo.globalStart,
        normDenom: normDenom,
        closedFlag: closedFlag,
      ),
      style,
    );
  }

  if (!c.closed && segs.last.len > 1e-6) {
    _tessellateOpenContourCap(
      bufs,
      (pt: pts.last, seg: segs.last, isStart: false),
      (
        normArc: style.trimSequential
            ? (arcInfo.globalStart + localArc) / normDenom
            : 1.0,
        rawArc: localArc,
        normDenom: normDenom,
        isClosed: closedFlag,
      ),
      style,
    );
  }
}

void _tessellateOpenContourCap(
  _StrokeTessBuffers bufs,
  ({(double, double) pt, _StrokeSeg seg, bool isStart}) capEnd,
  _StrokeArcState arc,
  _StrokeTessStyle style,
) {
  if (style.cap == CodecStrokeCap.butt) return;
  final double dir = capEnd.isStart ? -1.0 : 1.0;
  final double nx = capEnd.seg.nx;
  final double ny = capEnd.seg.ny;
  final double tx = capEnd.seg.tx * dir;
  final double ty = capEnd.seg.ty * dir;
  final double hw = style.halfWidth;
  final (double, double) base = capEnd.pt;

  _StrokeArcState projectedArc(double ox, double oy) {
    final double proj = math.max(0.0, ox * tx + oy * ty);
    return (
      normArc: arc.normArc + dir * (proj / arc.normDenom),
      rawArc: arc.rawArc + dir * proj,
      normDenom: arc.normDenom,
      isClosed: arc.isClosed,
    );
  }

  if (style.cap == CodecStrokeCap.square) {
    final (double, double) o0 = (nx * hw, ny * hw);
    final (double, double) o1 = (-nx * hw, -ny * hw);
    final (double, double) o2 = ((-nx + tx) * hw, (-ny + ty) * hw);
    final (double, double) o3 = ((nx + tx) * hw, (ny + ty) * hw);
    final int v0 = _addStrokeVert(bufs, base, o0, projectedArc(o0.$1, o0.$2));
    final int v1 = _addStrokeVert(bufs, base, o1, projectedArc(o1.$1, o1.$2));
    final int v2 = _addStrokeVert(bufs, base, o2, projectedArc(o2.$1, o2.$2));
    final int v3 = _addStrokeVert(bufs, base, o3, projectedArc(o3.$1, o3.$2));
    bufs.indices.addAll(<int>[v0, v1, v2, v0, v2, v3]);
    return;
  }

  const int segs = 12;
  final double startAng = math.atan2(ny, nx);
  final double cross = nx * ty - ny * tx;
  final double sweep = cross >= 0.0 ? math.pi : -math.pi;
  final int v0 = _addStrokeVert(bufs, base, (nx * hw, ny * hw), arc);
  final int vEnd = _addStrokeVert(bufs, base, (-nx * hw, -ny * hw), arc);
  int prev = -1;
  for (int s = 1; s < segs; s++) {
    final double ang = startAng + sweep * (s / segs);
    final double ox = math.cos(ang) * hw;
    final double oy = math.sin(ang) * hw;
    final int cur = _addStrokeVert(bufs, base, (ox, oy), projectedArc(ox, oy));
    if (prev >= 0) bufs.indices.addAll(<int>[v0, prev, cur]);
    prev = cur;
  }
  if (prev >= 0) bufs.indices.addAll(<int>[v0, prev, vEnd]);
}

double _tessellateStrokeSegment(
  _StrokeTessBuffers bufs,
  _Contour c,
  List<_StrokeSeg> segs,
  ({
    int i,
    double localArc,
    double globalStart,
    double normDenom,
    double closedFlag,
  }) st,
  _StrokeTessStyle style,
) {
  final _StrokeSeg seg = segs[st.i];
  if (seg.len <= 1e-6) return st.localArc;
  final List<(double, double)> pts = c.points;
  final (double x0, double y0) = pts[st.i];
  final (double x1, double y1) = pts[(st.i + 1) % pts.length];
  final double raw0 = st.localArc;
  final double raw1 = st.localArc + seg.len;
  final double arcOff = style.trimSequential ? st.globalStart : 0.0;
  final _StrokeArcState arc0 = (
    normArc: (arcOff + raw0) / st.normDenom,
    rawArc: raw0,
    normDenom: st.normDenom,
    isClosed: st.closedFlag,
  );
  final _StrokeArcState arc1 = (
    normArc: (arcOff + raw1) / st.normDenom,
    rawArc: raw1,
    normDenom: st.normDenom,
    isClosed: st.closedFlag,
  );
  final double ox = seg.nx * style.halfWidth;
  final double oy = seg.ny * style.halfWidth;
  final int v0 = _addStrokeVert(bufs, (x0, y0), (ox, oy), arc0);
  final int v1 = _addStrokeVert(bufs, (x0, y0), (-ox, -oy), arc0);
  final int v2 = _addStrokeVert(bufs, (x1, y1), (-ox, -oy), arc1);
  final int v3 = _addStrokeVert(bufs, (x1, y1), (ox, oy), arc1);
  bufs.indices.addAll(<int>[v0, v1, v2, v0, v2, v3]);

  if (st.i + 1 < segs.length || c.closed) {
    final _StrokeSeg nextSeg = segs[(st.i + 1) % segs.length];
    if (nextSeg.len > 1e-6) {
      _tessellateStrokeJoin(
        bufs,
        (
          px: x1,
          py: y1,
          n0x: seg.nx,
          n0y: seg.ny,
          n1x: nextSeg.nx,
          n1y: nextSeg.ny,
        ),
        arc1,
        style,
      );
    }
  }
  return raw1;
}

void _tessellateStrokeJoin(
  _StrokeTessBuffers bufs,
  ({
    double px,
    double py,
    double n0x,
    double n0y,
    double n1x,
    double n1y,
  }) jPt,
  _StrokeArcState arc,
  _StrokeTessStyle style,
) {
  final double cross = jPt.n0x * jPt.n1y - jPt.n0y * jPt.n1x;
  if (cross.abs() < 1e-4 && (jPt.n0x * jPt.n1x + jPt.n0y * jPt.n1y) > 0.0) {
    return;
  }
  final double s = cross > 0.0 ? -1.0 : 1.0;
  final double ax = jPt.n0x * s, ay = jPt.n0y * s;
  final double bx = jPt.n1x * s, by = jPt.n1y * s;
  final (double, double) base = (jPt.px, jPt.py);
  final double hw = style.halfWidth;

  final int vc = _addStrokeVert(bufs, base, (0.0, 0.0), arc);
  final int va = _addStrokeVert(bufs, base, (ax * hw, ay * hw), arc);
  final int vb = _addStrokeVert(bufs, base, (bx * hw, by * hw), arc);

  switch (style.join) {
    case CodecStrokeJoin.bevel:
      bufs.indices.addAll(<int>[vc, va, vb]);
    case CodecStrokeJoin.miter:
      final double mx = ax + bx;
      final double my = ay + by;
      final double mLenSq = mx * mx + my * my;
      final double mLen = mLenSq > 1e-6 ? math.sqrt(mLenSq) : 0.0;
      final double dot = mLen > 0.0 ? (ax * mx + ay * my) / mLen : 0.0;
      if (dot > 1e-4 && (1.0 / dot) <= style.miterLimit) {
        final double scale = hw / (dot * mLen);
        final int vm =
            _addStrokeVert(bufs, base, (mx * scale, my * scale), arc);
        bufs.indices.addAll(<int>[vc, va, vm, vc, vm, vb]);
      } else {
        bufs.indices.addAll(<int>[vc, va, vb]);
      }
    case CodecStrokeJoin.round:
      _tessellateRoundJoinFan(
        bufs,
        base,
        (ax: ax, ay: ay, bx: bx, by: by, hw: hw),
        (vc: vc, va: va, arc: arc),
      );
  }
}

void _tessellateRoundJoinFan(
  _StrokeTessBuffers bufs,
  (double, double) base,
  ({double ax, double ay, double bx, double by, double hw}) geom,
  ({int vc, int va, _StrokeArcState arc}) ctx,
) {
  final double a0 = math.atan2(geom.ay, geom.ax);
  double da = math.atan2(geom.by, geom.bx) - a0;
  if (da > math.pi) da -= 2.0 * math.pi;
  if (da < -math.pi) da += 2.0 * math.pi;
  final int segs = math.max(2, (da.abs() / (math.pi / 6.0)).ceil().clamp(2, 8));
  int prev = ctx.va;
  for (int k = 1; k <= segs; k++) {
    final double ang = a0 + da * (k / segs);
    final int cur = _addStrokeVert(
      bufs,
      base,
      (math.cos(ang) * geom.hw, math.sin(ang) * geom.hw),
      ctx.arc,
    );
    bufs.indices.addAll(<int>[ctx.vc, prev, cur]);
    prev = cur;
  }
}
