// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Baseline runtime XML + SMIL Animated SVG interpreter used for apples-to-
/// apples benchmarking against pre-compiled `.vanim` execution.
///
/// Represents the conventional runtime-interpreted approach: parses XML DOM
/// with `package:xml`, resolves CSS/attributes, parses SVG path strings, and
/// evaluates SMIL animation elements on the fly during rendering.
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:vector_animations_compiler/vector_animations_compiler.dart';
import 'package:xml/xml.dart';

/// Baseline runtime XML+SMIL SVG player that parses the XML DOM directly at
/// load time and evaluates SMIL tags during each `paint` pass.
final class XmlSvgSmilBaseline {
  XmlSvgSmilBaseline._(this.document, this.width, this.height, this.durationSec);

  /// Parsed XML DOM kept in memory (typical of runtime SVG interpreters).
  final XmlDocument document;

  /// Viewbox width.
  final double width;

  /// Viewbox height.
  final double height;

  /// Total animation cycle duration in seconds.
  final double durationSec;

  /// Parses [svgSource] at runtime into an XML DOM.
  factory XmlSvgSmilBaseline.parse(String svgSource) {
    final XmlDocument doc = XmlDocument.parse(svgSource);
    final XmlElement root = doc.rootElement;
    final double w = double.tryParse(root.getAttribute('width') ?? '') ?? 512.0;
    final double h = double.tryParse(root.getAttribute('height') ?? '') ?? 512.0;
    return XmlSvgSmilBaseline._(doc, w, h, 3.0);
  }

  /// Evaluates and paints the XML DOM directly onto [canvas] at normalized
  /// [progress] in `[0.0, 1.0]`.
  void paint(ui.Canvas canvas, double progress) {
    final XmlElement root = document.rootElement;
    final Map<String, XmlElement> defsById = <String, XmlElement>{};
    for (final XmlElement el in root.descendants.whereType<XmlElement>()) {
      final String? id = el.getAttribute('id');
      if (id != null) defsById[id] = el;
    }
    _drawChildren(canvas, root, progress, defsById);
  }

  void _drawChildren(
    ui.Canvas canvas,
    XmlElement parent,
    double t,
    Map<String, XmlElement> defsById,
  ) {
    for (final XmlElement el in parent.childElements) {
      final String tag = el.name.local;
      if (tag == 'defs' || tag == 'animate' || tag == 'animateTransform' || tag == 'animateMotion') {
        continue;
      }
      if (el.getAttribute('visibility') == 'hidden' ||
          el.getAttribute('display') == 'none') {
        continue;
      }

      canvas.save();
      final double op = double.tryParse(el.getAttribute('opacity') ?? '') ?? 1.0;
      if (op < 0.999) {
        canvas.saveLayer(
          null,
          ui.Paint()..color = ui.Color.fromARGB((op * 255).round(), 255, 255, 255),
        );
      }

      // Parse static transform string each frame (unoptimized baseline)
      final Affine2D tf = parseSvgTransform(el.getAttribute('transform'));
      if (!tf.isIdentity) {
        canvas.transform(
          Float64List.fromList(<double>[
            tf.a, tf.b, 0, 0,
            tf.c, tf.d, 0, 0,
            0, 0, 1, 0,
            tf.tx, tf.ty, 0, 1,
          ]),
        );
      }

      // Evaluate child SMIL elements on the fly
      double? animR;
      String? animD;
      int? animFill;
      for (final XmlElement smil in el.childElements) {
        if (smil.name.local == 'animateTransform' &&
            smil.getAttribute('type') == 'rotate') {
          final List<double> from = _nums(smil.getAttribute('from') ?? '0');
          final List<double> to = _nums(smil.getAttribute('to') ?? '360');
          final double deg = (from.isNotEmpty ? from[0] : 0) +
              ((to.isNotEmpty ? to[0] : 360) - (from.isNotEmpty ? from[0] : 0)) * t;
          if (from.length >= 3) {
            canvas.translate(from[1], from[2]);
            canvas.rotate(deg * math.pi / 180.0);
            canvas.translate(-from[1], -from[2]);
          } else {
            canvas.rotate(deg * math.pi / 180.0);
          }
        } else if (smil.name.local == 'animateMotion') {
          final XmlElement? mpath = smil.childElements
              .where((XmlElement c) => c.name.local == 'mpath')
              .firstOrNull;
          final String? href = mpath?.getAttribute('href');
          final String? refD = href != null && href.startsWith('#')
              ? defsById[href.substring(1)]?.getAttribute('d')
              : smil.getAttribute('path');
          if (refD != null) {
            final ui.Path p = _buildUiPath(refD);
            final List<ui.PathMetric> ms = p.computeMetrics().toList();
            if (ms.isNotEmpty) {
              final ui.Tangent? tan = ms.first.getTangentForOffset(ms.first.length * t);
              if (tan != null) {
                canvas.translate(tan.position.dx, tan.position.dy);
              }
            }
          }
        } else if (smil.name.local == 'animate') {
          final String attr = smil.getAttribute('attributeName') ?? '';
          final List<String> vals = (smil.getAttribute('values') ?? '')
              .split(';')
              .map((String s) => s.trim())
              .where((String s) => s.isNotEmpty)
              .toList();
          if (vals.length >= 2) {
            final int seg = (t * (vals.length - 1)).floor().clamp(0, vals.length - 2);
            final double localT = (t * (vals.length - 1)) - seg;
            if (attr == 'r') {
              final double a = double.tryParse(vals[seg]) ?? 10;
              final double b = double.tryParse(vals[seg + 1]) ?? 10;
              animR = a + (b - a) * localT;
            } else if (attr == 'd') {
              animD = vals[seg];
            } else if (attr == 'fill') {
              animFill = parseCssColor(vals[seg]);
            }
          }
        }
      }

      if (tag == 'g') {
        _drawChildren(canvas, el, t, defsById);
      } else {
        final ui.Path? path = _elementToPath(el, animR: animR, animD: animD);
        if (path != null) {
          final String? fillRaw = el.getAttribute('fill');
          if (fillRaw != 'none') {
            final int col = animFill ?? parseCssColor(fillRaw) ?? 0xFF3A506B;
            canvas.drawPath(path, ui.Paint()..color = ui.Color(col));
          }
          final String? strokeRaw = el.getAttribute('stroke');
          if (strokeRaw != null && strokeRaw != 'none') {
            final int scol = parseCssColor(strokeRaw) ?? 0xFFFFFFFF;
            final double sw = double.tryParse(el.getAttribute('stroke-width') ?? '') ?? 1.0;
            canvas.drawPath(
              path,
              ui.Paint()
                ..style = ui.PaintingStyle.stroke
                ..strokeWidth = sw
                ..color = ui.Color(scol),
            );
          }
        }
      }

      if (op < 0.999) canvas.restore();
      canvas.restore();
    }
  }

  ui.Path? _elementToPath(XmlElement el, {double? animR, String? animD}) {
    switch (el.name.local) {
      case 'rect':
        final double x = double.tryParse(el.getAttribute('x') ?? '') ?? 0;
        final double y = double.tryParse(el.getAttribute('y') ?? '') ?? 0;
        final double w = double.tryParse(el.getAttribute('width') ?? '') ?? 0;
        final double h = double.tryParse(el.getAttribute('height') ?? '') ?? 0;
        final double rx = double.tryParse(el.getAttribute('rx') ?? '') ?? 0;
        return ui.Path()
          ..addRRect(ui.RRect.fromRectXY(ui.Rect.fromLTWH(x, y, w, h), rx, rx));
      case 'circle':
        final double cx = double.tryParse(el.getAttribute('cx') ?? '') ?? 0;
        final double cy = double.tryParse(el.getAttribute('cy') ?? '') ?? 0;
        final double r = animR ?? (double.tryParse(el.getAttribute('r') ?? '') ?? 0);
        return ui.Path()
          ..addOval(ui.Rect.fromCircle(center: ui.Offset(cx, cy), radius: r));
      case 'path':
        return _buildUiPath(animD ?? (el.getAttribute('d') ?? ''));
      case 'polygon':
        final List<double> pts = _nums(el.getAttribute('points') ?? '');
        if (pts.length < 4) return null;
        final ui.Path p = ui.Path()..moveTo(pts[0], pts[1]);
        for (int i = 2; i + 1 < pts.length; i += 2) {
          p.lineTo(pts[i], pts[i + 1]);
        }
        return p..close();
      default:
        return null;
    }
  }

  ui.Path _buildUiPath(String d) {
    final (List<int> verbs, List<double> coords) = parseSvgPathData(d);
    final ui.Path path = ui.Path();
    int ci = 0;
    for (final int v in verbs) {
      switch (v) {
        case PathVerb.moveTo:
          path.moveTo(coords[ci], coords[ci + 1]);
          ci += 2;
        case PathVerb.lineTo:
          path.lineTo(coords[ci], coords[ci + 1]);
          ci += 2;
        case PathVerb.quadTo:
          path.quadraticBezierTo(coords[ci], coords[ci + 1], coords[ci + 2], coords[ci + 3]);
          ci += 4;
        case PathVerb.cubicTo:
          path.cubicTo(
            coords[ci], coords[ci + 1], coords[ci + 2], coords[ci + 3], coords[ci + 4], coords[ci + 5],
          );
          ci += 6;
        case PathVerb.close:
          path.close();
      }
    }
    return path;
  }

  static List<double> _nums(String s) =>
      RegExp(r'[-+]?(?:\d+\.?\d*|\.\d+)').allMatches(s).map((RegExpMatch m) => double.parse(m.group(0)!)).toList();
}
