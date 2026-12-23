// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'rive_frontend.dart';

final class _RiveVertex {
  const _RiveVertex.straight(this.x, this.y, this.radius)
      : isCubic = false,
        inX = x,
        inY = y,
        outX = x,
        outY = y;

  const _RiveVertex.cubic(
    this.x,
    this.y,
    this.inX,
    this.inY,
    this.outX,
    this.outY,
  )   : isCubic = true,
        radius = 0.0;

  final bool isCubic;
  final double x;
  final double y;
  final double inX;
  final double inY;
  final double outX;
  final double outY;
  final double radius;
}

final class _VertexAnimBinding {
  const _VertexAnimBinding({
    required this.geometryId,
    required this.vertexObjIdxs,
    required this.closed,
    required this.transform,
    this.filletMask,
  });
  final int geometryId;
  final List<int> vertexObjIdxs;
  final bool closed;
  final Affine2D transform;
  final List<bool>? filletMask;
}

final class _RiveTrackTarget {
  const _RiveTrackTarget(this.kind, this.id, this.property);
  final TrackTargetKind kind;
  final int id;
  final AnimatedProperty property;
}

final class _RiveConverterInfo {
  _RiveConverterInfo({
    required this.typeKey,
    this.name,
    this.scaleParam = 1.0,
    this.opType,
    this.listVmIdx = 0,
    this.rangeMinIn = 0.0,
    this.rangeMaxIn = 100.0,
    this.hasExplicitRangeMaxIn = false,
    this.rangeMinOut = 0.0,
    this.rangeMaxOut = 1.0,
    this.rangeFlags = 0,
    this.toStringFlags = 0,
    this.toStringDecimals = 0,
    this.toStringColorFormat,
    this.interpDuration = 0.0,
    this.interpId = -1,
    this.interpEasing = DataConverterEasing.linear,
    this.interpElasticDir = 1,
    this.interpP1 = 0.0,
    this.interpP2 = 0.0,
    this.interpP3 = 1.0,
    this.interpP4 = 1.0,
    this.childConverterIds = const <int>[],
    this.valuePath,
  });
  final int typeKey;
  final String? name;
  final double scaleParam;
  final int? opType;
  final int listVmIdx;
  final double rangeMinIn;
  final double rangeMaxIn;
  final bool hasExplicitRangeMaxIn;
  final double rangeMinOut;
  final double rangeMaxOut;
  final int rangeFlags;
  final int toStringFlags;
  final int toStringDecimals;
  final String? toStringColorFormat;
  final double interpDuration;
  final int interpId;
  DataConverterEasing interpEasing;
  int interpElasticDir;
  double interpP1;
  double interpP2;
  double interpP3;
  double interpP4;
  final List<int> childConverterIds;
  List<int>? valuePath;
  int? formulaOp;
  double? formulaConst;
}

/// Returns `(left, top, width, height)` matching `package:rive`'s
/// `TransformComponent.constraintBounds` (`LayoutComponent` / `Artboard`;
/// collapsed `(0, 0, 0, 0)` for plain `Node`, `Bone`, `Shape`, or unloaded `Text`).
(double, double, double, double) _constraintTargetBounds(
  List<_RivObject> abObjs,
  int targetIdx,
) {
  if (targetIdx < 0 || targetIdx >= abObjs.length) {
    return (0.0, 0.0, 0.0, 0.0);
  }
  final _RivObject to = abObjs[targetIdx];
  if (to.typeKey == RiveTypeKey.layoutComponent) {
    final double w = to.flt(RivePropKey.width, 0.0);
    final double h = to.flt(RivePropKey.height, 0.0);
    return (0.0, 0.0, w, h);
  }
  if (to.typeKey == RiveTypeKey.artboard) {
    final double w = to.flt(RivePropKey.width, 0.0);
    final double h = to.flt(RivePropKey.height, 0.0);
    final double ox = to.flt(RivePropKey.artboardOriginX, 0.0);
    final double oy = to.flt(RivePropKey.artboardOriginY, 0.0);
    return (-w * ox, -h * oy, w, h);
  }
  return (0.0, 0.0, 0.0, 0.0);
}

final class _RivObject {
  _RivObject(this.typeKey, this.props);
  final int typeKey;
  final Map<int, Object> props;

  /// Out-of-band `DataBindContext` (`447`) objects immediately following this
  /// object in the Rive binary stream.
  final List<_RivObject> dataBinds = <_RivObject>[];

  String? str(int key) {
    final Object? v = props[key];
    if (v is String) return v;
    if (v is Uint8List) {
      return utf8.decode(v, allowMalformed: true);
    }
    return null;
  }

  Uint8List? bytes(int key) {
    final Object? v = props[key];
    if (v is Uint8List) return v;
    if (v is String) return Uint8List.fromList(utf8.encode(v));
    return null;
  }

  int u32(int key, int fallback) {
    final Object? v = props[key];
    return v is int ? v : fallback;
  }

  double flt(int key, double fallback) {
    final Object? v = props[key];
    if (v is double) return v;
    if (v is int) return v.toDouble();
    return fallback;
  }

  /// Decodes a LEB128 varuint byte sequence (`prop 582` / `prop 588`) into an
  /// integer path list `[vmIdx, propIdx, ...]`.
  List<int> pathIds(int key) {
    final Object? v = props[key];
    final Uint8List? raw = v is Uint8List
        ? v
        : (v is String ? Uint8List.fromList(utf8.encode(v)) : null);
    if (raw == null || raw.isEmpty) return const <int>[];
    final List<int> out = <int>[];
    int pos = 0;
    while (pos < raw.length) {
      int result = 0;
      int shift = 0;
      while (pos < raw.length) {
        final int b = raw[pos++];
        result |= (b & 0x7F) << shift;
        if ((b & 0x80) == 0) break;
        shift += 7;
      }
      out.add(result);
    }
    return out;
  }
}

final class _RivReader {
  _RivReader(this._bytes) : _data = ByteData.sublistView(_bytes);
  final Uint8List _bytes;
  final ByteData _data;
  int _pos = 0;

  bool get hasMore => _pos < _bytes.length;

  void skip(int n) => _pos = (_pos + n).clamp(0, _bytes.length);

  int readUint32() {
    if (_pos + 4 > _bytes.length) {
      throw const FormatException(
        'Truncated Rive stream while reading uint32.',
      );
    }
    final int v = _data.getUint32(_pos, Endian.little);
    _pos += 4;
    return v;
  }

  double readFloat32() {
    if (_pos + 4 > _bytes.length) {
      throw const FormatException(
        'Truncated Rive stream while reading float32.',
      );
    }
    final double v = _data.getFloat32(_pos, Endian.little);
    _pos += 4;
    return v;
  }

  int readVarUint() {
    if (_pos >= _bytes.length) {
      throw const FormatException(
        'Truncated Rive stream while reading varuint.',
      );
    }
    int result = 0;
    int shift = 0;
    while (_pos < _bytes.length) {
      final int b = _bytes[_pos++];
      if (shift >= 63) {
        throw const FormatException(
          'Malformed Rive varuint exceeds 64-bit bounds.',
        );
      }
      result |= (b & 0x7F) << shift;
      if ((b & 0x80) == 0) return result;
      shift += 7;
    }
    throw const FormatException(
      'Truncated Rive stream inside varuint.',
    );
  }

  Uint8List readBytes() {
    final int len = readVarUint();
    if (len < 0 || len > _bytes.length - _pos) {
      throw FormatException(
        'Truncated Rive stream: length-prefixed payload of $len bytes exceeds '
        'remaining ${_bytes.length - _pos} bytes.',
      );
    }
    final int end = _pos + len;
    final Uint8List out = Uint8List.fromList(_bytes.sublist(_pos, end));
    _pos = end;
    return out;
  }

  String readString() {
    final Uint8List raw = readBytes();
    return utf8.decode(raw, allowMalformed: true);
  }
}
