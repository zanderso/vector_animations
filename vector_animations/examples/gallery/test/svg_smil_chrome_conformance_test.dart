// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';

/// Directory containing SMIL SVG fixtures and Chrome Blink+Skia ground-truth
/// reference PNGs captured via `dart run tool/capture_svg_css_refs.dart --smil`.
final Directory _corpusDir = Directory('../../../test_corpus/svg_smil');

final class _SmilFrameRef {
  const _SmilFrameRef({required this.timeMs, required this.pngFile});
  final int timeMs;
  final File pngFile;
  String get tag => '${timeMs}ms';
}

final class _SmilCase {
  const _SmilCase({
    required this.name,
    required this.svgFile,
    required this.features,
    required this.frames,
  });
  final String name;
  final File svgFile;
  final List<String> features;
  final List<_SmilFrameRef> frames;
}

List<_SmilCase> _discoverCases() {
  if (!_corpusDir.existsSync()) {
    throw StateError(
      'SMIL SVG Chrome conformance corpus missing at ${_corpusDir.absolute.path}',
    );
  }
  final List<_SmilCase> cases = <_SmilCase>[];
  final List<File> svgFiles = _corpusDir
      .listSync()
      .whereType<File>()
      .where((File f) => f.path.endsWith('.svg'))
      .toList()
    ..sort((File a, File b) => a.path.compareTo(b.path));
  final RegExp frameRegex = RegExp(r'^-(\d+)ms\.png$');

  for (final File svgFile in svgFiles) {
    final String base = svgFile.uri.pathSegments.last;
    final String name = base.substring(0, base.length - 4);
    final File metaFile = File('${_corpusDir.path}/$name-meta.json');
    if (!metaFile.existsSync()) continue;
    final Map<String, Object?> meta =
        jsonDecode(metaFile.readAsStringSync()) as Map<String, Object?>;
    final List<String> features = <String>[
      for (final Object? f
          in (meta['features'] as List<Object?>? ?? const <Object?>[]))
        if (f is String) f,
    ];
    final List<_SmilFrameRef> frames = <_SmilFrameRef>[];
    for (final File f in _corpusDir.listSync().whereType<File>()) {
      final String fn = f.uri.pathSegments.last;
      if (!fn.startsWith('$name-') || !fn.endsWith('ms.png')) continue;
      final RegExpMatch? m = frameRegex.firstMatch(fn.substring(name.length));
      if (m == null) continue;
      frames.add(_SmilFrameRef(timeMs: int.parse(m.group(1)!), pngFile: f));
    }
    frames.sort((_SmilFrameRef a, _SmilFrameRef b) => a.timeMs.compareTo(b.timeMs));
    cases.add(_SmilCase(
      name: name,
      svgFile: svgFile,
      features: features,
      frames: frames,
    ));
  }
  return cases;
}

double _computeRms(Uint8List refRaw, Uint8List actRaw) {
  final int n = math.min(refRaw.length, actRaw.length);
  double sumSq = 0.0;
  for (int i = 0; i < n; i += 4) {
    final bool refEmpty = refRaw[i + 3] == 0;
    final bool actEmpty = actRaw[i + 3] == 0;
    for (int c = 0; c < 4; c++) {
      final int rv = (c < 3 && refEmpty) ? 0 : refRaw[i + c];
      final int av = (c < 3 && actEmpty) ? 0 : actRaw[i + c];
      final double d = (rv - av) / 255.0;
      sumSq += d * d;
    }
  }
  return n > 0 ? math.sqrt(sumSq / n) : 0.0;
}

Future<({int width, int height, Uint8List rgba})> _decodePng(File f) async {
  final ui.Codec codec = await ui.instantiateImageCodec(f.readAsBytesSync());
  final ui.FrameInfo fi = await codec.getNextFrame();
  final ui.Image img = fi.image;
  codec.dispose();
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  final int w = img.width;
  final int h = img.height;
  img.dispose();
  return (width: w, height: h, rgba: bd!.buffer.asUint8List());
}

Future<Uint8List> _renderVanim(
  CompiledAnimation anim,
  double frame,
  int width,
  int height,
) async {
  final AnimationEvaluator eval = AnimationEvaluator(anim);
  final AnimationRenderer renderer = AnimationRenderer(
    animation: anim,
    evaluator: eval,
    enableStaticSubtreeCaching: false,
  );
  eval.evaluateClip(0, frame);
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  canvas.scale(width / anim.size.width, height / anim.size.height);
  renderer.paint(canvas, currentFrame: frame);
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(width, height);
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  renderer.dispose();
  pic.dispose();
  img.dispose();
  return bd!.buffer.asUint8List();
}

Future<Uint8List> _renderVgpu(
  FlutterGpuAnimation anim,
  double frame,
  int width,
  int height,
) async {
  final FlutterGpuRenderer renderer = FlutterGpuRenderer(anim);
  final ui.Image? img = await renderer.renderFrameAsync(frame, width, height);
  expect(img, isNotNull);
  final ByteData? bd = await img!.toByteData(format: ui.ImageByteFormat.rawRgba);
  renderer.dispose();
  return bd!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  final List<_SmilCase> allCases = _discoverCases();
  late FlutterGpuPipelineCache gpuCache;

  setUpAll(() async {
    gpuCache = await FlutterGpuPipelineCache.load();
    // Load a real sans-serif TTF into Flutter's test font registry so `<text>`
    // fixtures render real Latin glyphs instead of Flutter's Ahem solid blocks.
    for (final String path in const <String>[
      '/System/Library/Fonts/Supplemental/Arial.ttf',
      '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
    ]) {
      final File fontFile = File(path);
      if (fontFile.existsSync()) {
        final Uint8List bytes = fontFile.readAsBytesSync();
        final FontLoader loader = FontLoader('sans-serif')
          ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
        await loader.load();
        break;
      }
    }
  });

  tearDownAll(() {
    gpuCache.dispose();
  });

  test('SMIL SVG corpus has Chrome Blink+Skia ground-truth reference PNGs', () {
    expect(allCases.length, greaterThanOrEqualTo(6));
    for (final _SmilCase c in allCases) {
      expect(c.frames, isNotEmpty, reason: 'Missing Chrome PNGs for ${c.name}');
    }
  });

  group('SMIL SVG Chrome Blink+Skia Conformance (T7.3)', () {
    for (final _SmilCase c in allCases) {
      testWidgets('${c.name} (${c.frames.length} frames)', (
        WidgetTester tester,
      ) async {
        await tester.runAsync(() async {
          final Uint8List svgBytes = c.svgFile.readAsBytesSync();
          final CompilationResult vanimRes = compiler.compileBytes(svgBytes);
          final CompiledAnimation vanim =
              await CompiledAnimation.fromBytes(vanimRes.bytes);

          final bool checkVgpu = !c.features.contains('text') &&
              !c.features.contains('mask');
          FlutterGpuAnimation? vgpu;
          if (checkVgpu) {
            final FlutterGpuCompilationResult vgpuRes =
                compiler.compileBytesToFlutterGpu(svgBytes);
            vgpu = await FlutterGpuAnimation.fromBytes(
              vgpuRes.bytes,
              pipelines: gpuCache,
            );
          }

          final double fps = vanim.data.fps;
          // System-font text rendering differs slightly between Chrome CoreText
          // and Flutter's test Ahem/Skia font metrics; filter blurs also vary
          // slightly between Blink Skia and Impeller blur kernels.
          final double maxVanimRms = c.features.contains('text')
              ? 0.14
              : (c.features.contains('feDropShadow') ||
                      c.features.contains('mask'))
                  ? 0.065
                  : 0.035;
          final double maxVgpuRms = c.features.contains('feDropShadow')
              ? 0.085
              : 0.045;

          for (final _SmilFrameRef ref in c.frames) {
            final ({int width, int height, Uint8List rgba}) chrome =
                await _decodePng(ref.pngFile);
            final double frame = (ref.timeMs / 1000.0) * fps;
            final Uint8List vPx = await _renderVanim(
              vanim,
              frame,
              chrome.width,
              chrome.height,
            );
            final double vRms = _computeRms(chrome.rgba, vPx);
            double? gRms;
            if (vgpu != null) {
              final Uint8List gPx = await _renderVgpu(
                vgpu,
                frame,
                chrome.width,
                chrome.height,
              );
              gRms = _computeRms(chrome.rgba, gPx);
            }
            debugPrint(
              '[SMIL-CHROME] ${c.name.padRight(24)}@${ref.tag.padLeft(6)}  '
              'VANIM=${vRms.toStringAsFixed(4)}'
              '${gRms != null ? '  VGPU=${gRms.toStringAsFixed(4)}' : ''}',
            );
            expect(
              vRms,
              lessThanOrEqualTo(maxVanimRms),
              reason: 'VANIM ${c.name}@${ref.tag}',
            );
            if (gRms != null) {
              expect(
                gRms,
                lessThanOrEqualTo(maxVgpuRms),
                reason: 'VGPU ${c.name}@${ref.tag}',
              );
            }
          }
          vgpu?.dispose();
          vanim.dispose();
        });
      });
    }
  });
}
