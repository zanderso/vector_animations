// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_animations_compiler/vector_animations_compiler.dart';

/// Generates and copies a comprehensive multi-example test suite covering all
/// 4 input formats (5 Rive `.riv`, 4 Lottie `.json`, 4 SVGA 2.0 `.svga`, and
/// 4 Animated SVG SMIL `.svg` = 17 total assets) and compiles every input into
/// Size, Balanced, Speed, and Unoptimized `.vanim` binaries.
void main() {
  final Directory assetsDir = Directory('assets')..createSync(recursive: true);

  // ---------------------------------------------------------------------------
  // 1. Authentic Production Rive (.riv) Assets (from pub cache)
  // ---------------------------------------------------------------------------
  final String home = Platform.environment['HOME'] ?? '/Users/zra';
  final String riveAssetsRoot =
      '$home/.pub-cache/hosted/pub.dev/rive-0.13.20/example/assets';

  final Map<String, String> riveFiles = <String, String>{
    'vehicles': 'vehicles.riv',
    'rive_rocket': 'rocket.riv',
    'rive_liquid_download': 'liquid_download.riv',
    'rive_rating': 'rating_animation.riv',
    'rive_solo': 'solo_test.riv',
    'rive_off_road_car': 'off_road_car.riv',
    'rive_little_machine': 'little_machine.riv',
  };

  final Map<String, (Uint8List, InputAnimationFormat)> inputs =
      <String, (Uint8List, InputAnimationFormat)>{};

  for (final MapEntry<String, String> e in riveFiles.entries) {
    final Uint8List raw = File('$riveAssetsRoot/${e.value}').readAsBytesSync();
    File('${assetsDir.path}/${e.key}.riv').writeAsBytesSync(raw);
    inputs[e.key] = (raw, InputAnimationFormat.rive);
  }

  // Real-world web stress-test + adversarial + Task 1 expanded corpus assets
  const Map<String, (String ext, InputAnimationFormat fmt)>
  webStressAssets = <String, (String, InputAnimationFormat)>{
    'rive_adversarial_clips_vertices': ('riv', InputAnimationFormat.rive),
    'rive_centaur': ('riv', InputAnimationFormat.rive),
    'rive_skins_demo': ('riv', InputAnimationFormat.rive),
    'rive_url_event_button': ('riv', InputAnimationFormat.rive),
    'lottie_logo1': ('json', InputAnimationFormat.lottieJson),
    'lottie_pin_jump': ('json', InputAnimationFormat.lottieJson),
    'lottie_happy2016': ('json', InputAnimationFormat.lottieJson),
    'lottie_adversarial_edge_cases': ('json', InputAnimationFormat.lottieJson),
    'lottie_nested_paints': ('json', InputAnimationFormat.lottieJson),
    'lottie_2parents_matte': ('json', InputAnimationFormat.lottieJson),
    'lottie_ellipse_direction': ('json', InputAnimationFormat.lottieJson),
    'lottie_animated_trim': ('json', InputAnimationFormat.lottieJson),
    'lottie_twitter_heart': ('json', InputAnimationFormat.lottieJson),
    'lottie_bouncing_ball': ('json', InputAnimationFormat.lottieJson),
    'lottie_brain': ('json', InputAnimationFormat.lottieJson),
    'lottie_tent': ('json', InputAnimationFormat.lottieJson),
    'lottie_job_cards': ('json', InputAnimationFormat.lottieJson),
    'svga_pin_jump': ('svga', InputAnimationFormat.svga),
    'svga_empty_state': ('svga', InputAnimationFormat.svga),
    'svga_posche': ('svga', InputAnimationFormat.svga),
    'svga_topology_count_morph': ('svga', InputAnimationFormat.svga),
    'svga_angel': ('svga', InputAnimationFormat.svga),
    'svga_heartbeat': ('svga', InputAnimationFormat.svga),
    'svga_hamburger_arrow': ('svga', InputAnimationFormat.svga),
    'svga_audio_biling': ('svga', InputAnimationFormat.svga),
    'svg_ball_triangle': ('svg', InputAnimationFormat.svg),
    'svg_clock': ('svg', InputAnimationFormat.svg),
    'svg_additive_clips_begin': ('svg', InputAnimationFormat.svg),
    'svg_rings': ('svg', InputAnimationFormat.svg),
    'svg_hearts': ('svg', InputAnimationFormat.svg),
    'svg_spinner_12dots': ('svg', InputAnimationFormat.svg),
    'svg_spinner_bounce': ('svg', InputAnimationFormat.svg),
    // Cluster 8 promoted test_corpus assets (E-PROM-1 through E-PROM-17)
    'dotlottie_v2_multi_themes': ('lottie', InputAnimationFormat.dotLottie),
    'dotlottie_v2_image': ('lottie', InputAnimationFormat.dotLottie),
    'dotlottie_cat': ('lottie', InputAnimationFormat.dotLottie),
    'tgs_lightning_bug': ('tgs', InputAnimationFormat.tgs),
    'svga1x_rocket': ('svga', InputAnimationFormat.svga),
    'svga1x_matte_bitmap': ('svga', InputAnimationFormat.svga),
    'lottie_grad_color_kf': ('json', InputAnimationFormat.lottieJson),
    'lottie_grad_opacity_stops': ('json', InputAnimationFormat.lottieJson),
    'lottie_animated_dash': ('json', InputAnimationFormat.lottieJson),
    'lottie_glyph_chars': ('json', InputAnimationFormat.lottieJson),
    'lottie_centered_text': ('json', InputAnimationFormat.lottieJson),
    'lottie_box_text': ('json', InputAnimationFormat.lottieJson),
    'lottie_offset_zigzag_pucker': ('json', InputAnimationFormat.lottieJson),
    'lottie_merge_paths_battery': ('json', InputAnimationFormat.lottieJson),
    'lottie_animated_mask': ('json', InputAnimationFormat.lottieJson),
    'lottie_animated_shadow': ('json', InputAnimationFormat.lottieJson),
    'lottie_fill_blur': ('json', InputAnimationFormat.lottieJson),
    'lottie_grad_fill_blur': ('json', InputAnimationFormat.lottieJson),
    'lottie_fill_overlay_bell': ('json', InputAnimationFormat.lottieJson),
    'lottie_tint_truecosmos': ('json', InputAnimationFormat.lottieJson),
    'lottie_luma_matte_blend': ('json', InputAnimationFormat.lottieJson),
    'lottie_inverted_matte': ('json', InputAnimationFormat.lottieJson),
    'lottie_blend_darken': ('json', InputAnimationFormat.lottieJson),
    'lottie_blend_lighten': ('json', InputAnimationFormat.lottieJson),
    'lottie_blend_color_dodge': ('json', InputAnimationFormat.lottieJson),
    'lottie_blend_color_burn': ('json', InputAnimationFormat.lottieJson),
    'lottie_blend_hard_light': ('json', InputAnimationFormat.lottieJson),
    'lottie_blend_difference': ('json', InputAnimationFormat.lottieJson),
    'lottie_blend_exclusion': ('json', InputAnimationFormat.lottieJson),
    'lottie_blend_hue': ('json', InputAnimationFormat.lottieJson),
    'lottie_blend_saturation': ('json', InputAnimationFormat.lottieJson),
    'lottie_blend_color': ('json', InputAnimationFormat.lottieJson),
    'lottie_blend_luminosity': ('json', InputAnimationFormat.lottieJson),
    'rive_additive_blend': ('riv', InputAnimationFormat.rive),
    'lottie_diff_points_morph': ('json', InputAnimationFormat.lottieJson),
    'lottie_auto_orient': ('json', InputAnimationFormat.lottieJson),
    'lottie_bounce_easings': ('json', InputAnimationFormat.lottieJson),
    'lottie_time_stretch_envelope': ('json', InputAnimationFormat.lottieJson),
    'lottie_fractional_fps': ('json', InputAnimationFormat.lottieJson),
    'lottie_rounded_corners': ('json', InputAnimationFormat.lottieJson),
    'lottie_repeater_offset': ('json', InputAnimationFormat.lottieJson),
    'lottie_star_skew': ('json', InputAnimationFormat.lottieJson),
    'rive_nested_inputs': ('riv', InputAnimationFormat.rive),
    'rive_nested_electrified_btn': ('riv', InputAnimationFormat.rive),
    'rive_mesh_ball_elements': ('riv', InputAnimationFormat.rive),
    'rive_embedded_image': ('riv', InputAnimationFormat.rive),
    'rive_out_of_band_image': ('riv', InputAnimationFormat.rive),
    'rive_joystick_coyote': ('riv', InputAnimationFormat.rive),
    'rive_joystick_rewards': ('riv', InputAnimationFormat.rive),
    'rive_bone_length_skills': ('riv', InputAnimationFormat.rive),
    'svga_multi_matte': ('svga', InputAnimationFormat.svga),
    'svga_matte_rect': ('svga', InputAnimationFormat.svga),
    'svga_walkthrough_dashed': ('svga', InputAnimationFormat.svga),
    'svg_mask_pattern_text_css': ('svg', InputAnimationFormat.svg),
    'svg_smil_events_and_calc': ('svg', InputAnimationFormat.svg),
    'svg_css_bars_loader': ('svg', InputAnimationFormat.svg),
    'svg_css_ring_spinner': ('svg', InputAnimationFormat.svg),
    'svg_css_heartbeat_badge': ('svg', InputAnimationFormat.svg),
    'svg_css_stroke_dash': ('svg', InputAnimationFormat.svg),
    'svg_css_rotate_origin': ('svg', InputAnimationFormat.svg),
    'svg_css_easing_timing': ('svg', InputAnimationFormat.svg),
    'svg_css_direction_alternate': ('svg', InputAnimationFormat.svg),
    // Wave 5 authored cross-backend showcase fixtures (E-NEW-2, E-NEW-3, E-NEW-5)
    'lottie_luma_inv_colormatrix': ('json', InputAnimationFormat.lottieJson),
    'rive_distance_scale_constraints': ('riv', InputAnimationFormat.rive),
    'lottie_anim_repeater_star': ('json', InputAnimationFormat.lottieJson),
  };
  for (final MapEntry<String, (String, InputAnimationFormat)> e
      in webStressAssets.entries) {
    final File f = File('${assetsDir.path}/${e.key}.${e.value.$1}');
    if (f.existsSync()) {
      inputs[e.key] = (f.readAsBytesSync(), e.value.$2);
    }
  }

  // Also discover all Rive Marketplace showcase assets (`assets/rive_mp_*.riv`)
  // so running `tool/generate_assets.dart` refreshes 100% of catalog binaries.
  final List<File> mpRivFiles =
      assetsDir
          .listSync()
          .whereType<File>()
          .where(
            (File f) =>
                f.uri.pathSegments.last.startsWith('rive_mp_') &&
                f.path.endsWith('.riv'),
          )
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));
  for (final File f in mpRivFiles) {
    final String name = f.uri.pathSegments.last;
    final String key = name.substring(0, name.length - '.riv'.length);
    inputs.putIfAbsent(
      key,
      () => (f.readAsBytesSync(), InputAnimationFormat.rive),
    );
  }

  // ---------------------------------------------------------------------------
  // 2. Lottie JSON Assets (4 feature-diverse examples)
  // ---------------------------------------------------------------------------
  final Map<String, String> lottieAssets = <String, String>{
    'complex_lottie': _buildLottieOrbital(),
    'lottie_mattes_masks': _buildLottieMattesAndMasks(),
    'lottie_strokes_dashes': _buildLottieStrokesAndDashes(),
    'lottie_primitives_morph': _buildLottiePrimitivesAndMorph(),
  };
  for (final MapEntry<String, String> e in lottieAssets.entries) {
    final Uint8List raw = Uint8List.fromList(utf8.encode(e.value));
    File('${assetsDir.path}/${e.key}.json').writeAsBytesSync(raw);
    inputs[e.key] = (raw, InputAnimationFormat.lottieJson);
  }

  // ---------------------------------------------------------------------------
  // 3. SVGA 2.0 Binary Assets (4 feature-diverse examples)
  // ---------------------------------------------------------------------------
  final Map<String, Uint8List> svgaAssets = <String, Uint8List>{
    'complex_svga': _buildSvgaOrbital(),
    'svga_clips_dashes': _buildSvgaClipsAndDashes(),
    'svga_bitmaps_mixed': _buildSvgaBitmapsMixed(),
    'svga_paths_keep': _buildSvgaPathsKeep(),
  };
  for (final MapEntry<String, Uint8List> e in svgaAssets.entries) {
    File('${assetsDir.path}/${e.key}.svga').writeAsBytesSync(e.value);
    inputs[e.key] = (e.value, InputAnimationFormat.svga);
  }

  // ---------------------------------------------------------------------------
  // 4. Animated SVG (SMIL) Assets (4 feature-diverse examples)
  // ---------------------------------------------------------------------------
  final Map<String, String> svgAssets = <String, String>{
    'complex_svg': _buildSvgRadar(),
    'svg_transforms_shapes': _buildSvgTransformsAndShapes(),
    'svg_defs_clips_set': _buildSvgDefsClipsAndSet(),
    'svg_opacity_strokes': _buildSvgOpacityAndStrokes(),
  };
  for (final MapEntry<String, String> e in svgAssets.entries) {
    final Uint8List raw = Uint8List.fromList(utf8.encode(e.value));
    File('${assetsDir.path}/${e.key}.svg').writeAsBytesSync(raw);
    inputs[e.key] = (raw, InputAnimationFormat.svg);
  }

  // ---------------------------------------------------------------------------
  // Compile all 17 assets across all optimization goals
  // ---------------------------------------------------------------------------
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  for (final MapEntry<String, (Uint8List, InputAnimationFormat)> e
      in inputs.entries) {
    final (Uint8List raw, InputAnimationFormat fmt) = e.value;
    stdout.writeln('=== ${e.key} (${fmt.name}, raw=${raw.length} B) ===');
    for (final OptimizationGoal goal in OptimizationGoal.values) {
      final CompilationResult res = compiler.compileBytes(
        raw,
        format: fmt,
        goal: goal,
      );
      final String outPath = '${assetsDir.path}/${e.key}_${goal.name}.vanim';
      File(outPath).writeAsBytesSync(res.bytes);
      if (goal == OptimizationGoal.balanced) {
        final File bareAlias = File('${assetsDir.path}/${e.key}.vanim');
        if (bareAlias.existsSync()) {
          bareAlias.writeAsBytesSync(res.bytes);
        }
      }
      stdout.writeln(
        '  ${goal.name.padRight(9)}: ${res.bytes.length.toString().padLeft(6)} B '
        '(${(res.sizeRatio * 100).toStringAsFixed(1)}%) | ${res.report}',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Compile selected benchmark + real-world stress assets to Flutter GLSL (.frag)
  // ---------------------------------------------------------------------------
  final Directory shadersDir = Directory('shaders')
    ..createSync(recursive: true);
  const List<String> glslTargets = <String>[
    'complex_lottie',
    'complex_svga',
    'complex_svg',
    'rive_rocket',
    'rive_rating',
    'rive_solo',
    'rive_little_machine',
    'lottie_pin_jump',
    'lottie_strokes_dashes',
    'lottie_adversarial_edge_cases',
    'lottie_nested_paints',
    'lottie_ellipse_direction',
    'lottie_primitives_morph',
    'lottie_animated_trim',
    'lottie_twitter_heart',
    'svga_pin_jump',
    'svga_clips_dashes',
    'svga_topology_count_morph',
    'svga_hamburger_arrow',
    'svga_paths_keep',
    'svg_ball_triangle',
    'svg_clock',
    'svg_additive_clips_begin',
    'svg_hearts',
    'svg_spinner_12dots',
    'svg_spinner_bounce',
    'svg_opacity_strokes',
    'svg_defs_clips_set',
    'svg_transforms_shapes',
    // Promoted GLSL-eligible assets (gradientStops, dashArray, W3C blends, SMIL)
    'lottie_grad_color_kf',
    'lottie_animated_dash',
    'lottie_blend_darken',
    'lottie_blend_lighten',
    'lottie_blend_color_dodge',
    'lottie_blend_color_burn',
    'lottie_blend_hard_light',
    'lottie_blend_difference',
    'lottie_blend_exclusion',
    'lottie_blend_hue',
    'lottie_blend_saturation',
    'lottie_blend_color',
    'lottie_blend_luminosity',
    'rive_additive_blend',
    'lottie_diff_points_morph',
    'lottie_auto_orient',
    'lottie_fractional_fps',
    'lottie_star_skew',
    'svg_smil_events_and_calc',
    // Remaining GLSL-eligible gallery assets (E-LOW-1) + E-NEW-3
    // (svga_empty_state omitted: 90 KB / 585k SSA vars segfaults Metal compiler)
    'lottie_logo1',
    'lottie_brain',
    'svg_rings',
    'rive_distance_scale_constraints',
  ];
  stdout.writeln('\n=== Compiling GLSL Fragment Shaders (.frag) ===');
  for (final String key in glslTargets) {
    final (Uint8List raw, InputAnimationFormat fmt)? entry = inputs[key];
    if (entry == null) continue;
    final GlslCompilationResult res = compiler.compileBytesToGlsl(
      entry.$1,
      format: entry.$2,
      goal: OptimizationGoal.balanced,
    );
    File('${shadersDir.path}/$key.frag')
        .writeAsStringSync(res.shader.glslSource);
    stdout.writeln(
      '  $key.frag: ${res.bytes.length} B '
      'out=${res.ir.outPoint} fps=${res.ir.fps} '
      '(shapes=${res.shader.shapeCount}, segs=${res.shader.segmentCount}, '
      'tracks=${res.shader.trackCount}, warnings=${res.shader.warnings.length})',
    );
  }
}

// =============================================================================
// LOTTIE EXAMPLES (4)
// =============================================================================

/// Lottie 1: Orbital Constellation — 28 layers, trim paths, cubic easing,
/// spatial curved motion, bezier path morphing, repeater, polystar, radial
/// gradient, static backdrop.
String _buildLottieOrbital() {
  final List<Map<String, Object?>> layers = <Map<String, Object?>>[];
  int ind = 1;

  for (int i = 0; i < 8; i++) {
    final double diam = 120.0 + i * 44.0;
    final double hue = i / 8.0;
    final List<double> col = _hsvToRgb(hue, 0.85, 0.95);
    final List<Map<String, Object?>> rotKfs = <Map<String, Object?>>[];
    final double dir = i.isEven ? 1.0 : -1.0;
    for (int f = 0; f <= 120; f += 15) {
      rotKfs.add(<String, Object?>{
        't': f,
        's': <double>[dir * f * 3.0 * (1 + i * 0.15)],
      });
    }
    layers.add(<String, Object?>{
      'ty': 4,
      'ind': ind++,
      'nm': 'OrbitalRing_$i',
      'ip': 0,
      'op': 120,
      'ks': <String, Object?>{
        'o': <String, Object?>{'a': 0, 'k': 90},
        'p': <String, Object?>{
          'a': 0,
          'k': <double>[256, 256],
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[100, 100],
        },
        'r': <String, Object?>{'a': 1, 'k': rotKfs},
      },
      'shapes': <Object?>[
        <String, Object?>{
          'ty': 'el',
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[diam, diam],
          },
        },
        <String, Object?>{
          'ty': 'tm',
          'nm': 'TrimPath',
          'm': 1,
          's': <String, Object?>{
            'a': 1,
            'k': <Object?>[
              <String, Object?>{
                't': 0,
                's': <double>[5.0 + i * 2],
                'o': <String, Object?>{
                  'x': <double>[0.42],
                  'y': <double>[0.0],
                },
                'i': <String, Object?>{
                  'x': <double>[0.58],
                  'y': <double>[1.0],
                },
              },
              <String, Object?>{
                't': 60,
                's': <double>[35.0],
              },
              <String, Object?>{
                't': 120,
                's': <double>[5.0 + i * 2],
              },
            ],
          },
          'e': <String, Object?>{
            'a': 1,
            'k': <Object?>[
              <String, Object?>{
                't': 0,
                's': <double>[45.0],
                'o': <String, Object?>{
                  'x': <double>[0.42],
                  'y': <double>[0.0],
                },
                'i': <String, Object?>{
                  'x': <double>[0.58],
                  'y': <double>[1.0],
                },
              },
              <String, Object?>{
                't': 60,
                's': <double>[95.0],
              },
              <String, Object?>{
                't': 120,
                's': <double>[45.0],
              },
            ],
          },
          'o': <String, Object?>{'a': 0, 'k': i * 45.0},
        },
        <String, Object?>{
          'ty': 'st',
          'c': <String, Object?>{
            'a': 0,
            'k': <double>[col[0], col[1], col[2], 1.0],
          },
          'o': <String, Object?>{'a': 0, 'k': 100},
          'w': <String, Object?>{'a': 0, 'k': 6.0 - i * 0.35},
          'lc': 2,
          'lj': 2,
        },
      ],
    });
  }

  for (int i = 0; i < 6; i++) {
    final double ang = i * math.pi / 3;
    final double r = 165.0;
    final double x0 = 256 + math.cos(ang) * r;
    final double y0 = 256 + math.sin(ang) * r;
    final double x1 = 256 + math.cos(ang + math.pi) * r;
    final double y1 = 256 + math.sin(ang + math.pi) * r;
    final List<double> col = _hsvToRgb((i * 0.16 + 0.1) % 1.0, 0.9, 1.0);

    layers.add(<String, Object?>{
      'ty': 4,
      'ind': ind++,
      'nm': 'Satellite_$i',
      'ip': 0,
      'op': 120,
      'ks': <String, Object?>{
        'o': <String, Object?>{
          'a': 1,
          'k': <Object?>[
            <String, Object?>{
              't': 0,
              's': <double>[70],
            },
            <String, Object?>{
              't': 60,
              's': <double>[100],
            },
            <String, Object?>{
              't': 120,
              's': <double>[70],
            },
          ],
        },
        'p': <String, Object?>{
          'a': 1,
          'k': <Object?>[
            <String, Object?>{
              't': 0,
              's': <double>[x0, y0],
              'to': <double>[-math.sin(ang) * 90, math.cos(ang) * 90],
              'ti': <double>[math.sin(ang) * 90, -math.cos(ang) * 90],
              'o': <String, Object?>{
                'x': <double>[0.4],
                'y': <double>[0.0],
              },
              'i': <String, Object?>{
                'x': <double>[0.6],
                'y': <double>[1.0],
              },
            },
            <String, Object?>{
              't': 60,
              's': <double>[x1, y1],
              'to': <double>[math.sin(ang) * 90, -math.cos(ang) * 90],
              'ti': <double>[-math.sin(ang) * 90, math.cos(ang) * 90],
            },
            <String, Object?>{
              't': 120,
              's': <double>[x0, y0],
            },
          ],
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 1,
          'k': <Object?>[
            <String, Object?>{
              't': 0,
              's': <double>[85, 85],
            },
            <String, Object?>{
              't': 60,
              's': <double>[125, 125],
            },
            <String, Object?>{
              't': 120,
              's': <double>[85, 85],
            },
          ],
        },
        'r': <String, Object?>{
          'a': 1,
          'k': <Object?>[
            <String, Object?>{
              't': 0,
              's': <double>[0],
            },
            <String, Object?>{
              't': 120,
              's': <double>[360],
            },
          ],
        },
      },
      'shapes': <Object?>[
        <String, Object?>{
          'ty': 'sh',
          'ks': <String, Object?>{
            'a': 1,
            'k': <Object?>[
              <String, Object?>{
                't': 0,
                's': <Object?>[
                  <String, Object?>{
                    'c': true,
                    'v': <Object?>[
                      <double>[0, -16],
                      <double>[16, 0],
                      <double>[0, 16],
                      <double>[-16, 0],
                    ],
                    'i': <Object?>[
                      <double>[-6, 0],
                      <double>[0, -6],
                      <double>[6, 0],
                      <double>[0, 6],
                    ],
                    'o': <Object?>[
                      <double>[6, 0],
                      <double>[0, 6],
                      <double>[-6, 0],
                      <double>[0, -6],
                    ],
                  },
                ],
              },
              <String, Object?>{
                't': 60,
                's': <Object?>[
                  <String, Object?>{
                    'c': true,
                    'v': <Object?>[
                      <double>[0, -24],
                      <double>[22, 6],
                      <double>[0, 20],
                      <double>[-22, 6],
                    ],
                    'i': <Object?>[
                      <double>[-10, 0],
                      <double>[0, -10],
                      <double>[10, 0],
                      <double>[0, 10],
                    ],
                    'o': <Object?>[
                      <double>[10, 0],
                      <double>[0, 10],
                      <double>[-10, 0],
                      <double>[0, -10],
                    ],
                  },
                ],
              },
              <String, Object?>{
                't': 120,
                's': <Object?>[
                  <String, Object?>{
                    'c': true,
                    'v': <Object?>[
                      <double>[0, -16],
                      <double>[16, 0],
                      <double>[0, 16],
                      <double>[-16, 0],
                    ],
                    'i': <Object?>[
                      <double>[-6, 0],
                      <double>[0, -6],
                      <double>[6, 0],
                      <double>[0, 6],
                    ],
                    'o': <Object?>[
                      <double>[6, 0],
                      <double>[0, 6],
                      <double>[-6, 0],
                      <double>[0, -6],
                    ],
                  },
                ],
              },
            ],
          },
        },
        <String, Object?>{
          'ty': 'fl',
          'c': <String, Object?>{
            'a': 0,
            'k': <double>[col[0], col[1], col[2], 1.0],
          },
          'o': <String, Object?>{'a': 0, 'k': 100},
        },
        <String, Object?>{
          'ty': 'st',
          'c': <String, Object?>{
            'a': 0,
            'k': <double>[1, 1, 1, 1],
          },
          'o': <String, Object?>{'a': 0, 'k': 85},
          'w': <String, Object?>{'a': 0, 'k': 2.5},
        },
      ],
    });
  }

  layers.add(<String, Object?>{
    'ty': 4,
    'ind': ind++,
    'nm': 'SunburstRepeater',
    'ip': 0,
    'op': 120,
    'ks': <String, Object?>{
      'o': <String, Object?>{'a': 0, 'k': 100},
      'p': <String, Object?>{
        'a': 0,
        'k': <double>[256, 256],
      },
      'a': <String, Object?>{
        'a': 0,
        'k': <double>[0, 0],
      },
      's': <String, Object?>{
        'a': 0,
        'k': <double>[100, 100],
      },
      'r': <String, Object?>{
        'a': 1,
        'k': <Object?>[
          <String, Object?>{
            't': 0,
            's': <double>[0],
          },
          <String, Object?>{
            't': 120,
            's': <double>[60],
          },
        ],
      },
    },
    'shapes': <Object?>[
      <String, Object?>{
        'ty': 'rc',
        'p': <String, Object?>{
          'a': 0,
          'k': <double>[0, -48],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[8, 22],
        },
        'r': <String, Object?>{'a': 0, 'k': 4},
      },
      <String, Object?>{
        'ty': 'fl',
        'c': <String, Object?>{
          'a': 0,
          'k': <double>[1.0, 0.85, 0.25, 1.0],
        },
        'o': <String, Object?>{'a': 0, 'k': 100},
      },
      <String, Object?>{
        'ty': 'rp',
        'nm': 'Repeater',
        'c': <String, Object?>{'a': 0, 'k': 12},
        'o': <String, Object?>{'a': 0, 'k': 0},
        'm': 1,
        'tr': <String, Object?>{
          'ty': 'tr',
          'a': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0],
          },
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[100, 100],
          },
          'r': <String, Object?>{'a': 0, 'k': 30},
          'so': <String, Object?>{'a': 0, 'k': 100},
          'eo': <String, Object?>{'a': 0, 'k': 50},
        },
      },
    ],
  });

  for (int i = 0; i < 12; i++) {
    final double x = 48.0 + (i % 4) * 138.0;
    final double y = 48.0 + (i ~/ 4) * 208.0;
    layers.add(<String, Object?>{
      'ty': 4,
      'ind': ind++,
      'nm': 'StaticStarNode_$i',
      'ip': 0,
      'op': 120,
      'ks': <String, Object?>{
        'o': <String, Object?>{'a': 0, 'k': 45},
        'p': <String, Object?>{
          'a': 0,
          'k': <double>[x, y],
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[100, 100],
        },
        'r': <String, Object?>{'a': 0, 'k': i * 15.0},
      },
      'shapes': <Object?>[
        <String, Object?>{
          'ty': 'sr',
          'nm': 'Star',
          'sy': 1,
          'pt': <String, Object?>{'a': 0, 'k': 6},
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0],
          },
          'or': <String, Object?>{'a': 0, 'k': 22},
          'os': <String, Object?>{'a': 0, 'k': 0},
          'ir': <String, Object?>{'a': 0, 'k': 10},
          'is': <String, Object?>{'a': 0, 'k': 0},
          'r': <String, Object?>{'a': 0, 'k': 0},
        },
        <String, Object?>{
          'ty': 'fl',
          'c': <String, Object?>{
            'a': 0,
            'k': <double>[0.45, 0.55, 0.95, 1.0],
          },
          'o': <String, Object?>{'a': 0, 'k': 100},
        },
      ],
    });
  }

  layers.add(<String, Object?>{
    'ty': 4,
    'ind': ind++,
    'nm': 'GradientBackdrop',
    'ip': 0,
    'op': 120,
    'ks': <String, Object?>{
      'o': <String, Object?>{'a': 0, 'k': 100},
      'p': <String, Object?>{
        'a': 0,
        'k': <double>[256, 256],
      },
      'a': <String, Object?>{
        'a': 0,
        'k': <double>[0, 0],
      },
      's': <String, Object?>{
        'a': 0,
        'k': <double>[100, 100],
      },
      'r': <String, Object?>{'a': 0, 'k': 0},
    },
    'shapes': <Object?>[
      <String, Object?>{
        'ty': 'rc',
        'p': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[496, 496],
        },
        'r': <String, Object?>{'a': 0, 'k': 44},
      },
      <String, Object?>{
        'ty': 'gf',
        'nm': 'RadialFill',
        'r': 1,
        't': 2,
        's': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        'e': <String, Object?>{
          'a': 0,
          'k': <double>[280, 0],
        },
        'g': <String, Object?>{
          'p': 2,
          'k': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0.12, 0.16, 0.36, 1, 0.04, 0.05, 0.12],
          },
        },
        'o': <String, Object?>{'a': 0, 'k': 100},
      },
    ],
  });

  return jsonEncode(<String, Object?>{
    'v': '5.9.0',
    'fr': 60,
    'ip': 0,
    'op': 120,
    'w': 512,
    'h': 512,
    'nm': 'ComplexOrbitalConstellation',
    'ddd': 0,
    'assets': <Object?>[],
    'layers': layers,
  });
}

/// Lottie 2: Track Mattes (Alpha & Alpha Inverted), Vector Masks (Add &
/// Subtract), Parenting Chains, Solid Layer, and Precomp Layer (`ty: 0`).
String _buildLottieMattesAndMasks() {
  final Map<String, Object?> precompAsset = <String, Object?>{
    'id': 'badge_comp',
    'layers': <Object?>[
      <String, Object?>{
        'ty': 4,
        'ind': 1,
        'nm': 'PrecompDiamond',
        'ip': 0,
        'op': 60,
        'ks': <String, Object?>{
          'o': <String, Object?>{'a': 0, 'k': 100},
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[64, 64],
          },
          'a': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[100, 100],
          },
          'r': <String, Object?>{
            'a': 1,
            'k': <Object?>[
              <String, Object?>{
                't': 0,
                's': <double>[0],
              },
              <String, Object?>{
                't': 60,
                's': <double>[180],
              },
            ],
          },
        },
        'shapes': <Object?>[
          <String, Object?>{
            'ty': 'rc',
            'p': <String, Object?>{
              'a': 0,
              'k': <double>[0, 0],
            },
            's': <String, Object?>{
              'a': 0,
              'k': <double>[64, 64],
            },
            'r': <String, Object?>{'a': 0, 'k': 12},
          },
          <String, Object?>{
            'ty': 'fl',
            'c': <String, Object?>{
              'a': 0,
              'k': <double>[0.2, 0.85, 0.65, 1.0],
            },
            'o': <String, Object?>{'a': 0, 'k': 100},
          },
        ],
      },
    ],
  };

  final List<Map<String, Object?>> layers = <Map<String, Object?>>[
    // Precomp layer in top-right quadrant
    <String, Object?>{
      'ty': 0,
      'ind': 1,
      'refId': 'badge_comp',
      'nm': 'PrecompInstance',
      'w': 128,
      'h': 128,
      'ip': 0,
      'op': 60,
      'st': 0,
      'ks': <String, Object?>{
        'o': <String, Object?>{'a': 0, 'k': 100},
        'p': <String, Object?>{
          'a': 0,
          'k': <double>[360, 120],
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[64, 64],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[110, 110],
        },
        'r': <String, Object?>{'a': 0, 'k': 0},
      },
    },
    // Parenting chain: child orbiting around rotating parent null (bottom-right)
    <String, Object?>{
      'ty': 4,
      'ind': 2,
      'parent': 3,
      'nm': 'ChildOrbitDot',
      'ip': 0,
      'op': 60,
      'ks': <String, Object?>{
        'o': <String, Object?>{'a': 0, 'k': 100},
        'p': <String, Object?>{
          'a': 0,
          'k': <double>[65, 0],
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[100, 100],
        },
        'r': <String, Object?>{'a': 0, 'k': 0},
      },
      'shapes': <Object?>[
        <String, Object?>{
          'ty': 'el',
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[34, 34],
          },
        },
        <String, Object?>{
          'ty': 'fl',
          'c': <String, Object?>{
            'a': 0,
            'k': <double>[1.0, 0.45, 0.35, 1.0],
          },
          'o': <String, Object?>{'a': 0, 'k': 100},
        },
      ],
    },
    <String, Object?>{
      'ty': 4,
      'ind': 3,
      'nm': 'ParentHub',
      'ip': 0,
      'op': 60,
      'ks': <String, Object?>{
        'o': <String, Object?>{'a': 0, 'k': 100},
        'p': <String, Object?>{
          'a': 0,
          'k': <double>[360, 360],
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[100, 100],
        },
        'r': <String, Object?>{
          'a': 1,
          'k': <Object?>[
            <String, Object?>{
              't': 0,
              's': <double>[0],
            },
            <String, Object?>{
              't': 60,
              's': <double>[360],
            },
          ],
        },
      },
      'shapes': <Object?>[
        <String, Object?>{
          'ty': 'rc',
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[32, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[64, 10],
          },
          'r': <String, Object?>{'a': 0, 'k': 5},
        },
        <String, Object?>{
          'ty': 'fl',
          'c': <String, Object?>{
            'a': 0,
            'k': <double>[0.95, 0.85, 0.3, 1.0],
          },
          'o': <String, Object?>{'a': 0, 'k': 100},
        },
      ],
    },
    // Alpha track matte source (td: 1) + matted bar (tt: 1) in top-left
    <String, Object?>{
      'ty': 4,
      'ind': 4,
      'td': 1,
      'nm': 'AlphaMatteSource',
      'ip': 0,
      'op': 60,
      'ks': <String, Object?>{
        'o': <String, Object?>{'a': 0, 'k': 100},
        'p': <String, Object?>{
          'a': 1,
          'k': <Object?>[
            <String, Object?>{
              't': 0,
              's': <double>[110, 130],
            },
            <String, Object?>{
              't': 30,
              's': <double>[175, 130],
            },
            <String, Object?>{
              't': 60,
              's': <double>[110, 130],
            },
          ],
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[100, 100],
        },
        'r': <String, Object?>{'a': 0, 'k': 0},
      },
      'shapes': <Object?>[
        <String, Object?>{
          'ty': 'el',
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[130, 130],
          },
        },
        <String, Object?>{
          'ty': 'fl',
          'c': <String, Object?>{
            'a': 0,
            'k': <double>[1, 1, 1, 1],
          },
          'o': <String, Object?>{'a': 0, 'k': 100},
        },
      ],
    },
    <String, Object?>{
      'ty': 4,
      'ind': 5,
      'tt': 1,
      'nm': 'AlphaMattedContent',
      'ip': 0,
      'op': 60,
      'ks': <String, Object?>{
        'o': <String, Object?>{'a': 0, 'k': 100},
        'p': <String, Object?>{
          'a': 0,
          'k': <double>[140, 130],
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[100, 100],
        },
        'r': <String, Object?>{'a': 0, 'k': 0},
      },
      'shapes': <Object?>[
        <String, Object?>{
          'ty': 'rc',
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[180, 180],
          },
          'r': <String, Object?>{'a': 0, 'k': 16},
        },
        <String, Object?>{
          'ty': 'gf',
          'r': 1,
          't': 1,
          's': <String, Object?>{
            'a': 0,
            'k': <double>[-90, -90],
          },
          'e': <String, Object?>{
            'a': 0,
            'k': <double>[90, 90],
          },
          'g': <String, Object?>{
            'p': 2,
            'k': <String, Object?>{
              'a': 0,
              'k': <double>[0, 0.25, 0.55, 1.0, 1, 0.95, 0.25, 0.65],
            },
          },
          'o': <String, Object?>{'a': 0, 'k': 100},
        },
      ],
    },
    // Vector mask (add + subtract cutout) in bottom-left
    <String, Object?>{
      'ty': 4,
      'ind': 6,
      'nm': 'VectorMaskedCard',
      'ip': 0,
      'op': 60,
      'hasMask': true,
      'masksProperties': <Object?>[
        <String, Object?>{
          'mode': 'a',
          'inv': false,
          'pt': <String, Object?>{
            'a': 0,
            'k': <String, Object?>{
              'c': true,
              'v': <Object?>[
                <double>[-75, -75],
                <double>[75, -75],
                <double>[75, 75],
                <double>[-75, 75],
              ],
              'i': <Object?>[
                <double>[0, 0],
                <double>[0, 0],
                <double>[0, 0],
                <double>[0, 0],
              ],
              'o': <Object?>[
                <double>[0, 0],
                <double>[0, 0],
                <double>[0, 0],
                <double>[0, 0],
              ],
            },
          },
          'o': <String, Object?>{'a': 0, 'k': 100},
        },
        <String, Object?>{
          'mode': 's',
          'inv': false,
          'pt': <String, Object?>{
            'a': 0,
            'k': <String, Object?>{
              'c': true,
              'v': <Object?>[
                <double>[0, -36],
                <double>[36, 0],
                <double>[0, 36],
                <double>[-36, 0],
              ],
              'i': <Object?>[
                <double>[0, 0],
                <double>[0, 0],
                <double>[0, 0],
                <double>[0, 0],
              ],
              'o': <Object?>[
                <double>[0, 0],
                <double>[0, 0],
                <double>[0, 0],
                <double>[0, 0],
              ],
            },
          },
          'o': <String, Object?>{'a': 0, 'k': 100},
        },
      ],
      'ks': <String, Object?>{
        'o': <String, Object?>{'a': 0, 'k': 100},
        'p': <String, Object?>{
          'a': 0,
          'k': <double>[140, 360],
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[100, 100],
        },
        'r': <String, Object?>{
          'a': 1,
          'k': <Object?>[
            <String, Object?>{
              't': 0,
              's': <double>[-12],
            },
            <String, Object?>{
              't': 30,
              's': <double>[12],
            },
            <String, Object?>{
              't': 60,
              's': <double>[-12],
            },
          ],
        },
      },
      'shapes': <Object?>[
        <String, Object?>{
          'ty': 'rc',
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[160, 160],
          },
          'r': <String, Object?>{'a': 0, 'k': 20},
        },
        <String, Object?>{
          'ty': 'fl',
          'c': <String, Object?>{
            'a': 0,
            'k': <double>[0.35, 0.78, 1.0, 1.0],
          },
          'o': <String, Object?>{'a': 0, 'k': 100},
        },
      ],
    },
    // Solid background layer (`ty: 1`)
    <String, Object?>{
      'ty': 1,
      'ind': 7,
      'nm': 'SolidBackdrop',
      'sc': '#141928',
      'sw': 512,
      'sh': 512,
      'ip': 0,
      'op': 60,
      'ks': <String, Object?>{
        'o': <String, Object?>{'a': 0, 'k': 100},
        'p': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[100, 100],
        },
        'r': <String, Object?>{'a': 0, 'k': 0},
      },
    },
  ];

  return jsonEncode(<String, Object?>{
    'v': '5.9.0',
    'fr': 30,
    'ip': 0,
    'op': 60,
    'w': 512,
    'h': 512,
    'nm': 'LottieMattesAndMasks',
    'ddd': 0,
    'assets': <Object?>[precompAsset],
    'layers': layers,
  });
}

/// Lottie 3: Dashed Strokes with animated offset, Gradient Strokes (`gs`),
/// Line Caps/Joins, Animated Stroke Width & Color, Split Position (`p.s: true`),
/// and Skew (`sk`).
String _buildLottieStrokesAndDashes() {
  final List<Map<String, Object?>> layers = <Map<String, Object?>>[
    // Animated dashed circle with gradient stroke (`gs`)
    <String, Object?>{
      'ty': 4,
      'ind': 1,
      'nm': 'DashedGradientRing',
      'ip': 0,
      'op': 60,
      'ks': <String, Object?>{
        'o': <String, Object?>{'a': 0, 'k': 100},
        'p': <String, Object?>{
          'a': 0,
          'k': <double>[256, 200],
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[100, 100],
        },
        'r': <String, Object?>{'a': 0, 'k': 0},
      },
      'shapes': <Object?>[
        <String, Object?>{
          'ty': 'el',
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[260, 260],
          },
        },
        <String, Object?>{
          'ty': 'gs',
          't': 1,
          's': <String, Object?>{
            'a': 0,
            'k': <double>[-130, -130],
          },
          'e': <String, Object?>{
            'a': 0,
            'k': <double>[130, 130],
          },
          'g': <String, Object?>{
            'p': 2,
            'k': <String, Object?>{
              'a': 0,
              'k': <double>[0, 0.1, 0.9, 1.0, 1, 1.0, 0.3, 0.65],
            },
          },
          'o': <String, Object?>{'a': 0, 'k': 100},
          'w': <String, Object?>{
            'a': 1,
            'k': <Object?>[
              <String, Object?>{
                't': 0,
                's': <double>[10],
              },
              <String, Object?>{
                't': 30,
                's': <double>[20],
              },
              <String, Object?>{
                't': 60,
                's': <double>[10],
              },
            ],
          },
          'lc': 2,
          'lj': 2,
          'd': <Object?>[
            <String, Object?>{
              'n': 'd',
              'v': <String, Object?>{'a': 0, 'k': 28},
            },
            <String, Object?>{
              'n': 'g',
              'v': <String, Object?>{'a': 0, 'k': 18},
            },
            <String, Object?>{
              'n': 'o',
              'v': <String, Object?>{
                'a': 1,
                'k': <Object?>[
                  <String, Object?>{
                    't': 0,
                    's': <double>[0],
                  },
                  <String, Object?>{
                    't': 60,
                    's': <double>[92],
                  },
                ],
              },
            },
          ],
        },
      ],
    },
    // Split-position (`s: true`) bouncing pill with animated stroke color + skew
    <String, Object?>{
      'ty': 4,
      'ind': 2,
      'nm': 'SplitPosSkewBar',
      'ip': 0,
      'op': 60,
      'ks': <String, Object?>{
        'o': <String, Object?>{'a': 0, 'k': 100},
        'p': <String, Object?>{
          's': true,
          'x': <String, Object?>{
            'a': 1,
            'k': <Object?>[
              <String, Object?>{
                't': 0,
                's': <double>[130],
              },
              <String, Object?>{
                't': 30,
                's': <double>[382],
              },
              <String, Object?>{
                't': 60,
                's': <double>[130],
              },
            ],
          },
          'y': <String, Object?>{
            'a': 1,
            'k': <Object?>[
              <String, Object?>{
                't': 0,
                's': <double>[410],
              },
              <String, Object?>{
                't': 15,
                's': <double>[375],
              },
              <String, Object?>{
                't': 30,
                's': <double>[410],
              },
              <String, Object?>{
                't': 45,
                's': <double>[445],
              },
              <String, Object?>{
                't': 60,
                's': <double>[410],
              },
            ],
          },
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[100, 100],
        },
        'r': <String, Object?>{'a': 0, 'k': 0},
        'sk': <String, Object?>{
          'a': 1,
          'k': <Object?>[
            <String, Object?>{
              't': 0,
              's': <double>[-18],
            },
            <String, Object?>{
              't': 30,
              's': <double>[18],
            },
            <String, Object?>{
              't': 60,
              's': <double>[-18],
            },
          ],
        },
        'sa': <String, Object?>{'a': 0, 'k': 0},
      },
      'shapes': <Object?>[
        <String, Object?>{
          'ty': 'rc',
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[120, 46],
          },
          'r': <String, Object?>{'a': 0, 'k': 14},
        },
        <String, Object?>{
          'ty': 'fl',
          'c': <String, Object?>{
            'a': 1,
            'k': <Object?>[
              <String, Object?>{
                't': 0,
                's': <double>[0.18, 0.72, 0.98, 1.0],
              },
              <String, Object?>{
                't': 30,
                's': <double>[0.98, 0.52, 0.18, 1.0],
              },
              <String, Object?>{
                't': 60,
                's': <double>[0.18, 0.72, 0.98, 1.0],
              },
            ],
          },
          'o': <String, Object?>{'a': 0, 'k': 100},
        },
        <String, Object?>{
          'ty': 'st',
          'c': <String, Object?>{
            'a': 0,
            'k': <double>[1, 1, 1, 1],
          },
          'o': <String, Object?>{'a': 0, 'k': 100},
          'w': <String, Object?>{'a': 0, 'k': 5},
          'lc': 3,
          'lj': 3,
        },
      ],
    },
    // Background
    <String, Object?>{
      'ty': 1,
      'ind': 3,
      'nm': 'Bg',
      'sc': '#101522',
      'sw': 512,
      'sh': 512,
      'ip': 0,
      'op': 60,
      'ks': <String, Object?>{
        'o': <String, Object?>{'a': 0, 'k': 100},
        'p': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[100, 100],
        },
        'r': <String, Object?>{'a': 0, 'k': 0},
      },
    },
  ];

  return jsonEncode(<String, Object?>{
    'v': '5.9.0',
    'fr': 30,
    'ip': 0,
    'op': 60,
    'w': 512,
    'h': 512,
    'nm': 'LottieStrokesAndDashes',
    'ddd': 0,
    'assets': <Object?>[],
    'layers': layers,
  });
}

/// Lottie 4: Animated Primitives (`rc` cornerRadius & size, `sr` star &
/// polygon), Hold Keyframes (`h: 1`), Nested Shape Groups (`gr`), and
/// Blend Modes (`bm`).
String _buildLottiePrimitivesAndMorph() {
  final List<Map<String, Object?>> layers = <Map<String, Object?>>[
    // Hold-keyframe stepping indicator squares (top row)
    <String, Object?>{
      'ty': 4,
      'ind': 1,
      'nm': 'HoldStepper',
      'ip': 0,
      'op': 60,
      'ks': <String, Object?>{
        'o': <String, Object?>{'a': 0, 'k': 100},
        'p': <String, Object?>{
          'a': 1,
          'k': <Object?>[
            <String, Object?>{
              't': 0,
              'h': 1,
              's': <double>[110, 90],
            },
            <String, Object?>{
              't': 20,
              'h': 1,
              's': <double>[256, 90],
            },
            <String, Object?>{
              't': 40,
              'h': 1,
              's': <double>[402, 90],
            },
            <String, Object?>{
              't': 60,
              's': <double>[402, 90],
            },
          ],
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[100, 100],
        },
        'r': <String, Object?>{'a': 0, 'k': 0},
      },
      'shapes': <Object?>[
        <String, Object?>{
          'ty': 'rc',
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[72, 72],
          },
          'r': <String, Object?>{
            'a': 1,
            'k': <Object?>[
              <String, Object?>{
                't': 0,
                's': <double>[4],
              },
              <String, Object?>{
                't': 30,
                's': <double>[36],
              },
              <String, Object?>{
                't': 60,
                's': <double>[4],
              },
            ],
          },
        },
        <String, Object?>{
          'ty': 'fl',
          'c': <String, Object?>{
            'a': 0,
            'k': <double>[0.98, 0.78, 0.2, 1.0],
          },
          'o': <String, Object?>{'a': 0, 'k': 100},
        },
      ],
    },
    // Animated Star (`sy: 1`) + Polygon (`sy: 2`) in nested `gr` shape groups
    <String, Object?>{
      'ty': 4,
      'ind': 2,
      'nm': 'PolystarShowcase',
      'ip': 0,
      'op': 60,
      'ks': <String, Object?>{
        'o': <String, Object?>{'a': 0, 'k': 100},
        'p': <String, Object?>{
          'a': 0,
          'k': <double>[256, 310],
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[100, 100],
        },
        'r': <String, Object?>{'a': 0, 'k': 0},
      },
      'shapes': <Object?>[
        <String, Object?>{
          'ty': 'gr',
          'nm': 'StarGroup',
          'it': <Object?>[
            <String, Object?>{
              'ty': 'sr',
              'sy': 1,
              'pt': <String, Object?>{'a': 0, 'k': 5},
              'p': <String, Object?>{
                'a': 0,
                'k': <double>[0, 0],
              },
              'or': <String, Object?>{
                'a': 1,
                'k': <Object?>[
                  <String, Object?>{
                    't': 0,
                    's': <double>[85],
                  },
                  <String, Object?>{
                    't': 30,
                    's': <double>[110],
                  },
                  <String, Object?>{
                    't': 60,
                    's': <double>[85],
                  },
                ],
              },
              'os': <String, Object?>{'a': 0, 'k': 0},
              'ir': <String, Object?>{
                'a': 1,
                'k': <Object?>[
                  <String, Object?>{
                    't': 0,
                    's': <double>[36],
                  },
                  <String, Object?>{
                    't': 30,
                    's': <double>[58],
                  },
                  <String, Object?>{
                    't': 60,
                    's': <double>[36],
                  },
                ],
              },
              'is': <String, Object?>{'a': 0, 'k': 0},
              'r': <String, Object?>{
                'a': 1,
                'k': <Object?>[
                  <String, Object?>{
                    't': 0,
                    's': <double>[0],
                  },
                  <String, Object?>{
                    't': 60,
                    's': <double>[72],
                  },
                ],
              },
            },
            <String, Object?>{
              'ty': 'fl',
              'c': <String, Object?>{
                'a': 0,
                'k': <double>[0.92, 0.3, 0.52, 1.0],
              },
              'o': <String, Object?>{'a': 0, 'k': 100},
            },
            <String, Object?>{
              'ty': 'tr',
              'p': <String, Object?>{
                'a': 0,
                'k': <double>[-105, 0],
              },
              'a': <String, Object?>{
                'a': 0,
                'k': <double>[0, 0],
              },
              's': <String, Object?>{
                'a': 0,
                'k': <double>[100, 100],
              },
              'r': <String, Object?>{'a': 0, 'k': 0},
              'o': <String, Object?>{'a': 0, 'k': 100},
            },
          ],
        },
        <String, Object?>{
          'ty': 'gr',
          'nm': 'PolygonGroup',
          'it': <Object?>[
            <String, Object?>{
              'ty': 'sr',
              'sy': 2,
              'pt': <String, Object?>{'a': 0, 'k': 6},
              'p': <String, Object?>{
                'a': 0,
                'k': <double>[0, 0],
              },
              'or': <String, Object?>{'a': 0, 'k': 82},
              'os': <String, Object?>{'a': 0, 'k': 0},
              'ir': <String, Object?>{'a': 0, 'k': 40},
              'is': <String, Object?>{'a': 0, 'k': 0},
              'r': <String, Object?>{
                'a': 1,
                'k': <Object?>[
                  <String, Object?>{
                    't': 0,
                    's': <double>[0],
                  },
                  <String, Object?>{
                    't': 60,
                    's': <double>[-120],
                  },
                ],
              },
            },
            <String, Object?>{
              'ty': 'fl',
              'c': <String, Object?>{
                'a': 0,
                'k': <double>[0.24, 0.82, 0.68, 1.0],
              },
              'o': <String, Object?>{'a': 0, 'k': 100},
            },
            <String, Object?>{
              'ty': 'tr',
              'p': <String, Object?>{
                'a': 0,
                'k': <double>[105, 0],
              },
              'a': <String, Object?>{
                'a': 0,
                'k': <double>[0, 0],
              },
              's': <String, Object?>{
                'a': 0,
                'k': <double>[100, 100],
              },
              'r': <String, Object?>{'a': 0, 'k': 0},
              'o': <String, Object?>{'a': 0, 'k': 100},
            },
          ],
        },
      ],
    },
    // Blend-mode `screen` (`bm: 2`) overlapping glow disc
    <String, Object?>{
      'ty': 4,
      'ind': 3,
      'bm': 2,
      'nm': 'ScreenGlowDisc',
      'ip': 0,
      'op': 60,
      'ks': <String, Object?>{
        'o': <String, Object?>{'a': 0, 'k': 80},
        'p': <String, Object?>{
          'a': 0,
          'k': <double>[256, 310],
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 1,
          'k': <Object?>[
            <String, Object?>{
              't': 0,
              's': <double>[80, 80],
            },
            <String, Object?>{
              't': 30,
              's': <double>[120, 120],
            },
            <String, Object?>{
              't': 60,
              's': <double>[80, 80],
            },
          ],
        },
        'r': <String, Object?>{'a': 0, 'k': 0},
      },
      'shapes': <Object?>[
        <String, Object?>{
          'ty': 'el',
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[140, 140],
          },
        },
        <String, Object?>{
          'ty': 'fl',
          'c': <String, Object?>{
            'a': 0,
            'k': <double>[0.25, 0.45, 0.95, 1.0],
          },
          'o': <String, Object?>{'a': 0, 'k': 100},
        },
      ],
    },
    <String, Object?>{
      'ty': 1,
      'ind': 4,
      'nm': 'Bg',
      'sc': '#131625',
      'sw': 512,
      'sh': 512,
      'ip': 0,
      'op': 60,
      'ks': <String, Object?>{
        'o': <String, Object?>{'a': 0, 'k': 100},
        'p': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        'a': <String, Object?>{
          'a': 0,
          'k': <double>[0, 0],
        },
        's': <String, Object?>{
          'a': 0,
          'k': <double>[100, 100],
        },
        'r': <String, Object?>{'a': 0, 'k': 0},
      },
    },
  ];

  return jsonEncode(<String, Object?>{
    'v': '5.9.0',
    'fr': 30,
    'ip': 0,
    'op': 60,
    'w': 512,
    'h': 512,
    'nm': 'LottiePrimitivesAndMorph',
    'ddd': 0,
    'assets': <Object?>[],
    'layers': layers,
  });
}

// =============================================================================
// SVGA 2.0 EXAMPLES (4)
// =============================================================================

/// SVGA 1: Complex 24-sprite orbital kaleidoscope (60 frames).
Uint8List _buildSvgaOrbital() {
  final List<SvgaSpriteSpec> sprites = <SvgaSpriteSpec>[];
  const int frames = 60;

  sprites.add(
    SvgaSpriteSpec(
      imageKey: 'bg_disc',
      frames: List<SvgaFrameSpec>.generate(
        frames,
        (_) => const SvgaFrameSpec(
          alpha: 1.0,
          shapes: <SvgaShapeSpec>[
            SvgaShapeSpec(
              type: 1,
              x: 16,
              y: 16,
              w: 480,
              h: 480,
              cornerRadius: 48,
              fillArgb: 0xFF101828,
            ),
          ],
        ),
      ),
    ),
  );

  for (int i = 0; i < 23; i++) {
    final List<double> col = _hsvToRgb(i / 23.0, 0.85, 0.98);
    final int argb =
        0xFF000000 |
        ((col[0] * 255).round() << 16) |
        ((col[1] * 255).round() << 8) |
        (col[2] * 255).round();
    final double baseAngle = i * (2 * math.pi / 23.0);
    final double orbitR = 60.0 + (i % 4) * 44.0;
    final List<SvgaFrameSpec> spriteFrames = <SvgaFrameSpec>[];

    for (int f = 0; f < frames; f++) {
      final double t = f / frames;
      final double a = baseAngle + t * 2 * math.pi * (i.isEven ? 1 : -1);
      final double cx = 256.0 + math.cos(a) * orbitR;
      final double cy = 256.0 + math.sin(a) * orbitR;
      final double sc = 0.75 + 0.45 * math.sin(t * 2 * math.pi + i);
      final double cs = math.cos(a) * sc;
      final double sn = math.sin(a) * sc;
      final double alpha =
          0.45 + 0.55 * (0.5 + 0.5 * math.cos(t * 2 * math.pi + i));

      final List<SvgaShapeSpec> shapes;
      if (f == 0) {
        if (i % 3 == 0) {
          shapes = <SvgaShapeSpec>[
            SvgaShapeSpec(
              type: 0,
              pathD: 'M 0 -22 L 18 0 L 0 22 L -18 0 Z',
              fillArgb: argb,
              strokeArgb: 0xFFFFFFFF,
              strokeWidth: 2.0,
            ),
          ];
        } else if (i % 3 == 1) {
          shapes = <SvgaShapeSpec>[
            SvgaShapeSpec(
              type: 1,
              x: -14,
              y: -14,
              w: 28,
              h: 28,
              cornerRadius: 6,
              fillArgb: argb,
            ),
          ];
        } else {
          shapes = <SvgaShapeSpec>[
            SvgaShapeSpec(type: 2, x: 0, y: 0, rx: 15, ry: 15, fillArgb: argb),
          ];
        }
      } else {
        shapes = const <SvgaShapeSpec>[SvgaShapeSpec(type: 3)];
      }

      spriteFrames.add(
        SvgaFrameSpec(
          alpha: alpha,
          a: cs,
          b: sn,
          c: -sn,
          d: cs,
          tx: cx,
          ty: cy,
          shapes: shapes,
        ),
      );
    }
    sprites.add(SvgaSpriteSpec(imageKey: 'sprite_$i', frames: spriteFrames));
  }

  return SvgaBinaryWriter.encodeMovie(
    width: 512,
    height: 512,
    fps: 30,
    frames: frames,
    sprites: sprites,
  );
}

/// SVGA 2: Vector `clipPath` masking, dashed strokes with cap/join styles,
/// multi-shape sprites, and zero-alpha hidden frames.
Uint8List _buildSvgaClipsAndDashes() {
  const int frames = 30;
  final List<SvgaSpriteSpec> sprites = <SvgaSpriteSpec>[
    SvgaSpriteSpec(
      imageKey: 'bg',
      frames: List<SvgaFrameSpec>.generate(
        frames,
        (_) => const SvgaFrameSpec(
          alpha: 1.0,
          shapes: <SvgaShapeSpec>[
            SvgaShapeSpec(
              type: 1,
              x: 0,
              y: 0,
              w: 512,
              h: 512,
              fillArgb: 0xFF111827,
            ),
          ],
        ),
      ),
    ),
    // Clipped sweeping stripes inside a diamond clipPath
    SvgaSpriteSpec(
      imageKey: 'clipped_stripes',
      frames: List<SvgaFrameSpec>.generate(frames, (int f) {
        final double t = f / frames;
        final double shift = -80.0 + t * 160.0;
        return SvgaFrameSpec(
          alpha: 1.0,
          clipPath: 'M 256 60 L 452 256 L 256 452 L 60 256 Z',
          shapes: <SvgaShapeSpec>[
            const SvgaShapeSpec(
              type: 1,
              x: 40,
              y: 40,
              w: 432,
              h: 432,
              fillArgb: 0xFF1E3A5F,
            ),
            SvgaShapeSpec(
              type: 1,
              x: 196 + shift,
              y: 40,
              w: 44,
              h: 432,
              fillArgb: 0xFF38BDF8,
            ),
            SvgaShapeSpec(
              type: 1,
              x: 272 + shift,
              y: 40,
              w: 28,
              h: 432,
              fillArgb: 0xFFF472B6,
            ),
          ],
        );
      }),
    ),
    // Dashed stroke diamond outline (animated dash offset)
    SvgaSpriteSpec(
      imageKey: 'dashed_frame',
      frames: List<SvgaFrameSpec>.generate(frames, (int f) {
        return SvgaFrameSpec(
          alpha: 1.0,
          shapes: <SvgaShapeSpec>[
            SvgaShapeSpec(
              type: 0,
              pathD: 'M 256 60 L 452 256 L 256 452 L 60 256 Z',
              strokeArgb: 0xFFFACC15,
              strokeWidth: 8.0,
              lineCap: 1,
              lineJoin: 1,
              lineDashI: 24.0,
              lineDashII: 14.0,
              lineDashIII: f * 2.5,
            ),
          ],
        );
      }),
    ),
    // Blinking indicator testing zero-alpha hidden frames (`alpha = 0.0`)
    SvgaSpriteSpec(
      imageKey: 'blink_dot',
      frames: List<SvgaFrameSpec>.generate(frames, (int f) {
        final bool on = (f ~/ 5).isEven;
        return SvgaFrameSpec(
          alpha: on ? 1.0 : 0.0,
          shapes: const <SvgaShapeSpec>[
            SvgaShapeSpec(
              type: 2,
              x: 256,
              y: 256,
              rx: 34,
              ry: 34,
              fillArgb: 0xFF34D399,
              strokeArgb: 0xFFFFFFFF,
              strokeWidth: 4.0,
            ),
          ],
        );
      }),
    ),
  ];

  return SvgaBinaryWriter.encodeMovie(
    width: 512,
    height: 512,
    fps: 30,
    frames: frames,
    sprites: sprites,
  );
}

/// SVGA 3: Embedded PNG bitmap sprite combined with animated vector overlays
/// and affine scale/rotate transforms.
Uint8List _buildSvgaBitmapsMixed() {
  const int frames = 30;
  final Uint8List checkerPng = _buildSimplePng(64, 64);

  final List<SvgaSpriteSpec> sprites = <SvgaSpriteSpec>[
    SvgaSpriteSpec(
      imageKey: 'bg',
      frames: List<SvgaFrameSpec>.generate(
        frames,
        (_) => const SvgaFrameSpec(
          alpha: 1.0,
          shapes: <SvgaShapeSpec>[
            SvgaShapeSpec(
              type: 1,
              x: 0,
              y: 0,
              w: 512,
              h: 512,
              fillArgb: 0xFF151929,
            ),
          ],
        ),
      ),
    ),
    SvgaSpriteSpec(
      imageKey: 'checker_png',
      frames: List<SvgaFrameSpec>.generate(frames, (int f) {
        final double t = f / frames;
        final double ang = t * 2 * math.pi;
        final double sc = 2.0 + 0.4 * math.sin(ang);
        final double cs = math.cos(ang * 0.25) * sc;
        final double sn = math.sin(ang * 0.25) * sc;
        final double tx = 256.0 - (cs * 32.0 - sn * 32.0);
        final double ty = 256.0 - (sn * 32.0 + cs * 32.0);
        return SvgaFrameSpec(
          alpha: 0.95,
          width: 64.0,
          height: 64.0,
          a: cs,
          b: sn,
          c: -sn,
          d: cs,
          tx: tx,
          ty: ty,
        );
      }),
    ),
    SvgaSpriteSpec(
      imageKey: 'ring_overlay',
      frames: List<SvgaFrameSpec>.generate(frames, (int f) {
        final double t = f / frames;
        final double ang = -t * 2 * math.pi;
        final double cs = math.cos(ang);
        final double sn = math.sin(ang);
        return SvgaFrameSpec(
          alpha: 1.0,
          a: cs,
          b: sn,
          c: -sn,
          d: cs,
          tx: 256.0,
          ty: 256.0,
          shapes: f == 0
              ? const <SvgaShapeSpec>[
                  SvgaShapeSpec(
                    type: 2,
                    x: 0,
                    y: 0,
                    rx: 175,
                    ry: 175,
                    strokeArgb: 0xFF38BDF8,
                    strokeWidth: 6.0,
                    lineDashI: 30.0,
                    lineDashII: 20.0,
                  ),
                  SvgaShapeSpec(
                    type: 2,
                    x: 175,
                    y: 0,
                    rx: 18,
                    ry: 18,
                    fillArgb: 0xFFF97316,
                  ),
                ]
              : const <SvgaShapeSpec>[SvgaShapeSpec(type: 3)],
        );
      }),
    ),
  ];

  return SvgaBinaryWriter.encodeMovie(
    width: 512,
    height: 512,
    fps: 30,
    frames: frames,
    images: <String, Uint8List>{'checker_png': checkerPng},
    sprites: sprites,
  );
}

/// SVGA 4: Rich SVG path `d` verbs (cubic `C`, quad `Q`, `Z`), `ShapeType.KEEP`,
/// rounded `RECT`, and `ELLIPSE` with affine pulses.
Uint8List _buildSvgaPathsKeep() {
  const int frames = 30;
  final List<SvgaSpriteSpec> sprites = <SvgaSpriteSpec>[
    SvgaSpriteSpec(
      imageKey: 'bg',
      frames: List<SvgaFrameSpec>.generate(
        frames,
        (_) => const SvgaFrameSpec(
          alpha: 1.0,
          shapes: <SvgaShapeSpec>[
            SvgaShapeSpec(
              type: 1,
              x: 0,
              y: 0,
              w: 512,
              h: 512,
              fillArgb: 0xFF0F172A,
            ),
          ],
        ),
      ),
    ),
    SvgaSpriteSpec(
      imageKey: 'heart',
      frames: List<SvgaFrameSpec>.generate(frames, (int f) {
        final double t = f / frames;
        final double s = 1.0 + 0.18 * math.sin(t * 2 * math.pi);
        return SvgaFrameSpec(
          alpha: 1.0,
          a: s,
          b: 0,
          c: 0,
          d: s,
          tx: 256.0,
          ty: 265.0,
          shapes: f == 0
              ? const <SvgaShapeSpec>[
                  SvgaShapeSpec(
                    type: 0,
                    pathD:
                        'M 0 90 C -110 20 -130 -90 -55 -105 '
                        'C -15 -112 0 -75 0 -55 '
                        'C 0 -75 15 -112 55 -105 '
                        'C 130 -90 110 20 0 90 Z',
                    fillArgb: 0xFFEC4899,
                    strokeArgb: 0xFFFDF2F8,
                    strokeWidth: 5.0,
                    lineJoin: 1,
                  ),
                ]
              : const <SvgaShapeSpec>[SvgaShapeSpec(type: 3)],
        );
      }),
    ),
    SvgaSpriteSpec(
      imageKey: 'wave',
      frames: List<SvgaFrameSpec>.generate(frames, (int f) {
        final double dx = -30.0 + 60.0 * math.sin((f / frames) * 2 * math.pi);
        return SvgaFrameSpec(
          alpha: 0.9,
          a: 1,
          b: 0,
          c: 0,
          d: 1,
          tx: dx,
          ty: 0,
          shapes: f == 0
              ? const <SvgaShapeSpec>[
                  SvgaShapeSpec(
                    type: 0,
                    pathD: 'M 40 430 Q 148 370 256 430 Q 364 490 472 430',
                    strokeArgb: 0xFF22D3EE,
                    strokeWidth: 10.0,
                    lineCap: 1,
                  ),
                ]
              : const <SvgaShapeSpec>[SvgaShapeSpec(type: 3)],
        );
      }),
    ),
  ];

  return SvgaBinaryWriter.encodeMovie(
    width: 512,
    height: 512,
    fps: 30,
    frames: frames,
    sprites: sprites,
  );
}

// =============================================================================
// ANIMATED SVG (SMIL) EXAMPLES (4)
// =============================================================================

/// SVG 1: Radar & Motion Path — linear/radial gradients, `<filter>` Gaussian
/// blur, animated dashed `stroke-dashoffset`, `<animateMotion><mpath>` with
/// `rotate="auto"`, path morphing `d`, `<animateTransform>` rotate, static backdrop.
String _buildSvgRadar() {
  final StringBuffer sb = StringBuffer()
    ..writeln(
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="512" height="512">',
    )
    ..writeln('  <defs>')
    ..writeln('    <radialGradient id="bgGrad" cx="50%" cy="50%" r="55%">')
    ..writeln('      <stop offset="0%" stop-color="#1E293B"/>')
    ..writeln('      <stop offset="100%" stop-color="#090D16"/>')
    ..writeln('    </radialGradient>')
    ..writeln(
      '    <linearGradient id="sweepGrad" x1="0%" y1="0%" x2="100%" y2="100%">',
    )
    ..writeln('      <stop offset="0%" stop-color="#38BDF8"/>')
    ..writeln('      <stop offset="50%" stop-color="#818CF8"/>')
    ..writeln('      <stop offset="100%" stop-color="#F472B6"/>')
    ..writeln('    </linearGradient>')
    ..writeln(
      '    <filter id="glow"><feGaussianBlur stdDeviation="4"/></filter>',
    )
    ..writeln(
      '    <path id="flightPath" d="M 96 256 C 96 193.87 167.63 143.5 256 143.5 C 344.37 143.5 416 193.87 416 256 C 416 318.13 344.37 368.5 256 368.5 C 167.63 368.5 96 318.13 96 256 Z"/>',
    )
    ..writeln('  </defs>')
    ..writeln(
      '  <rect x="0" y="0" width="512" height="512" rx="36" fill="url(#bgGrad)"/>',
    )
    ..writeln('  <g id="editorGuides" visibility="hidden">')
    ..writeln(
      '    <rect x="10" y="10" width="492" height="492" stroke="#FF00FF" fill="none"/>',
    )
    ..writeln('  </g>')
    ..writeln('  <g id="staticRadarBackdrop">');

  for (int r = 56; r <= 224; r += 42) {
    sb.writeln(
      '    <circle cx="256" cy="256" r="$r" fill="none" stroke="#334155" stroke-width="1.5"/>',
    );
  }
  for (int i = 0; i < 12; i++) {
    final double a = i * math.pi / 6;
    final double x2 = 256 + math.cos(a) * 224;
    final double y2 = 256 + math.sin(a) * 224;
    sb.writeln(
      '    <line x1="256" y1="256" x2="${x2.toStringAsFixed(1)}" y2="${y2.toStringAsFixed(1)}" '
      'stroke="#1E293B" stroke-width="1.5"/>',
    );
  }
  sb
    ..writeln('  </g>')
    ..writeln(
      '  <path d="M 96 256 C 96 193.87 167.63 143.5 256 143.5 C 344.37 143.5 416 193.87 416 256 C 416 318.13 344.37 368.5 256 368.5 C 167.63 368.5 96 318.13 96 256 Z" '
      'fill="none" stroke="url(#sweepGrad)" stroke-width="4" opacity="0.85"/>',
    )
    ..writeln(
      '  <path d="M 64 446 L 448 446" fill="none" stroke="url(#sweepGrad)" stroke-width="4" stroke-dasharray="16 8">',
    )
    ..writeln(
      '    <animate attributeName="stroke-dashoffset" from="0" to="96" dur="3s" repeatCount="indefinite"/>',
    )
    ..writeln('  </path>')
    ..writeln('  <g id="sweepArm">')
    ..writeln(
      '    <animateTransform attributeName="transform" type="rotate" from="0 256 256" to="360 256 256" dur="3s" repeatCount="indefinite"/>',
    )
    ..writeln(
      '    <path d="M 256 256 L 256 44 A 212 212 0 0 1 362 72 Z" fill="#38BDF8" opacity="0.28"/>',
    )
    ..writeln(
      '    <line x1="256" y1="256" x2="256" y2="44" stroke="#7DD3FC" stroke-width="3" stroke-linecap="round"/>',
    )
    ..writeln('  </g>')
    ..writeln(
      '  <path fill="#818CF8" opacity="0.88" d="M 256 186 L 316 256 L 256 326 L 196 256 Z">',
    )
    ..writeln(
      '    <animate attributeName="d" dur="3s" repeatCount="indefinite" '
      'values="M 256 186 L 316 256 L 256 326 L 196 256 Z;'
      'M 256 166 L 346 256 L 256 346 L 166 256 Z;'
      'M 256 186 L 316 256 L 256 326 L 196 256 Z" '
      'keyTimes="0;0.5;1" calcMode="spline" keySplines="0.42 0 0.58 1;0.42 0 0.58 1"/>',
    )
    ..writeln(
      '    <animate attributeName="fill" dur="3s" repeatCount="indefinite" values="#818CF8;#F472B6;#38BDF8;#818CF8"/>',
    )
    ..writeln('  </path>')
    ..writeln(
      '  <circle cx="256" cy="256" r="24" fill="#38BDF8" filter="url(#glow)">',
    )
    ..writeln(
      '    <animate attributeName="r" values="20;36;20" dur="1.5s" repeatCount="indefinite" '
      'keyTimes="0;0.5;1" calcMode="spline" keySplines="0.42 0 0.58 1;0.42 0 0.58 1"/>',
    )
    ..writeln('  </circle>')
    ..writeln('  <g>')
    ..writeln(
      '    <animateMotion dur="3s" repeatCount="indefinite" rotate="auto">',
    )
    ..writeln('      <mpath href="#flightPath"/>')
    ..writeln('    </animateMotion>')
    ..writeln(
      '    <polygon points="18,0 -12,-10 -6,0 -12,10" fill="#FDE047" stroke="#FFFFFF" stroke-width="1.5"/>',
    )
    ..writeln('  </g>')
    ..writeln('</svg>');
  return sb.toString();
}

/// SVG 2: Transforms (`translate`, `scale`, `rotate`, `skewX`) & Basic Shapes
/// (`rect` animated `rx`/`width`/`height`, `circle` animated `r`/`fill`,
/// `ellipse`, `polygon`, `polyline`, `line`) with `keyTimes` + `keySplines`.
String _buildSvgTransformsAndShapes() {
  return '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="512" height="512">
  <rect x="0" y="0" width="512" height="512" fill="#111827"/>
  <!-- Animated rect: width, height, rx -->
  <rect x="52" y="52" width="120" height="80" rx="8" fill="#38BDF8" stroke="#E0F2FE" stroke-width="4">
    <animate attributeName="width" values="120;170;120" dur="2s" repeatCount="indefinite"/>
    <animate attributeName="rx" values="8;38;8" dur="2s" repeatCount="indefinite"/>
  </rect>
  <!-- Animated circle: r and fill color with keySplines -->
  <circle cx="370" cy="110" r="36" fill="#F43F5E">
    <animate attributeName="r" values="36;62;36" dur="2s" repeatCount="indefinite"
      keyTimes="0;0.5;1" calcMode="spline" keySplines="0.42 0 0.58 1;0.42 0 0.58 1"/>
    <animate attributeName="fill" values="#F43F5E;#FBBF24;#34D399;#F43F5E" dur="2s" repeatCount="indefinite"/>
  </circle>
  <!-- Translated & scaled ellipse -->
  <g transform="translate(130, 310)">
    <g>
      <animateTransform attributeName="transform" type="scale" values="0.8 1.2;1.25 0.8;0.8 1.2" dur="2s" repeatCount="indefinite"/>
      <ellipse cx="0" cy="0" rx="68" ry="42" fill="#A855F7" stroke="#F3E8FF" stroke-width="3"/>
    </g>
  </g>
  <!-- Rotating polygon -->
  <g>
    <animateTransform attributeName="transform" type="rotate" from="0 365 310" to="360 365 310" dur="2s" repeatCount="indefinite"/>
    <polygon points="365,244 422,290 400,362 330,362 308,290" fill="#10B981" stroke="#ECFDF5" stroke-width="4"/>
  </g>
  <!-- Translating polyline & line -->
  <g>
    <animateTransform attributeName="transform" type="translate" values="-24 0;24 0;-24 0" dur="2s" repeatCount="indefinite"/>
    <polyline points="72,448 140,408 208,448 276,408 344,448 412,408" fill="none" stroke="#FACC15" stroke-width="7" stroke-linecap="round" stroke-linejoin="round"/>
  </g>
  <line x1="64" y1="480" x2="448" y2="480" stroke="#64748B" stroke-width="4" stroke-linecap="round"/>
</svg>
''';
}

/// SVG 3: `<defs>`/`<use>` symbols, `<clipPath>`, `gradientUnits="userSpaceOnUse"`,
/// `<set>` discrete switches, elliptical arcs `A`, smooth curves `Q/S`,
/// and `fill-rule="evenodd"`.
String _buildSvgDefsClipsAndSet() {
  return '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="512" height="512">
  <defs>
    <linearGradient id="userGrad" gradientUnits="userSpaceOnUse" x1="40" y1="40" x2="472" y2="472">
      <stop offset="0%" stop-color="#0EA5E9"/>
      <stop offset="50%" stop-color="#6366F1"/>
      <stop offset="100%" stop-color="#EC4899"/>
    </linearGradient>
    <clipPath id="circleClip">
      <circle cx="150" cy="150" r="88"/>
    </clipPath>
    <g id="starSymbol">
      <polygon points="0,-32 9,-10 32,-10 14,5 20,28 0,14 -20,28 -14,5 -32,-10 -9,-10" fill="#FDE047"/>
    </g>
  </defs>
  <rect x="0" y="0" width="512" height="512" fill="#0F172A"/>
  <!-- Clipped gradient panel with animated moving stripe -->
  <g clip-path="url(#circleClip)">
    <rect x="50" y="50" width="200" height="200" fill="url(#userGrad)"/>
    <g>
      <animateTransform attributeName="transform" type="translate" values="-60 0;60 0;-60 0" dur="2s" repeatCount="indefinite"/>
      <rect x="130" y="50" width="38" height="200" fill="#FFFFFF" opacity="0.45"/>
    </g>
  </g>
  <!-- Even-odd donut cutout using path arcs (`A`) -->
  <path fill="#22D3EE" fill-rule="evenodd"
    d="M 365 75 A 75 75 0 1 0 365 225 A 75 75 0 1 0 365 75 Z M 365 112 A 38 38 0 1 0 365 188 A 38 38 0 1 0 365 112 Z"/>
  <!-- Reusable <use> symbol instances -->
  <use href="#starSymbol" x="120" y="365"/>
  <use href="#starSymbol" x="256" y="365"/>
  <use href="#starSymbol" x="392" y="365"/>
  <!-- <set> discrete color switch -->
  <rect x="196" y="430" width="120" height="44" rx="12" fill="#475569">
    <set attributeName="fill" to="#10B981" begin="0.8s" dur="0.8s"/>
  </rect>
</svg>
''';
}

/// SVG 4: Group opacity vs fill/stroke opacity, stroke caps/joins, animated
/// `stroke-width`, animated `opacity`, and animated `stroke-dasharray` offset.
String _buildSvgOpacityAndStrokes() {
  return '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="512" height="512">
  <rect x="0" y="0" width="512" height="512" fill="#0B1120"/>
  <!-- Three linecap comparisons -->
  <line x1="76" y1="88" x2="436" y2="88" stroke="#38BDF8" stroke-width="22" stroke-linecap="butt"/>
  <line x1="76" y1="140" x2="436" y2="140" stroke="#A78BFA" stroke-width="22" stroke-linecap="round"/>
  <line x1="76" y1="192" x2="436" y2="192" stroke="#FB7185" stroke-width="22" stroke-linecap="square"/>
  <!-- Animated stroke-width & color on dashed ring -->
  <circle cx="164" cy="356" r="88" fill="#1E293B" fill-opacity="0.85" stroke="#34D399" stroke-width="10" stroke-dasharray="26 14">
    <animate attributeName="stroke-width" values="6;16;6" dur="2s" repeatCount="indefinite"/>
    <animate attributeName="stroke" values="#34D399;#38BDF8;#34D399" dur="2s" repeatCount="indefinite"/>
  </circle>
  <!-- Group animated opacity with nested shapes -->
  <g opacity="1">
    <animate attributeName="opacity" values="0.25;1;0.25" dur="2s" repeatCount="indefinite"/>
    <rect x="292" y="276" width="152" height="152" rx="26" fill="#F59E0B" stroke="#FEF3C7" stroke-width="8" stroke-linejoin="bevel"/>
    <circle cx="368" cy="352" r="38" fill="#1E293B"/>
  </g>
</svg>
''';
}

// =============================================================================
// HELPERS
// =============================================================================

List<double> _hsvToRgb(double h, double s, double v) {
  final int i = (h * 6).floor();
  final double f = h * 6 - i;
  final double p = v * (1 - s);
  final double q = v * (1 - f * s);
  final double t = v * (1 - (1 - f) * s);
  return switch (i % 6) {
    0 => <double>[v, t, p],
    1 => <double>[q, v, p],
    2 => <double>[p, v, t],
    3 => <double>[p, q, v],
    4 => <double>[t, p, v],
    _ => <double>[v, p, q],
  };
}

/// Generates a minimal valid RGBA PNG checkerboard for SVGA bitmap testing.
Uint8List _buildSimplePng(int width, int height) {
  final BytesBuilder raw = BytesBuilder();
  for (int y = 0; y < height; y++) {
    raw.addByte(0); // filter type 0 (None)
    for (int x = 0; x < width; x++) {
      final bool light = ((x ~/ 8) + (y ~/ 8)).isEven;
      final bool border = x < 4 || y < 4 || x >= width - 4 || y >= height - 4;
      if (border) {
        raw.add(<int>[255, 255, 255, 255]);
      } else if (light) {
        raw.add(<int>[56, 189, 248, 255]);
      } else {
        raw.add(<int>[99, 102, 241, 255]);
      }
    }
  }
  final Uint8List idat = Uint8List.fromList(zlib.encode(raw.toBytes()));

  Uint8List chunk(String type, List<int> data) {
    final BytesBuilder b = BytesBuilder();
    final ByteData len = ByteData(4)..setUint32(0, data.length, Endian.big);
    final List<int> typeBytes = ascii.encode(type);
    b.add(len.buffer.asUint8List());
    b.add(typeBytes);
    b.add(data);
    final List<int> crcInput = <int>[...typeBytes, ...data];
    final ByteData crc = ByteData(4)
      ..setUint32(0, _crc32(crcInput), Endian.big);
    b.add(crc.buffer.asUint8List());
    return b.toBytes();
  }

  final ByteData ihdr = ByteData(13)
    ..setUint32(0, width, Endian.big)
    ..setUint32(4, height, Endian.big)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 6) // RGBA
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);

  final BytesBuilder png = BytesBuilder()
    ..add(<int>[137, 80, 78, 71, 13, 10, 26, 10])
    ..add(chunk('IHDR', ihdr.buffer.asUint8List()))
    ..add(chunk('IDAT', idat))
    ..add(chunk('IEND', const <int>[]));
  return png.toBytes();
}

int _crc32(List<int> data) {
  int crc = 0xFFFFFFFF;
  for (final int b in data) {
    crc ^= b;
    for (int k = 0; k < 8; k++) {
      crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : (crc >>> 1);
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
