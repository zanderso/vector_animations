// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Filesystem-backed [AnimationBytesLoader] for platforms with `dart:io`.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'animation_loader.dart';

/// Loads a compiled `.vanim` animation from a local filesystem [file].
@immutable
final class FileAnimationLoader extends AnimationBytesLoader {
  /// Creates a [FileAnimationLoader] reading from [file].
  const FileAnimationLoader(this.file);

  /// Creates a [FileAnimationLoader] reading from a filesystem [path].
  FileAnimationLoader.fromPath(String path) : file = File(path);

  /// Local `.vanim` file.
  final File file;

  @override
  Future<Uint8List> loadBytes(BuildContext? context) => file.readAsBytes();

  @override
  Object cacheKey(BuildContext? context) => file.path;

  @override
  bool operator ==(Object other) =>
      other is FileAnimationLoader && other.file.path == file.path;

  @override
  int get hashCode => file.path.hashCode;
}
