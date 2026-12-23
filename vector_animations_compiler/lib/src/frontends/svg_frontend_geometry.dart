// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'svg_frontend.dart';

typedef _ShapeLengthMetrics = ({
  double fontSize,
  double rootFontSize,
  double vpW,
  double vpH,
  double vpDiag,
});

typedef _MarkerSegment = ({
  double sx,
  double sy,
  double ex,
  double ey,
  double tx0,
  double ty0,
  double tx1,
  double ty1,
});

typedef _MarkerVertex = ({
  double x,
  double y,
  double angle,
  bool isStart,
  bool isEnd,
});

const Set<String> _dashedStrokeAttrs = <String>{
  'stroke-dasharray',
  'stroke-dashoffset',
};

const List<double> _gaussLegendreNodes = <double>[
  0.0469100770306680,
  0.2307653449471585,
  0.5000000000000000,
  0.7692346550528415,
  0.9530899229693320,
];

const List<double> _gaussLegendreWeights = <double>[
  0.1184634425280945,
  0.2393143352496832,
  0.2844444444444444,
  0.2393143352496832,
  0.1184634425280945,
];

bool _elementUsesDashedStroke(
  XmlElement el,
  _InheritedStyle style,
  _SvgContext ctx,
) {
  if (style.dashArray != null && style.dashArray!.isNotEmpty) return true;
  final bool smilDashed = el.childElements.any(
    (XmlElement c) =>
        c.name.local == 'animate' &&
        _dashedStrokeAttrs.contains(c.getAttribute('attributeName')),
  );
  if (smilDashed) return true;
  for (final _CssAnimationSpec spec in _parseCssAnimations(style)) {
    final List<_CssKeyframeStop>? stops = ctx.cssKeyframes[spec.name];
    if (stops == null) continue;
    final bool cssDashed = stops.any(
      (_CssKeyframeStop s) =>
          s.declarations.containsKey('stroke-dasharray') ||
          s.declarations.containsKey('stroke-dashoffset'),
    );
    if (cssDashed) return true;
  }
  return false;
}

/// Builds an SVG 2 spec-compliant ellipse/circle path starting at 3 o'clock
/// `(cx + rx, cy)` going clockwise so `stroke-dasharray` / `stroke-dashoffset`
/// align identically with browsers.
IrGeometry _svg3OClockEllipsePath(
  double cx,
  double cy,
  double rx,
  double ry,
  PathFillRule fillRule,
) {
  const double k = 0.5522847498307936;
  final double mx = rx * k;
  final double my = ry * k;
  return IrGeometry(
    kind: GeometryKind.staticPath,
    fillRule: fillRule,
    verbs: const <int>[
      PathVerb.moveTo,
      PathVerb.cubicTo,
      PathVerb.cubicTo,
      PathVerb.cubicTo,
      PathVerb.cubicTo,
      PathVerb.close,
    ],
    coordinates: <double>[
      cx + rx, cy, //
      cx + rx, cy + my, cx + mx, cy + ry, cx, cy + ry,
      cx - mx, cy + ry, cx - rx, cy + my, cx - rx, cy,
      cx - rx, cy - my, cx - mx, cy - ry, cx, cy - ry,
      cx + mx, cy - ry, cx + rx, cy - my, cx + rx, cy,
    ],
  );
}

double? _shapeLen(String? raw, _ShapeLengthMetrics m, double percentBase) =>
    _parseCssLength(
      raw,
      fontSize: m.fontSize,
      rootFontSize: m.rootFontSize,
      percentBase: percentBase,
    );

IrGeometry? _parseRectGeometry(
  XmlElement el,
  PathFillRule fillRule,
  _ShapeLengthMetrics m,
) {
  final double x = _shapeLen(el.getAttribute('x'), m, m.vpW) ?? 0.0;
  final double y = _shapeLen(el.getAttribute('y'), m, m.vpH) ?? 0.0;
  final double w = _shapeLen(el.getAttribute('width'), m, m.vpW) ?? 0.0;
  final double h = _shapeLen(el.getAttribute('height'), m, m.vpH) ?? 0.0;
  if (w < 0.0 || h < 0.0) return null;
  if (w <= 0.0 || h <= 0.0) {
    final bool animatesDim = el.childElements.any(
      (XmlElement c) =>
          c.name.local == 'animate' &&
          const <String>{'width', 'height'}
              .contains(c.getAttribute('attributeName')),
    );
    if (!animatesDim) return null;
  }
  final double rawRx = _shapeLen(el.getAttribute('rx'), m, m.vpW) ??
      _shapeLen(el.getAttribute('ry'), m, m.vpH) ??
      0.0;
  final double rawRy = _shapeLen(el.getAttribute('ry'), m, m.vpH) ?? rawRx;
  return IrGeometry(
    kind: GeometryKind.rect,
    fillRule: fillRule,
    params: <double>[
      x,
      y,
      w,
      h,
      rawRx < 0.0 ? 0.0 : rawRx,
      rawRy < 0.0 ? 0.0 : rawRy
    ],
  );
}

IrGeometry? _parsePolyGeometry(XmlElement el, PathFillRule fillRule) {
  final List<double> pts = _parseNumberList(el.getAttribute('points') ?? '');
  if (pts.length < 4) return null;
  final List<int> verbs = <int>[PathVerb.moveTo];
  final List<double> coords = <double>[pts[0], pts[1]];
  for (int i = 2; i + 1 < pts.length; i += 2) {
    verbs.add(PathVerb.lineTo);
    coords.addAll(<double>[pts[i], pts[i + 1]]);
  }
  if (el.name.local == 'polygon') {
    verbs.add(PathVerb.close);
  }
  return IrGeometry(
    kind: GeometryKind.staticPath,
    fillRule: fillRule,
    verbs: verbs,
    coordinates: coords,
  );
}

IrGeometry? _parseShapeGeometry(
  XmlElement el,
  PathFillRule fillRule, {
  bool svg3OClockEllipse = false,
  _InheritedStyle? style,
  _SvgContext? ctx,
}) {
  final double vpW = ctx?.viewportWidth ?? 300.0;
  final double vpH = ctx?.viewportHeight ?? 150.0;
  final _ShapeLengthMetrics m = (
    fontSize: style?.fontSize ?? 16.0,
    rootFontSize: ctx?.rootFontSize ?? 16.0,
    vpW: vpW,
    vpH: vpH,
    vpDiag:
        ctx?.viewportDiag ?? (math.sqrt(vpW * vpW + vpH * vpH) / math.sqrt2),
  );

  switch (el.name.local) {
    case 'path':
      final String? cssD = style?.pathData;
      final String d = switch (cssD?.trim().toLowerCase()) {
        null => el.getAttribute('d') ?? '',
        'none' => '',
        _ => _extractCssPathData(cssD!) ?? el.getAttribute('d') ?? '',
      };
      final (List<int> verbs, List<double> coords) = parseSvgPathData(d);
      final bool hasMorph = el.childElements.any(
        (XmlElement c) =>
            c.name.local == 'animate' && c.getAttribute('attributeName') == 'd',
      );
      return IrGeometry(
        kind: hasMorph ? GeometryKind.morphPath : GeometryKind.staticPath,
        fillRule: fillRule,
        verbs: verbs,
        coordinates: coords,
      );
    case 'rect':
      return _parseRectGeometry(el, fillRule, m);
    case 'circle':
      final double cx = _shapeLen(el.getAttribute('cx'), m, m.vpW) ?? 0.0;
      final double cy = _shapeLen(el.getAttribute('cy'), m, m.vpH) ?? 0.0;
      final double r = _shapeLen(el.getAttribute('r'), m, m.vpDiag) ?? 0.0;
      if (r < 0.0) return null;
      return svg3OClockEllipse
          ? _svg3OClockEllipsePath(cx, cy, r, r, fillRule)
          : IrGeometry(
              kind: GeometryKind.ellipse,
              fillRule: fillRule,
              params: <double>[cx, cy, r, r],
            );
    case 'ellipse':
      final double cx = _shapeLen(el.getAttribute('cx'), m, m.vpW) ?? 0.0;
      final double cy = _shapeLen(el.getAttribute('cy'), m, m.vpH) ?? 0.0;
      final double rx = _shapeLen(el.getAttribute('rx'), m, m.vpW) ?? 0.0;
      final double ry = _shapeLen(el.getAttribute('ry'), m, m.vpH) ?? 0.0;
      if (rx < 0.0 || ry < 0.0) return null;
      return svg3OClockEllipse
          ? _svg3OClockEllipsePath(cx, cy, rx, ry, fillRule)
          : IrGeometry(
              kind: GeometryKind.ellipse,
              fillRule: fillRule,
              params: <double>[cx, cy, rx, ry],
            );
    case 'line':
      return IrGeometry(
        kind: GeometryKind.staticPath,
        fillRule: fillRule,
        verbs: <int>[PathVerb.moveTo, PathVerb.lineTo],
        coordinates: <double>[
          _shapeLen(el.getAttribute('x1'), m, m.vpW) ?? 0.0,
          _shapeLen(el.getAttribute('y1'), m, m.vpH) ?? 0.0,
          _shapeLen(el.getAttribute('x2'), m, m.vpW) ?? 0.0,
          _shapeLen(el.getAttribute('y2'), m, m.vpH) ?? 0.0,
        ],
      );
    case 'polyline' || 'polygon':
      return _parsePolyGeometry(el, fillRule);
    default:
      return null;
  }
}

List<String> _parsePaintOrder(String? raw) {
  final List<String> defaults = <String>['fill', 'stroke', 'markers'];
  if (raw == null ||
      raw.trim().isEmpty ||
      raw.trim().toLowerCase() == 'normal') {
    return defaults;
  }
  final List<String> out = <String>[];
  for (final String tok in raw.trim().toLowerCase().split(RegExp(r'\s+'))) {
    if (defaults.contains(tok) && !out.contains(tok)) {
      out.add(tok);
    }
  }
  for (final String d in defaults) {
    if (!out.contains(d)) out.add(d);
  }
  return out;
}

(double, double) _expandAxisRange(double lo, double hi, double v) =>
    (v < lo ? v : lo, v > hi ? v : hi);

(double, double) _includeQuadAxisRange(
  double lo,
  double hi,
  double p0,
  double p1,
  double p2,
) {
  (lo, hi) = _expandAxisRange(lo, hi, p0);
  (lo, hi) = _expandAxisRange(lo, hi, p2);
  final double denom = p0 - 2.0 * p1 + p2;
  if (denom.abs() > 1e-9) {
    final double t = (p0 - p1) / denom;
    if (t > 0.0 && t < 1.0) {
      final double mt = 1.0 - t;
      (lo, hi) = _expandAxisRange(
        lo,
        hi,
        mt * mt * p0 + 2.0 * mt * t * p1 + t * t * p2,
      );
    }
  }
  return (lo, hi);
}

(double, double) _includeCubicAxisRange(
  double lo,
  double hi,
  double p0,
  double p1,
  double p2,
  double p3,
) {
  (lo, hi) = _expandAxisRange(lo, hi, p0);
  (lo, hi) = _expandAxisRange(lo, hi, p3);
  final double a = -p0 + 3.0 * p1 - 3.0 * p2 + p3;
  final double b = 2.0 * (p0 - 2.0 * p1 + p2);
  final double c = p1 - p0;

  final List<double> roots = <double>[];
  if (a.abs() < 1e-9) {
    if (b.abs() > 1e-9) roots.add(-c / b);
  } else {
    final double disc = b * b - 4.0 * a * c;
    if (disc >= 0.0) {
      final double sq = math.sqrt(disc);
      roots.add((-b + sq) / (2.0 * a));
      roots.add((-b - sq) / (2.0 * a));
    }
  }
  for (final double t in roots) {
    if (t <= 0.0 || t >= 1.0) continue;
    final double mt = 1.0 - t;
    final double val = mt * mt * mt * p0 +
        3.0 * mt * mt * t * p1 +
        3.0 * mt * t * t * p2 +
        t * t * t * p3;
    (lo, hi) = _expandAxisRange(lo, hi, val);
  }
  return (lo, hi);
}

sealed class _SvgPathOp {
  const _SvgPathOp();
}

final class _SvgMoveOp extends _SvgPathOp {
  const _SvgMoveOp(this.x, this.y);
  final double x;
  final double y;
}

final class _SvgLineOp extends _SvgPathOp {
  const _SvgLineOp(this.x0, this.y0, this.x1, this.y1);
  final double x0;
  final double y0;
  final double x1;
  final double y1;
}

final class _SvgQuadOp extends _SvgPathOp {
  const _SvgQuadOp(this.x0, this.y0, this.qx, this.qy, this.x1, this.y1);
  final double x0;
  final double y0;
  final double qx;
  final double qy;
  final double x1;
  final double y1;
}

final class _SvgCubicOp extends _SvgPathOp {
  const _SvgCubicOp(
    this.x0,
    this.y0,
    this.x1,
    this.y1,
    this.x2,
    this.y2,
    this.x3,
    this.y3,
  );
  final double x0;
  final double y0;
  final double x1;
  final double y1;
  final double x2;
  final double y2;
  final double x3;
  final double y3;
}

final class _SvgCloseOp extends _SvgPathOp {
  const _SvgCloseOp(this.x0, this.y0, this.sx, this.sy);
  final double x0;
  final double y0;
  final double sx;
  final double sy;
}

Iterable<_SvgPathOp> _iterSvgPathOps(IrGeometry pathG) sync* {
  final List<double> coords = pathG.coordinates;
  double cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0;
  int ci = 0;
  for (final int v in pathG.verbs) {
    switch (v) {
      case PathVerb.moveTo:
        if (ci + 2 <= coords.length) {
          cx = sx = coords[ci];
          cy = sy = coords[ci + 1];
          yield _SvgMoveOp(cx, cy);
        }
        ci += 2;
      case PathVerb.lineTo:
        if (ci + 2 <= coords.length) {
          final double nx = coords[ci], ny = coords[ci + 1];
          yield _SvgLineOp(cx, cy, nx, ny);
          cx = nx;
          cy = ny;
        }
        ci += 2;
      case PathVerb.quadTo:
        if (ci + 4 <= coords.length) {
          final double nx = coords[ci + 2], ny = coords[ci + 3];
          yield _SvgQuadOp(cx, cy, coords[ci], coords[ci + 1], nx, ny);
          cx = nx;
          cy = ny;
        }
        ci += 4;
      case PathVerb.cubicTo:
        if (ci + 6 <= coords.length) {
          final double nx = coords[ci + 4], ny = coords[ci + 5];
          yield _SvgCubicOp(
            cx,
            cy,
            coords[ci],
            coords[ci + 1],
            coords[ci + 2],
            coords[ci + 3],
            nx,
            ny,
          );
          cx = nx;
          cy = ny;
        }
        ci += 6;
      case PathVerb.close:
        yield _SvgCloseOp(cx, cy, sx, sy);
        cx = sx;
        cy = sy;
    }
  }
}

(double, double, double, double)? _pathGeometryBoundingBox(IrGeometry g) {
  final List<double> coords = g.coordinates;
  if (coords.length < 2) return null;
  double minX = double.infinity, minY = double.infinity;
  double maxX = double.negativeInfinity, maxY = double.negativeInfinity;

  if (g.verbs.isEmpty) {
    for (int i = 0; i + 1 < coords.length; i += 2) {
      (minX, maxX) = _expandAxisRange(minX, maxX, coords[i]);
      (minY, maxY) = _expandAxisRange(minY, maxY, coords[i + 1]);
    }
    return minX.isFinite && maxX.isFinite
        ? (minX, minY, maxX - minX, maxY - minY)
        : null;
  }

  for (final _SvgPathOp op in _iterSvgPathOps(g)) {
    switch (op) {
      case _SvgMoveOp(:final x, :final y):
        (minX, maxX) = _expandAxisRange(minX, maxX, x);
        (minY, maxY) = _expandAxisRange(minY, maxY, y);
      case _SvgLineOp(:final x1, :final y1):
        (minX, maxX) = _expandAxisRange(minX, maxX, x1);
        (minY, maxY) = _expandAxisRange(minY, maxY, y1);
      case _SvgQuadOp(
          :final x0,
          :final y0,
          :final qx,
          :final qy,
          :final x1,
          :final y1
        ):
        (minX, maxX) = _includeQuadAxisRange(minX, maxX, x0, qx, x1);
        (minY, maxY) = _includeQuadAxisRange(minY, maxY, y0, qy, y1);
      case _SvgCubicOp(
          :final x0,
          :final y0,
          :final x1,
          :final y1,
          :final x2,
          :final y2,
          :final x3,
          :final y3
        ):
        (minX, maxX) = _includeCubicAxisRange(minX, maxX, x0, x1, x2, x3);
        (minY, maxY) = _includeCubicAxisRange(minY, maxY, y0, y1, y2, y3);
      case _SvgCloseOp():
        break;
    }
  }
  return minX.isFinite && maxX.isFinite
      ? (minX, minY, maxX - minX, maxY - minY)
      : null;
}

/// Computes a tight axis-aligned bounding box `(minX, minY, width, height)`
/// for [g], evaluating exact quadratic and cubic Bézier extrema rather than
/// loose control-point hulls.
(double, double, double, double)? _geometryBoundingBox(IrGeometry g) =>
    switch (g.kind) {
      GeometryKind.rect when g.params.length >= 4 => (
          g.params[0],
          g.params[1],
          g.params[2],
          g.params[3],
        ),
      GeometryKind.ellipse when g.params.length >= 4 => (
          g.params[0] - g.params[2],
          g.params[1] - g.params[3],
          g.params[2] * 2,
          g.params[3] * 2,
        ),
      GeometryKind.staticPath ||
      GeometryKind.morphPath =>
        _pathGeometryBoundingBox(g),
      _ => null,
    };

double _cubicBezierArcLength(
  double x0,
  double y0,
  double x1,
  double y1,
  double x2,
  double y2,
  double x3,
  double y3,
) {
  double acc = 0.0;
  const int segs = 4;
  for (int s = 0; s < segs; s++) {
    final double u0 = s / segs;
    const double du = 1.0 / segs;
    double segLen = 0.0;
    for (int k = 0; k < 5; k++) {
      final double t = u0 + _gaussLegendreNodes[k] * du;
      final double mt = 1.0 - t;
      final double dx = 3.0 * mt * mt * (x1 - x0) +
          6.0 * mt * t * (x2 - x1) +
          3.0 * t * t * (x3 - x2);
      final double dy = 3.0 * mt * mt * (y1 - y0) +
          6.0 * mt * t * (y2 - y1) +
          3.0 * t * t * (y3 - y2);
      segLen += _gaussLegendreWeights[k] * math.sqrt(dx * dx + dy * dy);
    }
    acc += segLen * du;
  }
  return acc;
}

/// Computes the geometric arc length of [g] for SVG `pathLength` scaling.
double _computeGeometryPathLength(IrGeometry g) {
  if (g.kind == GeometryKind.ellipse && g.params.length >= 4) {
    final double rx = g.params[2].abs();
    final double ry = g.params[3].abs();
    if ((rx - ry).abs() < 1e-6) return 2.0 * math.pi * rx;
  }
  final IrGeometry pathG =
      (g.kind == GeometryKind.staticPath || g.kind == GeometryKind.morphPath)
          ? g
          : bakeParametricToPath(g);

  double total = 0.0;
  for (final _SvgPathOp op in _iterSvgPathOps(pathG)) {
    total += switch (op) {
      _SvgMoveOp() => 0.0,
      _SvgLineOp(:final x0, :final y0, :final x1, :final y1) =>
        math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0)),
      _SvgQuadOp(
        :final x0,
        :final y0,
        :final qx,
        :final qy,
        :final x1,
        :final y1
      ) =>
        _cubicBezierArcLength(
          x0,
          y0,
          x0 + 2.0 / 3.0 * (qx - x0),
          y0 + 2.0 / 3.0 * (qy - y0),
          x1 + 2.0 / 3.0 * (qx - x1),
          y1 + 2.0 / 3.0 * (qy - y1),
          x1,
          y1,
        ),
      _SvgCubicOp(
        :final x0,
        :final y0,
        :final x1,
        :final y1,
        :final x2,
        :final y2,
        :final x3,
        :final y3
      ) =>
        _cubicBezierArcLength(x0, y0, x1, y1, x2, y2, x3, y3),
      _SvgCloseOp(:final x0, :final y0, :final sx, :final sy) =>
        math.sqrt((sx - x0) * (sx - x0) + (sy - y0) * (sy - y0)),
    };
  }
  return total;
}

(double, double) _unitVector(double dx, double dy) {
  final double l = math.sqrt(dx * dx + dy * dy);
  return l > 1e-6 ? (dx / l, dy / l) : (1.0, 0.0);
}

(double, double) _unitVectorWithFallback(
  double dx,
  double dy,
  double fdx,
  double fdy,
) =>
    dx.abs() > 1e-5 || dy.abs() > 1e-5
        ? _unitVector(dx, dy)
        : _unitVector(fdx, fdy);

List<_MarkerSegment> _extractPathMarkerSegments(IrGeometry pathG) {
  final List<_MarkerSegment> segs = <_MarkerSegment>[];
  for (final _SvgPathOp op in _iterSvgPathOps(pathG)) {
    switch (op) {
      case _SvgMoveOp():
        break;
      case _SvgLineOp(:final x0, :final y0, :final x1, :final y1):
        final (double tx, double ty) = _unitVector(x1 - x0, y1 - y0);
        segs.add((
          sx: x0, sy: y0, ex: x1, ey: y1, //
          tx0: tx, ty0: ty, tx1: tx, ty1: ty,
        ));
      case _SvgQuadOp(
          :final x0,
          :final y0,
          :final qx,
          :final qy,
          :final x1,
          :final y1
        ):
        final (double tx0, double ty0) =
            _unitVectorWithFallback(qx - x0, qy - y0, x1 - x0, y1 - y0);
        final (double tx1, double ty1) =
            _unitVectorWithFallback(x1 - qx, y1 - qy, x1 - x0, y1 - y0);
        segs.add((
          sx: x0, sy: y0, ex: x1, ey: y1, //
          tx0: tx0, ty0: ty0, tx1: tx1, ty1: ty1,
        ));
      case _SvgCubicOp(
          :final x0,
          :final y0,
          :final x1,
          :final y1,
          :final x2,
          :final y2,
          :final x3,
          :final y3
        ):
        final (double tx0, double ty0) =
            _unitVectorWithFallback(x1 - x0, y1 - y0, x3 - x0, y3 - y0);
        final (double tx1, double ty1) =
            _unitVectorWithFallback(x3 - x2, y3 - y2, x3 - x0, y3 - y0);
        segs.add((
          sx: x0, sy: y0, ex: x3, ey: y3, //
          tx0: tx0, ty0: ty0, tx1: tx1, ty1: ty1,
        ));
      case _SvgCloseOp(:final x0, :final y0, :final sx, :final sy):
        if ((sx - x0).abs() > 1e-4 || (sy - y0).abs() > 1e-4) {
          final (double tx, double ty) = _unitVector(sx - x0, sy - y0);
          segs.add((
            sx: x0, sy: y0, ex: sx, ey: sy, //
            tx0: tx, ty0: ty, tx1: tx, ty1: ty,
          ));
        }
    }
  }
  return segs;
}

/// Extracts `(x, y, tangentAngle, isStart, isEnd)` vertices from [geom]
/// for `<marker>` placement.
List<_MarkerVertex> _extractMarkerVertices(IrGeometry geom) {
  final IrGeometry pathG = (geom.kind == GeometryKind.staticPath ||
          geom.kind == GeometryKind.morphPath)
      ? geom
      : bakeParametricToPath(geom);
  final List<_MarkerSegment> segs = _extractPathMarkerSegments(pathG);
  if (segs.isEmpty) return const <_MarkerVertex>[];

  final pts = <({
    double x,
    double y,
    double inAx,
    double inAy,
    double outAx,
    double outAy,
  })>[
    (
      x: segs.first.sx,
      y: segs.first.sy,
      inAx: segs.first.tx0,
      inAy: segs.first.ty0,
      outAx: segs.first.tx0,
      outAy: segs.first.ty0,
    ),
    for (int i = 0; i < segs.length; i++)
      (
        x: segs[i].ex,
        y: segs[i].ey,
        inAx: segs[i].tx1,
        inAy: segs[i].ty1,
        outAx: i == segs.length - 1 ? segs[i].tx1 : segs[i + 1].tx0,
        outAy: i == segs.length - 1 ? segs[i].ty1 : segs[i + 1].ty0,
      ),
  ];

  final List<_MarkerVertex> out = <_MarkerVertex>[];
  for (int i = 0; i < pts.length; i++) {
    final p = pts[i];
    double bx = p.inAx + p.outAx;
    double by = p.inAy + p.outAy;
    if (bx * bx + by * by < 1e-8) {
      bx = p.outAx;
      by = p.outAy;
    }
    out.add((
      x: p.x,
      y: p.y,
      angle: math.atan2(by, bx),
      isStart: i == 0,
      isEnd: i == pts.length - 1,
    ));
  }
  return out;
}
