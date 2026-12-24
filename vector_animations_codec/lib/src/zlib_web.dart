// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Pure-Dart zlib compression for platforms without `dart:io` (Flutter Web).
library;

import 'dart:typed_data';

import 'package:archive/archive.dart' show ZLibDecoder, ZLibEncoder;

final ZLibEncoder _encoder = ZLibEncoder();
final ZLibDecoder _decoder = ZLibDecoder();

/// Compresses [bytes] using pure-Dart zlib.
Uint8List zlibCompress(Uint8List bytes, {bool maxCompression = true}) {
  final List<int> encoded = _encoder.encode(
    bytes,
    level: maxCompression ? 9 : 6,
  );
  return encoded is Uint8List ? encoded : Uint8List.fromList(encoded);
}

/// Decompresses zlib-encoded [bytes] using pure-Dart zlib.
Uint8List zlibDecompress(Uint8List bytes) {
  if (bytes.length < 6 ||
      (bytes[0] & 0x0F) != 8 ||
      ((bytes[0] << 8) | bytes[1]) % 31 != 0) {
    throw const FormatException('Invalid zlib header.');
  }
  final List<int> decoded = _decoder.decodeBytes(bytes, verify: true);
  return decoded is Uint8List ? decoded : Uint8List.fromList(decoded);
}
