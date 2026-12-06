// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Web stub for [FileAnimationLoader] on platforms without `dart:io`.
library;

import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'animation_loader.dart';

/// Stub [AnimationBytesLoader] for local files on platforms without `dart:io`.
@immutable
final class FileAnimationLoader extends AnimationBytesLoader {
  /// Creates a [FileAnimationLoader] wrapping [file].
  const FileAnimationLoader(this.file);

  /// Creates a [FileAnimationLoader] for a filesystem [path] (unsupported on web).
  const FileAnimationLoader.fromPath(String path) : file = path;

  /// Opaque file handle (unsupported on web).
  final Object file;

  @override
  Future<Uint8List> loadBytes(BuildContext? context) => Future<Uint8List>.error(
        UnsupportedError(
          'FileAnimationLoader is not supported on platforms without dart:io.',
        ),
      );

  @override
  Object cacheKey(BuildContext? context) => file;

  @override
  bool operator ==(Object other) =>
      other is FileAnimationLoader && other.file == file;

  @override
  int get hashCode => file.hashCode;
}
