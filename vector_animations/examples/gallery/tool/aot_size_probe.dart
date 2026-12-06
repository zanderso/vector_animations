// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:dotlottie_flutter/dotlottie_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_example/gen/dotdart_lotties.g.dart';

/// Minimal AOT binary size measurement harness controlled via
/// `--dart-define=PROBE=<mode>` so Dart's AOT tree-shaker retains ONLY the
/// requested animation/runtime branch inside `libapp.so`.
void main() {
  const String probe = String.fromEnvironment('PROBE', defaultValue: 'empty');
  final Widget child = switch (probe) {
    'vanim_runtime' => VectorAnimation.asset('assets/lottie_nested_paints_size.vanim'),
    'lottie_runtime' => DotLottieView(
        sourceType: 'asset',
        source: 'lottie_nested_paints.json',
        autoplay: true,
        loop: true,
      ),
    'dotdart_nested' => $DotdartLotties.lottieNestedPaints(),
    'dotdart_matte' => $DotdartLotties.lottie2parentsMatte(),
    'dotdart_trim' => $DotdartLotties.lottieAnimatedTrim(),
    'dotdart_complex' => $DotdartLotties.complexLottie(),
    'dotdart_tent' => $DotdartLotties.lottieTent(),
    'dotdart_job_cards' => $DotdartLotties.lottieJobCards(),
    'dotdart_all6' => Column(
        children: <Widget>[
          $DotdartLotties.lottieNestedPaints(),
          $DotdartLotties.lottie2parentsMatte(),
          $DotdartLotties.lottieAnimatedTrim(),
          $DotdartLotties.complexLottie(),
          $DotdartLotties.lottieTent(),
          $DotdartLotties.lottieJobCards(),
        ],
      ),
    _ => const SizedBox.shrink(),
  };
  runApp(Directionality(textDirection: TextDirection.ltr, child: child));
}
