// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/widgets.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';

/// Minimal example demonstrating playback of a build-time compiled `.vgpu`
/// animation via [FlutterGpuAnimationWidget].
void main() => runApp(const FlutterGpuExampleApp());

/// Root widget showcasing [FlutterGpuAnimationWidget.asset].
class FlutterGpuExampleApp extends StatelessWidget {
  /// Creates a [FlutterGpuExampleApp].
  const FlutterGpuExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: Color(0xFF0F172A),
        child: Center(
          child: FlutterGpuAnimationWidget.asset(
            'assets/animations/hero.json',
            autoplay: true,
            loop: true,
            fit: BoxFit.contain,
          ),
        ),
      ),
    );
  }
}
