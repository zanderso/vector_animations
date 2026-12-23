// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Shared geometry, SVG path parsing, color parsing, parametric shape baking,
/// and 2D affine matrix math utilities used across frontends and optimizer
/// passes.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:csslib/parser.dart' as css_parser;
import 'package:csslib/visitor.dart' as css;
import 'package:image_size_getter/image_size_getter.dart' as isg;
import 'package:path_parsing/path_parsing.dart' as path_parsing;
import 'package:vector_animations_codec/vector_animations_codec.dart';

import 'ir.dart';

/// 2D affine transformation matrix stored as `[a, b, c, d, tx, ty]` mapping
/// `(x, y)` -> `(a*x + c*y + tx, b*x + d*y + ty)`.
final class Affine2D {
  /// Creates a 2D affine matrix.
  const Affine2D(this.a, this.b, this.c, this.d, this.tx, this.ty);

  /// Identity 2D affine matrix.
  static const Affine2D identity = Affine2D(1, 0, 0, 1, 0, 0);

  /// Constructs an [Affine2D] from an [IrTransform].
  factory Affine2D.fromTransform(IrTransform t) {
    if (t.affineMatrix != null && t.affineMatrix!.length == 6) {
      final List<double> m = t.affineMatrix!;
      return Affine2D(m[0], m[1], m[2], m[3], m[4], m[5]);
    }
    Affine2D m = Affine2D.translate(t.posX, t.posY);
    if (t.rotation != 0.0) {
      m = m.multiply(Affine2D.rotate(t.rotation));
    }
    if (t.skew != 0.0) {
      final double angle = t.skewAxis;
      m = m
          .multiply(Affine2D.rotate(angle))
          .multiply(Affine2D(1, 0, math.tan(t.skew), 1, 0, 0))
          .multiply(Affine2D.rotate(-angle));
    }
    if (t.scaleX != 1.0 || t.scaleY != 1.0) {
      m = m.multiply(Affine2D.scale(t.scaleX, t.scaleY));
    }
    if (t.anchorX != 0.0 || t.anchorY != 0.0) {
      m = m.multiply(Affine2D.translate(-t.anchorX, -t.anchorY));
    }
    return m;
  }

  /// Creates a translation matrix.
  factory Affine2D.translate(double x, double y) => Affine2D(1, 0, 0, 1, x, y);

  /// Creates a scale matrix.
  factory Affine2D.scale(double sx, double sy) => Affine2D(sx, 0, 0, sy, 0, 0);

  /// Creates a rotation matrix by [radians].
  factory Affine2D.rotate(double radians) {
    final double cs = math.cos(radians);
    final double sn = math.sin(radians);
    return Affine2D(cs, sn, -sn, cs, 0, 0);
  }

  /// Matrix entry `(0, 0)`.
  final double a;

  /// Matrix entry `(1, 0)`.
  final double b;

  /// Matrix entry `(0, 1)`.
  final double c;

  /// Matrix entry `(1, 1)`.
  final double d;

  /// Translation X.
  final double tx;

  /// Translation Y.
  final double ty;

  /// Whether this matrix is effectively identity.
  bool get isIdentity =>
      (a - 1.0).abs() < 1e-6 &&
      b.abs() < 1e-6 &&
      c.abs() < 1e-6 &&
      (d - 1.0).abs() < 1e-6 &&
      tx.abs() < 1e-6 &&
      ty.abs() < 1e-6;

  /// Returns `this * other`.
  Affine2D multiply(Affine2D other) {
    return Affine2D(
      a * other.a + c * other.b,
      b * other.a + d * other.b,
      a * other.c + c * other.d,
      b * other.c + d * other.d,
      a * other.tx + c * other.ty + tx,
      b * other.tx + d * other.ty + ty,
    );
  }

  /// Returns the inverse matrix, or `null` if singular.
  Affine2D? invert() {
    final double det = a * d - b * c;
    if (det.abs() < 1e-12) return null;
    final double inv = 1.0 / det;
    return Affine2D(
      d * inv,
      -b * inv,
      -c * inv,
      a * inv,
      (c * ty - d * tx) * inv,
      (b * tx - a * ty) * inv,
    );
  }

  /// Transforms point `(x, y)`.
  (double, double) apply(double x, double y) =>
      (a * x + c * y + tx, b * x + d * y + ty);

  /// Transforms all coordinates in-place inside [coords].
  void applyToCoordinates(List<double> coords) {
    for (int i = 0; i + 1 < coords.length; i += 2) {
      final double x = coords[i];
      final double y = coords[i + 1];
      coords[i] = a * x + c * y + tx;
      coords[i + 1] = b * x + d * y + ty;
    }
  }

  /// Converts to a 6-element list `[a, b, c, d, tx, ty]`.
  List<double> toList() => <double>[a, b, c, d, tx, ty];
}

/// `package:path_parsing` [path_parsing.PathProxy] that writes normalized
/// SVG path commands directly into `(verbs, coordinates)` IR buffers.
final class _IrPathProxy implements path_parsing.PathProxy {
  _IrPathProxy(this.verbs, this.coords);

  final List<int> verbs;
  final List<double> coords;

  @override
  void moveTo(double x, double y) {
    verbs.add(PathVerb.moveTo);
    coords.addAll(<double>[x, y]);
  }

  @override
  void lineTo(double x, double y) {
    verbs.add(PathVerb.lineTo);
    coords.addAll(<double>[x, y]);
  }

  @override
  void cubicTo(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) {
    verbs.add(PathVerb.cubicTo);
    coords.addAll(<double>[x1, y1, x2, y2, x3, y3]);
  }

  @override
  void close() {
    verbs.add(PathVerb.close);
  }
}

/// Parses an SVG `d` path data string into `(verbs, coordinates)` using
/// `package:path_parsing` (Blink-derived SVG path normalizer).
///
/// Supports all SVG 1.1/2 path commands (`M/m`, `L/l`, `H/h`, `V/v`, `C/c`,
/// `S/s`, `Q/q`, `T/t`, `A/a`, `Z/z`), normalizing quadratic curves and
/// elliptical arcs into cubic Bézier segments.
(List<int>, List<double>) parseSvgPathData(String d) {
  final List<int> verbs = <int>[];
  final List<double> coords = <double>[];
  if (d.trim().isEmpty) return (verbs, coords);
  try {
    path_parsing.writeSvgPathDataToPath(d, _IrPathProxy(verbs, coords));
  } catch (_) {
    // Preserve any valid prefix emitted before malformed path data.
  }
  return (verbs, coords);
}

const double _kKappa = 0.5522847498307936;

double _paramAt(List<double> params, int index, [double fallback = 0.0]) =>
    index < params.length ? params[index] : fallback;

IrGeometry _ensurePathGeometry(IrGeometry geom) =>
    (geom.kind == GeometryKind.staticPath ||
            geom.kind == GeometryKind.morphPath)
        ? geom
        : bakeParametricToPath(geom);

void _bakeRectPath(List<double> params, List<int> verbs, List<double> coords) {
  final double x = _paramAt(params, 0);
  final double y = _paramAt(params, 1);
  final double w = _paramAt(params, 2);
  final double h = _paramAt(params, 3);
  if (w <= 0.0 || h <= 0.0) return;

  final double rx = _paramAt(params, 4).clamp(0.0, w / 2);
  final double ry = _paramAt(params, 5, rx).clamp(0.0, h / 2);
  if (rx <= 1e-4 && ry <= 1e-4) {
    verbs.addAll(<int>[
      PathVerb.moveTo,
      PathVerb.lineTo,
      PathVerb.lineTo,
      PathVerb.lineTo,
      PathVerb.close,
    ]);
    coords.addAll(<double>[x, y, x + w, y, x + w, y + h, x, y + h]);
    return;
  }

  final double ox = rx * _kKappa;
  final double oy = ry * _kKappa;
  verbs.addAll(<int>[
    PathVerb.moveTo,
    PathVerb.lineTo,
    PathVerb.cubicTo,
    PathVerb.lineTo,
    PathVerb.cubicTo,
    PathVerb.lineTo,
    PathVerb.cubicTo,
    PathVerb.lineTo,
    PathVerb.cubicTo,
    PathVerb.close,
  ]);
  coords.addAll(<double>[
    x + rx,
    y,
    x + w - rx,
    y,
    x + w - rx + ox,
    y,
    x + w,
    y + ry - oy,
    x + w,
    y + ry,
    x + w,
    y + h - ry,
    x + w,
    y + h - ry + oy,
    x + w - rx + ox,
    y + h,
    x + w - rx,
    y + h,
    x + rx,
    y + h,
    x + rx - ox,
    y + h,
    x,
    y + h - ry + oy,
    x,
    y + h - ry,
    x,
    y + ry,
    x,
    y + ry - oy,
    x + rx - ox,
    y,
    x + rx,
    y,
  ]);
}

void _bakeEllipsePath(
  List<double> params,
  List<int> verbs,
  List<double> coords,
) {
  final double cx = _paramAt(params, 0);
  final double cy = _paramAt(params, 1);
  final double rx = _paramAt(params, 2);
  final double ry = _paramAt(params, 3, rx);
  final double ox = rx * _kKappa;
  final double oy = ry * _kKappa;
  verbs.addAll(<int>[
    PathVerb.moveTo,
    PathVerb.cubicTo,
    PathVerb.cubicTo,
    PathVerb.cubicTo,
    PathVerb.cubicTo,
    PathVerb.close,
  ]);
  coords.addAll(<double>[
    cx,
    cy - ry,
    cx + ox,
    cy - ry,
    cx + rx,
    cy - oy,
    cx + rx,
    cy,
    cx + rx,
    cy + oy,
    cx + ox,
    cy + ry,
    cx,
    cy + ry,
    cx - ox,
    cy + ry,
    cx - rx,
    cy + oy,
    cx - rx,
    cy,
    cx - rx,
    cy - oy,
    cx - ox,
    cy - ry,
    cx,
    cy - ry,
  ]);
}

void _bakePolystarPath(
  List<double> params,
  List<int> verbs,
  List<double> coords,
) {
  final bool isStar = _paramAt(params, 0) >= 0.5;
  final int points = math.max(3, _paramAt(params, 1, 5.0).round());
  final double cx = _paramAt(params, 2);
  final double cy = _paramAt(params, 3);
  final double outerR = _paramAt(params, 4, 50.0);
  final double innerR = _paramAt(params, 5, outerR * 0.5);
  final double outerRound = _paramAt(params, 6);
  final double innerRound = _paramAt(params, 7);
  final double rotation = _paramAt(params, 8);
  final bool hasRound =
      outerRound.abs() > 1e-4 || (isStar && innerRound.abs() > 1e-4);
  final int totalVerts = isStar ? points * 2 : points;
  final double step = (2 * math.pi) / totalVerts;
  final (double oddR, double oddRound) =
      isStar ? (innerR, innerRound) : (outerR, outerRound);

  if (!hasRound) {
    final int startVerbIdx = verbs.length;
    for (int i = 0; i < totalVerts; i++) {
      final double angle = rotation - math.pi / 2 + i * step;
      final double r = i.isOdd ? oddR : outerR;
      verbs.add(PathVerb.lineTo);
      coords
          .addAll(<double>[cx + math.cos(angle) * r, cy + math.sin(angle) * r]);
    }
    verbs[startVerbIdx] = PathVerb.moveTo;
    verbs.add(PathVerb.close);
    return;
  }

  final List<(double x, double y, double tx, double ty)> verts =
      <(double, double, double, double)>[];
  for (int i = 0; i < totalVerts; i++) {
    final double angle = rotation - math.pi / 2 + i * step;
    final (double r, double round) =
        i.isOdd ? (oddR, oddRound) : (outerR, outerRound);
    final double tLen = (math.pi * r / points) * (round / 100.0) * 0.5;
    verts.add((
      cx + math.cos(angle) * r,
      cy + math.sin(angle) * r,
      -math.sin(angle) * tLen,
      math.cos(angle) * tLen,
    ));
  }
  verbs.add(PathVerb.moveTo);
  coords.addAll(<double>[verts.first.$1, verts.first.$2]);
  for (int i = 0; i < totalVerts; i++) {
    final (double x0, double y0, double tx0, double ty0) = verts[i];
    final (double x1, double y1, double tx1, double ty1) =
        verts[(i + 1) % totalVerts];
    verbs.add(PathVerb.cubicTo);
    coords.addAll(<double>[
      x0 + tx0,
      y0 + ty0,
      x1 - tx1,
      y1 - ty1,
      x1,
      y1,
    ]);
  }
  verbs.add(PathVerb.close);
}

/// Converts a parametric [IrGeometry] (`rect`, `ellipse`, or `polystar`) into
/// an explicit `staticPath` representation with cubic/line verbs.
IrGeometry bakeParametricToPath(IrGeometry geom) {
  final List<int> verbs = <int>[];
  final List<double> coords = <double>[];
  switch (geom.kind) {
    case GeometryKind.rect:
      _bakeRectPath(geom.params, verbs, coords);
    case GeometryKind.ellipse:
      _bakeEllipsePath(geom.params, verbs, coords);
    case GeometryKind.polystar:
      _bakePolystarPath(geom.params, verbs, coords);
    case GeometryKind.staticPath:
    case GeometryKind.morphPath:
    case GeometryKind.uvMesh:
      return geom;
  }

  return IrGeometry(
    kind: GeometryKind.staticPath,
    fillRule: geom.fillRule,
    verbs: verbs,
    coordinates: coords,
  );
}

/// Probes an encoded image's format and intrinsic `(width, height)` from its
/// header bytes using `package:image_size_getter` without decoding pixel data.
(CodecImageFormat, int, int) inspectEncodedImage(
  Uint8List bytes, {
  CodecImageFormat fallbackFormat = CodecImageFormat.png,
  int fallbackWidth = 128,
  int fallbackHeight = 128,
}) {
  if (bytes.isEmpty) {
    return (fallbackFormat, fallbackWidth, fallbackHeight);
  }
  try {
    final isg.SizeResult res =
        isg.ImageSizeGetter.getSizeResult(isg.MemoryInput(bytes));
    final CodecImageFormat fmt = switch (res.decoder) {
      isg.JpegDecoder() => CodecImageFormat.jpeg,
      isg.WebpDecoder() => CodecImageFormat.webp,
      _ => CodecImageFormat.png,
    };
    final (int w, int h) = res.size.needRotate
        ? (res.size.height, res.size.width)
        : (res.size.width, res.size.height);
    if (w > 0 && h > 0) return (fmt, w, h);
    return (fmt, fallbackWidth, fallbackHeight);
  } catch (_) {
    // Fall through to format-only check / fallback dimensions.
  }
  try {
    final isg.MemoryInput input = isg.MemoryInput(bytes);
    if (isg.ImageSizeGetter.isPng(input)) {
      return (CodecImageFormat.png, fallbackWidth, fallbackHeight);
    }
    if (isg.ImageSizeGetter.isJpg(input)) {
      return (CodecImageFormat.jpeg, fallbackWidth, fallbackHeight);
    }
    if (isg.ImageSizeGetter.isWebp(input)) {
      return (CodecImageFormat.webp, fallbackWidth, fallbackHeight);
    }
  } catch (_) {
    // Truncated or synthetic header-only bytes: fall back cleanly.
  }
  return (fallbackFormat, fallbackWidth, fallbackHeight);
}

const css_parser.PreprocessorOptions _kCssColorOptions =
    css_parser.PreprocessorOptions(
  useColors: false,
  checked: false,
  warningsAsErrors: false,
  throwOnErrors: false,
  polyfill: false,
  inputFile: 'memory',
);

const Set<String> _kCssColorFunctions = <String>{'rgb', 'rgba', 'hsl', 'hsla'};

typedef _CssColorArg = ({
  double value,
  bool isPercent,
  bool isAngle,
  int? unit
});

int _cssChannelByte(_CssColorArg arg) =>
    (arg.isPercent ? (arg.value / 100.0) * 255.0 : arg.value)
        .round()
        .clamp(0, 255);

({bool matched, int? color}) _lookupNamedCssColor(
  String lower, {
  required bool allowTransparent,
}) {
  if (lower == 'none') return (matched: true, color: null);
  if (lower == 'transparent') {
    return (matched: true, color: allowTransparent ? 0x00000000 : null);
  }
  // Work around csslib 1.0.2 named-color table gaps/typos.
  if (lower == 'rebeccapurple') return (matched: true, color: 0xFF663399);
  if (lower == 'aliceblue') return (matched: true, color: 0xFFF0F8FF);
  final Map<String, Object>? named = css_parser.TokenKind.matchColorName(lower);
  if (named != null) {
    return (
      matched: true,
      color: 0xFF000000 | css_parser.TokenKind.colorValue(named),
    );
  }
  return (matched: false, color: null);
}

final class _CssColorVisitor extends css.Visitor {
  _CssColorVisitor({required this.allowTransparent});

  final bool allowTransparent;
  int? result;
  String? _activeFunc;
  final List<_CssColorArg> _args = <_CssColorArg>[];

  void _recordArg(
    css.LiteralTerm node, {
    bool isPercent = false,
    bool isAngle = false,
    int? unit,
  }) {
    if (_activeFunc == null) return;
    final Object v = node.value;
    final double? d = v is num ? v.toDouble() : double.tryParse(node.text);
    if (d != null) {
      _args.add((value: d, isPercent: isPercent, isAngle: isAngle, unit: unit));
    }
  }

  @override
  void visitHexColorTerm(css.HexColorTerm node) {
    if (_activeFunc != null || result != null) return;
    final String rawHex = node.text.trim();
    final String? normalized = switch (rawHex.length) {
      3 => '${rawHex[0] * 2}${rawHex[1] * 2}${rawHex[2] * 2}FF',
      4 => '${rawHex[0] * 2}${rawHex[1] * 2}${rawHex[2] * 2}${rawHex[3] * 2}',
      6 => '${rawHex}FF',
      8 => rawHex,
      _ => null,
    };
    if (normalized == null) return;
    final int? rgb = int.tryParse(normalized.substring(0, 6), radix: 16);
    final int? a = int.tryParse(normalized.substring(6, 8), radix: 16);
    if (rgb != null && a != null) {
      result = (a << 24) | rgb;
    }
  }

  @override
  void visitFunctionTerm(css.FunctionTerm node) {
    if (result != null) return;
    final String fn = node.text.trim().toLowerCase();
    if (!_kCssColorFunctions.contains(fn)) return;
    _activeFunc = fn;
    _args.clear();
    super.visitFunctionTerm(node);
    _activeFunc = null;
    if (_args.length < 3) return;

    final int a = _args.length >= 4
        ? ((_args[3].isPercent ? _args[3].value / 100.0 : _args[3].value) *
                255.0)
            .round()
            .clamp(0, 255)
        : 255;

    if (fn == 'rgb' || fn == 'rgba') {
      result = (a << 24) |
          (_cssChannelByte(_args[0]) << 16) |
          (_cssChannelByte(_args[1]) << 8) |
          _cssChannelByte(_args[2]);
      return;
    }

    double hDeg = _args[0].value;
    if (_args[0].isAngle) {
      hDeg = switch (_args[0].unit) {
        css_parser.TokenKind.UNIT_ANGLE_RAD => hDeg * 180.0 / math.pi,
        css_parser.TokenKind.UNIT_ANGLE_TURN => hDeg * 360.0,
        css_parser.TokenKind.UNIT_ANGLE_GRAD => hDeg * 0.9,
        _ => hDeg,
      };
    }
    final double h = ((hDeg % 360.0) + 360.0) % 360.0;
    final double s = (_args[1].value / 100.0).clamp(0.0, 1.0);
    final double l = (_args[2].value / 100.0).clamp(0.0, 1.0);
    final double c = (1.0 - (2.0 * l - 1.0).abs()) * s;
    final double x = c * (1.0 - (((h / 60.0) % 2.0) - 1.0).abs());
    final double m = l - c * 0.5;
    final (double rp, double gp, double bp) = switch (h) {
      < 60.0 => (c, x, 0.0),
      < 120.0 => (x, c, 0.0),
      < 180.0 => (0.0, c, x),
      < 240.0 => (0.0, x, c),
      < 300.0 => (x, 0.0, c),
      _ => (c, 0.0, x),
    };
    final int r = ((rp + m) * 255.0).round().clamp(0, 255);
    final int g = ((gp + m) * 255.0).round().clamp(0, 255);
    final int b = ((bp + m) * 255.0).round().clamp(0, 255);
    result = (a << 24) | (r << 16) | (g << 8) | b;
  }

  @override
  void visitNumberTerm(css.NumberTerm node) => _recordArg(node);

  @override
  void visitPercentageTerm(css.PercentageTerm node) =>
      _recordArg(node, isPercent: true);

  @override
  void visitAngleTerm(css.AngleTerm node) =>
      _recordArg(node, isAngle: true, unit: node.unit);

  @override
  void visitLiteralTerm(css.LiteralTerm node) {
    if (_activeFunc != null || result != null) return;
    final (:bool matched, :int? color) = _lookupNamedCssColor(
      node.text.trim().toLowerCase(),
      allowTransparent: allowTransparent,
    );
    if (matched) result = color;
  }
}

/// Parses a CSS/SVG color string (`#RGB`, `#RGBA`, `#RRGGBB`, `#RRGGBBAA`,
/// `rgb()`, `rgba()`, `hsl()`, `hsla()`, or any W3C CSS named color) into an
/// ARGB32 integer using `package:csslib`.
///
/// Returns `null` for `none` or `transparent` (unless [allowTransparent] is
/// true, in which case `transparent` returns `0x00000000`).
int? parseCssColor(String? raw, {bool allowTransparent = true}) {
  final String s = raw?.trim() ?? '';
  if (s.isEmpty) return null;

  // Fast path for standard CSS named colors via csslib's color table
  // (with workarounds for csslib 1.0.2: missing rebeccapurple, typoed aliceblue).
  final (:bool matched, :int? color) = _lookupNamedCssColor(
    s.toLowerCase(),
    allowTransparent: allowTransparent,
  );
  if (matched) return color;

  try {
    final List<css_parser.Message> errors = <css_parser.Message>[];
    final css.StyleSheet sheet = css_parser.parse(
      '* { color: $s; }',
      errors: errors,
      options: _kCssColorOptions,
    );
    final _CssColorVisitor visitor =
        _CssColorVisitor(allowTransparent: allowTransparent);
    for (final css.RuleSet rule in sheet.topLevels.whereType<css.RuleSet>()) {
      for (final css.Declaration d
          in rule.declarationGroup.declarations.whereType<css.Declaration>()) {
        final css.Expression? expr = d.expression;
        if (expr == null) continue;
        expr.visit(visitor);
        if (visitor.result != null) return visitor.result;
      }
    }
  } on Object {
    // Guard against unhandled csslib 1.0.2 parser errors on malformed colors.
    return null;
  }
  return null;
}

double _parseCssAngleRad(String argRaw, double numVal) {
  final String low = argRaw.toLowerCase();
  if (low.contains('grad')) return numVal * math.pi / 200.0;
  if (low.contains('rad')) return numVal;
  if (low.contains('turn')) return numVal * 2.0 * math.pi;
  return numVal * math.pi / 180.0;
}

Affine2D? _svgTransformOp(String fn, String body, List<double> args) {
  switch (fn) {
    case 'translate':
      return Affine2D.translate(args[0], args.length > 1 ? args[1] : 0.0);
    case 'translatex':
      return Affine2D.translate(args[0], 0.0);
    case 'translatey':
      return Affine2D.translate(0.0, args[0]);
    case 'scale':
      return Affine2D.scale(args[0], args.length > 1 ? args[1] : args[0]);
    case 'scalex':
      return Affine2D.scale(args[0], 1.0);
    case 'scaley':
      return Affine2D.scale(1.0, args[0]);
    case 'rotate':
      final double rad = _parseCssAngleRad(body, args[0]);
      if (args.length < 3) return Affine2D.rotate(rad);
      return Affine2D.translate(args[1], args[2])
          .multiply(Affine2D.rotate(rad))
          .multiply(Affine2D.translate(-args[1], -args[2]));
    case 'skewx':
      return Affine2D(
          1, 0, math.tan(_parseCssAngleRad(body, args[0])), 1, 0, 0);
    case 'skewy':
      return Affine2D(
          1, math.tan(_parseCssAngleRad(body, args[0])), 0, 1, 0, 0);
    case 'matrix':
      return args.length >= 6
          ? Affine2D(args[0], args[1], args[2], args[3], args[4], args[5])
          : null;
    default:
      return null;
  }
}

final RegExp _kSvgTransformFnRe = RegExp(r'([a-zA-Z]+)\s*\(([^)]*)\)');
final RegExp _kSvgTransformNumRe =
    RegExp(r'[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?');

/// Parses an SVG or CSS `transform` string into an [Affine2D] matrix.
Affine2D parseSvgTransform(String? raw) {
  final String trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty || trimmed.toLowerCase() == 'none') {
    return Affine2D.identity;
  }
  Affine2D m = Affine2D.identity;
  for (final RegExpMatch match in _kSvgTransformFnRe.allMatches(raw!)) {
    final String fn = match.group(1)!.toLowerCase();
    final String body = match.group(2)!;
    final List<double> args = _kSvgTransformNumRe
        .allMatches(body)
        .map((RegExpMatch n) => double.parse(n.group(0)!))
        .toList();
    if (args.isEmpty) continue;
    final Affine2D? op = _svgTransformOp(fn, body, args);
    if (op != null) m = m.multiply(op);
  }
  return m;
}

double _bisectCubicEasingT(double x, double ax, double bx, double cx) {
  double lo = 0.0;
  double hi = 1.0;
  double t = x;
  for (int i = 0; i < 32; i++) {
    final double xt = ((ax * t + bx) * t + cx) * t - x;
    if (xt.abs() < 1e-6) break;
    if (xt < 0.0) {
      lo = t;
    } else {
      hi = t;
    }
    t = 0.5 * (lo + hi);
    if ((hi - lo) < 1e-7) break;
  }
  return t;
}

/// Evaluates a standard cubic Bézier temporal easing curve `(0,0)-(x1,y1)-(x2,y2)-(1,1)`
/// at normalized time [x].
double sampleCubicEasingCurve(
  double x,
  double x1,
  double y1,
  double x2,
  double y2,
) {
  if (x <= 0.0) return 0.0;
  if (x >= 1.0) return 1.0;
  if ((x1 - y1).abs() < 1e-6 && (x2 - y2).abs() < 1e-6) return x;
  final double cx = 3.0 * x1;
  final double bx = 3.0 * (x2 - x1) - cx;
  final double ax = 1.0 - cx - bx;
  final double cy = 3.0 * y1;
  final double by = 3.0 * (y2 - y1) - cy;
  final double ay = 1.0 - cy - by;

  double t = x;
  bool converged = false;
  for (int i = 0; i < 8; i++) {
    final double xt = ((ax * t + bx) * t + cx) * t - x;
    if (xt.abs() < 1e-6) {
      converged = true;
      break;
    }
    final double dxt = (3.0 * ax * t + 2.0 * bx) * t + cx;
    if (dxt.abs() < 1e-6) break;
    final double nextT = t - xt / dxt;
    if (nextT < 0.0 || nextT > 1.0) break;
    t = nextT;
  }
  if (!converged && (((ax * t + bx) * t + cx) * t - x).abs() >= 1e-6) {
    // Bisection fallback on [0, 1] when Newton-Raphson stalls or exits range.
    t = _bisectCubicEasingT(x, ax, bx, cx);
  }
  return ((ay * t + by) * t + cy) * t;
}

const List<double> _kGl5Nodes = <double>[
  0.0469100770306680,
  0.2307653449471585,
  0.5000000000000000,
  0.7692346550528415,
  0.9530899229693320,
];
const List<double> _kGl5Weights = <double>[
  0.1184634425280945,
  0.2393143352496832,
  0.2844444444444444,
  0.2393143352496832,
  0.1184634425280945,
];

(double, double) _firstNonZeroUnitVec(
  (double, double) v0,
  (double, double) v1,
  (double, double) v2,
) {
  double tx = v0.$1;
  double ty = v0.$2;
  if (tx * tx + ty * ty < 1e-8) {
    tx = v1.$1;
    ty = v1.$2;
  }
  if (tx * tx + ty * ty < 1e-8) {
    tx = v2.$1;
    ty = v2.$2;
  }
  final double len = math.sqrt(tx * tx + ty * ty);
  return len > 1e-8 ? (tx / len, ty / len) : (tx, ty);
}

double _lookupArcLengthU(List<double> cumLen, double totalLen, double frac) {
  final int lutN = cumLen.length - 1;
  final double target = frac.clamp(0.0, 1.0) * totalLen;
  int lo = 0;
  int hi = lutN;
  while (lo + 1 < hi) {
    final int mid = (lo + hi) >> 1;
    if (cumLen[mid] <= target) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  final double l0 = cumLen[lo];
  final double l1 = cumLen[hi];
  final double alpha = (l1 - l0) > 1e-9 ? (target - l0) / (l1 - l0) : 0.0;
  return (lo + alpha) / lutN;
}

void _appendResampledSpatialSegment(
  IrKeyframe a,
  IrKeyframe b,
  List<IrKeyframe> out,
) {
  final _CubicSeg seg = _CubicSeg(
    a.vec2X,
    a.vec2Y,
    a.vec2X + a.spatialOutX,
    a.vec2Y + a.spatialOutY,
    b.vec2X + a.spatialInX,
    b.vec2Y + a.spatialInY,
    b.vec2X,
    b.vec2Y,
  );
  final List<double> cumLen = seg.buildArcLengthLut(64);
  final double acc = cumLen.last;
  if (acc < 1e-5) {
    out.add(
      IrKeyframe(
        frame: a.frame,
        valueType: KeyframeValueType.vec2,
        interpolation: a.interpolation,
        easingX1: a.easingX1,
        easingY1: a.easingY1,
        easingX2: a.easingX2,
        easingY2: a.easingY2,
        vec2X: a.vec2X,
        vec2Y: a.vec2Y,
      ),
    );
    return;
  }

  // Normalized endpoint tangents for bounce-easing extrapolation outside [0, 1].
  final (double t0x, double t0y) = _firstNonZeroUnitVec(
    (seg.c1x - seg.p0x, seg.c1y - seg.p0y),
    (seg.c2x - seg.p0x, seg.c2y - seg.p0y),
    (seg.p3x - seg.p0x, seg.p3y - seg.p0y),
  );
  final (double t1x, double t1y) = _firstNonZeroUnitVec(
    (seg.p3x - seg.c2x, seg.p3y - seg.c2y),
    (seg.p3x - seg.c1x, seg.p3y - seg.c1y),
    (seg.p3x - seg.p0x, seg.p3y - seg.p0y),
  );

  final double span = b.frame - a.frame;
  final int steps = (span.abs() / 1.5).ceil().clamp(16, 48);
  for (int s = 0; s < steps; s++) {
    final double rawT = s / steps;
    final double eased = a.interpolation == InterpolationMode.cubicBezier
        ? sampleCubicEasingCurve(
            rawT,
            a.easingX1,
            a.easingY1,
            a.easingX2,
            a.easingY2,
          )
        : rawT;
    final (double x, double y) = switch (eased) {
      < 0.0 => (seg.p0x + t0x * (eased * acc), seg.p0y + t0y * (eased * acc)),
      > 1.0 => (
          seg.p3x + t1x * ((eased - 1.0) * acc),
          seg.p3y + t1y * ((eased - 1.0) * acc),
        ),
      _ => seg.evalPoint(_lookupArcLengthU(cumLen, acc, eased)),
    };
    out.add(
      IrKeyframe(
        frame: a.frame + span * rawT,
        valueType: KeyframeValueType.vec2,
        interpolation: InterpolationMode.linear,
        vec2X: x,
        vec2Y: y,
      ),
    );
  }
}

/// Resamples curved spatial Bézier motion segments (`hasSpatialTangents == true`)
/// in a `vec2` keyframe list into uniform arc-length linear sub-keyframes using
/// 5-point Gauss-Legendre arc-length integration.
///
/// This matches After Effects / Lottie `PathMetric` constant-speed arc-length
/// parameterization across VANIM, GLSL, and Flutter GPU at zero runtime cost.
List<IrKeyframe> resampleSpatialBezierKeyframes(List<IrKeyframe> kfs) {
  if (kfs.length < 2) return kfs;
  bool anySpatial = false;
  for (int i = 0; i + 1 < kfs.length; i++) {
    if (kfs[i].hasSpatialTangents &&
        kfs[i].interpolation != InterpolationMode.hold) {
      anySpatial = true;
      break;
    }
  }
  if (!anySpatial) return kfs;

  final List<IrKeyframe> out = <IrKeyframe>[];
  for (int i = 0; i + 1 < kfs.length; i++) {
    final IrKeyframe a = kfs[i];
    final IrKeyframe b = kfs[i + 1];
    if (!a.hasSpatialTangents ||
        a.interpolation == InterpolationMode.hold ||
        (b.frame - a.frame).abs() < 1e-5) {
      out.add(a);
      continue;
    }
    _appendResampledSpatialSegment(a, b, out);
  }
  final IrKeyframe last = kfs.last;
  out.add(
    IrKeyframe(
      frame: last.frame,
      valueType: KeyframeValueType.vec2,
      interpolation: last.interpolation,
      easingX1: last.easingX1,
      easingY1: last.easingY1,
      easingX2: last.easingX2,
      easingY2: last.easingY2,
      vec2X: last.vec2X,
      vec2Y: last.vec2Y,
    ),
  );
  return out;
}

final class _CubicSeg {
  const _CubicSeg(
    this.p0x,
    this.p0y,
    this.c1x,
    this.c1y,
    this.c2x,
    this.c2y,
    this.p3x,
    this.p3y,
  );

  factory _CubicSeg.line(double x0, double y0, double x1, double y1) =>
      _CubicSeg(
        x0,
        y0,
        x0 + (x1 - x0) / 3.0,
        y0 + (y1 - y0) / 3.0,
        x0 + 2.0 * (x1 - x0) / 3.0,
        y0 + 2.0 * (y1 - y0) / 3.0,
        x1,
        y1,
      );

  factory _CubicSeg.quad(
    double x0,
    double y0,
    double qx,
    double qy,
    double x1,
    double y1,
  ) =>
      _CubicSeg(
        x0,
        y0,
        x0 + 2.0 / 3.0 * (qx - x0),
        y0 + 2.0 / 3.0 * (qy - y0),
        x1 + 2.0 / 3.0 * (qx - x1),
        y1 + 2.0 / 3.0 * (qy - y1),
        x1,
        y1,
      );

  final double p0x, p0y, c1x, c1y, c2x, c2y, p3x, p3y;

  (double, double) evalPoint(double u) {
    final double mu = 1.0 - u;
    final double mu2 = mu * mu;
    final double u2 = u * u;
    return (
      mu2 * mu * p0x + 3.0 * mu2 * u * c1x + 3.0 * mu * u2 * c2x + u2 * u * p3x,
      mu2 * mu * p0y + 3.0 * mu2 * u * c1y + 3.0 * mu * u2 * c2y + u2 * u * p3y,
    );
  }

  (double, double) evalDerivative(double u) {
    final double mu = 1.0 - u;
    return (
      3.0 * mu * mu * (c1x - p0x) +
          6.0 * mu * u * (c2x - c1x) +
          3.0 * u * u * (p3x - c2x),
      3.0 * mu * mu * (c1y - p0y) +
          6.0 * mu * u * (c2y - c1y) +
          3.0 * u * u * (p3y - c2y),
    );
  }

  (double x, double y, double tx, double ty) evalPointAndTangent(double t) {
    final (double x, double y) = evalPoint(t);
    var (double dx, double dy) = evalDerivative(t);
    double len = math.sqrt(dx * dx + dy * dy);
    if (len < 1e-6) {
      dx = p3x - p0x;
      dy = p3y - p0y;
      len = math.sqrt(dx * dx + dy * dy);
    }
    if (len < 1e-6) return (x, y, 1.0, 0.0);
    return (x, y, dx / len, dy / len);
  }

  List<double> buildArcLengthLut(int lutN) {
    final List<double> cumLen = List<double>.filled(lutN + 1, 0.0);
    double acc = 0.0;
    final double du = 1.0 / lutN;
    for (int j = 0; j < lutN; j++) {
      final double u0 = j * du;
      double segLen = 0.0;
      for (int g = 0; g < 5; g++) {
        final (double dx, double dy) = evalDerivative(u0 + _kGl5Nodes[g] * du);
        segLen += _kGl5Weights[g] * math.sqrt(dx * dx + dy * dy);
      }
      acc += segLen * du;
      cumLen[j + 1] = acc;
    }
    return cumLen;
  }

  double get approxLength {
    double dist(double ax, double ay, double bx, double by) {
      final double dx = bx - ax, dy = by - ay;
      return math.sqrt(dx * dx + dy * dy);
    }

    final double chord = dist(p0x, p0y, p3x, p3y);
    final double poly = dist(p0x, p0y, c1x, c1y) +
        dist(c1x, c1y, c2x, c2y) +
        dist(c2x, c2y, p3x, p3y);
    return 0.5 * (chord + poly);
  }

  (_CubicSeg, _CubicSeg) splitMid() {
    final double m01x = 0.5 * (p0x + c1x), m01y = 0.5 * (p0y + c1y);
    final double m12x = 0.5 * (c1x + c2x), m12y = 0.5 * (c1y + c2y);
    final double m23x = 0.5 * (c2x + p3x), m23y = 0.5 * (c2y + p3y);
    final double m012x = 0.5 * (m01x + m12x), m012y = 0.5 * (m01y + m12y);
    final double m123x = 0.5 * (m12x + m23x), m123y = 0.5 * (m12y + m23y);
    final double midx = 0.5 * (m012x + m123x), midy = 0.5 * (m012y + m123y);
    return (
      _CubicSeg(p0x, p0y, m01x, m01y, m012x, m012y, midx, midy),
      _CubicSeg(midx, midy, m123x, m123y, m23x, m23y, p3x, p3y),
    );
  }
}

typedef _CubicSubpath = ({
  List<_CubicSeg> segs,
  double sx,
  double sy,
  bool closed,
});

typedef _Seg2D = (double ax, double ay, double bx, double by);

void _appendPolylinePath(
  List<int> verbs,
  List<double> coords,
  List<(double, double)> pts, {
  bool close = true,
}) {
  if (pts.length < (close ? 3 : 2)) return;
  verbs.add(PathVerb.moveTo);
  coords.addAll(<double>[pts.first.$1, pts.first.$2]);
  for (int i = 1; i < pts.length; i++) {
    verbs.add(PathVerb.lineTo);
    coords.addAll(<double>[pts[i].$1, pts[i].$2]);
  }
  if (close) verbs.add(PathVerb.close);
}

bool _shapesHaveIdenticalTopology(
  List<(List<int> verbs, List<double> coords)> shapes,
) {
  final List<int> firstVerbs = shapes.first.$1;
  final int firstLen = shapes.first.$2.length;
  for (int i = 1; i < shapes.length; i++) {
    final (List<int> v, List<double> c) = shapes[i];
    if (c.length != firstLen || v.length != firstVerbs.length) return false;
    for (int j = 0; j < v.length; j++) {
      if (v[j] != firstVerbs[j]) return false;
    }
  }
  return true;
}

int _verbCoordStride(int verb) => switch (verb) {
      PathVerb.moveTo || PathVerb.lineTo => 2,
      PathVerb.quadTo => 4,
      PathVerb.cubicTo => 6,
      _ => 0,
    };

List<_CubicSeg> _flushCubicSubpath(
  List<_CubicSubpath> subpaths,
  List<_CubicSeg> segs,
  ({
    double cx,
    double cy,
    double sx,
    double sy,
    bool hasStart,
    bool closed,
    bool keepEmpty,
  }) st,
) {
  if (st.closed &&
      st.hasStart &&
      ((st.cx - st.sx).abs() > 1e-4 || (st.cy - st.sy).abs() > 1e-4)) {
    segs.add(_CubicSeg.line(st.cx, st.cy, st.sx, st.sy));
  }
  if (segs.isNotEmpty || (st.keepEmpty && st.hasStart)) {
    subpaths.add((segs: segs, sx: st.sx, sy: st.sy, closed: st.closed));
    return <_CubicSeg>[];
  }
  return segs;
}

List<_CubicSubpath> _parseCubicSubpaths(
  List<int> verbs,
  List<double> coords, {
  bool keepEmptySubpaths = false,
  bool skipDegenerateLines = false,
}) {
  final List<_CubicSubpath> subpaths = <_CubicSubpath>[];
  List<_CubicSeg> segs = <_CubicSeg>[];
  double cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0;
  bool hasStart = false;
  int ci = 0;

  for (final int v in verbs) {
    if (v == PathVerb.moveTo) {
      segs = _flushCubicSubpath(
        subpaths,
        segs,
        (
          cx: cx,
          cy: cy,
          sx: sx,
          sy: sy,
          hasStart: hasStart,
          closed: false,
          keepEmpty: keepEmptySubpaths,
        ),
      );
      hasStart = false;
    }
    final int stride = _verbCoordStride(v);
    if (stride > 0 && ci + stride > coords.length) {
      ci += stride;
      continue;
    }
    switch (v) {
      case PathVerb.moveTo:
        cx = sx = coords[ci];
        cy = sy = coords[ci + 1];
        hasStart = true;
      case PathVerb.lineTo:
        final double nx = coords[ci], ny = coords[ci + 1];
        if (!skipDegenerateLines ||
            (nx - cx) * (nx - cx) + (ny - cy) * (ny - cy) >= 1e-8) {
          segs.add(_CubicSeg.line(cx, cy, nx, ny));
        }
        cx = nx;
        cy = ny;
      case PathVerb.quadTo:
        final double nx = coords[ci + 2], ny = coords[ci + 3];
        segs.add(_CubicSeg.quad(cx, cy, coords[ci], coords[ci + 1], nx, ny));
        cx = nx;
        cy = ny;
      case PathVerb.cubicTo:
        segs.add(_CubicSeg(
          cx,
          cy,
          coords[ci],
          coords[ci + 1],
          coords[ci + 2],
          coords[ci + 3],
          coords[ci + 4],
          coords[ci + 5],
        ));
        cx = coords[ci + 4];
        cy = coords[ci + 5];
      case PathVerb.close:
        segs = _flushCubicSubpath(
          subpaths,
          segs,
          (
            cx: cx,
            cy: cy,
            sx: sx,
            sy: sy,
            hasStart: hasStart,
            closed: true,
            keepEmpty: keepEmptySubpaths,
          ),
        );
        cx = sx;
        cy = sy;
        hasStart = false;
    }
    ci += stride;
  }
  _flushCubicSubpath(
    subpaths,
    segs,
    (
      cx: cx,
      cy: cy,
      sx: sx,
      sy: sy,
      hasStart: hasStart,
      closed: false,
      keepEmpty: keepEmptySubpaths,
    ),
  );
  if (keepEmptySubpaths && subpaths.isEmpty) {
    subpaths.add((segs: <_CubicSeg>[], sx: 0.0, sy: 0.0, closed: false));
  }
  return subpaths;
}

void _harmonizeSubpathSegments(_CubicSubpath sub, int targetSegs) {
  final List<_CubicSeg> segs = sub.segs;
  if (segs.isEmpty) {
    final _CubicSeg deg = _CubicSeg(
      sub.sx,
      sub.sy,
      sub.sx,
      sub.sy,
      sub.sx,
      sub.sy,
      sub.sx,
      sub.sy,
    );
    for (int k = 0; k < targetSegs; k++) {
      segs.add(deg);
    }
    return;
  }
  while (segs.length < targetSegs) {
    int bestIdx = 0;
    double bestLen = -1.0;
    for (int j = 0; j < segs.length; j++) {
      final double len = segs[j].approxLength;
      if (len > bestLen) {
        bestLen = len;
        bestIdx = j;
      }
    }
    final (_CubicSeg left, _CubicSeg right) = segs[bestIdx].splitMid();
    segs[bestIdx] = left;
    segs.insert(bestIdx + 1, right);
  }
}

int _closeOpenPosesForSlot(
  List<List<_CubicSubpath>> allShapeSubpaths,
  int sp,
  int maxSegs,
) {
  int updatedMax = maxSegs;
  for (final List<_CubicSubpath> shapeSps in allShapeSubpaths) {
    final _CubicSubpath sub = shapeSps[sp];
    if (sub.closed || sub.segs.isEmpty) continue;
    final double ex = sub.segs.last.p3x, ey = sub.segs.last.p3y;
    final double sx = sub.segs.first.p0x, sy = sub.segs.first.p0y;
    if ((ex - sx).abs() > 1e-4 || (ey - sy).abs() > 1e-4) {
      sub.segs.add(_CubicSeg.line(ex, ey, sx, sy));
      if (sub.segs.length > updatedMax) updatedMax = sub.segs.length;
    }
  }
  return updatedMax;
}

void _harmonizeSubpathSlot(
  List<List<_CubicSubpath>> allShapeSubpaths,
  int sp,
  ({List<int> verbs, List<List<double>> coords}) out,
) {
  bool anyClosed = false;
  int maxSegs = 0;
  for (final List<_CubicSubpath> shapeSps in allShapeSubpaths) {
    final _CubicSubpath sub = shapeSps[sp];
    if (sub.closed) anyClosed = true;
    if (sub.segs.length > maxSegs) maxSegs = sub.segs.length;
  }

  // If any pose closes this subpath, ensure open poses with >=1 segment also
  // include a closing segment.
  if (anyClosed) {
    maxSegs = _closeOpenPosesForSlot(allShapeSubpaths, sp, maxSegs);
  }

  final int targetSegs = math.max(1, maxSegs);
  out.verbs.add(PathVerb.moveTo);
  for (int k = 0; k < targetSegs; k++) {
    out.verbs.add(PathVerb.cubicTo);
  }
  if (anyClosed) out.verbs.add(PathVerb.close);

  for (int i = 0; i < allShapeSubpaths.length; i++) {
    final _CubicSubpath sub = allShapeSubpaths[i][sp];
    _harmonizeSubpathSegments(sub, targetSegs);
    final List<double> c = out.coords[i];
    c.addAll(<double>[sub.segs.first.p0x, sub.segs.first.p0y]);
    for (final _CubicSeg s in sub.segs) {
      c.addAll(<double>[s.c1x, s.c1y, s.c2x, s.c2y, s.p3x, s.p3y]);
    }
  }
}

/// Harmonizes a list of morph path keyframes `(verbs, coords)` so every keyframe
/// shares identical verb sequence and coordinate count by iteratively splitting
/// the longest cubic Bézier segments via De Casteljau subdivision while
/// preserving distinct `moveTo` subpaths.
(List<int>, List<List<double>>) harmonizeMorphPaths(
  List<(List<int> verbs, List<double> coords)> shapes,
) {
  if (shapes.isEmpty) return (<int>[], <List<double>>[]);
  if (_shapesHaveIdenticalTopology(shapes)) {
    return (
      shapes.first.$1,
      shapes.map(((List<int>, List<double>) s) => s.$2).toList(),
    );
  }

  final List<List<_CubicSubpath>> allShapeSubpaths = <List<_CubicSubpath>>[];
  int maxSubpaths = 1;
  for (final (List<int> verbs, List<double> coords) in shapes) {
    final List<_CubicSubpath> subpaths =
        _parseCubicSubpaths(verbs, coords, keepEmptySubpaths: true);
    allShapeSubpaths.add(subpaths);
    if (subpaths.length > maxSubpaths) maxSubpaths = subpaths.length;
  }

  // Pad shapes with fewer subpaths using degenerate zero-length subpaths.
  for (final List<_CubicSubpath> sps in allShapeSubpaths) {
    final _CubicSubpath anchor = sps.last;
    while (sps.length < maxSubpaths) {
      sps.add((
        segs: <_CubicSeg>[],
        sx: anchor.sx,
        sy: anchor.sy,
        closed: anchor.closed,
      ));
    }
  }

  final List<int> unifiedVerbs = <int>[];
  final List<List<double>> unifiedCoords = List<List<double>>.generate(
    allShapeSubpaths.length,
    (_) => <double>[],
  );
  for (int sp = 0; sp < maxSubpaths; sp++) {
    _harmonizeSubpathSlot(
      allShapeSubpaths,
      sp,
      (verbs: unifiedVerbs, coords: unifiedCoords),
    );
  }
  return (unifiedVerbs, unifiedCoords);
}

// =============================================================================
// H-LOT-5: Pure-Dart 2D Polygon Boolean CSG (Static Merge Paths `ty: "mm"`)
// =============================================================================

void _addDistinctPoint(List<(double, double)> cur, double x, double y) {
  if (cur.isEmpty ||
      (cur.last.$1 - x).abs() > 1e-4 ||
      (cur.last.$2 - y).abs() > 1e-4) {
    cur.add((x, y));
  }
}

void _appendFlattenedQuad(
  List<(double, double)> cur,
  (double, double) start,
  List<double> coords,
  ({int ci, double tolerance, int maxSteps}) opts,
) {
  final (double cx, double cy) = start;
  final double qx = coords[opts.ci];
  final double qy = coords[opts.ci + 1];
  final double nx = coords[opts.ci + 2];
  final double ny = coords[opts.ci + 3];
  final double dev =
      (qx - 0.5 * (cx + nx)).abs() + (qy - 0.5 * (cy + ny)).abs();
  final int steps =
      math.sqrt(dev / opts.tolerance).ceil().clamp(2, opts.maxSteps);
  for (int s = 1; s <= steps; s++) {
    final double t = s / steps;
    final double mt = 1.0 - t;
    _addDistinctPoint(
      cur,
      mt * mt * cx + 2 * mt * t * qx + t * t * nx,
      mt * mt * cy + 2 * mt * t * qy + t * t * ny,
    );
  }
}

void _appendFlattenedCubic(
  List<(double, double)> cur,
  (double, double) start,
  List<double> coords,
  ({int ci, double tolerance, int maxSteps, bool allowLinear}) opts,
) {
  final (double cx, double cy) = start;
  final double x1 = coords[opts.ci];
  final double y1 = coords[opts.ci + 1];
  final double x2 = coords[opts.ci + 2];
  final double y2 = coords[opts.ci + 3];
  final double nx = coords[opts.ci + 4];
  final double ny = coords[opts.ci + 5];
  final double d1 =
      (x1 - (cx + (nx - cx) / 3.0)).abs() + (y1 - (cy + (ny - cy) / 3.0)).abs();
  final double d2 = (x2 - (cx + 2.0 * (nx - cx) / 3.0)).abs() +
      (y2 - (cy + 2.0 * (ny - cy) / 3.0)).abs();
  final double dev = math.max(d1, d2);
  final int steps = opts.allowLinear && dev < 1e-4
      ? 1
      : math.sqrt(dev / opts.tolerance).ceil().clamp(2, opts.maxSteps);
  for (int s = 1; s <= steps; s++) {
    final double t = s / steps;
    final double mt = 1.0 - t;
    final double mt2 = mt * mt;
    final double t2 = t * t;
    _addDistinctPoint(
      cur,
      mt2 * mt * cx + 3 * mt2 * t * x1 + 3 * mt * t2 * x2 + t2 * t * nx,
      mt2 * mt * cy + 3 * mt2 * t * y1 + 3 * mt * t2 * y2 + t2 * t * ny,
    );
  }
}

void _flushFlattenedSubpath(
  List<(double, double)> cur,
  bool isClosed,
  List<(List<(double, double)>, bool)> subpaths,
) {
  if (isClosed &&
      cur.length >= 2 &&
      (cur.first.$1 - cur.last.$1).abs() < 1e-4 &&
      (cur.first.$2 - cur.last.$2).abs() < 1e-4) {
    cur.removeLast();
  }
  if (cur.length >= (isClosed ? 3 : 2)) {
    subpaths.add((cur, isClosed));
  }
}

/// Flattens an [IrGeometry] into `(points, isClosed)` subpaths so geometric
/// modifiers (such as Offset Path) preserve open vs closed path semantics.
List<(List<(double, double)>, bool)> _flattenGeometrySubpaths(
  IrGeometry geom, {
  double tolerance = 0.25,
  int maxQuadSteps = 32,
  int maxCubicSteps = 40,
  bool forceClosed = false,
  bool allowLinearCubic = false,
}) {
  final IrGeometry pathG = _ensurePathGeometry(geom);
  final List<double> coords = pathG.coordinates;
  final List<(List<(double, double)>, bool)> subpaths =
      <(List<(double, double)>, bool)>[];
  List<(double, double)> cur = <(double, double)>[];
  double cx = 0.0, cy = 0.0;
  int ci = 0;

  for (final int v in pathG.verbs) {
    if (v == PathVerb.moveTo && cur.isNotEmpty) {
      _flushFlattenedSubpath(cur, forceClosed, subpaths);
      cur = <(double, double)>[];
    }
    final int stride = _verbCoordStride(v);
    if (stride > 0 && ci + stride > coords.length) {
      ci += stride;
      continue;
    }
    switch (v) {
      case PathVerb.moveTo:
      case PathVerb.lineTo:
        cx = coords[ci];
        cy = coords[ci + 1];
        _addDistinctPoint(cur, cx, cy);
      case PathVerb.quadTo:
        _appendFlattenedQuad(
          cur,
          (cx, cy),
          coords,
          (ci: ci, tolerance: tolerance, maxSteps: maxQuadSteps),
        );
        cx = coords[ci + 2];
        cy = coords[ci + 3];
      case PathVerb.cubicTo:
        _appendFlattenedCubic(
          cur,
          (cx, cy),
          coords,
          (
            ci: ci,
            tolerance: tolerance,
            maxSteps: maxCubicSteps,
            allowLinear: allowLinearCubic,
          ),
        );
        cx = coords[ci + 4];
        cy = coords[ci + 5];
      case PathVerb.close:
        _flushFlattenedSubpath(cur, true, subpaths);
        cur = <(double, double)>[];
    }
    ci += stride;
  }
  if (cur.isNotEmpty) _flushFlattenedSubpath(cur, forceClosed, subpaths);
  return subpaths;
}

/// Flattens an [IrGeometry] into closed 2D polygon contours for CSG and
/// geometric shape modifiers.
List<List<(double, double)>> flattenGeometryToPolygons(
  IrGeometry geom, {
  double tolerance = 0.35,
}) =>
    _flattenGeometrySubpaths(
      geom,
      tolerance: tolerance,
      maxQuadSteps: 24,
      maxCubicSteps: 24,
      forceClosed: true,
      allowLinearCubic: true,
    ).map(((List<(double, double)>, bool) s) => s.$1).toList();

double _polygonSignedArea(List<(double, double)> poly) {
  double a = 0.0;
  for (int i = 0; i < poly.length; i++) {
    final (double x0, double y0) = poly[i];
    final (double x1, double y1) = poly[(i + 1) % poly.length];
    a += x0 * y1 - x1 * y0;
  }
  return 0.5 * a;
}

bool _pointInPolygons(
    double px, double py, List<List<(double, double)>> polys) {
  bool inside = false;
  for (final List<(double, double)> poly in polys) {
    final int n = poly.length;
    for (int i = 0, j = n - 1; i < n; j = i++) {
      final (double xi, double yi) = poly[i];
      final (double xj, double yj) = poly[j];
      final bool crosses = ((yi > py) != (yj > py)) &&
          (px < (xj - xi) * (py - yi) / ((yj - yi) + 1e-18) + xi);
      if (crosses) inside = !inside;
    }
  }
  return inside;
}

/// Normalizes winding using nesting depth so outer shells are CW (area > 0 in
/// Y-down screen coordinates) and interior holes are CCW (area < 0).
List<List<(double, double)>> _normalizePolygonOrientations(
  List<List<(double, double)>> polys,
) {
  final List<List<(double, double)>> out = <List<(double, double)>>[];
  for (int i = 0; i < polys.length; i++) {
    final List<(double, double)> p = polys[i];
    if (p.length < 3) continue;
    final (double tx, double ty) = p.first;
    int depth = 0;
    for (int j = 0; j < polys.length; j++) {
      if (i == j) continue;
      if (_pointInPolygons(tx, ty, <List<(double, double)>>[polys[j]])) {
        depth++;
      }
    }
    final double area = _polygonSignedArea(p);
    final bool needsFlip = depth.isEven ? area < 0.0 : area > 0.0;
    out.add(needsFlip ? p.reversed.toList() : List<(double, double)>.of(p));
  }
  return out;
}

List<_Seg2D> _extractPolygonSegments(List<List<(double, double)>> polys) {
  final List<_Seg2D> segs = <_Seg2D>[];
  for (final List<(double, double)> p in polys) {
    for (int i = 0; i < p.length; i++) {
      final (double x0, double y0) = p[i];
      final (double x1, double y1) = p[(i + 1) % p.length];
      if ((x1 - x0).abs() > 1e-5 || (y1 - y0).abs() > 1e-5) {
        segs.add((x0, y0, x1, y1));
      }
    }
  }
  return segs;
}

void _addInteriorSplit(List<double> splits, double t) {
  if (t > 1e-6 && t < 1.0 - 1e-6) splits.add(t);
}

// cognitive_complexity:ignore Tight O(N*M) 2D segment-pair intersection kernel; keep inner loop inline.
(List<List<double>>, List<List<double>>) _computeSegmentSplits(
  List<_Seg2D> aSegs,
  List<_Seg2D> bSegs,
) {
  final List<List<double>> aSplits =
      List<List<double>>.generate(aSegs.length, (_) => <double>[0.0, 1.0]);
  final List<List<double>> bSplits =
      List<List<double>>.generate(bSegs.length, (_) => <double>[0.0, 1.0]);

  for (int i = 0; i < aSegs.length; i++) {
    final (double ax, double ay, double bx, double by) = aSegs[i];
    final double rX = bx - ax, rY = by - ay;
    final double rLenSq = rX * rX + rY * rY;
    if (rLenSq < 1e-12) continue;
    final double rLen = math.sqrt(rLenSq);
    for (int j = 0; j < bSegs.length; j++) {
      final (double cx, double cy, double dx, double dy) = bSegs[j];
      final double sX = dx - cx, sY = dy - cy;
      final double sLenSq = sX * sX + sY * sY;
      if (sLenSq < 1e-12) continue;
      final double denom = rX * sY - rY * sX;
      final double qpx = cx - ax, qpy = cy - ay;
      if (denom.abs() < 1e-10 * rLen * math.sqrt(sLenSq)) {
        // Parallel: check collinearity via perpendicular distance from C to A.
        final double perp = (qpx * rY - qpy * rX).abs() / rLen;
        if (perp < 1e-4) {
          _addInteriorSplit(aSplits[i], (qpx * rX + qpy * rY) / rLenSq);
          _addInteriorSplit(
            aSplits[i],
            ((dx - ax) * rX + (dy - ay) * rY) / rLenSq,
          );
          _addInteriorSplit(
            bSplits[j],
            ((ax - cx) * sX + (ay - cy) * sY) / sLenSq,
          );
          _addInteriorSplit(
            bSplits[j],
            ((bx - cx) * sX + (by - cy) * sY) / sLenSq,
          );
        }
        continue;
      }
      final double t = (qpx * sY - qpy * sX) / denom;
      final double u = (qpx * rY - qpy * rX) / denom;
      if (t >= -1e-6 && t <= 1.0 + 1e-6 && u >= -1e-6 && u <= 1.0 + 1e-6) {
        _addInteriorSplit(aSplits[i], t);
        _addInteriorSplit(bSplits[j], u);
      }
    }
  }
  return (aSplits, bSplits);
}

/// Checks whether [seg] lies collinearly on an edge of [otherSegs].
/// Returns `1` (same direction), `-1` (opposite direction), or `0`.
int _sharedBoundaryDir(_Seg2D seg, List<_Seg2D> otherSegs) {
  final (double sx, double sy, double ex, double ey) = seg;
  final double mx = 0.5 * (sx + ex);
  final double my = 0.5 * (sy + ey);
  final double dx = ex - sx, dy = ey - sy;
  final double segLen = math.sqrt(dx * dx + dy * dy);
  if (segLen < 1e-9) return 0;
  for (final (double ox0, double oy0, double ox1, double oy1) in otherSegs) {
    final double rx = ox1 - ox0, ry = oy1 - oy0;
    final double rLenSq = rx * rx + ry * ry;
    if (rLenSq < 1e-12) continue;
    final double rLen = math.sqrt(rLenSq);
    if ((dx * ry - dy * rx).abs() > 1e-4 * segLen * rLen) continue;
    final double perp = ((mx - ox0) * ry - (my - oy0) * rx).abs() / rLen;
    if (perp > 1e-4) continue;
    final double proj = ((mx - ox0) * rx + (my - oy0) * ry) / rLenSq;
    if (proj >= -1e-4 && proj <= 1.0 + 1e-4) {
      return (dx * rx + dy * ry) >= 0.0 ? 1 : -1;
    }
  }
  return 0;
}

_Seg2D? _selectCsgSubSegment(
  _Seg2D seg,
  int shared,
  ({bool inOther, bool isA, int mmMode}) ctx,
) {
  final (double sx, double sy, double ex, double ey) = seg;
  if (shared != 0) {
    if (!ctx.isA) return null; // Emit shared boundary edges once (from A).
    return switch ((ctx.mmMode, shared > 0)) {
      (2 || 4, true) => seg,
      (3, false) => seg,
      _ => null,
    };
  }
  return switch ((ctx.mmMode, ctx.isA, ctx.inOther)) {
    (2, _, false) => seg,
    (3, true, false) => seg,
    (3, false, true) => (ex, ey, sx, sy),
    (4, _, true) => seg,
    (5, _, false) => seg,
    (5, _, true) => (ex, ey, sx, sy),
    _ => null,
  };
}

void _classifyCsgSegments(
  ({List<_Seg2D> segs, List<List<double>> splits, bool isA, int mmMode}) src,
  ({List<List<(double, double)>> polys, List<_Seg2D> segs}) other,
  List<_Seg2D> kept,
) {
  for (int i = 0; i < src.segs.length; i++) {
    final (double x0, double y0, double x1, double y1) = src.segs[i];
    final List<double> ts = src.splits[i]..sort();
    for (int k = 0; k + 1 < ts.length; k++) {
      final double t0 = ts[k], t1 = ts[k + 1];
      if (t1 - t0 < 1e-6) continue;
      final _Seg2D sub = (
        x0 + (x1 - x0) * t0,
        y0 + (y1 - y0) * t0,
        x0 + (x1 - x0) * t1,
        y0 + (y1 - y0) * t1,
      );
      final int shared = _sharedBoundaryDir(sub, other.segs);
      final bool inOther = shared == 0 &&
          _pointInPolygons(
            0.5 * (sub.$1 + sub.$3),
            0.5 * (sub.$2 + sub.$4),
            other.polys,
          );
      final _Seg2D? picked = _selectCsgSubSegment(
        sub,
        shared,
        (inOther: inOther, isA: src.isA, mmMode: src.mmMode),
      );
      if (picked != null) kept.add(picked);
    }
  }
}

int _quantizedPtKey(double x, double y) =>
    Object.hash((x * 500.0).round(), (y * 500.0).round());

int _findNearestUnusedSegment(
  List<_Seg2D> kept,
  List<bool> used,
  ({Iterable<int> candidates, double ex, double ey, double maxDist}) query,
) {
  int nextIdx = -1;
  double bestDist = query.maxDist;
  for (final int cand in query.candidates) {
    if (used[cand]) continue;
    final (double csx, double csy, _, _) = kept[cand];
    final double d = (csx - query.ex).abs() + (csy - query.ey).abs();
    if (d < bestDist) {
      bestDist = d;
      nextIdx = cand;
    }
  }
  return nextIdx;
}

List<(double, double)> _traceSegmentLoop(
  List<_Seg2D> kept,
  List<bool> used,
  ({Map<int, List<int>> byStart, List<int> allIndices, int startIdx}) ctx,
) {
  final List<(double, double)> loop = <(double, double)>[];
  int curIdx = ctx.startIdx;
  final (double startX, double startY, _, _) = kept[curIdx];
  while (!used[curIdx]) {
    used[curIdx] = true;
    final (double sx, double sy, double ex, double ey) = kept[curIdx];
    loop.add((sx, sy));
    if ((ex - startX).abs() < 0.02 &&
        (ey - startY).abs() < 0.02 &&
        loop.length >= 3) {
      break;
    }
    final List<int>? bucket = ctx.byStart[_quantizedPtKey(ex, ey)];
    int nextIdx = bucket == null
        ? -1
        : _findNearestUnusedSegment(
            kept,
            used,
            (candidates: bucket, ex: ex, ey: ey, maxDist: double.infinity),
          );
    if (nextIdx < 0) {
      // Fallback scan for endpoints straddling a quantization cell boundary.
      nextIdx = _findNearestUnusedSegment(
        kept,
        used,
        (candidates: ctx.allIndices, ex: ex, ey: ey, maxDist: 0.04),
      );
    }
    if (nextIdx < 0) break;
    curIdx = nextIdx;
  }
  return loop;
}

List<List<(double, double)>> _chainSegmentsToPolygons(List<_Seg2D> kept) {
  final Map<int, List<int>> byStart = <int, List<int>>{};
  for (int i = 0; i < kept.length; i++) {
    final (double sx, double sy, _, _) = kept[i];
    byStart.putIfAbsent(_quantizedPtKey(sx, sy), () => <int>[]).add(i);
  }

  final List<bool> used = List<bool>.filled(kept.length, false);
  final List<int> allIndices = List<int>.generate(kept.length, (int i) => i);
  final List<List<(double, double)>> result = <List<(double, double)>>[];

  for (int i = 0; i < kept.length; i++) {
    if (used[i]) continue;
    final List<(double, double)> loop = _traceSegmentLoop(
      kept,
      used,
      (byStart: byStart, allIndices: allIndices, startIdx: i),
    );
    if (loop.length >= 3) result.add(loop);
  }
  return result;
}

List<List<(double, double)>> _combinePolygonPair(
  List<List<(double, double)>> aPolys,
  List<List<(double, double)>> bPolys,
  int mmMode,
) {
  final List<_Seg2D> aSegs = _extractPolygonSegments(aPolys);
  final List<_Seg2D> bSegs = _extractPolygonSegments(bPolys);
  final (List<List<double>> aSplits, List<List<double>> bSplits) =
      _computeSegmentSplits(aSegs, bSegs);
  final List<_Seg2D> kept = <_Seg2D>[];
  _classifyCsgSegments(
    (segs: aSegs, splits: aSplits, isA: true, mmMode: mmMode),
    (polys: bPolys, segs: bSegs),
    kept,
  );
  _classifyCsgSegments(
    (segs: bSegs, splits: bSplits, isA: false, mmMode: mmMode),
    (polys: aPolys, segs: aSegs),
    kept,
  );
  return _chainSegmentsToPolygons(kept);
}

/// Performs pure-Dart 2D polygon boolean CSG across [geometries] for Lottie
/// `ty: "mm"` modes (`2`=union, `3`=subtract, `4`=intersect, `5`=exclude/XOR).
///
/// Returns `null` if [mmMode] is `1` (normal merge) or if inputs are empty.
IrGeometry? booleanMergeGeometries(
  List<IrGeometry> geometries,
  int mmMode, {
  PathFillRule fillRule = PathFillRule.nonZero,
}) {
  if (geometries.length < 2 || mmMode < 2 || mmMode > 5) return null;

  List<List<(double, double)>> acc = _normalizePolygonOrientations(
      flattenGeometryToPolygons(geometries.first));
  for (int i = 1; i < geometries.length; i++) {
    final List<List<(double, double)>> next =
        _normalizePolygonOrientations(flattenGeometryToPolygons(geometries[i]));
    acc = switch ((acc.isEmpty, next.isEmpty)) {
      (true, _) =>
        (mmMode == 2 || mmMode == 5) ? next : <List<(double, double)>>[],
      (_, true) => mmMode == 4 ? <List<(double, double)>>[] : acc,
      (false, false) => _combinePolygonPair(acc, next, mmMode),
    };
  }

  final List<int> verbs = <int>[];
  final List<double> coords = <double>[];
  for (final List<(double, double)> poly in acc) {
    _appendPolylinePath(verbs, coords, poly, close: true);
  }
  return IrGeometry(
    kind: GeometryKind.staticPath,
    fillRule: mmMode == 5 ? PathFillRule.evenOdd : fillRule,
    verbs: verbs,
    coordinates: coords,
  );
}

// =============================================================================
// H-LOT-6: Compile-time Geometric Shape Modifiers (`op`, `zz`, `pb`, `tw`)
// =============================================================================

void _appendMiterOrBevel(
  List<(double, double)> outPts,
  ({double vx, double vy, double n1x, double n1y, double n2x, double n2y}) geom,
  ({double offset, double minBLenSq, double? maxMiter}) opts,
) {
  final double bx = geom.n1x + geom.n2x;
  final double by = geom.n1y + geom.n2y;
  final double bLenSq = bx * bx + by * by;
  final bool withinMiter = opts.maxMiter == null ||
      (bLenSq > opts.minBLenSq && math.sqrt(2.0 / bLenSq) <= opts.maxMiter!);
  if (bLenSq > opts.minBLenSq && withinMiter) {
    final double scale = opts.offset * 2.0 / bLenSq;
    outPts.add((geom.vx + bx * scale, geom.vy + by * scale));
    return;
  }
  outPts
    ..add((geom.vx + geom.n1x * opts.offset, geom.vy + geom.n1y * opts.offset))
    ..add((geom.vx + geom.n2x * opts.offset, geom.vy + geom.n2y * opts.offset));
}

void _appendRoundJoinArc(
  List<(double, double)> outPts,
  ({double vx, double vy, double n1x, double n1y, double n2x, double n2y}) geom,
  double offset,
) {
  final double sign = offset >= 0 ? 1.0 : -1.0;
  final double a1 = math.atan2(geom.n1y * sign, geom.n1x * sign);
  final double a2 = math.atan2(geom.n2y * sign, geom.n2x * sign);
  double da = a2 - a1;
  while (da > math.pi) {
    da -= 2 * math.pi;
  }
  while (da < -math.pi) {
    da += 2 * math.pi;
  }
  final double rad = offset.abs();
  final int steps = (da.abs() / (math.pi / 12)).ceil().clamp(2, 16);
  for (int s = 0; s <= steps; s++) {
    final double ang = a1 + da * (s / steps);
    outPts.add((geom.vx + math.cos(ang) * rad, geom.vy + math.sin(ang) * rad));
  }
}

void _appendOffsetJoin(
  List<(double, double)> outPts, {
  required double vx,
  required double vy,
  required double n1x,
  required double n1y,
  required double n2x,
  required double n2y,
  required double offset,
  required bool isOuterCorner,
  required int lineJoin,
  required double miterLimit,
}) {
  final double dot = (n1x * n2x + n1y * n2y).clamp(-1.0, 1.0);
  if ((1.0 - dot).abs() < 1e-4) {
    outPts.add((vx + n2x * offset, vy + n2y * offset));
    return;
  }

  final ({
    double vx,
    double vy,
    double n1x,
    double n1y,
    double n2x,
    double n2y
  }) geom = (vx: vx, vy: vy, n1x: n1x, n1y: n1y, n2x: n2x, n2y: n2y);

  if (!isOuterCorner) {
    // Concave / inner corner: emit exact miter intersection (clamped to avoid
    // spikes on near-180° folds).
    _appendMiterOrBevel(
      outPts,
      geom,
      (offset: offset, minBLenSq: 1e-4, maxMiter: null),
    );
    return;
  }

  if (lineJoin == 2) {
    _appendRoundJoinArc(outPts, geom, offset);
  } else if (lineJoin == 3) {
    outPts
      ..add((vx + n1x * offset, vy + n1y * offset))
      ..add((vx + n2x * offset, vy + n2y * offset));
  } else {
    _appendMiterOrBevel(
      outPts,
      geom,
      (offset: offset, minBLenSq: 1e-8, maxMiter: miterLimit),
    );
  }
}

List<(double nx, double ny)> _computePolylineNormals(
  List<(double, double)> poly, {
  required bool closed,
  double areaSign = 1.0,
}) {
  final int n = poly.length;
  final int edgeCount = closed ? n : n - 1;
  final List<(double, double)> normals = <(double, double)>[];
  for (int i = 0; i < edgeCount; i++) {
    final (double x0, double y0) = poly[i];
    final (double x1, double y1) = poly[(i + 1) % n];
    final double dx = x1 - x0, dy = y1 - y0;
    final double len = math.sqrt(dx * dx + dy * dy);
    normals.add(
      len < 1e-6 ? (0.0, 0.0) : (areaSign * dy / len, -areaSign * dx / len),
    );
  }
  return normals;
}

void _appendRoundCap(
  List<(double, double)> outPts,
  (double, double) center,
  (double, double) normal,
  double rad,
) {
  final double aStart = math.atan2(normal.$2, normal.$1);
  const int capSteps = 16;
  for (int s = 0; s <= capSteps; s++) {
    final double ang = aStart + math.pi * (s / capSteps);
    outPts.add((
      center.$1 + math.cos(ang) * rad,
      center.$2 + math.sin(ang) * rad,
    ));
  }
}

List<(double, double)> _offsetClosedPolygon(
  List<(double, double)> poly,
  ({double amount, int lineJoin, double miterLimit}) opts,
) {
  final int n = poly.length;
  // In Y-down screen coords, CW polygons have positive signed area and
  // right-hand normal (dy, -dx) points outward.
  final double areaSign = _polygonSignedArea(poly) >= 0 ? 1.0 : -1.0;
  final double offsetSign = opts.amount >= 0 ? 1.0 : -1.0;
  final List<(double, double)> normals =
      _computePolylineNormals(poly, closed: true, areaSign: areaSign);

  final List<(double, double)> outPts = <(double, double)>[];
  for (int i = 0; i < n; i++) {
    final (double n1x, double n1y) = normals[(i - 1 + n) % n];
    final (double n2x, double n2y) = normals[i];
    final (double vx, double vy) = poly[i];
    final double cross = n1x * n2y - n1y * n2x;
    _appendOffsetJoin(
      outPts,
      vx: vx,
      vy: vy,
      n1x: n1x,
      n1y: n1y,
      n2x: n2x,
      n2y: n2y,
      offset: opts.amount,
      isOuterCorner: (cross * areaSign * offsetSign) > 0,
      lineJoin: opts.lineJoin,
      miterLimit: opts.miterLimit,
    );
  }
  return outPts;
}

void _appendOpenSideJoins(
  List<(double, double)> outPts,
  List<(double, double)> poly,
  List<(double, double)> segNormals,
  ({double rad, int lineJoin, double miterLimit, bool reverse}) opts,
) {
  final int n = poly.length;
  final int start = opts.reverse ? n - 2 : 1;
  final int end = opts.reverse ? 0 : n - 1;
  final int step = opts.reverse ? -1 : 1;
  for (int i = start; i != end; i += step) {
    final (double n1x, double n1y) = opts.reverse
        ? (-segNormals[i].$1, -segNormals[i].$2)
        : segNormals[i - 1];
    final (double n2x, double n2y) = opts.reverse
        ? (-segNormals[i - 1].$1, -segNormals[i - 1].$2)
        : segNormals[i];
    _appendOffsetJoin(
      outPts,
      vx: poly[i].$1,
      vy: poly[i].$2,
      n1x: n1x,
      n1y: n1y,
      n2x: n2x,
      n2y: n2y,
      offset: opts.rad,
      isOuterCorner: (n1x * n2y - n1y * n2x) > 0,
      lineJoin: opts.lineJoin,
      miterLimit: opts.miterLimit,
    );
  }
}

List<(double, double)> _offsetOpenPolyline(
  List<(double, double)> poly,
  ({double amount, int lineJoin, double miterLimit}) opts,
) {
  final double rad = opts.amount.abs();
  final List<(double, double)> segNormals =
      _computePolylineNormals(poly, closed: false);
  if (segNormals.isEmpty) return const <(double, double)>[];

  final List<(double, double)> outPts = <(double, double)>[
    (
      poly.first.$1 + segNormals.first.$1 * rad,
      poly.first.$2 + segNormals.first.$2 * rad,
    ),
  ];

  _appendOpenSideJoins(
    outPts,
    poly,
    segNormals,
    (
      rad: rad,
      lineJoin: opts.lineJoin,
      miterLimit: opts.miterLimit,
      reverse: false,
    ),
  );
  final (double enx, double eny) = segNormals.last;
  if (opts.lineJoin == 2) {
    _appendRoundCap(outPts, poly.last, (enx, eny), rad);
  } else {
    outPts
      ..add((poly.last.$1 + enx * rad, poly.last.$2 + eny * rad))
      ..add((poly.last.$1 - enx * rad, poly.last.$2 - eny * rad));
  }

  _appendOpenSideJoins(
    outPts,
    poly,
    segNormals,
    (
      rad: rad,
      lineJoin: opts.lineJoin,
      miterLimit: opts.miterLimit,
      reverse: true,
    ),
  );
  final (double snx, double sny) = segNormals.first;
  if (opts.lineJoin == 2) {
    _appendRoundCap(outPts, poly.first, (-snx, -sny), rad);
  } else {
    outPts.add((poly.first.$1 - snx * rad, poly.first.$2 - sny * rad));
  }
  return outPts;
}

/// Applies Lottie Offset Path (`ty: "op"`) to [geom], handling both closed
/// polygons and open paths (expanded into closed ribbons with round or butt
/// end caps per After Effects / Lottie spec).
IrGeometry applyOffsetPathModifier(
  IrGeometry geom, {
  required double amount,
  int lineJoin = 1, // 1=miter, 2=round, 3=bevel
  double miterLimit = 4.0,
}) {
  if (amount.abs() < 1e-4) return geom;
  final List<(List<(double, double)>, bool)> subpaths =
      _flattenGeometrySubpaths(geom, tolerance: 0.2);
  final List<int> verbs = <int>[];
  final List<double> coords = <double>[];
  final ({double amount, int lineJoin, double miterLimit}) opts =
      (amount: amount, lineJoin: lineJoin, miterLimit: miterLimit);

  for (final (List<(double, double)> poly, bool closed) in subpaths) {
    if (poly.length < (closed ? 3 : 2)) continue;
    final List<(double, double)> outPts = closed
        ? _offsetClosedPolygon(poly, opts)
        : _offsetOpenPolyline(poly, opts);
    _appendPolylinePath(verbs, coords, outPts, close: true);
  }

  return IrGeometry(
    kind: GeometryKind.staticPath,
    fillRule: geom.fillRule,
    verbs: verbs,
    coordinates: coords,
  );
}

List<(double x, double y, double hx, double hy)> _buildZigZagPoints(
  List<_CubicSeg> segs,
  bool closed,
  ({double size, int segSub}) opts,
) {
  final int nSegs = segs.length;
  final double areaSign = (closed &&
          nSegs >= 3 &&
          _polygonSignedArea(<(double, double)>[
                for (final _CubicSeg s in segs) (s.p0x, s.p0y),
              ]) <
              0)
      ? -1.0
      : 1.0;

  final List<(double x, double y, double hx, double hy)> zigPts =
      <(double, double, double, double)>[];
  int dir = -1;
  for (int i = 0; i < nSegs; i++) {
    final _CubicSeg seg = segs[i];
    final double segLen = math.sqrt(
      (seg.p3x - seg.p0x) * (seg.p3x - seg.p0x) +
          (seg.p3y - seg.p0y) * (seg.p3y - seg.p0y),
    );
    final double handleMag = (segLen / opts.segSub) * 0.5;

    final (double ax, double ay, double outTx, double outTy) =
        seg.evalPointAndTangent(0.0);
    double cornerTx = outTx, cornerTy = outTy;
    if (closed || i > 0) {
      final (_, _, double inTx, double inTy) =
          segs[(i - 1 + nSegs) % nSegs].evalPointAndTangent(1.0);
      final double sumX = inTx + outTx, sumY = inTy + outTy;
      final double sumLen = math.sqrt(sumX * sumX + sumY * sumY);
      if (sumLen > 1e-5) {
        cornerTx = sumX / sumLen;
        cornerTy = sumY / sumLen;
      }
    }
    zigPts.add((
      ax + areaSign * cornerTy * opts.size * dir,
      ay - areaSign * cornerTx * opts.size * dir,
      cornerTx * handleMag,
      cornerTy * handleMag,
    ));
    dir = -dir;

    for (int s = 1; s < opts.segSub; s++) {
      final (double vx, double vy, double tx, double ty) =
          seg.evalPointAndTangent(s / opts.segSub);
      zigPts.add((
        vx + areaSign * ty * opts.size * dir,
        vy - areaSign * tx * opts.size * dir,
        tx * handleMag,
        ty * handleMag,
      ));
      dir = -dir;
    }
  }

  if (!closed) {
    final _CubicSeg lastSeg = segs.last;
    final double segLen = math.sqrt(
      (lastSeg.p3x - lastSeg.p0x) * (lastSeg.p3x - lastSeg.p0x) +
          (lastSeg.p3y - lastSeg.p0y) * (lastSeg.p3y - lastSeg.p0y),
    );
    final double handleMag = (segLen / opts.segSub) * 0.5;
    final (double ex, double ey, double tx, double ty) =
        lastSeg.evalPointAndTangent(1.0);
    zigPts.add((
      ex + areaSign * ty * opts.size * dir,
      ey - areaSign * tx * opts.size * dir,
      tx * handleMag,
      ty * handleMag,
    ));
  }
  return zigPts;
}

void _emitZigZagSubpath(
  List<(double x, double y, double hx, double hy)> zigPts,
  ({bool closed, int pointType}) opts,
  ({List<int> verbs, List<double> coords}) out,
) {
  if (zigPts.length < 2) return;
  out.verbs.add(PathVerb.moveTo);
  out.coords.addAll(<double>[zigPts.first.$1, zigPts.first.$2]);
  if (opts.pointType == 2) {
    final int m = zigPts.length;
    final int outSegs = opts.closed ? m : m - 1;
    for (int i = 0; i < outSegs; i++) {
      final (double x0, double y0, double hx0, double hy0) = zigPts[i];
      final (double x1, double y1, double hx1, double hy1) =
          zigPts[(i + 1) % m];
      out.verbs.add(PathVerb.cubicTo);
      out.coords.addAll(<double>[
        x0 + hx0,
        y0 + hy0,
        x1 - hx1,
        y1 - hy1,
        x1,
        y1,
      ]);
    }
  } else {
    for (int i = 1; i < zigPts.length; i++) {
      out.verbs.add(PathVerb.lineTo);
      out.coords.addAll(<double>[zigPts[i].$1, zigPts[i].$2]);
    }
  }
  if (opts.closed) out.verbs.add(PathVerb.close);
}

/// Applies Lottie Zig Zag (`ty: "zz"`) to [geom] matching After Effects /
/// Lottie spec ridge count, alternating phase, corner bisector normals, and
/// smooth (`pt == 2`) cubic tangent handles.
IrGeometry applyZigZagModifier(
  IrGeometry geom, {
  required double size,
  required double ridges,
  int pointType = 1, // 1=corner, 2=smooth
}) {
  if (size.abs() < 1e-4) return geom;
  final IrGeometry pathG = _ensurePathGeometry(geom);
  final int ridgeCount = ridges.round();
  if (ridgeCount <= 0) return pathG;

  final List<_CubicSubpath> subpaths = _parseCubicSubpaths(
    pathG.verbs,
    pathG.coordinates,
    skipDegenerateLines: true,
  );
  final List<int> verbs = <int>[];
  final List<double> coords = <double>[];
  final ({double size, int segSub}) zigOpts =
      (size: size, segSub: ridgeCount + 1);

  for (final _CubicSubpath sub in subpaths) {
    if (sub.segs.isEmpty) continue;
    final List<(double, double, double, double)> zigPts =
        _buildZigZagPoints(sub.segs, sub.closed, zigOpts);
    _emitZigZagSubpath(
      zigPts,
      (closed: sub.closed, pointType: pointType),
      (verbs: verbs, coords: coords),
    );
  }

  return IrGeometry(
    kind: GeometryKind.staticPath,
    fillRule: geom.fillRule,
    verbs: verbs,
    coordinates: coords,
  );
}

(double, double)? _computePathAnchorCenter(IrGeometry pathG) {
  double minX = double.infinity, minY = double.infinity;
  double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
  int count = 0;
  int ci = 0;
  final List<double> coords = pathG.coordinates;

  for (final int v in pathG.verbs) {
    final int stride = _verbCoordStride(v);
    if (stride == 0 || ci + stride > coords.length) {
      ci += stride;
      continue;
    }
    final double x = coords[ci + stride - 2];
    final double y = coords[ci + stride - 1];
    if (x < minX) minX = x;
    if (y < minY) minY = y;
    if (x > maxX) maxX = x;
    if (y > maxY) maxY = y;
    count++;
    ci += stride;
  }
  return count == 0 ? null : ((minX + maxX) * 0.5, (minY + maxY) * 0.5);
}

void _appendPuckerCubic(
  ({List<int> verbs, List<double> coords}) out,
  ({double cx, double cy, double factor}) cfg,
  ({double h1x, double h1y, double h2x, double h2y, double ax, double ay}) pts,
) {
  final double cx = cfg.cx, cy = cfg.cy, f = cfg.factor;
  out.verbs.add(PathVerb.cubicTo);
  out.coords.addAll(<double>[
    pts.h1x - (cx - pts.h1x) * f,
    pts.h1y - (cy - pts.h1y) * f,
    pts.h2x - (cx - pts.h2x) * f,
    pts.h2y - (cy - pts.h2y) * f,
    pts.ax + (cx - pts.ax) * f,
    pts.ay + (cy - pts.ay) * f,
  ]);
}

/// Applies Lottie Pucker & Bloat (`ty: "pb"`) to [geom].
IrGeometry applyPuckerBloatModifier(
  IrGeometry geom, {
  required double amountPercent,
}) {
  if (amountPercent.abs() < 1e-4) return geom;
  final IrGeometry pathG = _ensurePathGeometry(geom);
  final (double, double)? center = _computePathAnchorCenter(pathG);
  if (center == null) return pathG;
  final (double cx, double cy) = center;
  final double factor = amountPercent / 100.0;

  final List<int> verbs = <int>[];
  final List<double> coords = <double>[];
  final ({List<int> verbs, List<double> coords}) out =
      (verbs: verbs, coords: coords);
  final ({double cx, double cy, double factor}) cfg =
      (cx: cx, cy: cy, factor: factor);

  final List<double> src = pathG.coordinates;
  double sx = 0.0, sy = 0.0;
  double px = 0.0, py = 0.0;
  int ci = 0;
  for (final int v in pathG.verbs) {
    final int stride = _verbCoordStride(v);
    if (stride > 0 && ci + stride > src.length) {
      ci += stride;
      continue;
    }
    switch (v) {
      case PathVerb.moveTo:
        sx = px = src[ci];
        sy = py = src[ci + 1];
        verbs.add(PathVerb.moveTo);
        coords.addAll(<double>[
          px + (cx - px) * factor,
          py + (cy - py) * factor,
        ]);
      case PathVerb.lineTo:
        final double nx = src[ci], ny = src[ci + 1];
        _appendPuckerCubic(
          out,
          cfg,
          (h1x: px, h1y: py, h2x: nx, h2y: ny, ax: nx, ay: ny),
        );
        px = nx;
        py = ny;
      case PathVerb.quadTo:
        final double qx = src[ci], qy = src[ci + 1];
        final double nx = src[ci + 2], ny = src[ci + 3];
        _appendPuckerCubic(
          out,
          cfg,
          (
            h1x: px + 2.0 / 3.0 * (qx - px),
            h1y: py + 2.0 / 3.0 * (qy - py),
            h2x: nx + 2.0 / 3.0 * (qx - nx),
            h2y: ny + 2.0 / 3.0 * (qy - ny),
            ax: nx,
            ay: ny,
          ),
        );
        px = nx;
        py = ny;
      case PathVerb.cubicTo:
        px = src[ci + 4];
        py = src[ci + 5];
        _appendPuckerCubic(
          out,
          cfg,
          (
            h1x: src[ci],
            h1y: src[ci + 1],
            h2x: src[ci + 2],
            h2y: src[ci + 3],
            ax: px,
            ay: py,
          ),
        );
      case PathVerb.close:
        if ((px - sx) * (px - sx) + (py - sy) * (py - sy) > 1e-6) {
          _appendPuckerCubic(
            out,
            cfg,
            (h1x: px, h1y: py, h2x: sx, h2y: sy, ax: sx, ay: sy),
          );
        }
        px = sx;
        py = sy;
        verbs.add(PathVerb.close);
    }
    ci += stride;
  }
  return IrGeometry(
    kind: GeometryKind.staticPath,
    fillRule: geom.fillRule,
    verbs: verbs,
    coordinates: coords,
  );
}

List<(double, double)> _twistDenseSubpath(
  List<(double, double)> poly,
  bool closed,
  ({double cx, double cy, double angleRad, double maxR}) opts,
) {
  (double, double) twistPoint(double px, double py) {
    final double dx = px - opts.cx;
    final double dy = py - opts.cy;
    final double th =
        opts.angleRad * (math.sqrt(dx * dx + dy * dy) / opts.maxR);
    final double cs = math.cos(th);
    final double sn = math.sin(th);
    return (opts.cx + cs * dx - sn * dy, opts.cy + sn * dx + cs * dy);
  }

  final List<(double, double)> dense = <(double, double)>[];
  final int edgeCount = closed ? poly.length : poly.length - 1;
  for (int i = 0; i < edgeCount; i++) {
    final (double x0, double y0) = poly[i];
    final (double x1, double y1) = poly[(i + 1) % poly.length];
    final double len = math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
    final int sub = (len / 6.0).ceil().clamp(1, 16);
    for (int s = 0; s < sub; s++) {
      final double t = s / sub;
      dense.add(twistPoint(x0 + (x1 - x0) * t, y0 + (y1 - y0) * t));
    }
  }
  if (!closed) {
    dense.add(twistPoint(poly.last.$1, poly.last.$2));
  }
  return dense;
}

/// Applies Lottie Twist (`ty: "tw"`) to [geom], rotating points around
/// `(centerX, centerY)` proportional to radial distance while preserving open
/// vs. closed subpath topology.
IrGeometry applyTwistModifier(
  IrGeometry geom, {
  required double angleDegrees,
  double centerX = 0.0,
  double centerY = 0.0,
}) {
  if (angleDegrees.abs() < 1e-4) return geom;
  final List<(List<(double, double)>, bool)> subpaths =
      _flattenGeometrySubpaths(geom, tolerance: 0.25);
  double maxR = 1e-4;
  for (final (List<(double, double)> poly, _) in subpaths) {
    for (final (double x, double y) in poly) {
      final double r = math.sqrt(
        (x - centerX) * (x - centerX) + (y - centerY) * (y - centerY),
      );
      if (r > maxR) maxR = r;
    }
  }
  final ({double cx, double cy, double angleRad, double maxR}) opts = (
    cx: centerX,
    cy: centerY,
    angleRad: angleDegrees * math.pi / 180.0,
    maxR: maxR,
  );

  final List<int> verbs = <int>[];
  final List<double> coords = <double>[];
  for (final (List<(double, double)> poly, bool closed) in subpaths) {
    if (poly.length < (closed ? 3 : 2)) continue;
    final List<(double, double)> dense = _twistDenseSubpath(poly, closed, opts);
    _appendPolylinePath(verbs, coords, dense, close: closed);
  }
  return IrGeometry(
    kind: GeometryKind.staticPath,
    fillRule: geom.fillRule,
    verbs: verbs,
    coordinates: coords,
  );
}
