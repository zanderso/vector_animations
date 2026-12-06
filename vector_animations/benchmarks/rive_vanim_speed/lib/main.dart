// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/material.dart';
import 'package:vector_animations/vector_animations.dart';

import 'bench_harness.dart';

const List<String> _kAssets = <String>[
  'vehicles',
  'rive_little_machine',
  'rive_off_road_car',
  'rive_rating',
  'rive_rocket',
  'rive_bone_length_skills',
];

const String _kGoal = 'speed';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    BenchGridApp(
      appLabel: 'Rive',
      implLabel: 'VANIM ($_kGoal-optimized)',
      assetNames: _kAssets,
      tileBuilder: (BuildContext ctx, int idx, String name, VoidCallback onLoaded) {
        return VectorAnimation.asset(
          'assets/animations/$name.riv',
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
