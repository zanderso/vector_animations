// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:dotlottie_flutter/dotlottie_flutter.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svga/flutter_svga.dart';
import 'package:rive/rive.dart' as rive;
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_glsl/vector_animations_glsl.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';
import 'package:vector_graphics/vector_graphics.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart' as vgc;

import 'benchmark_runner.dart';
import 'canonical_rive.dart';
import 'gen/dotdart_lotties.g.dart';
import 'showcase_tools.dart';
import 'smil_svg_snapshot.dart';

/// Format category for every test asset in the example app.
enum _AssetFormat {
  rive('Rive (.riv)', 'package:rive'),
  lottie('Lottie (.json)', 'package:dotlottie_flutter'),
  dotLottie('dotLottie (.lottie)', 'package:dotlottie_flutter'),
  tgs('Telegram (.tgs)', 'package:dotlottie_flutter'),
  svga('SVGA (.svga)', 'package:flutter_svga'),
  svg('Animated SVG (.svg)', 'package:vector_graphics');

  const _AssetFormat(this.label, this.canonicalPackage);
  final String label;
  final String canonicalPackage;
}

/// Metadata for a single test animation displayed in Showcase and Compare tabs.
final class _CatalogItem {
  const _CatalogItem({
    required this.key,
    required this.format,
    required this.ext,
    required this.title,
    required this.features,
    this.svgCycleSeconds = 2.0,
    this.glslShader,
    this.dotLottieThemes = const <String>[],
  });

  final String key;
  final _AssetFormat format;
  final String ext;
  final String title;
  final String features;
  final double svgCycleSeconds;

  /// Optional compiled Flutter GLSL shader metadata `(asset, outPoint, durationMs)`.
  final (String asset, double outPoint, int durationMs)? glslShader;

  /// Optional dotLottie v2 theme IDs exposed via a live theme switcher.
  final List<String> dotLottieThemes;

  /// Whether a `package:dotdart` generated `CustomPainter` exists for this item.
  bool get hasDotdart => _dotdartBuilders.containsKey(key);

  String get sourceAsset => 'assets/$key.$ext';
  String vanimAsset(OptimizationGoal goal) =>
      'assets/${key}_${goal.name}.vanim';
  String get vgpuAsset => 'assets/$key.vgpu';
}

typedef _DotdartWidgetBuilder = Widget Function({
  double? width,
  double? height,
  double? progress,
  LottiePlayback playback,
});

final Map<String, _DotdartWidgetBuilder> _dotdartBuilders =
    <String, _DotdartWidgetBuilder>{
      'lottie_job_cards':
          ({
            double? width,
            double? height,
            double? progress,
            LottiePlayback playback = LottiePlayback.loop,
          }) => $DotdartLotties.lottieJobCards(
            width: width,
            height: height,
            progress: progress,
            playback: playback,
          ),
      'complex_lottie':
          ({
            double? width,
            double? height,
            double? progress,
            LottiePlayback playback = LottiePlayback.loop,
          }) => $DotdartLotties.complexLottie(
            width: width,
            height: height,
            progress: progress,
            playback: playback,
          ),
      'lottie_nested_paints':
          ({
            double? width,
            double? height,
            double? progress,
            LottiePlayback playback = LottiePlayback.loop,
          }) => $DotdartLotties.lottieNestedPaints(
            width: width,
            height: height,
            progress: progress,
            playback: playback,
          ),
      'lottie_2parents_matte':
          ({
            double? width,
            double? height,
            double? progress,
            LottiePlayback playback = LottiePlayback.loop,
          }) => $DotdartLotties.lottie2parentsMatte(
            width: width,
            height: height,
            progress: progress,
            playback: playback,
          ),
      'lottie_animated_trim':
          ({
            double? width,
            double? height,
            double? progress,
            LottiePlayback playback = LottiePlayback.loop,
          }) => $DotdartLotties.lottieAnimatedTrim(
            width: width,
            height: height,
            progress: progress,
            playback: playback,
          ),
      'lottie_tent':
          ({
            double? width,
            double? height,
            double? progress,
            LottiePlayback playback = LottiePlayback.loop,
          }) => $DotdartLotties.lottieTent(
            width: width,
            height: height,
            progress: progress,
            playback: playback,
          ),
    };

Widget _buildDotdartPreview(
  _CatalogItem item, {
  required double size,
  VectorAnimationController? syncController,
}) {
  final _DotdartWidgetBuilder? builder = _dotdartBuilders[item.key];
  if (builder == null) return const SizedBox.shrink();
  if (syncController == null) {
    return builder(width: size, height: size, playback: LottiePlayback.loop);
  }
  return ListenableBuilder(
    listenable: syncController,
    builder: (BuildContext context, Widget? child) {
      return builder(
        width: size,
        height: size,
        progress: syncController.progress.clamp(0.0, 1.0),
      );
    },
  );
}

/// All 51 bundled test animations across all 4 formats (11 Rive, 17 Lottie,
/// 12 SVGA 2.0, and 11 Animated SVG), covering every source asset under
/// `assets/` and every compiled GLSL shader under `shaders/`.
const List<_CatalogItem> _allTestInputs = <_CatalogItem>[
  // Rive (.riv) — 11 Rive v7 files
  _CatalogItem(
    key: 'vehicles',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Vehicles',
    features: 'Production scene, 220 nodes, 257 tracks, DrawRules, TrimPath, blend modes',
  ),
  _CatalogItem(
    key: 'rive_off_road_car',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Off-Road Car [Stress]',
    features: 'Production 132-node vehicle, 1,161 verbs, spinning wheels, hills, clouds',
  ),
  _CatalogItem(
    key: 'rive_little_machine',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Little Machine [Stress]',
    features: 'Production 120-node retro robot, 104 tracks, gradients, buttons',
    glslShader: ('shaders/rive_little_machine.frag', 60.0, 1000),
  ),
  _CatalogItem(
    key: 'rive_rocket',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Rocket',
    features:
        'ClippingShape mask, rounded-corner StraightVertex morphs, gradients',
    glslShader: ('shaders/rive_rocket.frag', 60.0, 1000),
  ),
  _CatalogItem(
    key: 'rive_liquid_download',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Liquid Download',
    features:
        'Cubic morph waves, TrimPath strokes, multi-track progress timeline',
  ),
  _CatalogItem(
    key: 'rive_rating',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Star Rating',
    features: 'Parametric stars/polygons, animated fills & scale springs, 909 keyframes',
    glslShader: ('shaders/rive_rating.frag', 360.0, 6000),
  ),
  _CatalogItem(
    key: 'rive_solo',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Solo Switch',
    features: 'Solo node visibility switching via KeyFrameId activeComponentId',
    glslShader: ('shaders/rive_solo.frag', 60.0, 1000),
  ),
  _CatalogItem(
    key: 'rive_adversarial_clips_vertices',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Clips, Trim & Vertices [Audit]',
    features: 'evenOdd ClippingShape, moving clip matte, CubicDetachedVertex hold/linear, TrimPath',
  ),
  _CatalogItem(
    key: 'rive_centaur',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Centaur',
    features: 'Production Rive character, bone hierarchy, layered shapes & smooth curves',
  ),
  _CatalogItem(
    key: 'rive_skins_demo',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Skins Demo',
    features:
        'Production Rive character with skin variants, layered fills & strokes',
  ),
  _CatalogItem(
    key: 'rive_url_event_button',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: URL Event Button',
    features:
        'Interactive Rive UI button with rounded geometry, strokes & timeline',
  ),
  // Lottie (.json) — 17 examples (including dotdart CustomPainter comparisons!)
  _CatalogItem(
    key: 'lottie_job_cards',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Job Cards [dotdart 979 KB]',
    features: 'dotdart flagship 979 KB carousel -> 23 KB VANIM (size) vs 520 KB Dart CustomPainter',
  ),
  _CatalogItem(
    key: 'complex_lottie',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Orbital Complex',
    features: '28 layers, TrimPath, Repeater, shape morphing, spatial Bezier, gradients',
    glslShader: ('shaders/complex_lottie.frag', 120.0, 2000),
  ),
  _CatalogItem(
    key: 'lottie_nested_paints',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Nested Paints [dotdart]',
    features: '2 KB nested group fills/strokes, dotdart CustomPainter & GLSL comparison',
    glslShader: ('shaders/lottie_nested_paints.frag', 60.0, 2000),
  ),
  _CatalogItem(
    key: 'lottie_2parents_matte',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: 2-Parent Matte [dotdart]',
    features:
        '2.5 KB parented alpha track matte, dotdart CustomPainter comparison',
  ),
  _CatalogItem(
    key: 'lottie_animated_trim',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Animated Trim [dotdart]',
    features:
        '7.8 KB animated TrimPath strokes, dotdart CustomPainter comparison',
    glslShader: ('shaders/lottie_animated_trim.frag', 48.0, 2000),
  ),
  _CatalogItem(
    key: 'lottie_tent',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Tent [dotdart 117 KB]',
    features: '117 KB Lottie with embedded image (skipped by dotdart) + vector curves',
  ),
  _CatalogItem(
    key: 'lottie_logo1',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Airbnb Logo 1 [Stress]',
    features: 'Real-world AE v4 export, 167 nodes, 89 tracks, zero-opacity parent MASTER',
  ),
  _CatalogItem(
    key: 'lottie_pin_jump',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Pin Jump [Stress]',
    features: 'Real-world Airbnb PinJump, morphing Bezier pin, parent null, steep easing',
    glslShader: ('shaders/lottie_pin_jump.frag', 93.0, 3100),
  ),
  _CatalogItem(
    key: 'lottie_happy2016',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Happy 2016 [Stress]',
    features: '307 KB real-world AE export, 251 nodes, 158 tracks, time-remapped precomp',
  ),
  _CatalogItem(
    key: 'lottie_mattes_masks',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Mattes & Masks',
    features: 'Alpha track matte, Add/Subtract vector masks, parenting, solid, precomp',
  ),
  _CatalogItem(
    key: 'lottie_strokes_dashes',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Strokes & Dashes',
    features: 'Gradient dashed stroke, animated dash offset/width/color, split pos, skew',
    glslShader: ('shaders/lottie_strokes_dashes.frag', 60.0, 2000),
  ),
  _CatalogItem(
    key: 'lottie_primitives_morph',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Primitives & Hold',
    features: 'Animated rect radius, star/polygon polystar, hold keyframes, screen blend',
    glslShader: ('shaders/lottie_primitives_morph.frag', 60.0, 2000),
  ),
  _CatalogItem(
    key: 'lottie_adversarial_edge_cases',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Edge Cases [Audit]',
    features: 'evenOdd donut cutout, gradient alpha stops + animated s/e/o, centered rect & ellipse p/s',
    glslShader: ('shaders/lottie_adversarial_edge_cases.frag', 60.0, 2000),
  ),
  _CatalogItem(
    key: 'lottie_bouncing_ball',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Bouncing Ball',
    features: 'Squash-and-stretch ball & shadow precomp, split X/Y position, track matte',
  ),
  _CatalogItem(
    key: 'lottie_brain',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Brain',
    features:
        '13 masked TrimPath stroke reveal layers with staggered keyframes',
  ),
  _CatalogItem(
    key: 'lottie_ellipse_direction',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Ellipse Direction',
    features: 'Clockwise vs counter-clockwise ellipse winding with 50% TrimPath & GLSL',
    glslShader: ('shaders/lottie_ellipse_direction.frag', 180.0, 3000),
  ),
  _CatalogItem(
    key: 'lottie_twitter_heart',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Twitter Heart',
    features: 'Bursting heart with 14 radial TrimPath particles, color & scale springs',
    glslShader: ('shaders/lottie_twitter_heart.frag', 116.0, 1933),
  ),
  // SVGA 2.0 (.svga) — 12 examples
  _CatalogItem(
    key: 'complex_svga',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA: 24-Sprite Swarm',
    features: '24 sprites, 60 frames, affine transforms, rects, ellipses, alpha fades',
    glslShader: ('shaders/complex_svga.frag', 60.0, 2000),
  ),
  _CatalogItem(
    key: 'svga_posche',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA: Porsche [Stress]',
    features:
        '167 KB real-world SVGA, 67 sprites, embedded PNGs, animated clipPaths',
  ),
  _CatalogItem(
    key: 'svga_empty_state',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA: Watermelon [Stress]',
    features: '57 KB real-world vector SVGA, 11,260 -> 1,392 keyframes, shape transforms',
  ),
  _CatalogItem(
    key: 'svga_pin_jump',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA: Pin Jump [Stress]',
    features:
        'Real-world vector SVGA, per-frame path morphing & fill color changes',
    glslShader: ('shaders/svga_pin_jump.frag', 93.0, 3100),
  ),
  _CatalogItem(
    key: 'svga_clips_dashes',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA: Clips & Dashes',
    features:
        'clipPath diamond mask, sliding stripes, animated dashed border, blink',
    glslShader: ('shaders/svga_clips_dashes.frag', 30.0, 1000),
  ),
  _CatalogItem(
    key: 'svga_bitmaps_mixed',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA: Embedded Bitmaps',
    features:
        'Embedded RGBA PNG sprite composited with rotating vector dashed ring',
  ),
  _CatalogItem(
    key: 'svga_paths_keep',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA: Paths & KEEP',
    features: 'Cubic heart path, quadratic wave, ShapeType.KEEP carryover, round caps',
    glslShader: ('shaders/svga_paths_keep.frag', 30.0, 1000),
  ),
  _CatalogItem(
    key: 'svga_topology_count_morph',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA: Dynamic Count & Topology [Audit]',
    features: 'Dynamic shape count (1->3->2), changing pathD verb topology (tri->star->shield)',
    glslShader: ('shaders/svga_topology_count_morph.frag', 30.0, 2000),
  ),
  _CatalogItem(
    key: 'svga_angel',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA: Angel [Stress]',
    features:
        '210 KB real-world SVGA, layered bitmap sprites & affine transforms',
  ),
  _CatalogItem(
    key: 'svga_audio_biling',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA: Audio Biling',
    features:
        '16 KB real-world SVGA audio equalizer & sparkle sprite animation',
  ),
  _CatalogItem(
    key: 'svga_hamburger_arrow',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA: Hamburger Arrow',
    features:
        'Vector SVGA morphing hamburger menu icon to back-arrow transition',
    glslShader: ('shaders/svga_hamburger_arrow.frag', 180.0, 6000),
  ),
  _CatalogItem(
    key: 'svga_heartbeat',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA: Heartbeat [Stress]',
    features:
        '124 KB real-world SVGA with pulsing bitmap/vector sprites & fades',
  ),
  // Animated SVG (SMIL .svg) — 11 examples
  _CatalogItem(
    key: 'complex_svg',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG: Radar & Motion',
    features: 'Linear/radial gradients, <filter> blur, dashoffset, <animateMotion><mpath>, morph',
    svgCycleSeconds: 3.0,
    glslShader: ('shaders/complex_svg.frag', 180.0, 3000),
  ),
  _CatalogItem(
    key: 'svg_ball_triangle',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG: Ball Triangle [Stress]',
    features:
        'Real SamHerbert SVG-Loader, root <svg stroke>, animated cx/cy circles',
    svgCycleSeconds: 2.2,
    glslShader: ('shaders/svg_ball_triangle.frag', 132.0, 2200),
  ),
  _CatalogItem(
    key: 'svg_clock',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG: Multi-Period Clock [Stress]',
    features: 'Real n3r4zzurr0 spinner, 9s vs 0.75s tiled rotations, compact arc flags',
    svgCycleSeconds: 9.0,
    glslShader: ('shaders/svg_clock.frag', 540.0, 9000),
  ),
  _CatalogItem(
    key: 'svg_transforms_shapes',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG: Shapes & Splines',
    features: 'rect/circle/ellipse/polygon/polyline/line, rotate/scale/translate, keySplines',
    svgCycleSeconds: 2.0,
    glslShader: ('shaders/svg_transforms_shapes.frag', 120.0, 2000),
  ),
  _CatalogItem(
    key: 'svg_defs_clips_set',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG: Defs, Clips & Set',
    features:
        '<defs>/<use> symbols, <clipPath>, userSpaceOnUse, <set>, evenodd arcs',
    svgCycleSeconds: 2.0,
    glslShader: ('shaders/svg_defs_clips_set.frag', 120.0, 2000),
  ),
  _CatalogItem(
    key: 'svg_opacity_strokes',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG: Opacity & Strokes',
    features: 'butt/round/square caps, bevel joins, dashed ring, animated stroke & group opacity',
    svgCycleSeconds: 2.0,
    glslShader: ('shaders/svg_opacity_strokes.frag', 120.0, 2000),
  ),
  _CatalogItem(
    key: 'svg_additive_clips_begin',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG: Additive TF & Clips [Audit]',
    features: 'Static transform + additive rotate/scale, union <clipPath>, clip-rule=evenodd, begin delay',
    svgCycleSeconds: 2.0,
    glslShader: ('shaders/svg_additive_clips_begin.frag', 120.0, 2000),
  ),
  _CatalogItem(
    key: 'svg_hearts',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG: Pulsing Hearts',
    features:
        'SamHerbert SVG-Loader, staggered fill-opacity <animate> heart paths',
    svgCycleSeconds: 2.1,
    glslShader: ('shaders/svg_hearts.frag', 126.0, 2100),
  ),
  _CatalogItem(
    key: 'svg_rings',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG: Expanding Rings',
    features: 'SamHerbert SVG-Loader, animated circle radius, stroke-width & stroke-opacity',
    svgCycleSeconds: 6.0,
  ),
  _CatalogItem(
    key: 'svg_spinner_12dots',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG: 12-Dot Spinner',
    features: 'n3r4zzurr0 spinner, chained SMIL begin events, keySplines radius & 6s rotation',
    svgCycleSeconds: 6.0,
    glslShader: ('shaders/svg_spinner_12dots.frag', 360.0, 6000),
  ),
  _CatalogItem(
    key: 'svg_spinner_bounce',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG: Bouncing Dots',
    features: 'n3r4zzurr0 3-dot loader, chained SMIL begin/end delays & keySplines cy bounce',
    svgCycleSeconds: 0.8,
    glslShader: ('shaders/svg_spinner_bounce.frag', 48.0, 800),
  ),
  // ---------------------------------------------------------------------------
  // Cluster 8 Promoted Corpus Assets (E-PROM-1 through E-PROM-17)
  // ---------------------------------------------------------------------------
  // dotLottie v2 (.lottie) — E-PROM-1
  _CatalogItem(
    key: 'dotlottie_v2_multi_themes',
    format: _AssetFormat.dotLottie,
    ext: 'lottie',
    title: 'dotLottie v2: Multi-Themes',
    features: 'dotLottie v2 ZIP manifest + 6 selectable themes (dark/sky/light/animated)',
    dotLottieThemes: <String>[
      'dark',
      'sky',
      'light',
      'animated_light',
      'animated_dark',
      'animated_sky',
    ],
  ),
  _CatalogItem(
    key: 'dotlottie_v2_image',
    format: _AssetFormat.dotLottie,
    ext: 'lottie',
    title: 'dotLottie v2: Archive Image',
    features: 'dotLottie v2 ZIP with external bundled raster image asset',
  ),
  _CatalogItem(
    key: 'dotlottie_cat',
    format: _AssetFormat.dotLottie,
    ext: 'lottie',
    title: 'dotLottie: Cat',
    features: 'Real-world dotLottie ZIP archive animation',
  ),
  // Telegram Animated Sticker (.tgs) — E-PROM-2
  _CatalogItem(
    key: 'tgs_lightning_bug',
    format: _AssetFormat.tgs,
    ext: 'tgs',
    title: 'Telegram (.tgs): Lightning Bug',
    features: 'Gzip Lottie .tgs, animated gradientStops, dashArray, curved spatial Beziers, round caps',
  ),
  // SVGA 1.x ZIP — E-PROM-3
  _CatalogItem(
    key: 'svga1x_rocket',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA 1.x: Rocket [ZIP]',
    features: 'SVGA 1.x ZIP movie.spec + PNG sprites (unsupported by package:flutter_svga)',
  ),
  _CatalogItem(
    key: 'svga1x_matte_bitmap',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA 1.x: Matte Bitmap [ZIP]',
    features: 'SVGA 1.x ZIP movie.spec with bitmap matte (unsupported by package:flutter_svga)',
  ),
  // Lottie Gradient Stops — E-PROM-4
  _CatalogItem(
    key: 'lottie_grad_color_kf',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Animated Gradient Stops',
    features: 'AnimatedProperty.gradientStops color keyframe interpolation across VANIM, GPU & GLSL',
    glslShader: ('shaders/lottie_grad_color_kf.frag', 6912.0, 288000),
  ),
  _CatalogItem(
    key: 'lottie_grad_opacity_stops',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Gradient Opacity Stops',
    features: 'Animated gradient alpha/opacity stops + MatteMode.alphaInverted',
  ),
  // Lottie Animated Dash Array — E-PROM-5
  _CatalogItem(
    key: 'lottie_animated_dash',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Animated Dash Array',
    features: 'AnimatedProperty.dashArray dynamic dash/gap interpolation across VANIM, GPU & GLSL',
    glslShader: ('shaders/lottie_animated_dash.frag', 604.0, 10067),
  ),
  // Lottie Vector Glyphs & System Text — E-PROM-6
  _CatalogItem(
    key: 'lottie_glyph_chars',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Text Layout',
    features: 'Lottie text layer layout & cached ui.Paragraph rendering',
  ),
  _CatalogItem(
    key: 'lottie_centered_text',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Centered Text',
    features: 'System-font text justification mapping (center alignment)',
  ),
  _CatalogItem(
    key: 'lottie_box_text',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Box Text Position',
    features: 'Multi-line box-width text layout & bounding-box wrapping',
  ),
  // Lottie Merge Paths CSG & Modifiers — E-PROM-7
  _CatalogItem(
    key: 'lottie_offset_zigzag_pucker',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Merge Paths & Modifiers',
    features: 'Static Merge Paths CSG + Offset Path, Zig Zag & Pucker/Bloat modifiers',
  ),
  _CatalogItem(
    key: 'lottie_merge_paths_battery',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Battery (Merge Paths)',
    features: 'Real-world animation exercising static boolean CSG Merge Paths',
  ),
  // Lottie Animated Vector Mask — E-PROM-8
  _CatalogItem(
    key: 'lottie_animated_mask',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Animated Mask & Opacity',
    features: 'Morphing vector mask path + animated mask opacity in VANIM & Flutter GPU',
  ),
  // Lottie Layer Effects — E-PROM-9
  _CatalogItem(
    key: 'lottie_animated_shadow',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Animated Drop Shadow',
    features: 'EffectKind.dropShadow with animated blur sigma across VANIM & Flutter GPU',
  ),
  _CatalogItem(
    key: 'lottie_fill_blur',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Fill Blur',
    features: 'Animated Gaussian blur effect on vector fill layer',
  ),
  _CatalogItem(
    key: 'lottie_grad_fill_blur',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Gradient Fill Blur',
    features: 'Gaussian blur layer effect over gradient fill',
  ),
  _CatalogItem(
    key: 'lottie_fill_overlay_bell',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Fill Overlay (Bell)',
    features: 'EffectKind.fillOverlay tinting animated bell icon',
  ),
  _CatalogItem(
    key: 'lottie_tint_truecosmos',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Tint & Glyphs (TrueCosmos)',
    features: 'EffectKind.tint + embedded chars[] vector glyphs compiled to vector paths',
  ),
  // Luma / Inverted Mattes & W3C Blend Modes — E-PROM-10
  _CatalogItem(
    key: 'lottie_luma_matte_blend',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Luma Matte & Blend',
    features: 'MatteMode.luma track matte + blend modes',
  ),
  _CatalogItem(
    key: 'lottie_inverted_matte',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Inverted Alpha Matte',
    features: 'MatteMode.alphaInverted overlapping mask cutout',
  ),
  _CatalogItem(
    key: 'lottie_blend_darken',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie Blend: Darken (bm=4)',
    features: 'W3C Darken blend mode verified across VANIM & GLSL',
    glslShader: ('shaders/lottie_blend_darken.frag', 180.0, 3000),
  ),
  _CatalogItem(
    key: 'lottie_blend_lighten',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie Blend: Lighten (bm=5)',
    features: 'W3C Lighten blend mode verified across VANIM & GLSL',
    glslShader: ('shaders/lottie_blend_lighten.frag', 180.0, 3000),
  ),
  _CatalogItem(
    key: 'lottie_blend_color_dodge',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie Blend: Color Dodge (bm=6)',
    features: 'W3C Color Dodge blend mode verified across VANIM & GLSL',
    glslShader: ('shaders/lottie_blend_color_dodge.frag', 180.0, 3000),
  ),
  _CatalogItem(
    key: 'lottie_blend_color_burn',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie Blend: Color Burn (bm=7)',
    features: 'W3C Color Burn blend mode verified across VANIM & GLSL',
    glslShader: ('shaders/lottie_blend_color_burn.frag', 180.0, 3000),
  ),
  _CatalogItem(
    key: 'lottie_blend_hard_light',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie Blend: Hard Light (bm=8)',
    features: 'W3C Hard Light blend mode verified across VANIM & GLSL',
    glslShader: ('shaders/lottie_blend_hard_light.frag', 180.0, 3000),
  ),
  _CatalogItem(
    key: 'lottie_blend_difference',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie Blend: Difference (bm=10)',
    features: 'W3C Difference blend mode verified across VANIM & GLSL',
    glslShader: ('shaders/lottie_blend_difference.frag', 180.0, 3000),
  ),
  _CatalogItem(
    key: 'lottie_blend_exclusion',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie Blend: Exclusion (bm=11)',
    features: 'W3C Exclusion blend mode verified across VANIM & GLSL',
    glslShader: ('shaders/lottie_blend_exclusion.frag', 180.0, 3000),
  ),
  _CatalogItem(
    key: 'lottie_blend_hue',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie Blend: Hue (bm=12)',
    features: 'W3C Hue blend mode verified across VANIM & GLSL',
    glslShader: ('shaders/lottie_blend_hue.frag', 180.0, 3000),
  ),
  _CatalogItem(
    key: 'lottie_blend_saturation',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie Blend: Saturation (bm=13)',
    features: 'W3C Saturation blend mode verified across VANIM & GLSL',
    glslShader: ('shaders/lottie_blend_saturation.frag', 180.0, 3000),
  ),
  _CatalogItem(
    key: 'lottie_blend_color',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie Blend: Color (bm=14)',
    features: 'W3C Color blend mode verified across VANIM & GLSL',
    glslShader: ('shaders/lottie_blend_color.frag', 180.0, 3000),
  ),
  _CatalogItem(
    key: 'lottie_blend_luminosity',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie Blend: Luminosity (bm=15)',
    features: 'W3C Luminosity blend mode verified across VANIM & GLSL',
    glslShader: ('shaders/lottie_blend_luminosity.frag', 180.0, 3000),
  ),
  _CatalogItem(
    key: 'rive_additive_blend',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Additive Blend (plus)',
    features: 'CodecBlendMode.plus additive blending across VANIM, Flutter GPU & GLSL',
    glslShader: ('shaders/rive_additive_blend.frag', 60.0, 1000),
  ),
  // Lottie Morph Harmonization, Spatial Beziers, Time-Stretch, Modifiers — E-PROM-11
  _CatalogItem(
    key: 'lottie_diff_points_morph',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Mismatched Points Morph',
    features: 'H-IR-5 morph topology harmonization equalizing differing vertex counts',
    glslShader: ('shaders/lottie_diff_points_morph.frag', 153.0, 5100),
  ),
  _CatalogItem(
    key: 'lottie_auto_orient',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Auto-Orient Spatial Path',
    features: 'H-IR-4 curved spatial Bezier arc-length resampling + auto-orient rotation',
    glslShader: ('shaders/lottie_auto_orient.frag', 284.0, 9476),
  ),
  _CatalogItem(
    key: 'lottie_bounce_easings',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Bounce Easings',
    features: 'Curved spatial Beziers with steep cubic bounce easing curves',
  ),
  _CatalogItem(
    key: 'lottie_time_stretch_envelope',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Time-Stretch (Envelope)',
    features:
        'H-LOT-1 precomp time-stretch (sr != 1) lowered to timeRemap track',
  ),
  _CatalogItem(
    key: 'lottie_fractional_fps',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Low / Fractional FPS',
    features:
        'Non-standard frame-rate handling (3 fps) across VANIM, GPU & GLSL',
    glslShader: ('shaders/lottie_fractional_fps.frag', 3.0, 1000),
  ),
  _CatalogItem(
    key: 'lottie_rounded_corners',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Animated Round Corners',
    features: 'EffectKind.roundCorners + AnimatedProperty.roundRadius',
  ),
  _CatalogItem(
    key: 'lottie_repeater_offset',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Animated Repeater Offset',
    features:
        'AnimatedProperty.repeaterOffset driving repeated transform copies',
  ),
  _CatalogItem(
    key: 'lottie_star_skew',
    format: _AssetFormat.lottie,
    ext: 'json',
    title: 'Lottie: Animated Star Skew Axis',
    features: 'AnimatedProperty.skewAxis on parametric polystar across VANIM, GPU & GLSL',
    glslShader: ('shaders/lottie_star_skew.frag', 61.0, 2035),
  ),
  // Rive NestedArtboard, Embedded Image/Mesh, Joystick/FollowPath/BoneLength — E-PROM-12, 13, 14
  _CatalogItem(
    key: 'rive_nested_inputs',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Nested Artboard Inputs',
    features: 'H-RIV-1 NestedArtboard precomp + NestedStateMachine inputs',
  ),
  _CatalogItem(
    key: 'rive_nested_electrified_btn',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Electrified Nested Button',
    features: 'NestedArtboard + TransformConstraint interactive button',
  ),
  _CatalogItem(
    key: 'rive_mesh_ball_elements',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Deformable UV Mesh',
    features: 'H-RIV-3 out-of-band ImageAsset + 290-vertex skeletal deformable UV triangle Mesh (drawVertices & GPU)',
  ),
  _CatalogItem(
    key: 'rive_embedded_image',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Embedded Image Asset',
    features: 'H-RIV-3 lossless embedded PNG ImageAsset drawable + animated Clip state machine',
  ),
  _CatalogItem(
    key: 'rive_out_of_band_image',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Out-of-Band Clipped Image',
    features: 'H-RIV-3 out-of-band ImageAsset loaded at runtime + animated rounded-rect Clip state machine',
  ),
  _CatalogItem(
    key: 'rive_joystick_coyote',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Coyote (2D Joystick Rig)',
    features: 'H-RIV-4 2D Joystick state-machine mixing + embedded ImageAsset + skeletal rig',
  ),
  _CatalogItem(
    key: 'rive_joystick_rewards',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Rewards (Joystick + FollowPath)',
    features: 'H-RIV-4 2D Joystick + FollowPathConstraint character animation',
  ),
  _CatalogItem(
    key: 'rive_bone_length_skills',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive: Skills (Animated BoneLength)',
    features: 'AnimatedProperty.boneLength driving skeletal rig deformation',
  ),
  // Rive Marketplace (.riv) — 17 real-world community examples
  _CatalogItem(
    key: 'rive_mp_glass_battery',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Glass Battery',
    features: '2 artboards, 2 SMs, 2 ViewModels, embedded font, glassmorphism battery gauge',
  ),
  _CatalogItem(
    key: 'rive_mp_dashboard',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Dashboard',
    features: '16 artboards, 17 SMs, ViewModel, 4 images, 3 fonts, interactive UI dashboard',
  ),
  _CatalogItem(
    key: 'rive_mp_interactive_icon_set',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Interactive Icon Set',
    features: '43 artboards, 43 SMs, ViewModel, animated icon library',
  ),
  _CatalogItem(
    key: 'rive_mp_interactive_sasquatich',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Interactive Sasquatich',
    features: '10 artboards, 10 SMs, 6 ViewModels, 22 images, interactive character rig',
  ),
  _CatalogItem(
    key: 'rive_mp_raivu_website_hero',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Raivu Website Hero',
    features: '11 artboards, 11 SMs, ViewModel, embedded font, responsive hero banner',
  ),
  _CatalogItem(
    key: 'rive_mp_cloner_scripted_path_effect',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Cloner Path Effect',
    features: '1 artboard, 1 SM, ViewModel, procedural cloner path effect',
  ),
  _CatalogItem(
    key: 'rive_mp_character_selection_menu',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Character Selection Menu',
    features:
        '9 artboards, 9 SMs, ViewModel, 24 images, 3 fonts, interactive menu',
  ),
  _CatalogItem(
    key: 'rive_mp_maasai_inspired_event_hero_banner_concept',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Maasai Event Hero Banner',
    features: '6 artboards, 6 SMs, ViewModel, 5 embedded fonts, illustrated hero banner',
  ),
  _CatalogItem(
    key: 'rive_mp_vintage_bike',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Vintage Bike',
    features: '9 artboards, 9 SMs, 11 ViewModels, 18 images, 3 fonts, interactive scene',
  ),
  _CatalogItem(
    key: 'rive_mp_auto_wrapping_pill_menu',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Auto-Wrapping Pill Menu',
    features: '1 artboard, 1 SM, ViewModel, embedded font, Flexbox wrapping pill menu',
  ),
  _CatalogItem(
    key: 'rive_mp_interactive_aquarium',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Interactive Aquarium',
    features: '5 artboards, 5 SMs, 3 ViewModels, interactive aquatic scene',
  ),
  _CatalogItem(
    key: 'rive_mp_kuzu_kuzu_mee',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Kuzu Kuzu Mee',
    features:
        '6 artboards, 6 SMs, ViewModel, embedded font, character animation',
  ),
  _CatalogItem(
    key: 'rive_mp_interactive_character_follow',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Character Follow',
    features: '2 artboards, 2 SMs, ViewModel, pointer-tracking character rig',
  ),
  _CatalogItem(
    key: 'rive_mp_treasure_valley_interactive_map',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Treasure Valley Map',
    features: '29 artboards, 29 SMs, 4 ViewModels, 2 fonts, interactive adventure map',
  ),
  _CatalogItem(
    key: 'rive_mp_snake_raster_animation',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Snake Raster Animation',
    features: '1 artboard, 1 SM, 18 raster images, frame/mesh snake animation',
  ),
  _CatalogItem(
    key: 'rive_mp_sobo',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Sobo',
    features:
        '13 artboards, 20 SMs, ViewModel, embedded font, multi-state character',
  ),
  _CatalogItem(
    key: 'rive_mp_jazz_manouche_character',
    format: _AssetFormat.rive,
    ext: 'riv',
    title: 'Rive Marketplace: Jazz Manouche Character',
    features:
        '1 artboard, 1 SM, ViewModel, 2 fonts, expressive rigged musician',
  ),
  // SVGA Grouped Multi-Sprite Matte & Dashed Morphed Strokes — E-PROM-15
  _CatalogItem(
    key: 'svga_multi_matte',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA: Grouped Multi-Matte',
    features: 'H-SVGA-1 contiguous sprites sharing matteKey grouped under single matte',
  ),
  _CatalogItem(
    key: 'svga_matte_rect',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA: Matte Rect',
    features: 'H-SVGA-1 shared vector rect matteKey compositing',
  ),
  _CatalogItem(
    key: 'svga_walkthrough_dashed',
    format: _AssetFormat.svga,
    ext: 'svga',
    title: 'SVGA: Walkthrough (Dashed Morph)',
    features:
        'H-GPU-4 dashed strokes on morphed paths across VANIM & Flutter GPU',
  ),
  // Animated SVG Mask/Pattern/Text/CSS & SMIL Syncbase/DashArray — E-PROM-16, 17
  _CatalogItem(
    key: 'svg_mask_pattern_text_css',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG: Mask, Pattern, Text & CSS',
    features: 'Luma <mask>, <pattern>, <text>, CSS @keyframes, and multi-primitive <filter>',
    svgCycleSeconds: 2.0,
  ),
  _CatalogItem(
    key: 'svg_smil_events_and_calc',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG: SMIL Syncbase & DashArray',
    features: 'SMIL syncbase begin, calcMode="paced", accumulate="sum", fill="freeze", dashArray',
    svgCycleSeconds: 3.2,
    glslShader: ('shaders/svg_smil_events_and_calc.frag', 192.0, 3200),
  ),
  // CSS-animated SVGs (<style> + @keyframes, verified against Chrome Blink+Skia)
  _CatalogItem(
    key: 'svg_css_bars_loader',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG (CSS): Equalizer Bars Loader',
    features: 'Embedded <style> @keyframes, :nth-child negative delay, fill-box center bottom, ease-in-out',
    svgCycleSeconds: 1.2,
  ),
  _CatalogItem(
    key: 'svg_css_ring_spinner',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG (CSS): Material Ring Spinner',
    features: '<g> transform-origin rotation + CSS @keyframes stroke-dasharray & stroke-dashoffset',
    svgCycleSeconds: 2.0,
  ),
  _CatalogItem(
    key: 'svg_css_heartbeat_badge',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG (CSS): Heartbeat Ripple Icon',
    features: 'Multi-stop scale/fill heartbeat + staggered expanding & fading CSS ripple rings',
    svgCycleSeconds: 1.6,
  ),
  _CatalogItem(
    key: 'svg_css_stroke_dash',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG (CSS): Stroke Draw & Dash Morph',
    features: 'CSS @keyframes line-drawing stroke-dashoffset + animated dashed circle (3-o\'clock start)',
    svgCycleSeconds: 2.0,
  ),
  _CatalogItem(
    key: 'svg_css_rotate_origin',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG (CSS): Transform-Origin Pivots',
    features: 'CSS transform-origin (px, fill-box center, 0% 50%) and <g> group rotation',
    svgCycleSeconds: 2.0,
  ),
  _CatalogItem(
    key: 'svg_css_easing_timing',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG (CSS): Easing Curves',
    features: 'CSS default ease, linear, ease-in, ease-out, cubic-bezier, and per-keyframe timing',
    svgCycleSeconds: 2.0,
  ),
  _CatalogItem(
    key: 'svg_css_direction_alternate',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG (CSS): Direction & Alternate',
    features: 'CSS animation-direction: normal, reverse, alternate, and alternate-reverse',
    svgCycleSeconds: 2.0,
  ),
  // Qwen-SVG CSS-animated illustrations
  _CatalogItem(
    key: 'qwen_doraemon_tea',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG (CSS): Doraemon Tea (Qwen-SVG)',
    features: 'CSS @keyframes d: path() contour morphing, steps(1,end) expression swaps, transforms & subtitles',
    svgCycleSeconds: 4.4,
  ),
  _CatalogItem(
    key: 'qwen_butterfly',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG (CSS): Butterflies in Garden (Qwen-SVG)',
    features: 'Multi-layer CSS @keyframes flight paths, wing scaleX flapping, <use> defs & gradients',
    svgCycleSeconds: 5.0,
  ),
  _CatalogItem(
    key: 'qwen_spring_dawn',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'SVG (Qwen): Spring Dawn',
    features: 'Qwen-SVG cursive calligraphy scroll, gradients, custom seal & quadratic Bézier glyph paths',
    svgCycleSeconds: 2.0,
  ),
  // Qwen-SVG complex multi-layer illustrations
  _CatalogItem(
    key: 'qwen_lilac',
    format: _AssetFormat.svg,
    ext: 'svg',
    title: 'Qwen-SVG: Lilac & Tea Still Life',
    features: 'Nested <use> shared precompositions (clipToBounds: false), dense <pattern> fiber rows & linear gradients',
  ),
];

/// Source asset paths (`assets/<key>.<ext>`) exposed in the example app catalog.
@visibleForTesting
List<String> get exampleCatalogSourceAssets => _allTestInputs
    .map((_CatalogItem item) => item.sourceAsset)
    .toList(growable: false);

/// Compiled GLSL shader asset paths wired into the example app catalog.
@visibleForTesting
List<String> get exampleCatalogGlslShaders => _allTestInputs
    .map((_CatalogItem item) => item.glslShader?.$1)
    .whereType<String>()
    .toList(growable: false);

/// Catalog keys that also have a `package:dotdart` generated preview wired up.
@visibleForTesting
List<String> get exampleCatalogDotdartKeys => _allTestInputs
    .where((_CatalogItem item) => item.hasDotdart)
    .map((_CatalogItem item) => item.key)
    .toList(growable: false);

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  await initCanonicalRive();
  // Disable flutter_svga's 7-day disk cache for bundled assets so regenerated
  // .svga fixtures are always decoded fresh instead of serving stale bytes.
  SVGACache.shared.setEnabled(false);

  String? singleTarget = Platform.environment['VANIM_BENCH_SINGLE'];
  String? benchOut = Platform.environment['VANIM_BENCHMARK_OUT'];
  for (final String arg in args) {
    if (arg.startsWith('--bench-single=')) {
      singleTarget = arg.substring('--bench-single='.length);
    } else if (arg.startsWith('--benchmark-out=')) {
      benchOut = arg.substring('--benchmark-out='.length);
    }
  }

  const MethodChannel benchChannel = MethodChannel(
    'vector_animations_example/bench',
  );
  if ((singleTarget == null || singleTarget.isEmpty) && Platform.isAndroid) {
    try {
      singleTarget = await benchChannel.invokeMethod<String>('getBenchSingle');
    } catch (_) {
      // Running in unit/widget test or platform without channel.
    }
  }

  if (singleTarget != null && singleTarget.isNotEmpty) {
    try {
      final BenchmarkRow row = await DesktopBenchmarkSuite.runSingle(
        singleTarget,
      );
      final String payload = jsonEncode(row.toJson());
      // ignore: avoid_print
      print('<<<BENCH_ROW_START>>>');
      // ignore: avoid_print
      print(payload);
      // ignore: avoid_print
      print('<<<BENCH_ROW_END>>>');
      if (Platform.isAndroid) {
        try {
          await benchChannel.invokeMethod<void>('finish');
        } catch (_) {}
      }
      exit(0);
    } catch (e, st) {
      // ignore: avoid_print
      print('BENCHMARK_ERROR($singleTarget): $e\n$st');
      stderr.writeln('BENCHMARK_ERROR($singleTarget): $e\n$st');
      if (Platform.isAndroid) {
        try {
          await benchChannel.invokeMethod<void>('finish');
        } catch (_) {}
      }
      exit(1);
    }
  }

  if (benchOut != null && benchOut.isNotEmpty) {
    try {
      final List<BenchmarkRow> rows = await DesktopBenchmarkSuite.runAll(
        onProgress: (String s) => stdout.writeln('[BENCH] $s'),
      );
      final String jsonText = const JsonEncoder.withIndent('  ')
          .convert(rows.map((BenchmarkRow r) => r.toJson()).toList());
      stdout.writeln('<<<BENCH_JSON_START>>>');
      stdout.writeln(jsonText);
      stdout.writeln('<<<BENCH_JSON_END>>>');
      if (benchOut != '-') {
        try {
          File(benchOut)
            ..parent.createSync(recursive: true)
            ..writeAsStringSync(jsonText);
        } catch (e) {
          stderr.writeln('Warning: could not write file $benchOut: $e');
        }
      }
      exit(0);
    } catch (e, st) {
      stderr.writeln('BENCHMARK_ERROR: $e\n$st');
      exit(1);
    }
  }

  runApp(const VectorAnimationsExampleApp());
}

/// Breakpoint switching between compact mobile navigation (`NavigationBar`) and
/// wide desktop/tablet navigation (`NavigationRail`).
const double _kNavRailBreakpoint = 600.0;

/// Breakpoint switching between master-detail Showcase sidebar and compact
/// top-bar + bottom-sheet picker.
const double _kSidebarBreakpoint = 920.0;

/// Active preview renderer filter on the Showcase stage.
enum _ShowcaseViewMode {
  all('Grid'),
  vanim('VANIM'),
  canonical('Canon'),
  flutterGpu('GPU'),
  glsl('GLSL'),
  dotdart('dotdart');

  const _ShowcaseViewMode(this.shortLabel);
  final String shortLabel;
}

/// Interactive responsive showcase, multi-way visual comparator (VANIM vs.
/// Canonical vs. Flutter GPU `.vgpu` vs. GLSL FragmentShader vs. `dotdart`) for
/// all bundled test inputs, and cross-platform benchmark suite.
class VectorAnimationsExampleApp extends StatelessWidget {
  /// Creates the example app.
  const VectorAnimationsExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    DesktopBenchmarkSuite.markStageHostMounted();
    return MaterialApp(
      title:
          'Vector Animations — ${_allTestInputs.length} Test Inputs, Flutter GPU & Benchmarks',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: Colors.indigo,
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      builder: (BuildContext context, Widget? child) {
        return Stack(
          children: <Widget>[
            if (child != null) child,
            IgnorePointer(
              child: Opacity(
                opacity: 0.001,
                child: ValueListenableBuilder<Widget?>(
                  valueListenable: DesktopBenchmarkSuite.benchStageWidget,
                  builder: (BuildContext ctx, Widget? stage, Widget? _) {
                    return stage ?? const SizedBox.shrink();
                  },
                ),
              ),
            ),
          ],
        );
      },
      home: const _HomeShell(),
    );
  }
}

class _HomeShell extends StatefulWidget {
  const _HomeShell();

  @override
  State<_HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<_HomeShell> with TickerProviderStateMixin {
  int _tabIndex = 0;

  // Showcase state
  _CatalogItem _selectedItem = _allTestInputs.first;
  OptimizationGoal _selectedGoal = OptimizationGoal.balanced;
  _ShowcaseViewMode _viewMode = _ShowcaseViewMode.all;
  final Set<_ShowcaseViewMode> _gridImplementations = <_ShowcaseViewMode>{
    _ShowcaseViewMode.vanim,
    _ShowcaseViewMode.canonical,
    _ShowcaseViewMode.flutterGpu,
    _ShowcaseViewMode.glsl,
    _ShowcaseViewMode.dotdart,
  };
  double _smPanelWidth = 300.0;
  bool _enableStaticCache = true;
  int _stressGridCount = 1;
  bool _showOverridesPanel = false;
  String? _selectedDotLottieTheme;
  Uint8List? _themedVanimBytes;
  final Map<String, Uint8List> _themedVanimCache = <String, Uint8List>{};
  ProceduralOverrideSwatch? _overrideSwatch;
  final Map<String, ProceduralOverrideSwatch> _outOfBandSwatches =
      <String, ProceduralOverrideSwatch>{};
  final Map<String, AssetSizeStats> _sizeCache = <String, AssetSizeStats>{};
  double? _avgBuildMs;
  double? _avgRasterMs;
  late VectorAnimationController _controller;
  final ValueNotifier<_CanonicalVmBinding?> _canonicalVmNotifier =
      ValueNotifier<_CanonicalVmBinding?>(null);

  // Compare tab state
  _AssetFormat? _compareFilter; // null = show all inputs

  // Benchmark state
  bool _runningBench = false;
  String _benchStatus = 'Tap "Run Benchmark Suite" to compare runtimes.';
  List<BenchmarkRow> _benchRows = const <BenchmarkRow>[];

  @override
  void initState() {
    super.initState();
    _controller = VectorAnimationController(autoPlay: true);
    SchedulerBinding.instance.addTimingsCallback(_onFrameTimings);
    _loadAssetSizes(_selectedItem);
  }

  @override
  void dispose() {
    SchedulerBinding.instance.removeTimingsCallback(_onFrameTimings);
    _overrideSwatch?.image.dispose();
    for (final ProceduralOverrideSwatch s in _outOfBandSwatches.values) {
      s.image.dispose();
    }
    _outOfBandSwatches.clear();
    _canonicalVmNotifier.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onFrameTimings(List<FrameTiming> timings) {
    if (!mounted || timings.isEmpty || _viewMode == _ShowcaseViewMode.all) {
      return;
    }
    double buildSum = 0.0;
    double rasterSum = 0.0;
    for (final FrameTiming t in timings) {
      buildSum += t.buildDuration.inMicroseconds / 1000.0;
      rasterSum += t.rasterDuration.inMicroseconds / 1000.0;
    }
    final double b = buildSum / timings.length;
    final double r = rasterSum / timings.length;
    final double nextB = _avgBuildMs == null
        ? b
        : (_avgBuildMs! * 0.7 + b * 0.3);
    final double nextR = _avgRasterMs == null
        ? r
        : (_avgRasterMs! * 0.7 + r * 0.3);
    if ((_avgBuildMs == null || (nextB - _avgBuildMs!).abs() > 0.2) ||
        (_avgRasterMs == null || (nextR - _avgRasterMs!).abs() > 0.2)) {
      setState(() {
        _avgBuildMs = nextB;
        _avgRasterMs = nextR;
      });
    }
  }

  Future<void> _loadAssetSizes(_CatalogItem item) async {
    if (_sizeCache.containsKey(item.key)) return;
    final AssetSizeStats stats = await loadAssetSizeStats(
      sourceAsset: item.sourceAsset,
      noneAsset: item.vanimAsset(OptimizationGoal.none),
      sizeAsset: item.vanimAsset(OptimizationGoal.size),
      balancedAsset: item.vanimAsset(OptimizationGoal.balanced),
      speedAsset: item.vanimAsset(OptimizationGoal.speed),
      vgpuAsset: item.vgpuAsset,
      glslAsset: item.glslShader?.$1,
    );
    if (!mounted) return;
    setState(() => _sizeCache[item.key] = stats);
  }

  Future<ProceduralOverrideSwatch> _ensureOverrideSwatch() async {
    if (_overrideSwatch != null) return _overrideSwatch!;
    final ProceduralOverrideSwatch swatch =
        await createProceduralOverrideSwatch();
    if (mounted) {
      setState(() => _overrideSwatch = swatch);
    } else {
      swatch.image.dispose();
    }
    return swatch;
  }

  static const Map<String, (String assetPath, String nodeKey)>
  _kOutOfBandRiveTextures = <String, (String, String)>{
    'rive_mesh_ball_elements': (
      'assets/mesh_ball_basketball.png',
      'Bubble.png',
    ),
    'rive_out_of_band_image': ('assets/rive_clip_photo.png', '133-500x500.jpg'),
  };

  Future<ProceduralOverrideSwatch> _ensureOutOfBandSwatch(
    String itemKey,
    String assetPath,
  ) async {
    final ProceduralOverrideSwatch? cached = _outOfBandSwatches[itemKey];
    if (cached != null) return cached;
    final ByteData bd = await rootBundle.load(assetPath);
    final Uint8List pngBytes = bd.buffer.asUint8List(
      bd.offsetInBytes,
      bd.lengthInBytes,
    );
    final ui.Codec codec = await ui.instantiateImageCodec(pngBytes);
    final ui.FrameInfo fi = await codec.getNextFrame();
    final ui.Image img = fi.image;
    codec.dispose();
    final ByteData? rgbaBd = await img.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    final ProceduralOverrideSwatch swatch = ProceduralOverrideSwatch(
      image: img,
      rgba: rgbaBd!.buffer.asUint8List(),
      width: img.width,
      height: img.height,
    );
    if (mounted) {
      setState(() => _outOfBandSwatches[itemKey] = swatch);
    } else {
      swatch.image.dispose();
    }
    return swatch;
  }

  Future<void> _applyOutOfBandTextureIfSelected(_CatalogItem item) async {
    final (String assetPath, String nodeKey)? spec =
        _kOutOfBandRiveTextures[item.key];
    if (spec == null) return;
    final ProceduralOverrideSwatch swatch = await _ensureOutOfBandSwatch(
      item.key,
      spec.$1,
    );
    if (!mounted || _selectedItem.key != item.key) return;
    _controller.setImage(spec.$2, swatch.image);
  }

  Future<void> _toggleImageSwap(String key) async {
    if (_controller.imageOverrides.containsKey(key)) {
      _controller.setImage(key, null);
    } else {
      final ProceduralOverrideSwatch swatch = await _ensureOverrideSwatch();
      if (!mounted) return;
      _controller.setImage(key, swatch.image);
    }
  }

  void _selectItem(_CatalogItem item) {
    _controller.deactivateStateMachine();
    _controller.clearImageOverrides();
    _controller.clearHiddenOverrides();
    _canonicalVmNotifier.value = null;
    setState(() {
      _selectedItem = item;
      _showOverridesPanel = false;
      _selectedDotLottieTheme = null;
      _themedVanimBytes = null;
      if (_viewMode == _ShowcaseViewMode.glsl && item.glslShader == null) {
        _viewMode = _ShowcaseViewMode.all;
      }
      if (_viewMode == _ShowcaseViewMode.dotdart && !item.hasDotdart) {
        _viewMode = _ShowcaseViewMode.all;
      }
    });
    _loadAssetSizes(item);
    _applyOutOfBandTextureIfSelected(item);
  }

  Future<void> _selectDotLottieTheme(String? themeId) async {
    if (themeId == null) {
      setState(() {
        _selectedDotLottieTheme = null;
        _themedVanimBytes = null;
      });
      return;
    }
    final String cacheKey =
        '${_selectedItem.key}|$themeId|${_selectedGoal.name}';
    Uint8List? bytes = _themedVanimCache[cacheKey];
    if (bytes == null) {
      final ByteData bd = await rootBundle.load(_selectedItem.sourceAsset);
      final Uint8List raw = bd.buffer.asUint8List(
        bd.offsetInBytes,
        bd.lengthInBytes,
      );
      bytes = const VectorAnimationCompiler()
          .compileBytes(
            raw,
            format: InputAnimationFormat.dotLottie,
            dotLottieThemeId: themeId,
            goal: _selectedGoal,
          )
          .bytes;
      _themedVanimCache[cacheKey] = bytes;
    }
    if (!mounted) return;
    setState(() {
      _selectedDotLottieTheme = themeId;
      _themedVanimBytes = bytes;
    });
  }

  Future<void> _openInspectorSheet() async {
    await _loadAssetSizes(_selectedItem);
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (BuildContext ctx) => AssetInspectorSheet(
        title: _selectedItem.title,
        assetKey: _selectedItem.key,
        sourceAsset: _selectedItem.sourceAsset,
        sizeStats: _sizeCache[_selectedItem.key],
        activeGoal: _selectedGoal,
      ),
    );
  }

  void _stepSelection(int delta) {
    final int idx = _allTestInputs.indexWhere(
      (_CatalogItem c) => c.key == _selectedItem.key,
    );
    final int next =
        (idx + delta + _allTestInputs.length) % _allTestInputs.length;
    _selectItem(_allTestInputs[next]);
  }

  Future<void> _runBenchmarks() async {
    setState(() {
      _runningBench = true;
      _benchStatus = 'Starting benchmark suite...';
    });
    final List<BenchmarkRow> rows = await DesktopBenchmarkSuite.runAll(
      onProgress: (String s) {
        if (mounted) setState(() => _benchStatus = s);
      },
    );
    if (!mounted) return;
    setState(() {
      _benchRows = rows;
      _runningBench = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool useRail = constraints.maxWidth >= _kNavRailBreakpoint;
        final Widget body = switch (_tabIndex) {
          0 => _buildShowcase(),
          1 => _buildComparison(),
          _ => _buildBenchmarks(),
        };

        return Scaffold(
          appBar: AppBar(
            title: Text(
              useRail
                  ? 'vector_animations — ${_allTestInputs.length} Inputs, Flutter GPU & GLSL'
                  : 'vector_animations',
              overflow: TextOverflow.ellipsis,
            ),
          ),
          body: useRail
              ? Row(
                  children: <Widget>[
                    NavigationRail(
                      selectedIndex: _tabIndex,
                      onDestinationSelected: (int i) =>
                          setState(() => _tabIndex = i),
                      labelType: NavigationRailLabelType.all,
                      destinations: const <NavigationRailDestination>[
                        NavigationRailDestination(
                          icon: Icon(Icons.animation),
                          label: Text('Showcase'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.compare),
                          label: Text('Compare'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.speed),
                          label: Text('Benchmarks'),
                        ),
                      ],
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(child: body),
                  ],
                )
              : body,
          bottomNavigationBar: useRail
              ? null
              : NavigationBar(
                  selectedIndex: _tabIndex,
                  onDestinationSelected: (int i) =>
                      setState(() => _tabIndex = i),
                  destinations: const <NavigationDestination>[
                    NavigationDestination(
                      icon: Icon(Icons.animation),
                      label: 'Showcase',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.compare),
                      label: 'Compare',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.speed),
                      label: 'Benchmarks',
                    ),
                  ],
                ),
        );
      },
    );
  }

  final GlobalKey _vanimDriverKey = GlobalKey();

  Widget _buildVanimDriverWidget(_CatalogItem item, {required double size}) {
    final String vanimPath = item.vanimAsset(_selectedGoal);
    final Uint8List? themed = _themedVanimBytes;
    return themed != null
        ? VectorAnimation.memory(
            themed,
            key: _vanimDriverKey,
            cacheKey:
                '${vanimPath}_theme_${_selectedDotLottieTheme}_cache_$_enableStaticCache',
            controller: _controller,
            enableStaticSubtreeCaching: _enableStaticCache,
            width: size,
            height: size,
            fit: BoxFit.contain,
          )
        : VectorAnimation.asset(
            vanimPath,
            key: _vanimDriverKey,
            controller: _controller,
            enableStaticSubtreeCaching: _enableStaticCache,
            width: size,
            height: size,
            fit: BoxFit.contain,
          );
  }

  List<_ShowcaseViewMode> _availableGridImplementations(_CatalogItem item) {
    return <_ShowcaseViewMode>[
      _ShowcaseViewMode.vanim,
      _ShowcaseViewMode.canonical,
      _ShowcaseViewMode.flutterGpu,
      if (item.glslShader != null) _ShowcaseViewMode.glsl,
      if (item.hasDotdart) _ShowcaseViewMode.dotdart,
    ];
  }

  bool _isGridImplSelected(_CatalogItem item, _ShowcaseViewMode mode) {
    final List<_ShowcaseViewMode> avail = _availableGridImplementations(item);
    final bool anySelected = avail.any(
      (_ShowcaseViewMode m) => _gridImplementations.contains(m),
    );
    if (!anySelected) return true;
    return _gridImplementations.contains(mode);
  }

  void _toggleGridImplementation(_CatalogItem item, _ShowcaseViewMode mode) {
    final List<_ShowcaseViewMode> avail = _availableGridImplementations(item);
    setState(() {
      if (_gridImplementations.contains(mode)) {
        final int remaining = avail
            .where(
              (_ShowcaseViewMode m) =>
                  m != mode && _gridImplementations.contains(m),
            )
            .length;
        if (remaining > 0) {
          _gridImplementations.remove(mode);
        }
      } else {
        _gridImplementations.add(mode);
      }
    });
  }

  List<(String title, Widget preview)> _buildRendererPanels(
    _CatalogItem item, {
    required double previewSize,
  }) {
    final (String shaderAsset, double outPt, int durMs)? glsl = item.glslShader;
    final List<(String, Widget)> panels = <(String, Widget)>[];
    bool show(_ShowcaseViewMode mode) =>
        _viewMode == mode ||
        (_viewMode == _ShowcaseViewMode.all && _isGridImplSelected(item, mode));

    if (show(_ShowcaseViewMode.vanim)) {
      final String themeSuffix = _selectedDotLottieTheme != null
          ? ' • $_selectedDotLottieTheme'
          : '';
      panels.add((
        'VANIM (${_selectedGoal.name}$themeSuffix)',
        RepaintBoundary(
          key: const ValueKey<String>('panel_vanim'),
          child: _buildVanimDriverWidget(item, size: previewSize),
        ),
      ));
    }
    if (show(_ShowcaseViewMode.canonical)) {
      panels.add((
        'Canonical (${item.format.canonicalPackage})',
        RepaintBoundary(
          key: const ValueKey<String>('panel_canonical'),
          child: _buildCanonicalWidget(
            item,
            size: previewSize,
            syncController: _controller,
            canonicalVmNotifier: _canonicalVmNotifier,
          ),
        ),
      ));
    }
    if (show(_ShowcaseViewMode.flutterGpu)) {
      panels.add((
        'Flutter GPU (.vgpu)',
        RepaintBoundary(
          key: const ValueKey<String>('panel_vgpu'),
          child: _FlutterGpuPreview(
            key: ValueKey<String>('vgpu_${item.key}'),
            assetPath: item.vgpuAsset,
            size: previewSize,
            syncController: _controller,
            overrideSwatch: _outOfBandSwatches[item.key] ?? _overrideSwatch,
          ),
        ),
      ));
    }
    if (glsl != null && show(_ShowcaseViewMode.glsl)) {
      panels.add((
        'GLSL Shader (.frag)',
        VectorAnimationShader.asset(
          glsl.$1,
          key: ValueKey<String>('glsl_${glsl.$1}'),
          controller: _controller,
          outPoint: glsl.$2,
          duration: Duration(milliseconds: glsl.$3),
          width: previewSize,
          height: previewSize,
        ),
      ));
    }
    if (item.hasDotdart && show(_ShowcaseViewMode.dotdart)) {
      panels.add((
        'package:dotdart (CustomPainter)',
        _buildDotdartPreview(
          item,
          size: previewSize,
          syncController: _controller,
        ),
      ));
    }
    return panels;
  }

  Widget _buildShowcase() {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool showSidebar = constraints.maxWidth >= _kSidebarBreakpoint;
        if (showSidebar) {
          return Padding(
            padding: const EdgeInsets.all(16),
            child: ListenableBuilder(
              listenable: _controller,
              builder: (BuildContext context, _) {
                final bool showRightSmPanel = _controller.isStateMachineActive;
                final double maxSmWidth = math.max(
                  200.0,
                  (constraints.maxWidth - 32.0 - 310.0 - 360.0).clamp(
                    200.0,
                    620.0,
                  ),
                );
                final double effectiveSmWidth = _smPanelWidth.clamp(
                  180.0,
                  maxSmWidth,
                );
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    SizedBox(
                      width: 310,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Text(
                            'All ${_allTestInputs.length} Test Inputs',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 8),
                          _buildGoalSegmented(compact: true),
                          const SizedBox(height: 10),
                          Expanded(child: _buildCatalogList()),
                        ],
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: _buildShowcaseStage(
                        compact: false,
                        showSmControlsInline: false,
                      ),
                    ),
                    if (showRightSmPanel) ...<Widget>[
                      _buildSmPanelResizeHandle(maxWidth: maxSmWidth),
                      SizedBox(
                        key: const ValueKey<String>('sm_right_panel'),
                        width: effectiveSmWidth,
                        child: _buildDesktopSmSidebar(),
                      ),
                    ],
                  ],
                );
              },
            ),
          );
        }

        // Compact mobile / narrow desktop layout: selector bar + stage + controls
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _buildCompactItemPickerBar(),
              const SizedBox(height: 8),
              Expanded(
                child: _buildShowcaseStage(
                  compact: true,
                  showSmControlsInline: true,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSmPanelResizeHandle({required double maxWidth}) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        key: const ValueKey<String>('sm_panel_resize_handle'),
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: (DragUpdateDetails details) {
          setState(() {
            _smPanelWidth = (_smPanelWidth - details.delta.dx).clamp(
              180.0,
              maxWidth,
            );
          });
        },
        child: SizedBox(
          width: 16,
          child: Center(
            child: Container(
              width: 4,
              height: 48,
              decoration: BoxDecoration(
                color: cs.outlineVariant,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopSmSidebar() {
    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
            child: Row(
              children: <Widget>[
                const Icon(Icons.tune, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'State Machine Controls',
                    style: Theme.of(context).textTheme.titleSmall,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  VectorAnimationControls(
                    controller: _controller,
                    showPlaybackControls: false,
                    showSpeedSelector: false,
                    showStateMachineInputs: true,
                    verticalStateMachineLayout: true,
                  ),
                  ListenableBuilder(
                    listenable: _controller,
                    builder: (BuildContext context, _) {
                      final VectorAnimationData? data =
                          _controller.animation?.data;
                      if (data == null || !_controller.isStateMachineActive) {
                        return const SizedBox.shrink();
                      }
                      final List<String> joysticks = _extractJoystickNames(
                        data,
                      );
                      if (joysticks.isEmpty) return const SizedBox.shrink();
                      return Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            const Divider(height: 12),
                            for (final String jName in joysticks) ...<Widget>[
                              JoystickControlPad(
                                name: jName,
                                x:
                                    _controller.getNumberInput('${jName}_x') ??
                                    0.0,
                                y:
                                    _controller.getNumberInput('${jName}_y') ??
                                    0.0,
                                onChanged: (double x, double y) =>
                                    _controller.setJoystickInput(jName, x, y),
                              ),
                              const SizedBox(height: 10),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
                  ListenableBuilder(
                    listenable: Listenable.merge(<Listenable>[
                      _controller,
                      _canonicalVmNotifier,
                    ]),
                    builder: (BuildContext context, _) {
                      final _CanonicalVmBinding? vmBinding =
                          _canonicalVmNotifier.value;
                      if (vmBinding == null ||
                          vmBinding.props.isEmpty ||
                          !_controller.isStateMachineActive) {
                        return const SizedBox.shrink();
                      }
                      return Padding(
                        key: const ValueKey<String>('vm_controls_card'),
                        padding: const EdgeInsets.only(top: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            const Divider(height: 12),
                            _buildViewModelControls(vmBinding, vertical: true),
                          ],
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGoalSegmented({bool compact = false}) {
    return SegmentedButton<OptimizationGoal>(
      showSelectedIcon: !compact,
      segments: <ButtonSegment<OptimizationGoal>>[
        const ButtonSegment<OptimizationGoal>(
          value: OptimizationGoal.none,
          label: Text('None'),
        ),
        const ButtonSegment<OptimizationGoal>(
          value: OptimizationGoal.size,
          label: Text('Size'),
        ),
        ButtonSegment<OptimizationGoal>(
          value: OptimizationGoal.balanced,
          label: Text(compact ? 'Bal' : 'Balanced'),
        ),
        ButtonSegment<OptimizationGoal>(
          value: OptimizationGoal.speed,
          label: Text(compact ? 'Spd' : 'Speed'),
        ),
      ],
      selected: <OptimizationGoal>{_selectedGoal},
      onSelectionChanged: (Set<OptimizationGoal> s) =>
          setState(() => _selectedGoal = s.first),
    );
  }

  Widget _buildCatalogList({void Function(_CatalogItem)? onPick}) {
    return ListView(
      children: <Widget>[
        for (final _AssetFormat fmt in _AssetFormat.values) ...<Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 10, 4, 4),
            child: Text(
              fmt.label,
              style: Theme.of(context).textTheme.labelLarge
                  ?.copyWith(color: Theme.of(context).colorScheme.primary),
            ),
          ),
          for (final _CatalogItem item in _allTestInputs.where(
            (_CatalogItem c) => c.format == fmt,
          ))
            Card(
              margin: const EdgeInsets.symmetric(vertical: 3),
              color: _selectedItem.key == item.key
                  ? Theme.of(context).colorScheme.primaryContainer
                  : null,
              child: ListTile(
                dense: true,
                title: Text(item.title),
                subtitle: Text(
                  item.features,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const Tooltip(
                      message: 'Has compiled Flutter GPU .vgpu asset',
                      child: Icon(Icons.memory, size: 16),
                    ),
                    if (item.glslShader != null) ...<Widget>[
                      const SizedBox(width: 4),
                      const Tooltip(
                        message: 'Has compiled GLSL .frag shader',
                        child: Icon(Icons.auto_awesome, size: 16),
                      ),
                    ],
                  ],
                ),
                onTap: () {
                  _selectItem(item);
                  onPick?.call(item);
                },
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildCompactItemPickerBar() {
    final int idx =
        _allTestInputs.indexWhere(
          (_CatalogItem c) => c.key == _selectedItem.key,
        ) +
        1;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Row(
          children: <Widget>[
            IconButton(
              tooltip: 'Previous animation',
              icon: const Icon(Icons.chevron_left),
              visualDensity: VisualDensity.compact,
              onPressed: () => _stepSelection(-1),
            ),
            Expanded(
              child: InkWell(
                key: const ValueKey<String>('open_catalog_sheet'),
                borderRadius: BorderRadius.circular(8),
                onTap: _openCatalogBottomSheet,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 4,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              _selectedItem.title,
                              style: Theme.of(context).textTheme.titleSmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const Icon(Icons.expand_more, size: 18),
                        ],
                      ),
                      Text(
                        '$idx/${_allTestInputs.length} • ${_selectedItem.format.label}',
                        style: Theme.of(context).textTheme.bodySmall,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Next animation',
              icon: const Icon(Icons.chevron_right),
              visualDensity: VisualDensity.compact,
              onPressed: () => _stepSelection(1),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openCatalogBottomSheet() async {
    _AssetFormat? sheetFilter;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (BuildContext ctx) {
        return StatefulBuilder(
          builder: (BuildContext ctx, StateSetter setSheetState) {
            final List<_CatalogItem> items = sheetFilter == null
                ? _allTestInputs
                : _allTestInputs
                      .where((_CatalogItem c) => c.format == sheetFilter)
                      .toList();
            return DraggableScrollableSheet(
              initialChildSize: 0.75,
              minChildSize: 0.45,
              maxChildSize: 0.95,
              expand: false,
              builder: (BuildContext ctx, ScrollController scrollCtrl) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Text(
                        'All ${_allTestInputs.length} Test Inputs',
                        style: Theme.of(ctx).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: <Widget>[
                            FilterChip(
                              label: Text('All (${_allTestInputs.length})'),
                              selected: sheetFilter == null,
                              onSelected: (_) =>
                                  setSheetState(() => sheetFilter = null),
                            ),
                            for (final _AssetFormat fmt
                                in _AssetFormat.values) ...<Widget>[
                              const SizedBox(width: 6),
                              FilterChip(
                                label: Text(fmt.label),
                                selected: sheetFilter == fmt,
                                onSelected: (_) =>
                                    setSheetState(() => sheetFilter = fmt),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      Expanded(
                        child: ListView.builder(
                          controller: scrollCtrl,
                          itemCount: items.length,
                          itemBuilder: (BuildContext ctx, int i) {
                            final _CatalogItem item = items[i];
                            return Card(
                              margin: const EdgeInsets.symmetric(vertical: 3),
                              color: _selectedItem.key == item.key
                                  ? Theme.of(ctx).colorScheme.primaryContainer
                                  : null,
                              child: ListTile(
                                dense: true,
                                title: Text(item.title),
                                subtitle: Text(
                                  item.features,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    const Icon(Icons.memory, size: 16),
                                    if (item.glslShader != null) ...<Widget>[
                                      const SizedBox(width: 4),
                                      const Icon(Icons.auto_awesome, size: 16),
                                    ],
                                  ],
                                ),
                                onTap: () {
                                  _selectItem(item);
                                  Navigator.of(ctx).pop();
                                },
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  List<(String key, int imageId)> _extractImageOverrideEntries(
    VectorAnimationData data,
  ) {
    if (data.images.isEmpty) return const <(String, int)>[];
    final Set<String> seen = <String>{};
    final List<(String, int)> out = <(String, int)>[];
    for (final CompositionData comp in data.compositions) {
      for (final NodeData node in comp.nodes) {
        if (node.kind != NodeKind.image) continue;
        final String? name = data.stringAt(node.nameId);
        if (name == null || name.isEmpty) continue;
        if (seen.add(name)) {
          out.add((name, node.imageId));
        }
      }
    }
    return out;
  }

  List<String> _extractJoystickNames(VectorAnimationData data) {
    final StateMachineData? sm = _controller.evaluator?.stateMachine?.machine;
    if (sm == null || !_controller.isStateMachineActive) {
      return const <String>[];
    }
    final Set<String> xBases = <String>{};
    final Set<String> yBases = <String>{};
    for (final StateMachineInputData inp in sm.inputs) {
      if (inp.kind != StateMachineInputKind.number) continue;
      final String? n = data.stringAt(inp.nameId);
      if (n == null) continue;
      if (n.endsWith('_x')) {
        xBases.add(n.substring(0, n.length - 2));
      } else if (n.endsWith('_y')) {
        yBases.add(n.substring(0, n.length - 2));
      }
    }
    return xBases.intersection(yBases).toList()..sort();
  }

  Widget _buildInteractiveToolbar({required bool compact}) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (BuildContext context, _) {
        final VectorAnimationData? data = _controller.animation?.data;
        if (data == null) return const SizedBox.shrink();

        final List<String> compNames = _controller.compositionNames;
        final List<String> smNames = _controller.stateMachineNames;
        final int activeComp = _controller.activeCompositionIndex;
        final List<(int idx, String name)> clips = <(int, String)>[];
        for (int i = 0; i < data.animations.length; i++) {
          final AnimationClipData clip = data.animations[i];
          if (compNames.length > 1 && clip.compositionIndex != activeComp) {
            continue;
          }
          clips.add((i, data.stringAt(clip.nameId) ?? 'Clip $i'));
        }
        if (clips.isEmpty && data.animations.isNotEmpty) {
          for (int i = 0; i < data.animations.length; i++) {
            clips.add((
              i,
              data.stringAt(data.animations[i].nameId) ?? 'Clip $i',
            ));
          }
        }
        final List<(String, int)> imageEntries = _extractImageOverrideEntries(
          data,
        );

        final List<String> dotThemes = _selectedItem.dotLottieThemes;
        final bool hasAnyControl =
            compNames.length > 1 ||
            smNames.isNotEmpty ||
            clips.length > 1 ||
            imageEntries.isNotEmpty ||
            dotThemes.isNotEmpty;
        if (!hasAnyControl) return const SizedBox.shrink();

        final int activeOverrideCount =
            _controller.hiddenNodeNames.length +
            _controller.imageOverrides.length;
        final int activeClipVal =
            clips.any(
              ((int, String) e) => e.$1 == _controller.activeAnimationIndex,
            )
            ? _controller.activeAnimationIndex
            : clips.first.$1;

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: <Widget>[
                  if (compNames.length > 1) ...<Widget>[
                    const Text('Artboard: '),
                    DropdownButtonHideUnderline(
                      child: DropdownButton<int>(
                        key: const ValueKey<String>('artboard_dropdown'),
                        isDense: true,
                        value: activeComp.clamp(0, compNames.length - 1),
                        items: <DropdownMenuItem<int>>[
                          for (int i = 0; i < compNames.length; i++)
                            if (!compNames[i].startsWith('__fit_'))
                              DropdownMenuItem<int>(
                                value: i,
                                child: Text(compNames[i]),
                              ),
                        ],
                        onChanged: (int? idx) {
                          if (idx != null) {
                            _controller.selectComposition(idx);
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  if (smNames.isNotEmpty) ...<Widget>[
                    ChoiceChip(
                      key: const ValueKey<String>('mode_timeline_chip'),
                      label: const Text('Timeline'),
                      visualDensity: VisualDensity.compact,
                      selected: !_controller.isStateMachineActive,
                      onSelected: (_) {
                        if (_controller.isStateMachineActive) {
                          _controller.deactivateStateMachine();
                        }
                      },
                    ),
                    const SizedBox(width: 4),
                    ChoiceChip(
                      key: const ValueKey<String>('mode_sm_chip'),
                      label: Text(compact ? 'SM' : 'State Machine'),
                      visualDensity: VisualDensity.compact,
                      selected: _controller.isStateMachineActive,
                      onSelected: (_) {
                        if (!_controller.isStateMachineActive) {
                          // Prefer an authored state machine belonging to active composition
                          int smIdx = 0;
                          for (int i = 0; i < data.stateMachines.length; i++) {
                            if (!smNames[i].startsWith('__nested_simple_') &&
                                data.stateMachines[i].compositionIndex ==
                                    activeComp) {
                              smIdx = i;
                              break;
                            }
                          }
                          _controller.activateStateMachineByIndex(smIdx);
                        }
                      },
                    ),
                    if (_controller.isStateMachineActive &&
                        smNames
                                .where(
                                  (String n) =>
                                      !n.startsWith('__nested_simple_'),
                                )
                                .length >
                            1) ...<Widget>[
                      const SizedBox(width: 6),
                      DropdownButtonHideUnderline(
                        child: DropdownButton<int>(
                          key: const ValueKey<String>('sm_dropdown'),
                          isDense: true,
                          value: () {
                            final int cur = _controller.activeStateMachineIndex;
                            if (cur >= 0 &&
                                cur < smNames.length &&
                                !smNames[cur].startsWith('__nested_simple_')) {
                              return cur;
                            }
                            final int firstAuthored = smNames.indexWhere(
                              (String n) => !n.startsWith('__nested_simple_'),
                            );
                            return firstAuthored >= 0 ? firstAuthored : 0;
                          }(),
                          items: <DropdownMenuItem<int>>[
                            for (int i = 0; i < smNames.length; i++)
                              if (!smNames[i].startsWith('__nested_simple_'))
                                DropdownMenuItem<int>(
                                  value: i,
                                  child: Text(() {
                                    final int smComp =
                                        data.stateMachines[i].compositionIndex;
                                    if (compNames.length > 1 &&
                                        smComp >= 0 &&
                                        smComp < compNames.length) {
                                      return '${compNames[smComp]}: ${smNames[i]}';
                                    }
                                    return smNames[i];
                                  }()),
                                ),
                          ],
                          onChanged: (int? idx) {
                            if (idx != null) {
                              _controller.activateStateMachineByIndex(idx);
                            }
                          },
                        ),
                      ),
                    ],
                    const SizedBox(width: 10),
                  ],
                  if (!_controller.isStateMachineActive &&
                      clips.length > 1) ...<Widget>[
                    const Text('Clip: '),
                    DropdownButtonHideUnderline(
                      child: DropdownButton<int>(
                        key: const ValueKey<String>('clip_dropdown'),
                        isDense: true,
                        value: activeClipVal,
                        items: <DropdownMenuItem<int>>[
                          for (final (int idx, String name) in clips)
                            DropdownMenuItem<int>(
                              value: idx,
                              child: Text(name),
                            ),
                        ],
                        onChanged: (int? idx) {
                          if (idx != null) {
                            _controller.selectAnimation(idx);
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  if (imageEntries.isNotEmpty) ...<Widget>[
                    FilterChip(
                      key: const ValueKey<String>('overrides_toggle_chip'),
                      avatar: const Icon(Icons.layers_clear, size: 16),
                      label: Text(
                        activeOverrideCount > 0
                            ? 'Overrides ($activeOverrideCount)'
                            : 'Overrides (${imageEntries.length})',
                      ),
                      visualDensity: VisualDensity.compact,
                      selected: _showOverridesPanel,
                      onSelected: (bool v) =>
                          setState(() => _showOverridesPanel = v),
                    ),
                    const SizedBox(width: 10),
                  ],
                  if (dotThemes.isNotEmpty) ...<Widget>[
                    const Text('Theme: '),
                    DropdownButtonHideUnderline(
                      child: DropdownButton<String?>(
                        key: const ValueKey<String>('dotlottie_theme_dropdown'),
                        isDense: true,
                        value: _selectedDotLottieTheme,
                        items: <DropdownMenuItem<String?>>[
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('Default'),
                          ),
                          for (final String th in dotThemes)
                            DropdownMenuItem<String?>(
                              value: th,
                              child: Text(th),
                            ),
                        ],
                        onChanged: (String? th) => _selectDotLottieTheme(th),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (_showOverridesPanel && imageEntries.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: _buildOverridesBar(imageEntries),
              ),
          ],
        );
      },
    );
  }

  Widget _buildOverridesBar(List<(String key, int imageId)> entries) {
    final List<(String, int)> capped = entries.length > 24
        ? entries.sublist(0, 24)
        : entries;
    final bool hasActive =
        _controller.hiddenNodeNames.isNotEmpty ||
        _controller.imageOverrides.isNotEmpty;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: <Widget>[
              if (hasActive) ...<Widget>[
                ActionChip(
                  key: const ValueKey<String>('reset_overrides_btn'),
                  avatar: const Icon(Icons.restore, size: 16),
                  label: const Text('Reset'),
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    _controller.clearImageOverrides();
                    _controller.clearHiddenOverrides();
                  },
                ),
                const SizedBox(width: 8),
              ],
              for (final (String key, int _) in capped) ...<Widget>[
                Container(
                  margin: const EdgeInsets.only(right: 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 110),
                        child: Text(
                          key,
                          style: Theme.of(context).textTheme.bodySmall,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        key: ValueKey<String>('hide_$key'),
                        tooltip: _controller.hiddenNodeNames.contains(key)
                            ? 'Show $key'
                            : 'Hide $key',
                        iconSize: 16,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.all(2),
                        constraints: const BoxConstraints(
                          minWidth: 26,
                          minHeight: 26,
                        ),
                        icon: Icon(
                          _controller.hiddenNodeNames.contains(key)
                              ? Icons.visibility_off
                              : Icons.visibility,
                          color: _controller.hiddenNodeNames.contains(key)
                              ? Theme.of(context).colorScheme.error
                              : null,
                        ),
                        onPressed: () => _controller.setHidden(
                          key,
                          !_controller.hiddenNodeNames.contains(key),
                        ),
                      ),
                      IconButton(
                        key: ValueKey<String>('swap_$key'),
                        tooltip: _controller.imageOverrides.containsKey(key)
                            ? 'Restore image for $key'
                            : 'Swap image for $key',
                        iconSize: 16,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.all(2),
                        constraints: const BoxConstraints(
                          minWidth: 26,
                          minHeight: 26,
                        ),
                        icon: Icon(
                          Icons.swap_horiz,
                          color: _controller.imageOverrides.containsKey(key)
                              ? Theme.of(context).colorScheme.primary
                              : null,
                        ),
                        onPressed: () => _toggleImageSwap(key),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStressGridStage(_CatalogItem item, {required double cellSide}) {
    final int count = _stressGridCount;
    final int cols = count >= 16 ? 4 : 2;
    final String vanimPath = item.vanimAsset(_selectedGoal);
    final (String shaderAsset, double outPt, int durMs)? glsl = item.glslShader;

    Widget buildCell(int idx) {
      return switch (_viewMode) {
        _ShowcaseViewMode.vanim =>
          idx == 0
              ? _buildVanimDriverWidget(item, size: cellSide)
              : VectorAnimation.asset(
                  vanimPath,
                  key: ValueKey<String>(
                    'stress_vanim_${idx}_${item.key}_${_selectedGoal.name}_$_enableStaticCache',
                  ),
                  autoPlay: _controller.isPlaying,
                  enableStaticSubtreeCaching: _enableStaticCache,
                  width: cellSide,
                  height: cellSide,
                  fit: BoxFit.contain,
                ),
        _ShowcaseViewMode.canonical => _buildCanonicalWidget(
          item,
          size: cellSide,
          syncController: _controller,
        ),
        _ShowcaseViewMode.flutterGpu => _FlutterGpuPreview(
          key: ValueKey<String>('stress_vgpu_${idx}_${item.key}'),
          assetPath: item.vgpuAsset,
          size: cellSide,
          syncController: _controller,
          overrideSwatch: _outOfBandSwatches[item.key] ?? _overrideSwatch,
        ),
        _ShowcaseViewMode.glsl =>
          glsl != null
              ? VectorAnimationShader.asset(
                  glsl.$1,
                  key: ValueKey<String>('stress_glsl_${idx}_${glsl.$1}'),
                  controller: _controller,
                  outPoint: glsl.$2,
                  duration: Duration(milliseconds: glsl.$3),
                  width: cellSide,
                  height: cellSide,
                )
              : const SizedBox.shrink(),
        _ShowcaseViewMode.dotdart => _buildDotdartPreview(
          item,
          size: cellSide,
          syncController: _controller,
        ),
        _ShowcaseViewMode.all => const SizedBox.shrink(),
      };
    }

    final String timingText = _avgBuildMs != null && _avgRasterMs != null
        ? ' • B ${_avgBuildMs!.toStringAsFixed(1)}ms / R ${_avgRasterMs!.toStringAsFixed(1)}ms'
        : '';

    return _compareCard(
      '${_viewMode.shortLabel} (${count}x Stress Grid$timingText)',
      SizedBox(
        width: cellSide * cols + (cols - 1) * 6,
        height: cellSide * cols + (cols - 1) * 6,
        child: GridView.builder(
          physics: const NeverScrollableScrollPhysics(),
          itemCount: count,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            mainAxisSpacing: 6,
            crossAxisSpacing: 6,
          ),
          itemBuilder: (BuildContext context, int i) =>
              FittedBox(fit: BoxFit.contain, child: buildCell(i)),
        ),
      ),
    );
  }

  Widget _buildShowcaseStage({
    required bool compact,
    required bool showSmControlsInline,
  }) {
    final bool hasGlsl = _selectedItem.glslShader != null;
    final bool hasDotdart = _selectedItem.hasDotdart;
    final List<_ShowcaseViewMode> availableModes = <_ShowcaseViewMode>[
      _ShowcaseViewMode.all,
      _ShowcaseViewMode.vanim,
      _ShowcaseViewMode.canonical,
      _ShowcaseViewMode.flutterGpu,
      if (hasGlsl) _ShowcaseViewMode.glsl,
      if (hasDotdart) _ShowcaseViewMode.dotdart,
    ];
    final List<_ShowcaseViewMode> availableGridModes =
        _availableGridImplementations(_selectedItem);
    final bool singleMode = _viewMode != _ShowcaseViewMode.all;
    final bool isVanimVisible =
        _viewMode == _ShowcaseViewMode.vanim ||
        (_viewMode == _ShowcaseViewMode.all &&
            _isGridImplSelected(_selectedItem, _ShowcaseViewMode.vanim));
    final AssetSizeStats? sizeStats = _sizeCache[_selectedItem.key];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // Mode chips, stress grid, static cache, inspector (+ VANIM goal on compact)
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: <Widget>[
              for (final _ShowcaseViewMode mode in availableModes) ...<Widget>[
                ChoiceChip(
                  label: Text(mode.shortLabel),
                  visualDensity: VisualDensity.compact,
                  selected: _viewMode == mode,
                  onSelected: (_) => setState(() {
                    _viewMode = mode;
                    if (mode == _ShowcaseViewMode.all) {
                      _stressGridCount = 1;
                    }
                  }),
                ),
                const SizedBox(width: 6),
              ],
              if (singleMode) ...<Widget>[
                for (final int mult in const <int>[1, 4, 16]) ...<Widget>[
                  ChoiceChip(
                    key: ValueKey<String>('stress_${mult}x_chip'),
                    label: Text('${mult}x'),
                    visualDensity: VisualDensity.compact,
                    selected: _stressGridCount == mult,
                    onSelected: (_) => setState(() => _stressGridCount = mult),
                  ),
                  const SizedBox(width: 4),
                ],
              ],
              FilterChip(
                key: const ValueKey<String>('static_cache_chip'),
                label: Text(compact ? 'Cache' : 'Static Cache'),
                visualDensity: VisualDensity.compact,
                selected: _enableStaticCache,
                onSelected: (bool v) => setState(() => _enableStaticCache = v),
              ),
              const SizedBox(width: 6),
              ActionChip(
                key: const ValueKey<String>('inspect_asset_chip'),
                avatar: const Icon(Icons.analytics_outlined, size: 16),
                label: const Text('Inspect'),
                visualDensity: VisualDensity.compact,
                onPressed: _openInspectorSheet,
              ),
              if (compact) ...<Widget>[
                const SizedBox(width: 6),
                _buildGoalSegmented(compact: true),
              ],
            ],
          ),
        ),
        if (!singleMode) ...<Widget>[
          const SizedBox(height: 4),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: <Widget>[
                Text('Grid:', style: Theme.of(context).textTheme.labelMedium),
                const SizedBox(width: 6),
                for (final _ShowcaseViewMode mode
                    in availableGridModes) ...<Widget>[
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => _toggleGridImplementation(_selectedItem, mode),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Checkbox(
                            key: ValueKey<String>('grid_impl_${mode.name}'),
                            value: _isGridImplSelected(_selectedItem, mode),
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            onChanged: (_) =>
                                _toggleGridImplementation(_selectedItem, mode),
                          ),
                          const SizedBox(width: 2),
                          Text(
                            mode.shortLabel,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 6),
        _buildInteractiveToolbar(compact: compact),
        if (!compact && sizeStats != null) ...<Widget>[
          const SizedBox(height: 4),
          AssetSizeSummaryBar(stats: sizeStats, activeGoal: _selectedGoal),
        ],
        const SizedBox(height: 6),
        // Keep the single VANIM controller driver mounted offstage whenever
        // VANIM is hidden (single-renderer mode or unchecked in Grid) so
        // playback ticking, Artboard/Clip/State Machine metadata, and
        // interactive controls stay live and synchronized!
        if (!isVanimVisible)
          Offstage(
            offstage: true,
            child: _buildVanimDriverWidget(_selectedItem, size: 1),
          ),
        Expanded(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints stageConstraints) {
              if (singleMode && _stressGridCount > 1) {
                final int cols = _stressGridCount >= 16 ? 4 : 2;
                final double minDim = math.min(
                  stageConstraints.maxWidth,
                  stageConstraints.maxHeight - 36.0,
                );
                final double cellSide = ((minDim - (cols + 1) * 6.0) / cols)
                    .clamp(40.0, 220.0);
                return _buildStressGridStage(_selectedItem, cellSide: cellSide);
              }

              final int visibleCount = singleMode
                  ? 1
                  : availableGridModes
                        .where(
                          (_ShowcaseViewMode m) =>
                              _isGridImplSelected(_selectedItem, m),
                        )
                        .length
                        .clamp(1, availableGridModes.length);
              final int cols = visibleCount == 1 ? 1 : 2;
              final int rows = (visibleCount + cols - 1) ~/ cols;
              const double gap = 10.0;
              final double cellW =
                  (stageConstraints.maxWidth - gap * (cols - 1)) / cols;
              final double maxCellH = rows == 1
                  ? math.max(120.0, stageConstraints.maxHeight)
                  : 500.0;
              final double cellH =
                  ((stageConstraints.maxHeight - gap * (rows - 1)) / rows)
                      .clamp(120.0, maxCellH);

              final double panelSide = visibleCount == 1
                  ? math
                            .min(
                              stageConstraints.maxWidth,
                              stageConstraints.maxHeight,
                            )
                            .clamp(120.0, 480.0) -
                        44.0
                  : math.min(cellW - 24.0, cellH - 44.0).clamp(96.0, 460.0);

              final List<(String, Widget)> panels = _buildRendererPanels(
                _selectedItem,
                previewSize: panelSide,
              );

              if (panels.length == 1) {
                final String timingSuffix =
                    _avgBuildMs != null && _avgRasterMs != null
                    ? ' • B ${_avgBuildMs!.toStringAsFixed(1)}ms / R ${_avgRasterMs!.toStringAsFixed(1)}ms'
                    : '';
                return _compareCard(
                  '${panels.first.$1}$timingSuffix',
                  panels.first.$2,
                );
              }

              final double aspectRatio = (cellW / cellH).clamp(0.4, 2.5);

              return GridView.builder(
                itemCount: panels.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  mainAxisSpacing: gap,
                  crossAxisSpacing: gap,
                  childAspectRatio: aspectRatio,
                ),
                itemBuilder: (BuildContext context, int idx) =>
                    _compareCard(panels[idx].$1, panels[idx].$2),
              );
            },
          ),
        ),
        if (showSmControlsInline)
          ListenableBuilder(
            listenable: _controller,
            builder: (BuildContext context, _) {
              final VectorAnimationData? data = _controller.animation?.data;
              if (data == null || !_controller.isStateMachineActive) {
                return const SizedBox.shrink();
              }
              final List<String> joysticks = _extractJoystickNames(data);
              if (joysticks.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: <Widget>[
                          for (final String jName in joysticks) ...<Widget>[
                            JoystickControlPad(
                              name: jName,
                              x:
                                  _controller.getNumberInput('${jName}_x') ??
                                  0.0,
                              y:
                                  _controller.getNumberInput('${jName}_y') ??
                                  0.0,
                              onChanged: (double x, double y) =>
                                  _controller.setJoystickInput(jName, x, y),
                            ),
                            const SizedBox(width: 12),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        const SizedBox(height: 6),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: EdgeInsets.all(compact ? 6 : 12),
            child: VectorAnimationControls(
              controller: _controller,
              showSpeedSelector: !compact,
              showStateMachineInputs: showSmControlsInline,
            ),
          ),
        ),
        if (showSmControlsInline)
          ListenableBuilder(
            listenable: Listenable.merge(<Listenable>[
              _controller,
              _canonicalVmNotifier,
            ]),
            builder: (BuildContext context, _) {
              final _CanonicalVmBinding? vmBinding = _canonicalVmNotifier.value;
              if (vmBinding == null ||
                  vmBinding.props.isEmpty ||
                  !_controller.isStateMachineActive) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Card(
                  key: const ValueKey<String>('vm_controls_card'),
                  margin: EdgeInsets.zero,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: compact ? 84 : 112),
                    child: SingleChildScrollView(
                      padding: EdgeInsets.all(compact ? 6 : 8),
                      child: _buildViewModelControls(vmBinding),
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _buildViewModelControls(
    _CanonicalVmBinding binding, {
    bool vertical = false,
  }) {
    if (vertical) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text('ViewModel', style: Theme.of(context).textTheme.labelMedium),
          const SizedBox(height: 6),
          for (final CanonicalViewModelProp prop in binding.props) ...<Widget>[
            _buildSingleVmPropControl(binding, prop, vertical: true),
            const SizedBox(height: 6),
          ],
        ],
      );
    }
    return Wrap(
      spacing: 10,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        Text('ViewModel:', style: Theme.of(context).textTheme.labelMedium),
        for (final CanonicalViewModelProp prop in binding.props)
          _buildSingleVmPropControl(binding, prop),
      ],
    );
  }

  Widget _buildSingleVmPropControl(
    _CanonicalVmBinding binding,
    CanonicalViewModelProp prop, {
    bool vertical = false,
  }) {
    switch (prop.type) {
      case rive.DataType.trigger:
        final ActionChip chip = ActionChip(
          key: ValueKey<String>('vm_trigger_${prop.path}'),
          avatar: const Icon(Icons.bolt, size: 15),
          visualDensity: VisualDensity.compact,
          label: Text(prop.path, overflow: TextOverflow.ellipsis),
          onPressed: () {
            prop.instance.trigger(prop.name)?.trigger();
            _controller.viewModelRuntime?.fireTriggerByName(
              _controller.activeCompositionIndex,
              prop.path,
            );
            _controller.notifyViewModelChanged();
            binding.onMutated();
          },
        );
        return vertical
            ? Align(alignment: Alignment.centerLeft, child: chip)
            : chip;
      case rive.DataType.boolean:
        final rive.ViewModelInstanceBoolean? bProp = prop.instance.boolean(
          prop.name,
        );
        final bool cur = bProp?.value ?? false;
        void toggle(bool next) {
          if (bProp != null) bProp.value = next;
          _controller.viewModelRuntime?.setPropertyByName(
            _controller.activeCompositionIndex,
            prop.path,
            next,
          );
          _controller.notifyViewModelChanged();
          binding.onMutated();
        }
        return InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => toggle(!cur),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Row(
              mainAxisSize: vertical ? MainAxisSize.max : MainAxisSize.min,
              children: <Widget>[
                Checkbox(
                  key: ValueKey<String>('vm_bool_${prop.path}'),
                  value: cur,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onChanged: (bool? next) {
                    if (next != null) toggle(next);
                  },
                ),
                const SizedBox(width: 4),
                if (vertical)
                  Expanded(
                    child: Text(
                      prop.path,
                      style: Theme.of(context).textTheme.bodySmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  )
                else
                  Text(prop.path, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        );
      case rive.DataType.enumType:
        final rive.ViewModelInstanceEnum? eProp = prop.instance.enumerator(
          prop.name,
        );
        final String cur = eProp?.value ?? '';
        if (prop.enumValues.isEmpty) return const SizedBox.shrink();
        final List<Widget> chips = <Widget>[
          for (final String opt in prop.enumValues)
            ChoiceChip(
              key: ValueKey<String>('vm_enum_${prop.path}_$opt'),
              visualDensity: VisualDensity.compact,
              label: Text(opt),
              selected: cur == opt,
              onSelected: (_) {
                if (eProp != null) eProp.value = opt;
                _controller.viewModelRuntime?.setPropertyByName(
                  _controller.activeCompositionIndex,
                  prop.path,
                  opt,
                );
                _controller.notifyViewModelChanged();
                binding.onMutated();
              },
            ),
        ];
        if (vertical) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                prop.path,
                style: Theme.of(context).textTheme.bodySmall,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Wrap(spacing: 4, runSpacing: 4, children: chips),
            ],
          );
        }
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '${prop.path}: ',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            for (final Widget ch in chips) ...<Widget>[
              ch,
              const SizedBox(width: 4),
            ],
          ],
        );
      case rive.DataType.number:
        final rive.ViewModelInstanceNumber? nProp = prop.instance.number(
          prop.name,
        );
        final double cur = nProp?.value ?? 0.0;
        final double maxV = cur > 100.0
            ? (cur * 2.0).ceilToDouble()
            : (prop.name.toLowerCase().contains('lives') ? 10.0 : 100.0);
        final double minV = cur < 0.0 ? cur * 2.0 : 0.0;
        final Slider slider = Slider(
          key: ValueKey<String>('vm_number_${prop.path}'),
          value: cur.clamp(minV, maxV),
          min: minV,
          max: maxV,
          onChanged: (double v) {
            if (nProp != null) nProp.value = v;
            _controller.viewModelRuntime?.setPropertyByName(
              _controller.activeCompositionIndex,
              prop.path,
              v,
            );
            _controller.notifyViewModelChanged();
            binding.onMutated();
          },
        );
        if (vertical) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '${prop.path}: ${cur.toStringAsFixed(cur == cur.roundToDouble() ? 0 : 1)}',
                style: Theme.of(context).textTheme.bodySmall,
                overflow: TextOverflow.ellipsis,
              ),
              slider,
            ],
          );
        }
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '${prop.path}: ${cur.toStringAsFixed(cur == cur.roundToDouble() ? 0 : 1)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            SizedBox(width: 100, child: slider),
          ],
        );
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _buildComparison() {
    final List<_CatalogItem> visible = _compareFilter == null
        ? _allTestInputs
        : _allTestInputs
              .where((_CatalogItem c) => c.format == _compareFilter)
              .toList();

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool compact = constraints.maxWidth < _kNavRailBreakpoint;
        return Padding(
          padding: EdgeInsets.all(compact ? 12 : 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: <Widget>[
                    FilterChip(
                      label: Text('All (${_allTestInputs.length})'),
                      selected: _compareFilter == null,
                      onSelected: (_) => setState(() => _compareFilter = null),
                    ),
                    const SizedBox(width: 8),
                    for (final _AssetFormat fmt
                        in _AssetFormat.values) ...<Widget>[
                      FilterChip(
                        label: Text(
                          '${fmt.label} (${_allTestInputs.where((_CatalogItem c) => c.format == fmt).length})',
                        ),
                        selected: _compareFilter == fmt,
                        onSelected: (_) => setState(() => _compareFilter = fmt),
                      ),
                      const SizedBox(width: 8),
                    ],
                    _buildGoalSegmented(compact: compact),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: ListView.separated(
                  itemCount: visible.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 12),
                  itemBuilder: (BuildContext context, int index) {
                    final _CatalogItem item = visible[index];
                    return _CompareRowCard(
                      key: ValueKey<String>('cmp_row_${item.key}'),
                      item: item,
                      goal: _selectedGoal,
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _compareCard(String title, Widget child) {
    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
            child: Text(
              title,
              style: Theme.of(context).textTheme.labelLarge,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: FittedBox(fit: BoxFit.contain, child: child),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBenchmarks() {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool compact = constraints.maxWidth < 700;
        return Padding(
          padding: EdgeInsets.all(compact ? 12 : 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  FilledButton.icon(
                    onPressed: _runningBench ? null : _runBenchmarks,
                    icon: const Icon(Icons.play_arrow),
                    label: Text(
                      compact
                          ? 'Run Benchmarks'
                          : 'Run Benchmark Suite (${DesktopBenchmarkSuite.allIds.length} Targets)',
                    ),
                  ),
                  Text(_benchStatus),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(
                child: _benchRows.isEmpty
                    ? Center(
                        child: Text(
                          'Includes Canonical, VANIM, GLSL 460 & Flutter GPU (.vgpu).',
                          style: Theme.of(context).textTheme.bodyMedium,
                          textAlign: TextAlign.center,
                        ),
                      )
                    : compact
                    ? _buildCompactBenchmarkCards()
                    : SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: SingleChildScrollView(
                          child: DataTable(
                            columns: const <DataColumn>[
                              DataColumn(label: Text('Format')),
                              DataColumn(label: Text('Implementation')),
                              DataColumn(
                                label: Text('Asset Size'),
                                numeric: true,
                              ),
                              DataColumn(
                                label: Text('Load Median'),
                                numeric: true,
                              ),
                              DataColumn(
                                label: Text('Frame CPU'),
                                numeric: true,
                              ),
                              DataColumn(
                                label: Text('GPU Raster'),
                                numeric: true,
                              ),
                              DataColumn(
                                label: Text('Max FPS (1x)'),
                                numeric: true,
                              ),
                              DataColumn(
                                label: Text('RSS Δ (100x)'),
                                numeric: true,
                              ),
                            ],
                            rows: _benchRows
                                .map(
                                  (BenchmarkRow r) => DataRow(
                                    cells: <DataCell>[
                                      DataCell(Text(r.format)),
                                      DataCell(Text(r.implementation)),
                                      DataCell(
                                        Text(
                                          '${(r.assetBytes / 1024).toStringAsFixed(1)} KB',
                                        ),
                                      ),
                                      DataCell(
                                        Text(
                                          '${r.loadMedianUs.toStringAsFixed(0)} µs',
                                        ),
                                      ),
                                      DataCell(
                                        Text(
                                          '${r.frameCpuUs.toStringAsFixed(1)} µs',
                                        ),
                                      ),
                                      DataCell(
                                        Text(
                                          r.gpuRasterUs < 0
                                              ? 'N/A (IPC)'
                                              : '${r.gpuRasterUs.toStringAsFixed(0)} µs',
                                        ),
                                      ),
                                      DataCell(
                                        Text(r.maxFpsSingle.toStringAsFixed(0)),
                                      ),
                                      DataCell(
                                        Text(
                                          '${r.rssDeltaMb.toStringAsFixed(2)} MB',
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                                .toList(),
                          ),
                        ),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCompactBenchmarkCards() {
    return ListView.separated(
      itemCount: _benchRows.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (BuildContext context, int i) {
        final BenchmarkRow r = _benchRows[i];
        return Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '${r.format} • ${r.implementation}',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  children: <Widget>[
                    Text(
                      r.gpuRasterUs < 0
                          ? 'GPU: N/A (IPC)'
                          : 'GPU: ${r.gpuRasterUs.toStringAsFixed(0)} µs',
                    ),
                    Text('CPU: ${r.frameCpuUs.toStringAsFixed(1)} µs'),
                    Text('Load: ${r.loadMedianUs.toStringAsFixed(0)} µs'),
                    Text(
                      'Size: ${(r.assetBytes / 1024).toStringAsFixed(1)} KB',
                    ),
                    Text('RSS: ${r.rssDeltaMb.toStringAsFixed(1)} MB'),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Builds a canonical reference widget for [item], synchronized frame-for-frame
/// with [syncController] (play, pause, reset, scrub, speed, loop mode) when
/// provided.
Widget _buildCanonicalWidget(
  _CatalogItem item, {
  required double size,
  VectorAnimationController? syncController,
  ValueNotifier<_CanonicalVmBinding?>? canonicalVmNotifier,
}) {
  return switch (item.format) {
    _AssetFormat.rive => _CanonicalRivePreview(
      key: ValueKey<String>('canon_${item.key}'),
      assetPath: item.sourceAsset,
      size: size,
      syncController: syncController,
      canonicalVmNotifier: canonicalVmNotifier,
    ),
    _AssetFormat.lottie ||
    _AssetFormat.dotLottie ||
    _AssetFormat.tgs => _CanonicalDotLottiePreview(
      key: ValueKey<String>('canon_${item.key}'),
      assetPath: item.sourceAsset,
      format: item.format,
      size: size,
      syncController: syncController,
    ),
    _AssetFormat.svga => _CanonicalSvgaPreview(
      key: ValueKey<String>('canon_${item.key}'),
      assetPath: item.sourceAsset,
      size: size,
      syncController: syncController,
    ),
    _AssetFormat.svg => _CanonicalVgSvgPreview(
      key: ValueKey<String>('canon_${item.key}'),
      assetPath: item.sourceAsset,
      cycleSeconds: item.svgCycleSeconds,
      size: size,
      syncController: syncController,
    ),
  };
}

/// Compare-tab row that owns a shared [VectorAnimationController] so its VANIM,
/// Canonical, and GLSL FragmentShader panels stay locked to the same frame.
class _CompareRowCard extends StatefulWidget {
  const _CompareRowCard({required this.item, required this.goal, super.key});

  final _CatalogItem item;
  final OptimizationGoal goal;

  @override
  State<_CompareRowCard> createState() => _CompareRowCardState();
}

class _CompareRowCardState extends State<_CompareRowCard> {
  late final VectorAnimationController _rowController;
  ProceduralOverrideSwatch? _outOfBandSwatch;

  @override
  void initState() {
    super.initState();
    _rowController = VectorAnimationController(autoPlay: true);
    final (String assetPath, String nodeKey)? spec =
        _HomeShellState._kOutOfBandRiveTextures[widget.item.key];
    if (spec != null) {
      _loadOutOfBandSwatch(spec.$1, spec.$2);
    }
  }

  Future<void> _loadOutOfBandSwatch(String assetPath, String nodeKey) async {
    final ByteData bd = await rootBundle.load(assetPath);
    final ui.Codec codec = await ui.instantiateImageCodec(
      bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes),
    );
    final ui.FrameInfo fi = await codec.getNextFrame();
    final ui.Image img = fi.image;
    codec.dispose();
    final ByteData? raw = await img.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    if (!mounted || raw == null) {
      img.dispose();
      return;
    }
    final ProceduralOverrideSwatch swatch = ProceduralOverrideSwatch(
      image: img,
      rgba: raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
      width: img.width,
      height: img.height,
    );
    _rowController.setImage(nodeKey, swatch.image);
    setState(() => _outOfBandSwatch = swatch);
  }

  @override
  void dispose() {
    _rowController.dispose();
    _outOfBandSwatch?.image.dispose();
    super.dispose();
  }

  Widget _subPanel(BuildContext context, String label, Widget child) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 2),
            child: Text(
              label,
              style: Theme.of(context).textTheme.labelMedium,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: FittedBox(fit: BoxFit.contain, child: child),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final _CatalogItem item = widget.item;
    final (String shaderAsset, double outPt, int durMs)? glsl = item.glslShader;
    final List<Widget> panels = <Widget>[
      _subPanel(
        context,
        'VANIM (${widget.goal.name})',
        VectorAnimation.asset(
          item.vanimAsset(widget.goal),
          key: ValueKey<String>('cmp_${item.key}_${widget.goal.name}'),
          controller: _rowController,
          width: 180,
          height: 180,
          fit: BoxFit.contain,
        ),
      ),
      _subPanel(
        context,
        'Canonical (${item.format.canonicalPackage})',
        _buildCanonicalWidget(item, size: 180, syncController: _rowController),
      ),
      _subPanel(
        context,
        'Flutter GPU (.vgpu)',
        _FlutterGpuPreview(
          key: ValueKey<String>('cmp_vgpu_${item.key}'),
          assetPath: item.vgpuAsset,
          size: 180,
          syncController: _rowController,
          overrideSwatch: _outOfBandSwatch,
        ),
      ),
      if (glsl != null)
        _subPanel(
          context,
          'GLSL Shader (.frag)',
          VectorAnimationShader.asset(
            glsl.$1,
            key: ValueKey<String>('cmp_glsl_${item.key}'),
            controller: _rowController,
            outPoint: glsl.$2,
            duration: Duration(milliseconds: glsl.$3),
            width: 180,
            height: 180,
          ),
        ),
      if (item.hasDotdart)
        _subPanel(
          context,
          'dotdart (CustomPainter)',
          _buildDotdartPreview(item, size: 180, syncController: _rowController),
        ),
    ];

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '${item.title} — ${item.features}',
              style: Theme.of(context).textTheme.titleSmall,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (BuildContext context, BoxConstraints box) {
                final bool wide = box.maxWidth >= 740;
                if (wide) {
                  return SizedBox(
                    height: 210,
                    child: Row(
                      children: <Widget>[
                        for (int i = 0; i < panels.length; i++) ...<Widget>[
                          if (i > 0) const SizedBox(width: 10),
                          Expanded(child: panels[i]),
                        ],
                      ],
                    ),
                  );
                }
                return GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: panels.length,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 0.92,
                  ),
                  itemBuilder: (_, int i) => panels[i],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// Renders a compiled `.vgpu` asset via Flutter GPU (`FlutterGpuRenderer`),
/// locked frame-for-frame to [syncController] including multi-clip playback,
/// interactive state-machine GPU blending, and dynamic image/visibility overrides.
class _FlutterGpuPreview extends StatefulWidget {
  const _FlutterGpuPreview({
    required this.assetPath,
    required this.size,
    this.syncController,
    this.overrideSwatch,
    super.key,
  });

  final String assetPath;
  final double size;
  final VectorAnimationController? syncController;
  final ProceduralOverrideSwatch? overrideSwatch;

  @override
  State<_FlutterGpuPreview> createState() => _FlutterGpuPreviewState();
}

class _FlutterGpuPreviewState extends State<_FlutterGpuPreview> {
  FlutterGpuAnimation? _anim;
  FlutterGpuRenderer? _renderer;
  String? _loadedAssetPath;
  bool _loadedFallbackPrimary = false;
  Map<String, int> _localClipIdxByName = const <String, int>{};
  int _loadGeneration = 0;
  Set<String> _appliedHidden = <String>{};
  Set<String> _appliedSwapped = <String>{};
  ProceduralOverrideSwatch? _appliedSwatch;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.syncController?.addListener(_onSyncChanged);
    _loadPath(_desiredAssetPath());
  }

  @override
  void didUpdateWidget(covariant _FlutterGpuPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.syncController != widget.syncController) {
      oldWidget.syncController?.removeListener(_onSyncChanged);
      widget.syncController?.addListener(_onSyncChanged);
    }
    final String desired = _desiredAssetPath();
    if (desired != _loadedAssetPath) {
      _loadPath(desired);
    }
  }

  @override
  void dispose() {
    widget.syncController?.removeListener(_onSyncChanged);
    super.dispose();
  }

  void _onSyncChanged() {
    final String desired = _desiredAssetPath();
    if (desired != _loadedAssetPath) {
      _loadPath(desired);
    }
  }

  String _desiredAssetPath() {
    final VectorAnimationController? sync = widget.syncController;
    final VectorAnimationData? data = sync?.animation?.data;
    if (sync == null || data == null) return widget.assetPath;
    final int activeComp = sync.activeCompositionIndex;
    if (activeComp == data.defaultCompositionIndex ||
        activeComp < 0 ||
        activeComp >= data.compositions.length) {
      return widget.assetPath;
    }
    final String? compName = data.stringAt(
      data.compositions[activeComp].nameId,
    );
    if (compName == null ||
        compName.isEmpty ||
        !widget.assetPath.endsWith('.vgpu')) {
      return widget.assetPath;
    }
    final String base = widget.assetPath.substring(
      0,
      widget.assetPath.length - 5,
    );
    final String safe = compName.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return '${base}_$safe.vgpu';
  }

  Future<void> _loadPath(String path) async {
    _loadedAssetPath = path;
    final int gen = ++_loadGeneration;
    try {
      final FlutterGpuPipelineCache cache =
          await FlutterGpuPipelineCache.load();
      ByteData bd;
      bool fallbackPrimary = false;
      try {
        bd = await rootBundle.load(path);
      } catch (_) {
        if (path == widget.assetPath) rethrow;
        bd = await rootBundle.load(widget.assetPath);
        fallbackPrimary = true;
      }
      final Uint8List bytes = bd.buffer.asUint8List(
        bd.offsetInBytes,
        bd.lengthInBytes,
      );
      final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
        bytes,
        pipelines: cache,
      );
      if (!mounted || gen != _loadGeneration) return;
      final FlutterGpuRenderer renderer = FlutterGpuRenderer(anim);
      final Map<String, int> clipMap = <String, int>{};
      final VectorAnimationData? meta = renderer.stateMachine?.data;
      if (meta != null) {
        for (int ci = 0; ci < meta.animations.length; ci++) {
          final String? cn = meta.stringAt(meta.animations[ci].nameId);
          if (cn != null && cn.isNotEmpty) {
            clipMap.putIfAbsent(cn, () => ci);
          }
        }
      }
      setState(() {
        _anim = anim;
        _renderer = renderer;
        _loadedFallbackPrimary = fallbackPrimary;
        _localClipIdxByName = clipMap;
        _appliedHidden = <String>{};
        _appliedSwapped = <String>{};
        _error = null;
      });
    } catch (e, st) {
      debugPrint('Flutter GPU preview error ($path): $e\n$st');
      if (!mounted || gen != _loadGeneration) return;
      setState(() => _error = 'Flutter GPU unavailable: $e');
    }
  }

  void _syncOverrides(
    FlutterGpuAnimation anim,
    FlutterGpuRenderer renderer,
    VectorAnimationController sync,
  ) {
    final Set<String> hidden = sync.hiddenNodeNames;
    final Set<String> swapped = sync.imageOverrides.keys.toSet();
    final bool sameHidden =
        hidden.length == _appliedHidden.length &&
        hidden.every(_appliedHidden.contains);
    final bool sameSwapped =
        swapped.length == _appliedSwapped.length &&
        swapped.every(_appliedSwapped.contains);
    final bool sameSwatch = identical(widget.overrideSwatch, _appliedSwatch);
    if (sameHidden && sameSwapped && sameSwatch) return;

    renderer.clearOverrides();
    _appliedHidden = Set<String>.from(hidden);
    _appliedSwapped = Set<String>.from(swapped);
    _appliedSwatch = widget.overrideSwatch;

    final VectorAnimationData? data = sync.animation?.data;
    if (data == null || (hidden.isEmpty && swapped.isEmpty)) return;
    final ProceduralOverrideSwatch? swatch = widget.overrideSwatch;
    for (final CompositionData comp in data.compositions) {
      for (final NodeData node in comp.nodes) {
        if (node.kind != NodeKind.image ||
            node.imageId == kNoResourceId ||
            node.imageId >= anim.imageTextures.length) {
          continue;
        }
        final String? name = data.stringAt(node.nameId);
        if (name == null) continue;
        if (hidden.contains(name)) {
          renderer.setHidden(node.imageId, true);
        }
        if (swatch != null && swapped.contains(name)) {
          renderer.setImageRgba(
            node.imageId,
            swatch.rgba,
            swatch.width,
            swatch.height,
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              _error!,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ),
      );
    }
    final FlutterGpuAnimation? anim = _anim;
    final FlutterGpuRenderer? renderer = _renderer;
    if (anim == null || renderer == null) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }

    final double dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    final VectorAnimationController? sync = widget.syncController;
    if (sync == null) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: FlutterGpuAnimationWidget(animation: anim),
      );
    }

    final double span = (anim.outPoint - anim.inPoint).clamp(0.0, 1e6);
    return ListenableBuilder(
      listenable: sync,
      builder: (BuildContext context, _) {
        _syncOverrides(anim, renderer, sync);

        final int defaultComp =
            sync.animation?.data.defaultCompositionIndex ?? 0;
        final bool isPerArtboardVgpu =
            sync.activeCompositionIndex != defaultComp &&
            !_loadedFallbackPrimary;
        final bool nonDefaultFallback =
            sync.activeCompositionIndex != defaultComp &&
            _loadedFallbackPrimary;

        double frame = anim.inPoint + span * sync.progress.clamp(0.0, 1.0);
        final bool hasMultiClip =
            anim.data.clipCount > 1 &&
            (anim.data.clipTrackStride > 0 || anim.data.morphVertCount > 0);
        if (sync.isStateMachineActive && hasMultiClip) {
          final List<(int, double, double)> rawSamples =
              sync.activeStateMachineSamples;
          final VectorAnimationData? syncData = sync.animation?.data;
          final List<(int, double, double)> mapped =
              isPerArtboardVgpu &&
                  syncData != null &&
                  _localClipIdxByName.isNotEmpty
              ? <(int, double, double)>[
                  for (final (int cIdx, double cFrame, double cW) in rawSamples)
                    if (cIdx >= 0 && cIdx < syncData.animations.length)
                      if (_localClipIdxByName[syncData.stringAt(
                            syncData.animations[cIdx].nameId,
                          )] !=
                          null)
                        (
                          _localClipIdxByName[syncData.stringAt(
                            syncData.animations[cIdx].nameId,
                          )]!,
                          cFrame,
                          cW,
                        ),
                ]
              : rawSamples;
          renderer.setActiveClips(mapped);
          if (mapped.isNotEmpty) {
            frame = mapped.last.$2;
          }
        } else if (sync.activeAnimationIndex > 0 && hasMultiClip) {
          frame = sync.currentFrame;
          int mappedIdx = sync.activeAnimationIndex;
          final VectorAnimationData? syncData = sync.animation?.data;
          if (isPerArtboardVgpu &&
              syncData != null &&
              mappedIdx < syncData.animations.length) {
            mappedIdx =
                _localClipIdxByName[syncData.stringAt(
                  syncData.animations[mappedIdx].nameId,
                )] ??
                0;
          }
          renderer.setActiveClips(<(int, double, double)>[
            (mappedIdx, sync.currentFrame, 1.0),
          ]);
        } else {
          renderer.setActiveClips(const <(int, double, double)>[]);
        }

        return SizedBox(
          width: widget.size,
          height: widget.size,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              CustomPaint(
                painter: FlutterGpuAnimationPainter(
                  renderer: renderer,
                  frame: frame,
                  devicePixelRatio: dpr,
                  repaint: sync,
                ),
                size: Size(widget.size, widget.size),
              ),
              if (nonDefaultFallback)
                Positioned(
                  left: 4,
                  right: 4,
                  bottom: 4,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      child: Text(
                        'GPU shows primary artboard',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 10, color: Colors.white70),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Canonical `package:dotlottie_flutter` renderer synchronized to
/// [syncController] so Play, Pause, Reset, Scrubbing, Speed, and Loop Mode
/// stay locked to VANIM / Flutter GPU / GLSL.
class _CanonicalDotLottiePreview extends StatefulWidget {
  const _CanonicalDotLottiePreview({
    required this.assetPath,
    required this.format,
    required this.size,
    this.syncController,
    super.key,
  });

  final String assetPath;
  final _AssetFormat format;
  final double size;
  final VectorAnimationController? syncController;

  @override
  State<_CanonicalDotLottiePreview> createState() =>
      _CanonicalDotLottiePreviewState();
}

class _CanonicalDotLottiePreviewState
    extends State<_CanonicalDotLottiePreview> {
  DotLottieViewController? _controller;
  String? _tgsJson;
  bool _loaded = false;
  bool _loadError = false;
  bool _syncInFlight = false;
  double? _pendingProgress;
  double _lastSentProgress = -1.0;

  @override
  void initState() {
    super.initState();
    widget.syncController?.addListener(_onSyncTick);
    if (widget.format == _AssetFormat.tgs) {
      _loadTgsJson();
    }
  }

  @override
  void didUpdateWidget(covariant _CanonicalDotLottiePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.syncController != widget.syncController) {
      oldWidget.syncController?.removeListener(_onSyncTick);
      widget.syncController?.addListener(_onSyncTick);
    }
    if (oldWidget.assetPath != widget.assetPath ||
        oldWidget.format != widget.format) {
      _controller = null;
      _tgsJson = null;
      _loaded = false;
      _loadError = false;
      _lastSentProgress = -1.0;
      _pendingProgress = null;
      if (widget.format == _AssetFormat.tgs) {
        _loadTgsJson();
      }
    }
  }

  @override
  void dispose() {
    widget.syncController?.removeListener(_onSyncTick);
    _controller = null;
    super.dispose();
  }

  Future<void> _loadTgsJson() async {
    try {
      final ByteData data = await rootBundle.load(widget.assetPath);
      final List<int> inflated = gzip.decode(data.buffer.asUint8List());
      final String decoded = utf8.decode(inflated);
      if (!mounted) return;
      setState(() => _tgsJson = decoded);
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadError = true);
    }
  }

  void _onSyncTick() {
    final VectorAnimationController? sc = widget.syncController;
    if (sc == null || !_loaded || _controller == null) return;
    final double p = sc.progress.clamp(0.0, 1.0);
    if ((p - _lastSentProgress).abs() < 1e-4) return;
    _pendingProgress = p;
    if (!_syncInFlight) {
      _flushSyncProgress();
    }
  }

  Future<void> _flushSyncProgress() async {
    if (_syncInFlight) return;
    _syncInFlight = true;
    try {
      while (mounted && _pendingProgress != null && _controller != null) {
        final double next = _pendingProgress!;
        _pendingProgress = null;
        _lastSentProgress = next;
        await _controller!.setProgress(next);
      }
    } catch (_) {
      // Ignore platform channel errors in headless widget test environments.
    } finally {
      _syncInFlight = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loadError) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              'Canonical package:dotlottie_flutter error\n(${widget.assetPath})',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ),
      );
    }

    final String sourceType;
    final String source;
    if (widget.format == _AssetFormat.tgs) {
      if (_tgsJson == null) {
        return SizedBox(
          width: widget.size,
          height: widget.size,
          child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        );
      }
      sourceType = 'json';
      source = _tgsJson!;
    } else {
      sourceType = 'asset';
      // `DotLottieView` prepends `assets/` automatically for `sourceType: 'asset'`.
      source = widget.assetPath.startsWith('assets/')
          ? widget.assetPath.substring('assets/'.length)
          : widget.assetPath;
    }

    final bool synced = widget.syncController != null;
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: DotLottieView(
        key: ValueKey<String>('dotlottie_${widget.assetPath}_$synced'),
        sourceType: sourceType,
        source: source,
        autoplay: !synced,
        loop: !synced,
        useFrameInterpolation: true,
        fit: BoxFit.contain,
        onViewCreated: (DotLottieViewController c) {
          _controller = c;
          if (_loaded) _onSyncTick();
        },
        onLoad: () {
          _loaded = true;
          if (synced) {
            _controller?.pause();
            _lastSentProgress = -1.0;
            _onSyncTick();
          }
        },
        onLoadError: () {
          if (mounted) setState(() => _loadError = true);
        },
      ),
    );
  }
}

/// Canonical `package:rive` renderer synchronized to [syncController] so Play,
/// Pause, Reset, Scrubbing, Speed, Loop Mode, Artboard selection, Clip selection,
/// and interactive StateMachine inputs work identically to VANIM.
final class _CanonicalVmBinding {
  const _CanonicalVmBinding({
    required this.vmi,
    required this.props,
    required this.revision,
    required this.onMutated,
  });

  final rive.ViewModelInstance vmi;
  final List<CanonicalViewModelProp> props;
  final int revision;
  final VoidCallback onMutated;
}

class _CanonicalRivePreview extends StatefulWidget {
  const _CanonicalRivePreview({
    required this.assetPath,
    required this.size,
    this.syncController,
    this.canonicalVmNotifier,
    super.key,
  });

  final String assetPath;
  final double size;
  final VectorAnimationController? syncController;
  final ValueNotifier<_CanonicalVmBinding?>? canonicalVmNotifier;

  @override
  State<_CanonicalRivePreview> createState() => _CanonicalRivePreviewState();
}

class _CanonicalRivePreviewState extends State<_CanonicalRivePreview> {
  rive.File? _file;
  rive.File? _joyFile;
  rive.Artboard? _artboard;
  rive.Animation? _linearAnim;
  rive.StateMachine? _sm;
  rive.ViewModelInstance? _vmi;
  late final SyncedRiveArtboardPainter _painter;
  String? _error;

  String? _activeCompName;
  String? _activeClipName;
  bool _inStateMachine = false;
  bool _usingJoyFile = false;
  int _activeSmIndex = -1;
  int _lastTriggerSeq = 0;
  int _lastAdvanceSeq = 0;
  int _lastResetSeq = 0;
  double _lastProgress = -1.0;
  double _lastTimelineTime = -1.0;
  int _vmRevision = 0;
  rive.ViewModelInstance? _publishedVmi;
  int _publishedVmRev = -1;
  final List<Object> _deferredDispose = <Object>[];
  bool _disposeScheduled = false;

  @override
  void initState() {
    super.initState();
    _painter = SyncedRiveArtboardPainter(onPointerHandled: _onCanonicalMutated);
    _load();
  }

  void _onCanonicalMutated() {
    final rive.StateMachine? sm = _sm;
    if (sm != null) {
      sm.advanceAndApply(0.0);
    }
    _vmi?.handleCallbacks();
    _painter.markDirty();
    _vmRevision++;
    _schedulePublishVm();
  }

  void _schedulePublishVm() {
    final ValueNotifier<_CanonicalVmBinding?>? notifier =
        widget.canonicalVmNotifier;
    if (notifier == null) return;
    final rive.File? file = _file;
    final rive.ViewModelInstance? vmi = _vmi;
    final int rev = _vmRevision;
    if (identical(_publishedVmi, vmi) && _publishedVmRev == rev) return;
    _publishedVmi = vmi;
    _publishedVmRev = rev;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (file == null || vmi == null || !_inStateMachine) {
        if (notifier.value != null) notifier.value = null;
        return;
      }
      final List<CanonicalViewModelProp> props = collectViewModelProperties(
        file,
        vmi,
      );
      notifier.value = props.isEmpty
          ? null
          : _CanonicalVmBinding(
              vmi: vmi,
              props: props,
              revision: rev,
              onMutated: _onCanonicalMutated,
            );
    });
  }

  void _enqueueSceneDispose() {
    _painter.stateMachine = null;
    _painter.viewModelInstance = null;
    if (_sm != null) _deferredDispose.add(_sm!);
    _sm = null;
    if (_linearAnim != null) _deferredDispose.add(_linearAnim!);
    _linearAnim = null;
    if (_vmi != null) _deferredDispose.add(_vmi!);
    _vmi = null;
    if (_artboard != null) _deferredDispose.add(_artboard!);
    _artboard = null;
    if (_deferredDispose.isNotEmpty && !_disposeScheduled) {
      _disposeScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _disposeScheduled = false;
        _flushDeferredDispose();
      });
    }
  }

  void _flushDeferredDispose() {
    for (final Object obj in _deferredDispose) {
      if (obj is rive.StateMachine) {
        obj.dispose();
      } else if (obj is rive.Animation) {
        obj.dispose();
      } else if (obj is rive.ViewModelInstance) {
        obj.dispose();
      } else if (obj is rive.Artboard) {
        obj.dispose();
      }
    }
    _deferredDispose.clear();
  }

  void _disposeSceneNow() {
    _painter.stateMachine = null;
    _painter.viewModelInstance = null;
    _sm?.dispose();
    _sm = null;
    _linearAnim?.dispose();
    _linearAnim = null;
    _vmi?.dispose();
    _vmi = null;
    _artboard?.dispose();
    _artboard = null;
    _flushDeferredDispose();
  }

  @override
  void dispose() {
    _disposeSceneNow();
    _joyFile?.dispose();
    _joyFile = null;
    _file?.dispose();
    _file = null;
    _painter.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      await initCanonicalRive();
      final rive.Factory factory = canonicalRiveFactory();
      final ByteData data = await rootBundle.load(widget.assetPath);
      final Uint8List rivBytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      Uint8List? oobBytes;
      final String? oobTexturePath =
          widget.assetPath.endsWith('rive_mesh_ball_elements.riv')
          ? 'assets/mesh_ball_basketball.png'
          : widget.assetPath.endsWith('rive_out_of_band_image.riv')
          ? 'assets/rive_clip_photo.png'
          : null;
      if (oobTexturePath != null) {
        final ByteData texBd = await rootBundle.load(oobTexturePath);
        oobBytes = texBd.buffer.asUint8List(
          texBd.offsetInBytes,
          texBd.lengthInBytes,
        );
      }
      final rive.File? file = await decodeCanonicalRiveFile(
        rivBytes,
        factory: factory,
        outOfBandImageBytes: oobBytes,
      );
      if (file == null) {
        throw StateError('rive_native failed to decode ${widget.assetPath}');
      }
      rive.File? joyFile;
      if (hasUnboundCanonicalJoystick(rivBytes)) {
        joyFile = await decodeCanonicalRiveFile(
          rivBytes,
          factory: factory,
          outOfBandImageBytes: oobBytes,
          injectVirtualJoystickHandles: true,
        );
      }
      final rive.Artboard? ab = file.defaultArtboard();
      if (ab == null) {
        joyFile?.dispose();
        file.dispose();
        throw StateError('No artboard found in ${widget.assetPath}');
      }
      final rive.ViewModelInstance? vmi = bindDefaultViewModel(file, ab);
      final rive.Animation? anim = ab.animationCount() > 0
          ? ab.animationAt(0)
          : null;
      advanceCanonicalArtboard(ab);
      if (!mounted) {
        anim?.dispose();
        vmi?.dispose();
        ab.dispose();
        joyFile?.dispose();
        file.dispose();
        return;
      }
      setState(() {
        _file = file;
        _joyFile = joyFile;
        _artboard = ab;
        _vmi = vmi;
        _linearAnim = anim;
        _activeCompName = ab.name;
        _activeClipName = anim?.name;
        _lastProgress = -1.0;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Unsupported by package:rive 0.14\n($e)';
      });
    }
  }

  rive.Artboard _instantiateArtboard(rive.File file, String? compName) {
    if (compName != null && compName.isNotEmpty) {
      final rive.Artboard? named = file.artboard(compName);
      if (named != null) return named;
    }
    return file.defaultArtboard()!;
  }

  rive.Animation? _findLinearAnim(
    rive.Artboard ab,
    String? clipName,
    int fallbackIdx,
  ) {
    final int count = ab.animationCount();
    if (count <= 0) return null;
    if (clipName != null && clipName.isNotEmpty) {
      final rive.Animation? named = ab.animationNamed(clipName);
      if (named != null) return named;
    }
    return ab.animationAt(fallbackIdx.clamp(0, count - 1));
  }

  bool _smHasNativeAxisSliders(rive.StateMachine? sm) {
    if (sm == null) return false;
    // Artboards like `Rewards: Item` already drive their Joystick via authored
    // `Horizontal`/`Vertical` SM number inputs, so injecting a virtual handle
    // node would fight those sliders and unnecessarily rebuild the scene.
    // ignore: deprecated_member_use
    return sm.number('Horizontal') != null || sm.number('Vertical') != null;
  }

  void _syncStateMachine(
    rive.File file,
    VectorAnimationController sync,
    String? compName,
    String? smName,
  ) {
    final bool resetRequested = sync.resetSequence != _lastResetSeq;
    final bool hasNativeAxis = _smHasNativeAxisSliders(_sm);
    final bool wantJoyFile =
        sync.isJoystickUserControlled && _joyFile != null && !hasNativeAxis;
    final bool needsRebuild =
        !_inStateMachine ||
        resetRequested ||
        _artboard == null ||
        _sm == null ||
        _usingJoyFile != wantJoyFile ||
        _activeCompName != compName ||
        _activeSmIndex != sync.activeStateMachineIndex;

    if (needsRebuild) {
      _enqueueSceneDispose();
      final rive.File activeFile = wantJoyFile ? _joyFile! : file;
      final rive.Artboard ab = _instantiateArtboard(activeFile, compName);
      rive.StateMachine? sm;
      if (smName != null && smName.isNotEmpty) {
        sm = ab.stateMachine(smName);
      }
      sm ??= ab.defaultStateMachine();
      if (sm == null && ab.stateMachineCount() > 0) {
        sm = ab.stateMachineAt(0);
      }
      final rive.ViewModelInstance? vmi = bindDefaultViewModel(
        activeFile,
        ab,
        sm: sm,
      );
      _artboard = ab;
      _sm = sm;
      _vmi = vmi;
      _painter.stateMachine = sm;
      _painter.viewModelInstance = vmi;
      _activeCompName = compName;
      _activeSmIndex = sync.activeStateMachineIndex;
      _inStateMachine = true;
      _usingJoyFile = wantJoyFile;
      _lastResetSeq = sync.resetSequence;
      _lastAdvanceSeq = sync.advanceSequence;
      if (resetRequested) {
        _lastTriggerSeq = sync.triggerSequence;
      }
      _vmRevision++;
      _schedulePublishVm();
    }

    final rive.StateMachine? sm = _sm;
    final rive.Artboard? ab = _artboard;
    final rive.ViewModelInstance? vmi = _vmi;
    final StateMachineData? smData = sync.evaluator?.stateMachine?.machine;
    final VectorAnimationData? vanimData = sync.animation?.data;
    final Map<String, ({double x, double y})> activeJoysticks =
        <String, ({double x, double y})>{};

    if (sm != null && smData != null && vanimData != null) {
      for (int inpIdx = 0; inpIdx < smData.inputs.length; inpIdx++) {
        final StateMachineInputData inp = smData.inputs[inpIdx];
        final String? name = vanimData.stringAt(inp.nameId);
        if (name == null) continue;
        switch (inp.kind) {
          case StateMachineInputKind.boolean:
            final bool? v = sync.getBoolInput(name);
            if (v != null) {
              // ignore: deprecated_member_use
              final rive.BooleanInput? smi = sm.boolean(name);
              if (smi != null) {
                if (smi.value != v) smi.value = v;
              } else {
                final rive.ViewModelInstanceBoolean? vmProp =
                    findViewModelBoolean(vmi, name);
                if (vmProp != null && vmProp.value != v) {
                  vmProp.value = v;
                }
              }
            }
          case StateMachineInputKind.number:
            final double? v = sync.getNumberInput(name);
            if (v != null) {
              // ignore: deprecated_member_use
              final rive.NumberInput? smi = sm.number(name);
              if (smi != null) {
                if ((smi.value - v).abs() > 1e-5) smi.value = v;
              } else {
                final rive.ViewModelInstanceNumber? vmProp =
                    findViewModelNumber(vmi, name);
                if (vmProp != null) {
                  if ((vmProp.value - v).abs() > 1e-5) vmProp.value = v;
                } else if (name.endsWith('_x') || name.endsWith('_y')) {
                  final String base = name.substring(0, name.length - 2);
                  final ({double x, double y}) cur =
                      activeJoysticks[base] ?? (x: 0.0, y: 0.0);
                  activeJoysticks[base] = name.endsWith('_x')
                      ? (x: v, y: cur.y)
                      : (x: cur.x, y: v);
                }
              }
            }
          case StateMachineInputKind.trigger:
            break;
        }
      }
      if (sync.triggerSequence != _lastTriggerSeq) {
        _lastTriggerSeq = sync.triggerSequence;
        final String? fired = sync.lastFiredTrigger;
        if (fired != null) {
          // ignore: deprecated_member_use
          final rive.TriggerInput? trig = sm.trigger(fired);
          if (trig != null) {
            trig.fire();
          } else {
            findViewModelTrigger(vmi, fired)?.trigger();
          }
        }
      }
    }

    if (sm != null &&
        sync.isJoystickUserControlled &&
        activeJoysticks.isNotEmpty &&
        _smHasNativeAxisSliders(sm)) {
      final ({double x, double y}) firstXy = activeJoysticks.values.first;
      // ignore: deprecated_member_use
      final rive.NumberInput? hInp = sm.number('Horizontal');
      // ignore: deprecated_member_use
      final rive.NumberInput? vInp = sm.number('Vertical');
      if (hInp != null) {
        hInp.value = ((firstXy.x + 1.0) * 50.0).clamp(0.0, 100.0);
      }
      if (vInp != null) {
        vInp.value = ((firstXy.y + 1.0) * 50.0).clamp(0.0, 100.0);
      }
    }

    double dt = 0.0;
    if (sync.advanceSequence != _lastAdvanceSeq) {
      _lastAdvanceSeq = sync.advanceSequence;
      if (sync.isPlaying) {
        dt = sync.lastAdvanceDt.clamp(0.0, 0.1);
      }
    }
    if (sm != null) {
      sm.advanceAndApply(dt);
      vmi?.handleCallbacks();
    } else if (ab != null) {
      advanceCanonicalArtboard(ab, dt);
    }

    if (ab != null &&
        _usingJoyFile &&
        sync.isJoystickUserControlled &&
        activeJoysticks.isNotEmpty) {
      int jIdx = 0;
      for (final ({double x, double y}) xy in activeJoysticks.values) {
        setCanonicalJoystickPosition(ab, jIdx, xy.x, xy.y);
        jIdx++;
      }
    }
    _painter.markDirty();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              _error!,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ),
      );
    }
    final VectorAnimationController? sync = widget.syncController;
    final rive.File? file = _file;
    if (file == null || _artboard == null) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    if (sync == null) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: rive.RiveArtboardWidget(artboard: _artboard!, painter: _painter),
      );
    }
    return ListenableBuilder(
      listenable: sync,
      builder: (BuildContext context, _) {
        final List<String> compNames = sync.compositionNames;
        final String? compName =
            sync.activeCompositionIndex >= 0 &&
                sync.activeCompositionIndex < compNames.length
            ? compNames[sync.activeCompositionIndex]
            : null;

        if (sync.isStateMachineActive) {
          final List<String> smNames = sync.stateMachineNames;
          final String? smName =
              sync.activeStateMachineIndex >= 0 &&
                  sync.activeStateMachineIndex < smNames.length
              ? smNames[sync.activeStateMachineIndex]
              : null;
          _syncStateMachine(file, sync, compName, smName);
          return SizedBox(
            width: widget.size,
            height: widget.size,
            child: rive.RiveArtboardWidget(
              artboard: _artboard!,
              painter: _painter,
            ),
          );
        }

        // Timeline mode
        final List<String> clipNames = sync.animationNames;
        final String? clipName =
            sync.activeAnimationIndex >= 0 &&
                sync.activeAnimationIndex < clipNames.length
            ? clipNames[sync.activeAnimationIndex]
            : null;
        final double progress = sync.progress.clamp(0.0, 1.0);
        final bool switchedOutOfSm = _inStateMachine;
        final bool changedTarget =
            _activeCompName != compName || _activeClipName != clipName;
        if (switchedOutOfSm) {
          _inStateMachine = false;
          _usingJoyFile = false;
          _painter.stateMachine = null;
          _painter.viewModelInstance = null;
          _schedulePublishVm();
        }
        // Re-instantiate cleanly when switching artboard/clip, leaving SM, or
        // scrubbing backwards/looping so non-keyed Rive properties stay exact.
        final bool rebuiltTimeline =
            _artboard == null ||
            switchedOutOfSm ||
            changedTarget ||
            progress < _lastProgress - 1e-4;
        if (rebuiltTimeline) {
          _enqueueSceneDispose();
          final rive.Artboard ab = _instantiateArtboard(file, compName);
          _artboard = ab;
          _vmi = bindDefaultViewModel(file, ab);
          _linearAnim = _findLinearAnim(
            ab,
            clipName,
            sync.activeAnimationIndex,
          );
          _activeCompName = compName;
          _activeClipName = clipName;
          _lastTimelineTime = 0.0;
        }
        _lastProgress = progress;
        final rive.Artboard ab = _artboard!;
        final rive.Animation? anim = _linearAnim;
        final double targetTime = anim != null ? anim.duration * progress : 0.0;
        double advanceDt = 0.0;
        if (rebuiltTimeline && targetTime > 1e-4) {
          advanceDt = targetTime;
        } else if (targetTime >= _lastTimelineTime) {
          advanceDt = (targetTime - _lastTimelineTime).clamp(0.0, 0.25);
        } else if (sync.advanceSequence != _lastAdvanceSeq && sync.isPlaying) {
          advanceDt = sync.lastAdvanceDt.clamp(0.0, 0.1);
        }
        _lastAdvanceSeq = sync.advanceSequence;
        _lastTimelineTime = targetTime;
        if (anim != null) {
          anim.time = targetTime;
          anim.apply(mix: 1.0);
        }
        // Advance nested state machines/artboards smoothly even when the
        // linear timeline itself has 0 tracks (e.g. `Rewards: Main`).
        if (advanceDt > 0.05) {
          int steps = (advanceDt / (1.0 / 60.0)).ceil().clamp(1, 30);
          final double stepDt = advanceDt / steps;
          for (int s = 0; s < steps; s++) {
            advanceCanonicalArtboard(ab, stepDt);
          }
        } else {
          advanceCanonicalArtboard(ab, advanceDt);
        }
        _vmi?.handleCallbacks();
        _painter.markDirty();
        return SizedBox(
          width: widget.size,
          height: widget.size,
          child: rive.RiveArtboardWidget(artboard: ab, painter: _painter),
        );
      },
    );
  }
}

/// Canonical `package:flutter_svga` renderer synchronized to [syncController].
class _CanonicalSvgaPreview extends StatefulWidget {
  const _CanonicalSvgaPreview({
    required this.assetPath,
    required this.size,
    this.syncController,
    super.key,
  });

  final String assetPath;
  final double size;
  final VectorAnimationController? syncController;

  @override
  State<_CanonicalSvgaPreview> createState() => _CanonicalSvgaPreviewState();
}

class _CanonicalSvgaPreviewState extends State<_CanonicalSvgaPreview>
    with SingleTickerProviderStateMixin {
  SVGAAnimationController? _svgaController;
  String? _error;
  Set<String> _appliedHidden = <String>{};
  Map<String, ui.Image> _appliedImages = <String, ui.Image>{};

  @override
  void initState() {
    super.initState();
    if (widget.syncController != null) {
      _svgaController = SVGAAnimationController(vsync: this);
      widget.syncController!.addListener(_onSyncChanged);
      _load();
    }
  }

  Future<void> _load() async {
    try {
      final MovieEntity movie = await SVGAParser.shared.decodeFromAssets(
        widget.assetPath,
        useCache: false,
      );
      if (!mounted) {
        movie.dispose();
        return;
      }
      if (movie.params.frames == 0) {
        movie.dispose();
        setState(() {
          _error = 'SVGA 1.x unsupported by package:flutter_svga';
        });
        return;
      }
      _svgaController?.videoItem = movie;
      _onSyncChanged();
      setState(() {});
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'SVGA unsupported by package:flutter_svga\n($e)';
      });
    }
  }

  void _syncDynamicOverrides(
    MovieEntity movie,
    VectorAnimationController sync,
  ) {
    final Set<String> hidden = sync.hiddenNodeNames;
    final Map<String, ui.Image> images = sync.imageOverrides;
    final bool sameHidden =
        hidden.length == _appliedHidden.length &&
        hidden.every(_appliedHidden.contains);
    final bool sameImages =
        images.length == _appliedImages.length &&
        images.entries.every(
          (MapEntry<String, ui.Image> e) => _appliedImages[e.key] == e.value,
        );
    if (sameHidden && sameImages) return;

    movie.dynamicItem.reset();
    for (final String k in hidden) {
      movie.dynamicItem.setHidden(true, k);
    }
    for (final MapEntry<String, ui.Image> e in images.entries) {
      movie.dynamicItem.setImage(e.value, e.key);
    }
    _appliedHidden = Set<String>.from(hidden);
    _appliedImages = Map<String, ui.Image>.from(images);
  }

  void _onSyncChanged() {
    final SVGAAnimationController? svga = _svgaController;
    final VectorAnimationController? sync = widget.syncController;
    final MovieEntity? movie = svga?.videoItem;
    if (svga == null || sync == null || movie == null) return;
    _syncDynamicOverrides(movie, sync);
    svga.value = sync.progress.clamp(0.0, 0.9999);
  }

  @override
  void didUpdateWidget(covariant _CanonicalSvgaPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.syncController != widget.syncController) {
      oldWidget.syncController?.removeListener(_onSyncChanged);
      widget.syncController?.addListener(_onSyncChanged);
      _onSyncChanged();
    }
  }

  @override
  void dispose() {
    widget.syncController?.removeListener(_onSyncChanged);
    _svgaController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              _error!,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ),
      );
    }
    if (widget.syncController == null) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: SVGAEasyPlayer(assetsName: widget.assetPath),
      );
    }
    final SVGAAnimationController? svga = _svgaController;
    if (svga == null || svga.videoItem == null) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: SVGAImage(
        svga,
        fit: BoxFit.contain,
        allowDrawingOverflow: false,
        filterQuality: FilterQuality.medium,
      ),
    );
  }
}

/// Renders an animated SVG via canonical `package:vector_graphics_compiler` +
/// `package:vector_graphics` by evaluating SMIL snapshots across a sampled loop.
class _CanonicalVgSvgPreview extends StatefulWidget {
  const _CanonicalVgSvgPreview({
    required this.assetPath,
    required this.cycleSeconds,
    required this.size,
    this.syncController,
    super.key,
  });

  final String assetPath;
  final double cycleSeconds;
  final double size;
  final VectorAnimationController? syncController;

  @override
  State<_CanonicalVgSvgPreview> createState() => _CanonicalVgSvgPreviewState();
}

class _CanonicalVgSvgPreviewState extends State<_CanonicalVgSvgPreview>
    with SingleTickerProviderStateMixin {
  static const int _kSampleFrames = 24;

  AnimationController? _anim;
  List<PictureInfo>? _frames;

  @override
  void initState() {
    super.initState();
    if (widget.syncController == null) {
      _anim = AnimationController(
        vsync: this,
        duration: Duration(milliseconds: (widget.cycleSeconds * 1000).round()),
      )..repeat();
    }
    _loadFrames();
  }

  Future<void> _loadFrames() async {
    final String svgSource = await rootBundle.loadString(widget.assetPath);
    final List<PictureInfo> compiled = <PictureInfo>[];
    for (int i = 0; i < _kSampleFrames; i++) {
      final double timeSec = (i / _kSampleFrames) * widget.cycleSeconds;
      final String staticSvg = evaluateSmilSvgSnapshot(svgSource, timeSec);
      final Uint8List vecBytes = vgc.encodeSvg(
        xml: staticSvg,
        debugName: '${widget.assetPath}_$i',
        enableClippingOptimizer: false,
        enableMaskingOptimizer: false,
        enableOverdrawOptimizer: false,
      );
      compiled.add(await vg.loadPicture(_MemoryBytesLoader(vecBytes), null));
    }
    if (!mounted) {
      for (final PictureInfo p in compiled) {
        p.picture.dispose();
      }
      return;
    }
    setState(() => _frames = compiled);
  }

  @override
  void dispose() {
    _anim?.dispose();
    if (_frames != null) {
      for (final PictureInfo p in _frames!) {
        p.picture.dispose();
      }
    }
    super.dispose();
  }

  Widget _paintFrame(List<PictureInfo> frames, double progress) {
    final int idx = (progress.clamp(0.0, 0.9999) * frames.length).floor().clamp(
      0,
      frames.length - 1,
    );
    final PictureInfo info = frames[idx];
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: FittedBox(
        child: SizedBox(
          width: info.size.width,
          height: info.size.height,
          child: CustomPaint(painter: _PicturePainter(info.picture)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final List<PictureInfo>? frames = _frames;
    if (frames == null || frames.isEmpty) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    final VectorAnimationController? sync = widget.syncController;
    if (sync != null) {
      return ListenableBuilder(
        listenable: sync,
        builder: (BuildContext context, _) =>
            _paintFrame(frames, sync.progress),
      );
    }
    return AnimatedBuilder(
      animation: _anim!,
      builder: (BuildContext context, _) => _paintFrame(frames, _anim!.value),
    );
  }
}

final class _MemoryBytesLoader extends BytesLoader {
  const _MemoryBytesLoader(this._bytes);
  final Uint8List _bytes;

  @override
  Future<ByteData> loadBytes(BuildContext? context) async =>
      ByteData.sublistView(_bytes);
}

final class _PicturePainter extends CustomPainter {
  const _PicturePainter(this.picture);
  final ui.Picture picture;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPicture(picture);

  @override
  bool shouldRepaint(covariant _PicturePainter oldDelegate) =>
      oldDelegate.picture != picture;
}
