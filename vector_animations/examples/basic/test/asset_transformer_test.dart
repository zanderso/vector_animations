// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_basic_example/main.dart';

void main() {
  testWidgets(
    'Flutter asset transformer compiles SVG, Lottie, dotLottie, SVGA, and Rive into VANIM binaries at build time',
    (WidgetTester tester) async {
      for (final (String label, String assetPath)
          in kTransformedExampleAssets) {
        final ByteData bundled = await rootBundle.load(assetPath);
        final Uint8List bytes = bundled.buffer.asUint8List(
          bundled.offsetInBytes,
          bundled.lengthInBytes,
        );

        // Bundled bytes must be a compiled VANIM stream, NOT the raw source file.
        expect(
          ByteData.sublistView(bytes).getUint32(0, Endian.little),
          equals(kVanimMagicNumber),
          reason: '$label ($assetPath) was not transformed into VANIM',
        );

        final VectorAnimationData decoded =
            const VectorAnimationsCodec().decode(bytes);
        expect(decoded.width, greaterThan(0.0), reason: label);
        expect(decoded.height, greaterThan(0.0), reason: label);

        // Size-optimized Lottie asset must be strictly smaller than its JSON source.
        if (assetPath.startsWith('assets/size_optimized/')) {
          final int rawLen = File(assetPath).lengthSync();
          expect(bytes.length, lessThan(rawLen));
        }
      }
    },
  );

  testWidgets(
    'Flutter asset transformer compiles --output-format=flutter_gpu into a valid VGPU binary',
    (WidgetTester tester) async {
      const String gpuAsset = 'assets/gpu_animations/lottie_twitter_heart.json';
      final ByteData bundled = await rootBundle.load(gpuAsset);
      final Uint8List bytes = bundled.buffer.asUint8List(
        bundled.offsetInBytes,
        bundled.lengthInBytes,
      );

      expect(
        ByteData.sublistView(bytes).getUint32(0, Endian.big),
        equals(kVgpuMagicNumber),
        reason: '$gpuAsset was not transformed into VGPU',
      );

      final VgpuData decoded = VgpuCodec.decode(bytes);
      expect(decoded.width, greaterThan(0.0));
      expect(decoded.height, greaterThan(0.0));
      expect(decoded.commandCount, greaterThan(0));
    },
  );

  testWidgets(
    'BasicVectorAnimationsApp loads and renders all build-time transformed VectorAnimation widgets',
    (WidgetTester tester) async {
      await tester.pumpWidget(const BasicVectorAnimationsApp());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(
        find.byType(VectorAnimation),
        findsNWidgets(kTransformedExampleAssets.length),
      );
      expect(tester.takeException(), isNull);
    },
  );
}
