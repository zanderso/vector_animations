// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

void main() {
  const SvgAnimationFrontend frontend = SvgAnimationFrontend(defaultFps: 60.0);
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();

  group('T6.7 — SMIL Animation Spec Completeness', () {
    test(
        '<animate attributeName="d"> harmonizes topology, updates geom.verbs, supports leading-hold and fill="remove"',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="0 0 200 200">
  <path id="morph" d="M 10 10 L 90 10 L 50 90 Z" fill="#e63946">
    <animate attributeName="d"
      begin="0.5s" dur="1s"
      values="M 10 10 L 90 10 L 90 90 L 10 90 Z; M 50 10 C 90 10 90 90 50 90 C 10 90 10 10 50 10 Z" />
  </path>
  <rect x="0" y="0" width="10" height="10" fill="#000">
    <animate attributeName="opacity" from="0" to="1" dur="2s" fill="freeze"/>
  </rect>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      final IrNode pathNode = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'morph');
      final IrGeometry geom = ir.geometries[pathNode.geometryIds.first];
      expect(geom.kind, equals(GeometryKind.morphPath));
      expect(geom.verbs, isNotEmpty);

      // Expected coordinate count from harmonized verbs:
      int expectedCoords = 0;
      for (final int v in geom.verbs) {
        expectedCoords += switch (v) {
          PathVerb.moveTo || PathVerb.lineTo => 2,
          PathVerb.quadTo => 4,
          PathVerb.cubicTo => 6,
          _ => 0,
        };
      }
      expect(geom.coordinates.length, equals(expectedCoords));

      final IrTrack dTrack = ir.animations.first.tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.pathVertices,
      );
      // Keyframes: leading hold at 0.0 (base triangle), 30.0 (square), 90.0 (circle),
      // and fill="remove" revert at ~90.0 back to harmonized base triangle!
      expect(dTrack.keyframes.length, equals(4));
      for (final IrKeyframe kf in dTrack.keyframes) {
        expect(kf.floatListValue, isNotNull);
        expect(kf.floatListValue!.length, equals(expectedCoords));
      }
      expect(dTrack.keyframes.first.frame, closeTo(0.0, 1e-4));
      expect(
          dTrack.keyframes.first.interpolation, equals(InterpolationMode.hold));
      expect(dTrack.keyframes.first.floatListValue, equals(geom.coordinates));
      expect(dTrack.keyframes[1].frame, closeTo(30.0, 1e-3));
      expect(dTrack.keyframes[2].frame, closeTo(90.0, 1e-3));
      // Revert back to base triangle after end
      expect(dTrack.keyframes.last.floatListValue, equals(geom.coordinates));

      // End-to-end backend compile check
      final Uint8List bytes = Uint8List.fromList(utf8.encode(svg));
      expect(compiler.compileBytes(bytes).bytes, isNotEmpty);
    });

    test(
        'calcMode="discrete" uses i/N timestamps and holds final value for full 1/N of dur',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100" viewBox="0 0 100 100">
  <rect id="r1" x="0" y="0" width="20" height="20" opacity="0.1" fill="#111">
    <animate attributeName="opacity" values="0.2; 0.5; 1.0" dur="3s" calcMode="discrete" />
  </rect>
  <rect id="r2" x="40" y="0" width="20" height="20" opacity="0.1" fill="#222">
    <animate attributeName="opacity" values="0.2; 0.8" dur="1s" calcMode="discrete" repeatCount="indefinite"/>
  </rect>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      // Full duration must be 3s = 180 frames (not 2s = 120 frames!)
      expect(ir.animations.first.outPoint, closeTo(180.0, 1e-2));

      final IrNode r1 =
          ir.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'r1');
      final IrTrack t1 = ir.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == r1.id && t.property == AnimatedProperty.opacity,
      );
      // 0s -> 0.2, 1s (60f) -> 0.5, 2s (120f) -> 1.0, 3s (180f) -> revert to 0.1!
      expect(t1.keyframes.length, equals(4));
      expect(t1.keyframes[0].frame, closeTo(0.0, 1e-3));
      expect(t1.keyframes[0].scalarValue, closeTo(0.2, 1e-3));
      expect(t1.keyframes[0].interpolation, equals(InterpolationMode.hold));
      expect(t1.keyframes[1].frame, closeTo(60.0, 1e-3));
      expect(t1.keyframes[1].scalarValue, closeTo(0.5, 1e-3));
      expect(t1.keyframes[2].frame, closeTo(120.0, 1e-3));
      expect(t1.keyframes[2].scalarValue, closeTo(1.0, 1e-3));
      expect(t1.keyframes[3].frame, closeTo(180.0, 1e-3));
      expect(t1.keyframes[3].scalarValue, closeTo(0.1, 1e-3));

      // Indefinitely repeating 2-step discrete animation over 3s -> 0, 30, 60, 90, 120, 150
      final IrNode r2 =
          ir.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'r2');
      final IrTrack t2 = ir.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == r2.id && t.property == AnimatedProperty.opacity,
      );
      expect(t2.keyframes.length, equals(6));
      for (int i = 0; i < 6; i++) {
        expect(t2.keyframes[i].frame, closeTo(i * 30.0, 1e-2));
        expect(
            t2.keyframes[i].scalarValue, closeTo(i.isEven ? 0.2 : 0.8, 1e-3));
      }
    });

    test(
        'additive="sum" + accumulate="sum" does not double-count base value across repeat cycles',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100" viewBox="0 0 200 100">
  <rect id="box" x="10" y="10" width="20" height="20" fill="#2a9d8f">
    <animate attributeName="x" from="0" to="20" dur="1s"
      additive="sum" accumulate="sum" repeatCount="3" fill="freeze"/>
  </rect>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      final IrTrack xTrack = ir.animations.first.tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.positionX,
      );
      // Cycle 0: 10 -> 30, Cycle 1: 30 -> 50, Cycle 2: 50 -> 70 (base 10 added ONCE)
      expect(xTrack.keyframes.first.scalarValue, closeTo(10.0, 1e-3));
      expect(
        xTrack.keyframes.any((IrKeyframe k) =>
            (k.frame - 60.0).abs() < 0.1 &&
            (k.scalarValue - 30.0).abs() < 1e-2),
        isTrue,
      );
      expect(
        xTrack.keyframes.any((IrKeyframe k) =>
            (k.frame - 120.0).abs() < 0.1 &&
            (k.scalarValue - 50.0).abs() < 1e-2),
        isTrue,
      );
      expect(xTrack.keyframes.last.frame, closeTo(180.0, 0.1));
      expect(xTrack.keyframes.last.scalarValue, closeTo(70.0, 1e-3));
    });

    test(
        'x/y/cx/cy animation preserves objectBoundingBox gradient coordinates and static transform',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="0 0 200 200">
  <defs>
    <linearGradient id="obb" x1="0%" y1="0%" x2="100%" y2="0%">
      <stop offset="0%" stop-color="#ff0000"/>
      <stop offset="100%" stop-color="#0000ff"/>
    </linearGradient>
    <radialGradient id="radObb" cx="50%" cy="50%" r="50%">
      <stop offset="0%" stop-color="#ffffff"/>
      <stop offset="100%" stop-color="#000000"/>
    </radialGradient>
  </defs>
  <rect id="gradRect" x="20" y="30" width="80" height="40" transform="rotate(45)" fill="url(#obb)">
    <animate attributeName="x" from="20" to="120" dur="1s" fill="freeze"/>
  </rect>
  <circle id="gradCircle" cx="40" cy="50" r="20" transform="scale(2)" fill="url(#radObb)">
    <animate attributeName="cy" from="50" to="130" dur="1s" fill="freeze"/>
  </circle>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      final IrNode rectNode = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'gradRect');
      final IrGeometry rectGeom = ir.geometries[rectNode.geometryIds.first];
      // Geometry x is origin-shifted to 0 BEFORE OBB gradient baking
      expect(rectGeom.params[0], closeTo(0.0, 1e-6));
      expect(rectGeom.params[1], closeTo(30.0, 1e-6));
      final IrPaint rectPaint = ir.paints[rectNode.paintIds.first];
      final IrShader rectShader = ir.shaders[rectPaint.shaderId!];
      // OBB gradient spans [0..80] in rect's local space so node posX moves it!
      expect(rectShader.startX, closeTo(0.0, 1e-3));
      expect(rectShader.endX, closeTo(80.0, 1e-3));
      // Static transform="rotate(45)" is preserved on outer wrapper parent!
      expect(rectNode.parentId, greaterThanOrEqualTo(0));
      final IrNode rectOuter = ir.compositions.first.nodes[rectNode.parentId];
      expect(rectOuter.transform.affineMatrix, isNotNull);
      expect(rectOuter.transform.affineMatrix![0],
          closeTo(math.cos(math.pi / 4), 1e-3));
      // Inner shape node has posX=20 and NO affineMatrix so positionX track works!
      expect(rectNode.transform.affineMatrix, isNull);
      expect(rectNode.transform.posX, closeTo(20.0, 1e-3));
      final IrTrack rxTrack = ir.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == rectNode.id &&
            t.property == AnimatedProperty.positionX,
      );
      expect(rxTrack.keyframes.first.scalarValue, closeTo(20.0, 1e-3));
      expect(rxTrack.keyframes.last.scalarValue, closeTo(120.0, 1e-3));

      // Same check for circle cy + radial OBB + static scale(2)
      final IrNode circNode = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'gradCircle');
      final IrGeometry circGeom = ir.geometries[circNode.geometryIds.first];
      expect(circGeom.params[1], closeTo(0.0, 1e-6));
      final IrShader circShader =
          ir.shaders[ir.paints[circNode.paintIds.first].shaderId!];
      expect(circShader.startY, closeTo(0.0, 1e-3));
      final IrNode circOuter = ir.compositions.first.nodes[circNode.parentId];
      expect(circOuter.transform.affineMatrix![0], closeTo(2.0, 1e-3));
      expect(circNode.transform.posY, closeTo(50.0, 1e-3));
    });

    test(
        '<animateTransform type="skewY"> sets skewAxis=pi/2, negated radians, and fill="remove" reversion',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100" viewBox="0 0 100 100">
  <rect id="sk" x="10" y="10" width="40" height="40" fill="#457b9d">
    <animateTransform attributeName="transform" type="skewY"
      begin="0.5s" dur="1s" from="0" to="30" />
  </rect>
  <rect x="0" y="0" width="5" height="5" fill="#000">
    <animate attributeName="opacity" from="0" to="1" dur="2s" fill="freeze"/>
  </rect>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      final IrNode skNode =
          ir.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'sk');
      expect(skNode.transform.skewAxis, closeTo(math.pi / 2.0, 1e-5));
      final IrTrack skewTrack = ir.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == skNode.id && t.property == AnimatedProperty.skew,
      );
      // Leading hold at 0.0 (0.0), start at 30.0 (0.0), end at 90.0 (-30deg), revert at ~90.0 (0.0)
      expect(skewTrack.keyframes.length, equals(4));
      expect(skewTrack.keyframes[0].frame, closeTo(0.0, 1e-4));
      expect(skewTrack.keyframes[0].scalarValue, closeTo(0.0, 1e-4));
      expect(skewTrack.keyframes[2].frame, closeTo(90.0, 1e-3));
      expect(skewTrack.keyframes[2].scalarValue, closeTo(-math.pi / 6.0, 1e-4));
      expect(skewTrack.keyframes[3].scalarValue, closeTo(0.0, 1e-4));
    });

    test(
        '<animateMotion> supports inline from/to/values, rotate="auto-reverse", explicit angle, paced keyPoints, and fill="remove"',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="0 0 200 200">
  <rect id="m1" width="10" height="10" fill="#e63946">
    <animateMotion from="10,20" to="110,70" begin="0.5s" dur="1s" rotate="auto-reverse" />
  </rect>
  <rect id="m2" width="10" height="10" fill="#2a9d8f">
    <animateMotion values="0,0; 20,0; 100,0" calcMode="linear" dur="2s" rotate="45" fill="freeze" />
  </rect>
  <rect id="m3" width="10" height="10" fill="#f4a261">
    <animateMotion path="M 0 0 L 100 0" keyPoints="0; 0.2; 1.0" calcMode="paced" dur="1s" fill="freeze" />
  </rect>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);

      // m1: inline from/to, rotate="auto-reverse", leading hold -1.0, revert -1.0
      final IrNode m1 =
          ir.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'm1');
      expect(m1.motionPathGeometryId, greaterThanOrEqualTo(0));
      expect(m1.motionAutoOrient, isTrue);
      final IrGeometry g1 = ir.geometries[m1.motionPathGeometryId!];
      expect(g1.verbs, equals(<int>[PathVerb.moveTo, PathVerb.lineTo]));
      expect(g1.coordinates, equals(<double>[10.0, 20.0, 110.0, 70.0]));
      final IrTrack p1 = ir.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == m1.id &&
            t.property == AnimatedProperty.motionPathProgress,
      );
      expect(p1.keyframes.first.frame, closeTo(0.0, 1e-4));
      expect(p1.keyframes.first.scalarValue, closeTo(-1.0, 1e-4));
      expect(p1.keyframes[1].frame, closeTo(30.0, 1e-3));
      expect(p1.keyframes[1].scalarValue, closeTo(0.0, 1e-4));
      expect(p1.keyframes[2].frame, closeTo(90.0, 1e-3));
      expect(p1.keyframes[2].scalarValue, closeTo(1.0, 1e-4));
      expect(p1.keyframes.last.scalarValue, closeTo(-1.0, 1e-4));
      // auto-reverse emits pi rotation during active interval and reverts to 0
      final IrTrack r1 = ir.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == m1.id && t.property == AnimatedProperty.rotation,
      );
      expect(r1.keyframes[1].scalarValue, closeTo(math.pi, 1e-4));
      expect(r1.keyframes.last.scalarValue, closeTo(0.0, 1e-4));

      // m2: inline values="0,0; 20,0; 100,0" with calcMode="linear" & rotate="45"
      final IrNode m2 =
          ir.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'm2');
      expect(m2.motionAutoOrient, isFalse);
      expect(m2.transform.rotation, closeTo(math.pi / 4.0, 1e-4));
      final IrTrack p2 = ir.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == m2.id &&
            t.property == AnimatedProperty.motionPathProgress,
      );
      expect(p2.keyframes.length, equals(3));
      // At midpoint time (60f), progress is 20/100 = 0.2!
      expect(p2.keyframes[1].frame, closeTo(60.0, 1e-3));
      expect(p2.keyframes[1].scalarValue, closeTo(0.2, 1e-3));

      // m3: paced keyPoints="0; 0.2; 1.0" over 1s (60f) -> frame 12.0 at 0.2!
      final IrNode m3 =
          ir.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'm3');
      final IrTrack p3 = ir.animations.first.tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == m3.id &&
            t.property == AnimatedProperty.motionPathProgress,
      );
      expect(p3.keyframes.length, equals(3));
      expect(p3.keyframes[1].frame, closeTo(12.0, 1e-2));
      expect(p3.keyframes[1].scalarValue, closeTo(0.2, 1e-4));
    });

    test(
        'generic <set> supports opacity, stroke, stroke-width, stroke-dashoffset, r, rx, x, y, cx, cy',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="0 0 200 200">
  <circle id="c" cx="30" cy="40" r="10" fill="#111" stroke="#222" stroke-width="2" stroke-dashoffset="0">
    <set attributeName="opacity" to="0.5" begin="0.5s" dur="1s"/>
    <set attributeName="stroke" to="#ff0000" begin="0.5s" fill="freeze"/>
    <set attributeName="stroke-width" to="8" begin="0.5s" dur="1s"/>
    <set attributeName="stroke-dashoffset" to="12" begin="0.5s" fill="freeze"/>
    <set attributeName="r" to="25" begin="0.5s" fill="freeze"/>
    <set attributeName="cx" to="90" begin="0.5s" fill="freeze"/>
    <set attributeName="cy" to="110" begin="0.5s" fill="freeze"/>
  </circle>
  <rect id="b" x="10" y="15" width="40" height="30" rx="2" fill="#333">
    <set attributeName="rx" to="10" begin="0.5s" fill="freeze"/>
    <set attributeName="x" to="60" begin="0.5s" fill="freeze"/>
    <set attributeName="y" to="70" begin="0.5s" fill="freeze"/>
  </rect>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      final List<IrTrack> tracks = ir.animations.first.tracks;

      final IrNode c =
          ir.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'c');
      final IrTrack opT = tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == c.id && t.property == AnimatedProperty.opacity,
      );
      expect(opT.keyframes.length, equals(3));
      expect(opT.keyframes[0].scalarValue, closeTo(1.0, 1e-4));
      expect(opT.keyframes[1].frame, closeTo(30.0, 1e-3));
      expect(opT.keyframes[1].scalarValue, closeTo(0.5, 1e-4));
      expect(opT.keyframes[2].frame, closeTo(90.0, 1e-3));
      expect(opT.keyframes[2].scalarValue, closeTo(1.0, 1e-4));

      final IrTrack strokeT = tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.color,
      );
      expect(strokeT.keyframes.last.colorValue, equals(0xFFFF0000));

      final IrTrack swT = tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.strokeWidth,
      );
      expect(swT.keyframes[1].scalarValue, closeTo(8.0, 1e-4));
      expect(swT.keyframes[2].scalarValue, closeTo(2.0, 1e-4));

      final IrTrack dashOffT = tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.dashOffset,
      );
      expect(dashOffT.keyframes.last.scalarValue, closeTo(12.0, 1e-4));

      final IrTrack rT = tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.geometry &&
            t.targetId == c.geometryIds.first &&
            t.property == AnimatedProperty.sizeX,
      );
      expect(rT.keyframes.last.scalarValue, closeTo(25.0, 1e-4));

      final IrTrack cxT = tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == c.id && t.property == AnimatedProperty.positionX,
      );
      expect(cxT.keyframes.last.scalarValue, closeTo(90.0, 1e-4));

      final IrNode b =
          ir.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'b');
      final IrTrack rxT = tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.geometry &&
            t.targetId == b.geometryIds.first &&
            t.property == AnimatedProperty.cornerRadius,
      );
      expect(rxT.keyframes.last.scalarValue, closeTo(10.0, 1e-4));
    });

    test(
        'by, from+by, and underlying-value to-only animations work across scalar, color, and transform',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="0 0 200 200">
  <circle id="c1" cx="20" cy="20" r="15" opacity="0.2" fill="#102030">
    <animate attributeName="r" to="45" dur="1s" fill="freeze"/>
    <animate attributeName="opacity" by="0.3" dur="1s" accumulate="sum" repeatCount="2" fill="freeze"/>
    <animate attributeName="fill" to="#ff0000" dur="1s" fill="freeze"/>
  </circle>
  <rect id="r1" x="5" y="5" width="30" height="20" fill="#00ff00">
    <animate attributeName="width" from="10" by="25" dur="1s" fill="freeze"/>
    <animateTransform attributeName="transform" type="translate" by="40 15" dur="1s" fill="freeze"/>
  </rect>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      final List<IrTrack> tracks = ir.animations.first.tracks;
      final IrNode c1 =
          ir.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'c1');

      // to-only r: 15 -> 45
      final IrTrack rT = tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.geometry &&
            t.targetId == c1.geometryIds.first &&
            t.property == AnimatedProperty.sizeX,
      );
      expect(rT.keyframes.first.scalarValue, closeTo(15.0, 1e-3));
      expect(rT.keyframes.last.scalarValue, closeTo(45.0, 1e-3));

      // by-only opacity with accumulate="sum" repeatCount="2":
      // cycle 0: 0.2 -> 0.5, cycle 1: 0.5 -> 0.8 (base 0.2 added ONCE!)
      final IrTrack opT = tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == c1.id && t.property == AnimatedProperty.opacity,
      );
      expect(opT.keyframes.first.scalarValue, closeTo(0.2, 1e-3));
      expect(opT.keyframes.last.scalarValue, closeTo(0.8, 1e-3));

      // to-only fill: #102030 -> #ff0000
      final IrTrack fillT = tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.color,
      );
      expect(fillT.keyframes.first.colorValue, equals(0xFF102030));
      expect(fillT.keyframes.last.colorValue, equals(0xFFFF0000));

      // from+by width: 10 -> 35
      final IrNode r1 =
          ir.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'r1');
      final IrTrack wT = tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.geometry &&
            t.targetId == r1.geometryIds.first &&
            t.property == AnimatedProperty.sizeX,
      );
      expect(wT.keyframes.first.scalarValue, closeTo(10.0, 1e-3));
      expect(wT.keyframes.last.scalarValue, closeTo(35.0, 1e-3));

      // by-only translate: (0,0) -> (40,15)
      final IrTrack posT = tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == r1.id && t.property == AnimatedProperty.position,
      );
      expect(posT.keyframes.first.vec2X, closeTo(0.0, 1e-3));
      expect(posT.keyframes.last.vec2X, closeTo(40.0, 1e-3));
      expect(posT.keyframes.last.vec2Y, closeTo(15.0, 1e-3));
    });

    test(
        'timing completeness: repeatDur, end, begin="indefinite", clock values (hh:mm:ss/mm:ss/h/min), and fractional repeatCount',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="0 0 200 200">
  <rect id="repDur" width="10" height="10" fill="#111">
    <animate attributeName="width" from="0" to="100" dur="1s"
      repeatCount="indefinite" repeatDur="2.5s" fill="freeze"/>
  </rect>
  <rect id="endCut" width="10" height="10" fill="#222">
    <animate attributeName="width" from="0" to="100" begin="0.5s" dur="1s"
      repeatCount="5" end="2s" fill="remove"/>
  </rect>
  <rect id="indef" width="10" height="10" fill="#333">
    <animate attributeName="opacity" from="0" to="1" begin="indefinite" dur="1s"/>
    <animateTransform attributeName="transform" type="rotate" from="0" to="90" begin="indefinite" dur="1s"/>
    <animateMotion path="M0 0 L50 0" begin="indefinite" dur="1s"/>
    <set attributeName="visibility" to="hidden" begin="indefinite"/>
  </rect>
  <rect id="frac" width="10" height="10" fill="#444">
    <animate attributeName="width" from="0" to="100" dur="1s"
      repeatCount="1.5" accumulate="sum" fill="freeze"/>
  </rect>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      final List<IrTrack> tracks = ir.animations.first.tracks;

      // 1. repeatDur="2.5s" truncates indefinite repeat at frame 150 with midpoint 50.0!
      final IrNode repDur = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'repDur');
      final IrTrack repDurT = tracks.firstWhere(
        (IrTrack t) => t.targetId == repDur.geometryIds.first,
      );
      expect(repDurT.keyframes.last.frame, closeTo(150.0, 0.1));
      expect(repDurT.keyframes.last.scalarValue, closeTo(50.0, 0.5));

      // 2. end="2s" on begin="0.5s" dur="1s" repeatCount="5" -> active [30..120],
      //    midpoint 50.0 at frame 120, then reverts to base 10.0!
      final IrNode endCut = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'endCut');
      final IrTrack endCutT = tracks.firstWhere(
        (IrTrack t) => t.targetId == endCut.geometryIds.first,
      );
      expect(endCutT.keyframes[endCutT.keyframes.length - 2].frame,
          closeTo(120.0, 0.1));
      expect(endCutT.keyframes[endCutT.keyframes.length - 2].scalarValue,
          closeTo(50.0, 0.5));
      expect(endCutT.keyframes.last.scalarValue, closeTo(10.0, 1e-3));

      // 3. begin="indefinite" -> ZERO tracks emitted and motionPath not bound!
      final IrNode indef = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'indef');
      expect(indef.motionPathGeometryId, isNull);
      expect(
        tracks.where((IrTrack t) => t.targetId == indef.id),
        isEmpty,
      );

      // 4. Fractional repeatCount="1.5" + accumulate="sum":
      //    cycle 0: 0->100 (frame 0..60), cycle 1: 100->150 (frame 60..90)!
      final IrNode frac = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'frac');
      final IrTrack fracT = tracks.firstWhere(
        (IrTrack t) => t.targetId == frac.geometryIds.first,
      );
      expect(fracT.keyframes.last.frame, closeTo(90.0, 0.1));
      expect(fracT.keyframes.last.scalarValue, closeTo(150.0, 0.5));

      // 5. SMIL clock values: hh:mm:ss, mm:ss, h, min
      const String clockSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100" viewBox="0 0 100 100">
  <rect id="c1" width="10" height="10" fill="#111">
    <animate attributeName="opacity" from="0" to="1" begin="00:00:01" dur="00:01:02.5" fill="freeze"/>
  </rect>
  <rect id="c2" width="10" height="10" fill="#222">
    <animate attributeName="opacity" from="0" to="1" begin="01:00" dur="1min" fill="freeze"/>
  </rect>
  <rect id="c3" width="10" height="10" fill="#333">
    <animate attributeName="opacity" from="0" to="1" dur="0.01h" fill="freeze"/>
  </rect>
</svg>
''';
      final IrDocument clockIr = frontend.compile(clockSvg);
      final IrNode c1 = clockIr.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'c1');
      final IrTrack tC1 = clockIr.animations.first.tracks
          .firstWhere((IrTrack t) => t.targetId == c1.id);
      // begin=1s (60f), dur=62.5s (3750f) -> ends at 3810f
      expect(tC1.keyframes[1].frame, closeTo(60.0, 1e-2));
      expect(tC1.keyframes.last.frame, closeTo(3810.0, 1e-2));

      final IrNode c2 = clockIr.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'c2');
      final IrTrack tC2 = clockIr.animations.first.tracks
          .firstWhere((IrTrack t) => t.targetId == c2.id);
      // begin=60s (3600f), dur=60s (3600f) -> ends at 7200f
      expect(tC2.keyframes[1].frame, closeTo(3600.0, 1e-2));
      expect(tC2.keyframes.last.frame, closeTo(7200.0, 1e-2));

      final IrNode c3 = clockIr.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'c3');
      final IrTrack tC3 = clockIr.animations.first.tracks
          .firstWhere((IrTrack t) => t.targetId == c3.id);
      // dur=0.01h = 36s = 2160f
      expect(tC3.keyframes.last.frame, closeTo(2160.0, 1e-2));
    });
  });

  group('T6.7 — CSS Animation Spec Completeness', () {
    test(
        'steps(n, start|end|jump-start|jump-end|jump-both|jump-none), step-start, step-end emit hold keyframes',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="0 0 200 200">
  <style>
    @keyframes fade { from { opacity: 0; } to { opacity: 1; } }
    #sEnd { animation: fade 1s steps(4, end) forwards; }
    #sStart { animation: fade 1s steps(4, start) forwards; }
    #sBoth { animation: fade 1s steps(4, jump-both) forwards; }
    #sNone { animation: fade 1s steps(4, jump-none) forwards; }
    #sStepStart { animation: fade 1s step-start forwards; }
    #sStepEnd { animation: fade 1s step-end forwards; }
    #sRevStart { animation: fade 1s steps(4, start) reverse forwards; }
  </style>
  <rect id="sEnd" width="10" height="10"/>
  <rect id="sStart" width="10" height="10"/>
  <rect id="sBoth" width="10" height="10"/>
  <rect id="sNone" width="10" height="10"/>
  <rect id="sStepStart" width="10" height="10"/>
  <rect id="sStepEnd" width="10" height="10"/>
  <rect id="sRevStart" width="10" height="10"/>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      IrTrack trackFor(String id) {
        final IrNode n =
            ir.compositions.first.nodes.firstWhere((IrNode n) => n.name == id);
        return ir.animations.first.tracks.firstWhere(
          (IrTrack t) =>
              t.targetId == n.id && t.property == AnimatedProperty.opacity,
        );
      }

      // steps(4, end): 0@0, 0.25@15, 0.5@30, 0.75@45, 1.0@60 (all hold!)
      final IrTrack tEnd = trackFor('sEnd');
      expect(tEnd.keyframes.length, equals(5));
      for (int i = 0; i < 4; i++) {
        expect(tEnd.keyframes[i].interpolation, equals(InterpolationMode.hold));
        expect(tEnd.keyframes[i].frame, closeTo(i * 15.0, 1e-3));
        expect(tEnd.keyframes[i].scalarValue, closeTo(i * 0.25, 1e-3));
      }
      expect(tEnd.keyframes[4].frame, closeTo(60.0, 1e-3));
      expect(tEnd.keyframes[4].scalarValue, closeTo(1.0, 1e-3));

      // steps(4, start): 0.25@0, 0.5@15, 0.75@30, 1.0@45, 1.0@60
      final IrTrack tStart = trackFor('sStart');
      expect(tStart.keyframes[0].interpolation, equals(InterpolationMode.hold));
      expect(tStart.keyframes[0].scalarValue, closeTo(0.25, 1e-3));
      expect(tStart.keyframes[1].scalarValue, closeTo(0.50, 1e-3));
      expect(tStart.keyframes[2].scalarValue, closeTo(0.75, 1e-3));
      expect(tStart.keyframes[3].scalarValue, closeTo(1.00, 1e-3));

      // steps(4, jump-both): 1/5, 2/5, 3/5, 4/5, 1.0
      final IrTrack tBoth = trackFor('sBoth');
      expect(tBoth.keyframes[0].scalarValue, closeTo(0.2, 1e-3));
      expect(tBoth.keyframes[1].scalarValue, closeTo(0.4, 1e-3));
      expect(tBoth.keyframes[2].scalarValue, closeTo(0.6, 1e-3));
      expect(tBoth.keyframes[3].scalarValue, closeTo(0.8, 1e-3));

      // steps(4, jump-none): 0, 1/3, 2/3, 1.0
      final IrTrack tNone = trackFor('sNone');
      expect(tNone.keyframes[0].scalarValue, closeTo(0.0, 1e-3));
      expect(tNone.keyframes[1].scalarValue, closeTo(1.0 / 3.0, 1e-3));
      expect(tNone.keyframes[2].scalarValue, closeTo(2.0 / 3.0, 1e-3));
      expect(tNone.keyframes[3].scalarValue, closeTo(1.0, 1e-3));

      // step-start: immediately 1.0 at frame 0
      final IrTrack tSS = trackFor('sStepStart');
      expect(tSS.keyframes[0].interpolation, equals(InterpolationMode.hold));
      expect(tSS.keyframes[0].scalarValue, closeTo(1.0, 1e-3));

      // step-end: holds 0.0 until frame 60 where it becomes 1.0
      final IrTrack tSE = trackFor('sStepEnd');
      expect(tSE.keyframes[0].interpolation, equals(InterpolationMode.hold));
      expect(tSE.keyframes[0].scalarValue, closeTo(0.0, 1e-3));
      expect(tSE.keyframes.last.frame, closeTo(60.0, 1e-3));
      expect(tSE.keyframes.last.scalarValue, closeTo(1.0, 1e-3));

      // reversed steps(4, start) from 1 -> 0 behaves as steps(4, end): 1.0, 0.75, 0.5, 0.25, 0.0
      final IrTrack tRev = trackFor('sRevStart');
      expect(tRev.keyframes[0].scalarValue, closeTo(1.0, 1e-3));
      expect(tRev.keyframes[1].scalarValue, closeTo(0.75, 1e-3));
      expect(tRev.keyframes[2].scalarValue, closeTo(0.5, 1e-3));
      expect(tRev.keyframes[3].scalarValue, closeTo(0.25, 1e-3));
    });

    test(
        'animation-play-state: paused freezes static frame, and fractional/zero iteration-count are honored',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="0 0 200 200">
  <style>
    @keyframes slide { from { opacity: 0.2; } to { opacity: 1.0; } }
    #paused0 { animation: slide 1s linear infinite paused; }
    #pausedNeg { animation: slide 1s linear -0.5s infinite; animation-play-state: paused; }
    #pausedPosDelay { animation: slide 1s linear 0.5s infinite paused; }
    #fracNorm { animation: slide 1s linear 1.5 forwards; }
    #fracAlt { animation: slide 1s linear 1.5 alternate forwards; }
    #zeroNone { animation: slide 1s linear 0; }
    #zeroFwd { animation: slide 1s linear 0 forwards; }
  </style>
  <rect id="paused0" width="10" height="10"/>
  <rect id="pausedNeg" width="10" height="10"/>
  <rect id="pausedPosDelay" width="10" height="10"/>
  <rect id="fracNorm" width="10" height="10"/>
  <rect id="fracAlt" width="10" height="10"/>
  <rect id="zeroNone" width="10" height="10"/>
  <rect id="zeroFwd" width="10" height="10"/>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      IrTrack? maybeTrackFor(String id) {
        final IrNode n =
            ir.compositions.first.nodes.firstWhere((IrNode n) => n.name == id);
        return ir.animations.first.tracks
            .where((IrTrack t) =>
                t.targetId == n.id && t.property == AnimatedProperty.opacity)
            .firstOrNull;
      }

      // paused at delay 0 -> single hold keyframe at 0.2
      final IrTrack p0 = maybeTrackFor('paused0')!;
      expect(p0.keyframes.length, equals(1));
      expect(p0.keyframes.first.interpolation, equals(InterpolationMode.hold));
      expect(p0.keyframes.first.scalarValue, closeTo(0.2, 1e-3));

      // paused at delay -0.5s -> midpoint 0.6 held statically at frame 0
      final IrTrack pNeg = maybeTrackFor('pausedNeg')!;
      expect(pNeg.keyframes.length, equals(1));
      expect(pNeg.keyframes.first.scalarValue, closeTo(0.6, 1e-3));

      // paused with positive delay & fill-mode: none -> stays at base, no track!
      expect(maybeTrackFor('pausedPosDelay'), isNull);

      // fractional 1.5 normal: ends at frame 90 with midpoint 0.6
      final IrTrack fNorm = maybeTrackFor('fracNorm')!;
      expect(fNorm.keyframes.last.frame, closeTo(90.0, 0.1));
      expect(fNorm.keyframes.last.scalarValue, closeTo(0.6, 1e-2));

      // fractional 1.5 alternate: iter 0: 0.2->1.0, iter 1 (rev): 1.0->0.6 at frame 90
      final IrTrack fAlt = maybeTrackFor('fracAlt')!;
      expect(fAlt.keyframes.last.frame, closeTo(90.0, 0.1));
      expect(fAlt.keyframes.last.scalarValue, closeTo(0.6, 1e-2));

      // iteration-count: 0 with fill: none -> no track
      expect(maybeTrackFor('zeroNone'), isNull);

      // iteration-count: 0 with fill: forwards -> single hold at 0% (0.2)
      final IrTrack zFwd = maybeTrackFor('zeroFwd')!;
      expect(zFwd.keyframes.length, equals(1));
      expect(zFwd.keyframes.first.scalarValue, closeTo(0.2, 1e-3));
    });

    test(
        'merges duplicate @keyframes offsets, preserves alpha in colorToCssHex, % opacity, and fill/stroke from none',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="0 0 200 200">
  <style>
    @keyframes dupMerge {
      0%, 100% { opacity: 20%; fill: #0000ff; }
      0% { fill: #ff0000; }
      50% { opacity: 80%; }
      50% { transform: translateX(40px); }
    }
    @keyframes alphaFade {
      to { fill: #00ff00ff; }
    }
    @keyframes fromNone {
      to { fill: #ff0066; stroke: #00ccff; }
    }
    #dup { animation: dupMerge 1s linear forwards; }
    #alpha { fill: rgba(255, 0, 0, 0.5); animation: alphaFade 1s linear forwards; }
    #noneShape { fill: none; stroke: none; stroke-width: 4; animation: fromNone 1s linear forwards; }
  </style>
  <rect id="dup" width="20" height="20" fill="#111"/>
  <rect id="alpha" width="20" height="20"/>
  <rect id="noneShape" width="20" height="20"/>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      final List<IrTrack> tracks = ir.animations.first.tracks;

      // 1. Duplicate @keyframes offset merging + % opacity
      final IrNode dup =
          ir.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'dup');
      final IrTrack dupOp = tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == dup.id && t.property == AnimatedProperty.opacity,
      );
      expect(dupOp.keyframes.length, equals(3));
      expect(dupOp.keyframes[0].scalarValue, closeTo(0.2, 1e-3));
      expect(dupOp.keyframes[1].scalarValue, closeTo(0.8, 1e-3));
      expect(dupOp.keyframes[2].scalarValue, closeTo(0.2, 1e-3));

      final IrTrack dupFill = tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.paint &&
            t.targetId == dup.paintIds.first &&
            t.property == AnimatedProperty.color,
      );
      // 0% overridden to #ff0000 while keeping 0% opacity 20%, 100% stays #0000ff!
      expect(dupFill.keyframes.first.colorValue, equals(0xFFFF0000));
      expect(dupFill.keyframes.last.colorValue, equals(0xFF0000FF));

      final IrTrack dupPos = tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == dup.id && t.property == AnimatedProperty.position,
      );
      expect(dupPos.keyframes[1].vec2X, closeTo(40.0, 1e-3));

      // 2. Alpha preserved in colorToCssHex when 0% stop is synthesized
      final IrNode alphaNode = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'alpha');
      final IrTrack alphaTrack = tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.paint &&
            t.targetId == alphaNode.paintIds.first,
      );
      expect((alphaTrack.keyframes.first.colorValue >>> 24) & 0xFF,
          closeTo(0x80, 1));
      expect(alphaTrack.keyframes.first.colorValue & 0x00FFFFFF,
          equals(0x00FF0000));
      expect(alphaTrack.keyframes.last.colorValue, equals(0xFF00FF00));

      // 3. Animating fill and stroke starting from initial `none`
      final IrNode noneNode = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'noneShape');
      expect(noneNode.paintIds.length, equals(2));
      final IrPaint fillP = ir.paints[noneNode.paintIds[0]];
      final IrPaint strokeP = ir.paints[noneNode.paintIds[1]];
      expect(fillP.style, equals(CodecPaintStyle.fill));
      expect(fillP.color, equals(0x00000000));
      expect(strokeP.style, equals(CodecPaintStyle.stroke));
      expect(strokeP.color, equals(0x00000000));
      expect(strokeP.strokeWidth, closeTo(4.0, 1e-3));

      final IrTrack noneFillT = tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.paint &&
            t.targetId == noneNode.paintIds[0],
      );
      expect(noneFillT.keyframes.first.colorValue, equals(0x00000000));
      expect(noneFillT.keyframes.last.colorValue, equals(0xFFFF0066));

      final IrTrack noneStrokeT = tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.paint &&
            t.targetId == noneNode.paintIds[1],
      );
      expect(noneStrokeT.keyframes.first.colorValue, equals(0x00000000));
      expect(noneStrokeT.keyframes.last.colorValue, equals(0xFF00CCFF));
    });

    test(
        'case-sensitive CSS custom properties resolve BEFORE animation shorthand expansion, and color-named @keyframes work',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="0 0 200 200">
  <style>
    :root {
      --Dur: 2s;
      --dur: 0.5s;
      --FullAnim: gold var(--Dur) linear forwards;
      --CyanName: cyan;
    }
    @keyframes gold {
      from { opacity: 0; }
      to { opacity: 1; }
    }
    @keyframes red {
      from { opacity: 0.3; }
      to { opacity: 0.9; }
    }
    @keyframes cyan {
      from { transform: translateX(0px); }
      to { transform: translateX(50px); }
    }
    #rGold {
      fill: gold;
      animation: var(--FullAnim);
    }
    #rRed {
      animation-name: red;
      animation-duration: 1s;
      animation-fill-mode: forwards;
    }
    #rCyan {
      animation: var(--CyanName) var(--dur) linear forwards;
    }
  </style>
  <rect id="rGold" width="20" height="20"/>
  <rect id="rRed" width="20" height="20" fill="#111"/>
  <rect id="rCyan" width="20" height="20" fill="#222"/>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      final List<IrTrack> tracks = ir.animations.first.tracks;

      // --Dur (2s = 120f) != --dur (0.5s = 30f), and `@keyframes gold` works while `fill: gold` stays #FFD700!
      final IrNode rGold = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'rGold');
      expect(ir.paints[rGold.paintIds.first].color, equals(0xFFFFD700));
      final IrTrack tGold = tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == rGold.id && t.property == AnimatedProperty.opacity,
      );
      expect(tGold.keyframes.last.frame, closeTo(120.0, 0.5));
      expect(tGold.keyframes.last.scalarValue, closeTo(1.0, 1e-3));

      // `@keyframes red` via `animation-name: red`
      final IrNode rRed = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'rRed');
      final IrTrack tRed = tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == rRed.id && t.property == AnimatedProperty.opacity,
      );
      expect(tRed.keyframes.first.scalarValue, closeTo(0.3, 1e-3));
      expect(tRed.keyframes.last.scalarValue, closeTo(0.9, 1e-3));

      // `@keyframes cyan` via `var(--CyanName)` and `--dur` (0.5s = 30f)
      final IrNode rCyan = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'rCyan');
      final IrTrack tCyan = tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == rCyan.id && t.property == AnimatedProperty.position,
      );
      expect(tCyan.keyframes.last.frame, closeTo(30.0, 0.5));
      expect(tCyan.keyframes.last.vec2X, closeTo(50.0, 1e-3));
    });

    test(
        'transform-origin single vertical keyword, fill-box length offset, static transform wrapper, and 3D/skew/space-tolerant transforms',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="0 0 200 200">
  <style>
    @keyframes spin {
      from { transform: rotateZ( 0deg ); }
      to { transform: rotateZ( 90deg ); }
    }
    @keyframes move3d {
      from { transform: translate3d( 0px , 0px , 0px ) scale3d( 1 , 1 , 1 ); }
      to { transform: translate3d( 30px , 40px , 10px ) scale3d( 2 , 3 , 1 ); }
    }
    @keyframes skewBoth {
      from { transform: skew(0deg, 0deg); }
      to { transform: skew( 20deg , 15deg ); }
    }
    #topOrigin {
      transform-box: fill-box;
      transform-origin: top;
      animation: spin 1s linear forwards;
    }
    #botOrigin {
      transform-box: fill-box;
      transform-origin: bottom;
      animation: spin 1s linear forwards;
    }
    #fillBoxLen {
      transform-box: fill-box;
      transform-origin: 10px 5px;
      animation: spin 1s linear forwards;
    }
    #withStatic {
      animation: move3d 1s linear forwards;
    }
    #skew2 {
      animation: skewBoth 1s linear forwards;
    }
    #static3d {
      transform: translate3d( 12px , 18px , 5px ) rotateZ( 90deg ) scale3d( 2 , 2 , 1 );
    }
  </style>
  <rect id="topOrigin" x="100" y="50" width="40" height="20" fill="#111"/>
  <rect id="botOrigin" x="100" y="50" width="40" height="20" fill="#222"/>
  <rect id="fillBoxLen" x="100" y="50" width="40" height="20" fill="#333"/>
  <rect id="withStatic" x="0" y="0" width="20" height="20" transform="translate(80, 40)" fill="#444"/>
  <rect id="skew2" x="0" y="0" width="20" height="20" fill="#555"/>
  <rect id="static3d" x="0" y="0" width="20" height="20" fill="#666"/>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      final List<IrTrack> tracks = ir.animations.first.tracks;

      // transform-origin: top on rect(100, 50, 40, 20) -> (120, 50)
      final IrNode topN = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'topOrigin');
      expect(topN.transform.anchorX, closeTo(120.0, 1e-3));
      expect(topN.transform.anchorY, closeTo(50.0, 1e-3));

      // transform-origin: bottom on rect(100, 50, 40, 20) -> (120, 70)
      final IrNode botN = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'botOrigin');
      expect(botN.transform.anchorX, closeTo(120.0, 1e-3));
      expect(botN.transform.anchorY, closeTo(70.0, 1e-3));

      // transform-box: fill-box + transform-origin: 10px 5px -> (110, 55)
      final IrNode lenN = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'fillBoxLen');
      expect(lenN.transform.anchorX, closeTo(110.0, 1e-3));
      expect(lenN.transform.anchorY, closeTo(55.0, 1e-3));

      // rotateZ( 90deg ) space-tolerant -> pi/2
      final IrTrack rotT = tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == topN.id && t.property == AnimatedProperty.rotation,
      );
      expect(rotT.keyframes.last.scalarValue, closeTo(math.pi / 2.0, 1e-4));

      // Static SVG transform="translate(80, 40)" preserved on outer wrapper group!
      final IrNode ws = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'withStatic');
      expect(ws.parentId, greaterThanOrEqualTo(0));
      final IrNode wsOuter = ir.compositions.first.nodes[ws.parentId];
      expect(wsOuter.transform.affineMatrix, isNotNull);
      expect(wsOuter.transform.affineMatrix![4], closeTo(80.0, 1e-3));
      expect(wsOuter.transform.affineMatrix![5], closeTo(40.0, 1e-3));
      // translate3d + scale3d tracks on inner node
      final IrTrack posT = tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == ws.id && t.property == AnimatedProperty.position,
      );
      expect(posT.keyframes.last.vec2X, closeTo(30.0, 1e-3));
      expect(posT.keyframes.last.vec2Y, closeTo(40.0, 1e-3));
      final IrTrack scT = tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == ws.id && t.property == AnimatedProperty.scale,
      );
      expect(scT.keyframes.last.vec2X, closeTo(2.0, 1e-3));
      expect(scT.keyframes.last.vec2Y, closeTo(3.0, 1e-3));

      // skew(20deg, 15deg) emits exact QR-decomposed rotation + skew + scale tracks
      final IrNode sk2 = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'skew2');
      final IrTrack sk2Rot = tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == sk2.id && t.property == AnimatedProperty.rotation,
      );
      final IrTrack sk2Skew = tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == sk2.id && t.property == AnimatedProperty.skew,
      );
      final IrTrack sk2Scale = tracks.firstWhere(
        (IrTrack t) =>
            t.targetId == sk2.id && t.property == AnimatedProperty.scale,
      );
      final double ax = 20.0 * math.pi / 180.0;
      final double ay = 15.0 * math.pi / 180.0;
      final double r = sk2Rot.keyframes.last.scalarValue;
      final double s = sk2Skew.keyframes.last.scalarValue;
      final double sx = sk2Scale.keyframes.last.vec2X;
      final double sy = sk2Scale.keyframes.last.vec2Y;
      // Recompose R(r) * SkewX(s) * Scale(sx, sy) and verify == [[1, tan(ax)], [tan(ay), 1]]!
      final Affine2D recomposed = Affine2D.rotate(r)
          .multiply(Affine2D(1, 0, math.tan(s), 1, 0, 0))
          .multiply(Affine2D.scale(sx, sy));
      expect(recomposed.a, closeTo(1.0, 1e-4));
      expect(recomposed.b, closeTo(math.tan(ay), 1e-4));
      expect(recomposed.c, closeTo(math.tan(ax), 1e-4));
      expect(recomposed.d, closeTo(1.0, 1e-4));

      // Static CSS translate3d + rotateZ + scale3d
      final IrNode st3 = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'static3d');
      expect(st3.transform.affineMatrix, isNotNull);
      expect(st3.transform.affineMatrix![4], closeTo(12.0, 1e-3));
      expect(st3.transform.affineMatrix![5], closeTo(18.0, 1e-3));
    });

    test(
        'structural pseudo-classes (:first-of-type, :last-of-type, :only-child, :only-of-type, :nth-last-child, :empty) and @media screen/all/print',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="0 0 200 200">
  <style>
    @media screen {
      rect:first-of-type { fill: #110000; }
      rect:last-of-type { fill: #220000; }
      rect:nth-last-child(2) { stroke: #003300; }
    }
    @media all {
      circle:only-of-type { fill: #000044; }
      .solo rect:only-child { fill: #550055; }
      g:empty { opacity: 0.25; }
    }
    @media print {
      rect { fill: #ffffff !important; }
    }
    @media (prefers-reduced-motion: reduce) {
      rect { opacity: 0.01 !important; }
    }
  </style>
  <g id="list">
    <circle id="cOnlyType" cx="10" cy="10" r="5"/>
    <rect id="rFirstType" x="0" y="0" width="10" height="10"/>
    <rect id="rMid" x="20" y="0" width="10" height="10"/>
    <rect id="rLastType" x="40" y="0" width="10" height="10"/>
  </g>
  <g class="solo">
    <rect id="rOnlyChild" x="60" y="0" width="10" height="10"/>
  </g>
  <g id="emptyGroup"><!-- comment only --></g>
  <g id="nonEmptyGroup"><rect width="5" height="5"/></g>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      int fillOf(String id) {
        final IrNode n =
            ir.compositions.first.nodes.firstWhere((IrNode n) => n.name == id);
        return ir.paints[n.paintIds.first].color;
      }

      // @media print (#ffffff !important) & prefers-reduced-motion MUST NOT apply
      expect(fillOf('rFirstType'), equals(0xFF110000));
      expect(fillOf('rLastType'), equals(0xFF220000));
      expect(fillOf('cOnlyType'), equals(0xFF000044));
      expect(fillOf('rOnlyChild'), equals(0xFF550055));

      // rect:nth-last-child(2) matches rMid (2nd from last in #list!)
      final IrNode rMid = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'rMid');
      expect(rMid.paintIds.length, equals(2));
      expect(ir.paints[rMid.paintIds[1]].color, equals(0xFF003300));
      expect(rMid.opacity, closeTo(1.0, 1e-4));

      // :empty matches emptyGroup (comments ignored) and NOT nonEmptyGroup
      final IrNode emptyG = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'emptyGroup');
      final IrNode nonEmptyG = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'nonEmptyGroup');
      expect(emptyG.opacity, closeTo(0.25, 1e-4));
      expect(nonEmptyG.opacity, closeTo(1.0, 1e-4));
    });

    test(
        'fill="remove" reverts all SMIL track types (translate/scale/rotate/skewX, color, scalar, to-only d) and var() fallbacks work with empty customProps',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="0 0 200 200">
  <style>
    @media screen {
      @keyframes mediaFade {
        from { fill: var(--undefA, #112233); }
        to { fill: var(--undefB, #445566); }
      }
      #gStatic { animation: mediaFade 1s linear forwards; }
    }
    @keyframes gSpin {
      from { transform: rotate(0deg); }
      to { transform: rotate(180deg); }
    }
    #gStatic { animation: gSpin 1s linear forwards; }
  </style>
  <g id="gStatic" transform="translate(25, 35)">
    <rect id="tfRev" width="20" height="20" fill="#102030">
      <animateTransform attributeName="transform" type="translate" from="10 10" to="50 60" begin="0.2s" dur="0.5s"/>
      <animateTransform attributeName="transform" type="scale" from="2 2" to="3 3" begin="0.2s" dur="0.5s"/>
      <animateTransform attributeName="transform" type="rotate" from="10" to="90" begin="0.2s" dur="0.5s"/>
      <animateTransform attributeName="transform" type="skewX" from="5" to="25" begin="0.2s" dur="0.5s"/>
      <animate attributeName="fill" from="#ff0000" to="#00ff00" begin="0.2s" dur="0.5s"/>
    </rect>
  </g>
  <path id="dToOnly" d="M 0 0 L 20 0 L 20 20 Z" fill="#111">
    <animate attributeName="d" to="M 0 0 L 40 0 L 40 40 L 0 40 Z" dur="0.5s"/>
  </path>
  <rect id="varFallback" width="10" height="10" style="fill: var(--missing, #abcdef)"/>
  <rect width="5" height="5" fill="#000">
    <animate attributeName="opacity" from="0" to="1" dur="2s" fill="freeze"/>
  </rect>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      final List<IrTrack> tracks = ir.animations.first.tracks;

      // All 4 animateTransform tracks have leading hold + fill="remove" reversion
      final IrTrack trPos = tracks
          .firstWhere((IrTrack t) => t.property == AnimatedProperty.position);
      expect(trPos.keyframes.first.vec2X, closeTo(0.0, 1e-4));
      expect(trPos.keyframes.last.vec2X, closeTo(0.0, 1e-4));

      final IrTrack trScale = tracks
          .firstWhere((IrTrack t) => t.property == AnimatedProperty.scale);
      expect(trScale.keyframes.first.vec2X, closeTo(1.0, 1e-4));
      expect(trScale.keyframes.last.vec2X, closeTo(1.0, 1e-4));

      final IrTrack trSkew =
          tracks.firstWhere((IrTrack t) => t.property == AnimatedProperty.skew);
      expect(trSkew.keyframes.first.scalarValue, closeTo(0.0, 1e-4));
      expect(trSkew.keyframes.last.scalarValue, closeTo(0.0, 1e-4));

      final IrTrack trColor = tracks
          .firstWhere((IrTrack t) => t.property == AnimatedProperty.color);
      expect(trColor.keyframes.first.colorValue, equals(0xFF102030));
      expect(trColor.keyframes.last.colorValue, equals(0xFF102030));

      // to-only d morph harmonizes base -> to and reverts to base
      final IrNode dNode = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'dToOnly');
      final IrGeometry dGeom = ir.geometries[dNode.geometryIds.first];
      final IrTrack dTr = tracks.firstWhere(
          (IrTrack t) => t.property == AnimatedProperty.pathVertices);
      expect(dTr.keyframes.first.floatListValue, equals(dGeom.coordinates));
      expect(dTr.keyframes.last.floatListValue, equals(dGeom.coordinates));

      // <g id="gStatic" transform="translate(25, 35)"> preserves static transform on wrapper parent
      final IrNode gStatic = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'gStatic');
      final IrNode gWrap = ir.compositions.first.nodes[gStatic.parentId];
      expect(gWrap.transform.affineMatrix, isNotNull);
      expect(gWrap.transform.affineMatrix![4], closeTo(25.0, 1e-3));
      expect(gWrap.transform.affineMatrix![5], closeTo(35.0, 1e-3));

      // var(--missing, #abcdef) works even with zero custom properties defined
      final IrNode vf = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'varFallback');
      expect(ir.paints[vf.paintIds.first].color, equals(0xFFABCDEF));

      // Full compilation to all 3 backends succeeds cleanly
      final Uint8List bytes = Uint8List.fromList(utf8.encode(svg));
      expect(compiler.compileBytes(bytes).bytes, isNotEmpty);
      expect(compiler.compileBytesToFlutterGpu(bytes).bytes, isNotEmpty);
    });
  });

  group('CSS d: path() static & @keyframes morphing', () {
    test(
        'CSS @keyframes d: path() supports single/double quotes, comma offsets, linear/steps(1,end), both/forwards, and topology harmonization',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="0 0 200 200">
  <style>
    @keyframes morphLinear {
      0%, 25% { d: path('M 10 10 L 90 10 L 50 90 Z'); }
      50% { d: path("M 10 10 L 90 10 L 90 90 L 10 90 Z"); }
      75%, 100% { d: PATH( 'M 50 10 C 90 10 90 90 50 90 C 10 90 10 10 50 10 Z' ); }
    }
    @keyframes morphStep {
      0% { d: path('M 0 0 L 20 0 L 20 20 Z'); }
      100% { d: path("M 0 0 L 40 0 L 40 40 L 0 40 Z"); }
    }
    #linearPath { animation: morphLinear 2s linear 1 both; }
    #stepPath { animation: morphStep 1s steps(1, end) 0.5s 1 forwards; }
  </style>
  <path id="linearPath" d="M 10 10 L 90 10 L 50 90 Z" fill="#e63946"/>
  <path id="stepPath" d="M 0 0 L 10 0 L 10 10 Z" fill="#1d3557"/>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      final List<IrTrack> tracks = ir.animations.first.tracks;

      int expectedCoordLen(List<int> verbs) {
        int total = 0;
        for (final int v in verbs) {
          total += switch (v) {
            PathVerb.moveTo || PathVerb.lineTo => 2,
            PathVerb.quadTo => 4,
            PathVerb.cubicTo => 6,
            _ => 0,
          };
        }
        return total;
      }

      // 1. Linear morph with comma-separated offsets + mismatched segment counts
      final IrNode linearNode = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'linearPath');
      final IrGeometry linearGeom = ir.geometries[linearNode.geometryIds.first];
      expect(linearGeom.kind, equals(GeometryKind.morphPath));
      expect(linearGeom.verbs, isNotEmpty);
      final int linCoordCount = expectedCoordLen(linearGeom.verbs);
      expect(linearGeom.coordinates.length, equals(linCoordCount));

      final IrTrack linTrack = tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.geometry &&
            t.targetId == linearNode.geometryIds.first &&
            t.property == AnimatedProperty.pathVertices,
      );
      expect(linTrack.valueType, equals(KeyframeValueType.floatList));
      // 0%, 25%, 50%, 75%, 100% -> 5 keyframes over 120 frames (2s @ 60fps)
      expect(linTrack.keyframes.length, equals(5));
      expect(linTrack.keyframes[0].frame, closeTo(0.0, 1e-3));
      expect(linTrack.keyframes[1].frame, closeTo(30.0, 1e-3));
      expect(linTrack.keyframes[2].frame, closeTo(60.0, 1e-3));
      expect(linTrack.keyframes[3].frame, closeTo(90.0, 1e-3));
      expect(linTrack.keyframes[4].frame, closeTo(120.0, 1e-3));
      // 0% and 25% share the exact same path coordinates; 75% and 100% match.
      expect(
        linTrack.keyframes[0].floatListValue,
        equals(linTrack.keyframes[1].floatListValue),
      );
      expect(
        linTrack.keyframes[3].floatListValue,
        equals(linTrack.keyframes[4].floatListValue),
      );
      for (final IrKeyframe kf in linTrack.keyframes) {
        expect(kf.floatListValue, isNotNull);
        expect(kf.floatListValue!.length, equals(linCoordCount));
      }

      // 2. steps(1, end) + positive delay + forwards fill mode
      final IrNode stepNode = ir.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'stepPath');
      final IrGeometry stepGeom = ir.geometries[stepNode.geometryIds.first];
      expect(stepGeom.kind, equals(GeometryKind.morphPath));
      final int stepCoordCount = expectedCoordLen(stepGeom.verbs);
      expect(stepGeom.coordinates.length, equals(stepCoordCount));

      final IrTrack stepTrack = tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.geometry &&
            t.targetId == stepNode.geometryIds.first &&
            t.property == AnimatedProperty.pathVertices,
      );
      // Holding base at frame 0 (delay=0.5s, fill-mode=forwards), then step
      // hold at frame 30 (0% stop), then final 100% stop at frame 90 (frozen).
      expect(stepTrack.keyframes.length, equals(3));
      expect(stepTrack.keyframes[0].frame, closeTo(0.0, 1e-3));
      expect(
        stepTrack.keyframes[0].interpolation,
        equals(InterpolationMode.hold),
      );
      expect(
        stepTrack.keyframes[0].floatListValue,
        equals(stepGeom.coordinates),
      );
      expect(stepTrack.keyframes[1].frame, closeTo(30.0, 1e-3));
      expect(
        stepTrack.keyframes[1].interpolation,
        equals(InterpolationMode.hold),
      );
      expect(stepTrack.keyframes[2].frame, closeTo(90.0, 1e-3));
      for (final IrKeyframe kf in stepTrack.keyframes) {
        expect(kf.floatListValue, isNotNull);
        expect(kf.floatListValue!.length, equals(stepCoordCount));
      }

      // End-to-end compilation to VANIM & Flutter GPU succeeds cleanly.
      final Uint8List bytes = Uint8List.fromList(utf8.encode(svg));
      expect(compiler.compileBytes(bytes).bytes, isNotEmpty);
      expect(compiler.compileBytesToFlutterGpu(bytes).bytes, isNotEmpty);
    });

    test('Static CSS d: path() overrides <path d="..."> and d: none empties it',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100" viewBox="0 0 100 100">
  <style>
    .from-sheet { d: path('M 10 20 L 80 20 L 80 70 Z'); }
    .with-rule-and-comment { d: path(evenodd, /* comment */ "M 5 5 L 45 5 L 25 45 Z"); }
    .invalid-rule { d: path(bogus, 'M 1 1 L 2 2 Z'); }
    .cleared { d: none; }
  </style>
  <path id="sheetOverride" class="from-sheet" d="M 0 0 L 5 5 Z" fill="#f00"/>
  <path id="inlineOverride" d="M 0 0 L 5 5 Z" style="d: path('M 15 25 L 65 75')" stroke="#0f0"/>
  <path id="cssOnly" class="from-sheet" fill="#00f"/>
  <path id="ruleComment" class="with-rule-and-comment" d="M 0 0 L 1 1 Z" fill="#0ff"/>
  <path id="invalidRuleFallback" class="invalid-rule" d="M 3 4 L 8 9" stroke="#f0f"/>
  <path id="clearedPath" class="cleared" d="M 0 0 L 50 50 Z" fill="#000"/>
</svg>
''';
      final IrDocument ir = frontend.compile(svg);
      IrGeometry geomOf(String id) {
        final IrNode node =
            ir.compositions.first.nodes.firstWhere((IrNode n) => n.name == id);
        return ir.geometries[node.geometryIds.first];
      }

      final IrGeometry sheetGeom = geomOf('sheetOverride');
      expect(
          sheetGeom.verbs,
          equals(<int>[
            PathVerb.moveTo,
            PathVerb.lineTo,
            PathVerb.lineTo,
            PathVerb.close,
          ]));
      expect(
        sheetGeom.coordinates,
        equals(<double>[10.0, 20.0, 80.0, 20.0, 80.0, 70.0]),
      );

      final IrGeometry inlineGeom = geomOf('inlineOverride');
      expect(inlineGeom.verbs, equals(<int>[PathVerb.moveTo, PathVerb.lineTo]));
      expect(
        inlineGeom.coordinates,
        equals(<double>[15.0, 25.0, 65.0, 75.0]),
      );

      final IrGeometry cssOnlyGeom = geomOf('cssOnly');
      expect(cssOnlyGeom.coordinates, equals(sheetGeom.coordinates));

      final IrGeometry ruleCommentGeom = geomOf('ruleComment');
      expect(
        ruleCommentGeom.coordinates,
        equals(<double>[5.0, 5.0, 45.0, 5.0, 25.0, 45.0]),
      );

      final IrGeometry invalidFallbackGeom = geomOf('invalidRuleFallback');
      expect(
        invalidFallbackGeom.coordinates,
        equals(<double>[3.0, 4.0, 8.0, 9.0]),
      );

      final IrGeometry clearedGeom = geomOf('clearedPath');
      expect(clearedGeom.verbs, isEmpty);
      expect(clearedGeom.coordinates, isEmpty);
    });

    test(
        'qwen_doraemon_tea.svg emits AnimatedProperty.pathVertices tracks for CSS d: path() contours',
        () {
      final File svgFile = File(
        '../vector_animations/examples/gallery/assets/qwen_doraemon_tea.svg',
      );
      expect(svgFile.existsSync(), isTrue);
      final String svg = svgFile.readAsStringSync();
      final IrDocument ir = frontend.compile(svg);

      final List<IrTrack> morphTracks = ir.animations.first.tracks
          .where((IrTrack t) => t.property == AnimatedProperty.pathVertices)
          .toList();
      // `kf_head_outline`, `kf_face_contour`, and `kf_arm_contour` animate
      // `d: path(...)`; `kf_face_features` animates `transform: translate(...)`.
      expect(morphTracks.length, equals(3));
      for (final IrTrack t in morphTracks) {
        expect(t.targetKind, equals(TrackTargetKind.geometry));
        expect(t.valueType, equals(KeyframeValueType.floatList));
        expect(t.keyframes.length, greaterThanOrEqualTo(10));
        final IrGeometry geom = ir.geometries[t.targetId];
        expect(geom.kind, equals(GeometryKind.morphPath));
        expect(geom.verbs, isNotEmpty);
        for (final IrKeyframe kf in t.keyframes) {
          expect(kf.floatListValue, isNotNull);
          expect(kf.floatListValue!.length, equals(geom.coordinates.length));
        }
      }

      // `kf_face_features` emits a 22-keyframe position track on the face group.
      final List<IrTrack> posTracks = ir.animations.first.tracks
          .where((IrTrack t) => t.property == AnimatedProperty.position)
          .toList();
      expect(posTracks.length, greaterThanOrEqualTo(4));
      expect(
        posTracks.any((IrTrack t) => t.keyframes.length >= 20),
        isTrue,
      );

      // End-to-end compilation to VANIM & Flutter GPU succeeds cleanly.
      final Uint8List raw = svgFile.readAsBytesSync();
      expect(compiler.compileBytes(raw).bytes, isNotEmpty);
      expect(compiler.compileBytesToFlutterGpu(raw).bytes, isNotEmpty);
    });
  });
}
