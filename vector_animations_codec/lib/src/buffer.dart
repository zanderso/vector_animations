// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Low-level little-endian binary read and write buffers with LEB128 varuint,
/// zigzag varint, IEEE 754 float32/fp16, and typed-array helpers.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'fp16.dart';

/// Growable little-endian binary write buffer used during VANIM encoding.
final class AnimationWriteBuffer {
  /// Creates a write buffer with an optional [initialCapacity] in bytes.
  AnimationWriteBuffer({int initialCapacity = 4096})
      : _bytes = Uint8List(initialCapacity) {
    _data = ByteData.view(_bytes.buffer);
  }

  Uint8List _bytes;
  late ByteData _data;
  int _offset = 0;
  final ByteData _f32Scratch = ByteData(4);

  double _roundToFloat32(double value) {
    _f32Scratch.setFloat32(0, value, Endian.little);
    return _f32Scratch.getFloat32(0, Endian.little);
  }

  /// Current number of written bytes.
  int get length => _offset;

  void _ensureCapacity(int needed) {
    final int required = _offset + needed;
    if (required <= _bytes.length) {
      return;
    }
    int newCap = _bytes.length * 2;
    while (newCap < required) {
      newCap *= 2;
    }
    final Uint8List grown = Uint8List(newCap);
    grown.setRange(0, _offset, _bytes);
    _bytes = grown;
    _data = ByteData.view(_bytes.buffer);
  }

  /// Writes an unsigned 8-bit integer.
  void putUint8(int value) {
    _ensureCapacity(1);
    _bytes[_offset++] = value & 0xFF;
  }

  /// Writes a boolean as a single byte (`0` or `1`).
  void putBool(bool value) => putUint8(value ? 1 : 0);

  /// Writes an unsigned 16-bit little-endian integer.
  void putUint16(int value) {
    _ensureCapacity(2);
    _data.setUint16(_offset, value, Endian.little);
    _offset += 2;
  }

  /// Writes an unsigned 32-bit little-endian integer.
  void putUint32(int value) {
    _ensureCapacity(4);
    _data.setUint32(_offset, value, Endian.little);
    _offset += 4;
  }

  /// Writes a signed 32-bit little-endian integer.
  void putInt32(int value) {
    _ensureCapacity(4);
    _data.setInt32(_offset, value, Endian.little);
    _offset += 4;
  }

  void _putRawVarUint64(int value) {
    int v = value;
    _ensureCapacity(10);
    while ((v & ~0x7F) != 0) {
      _bytes[_offset++] = (v & 0x7F) | 0x80;
      v >>>= 7;
    }
    _bytes[_offset++] = v & 0x7F;
  }

  /// Writes an unsigned integer using LEB128 variable-length encoding.
  void putVarUint(int value) {
    if (value < 0) {
      throw ArgumentError.value(value, 'value', 'Must be non-negative');
    }
    _putRawVarUint64(value);
  }

  /// Writes a signed integer using zigzag + LEB128 variable-length encoding.
  void putVarInt(int value) {
    final int zigzag = (value << 1) ^ (value >> 63);
    _putRawVarUint64(zigzag);
  }

  /// Writes an IEEE 754 32-bit float.
  void putFloat32(double value) {
    _ensureCapacity(4);
    _data.setFloat32(_offset, value, Endian.little);
    _offset += 4;
  }

  /// Writes an IEEE 754 16-bit half-precision float.
  void putFloat16(double value) {
    putUint16(floatToHalf(value));
  }

  /// Writes a float using either fp16 (when [halfPrecision] is true) or fp32.
  void putFloat(double value, {bool halfPrecision = false}) {
    if (halfPrecision) {
      putFloat16(value);
    } else {
      putFloat32(value);
    }
  }

  /// Writes raw [bytes] directly without a length prefix.
  void putBytes(Uint8List bytes) {
    _ensureCapacity(bytes.length);
    _bytes.setRange(_offset, _offset + bytes.length, bytes);
    _offset += bytes.length;
  }

  /// Writes a varuint-length-prefixed byte array.
  void putLengthPrefixedBytes(Uint8List bytes) {
    putVarUint(bytes.length);
    putBytes(bytes);
  }

  /// Writes a varuint-length-prefixed UTF-8 string.
  void putString(String value) {
    final Uint8List encoded = utf8.encode(value);
    putLengthPrefixedBytes(encoded);
  }

  /// Writes a length-prefixed [Float32List], optionally quantized to fp16
  /// and/or delta-encoded.
  void putFloatList(
    Float32List values, {
    bool halfPrecision = false,
    bool deltaEncode = false,
  }) {
    putVarUint(values.length);
    if (values.isEmpty) {
      return;
    }
    if (!deltaEncode) {
      if (halfPrecision) {
        _ensureCapacity(values.length * 2);
        for (int i = 0; i < values.length; i++) {
          _data.setUint16(_offset, floatToHalf(values[i]), Endian.little);
          _offset += 2;
        }
      } else {
        _ensureCapacity(values.length * 4);
        for (int i = 0; i < values.length; i++) {
          _data.setFloat32(_offset, values[i], Endian.little);
          _offset += 4;
        }
      }
      return;
    }

    // 2D delta encoding: store (x0, y0), then (dx, dy) relative to previous
    // pair (reduces dynamic range for fp16 and improves zlib compressibility).
    // Track quantized cumulative sums identically to [AnimationReadBuffer] so
    // float32/fp16 rounding error never accumulates monotonically.
    double prevX = 0.0;
    double prevY = 0.0;
    for (int i = 0; i < values.length; i++) {
      final double v = values[i];
      final double delta;
      if (i.isEven) {
        delta = v - prevX;
        final double qDelta = halfPrecision
            ? halfToFloat(floatToHalf(delta))
            : _roundToFloat32(delta);
        prevX += qDelta;
      } else {
        delta = v - prevY;
        final double qDelta = halfPrecision
            ? halfToFloat(floatToHalf(delta))
            : _roundToFloat32(delta);
        prevY += qDelta;
      }
      putFloat(delta, halfPrecision: halfPrecision);
    }
  }

  /// Returns a trimmed copy of the written bytes without retaining any
  /// over-allocated scratch capacity.
  Uint8List takeBytes() =>
      Uint8List.fromList(Uint8List.sublistView(_bytes, 0, _offset));
}

/// Sequential little-endian binary reader used during VANIM decoding.
final class AnimationReadBuffer {
  /// Creates a reader over [_bytes].
  AnimationReadBuffer(this._bytes)
      : _data = ByteData.sublistView(_bytes),
        _length = _bytes.length;

  /// Creates a reader over a `ByteData` slice.
  AnimationReadBuffer.fromByteData(ByteData data)
      : _bytes = Uint8List.view(
          data.buffer,
          data.offsetInBytes,
          data.lengthInBytes,
        ),
        _data = data,
        _length = data.lengthInBytes;

  final Uint8List _bytes;
  final ByteData _data;
  final int _length;
  int _offset = 0;

  /// Current byte cursor offset.
  int get offset => _offset;

  /// Total length in bytes.
  int get length => _length;

  /// Remaining unread bytes.
  int get remaining => _length - _offset;

  /// Whether at least one byte remains to be read.
  bool get hasRemaining => _offset < _length;

  void _checkBounds(int count) {
    if (count < 0 || count > _length - _offset) {
      throw FormatException(
        'Unexpected end of VANIM stream at offset $_offset '
        '(needed $count bytes, remaining ${_length - _offset}).',
      );
    }
  }

  /// Validates that [count] items requiring at least [minBytesPerItem] bytes
  /// each can fit in the remaining buffer before allocating collections.
  void requireCount(int count, {int minBytesPerItem = 1}) {
    if (count < 0) {
      throw FormatException('Negative VANIM item count: $count.');
    }
    if (count == 0) {
      return;
    }
    final int minBytes = minBytesPerItem < 1 ? 1 : minBytesPerItem;
    if (count > (_length - _offset) ~/ minBytes) {
      throw FormatException(
        'VANIM item count $count exceeds remaining ${_length - _offset} bytes '
        'at offset $_offset (min $minBytes bytes/item).',
      );
    }
  }

  /// Reads an unsigned 8-bit integer.
  int getUint8() {
    _checkBounds(1);
    return _bytes[_offset++];
  }

  /// Reads a boolean byte.
  bool getBool() => getUint8() != 0;

  /// Reads an unsigned 16-bit little-endian integer.
  int getUint16() {
    _checkBounds(2);
    final int value = _data.getUint16(_offset, Endian.little);
    _offset += 2;
    return value;
  }

  /// Reads an unsigned 32-bit little-endian integer.
  int getUint32() {
    _checkBounds(4);
    final int value = _data.getUint32(_offset, Endian.little);
    _offset += 4;
    return value;
  }

  /// Reads a signed 32-bit little-endian integer.
  int getInt32() {
    _checkBounds(4);
    final int value = _data.getInt32(_offset, Endian.little);
    _offset += 4;
    return value;
  }

  int _getRawVarUint64({required bool allowBit63}) {
    int result = 0;
    int shift = 0;
    while (true) {
      final int byte = getUint8();
      if (shift == 63) {
        if (!allowBit63 || (byte & 0xFE) != 0) {
          throw const FormatException('LEB128 varuint overflow.');
        }
      }
      result |= (byte & 0x7F) << shift;
      if ((byte & 0x80) == 0) {
        return result;
      }
      shift += 7;
      if (shift > 63) {
        throw const FormatException('LEB128 varuint overflow.');
      }
    }
  }

  /// Reads an LEB128 unsigned variable-length integer (non-negative).
  int getVarUint() => _getRawVarUint64(allowBit63: false);

  /// Reads a zigzag + LEB128 signed variable-length integer.
  int getVarInt() {
    final int zigzag = _getRawVarUint64(allowBit63: true);
    return (zigzag >>> 1) ^ -(zigzag & 1);
  }

  /// Reads an IEEE 754 32-bit float.
  double getFloat32() {
    _checkBounds(4);
    final double value = _data.getFloat32(_offset, Endian.little);
    _offset += 4;
    return value;
  }

  /// Reads an IEEE 754 16-bit half-precision float.
  double getFloat16() => halfToFloat(getUint16());

  /// Reads a float encoded as either fp16 or fp32.
  double getFloat({bool halfPrecision = false}) =>
      halfPrecision ? getFloat16() : getFloat32();

  /// Reads [count] raw bytes as a view.
  Uint8List getBytes(int count) {
    _checkBounds(count);
    final Uint8List slice =
        Uint8List.sublistView(_bytes, _offset, _offset + count);
    _offset += count;
    return slice;
  }

  /// Reads a varuint-length-prefixed byte slice.
  Uint8List getLengthPrefixedBytes() => getBytes(getVarUint());

  /// Reads a varuint-length-prefixed UTF-8 string.
  String getString() => utf8.decode(getLengthPrefixedBytes());

  /// Reads a length-prefixed [Float32List], reversing fp16 quantization and/or
  /// 2D delta encoding if enabled.
  Float32List getFloatList({
    bool halfPrecision = false,
    bool deltaEncode = false,
  }) {
    final int count = getVarUint();
    if (count == 0) {
      return Float32List(0);
    }
    final int elemBytes = halfPrecision ? 2 : 4;
    requireCount(count, minBytesPerItem: elemBytes);
    final Float32List result = Float32List(count);
    if (!deltaEncode) {
      if (halfPrecision) {
        for (int i = 0; i < count; i++) {
          result[i] = halfToFloat(_data.getUint16(_offset, Endian.little));
          _offset += 2;
        }
      } else {
        for (int i = 0; i < count; i++) {
          result[i] = _data.getFloat32(_offset, Endian.little);
          _offset += 4;
        }
      }
      return result;
    }

    double prevX = 0.0;
    double prevY = 0.0;
    for (int i = 0; i < count; i++) {
      final double delta = getFloat(halfPrecision: halfPrecision);
      if (i.isEven) {
        prevX += delta;
        result[i] = prevX;
      } else {
        prevY += delta;
        result[i] = prevY;
      }
    }
    return result;
  }
}
