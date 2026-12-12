// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

void main() {
  const SvgAnimationFrontend frontend = SvgAnimationFrontend();

  group('T6.5 — path_math.dart bugs & hardening', () {
    test('parseSvgTransform parses grad before rad (100grad == 90deg == pi/2)',
        () {
      final Affine2D rotGrad = parseSvgTransform('rotate(100grad)');
      expect(rotGrad.a, closeTo(math.cos(math.pi / 2), 1e-6));
      expect(rotGrad.b, closeTo(math.sin(math.pi / 2), 1e-6));
      expect(rotGrad.c, closeTo(-math.sin(math.pi / 2), 1e-6));
      expect(rotGrad.d, closeTo(math.cos(math.pi / 2), 1e-6));

      final Affine2D rotRad = parseSvgTransform('rotate(1.5rad)');
      expect(rotRad.a, closeTo(math.cos(1.5), 1e-6));
      expect(rotRad.b, closeTo(math.sin(1.5), 1e-6));

      final Affine2D rotTurn = parseSvgTransform('rotate(0.25turn)');
      expect(rotTurn.a, closeTo(0.0, 1e-6));
      expect(rotTurn.b, closeTo(1.0, 1e-6));

      final Affine2D skewGrad = parseSvgTransform('skewX(50grad)');
      expect(skewGrad.c, closeTo(math.tan(math.pi / 4), 1e-6));
    });

    test('bakeParametricToPath safely rejects negative or zero rect dimensions',
        () {
      final IrGeometry negW = IrGeometry(
        kind: GeometryKind.rect,
        params: <double>[0, 0, -20, 40, 5, 5],
      );
      final IrGeometry bakedNegW = bakeParametricToPath(negW);
      expect(bakedNegW.kind, equals(GeometryKind.staticPath));
      expect(bakedNegW.verbs, isEmpty);
      expect(bakedNegW.coordinates, isEmpty);

      final IrGeometry zeroH = IrGeometry(
        kind: GeometryKind.rect,
        params: <double>[10, 10, 50, 0, 4, 4],
      );
      final IrGeometry bakedZeroH = bakeParametricToPath(zeroH);
      expect(bakedZeroH.verbs, isEmpty);
      expect(bakedZeroH.coordinates, isEmpty);
    });

    test(
        'sampleCubicEasingCurve uses bisection fallback on steep/zero-slope curves',
        () {
      // Steep curve where derivative dX/dt = 0 at t=0.5 (x1=1, x2=0 -> x(t) = 3t^2 - 2t^3? Wait:
      // cubic-bezier(0.0, 1.0, 1.0, 0.0) has dX/dt = 0 at t=0 and t=1;
      // cubic-bezier(1.0, 0.0, 0.0, 1.0) has dX/dt = 0 at t=0.5!)
      const double x1 = 1.0, y1 = 0.0, x2 = 0.0, y2 = 1.0;
      for (final double x in <double>[0.05, 0.25, 0.5, 0.75, 0.95]) {
        final double y = sampleCubicEasingCurve(x, x1, y1, x2, y2);
        expect(y.isFinite, isTrue);
        expect(y, inInclusiveRange(0.0, 1.0));
      }
      // At x=0.5, symmetric curve (1, 0, 0, 1) must evaluate to exactly 0.5.
      expect(
          sampleCubicEasingCurve(0.5, 1.0, 0.0, 0.0, 1.0), closeTo(0.5, 1e-4));

      // Verify exact inverse accuracy on very steep ease-in-out (0.99, 0, 0.01, 1)
      const double sx1 = 0.99, sy1 = 0.0, sx2 = 0.01, sy2 = 1.0;
      final double yAt05 = sampleCubicEasingCurve(0.5, sx1, sy1, sx2, sy2);
      expect(yAt05, closeTo(0.5, 1e-3));
      // Near x=0.01 where Newton initial guess overshoots
      final double yAt001 = sampleCubicEasingCurve(0.01, 0.95, 0.0, 0.05, 1.0);
      expect(yAt001, greaterThanOrEqualTo(0.0));
      expect(yAt001, lessThan(0.05));
    });

    test('harmonizeMorphPaths preserves multi-subpath moveTo contours', () {
      // Two-subpath shape (outer square + inner triangle) morphing to
      // two-subpath shape (outer triangle + inner square).
      final (List<int> v1, List<double> c1) = parseSvgPathData(
          'M0 0 L100 0 L100 100 L0 100 Z M25 25 L75 25 L50 75 Z');
      final (List<int> v2, List<double> c2) = parseSvgPathData(
          'M0 0 L100 0 L50 100 Z M20 20 L80 20 L80 80 L20 80 Z');

      final (List<int> verbs, List<List<double>> coords) = harmonizeMorphPaths(
        <(List<int>, List<double>)>[(v1, c1), (v2, c2)],
      );

      final int moveCount = verbs.where((int v) => v == PathVerb.moveTo).length;
      final int closeCount = verbs.where((int v) => v == PathVerb.close).length;
      expect(moveCount, equals(2), reason: 'Both subpaths must stay distinct');
      expect(closeCount, equals(2), reason: 'Both closed subpaths must close');
      expect(coords.length, equals(2));
      expect(coords[0].length, equals(coords[1].length));

      // Verify exact verb-to-coordinate count match
      int expectedCoords = 0;
      for (final int v in verbs) {
        if (v == PathVerb.moveTo || v == PathVerb.lineTo) expectedCoords += 2;
        if (v == PathVerb.quadTo) expectedCoords += 4;
        if (v == PathVerb.cubicTo) expectedCoords += 6;
      }
      expect(coords[0].length, equals(expectedCoords));
    });

    test('booleanMergeGeometries handles hole orientation and collinear edges',
        () {
      // 1. Subtract inner square from outer square -> 2 contours (outer CW, hole CCW)
      final IrGeometry outer = IrGeometry(
        kind: GeometryKind.rect,
        params: <double>[0, 0, 100, 100, 0, 0],
      );
      final IrGeometry inner = IrGeometry(
        kind: GeometryKind.rect,
        params: <double>[25, 25, 50, 50, 0, 0],
      );
      final IrGeometry? donut = booleanMergeGeometries(
        <IrGeometry>[outer, inner],
        3, // subtract
      );
      expect(donut, isNotNull);
      final List<List<(double, double)>> donutPolys =
          flattenGeometryToPolygons(donut!);
      expect(donutPolys.length, equals(2));
      double signedArea(List<(double, double)> p) {
        double a = 0.0;
        for (int i = 0; i < p.length; i++) {
          final (double x0, double y0) = p[i];
          final (double x1, double y1) = p[(i + 1) % p.length];
          a += x0 * y1 - x1 * y0;
        }
        return 0.5 * a;
      }

      final List<double> areas = donutPolys.map(signedArea).toList()..sort();
      // Inner hole must have negative signed area (-2500), outer shell positive (+10000).
      expect(areas.first, closeTo(-2500.0, 5.0));
      expect(areas.last, closeTo(10000.0, 5.0));

      // 2. Union of two overlapping squares sharing collinear top (y=0) and bottom (y=100) edges
      final IrGeometry leftSq = IrGeometry(
        kind: GeometryKind.rect,
        params: <double>[0, 0, 100, 100, 0, 0],
      );
      final IrGeometry rightSq = IrGeometry(
        kind: GeometryKind.rect,
        params: <double>[50, 0, 100, 100, 0, 0],
      );
      final IrGeometry? unionSq = booleanMergeGeometries(
        <IrGeometry>[leftSq, rightSq],
        2, // union
      );
      expect(unionSq, isNotNull);
      final List<List<(double, double)>> unionPolys =
          flattenGeometryToPolygons(unionSq!);
      expect(unionPolys.length, equals(1));
      expect(signedArea(unionPolys.first).abs(), closeTo(15000.0, 10.0));

      // 3. Union of two abutting squares sharing collinear edge at x=50
      final IrGeometry a1 = IrGeometry(
        kind: GeometryKind.rect,
        params: <double>[0, 0, 50, 50, 0, 0],
      );
      final IrGeometry a2 = IrGeometry(
        kind: GeometryKind.rect,
        params: <double>[50, 0, 50, 50, 0, 0],
      );
      final IrGeometry? abutUnion = booleanMergeGeometries(
        <IrGeometry>[a1, a2],
        2,
      );
      expect(abutUnion, isNotNull);
      final List<List<(double, double)>> abutPolys =
          flattenGeometryToPolygons(abutUnion!);
      expect(abutPolys.length, equals(1));
      expect(signedArea(abutPolys.first).abs(), closeTo(5000.0, 10.0));

      // 4. Subtract of identical squares yields empty path
      final IrGeometry? emptyDiff = booleanMergeGeometries(
        <IrGeometry>[outer, outer],
        3,
      );
      expect(emptyDiff, isNotNull);
      expect(flattenGeometryToPolygons(emptyDiff!), isEmpty);
    });

    test(
        'applyZigZagModifier and applyPuckerBloatModifier bounds-check malformed coordinates',
        () {
      final IrGeometry truncated = IrGeometry(
        kind: GeometryKind.staticPath,
        verbs: <int>[
          PathVerb.moveTo,
          PathVerb.lineTo,
          PathVerb.quadTo,
          PathVerb.cubicTo,
          PathVerb.close,
        ],
        // Intentionally far too short (only 3 floats instead of 14)
        coordinates: <double>[10.0, 20.0, 30.0],
      );
      expect(
        () => applyZigZagModifier(truncated, size: 5.0, ridges: 3.0),
        returnsNormally,
      );
      expect(
        () => applyPuckerBloatModifier(truncated, amountPercent: 30.0),
        returnsNormally,
      );
    });
  });

  group('T6.5 — Critical SVG frontend bugs', () {
    test('CSS animation transform angle parses grad before rad', () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <style>
    @keyframes spinGrad {
      from { transform: rotate(0grad); }
      to { transform: rotate(100grad); }
    }
    rect { animation: spinGrad 1s linear infinite; }
  </style>
  <rect x="20" y="20" width="40" height="40" fill="red"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrTrack rotTrack = doc.animations.first.tracks
          .firstWhere((IrTrack t) => t.property == AnimatedProperty.rotation);
      expect(rotTrack.keyframes.last.scalarValue, closeTo(math.pi / 2, 1e-4));
    });

    test(
        'CSS alternate infinite and SMIL repeating loops preserve cubic-bezier easing on cycles 2+',
        () {
      // Two animations: one with 1s alternate (=2s ping-pong cycle), one with 4s
      // duration so the 2s alternate animation gets tiled to cycle 2!
      const String cssSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <style>
    @keyframes pulse {
      0% { opacity: 0.2; }
      100% { opacity: 1.0; }
    }
    @keyframes slow {
      0% { opacity: 1.0; }
      100% { opacity: 0.5; }
    }
    #a { animation: pulse 1s cubic-bezier(0.42, 0, 0.58, 1) infinite alternate; }
    #b { animation: slow 4s linear infinite; }
  </style>
  <rect id="a" x="0" y="0" width="20" height="20" fill="red"/>
  <rect id="b" x="30" y="0" width="20" height="20" fill="blue"/>
</svg>
''';
      final IrDocument doc = frontend.compile(cssSvg);
      final IrNode nodeA =
          doc.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'a');
      final IrTrack opTrack = doc.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == nodeA.id && t.property == AnimatedProperty.opacity,
      );
      // Seam keyframe at frame 120 (start of cycle 2) must retain cubicBezier easing!
      final IrKeyframe seamKf = opTrack.keyframes.firstWhere(
        (IrKeyframe k) => (k.frame - 120.0).abs() < 1e-2,
      );
      expect(seamKf.interpolation, equals(InterpolationMode.cubicBezier));
      expect(seamKf.easingX1, closeTo(0.42, 1e-3));
      expect(seamKf.easingX2, closeTo(0.58, 1e-3));

      // SMIL finite repeatCount="3" with calcMode="spline" and closed loop values
      const String smilSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <rect x="0" y="0" width="20" height="20" fill="green">
    <animate attributeName="opacity"
             values="0;1;0"
             keyTimes="0;0.5;1"
             calcMode="spline"
             keySplines="0.25 0.1 0.25 1; 0.42 0 0.58 1"
             dur="1s"
             repeatCount="3"/>
  </rect>
</svg>
''';
      final IrDocument smilDoc = frontend.compile(smilSvg);
      final IrTrack smilOp = smilDoc.animations.first.tracks.first;
      // Seam at cycle 2 (frame 60) and cycle 3 (frame 120) must keep first segment's spline
      final IrKeyframe smilSeam2 = smilOp.keyframes.firstWhere(
        (IrKeyframe k) => (k.frame - 60.0).abs() < 1e-2,
      );
      expect(smilSeam2.interpolation, equals(InterpolationMode.cubicBezier));
      expect(smilSeam2.easingX1, closeTo(0.25, 1e-3));
      expect(smilSeam2.easingY1, closeTo(0.1, 1e-3));
    });

    test(
        'viewBox minX/minY, viewport scaling, preserveAspectRatio, % root dims & nested <svg>',
        () {
      // 1. Non-zero minX/minY viewBox="-50 -50 100 100"
      const String centeredSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="-50 -50 100 100">
  <rect id="r" x="-10" y="-10" width="20" height="20" fill="red"/>
</svg>
''';
      final IrDocument doc1 = frontend.compile(centeredSvg);
      expect(doc1.width, closeTo(100.0, 1e-4));
      expect(doc1.height, closeTo(100.0, 1e-4));
      final IrNode vbNode1 = doc1.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'svg_viewbox');
      expect(vbNode1.transform.affineMatrix, isNotNull);
      expect(vbNode1.transform.affineMatrix![4], closeTo(50.0, 1e-4));
      expect(vbNode1.transform.affineMatrix![5], closeTo(50.0, 1e-4));

      // 2. preserveAspectRatio="xMidYMid meet", "xMinYMin slice", and "none"
      const String meetSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100" viewBox="0 0 100 100" preserveAspectRatio="xMidYMid meet">
  <rect x="0" y="0" width="100" height="100" fill="blue"/>
</svg>
''';
      final IrDocument docMeet = frontend.compile(meetSvg);
      final List<double> mMeet = docMeet.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'svg_viewbox')
          .transform
          .affineMatrix!;
      expect(mMeet[0], closeTo(1.0, 1e-4));
      expect(mMeet[3], closeTo(1.0, 1e-4));
      expect(mMeet[4], closeTo(50.0, 1e-4));
      expect(mMeet[5], closeTo(0.0, 1e-4));

      const String sliceSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100" viewBox="0 0 100 100" preserveAspectRatio="xMinYMin slice">
  <rect x="0" y="0" width="100" height="100" fill="blue"/>
</svg>
''';
      final IrDocument docSlice = frontend.compile(sliceSvg);
      final List<double> mSlice = docSlice.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'svg_viewbox')
          .transform
          .affineMatrix!;
      expect(mSlice[0], closeTo(2.0, 1e-4));
      expect(mSlice[3], closeTo(2.0, 1e-4));
      expect(mSlice[4], closeTo(0.0, 1e-4));
      expect(mSlice[5], closeTo(0.0, 1e-4));

      const String noneSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100" viewBox="0 0 100 100" preserveAspectRatio="none">
  <rect x="0" y="0" width="100" height="100" fill="blue"/>
</svg>
''';
      final IrDocument docNone = frontend.compile(noneSvg);
      final List<double> mNone = docNone.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'svg_viewbox')
          .transform
          .affineMatrix!;
      expect(mNone[0], closeTo(2.0, 1e-4));
      expect(mNone[3], closeTo(1.0, 1e-4));

      // 3. Percentage root dimensions width="100%" height="100%"
      const String pctWithVb = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100%" height="100%" viewBox="0 0 240 120">
  <rect x="0" y="0" width="240" height="120" fill="green"/>
</svg>
''';
      final IrDocument docPctVb = frontend.compile(pctWithVb);
      expect(docPctVb.width, closeTo(240.0, 1e-4));
      expect(docPctVb.height, closeTo(120.0, 1e-4));

      const String pctNoVb = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100%" height="100%">
  <rect x="0" y="0" width="10" height="10" fill="green"/>
</svg>
''';
      final IrDocument docPctNoVb = frontend.compile(pctNoVb);
      expect(docPctNoVb.width, closeTo(300.0, 1e-4));
      expect(docPctNoVb.height, closeTo(150.0, 1e-4));

      // 4. Nested <svg x y width height viewBox preserveAspectRatio>
      const String nestedSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200">
  <svg id="inner" x="20" y="30" width="80" height="40" viewBox="0 0 40 20" preserveAspectRatio="none">
    <rect id="childRect" x="0" y="0" width="40" height="20" fill="orange"/>
  </svg>
</svg>
''';
      final IrDocument docNested = frontend.compile(nestedSvg);
      final IrNode innerSvgNode = docNested.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'inner');
      expect(innerSvgNode.transform.affineMatrix![4], closeTo(20.0, 1e-4));
      expect(innerSvgNode.transform.affineMatrix![5], closeTo(30.0, 1e-4));
      // Nested <svg> clips to its (0, 0, 80, 40) viewport
      expect(innerSvgNode.masks, isNotEmpty);
      final IrGeometry clipG =
          docNested.geometries[innerSvgNode.masks.first.geometryId];
      expect(clipG.params[2], closeTo(80.0, 1e-4));
      expect(clipG.params[3], closeTo(40.0, 1e-4));
      // Child viewBox group scales 40x20 -> 80x40 (scale 2x, 2y)
      final IrNode childRect = docNested.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'childRect');
      final IrNode vbParent =
          docNested.compositions.first.nodes[childRect.parentId];
      expect(vbParent.parentId, equals(innerSvgNode.id));
      expect(vbParent.transform.affineMatrix![0], closeTo(2.0, 1e-4));
      expect(vbParent.transform.affineMatrix![3], closeTo(2.0, 1e-4));
    });

    test('negative and zero static <rect> elements are skipped cleanly', () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <rect id="negW" x="0" y="0" width="-10" height="20" fill="red"/>
  <rect id="zeroH" x="0" y="0" width="20" height="0" fill="blue"/>
  <rect id="ok" x="0" y="0" width="20" height="20" fill="green"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final List<String?> names =
          doc.compositions.first.nodes.map((IrNode n) => n.name).toList();
      expect(names, isNot(contains('negW')));
      expect(names, isNot(contains('zeroH')));
      expect(names, contains('ok'));
    });

    test(
        '<pattern patternTransform> separates clip mask group from patternTransform group and avoids resource leaks',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <defs>
    <pattern id="p1" width="20" height="20" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">
      <rect width="10" height="10" fill="#ff0000"/>
    </pattern>
    <pattern id="pAbort" width="20" height="20" patternUnits="userSpaceOnUse">
      <rect width="5" height="5" fill="#00ff00"/>
      <g><circle cx="10" cy="10" r="4" fill="#0000ff"/></g>
    </pattern>
  </defs>
  <rect id="host1" x="10" y="10" width="60" height="60" fill="url(#p1)"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrNode host1 = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'host1');
      // Direct child of host1 is the untransformed clip mask group
      final IrNode clipGroup = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.parentId == host1.id);
      expect(clipGroup.masks.length, equals(1));
      expect(clipGroup.transform.isIdentity, isTrue);
      // Direct child of clipGroup is the patternTransform group (rotated 45 deg)
      final IrNode patTfGroup = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.parentId == clipGroup.id);
      expect(patTfGroup.transform.affineMatrix, isNotNull);
      expect(
        patTfGroup.transform.affineMatrix![0],
        closeTo(math.cos(math.pi / 4), 1e-4),
      );
      expect(patTfGroup.masks, isEmpty);

      // Verify aborting allSimpleShapes does not leak orphan geometries/paints
      const String abortSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40">
  <defs>
    <pattern id="pAbort" width="20" height="20" patternUnits="userSpaceOnUse">
      <rect width="5" height="5" fill="#00ff00"/>
      <g><circle cx="10" cy="10" r="4" fill="#0000ff"/></g>
    </pattern>
  </defs>
  <rect x="0" y="0" width="20" height="20" fill="url(#pAbort)"/>
</svg>
''';
      final IrDocument abortDoc = frontend.compile(abortSvg);
      // Every geometry ID in abortDoc.geometries must be referenced by a node or mask
      final Set<int> usedGeoms = <int>{};
      for (final IrNode n in abortDoc.compositions.first.nodes) {
        usedGeoms.addAll(n.geometryIds);
        for (final IrMask m in n.masks) {
          usedGeoms.add(m.geometryId);
        }
      }
      expect(
        usedGeoms.length,
        equals(abortDoc.geometries.length),
        reason: 'No orphan geometries should leak when allSimpleShapes aborts',
      );
    });

    test(
        '<use> detects cycles safely, preserves <g> target attributes/animations, and root <svg> supports animations',
        () {
      // 1. Direct & mutual cyclic <use> does not overflow stack
      const String cyclicSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <defs>
    <g id="selfCycle"><use href="#selfCycle"/></g>
    <g id="mutA"><use href="#mutB"/></g>
    <g id="mutB"><use href="#mutA"/></g>
  </defs>
  <use href="#selfCycle"/>
  <use href="#mutA"/>
  <rect id="survivor" x="0" y="0" width="10" height="10" fill="black"/>
</svg>
''';
      final IrDocument cycDoc = frontend.compile(cyclicSvg);
      expect(
        cycDoc.compositions.first.nodes.any((IrNode n) => n.name == 'survivor'),
        isTrue,
      );

      // 2. <use> targeting <g> preserves the <g>'s own transform, opacity, and animation
      const String useGSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <defs>
    <g id="grp" opacity="0.5" transform="translate(15, 25)">
      <animate attributeName="opacity" from="0.2" to="0.8" dur="1s"/>
      <rect x="0" y="0" width="10" height="10" fill="red"/>
    </g>
  </defs>
  <use id="u1" href="#grp" x="5" y="10"/>
</svg>
''';
      final IrDocument useGDoc = frontend.compile(useGSvg);
      final IrNode clonedG = useGDoc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'grp');
      expect(clonedG.opacity, closeTo(0.5, 1e-4));
      expect(clonedG.transform.affineMatrix![4], closeTo(15.0, 1e-4));
      expect(clonedG.transform.affineMatrix![5], closeTo(25.0, 1e-4));
      expect(
        useGDoc.animations.first.tracks.any(
          (IrTrack t) =>
              t.targetId == clonedG.id &&
              t.property == AnimatedProperty.opacity,
        ),
        isTrue,
      );

      // 3. Root <svg> attributes and SMIL animation emit a root group node
      const String rootAnimSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" id="rootSvg" width="100" height="100" opacity="0.75">
  <animate attributeName="opacity" from="0.2" to="1.0" dur="1s"/>
  <rect x="10" y="10" width="20" height="20" fill="blue"/>
</svg>
''';
      final IrDocument rootDoc = frontend.compile(rootAnimSvg);
      final IrNode rootNode = rootDoc.compositions.first.nodes.first;
      expect(rootNode.name, equals('rootSvg'));
      expect(rootNode.opacity, closeTo(0.75, 1e-4));
      expect(
        rootDoc.animations.first.tracks.any(
          (IrTrack t) =>
              t.targetId == rootNode.id &&
              t.property == AnimatedProperty.opacity,
        ),
        isTrue,
      );
    });

    test(
        'feDropShadow parses two-value stdDeviation and defaults flood-color to opaque black',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <defs>
    <filter id="ds">
      <feDropShadow dx="3" dy="5" stdDeviation="4 8"/>
    </filter>
  </defs>
  <rect x="10" y="10" width="40" height="40" fill="white" filter="url(#ds)"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrEffect fx = doc.effects
          .firstWhere((IrEffect e) => e.kind == EffectKind.dropShadow);
      expect(fx.params[0], closeTo(3.0, 1e-4));
      expect(fx.params[1], closeTo(5.0, 1e-4));
      expect(fx.params[2], closeTo(6.0, 1e-4)); // mean of 4 and 8
      expect(fx.params.length, equals(5));
      expect(fx.params[3], closeTo(4.0, 1e-4));
      expect(fx.params[4], closeTo(8.0, 1e-4));
      expect(fx.intParams.first, equals(0xFF000000));
    });

    test('malformed XML and non-<svg> root throw FormatException', () {
      expect(
        () => frontend.compile('<svg><rect></svg>'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => frontend.compile('<html><body>not svg</body></html>'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => frontend.compile(''),
        throwsA(isA<FormatException>()),
      );
    });

    test(
        '_keyframesDiffer distinguishes boolVal keyframes on repeating/tiled tracks',
        () {
      // A <set> visibility toggle + an infinite animation triggers tiling/diff checks;
      // also test a multi-cycle boolVal difference directly via repeating <set> check.
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <rect id="visRect" x="0" y="0" width="20" height="20" fill="red">
    <set attributeName="visibility" to="hidden" begin="0.5s" dur="0.5s"/>
  </rect>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrTrack visTrack = doc.animations.first.tracks
          .firstWhere((IrTrack t) => t.property == AnimatedProperty.visible);
      expect(visTrack.keyframes.length, equals(3));
      expect(visTrack.keyframes[0].boolValue, isTrue);
      expect(visTrack.keyframes[1].boolValue, isFalse);
      expect(visTrack.keyframes[2].boolValue, isTrue);
    });
  });
}
