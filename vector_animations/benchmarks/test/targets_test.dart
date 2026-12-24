// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:test/test.dart';
import 'package:vector_animations_benchmarks/vector_animations_benchmarks.dart';

void main() {
  group('BenchmarkTarget catalog & filterTargets', () {
    test('catalog contains all 26 unique benchmark apps', () {
      expect(kBenchmarkTargets.length, equals(26));
      final Set<String> dirs =
          kBenchmarkTargets.map((BenchmarkTarget t) => t.appDir).toSet();
      expect(dirs.length, equals(26));
    });

    test('default filter returns canonical + vanim_size baseline (11 apps)',
        () {
      final List<BenchmarkTarget> baseline = filterTargets(kBenchmarkTargets);
      expect(baseline.length, equals(11));
      for (final BenchmarkTarget t in baseline) {
        expect(
          t.mode == BenchmarkMode.canonical ||
              t.mode == BenchmarkMode.vanimSize,
          isTrue,
        );
      }
    });

    test('mode=all returns every target', () {
      final List<BenchmarkTarget> all =
          filterTargets(kBenchmarkTargets, modeFilter: 'all');
      expect(all.length, equals(26));
    });

    test('specific mode filters accurately across all modes', () {
      expect(
        filterTargets(kBenchmarkTargets, modeFilter: 'canonical').length,
        equals(6),
      );
      expect(
        filterTargets(kBenchmarkTargets, modeFilter: 'vanim_size').length,
        equals(5),
      );
      expect(
        filterTargets(kBenchmarkTargets, modeFilter: 'vanim_speed').length,
        equals(5),
      );
      expect(
        filterTargets(kBenchmarkTargets, modeFilter: 'vgpu').length,
        equals(5),
      );
      expect(
        filterTargets(kBenchmarkTargets, modeFilter: 'glsl').length,
        equals(5),
      );
    });

    test('name substring filter combines with mode filter', () {
      final List<BenchmarkTarget> matches = filterTargets(
        kBenchmarkTargets,
        modeFilter: 'all',
        nameFilter: 'rive_',
      );
      expect(matches.length, equals(6));
      expect(
        matches.map((BenchmarkTarget t) => t.appDir),
        containsAll(<String>[
          'rive_canonical_rive',
          'rive_canonical_flutter',
          'rive_vanim_size',
          'rive_vanim_speed',
          'rive_vgpu',
          'rive_glsl',
        ]),
      );
    });

    test('exact appDir match takes precedence over substring match', () {
      final List<BenchmarkTarget> exact = filterTargets(
        kBenchmarkTargets,
        modeFilter: 'vanim_size',
        nameFilter: 'lottie_vanim_size',
      );
      expect(exact.map((BenchmarkTarget t) => t.appDir),
          equals(<String>['lottie_vanim_size']));

      final List<BenchmarkTarget> substr = filterTargets(
        kBenchmarkTargets,
        modeFilter: 'vanim_size',
        nameFilter: 'lottie',
      );
      expect(
        substr.map((BenchmarkTarget t) => t.appDir),
        equals(<String>['lottie_vanim_size', 'dotlottie_vanim_size']),
      );
    });

    test('unknown mode throws FormatException', () {
      expect(
        () => filterTargets(kBenchmarkTargets, modeFilter: 'bogus'),
        throwsFormatException,
      );
    });

    test('product names and Android package IDs match platform conventions',
        () {
      const BenchmarkTarget t =
          BenchmarkTarget('lottie_vanim_size', BenchmarkMode.vanimSize);
      expect(t.macosProductName, equals('bench_lottie_vanim_size'));
      expect(t.linuxBinaryName, equals('bench_lottie_vanim_size'));
      expect(t.androidPackageId, equals('com.example.bench_lottie_vanim_size'));
    });
  });
}
