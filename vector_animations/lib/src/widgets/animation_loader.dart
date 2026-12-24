// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Asset and byte loaders for VANIM animated vector graphics.
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

export 'file_loader_stub.dart' if (dart.library.io) 'file_loader_io.dart';

/// Abstract delegate responsible for fetching raw VANIM binary bytes.
///
/// Mirrors the `BytesLoader` abstraction in Flutter's `vector_graphics`
/// package so animations can be loaded uniformly from asset bundles, memory,
/// files, or custom caches.
@immutable
abstract class AnimationBytesLoader {
  /// Creates an [AnimationBytesLoader].
  const AnimationBytesLoader();

  /// Loads the raw VANIM bytes for this animation.
  Future<Uint8List> loadBytes(BuildContext? context);

  /// Returns a stable key suitable for caching decoded animations.
  Object cacheKey(BuildContext? context) => this;
}

/// Loads a compiled VANIM asset from Flutter's [AssetBundle].
///
/// Works with both pre-compiled `.vanim` files and source assets transformed at
/// build time by `vector_animations_compiler` via `pubspec.yaml` `transformers:`.
@immutable
final class AssetAnimationLoader extends AnimationBytesLoader {
  /// Creates an [AssetAnimationLoader] for [assetName].
  const AssetAnimationLoader(
    this.assetName, {
    this.packageName,
    this.assetBundle,
  });

  /// Asset path declared in `pubspec.yaml` (either a pre-compiled `.vanim`
  /// file or a source animation compiled via `vector_animations_compiler`).
  final String assetName;

  /// Optional package name owning [assetName].
  final String? packageName;

  /// Optional explicit [AssetBundle]; defaults to [DefaultAssetBundle.of].
  final AssetBundle? assetBundle;

  String get _resolvedKey =>
      packageName != null ? 'packages/$packageName/$assetName' : assetName;

  AssetBundle _resolveBundle(BuildContext? context) =>
      assetBundle ??
      (context != null ? DefaultAssetBundle.of(context) : rootBundle);

  @override
  Future<Uint8List> loadBytes(BuildContext? context) async {
    final ByteData data = await _resolveBundle(context).load(_resolvedKey);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  @override
  Object cacheKey(BuildContext? context) =>
      (_resolveBundle(context), _resolvedKey);

  @override
  bool operator ==(Object other) =>
      other is AssetAnimationLoader &&
      other.assetName == assetName &&
      other.packageName == packageName &&
      other.assetBundle == assetBundle;

  @override
  int get hashCode => Object.hash(assetName, packageName, assetBundle);
}

/// Loads a compiled `.vanim` animation directly from an in-memory [Uint8List].
@immutable
final class MemoryAnimationLoader extends AnimationBytesLoader {
  /// Creates a [MemoryAnimationLoader] wrapping [bytes].
  const MemoryAnimationLoader(this.bytes, {this.key});

  /// Raw VANIM binary bytes.
  final Uint8List bytes;

  /// Optional explicit cache key (defaults to identity of [bytes]).
  final Object? key;

  @override
  Future<Uint8List> loadBytes(BuildContext? context) async => bytes;

  @override
  Object cacheKey(BuildContext? context) => key ?? this;

  @override
  bool operator ==(Object other) =>
      other is MemoryAnimationLoader &&
      (key != null || other.key != null
          ? key == other.key
          : identical(bytes, other.bytes));

  @override
  int get hashCode => key?.hashCode ?? identityHashCode(bytes);
}
