// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/material.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';

import 'bench_harness.dart';

const List<String> _kAssets = <String>[
  'vehicles',
  'rive_little_machine',
  'rive_off_road_car',
  'rive_rating',
  'rive_rocket',
  'rive_bone_length_skills',
];

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    BenchGridApp(
      appLabel: 'Rive',
      implLabel: 'Flutter GPU (.vgpu)',
      assetNames: _kAssets,
      tileBuilder: (BuildContext ctx, int idx, String name, VoidCallback onLoaded) {
        return FlutterGpuAnimationWidget.asset(
          'assets/animations/$name.riv',
          autoplay: true,
          loop: true,
          fit: BoxFit.contain,
          onRendererReady: (_) => onLoaded(),
          errorBuilder: (_, Object err, ___) {
            // ignore: avoid_print
            print('A2A_ERROR vgpu load failed: $name ($err)');
            onLoaded();
            return const Icon(Icons.error, color: Colors.red);
          },
        );
      },
    ),
  );
}
