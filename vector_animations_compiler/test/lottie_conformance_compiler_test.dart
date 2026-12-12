// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

/// Discovers all Lottie conformance test JSONs in
/// `test_corpus/lottie_test_files/data/` (excluding `*-meta.json`).
List<File> _discoverConformanceJsons() {
  final Directory root = Directory('../test_corpus/lottie_test_files/data');
  if (!root.existsSync()) {
    throw StateError(
      'Missing LottieFiles/test-files corpus at ${root.absolute.path}',
    );
  }
  final List<File> files = <File>[];
  for (final FileSystemEntity entity in root.listSync(recursive: true)) {
    if (entity is! File) continue;
    final String path = entity.path;
    if (!path.endsWith('.json') || path.endsWith('-meta.json')) continue;
    files.add(entity);
  }
  files.sort((File a, File b) => a.path.compareTo(b.path));
  return files;
}

void main() {
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  final List<File> conformanceFiles = _discoverConformanceJsons();

  test('discovers all 80 LottieFiles/test-files conformance JSONs', () {
    expect(conformanceFiles.length, equals(80));
  });

  group('LottieFiles/test-files compiler & codec conformance (all 80 files)',
      () {
    for (final File file in conformanceFiles) {
      final List<String> parts = file.path.split('/');
      final String label =
          '${parts[parts.length - 2]}/${parts.last.replaceAll('.json', '')}';

      test('$label compiles across all goals & Flutter GPU and round-trips',
          () {
        final Uint8List bytes = file.readAsBytesSync();
        for (final OptimizationGoal goal in OptimizationGoal.values) {
          final CompilationResult result = compiler.compileBytes(
            bytes,
            format: InputAnimationFormat.lottieJson,
            goal: goal,
          );
          expect(result.bytes, isNotEmpty);
          final VectorAnimationData decoded =
              const VectorAnimationsCodec().decode(result.bytes);
          expect(decoded.width, greaterThan(0));
          expect(decoded.height, greaterThan(0));
          expect(decoded.fps, greaterThan(0));
        }

        final FlutterGpuCompilationResult gpuResult =
            compiler.compileBytesToFlutterGpu(
          bytes,
          format: InputAnimationFormat.lottieJson,
        );
        expect(gpuResult.bytes, isNotEmpty);
      });
    }
  });
}
