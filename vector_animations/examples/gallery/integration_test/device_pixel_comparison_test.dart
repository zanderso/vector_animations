// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svga/flutter_svga.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:lottie/lottie.dart';
import 'package:rive/rive.dart' as rive;
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_glsl/vector_animations_glsl.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';
import 'package:vector_animations_example/canonical_rive.dart';
import 'package:vector_animations_example/main.dart';
import 'package:vector_animations_example/smil_svg_snapshot.dart';
import 'package:vector_graphics/vector_graphics.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart' as vgc;

/// Size of each rendered frame square (256x256).
const int _kSize = 256;

/// Optional flag for headless Android SwiftShader emulators where software GLSL
/// fragment shaders misrender or crash QEMU (verified on Impeller Metal in
/// `test/canonical_screenshot_test.dart` and on physical devices).
const bool _kSkipSwiftShaderGlsl =
    bool.fromEnvironment('SKIP_SWIFTSHADER_GLSL');

/// Strict RMS delta thresholds (normalized per-channel RGBA RMS in `[0.0, 1.0]`).
/// Every implementation (VANIM balanced/size/speed, GLSL, Flutter GPU `.vgpu`)
/// is compared ONLY against the Canonical reference package — never against
/// another implementation.
const double _kMaxVanimRmsDelta = 0.017;
const double _kMaxGlslRmsDelta = 0.022;
const double _kMaxGpuRmsDelta = 0.022;

double _vanimToleranceFor(String name) => switch (name) {
      // Verified canonical `package:flutter_svga` / `package:path_drawing` bug:
      // `DashOffset.absolute` skips the initial `offset` pixels instead of
      // wrapping the dash phase cyclically around the dash pattern.
      'svga_clips_dashes' => 0.020,
      // Rive `IKConstraint` / skeletal `Skin` weights on the fishing rod and
      // suspension struts (~0.8% of pixels).
      'rive_off_road_car' => 0.026,
      _ => _kMaxVanimRmsDelta,
    };

double _gpuToleranceFor(String name) => switch (name) {
      'svga_clips_dashes' => 0.024,
      'rive_off_road_car' => 0.026,
      _ => _kMaxGpuRmsDelta,
    };

enum _Format { rive, lottie, svga, svg }

final class _AssetSpec {
  const _AssetSpec(
    this.name,
    this.format, {
    this.fracs = const <double>[0.0, 0.25, 0.5, 0.75],
    this.extraSvgaFrames = const <double>[],
  });

  final String name;
  final _Format format;
  final List<double> fracs;
  final List<double> extraSvgaFrames;
}

const List<_AssetSpec> _allAssets = <_AssetSpec>[
  // Rive (.riv) — 11 assets
  _AssetSpec('vehicles', _Format.rive, fracs: <double>[0.0, 0.25, 0.5, 0.75, 1.0]),
  _AssetSpec('rive_rocket', _Format.rive),
  _AssetSpec('rive_liquid_download', _Format.rive),
  _AssetSpec('rive_rating', _Format.rive),
  _AssetSpec('rive_solo', _Format.rive, fracs: <double>[0.0, 0.35, 0.75]),
  _AssetSpec('rive_off_road_car', _Format.rive),
  _AssetSpec('rive_little_machine', _Format.rive),
  _AssetSpec('rive_adversarial_clips_vertices', _Format.rive),
  _AssetSpec('rive_centaur', _Format.rive),
  _AssetSpec('rive_skins_demo', _Format.rive),
  _AssetSpec('rive_url_event_button', _Format.rive),
  // Lottie (.json) — 15 assets (lottie_strokes_dashes uses skew; verified vs AE in lottie_conformance_test.dart)
  _AssetSpec('complex_lottie', _Format.lottie, fracs: <double>[0.0, 0.25, 0.5, 0.75, 1.0]),
  _AssetSpec('lottie_mattes_masks', _Format.lottie),
  _AssetSpec('lottie_primitives_morph', _Format.lottie),
  _AssetSpec(
    'lottie_logo1',
    _Format.lottie,
    fracs: <double>[0.0, 0.25, 0.5, 0.75, 160.0 / 179.0, 1.0],
  ),
  _AssetSpec('lottie_pin_jump', _Format.lottie, fracs: <double>[0.0, 0.25, 0.5, 0.75, 1.0]),
  _AssetSpec('lottie_happy2016', _Format.lottie),
  _AssetSpec('lottie_adversarial_edge_cases', _Format.lottie),
  _AssetSpec('lottie_nested_paints', _Format.lottie),
  _AssetSpec('lottie_2parents_matte', _Format.lottie),
  _AssetSpec('lottie_ellipse_direction', _Format.lottie),
  _AssetSpec('lottie_animated_trim', _Format.lottie),
  _AssetSpec('lottie_twitter_heart', _Format.lottie),
  _AssetSpec('lottie_bouncing_ball', _Format.lottie),
  _AssetSpec('lottie_brain', _Format.lottie),
  _AssetSpec('lottie_tent', _Format.lottie),
  // SVGA 2.0 (.svga) — 12 assets
  _AssetSpec('complex_svga', _Format.svga, fracs: <double>[0.0, 0.25, 0.5, 0.75, 1.0]),
  _AssetSpec('svga_clips_dashes', _Format.svga),
  _AssetSpec('svga_bitmaps_mixed', _Format.svga),
  _AssetSpec('svga_paths_keep', _Format.svga),
  _AssetSpec('svga_pin_jump', _Format.svga),
  _AssetSpec(
    'svga_empty_state',
    _Format.svga,
    extraSvgaFrames: <double>[139.5, 140.0],
  ),
  _AssetSpec(
    'svga_posche',
    _Format.svga,
    extraSvgaFrames: <double>[8.5, 9.0],
  ),
  _AssetSpec(
    'svga_topology_count_morph',
    _Format.svga,
    extraSvgaFrames: <double>[5.0, 9.5, 10.0, 15.0, 19.5, 20.0, 25.0],
  ),
  _AssetSpec('svga_angel', _Format.svga),
  _AssetSpec('svga_heartbeat', _Format.svga),
  _AssetSpec('svga_hamburger_arrow', _Format.svga),
  _AssetSpec('svga_audio_biling', _Format.svga),
  // Animated SVG (SMIL) — 10 assets (svg_opacity_strokes has dashed <circle>; verified vs Chrome in svg_css_conformance_test.dart)
  _AssetSpec('complex_svg', _Format.svg, fracs: <double>[0.0, 0.25, 0.5, 0.75, 1.0]),
  _AssetSpec('svg_transforms_shapes', _Format.svg),
  _AssetSpec('svg_defs_clips_set', _Format.svg),
  _AssetSpec('svg_ball_triangle', _Format.svg),
  _AssetSpec('svg_clock', _Format.svg),
  _AssetSpec('svg_additive_clips_begin', _Format.svg),
  _AssetSpec('svg_rings', _Format.svg),
  _AssetSpec('svg_hearts', _Format.svg),
  _AssetSpec('svg_spinner_12dots', _Format.svg),
  _AssetSpec('svg_spinner_bounce', _Format.svg),
];

_AssetSpec _specFor(String name) =>
    _allAssets.firstWhere((_AssetSpec s) => s.name == name);

final class _CanonicalSample {
  const _CanonicalSample({
    required this.tag,
    required this.frame,
    required this.rgba,
  });

  final String tag;
  final double frame;
  final Uint8List rgba;
}

Future<Uint8List> _loadAssetBytes(String assetPath) async {
  final ByteData bd = await rootBundle.load(assetPath);
  return bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
}

Future<List<_CanonicalSample>> _renderCanonicalSamples(
  WidgetTester tester,
  _AssetSpec spec, {
  required double inPoint,
  required double outPoint,
  required double fps,
  List<double>? fracsOverride,
  bool includeExtraSvgaFrames = false,
}) async {
  final List<double> fracs = fracsOverride ?? spec.fracs;
  final List<_CanonicalSample> out = <_CanonicalSample>[];

  switch (spec.format) {
    case _Format.rive:
      final Uint8List rivBytes =
          await _loadAssetBytes('assets/${spec.name}.riv');
      final rive.File? riveFile = await decodeCanonicalRiveFile(
        rivBytes,
        factory: rive.Factory.flutter,
      );
      if (riveFile != null) {
        try {
          for (final double frac in fracs) {
            final rive.Artboard freshAb = riveFile.defaultArtboard()!;
            final rive.ViewModelInstance? vmi =
                bindDefaultViewModel(riveFile, freshAb);
            final rive.Animation? riveAnim =
                freshAb.animationCount() > 0 ? freshAb.animationAt(0) : null;
            if (riveAnim != null) {
              riveAnim.time = riveAnim.duration * frac;
              riveAnim.apply(mix: 1.0);
            }
            advanceCanonicalArtboard(freshAb);
            final Uint8List rgba = await _renderToRgba(
              _kSize,
              _kSize,
              (ui.Canvas canvas) {
                drawCanonicalArtboardToCanvas(
                  canvas,
                  freshAb,
                  const ui.Size(256, 256),
                );
              },
            );
            riveAnim?.dispose();
            vmi?.dispose();
            freshAb.dispose();
            final double frame = inPoint + (outPoint - inPoint) * frac;
            out.add(
              _CanonicalSample(
                tag: 't${(frac * 100).round()}',
                frame: frame,
                rgba: rgba,
              ),
            );
          }
        } finally {
          riveFile.dispose();
        }
      }

    case _Format.lottie:
      final Uint8List jsonBytes =
          await _loadAssetBytes('assets/${spec.name}.json');
      final LottieComposition comp =
          await LottieComposition.fromBytes(jsonBytes);
      for (final LottieImageAsset img in comp.images.values) {
        final String fname = img.fileName;
        if (fname.startsWith('data:') && fname.contains('base64,')) {
          final Uint8List imgBytes =
              base64Decode(fname.substring(fname.indexOf('base64,') + 7));
          final ui.Codec codec = await ui.instantiateImageCodec(imgBytes);
          final ui.FrameInfo fi = await codec.getNextFrame();
          img.loadedImage = fi.image;
          codec.dispose();
        }
      }
      final LottieDrawable drawable =
          LottieDrawable(comp, frameRate: FrameRate.max);
      for (final double frac in fracs) {
        drawable.setProgress(frac);
        final Uint8List rgba = await _renderToRgba(
          _kSize,
          _kSize,
          (ui.Canvas canvas) {
            drawable.draw(
              canvas,
              const ui.Rect.fromLTWH(0, 0, 256, 256),
              fit: BoxFit.contain,
            );
          },
        );
        final double frame = comp.startFrame + comp.durationFrames * frac;
        out.add(
          _CanonicalSample(
            tag: 't${(frac * 100).round()}',
            frame: frame,
            rgba: rgba,
          ),
        );
      }

    case _Format.svga:
      final Uint8List svgaBytes =
          await _loadAssetBytes('assets/${spec.name}.svga');
      final MovieEntity movie =
          await SVGAParser.shared.decodeFromBuffer(svgaBytes);
      movie.audios.clear();
      final SVGAAnimationController svgaCtrl =
          SVGAAnimationController(vsync: tester)..videoItem = movie;
      final GlobalKey boundaryKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: SizedBox(
                width: _kSize.toDouble(),
                height: _kSize.toDouble(),
                child: SVGAImage(
                  svgaCtrl,
                  fit: BoxFit.contain,
                  allowDrawingOverflow: false,
                  filterQuality: FilterQuality.medium,
                ),
              ),
            ),
          ),
        ),
      );
      final int totalFrames = movie.params.frames;
      final List<double> sampleFrames = <double>[
        for (final double frac in fracs) (totalFrames * frac).floorToDouble(),
        if (includeExtraSvgaFrames) ...spec.extraSvgaFrames,
      ];
      for (final double f in sampleFrames) {
        final int refFrame = f.floor().clamp(0, math.max(0, totalFrames - 1));
        svgaCtrl.value =
            ((refFrame + 0.001) / totalFrames).clamp(0.0, 0.9999);
        await tester.pump();
        final RenderRepaintBoundary boundary = boundaryKey.currentContext!
            .findRenderObject()! as RenderRepaintBoundary;
        final ui.Image img = await boundary.toImage(pixelRatio: 1.0);
        final ByteData? bd =
            await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        img.dispose();
        final String tag = f == f.truncateToDouble()
            ? 'f${f.toInt()}'
            : 'f${f.toString().replaceAll('.', '_')}';
        out.add(
          _CanonicalSample(
            tag: tag,
            frame: f,
            rgba: bd!.buffer.asUint8List(),
          ),
        );
      }
      svgaCtrl.dispose();

    case _Format.svg:
      final String svgSource =
          await rootBundle.loadString('assets/${spec.name}.svg');
      final double totalSec = (outPoint - inPoint) / fps;
      for (final double frac in fracs) {
        final double timeSec = totalSec * frac;
        final String staticSvg = evaluateSmilSvgSnapshot(svgSource, timeSec);
        final Uint8List vecBytes = vgc.encodeSvg(
          xml: staticSvg,
          debugName: '${spec.name}_$frac',
          enableClippingOptimizer: false,
          enableMaskingOptimizer: false,
          enableOverdrawOptimizer: false,
        );
        final PictureInfo picInfo = await vg.loadPicture(
          _MemoryVgLoader(vecBytes),
          null,
        );
        final Uint8List rgba = await _renderToRgba(
          _kSize,
          _kSize,
          (ui.Canvas canvas) {
            _fitViewBox(canvas, picInfo.size, const ui.Size(256, 256));
            canvas.drawPicture(picInfo.picture);
          },
        );
        picInfo.picture.dispose();
        final double frame = inPoint + (outPoint - inPoint) * frac;
        out.add(
          _CanonicalSample(
            tag: 't${(frac * 100).round()}',
            frame: frame,
            rgba: rgba,
          ),
        );
      }
  }

  return out;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SVGACache.shared.setEnabled(false);
    await initCanonicalRive();
  });

  // ===========================================================================
  // 0. RESPONSIVE UI SMOKE TEST ON ACTUAL DEVICE SCREEN
  // ===========================================================================
  testWidgets(
    'Responsive UI renders Showcase, Compare & Benchmarks with zero overflow on device',
    (WidgetTester tester) async {
      await tester.pumpWidget(const VectorAnimationsExampleApp());
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Flutter GPU (.vgpu)'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Compare'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Benchmarks'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
    },
  );

  // ===========================================================================
  // 1-4. VANIM (balanced) vs CANONICAL — ALL 31 ASSETS
  // ===========================================================================
  group('Device RMS: VANIM (balanced) vs Canonical', () {
    for (final _AssetSpec spec in _allAssets) {
      final double maxRms = _vanimToleranceFor(spec.name);
      testWidgets(
        'VANIM ${spec.name} matches Canonical within RMS $maxRms',
        (WidgetTester tester) async {
          final Uint8List vanimBytes =
              await _loadAssetBytes('assets/${spec.name}_balanced.vanim');
          final CompiledAnimation vanim =
              await CompiledAnimation.fromBytes(vanimBytes);
          final AnimationEvaluator evaluator = AnimationEvaluator(vanim);
          final AnimationRenderer renderer = AnimationRenderer(
            animation: vanim,
            evaluator: evaluator,
            enableStaticSubtreeCaching: false,
          );
          final AnimationClipData? clip = vanim.data.animations.isNotEmpty
              ? vanim.data.animations.first
              : null;

          final List<_CanonicalSample> samples = await _renderCanonicalSamples(
            tester,
            spec,
            inPoint: clip?.inPoint ?? 0.0,
            outPoint: clip?.outPoint ?? 0.0,
            fps: clip?.fps ?? vanim.data.fps,
            includeExtraSvgaFrames: true,
          );

          for (final _CanonicalSample sample in samples) {
            evaluator.evaluateClip(0, sample.frame);
            final Uint8List vanimRgba = await _renderToRgba(
              _kSize,
              _kSize,
              (ui.Canvas canvas) {
                _fitViewBox(canvas, vanim.size, const ui.Size(256, 256));
                renderer.paint(canvas, currentFrame: sample.frame);
              },
            );
            final _DiffStats stats = _computeDiffStats(sample.rgba, vanimRgba);
            // ignore: avoid_print
            print(
              '[DEV-VANIM] ${spec.name.padRight(32)} ${sample.tag.padRight(7)}: '
              'RMS=${stats.rms.toStringAsFixed(4)} maxCh=${stats.maxChannelDiff}',
            );
            expect(
              stats.rms,
              lessThanOrEqualTo(maxRms),
              reason:
                  'Device VANIM ${spec.name} at ${sample.tag} exceeded Canonical RMS ($maxRms): ${stats.rms}',
            );
          }
          vanim.dispose();
        },
      );
    }
  });

  // ===========================================================================
  // 5. OPTIMIZATION GOALS (size & speed + static caching) vs CANONICAL
  // ===========================================================================
  group('Device RMS: Optimization Goals (size & speed vs Canonical)', () {
    const List<String> sampleAssets = <String>[
      'vehicles',
      'complex_lottie',
      'complex_svga',
      'svg_transforms_shapes',
    ];

    for (final String name in sampleAssets) {
      final _AssetSpec spec = _specFor(name);
      final double maxRms = _vanimToleranceFor(name);
      for (final String goal in const <String>['size', 'speed']) {
        testWidgets(
          '$name ($goal) matches Canonical within RMS $maxRms',
          (WidgetTester tester) async {
            final CompiledAnimation opt = await CompiledAnimation.fromBytes(
              await _loadAssetBytes('assets/${name}_$goal.vanim'),
            );
            final AnimationEvaluator optEval = AnimationEvaluator(opt);
            final AnimationRenderer optRen = AnimationRenderer(
              animation: opt,
              evaluator: optEval,
              enableStaticSubtreeCaching: goal == 'speed',
            );
            final AnimationClipData clip = opt.data.animations.first;

            final List<_CanonicalSample> samples =
                await _renderCanonicalSamples(
              tester,
              spec,
              inPoint: clip.inPoint,
              outPoint: clip.outPoint,
              fps: clip.fps,
              fracsOverride: const <double>[0.0, 0.5],
            );

            for (final _CanonicalSample sample in samples) {
              optEval.evaluateClip(0, sample.frame);
              final Uint8List optRgba = await _renderToRgba(
                _kSize,
                _kSize,
                (ui.Canvas canvas) {
                  _fitViewBox(canvas, opt.size, const ui.Size(256, 256));
                  optRen.paint(canvas, currentFrame: sample.frame);
                },
              );
              final _DiffStats stats = _computeDiffStats(sample.rgba, optRgba);
              // ignore: avoid_print
              print(
                '[DEV-OPT]   ${'$name:$goal'.padRight(32)} ${sample.tag.padRight(7)}: '
                'RMS=${stats.rms.toStringAsFixed(4)} maxCh=${stats.maxChannelDiff}',
              );
              expect(
                stats.rms,
                lessThanOrEqualTo(maxRms),
                reason:
                    'Device $name ($goal) at ${sample.tag} exceeded Canonical RMS ($maxRms): ${stats.rms}',
              );
            }
            opt.dispose();
          },
        );
      }
    }
  });

  // ===========================================================================
  // 6. GLSL FRAGMENT SHADER BACKEND (`FragmentProgram` vs CANONICAL)
  // ===========================================================================
  group('Device RMS: GLSL Fragment Shader vs Canonical', () {
    const List<(String name, double outPoint, double fps)> glslAssets =
        <(String, double, double)>[
      ('svg_ball_triangle', 132.0, 60.0),
      ('svg_clock', 540.0, 60.0),
      ('complex_svg', 180.0, 60.0),
      ('rive_solo', 60.0, 60.0),
      ('rive_rating', 360.0, 60.0),
      ('rive_rocket', 60.0, 60.0),
      ('rive_little_machine', 60.0, 60.0),
      ('complex_lottie', 120.0, 60.0),
      ('lottie_pin_jump', 93.0, 30.0),
      ('complex_svga', 60.0, 30.0),
      ('svga_pin_jump', 93.0, 30.0),
      ('lottie_adversarial_edge_cases', 60.0, 30.0),
      ('lottie_nested_paints', 30.0, 30.0),
      ('lottie_ellipse_direction', 180.0, 60.0),
      ('svg_additive_clips_begin', 120.0, 60.0),
      ('svg_hearts', 126.0, 60.0),
      ('svg_spinner_12dots', 360.0, 60.0),
      ('svg_spinner_bounce', 36.0, 60.0),
    ];

    for (final (String name, double outPoint, double fps) in glslAssets) {
      final _AssetSpec spec = _specFor(name);
      testWidgets(
        'GLSL shader $name matches Canonical on device',
        skip: _kSkipSwiftShaderGlsl,
        (WidgetTester tester) async {
          final ui.FragmentProgram prog =
              await ui.FragmentProgram.fromAsset('shaders/$name.frag');
          final ui.FragmentShader shader = prog.fragmentShader();
          try {
            final List<_CanonicalSample> samples = await _renderCanonicalSamples(
              tester,
              spec,
              inPoint: 0.0,
              outPoint: outPoint,
              fps: fps,
              fracsOverride: const <double>[0.0, 0.5, 1.0],
            );

            for (final _CanonicalSample sample in samples) {
              final Uint8List glslRgba = await _renderToRgba(
                _kSize,
                _kSize,
                (ui.Canvas canvas) {
                  VectorAnimationShaderPainter(
                    program: prog,
                    shader: shader,
                    frame: sample.frame,
                  ).paint(canvas, const ui.Size(256, 256));
                },
              );
              final _DiffStats stats = _computeDiffStats(sample.rgba, glslRgba);
              // ignore: avoid_print
              print(
                '[DEV-GLSL]  ${name.padRight(32)} ${sample.tag.padRight(7)}: '
                'RMS=${stats.rms.toStringAsFixed(4)} maxCh=${stats.maxChannelDiff}',
              );
              expect(
                stats.rms,
                lessThanOrEqualTo(_kMaxGlslRmsDelta),
                reason:
                    'Device GLSL shader $name at ${sample.tag} exceeded Canonical RMS ($_kMaxGlslRmsDelta): ${stats.rms}',
              );
            }
          } finally {
            shader.dispose();
          }
        },
      );
    }
  });

  // ===========================================================================
  // 7. FLUTTER GPU BACKEND (`.vgpu` vs CANONICAL — ALL 31 ASSETS!)
  // ===========================================================================
  group('Device RMS: Flutter GPU (.vgpu vs Canonical)', () {
    for (final _AssetSpec spec in _allAssets) {
      final double maxRms = _gpuToleranceFor(spec.name);
      testWidgets(
        'Flutter GPU ${spec.name} matches Canonical within RMS $maxRms on device',
        (WidgetTester tester) async {
          final FlutterGpuPipelineCache cache =
              await FlutterGpuPipelineCache.load();
          final Uint8List vgpuBytes =
              await _loadAssetBytes('assets/${spec.name}.vgpu');
          final FlutterGpuAnimation gpuAnim =
              await FlutterGpuAnimation.fromBytes(vgpuBytes, pipelines: cache);
          final FlutterGpuRenderer gpuRenderer = FlutterGpuRenderer(gpuAnim);

          final List<_CanonicalSample> samples = await _renderCanonicalSamples(
            tester,
            spec,
            inPoint: gpuAnim.inPoint,
            outPoint: gpuAnim.outPoint,
            fps: gpuAnim.fps,
            includeExtraSvgaFrames: true,
          );

          for (final _CanonicalSample sample in samples) {
            final ui.Image? gpuImg = await gpuRenderer.renderFrameAsync(
              sample.frame,
              _kSize,
              _kSize,
            );
            expect(gpuImg, isNotNull);
            final ByteData? gpuBd =
                await gpuImg!.toByteData(format: ui.ImageByteFormat.rawRgba);
            expect(gpuBd, isNotNull);
            final Uint8List gpuRgba = gpuBd!.buffer.asUint8List();

            final _DiffStats stats = _computeDiffStats(sample.rgba, gpuRgba);
            // ignore: avoid_print
            print(
              '[DEV-VGPU]  ${spec.name.padRight(32)} ${sample.tag.padRight(7)}: '
              'RMS=${stats.rms.toStringAsFixed(4)} maxCh=${stats.maxChannelDiff}',
            );
            expect(
              stats.rms,
              lessThanOrEqualTo(maxRms),
              reason:
                  'Device Flutter GPU ${spec.name} at ${sample.tag} exceeded Canonical RMS ($maxRms): ${stats.rms}',
            );
          }
        },
      );
    }
  });
}

void _fitViewBox(ui.Canvas canvas, ui.Size src, ui.Size dst) {
  if (src.width <= 0 || src.height <= 0) return;
  final FittedSizes fitted = applyBoxFit(BoxFit.contain, src, dst);
  final double sx = fitted.destination.width / fitted.source.width;
  final double sy = fitted.destination.height / fitted.source.height;
  final double dx = (dst.width - src.width * sx) / 2.0;
  final double dy = (dst.height - src.height * sy) / 2.0;
  canvas.translate(dx, dy);
  canvas.scale(sx, sy);
}

Future<Uint8List> _renderToRgba(
  int width,
  int height,
  void Function(ui.Canvas canvas) drawFn,
) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(
    rec,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  canvas.clipRect(ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()));
  drawFn(canvas);
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(width, height);
  pic.dispose();
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  return bd!.buffer.asUint8List();
}

final class _DiffStats {
  const _DiffStats(this.rms, this.maxChannelDiff, this.diffPixelRatio);
  final double rms;
  final int maxChannelDiff;
  final double diffPixelRatio;
}

_DiffStats _computeDiffStats(Uint8List a, Uint8List b) {
  final int len = math.min(a.length, b.length);
  double sumSq = 0.0;
  int maxCh = 0;
  int diffPixels = 0;
  for (int i = 0; i < len; i += 4) {
    bool pxDiff = false;
    for (int c = 0; c < 4; c++) {
      final int d = (a[i + c] - b[i + c]).abs();
      sumSq += d * d;
      if (d > maxCh) maxCh = d;
      if (d > 8) pxDiff = true;
    }
    if (pxDiff) diffPixels++;
  }
  final double rms = math.sqrt(sumSq / len) / 255.0;
  return _DiffStats(rms, maxCh, diffPixels / (len / 4));
}

final class _MemoryVgLoader extends BytesLoader {
  const _MemoryVgLoader(this._bytes);
  final Uint8List _bytes;

  @override
  Future<ByteData> loadBytes(BuildContext? context) async =>
      ByteData.sublistView(_bytes);
}
