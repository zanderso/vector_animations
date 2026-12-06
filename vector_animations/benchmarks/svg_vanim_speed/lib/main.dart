// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/material.dart';
import 'package:vector_animations/vector_animations.dart';

import 'bench_harness.dart';

const List<String> _kAssets = <String>[
  'complex_svg',
  'svg_transforms_shapes',
  'svg_defs_clips_set',
  'svg_ball_triangle',
  'svg_spinner_12dots',
  'svg_hearts',
];

const String _kGoal = 'speed';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    BenchGridApp(
      appLabel: 'SVG',
      implLabel: 'VANIM ($_kGoal-optimized)',
      assetNames: _kAssets,
      tileBuilder: (BuildContext ctx, int idx, String name, VoidCallback onLoaded) {
        return VectorAnimation.asset(
          'assets/animations/$name.svg',
          autoPlay: true,
          loopMode: AnimationLoopMode.loop,
          fit: BoxFit.contain,
          onLoaded: (_, __) => onLoaded(),
          errorBuilder: (_, Object err, ___) {
            // ignore: avoid_print
            print('A2A_ERROR vanim load failed: $name ($err)');
            onLoaded();
            return const Icon(Icons.error, color: Colors.red);
          },
        );
      },
    ),
  );
}
