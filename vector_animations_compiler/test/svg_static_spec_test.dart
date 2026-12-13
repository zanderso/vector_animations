// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

void main() {
  const SvgAnimationFrontend frontend = SvgAnimationFrontend();
  // Minimal 1x1 PNG in base64 for <image> tests
  const String png1x1B64 =
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
  // Minimal 2x1 PNG (width=2, height=1) so aspect-ratio meet/slice/none differ
  final String png2x1B64 = base64Encode(<int>[
    // PNG signature
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    // IHDR chunk: length=13, type=IHDR, width=2, height=1, 8-bit RGBA
    0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x01,
    0x08, 0x06, 0x00, 0x00, 0x00, 0xF4, 0x22, 0x7F, 0x8A,
    // IEND chunk
    0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44,
    0xAE, 0x42, 0x60, 0x82,
  ]);

  group('T6.6 — Gradients & tight Bézier bounds', () {
    test(
        'gradientTransform wires into IrShader.transform for userSpaceOnUse and OBB',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <defs>
    <linearGradient id="gUser" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="100" y2="0" gradientTransform="rotate(90)">
      <stop offset="0" stop-color="#ff0000"/>
      <stop offset="1" stop-color="#0000ff"/>
    </linearGradient>
    <linearGradient id="gObb" gradientTransform="translate(0.25, 0)">
      <stop offset="0" stop-color="#00ff00"/>
      <stop offset="1" stop-color="#ffff00"/>
    </linearGradient>
  </defs>
  <rect id="r1" x="0" y="0" width="100" height="100" fill="url(#gUser)"/>
  <rect id="r2" x="10" y="20" width="40" height="50" fill="url(#gObb)"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrNode r1 =
          doc.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'r1');
      final IrShader s1 = doc.shaders[doc.paints[r1.paintIds.first].shaderId!];
      expect(s1.transform, isNotNull);
      expect(s1.transform![0], closeTo(0.0, 1e-5));
      expect(s1.transform![1], closeTo(1.0, 1e-5));

      final IrNode r2 =
          doc.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'r2');
      final IrShader s2 = doc.shaders[doc.paints[r2.paintIds.first].shaderId!];
      expect(s2.transform, isNotNull);
      // M_bbox(10, 20, 40, 50) * translate(0.25, 0) -> tx = 10 + 40 * 0.25 = 20
      expect(s2.transform![0], closeTo(40.0, 1e-4));
      expect(s2.transform![3], closeTo(50.0, 1e-4));
      expect(s2.transform![4], closeTo(20.0, 1e-4));
      expect(s2.transform![5], closeTo(20.0, 1e-4));
    });

    test(
        'href / xlink:href gradient inheritance copies stops, attrs, and guards cycles',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="100" height="100">
  <defs>
    <linearGradient id="baseGrad" spreadMethod="reflect">
      <stop offset="0%" stop-color="#ff0000"/>
      <stop offset="100%" stop-color="#00ff00"/>
    </linearGradient>
    <linearGradient id="derivedGrad" href="#baseGrad" x1="0" y1="0" x2="0" y2="1"/>
    <linearGradient id="cycA" xlink:href="#cycB"/>
    <linearGradient id="cycB" xlink:href="#cycA"/>
  </defs>
  <rect id="rDerived" x="10" y="20" width="80" height="60" fill="url(#derivedGrad)"/>
  <rect id="rCyc" x="0" y="0" width="10" height="10" fill="url(#cycA)"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrNode rDerived = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'rDerived');
      final IrShader s =
          doc.shaders[doc.paints[rDerived.paintIds.first].shaderId!];
      expect(s.tileMode, equals(CodecTileMode.mirror));
      expect(s.colors, equals(<int>[0xFFFF0000, 0xFF00FF00]));
      expect(s.startX, closeTo(10.0, 1e-4));
      expect(s.startY, closeTo(20.0, 1e-4));
      expect(s.endX, closeTo(10.0, 1e-4));
      expect(s.endY, closeTo(80.0, 1e-4));
    });

    test('SVG 2 radialGradient fr and OBB fx/fy map accurately', () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200">
  <defs>
    <radialGradient id="rgObb" cx="0.5" cy="0.5" r="0.5" fx="0.25" fy="0.75" fr="0.1">
      <stop offset="0" stop-color="#ffffff"/>
      <stop offset="1" stop-color="#000000"/>
    </radialGradient>
  </defs>
  <rect id="box" x="20" y="40" width="100" height="80" fill="url(#rgObb)"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrNode box = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'box');
      final IrShader s = doc.shaders[doc.paints[box.paintIds.first].shaderId!];
      expect(s.kind, equals(ShaderKind.radialGradient));
      expect(s.startX, closeTo(70.0, 1e-4)); // 20 + 0.5*100
      expect(s.startY, closeTo(80.0, 1e-4)); // 40 + 0.5*80
      expect(s.radius, closeTo(50.0, 1e-4)); // 0.5 * max(100, 80)
      expect(s.focalX, closeTo(45.0, 1e-4)); // 20 + 0.25*100
      expect(s.focalY, closeTo(100.0, 1e-4)); // 40 + 0.75*80
      expect(s.focalRadius, closeTo(10.0, 1e-4)); // 0.1 * max(100, 80)
    });

    test(
        '<stop> supports stylesheet rules, CSS var(), currentColor, and monotonic offset clamping',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100" color="#112233">
  <style>
    :root { --accent: #ff0088; }
    .s1 { stop-color: var(--accent); stop-opacity: 50%; }
  </style>
  <defs>
    <linearGradient id="gStops">
      <stop class="s1" offset="0.6"/>
      <stop offset="0.3" stop-color="currentColor"/>
      <stop offset="1.0" stop-color="#0000ff"/>
    </linearGradient>
  </defs>
  <rect id="r" x="0" y="0" width="100" height="100" fill="url(#gStops)"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrNode r =
          doc.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'r');
      final IrShader s = doc.shaders[doc.paints[r.paintIds.first].shaderId!];
      // Monotonic clamping: second stop offset 0.3 clamped up to 0.6!
      expect(s.stops, equals(<double>[0.6, 0.6, 1.0]));
      // Stop 0: #ff0088 with 50% opacity (alpha ~ 128 = 0x80)
      expect(s.colors[0] & 0x00FFFFFF, equals(0x00FF0088));
      expect((s.colors[0] >>> 24) & 0xFF, equals(128));
      // Stop 1: currentColor -> #112233
      expect(s.colors[1], equals(0xFF112233));
    });

    test(
        'tight Bézier bounding box computes exact curve extrema instead of control-point hull',
        () {
      // Cubic Bézier from (0, 0) to (100, 0) with control points at (0, 200) and (100, 200).
      // Control hull maxY = 200, but true curve maxY at t=0.5 is 3*(0.25)*(0.5)*200*2 = 150!
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200">
  <defs>
    <linearGradient id="gTight" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#ff0000"/>
      <stop offset="1" stop-color="#0000ff"/>
    </linearGradient>
  </defs>
  <path id="curve" d="M 0 0 C 0 200 100 200 100 0" fill="url(#gTight)"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrNode curve = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'curve');
      final IrShader s =
          doc.shaders[doc.paints[curve.paintIds.first].shaderId!];
      // endY should be tight curve extremum 150.0, NOT control hull 200.0!
      expect(s.startY, closeTo(0.0, 1e-4));
      expect(s.endY, closeTo(150.0, 1e-3));
    });
  });

  group('T6.6 — Styling, paints, units & traversal', () {
    test('mix-blend-mode, paint-order, currentColor, and <a> traversal', () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <a href="https://example.com" id="link" color="#123456" style="mix-blend-mode: multiply">
    <rect id="box" x="10" y="10" width="40" height="40"
          fill="currentColor" stroke="#ff0000" stroke-width="4"
          paint-order="stroke fill"/>
  </a>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrNode link = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'link');
      expect(link.kind, equals(NodeKind.group));
      expect(link.blendMode, equals(CodecBlendMode.multiply));

      final IrNode box = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'box');
      expect(box.parentId, equals(link.id));
      // paint-order="stroke fill" -> stroke paint comes BEFORE fill paint!
      expect(box.paintIds.length, equals(2));
      expect(doc.paints[box.paintIds[0]].style, equals(CodecPaintStyle.stroke));
      expect(doc.paints[box.paintIds[1]].style, equals(CodecPaintStyle.fill));
      expect(doc.paints[box.paintIds[1]].color, equals(0xFF123456));
    });

    test(
        'inherit keyword and visibility="visible" overriding ancestor visibility="hidden"',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <g id="hidParent" visibility="hidden" opacity="0.5">
    <rect id="stillHidden" x="0" y="0" width="10" height="10" fill="red"/>
    <rect id="revealed" x="20" y="0" width="10" height="10" visibility="visible" opacity="inherit" fill="green"/>
  </g>
  <g id="dispNoneParent" display="none">
    <rect id="staysHidden" x="40" y="0" width="10" height="10" visibility="visible" fill="blue"/>
  </g>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrNode hidParent = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'hidParent');
      final IrNode stillHidden = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'stillHidden');
      final IrNode revealed = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'revealed');
      final IrNode dispNoneParent = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'dispNoneParent');
      final IrNode staysHidden = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'staysHidden');

      expect(hidParent.visible, isTrue,
          reason: 'Must stay traversable for visible descendant');
      expect(stillHidden.visible, isFalse);
      expect(revealed.visible, isTrue);
      expect(revealed.opacity, closeTo(0.5, 1e-4));
      expect(dispNoneParent.visible, isFalse);
      expect(staysHidden.visible, isFalse);
    });

    test(
        'pathLength scaling, odd-length static stroke-dasharray doubling, % opacity & % dasharray',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <line id="plLine" x1="0" y1="0" x2="100" y2="0" pathLength="10"
        stroke="black" stroke-dasharray="2 3" stroke-dashoffset="1"/>
  <line id="oddDash" x1="0" y1="20" x2="100" y2="20"
        stroke="black" stroke-dasharray="5 10 15" opacity="50%" stroke-opacity="25%"/>
  <line id="pctDash" x1="0" y1="40" x2="100" y2="40"
        stroke="black" stroke-dasharray="10% 5%" stroke-dashoffset="20%"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      // 1. pathLength=10 on length-100 line -> 10x dash scale
      final IrNode plLine = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'plLine');
      final IrPaint plStroke = doc.paints[plLine.paintIds.last];
      expect(plStroke.dashArray, equals(<double>[20.0, 30.0]));
      expect(plStroke.dashOffset, closeTo(10.0, 1e-4));

      // 2. Odd-length static dasharray 5 10 15 -> 5 10 15 5 10 15 + % opacity
      final IrNode oddDash = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'oddDash');
      expect(oddDash.opacity, closeTo(0.5, 1e-4));
      final IrPaint oddStroke = doc.paints[oddDash.paintIds.last];
      expect(oddStroke.opacity, closeTo(0.25, 1e-4));
      expect(oddStroke.dashArray, equals(<double>[5, 10, 15, 5, 10, 15]));

      // 3. Percentage dasharray/dashoffset on 100x100 viewport (normalized diag = 100)
      final IrNode pctDash = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'pctDash');
      final IrPaint pctStroke = doc.paints[pctDash.paintIds.last];
      expect(pctStroke.dashArray![0], closeTo(10.0, 1e-4));
      expect(pctStroke.dashArray![1], closeTo(5.0, 1e-4));
      expect(pctStroke.dashOffset, closeTo(20.0, 1e-4));
    });

    test(
        'CSS length units convert px, pt, pc, in, cm, mm, em, rem, and % accurately',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100" font-size="20">
  <g font-size="10">
    <rect id="u1" x="1in" y="1pc" width="12pt" height="2.54cm" fill="red"/>
    <rect id="u2" x="25.4mm" y="2em" width="2rem" height="50%" fill="blue"/>
  </g>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrNode u1 =
          doc.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'u1');
      final IrGeometry g1 = doc.geometries[u1.geometryIds.first];
      expect(g1.params[0], closeTo(96.0, 1e-3)); // 1in = 96px
      expect(g1.params[1], closeTo(16.0, 1e-3)); // 1pc = 16px
      expect(g1.params[2], closeTo(16.0, 1e-3)); // 12pt = 16px
      expect(g1.params[3], closeTo(96.0, 1e-2)); // 2.54cm = 96px

      final IrNode u2 =
          doc.compositions.first.nodes.firstWhere((IrNode n) => n.name == 'u2');
      final IrGeometry g2 = doc.geometries[u2.geometryIds.first];
      expect(g2.params[0], closeTo(96.0, 1e-2)); // 25.4mm = 96px
      expect(g2.params[1], closeTo(20.0, 1e-3)); // 2em @ font-size 10 = 20px
      expect(
          g2.params[2], closeTo(40.0, 1e-3)); // 2rem @ root font-size 20 = 40px
      expect(g2.params[3],
          closeTo(50.0, 1e-3)); // 50% of viewport height 100 = 50px
    });
  });

  group('T6.6 — Clips, masks, CSS filters, images, fonts, text & markers', () {
    test(
        'clipPathUnits="objectBoundingBox", child transform, and <use> inside <clipPath>',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200">
  <defs>
    <rect id="clipSrc" x="0" y="0" width="0.5" height="0.5"/>
    <clipPath id="cpObb" clipPathUnits="objectBoundingBox">
      <use href="#clipSrc" transform="translate(0.25, 0.25)"/>
    </clipPath>
  </defs>
  <rect id="target" x="20" y="40" width="100" height="80" fill="red" clip-path="url(#cpObb)"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrNode target = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'target');
      expect(target.masks.length, equals(1));
      final IrGeometry clipG = doc.geometries[target.masks.first.geometryId];
      // [0.25..0.75] x [0.25..0.75] mapped to bbox (20, 40, 100, 80) -> [45..95] x [60..100]
      final List<double> xs = <double>[
        for (int i = 0; i < clipG.coordinates.length; i += 2)
          clipG.coordinates[i],
      ];
      final List<double> ys = <double>[
        for (int i = 1; i < clipG.coordinates.length; i += 2)
          clipG.coordinates[i],
      ];
      expect(xs.reduce(math.min), closeTo(45.0, 1e-3));
      expect(xs.reduce(math.max), closeTo(95.0, 1e-3));
      expect(ys.reduce(math.min), closeTo(60.0, 1e-3));
      expect(ys.reduce(math.max), closeTo(100.0, 1e-3));
    });

    test(
        'maskUnits, maskContentUnits="objectBoundingBox", and _resolveSvgMask alignment with shapeTf',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200">
  <style>
    #masked {
      transform-box: fill-box;
      transform-origin: center;
      transform: scale(2);
    }
  </style>
  <defs>
    <mask id="mObb" maskUnits="objectBoundingBox" maskContentUnits="objectBoundingBox" x="0" y="0" width="1" height="1">
      <rect x="0" y="0" width="0.5" height="1" fill="white"/>
    </mask>
  </defs>
  <rect id="masked" x="50" y="50" width="40" height="40" fill="red" mask="url(#mObb)"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrNode masked = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'masked');
      expect(masked.matteMode, equals(MatteMode.luma));
      expect(masked.matteSourceNodeId, greaterThanOrEqualTo(0));
      final IrNode matteSrc =
          doc.compositions.first.nodes[masked.matteSourceNodeId];
      // Matte source must carry the exact same shapeTf (fill-box scale(2) around (70, 70))!
      expect(matteSrc.transform.affineMatrix, isNotNull);
      expect(
        matteSrc.transform.affineMatrix![0],
        closeTo(masked.transform.affineMatrix![0], 1e-4),
      );
      expect(
        matteSrc.transform.affineMatrix![4],
        closeTo(masked.transform.affineMatrix![4], 1e-4),
      );
      // maskUnits explicit bounds -> clip mask attached to matteSrc
      expect(matteSrc.masks, isNotEmpty);
      // maskContentUnits="objectBoundingBox" -> child group maps [0..1] to (50, 50, 40, 40)
      final IrNode obbGroup = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.parentId == matteSrc.id);
      expect(obbGroup.transform.affineMatrix,
          equals(<double>[40, 0, 0, 40, 50, 50]));
    });

    test(
        'all 10 CSS filter: functions lower to gaussianBlur, dropShadow, and colorMatrix',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <rect id="fAll" x="0" y="0" width="50" height="50" fill="red"
        style="filter: blur(3px) drop-shadow(2px 4px 5px #112233) grayscale(100%) sepia(50%) saturate(2) hue-rotate(90deg) brightness(1.5) contrast(200%) invert(100%) opacity(50%)"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrNode fAll = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'fAll');
      expect(fAll.effectIds.length, equals(10));
      final List<IrEffect> fxs =
          fAll.effectIds.map((int id) => doc.effects[id]).toList();

      // 0: blur(3px)
      expect(fxs[0].kind, equals(EffectKind.gaussianBlur));
      expect(fxs[0].params, equals(<double>[3.0, 3.0]));
      // 1: drop-shadow(2px 4px 5px #112233)
      expect(fxs[1].kind, equals(EffectKind.dropShadow));
      expect(fxs[1].params, equals(<double>[2.0, 4.0, 5.0]));
      expect(fxs[1].intParams.first, equals(0xFF112233));
      // 2..9: all 8 colorMatrix functions
      for (int i = 2; i < 10; i++) {
        expect(fxs[i].kind, equals(EffectKind.colorMatrix));
        expect(fxs[i].params.length, equals(20));
      }
      // grayscale(100%) row 0 starts with 0.2126
      expect(fxs[2].params[0], closeTo(0.2126, 1e-4));
      // brightness(1.5) diagonal = 1.5
      expect(fxs[6].params[0], closeTo(1.5, 1e-4));
      // contrast(200%): diagonal = 2.0, offset = -0.5 * 255 = -127.5
      expect(fxs[7].params[0], closeTo(2.0, 1e-4));
      expect(fxs[7].params[4], closeTo(-127.5, 1e-3));
      // invert(100%): diagonal = -1.0, offset = 255.0
      expect(fxs[8].params[0], closeTo(-1.0, 1e-4));
      expect(fxs[8].params[4], closeTo(255.0, 1e-3));
      // opacity(50%): alpha scale = 0.5
      expect(fxs[9].params[18], closeTo(0.5, 1e-4));
    });

    test(
        '<image preserveAspectRatio> handles meet, slice, and none alignment + clipping',
        () {
      final String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <image id="imgMeet" x="0" y="0" width="100" height="100" preserveAspectRatio="xMidYMid meet" href="data:image/png;base64,$png2x1B64"/>
  <image id="imgSlice" x="0" y="0" width="100" height="100" preserveAspectRatio="xMidYMid slice" href="data:image/png;base64,$png2x1B64"/>
  <image id="imgNone" x="0" y="0" width="100" height="100" preserveAspectRatio="none" href="data:image/png;base64,$png2x1B64"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrNode meet = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'imgMeet');
      // 2x1 image into 100x100 with meet -> uniform scale 50, centered vertically at ty=25
      expect(meet.transform.affineMatrix![0], closeTo(50.0, 1e-3));
      expect(meet.transform.affineMatrix![3], closeTo(50.0, 1e-3));
      expect(meet.transform.affineMatrix![5], closeTo(25.0, 1e-3));
      expect(meet.masks, isEmpty);

      final IrNode slice = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'imgSlice');
      // 2x1 image into 100x100 with slice -> uniform scale 100, tx=-50, clipped to viewport!
      expect(slice.transform.affineMatrix![0], closeTo(100.0, 1e-3));
      expect(slice.transform.affineMatrix![3], closeTo(100.0, 1e-3));
      expect(slice.transform.affineMatrix![4], closeTo(-50.0, 1e-3));
      expect(slice.masks, isNotEmpty);

      final IrNode none = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'imgNone');
      // 2x1 image stretched to 100x100 -> sx=50, sy=100
      expect(none.transform.affineMatrix![0], closeTo(50.0, 1e-3));
      expect(none.transform.affineMatrix![3], closeTo(100.0, 1e-3));

      // Verify 1x1 still parses cleanly too
      final IrDocument doc1 = frontend.compile(
        '<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32">'
        '<image width="32" height="32" href="data:image/png;base64,$png1x1B64"/>'
        '</svg>',
      );
      expect(doc1.images.length, equals(1));
    });

    test(
        'inline @font-face base64 data URI parses into doc.fonts (IrFontAsset)',
        () {
      // Synthetic SFNT header bytes encoded as base64
      final String fakeFontB64 = base64Encode(<int>[
        0x00,
        0x01,
        0x00,
        0x00,
        0x00,
        0x01,
        0x00,
        0x10,
      ]);
      final String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <style>
    @font-face {
      font-family: 'CustomSVGFont';
      src: url("data:font/ttf;base64,$fakeFontB64") format('truetype');
    }
  </style>
  <text x="10" y="50" font-family="CustomSVGFont">Hi</text>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      expect(doc.fonts.length, equals(1));
      expect(doc.fonts.first.name, equals('CustomSVGFont'));
      expect(doc.fonts.first.bytes.length, equals(8));
    });

    test(
        '<tspan> lowers into IrTextRun, honors dominant-baseline and root <text dx dy>',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100">
  <text id="tInline" x="10" y="50" dx="5" dy="-2" font-size="20" dominant-baseline="middle" fill="#111111">
    Hello <tspan fill="#ff0000" font-weight="bold" font-size="24">World</tspan>
  </text>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final IrNode tNode = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'tInline');
      expect(tNode.kind, equals(NodeKind.text));
      // x = 10 + 5 = 15; y = 50 - 2 + 0.35*20 = 55
      expect(tNode.transform.affineMatrix![4], closeTo(15.0, 1e-3));
      expect(tNode.transform.affineMatrix![5], closeTo(55.0, 1e-3));

      final IrTextConfig cfg = doc.textConfigs[tNode.textConfigId!];
      expect(cfg.runs.length, equals(2));
      expect(cfg.runs[0].text, equals('Hello '));
      expect(cfg.runs[1].text, equals('World'));
      expect(cfg.runs[1].fontWeight, equals(700));
      expect(cfg.runs[1].fontSize, closeTo(24.0, 1e-3));
      expect(doc.paints[cfg.runs[1].fillPaintId!].color, equals(0xFFFF0000));
    });

    test(
        '<marker> supports marker-start, marker-mid, marker-end with orient auto/auto-start-reverse/angle',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200">
  <defs>
    <marker id="arrow" viewBox="0 0 10 10" refX="5" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
      <path d="M 0 0 L 10 5 L 0 10 Z" fill="black"/>
    </marker>
    <marker id="dot" refX="2" refY="2" markerWidth="4" markerHeight="4" orient="45deg" markerUnits="userSpaceOnUse">
      <circle cx="2" cy="2" r="2" fill="red"/>
    </marker>
  </defs>
  <polyline id="pl" points="10,10 110,10 110,110"
            fill="none" stroke="black" stroke-width="2"
            marker-start="url(#arrow)" marker-mid="url(#dot)" marker-end="url(#arrow)"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      final List<IrNode> arrowMarkers = doc.compositions.first.nodes
          .where((IrNode n) => n.name == 'marker_arrow')
          .toList();
      final List<IrNode> dotMarkers = doc.compositions.first.nodes
          .where((IrNode n) => n.name == 'marker_dot')
          .toList();
      expect(arrowMarkers.length, equals(2),
          reason: 'start + end arrow markers');
      expect(dotMarkers.length, equals(1), reason: 'mid dot marker');

      // Start marker at (10, 10) with orient="auto-start-reverse" along +X (0 rad) -> reversed to pi rad!
      // Verify marker's local (5, 5) maps to (10, 10)
      final List<double> mStart = arrowMarkers[0].transform.affineMatrix!;
      final Affine2D tfStart = Affine2D(
        mStart[0],
        mStart[1],
        mStart[2],
        mStart[3],
        mStart[4],
        mStart[5],
      );
      final (double sx, double sy) = tfStart.apply(5.0, 5.0);
      expect(sx, closeTo(10.0, 1e-3));
      expect(sy, closeTo(10.0, 1e-3));
      // Reversed orientation along +X means cos(pi) = -1 -> m[0] < 0
      expect(mStart[0], lessThan(0.0));

      // End marker at (110, 110) moving along +Y (pi/2 rad)
      final List<double> mEnd = arrowMarkers[1].transform.affineMatrix!;
      final Affine2D tfEnd = Affine2D(
        mEnd[0],
        mEnd[1],
        mEnd[2],
        mEnd[3],
        mEnd[4],
        mEnd[5],
      );
      final (double ex, double ey) = tfEnd.apply(5.0, 5.0);
      expect(ex, closeTo(110.0, 1e-3));
      expect(ey, closeTo(110.0, 1e-3));

      // Mid marker at (110, 10) with fixed orient="45deg"
      final List<double> mMid = dotMarkers.first.transform.affineMatrix!;
      final Affine2D tfMid = Affine2D(
        mMid[0],
        mMid[1],
        mMid[2],
        mMid[3],
        mMid[4],
        mMid[5],
      );
      final (double mx, double my) = tfMid.apply(2.0, 2.0);
      expect(mx, closeTo(110.0, 1e-3));
      expect(my, closeTo(10.0, 1e-3));
      expect(mMid[0], closeTo(math.cos(math.pi / 4), 1e-3));
    });

    test(
        '<text> and <tspan> honor paint-order attribute, inline CSS style, and <g> inheritance',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="300" height="200">
  <text id="tDefault" x="10" y="30" fill="#ffffff" stroke="#45b4e2" stroke-width="6">Default</text>
  <text id="tAttr" x="10" y="60" fill="#ffffff" stroke="#45b4e2" stroke-width="6" paint-order="stroke">Attr</text>
  <text id="tStyle" x="10" y="90" fill="#ffffff" stroke="#45b4e2" stroke-width="6" style="paint-order: stroke fill">Style</text>
  <g paint-order="stroke">
    <text id="tInherited" x="10" y="120" fill="#ffffff" stroke="#45b4e2" stroke-width="6">Inherited</text>
  </g>
  <text id="tTspan" x="10" y="150" fill="#ffffff" stroke="#45b4e2" stroke-width="6">
    Normal <tspan paint-order="stroke">StrokeFirst</tspan>
  </text>
  <text id="tTspanOverride" x="10" y="180" fill="#ffffff" stroke="#45b4e2" stroke-width="6" paint-order="stroke">
    ParentStroke <tspan paint-order="fill">ChildFill</tspan>
  </text>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      IrTextConfig textConfigFor(String name) {
        final IrNode node = doc.compositions.first.nodes
            .firstWhere((IrNode n) => n.name == name);
        return doc.textConfigs[node.textConfigId!];
      }

      expect(textConfigFor('tDefault').strokeFirst, isFalse);
      expect(textConfigFor('tAttr').strokeFirst, isTrue);
      expect(textConfigFor('tStyle').strokeFirst, isTrue);
      expect(textConfigFor('tInherited').strokeFirst, isTrue);

      final IrTextConfig tspanCfg = textConfigFor('tTspan');
      expect(tspanCfg.runs, hasLength(2));
      expect(tspanCfg.runs[0].strokeFirst, isFalse);
      expect(tspanCfg.runs[1].strokeFirst, isTrue);

      final IrTextConfig overrideCfg = textConfigFor('tTspanOverride');
      expect(overrideCfg.runs, hasLength(2));
      expect(overrideCfg.strokeFirst, isTrue);
      expect(overrideCfg.runs[0].strokeFirst, isTrue);
      expect(overrideCfg.runs[1].strokeFirst, isFalse);
    });
  });

  group('Shared <use> sub-compositions', () {
    test(
        'repeated <use href="#flower"> emits NodeKind.precomp referencing a single shared IrComposition with clipToBounds == false',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200">
  <defs>
    <g id="flower">
      <path d="M0 0 C-8 -6 -12 -14 -4 -18 C4 -14 8 -6 0 0 Z" fill="#bc9bec"/>
      <circle cx="0" cy="0" r="3" fill="#d9b43d"/>
    </g>
  </defs>
  <use id="f1" href="#flower" transform="translate(40 50)"/>
  <use id="f2" href="#flower" transform="translate(100 80) rotate(30)"/>
  <use id="f3" href="#flower" transform="translate(150 120) scale(1.2)"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      expect(doc.compositions.length, equals(2));
      final IrComposition subComp = doc.compositions[1];
      expect(subComp.name, equals('use_flower'));
      expect(subComp.clipToBounds, isFalse);

      final List<IrNode> precomps = doc.compositions.first.nodes
          .where((IrNode n) => n.kind == NodeKind.precomp)
          .toList();
      expect(precomps.length, equals(3));
      expect(precomps.every((IrNode n) => n.precompIndex == 1), isTrue);

      // Verify full compile + codec roundtrip preserves clipToBounds == false
      final CompilationResult compiled = const VectorAnimationCompiler()
          .compileSvg(svg, goal: OptimizationGoal.balanced);
      final VectorAnimationData decoded =
          const VectorAnimationsCodec().decode(compiled.bytes);
      expect(decoded.compositions.length, equals(2));
      expect(decoded.compositions[1].clipToBounds, isFalse);
      expect(
        decoded.compositions.first.nodes
            .where((NodeData n) => n.kind == NodeKind.precomp)
            .length,
        equals(3),
      );
    });

    test(
        'nested <use> (#cluster using #flower, root using #cluster multiple times) shares sub-compositions recursively without node explosion',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="300" height="300">
  <defs>
    <g id="flower">
      <path d="M0 0 L-6 -10 L6 -10 Z" fill="#9671d0"/>
      <path d="M0 0 L6 10 L-6 10 Z" fill="#bc9bec"/>
      <circle r="2" fill="#d9b43d"/>
    </g>
    <g id="cluster">
      <path d="M-20 0 L20 0" stroke="#3c481d" stroke-width="2"/>
      <use href="#flower" transform="translate(-15 -5)"/>
      <use href="#flower" transform="translate(0 5) rotate(25)"/>
      <use href="#flower" transform="translate(15 -5) scale(0.9)"/>
    </g>
  </defs>
  <use href="#cluster" transform="translate(50 50)"/>
  <use href="#cluster" transform="translate(150 50) rotate(20)"/>
  <use href="#cluster" transform="translate(250 50) rotate(-20)"/>
  <use href="#cluster" transform="translate(100 150) scale(1.1)"/>
  <use href="#cluster" transform="translate(200 150) scale(0.8)"/>
  <use href="#flower" transform="translate(150 240)"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      // Root + #cluster + #flower = 3 compositions total
      expect(doc.compositions.length, equals(3));
      expect(
        doc.compositions.skip(1).every((IrComposition c) => !c.clipToBounds),
        isTrue,
      );
      final int totalNodes = doc.compositions
          .fold<int>(0, (int sum, IrComposition c) => sum + c.nodes.length);
      // Without sharing: 5 clusters * (1 + 3*4) + 4 = 69+ nodes; with sharing: ~15 nodes
      expect(totalNodes, lessThan(25));
      // Cluster sub-composition itself contains precomp references to #flower
      final IrComposition clusterComp = doc.compositions
          .firstWhere((IrComposition c) => c.name == 'use_cluster');
      final int flowerCompIdx = doc.compositions
          .indexWhere((IrComposition c) => c.name == 'use_flower');
      expect(flowerCompIdx, greaterThan(0));
      expect(
        clusterComp.nodes
            .where((IrNode n) =>
                n.kind == NodeKind.precomp && n.precompIndex == flowerCompIdx)
            .length,
        equals(3),
      );
    });

    test(
        '<use> with different inherited fill or color/currentColor produces distinct sub-compositions with distinct paint colors (zero style bleed)',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="240" height="120">
  <defs>
    <g id="petal">
      <path d="M-10 0 C-10 -15 10 -15 10 0 Z"/>
      <circle cx="0" cy="-4" r="3" fill="currentColor"/>
    </g>
  </defs>
  <use id="redPetal" href="#petal" x="40" y="60" fill="#ff0000" color="#ffff00"/>
  <use id="bluePetal" href="#petal" x="120" y="60" fill="#0000ff" color="#00ffff"/>
  <use id="redPetal2" href="#petal" x="200" y="60" fill="#ff0000" color="#ffff00"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      // Two distinct inherited style variants: (red+yellow) shared by redPetal & redPetal2, and (blue+cyan) for bluePetal.
      expect(doc.compositions.length, equals(3));
      final IrNode red1 = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'redPetal');
      final IrNode blue = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'bluePetal');
      final IrNode red2 = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'redPetal2');

      expect(red1.kind, equals(NodeKind.precomp));
      expect(blue.kind, equals(NodeKind.precomp));
      expect(red2.kind, equals(NodeKind.precomp));
      expect(red1.precompIndex, equals(red2.precompIndex));
      expect(red1.precompIndex, isNot(equals(blue.precompIndex)));

      Set<int> colorsInComp(int compIdx) {
        final Set<int> out = <int>{};
        for (final IrNode n in doc.compositions[compIdx].nodes) {
          for (final int pid in n.paintIds) {
            out.add(doc.paints[pid].color);
          }
        }
        return out;
      }

      expect(
        colorsInComp(red1.precompIndex!),
        containsAll(<int>[0xFFFF0000, 0xFFFFFF00]),
      );
      expect(
        colorsInComp(blue.precompIndex!),
        containsAll(<int>[0xFF0000FF, 0xFF00FFFF]),
      );
    });

    test('cyclic <use> (#a -> #b -> #a) terminates cleanly', () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <defs>
    <g id="a">
      <rect width="10" height="10" fill="#ff0000"/>
      <use href="#b" x="10"/>
    </g>
    <g id="b">
      <circle cx="5" cy="5" r="4" fill="#00ff00"/>
      <use href="#a" y="10"/>
    </g>
  </defs>
  <use href="#a" x="0" y="0"/>
  <use href="#a" x="50" y="0"/>
  <use href="#b" x="0" y="50"/>
  <use href="#b" x="50" y="50"/>
  <rect id="afterCycle" x="80" y="80" width="10" height="10" fill="#0000ff"/>
</svg>
''';
      final IrDocument doc = frontend.compile(svg);
      expect(
        doc.compositions.first.nodes.any((IrNode n) => n.name == 'afterCycle'),
        isTrue,
      );
      expect(doc.validateReferences(), isEmpty);
    });

    test(
        'qwen_lilac.svg uses shared precomps, keeps total nodes well under 1,000, and produces balanced VANIM smaller than 15.5 KB source SVG',
        () {
      final File svgFile =
          File('../vector_animations/examples/gallery/assets/qwen_lilac.svg');
      expect(svgFile.existsSync(), isTrue);
      final String src = svgFile.readAsStringSync();
      final int sourceBytes = utf8.encode(src).length;

      final CompilationResult compiled = const VectorAnimationCompiler()
          .compileSvg(src, goal: OptimizationGoal.balanced);
      final VectorAnimationData decoded =
          const VectorAnimationsCodec().decode(compiled.bytes);

      expect(decoded.compositions.length, greaterThan(1));
      expect(
        decoded.compositions
            .skip(1)
            .every((CompositionData c) => !c.clipToBounds),
        isTrue,
      );
      final int totalNodes = decoded.compositions.fold<int>(
        0,
        (int sum, CompositionData c) => sum + c.nodes.length,
      );
      expect(
        totalNodes,
        lessThan(1000),
        reason:
            'Shared precomps should keep qwen_lilac.svg well under 1,000 nodes',
      );
      expect(
        compiled.bytes.length,
        lessThan(sourceBytes),
        reason:
            'Balanced VANIM (${compiled.bytes.length} B) should be smaller than source SVG ($sourceBytes B)',
      );
    });
  });
}
