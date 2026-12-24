// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Platform-specific zlib compression (VM/mobile/desktop via `dart:io`).
library;

import 'dart:io' show ZLibCodec;
import 'dart:typed_data';

final ZLibCodec _zlibLevel9 = ZLibCodec(level: 9);
final ZLibCodec _zlibDefault = ZLibCodec();

/// Compresses [bytes] using zlib (level 9 when [maxCompression] is true).
Uint8List zlibCompress(Uint8List bytes, {bool maxCompression = true}) {
  final List<int> encoded =
      (maxCompression ? _zlibLevel9 : _zlibDefault).encode(bytes);
  return encoded is Uint8List ? encoded : Uint8List.fromList(encoded);
}

/// Decompresses zlib-encoded [bytes].
Uint8List zlibDecompress(Uint8List bytes) {
  final List<int> decoded = _zlibDefault.decode(bytes);
  return decoded is Uint8List ? decoded : Uint8List.fromList(decoded);
}
