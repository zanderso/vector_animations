// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

/// Directory containing the `LottieFiles/test-files` conformance suite.
final Directory _corpusDir =
    Directory('../../../test_corpus/lottie_test_files/data');

/// Output directory for visual diff strips (`[AE | VANIM | 4xDiff | VGPU | 4xDiff]`).
final Directory _diffOutDir =
    Directory('test/comparison_screenshots/conformance');

/// Strict RMS & perceptual SSIM pass thresholds against After Effects ground-truth PNGs.
const double _kMaxVanimRms = 0.025;
const double _kMaxVgpuRms = 0.030;
const double _kMinSsim = 0.96;

final class _ConformanceFrameRef {
  const _ConformanceFrameRef({
    required this.frame,
    required this.frameTag,
    required this.pngFile,
  });

  final double frame;
  final String frameTag;
  final File pngFile;
}

final class _ConformanceCase {
  const _ConformanceCase({
    required this.category,
    required this.name,
    required this.jsonFile,
    required this.features,
    required this.frames,
  });

  final String category;
  final String name;
  final File jsonFile;
  final List<String> features;
  final List<_ConformanceFrameRef> frames;

  String get id => '$category/$name';
}

final class _FrameMetrics {
  const _FrameMetrics({
    required this.rms,
    required this.ssim,
    required this.uqi,
    required this.score,
    required this.maxChannelDiff,
    required this.diffPixelRatio,
  });

  final double rms;
  final double ssim;
  final double uqi;
  final double score;
  final int maxChannelDiff;
  final double diffPixelRatio;
}

final class _RecordedResult {
  const _RecordedResult({
    required this.caseId,
    required this.frameTag,
    required this.features,
    required this.vanim,
    required this.vgpu,
  });

  final String caseId;
  final String frameTag;
  final List<String> features;
  final _FrameMetrics vanim;
  final _FrameMetrics vgpu;
}

List<_ConformanceCase> _discoverCases() {
  if (!_corpusDir.existsSync()) {
    throw StateError(
      'LottieFiles/test-files corpus missing at ${_corpusDir.absolute.path}',
    );
  }
  final List<_ConformanceCase> cases = <_ConformanceCase>[];
  final List<Directory> categoryDirs = _corpusDir
      .listSync()
      .whereType<Directory>()
      .toList()
    ..sort((Directory a, Directory b) => a.path.compareTo(b.path));

  final RegExp frameRegex = RegExp(r'^-(\d+)\.png$');

  for (final Directory catDir in categoryDirs) {
    final String category = catDir.uri.pathSegments
        .where((String s) => s.isNotEmpty)
        .last;
    final List<File> jsonFiles = catDir
        .listSync()
        .whereType<File>()
        .where((File f) =>
            f.path.endsWith('.json') && !f.path.endsWith('-meta.json'))
        .toList()
      ..sort((File a, File b) => a.path.compareTo(b.path));

    for (final File jsonFile in jsonFiles) {
      final String base = jsonFile.uri.pathSegments.last;
      final String name = base.substring(0, base.length - 5);

      // Load features from <name>-meta.json if present.
      final List<String> features = <String>[];
      final File metaFile = File('${catDir.path}/$name-meta.json');
      if (metaFile.existsSync()) {
        final Object? decoded = jsonDecode(metaFile.readAsStringSync());
        if (decoded is Map<String, Object?>) {
          final Object? rawFeatures = decoded['features'];
          if (rawFeatures is List<Object?>) {
            for (final Object? f in rawFeatures) {
              if (f is String) features.add(f);
            }
          }
        }
      }

      // Discover all <name>-<frame>.png reference frames.
      final List<_ConformanceFrameRef> frames = <_ConformanceFrameRef>[];
      for (final File f in catDir.listSync().whereType<File>()) {
        final String fn = f.uri.pathSegments.last;
        if (!fn.startsWith('$name-') || !fn.endsWith('.png')) continue;
        final String tail = fn.substring(name.length);
        final RegExpMatch? m = frameRegex.firstMatch(tail);
        if (m == null) continue;
        final String tag = m.group(1)!;
        frames.add(_ConformanceFrameRef(
          frame: double.parse(tag),
          frameTag: tag,
          pngFile: f,
        ));
      }
      frames.sort(
        (_ConformanceFrameRef a, _ConformanceFrameRef b) =>
            a.frame.compareTo(b.frame),
      );
      cases.add(_ConformanceCase(
        category: category,
        name: name,
        jsonFile: jsonFile,
        features: features,
        frames: frames,
      ));
    }
  }
  return cases;
}

/// Zeroes RGB where alpha == 0, matching `LottieFiles/test-files/tools/report`.
Uint8List _maskTransparentRgb(Uint8List rgba) {
  final Uint8List out = Uint8List.fromList(rgba);
  for (int i = 0; i < out.length; i += 4) {
    if (out[i + 3] == 0) {
      out[i] = 0;
      out[i + 1] = 0;
      out[i + 2] = 0;
    }
  }
  return out;
}

/// Computes normalized RGBA RMS and Wang & Bovik 8x8 UQI (matching
/// `sewar.full_ref.uqi` used by `LottieFiles/test-files/tools/report`).
_FrameMetrics _compareImages(
  Uint8List refRaw,
  Uint8List actualRaw,
  int width,
  int height,
) {
  final Uint8List ref = _maskTransparentRgb(refRaw);
  final Uint8List act = _maskTransparentRgb(actualRaw);
  final int n = math.min(ref.length, act.length);

  double sumSq = 0.0;
  int maxCh = 0;
  int diffPx = 0;
  for (int i = 0; i < n; i += 4) {
    int pxMax = 0;
    for (int c = 0; c < 4; c++) {
      final int d = (ref[i + c] - act[i + c]).abs();
      if (d > pxMax) pxMax = d;
      final double dn = d / 255.0;
      sumSq += dn * dn;
    }
    if (pxMax > maxCh) maxCh = pxMax;
    if (pxMax > 2) diffPx++;
  }
  final double rms = n > 0 ? math.sqrt(sumSq / n) : 0.0;
  final double diffPixelRatio = n > 0 ? diffPx / (n / 4.0) : 0.0;

  // 8x8 sliding-window UQI & Wang-Bovik SSIM averaged across the 4 RGBA channels.
  const int ws = 8;
  const int winPixels = ws * ws;
  const double c1 = (0.01 * 255.0) * (0.01 * 255.0);
  const double c2 = (0.03 * 255.0) * (0.03 * 255.0);
  double uqiTotal = 0.0;
  double ssimTotal = 0.0;
  int channelCount = 0;
  for (int c = 0; c < 4; c++) {
    double chSum = 0.0;
    double chSsim = 0.0;
    int winCount = 0;
    for (int y = 0; y <= height - ws; y++) {
      for (int x = 0; x <= width - ws; x++) {
        double sx = 0.0;
        double sy = 0.0;
        double sxx = 0.0;
        double syy = 0.0;
        double sxy = 0.0;
        for (int dy = 0; dy < ws; dy++) {
          int rowIdx = ((y + dy) * width + x) * 4 + c;
          for (int dx = 0; dx < ws; dx++) {
            final double vx = ref[rowIdx].toDouble();
            final double vy = act[rowIdx].toDouble();
            sx += vx;
            sy += vy;
            sxx += vx * vx;
            syy += vy * vy;
            sxy += vx * vy;
            rowIdx += 4;
          }
        }
        final double mx = sx / winPixels;
        final double my = sy / winPixels;
        final double vx = (sxx - sx * mx) / (winPixels - 1);
        final double vy = (syy - sy * my) / (winPixels - 1);
        final double vxy = (sxy - sx * my) / (winPixels - 1);
        final double denom = (vx + vy) * (mx * mx + my * my);
        final double q;
        if (vx + vy <= 1e-12) {
          final double mDenom = mx * mx + my * my;
          q = mDenom <= 1e-12 ? 1.0 : (2.0 * mx * my) / mDenom;
        } else if (denom <= 1e-12) {
          q = 0.0;
        } else {
          q = (4.0 * vxy * mx * my) / denom;
        }
        final double ssim =
            ((2.0 * mx * my + c1) * (2.0 * vxy + c2)) /
                ((mx * mx + my * my + c1) * (vx + vy + c2));
        chSum += q;
        chSsim += ssim;
        winCount++;
      }
    }
    if (winCount > 0) {
      uqiTotal += chSum / winCount;
      ssimTotal += chSsim / winCount;
      channelCount++;
    }
  }
  final double uqi = channelCount > 0 ? uqiTotal / channelCount : 1.0;
  final double ssim = channelCount > 0 ? ssimTotal / channelCount : 1.0;
  final double clamped = uqi.clamp(0.0, 1.0);
  final double score = clamped > 0.95 ? 1.0 : clamped * clamped * clamped;

  return _FrameMetrics(
    rms: rms,
    ssim: ssim,
    uqi: uqi,
    score: score,
    maxChannelDiff: maxCh,
    diffPixelRatio: diffPixelRatio,
  );
}

Future<({int width, int height, Uint8List rgba})> _decodePngFile(File f) async {
  final Uint8List bytes = f.readAsBytesSync();
  final ui.Codec codec = await ui.instantiateImageCodec(bytes);
  final ui.FrameInfo fi = await codec.getNextFrame();
  final ui.Image img = fi.image;
  codec.dispose();
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  final int w = img.width;
  final int h = img.height;
  img.dispose();
  return (width: w, height: h, rgba: bd!.buffer.asUint8List());
}

Future<Uint8List> _renderVanimAtFrame(
  CompiledAnimation anim,
  double frame,
  int width,
  int height,
) async {
  final AnimationEvaluator evaluator = AnimationEvaluator(anim);
  final AnimationRenderer renderer = AnimationRenderer(
    animation: anim,
    evaluator: evaluator,
    enableStaticSubtreeCaching: false,
  );
  evaluator.evaluateClip(0, frame);

  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  final double sx = width / anim.size.width;
  final double sy = height / anim.size.height;
  canvas.save();
  canvas.scale(sx, sy);
  renderer.paint(canvas, currentFrame: frame);
  canvas.restore();

  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(width, height);
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  pic.dispose();
  img.dispose();
  return bd!.buffer.asUint8List();
}

Future<Uint8List> _renderVgpuAtFrame(
  FlutterGpuAnimation anim,
  double frame,
  int width,
  int height,
) async {
  final FlutterGpuRenderer renderer = FlutterGpuRenderer(anim);
  final ui.Image? img = await renderer.renderFrameAsync(frame, width, height);
  expect(img, isNotNull);
  final ByteData? bd = await img!.toByteData(format: ui.ImageByteFormat.rawRgba);
  return bd!.buffer.asUint8List();
}

/// Saves a 5-panel upscaled comparison PNG:
/// `[AE Reference | VANIM | 4x VANIM Diff | FlutterGPU | 4x VGPU Diff]`
/// composited over a subtle dark checkerboard so alpha differences are visible.
Future<void> _saveDiffStrip(
  String filename,
  int w,
  int h,
  Uint8List refRaw,
  Uint8List vanimRaw,
  Uint8List vgpuRaw,
) async {
  final Uint8List ref = _maskTransparentRgb(refRaw);
  final Uint8List vanim = _maskTransparentRgb(vanimRaw);
  final Uint8List vgpu = _maskTransparentRgb(vgpuRaw);

  const int scale = 2;
  const int gap = 4;
  const int panels = 5;
  final int pw = w * scale;
  final int ph = h * scale;
  final int outW = panels * pw + (panels - 1) * gap;
  final int outH = ph;
  final Uint8List out = Uint8List(outW * outH * 4);

  // Fill background divider gray
  for (int i = 0; i < out.length; i += 4) {
    out[i] = 48;
    out[i + 1] = 48;
    out[i + 2] = 48;
    out[i + 3] = 255;
  }

  void blitPanel(int panelIndex, Uint8List src, {bool isDiff = false, Uint8List? diffAgainst}) {
    final int xOff = panelIndex * (pw + gap);
    for (int y = 0; y < ph; y++) {
      final int sy = y ~/ scale;
      for (int x = 0; x < pw; x++) {
        final int sx = x ~/ scale;
        final int si = (sy * w + sx) * 4;
        final int di = (y * outW + xOff + x) * 4;
        if (!isDiff) {
          // Composite over checkerboard
          final bool light = ((x ~/ 8) + (y ~/ 8)).isEven;
          final int bg = light ? 220 : 185;
          final int a = src[si + 3];
          final double af = a / 255.0;
          out[di] = (src[si] * af + bg * (1.0 - af)).round().clamp(0, 255);
          out[di + 1] = (src[si + 1] * af + bg * (1.0 - af)).round().clamp(0, 255);
          out[di + 2] = (src[si + 2] * af + bg * (1.0 - af)).round().clamp(0, 255);
          out[di + 3] = 255;
        } else {
          final Uint8List b = diffAgainst!;
          final int dr = (src[si] - b[si]).abs();
          final int dg = (src[si + 1] - b[si + 1]).abs();
          final int db = (src[si + 2] - b[si + 2]).abs();
          final int da = (src[si + 3] - b[si + 3]).abs();
          out[di] = ((dr + da) * 4).clamp(0, 255);
          out[di + 1] = (dg * 4).clamp(0, 255);
          out[di + 2] = ((db + da) * 4).clamp(0, 255);
          out[di + 3] = 255;
        }
      }
    }
  }

  blitPanel(0, ref);
  blitPanel(1, vanim);
  blitPanel(2, ref, isDiff: true, diffAgainst: vanim);
  blitPanel(3, vgpu);
  blitPanel(4, ref, isDiff: true, diffAgainst: vgpu);

  final Completer<ui.Image> completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    out,
    outW,
    outH,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  final ui.Image img = await completer.future;
  final ByteData? png = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  if (png != null) {
    _diffOutDir.createSync(recursive: true);
    File('${_diffOutDir.path}/$filename').writeAsBytesSync(
      png.buffer.asUint8List(),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  final List<_ConformanceCase> allCases = _discoverCases();
  final List<_RecordedResult> recorded = <_RecordedResult>[];
  late FlutterGpuPipelineCache gpuCache;

  setUpAll(() async {
    gpuCache = await FlutterGpuPipelineCache.load();
  });

  tearDownAll(() {
    final int totalFrames = recorded.length;
    int vanimPassRms = 0;
    int vanimPassSsim = 0;
    int vgpuPassRms = 0;
    int vgpuPassSsim = 0;
    final List<_RecordedResult> vanimFails = <_RecordedResult>[];
    final List<_RecordedResult> vgpuFails = <_RecordedResult>[];

    for (final _RecordedResult r in recorded) {
      if (r.vanim.rms <= _kMaxVanimRms) vanimPassRms++;
      if (r.vanim.ssim >= _kMinSsim) vanimPassSsim++;
      if (r.vanim.rms > _kMaxVanimRms || r.vanim.ssim < _kMinSsim) {
        vanimFails.add(r);
      }
      if (r.vgpu.rms <= _kMaxVgpuRms) vgpuPassRms++;
      if (r.vgpu.ssim >= _kMinSsim) vgpuPassSsim++;
      if (r.vgpu.rms > _kMaxVgpuRms || r.vgpu.ssim < _kMinSsim) {
        vgpuFails.add(r);
      }
    }

    vanimFails.sort(
      (_RecordedResult a, _RecordedResult b) =>
          b.vanim.rms.compareTo(a.vanim.rms),
    );
    vgpuFails.sort(
      (_RecordedResult a, _RecordedResult b) =>
          b.vgpu.rms.compareTo(a.vgpu.rms),
    );

    debugPrint('');
    debugPrint('================ LOTTIEFILES CONFORMANCE SUMMARY ================');
    debugPrint(
      'Cases: ${allCases.length} | Reference frames evaluated: $totalFrames',
    );
    debugPrint(
      'VANIM: RMS<=$_kMaxVanimRms: $vanimPassRms/$totalFrames | '
      'SSIM>=$_kMinSsim: $vanimPassSsim/$totalFrames | Failures: ${vanimFails.length}',
    );
    debugPrint(
      'VGPU : RMS<=$_kMaxVgpuRms: $vgpuPassRms/$totalFrames | '
      'SSIM>=$_kMinSsim: $vgpuPassSsim/$totalFrames | Failures: ${vgpuFails.length}',
    );
    if (vanimFails.isNotEmpty) {
      debugPrint('--- VANIM FAILURES (ranked by RMS) ---');
      for (final _RecordedResult f in vanimFails) {
        debugPrint(
          '  [VANIM] ${f.caseId.padRight(42)} f${f.frameTag.padRight(4)} '
          'RMS=${f.vanim.rms.toStringAsFixed(4)} SSIM=${f.vanim.ssim.toStringAsFixed(4)} '
          'UQI=${f.vanim.uqi.toStringAsFixed(4)} features=${f.features.join(",")}',
        );
      }
    }
    if (vgpuFails.isNotEmpty) {
      debugPrint('--- VGPU FAILURES (ranked by RMS) ---');
      for (final _RecordedResult f in vgpuFails) {
        debugPrint(
          '  [VGPU ] ${f.caseId.padRight(42)} f${f.frameTag.padRight(4)} '
          'RMS=${f.vgpu.rms.toStringAsFixed(4)} SSIM=${f.vgpu.ssim.toStringAsFixed(4)} '
          'UQI=${f.vgpu.uqi.toStringAsFixed(4)} features=${f.features.join(",")}',
        );
      }
    }
    debugPrint('=================================================================');
  });

  test('discovers all 80 LottieFiles conformance tests and 143 reference frames', () {
    expect(allCases.length, equals(80));
    final int totalFrames = allCases.fold<int>(
      0,
      (int sum, _ConformanceCase c) => sum + c.frames.length,
    );
    expect(totalFrames, equals(143));
  });

  group('LottieFiles/test-files visual conformance (80 tests, 143 AE frames)', () {
    for (final _ConformanceCase c in allCases) {
      testWidgets('${c.id} (${c.frames.length} frames)', (
        WidgetTester tester,
      ) async {
        await tester.runAsync(() async {
          final Uint8List rawJson = c.jsonFile.readAsBytesSync();
          final CompilationResult vanimRes = compiler.compileBytes(
            rawJson,
            format: InputAnimationFormat.lottieJson,
            goal: OptimizationGoal.balanced,
          );
          final CompiledAnimation vanimAnim =
              await CompiledAnimation.fromBytes(vanimRes.bytes);

          final FlutterGpuCompilationResult vgpuRes =
              compiler.compileBytesToFlutterGpu(
            rawJson,
            format: InputAnimationFormat.lottieJson,
          );
          final FlutterGpuAnimation vgpuAnim =
              await FlutterGpuAnimation.fromBytes(
            vgpuRes.bytes,
            pipelines: gpuCache,
          );

          final List<String> failures = <String>[];

          for (final _ConformanceFrameRef ref in c.frames) {
            final ({int width, int height, Uint8List rgba}) ae =
                await _decodePngFile(ref.pngFile);
            final Uint8List vanimRgba = await _renderVanimAtFrame(
              vanimAnim,
              ref.frame,
              ae.width,
              ae.height,
            );
            final Uint8List vgpuRgba = await _renderVgpuAtFrame(
              vgpuAnim,
              ref.frame,
              ae.width,
              ae.height,
            );

            final _FrameMetrics vm =
                _compareImages(ae.rgba, vanimRgba, ae.width, ae.height);
            final _FrameMetrics gm =
                _compareImages(ae.rgba, vgpuRgba, ae.width, ae.height);

            recorded.add(_RecordedResult(
              caseId: c.id,
              frameTag: ref.frameTag,
              features: c.features,
              vanim: vm,
              vgpu: gm,
            ));

            final bool vanimOk =
                vm.rms <= _kMaxVanimRms && vm.ssim >= _kMinSsim;
            final bool vgpuOk = gm.rms <= _kMaxVgpuRms && gm.ssim >= _kMinSsim;

            if (!vanimOk || !vgpuOk) {
              await _saveDiffStrip(
                '${c.category}_${c.name}_f${ref.frameTag}.png',
                ae.width,
                ae.height,
                ae.rgba,
                vanimRgba,
                vgpuRgba,
              );
            }

            if (!vanimOk) {
              failures.add(
                'VANIM f${ref.frameTag}: RMS=${vm.rms.toStringAsFixed(4)} '
                'SSIM=${vm.ssim.toStringAsFixed(4)} UQI=${vm.uqi.toStringAsFixed(4)}',
              );
            }
            if (!vgpuOk) {
              failures.add(
                'VGPU  f${ref.frameTag}: RMS=${gm.rms.toStringAsFixed(4)} '
                'SSIM=${gm.ssim.toStringAsFixed(4)} UQI=${gm.uqi.toStringAsFixed(4)}',
              );
            }
          }

          vanimAnim.dispose();

          if (failures.isNotEmpty) {
            fail('${c.id} failed conformance:\n  ${failures.join('\n  ')}');
          }
        });
      });
    }
  });
}
