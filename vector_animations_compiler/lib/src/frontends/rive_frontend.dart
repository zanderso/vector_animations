// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Rive binary format (`.riv` v7+) compiler frontend and spec-compliant binary
/// writer for test fixtures.
///
/// Decodes the `"RIVE"` header, Table of Contents (ToC) backing-type table,
/// LEB128 varuint object stream, artboards (including background fills and
/// origin framing), shapes, parametric/vertex paths (including `StraightVertex`
/// corner fillets), fills/strokes/gradients, trim paths, world-space clipping
/// shapes, `DrawRules`/`DrawTarget` z-ordering, `Solo` nodes, skeletal bones,
/// linear animations (`KeyedObject`, `KeyedProperty`, `KeyFrameDouble`,
/// `KeyFrameColor`, `KeyFrameBool`, `KeyFrameId`, `CubicEaseInterpolator`,
/// `CubicInterpolator`), and interactive State Machines.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_animations_codec/vector_animations_codec.dart';

import '../ir/ir.dart';
import '../ir/path_math.dart';

part 'rive_frontend_animations.dart';
part 'rive_frontend_animations_tracks.dart';
part 'rive_frontend_artboard.dart';
part 'rive_frontend_artboard_live.dart';
part 'rive_frontend_artboard_shapes.dart';
part 'rive_frontend_artboard_text.dart';
part 'rive_frontend_constants.dart';
part 'rive_frontend_geometry.dart';
part 'rive_frontend_flex.dart';
part 'rive_frontend_joysticks.dart';
part 'rive_frontend_models.dart';
part 'rive_frontend_objects.dart';
part 'rive_frontend_rig.dart';
part 'rive_frontend_state_machine.dart';
part 'rive_frontend_ttf.dart';

/// Kind of out-of-band external Rive `FileAsset`.
enum RiveExternalAssetKind {
  /// External raster image asset (`ImageAsset`, type key `105`).
  image,

  /// External TrueType/OpenType font asset (`FontAsset`, type key `141`).
  font,

  /// External audio clip asset (`AudioAsset`, type key `406`).
  audio,
}

/// Descriptor passed to [RiveExternalAssetResolver] when a `.riv` file
/// declares an out-of-band `ImageAsset`, `FontAsset`, or `AudioAsset`
/// without embedded bytes.
final class RiveExternalAssetRequest {
  /// Creates a [RiveExternalAssetRequest].
  const RiveExternalAssetRequest({
    required this.kind,
    required this.assetId,
    required this.name,
    this.cdnUuid,
    this.cdnBaseUrl,
    this.fileExtension,
  });

  /// Asset category (`image`, `font`, or `audio`).
  final RiveExternalAssetKind kind;

  /// Numeric Rive `FileAsset.assetId` (or its 0-based asset table index when
  /// omitted in the stream).
  final int assetId;

  /// Authored `FileAsset.name` from the `.riv` stream.
  final String name;

  /// Optional CDN UUID from `FileAsset.cdnUuid` (formatted as a hyphenated
  /// lowercase UUID string when stored as 16 raw bytes).
  final String? cdnUuid;

  /// Optional CDN base URL from `FileAsset.cdnBaseUrl`.
  final String? cdnBaseUrl;

  /// Optional lowercase file extension inferred from [name] (without leading
  /// dot), or `null` when none is present.
  final String? fileExtension;
}

/// Callback resolving out-of-band Rive asset bytes at compile time.
///
/// Returning `null` (or empty bytes) leaves the asset unresolved and preserves
/// the existing placeholder/external behavior.
typedef RiveExternalAssetResolver = Uint8List? Function(
  RiveExternalAssetRequest request,
);

/// Compiles Rive binary (`.riv` v7+) files into [IrDocument].
final class RiveFrontend {
  /// Creates a [RiveFrontend].
  const RiveFrontend();

  /// Decodes a `.riv` binary stream and lowers it into an [IrDocument].
  ///
  /// When [externalAssetResolver] is provided, any out-of-band `ImageAsset`,
  /// `FontAsset`, or `AudioAsset` lacking embedded `FileAssetContents` bytes is
  /// passed to [externalAssetResolver] so its bytes can be embedded at compile
  /// time.
  IrDocument compile(
    Uint8List bytes, {
    bool enableNativeSkins = true,
    String? artboardName,
    bool pruneUnusedArtboards = false,
    bool includeAudio = true,
    RiveExternalAssetResolver? externalAssetResolver,
  }) {
    if (bytes.length < 8 ||
        bytes[0] != 0x52 ||
        bytes[1] != 0x49 ||
        bytes[2] != 0x56 ||
        bytes[3] != 0x45) {
      throw const FormatException(
        'Invalid Rive file: missing "RIVE" magic header.',
      );
    }

    final _RivReader reader = _RivReader(bytes)..skip(4);
    final int majorVersion = reader.readVarUint();
    reader.readVarUint(); // minorVersion
    if (majorVersion < 7) {
      throw FormatException(
        'Unsupported Rive major version $majorVersion (requires >= 7).',
      );
    }
    reader.readVarUint(); // fileId

    final Map<int, int> tocBackingTypes = _readRivTocBackingTypes(reader);
    final List<_RivObject> objects = _readRivObjects(reader, tocBackingTypes);

    return _lowerRiveObjects(
      objects,
      enableNativeSkins: enableNativeSkins,
      artboardName: artboardName,
      pruneUnusedArtboards: pruneUnusedArtboards,
      includeAudio: includeAudio,
      externalAssetResolver: externalAssetResolver,
    );
  }

  static Map<int, int> _readRivTocBackingTypes(_RivReader reader) {
    // Table of Contents: sequence of property keys terminated by 0, followed by
    // 2-bit backing types packed 4 per uint32 (LSB-first, matching
    // `RuntimeHeader.read` in `rive-runtime`).
    final List<int> tocKeys = <int>[];
    while (reader.hasMore) {
      final int key = reader.readVarUint();
      if (key == 0) break;
      tocKeys.add(key);
    }

    final Map<int, int> tocBackingTypes = <int, int>{};
    int curInt = 0;
    int curBit = 8;
    for (final int key in tocKeys) {
      if (curBit == 8) {
        curInt = reader.readUint32();
        curBit = 0;
      }
      tocBackingTypes[key] = (curInt >> curBit) & 0x03;
      curBit += 2;
    }
    return tocBackingTypes;
  }

  static List<_RivObject> _readRivObjects(
    _RivReader reader,
    Map<int, int> tocBackingTypes,
  ) {
    final List<_RivObject> objects = <_RivObject>[];
    while (reader.hasMore) {
      final int typeKey = reader.readVarUint();
      if (typeKey == 0) continue;
      final Map<int, Object> props = <int, Object>{};
      while (reader.hasMore) {
        final int propKey = reader.readVarUint();
        if (propKey == 0) break;
        final int backing = _knownBackingType(propKey) ??
            tocBackingTypes[propKey] ??
            RiveBackingType.uint;
        switch (backing) {
          case RiveBackingType.uint:
            props[propKey] = reader.readVarUint();
          case RiveBackingType.string:
            // Preserve raw bytes for all string/bytes ToC properties so
            // binary payloads (assets, indices, VM paths, unknown blobs) are
            // never corrupted by eager UTF-8 replacement decoding.
            props[propKey] = reader.readBytes();
          case RiveBackingType.float32:
            props[propKey] = reader.readFloat32();
          case RiveBackingType.color:
            props[propKey] = reader.readUint32();
          case RiveBackingType.callback:
            props[propKey] = 0;
        }
      }
      objects.add(_RivObject(typeKey, props));
    }
    return objects;
  }
}

/// Spec-compliant Rive v7 `.riv` binary stream writer for constructing test
/// fixtures and benchmark inputs.
final class RiveBinaryWriter {
  /// Creates a new [RiveBinaryWriter].
  RiveBinaryWriter({this.fileId = 1});

  /// File ID written to the header.
  final int fileId;

  final List<(int, Map<int, Object>)> _objects = <(int, Map<int, Object>)>[];
  final Map<int, int> _propTypes = <int, int>{};

  /// Appends a core object of [typeKey] with typed [properties].
  ///
  /// Property values must be `int` (uint or color via [RiveColor]), `double`
  /// (float32), `String` (utf-8 string), or `Uint8List` (raw bytes).
  int addObject(int typeKey, Map<int, Object> properties) {
    final int idx = _objects.length;
    for (final MapEntry<int, Object> entry in properties.entries) {
      final Object v = entry.value;
      final int backing = switch (v) {
        RiveColor _ => RiveBackingType.color,
        String _ => RiveBackingType.string,
        Uint8List _ => RiveBackingType.string,
        double _ => RiveBackingType.float32,
        int _ => RiveBackingType.uint,
        _ => throw ArgumentError('Unsupported Rive property value: $v'),
      };
      _propTypes[entry.key] = backing;
    }
    _objects.add((typeKey, properties));
    return idx;
  }

  /// Finalizes and returns the complete `.riv` binary bytes.
  Uint8List toBytes() {
    final AnimationWriteBuffer buf = AnimationWriteBuffer()
      ..putBytes(Uint8List.fromList(<int>[0x52, 0x49, 0x56, 0x45])) // "RIVE"
      ..putVarUint(7) // majorVersion
      ..putVarUint(0) // minorVersion
      ..putVarUint(fileId);

    // Emit ToC property keys + 0 terminator
    final List<int> keys = _propTypes.keys.toList()..sort();
    for (final int k in keys) {
      buf.putVarUint(k);
    }
    buf.putVarUint(0);

    // Emit packed 2-bit backing types, 4 keys per uint32 (matching Rive v7 spec)
    int packed = 0;
    for (int i = 0; i < keys.length; i++) {
      final int shift = (i % 4) * 2;
      packed |= (_propTypes[keys[i]]! & 0x03) << shift;
      if (shift == 6 || i == keys.length - 1) {
        buf.putUint32(packed);
        packed = 0;
      }
    }

    // Emit core objects
    for (final (int typeKey, Map<int, Object> props) in _objects) {
      buf.putVarUint(typeKey);
      for (final MapEntry<int, Object> e in props.entries) {
        buf.putVarUint(e.key);
        final Object v = e.value;
        switch (v) {
          case final RiveColor c:
            buf.putUint32(c.argb);
          case final String s:
            buf.putString(s);
          case final Uint8List raw:
            buf.putLengthPrefixedBytes(raw);
          case final double d:
            buf.putFloat32(d);
          case final int u:
            buf.putVarUint(u);
        }
      }
      buf.putVarUint(0);
    }

    return buf.takeBytes();
  }
}

/// Wrapper distinguishing a 32-bit ARGB color from an unsigned varuint when
/// writing Rive properties via [RiveBinaryWriter].
final class RiveColor {
  /// Wraps an ARGB32 color integer.
  const RiveColor(this.argb);

  /// 32-bit ARGB color value.
  final int argb;
}
