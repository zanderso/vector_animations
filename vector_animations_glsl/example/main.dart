// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/widgets.dart';
import 'package:vector_animations_glsl/vector_animations_glsl.dart';

/// Minimal example demonstrating playback of a GLSL `.frag` vector animation
/// via [VectorAnimationShader.asset].
void main() => runApp(const GlslAnimationExampleApp());

/// Root widget showcasing [VectorAnimationShader.asset].
class GlslAnimationExampleApp extends StatelessWidget {
  /// Creates a [GlslAnimationExampleApp].
  const GlslAnimationExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: Color(0xFF0F172A),
        child: Center(
          child: VectorAnimationShader.asset(
            'shaders/spinner.frag',
            duration: Duration(seconds: 2),
            outPoint: 120,
            autoPlay: true,
            repeat: true,
            fit: BoxFit.contain,
          ),
        ),
      ),
    );
  }
}
