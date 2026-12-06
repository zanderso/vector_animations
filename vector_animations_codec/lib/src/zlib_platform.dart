// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Conditional platform export for zlib compression/decompression.
///
/// Uses `dart:io` `ZLibCodec` on VM/Android/iOS/desktop (zero extra binary
/// footprint) and pure-Dart `package:archive` on Flutter Web.
library;

export 'zlib_web.dart' if (dart.library.io) 'zlib_io.dart';
