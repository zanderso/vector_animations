// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:dotlottie_flutter/dotlottie_flutter.dart';
import 'package:flutter/material.dart';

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
      implLabel: 'Canonical (dotlottie_flutter)',
      assetNames: _kAssets,
      tileBuilder: (BuildContext ctx, int idx, String name, VoidCallback onLoaded) {
        return DotLottieView(
          key: ValueKey<String>('dotlottie_$name'),
          sourceType: 'asset',
          source: 'canonical/$name.json',
          autoplay: true,
          loop: true,
          useFrameInterpolation: true,
          fit: BoxFit.contain,
          onLoad: onLoaded,
          onRender: (_) => A2aTrace.recordExternalFrame(idx),
          onLoadError: () {
            // ignore: avoid_print
            print('A2A_ERROR dotlottie load failed: $name');
            onLoaded();
          },
        );
      },
    ),
  );
}
