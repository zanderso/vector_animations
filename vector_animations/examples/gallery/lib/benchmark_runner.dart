// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Desktop benchmark suite comparing `vector_animations` (size-optimized and
/// speed-optimized VANIM, plus custom GLSL `FragmentProgram` shaders) against
/// pre-existing Flutter implementations (`dotlottie_flutter`, `rive`,
/// `flutter_svga`, and runtime XML+SMIL SVG) across both existing benchmarks
/// and real-world web stress-test assets.
///
/// Measures both CPU frame-recording latency (`PictureRecorder`) AND full
/// end-to-end GPU rasterization latency (`Picture.toImage(512, 512)`).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dotlottie_flutter/dotlottie_flutter.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svga/flutter_svga.dart';
import 'package:rive/rive.dart' as rive;
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';

import 'canonical_rive.dart';

import 'gen/dotdart_lotties.g.dart';
import 'xml_svg_baseline.dart';

/// Number of live decoded instances retained for isolated RSS footprint testing.
const int kRssInstanceCount = 100;

/// Raster surface edge length used for end-to-end GPU `Picture.toImage` timing.
const int kGpuRasterSize = 512;

/// Single row of measured benchmark results.
final class BenchmarkRow {
  /// Creates a [BenchmarkRow].
  const BenchmarkRow({
    required this.id,
    required this.format,
    required this.implementation,
    required this.assetBytes,
    required this.loadMedianUs,
    required this.loadP95Us,
    required this.frameCpuUs,
    required this.gpuRasterUs,
    required this.maxFpsSingle,
    required this.maxFps10x,
    required this.maxFps50x,
    required this.rssDeltaMb,
    required this.rssInstanceCount,
    this.rssSharedDeltaMb,
    this.rssMode = 'independent',
  });

  /// Stable target identifier (`lottie_native`, `rive_speed`, `lottie_glsl`, etc.).
  final String id;

  /// Input format / asset label (`Lottie`, `Rive [Stress]`, etc.).
  final String format;

  /// Runtime implementation name.
  final String implementation;

  /// Asset binary/text payload size in bytes (compiled IPLR bundle bytes for GLSL).
  final int assetBytes;

  /// Median cold load + decode latency in microseconds.
  final double loadMedianUs;

  /// 95th percentile cold load + decode latency in microseconds.
  final double loadP95Us;

  /// Mean per-frame CPU evaluation + Canvas recording time in microseconds.
  final double frameCpuUs;

  /// Mean end-to-end CPU + GPU rasterization time (`Picture.toImage(512, 512)`)
  /// in microseconds.
  final double gpuRasterUs;

  /// Sustained max CPU FPS for 1 instance (`1e6 / frameCpuUs`).
  final double maxFpsSingle;

  /// Sustained max CPU FPS for 10 simultaneous instances.
  final double maxFps10x;

  /// Sustained max CPU FPS for 50 simultaneous instances.
  final double maxFps50x;

  /// Resident Set Size (RSS) memory delta in MB after retaining
  /// [rssInstanceCount] live decoded instances.
  final double rssDeltaMb;

  /// Number of instances used for [rssDeltaMb].
  final int rssInstanceCount;

  /// Optional RSS delta (MB) when [rssInstanceCount] runtime views share a
  /// single decoded asset (`CompiledAnimation` / `FlutterGpuAnimation` /
  /// `FragmentProgram`), separating shared-asset scaling from independent
  /// cold decodes.
  final double? rssSharedDeltaMb;

  /// Describes how [rssDeltaMb] was measured (`'independent'`, `'shared'`, or
  /// `'single_platform_view'`).
  final String rssMode;

  /// Converts to JSON-encodable map.
  Map<String, Object> toJson() => <String, Object>{
        'id': id,
        'format': format,
        'implementation': implementation,
        'assetBytes': assetBytes,
        'loadMedianUs': loadMedianUs,
        'loadP95Us': loadP95Us,
        'frameCpuUs': frameCpuUs,
        'gpuRasterUs': gpuRasterUs,
        'maxFpsSingle': maxFpsSingle,
        'maxFps10x': maxFps10x,
        'maxFps50x': maxFps50x,
        'rssDeltaMb': rssDeltaMb,
        'rssInstanceCount': rssInstanceCount,
        'rssMode': rssMode,
        if (rssSharedDeltaMb != null) 'rssSharedDeltaMb': rssSharedDeltaMb!,
      };
}

/// Runs the desktop benchmark comparison suite inside the compiled macOS host
/// executable (either all targets sequentially in-app or a single target in an
/// isolated process for artifact-free RSS memory profiling).
final class DesktopBenchmarkSuite {
  /// All supported benchmark target IDs (existing + new web stress tests + GLSL + Flutter GPU).
  static const List<String> allIds = <String>[
    // Existing 4 core benchmarks (Native vs VANIM Size/Speed vs GLSL Shader vs Flutter GPU)
    'lottie_native',
    'lottie_size',
    'lottie_speed',
    'lottie_glsl',
    'lottie_gpu',
    'lottie_dotdart',
    // dotdart flagship 979 KB Job Cards carousel comparison
    'job_cards_native',
    'job_cards_size',
    'job_cards_bal',
    'job_cards_speed',
    'job_cards_gpu',
    'job_cards_dotdart',
    'rive_native',
    'rive_renderer',
    'rive_size',
    'rive_speed',
    'rive_gpu',
    'svga_native',
    'svga_size',
    'svga_speed',
    'svga_glsl',
    'svga_gpu',
    'svg_native',
    'svg_size',
    'svg_speed',
    'svg_glsl',
    'svg_gpu',
    // New real-world web stress-test benchmarks (all 4 formats, with GLSL & Flutter GPU!)
    'stress_rive_native',
    'stress_rive_renderer',
    'stress_rive_bal',
    'stress_rive_glsl',
    'stress_rive_gpu',
    // Extended Rive examples comparison targets
    'rive_rocket_flutter',
    'rive_rocket_renderer',
    'rive_rocket_bal',
    'rive_rocket_glsl',
    'rive_rocket_gpu',
    'rive_rating_flutter',
    'rive_rating_renderer',
    'rive_rating_bal',
    'rive_rating_glsl',
    'rive_rating_gpu',
    'rive_car_flutter',
    'rive_car_renderer',
    'rive_car_bal',
    'rive_car_gpu',
    'rive_rewards_flutter',
    'rive_rewards_renderer',
    'rive_rewards_bal',
    'rive_rewards_gpu',
    'stress_lottie_native',
    'stress_lottie_bal',
    'stress_lottie_glsl',
    'stress_lottie_gpu',
    'stress_svga_native',
    'stress_svga_bal',
    'stress_svga_glsl',
    'stress_svga_gpu',
    'stress_svg_bal',
    'stress_svg_glsl',
    'stress_svg_gpu',
    // Representative Rive Marketplace benchmarks
    'mp_aquarium_flutter',
    'mp_aquarium_renderer',
    'mp_aquarium_size',
    'mp_aquarium_bal',
    'mp_kuzu_flutter',
    'mp_kuzu_renderer',
    'mp_kuzu_size',
    'mp_kuzu_bal',
    'mp_raivu_flutter',
    'mp_raivu_renderer',
    'mp_raivu_size',
    'mp_raivu_bal',
    'mp_pill_flutter',
    'mp_pill_renderer',
    'mp_pill_size',
    'mp_pill_bal',
  ];

  static Future<Uint8List> _loadAsset(String path) async {
    final ByteData bd = await rootBundle.load(path);
    return bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
  }

  /// Runs a single benchmark target by [targetId].
  static Future<BenchmarkRow> runSingle(String targetId) async {
    return switch (targetId) {
      // --- Existing Core Benchmarks ---
      'lottie_native' => _benchLottieNative(
          'lottie_native',
          'Lottie (complex)',
          await _loadAsset('assets/complex_lottie.json'),
        ),
      'lottie_size' => _benchVanim(
          'lottie_size',
          'Lottie (complex)',
          'VANIM (Size-Opt)',
          await _loadAsset('assets/complex_lottie_size.vanim'),
        ),
      'lottie_speed' => _benchVanim(
          'lottie_speed',
          'Lottie (complex)',
          'VANIM (Speed-Opt)',
          await _loadAsset('assets/complex_lottie_speed.vanim'),
        ),
      'lottie_glsl' => _benchGlslShader(
          'lottie_glsl',
          'Lottie (complex)',
          'shaders/complex_lottie.frag',
          outPoint: 120.0,
        ),
      'lottie_gpu' => _benchFlutterGpu(
          'lottie_gpu',
          'Lottie (complex)',
          await _loadAsset('assets/complex_lottie.vgpu'),
        ),
      'lottie_dotdart' => _benchDotdart(
          'lottie_dotdart',
          'Lottie (complex)',
          aotBinaryDeltaBytes: 192816,
          buildWidget: (double p) => $DotdartLotties.complexLottie(
            width: kGpuRasterSize.toDouble(),
            height: kGpuRasterSize.toDouble(),
            progress: p,
          ),
        ),
      'job_cards_native' => _benchLottieNative(
          'job_cards_native',
          'Lottie (job_cards 979KB)',
          await _loadAsset('assets/lottie_job_cards.json'),
        ),
      'job_cards_size' => _benchVanim(
          'job_cards_size',
          'Lottie (job_cards 979KB)',
          'VANIM (Size-Opt)',
          await _loadAsset('assets/lottie_job_cards_size.vanim'),
        ),
      'job_cards_bal' => _benchVanim(
          'job_cards_bal',
          'Lottie (job_cards 979KB)',
          'VANIM (Balanced)',
          await _loadAsset('assets/lottie_job_cards_balanced.vanim'),
        ),
      'job_cards_speed' => _benchVanim(
          'job_cards_speed',
          'Lottie (job_cards 979KB)',
          'VANIM (Speed-Opt)',
          await _loadAsset('assets/lottie_job_cards_speed.vanim'),
        ),
      'job_cards_gpu' => _benchFlutterGpu(
          'job_cards_gpu',
          'Lottie (job_cards 979KB)',
          await _loadAsset('assets/lottie_job_cards.vgpu'),
        ),
      'job_cards_dotdart' => _benchDotdart(
          'job_cards_dotdart',
          'Lottie (job_cards 979KB)',
          aotBinaryDeltaBytes: 1558272,
          buildWidget: (double p) => $DotdartLotties.lottieJobCards(
            width: kGpuRasterSize.toDouble(),
            height: kGpuRasterSize.toDouble(),
            progress: p,
          ),
        ),
      'rive_native' => _benchRiveNative(
          'rive_native',
          'Rive (vehicles)',
          await _loadAsset('assets/vehicles.riv'),
        ),
      'rive_renderer' => _benchRiveHardwareRenderer(
          'rive_renderer',
          'Rive (vehicles)',
          await _loadAsset('assets/vehicles.riv'),
        ),
      'rive_size' => _benchVanim(
          'rive_size',
          'Rive (vehicles)',
          'VANIM (Size-Opt)',
          await _loadAsset('assets/vehicles_size.vanim'),
        ),
      'rive_speed' => _benchVanim(
          'rive_speed',
          'Rive (vehicles)',
          'VANIM (Speed-Opt)',
          await _loadAsset('assets/vehicles_speed.vanim'),
        ),
      'rive_gpu' => _benchFlutterGpu(
          'rive_gpu',
          'Rive (vehicles)',
          await _loadAsset('assets/vehicles.vgpu'),
        ),
      'svga_native' => _benchSvgaNative(
          'svga_native',
          'SVGA (complex)',
          await _loadAsset('assets/complex_svga.svga'),
        ),
      'svga_size' => _benchVanim(
          'svga_size',
          'SVGA (complex)',
          'VANIM (Size-Opt)',
          await _loadAsset('assets/complex_svga_size.vanim'),
        ),
      'svga_speed' => _benchVanim(
          'svga_speed',
          'SVGA (complex)',
          'VANIM (Speed-Opt)',
          await _loadAsset('assets/complex_svga_speed.vanim'),
        ),
      'svga_glsl' => _benchGlslShader(
          'svga_glsl',
          'SVGA (complex)',
          'shaders/complex_svga.frag',
          outPoint: 60.0,
        ),
      'svga_gpu' => _benchFlutterGpu(
          'svga_gpu',
          'SVGA (complex)',
          await _loadAsset('assets/complex_svga.vgpu'),
        ),
      'svg_native' => _benchSvgBaseline(
          await _loadAsset('assets/complex_svg.svg'),
        ),
      'svg_size' => _benchVanim(
          'svg_size',
          'SVG (complex)',
          'VANIM (Size-Opt)',
          await _loadAsset('assets/complex_svg_size.vanim'),
        ),
      'svg_speed' => _benchVanim(
          'svg_speed',
          'SVG (complex)',
          'VANIM (Speed-Opt)',
          await _loadAsset('assets/complex_svg_speed.vanim'),
        ),
      'svg_glsl' => _benchGlslShader(
          'svg_glsl',
          'SVG (complex)',
          'shaders/complex_svg.frag',
          outPoint: 180.0,
        ),
      'svg_gpu' => _benchFlutterGpu(
          'svg_gpu',
          'SVG (complex)',
          await _loadAsset('assets/complex_svg.vgpu'),
        ),

      // --- New Real-World Web Stress-Test Benchmarks ---
      'stress_rive_native' => _benchRiveNative(
          'stress_rive_native',
          'Rive Stress (little_machine)',
          await _loadAsset('assets/rive_little_machine.riv'),
        ),
      'stress_rive_renderer' => _benchRiveHardwareRenderer(
          'stress_rive_renderer',
          'Rive Stress (little_machine)',
          await _loadAsset('assets/rive_little_machine.riv'),
        ),
      'stress_rive_bal' => _benchVanim(
          'stress_rive_bal',
          'Rive Stress (little_machine)',
          'VANIM (Balanced)',
          await _loadAsset('assets/rive_little_machine_balanced.vanim'),
        ),
      'stress_rive_glsl' => _benchGlslShader(
          'stress_rive_glsl',
          'Rive Stress (little_machine)',
          'shaders/rive_little_machine.frag',
          outPoint: 60.0,
        ),
      'stress_rive_gpu' => _benchFlutterGpu(
          'stress_rive_gpu',
          'Rive Stress (little_machine)',
          await _loadAsset('assets/rive_little_machine.vgpu'),
        ),
      // --- Extended Rive Examples Comparison Targets ---
      'rive_rocket_flutter' => _benchRiveNative(
          'rive_rocket_flutter',
          'Rive (rocket)',
          await _loadAsset('assets/rive_rocket.riv'),
        ),
      'rive_rocket_renderer' => _benchRiveHardwareRenderer(
          'rive_rocket_renderer',
          'Rive (rocket)',
          await _loadAsset('assets/rive_rocket.riv'),
        ),
      'rive_rocket_bal' => _benchVanim(
          'rive_rocket_bal',
          'Rive (rocket)',
          'VANIM (Balanced)',
          await _loadAsset('assets/rive_rocket_balanced.vanim'),
        ),
      'rive_rocket_glsl' => _benchGlslShader(
          'rive_rocket_glsl',
          'Rive (rocket)',
          'shaders/rive_rocket.frag',
          outPoint: 60.0,
        ),
      'rive_rocket_gpu' => _benchFlutterGpu(
          'rive_rocket_gpu',
          'Rive (rocket)',
          await _loadAsset('assets/rive_rocket.vgpu'),
        ),
      'rive_rating_flutter' => _benchRiveNative(
          'rive_rating_flutter',
          'Rive (rating)',
          await _loadAsset('assets/rive_rating.riv'),
        ),
      'rive_rating_renderer' => _benchRiveHardwareRenderer(
          'rive_rating_renderer',
          'Rive (rating)',
          await _loadAsset('assets/rive_rating.riv'),
        ),
      'rive_rating_bal' => _benchVanim(
          'rive_rating_bal',
          'Rive (rating)',
          'VANIM (Balanced)',
          await _loadAsset('assets/rive_rating_balanced.vanim'),
        ),
      'rive_rating_glsl' => _benchGlslShader(
          'rive_rating_glsl',
          'Rive (rating)',
          'shaders/rive_rating.frag',
          outPoint: 60.0,
        ),
      'rive_rating_gpu' => _benchFlutterGpu(
          'rive_rating_gpu',
          'Rive (rating)',
          await _loadAsset('assets/rive_rating.vgpu'),
        ),
      'rive_car_flutter' => _benchRiveNative(
          'rive_car_flutter',
          'Rive (off_road_car)',
          await _loadAsset('assets/rive_off_road_car.riv'),
        ),
      'rive_car_renderer' => _benchRiveHardwareRenderer(
          'rive_car_renderer',
          'Rive (off_road_car)',
          await _loadAsset('assets/rive_off_road_car.riv'),
        ),
      'rive_car_bal' => _benchVanim(
          'rive_car_bal',
          'Rive (off_road_car)',
          'VANIM (Balanced)',
          await _loadAsset('assets/rive_off_road_car_balanced.vanim'),
        ),
      'rive_car_gpu' => _benchFlutterGpu(
          'rive_car_gpu',
          'Rive (off_road_car)',
          await _loadAsset('assets/rive_off_road_car.vgpu'),
        ),
      'rive_rewards_flutter' => _benchRiveNative(
          'rive_rewards_flutter',
          'Rive (joystick_rewards)',
          await _loadAsset('assets/rive_joystick_rewards.riv'),
        ),
      'rive_rewards_renderer' => _benchRiveHardwareRenderer(
          'rive_rewards_renderer',
          'Rive (joystick_rewards)',
          await _loadAsset('assets/rive_joystick_rewards.riv'),
        ),
      'rive_rewards_bal' => _benchVanim(
          'rive_rewards_bal',
          'Rive (joystick_rewards)',
          'VANIM (Balanced)',
          await _loadAsset('assets/rive_joystick_rewards_balanced.vanim'),
        ),
      'rive_rewards_gpu' => _benchFlutterGpu(
          'rive_rewards_gpu',
          'Rive (joystick_rewards)',
          await _loadAsset('assets/rive_joystick_rewards.vgpu'),
        ),
      'stress_lottie_native' => _benchLottieNative(
          'stress_lottie_native',
          'Lottie Stress (PinJump)',
          await _loadAsset('assets/lottie_pin_jump.json'),
        ),
      'stress_lottie_bal' => _benchVanim(
          'stress_lottie_bal',
          'Lottie Stress (PinJump)',
          'VANIM (Balanced)',
          await _loadAsset('assets/lottie_pin_jump_balanced.vanim'),
        ),
      'stress_lottie_glsl' => _benchGlslShader(
          'stress_lottie_glsl',
          'Lottie Stress (PinJump)',
          'shaders/lottie_pin_jump.frag',
          outPoint: 93.0,
        ),
      'stress_lottie_gpu' => _benchFlutterGpu(
          'stress_lottie_gpu',
          'Lottie Stress (PinJump)',
          await _loadAsset('assets/lottie_pin_jump.vgpu'),
        ),
      'stress_svga_native' => _benchSvgaNative(
          'stress_svga_native',
          'SVGA Stress (pin_jump)',
          await _loadAsset('assets/svga_pin_jump.svga'),
        ),
      'stress_svga_bal' => _benchVanim(
          'stress_svga_bal',
          'SVGA Stress (pin_jump)',
          'VANIM (Balanced)',
          await _loadAsset('assets/svga_pin_jump_balanced.vanim'),
        ),
      'stress_svga_glsl' => _benchGlslShader(
          'stress_svga_glsl',
          'SVGA Stress (pin_jump)',
          'shaders/svga_pin_jump.frag',
          outPoint: 93.0,
        ),
      'stress_svga_gpu' => _benchFlutterGpu(
          'stress_svga_gpu',
          'SVGA Stress (pin_jump)',
          await _loadAsset('assets/svga_pin_jump.vgpu'),
        ),
      'stress_svg_bal' => _benchVanim(
          'stress_svg_bal',
          'SVG Stress (clock)',
          'VANIM (Balanced)',
          await _loadAsset('assets/svg_clock_balanced.vanim'),
        ),
      'stress_svg_glsl' => _benchGlslShader(
          'stress_svg_glsl',
          'SVG Stress (clock)',
          'shaders/svg_clock.frag',
          outPoint: 540.0,
        ),
      'stress_svg_gpu' => _benchFlutterGpu(
          'stress_svg_gpu',
          'SVG Stress (clock)',
          await _loadAsset('assets/svg_clock.vgpu'),
        ),
      // --- Representative Rive Marketplace Benchmarks ---
      'mp_aquarium_flutter' => _benchRiveNative(
          'mp_aquarium_flutter',
          'Rive MP (aquarium)',
          await _loadAsset('assets/rive_mp_interactive_aquarium.riv'),
        ),
      'mp_aquarium_renderer' => _benchRiveHardwareRenderer(
          'mp_aquarium_renderer',
          'Rive MP (aquarium)',
          await _loadAsset('assets/rive_mp_interactive_aquarium.riv'),
        ),
      'mp_aquarium_size' => _benchVanim(
          'mp_aquarium_size',
          'Rive MP (aquarium)',
          'VANIM (Size-Opt)',
          await _loadAsset('assets/rive_mp_interactive_aquarium_size.vanim'),
        ),
      'mp_aquarium_bal' => _benchVanim(
          'mp_aquarium_bal',
          'Rive MP (aquarium)',
          'VANIM (Balanced)',
          await _loadAsset('assets/rive_mp_interactive_aquarium_balanced.vanim'),
        ),
      'mp_kuzu_flutter' => _benchRiveNative(
          'mp_kuzu_flutter',
          'Rive MP (kuzu_mee)',
          await _loadAsset('assets/rive_mp_kuzu_kuzu_mee.riv'),
        ),
      'mp_kuzu_renderer' => _benchRiveHardwareRenderer(
          'mp_kuzu_renderer',
          'Rive MP (kuzu_mee)',
          await _loadAsset('assets/rive_mp_kuzu_kuzu_mee.riv'),
        ),
      'mp_kuzu_size' => _benchVanim(
          'mp_kuzu_size',
          'Rive MP (kuzu_mee)',
          'VANIM (Size-Opt)',
          await _loadAsset('assets/rive_mp_kuzu_kuzu_mee_size.vanim'),
        ),
      'mp_kuzu_bal' => _benchVanim(
          'mp_kuzu_bal',
          'Rive MP (kuzu_mee)',
          'VANIM (Balanced)',
          await _loadAsset('assets/rive_mp_kuzu_kuzu_mee_balanced.vanim'),
        ),
      'mp_raivu_flutter' => _benchRiveNative(
          'mp_raivu_flutter',
          'Rive MP (raivu_hero)',
          await _loadAsset('assets/rive_mp_raivu_website_hero.riv'),
        ),
      'mp_raivu_renderer' => _benchRiveHardwareRenderer(
          'mp_raivu_renderer',
          'Rive MP (raivu_hero)',
          await _loadAsset('assets/rive_mp_raivu_website_hero.riv'),
        ),
      'mp_raivu_size' => _benchVanim(
          'mp_raivu_size',
          'Rive MP (raivu_hero)',
          'VANIM (Size-Opt)',
          await _loadAsset('assets/rive_mp_raivu_website_hero_size.vanim'),
        ),
      'mp_raivu_bal' => _benchVanim(
          'mp_raivu_bal',
          'Rive MP (raivu_hero)',
          'VANIM (Balanced)',
          await _loadAsset('assets/rive_mp_raivu_website_hero_balanced.vanim'),
        ),
      'mp_pill_flutter' => _benchRiveNative(
          'mp_pill_flutter',
          'Rive MP (pill_menu)',
          await _loadAsset('assets/rive_mp_auto_wrapping_pill_menu.riv'),
        ),
      'mp_pill_renderer' => _benchRiveHardwareRenderer(
          'mp_pill_renderer',
          'Rive MP (pill_menu)',
          await _loadAsset('assets/rive_mp_auto_wrapping_pill_menu.riv'),
        ),
      'mp_pill_size' => _benchVanim(
          'mp_pill_size',
          'Rive MP (pill_menu)',
          'VANIM (Size-Opt)',
          await _loadAsset('assets/rive_mp_auto_wrapping_pill_menu_size.vanim'),
        ),
      'mp_pill_bal' => _benchVanim(
          'mp_pill_bal',
          'Rive MP (pill_menu)',
          'VANIM (Balanced)',
          await _loadAsset('assets/rive_mp_auto_wrapping_pill_menu_balanced.vanim'),
        ),
      _ => throw ArgumentError('Unknown benchmark target: $targetId'),
    };
  }

  /// Executes all targets sequentially in-process (for interactive UI button).
  static Future<List<BenchmarkRow>> runAll({
    void Function(String status)? onProgress,
  }) async {
    final List<BenchmarkRow> rows = <BenchmarkRow>[];
    for (final String id in allIds) {
      onProgress?.call('Benchmarking $id...');
      rows.add(await runSingle(id));
    }
    onProgress?.call('Benchmark complete.');
    return rows;
  }

  static Future<double> _measureGpuRasterUs(
    void Function(ui.Canvas canvas, int i) drawFrame,
  ) async {
    const int warmup = 3;
    const int runs = 20;
    for (int i = 0; i < warmup; i++) {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      drawFrame(ui.Canvas(rec), i);
      final ui.Picture pic = rec.endRecording();
      final ui.Image img = await pic.toImage(kGpuRasterSize, kGpuRasterSize);
      img.dispose();
      pic.dispose();
    }
    final Stopwatch sw = Stopwatch()..start();
    for (int i = 0; i < runs; i++) {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      drawFrame(ui.Canvas(rec), i);
      final ui.Picture pic = rec.endRecording();
      final ui.Image img = await pic.toImage(kGpuRasterSize, kGpuRasterSize);
      img.dispose();
      pic.dispose();
    }
    sw.stop();
    return sw.elapsedMicroseconds / runs;
  }

  static Future<BenchmarkRow> _benchGlslShader(
    String id,
    String format,
    String shaderAsset, {
    required double outPoint,
  }) async {
    final ByteData rawBundle = await rootBundle.load(shaderAsset);
    final int bundleBytes = rawBundle.lengthInBytes;

    // Measure the true first cold `FragmentProgram.fromAsset` load (Flutter's
    // engine caches FragmentPrograms by asset key after the first load, so
    // subsequent calls only measure cache lookup).
    final Stopwatch coldSw = Stopwatch()..start();
    final ui.FragmentProgram prog =
        await ui.FragmentProgram.fromAsset(shaderAsset);
    coldSw.stop();
    final List<double> loadTimes = <double>[coldSw.elapsedMicroseconds.toDouble()];

    final int rssBefore = ProcessInfo.currentRss;
    final List<ui.FragmentShader> retained = List<ui.FragmentShader>.generate(
      kRssInstanceCount,
      (_) => prog.fragmentShader(),
    );
    final int rssAfter = ProcessInfo.currentRss;
    final double rssDeltaMb =
        ((rssAfter - rssBefore).clamp(0, 1 << 30)) / (1024 * 1024);

    final ui.FragmentShader shader = retained.first;
    final ui.Paint paint = ui.Paint()..shader = shader;
    const ui.Rect rect = ui.Rect.fromLTWH(0, 0, 512, 512);

    void drawFrame(ui.Canvas canvas, int i) {
      final double f = (i % 120) / 120.0 * outPoint;
      shader
        // ignore: deprecated_member_use
        ..setFloat(0, 512.0)
        // ignore: deprecated_member_use
        ..setFloat(1, 512.0)
        // ignore: deprecated_member_use
        ..setFloat(2, f)
        // ignore: deprecated_member_use
        ..setFloat(3, 1.0);
      canvas.drawRect(rect, paint);
    }

    // Warmup CPU recording
    for (int i = 0; i < 10; i++) {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      drawFrame(ui.Canvas(rec), i);
      rec.endRecording().dispose();
    }

    const int frames = 300;
    final Stopwatch frameSw = Stopwatch()..start();
    for (int i = 0; i < frames; i++) {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      drawFrame(ui.Canvas(rec), i);
      rec.endRecording().dispose();
    }
    frameSw.stop();
    final double cpuUs = frameSw.elapsedMicroseconds / frames;

    final double gpuUs = await _measureGpuRasterUs(drawFrame);

    for (final ui.FragmentShader s in retained) {
      s.dispose();
    }

    return _buildRow(
      id: id,
      format: format,
      implementation: 'GLSL FragmentShader',
      assetBytes: bundleBytes,
      loadTimes: loadTimes,
      frameCpuUs: cpuUs,
      gpuRasterUs: gpuUs,
      rssDeltaMb: rssDeltaMb,
      rssSharedDeltaMb: rssDeltaMb,
      rssMode: 'shared',
    );
  }

  static Future<BenchmarkRow> _benchFlutterGpu(
    String id,
    String format,
    Uint8List bytes,
  ) async {
    // Load the shared pipeline bundle once (analogous to RiveFile.initialize()).
    final FlutterGpuPipelineCache cache = await FlutterGpuPipelineCache.load();

    const int loadRuns = 25;
    final List<double> loadTimes = <double>[];
    await FlutterGpuAnimation.fromBytes(bytes, pipelines: cache);
    for (int i = 0; i < loadRuns; i++) {
      final Stopwatch sw = Stopwatch()..start();
      await FlutterGpuAnimation.fromBytes(bytes, pipelines: cache);
      sw.stop();
      loadTimes.add(sw.elapsedMicroseconds.toDouble());
    }

    // 1. Measure shared-asset multi-instance RSS (100 FlutterGpuRenderers
    // sharing 1 decoded FlutterGpuAnimation, analogous to GLSL FragmentShaders).
    final FlutterGpuAnimation sharedBase =
        await FlutterGpuAnimation.fromBytes(bytes, pipelines: cache);
    final int rssSharedBefore = ProcessInfo.currentRss;
    final List<FlutterGpuRenderer> sharedRenderers =
        List<FlutterGpuRenderer>.generate(
      kRssInstanceCount,
      (_) => FlutterGpuRenderer(sharedBase),
    );
    final int rssSharedAfter = ProcessInfo.currentRss;
    final double rssSharedDeltaMb =
        ((rssSharedAfter - rssSharedBefore).clamp(0, 1 << 30)) / (1024 * 1024);
    for (final FlutterGpuRenderer r in sharedRenderers) {
      r.dispose();
    }
    sharedRenderers.clear();
    sharedBase.dispose();

    // 2. Measure independent-decode RSS (100 distinct FlutterGpuAnimations).
    final int rssBefore = ProcessInfo.currentRss;
    final List<FlutterGpuAnimation> retained = <FlutterGpuAnimation>[];
    for (int i = 0; i < kRssInstanceCount; i++) {
      retained.add(await FlutterGpuAnimation.fromBytes(bytes, pipelines: cache));
    }
    final int rssAfter = ProcessInfo.currentRss;
    final double rssDeltaMb =
        ((rssAfter - rssBefore).clamp(0, 1 << 30)) / (1024 * 1024);

    final FlutterGpuAnimation anim = retained.first;
    final FlutterGpuRenderer renderer = FlutterGpuRenderer(anim);
    final double startF = anim.inPoint;
    final double span = (anim.outPoint - startF).clamp(1.0, 10000.0);
    const ui.Rect dstRect = ui.Rect.fromLTWH(
      0,
      0,
      kGpuRasterSize * 1.0,
      kGpuRasterSize * 1.0,
    );
    final ui.Paint blitPaint = ui.Paint()..filterQuality = ui.FilterQuality.low;

    void drawFrame(ui.Canvas canvas, int i) {
      final double f = startF + (i % 120) / 120.0 * span;
      final ui.Image? img =
          renderer.renderFrame(f, kGpuRasterSize, kGpuRasterSize);
      if (img != null) {
        canvas.drawImageRect(
          img,
          ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
          dstRect,
          blitPaint,
        );
      }
    }

    // Warm up GPU compute + 4x MSAA pipelines & Metal command queue
    for (int i = 0; i < 10; i++) {
      final double f = startF + (i % 120) / 120.0 * span;
      await renderer.renderFrameAsync(f, kGpuRasterSize, kGpuRasterSize);
    }

    // Measure Frame CPU (encoding compute + render CommandBuffer + Canvas blit)
    const int frames = 300;
    final Stopwatch frameSw = Stopwatch()..start();
    for (int i = 0; i < frames; i++) {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      drawFrame(ui.Canvas(rec), i);
      rec.endRecording().dispose();
    }
    frameSw.stop();
    final double cpuUs = frameSw.elapsedMicroseconds / frames;

    // Drain any in-flight command buffers before measuring end-to-end GPU raster
    await renderer.renderFrameAsync(startF, kGpuRasterSize, kGpuRasterSize);

    // Measure End-to-End GPU Raster (512^2): single GPU submission covering
    // GPU compute + 4x MSAA render + Flutter Canvas composite (`Picture.toImage`).
    final double gpuUs = await _measureGpuRasterUs(drawFrame);

    renderer.dispose();
    for (final FlutterGpuAnimation a in retained) {
      a.dispose();
    }
    retained.clear();
    return _buildRow(
      id: id,
      format: format,
      implementation: 'Flutter GPU (.vgpu)',
      assetBytes: bytes.length,
      loadTimes: loadTimes,
      frameCpuUs: cpuUs,
      gpuRasterUs: gpuUs,
      rssDeltaMb: rssDeltaMb,
      rssSharedDeltaMb: rssSharedDeltaMb,
      rssMode: 'independent',
    );
  }

  static Future<BenchmarkRow> _benchVanim(
    String id,
    String format,
    String impl,
    Uint8List bytes,
  ) async {
    const int loadRuns = 25;
    final List<double> loadTimes = <double>[];
    CompiledAnimation.fromBytesSync(bytes).dispose();
    for (int i = 0; i < loadRuns; i++) {
      final Stopwatch sw = Stopwatch()..start();
      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(bytes);
      sw.stop();
      loadTimes.add(sw.elapsedMicroseconds.toDouble());
      anim.dispose();
    }

    // 1. Shared-asset multi-instance RSS (100 evaluator+renderer views sharing
    // 1 decoded CompiledAnimation, matching VectorAnimation's cacheKey pool).
    final CompiledAnimation sharedBase = CompiledAnimation.fromBytesSync(bytes);
    final int rssSharedBefore = ProcessInfo.currentRss;
    final List<AnimationRenderer> sharedRenderers =
        List<AnimationRenderer>.generate(
      kRssInstanceCount,
      (_) => AnimationRenderer(
        animation: sharedBase,
        evaluator: AnimationEvaluator(sharedBase),
        enableStaticSubtreeCaching: true,
      ),
    );
    final int rssSharedAfter = ProcessInfo.currentRss;
    final double rssSharedDeltaMb =
        ((rssSharedAfter - rssSharedBefore).clamp(0, 1 << 30)) / (1024 * 1024);
    for (final AnimationRenderer r in sharedRenderers) {
      r.dispose();
    }
    sharedRenderers.clear();
    sharedBase.dispose();

    // 2. Independent-decode RSS (100 distinct CompiledAnimation instances).
    final int rssBefore = ProcessInfo.currentRss;
    final List<CompiledAnimation> retained = List<CompiledAnimation>.generate(
      kRssInstanceCount,
      (_) => CompiledAnimation.fromBytesSync(bytes),
    );
    final int rssAfter = ProcessInfo.currentRss;
    final double rssDeltaMb =
        ((rssAfter - rssBefore).clamp(0, 1 << 30)) / (1024 * 1024);

    final CompiledAnimation anim = retained.first;
    final AnimationEvaluator eval = AnimationEvaluator(anim);
    final AnimationRenderer renderer = AnimationRenderer(
      animation: anim,
      evaluator: eval,
      enableStaticSubtreeCaching: true,
    );
    final double startF = anim.data.inPoint;
    final double span = (anim.data.outPoint - startF).clamp(1.0, 10000.0);

    void drawFrame(ui.Canvas canvas, int i) {
      final double f = startF + (i % 120) / 120.0 * span;
      eval.evaluateClip(0, f);
      renderer.paint(canvas, currentFrame: f);
    }

    for (int i = 0; i < 10; i++) {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      drawFrame(ui.Canvas(rec), i);
      rec.endRecording().dispose();
    }

    const int frames = 300;
    final Stopwatch frameSw = Stopwatch()..start();
    for (int i = 0; i < frames; i++) {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      drawFrame(ui.Canvas(rec), i);
      rec.endRecording().dispose();
    }
    frameSw.stop();
    final double cpuUs = frameSw.elapsedMicroseconds / frames;
    final double gpuUs = await _measureGpuRasterUs(drawFrame);

    renderer.dispose();
    for (final CompiledAnimation c in retained) {
      c.dispose();
    }

    return _buildRow(
      id: id,
      format: format,
      implementation: impl,
      assetBytes: bytes.length,
      loadTimes: loadTimes,
      frameCpuUs: cpuUs,
      gpuRasterUs: gpuUs,
      rssDeltaMb: rssDeltaMb,
      rssSharedDeltaMb: rssSharedDeltaMb,
      rssMode: 'independent',
    );
  }

  static (CustomPainter, VoidCallback) _mountOffscreenPainter(Widget widget) {
    final BuildOwner owner = BuildOwner(focusManager: FocusManager());
    final _OffscreenRootElement root = _OffscreenRoot(widget).createElement();
    root.assignOwner(owner);
    owner.lockState(() {
      root.mount(null, null);
    });
    owner.buildScope(root);
    owner.finalizeTree();

    CustomPainter? found;
    void visit(Element el) {
      if (found != null) return;
      if (el.widget is CustomPaint) {
        final CustomPaint cp = el.widget as CustomPaint;
        if (cp.painter != null) {
          found = cp.painter;
          return;
        }
      }
      el.visitChildren(visit);
    }

    visit(root);
    void dispose() {
      root.clearChild();
      owner.finalizeTree();
    }

    if (found == null) {
      dispose();
      throw StateError('Failed to extract CustomPainter from dotdart widget.');
    }
    return (found!, dispose);
  }

  static Future<BenchmarkRow> _benchDotdart(
    String id,
    String format, {
    required int aotBinaryDeltaBytes,
    required Widget Function(double progress) buildWidget,
  }) async {
    const int loadRuns = 25;
    final List<double> loadTimes = <double>[];
    // dotdart compiles into Dart code, so "load" is widget/painter instantiation.
    final (_, VoidCallback warmDispose) =
        _mountOffscreenPainter(buildWidget(0.0));
    warmDispose();
    for (int i = 0; i < loadRuns; i++) {
      final Stopwatch sw = Stopwatch()..start();
      final (_, VoidCallback d) = _mountOffscreenPainter(buildWidget(0.0));
      sw.stop();
      loadTimes.add(sw.elapsedMicroseconds.toDouble());
      d();
    }

    final int rssBefore = ProcessInfo.currentRss;
    final List<(CustomPainter, VoidCallback)> retained =
        List<(CustomPainter, VoidCallback)>.generate(
      kRssInstanceCount,
      (int i) => _mountOffscreenPainter(buildWidget((i % 120) / 120.0)),
    );
    final int rssAfter = ProcessInfo.currentRss;
    final double rssDeltaMb =
        ((rssAfter - rssBefore).clamp(0, 1 << 30)) / (1024 * 1024);

    // Keep 20 live mounted painters across 0..1 progress (avoids TextPainter
    // disposal before painting).
    final List<(CustomPainter, VoidCallback)> painters =
        List<(CustomPainter, VoidCallback)>.generate(
      20,
      (int i) => _mountOffscreenPainter(buildWidget(i / 20.0)),
    );
    const ui.Size canvasSize =
        ui.Size(kGpuRasterSize * 1.0, kGpuRasterSize * 1.0);
    void drawFrame(ui.Canvas canvas, int i) {
      painters[i % painters.length].$1.paint(canvas, canvasSize);
    }

    for (int i = 0; i < 10; i++) {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      drawFrame(ui.Canvas(rec), i);
      rec.endRecording().dispose();
    }

    const int frames = 300;
    final Stopwatch frameSw = Stopwatch()..start();
    for (int i = 0; i < frames; i++) {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      drawFrame(ui.Canvas(rec), i);
      rec.endRecording().dispose();
    }
    frameSw.stop();
    final double cpuUs = frameSw.elapsedMicroseconds / frames;
    final double gpuUs = await _measureGpuRasterUs(drawFrame);

    for (final (_, VoidCallback d) in painters) {
      d();
    }
    for (final (_, VoidCallback d) in retained) {
      d();
    }
    retained.clear();
    return _buildRow(
      id: id,
      format: format,
      implementation: 'package:dotdart (AOT CustomPainter)',
      assetBytes: aotBinaryDeltaBytes,
      loadTimes: loadTimes,
      frameCpuUs: cpuUs,
      gpuRasterUs: gpuUs,
      rssDeltaMb: rssDeltaMb,
    );
  }

  /// Optional widget stage used to mount platform-view-backed canonical players
  /// (such as `package:dotlottie_flutter`'s `DotLottieView`) during live
  /// macOS/Android benchmarks.
  static final ValueNotifier<Widget?> benchStageWidget =
      ValueNotifier<Widget?>(null);

  static bool _stageHostMounted = false;

  /// Marks that the live app widget tree already hosts [benchStageWidget]
  /// (so `_benchLottieNative` does not invoke `runApp`).
  static void markStageHostMounted() {
    _stageHostMounted = true;
  }

  static void _ensureStageHost() {
    if (_stageHostMounted) return;
    _stageHostMounted = true;
    runApp(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ValueListenableBuilder<Widget?>(
          valueListenable: benchStageWidget,
          builder: (BuildContext context, Widget? child, Widget? _) {
            return child ?? const SizedBox.shrink();
          },
        ),
      ),
    );
  }

  static Future<BenchmarkRow> _benchLottieNative(
    String id,
    String format,
    Uint8List rawBytes,
  ) async {
    final String jsonStr = utf8.decode(rawBytes);
    _ensureStageHost();

    Future<(DotLottieViewController?, double)> mountAndLoad(int keySeq) async {
      final Completer<void> loaded = Completer<void>();
      DotLottieViewController? ctrl;
      final Stopwatch sw = Stopwatch()..start();
      benchStageWidget.value = SizedBox(
        width: kGpuRasterSize.toDouble(),
        height: kGpuRasterSize.toDouble(),
        child: DotLottieView(
          key: ValueKey<String>('bench_dotlottie_${id}_$keySeq'),
          sourceType: 'json',
          source: jsonStr,
          autoplay: false,
          loop: false,
          useFrameInterpolation: true,
          fit: BoxFit.contain,
          onViewCreated: (DotLottieViewController c) => ctrl = c,
          onLoad: () {
            if (!loaded.isCompleted) loaded.complete();
          },
          onLoadError: () {
            if (!loaded.isCompleted) loaded.complete();
          },
        ),
      );
      await loaded.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () {},
      );
      sw.stop();
      return (ctrl, sw.elapsedMicroseconds.toDouble());
    }

    // Warmup
    final (DotLottieViewController? warmCtrl, double _) = await mountAndLoad(0);
    await warmCtrl?.dispose();
    benchStageWidget.value = null;
    await Future<void>.delayed(const Duration(milliseconds: 16));

    const int loadRuns = 10;
    final List<double> loadTimes = <double>[];
    DotLottieViewController? activeCtrl;
    for (int i = 1; i <= loadRuns; i++) {
      final (DotLottieViewController? ctrl, double us) = await mountAndLoad(i);
      loadTimes.add(us);
      if (i < loadRuns) {
        await ctrl?.dispose();
        benchStageWidget.value = null;
        await Future<void>.delayed(const Duration(milliseconds: 8));
      } else {
        activeCtrl = ctrl;
      }
    }

    final int rssBefore = ProcessInfo.currentRss;
    const int frames = 120;
    for (int i = 0; i < 10; i++) {
      await activeCtrl?.setProgress((i % 120) / 120.0);
    }
    final Stopwatch frameSw = Stopwatch()..start();
    for (int i = 0; i < frames; i++) {
      await activeCtrl?.setProgress((i % 120) / 120.0);
    }
    frameSw.stop();
    final double frameUs = frameSw.elapsedMicroseconds / frames;
    final int rssAfter = ProcessInfo.currentRss;
    final double rssDeltaMb =
        ((rssAfter - rssBefore).clamp(0, 1 << 30)) / (1024 * 1024);

    await activeCtrl?.dispose();
    benchStageWidget.value = null;

    // Note: DotLottieView is an async platform-view backed by ThorVG/Lottie
    // over MethodChannel, so `setProgress` measures IPC/control round-trip,
    // NOT synchronous `Picture.toImage(512, 512)` GPU rasterization. Report
    // `gpuRasterUs: -1.0` (N/A) and `rssInstanceCount: 1` accurately.
    return _buildRow(
      id: id,
      format: format,
      implementation: 'package:dotlottie_flutter',
      assetBytes: rawBytes.length,
      loadTimes: loadTimes,
      frameCpuUs: frameUs,
      gpuRasterUs: -1.0,
      rssDeltaMb: rssDeltaMb,
      rssInstanceCount: 1,
      rssMode: 'single_platform_view',
    );
  }

  static Future<BenchmarkRow> _benchRiveNative(
    String id,
    String format,
    Uint8List rawBytes,
  ) async {
    await initCanonicalRive();
    const int loadRuns = 25;
    final List<double> loadTimes = <double>[];
    final rive.File? warmup = await decodeCanonicalRiveFile(
      rawBytes,
      factory: rive.Factory.flutter,
    );
    warmup?.dispose();
    for (int i = 0; i < loadRuns; i++) {
      final Stopwatch sw = Stopwatch()..start();
      final rive.File? f = await decodeCanonicalRiveFile(
        rawBytes,
        factory: rive.Factory.flutter,
      );
      sw.stop();
      f?.dispose();
      loadTimes.add(sw.elapsedMicroseconds.toDouble());
    }

    final int rssBefore = ProcessInfo.currentRss;
    final List<rive.File> retainedFiles = <rive.File>[];
    final List<rive.Artboard> retained = <rive.Artboard>[];
    for (int i = 0; i < kRssInstanceCount; i++) {
      final rive.File? f = await decodeCanonicalRiveFile(
        rawBytes,
        factory: rive.Factory.flutter,
      );
      if (f != null) {
        retainedFiles.add(f);
        final rive.Artboard? abInst = f.defaultArtboard();
        if (abInst != null) retained.add(abInst);
      }
    }
    final int rssAfter = ProcessInfo.currentRss;
    final double rssDeltaMb =
        ((rssAfter - rssBefore).clamp(0, 1 << 30)) / (1024 * 1024);

    final rive.Artboard ab = retained.first;
    final rive.ViewModelInstance? vmi =
        bindDefaultViewModel(retainedFiles.first, ab);
    final rive.Animation? anim =
        ab.animationCount() > 0 ? ab.animationAt(0) : null;

    void drawFrame(ui.Canvas canvas, int i) {
      if (anim != null) {
        anim.advanceAndApply(1 / 60.0);
      } else {
        advanceCanonicalArtboard(ab, 1 / 60.0);
      }
      drawCanonicalArtboardToCanvas(
        canvas,
        ab,
        const ui.Size(kGpuRasterSize * 1.0, kGpuRasterSize * 1.0),
      );
    }

    for (int i = 0; i < 10; i++) {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      drawFrame(ui.Canvas(rec), i);
      rec.endRecording().dispose();
    }

    const int frames = 300;
    final Stopwatch frameSw = Stopwatch()..start();
    for (int i = 0; i < frames; i++) {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      drawFrame(ui.Canvas(rec), i);
      rec.endRecording().dispose();
    }
    frameSw.stop();
    final double cpuUs = frameSw.elapsedMicroseconds / frames;
    final double gpuUs = await _measureGpuRasterUs(drawFrame);

    anim?.dispose();
    vmi?.dispose();
    for (final rive.Artboard a in retained) {
      a.dispose();
    }
    for (final rive.File f in retainedFiles) {
      f.dispose();
    }
    retained.clear();
    return _buildRow(
      id: id,
      format: format,
      implementation: 'package:rive 0.14 (Factory.flutter)',
      assetBytes: rawBytes.length,
      loadTimes: loadTimes,
      frameCpuUs: cpuUs,
      gpuRasterUs: gpuUs,
      rssDeltaMb: rssDeltaMb,
    );
  }

  static Future<BenchmarkRow> _benchRiveHardwareRenderer(
    String id,
    String format,
    Uint8List rawBytes,
  ) async {
    await initCanonicalRive();
    if (!rive.Factory.rive.isSupported) {
      return _benchRiveNative(id, format, rawBytes);
    }
    const int loadRuns = 25;
    final List<double> loadTimes = <double>[];
    final rive.File? warmup = await decodeCanonicalRiveFile(
      rawBytes,
      factory: rive.Factory.rive,
    );
    warmup?.dispose();
    for (int i = 0; i < loadRuns; i++) {
      final Stopwatch sw = Stopwatch()..start();
      final rive.File? f = await decodeCanonicalRiveFile(
        rawBytes,
        factory: rive.Factory.rive,
      );
      sw.stop();
      f?.dispose();
      loadTimes.add(sw.elapsedMicroseconds.toDouble());
    }

    final int rssBefore = ProcessInfo.currentRss;
    final List<rive.File> retainedFiles = <rive.File>[];
    final List<rive.Artboard> retained = <rive.Artboard>[];
    for (int i = 0; i < kRssInstanceCount; i++) {
      final rive.File? f = await decodeCanonicalRiveFile(
        rawBytes,
        factory: rive.Factory.rive,
      );
      if (f != null) {
        retainedFiles.add(f);
        final rive.Artboard? abInst = f.defaultArtboard();
        if (abInst != null) retained.add(abInst);
      }
    }
    final int rssAfter = ProcessInfo.currentRss;
    final double rssDeltaMb =
        ((rssAfter - rssBefore).clamp(0, 1 << 30)) / (1024 * 1024);

    final rive.RenderTexture rt = rive.RiveNative.instance.makeRenderTexture();
    await rt.makeRenderTexture(kGpuRasterSize, kGpuRasterSize);

    final rive.Artboard ab = retained.first;
    final rive.ViewModelInstance? vmi =
        bindDefaultViewModel(retainedFiles.first, ab);
    final rive.Animation? anim =
        ab.animationCount() > 0 ? ab.animationAt(0) : null;
    final rive.AABB targetBounds = rive.AABB.fromValues(
      0,
      0,
      kGpuRasterSize.toDouble(),
      kGpuRasterSize.toDouble(),
    );

    void renderToTexture() {
      if (anim != null) {
        anim.advanceAndApply(1 / 60.0);
      } else {
        advanceCanonicalArtboard(ab, 1 / 60.0);
      }
      rt.clear(const Color(0x00000000));
      final rive.Renderer r = rt.renderer;
      r.save();
      r.align(rive.Fit.contain, Alignment.center, targetBounds, ab.bounds, 1.0);
      ab.draw(r);
      r.restore();
      rt.flush(1.0);
    }

    for (int i = 0; i < 10; i++) {
      renderToTexture();
    }

    const int frames = 300;
    final Stopwatch frameSw = Stopwatch()..start();
    for (int i = 0; i < frames; i++) {
      renderToTexture();
    }
    frameSw.stop();
    final double cpuUs = frameSw.elapsedMicroseconds / frames;

    // End-to-end GPU raster + Flutter texture composite (`RenderTexture.toImage`)
    const int gpuWarmup = 3;
    const int gpuRuns = 20;
    for (int i = 0; i < gpuWarmup; i++) {
      renderToTexture();
      final ui.Image img = await rt.toImage();
      img.dispose();
    }
    final Stopwatch gpuSw = Stopwatch()..start();
    for (int i = 0; i < gpuRuns; i++) {
      renderToTexture();
      final ui.Image img = await rt.toImage();
      img.dispose();
    }
    gpuSw.stop();
    final double gpuUs = gpuSw.elapsedMicroseconds / gpuRuns;

    rt.dispose();
    anim?.dispose();
    vmi?.dispose();
    for (final rive.Artboard a in retained) {
      a.dispose();
    }
    for (final rive.File f in retainedFiles) {
      f.dispose();
    }
    retained.clear();
    return _buildRow(
      id: id,
      format: format,
      implementation: 'package:rive 0.14 (Factory.rive)',
      assetBytes: rawBytes.length,
      loadTimes: loadTimes,
      frameCpuUs: cpuUs,
      gpuRasterUs: gpuUs,
      rssDeltaMb: rssDeltaMb,
    );
  }

  static Future<BenchmarkRow> _benchSvgaNative(
    String id,
    String format,
    Uint8List rawBytes,
  ) async {
    const int loadRuns = 25;
    final List<double> loadTimes = <double>[];
    final MovieEntity warm = await SVGAParser.shared.decodeFromBuffer(rawBytes);
    warm.dispose();
    for (int i = 0; i < loadRuns; i++) {
      final Stopwatch sw = Stopwatch()..start();
      final MovieEntity m = await SVGAParser.shared.decodeFromBuffer(rawBytes);
      sw.stop();
      loadTimes.add(sw.elapsedMicroseconds.toDouble());
      m.dispose();
    }

    final int rssBefore = ProcessInfo.currentRss;
    final List<MovieEntity> retained = <MovieEntity>[];
    for (int i = 0; i < kRssInstanceCount; i++) {
      retained.add(await SVGAParser.shared.decodeFromBuffer(rawBytes));
    }
    final int rssAfter = ProcessInfo.currentRss;
    final double rssDeltaMb =
        ((rssAfter - rssBefore).clamp(0, 1 << 30)) / (1024 * 1024);

    final MovieEntity movie = retained.first;
    final SVGAAnimationController svgaCtrl = SVGAAnimationController(
      vsync: const _BenchTickerProvider(),
    )..videoItem = movie;
    final (CustomPainter svgaPainter, VoidCallback disposeSvgaPainter) =
        _mountOffscreenPainter(
      SVGAImage(
        svgaCtrl,
        fit: BoxFit.contain,
        preferredSize: const ui.Size(
          kGpuRasterSize * 1.0,
          kGpuRasterSize * 1.0,
        ),
      ),
    );
    final int totalFrames =
        movie.params.frames > 0 ? movie.params.frames : 1;
    const ui.Size canvasSize =
        ui.Size(kGpuRasterSize * 1.0, kGpuRasterSize * 1.0);

    void drawSvgaFrame(ui.Canvas canvas, int fIdx) {
      svgaCtrl.value = (fIdx % totalFrames) / totalFrames;
      svgaPainter.paint(canvas, canvasSize);
    }

    for (int i = 0; i < totalFrames; i++) {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      drawSvgaFrame(ui.Canvas(rec), i);
      rec.endRecording().dispose();
    }

    const int frames = 300;
    final Stopwatch frameSw = Stopwatch()..start();
    for (int i = 0; i < frames; i++) {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      drawSvgaFrame(ui.Canvas(rec), i % totalFrames);
      rec.endRecording().dispose();
    }
    frameSw.stop();
    final double cpuUs = frameSw.elapsedMicroseconds / frames;
    final double gpuUs = await _measureGpuRasterUs(
      (ui.Canvas c, int i) => drawSvgaFrame(c, i % totalFrames),
    );

    disposeSvgaPainter();
    svgaCtrl.videoItem = null;
    svgaCtrl.dispose();
    for (final MovieEntity m in retained) {
      m.dispose();
    }
    return _buildRow(
      id: id,
      format: format,
      implementation: 'package:flutter_svga (SVGAPainter)',
      assetBytes: rawBytes.length,
      loadTimes: loadTimes,
      frameCpuUs: cpuUs,
      gpuRasterUs: gpuUs,
      rssDeltaMb: rssDeltaMb,
    );
  }

  static Future<BenchmarkRow> _benchSvgBaseline(Uint8List rawBytes) async {
    final String source = utf8.decode(rawBytes);
    const int loadRuns = 25;
    final List<double> loadTimes = <double>[];
    XmlSvgSmilBaseline.parse(source);
    for (int i = 0; i < loadRuns; i++) {
      final Stopwatch sw = Stopwatch()..start();
      XmlSvgSmilBaseline.parse(source);
      sw.stop();
      loadTimes.add(sw.elapsedMicroseconds.toDouble());
    }

    final int rssBefore = ProcessInfo.currentRss;
    final List<XmlSvgSmilBaseline> retained = List<XmlSvgSmilBaseline>.generate(
      kRssInstanceCount,
      (_) => XmlSvgSmilBaseline.parse(source),
    );
    final int rssAfter = ProcessInfo.currentRss;
    final double rssDeltaMb =
        ((rssAfter - rssBefore).clamp(0, 1 << 30)) / (1024 * 1024);

    final XmlSvgSmilBaseline baseline = retained.first;
    void drawFrame(ui.Canvas canvas, int i) {
      baseline.paint(canvas, (i % 120) / 120.0);
    }

    for (int i = 0; i < 5; i++) {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      drawFrame(ui.Canvas(rec), i);
      rec.endRecording().dispose();
    }

    const int frames = 120;
    final Stopwatch frameSw = Stopwatch()..start();
    for (int i = 0; i < frames; i++) {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      drawFrame(ui.Canvas(rec), i);
      rec.endRecording().dispose();
    }
    frameSw.stop();
    final double cpuUs = frameSw.elapsedMicroseconds / frames;
    final double gpuUs = await _measureGpuRasterUs(drawFrame);

    retained.clear();
    return _buildRow(
      id: 'svg_native',
      format: 'SVG (complex)',
      implementation: 'XML+SMIL Interpreter',
      assetBytes: rawBytes.length,
      loadTimes: loadTimes,
      frameCpuUs: cpuUs,
      gpuRasterUs: gpuUs,
      rssDeltaMb: rssDeltaMb,
    );
  }

  static BenchmarkRow _buildRow({
    required String id,
    required String format,
    required String implementation,
    required int assetBytes,
    required List<double> loadTimes,
    required double frameCpuUs,
    required double gpuRasterUs,
    required double rssDeltaMb,
    int rssInstanceCount = kRssInstanceCount,
    double? rssSharedDeltaMb,
    String rssMode = 'independent',
  }) {
    loadTimes.sort();
    final double median = loadTimes[loadTimes.length ~/ 2];
    final double p95 = loadTimes[((loadTimes.length - 1) * 0.95).round()];
    final double safeCpu = frameCpuUs > 0.1 ? frameCpuUs : 0.1;
    return BenchmarkRow(
      id: id,
      format: format,
      implementation: implementation,
      assetBytes: assetBytes,
      loadMedianUs: median,
      loadP95Us: p95,
      frameCpuUs: frameCpuUs,
      gpuRasterUs: gpuRasterUs,
      maxFpsSingle: 1e6 / safeCpu,
      maxFps10x: 1e6 / (safeCpu * 10.0),
      maxFps50x: 1e6 / (safeCpu * 50.0),
      rssDeltaMb: rssDeltaMb,
      rssInstanceCount: rssInstanceCount,
      rssSharedDeltaMb: rssSharedDeltaMb,
      rssMode: rssMode,
    );
  }
}

final class _BenchTickerProvider implements TickerProvider {
  const _BenchTickerProvider();

  @override
  Ticker createTicker(TickerCallback onTick) => Ticker(onTick);
}

/// Minimal root widget host used to mount a `package:dotdart` widget offscreen
/// and extract its underlying generated [CustomPainter] for direct benchmarking.
final class _OffscreenRoot extends RenderObjectWidget {
  const _OffscreenRoot(this.child);
  final Widget child;

  @override
  _OffscreenRootElement createElement() => _OffscreenRootElement(this);

  @override
  RenderObject createRenderObject(BuildContext context) => _DummyRenderBox();
}

final class _OffscreenRootElement extends RenderObjectElement
    with RootElementMixin {
  _OffscreenRootElement(_OffscreenRoot super.widget);
  Element? _child;

  @override
  void mount(Element? parent, Object? newSlot) {
    super.mount(parent, newSlot);
    _child = updateChild(_child, (widget as _OffscreenRoot).child, null);
  }

  void clearChild() {
    _child = updateChild(_child, null, null);
  }

  @override
  void visitChildren(ElementVisitor visitor) {
    if (_child != null) visitor(_child!);
  }

  @override
  void insertRenderObjectChild(RenderObject child, Object? slot) {}

  @override
  void moveRenderObjectChild(
    RenderObject child,
    Object? oldSlot,
    Object? newSlot,
  ) {}

  @override
  void removeRenderObjectChild(RenderObject child, Object? slot) {}
}

final class _DummyRenderBox extends RenderBox {
  @override
  void performLayout() {
    size = const ui.Size(kGpuRasterSize * 1.0, kGpuRasterSize * 1.0);
  }
}
