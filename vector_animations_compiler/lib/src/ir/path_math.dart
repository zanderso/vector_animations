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

/// Converts a parametric [IrGeometry] (`rect`, `ellipse`, or `polystar`) into
/// an explicit `staticPath` representation with cubic/line verbs.
IrGeometry bakeParametricToPath(IrGeometry geom) {
  if (geom.kind == GeometryKind.staticPath ||
      geom.kind == GeometryKind.morphPath) {
    return geom;
  }
  final List<int> verbs = <int>[];
  final List<double> coords = <double>[];
  const double kKappa = 0.5522847498307936;

  switch (geom.kind) {
    case GeometryKind.rect:
      final double x = geom.params.isNotEmpty ? geom.params[0] : 0.0;
      final double y = geom.params.length > 1 ? geom.params[1] : 0.0;
      final double w = geom.params.length > 2 ? geom.params[2] : 0.0;
      final double h = geom.params.length > 3 ? geom.params[3] : 0.0;
      if (w <= 0.0 || h <= 0.0) {
        break;
      }
      final double rx =
          (geom.params.length > 4 ? geom.params[4] : 0.0).clamp(0.0, w / 2);
      final double ry =
          (geom.params.length > 5 ? geom.params[5] : rx).clamp(0.0, h / 2);
      if (rx <= 1e-4 && ry <= 1e-4) {
        verbs.addAll(<int>[
          PathVerb.moveTo,
          PathVerb.lineTo,
          PathVerb.lineTo,
          PathVerb.lineTo,
          PathVerb.close,
        ]);
        coords.addAll(<double>[x, y, x + w, y, x + w, y + h, x, y + h]);
      } else {
        final double ox = rx * kKappa;
        final double oy = ry * kKappa;
        verbs.add(PathVerb.moveTo);
        coords.addAll(<double>[x + rx, y]);
        verbs.add(PathVerb.lineTo);
        coords.addAll(<double>[x + w - rx, y]);
        verbs.add(PathVerb.cubicTo);
        coords.addAll(<double>[
          x + w - rx + ox,
          y,
          x + w,
          y + ry - oy,
          x + w,
          y + ry,
        ]);
        verbs.add(PathVerb.lineTo);
        coords.addAll(<double>[x + w, y + h - ry]);
        verbs.add(PathVerb.cubicTo);
        coords.addAll(<double>[
          x + w,
          y + h - ry + oy,
          x + w - rx + ox,
          y + h,
          x + w - rx,
          y + h,
        ]);
        verbs.add(PathVerb.lineTo);
        coords.addAll(<double>[x + rx, y + h]);
        verbs.add(PathVerb.cubicTo);
        coords.addAll(<double>[
          x + rx - ox,
          y + h,
          x,
          y + h - ry + oy,
          x,
          y + h - ry,
        ]);
        verbs.add(PathVerb.lineTo);
        coords.addAll(<double>[x, y + ry]);
        verbs.add(PathVerb.cubicTo);
        coords.addAll(<double>[
          x,
          y + ry - oy,
          x + rx - ox,
          y,
          x + rx,
          y,
        ]);
        verbs.add(PathVerb.close);
      }
    case GeometryKind.ellipse:
      final double cx = geom.params.isNotEmpty ? geom.params[0] : 0.0;
      final double cy = geom.params.length > 1 ? geom.params[1] : 0.0;
      final double rx = geom.params.length > 2 ? geom.params[2] : 0.0;
      final double ry = geom.params.length > 3 ? geom.params[3] : rx;
      final double ox = rx * kKappa;
      final double oy = ry * kKappa;
      verbs.add(PathVerb.moveTo);
      coords.addAll(<double>[cx, cy - ry]);
      verbs.add(PathVerb.cubicTo);
      coords.addAll(<double>[cx + ox, cy - ry, cx + rx, cy - oy, cx + rx, cy]);
      verbs.add(PathVerb.cubicTo);
      coords.addAll(<double>[cx + rx, cy + oy, cx + ox, cy + ry, cx, cy + ry]);
      verbs.add(PathVerb.cubicTo);
      coords.addAll(<double>[cx - ox, cy + ry, cx - rx, cy + oy, cx - rx, cy]);
      verbs.add(PathVerb.cubicTo);
      coords.addAll(<double>[cx - rx, cy - oy, cx - ox, cy - ry, cx, cy - ry]);
      verbs.add(PathVerb.close);
    case GeometryKind.polystar:
      final bool isStar = geom.params.isNotEmpty && geom.params[0] >= 0.5;
      final int points =
          math.max(3, (geom.params.length > 1 ? geom.params[1] : 5.0).round());
      final double cx = geom.params.length > 2 ? geom.params[2] : 0.0;
      final double cy = geom.params.length > 3 ? geom.params[3] : 0.0;
      final double outerR = geom.params.length > 4 ? geom.params[4] : 50.0;
      final double innerR =
          geom.params.length > 5 ? geom.params[5] : outerR * 0.5;
      final double outerRound = geom.params.length > 6 ? geom.params[6] : 0.0;
      final double innerRound = geom.params.length > 7 ? geom.params[7] : 0.0;
      final double rotation = geom.params.length > 8 ? geom.params[8] : 0.0;
      final bool hasRound =
          outerRound.abs() > 1e-4 || (isStar && innerRound.abs() > 1e-4);
      final int totalVerts = isStar ? points * 2 : points;
      final double step = (2 * math.pi) / totalVerts;
      if (!hasRound) {
        for (int i = 0; i < totalVerts; i++) {
          final double angle = rotation - math.pi / 2 + i * step;
          final double r = (isStar && i.isOdd) ? innerR : outerR;
          final double vx = cx + math.cos(angle) * r;
          final double vy = cy + math.sin(angle) * r;
          verbs.add(i == 0 ? PathVerb.moveTo : PathVerb.lineTo);
          coords.addAll(<double>[vx, vy]);
        }
      } else {
        final List<(double x, double y, double tx, double ty)> verts =
            <(double, double, double, double)>[];
        for (int i = 0; i < totalVerts; i++) {
          final double angle = rotation - math.pi / 2 + i * step;
          final bool isInner = isStar && i.isOdd;
          final double r = isInner ? innerR : outerR;
          final double round = isInner ? innerRound : outerRound;
          final double vx = cx + math.cos(angle) * r;
          final double vy = cy + math.sin(angle) * r;
          final double tLen = (math.pi * r / points) * (round / 100.0) * 0.5;
          final double tx = -math.sin(angle) * tLen;
          final double ty = math.cos(angle) * tLen;
          verts.add((vx, vy, tx, ty));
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
      }
      verbs.add(PathVerb.close);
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
  if (bytes.isNotEmpty) {
    try {
      final isg.SizeResult res =
          isg.ImageSizeGetter.getSizeResult(isg.MemoryInput(bytes));
      final CodecImageFormat fmt = switch (res.decoder) {
        isg.JpegDecoder() => CodecImageFormat.jpeg,
        isg.WebpDecoder() => CodecImageFormat.webp,
        _ => CodecImageFormat.png,
      };
      final int w = res.size.needRotate ? res.size.height : res.size.width;
      final int h = res.size.needRotate ? res.size.width : res.size.height;
      if (w > 0 && h > 0) {
        return (fmt, w, h);
      }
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

final class _CssColorVisitor extends css.Visitor {
  _CssColorVisitor({required this.allowTransparent});

  final bool allowTransparent;
  int? result;
  String? _activeFunc;
  final List<({double value, bool isPercent, bool isAngle, int? unit})> _args =
      <({double value, bool isPercent, bool isAngle, int? unit})>[];

  @override
  void visitHexColorTerm(css.HexColorTerm node) {
    if (_activeFunc != null || result != null) return;
    final String hex = node.text.trim();
    if (hex.length == 3) {
      final int? r = int.tryParse(hex[0] * 2, radix: 16);
      final int? g = int.tryParse(hex[1] * 2, radix: 16);
      final int? b = int.tryParse(hex[2] * 2, radix: 16);
      if (r != null && g != null && b != null) {
        result = 0xFF000000 | (r << 16) | (g << 8) | b;
      }
    } else if (hex.length == 4) {
      final int? r = int.tryParse(hex[0] * 2, radix: 16);
      final int? g = int.tryParse(hex[1] * 2, radix: 16);
      final int? b = int.tryParse(hex[2] * 2, radix: 16);
      final int? a = int.tryParse(hex[3] * 2, radix: 16);
      if (r != null && g != null && b != null && a != null) {
        result = (a << 24) | (r << 16) | (g << 8) | b;
      }
    } else if (hex.length == 6) {
      final int? rgb = int.tryParse(hex, radix: 16);
      if (rgb != null) result = 0xFF000000 | rgb;
    } else if (hex.length == 8) {
      final int? rgb = int.tryParse(hex.substring(0, 6), radix: 16);
      final int? a = int.tryParse(hex.substring(6, 8), radix: 16);
      if (rgb != null && a != null) result = (a << 24) | rgb;
    }
  }

  @override
  void visitFunctionTerm(css.FunctionTerm node) {
    if (result != null) return;
    final String fn = node.text.trim().toLowerCase();
    if (fn != 'rgb' && fn != 'rgba' && fn != 'hsl' && fn != 'hsla') return;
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
      int ch(int idx) => (_args[idx].isPercent
              ? (_args[idx].value / 100.0) * 255.0
              : _args[idx].value)
          .round()
          .clamp(0, 255);
      result = (a << 24) | (ch(0) << 16) | (ch(1) << 8) | ch(2);
    } else {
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
  }

  @override
  void visitNumberTerm(css.NumberTerm node) {
    if (_activeFunc == null) return;
    final Object v = node.value;
    final double? d = v is num ? v.toDouble() : double.tryParse(node.text);
    if (d != null) {
      _args.add((value: d, isPercent: false, isAngle: false, unit: null));
    }
  }

  @override
  void visitPercentageTerm(css.PercentageTerm node) {
    if (_activeFunc == null) return;
    final Object v = node.value;
    final double? d = v is num ? v.toDouble() : double.tryParse(node.text);
    if (d != null) {
      _args.add((value: d, isPercent: true, isAngle: false, unit: null));
    }
  }

  @override
  void visitAngleTerm(css.AngleTerm node) {
    if (_activeFunc == null) return;
    final Object v = node.value;
    final double? d = v is num ? v.toDouble() : double.tryParse(node.text);
    if (d != null) {
      _args.add((value: d, isPercent: false, isAngle: true, unit: node.unit));
    }
  }

  @override
  void visitLiteralTerm(css.LiteralTerm node) {
    if (_activeFunc != null || result != null) return;
    final String s = node.text.trim().toLowerCase();
    if (s == 'none') return;
    if (s == 'transparent') {
      if (allowTransparent) result = 0x00000000;
      return;
    }
    // Work around csslib 1.0.2 named-color table gaps/typos.
    if (s == 'rebeccapurple') {
      result = 0xFF663399;
      return;
    }
    if (s == 'aliceblue') {
      result = 0xFFF0F8FF;
      return;
    }
    final Map<String, Object>? named = css_parser.TokenKind.matchColorName(s);
    if (named != null) {
      result = 0xFF000000 | css_parser.TokenKind.colorValue(named);
    }
  }
}

/// Parses a CSS/SVG color string (`#RGB`, `#RGBA`, `#RRGGBB`, `#RRGGBBAA`,
/// `rgb()`, `rgba()`, `hsl()`, `hsla()`, or any W3C CSS named color) into an
/// ARGB32 integer using `package:csslib`.
///
/// Returns `null` for `none` or `transparent` (unless [allowTransparent] is
/// true, in which case `transparent` returns `0x00000000`).
int? parseCssColor(String? raw, {bool allowTransparent = true}) {
  if (raw == null) return null;
  final String s = raw.trim();
  if (s.isEmpty) return null;
  final String lower = s.toLowerCase();
  if (lower == 'none') return null;
  if (lower == 'transparent') return allowTransparent ? 0x00000000 : null;

  // Fast path for standard CSS named colors via csslib's color table
  // (with workarounds for csslib 1.0.2: missing rebeccapurple, typoed aliceblue).
  if (lower == 'rebeccapurple') return 0xFF663399;
  if (lower == 'aliceblue') return 0xFFF0F8FF;
  final Map<String, Object>? named = css_parser.TokenKind.matchColorName(lower);
  if (named != null) {
    return 0xFF000000 | css_parser.TokenKind.colorValue(named);
  }

  try {
    final List<css_parser.Message> errors = <css_parser.Message>[];
    final css.StyleSheet sheet = css_parser.parse(
      '* { color: $s; }',
      errors: errors,
      options: _kCssColorOptions,
    );
    final _CssColorVisitor visitor =
        _CssColorVisitor(allowTransparent: allowTransparent);
    for (final css.TreeNode node in sheet.topLevels) {
      if (node is css.RuleSet) {
        for (final css.TreeNode d in node.declarationGroup.declarations) {
          if (d is css.Declaration && d.expression != null) {
            d.expression!.visit(visitor);
            if (visitor.result != null) return visitor.result;
          }
        }
      }
    }
  } on Object {
    // Guard against unhandled csslib 1.0.2 parser errors on malformed colors.
    return null;
  }
  return null;
}

/// Parses an SVG or CSS `transform` string into an [Affine2D] matrix.
Affine2D parseSvgTransform(String? raw) {
  if (raw == null || raw.trim().isEmpty || raw.trim().toLowerCase() == 'none') {
    return Affine2D.identity;
  }
  Affine2D m = Affine2D.identity;
  final RegExp fnRe = RegExp(r'([a-zA-Z]+)\s*\(([^)]*)\)');
  final RegExp numRe = RegExp(r'[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?');

  double parseAngleRad(String argRaw, double numVal) {
    final String low = argRaw.toLowerCase();
    if (low.contains('grad')) return numVal * math.pi / 200.0;
    if (low.contains('rad')) return numVal;
    if (low.contains('turn')) return numVal * 2.0 * math.pi;
    return numVal * math.pi / 180.0;
  }

  for (final RegExpMatch match in fnRe.allMatches(raw)) {
    final String fn = match.group(1)!.toLowerCase();
    final String body = match.group(2)!;
    final List<double> args = numRe
        .allMatches(body)
        .map((RegExpMatch n) => double.parse(n.group(0)!))
        .toList();
    switch (fn) {
      case 'translate':
        if (args.isNotEmpty) {
          m = m.multiply(
            Affine2D.translate(args[0], args.length > 1 ? args[1] : 0.0),
          );
        }
      case 'translatex':
        if (args.isNotEmpty) {
          m = m.multiply(Affine2D.translate(args[0], 0.0));
        }
      case 'translatey':
        if (args.isNotEmpty) {
          m = m.multiply(Affine2D.translate(0.0, args[0]));
        }
      case 'scale':
        if (args.isNotEmpty) {
          m = m.multiply(
            Affine2D.scale(args[0], args.length > 1 ? args[1] : args[0]),
          );
        }
      case 'scalex':
        if (args.isNotEmpty) {
          m = m.multiply(Affine2D.scale(args[0], 1.0));
        }
      case 'scaley':
        if (args.isNotEmpty) {
          m = m.multiply(Affine2D.scale(1.0, args[0]));
        }
      case 'rotate':
        if (args.isNotEmpty) {
          final double rad = parseAngleRad(body, args[0]);
          if (args.length >= 3) {
            m = m
                .multiply(Affine2D.translate(args[1], args[2]))
                .multiply(Affine2D.rotate(rad))
                .multiply(Affine2D.translate(-args[1], -args[2]));
          } else {
            m = m.multiply(Affine2D.rotate(rad));
          }
        }
      case 'skewx':
        if (args.isNotEmpty) {
          m = m.multiply(
            Affine2D(1, 0, math.tan(parseAngleRad(body, args[0])), 1, 0, 0),
          );
        }
      case 'skewy':
        if (args.isNotEmpty) {
          m = m.multiply(
            Affine2D(1, math.tan(parseAngleRad(body, args[0])), 0, 1, 0, 0),
          );
        }
      case 'matrix':
        if (args.length >= 6) {
          m = m.multiply(
            Affine2D(args[0], args[1], args[2], args[3], args[4], args[5]),
          );
        }
    }
  }
  return m;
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

  double sampleX(double t) => ((ax * t + bx) * t + cx) * t;
  double sampleDerivX(double t) => (3.0 * ax * t + 2.0 * bx) * t + cx;

  double t = x;
  bool converged = false;
  for (int i = 0; i < 8; i++) {
    final double xt = sampleX(t) - x;
    if (xt.abs() < 1e-6) {
      converged = true;
      break;
    }
    final double dxt = sampleDerivX(t);
    if (dxt.abs() < 1e-6) break;
    final double nextT = t - xt / dxt;
    if (nextT < 0.0 || nextT > 1.0) break;
    t = nextT;
  }
  if (!converged && (sampleX(t) - x).abs() >= 1e-6) {
    // Bisection fallback on [0, 1] when Newton-Raphson stalls or exits range.
    double lo = 0.0;
    double hi = 1.0;
    t = x;
    for (int i = 0; i < 32; i++) {
      final double xt = sampleX(t) - x;
      if (xt.abs() < 1e-6) break;
      if (xt < 0.0) {
        lo = t;
      } else {
        hi = t;
      }
      t = 0.5 * (lo + hi);
      if ((hi - lo) < 1e-7) break;
    }
  }
  return ((ay * t + by) * t + cy) * t;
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

  // 5-point Gauss-Legendre nodes & weights on [0, 1]
  const List<double> glNodes = <double>[
    0.0469100770306680,
    0.2307653449471585,
    0.5000000000000000,
    0.7692346550528415,
    0.9530899229693320,
  ];
  const List<double> glWeights = <double>[
    0.1184634425280945,
    0.2393143352496832,
    0.2844444444444444,
    0.2393143352496832,
    0.1184634425280945,
  ];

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

    final double p0x = a.vec2X, p0y = a.vec2Y;
    final double p1x = p0x + a.spatialOutX, p1y = p0y + a.spatialOutY;
    final double p3x = b.vec2X, p3y = b.vec2Y;
    final double p2x = p3x + a.spatialInX, p2y = p3y + a.spatialInY;

    double speedAt(double u) {
      final double mu = 1.0 - u;
      final double dx = 3.0 * mu * mu * (p1x - p0x) +
          6.0 * mu * u * (p2x - p1x) +
          3.0 * u * u * (p3x - p2x);
      final double dy = 3.0 * mu * mu * (p1y - p0y) +
          6.0 * mu * u * (p2y - p1y) +
          3.0 * u * u * (p3y - p2y);
      return math.sqrt(dx * dx + dy * dy);
    }

    (double, double) evalCubic(double u) {
      final double mu = 1.0 - u;
      final double mu2 = mu * mu;
      final double u2 = u * u;
      return (
        mu2 * mu * p0x +
            3.0 * mu2 * u * p1x +
            3.0 * mu * u2 * p2x +
            u2 * u * p3x,
        mu2 * mu * p0y +
            3.0 * mu2 * u * p1y +
            3.0 * mu * u2 * p2y +
            u2 * u * p3y,
      );
    }

    // Build 64-segment Gauss-Legendre cumulative arc-length LUT
    const int lutN = 64;
    final List<double> cumLen = List<double>.filled(lutN + 1, 0.0);
    double acc = 0.0;
    for (int j = 0; j < lutN; j++) {
      final double u0 = j / lutN;
      final double du = 1.0 / lutN;
      double segLen = 0.0;
      for (int g = 0; g < 5; g++) {
        segLen += glWeights[g] * speedAt(u0 + glNodes[g] * du);
      }
      acc += segLen * du;
      cumLen[j + 1] = acc;
    }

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
      continue;
    }

    double uForArcFrac(double frac) {
      final double target = frac.clamp(0.0, 1.0) * acc;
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

    // Compute normalized endpoint tangents for bounce-easing extrapolation
    // outside `[0, 1]` (matching After Effects / Lottie `PathKeyframeAnimation`).
    double t0x = p1x - p0x, t0y = p1y - p0y;
    if (t0x * t0x + t0y * t0y < 1e-8) {
      t0x = p2x - p0x;
      t0y = p2y - p0y;
    }
    if (t0x * t0x + t0y * t0y < 1e-8) {
      t0x = p3x - p0x;
      t0y = p3y - p0y;
    }
    final double t0Len = math.sqrt(t0x * t0x + t0y * t0y);
    if (t0Len > 1e-8) {
      t0x /= t0Len;
      t0y /= t0Len;
    }

    double t1x = p3x - p2x, t1y = p3y - p2y;
    if (t1x * t1x + t1y * t1y < 1e-8) {
      t1x = p3x - p1x;
      t1y = p3y - p1y;
    }
    if (t1x * t1x + t1y * t1y < 1e-8) {
      t1x = p3x - p0x;
      t1y = p3y - p0y;
    }
    final double t1Len = math.sqrt(t1x * t1x + t1y * t1y);
    if (t1Len > 1e-8) {
      t1x /= t1Len;
      t1y /= t1Len;
    }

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
      final double x;
      final double y;
      if (eased < 0.0) {
        x = p0x + t0x * (eased * acc);
        y = p0y + t0y * (eased * acc);
      } else if (eased > 1.0) {
        x = p3x + t1x * ((eased - 1.0) * acc);
        y = p3y + t1y * ((eased - 1.0) * acc);
      } else {
        final double u = uForArcFrac(eased);
        (x, y) = evalCubic(u);
      }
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

  final double p0x, p0y, c1x, c1y, c2x, c2y, p3x, p3y;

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

/// Harmonizes a list of morph path keyframes `(verbs, coords)` so every keyframe
/// shares identical verb sequence and coordinate count by iteratively splitting
/// the longest cubic Bézier segments via De Casteljau subdivision while
/// preserving distinct `moveTo` subpaths.
(List<int>, List<List<double>>) harmonizeMorphPaths(
  List<(List<int> verbs, List<double> coords)> shapes,
) {
  if (shapes.isEmpty) return (<int>[], <List<double>>[]);
  final List<int> firstVerbs = shapes.first.$1;
  final int firstLen = shapes.first.$2.length;
  bool alreadyMatching = true;
  for (int i = 1; i < shapes.length; i++) {
    final (List<int> v, List<double> c) = shapes[i];
    if (c.length != firstLen || v.length != firstVerbs.length) {
      alreadyMatching = false;
      break;
    }
    for (int j = 0; j < v.length; j++) {
      if (v[j] != firstVerbs[j]) {
        alreadyMatching = false;
        break;
      }
    }
    if (!alreadyMatching) break;
  }
  if (alreadyMatching) {
    return (
      firstVerbs,
      shapes.map(((List<int>, List<double>) s) => s.$2).toList(),
    );
  }

  // Convert each shape into a list of subpaths, each containing cubic segments.
  final List<List<({List<_CubicSeg> segs, double sx, double sy, bool closed})>>
      allShapeSubpaths =
      <List<({List<_CubicSeg> segs, double sx, double sy, bool closed})>>[];
  int maxSubpaths = 1;

  for (final (List<int> verbs, List<double> coords) in shapes) {
    final List<({List<_CubicSeg> segs, double sx, double sy, bool closed})>
        subpaths =
        <({List<_CubicSeg> segs, double sx, double sy, bool closed})>[];
    List<_CubicSeg> segs = <_CubicSeg>[];
    double cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0;
    bool hasStart = false;
    int ci = 0;

    void flushSubpath(bool closed) {
      if (!hasStart && segs.isEmpty) return;
      subpaths.add((segs: segs, sx: sx, sy: sy, closed: closed));
      segs = <_CubicSeg>[];
      hasStart = false;
    }

    for (final int v in verbs) {
      switch (v) {
        case PathVerb.moveTo:
          if (hasStart || segs.isNotEmpty) {
            flushSubpath(false);
          }
          if (ci + 2 <= coords.length) {
            cx = sx = coords[ci];
            cy = sy = coords[ci + 1];
            hasStart = true;
          }
          ci += 2;
        case PathVerb.lineTo:
          if (ci + 2 <= coords.length) {
            final double nx = coords[ci], ny = coords[ci + 1];
            segs.add(_CubicSeg(
              cx,
              cy,
              cx + (nx - cx) / 3.0,
              cy + (ny - cy) / 3.0,
              cx + 2.0 * (nx - cx) / 3.0,
              cy + 2.0 * (ny - cy) / 3.0,
              nx,
              ny,
            ));
            cx = nx;
            cy = ny;
          }
          ci += 2;
        case PathVerb.quadTo:
          if (ci + 4 <= coords.length) {
            final double qx = coords[ci], qy = coords[ci + 1];
            final double nx = coords[ci + 2], ny = coords[ci + 3];
            segs.add(_CubicSeg(
              cx,
              cy,
              cx + 2.0 / 3.0 * (qx - cx),
              cy + 2.0 / 3.0 * (qy - cy),
              nx + 2.0 / 3.0 * (qx - nx),
              ny + 2.0 / 3.0 * (qy - ny),
              nx,
              ny,
            ));
            cx = nx;
            cy = ny;
          }
          ci += 4;
        case PathVerb.cubicTo:
          if (ci + 6 <= coords.length) {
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
          }
          ci += 6;
        case PathVerb.close:
          if (hasStart && ((cx - sx).abs() > 1e-4 || (cy - sy).abs() > 1e-4)) {
            segs.add(_CubicSeg(
              cx,
              cy,
              cx + (sx - cx) / 3.0,
              cy + (sy - cy) / 3.0,
              cx + 2.0 * (sx - cx) / 3.0,
              cy + 2.0 * (sy - cy) / 3.0,
              sx,
              sy,
            ));
            cx = sx;
            cy = sy;
          }
          flushSubpath(true);
      }
    }
    if (hasStart || segs.isNotEmpty) {
      flushSubpath(false);
    }
    if (subpaths.isEmpty) {
      subpaths.add((segs: <_CubicSeg>[], sx: 0.0, sy: 0.0, closed: false));
    }
    allShapeSubpaths.add(subpaths);
    if (subpaths.length > maxSubpaths) maxSubpaths = subpaths.length;
  }

  // Pad shapes with fewer subpaths using degenerate zero-length subpaths.
  for (final List<
          ({List<_CubicSeg> segs, double sx, double sy, bool closed})> sps
      in allShapeSubpaths) {
    final ({List<_CubicSeg> segs, double sx, double sy, bool closed}) anchor =
        sps.last;
    while (sps.length < maxSubpaths) {
      sps.add((
        segs: <_CubicSeg>[],
        sx: anchor.sx,
        sy: anchor.sy,
        closed: anchor.closed,
      ));
    }
  }

  // Harmonize each subpath slot independently across all shapes.
  final List<int> unifiedVerbs = <int>[];
  final List<List<double>> unifiedCoords = List<List<double>>.generate(
    allShapeSubpaths.length,
    (_) => <double>[],
  );

  for (int sp = 0; sp < maxSubpaths; sp++) {
    bool anyClosed = false;
    int maxSegs = 0;
    for (int i = 0; i < allShapeSubpaths.length; i++) {
      final sub = allShapeSubpaths[i][sp];
      if (sub.closed) anyClosed = true;
      if (sub.segs.length > maxSegs) maxSegs = sub.segs.length;
    }

    // If any pose closes this subpath, ensure open poses with >=1 segment also
    // include a closing segment.
    for (int i = 0; i < allShapeSubpaths.length; i++) {
      final sub = allShapeSubpaths[i][sp];
      if (anyClosed && !sub.closed && sub.segs.isNotEmpty) {
        final double ex = sub.segs.last.p3x, ey = sub.segs.last.p3y;
        final double sx = sub.segs.first.p0x, sy = sub.segs.first.p0y;
        if ((ex - sx).abs() > 1e-4 || (ey - sy).abs() > 1e-4) {
          sub.segs.add(_CubicSeg(
            ex,
            ey,
            ex + (sx - ex) / 3.0,
            ey + (sy - ey) / 3.0,
            ex + 2.0 * (sx - ex) / 3.0,
            ey + 2.0 * (sy - ey) / 3.0,
            sx,
            sy,
          ));
          if (sub.segs.length > maxSegs) maxSegs = sub.segs.length;
        }
      }
    }

    final int targetSegs = math.max(1, maxSegs);
    unifiedVerbs.add(PathVerb.moveTo);
    for (int k = 0; k < targetSegs; k++) {
      unifiedVerbs.add(PathVerb.cubicTo);
    }
    if (anyClosed) unifiedVerbs.add(PathVerb.close);

    for (int i = 0; i < allShapeSubpaths.length; i++) {
      final sub = allShapeSubpaths[i][sp];
      final List<_CubicSeg> segs = sub.segs;
      if (segs.isEmpty) {
        for (int k = 0; k < targetSegs; k++) {
          segs.add(_CubicSeg(
              sub.sx, sub.sy, sub.sx, sub.sy, sub.sx, sub.sy, sub.sx, sub.sy));
        }
      } else {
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
      final List<double> c = unifiedCoords[i];
      c.addAll(<double>[segs.first.p0x, segs.first.p0y]);
      for (final _CubicSeg s in segs) {
        c.addAll(<double>[s.c1x, s.c1y, s.c2x, s.c2y, s.p3x, s.p3y]);
      }
    }
  }

  return (unifiedVerbs, unifiedCoords);
}

// =============================================================================
// H-LOT-5: Pure-Dart 2D Polygon Boolean CSG (Static Merge Paths `ty: "mm"`)
// =============================================================================

/// Flattens an [IrGeometry] into closed 2D polygon contours for CSG and
/// geometric shape modifiers.
List<List<(double, double)>> flattenGeometryToPolygons(
  IrGeometry geom, {
  double tolerance = 0.35,
}) {
  final IrGeometry pathG = (geom.kind == GeometryKind.staticPath ||
          geom.kind == GeometryKind.morphPath)
      ? geom
      : bakeParametricToPath(geom);
  final List<List<(double, double)>> polys = <List<(double, double)>>[];
  List<(double, double)> cur = <(double, double)>[];
  double cx = 0.0, cy = 0.0;
  int ci = 0;

  void addPt(double x, double y) {
    if (cur.isEmpty ||
        (cur.last.$1 - x).abs() > 1e-4 ||
        (cur.last.$2 - y).abs() > 1e-4) {
      cur.add((x, y));
    }
  }

  void flushPoly() {
    if (cur.length >= 2 &&
        (cur.first.$1 - cur.last.$1).abs() < 1e-4 &&
        (cur.first.$2 - cur.last.$2).abs() < 1e-4) {
      cur.removeLast();
    }
    if (cur.length >= 3) {
      polys.add(cur);
    }
    cur = <(double, double)>[];
  }

  for (final int v in pathG.verbs) {
    switch (v) {
      case PathVerb.moveTo:
        if (cur.isNotEmpty) flushPoly();
        if (ci + 2 <= pathG.coordinates.length) {
          cx = pathG.coordinates[ci];
          cy = pathG.coordinates[ci + 1];
          addPt(cx, cy);
        }
        ci += 2;
      case PathVerb.lineTo:
        if (ci + 2 <= pathG.coordinates.length) {
          cx = pathG.coordinates[ci];
          cy = pathG.coordinates[ci + 1];
          addPt(cx, cy);
        }
        ci += 2;
      case PathVerb.quadTo:
        if (ci + 4 <= pathG.coordinates.length) {
          final double qx = pathG.coordinates[ci];
          final double qy = pathG.coordinates[ci + 1];
          final double nx = pathG.coordinates[ci + 2];
          final double ny = pathG.coordinates[ci + 3];
          final double dev =
              ((qx - 0.5 * (cx + nx)).abs() + (qy - 0.5 * (cy + ny)).abs());
          final int steps = math.sqrt(dev / tolerance).ceil().clamp(2, 24);
          for (int s = 1; s <= steps; s++) {
            final double t = s / steps;
            final double mt = 1.0 - t;
            addPt(
              mt * mt * cx + 2 * mt * t * qx + t * t * nx,
              mt * mt * cy + 2 * mt * t * qy + t * t * ny,
            );
          }
          cx = nx;
          cy = ny;
        }
        ci += 4;
      case PathVerb.cubicTo:
        if (ci + 6 <= pathG.coordinates.length) {
          final double x1 = pathG.coordinates[ci];
          final double y1 = pathG.coordinates[ci + 1];
          final double x2 = pathG.coordinates[ci + 2];
          final double y2 = pathG.coordinates[ci + 3];
          final double nx = pathG.coordinates[ci + 4];
          final double ny = pathG.coordinates[ci + 5];
          final double d1 = (x1 - (cx + (nx - cx) / 3.0)).abs() +
              (y1 - (cy + (ny - cy) / 3.0)).abs();
          final double d2 = (x2 - (cx + 2.0 * (nx - cx) / 3.0)).abs() +
              (y2 - (cy + 2.0 * (ny - cy) / 3.0)).abs();
          final double dev = math.max(d1, d2);
          final int steps =
              dev < 1e-4 ? 1 : math.sqrt(dev / tolerance).ceil().clamp(2, 24);
          for (int s = 1; s <= steps; s++) {
            final double t = s / steps;
            final double mt = 1.0 - t;
            final double mt2 = mt * mt;
            final double t2 = t * t;
            addPt(
              mt2 * mt * cx + 3 * mt2 * t * x1 + 3 * mt * t2 * x2 + t2 * t * nx,
              mt2 * mt * cy + 3 * mt2 * t * y1 + 3 * mt * t2 * y2 + t2 * t * ny,
            );
          }
          cx = nx;
          cy = ny;
        }
        ci += 6;
      case PathVerb.close:
        flushPoly();
    }
  }
  if (cur.isNotEmpty) flushPoly();
  return polys;
}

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

  // Normalize winding using nesting depth so outer shells are CW (area > 0 in
  // Y-down screen coordinates) and interior holes are CCW (area < 0).
  List<List<(double, double)>> normalizeOrientation(
    List<List<(double, double)>> polys,
  ) {
    final List<List<(double, double)>> out = <List<(double, double)>>[];
    for (int i = 0; i < polys.length; i++) {
      final List<(double, double)> p = polys[i];
      if (p.length < 3) continue;
      // Pick a test point on polygon i to determine containment nesting depth.
      final (double tx, double ty) = p.first;
      int depth = 0;
      for (int j = 0; j < polys.length; j++) {
        if (i == j) continue;
        if (_pointInPolygons(tx, ty, <List<(double, double)>>[polys[j]])) {
          depth++;
        }
      }
      final double area = _polygonSignedArea(p);
      final bool wantPositive = depth.isEven;
      final bool needsFlip = wantPositive ? area < 0.0 : area > 0.0;
      out.add(needsFlip ? p.reversed.toList() : List<(double, double)>.of(p));
    }
    return out;
  }

  List<List<(double, double)>> combinePair(
    List<List<(double, double)>> aPolys,
    List<List<(double, double)>> bPolys,
  ) {
    final List<(double ax, double ay, double bx, double by)> aSegs =
        <(double, double, double, double)>[];
    final List<(double ax, double ay, double bx, double by)> bSegs =
        <(double, double, double, double)>[];

    for (final List<(double, double)> p in aPolys) {
      for (int i = 0; i < p.length; i++) {
        final (double x0, double y0) = p[i];
        final (double x1, double y1) = p[(i + 1) % p.length];
        if ((x1 - x0).abs() > 1e-5 || (y1 - y0).abs() > 1e-5) {
          aSegs.add((x0, y0, x1, y1));
        }
      }
    }
    for (final List<(double, double)> p in bPolys) {
      for (int i = 0; i < p.length; i++) {
        final (double x0, double y0) = p[i];
        final (double x1, double y1) = p[(i + 1) % p.length];
        if ((x1 - x0).abs() > 1e-5 || (y1 - y0).abs() > 1e-5) {
          bSegs.add((x0, y0, x1, y1));
        }
      }
    }

    // Collect intersection parameters on every segment (including T-junctions
    // and overlapping collinear edges).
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
            final double tc = (qpx * rX + qpy * rY) / rLenSq;
            final double td = ((dx - ax) * rX + (dy - ay) * rY) / rLenSq;
            if (tc > 1e-6 && tc < 1.0 - 1e-6) aSplits[i].add(tc);
            if (td > 1e-6 && td < 1.0 - 1e-6) aSplits[i].add(td);
            final double ua = ((ax - cx) * sX + (ay - cy) * sY) / sLenSq;
            final double ub = ((bx - cx) * sX + (by - cy) * sY) / sLenSq;
            if (ua > 1e-6 && ua < 1.0 - 1e-6) bSplits[j].add(ua);
            if (ub > 1e-6 && ub < 1.0 - 1e-6) bSplits[j].add(ub);
          }
          continue;
        }
        final double t = (qpx * sY - qpy * sX) / denom;
        final double u = (qpx * rY - qpy * rX) / denom;
        if (t >= -1e-6 && t <= 1.0 + 1e-6 && u >= -1e-6 && u <= 1.0 + 1e-6) {
          if (t > 1e-6 && t < 1.0 - 1e-6) aSplits[i].add(t);
          if (u > 1e-6 && u < 1.0 - 1e-6) bSplits[j].add(u);
        }
      }
    }

    // Checks whether segment `(sx, sy) -> (ex, ey)` lies collinearly on an edge
    // of [otherSegs]. Returns `1` (same direction), `-1` (opposite direction),
    // or `0` (not on boundary).
    int sharedBoundaryDir(
      double sx,
      double sy,
      double ex,
      double ey,
      List<(double ax, double ay, double bx, double by)> otherSegs,
    ) {
      final double mx = 0.5 * (sx + ex);
      final double my = 0.5 * (sy + ey);
      final double dx = ex - sx, dy = ey - sy;
      final double segLen = math.sqrt(dx * dx + dy * dy);
      if (segLen < 1e-9) return 0;
      for (final (double ox0, double oy0, double ox1, double oy1)
          in otherSegs) {
        final double rx = ox1 - ox0, ry = oy1 - oy0;
        final double rLenSq = rx * rx + ry * ry;
        if (rLenSq < 1e-12) continue;
        final double rLen = math.sqrt(rLenSq);
        // Must be parallel
        if ((dx * ry - dy * rx).abs() > 1e-4 * segLen * rLen) continue;
        // Midpoint must lie on other segment
        final double perp = ((mx - ox0) * ry - (my - oy0) * rx).abs() / rLen;
        if (perp > 1e-4) continue;
        final double proj = ((mx - ox0) * rx + (my - oy0) * ry) / rLenSq;
        if (proj >= -1e-4 && proj <= 1.0 + 1e-4) {
          final double dot = dx * rx + dy * ry;
          return dot >= 0.0 ? 1 : -1;
        }
      }
      return 0;
    }

    final List<(double, double, double, double)> kept =
        <(double, double, double, double)>[];

    void classify(
      List<(double, double, double, double)> segs,
      List<List<double>> splits,
      List<List<(double, double)>> otherPolys,
      List<(double, double, double, double)> otherSegs,
      bool isA,
    ) {
      for (int i = 0; i < segs.length; i++) {
        final (double x0, double y0, double x1, double y1) = segs[i];
        final List<double> ts = splits[i]..sort();
        for (int k = 0; k + 1 < ts.length; k++) {
          final double t0 = ts[k], t1 = ts[k + 1];
          if (t1 - t0 < 1e-6) continue;
          final double sx = x0 + (x1 - x0) * t0;
          final double sy = y0 + (y1 - y0) * t0;
          final double ex = x0 + (x1 - x0) * t1;
          final double ey = y0 + (y1 - y0) * t1;
          final int shared = sharedBoundaryDir(sx, sy, ex, ey, otherSegs);
          if (shared != 0) {
            if (!isA) {
              continue; // Only emit shared boundary edges once (from A).
            }
            switch (mmMode) {
              case 2: // Union: keep same-direction outer shared walls only.
              case 4: // Intersect: keep same-direction shared walls only.
                if (shared > 0) kept.add((sx, sy, ex, ey));
              case 3: // Subtract (A - B): keep opposite-direction abutting walls only.
                if (shared < 0) kept.add((sx, sy, ex, ey));
              case 5: // XOR: coinciding boundaries cancel out.
                break;
            }
            continue;
          }

          final double mx = 0.5 * (sx + ex);
          final double my = 0.5 * (sy + ey);
          final bool inOther = _pointInPolygons(mx, my, otherPolys);

          switch (mmMode) {
            case 2: // Union (A | B)
              if (!inOther) kept.add((sx, sy, ex, ey));
            case 3: // Subtract (A - B)
              if (isA && !inOther) {
                kept.add((sx, sy, ex, ey));
              } else if (!isA && inOther) {
                kept.add((ex, ey, sx, sy)); // reversed B inside A
              }
            case 4: // Intersect (A & B)
              if (inOther) kept.add((sx, sy, ex, ey));
            case 5: // Exclude / XOR (A ^ B)
              if (!inOther) {
                kept.add((sx, sy, ex, ey));
              } else {
                kept.add((ex, ey, sx, sy));
              }
          }
        }
      }
    }

    classify(aSegs, aSplits, bPolys, bSegs, true);
    classify(bSegs, bSplits, aPolys, aSegs, false);

    // Chain directed segments into closed contours by quantized endpoint key
    // (with nearest-neighbor fallback across quantization boundaries).
    int ptKey(double x, double y) =>
        Object.hash((x * 500.0).round(), (y * 500.0).round());

    final Map<int, List<int>> byStart = <int, List<int>>{};
    for (int i = 0; i < kept.length; i++) {
      final (double sx, double sy, _, _) = kept[i];
      byStart.putIfAbsent(ptKey(sx, sy), () => <int>[]).add(i);
    }

    final List<bool> used = List<bool>.filled(kept.length, false);
    final List<List<(double, double)>> result = <List<(double, double)>>[];

    for (int i = 0; i < kept.length; i++) {
      if (used[i]) continue;
      final List<(double, double)> loop = <(double, double)>[];
      int curIdx = i;
      final (double startX, double startY, _, _) = kept[i];
      while (!used[curIdx]) {
        used[curIdx] = true;
        final (double sx, double sy, double ex, double ey) = kept[curIdx];
        loop.add((sx, sy));
        if ((ex - startX).abs() < 0.02 &&
            (ey - startY).abs() < 0.02 &&
            loop.length >= 3) {
          break;
        }
        final List<int>? candidates = byStart[ptKey(ex, ey)];
        int nextIdx = -1;
        double bestDist = double.infinity;
        if (candidates != null) {
          for (final int cand in candidates) {
            if (used[cand]) continue;
            final (double csx, double csy, _, _) = kept[cand];
            final double d = (csx - ex).abs() + (csy - ey).abs();
            if (d < bestDist) {
              bestDist = d;
              nextIdx = cand;
            }
          }
        }
        if (nextIdx < 0) {
          // Fallback scan for endpoints straddling a quantization cell boundary.
          bestDist = 0.04;
          for (int cand = 0; cand < kept.length; cand++) {
            if (used[cand]) continue;
            final (double csx, double csy, _, _) = kept[cand];
            final double d = (csx - ex).abs() + (csy - ey).abs();
            if (d < bestDist) {
              bestDist = d;
              nextIdx = cand;
            }
          }
        }
        if (nextIdx < 0) break;
        curIdx = nextIdx;
      }
      if (loop.length >= 3) {
        result.add(loop);
      }
    }
    return result;
  }

  List<List<(double, double)>> acc =
      normalizeOrientation(flattenGeometryToPolygons(geometries.first));
  for (int i = 1; i < geometries.length; i++) {
    final List<List<(double, double)>> next =
        normalizeOrientation(flattenGeometryToPolygons(geometries[i]));
    if (acc.isEmpty) {
      acc = mmMode == 2 || mmMode == 5 ? next : <List<(double, double)>>[];
    } else if (next.isEmpty) {
      if (mmMode == 4) acc = <List<(double, double)>>[];
    } else {
      acc = combinePair(acc, next);
    }
  }

  final List<int> verbs = <int>[];
  final List<double> coords = <double>[];
  for (final List<(double, double)> poly in acc) {
    if (poly.length < 3) continue;
    verbs.add(PathVerb.moveTo);
    coords.addAll(<double>[poly.first.$1, poly.first.$2]);
    for (int i = 1; i < poly.length; i++) {
      verbs.add(PathVerb.lineTo);
      coords.addAll(<double>[poly[i].$1, poly[i].$2]);
    }
    verbs.add(PathVerb.close);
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

/// Flattens an [IrGeometry] into `(points, isClosed)` subpaths so geometric
/// modifiers (such as Offset Path) preserve open vs closed path semantics.
List<(List<(double, double)>, bool)> _flattenGeometrySubpaths(
  IrGeometry geom, {
  double tolerance = 0.25,
}) {
  final IrGeometry pathG = (geom.kind == GeometryKind.staticPath ||
          geom.kind == GeometryKind.morphPath)
      ? geom
      : bakeParametricToPath(geom);
  final List<(List<(double, double)>, bool)> subpaths =
      <(List<(double, double)>, bool)>[];
  List<(double, double)> cur = <(double, double)>[];
  double cx = 0.0, cy = 0.0;
  int ci = 0;

  void addPt(double x, double y) {
    if (cur.isEmpty ||
        (cur.last.$1 - x).abs() > 1e-4 ||
        (cur.last.$2 - y).abs() > 1e-4) {
      cur.add((x, y));
    }
  }

  void flushSubpath(bool closed) {
    if (closed &&
        cur.length >= 2 &&
        (cur.first.$1 - cur.last.$1).abs() < 1e-4 &&
        (cur.first.$2 - cur.last.$2).abs() < 1e-4) {
      cur.removeLast();
    }
    if (closed ? cur.length >= 3 : cur.length >= 2) {
      subpaths.add((cur, closed));
    }
    cur = <(double, double)>[];
  }

  for (final int v in pathG.verbs) {
    switch (v) {
      case PathVerb.moveTo:
        if (cur.isNotEmpty) flushSubpath(false);
        if (ci + 2 <= pathG.coordinates.length) {
          cx = pathG.coordinates[ci];
          cy = pathG.coordinates[ci + 1];
          addPt(cx, cy);
        }
        ci += 2;
      case PathVerb.lineTo:
        if (ci + 2 <= pathG.coordinates.length) {
          cx = pathG.coordinates[ci];
          cy = pathG.coordinates[ci + 1];
          addPt(cx, cy);
        }
        ci += 2;
      case PathVerb.quadTo:
        if (ci + 4 <= pathG.coordinates.length) {
          final double qx = pathG.coordinates[ci];
          final double qy = pathG.coordinates[ci + 1];
          final double nx = pathG.coordinates[ci + 2];
          final double ny = pathG.coordinates[ci + 3];
          final double dev =
              ((qx - 0.5 * (cx + nx)).abs() + (qy - 0.5 * (cy + ny)).abs());
          final int steps = math.sqrt(dev / tolerance).ceil().clamp(2, 32);
          for (int s = 1; s <= steps; s++) {
            final double t = s / steps;
            final double mt = 1.0 - t;
            addPt(
              mt * mt * cx + 2 * mt * t * qx + t * t * nx,
              mt * mt * cy + 2 * mt * t * qy + t * t * ny,
            );
          }
          cx = nx;
          cy = ny;
        }
        ci += 4;
      case PathVerb.cubicTo:
        if (ci + 6 <= pathG.coordinates.length) {
          final double x1 = pathG.coordinates[ci];
          final double y1 = pathG.coordinates[ci + 1];
          final double x2 = pathG.coordinates[ci + 2];
          final double y2 = pathG.coordinates[ci + 3];
          final double nx = pathG.coordinates[ci + 4];
          final double ny = pathG.coordinates[ci + 5];
          final double d1 = (x1 - (cx + (nx - cx) / 3.0)).abs() +
              (y1 - (cy + (ny - cy) / 3.0)).abs();
          final double d2 = (x2 - (cx + 2.0 * (nx - cx) / 3.0)).abs() +
              (y2 - (cy + 2.0 * (ny - cy) / 3.0)).abs();
          final int steps =
              math.sqrt(math.max(d1, d2) / tolerance).ceil().clamp(2, 40);
          for (int s = 1; s <= steps; s++) {
            final double t = s / steps;
            final double mt = 1.0 - t;
            final double mt2 = mt * mt;
            final double t2 = t * t;
            addPt(
              mt2 * mt * cx + 3 * mt2 * t * x1 + 3 * mt * t2 * x2 + t2 * t * nx,
              mt2 * mt * cy + 3 * mt2 * t * y1 + 3 * mt * t2 * y2 + t2 * t * ny,
            );
          }
          cx = nx;
          cy = ny;
        }
        ci += 6;
      case PathVerb.close:
        flushSubpath(true);
    }
  }
  if (cur.isNotEmpty) flushSubpath(false);
  return subpaths;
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
  final double p1x = vx + n1x * offset;
  final double p1y = vy + n1y * offset;
  final double p2x = vx + n2x * offset;
  final double p2y = vy + n2y * offset;
  final double dot = (n1x * n2x + n1y * n2y).clamp(-1.0, 1.0);

  if ((1.0 - dot).abs() < 1e-4) {
    outPts.add((p2x, p2y));
    return;
  }

  if (!isOuterCorner) {
    // Concave / inner corner: emit exact miter intersection (clamped to avoid
    // spikes on near-180° folds).
    final double bx = n1x + n2x;
    final double by = n1y + n2y;
    final double bLenSq = bx * bx + by * by;
    if (bLenSq > 1e-4) {
      final double scale = offset * 2.0 / bLenSq;
      outPts.add((vx + bx * scale, vy + by * scale));
    } else {
      outPts
        ..add((p1x, p1y))
        ..add((p2x, p2y));
    }
    return;
  }

  if (lineJoin == 2) {
    final double a1 = math.atan2(
        n1y * (offset >= 0 ? 1.0 : -1.0), n1x * (offset >= 0 ? 1.0 : -1.0));
    final double a2 = math.atan2(
        n2y * (offset >= 0 ? 1.0 : -1.0), n2x * (offset >= 0 ? 1.0 : -1.0));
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
      outPts.add((vx + math.cos(ang) * rad, vy + math.sin(ang) * rad));
    }
  } else if (lineJoin == 3) {
    outPts
      ..add((p1x, p1y))
      ..add((p2x, p2y));
  } else {
    final double bx = n1x + n2x;
    final double by = n1y + n2y;
    final double bLenSq = bx * bx + by * by;
    final double miterRatio = bLenSq > 1e-8 ? 2.0 / bLenSq : 1e9;
    if (bLenSq > 1e-8 && math.sqrt(miterRatio) <= miterLimit) {
      final double scale = offset * 2.0 / bLenSq;
      outPts.add((vx + bx * scale, vy + by * scale));
    } else {
      outPts
        ..add((p1x, p1y))
        ..add((p2x, p2y));
    }
  }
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

  for (final (List<(double, double)> poly, bool closed) in subpaths) {
    final int n = poly.length;
    if (closed) {
      if (n < 3) continue;
      // In Y-down screen coords, CW polygons have positive signed area and
      // right-hand normal (dy, -dx) points outward.
      final double areaSign = _polygonSignedArea(poly) >= 0 ? 1.0 : -1.0;

      final List<(double nx, double ny)> normals = <(double, double)>[];
      for (int i = 0; i < n; i++) {
        final (double x0, double y0) = poly[i];
        final (double x1, double y1) = poly[(i + 1) % n];
        final double dx = x1 - x0, dy = y1 - y0;
        final double len = math.sqrt(dx * dx + dy * dy);
        if (len < 1e-6) {
          normals.add((0.0, 0.0));
        } else {
          normals.add((areaSign * dy / len, -areaSign * dx / len));
        }
      }

      final List<(double, double)> outPts = <(double, double)>[];
      for (int i = 0; i < n; i++) {
        final (double n1x, double n1y) = normals[(i - 1 + n) % n];
        final (double n2x, double n2y) = normals[i];
        final (double vx, double vy) = poly[i];
        final double cross = n1x * n2y - n1y * n2x;
        final bool isOuter =
            (cross * areaSign * (amount >= 0 ? 1.0 : -1.0)) > 0;
        _appendOffsetJoin(
          outPts,
          vx: vx,
          vy: vy,
          n1x: n1x,
          n1y: n1y,
          n2x: n2x,
          n2y: n2y,
          offset: amount,
          isOuterCorner: isOuter,
          lineJoin: lineJoin,
          miterLimit: miterLimit,
        );
      }

      if (outPts.length >= 3) {
        verbs.add(PathVerb.moveTo);
        coords.addAll(<double>[outPts.first.$1, outPts.first.$2]);
        for (int i = 1; i < outPts.length; i++) {
          verbs.add(PathVerb.lineTo);
          coords.addAll(<double>[outPts[i].$1, outPts[i].$2]);
        }
        verbs.add(PathVerb.close);
      }
    } else {
      // Open path: expand into a closed stroke-like ribbon of half-width |amount|.
      if (n < 2) continue;
      final double rad = amount.abs();
      final List<(double nx, double ny)> segNormals = <(double, double)>[];
      for (int i = 0; i < n - 1; i++) {
        final (double x0, double y0) = poly[i];
        final (double x1, double y1) = poly[i + 1];
        final double dx = x1 - x0, dy = y1 - y0;
        final double len = math.sqrt(dx * dx + dy * dy);
        if (len < 1e-6) {
          segNormals.add((0.0, 0.0));
        } else {
          segNormals.add((dy / len, -dx / len));
        }
      }
      if (segNormals.isEmpty) continue;

      final List<(double, double)> outPts = <(double, double)>[];
      // Forward (+rad) side
      outPts.add((
        poly.first.$1 + segNormals.first.$1 * rad,
        poly.first.$2 + segNormals.first.$2 * rad,
      ));
      for (int i = 1; i < n - 1; i++) {
        final (double n1x, double n1y) = segNormals[i - 1];
        final (double n2x, double n2y) = segNormals[i];
        final double cross = n1x * n2y - n1y * n2x;
        _appendOffsetJoin(
          outPts,
          vx: poly[i].$1,
          vy: poly[i].$2,
          n1x: n1x,
          n1y: n1y,
          n2x: n2x,
          n2y: n2y,
          offset: rad,
          isOuterCorner: cross > 0,
          lineJoin: lineJoin,
          miterLimit: miterLimit,
        );
      }
      // End cap at poly.last
      final (double enx, double eny) = segNormals.last;
      if (lineJoin == 2) {
        final double aStart = math.atan2(eny, enx);
        const int capSteps = 16;
        for (int s = 0; s <= capSteps; s++) {
          final double ang = aStart + math.pi * (s / capSteps);
          outPts.add((
            poly.last.$1 + math.cos(ang) * rad,
            poly.last.$2 + math.sin(ang) * rad,
          ));
        }
      } else {
        outPts
          ..add((poly.last.$1 + enx * rad, poly.last.$2 + eny * rad))
          ..add((poly.last.$1 - enx * rad, poly.last.$2 - eny * rad));
      }
      // Reverse (-rad) side
      for (int i = n - 2; i >= 1; i--) {
        final (double n1x, double n1y) = (-segNormals[i].$1, -segNormals[i].$2);
        final (double n2x, double n2y) =
            (-segNormals[i - 1].$1, -segNormals[i - 1].$2);
        final double cross = n1x * n2y - n1y * n2x;
        _appendOffsetJoin(
          outPts,
          vx: poly[i].$1,
          vy: poly[i].$2,
          n1x: n1x,
          n1y: n1y,
          n2x: n2x,
          n2y: n2y,
          offset: rad,
          isOuterCorner: cross > 0,
          lineJoin: lineJoin,
          miterLimit: miterLimit,
        );
      }
      // Start cap at poly.first
      final (double snx, double sny) = segNormals.first;
      if (lineJoin == 2) {
        final double aStart = math.atan2(-sny, -snx);
        const int capSteps = 16;
        for (int s = 0; s <= capSteps; s++) {
          final double ang = aStart + math.pi * (s / capSteps);
          outPts.add((
            poly.first.$1 + math.cos(ang) * rad,
            poly.first.$2 + math.sin(ang) * rad,
          ));
        }
      } else {
        outPts.add((poly.first.$1 - snx * rad, poly.first.$2 - sny * rad));
      }

      if (outPts.length >= 3) {
        verbs.add(PathVerb.moveTo);
        coords.addAll(<double>[outPts.first.$1, outPts.first.$2]);
        for (int i = 1; i < outPts.length; i++) {
          verbs.add(PathVerb.lineTo);
          coords.addAll(<double>[outPts[i].$1, outPts[i].$2]);
        }
        verbs.add(PathVerb.close);
      }
    }
  }

  return IrGeometry(
    kind: GeometryKind.staticPath,
    fillRule: geom.fillRule,
    verbs: verbs,
    coordinates: coords,
  );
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
  final IrGeometry pathG = (geom.kind == GeometryKind.staticPath ||
          geom.kind == GeometryKind.morphPath)
      ? geom
      : bakeParametricToPath(geom);
  final int ridgeCount = ridges.round();
  if (ridgeCount <= 0) return pathG;
  final int segSub = ridgeCount + 1;

  // Parse each subpath into explicit cubic segments so both polygonal and
  // curved paths zigzag accurately.
  final List<
      (
        List<
            ({
              double x0,
              double y0,
              double c1x,
              double c1y,
              double c2x,
              double c2y,
              double x1,
              double y1
            })>,
        bool
      )> subpaths = <(
    List<
        ({
          double x0,
          double y0,
          double c1x,
          double c1y,
          double c2x,
          double c2y,
          double x1,
          double y1
        })>,
    bool
  )>[];
  List<
      ({
        double x0,
        double y0,
        double c1x,
        double c1y,
        double c2x,
        double c2y,
        double x1,
        double y1
      })> curSegs = <({
    double x0,
    double y0,
    double c1x,
    double c1y,
    double c2x,
    double c2y,
    double x1,
    double y1
  })>[];
  double sx = 0.0, sy = 0.0, px = 0.0, py = 0.0;
  int ci = 0;

  void addLineSeg(double x0, double y0, double x1, double y1) {
    final double dx = x1 - x0, dy = y1 - y0;
    if (dx * dx + dy * dy < 1e-8) return;
    curSegs.add((
      x0: x0,
      y0: y0,
      c1x: x0 + dx / 3.0,
      c1y: y0 + dy / 3.0,
      c2x: x0 + 2.0 * dx / 3.0,
      c2y: y0 + 2.0 * dy / 3.0,
      x1: x1,
      y1: y1,
    ));
  }

  for (final int v in pathG.verbs) {
    switch (v) {
      case PathVerb.moveTo:
        if (curSegs.isNotEmpty) {
          subpaths.add((curSegs, false));
          curSegs = <({
            double x0,
            double y0,
            double c1x,
            double c1y,
            double c2x,
            double c2y,
            double x1,
            double y1
          })>[];
        }
        if (ci + 2 <= pathG.coordinates.length) {
          sx = px = pathG.coordinates[ci];
          sy = py = pathG.coordinates[ci + 1];
        }
        ci += 2;
      case PathVerb.lineTo:
        if (ci + 2 <= pathG.coordinates.length) {
          final double nx = pathG.coordinates[ci];
          final double ny = pathG.coordinates[ci + 1];
          addLineSeg(px, py, nx, ny);
          px = nx;
          py = ny;
        }
        ci += 2;
      case PathVerb.quadTo:
        if (ci + 4 <= pathG.coordinates.length) {
          final double qx = pathG.coordinates[ci];
          final double qy = pathG.coordinates[ci + 1];
          final double nx = pathG.coordinates[ci + 2];
          final double ny = pathG.coordinates[ci + 3];
          curSegs.add((
            x0: px,
            y0: py,
            c1x: px + 2.0 / 3.0 * (qx - px),
            c1y: py + 2.0 / 3.0 * (qy - py),
            c2x: nx + 2.0 / 3.0 * (qx - nx),
            c2y: ny + 2.0 / 3.0 * (qy - ny),
            x1: nx,
            y1: ny,
          ));
          px = nx;
          py = ny;
        }
        ci += 4;
      case PathVerb.cubicTo:
        if (ci + 6 <= pathG.coordinates.length) {
          final double c1x = pathG.coordinates[ci];
          final double c1y = pathG.coordinates[ci + 1];
          final double c2x = pathG.coordinates[ci + 2];
          final double c2y = pathG.coordinates[ci + 3];
          final double nx = pathG.coordinates[ci + 4];
          final double ny = pathG.coordinates[ci + 5];
          curSegs.add((
            x0: px,
            y0: py,
            c1x: c1x,
            c1y: c1y,
            c2x: c2x,
            c2y: c2y,
            x1: nx,
            y1: ny,
          ));
          px = nx;
          py = ny;
        }
        ci += 6;
      case PathVerb.close:
        addLineSeg(px, py, sx, sy);
        if (curSegs.isNotEmpty) {
          subpaths.add((curSegs, true));
          curSegs = <({
            double x0,
            double y0,
            double c1x,
            double c1y,
            double c2x,
            double c2y,
            double x1,
            double y1
          })>[];
        }
        px = sx;
        py = sy;
    }
  }
  if (curSegs.isNotEmpty) subpaths.add((curSegs, false));

  (double x, double y, double tx, double ty) evalSeg(
    ({
      double x0,
      double y0,
      double c1x,
      double c1y,
      double c2x,
      double c2y,
      double x1,
      double y1
    }) s,
    double t,
  ) {
    final double mt = 1.0 - t;
    final double x = mt * mt * mt * s.x0 +
        3 * mt * mt * t * s.c1x +
        3 * mt * t * t * s.c2x +
        t * t * t * s.x1;
    final double y = mt * mt * mt * s.y0 +
        3 * mt * mt * t * s.c1y +
        3 * mt * t * t * s.c2y +
        t * t * t * s.y1;
    double dx = 3 * mt * mt * (s.c1x - s.x0) +
        6 * mt * t * (s.c2x - s.c1x) +
        3 * t * t * (s.x1 - s.c2x);
    double dy = 3 * mt * mt * (s.c1y - s.y0) +
        6 * mt * t * (s.c2y - s.c1y) +
        3 * t * t * (s.y1 - s.c2y);
    double len = math.sqrt(dx * dx + dy * dy);
    if (len < 1e-6) {
      dx = s.x1 - s.x0;
      dy = s.y1 - s.y0;
      len = math.sqrt(dx * dx + dy * dy);
    }
    if (len < 1e-6) return (x, y, 1.0, 0.0);
    return (x, y, dx / len, dy / len);
  }

  final List<int> verbs = <int>[];
  final List<double> coords = <double>[];

  for (final (
        List<
            ({
              double x0,
              double y0,
              double c1x,
              double c1y,
              double c2x,
              double c2y,
              double x1,
              double y1
            })> segs,
        bool closed
      ) in subpaths) {
    if (segs.isEmpty) continue;
    final int nSegs = segs.length;

    // Determine polygon winding sign so positive `size` offsets match AE
    // (`-size` inward at corners, `+size` outward at odd ridges).
    double areaSign = 1.0;
    if (closed && nSegs >= 3) {
      final List<(double, double)> anchors = <(double, double)>[
        for (final s in segs) (s.x0, s.y0),
      ];
      areaSign = _polygonSignedArea(anchors) >= 0 ? 1.0 : -1.0;
    }

    // Store (px, py, handleX, handleY) for each emitted zig-zag vertex.
    final List<(double x, double y, double hx, double hy)> zigPts =
        <(double, double, double, double)>[];

    int dir = -1;
    for (int i = 0; i < nSegs; i++) {
      final seg = segs[i];
      final double segLen = math.sqrt(
        (seg.x1 - seg.x0) * (seg.x1 - seg.x0) +
            (seg.y1 - seg.y0) * (seg.y1 - seg.y0),
      );
      final double stepLen = segLen / segSub;
      final double handleMag = stepLen * 0.5;

      // Corner vertex at s = 0: average incoming & outgoing unit tangents.
      final (double ax, double ay, double outTx, double outTy) =
          evalSeg(seg, 0.0);
      double cornerTx = outTx, cornerTy = outTy;
      if (closed || i > 0) {
        final prevSeg = segs[(i - 1 + nSegs) % nSegs];
        final (_, _, double inTx, double inTy) = evalSeg(prevSeg, 1.0);
        final double sumX = inTx + outTx;
        final double sumY = inTy + outTy;
        final double sumLen = math.sqrt(sumX * sumX + sumY * sumY);
        if (sumLen > 1e-5) {
          cornerTx = sumX / sumLen;
          cornerTy = sumY / sumLen;
        }
      }
      final double cnx = areaSign * cornerTy;
      final double cny = -areaSign * cornerTx;
      zigPts.add((
        ax + cnx * size * dir,
        ay + cny * size * dir,
        cornerTx * handleMag,
        cornerTy * handleMag,
      ));
      dir = -dir;

      // Interior ridge points s = 1 .. ridgeCount
      for (int s = 1; s < segSub; s++) {
        final double t = s / segSub;
        final (double vx, double vy, double tx, double ty) = evalSeg(seg, t);
        final double nx = areaSign * ty;
        final double ny = -areaSign * tx;
        zigPts.add((
          vx + nx * size * dir,
          vy + ny * size * dir,
          tx * handleMag,
          ty * handleMag,
        ));
        dir = -dir;
      }
    }

    if (!closed) {
      final lastSeg = segs.last;
      final double segLen = math.sqrt(
        (lastSeg.x1 - lastSeg.x0) * (lastSeg.x1 - lastSeg.x0) +
            (lastSeg.y1 - lastSeg.y0) * (lastSeg.y1 - lastSeg.y0),
      );
      final double handleMag = (segLen / segSub) * 0.5;
      final (double ex, double ey, double tx, double ty) =
          evalSeg(lastSeg, 1.0);
      final double nx = areaSign * ty;
      final double ny = -areaSign * tx;
      zigPts.add((
        ex + nx * size * dir,
        ey + ny * size * dir,
        tx * handleMag,
        ty * handleMag,
      ));
    }

    if (zigPts.length < 2) continue;
    verbs.add(PathVerb.moveTo);
    coords.addAll(<double>[zigPts.first.$1, zigPts.first.$2]);
    if (pointType == 2) {
      final int m = zigPts.length;
      final int outSegs = closed ? m : m - 1;
      for (int i = 0; i < outSegs; i++) {
        final (double x0, double y0, double hx0, double hy0) = zigPts[i];
        final (double x1, double y1, double hx1, double hy1) =
            zigPts[(i + 1) % m];
        verbs.add(PathVerb.cubicTo);
        coords.addAll(<double>[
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
        verbs.add(PathVerb.lineTo);
        coords.addAll(<double>[zigPts[i].$1, zigPts[i].$2]);
      }
    }
    if (closed) verbs.add(PathVerb.close);
  }

  return IrGeometry(
    kind: GeometryKind.staticPath,
    fillRule: geom.fillRule,
    verbs: verbs,
    coordinates: coords,
  );
}

/// Applies Lottie Pucker & Bloat (`ty: "pb"`) to [geom].
IrGeometry applyPuckerBloatModifier(
  IrGeometry geom, {
  required double amountPercent,
}) {
  if (amountPercent.abs() < 1e-4) return geom;
  final IrGeometry pathG = (geom.kind == GeometryKind.staticPath ||
          geom.kind == GeometryKind.morphPath)
      ? geom
      : bakeParametricToPath(geom);
  final double factor = amountPercent / 100.0;

  // After Effects Pucker & Bloat transforms anchors and handles relative to
  // the path's anchor bounding-box center `((minX+maxX)/2, (minY+maxY)/2)`.
  double minX = double.infinity, minY = double.infinity;
  double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
  int count = 0;
  int ci = 0;
  void includePt(double x, double y) {
    if (x < minX) minX = x;
    if (y < minY) minY = y;
    if (x > maxX) maxX = x;
    if (y > maxY) maxY = y;
    count++;
  }

  for (final int v in pathG.verbs) {
    switch (v) {
      case PathVerb.moveTo:
      case PathVerb.lineTo:
        if (ci + 2 <= pathG.coordinates.length) {
          includePt(pathG.coordinates[ci], pathG.coordinates[ci + 1]);
        }
        ci += 2;
      case PathVerb.quadTo:
        if (ci + 4 <= pathG.coordinates.length) {
          includePt(pathG.coordinates[ci + 2], pathG.coordinates[ci + 3]);
        }
        ci += 4;
      case PathVerb.cubicTo:
        if (ci + 6 <= pathG.coordinates.length) {
          includePt(pathG.coordinates[ci + 4], pathG.coordinates[ci + 5]);
        }
        ci += 6;
      case PathVerb.close:
        break;
    }
  }
  if (count == 0) return pathG;
  final double cx = (minX + maxX) * 0.5;
  final double cy = (minY + maxY) * 0.5;

  (double, double) moveAnchor(double x, double y) =>
      (x + (cx - x) * factor, y + (cy - y) * factor);
  (double, double) moveHandle(double x, double y) =>
      (x - (cx - x) * factor, y - (cy - y) * factor);

  final List<int> verbs = <int>[];
  final List<double> coords = <double>[];
  double sx = 0.0, sy = 0.0;
  double px = 0.0, py = 0.0;
  ci = 0;
  for (final int v in pathG.verbs) {
    switch (v) {
      case PathVerb.moveTo:
        if (ci + 2 <= pathG.coordinates.length) {
          sx = px = pathG.coordinates[ci];
          sy = py = pathG.coordinates[ci + 1];
          final (double mx, double my) = moveAnchor(px, py);
          verbs.add(PathVerb.moveTo);
          coords.addAll(<double>[mx, my]);
        }
        ci += 2;
      case PathVerb.lineTo:
        if (ci + 2 <= pathG.coordinates.length) {
          final double nx = pathG.coordinates[ci];
          final double ny = pathG.coordinates[ci + 1];
          final (double c1x, double c1y) = moveHandle(px, py);
          final (double c2x, double c2y) = moveHandle(nx, ny);
          final (double ex, double ey) = moveAnchor(nx, ny);
          verbs.add(PathVerb.cubicTo);
          coords.addAll(<double>[c1x, c1y, c2x, c2y, ex, ey]);
          px = nx;
          py = ny;
        }
        ci += 2;
      case PathVerb.quadTo:
        if (ci + 4 <= pathG.coordinates.length) {
          final double qx = pathG.coordinates[ci];
          final double qy = pathG.coordinates[ci + 1];
          final double nx = pathG.coordinates[ci + 2];
          final double ny = pathG.coordinates[ci + 3];
          final (double c1x, double c1y) = moveHandle(
              px + 2.0 / 3.0 * (qx - px), py + 2.0 / 3.0 * (qy - py));
          final (double c2x, double c2y) = moveHandle(
              nx + 2.0 / 3.0 * (qx - nx), ny + 2.0 / 3.0 * (qy - ny));
          final (double ex, double ey) = moveAnchor(nx, ny);
          verbs.add(PathVerb.cubicTo);
          coords.addAll(<double>[c1x, c1y, c2x, c2y, ex, ey]);
          px = nx;
          py = ny;
        }
        ci += 4;
      case PathVerb.cubicTo:
        if (ci + 6 <= pathG.coordinates.length) {
          final (double c1x, double c1y) =
              moveHandle(pathG.coordinates[ci], pathG.coordinates[ci + 1]);
          final (double c2x, double c2y) =
              moveHandle(pathG.coordinates[ci + 2], pathG.coordinates[ci + 3]);
          px = pathG.coordinates[ci + 4];
          py = pathG.coordinates[ci + 5];
          final (double ex, double ey) = moveAnchor(px, py);
          verbs.add(PathVerb.cubicTo);
          coords.addAll(<double>[c1x, c1y, c2x, c2y, ex, ey]);
        }
        ci += 6;
      case PathVerb.close:
        // Emit the implicit closing segment as a puckered/bloated cubic curve
        // when the last vertex differs from the subpath start.
        if ((px - sx) * (px - sx) + (py - sy) * (py - sy) > 1e-6) {
          final (double c1x, double c1y) = moveHandle(px, py);
          final (double c2x, double c2y) = moveHandle(sx, sy);
          final (double ex, double ey) = moveAnchor(sx, sy);
          verbs.add(PathVerb.cubicTo);
          coords.addAll(<double>[c1x, c1y, c2x, c2y, ex, ey]);
        }
        px = sx;
        py = sy;
        verbs.add(PathVerb.close);
    }
  }
  return IrGeometry(
    kind: GeometryKind.staticPath,
    fillRule: geom.fillRule,
    verbs: verbs,
    coordinates: coords,
  );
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
  final double angleRad = angleDegrees * math.pi / 180.0;

  (double, double) twistPoint(double px, double py) {
    final double dx = px - centerX;
    final double dy = py - centerY;
    final double r = math.sqrt(dx * dx + dy * dy);
    final double th = angleRad * (r / maxR);
    final double cs = math.cos(th);
    final double sn = math.sin(th);
    return (centerX + cs * dx - sn * dy, centerY + sn * dx + cs * dy);
  }

  final List<int> verbs = <int>[];
  final List<double> coords = <double>[];
  for (final (List<(double, double)> poly, bool closed) in subpaths) {
    if (closed ? poly.length < 3 : poly.length < 2) continue;
    // Subdivide long edges so straight edges twist smoothly into spirals
    final List<(double, double)> dense = <(double, double)>[];
    final int edgeCount = closed ? poly.length : poly.length - 1;
    for (int i = 0; i < edgeCount; i++) {
      final (double x0, double y0) = poly[i];
      final (double x1, double y1) = poly[(i + 1) % poly.length];
      final double len =
          math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
      final int sub = (len / 6.0).ceil().clamp(1, 16);
      for (int s = 0; s < sub; s++) {
        final double t = s / sub;
        dense.add(twistPoint(x0 + (x1 - x0) * t, y0 + (y1 - y0) * t));
      }
    }
    if (!closed) {
      dense.add(twistPoint(poly.last.$1, poly.last.$2));
    }
    if (dense.length < 2) continue;
    verbs.add(PathVerb.moveTo);
    coords.addAll(<double>[dense.first.$1, dense.first.$2]);
    for (int i = 1; i < dense.length; i++) {
      verbs.add(PathVerb.lineTo);
      coords.addAll(<double>[dense[i].$1, dense[i].$2]);
    }
    if (closed) {
      verbs.add(PathVerb.close);
    }
  }
  return IrGeometry(
    kind: GeometryKind.staticPath,
    fillRule: geom.fillRule,
    verbs: verbs,
    coordinates: coords,
  );
}
