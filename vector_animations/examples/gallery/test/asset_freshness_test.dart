// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Automated freshness guard ensuring precompiled `.vanim` and `.frag` assets
/// shipped in `vector_animations/examples/gallery/assets/` and `shaders/` stay
/// byte-for-byte in sync with the current compiler.
///
/// Without this check, stale precompiled assets on disk can silently mask
/// compiler regressions across screenshot, state-machine, and widget tests.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

const Map<String, InputAnimationFormat> _extToFormat =
    <String, InputAnimationFormat>{
  '.riv': InputAnimationFormat.rive,
  '.json': InputAnimationFormat.lottieJson,
  '.lottie': InputAnimationFormat.dotLottie,
  '.tgs': InputAnimationFormat.tgs,
  '.svga': InputAnimationFormat.svga,
  '.svg': InputAnimationFormat.svg,
};

bool _bytesEqual(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

void main() {
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();

  test(
    'All shipped balanced .vanim assets and bare aliases match fresh compilation',
    () {
      final Directory assetsDir = Directory('assets');
      expect(assetsDir.existsSync(), isTrue);

      // Map base key -> (source file, format) for every source asset in assets/.
      final Map<String, (File, InputAnimationFormat)> sources =
          <String, (File, InputAnimationFormat)>{};
      for (final FileSystemEntity entity in assetsDir.listSync()) {
        if (entity is! File) continue;
        final String name = entity.uri.pathSegments.last;
        for (final MapEntry<String, InputAnimationFormat> ext
            in _extToFormat.entries) {
          if (name.endsWith(ext.key)) {
            final String key = name.substring(0, name.length - ext.key.length);
            sources[key] = (entity, ext.value);
            break;
          }
        }
      }

      final List<String> stale = <String>[];
      int checked = 0;
      final List<String> keys = sources.keys.toList()..sort();
      for (final String key in keys) {
        final File balancedFile = File('assets/${key}_balanced.vanim');
        if (!balancedFile.existsSync()) continue;
        final (File srcFile, InputAnimationFormat fmt) = sources[key]!;
        final Uint8List raw = srcFile.readAsBytesSync();
        final Uint8List fresh = compiler
            .compileBytes(raw, format: fmt, goal: OptimizationGoal.balanced)
            .bytes;
        final Uint8List shipped = balancedFile.readAsBytesSync();
        checked++;
        if (!_bytesEqual(shipped, fresh)) {
          stale.add(
            'assets/${key}_balanced.vanim (shipped=${shipped.length}B, fresh=${fresh.length}B)',
          );
        }
        final File bareAlias = File('assets/$key.vanim');
        if (bareAlias.existsSync()) {
          final Uint8List aliasBytes = bareAlias.readAsBytesSync();
          if (!_bytesEqual(aliasBytes, fresh)) {
            stale.add(
              'assets/$key.vanim (shipped=${aliasBytes.length}B, fresh=${fresh.length}B)',
            );
          }
        }
      }

      expect(checked, greaterThan(50));
      expect(
        stale,
        isEmpty,
        reason:
            'Shipped .vanim assets are stale vs current compiler; re-run '
            '`dart run tool/generate_assets.dart` in vector_animations/examples/gallery:\n'
            '${stale.join('\n')}',
      );
    },
  );

  test('All shipped GLSL .frag shaders match fresh compilation', () {
    final Directory shadersDir = Directory('shaders');
    expect(shadersDir.existsSync(), isTrue);

    final List<String> stale = <String>[];
    int checked = 0;
    final List<File> frags = shadersDir
        .listSync()
        .whereType<File>()
        .where((File f) => f.path.endsWith('.frag'))
        .toList()
      ..sort((File a, File b) => a.path.compareTo(b.path));

    for (final File frag in frags) {
      final String name = frag.uri.pathSegments.last;
      final String key = name.substring(0, name.length - '.frag'.length);
      File? srcFile;
      InputAnimationFormat? fmt;
      for (final MapEntry<String, InputAnimationFormat> ext
          in _extToFormat.entries) {
        final File candidate = File('assets/$key${ext.key}');
        if (candidate.existsSync()) {
          srcFile = candidate;
          fmt = ext.value;
          break;
        }
      }
      if (srcFile == null || fmt == null) continue;
      final String fresh = compiler
          .compileBytesToGlsl(
            srcFile.readAsBytesSync(),
            format: fmt,
            goal: OptimizationGoal.balanced,
          )
          .shader
          .glslSource;
      final String shipped = frag.readAsStringSync();
      checked++;
      if (shipped != fresh) {
        stale.add(
          'shaders/$name (shipped=${shipped.length} chars, fresh=${fresh.length} chars)',
        );
      }
    }

    expect(checked, greaterThan(20));
    expect(
      stale,
      isEmpty,
      reason:
          'Shipped .frag shaders are stale vs current compiler; re-run '
          '`dart run tool/generate_assets.dart` in vector_animations/examples/gallery:\n'
          '${stale.join('\n')}',
    );
  });
}
