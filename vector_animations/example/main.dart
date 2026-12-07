// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/widgets.dart';
import 'package:vector_animations/vector_animations.dart';

/// Minimal example demonstrating playback and interactive controls for a
/// build-time compiled VANIM asset (`vector_animations_compiler`).
void main() => runApp(const VectorAnimationExampleApp());

/// Root widget showcasing [VectorAnimation.asset] with [VectorAnimationControls].
class VectorAnimationExampleApp extends StatefulWidget {
  /// Creates a [VectorAnimationExampleApp].
  const VectorAnimationExampleApp({super.key});

  @override
  State<VectorAnimationExampleApp> createState() =>
      _VectorAnimationExampleAppState();
}

class _VectorAnimationExampleAppState extends State<VectorAnimationExampleApp> {
  final VectorAnimationController _controller = VectorAnimationController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: const Color(0xFF0F172A),
        child: Column(
          children: <Widget>[
            Expanded(
              child: Center(
                child: VectorAnimation.asset(
                  'assets/animations/hero.riv',
                  controller: _controller,
                  autoPlay: true,
                  loopMode: AnimationLoopMode.loop,
                  fit: BoxFit.contain,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: VectorAnimationControls(controller: _controller),
            ),
          ],
        ),
      ),
    );
  }
}
