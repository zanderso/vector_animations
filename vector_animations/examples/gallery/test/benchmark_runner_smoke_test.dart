// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations_example/benchmark_runner.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('DesktopBenchmarkSuite.allIds includes extended Rive and Marketplace targets', () {
    expect(DesktopBenchmarkSuite.allIds.length, greaterThanOrEqualTo(70));
    expect(DesktopBenchmarkSuite.allIds, contains('rive_rocket_bal'));
    expect(DesktopBenchmarkSuite.allIds, contains('rive_rewards_gpu'));
    expect(DesktopBenchmarkSuite.allIds, contains('mp_aquarium_size'));
    expect(DesktopBenchmarkSuite.allIds, contains('mp_pill_bal'));
  });

  test('DesktopBenchmarkSuite runs svg_size (shared+independent RSS) and svga_native (SVGAPainter)', () async {
    final BenchmarkRow svgRow = await DesktopBenchmarkSuite.runSingle('svg_size');
    expect(svgRow.assetBytes, greaterThan(0));
    expect(svgRow.frameCpuUs, greaterThan(0));
    expect(svgRow.rssMode, equals('independent'));
    expect(svgRow.rssSharedDeltaMb, isNotNull);
    expect(svgRow.toJson(), containsPair('rssMode', 'independent'));
    expect(svgRow.toJson().containsKey('rssSharedDeltaMb'), isTrue);

    final BenchmarkRow svgaRow = await DesktopBenchmarkSuite.runSingle('svga_native');
    expect(svgaRow.implementation, equals('package:flutter_svga (SVGAPainter)'));
    expect(svgaRow.assetBytes, greaterThan(0));
    expect(svgaRow.frameCpuUs, greaterThan(0));
    expect(svgaRow.gpuRasterUs, greaterThan(0));
  });
}
