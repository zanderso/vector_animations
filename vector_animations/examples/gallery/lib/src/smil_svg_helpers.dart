// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Shared internal helpers for XML/SMIL SVG parsing and path construction
/// across `smil_svg_snapshot.dart` and `xml_svg_baseline.dart`.
library;

import 'dart:ui' as ui;

import 'package:vector_animations_compiler/vector_animations_compiler.dart';
import 'package:xml/xml.dart';

final RegExp _kNumberPattern = RegExp(r'[-+]?(?:\d+\.?\d*|\.\d+)');

/// Indexes all descendant [XmlElement]s with an `id` attribute under [root].
Map<String, XmlElement> indexXmlElementsById(XmlElement root) {
  final Map<String, XmlElement> byId = <String, XmlElement>{};
  for (final XmlElement el in root.descendants.whereType<XmlElement>()) {
    final String? id = el.getAttribute('id');
    if (id != null) byId[id] = el;
  }
  return byId;
}

/// Parses all floating-point numbers embedded in [raw].
List<double> parseSvgNumberList(String raw) => _kNumberPattern
    .allMatches(raw)
    .map((RegExpMatch m) => double.parse(m.group(0)!))
    .toList();

/// Splits a semicolon-delimited SMIL `values` attribute into trimmed,
/// non-empty entries.
List<String> parseSemicolonValues(String raw) => raw
    .split(';')
    .map((String s) => s.trim())
    .where((String s) => s.isNotEmpty)
    .toList();

/// Resolves the SVG path `d` string for an `<animateMotion>` element from
/// either its `<mpath href="#id">` child or its `path` attribute.
String? resolveAnimateMotionPathD(
  XmlElement smil,
  Map<String, XmlElement> byId,
) {
  final XmlElement? mpath = smil.childElements
      .where((XmlElement c) => c.name.local == 'mpath')
      .firstOrNull;
  final String? href = mpath?.getAttribute('href');
  if (href != null && href.startsWith('#')) {
    return byId[href.substring(1)]?.getAttribute('d');
  }
  return smil.getAttribute('path');
}

/// Converts an SVG path `d` attribute string into a Flutter [ui.Path].
ui.Path buildSvgUiPath(String d) {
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
        path.quadraticBezierTo(
          coords[ci],
          coords[ci + 1],
          coords[ci + 2],
          coords[ci + 3],
        );
        ci += 4;
      case PathVerb.cubicTo:
        path.cubicTo(
          coords[ci],
          coords[ci + 1],
          coords[ci + 2],
          coords[ci + 3],
          coords[ci + 4],
          coords[ci + 5],
        );
        ci += 6;
      case PathVerb.close:
        path.close();
    }
  }
  return path;
}
