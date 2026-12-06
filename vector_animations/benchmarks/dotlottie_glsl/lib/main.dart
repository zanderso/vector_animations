// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:vector_animations_glsl/vector_animations_glsl.dart';

import 'bench_harness.dart';

const List<String> _kAssets = <String>[
  'dotlottie_cat',
  'dotlottie_v2_multi_themes',
  'dotlottie_v2_pigeon',
  'dotlottie_v1_traffic_lights',
  'dotlottie_lf_vector',
  'dotlottie_lf_image',
];

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    BenchGridApp(
      appLabel: 'dotLottie',
      implLabel: 'GLSL FragmentShader (.frag)',
      assetNames: _kAssets,
      tileBuilder: (BuildContext ctx, int idx, String name, VoidCallback onLoaded) {
        return VectorAnimationShader.asset(
          'shaders/$name.frag',
          duration: const Duration(seconds: 3),
          outPoint: 120.0,
          repeat: true,
          autoPlay: true,
          fit: BoxFit.contain,
          programLoader: (String asset) async {
            final ui.FragmentProgram prog =
                await ui.FragmentProgram.fromAsset(asset);
            onLoaded();
            return prog;
          },
          errorBuilder: (_, Object err, ___) {
            // ignore: avoid_print
            print('A2A_ERROR glsl load failed: $name ($err)');
            onLoaded();
            return const Icon(Icons.error, color: Colors.red);
          },
        );
      },
    ),
  );
}
