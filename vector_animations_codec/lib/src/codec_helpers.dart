// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'codec.dart';

T _readEnum<T>(AnimationReadBuffer buf, List<T> values, String name) =>
    _enumAt(buf.getUint8(), values, name);

T _enumAt<T>(int idx, List<T> values, String name) {
  if (idx < 0 || idx >= values.length) {
    throw FormatException('Invalid $name enum index: $idx.');
  }
  return values[idx];
}

bool _isPrecompressedImageFormat(CodecImageFormat format) =>
    format == CodecImageFormat.png ||
    format == CodecImageFormat.jpeg ||
    format == CodecImageFormat.webp;

({bool useRawImage, bool useCompressedFont, bool useRawAudio, bool useTrailer})
    _resolveTrailerFlags(int flags) {
  final bool useRawImage = (flags & CodecFlags.rawImageTrailer) != 0;
  final bool useCompressedFont =
      (flags & CodecFlags.compressedFontTrailer) != 0;
  final bool useRawAudio = (flags & CodecFlags.rawAudioTrailer) != 0;
  return (
    useRawImage: useRawImage,
    useCompressedFont: useCompressedFont,
    useRawAudio: useRawAudio,
    useTrailer: useRawImage || useCompressedFont || useRawAudio,
  );
}

void _validateZlibHeader(Uint8List slice, String label) {
  if (slice.length < 2 ||
      (slice[0] & 0x0F) != 8 ||
      ((slice[0] * 256 + slice[1]) % 31) != 0) {
    throw FormatException('VANIM $label contains invalid zlib header.');
  }
}

void _writeUint16List(AnimationWriteBuffer out, Uint16List values) {
  out.putVarUint(values.length);
  for (int i = 0; i < values.length; i++) {
    out.putUint16(values[i]);
  }
}

void _writeUint16IntList(AnimationWriteBuffer out, List<int> values) {
  out.putVarUint(values.length);
  for (final int value in values) {
    out.putUint16(value);
  }
}

void _writeUint32List(AnimationWriteBuffer out, Uint32List values) {
  out.putVarUint(values.length);
  for (int i = 0; i < values.length; i++) {
    out.putUint32(values[i]);
  }
}

Uint16List _readUint16List(AnimationReadBuffer buf) {
  final int len = buf.getVarUint();
  buf.requireCount(len, minBytesPerItem: 2);
  final Uint16List out = Uint16List(len);
  for (int i = 0; i < len; i++) {
    out[i] = buf.getUint16();
  }
  return out;
}

Uint16List? _readOptionalUint16List(AnimationReadBuffer buf) {
  final Uint16List out = _readUint16List(buf);
  return out.isEmpty ? null : out;
}

List<int> _readUint16IntList(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 2);
  return List<int>.generate(count, (_) => buf.getUint16());
}

Uint32List _readUint32List(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 4);
  final Uint32List out = Uint32List(count);
  for (int i = 0; i < count; i++) {
    out[i] = buf.getUint32();
  }
  return out;
}

({Uint8List slice, int nextCursor}) _readTrailerSlice(
  AnimationReadBuffer buf,
  Uint8List bytes,
  int trailerCursor,
  String errorMessage,
) {
  final int byteLen = buf.getVarUint();
  if (byteLen < 0 || byteLen > bytes.length - trailerCursor) {
    throw FormatException(errorMessage);
  }
  return (
    slice: Uint8List.sublistView(bytes, trailerCursor, trailerCursor + byteLen),
    nextCursor: trailerCursor + byteLen,
  );
}

Int32List _quantizeCoords(Float32List coords, double quantScale) {
  final Int32List out = Int32List(coords.length);
  for (int i = 0; i < coords.length; i++) {
    out[i] = (coords[i] * quantScale).round();
  }
  return out;
}

Int32List? _tryQuantizeCoords(Float32List? coords, double quantScale) {
  if (coords == null || coords.isEmpty) {
    return null;
  }
  for (int i = 0; i < coords.length; i++) {
    final double v = coords[i];
    if (!v.isFinite || v.abs() > 5e5) {
      return null;
    }
  }
  return _quantizeCoords(coords, quantScale);
}

Int32List _quantizeCoordsOrThrow(
  Float32List coords,
  double quantScale,
  String kindLabel,
) {
  final Int32List out = Int32List(coords.length);
  for (int i = 0; i < coords.length; i++) {
    final double v = coords[i];
    if (!v.isFinite || v.abs() > 5e5) {
      throw FormatException(
        'Non-finite or out-of-range $kindLabel coordinate in quantized track.',
      );
    }
    out[i] = (v * quantScale).round();
  }
  return out;
}

void _writeQuantized2DDelta(
  AnimationWriteBuffer out,
  Float32List vals,
  double quantScale, {
  Int32List? outQuantized,
}) {
  int prev = 0;
  int other = 0;
  for (int i = 0; i < vals.length; i++) {
    final int q = (vals[i] * quantScale).round();
    out.putVarInt(q - prev);
    prev = other;
    other = q;
    if (outQuantized != null) {
      outQuantized[i] = q;
    }
  }
}

Float32List _readQuantized2DDelta(
  AnimationReadBuffer buf,
  int count,
  double invQuantScale, {
  Int32List? outQuantized,
}) {
  final Float32List out = Float32List(count);
  int prev = 0;
  int other = 0;
  for (int i = 0; i < count; i++) {
    final int q = prev + buf.getVarInt();
    prev = other;
    other = q;
    if (outQuantized != null) {
      outQuantized[i] = q;
    }
    out[i] = q * invQuantScale;
  }
  return out;
}

bool _canQuantizeTrack(TrackData track) {
  for (final KeyframeData kf in track.keyframes) {
    final Float32List? vals = kf.floatListValue;
    if (vals == null) continue;
    for (int i = 0; i < vals.length; i++) {
      final double v = vals[i];
      if (!v.isFinite || v.abs() > 5e5) return false;
    }
  }
  return true;
}

bool _coordsMatchRest(
  Float32List vals,
  Float32List? rest,
  double quantScale, {
  required bool useQuant,
}) {
  if (rest == null || rest.length != vals.length) {
    return false;
  }
  if (useQuant) {
    for (int i = 0; i < vals.length; i++) {
      if ((vals[i] * quantScale).round() != (rest[i] * quantScale).round()) {
        return false;
      }
    }
    return true;
  }
  for (int i = 0; i < vals.length; i++) {
    if (vals[i] != rest[i]) {
      return false;
    }
  }
  return true;
}

String _floatListSig(
  Float32List vals,
  double quantScale, {
  required bool useQuant,
}) {
  if (useQuant) {
    final StringBuffer sb = StringBuffer('q:');
    for (int i = 0; i < vals.length; i++) {
      if (i > 0) sb.write(',');
      sb.write((vals[i] * quantScale).round());
    }
    return sb.toString();
  }
  final Uint32List bits = vals.buffer.asUint32List(
    vals.offsetInBytes,
    vals.length,
  );
  final StringBuffer sb = StringBuffer('r:');
  for (int i = 0; i < bits.length; i++) {
    if (i > 0) sb.write(',');
    sb.write(bits[i]);
  }
  return sb.toString();
}

bool _floatListFitsInFp16(Float32List? values) {
  if (values == null) return true;
  for (int i = 0; i < values.length; i++) {
    if (!fitsInFp16Range(values[i])) return false;
  }
  return true;
}

bool _all4FitInFp16(double a, double b, double c, double d) =>
    fitsInFp16Range(a) &&
    fitsInFp16Range(b) &&
    fitsInFp16Range(c) &&
    fitsInFp16Range(d);

bool _deltaPathFitsInFp16(Float32List? coords) {
  if (coords == null) return true;
  double prev = 0.0;
  double other = 0.0;
  for (int i = 0; i < coords.length; i++) {
    final double v = coords[i];
    if (!fitsInFp16Range(v)) return false;
    final double d = v - prev;
    if (!fitsInFp16Range(d)) return false;
    final double next = prev + halfToFloat(floatToHalf(d));
    prev = other;
    other = next;
  }
  return true;
}

bool _pathsFitInFp16(
  VectorAnimationData data, {
  required bool deltaPaths,
}) {
  for (final GeometryData geom in data.geometries) {
    final bool fits = switch (geom.kind) {
      GeometryKind.staticPath => deltaPaths
          ? _deltaPathFitsInFp16(geom.coordinates)
          : _floatListFitsInFp16(geom.coordinates),
      GeometryKind.rect ||
      GeometryKind.ellipse ||
      GeometryKind.polystar =>
        _floatListFitsInFp16(geom.params),
      GeometryKind.morphPath || GeometryKind.uvMesh => true,
    };
    if (!fits) return false;
  }
  return true;
}

bool _keyframeFitsInFp16(
  KeyframeData kf,
  KeyframeValueType valueType, {
  required bool quantPath,
}) {
  if (kf.interpolation == InterpolationMode.cubicBezier &&
      !_all4FitInFp16(kf.easingX1, kf.easingY1, kf.easingX2, kf.easingY2)) {
    return false;
  }
  if (kf.hasSpatialTangents &&
      !_all4FitInFp16(
        kf.spatialOutX,
        kf.spatialOutY,
        kf.spatialInX,
        kf.spatialInY,
      )) {
    return false;
  }
  return switch (valueType) {
    KeyframeValueType.scalar => fitsInFp16Range(kf.scalarValue),
    KeyframeValueType.vec2 =>
      fitsInFp16Range(kf.vec2X) && fitsInFp16Range(kf.vec2Y),
    KeyframeValueType.floatList =>
      quantPath || _floatListFitsInFp16(kf.floatListValue),
    KeyframeValueType.color ||
    KeyframeValueType.boolVal ||
    KeyframeValueType.intVal =>
      true,
  };
}

bool _keyframesFitInFp16(
  VectorAnimationData data, {
  required bool deltaFloatLists,
}) {
  for (final AnimationClipData clip in data.animations) {
    for (final TrackData track in clip.tracks) {
      final bool quantPath = deltaFloatLists &&
          track.valueType == KeyframeValueType.floatList &&
          track.property == AnimatedProperty.pathVertices &&
          _canQuantizeTrack(track);
      for (final KeyframeData kf in track.keyframes) {
        if (!_keyframeFitsInFp16(kf, track.valueType, quantPath: quantPath)) {
          return false;
        }
      }
    }
  }
  return true;
}

int _findTtfTableOffset(ByteData bd, int numTables, int targetTag) {
  for (int i = 0; i < numTables; i++) {
    final int rec = 12 + i * 16;
    if (bd.getUint32(rec) == targetTag) {
      return bd.getUint32(rec + 8);
    }
  }
  return -1;
}

double? _parseTtfAscentRatio(Uint8List bytes) {
  if (bytes.length < 12) return null;
  final ByteData bd = ByteData.sublistView(bytes);
  final int numTables = bd.getUint16(4);
  if (12 + numTables * 16 > bytes.length) return null;
  final int headOff = _findTtfTableOffset(bd, numTables, 0x68656164);
  if (headOff < 0 || headOff + 20 > bytes.length) return null;
  final int upem = bd.getUint16(headOff + 18);
  if (upem <= 0) return null;

  final int os2Off = _findTtfTableOffset(bd, numTables, 0x4F532F32);
  if (os2Off >= 0 && os2Off + 72 <= bytes.length) {
    final int fsSelection = bd.getUint16(os2Off + 62);
    final int typoAsc = bd.getInt16(os2Off + 68);
    if ((fsSelection & 0x80) != 0 && typoAsc > 0) {
      return typoAsc / upem;
    }
  }

  final int hheaOff = _findTtfTableOffset(bd, numTables, 0x68686561);
  if (hheaOff >= 0 && hheaOff + 6 <= bytes.length) {
    final int hheaAsc = bd.getInt16(hheaOff + 4);
    if (hheaAsc > 0) return hheaAsc / upem;
  }
  return null;
}

bool _hasTtfVariableWght(Uint8List bytes) {
  if (bytes.length < 12) return false;
  final ByteData bd = ByteData.sublistView(bytes);
  final int numTables = bd.getUint16(4);
  if (12 + numTables * 16 > bytes.length) return false;
  final int fvarOff = _findTtfTableOffset(bd, numTables, 0x66766172); // 'fvar'
  if (fvarOff < 0 || fvarOff + 16 > bytes.length) return false;
  final int axesOffset = bd.getUint16(fvarOff + 4);
  final int axisCount = bd.getUint16(fvarOff + 8);
  final int axisSize = bd.getUint16(fvarOff + 10);
  if (axisSize < 20) return false;
  final int start = fvarOff + axesOffset;
  for (int i = 0; i < axisCount; i++) {
    final int pos = start + i * axisSize;
    if (pos + 4 > bytes.length) break;
    if (bd.getUint32(pos) == 0x77676874) {
      // 'wght'
      return true;
    }
  }
  return false;
}
