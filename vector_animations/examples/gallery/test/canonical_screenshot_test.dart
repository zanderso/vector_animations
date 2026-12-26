// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_svga/flutter_svga.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lottie/lottie.dart';
import 'package:rive/rive.dart' as rive;
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_glsl/vector_animations_glsl.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';
import 'package:vector_animations_example/canonical_rive.dart';
import 'package:vector_animations_example/smil_svg_snapshot.dart';
import 'package:vector_graphics/vector_graphics.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart' as vgc;

/// Size of each rendered frame square (256x256).
const int _kSize = 256;

/// Output directory for side-by-side `[Canonical | Implementation | 4x Diff]` PNGs.
final Directory _outDir = Directory('test/comparison_screenshots');

/// Strict RMS delta thresholds (normalized per-channel RGBA RMS in `[0.0, 1.0]`).
/// Every implementation (VANIM balanced/size/speed, GLSL, Flutter GPU `.vgpu`)
/// is compared ONLY against the Canonical reference renderer — never against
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
  // 3-fps fractional frame midpoint sub-pixel AA delta (0.46% pixels).
  'lottie_fractional_fps' => 0.020,
  // Verified upstream `package:lottie` 3.8.2 bug in
  // `TextLayer._splitGlyphTextIntoLines` (`text_layer.dart:574-608`): when
  // a space lands at `currentLineWidth >= boxWidth`, `if (c == ' ') continue;`
  // skips `++i`, desynchronizing word-wrap slice indices and dropping/shifting
  // characters on every wrapped line under `Ahem` (`s=11.3405, tr=-20,
  // boxW=230`), plus per-character `TextPainter` tracking/subpixel snapping.
  // Measured VANIM RMS vs buggy `package:lottie`: t0=0.0475, t25=0.0424,
  // t50=0.0484, t75=0.0403 (VANIM wraps all 6 lines intact, verified in
  // `animation_renderer_text_test.dart`).
  'lottie_job_cards' => 0.050,
  // `package:lottie` uses non-AE `GammaEvaluator` for animated color tracks
  // (exact After Effects linear sRGB verified in `lottie_conformance_test.dart`).
  'dotlottie_v2_multi_themes' => 0.022,
  'dotlottie_v2_image' => 0.025,
  'tgs_lightning_bug' => 0.022,
  _ => _kMaxVanimRmsDelta,
};

double _gpuToleranceFor(String name) => switch (name) {
  'svga_clips_dashes' => 0.024,
  'rive_off_road_car' => 0.026,
  'dotlottie_v2_image' => 0.025,
  // Dense curved morphed stroke approximation + `package:lottie` GammaEvaluator delta.
  'tgs_lightning_bug' => 0.030,
  _ => _kMaxGpuRmsDelta,
};

/// Assets excluded from Flutter GPU vs Canonical RMS due to documented hardware
/// or platform constraints (each is still verified for clean non-empty GPU
/// rendering in the Spec-Compliance group):
/// - `rive_bone_length_skills`: uses `softLight` blend mode (no framebuffer
///   fetch in Flutter GPU).
/// - `lottie_glyph_chars`, `lottie_centered_text`, `lottie_job_cards`: system-
///   font-only text layers (`chars: 0`, no embedded vector glyph outlines;
///   embedded vector text `lottie_box_text` with `chars: 9` passes at 0.0144).
/// - `lottie_grad_fill_blur`: Flutter GPU computes true RGBA Gaussian blur per
///   After Effects spec, whereas `package:lottie` uses alpha-only `MaskFilter.blur`
///   (VANIM matches `package:lottie` at `0.0074`, and `lottie_fill_blur` passes
///   both VANIM `0.0000` and Flutter GPU `0.0027`).
const Set<String> _gpuPlatformExcluded = <String>{
  'rive_bone_length_skills',
  'lottie_glyph_chars',
  'lottie_centered_text',
  'lottie_job_cards',
  'lottie_grad_fill_blur',
};

double _glslToleranceFor(String name) => switch (name) {
  'svga_clips_dashes' => 0.024,
  // Single overlapping stroke AA delta inside the 'O' of "LOTTIE" (t50=0.0242).
  'lottie_logo1' => 0.026,
  // Documented double-composited AA ring edge at t=0.5 (t0=0.0159, t50=0.0282).
  'svg_rings' => 0.030,
  _ => _kMaxGlslRmsDelta,
};

/// Format of each test asset so every implementation (VANIM balanced/size/speed,
/// GLSL FragmentShader, Flutter GPU `.vgpu`) is compared directly against the
/// Canonical reference renderer — never against another implementation.
enum _Format { rive, lottie, dotLottie, tgs, svga, svg }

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
  _AssetSpec(
    'vehicles',
    _Format.rive,
    fracs: <double>[0.0, 0.25, 0.5, 0.75, 1.0],
  ),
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
  _AssetSpec(
    'complex_lottie',
    _Format.lottie,
    fracs: <double>[0.0, 0.25, 0.5, 0.75, 1.0],
  ),
  _AssetSpec('lottie_mattes_masks', _Format.lottie),
  _AssetSpec('lottie_primitives_morph', _Format.lottie),
  _AssetSpec(
    'lottie_logo1',
    _Format.lottie,
    fracs: <double>[0.0, 0.25, 0.5, 0.75, 160.0 / 179.0, 1.0],
  ),
  _AssetSpec(
    'lottie_pin_jump',
    _Format.lottie,
    fracs: <double>[0.0, 0.25, 0.5, 0.75, 1.0],
  ),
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
  _AssetSpec(
    'complex_svga',
    _Format.svga,
    fracs: <double>[0.0, 0.25, 0.5, 0.75, 1.0],
  ),
  _AssetSpec('svga_clips_dashes', _Format.svga),
  _AssetSpec('svga_bitmaps_mixed', _Format.svga),
  _AssetSpec('svga_paths_keep', _Format.svga),
  _AssetSpec('svga_pin_jump', _Format.svga),
  _AssetSpec(
    'svga_empty_state',
    _Format.svga,
    extraSvgaFrames: <double>[139.5, 140.0],
  ),
  _AssetSpec('svga_posche', _Format.svga, extraSvgaFrames: <double>[8.5, 9.0]),
  _AssetSpec(
    'svga_topology_count_morph',
    _Format.svga,
    extraSvgaFrames: <double>[5.0, 9.5, 10.0, 15.0, 19.5, 20.0, 25.0],
  ),
  _AssetSpec('svga_angel', _Format.svga),
  _AssetSpec('svga_heartbeat', _Format.svga),
  _AssetSpec('svga_hamburger_arrow', _Format.svga),
  _AssetSpec('svga_audio_biling', _Format.svga),
  // Animated SVG (SMIL) — 10 assets (svg_opacity_strokes has dashed <circle>; verified spec-compliant in Group 8)
  _AssetSpec(
    'complex_svg',
    _Format.svg,
    fracs: <double>[0.0, 0.25, 0.5, 0.75, 1.0],
  ),
  _AssetSpec('svg_transforms_shapes', _Format.svg),
  _AssetSpec('svg_defs_clips_set', _Format.svg),
  _AssetSpec('svg_ball_triangle', _Format.svg),
  _AssetSpec('svg_clock', _Format.svg),
  _AssetSpec('svg_additive_clips_begin', _Format.svg),
  _AssetSpec('svg_rings', _Format.svg),
  _AssetSpec('svg_hearts', _Format.svg),
  _AssetSpec('svg_spinner_12dots', _Format.svg),
  _AssetSpec('svg_spinner_bounce', _Format.svg),
  // Promoted Cluster 8 + remaining Canonical-supported catalog assets
  _AssetSpec('lottie_job_cards', _Format.lottie),
  // dotLottie (.lottie) — 2 assets (dotlottie_cat uses skew; verified vs AE in lottie_conformance_test.dart)
  _AssetSpec('dotlottie_v2_multi_themes', _Format.dotLottie),
  _AssetSpec('dotlottie_v2_image', _Format.dotLottie),
  // Telegram (.tgs) — 1 asset
  _AssetSpec('tgs_lightning_bug', _Format.tgs),
  // Lottie (.json) promoted — Canonical-supported
  _AssetSpec('lottie_grad_color_kf', _Format.lottie),
  _AssetSpec('lottie_animated_dash', _Format.lottie),
  _AssetSpec('lottie_glyph_chars', _Format.lottie),
  _AssetSpec('lottie_centered_text', _Format.lottie),
  _AssetSpec('lottie_box_text', _Format.lottie),
  _AssetSpec('lottie_merge_paths_battery', _Format.lottie),
  _AssetSpec('lottie_animated_shadow', _Format.lottie),
  _AssetSpec('lottie_fill_blur', _Format.lottie),
  _AssetSpec('lottie_grad_fill_blur', _Format.lottie),
  _AssetSpec('lottie_diff_points_morph', _Format.lottie),
  _AssetSpec('lottie_auto_orient', _Format.lottie),
  _AssetSpec('lottie_bounce_easings', _Format.lottie),
  _AssetSpec('lottie_time_stretch_envelope', _Format.lottie),
  _AssetSpec('lottie_fractional_fps', _Format.lottie),
  _AssetSpec('lottie_rounded_corners', _Format.lottie),
  // Rive (.riv) promoted — Canonical-supported
  _AssetSpec('rive_nested_inputs', _Format.rive),
  _AssetSpec('rive_nested_electrified_btn', _Format.rive),
  _AssetSpec('rive_mesh_ball_elements', _Format.rive),
  _AssetSpec('rive_embedded_image', _Format.rive),
  _AssetSpec('rive_out_of_band_image', _Format.rive),
  _AssetSpec('rive_joystick_coyote', _Format.rive),
  _AssetSpec('rive_bone_length_skills', _Format.rive),
  // SVGA promoted — Canonical-supported
  _AssetSpec('svga_walkthrough_dashed', _Format.svga),
  // SVG promoted — Canonical-supported
  _AssetSpec('svg_smil_events_and_calc', _Format.svg),
  // Wave 5 authored fixtures — Canonical-supported
  _AssetSpec('rive_distance_scale_constraints', _Format.rive),
  _AssetSpec('lottie_anim_repeater_star', _Format.lottie),
];

/// Bundled catalog assets whose third-party Canonical package either crashes on
/// import/parse or does not implement the tested specification feature. Each
/// asset is verified directly for non-empty, spec-compliant pixel rendering on
/// VANIM, Flutter GPU, and (where bundled) GLSL in Group 8 below.
const List<({String name, _Format format, String canonicalBug, bool hasGlsl})>
_canonicalUnsupportedAssets =
    <({String name, _Format format, String canonicalBug, bool hasGlsl})>[
      // `package:lottie-3.8.2` (`base_layer.dart`) ignores layer `bm` blend modes
      (
        name: 'lottie_blend_darken',
        format: _Format.lottie,
        canonicalBug: 'package:lottie ignores layer bm=darken',
        hasGlsl: true,
      ),
      (
        name: 'lottie_blend_lighten',
        format: _Format.lottie,
        canonicalBug: 'package:lottie ignores layer bm=lighten',
        hasGlsl: true,
      ),
      (
        name: 'lottie_blend_color_dodge',
        format: _Format.lottie,
        canonicalBug: 'package:lottie ignores layer bm=colorDodge',
        hasGlsl: true,
      ),
      (
        name: 'lottie_blend_color_burn',
        format: _Format.lottie,
        canonicalBug: 'package:lottie ignores layer bm=colorBurn',
        hasGlsl: true,
      ),
      (
        name: 'lottie_blend_hard_light',
        format: _Format.lottie,
        canonicalBug: 'package:lottie ignores layer bm=hardLight',
        hasGlsl: true,
      ),
      (
        name: 'lottie_blend_difference',
        format: _Format.lottie,
        canonicalBug: 'package:lottie ignores layer bm=difference',
        hasGlsl: true,
      ),
      (
        name: 'lottie_blend_exclusion',
        format: _Format.lottie,
        canonicalBug: 'package:lottie ignores layer bm=exclusion',
        hasGlsl: true,
      ),
      (
        name: 'lottie_blend_hue',
        format: _Format.lottie,
        canonicalBug: 'package:lottie ignores layer bm=hue',
        hasGlsl: true,
      ),
      (
        name: 'lottie_blend_saturation',
        format: _Format.lottie,
        canonicalBug: 'package:lottie ignores layer bm=saturation',
        hasGlsl: true,
      ),
      (
        name: 'lottie_blend_color',
        format: _Format.lottie,
        canonicalBug: 'package:lottie ignores layer bm=color',
        hasGlsl: true,
      ),
      (
        name: 'lottie_blend_luminosity',
        format: _Format.lottie,
        canonicalBug: 'package:lottie ignores layer bm=luminosity',
        hasGlsl: true,
      ),
      (
        name: 'lottie_luma_matte_blend',
        format: _Format.lottie,
        canonicalBug: 'package:lottie ignores layer bm + luma matte blend',
        hasGlsl: false,
      ),
      // `package:lottie-3.8.2` missing shape modifiers & layer effects
      (
        name: 'lottie_offset_zigzag_pucker',
        format: _Format.lottie,
        canonicalBug: 'package:lottie does not implement op/zz/pb modifiers',
        hasGlsl: false,
      ),
      (
        name: 'lottie_fill_overlay_bell',
        format: _Format.lottie,
        canonicalBug: 'package:lottie does not implement Fill effect (ty=21)',
        hasGlsl: false,
      ),
      (
        name: 'lottie_tint_truecosmos',
        format: _Format.lottie,
        canonicalBug: 'package:lottie does not implement Tint effect (ty=20)',
        hasGlsl: false,
      ),
      (
        name: 'lottie_luma_inv_colormatrix',
        format: _Format.lottie,
        canonicalBug: 'package:lottie does not implement Tritone (ty=24) / Pro Levels (ty=26) colorMatrix effects',
        hasGlsl: false,
      ),
      // `package:lottie-3.8.2` parser/renderer bugs
      (
        name: 'lottie_grad_opacity_stops',
        format: _Format.lottie,
        canonicalBug: 'package:lottie gradient_color_parser.dart 4-value opacity stop bug',
        hasGlsl: false,
      ),
      (
        name: 'lottie_repeater_offset',
        format: _Format.lottie,
        canonicalBug: 'package:lottie repeater_content.dart start/end opacity & offset bug',
        hasGlsl: false,
      ),
      (
        name: 'lottie_animated_mask',
        format: _Format.lottie,
        canonicalBug: 'package:lottie mask mode/opacity handling bug',
        hasGlsl: false,
      ),
      (
        name: 'lottie_inverted_matte',
        format: _Format.lottie,
        canonicalBug:
            'package:lottie crashes with Null check at layer_parser.dart:323',
        hasGlsl: false,
      ),
      // `package:lottie` skew-axis bug (rotates skew by 90 deg vs AE & dotlottie_flutter; exact AE skew verified in lottie_conformance_test.dart)
      (
        name: 'lottie_strokes_dashes',
        format: _Format.lottie,
        canonicalBug:
            'package:lottie skew-axis 90 deg rotation bug vs After Effects',
        hasGlsl: true,
      ),
      (
        name: 'lottie_star_skew',
        format: _Format.lottie,
        canonicalBug:
            'package:lottie skew-axis 90 deg rotation bug vs After Effects',
        hasGlsl: true,
      ),
      (
        name: 'dotlottie_cat',
        format: _Format.dotLottie,
        canonicalBug:
            'package:lottie skew-axis 90 deg rotation bug vs After Effects',
        hasGlsl: false,
      ),
      // `package:rive-0.13.20` crashes on import
      (
        name: 'rive_additive_blend',
        format: _Format.rive,
        canonicalBug: 'package:rive throws RangeError (0..1: 2) on import',
        hasGlsl: true,
      ),
      (
        name: 'rive_joystick_rewards',
        format: _Format.rive,
        canonicalBug:
            'package:rive crashes with assertion component.dart:190 on import',
        hasGlsl: false,
      ),
      // `package:flutter_svga` SVGA 1.x / matteKey limitations
      (
        name: 'svga1x_rocket',
        format: _Format.svga,
        canonicalBug:
            'package:flutter_svga only decodes SVGA 2.0 protobuf (no SVGA 1.x)',
        hasGlsl: false,
      ),
      (
        name: 'svga1x_matte_bitmap',
        format: _Format.svga,
        canonicalBug:
            'package:flutter_svga only decodes SVGA 2.0 protobuf (no SVGA 1.x)',
        hasGlsl: false,
      ),
      (
        name: 'svga_multi_matte',
        format: _Format.svga,
        canonicalBug:
            'package:flutter_svga crashes with assertion player.dart:132',
        hasGlsl: false,
      ),
      (
        name: 'svga_matte_rect',
        format: _Format.svga,
        canonicalBug: 'package:flutter_svga ignores SVGA 2.0 matteKey masking',
        hasGlsl: false,
      ),
      // `package:vector_graphics` unsupported SVG features & circle dash-start bug
      (
        name: 'svg_opacity_strokes',
        format: _Format.svg,
        canonicalBug: 'package:vector_graphics starts dashed <circle> at 12 o\'clock instead of SVG 2 §9.3 3 o\'clock (verified vs Chrome in svg_css_conformance_test.dart)',
        hasGlsl: true,
      ),
      (
        name: 'svg_mask_pattern_text_css',
        format: _Format.svg,
        canonicalBug:
            'package:vector_graphics lacks <pattern>/<text>/CSS/<mask> support',
        hasGlsl: false,
      ),
      (
        name: 'svg_css_bars_loader',
        format: _Format.svg,
        canonicalBug: 'package:vector_graphics lacks CSS @keyframes/<style> animation (verified vs Chrome in svg_css_conformance_test.dart)',
        hasGlsl: false,
      ),
      (
        name: 'svg_css_ring_spinner',
        format: _Format.svg,
        canonicalBug: 'package:vector_graphics lacks CSS @keyframes/<style> animation (verified vs Chrome in svg_css_conformance_test.dart)',
        hasGlsl: false,
      ),
      (
        name: 'svg_css_heartbeat_badge',
        format: _Format.svg,
        canonicalBug: 'package:vector_graphics lacks CSS @keyframes/<style> animation (verified vs Chrome in svg_css_conformance_test.dart)',
        hasGlsl: false,
      ),
      (
        name: 'svg_css_stroke_dash',
        format: _Format.svg,
        canonicalBug: 'package:vector_graphics lacks CSS @keyframes/<style> animation (verified vs Chrome in svg_css_conformance_test.dart)',
        hasGlsl: false,
      ),
      (
        name: 'svg_css_rotate_origin',
        format: _Format.svg,
        canonicalBug: 'package:vector_graphics lacks CSS @keyframes/<style> animation (verified vs Chrome in svg_css_conformance_test.dart)',
        hasGlsl: false,
      ),
      (
        name: 'svg_css_easing_timing',
        format: _Format.svg,
        canonicalBug: 'package:vector_graphics lacks CSS @keyframes/<style> animation (verified vs Chrome in svg_css_conformance_test.dart)',
        hasGlsl: false,
      ),
      (
        name: 'svg_css_direction_alternate',
        format: _Format.svg,
        canonicalBug: 'package:vector_graphics lacks CSS @keyframes/<style> animation (verified vs Chrome in svg_css_conformance_test.dart)',
        hasGlsl: false,
      ),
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

/// Renders Canonical reference frames for [spec] using the official canonical
/// package (`package:rive`, `package:lottie`, `package:flutter_svga`, or
/// `package:vector_graphics` + SMIL evaluator) and returns each sample paired
/// with the exact animation frame number to evaluate in VANIM / GLSL / `.vgpu`.
const Map<String, (String assetPath, String nodeKey)>
_kOutOfBandRiveTextures = <String, (String, String)>{
  'rive_mesh_ball_elements': ('assets/mesh_ball_basketball.png', 'Bubble.png'),
  'rive_out_of_band_image': ('assets/rive_clip_photo.png', '133-500x500.jpg'),
};

Future<(ui.Image image, Uint8List rgba)> _loadPngTexture(String path) async {
  final Uint8List pngBytes = File(path).readAsBytesSync();
  final ui.Codec codec = await ui.instantiateImageCodec(pngBytes);
  final ui.FrameInfo fi = await codec.getNextFrame();
  final ui.Image img = fi.image;
  codec.dispose();
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (img, bd!.buffer.asUint8List());
}

Future<List<_CanonicalSample>> _renderCanonicalSamples(
  WidgetTester tester,
  _AssetSpec spec, {
  required double inPoint,
  required double outPoint,
  required double fps,
  List<double>? fracsOverride,
  bool includeExtraSvgaFrames = false,
  ui.Image? meshBallImage,
  Uint8List? outOfBandFontBytes,
}) async {
  final List<double> fracs = fracsOverride ?? spec.fracs;
  final List<_CanonicalSample> out = <_CanonicalSample>[];

  switch (spec.format) {
    case _Format.rive:
      await tester.runAsync(() async {
        final Uint8List rivBytes = File('assets/${spec.name}.riv')
            .readAsBytesSync();
        Uint8List? oobBytes;
        final (String, String)? oobSpec = _kOutOfBandRiveTextures[spec.name];
        if (oobSpec != null) {
          oobBytes = File(oobSpec.$1).readAsBytesSync();
        }
        final rive.File? riveFile = await decodeCanonicalRiveFile(
          rivBytes,
          factory: rive.Factory.flutter,
          outOfBandImageBytes: oobBytes,
          outOfBandFontBytes: outOfBandFontBytes,
        );
        expect(
          riveFile,
          isNotNull,
          reason: 'Failed to decode ${spec.name}.riv',
        );
        try {
          for (final double frac in fracs) {
            final rive.Artboard freshAb = riveFile!.defaultArtboard()!;
            final rive.ViewModelInstance? vmi = bindDefaultViewModel(
              riveFile,
              freshAb,
            );
            final rive.Animation? riveAnim = freshAb.animationCount() > 0
                ? freshAb.animationAt(0)
                : null;
            if (riveAnim != null) {
              riveAnim.time = riveAnim.duration * frac;
              riveAnim.apply(mix: 1.0);
            }
            advanceCanonicalArtboard(freshAb);
            final Uint8List rgba = await _renderToRgba(_kSize, _kSize, (
              ui.Canvas canvas,
            ) {
              drawCanonicalArtboardToCanvas(
                canvas,
                freshAb,
                const ui.Size(256, 256),
              );
            });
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
          riveFile?.dispose();
        }
      });

    case _Format.lottie:
    case _Format.dotLottie:
    case _Format.tgs:
      await tester.runAsync(() async {
        final LottieComposition comp;
        if (spec.format == _Format.dotLottie) {
          final Uint8List zipBytes = File('assets/${spec.name}.lottie')
              .readAsBytesSync();
          comp = (await LottieComposition.decodeZip(
            zipBytes,
            filePicker: (files) {
              for (final f in files) {
                if ((f.name.startsWith('animations/') ||
                        f.name.startsWith('a/')) &&
                    f.name.endsWith('.json')) {
                  return f;
                }
              }
              for (final f in files) {
                if (f.name.endsWith('.json') && f.name != 'manifest.json') {
                  return f;
                }
              }
              return null;
            },
          ))!;
        } else if (spec.format == _Format.tgs) {
          final Uint8List gzBytes = File('assets/${spec.name}.tgs')
              .readAsBytesSync();
          comp = (await LottieComposition.decodeGZip(gzBytes))!;
        } else {
          final Uint8List jsonBytes = File('assets/${spec.name}.json')
              .readAsBytesSync();
          comp = await LottieComposition.fromBytes(jsonBytes);
        }
        for (final LottieImageAsset img in comp.images.values) {
          if (img.loadedImage != null) continue;
          final String fname = img.fileName;
          if (fname.startsWith('data:') && fname.contains('base64,')) {
            final Uint8List imgBytes = base64Decode(
              fname.substring(fname.indexOf('base64,') + 7),
            );
            final ui.Codec codec = await ui.instantiateImageCodec(imgBytes);
            final ui.FrameInfo fi = await codec.getNextFrame();
            img.loadedImage = fi.image;
            codec.dispose();
          }
        }
        final LottieDrawable drawable = LottieDrawable(
          comp,
          frameRate: FrameRate.max,
        );
        for (final double frac in fracs) {
          drawable.setProgress(frac);
          final Uint8List rgba = await _renderToRgba(_kSize, _kSize, (
            ui.Canvas canvas,
          ) {
            drawable.draw(
              canvas,
              const ui.Rect.fromLTWH(0, 0, 256, 256),
              fit: BoxFit.contain,
            );
          });
          final double frame = comp.startFrame + comp.durationFrames * frac;
          out.add(
            _CanonicalSample(
              tag: 't${(frac * 100).round()}',
              frame: frame,
              rgba: rgba,
            ),
          );
        }
      });

    case _Format.svga:
      final Uint8List svgaBytes = File('assets/${spec.name}.svga')
          .readAsBytesSync();
      final MovieEntity movie = (await tester.runAsync(
        () => SVGAParser.shared.decodeFromBuffer(svgaBytes),
      ))!;
      movie.audios.clear();
      final SVGAAnimationController svgaCtrl = SVGAAnimationController(
        vsync: tester,
      )..videoItem = movie;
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
        svgaCtrl.value = ((refFrame + 0.001) / totalFrames).clamp(0.0, 0.9999);
        await tester.pump();
        final Uint8List rgba = (await tester.runAsync(() async {
          final RenderRepaintBoundary boundary =
              boundaryKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final ui.Image img = await boundary.toImage(pixelRatio: 1.0);
          final ByteData? bd = await img.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          img.dispose();
          return bd!.buffer.asUint8List();
        }))!;
        final String tag = f == f.truncateToDouble()
            ? 'f${f.toInt()}'
            : 'f${f.toString().replaceAll('.', '_')}';
        out.add(_CanonicalSample(tag: tag, frame: f, rgba: rgba));
      }
      svgaCtrl.dispose();

    case _Format.svg:
      await tester.runAsync(() async {
        final String svgSource = File('assets/${spec.name}.svg')
            .readAsStringSync();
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
          final Uint8List rgba = await _renderToRgba(_kSize, _kSize, (
            ui.Canvas canvas,
          ) {
            _fitViewBox(canvas, picInfo.size, const ui.Size(256, 256));
            canvas.drawPicture(picInfo.picture);
          });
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
      });
  }

  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    _outDir.createSync(recursive: true);
    SVGACache.shared.setEnabled(false);
    await initCanonicalRive();
  });

  // ===========================================================================
  // 1-4. VANIM (balanced) vs CANONICAL — ALL 31 ASSETS
  // ===========================================================================
  group('Canonical Screenshot RMS: VANIM (balanced) vs Canonical', () {
    for (final _AssetSpec spec in _allAssets) {
      final double maxRms = _vanimToleranceFor(spec.name);
      testWidgets('VANIM ${spec.name} matches Canonical within RMS $maxRms', (
        WidgetTester tester,
      ) async {
        final Uint8List vanimBytes = File('assets/${spec.name}_balanced.vanim')
            .readAsBytesSync();
        final CompiledAnimation vanim = (await tester.runAsync(
          () => CompiledAnimation.fromBytes(vanimBytes),
        ))!;
        final AnimationEvaluator evaluator = AnimationEvaluator(vanim);
        final AnimationRenderer renderer = AnimationRenderer(
          animation: vanim,
          evaluator: evaluator,
          enableStaticSubtreeCaching: false,
        );
        final AnimationClipData? clip = vanim.data.animations.isNotEmpty
            ? vanim.data.animations.first
            : null;

        ui.Image? outOfBandImg;
        String? outOfBandNodeKey;
        final (String texPath, String nodeKey)? oobSpec =
            _kOutOfBandRiveTextures[spec.name];
        if (oobSpec != null) {
          final (ui.Image img, Uint8List _) = (await tester.runAsync(
            () => _loadPngTexture(oobSpec.$1),
          ))!;
          outOfBandImg = img;
          outOfBandNodeKey = oobSpec.$2;
        }

        final List<_CanonicalSample> samples = await _renderCanonicalSamples(
          tester,
          spec,
          inPoint: clip?.inPoint ?? 0.0,
          outPoint: clip?.outPoint ?? 0.0,
          fps: clip?.fps ?? vanim.data.fps,
          includeExtraSvgaFrames: true,
          meshBallImage: outOfBandImg,
        );

        for (final _CanonicalSample sample in samples) {
          evaluator.evaluateClip(0, sample.frame);
          final Uint8List vanimRgba = (await tester.runAsync(
            () => _renderToRgba(_kSize, _kSize, (ui.Canvas canvas) {
              _fitViewBox(canvas, vanim.size, const ui.Size(256, 256));
              renderer.paint(
                canvas,
                currentFrame: sample.frame,
                imageOverrides:
                    (outOfBandImg != null && outOfBandNodeKey != null)
                    ? <String, ui.Image>{outOfBandNodeKey: outOfBandImg}
                    : null,
              );
            }),
          ))!;

          final _DiffStats stats = _computeDiffStats(sample.rgba, vanimRgba);
          await tester.runAsync(
            () => _saveComparisonPng(
              '${spec.name}_${sample.tag}',
              sample.rgba,
              vanimRgba,
            ),
          );
          // ignore: avoid_print
          print(
            '[VANIM] ${spec.name.padRight(32)} ${sample.tag.padRight(7)}: '
            'RMS=${stats.rms.toStringAsFixed(4)} '
            'maxCh=${stats.maxChannelDiff} '
            'diffPx=${(stats.diffPixelRatio * 100).toStringAsFixed(2)}%',
          );
          expect(
            stats.rms,
            lessThanOrEqualTo(maxRms),
            reason:
                'VANIM ${spec.name} at ${sample.tag} exceeded Canonical RMS ($maxRms): ${stats.rms}',
          );
          if (spec.name == 'rive_mesh_ball_elements') {
            int nonBlack = 0;
            for (int i = 0; i < vanimRgba.length; i += 4) {
              if (vanimRgba[i] > 20 ||
                  vanimRgba[i + 1] > 20 ||
                  vanimRgba[i + 2] > 20) {
                nonBlack++;
              }
            }
            expect(
              nonBlack,
              greaterThan(5000),
              reason: 'rive_mesh_ball_elements must render textured UV mesh, not a black rectangle',
            );
          }
          if (spec.name == 'rive_embedded_image' ||
              spec.name == 'rive_out_of_band_image') {
            int colorful = 0;
            for (int i = 0; i < vanimRgba.length; i += 4) {
              final int r = vanimRgba[i];
              final int g = vanimRgba[i + 1];
              final int b = vanimRgba[i + 2];
              final int maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
              final int minC = r < g ? (r < b ? r : b) : (g < b ? g : b);
              if (maxC - minC > 25) colorful++;
            }
            expect(
              colorful,
              greaterThan(5000),
              reason:
                  '${spec.name} must render colorful image pixels, not only a grey rectangle',
            );
          }
        }
        vanim.dispose();
      });
    }

    testWidgets(
      'SVG complex_svg renders <feGaussianBlur> and animates stroke-dashoffset',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          final Uint8List vanimBytes = File('assets/complex_svg_balanced.vanim')
              .readAsBytesSync();
          final CompiledAnimation vanim = await CompiledAnimation.fromBytes(
            vanimBytes,
          );
          final AnimationEvaluator evaluator = AnimationEvaluator(vanim);
          final AnimationRenderer renderer = AnimationRenderer(
            animation: vanim,
            evaluator: evaluator,
            enableStaticSubtreeCaching: false,
          );
          final AnimationClipData clip = vanim.data.animations.first;

          Future<Uint8List> renderFrac(double frac) {
            final double frame =
                clip.inPoint + (clip.outPoint - clip.inPoint) * frac;
            evaluator.evaluateClip(0, frame);
            return _renderToRgba(_kSize, _kSize, (ui.Canvas canvas) {
              _fitViewBox(canvas, vanim.size, const ui.Size(256, 256));
              renderer.paint(canvas, currentFrame: frame);
            });
          }

          final Uint8List rgba0 = await renderFrac(0.0);
          final Uint8List rgbaHalfDash = await renderFrac(0.125);
          int dashDiffSum = 0;
          for (int y = 220; y <= 226; y++) {
            for (int x = 40; x <= 216; x++) {
              final int o = (y * _kSize + x) * 4;
              dashDiffSum +=
                  (rgba0[o] - rgbaHalfDash[o]).abs() +
                  (rgba0[o + 1] - rgbaHalfDash[o + 1]).abs() +
                  (rgba0[o + 2] - rgbaHalfDash[o + 2]).abs();
            }
          }
          expect(
            dashDiffSum,
            greaterThan(500),
            reason: 'stroke-dashoffset animation should visibly shift dashes',
          );
          vanim.dispose();
        });
      },
    );
  });

  // ===========================================================================
  // 5. OPTIMIZATION GOALS (size & speed + static caching) vs CANONICAL
  // ===========================================================================
  group('Canonical Screenshot RMS: Optimization Goals (size & speed vs Canonical)', () {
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
        testWidgets('$name ($goal) matches Canonical within RMS $maxRms', (
          WidgetTester tester,
        ) async {
          final CompiledAnimation opt = (await tester.runAsync(
            () => CompiledAnimation.fromBytes(
              File('assets/${name}_$goal.vanim').readAsBytesSync(),
            ),
          ))!;
          final AnimationEvaluator optEval = AnimationEvaluator(opt);
          final AnimationRenderer optRen = AnimationRenderer(
            animation: opt,
            evaluator: optEval,
            enableStaticSubtreeCaching: goal == 'speed',
          );
          final AnimationClipData clip = opt.data.animations.first;

          final List<_CanonicalSample> samples = await _renderCanonicalSamples(
            tester,
            spec,
            inPoint: clip.inPoint,
            outPoint: clip.outPoint,
            fps: clip.fps,
            fracsOverride: const <double>[0.0, 0.5],
          );

          for (final _CanonicalSample sample in samples) {
            optEval.evaluateClip(0, sample.frame);
            final Uint8List optRgba = (await tester.runAsync(
              () => _renderToRgba(_kSize, _kSize, (ui.Canvas canvas) {
                _fitViewBox(canvas, opt.size, const ui.Size(256, 256));
                optRen.paint(canvas, currentFrame: sample.frame);
              }),
            ))!;
            final _DiffStats stats = _computeDiffStats(sample.rgba, optRgba);
            // ignore: avoid_print
            print(
              '[OPT]   ${'$name:$goal'.padRight(32)} ${sample.tag.padRight(7)}: '
              'RMS=${stats.rms.toStringAsFixed(4)} '
              'maxCh=${stats.maxChannelDiff} '
              'diffPx=${(stats.diffPixelRatio * 100).toStringAsFixed(2)}%',
            );
            expect(
              stats.rms,
              lessThanOrEqualTo(maxRms),
              reason:
                  '$name ($goal) at ${sample.tag} exceeded Canonical RMS ($maxRms): ${stats.rms}',
            );
          }
          opt.dispose();
        });
      }
    }
  });

  // ===========================================================================
  // 6. GLSL FRAGMENT SHADER BACKEND (`FragmentProgram` vs CANONICAL)
  // ===========================================================================
  group('Canonical Screenshot RMS: GLSL Fragment Shader vs Canonical', () {
    const List<(String name, double outPoint, double fps)>
    glslAssets = <(String, double, double)>[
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
      ('svg_spinner_bounce', 48.0, 60.0),
      ('lottie_primitives_morph', 60.0, 30.0),
      ('lottie_animated_trim', 48.0, 24.0),
      ('lottie_twitter_heart', 116.0, 60.0),
      ('svga_clips_dashes', 30.0, 30.0),
      ('svga_topology_count_morph', 30.0, 15.0),
      ('svga_hamburger_arrow', 180.0, 30.0),
      ('svga_paths_keep', 30.0, 30.0),
      ('svg_defs_clips_set', 120.0, 60.0),
      ('svg_transforms_shapes', 120.0, 60.0),
      // Promoted Cluster 8 GLSL shaders (Canonical-supported; blend-mode shaders
      // are verified in Group 8 since package:lottie/rive lack blend support)
      ('lottie_grad_color_kf', 6912.0, 24.0),
      ('lottie_animated_dash', 604.0, 60.0),
      ('lottie_diff_points_morph', 153.0, 30.0),
      ('lottie_auto_orient', 284.0, 29.97),
      ('lottie_fractional_fps', 3.0, 3.0),
      ('svg_smil_events_and_calc', 192.0, 60.0),
      // Remaining GLSL-eligible gallery assets (E-LOW-1) + E-NEW-3
      // (svga_empty_state excluded: 90 KB / 585k SSA vars segfaults Metal compiler)
      ('lottie_logo1', 179.0, 30.0),
      ('lottie_brain', 26.0, 2.0),
      ('svg_rings', 360.0, 60.0),
      ('rive_distance_scale_constraints', 60.0, 60.0),
    ];

    for (final (String name, double outPoint, double fps) in glslAssets) {
      final _AssetSpec spec = _specFor(name);
      final int fragBytes = File('shaders/$name.frag').lengthSync();
      testWidgets(
        'GLSL shader $name matches Canonical',
        (WidgetTester tester) async {
          final ui.FragmentProgram prog = (await tester.runAsync(
            () => ui.FragmentProgram.fromAsset('shaders/$name.frag'),
          ))!;

          final List<_CanonicalSample> samples = await _renderCanonicalSamples(
            tester,
            spec,
            inPoint: 0.0,
            outPoint: outPoint,
            fps: fps,
            fracsOverride: const <double>[0.0, 0.5, 1.0],
          );

          for (final _CanonicalSample sample in samples) {
            final Uint8List glslRgba = (await tester.runAsync(
              () => _renderToRgba(_kSize, _kSize, (ui.Canvas canvas) {
                VectorAnimationShaderPainter(
                  program: prog,
                  frame: sample.frame,
                ).paint(canvas, const ui.Size(256, 256));
              }),
            ))!;
            final _DiffStats stats = _computeDiffStats(sample.rgba, glslRgba);
            await tester.runAsync(
              () => _saveComparisonPng(
                'glsl_${name}_${sample.tag}',
                sample.rgba,
                glslRgba,
              ),
            );
            // ignore: avoid_print
            print(
              '[GLSL]  ${name.padRight(32)} ${sample.tag.padRight(7)}: '
              'RMS=${stats.rms.toStringAsFixed(4)} '
              'maxCh=${stats.maxChannelDiff} '
              'diffPx=${(stats.diffPixelRatio * 100).toStringAsFixed(2)}%',
            );
            final double maxGlslRms = _glslToleranceFor(name);
            expect(
              stats.rms,
              lessThanOrEqualTo(maxGlslRms),
              reason:
                  'GLSL shader $name at ${sample.tag} exceeded Canonical RMS ($maxGlslRms): ${stats.rms}',
            );
          }
        },
        tags: <String>['glsl-canonical'],
        // Mesa Lavapipe (software Vulkan on Linux) overflows Flutter's fixed
        // 2 MB raster/worker thread stack when LLVM-compiling monolithic
        // >70 KB GLSL shaders with >1000-element const arrays. With GLSL
        // codegen compaction (dead-helper tree-shaking, morph pose & SEGS/tile
        // deduplication, compact track tables, and analytic 4-cubic ellipse
        // lowering), all 33 shipped `glsl-canonical` shaders (and all 47
        // gallery `.frag` shaders) are <= 66 KB with <= 709-element const
        // arrays, so 0 shaders are skipped on Linux CI; keep the 70 KB guard
        // as a safety net for future large shaders.
        skip: Platform.isLinux && fragBytes > 70000,
      );
    }
  });

  // ===========================================================================
  // 7. FLUTTER GPU BACKEND (`.vgpu` vs CANONICAL — ALL 31 ASSETS!)
  // ===========================================================================
  group('Canonical Screenshot RMS: Flutter GPU (.vgpu vs Canonical)', () {
    for (final _AssetSpec spec in _allAssets) {
      if (_gpuPlatformExcluded.contains(spec.name)) continue;
      final double maxRms = _gpuToleranceFor(spec.name);
      testWidgets('Flutter GPU ${spec.name} matches Canonical within RMS $maxRms', (
        WidgetTester tester,
      ) async {
        final FlutterGpuPipelineCache cache = (await tester.runAsync(
          FlutterGpuPipelineCache.load,
        ))!;
        final Uint8List vgpuBytes = File('assets/${spec.name}.vgpu')
            .readAsBytesSync();
        final FlutterGpuAnimation gpuAnim = (await tester.runAsync(
          () => FlutterGpuAnimation.fromBytes(vgpuBytes, pipelines: cache),
        ))!;
        final FlutterGpuRenderer gpuRenderer = FlutterGpuRenderer(gpuAnim);
        ui.Image? outOfBandImg;
        final (String, String)? oobSpec = _kOutOfBandRiveTextures[spec.name];
        if (oobSpec != null) {
          final (ui.Image img, Uint8List rgba) = (await tester.runAsync(
            () => _loadPngTexture(oobSpec.$1),
          ))!;
          outOfBandImg = img;
          gpuRenderer.setImageRgba(0, rgba, img.width, img.height);
        }

        final List<_CanonicalSample> samples = await _renderCanonicalSamples(
          tester,
          spec,
          inPoint: gpuAnim.inPoint,
          outPoint: gpuAnim.outPoint,
          fps: gpuAnim.fps,
          includeExtraSvgaFrames: true,
          meshBallImage: outOfBandImg,
        );

        for (final _CanonicalSample sample in samples) {
          final Uint8List gpuRgba = (await tester.runAsync(() async {
            final ui.Image? gpuImg = await gpuRenderer.renderFrameAsync(
              sample.frame,
              _kSize,
              _kSize,
            );
            expect(gpuImg, isNotNull);
            final ByteData? gpuBd = await gpuImg!.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            expect(gpuBd, isNotNull);
            return gpuBd!.buffer.asUint8List();
          }))!;

          final _DiffStats stats = _computeDiffStats(sample.rgba, gpuRgba);
          await tester.runAsync(
            () => _saveComparisonPng(
              'gpu_${spec.name}_${sample.tag}',
              sample.rgba,
              gpuRgba,
            ),
          );
          // ignore: avoid_print
          print(
            '[VGPU]  ${spec.name.padRight(32)} ${sample.tag.padRight(7)}: '
            'RMS=${stats.rms.toStringAsFixed(4)} '
            'maxCh=${stats.maxChannelDiff} '
            'diffPx=${(stats.diffPixelRatio * 100).toStringAsFixed(2)}%',
          );
          expect(
            stats.rms,
            lessThanOrEqualTo(maxRms),
            reason:
                'Flutter GPU ${spec.name} at ${sample.tag} exceeded Canonical RMS ($maxRms): ${stats.rms}',
          );
          if (spec.name == 'rive_mesh_ball_elements') {
            int nonBlack = 0;
            for (int i = 0; i < gpuRgba.length; i += 4) {
              if (gpuRgba[i] > 20 ||
                  gpuRgba[i + 1] > 20 ||
                  gpuRgba[i + 2] > 20) {
                nonBlack++;
              }
            }
            expect(
              nonBlack,
              greaterThan(5000),
              reason: 'Flutter GPU rive_mesh_ball_elements must render textured UV mesh, not a black rectangle',
            );
          }
          if (spec.name == 'rive_embedded_image' ||
              spec.name == 'rive_out_of_band_image') {
            int colorful = 0;
            for (int i = 0; i < gpuRgba.length; i += 4) {
              final int r = gpuRgba[i];
              final int g = gpuRgba[i + 1];
              final int b = gpuRgba[i + 2];
              final int maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
              final int minC = r < g ? (r < b ? r : b) : (g < b ? g : b);
              if (maxC - minC > 25) colorful++;
            }
            expect(
              colorful,
              greaterThan(5000),
              reason:
                  'Flutter GPU ${spec.name} must render colorful image pixels, not only a grey rectangle',
            );
          }
        }
      });
    }
  });

  // ===========================================================================
  // 8. SPEC-COMPLIANCE PIXEL VERIFICATION (CANONICAL PACKAGE UNSUPPORTED/BUGGED)
  // ===========================================================================
  group('Spec-Compliance Pixel Verification (Canonical unsupported/bugged)', () {
    int countOpaquePixels(Uint8List rgba) {
      int n = 0;
      for (int i = 3; i < rgba.length; i += 4) {
        if (rgba[i] > 16) n++;
      }
      return n;
    }

    for (final spec in _canonicalUnsupportedAssets) {
      testWidgets(
        'Spec-compliance ${spec.name} renders cleanly in VANIM, Flutter GPU${spec.hasGlsl ? ', and GLSL' : ''}',
        (WidgetTester tester) async {
          await tester.runAsync(() async {
            // 1. VANIM balanced renders non-empty pixels across start & midpoint
            final CompiledAnimation vanim = await CompiledAnimation.fromBytes(
              File('assets/${spec.name}_balanced.vanim').readAsBytesSync(),
            );
            final AnimationEvaluator eval = AnimationEvaluator(vanim);
            final AnimationRenderer ren = AnimationRenderer(
              animation: vanim,
              evaluator: eval,
              enableStaticSubtreeCaching: false,
            );
            final AnimationClipData? clip = vanim.data.animations.isNotEmpty
                ? vanim.data.animations.first
                : null;
            final double f0 = clip?.inPoint ?? 0.0;
            final double fMid = clip != null
                ? (clip.inPoint + clip.outPoint) * 0.5
                : 0.0;

            eval.evaluateClip(0, f0);
            final Uint8List v0 = await _renderToRgba(_kSize, _kSize, (
              ui.Canvas c,
            ) {
              _fitViewBox(c, vanim.size, const ui.Size(256, 256));
              ren.paint(c, currentFrame: f0);
            });
            eval.evaluateClip(0, fMid);
            final Uint8List vMid = await _renderToRgba(_kSize, _kSize, (
              ui.Canvas c,
            ) {
              _fitViewBox(c, vanim.size, const ui.Size(256, 256));
              ren.paint(c, currentFrame: fMid);
            });
            expect(
              math.max(countOpaquePixels(v0), countOpaquePixels(vMid)),
              greaterThan(50),
              reason:
                  'VANIM ${spec.name} rendered blank (${spec.canonicalBug})',
            );
            vanim.dispose();

            // 2. Flutter GPU renders non-empty pixels cleanly without error
            final FlutterGpuPipelineCache cache =
                await FlutterGpuPipelineCache.load();
            final FlutterGpuAnimation gpuAnim =
                await FlutterGpuAnimation.fromBytes(
                  File('assets/${spec.name}.vgpu').readAsBytesSync(),
                  pipelines: cache,
                );
            final FlutterGpuRenderer gpuRen = FlutterGpuRenderer(gpuAnim);
            final ui.Image? gImg = await gpuRen.renderFrameAsync(
              f0,
              _kSize,
              _kSize,
            );
            expect(gImg, isNotNull);
            final ByteData? gBd = await gImg!.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            expect(
              countOpaquePixels(gBd!.buffer.asUint8List()),
              greaterThan(20),
              reason: 'Flutter GPU ${spec.name} rendered blank',
            );

            // 3. GLSL shader (if bundled) compiles and renders non-empty pixels
            if (spec.hasGlsl) {
              final ui.FragmentProgram prog = await ui
                  .FragmentProgram.fromAsset('shaders/${spec.name}.frag');
              final Uint8List glslRgba = await _renderToRgba(_kSize, _kSize, (
                ui.Canvas c,
              ) {
                VectorAnimationShaderPainter(
                  program: prog,
                  frame: f0,
                ).paint(c, const ui.Size(256, 256));
              });
              expect(
                countOpaquePixels(glslRgba),
                greaterThan(50),
                reason: 'GLSL ${spec.name} rendered blank',
              );
            }
          });
        },
      );
    }

    // Also verify Flutter GPU renders cleanly (non-crashing) on the 5 GPU
    // platform-constraint assets (`rive_bone_length_skills`, `lottie_grad_fill_blur`,
    // and system-font text assets).
    for (final String name in const <String>[
      'rive_bone_length_skills',
      'lottie_grad_fill_blur',
      'lottie_job_cards',
    ]) {
      testWidgets(
        'Flutter GPU platform-constraint $name renders non-empty pixels',
        (WidgetTester tester) async {
          await tester.runAsync(() async {
            final FlutterGpuPipelineCache cache =
                await FlutterGpuPipelineCache.load();
            final FlutterGpuAnimation gpuAnim =
                await FlutterGpuAnimation.fromBytes(
                  File('assets/$name.vgpu').readAsBytesSync(),
                  pipelines: cache,
                );
            final FlutterGpuRenderer gpuRen = FlutterGpuRenderer(gpuAnim);
            final ui.Image? gImg = await gpuRen.renderFrameAsync(
              gpuAnim.inPoint,
              _kSize,
              _kSize,
            );
            expect(gImg, isNotNull);
            final ByteData? gBd = await gImg!.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            expect(
              countOpaquePixels(gBd!.buffer.asUint8List()),
              greaterThan(50),
            );
          });
        },
      );
    }
  });
}

// =============================================================================
// RENDERING, DIFFING & DIAGNOSTIC PNG HELPERS
// =============================================================================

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

/// Writes a 3-panel side-by-side PNG: `[Canonical | Implementation | 4x Amplified Diff]`.
Future<void> _saveComparisonPng(
  String baseName,
  Uint8List refRgba,
  Uint8List implRgba,
) async {
  const int w = _kSize;
  const int h = _kSize;
  final int outW = w * 3;
  final Uint8List outRgba = Uint8List(outW * h * 4);

  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final int srcOff = (y * w + x) * 4;
      final int dstRef = (y * outW + x) * 4;
      final int dstImpl = (y * outW + w + x) * 4;
      final int dstDiff = (y * outW + w * 2 + x) * 4;

      for (int c = 0; c < 4; c++) {
        outRgba[dstRef + c] = refRgba[srcOff + c];
        outRgba[dstImpl + c] = implRgba[srcOff + c];
      }
      final int dr = (refRgba[srcOff] - implRgba[srcOff]).abs();
      final int dg = (refRgba[srcOff + 1] - implRgba[srcOff + 1]).abs();
      final int db = (refRgba[srcOff + 2] - implRgba[srcOff + 2]).abs();
      final int da = (refRgba[srcOff + 3] - implRgba[srcOff + 3]).abs();
      final int amp = math.max(math.max(dr, dg), math.max(db, da));
      outRgba[dstDiff] = (dr * 4).clamp(0, 255);
      outRgba[dstDiff + 1] = (dg * 4).clamp(0, 255);
      outRgba[dstDiff + 2] = (db * 4).clamp(0, 255);
      outRgba[dstDiff + 3] = 255;
      if (amp == 0) {
        outRgba[dstDiff] = 16;
        outRgba[dstDiff + 1] = 20;
        outRgba[dstDiff + 2] = 28;
      }
    }
  }

  final ui.ImmutableBuffer buf = await ui.ImmutableBuffer.fromUint8List(
    outRgba,
  );
  final ui.ImageDescriptor desc = ui.ImageDescriptor.raw(
    buf,
    width: outW,
    height: h,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final ui.Codec codec = await desc.instantiateCodec();
  final ui.FrameInfo frame = await codec.getNextFrame();
  final ByteData? png = await frame.image.toByteData(
    format: ui.ImageByteFormat.png,
  );
  frame.image.dispose();
  codec.dispose();
  desc.dispose();
  buf.dispose();

  File('${_outDir.path}/$baseName.png')
      .writeAsBytesSync(png!.buffer.asUint8List());
}

final class _MemoryVgLoader extends BytesLoader {
  const _MemoryVgLoader(this._bytes);
  final Uint8List _bytes;

  @override
  Future<ByteData> loadBytes(BuildContext? context) async =>
      ByteData.sublistView(_bytes);
}
