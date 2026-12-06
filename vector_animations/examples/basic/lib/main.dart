// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/material.dart';
import 'package:vector_animations/vector_animations.dart';

/// Sample assets declared in `pubspec.yaml` and compiled to VANIM binaries at
/// build time by `vector_animations_compiler`.
const List<(String label, String assetPath)> kTransformedExampleAssets =
    <(String, String)>[
  ('Animated SVG', 'assets/animations/svg_hearts.svg'),
  ('Lottie JSON', 'assets/animations/lottie_twitter_heart.json'),
  ('dotLottie', 'assets/animations/dotlottie_cat.lottie'),
  ('SVGA', 'assets/animations/svga_heartbeat.svga'),
  ('Rive', 'assets/animations/rive_rating.riv'),
  ('Lottie (size-optimized)', 'assets/size_optimized/complex_lottie.json'),
];

void main() {
  runApp(const BasicVectorAnimationsApp());
}

/// Minimal app playing build-time transformed vector animations.
class BasicVectorAnimationsApp extends StatelessWidget {
  const BasicVectorAnimationsApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'vector_animations Asset Transformer Demo',
      theme: ThemeData.dark(useMaterial3: true),
      home: Scaffold(
        appBar: AppBar(
          title: const Text('vector_animations (Asset Transformer)'),
        ),
        body: GridView.builder(
          padding: const EdgeInsets.all(16),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            mainAxisSpacing: 16,
            crossAxisSpacing: 16,
          ),
          itemCount: kTransformedExampleAssets.length,
          itemBuilder: (BuildContext context, int index) {
            final (String label, String assetPath) =
                kTransformedExampleAssets[index];
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: <Widget>[
                    Text(
                      label,
                      style: Theme.of(context).textTheme.titleSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: VectorAnimation.asset(
                        assetPath,
                        autoPlay: true,
                        loopMode: AnimationLoopMode.loop,
                        fit: BoxFit.contain,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
