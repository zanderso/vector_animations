// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/material.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';

import 'bench_harness.dart';

const List<String> _kAssets = <String>[
  'complex_lottie',
  'lottie_pin_jump',
  'lottie_logo1',
  'lottie_twitter_heart',
  'lottie_happy2016',
  'lottie_merge_paths_battery',
];

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    BenchGridApp(
      appLabel: 'Lottie',
      implLabel: 'Flutter GPU (.vgpu)',
      assetNames: _kAssets,
      tileBuilder: (BuildContext ctx, int idx, String name, VoidCallback onLoaded) {
        return FlutterGpuAnimationWidget.asset(
          'assets/animations/$name.json',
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
