// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

void main() {
  final Directory corpusDir = Directory('../test_corpus/svg_css');
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();

  test('CSS-animated SVG conformance corpus is present', () {
    expect(corpusDir.existsSync(), isTrue);
    final List<File> svgs = corpusDir
        .listSync()
        .whereType<File>()
        .where((File f) => f.path.endsWith('.svg'))
        .toList();
    expect(svgs.length, greaterThanOrEqualTo(13));
  });

  final List<File> svgFiles = corpusDir
      .listSync()
      .whereType<File>()
      .where((File f) => f.path.endsWith('.svg'))
      .toList()
    ..sort((File a, File b) => a.path.compareTo(b.path));

  group('CSS-animated SVG conformance compiler tests', () {
    for (final File svgFile in svgFiles) {
      final String base = svgFile.uri.pathSegments.last;
      final String name = base.substring(0, base.length - 4);
      test('compiles $name to IR, VANIM, and Flutter GPU', () {
        final String src = svgFile.readAsStringSync();
        final File metaFile = File('${corpusDir.path}/$name-meta.json');
        expect(metaFile.existsSync(), isTrue, reason: 'Missing meta for $name');
        final Map<String, Object?> meta =
            jsonDecode(metaFile.readAsStringSync()) as Map<String, Object?>;
        final double cycleSec = ((meta['cycleMs']! as num).toDouble()) / 1000.0;

        final IrDocument ir = const SvgAnimationFrontend().compile(src);
        expect(ir.compositions, isNotEmpty);
        expect(ir.animations, isNotEmpty);
        expect(
          ir.animations.first.tracks,
          isNotEmpty,
          reason: '$name should lower CSS @keyframes into IR animation tracks',
        );
        final double actualSec =
            (ir.animations.first.outPoint - ir.animations.first.inPoint) /
                ir.fps;
        expect(
          actualSec,
          closeTo(cycleSec, 0.05),
          reason: '$name cycle duration should match ${cycleSec}s',
        );

        final Uint8List bytes = Uint8List.fromList(utf8.encode(src));
        final CompilationResult vanim = compiler.compileBytes(bytes);
        expect(vanim.bytes, isNotEmpty);
        final FlutterGpuCompilationResult vgpu =
            compiler.compileBytesToFlutterGpu(bytes);
        expect(vgpu.bytes, isNotEmpty);
      });
    }

    test(
        'package:csslib AST handles attribute selectors, !important, :not(), and CSS custom properties',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" viewBox="0 0 128 128">
  <style>
    :root { --primary: #ff006e; --shift: 40px; }
    @keyframes slideVar {
      from { transform: translateX(0px); fill: var(--primary); }
      to { transform: translateX(var(--shift)); fill: var(--missing, #2a9d8f); }
    }
    rect[data-role="hero"]:not(.disabled) {
      fill: #111111 !important;
      animation: slideVar 1s linear infinite;
    }
    #hero {
      fill: #333333;
    }
  </style>
  <rect id="hero" data-role="hero" x="10" y="10" width="40" height="40" style="fill: #222222"/>
  <rect class="disabled" data-role="hero" x="60" y="10" width="40" height="40" fill="#cccccc"/>
</svg>
''';
      final IrDocument ir = const SvgAnimationFrontend().compile(svg);
      // Stylesheet `!important` beats normal `#hero` and normal inline `style="fill: #222222"`
      expect(
        ir.paints.any((IrPaint p) => (p.color & 0x00FFFFFF) == 0x00111111),
        isTrue,
      );
      // Keyframe `var(--primary)` -> #ff006e and `var(--missing, #2a9d8f)` -> #2a9d8f
      final IrTrack colorTrack = ir.animations.first.tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.color,
      );
      expect(colorTrack.keyframes.first.colorValue & 0x00FFFFFF,
          equals(0x00FF006E));
      expect(colorTrack.keyframes.last.colorValue & 0x00FFFFFF,
          equals(0x002A9D8F));
      // Keyframe `translateX(var(--shift))` -> +40px
      final IrTrack posTrack = ir.animations.first.tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.position,
      );
      expect(posTrack.keyframes.last.vec2X, closeTo(40.0, 1e-3));
      // `.disabled` rect excluded by `:not(.disabled)`, so only 1 node has tracks
      final Set<int> animatedNodes = ir.animations.first.tracks
          .where((IrTrack t) => t.targetKind == TrackTargetKind.node)
          .map((IrTrack t) => t.targetId)
          .toSet();
      expect(animatedNodes.length, equals(1));
    });

    test('path_parsing, csslib color parsing, and image_size_getter utilities',
        () {
      // package:path_parsing — compact arc flags without whitespace + quad + close
      final (List<int> verbs, List<double> coords) =
          parseSvgPathData('M10 20a25 25 0 0150 0Q40 50 10 20Z');
      expect(verbs, isNotEmpty);
      expect(verbs.first, equals(PathVerb.moveTo));
      expect(verbs.last, equals(PathVerb.close));
      expect(verbs.contains(PathVerb.cubicTo), isTrue);
      expect(coords.length, greaterThanOrEqualTo(8));

      // package:csslib color parsing — hex3/4/6/8, rgb/rgba, hsl/hsla, 148 named colors
      expect(parseCssColor('#f0a'), equals(0xFFFF00AA));
      expect(parseCssColor('#f0a8'), equals(0x88FF00AA));
      expect(parseCssColor('#112233'), equals(0xFF112233));
      expect(parseCssColor('#11223380'), equals(0x80112233));
      expect(parseCssColor('rgb(10, 20, 30)'), equals(0xFF0A141E));
      expect(parseCssColor('rgba(10, 20, 30, 0.5)'), equals(0x800A141E));
      expect(parseCssColor('rgb(100% 0% 50% / 50%)'), equals(0x80FF0080));
      expect(parseCssColor('hsl(120deg, 100%, 50%)'), equals(0xFF00FF00));
      expect(parseCssColor('hsla(240, 100%, 50%, 0.5)'), equals(0x800000FF));
      expect(parseCssColor('rebeccapurple'), equals(0xFF663399));
      expect(parseCssColor('aliceblue'), equals(0xFFF0F8FF));
      expect(parseCssColor('cornflowerblue'), equals(0xFF6495ED));
      expect(parseCssColor('papayawhip'), equals(0xFFFFEFD5));
      expect(parseCssColor('transparent'), equals(0x00000000));
      expect(parseCssColor('transparent', allowTransparent: false), isNull);
      expect(parseCssColor('none'), isNull);
      // Malformed CSS color strings degrade to null instead of throwing.
      expect(parseCssColor('@import ;;; {{{'), isNull);

      // Malformed CSS inside `<style>` or `style="..."` does not crash compilation
      // (e.g. `@import ;` and `@stylet { }` throw TypeError in csslib 1.0.2).
      const String malformedCssSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64" viewBox="0 0 64 64">
  <style>@import ; @supports () { } @stylet { }</style>
  <rect x="0" y="0" width="32" height="32" fill="aliceblue" style="@import ; @stylet { }"/>
</svg>
''';
      final IrDocument malformedIr =
          const SvgAnimationFrontend().compile(malformedCssSvg);
      expect(
        malformedIr.paints.any((IrPaint p) => p.color == 0xFFF0F8FF),
        isTrue,
      );

      // package:image_size_getter — probes PNG format & dimensions from header bytes
      final Uint8List png256 =
          File('${corpusDir.path}/css_rotate_origin-0ms.png').readAsBytesSync();
      final (CodecImageFormat fmt, int w, int h) = inspectEncodedImage(png256);
      expect(fmt, equals(CodecImageFormat.png));
      expect(w, equals(256));
      expect(h, equals(256));
    });
  });
}
