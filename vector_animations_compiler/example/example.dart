// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';

import 'package:vector_animations_compiler/vector_animations_compiler.dart';

/// Compiles an inline Animated SVG into a compact VANIM binary stream.
void main() {
  const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" viewBox="0 0 128 128">
  <circle cx="64" cy="64" r="32" fill="#2563EB">
    <animate attributeName="r" values="24;48;24" dur="1.5s" repeatCount="indefinite" />
  </circle>
</svg>
''';

  final VectorAnimationCompiler compiler = VectorAnimationCompiler();
  final CompilationResult result = compiler.compileBytes(
    Uint8List.fromList(utf8.encode(svg)),
  );

  // ignore: avoid_print
  print(
    'Compiled ${result.format.name}: '
    '${result.inputByteLength} bytes -> ${result.bytes.length} VANIM bytes',
  );
}
