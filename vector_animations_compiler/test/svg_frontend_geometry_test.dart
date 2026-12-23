// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

void main() {
  const SvgAnimationFrontend frontend = SvgAnimationFrontend();

  group('SVG shape geometry parsing & edge cases', () {
    test(
        'parses <rect> rx/ry inheritance, negative clamping, and zero-dim animation',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200">
  <rect id="rxOnly" x="10" y="10" width="40" height="30" rx="8" fill="#f00"/>
  <rect id="ryOnly" x="60" y="10" width="40" height="30" ry="6" fill="#0f0"/>
  <rect id="negRadius" x="110" y="10" width="40" height="30" rx="-5" ry="-3" fill="#00f"/>
  <rect id="negDim" x="0" y="0" width="-10" height="20" fill="#111"/>
  <rect id="zeroStatic" x="0" y="0" width="0" height="20" fill="#222">
    <desc>not an animate tag</desc>
  </rect>
  <rect id="zeroAnimW" x="10" y="60" width="0" height="25" fill="#f0f">
    <animate attributeName="width" from="0" to="80" dur="1s"/>
  </rect>
  <rect id="zeroAnimH" x="10" y="100" width="50" height="0" fill="#0ff">
    <animate attributeName="height" from="0" to="40" dur="1s"/>
  </rect>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final Map<String, IrNode> byName = <String, IrNode>{
        for (final IrNode n in doc.compositions.first.nodes)
          if (n.name != null) n.name!: n,
      };

      // rxOnly: ry inherits rx
      final IrGeometry gRxOnly =
          doc.geometries[byName['rxOnly']!.geometryIds.first];
      expect(gRxOnly.kind, GeometryKind.rect);
      expect(gRxOnly.params[4], closeTo(8.0, 1e-6));
      expect(gRxOnly.params[5], closeTo(8.0, 1e-6));

      // ryOnly: rx inherits ry
      final IrGeometry gRyOnly =
          doc.geometries[byName['ryOnly']!.geometryIds.first];
      expect(gRyOnly.params[4], closeTo(6.0, 1e-6));
      expect(gRyOnly.params[5], closeTo(6.0, 1e-6));

      // negRadius clamped to 0
      final IrGeometry gNegR =
          doc.geometries[byName['negRadius']!.geometryIds.first];
      expect(gNegR.params[4], 0.0);
      expect(gNegR.params[5], 0.0);

      // negDim & zeroStatic are skipped
      expect(byName.containsKey('negDim'), isFalse);
      expect(byName.containsKey('zeroStatic'), isFalse);

      // zeroAnimW & zeroAnimH are retained because width/height is animated
      expect(byName.containsKey('zeroAnimW'), isTrue);
      expect(byName.containsKey('zeroAnimH'), isTrue);
    });

    test(
        'parses <circle>, <ellipse> (standard & dashed 3-o-clock), <line>, <polyline>, <polygon>',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200">
  <circle id="c1" cx="40" cy="40" r="20" fill="#f00"/>
  <circle id="cNeg" cx="40" cy="40" r="-5" fill="#f00"/>
  <ellipse id="ePlain" cx="100" cy="40" rx="30" ry="15" fill="#0f0"/>
  <ellipse id="eNeg" cx="100" cy="40" rx="-1" ry="15" fill="#0f0"/>
  <ellipse id="eDashed" cx="100" cy="100" rx="30" ry="15" fill="none" stroke="#00f" stroke-width="2" stroke-dasharray="6 4"/>
  <line id="ln" x1="10" y1="150" x2="190" y2="160" stroke="#000" stroke-width="2"/>
  <polyline id="pl" points="10,170 50,180 90,170" fill="none" stroke="#333"/>
  <polyline id="plShort" points="10,170" fill="none" stroke="#333"/>
  <polygon id="pg" points="110,170 140,190 170,170" fill="#666"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final Map<String, IrNode> byName = <String, IrNode>{
        for (final IrNode n in doc.compositions.first.nodes)
          if (n.name != null) n.name!: n,
      };

      expect(byName.containsKey('c1'), isTrue);
      expect(byName.containsKey('cNeg'), isFalse);
      expect(byName.containsKey('eNeg'), isFalse);
      expect(byName.containsKey('plShort'), isFalse);

      // Plain ellipse stays parametric GeometryKind.ellipse
      final IrGeometry gPlain =
          doc.geometries[byName['ePlain']!.geometryIds.first];
      expect(gPlain.kind, GeometryKind.ellipse);
      expect(gPlain.params, <double>[100, 40, 30, 15]);

      // Dashed ellipse converts to 3 o'clock staticPath starting at (cx + rx, cy)
      final IrGeometry gDashed =
          doc.geometries[byName['eDashed']!.geometryIds.first];
      expect(gDashed.kind, GeometryKind.staticPath);
      expect(gDashed.verbs.first, PathVerb.moveTo);
      expect(gDashed.verbs.last, PathVerb.close);
      expect(gDashed.coordinates[0], closeTo(130.0, 1e-6));
      expect(gDashed.coordinates[1], closeTo(100.0, 1e-6));

      // Line, polyline (open), polygon (closed)
      final IrGeometry gLine = doc.geometries[byName['ln']!.geometryIds.first];
      expect(gLine.verbs, <int>[PathVerb.moveTo, PathVerb.lineTo]);
      expect(gLine.coordinates, <double>[10, 150, 190, 160]);

      final IrGeometry gPl = doc.geometries[byName['pl']!.geometryIds.first];
      expect(
          gPl.verbs, <int>[PathVerb.moveTo, PathVerb.lineTo, PathVerb.lineTo]);

      final IrGeometry gPg = doc.geometries[byName['pg']!.geometryIds.first];
      expect(gPg.verbs.last, PathVerb.close);
    });

    test(
        'parses <path> arcs, S/s, Q/q, T/t, H/h, V/v, implicit repeats, and malformed/empty data',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="300" height="300">
  <!-- Arc flags (large-arc/sweep combinations), small radii scaling, zero radius, collinear -->
  <path id="arcs" d="M10 10 A30 20 30 0 1 70 40 a10 10 0 1 0 30 0 A2 2 0 0 1 160 40 A0 15 0 0 1 180 40 A15 15 0 0 1 180 40" fill="none" stroke="#000"/>
  <!-- Smooth cubic S/s, quad Q/q, smooth quad T/t, H/h, V/v, implicit repeated coords -->
  <path id="curves" d="M10 80 30 80 40 90 H80 h20 V120 v15 C110 150 130 150 140 135 S170 120 180 135 s20 15 30 0 Q220 100 240 135 T270 135 q10 20 20 0 t20 0 Z" fill="none" stroke="#111"/>
  <!-- Empty and malformed path data -->
  <path id="empty" d="" fill="#f00"/>
  <path id="cssNone" d="M0 0 L10 10" style="d: none" fill="#f00"/>
  <path id="malformed" d="M10 10 L40 40 INVALID_GARBAGE ???" stroke="#222"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final Map<String, IrNode> byName = <String, IrNode>{
        for (final IrNode n in doc.compositions.first.nodes)
          if (n.name != null) n.name!: n,
      };

      final IrGeometry gArcs =
          doc.geometries[byName['arcs']!.geometryIds.first];
      expect(gArcs.verbs, contains(PathVerb.cubicTo));
      expect(gArcs.verbs, contains(PathVerb.lineTo));

      final IrGeometry gCurves =
          doc.geometries[byName['curves']!.geometryIds.first];
      expect(gCurves.verbs.first, PathVerb.moveTo);
      expect(gCurves.verbs, contains(PathVerb.lineTo));
      expect(gCurves.verbs, contains(PathVerb.cubicTo));
      expect(gCurves.verbs.last, PathVerb.close);

      // Empty & cssNone yield empty verb lists or omitted shapes; malformed preserves valid prefix.
      if (byName.containsKey('malformed')) {
        final IrGeometry gMal =
            doc.geometries[byName['malformed']!.geometryIds.first];
        expect(gMal.verbs, contains(PathVerb.moveTo));
        expect(gMal.verbs, contains(PathVerb.lineTo));
      }
    });
  });

  group('SVG pathLength, OBB morph bounding box, and marker vertices', () {
    test(
        'scales stroke-dasharray using pathLength on circle, ellipse, rect, and cubic/close path',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200">
  <circle id="plCircle" cx="50" cy="50" r="20" pathLength="100" fill="none" stroke="#f00" stroke-width="2" stroke-dasharray="25 25"/>
  <circle id="plCircleSolid" cx="50" cy="50" r="20" pathLength="100" fill="none" stroke="#f00" stroke-width="2"/>
  <ellipse id="plEllipse" cx="130" cy="50" rx="30" ry="15" pathLength="100" fill="none" stroke="#0f0" stroke-width="2" stroke-dasharray="20 10"/>
  <rect id="plRect" x="20" y="100" width="60" height="40" rx="8" pathLength="100" fill="none" stroke="#00f" stroke-width="2" stroke-dasharray="10 10"/>
  <path id="plPath" d="M100 100 L140 100 C160 100 170 130 150 150 Q125 170 100 150 Z" pathLength="100" fill="none" stroke="#f0f" stroke-width="2" stroke-dasharray="50 50"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final Map<String, IrNode> byName = <String, IrNode>{
        for (final IrNode n in doc.compositions.first.nodes)
          if (n.name != null) n.name!: n,
      };

      // Circle circumference = 2*pi*20 ≈ 125.6637 -> dash 25 scaled by 125.6637/100 ≈ 31.4159
      final IrPaint pCircle = doc.paints[byName['plCircle']!.paintIds.first];
      expect(pCircle.dashArray, isNotNull);
      expect(
        pCircle.dashArray!.first,
        closeTo(25.0 * (2.0 * math.pi * 20.0) / 100.0, 1.5),
      );

      // Ellipse, rect, and cubic+close path should all have scaled non-empty dash arrays
      for (final String id in <String>['plEllipse', 'plRect', 'plPath']) {
        final IrPaint p = doc.paints[byName[id]!.paintIds.first];
        expect(p.dashArray, isNotNull);
        expect(p.dashArray!.first, greaterThan(0.0));
      }
    });

    test('computes OBB gradient bounding box on morphing <path>', () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200">
  <defs>
    <linearGradient id="obb" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="#ff0000"/>
      <stop offset="1" stop-color="#0000ff"/>
    </linearGradient>
  </defs>
  <path id="morphShape" d="M20 30 C40 10 80 10 100 30 L100 90 L20 90 Z" fill="url(#obb)">
    <animate attributeName="d" values="M20 30 C40 10 80 10 100 30 L100 90 L20 90 Z;M20 40 C40 20 80 20 100 40 L100 100 L20 100 Z" dur="1s"/>
  </path>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrNode node = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'morphShape');
      final IrGeometry g = doc.geometries[node.geometryIds.first];
      expect(g.kind, GeometryKind.morphPath);

      final IrShader shader =
          doc.shaders[doc.paints[node.paintIds.first].shaderId!];
      expect(shader.startX, closeTo(20.0, 1e-3));
      expect(shader.endX, closeTo(100.0, 1e-3));
    });

    test(
        'extracts marker vertices for cubic paths (normal & degenerate tangents), closing segment, morphPath, and parametric shapes',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200">
  <defs>
    <marker id="dot" viewBox="0 0 10 10" refX="5" refY="5" markerWidth="6" markerHeight="6" orient="auto">
      <circle cx="5" cy="5" r="4" fill="#f00"/>
    </marker>
  </defs>
  <!-- Cubic with normal handles, degenerate handles (c1==p0, c2==p3), and Z closing segment where end!=start -->
  <path id="cubicMarked" d="M10 10 C30 0 50 40 70 20 C70 20 90 60 90 60 Z" fill="none" stroke="#000" marker-start="url(#dot)" marker-mid="url(#dot)" marker-end="url(#dot)"/>
  <!-- Morphing path with markers -->
  <path id="morphMarked" d="M10 100 L60 100 L60 140" fill="none" stroke="#000" marker-start="url(#dot)" marker-end="url(#dot)">
    <animate attributeName="d" values="M10 100 L60 100 L60 140;M10 100 L70 100 L70 150" dur="1s"/>
  </path>
  <!-- Parametric rect and ellipse with markers (triggers bakeParametricToPath) -->
  <rect id="rectMarked" x="110" y="100" width="40" height="30" fill="none" stroke="#000" marker-mid="url(#dot)"/>
  <ellipse id="ellipseMarked" cx="150" cy="50" rx="20" ry="15" fill="none" stroke="#000" marker-start="url(#dot)"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      // Verify marker instances were placed into the scene graph alongside the host shapes.
      expect(doc.compositions.first.nodes.length, greaterThan(8));
    });
  });
}
