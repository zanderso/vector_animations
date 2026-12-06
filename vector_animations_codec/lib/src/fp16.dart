// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// IEEE 754 binary16 (half-precision float) encoding and decoding utilities.
///
/// Used by the size-optimized codec mode to halve storage for path coordinates
/// and keyframe values when full 32-bit precision is unnecessary.
library;

import 'dart:typed_data';

final ByteData _scratch = ByteData(4);

/// Maximum finite magnitude representable in IEEE 754 binary16 (`65504.0`).
const double kFp16MaxFinite = 65504.0;

/// Returns `true` when [value] can be encoded in IEEE 754 binary16 without
/// overflowing a finite value to infinity.
bool fitsInFp16Range(double value) =>
    !value.isFinite || value.abs() <= kFp16MaxFinite;

/// Encodes a 32-bit IEEE 754 floating-point value [value] into a 16-bit
/// half-precision bit pattern (`0..65535`) using IEEE 754 round-to-nearest-even.
int floatToHalf(double value) {
  _scratch.setFloat32(0, value, Endian.little);
  final int bits = _scratch.getUint32(0, Endian.little);

  final int sign = (bits >> 16) & 0x8000;
  int exponent = ((bits >> 23) & 0xFF) - 127 + 15;
  int mantissa = bits & 0x007FFFFF;

  if (exponent <= 0) {
    if (exponent < -10) {
      return sign;
    }
    // Subnormal half-precision with IEEE 754 round-to-nearest-even.
    final int sig = mantissa | 0x00800000;
    final int shift = 14 - exponent; // 14..24
    int sub = sig >> shift;
    final int halfBit = 1 << (shift - 1);
    final int rem = sig & ((1 << shift) - 1);
    if (rem > halfBit || (rem == halfBit && (sub & 1) != 0)) {
      sub += 1;
    }
    return sign | sub;
  } else if (exponent == 0xFF - 127 + 15) {
    if (mantissa == 0) {
      return sign | 0x7C00; // Infinity
    }
    mantissa >>= 13;
    return sign | 0x7C00 | mantissa | (mantissa == 0 ? 1 : 0); // NaN
  } else {
    // Normal half-precision with IEEE 754 round-to-nearest-even.
    final int halfMant = mantissa >> 13;
    final int rem = mantissa & 0x1FFF;
    int rounded = halfMant;
    if (rem > 0x1000 || (rem == 0x1000 && (halfMant & 1) != 0)) {
      rounded += 1;
      if (rounded == 0x0400) {
        rounded = 0;
        exponent += 1;
      }
    }
    if (exponent > 30) {
      return sign | 0x7C00; // Overflow to infinity
    }
    return sign | (exponent << 10) | rounded;
  }
}

/// Decodes a 16-bit IEEE 754 half-precision bit pattern [half] back to a Dart
/// `double`.
double halfToFloat(int half) {
  final int sign = (half & 0x8000) << 16;
  int exponent = (half >> 10) & 0x1F;
  int mantissa = half & 0x03FF;

  int bits;
  if (exponent == 0) {
    if (mantissa == 0) {
      bits = sign;
    } else {
      // Subnormal number
      exponent = 1;
      while ((mantissa & 0x0400) == 0) {
        mantissa <<= 1;
        exponent -= 1;
      }
      mantissa &= 0x03FF;
      bits = sign | ((exponent + 127 - 15) << 23) | (mantissa << 13);
    }
  } else if (exponent == 31) {
    bits = sign | 0x7F800000 | (mantissa << 13);
  } else {
    bits = sign | ((exponent + 127 - 15) << 23) | (mantissa << 13);
  }

  _scratch.setUint32(0, bits, Endian.little);
  return _scratch.getFloat32(0, Endian.little);
}
