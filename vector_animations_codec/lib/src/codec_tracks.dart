// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'codec.dart';

final class _TrackEncodeContext {
  const _TrackEncodeContext({
    required this.fp16Keyframes,
    required this.deltaFloatLists,
    required this.geometries,
    required this.poolIndexBySig,
  });

  final bool fp16Keyframes;
  final bool deltaFloatLists;
  final List<GeometryData> geometries;
  final Map<String, int> poolIndexBySig;

  double get quantScale => fp16Keyframes ? 8.0 : 16.0;
}

final class _TrackDecodeContext {
  const _TrackDecodeContext({
    required this.fp16Keyframes,
    required this.deltaFloatLists,
    required this.geometries,
    required this.floatListPool,
  });

  final bool fp16Keyframes;
  final bool deltaFloatLists;
  final List<GeometryData> geometries;
  final List<Float32List> floatListPool;

  double get quantScale => fp16Keyframes ? 8.0 : 16.0;
}

void _writeAnimationsSection(
  AnimationWriteBuffer out,
  List<AnimationClipData> animations,
  _TrackEncodeContext ctx,
) {
  if (animations.isEmpty) return;
  out
    ..putUint8(SectionTag.animations)
    ..putVarUint(animations.length);
  for (final AnimationClipData clip in animations) {
    final int loopByte =
        clip.loopMode.index | (clip.events.isNotEmpty ? 0x80 : 0);
    out
      ..putUint16(clip.nameId)
      ..putVarUint(clip.compositionIndex)
      ..putFloat32(clip.fps)
      ..putFloat32(clip.inPoint)
      ..putFloat32(clip.outPoint)
      ..putUint8(loopByte)
      ..putFloat32(clip.speed)
      ..putVarUint(clip.tracks.length);
    for (final TrackData track in clip.tracks) {
      _writeTrack(out, track, ctx);
    }
    if (clip.events.isNotEmpty) {
      out.putVarUint(clip.events.length);
      for (final AnimationEventData ev in clip.events) {
        out
          ..putFloat32(ev.frame)
          ..putUint16(ev.nameId);
      }
    }
  }
}

List<AnimationClipData> _readAnimationsSection(
  AnimationReadBuffer buf,
  _TrackDecodeContext ctx,
) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 21);
  return List<AnimationClipData>.generate(count, (_) {
    final int nameId = buf.getUint16();
    final int compIndex = buf.getVarUint();
    final double clipFps = buf.getFloat32();
    final double clipIn = buf.getFloat32();
    final double clipOut = buf.getFloat32();
    final int loopByte = buf.getUint8();
    final AnimationLoopMode loopMode = _enumAt(
      loopByte & 0x7F,
      AnimationLoopMode.values,
      'AnimationLoopMode',
    );
    final bool hasEvents = (loopByte & 0x80) != 0;
    final double speed = buf.getFloat32();
    final int trackCount = buf.getVarUint();
    buf.requireCount(trackCount, minBytesPerItem: 6);
    final List<TrackData> tracks =
        List<TrackData>.generate(trackCount, (_) => _readTrack(buf, ctx));
    List<AnimationEventData> events = const <AnimationEventData>[];
    if (hasEvents) {
      final int evCount = buf.getVarUint();
      buf.requireCount(evCount, minBytesPerItem: 6);
      events = List<AnimationEventData>.generate(
        evCount,
        (_) => AnimationEventData(
          frame: buf.getFloat32(),
          nameId: buf.getUint16(),
        ),
      );
    }
    return AnimationClipData(
      nameId: nameId,
      compositionIndex: compIndex,
      fps: clipFps,
      inPoint: clipIn,
      outPoint: clipOut,
      loopMode: loopMode,
      speed: speed,
      tracks: tracks,
      events: events,
    );
  });
}

final class _TrackWriteSpec {
  const _TrackWriteSpec({
    required this.valueType,
    required this.restGeomCoords,
    required this.useQuantDelta,
    required this.ctx,
  });

  final KeyframeValueType valueType;
  final Float32List? restGeomCoords;
  final bool useQuantDelta;
  final _TrackEncodeContext ctx;
}

void _writeTrack(
  AnimationWriteBuffer out,
  TrackData track,
  _TrackEncodeContext ctx,
) {
  out
    ..putUint8(track.targetKind.index)
    ..putVarUint(track.compositionIndex)
    ..putVarUint(track.targetId)
    ..putUint8(track.property.index)
    ..putUint8(track.valueType.index)
    ..putVarUint(track.keyframes.length);

  final bool canDeltaPath = ctx.deltaFloatLists &&
      track.valueType == KeyframeValueType.floatList &&
      track.property == AnimatedProperty.pathVertices;
  final Float32List? restGeomCoords =
      (track.targetKind == TrackTargetKind.geometry &&
              track.property == AnimatedProperty.pathVertices &&
              track.targetId < ctx.geometries.length)
          ? ctx.geometries[track.targetId].coordinates
          : null;

  bool useQuantDelta = false;
  Int32List? prevQ;
  if (canDeltaPath) {
    useQuantDelta = _canQuantizeTrack(track);
    out.putUint8(useQuantDelta ? 1 : 0);
    if (useQuantDelta) {
      prevQ = _tryQuantizeCoords(restGeomCoords, ctx.quantScale);
    }
  }

  final _TrackWriteSpec spec = _TrackWriteSpec(
    valueType: track.valueType,
    restGeomCoords: restGeomCoords,
    useQuantDelta: useQuantDelta,
    ctx: ctx,
  );
  for (final KeyframeData kf in track.keyframes) {
    prevQ = _writeTrackKeyframe(out, kf, spec, prevQ);
  }
}

({bool isRestReuse, int? pooledIdx}) _classifyFloatListKeyframe(
  Float32List? vals,
  _TrackWriteSpec spec,
) {
  if (vals == null || vals.length < 4) {
    return (isRestReuse: false, pooledIdx: null);
  }
  if (_coordsMatchRest(
    vals,
    spec.restGeomCoords,
    spec.ctx.quantScale,
    useQuant: spec.useQuantDelta,
  )) {
    return (isRestReuse: true, pooledIdx: null);
  }
  if (spec.ctx.poolIndexBySig.isEmpty) {
    return (isRestReuse: false, pooledIdx: null);
  }
  final String sig = _floatListSig(
    vals,
    spec.ctx.quantScale,
    useQuant: spec.useQuantDelta,
  );
  return (isRestReuse: false, pooledIdx: spec.ctx.poolIndexBySig[sig]);
}

Int32List? _writeTrackKeyframe(
  AnimationWriteBuffer out,
  KeyframeData kf,
  _TrackWriteSpec spec,
  Int32List? prevQ,
) {
  final ({bool isRestReuse, int? pooledIdx}) match =
      spec.valueType == KeyframeValueType.floatList
          ? _classifyFloatListKeyframe(kf.floatListValue, spec)
          : (isRestReuse: false, pooledIdx: null);
  final int kfFlags = kf.interpolation.index |
      (kf.hasSpatialTangents ? 0x08 : 0) |
      (match.pooledIdx != null ? 0x10 : 0) |
      (match.isRestReuse ? 0x20 : 0);
  final bool fp16 = spec.ctx.fp16Keyframes;
  out
    ..putFloat32(kf.frame)
    ..putUint8(kfFlags);

  if (kf.interpolation == InterpolationMode.cubicBezier) {
    out
      ..putFloat(kf.easingX1, halfPrecision: fp16)
      ..putFloat(kf.easingY1, halfPrecision: fp16)
      ..putFloat(kf.easingX2, halfPrecision: fp16)
      ..putFloat(kf.easingY2, halfPrecision: fp16);
  }
  if (kf.hasSpatialTangents) {
    out
      ..putFloat(kf.spatialOutX, halfPrecision: fp16)
      ..putFloat(kf.spatialOutY, halfPrecision: fp16)
      ..putFloat(kf.spatialInX, halfPrecision: fp16)
      ..putFloat(kf.spatialInY, halfPrecision: fp16);
  }

  switch (spec.valueType) {
    case KeyframeValueType.scalar:
      out.putFloat(kf.scalarValue, halfPrecision: fp16);
    case KeyframeValueType.vec2:
      out
        ..putFloat(kf.vec2X, halfPrecision: fp16)
        ..putFloat(kf.vec2Y, halfPrecision: fp16);
    case KeyframeValueType.color:
      out.putUint32(kf.colorValue);
    case KeyframeValueType.boolVal:
      out.putBool(kf.boolValue);
    case KeyframeValueType.intVal:
      out.putVarInt(kf.intValue);
    case KeyframeValueType.floatList:
      return _writeFloatListKeyframeValue(
        out,
        (
          vals: kf.floatListValue ?? Float32List(0),
          isRestReuse: match.isRestReuse,
          pooledIdx: match.pooledIdx,
        ),
        spec,
        prevQ,
      );
  }
  return prevQ;
}

Int32List? _writeFloatListKeyframeValue(
  AnimationWriteBuffer out,
  ({Float32List vals, bool isRestReuse, int? pooledIdx}) item,
  _TrackWriteSpec spec,
  Int32List? prevQ,
) {
  final double quantScale = spec.ctx.quantScale;
  if (item.isRestReuse) {
    return spec.useQuantDelta && spec.restGeomCoords != null
        ? _quantizeCoords(spec.restGeomCoords!, quantScale)
        : prevQ;
  }
  if (item.pooledIdx != null) {
    out.putVarUint(item.pooledIdx!);
    return spec.useQuantDelta ? _quantizeCoords(item.vals, quantScale) : prevQ;
  }
  if (!spec.useQuantDelta) {
    out.putFloatList(item.vals, halfPrecision: spec.ctx.fp16Keyframes);
    return prevQ;
  }
  out.putVarUint(item.vals.length);
  if (item.vals.isEmpty) {
    return prevQ;
  }
  if (prevQ != null && prevQ.length == item.vals.length) {
    for (int i = 0; i < item.vals.length; i++) {
      final int q = (item.vals[i] * quantScale).round();
      out.putVarInt(q - prevQ[i]);
      prevQ[i] = q;
    }
    return prevQ;
  }
  final Int32List nextPrev = Int32List(item.vals.length);
  _writeQuantized2DDelta(out, item.vals, quantScale, outQuantized: nextPrev);
  return nextPrev;
}

TrackData _readTrack(AnimationReadBuffer buf, _TrackDecodeContext ctx) {
  final TrackTargetKind targetKind =
      _readEnum(buf, TrackTargetKind.values, 'TrackTargetKind');
  final int compIndex = buf.getVarUint();
  final int targetId = buf.getVarUint();
  final AnimatedProperty property =
      _readEnum(buf, AnimatedProperty.values, 'AnimatedProperty');
  final KeyframeValueType valueType =
      _readEnum(buf, KeyframeValueType.values, 'KeyframeValueType');
  final int kfCount = buf.getVarUint();
  buf.requireCount(kfCount, minBytesPerItem: 5);

  final bool canDeltaPath = ctx.deltaFloatLists &&
      valueType == KeyframeValueType.floatList &&
      property == AnimatedProperty.pathVertices;
  final bool useQuantDelta = canDeltaPath && buf.getUint8() != 0;
  Int32List? prevQ = (useQuantDelta &&
          targetKind == TrackTargetKind.geometry &&
          targetId < ctx.geometries.length)
      ? _tryQuantizeCoords(ctx.geometries[targetId].coordinates, ctx.quantScale)
      : null;

  final List<KeyframeData> keyframes = <KeyframeData>[];
  for (int i = 0; i < kfCount; i++) {
    final double frame = buf.getFloat32();
    final int kfFlags = buf.getUint8();
    final InterpolationMode interp =
        _enumAt(kfFlags & 0x07, InterpolationMode.values, 'InterpolationMode');
    final bool hasSpatial = (kfFlags & 0x08) != 0;

    double ex1 = 0.0, ey1 = 0.0, ex2 = 1.0, ey2 = 1.0;
    if (interp == InterpolationMode.cubicBezier) {
      ex1 = buf.getFloat(halfPrecision: ctx.fp16Keyframes);
      ey1 = buf.getFloat(halfPrecision: ctx.fp16Keyframes);
      ex2 = buf.getFloat(halfPrecision: ctx.fp16Keyframes);
      ey2 = buf.getFloat(halfPrecision: ctx.fp16Keyframes);
    }

    double sox = 0.0, soy = 0.0, six = 0.0, siy = 0.0;
    if (hasSpatial) {
      sox = buf.getFloat(halfPrecision: ctx.fp16Keyframes);
      soy = buf.getFloat(halfPrecision: ctx.fp16Keyframes);
      six = buf.getFloat(halfPrecision: ctx.fp16Keyframes);
      siy = buf.getFloat(halfPrecision: ctx.fp16Keyframes);
    }

    double scalar = 0.0;
    double vx = 0.0, vy = 0.0;
    int color = 0;
    bool boolVal = false;
    int intVal = 0;
    Float32List? floatList;

    switch (valueType) {
      case KeyframeValueType.scalar:
        scalar = buf.getFloat(halfPrecision: ctx.fp16Keyframes);
      case KeyframeValueType.vec2:
        vx = buf.getFloat(halfPrecision: ctx.fp16Keyframes);
        vy = buf.getFloat(halfPrecision: ctx.fp16Keyframes);
      case KeyframeValueType.color:
        color = buf.getUint32();
      case KeyframeValueType.boolVal:
        boolVal = buf.getBool();
      case KeyframeValueType.intVal:
        intVal = buf.getVarInt();
      case KeyframeValueType.floatList:
        final (:Float32List values, :Int32List? updatedPrevQ) =
            _readFloatListKeyframeValue(
          buf,
          ctx,
          (
            targetKind: targetKind,
            targetId: targetId,
            useQuantDelta: useQuantDelta,
            kfFlags: kfFlags,
          ),
          prevQ,
        );
        floatList = values;
        prevQ = updatedPrevQ;
    }

    keyframes.add(
      KeyframeData(
        frame: frame,
        valueType: valueType,
        interpolation: interp,
        easingX1: ex1,
        easingY1: ey1,
        easingX2: ex2,
        easingY2: ey2,
        scalarValue: scalar,
        vec2X: vx,
        vec2Y: vy,
        colorValue: color,
        boolValue: boolVal,
        intValue: intVal,
        floatListValue: floatList,
        spatialOutX: sox,
        spatialOutY: soy,
        spatialInX: six,
        spatialInY: siy,
        hasSpatialTangents: hasSpatial,
      ),
    );
  }

  return TrackData(
    targetKind: targetKind,
    compositionIndex: compIndex,
    targetId: targetId,
    property: property,
    valueType: valueType,
    keyframes: keyframes,
  );
}

({Float32List values, Int32List? updatedPrevQ}) _readFloatListKeyframeValue(
  AnimationReadBuffer buf,
  _TrackDecodeContext ctx,
  ({
    TrackTargetKind targetKind,
    int targetId,
    bool useQuantDelta,
    int kfFlags,
  }) meta,
  Int32List? prevQ,
) {
  if ((meta.kfFlags & 0x20) != 0) {
    if (meta.targetKind != TrackTargetKind.geometry ||
        meta.targetId >= ctx.geometries.length ||
        ctx.geometries[meta.targetId].coordinates == null) {
      throw FormatException(
        'Rest floatList reuse references missing geometry ${meta.targetId}.',
      );
    }
    final Float32List rest = ctx.geometries[meta.targetId].coordinates!;
    final Int32List? nextPrev = meta.useQuantDelta
        ? _quantizeCoordsOrThrow(rest, ctx.quantScale, 'rest')
        : prevQ;
    return (values: rest, updatedPrevQ: nextPrev);
  }
  if ((meta.kfFlags & 0x10) != 0) {
    final int poolIdx = buf.getVarUint();
    if (poolIdx >= ctx.floatListPool.length) {
      throw FormatException(
        'FloatList pool index $poolIdx out of bounds '
        '(pool size ${ctx.floatListPool.length}).',
      );
    }
    final Float32List pooled = ctx.floatListPool[poolIdx];
    final Int32List? nextPrev = meta.useQuantDelta
        ? _quantizeCoordsOrThrow(pooled, ctx.quantScale, 'pooled')
        : prevQ;
    return (values: pooled, updatedPrevQ: nextPrev);
  }
  if (!meta.useQuantDelta) {
    return (
      values: buf.getFloatList(halfPrecision: ctx.fp16Keyframes),
      updatedPrevQ: prevQ,
    );
  }
  return _readQuantizedKeyframeCoords(buf, prevQ, 1.0 / ctx.quantScale);
}

({Float32List values, Int32List? updatedPrevQ}) _readQuantizedKeyframeCoords(
  AnimationReadBuffer buf,
  Int32List? prevQ,
  double invQuantScale,
) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 1);
  if (count == 0) {
    return (values: Float32List(0), updatedPrevQ: prevQ);
  }
  if (prevQ != null && prevQ.length == count) {
    final Float32List out = Float32List(count);
    for (int i = 0; i < count; i++) {
      final int q = prevQ[i] + buf.getVarInt();
      prevQ[i] = q;
      out[i] = q * invQuantScale;
    }
    return (values: out, updatedPrevQ: prevQ);
  }
  final Int32List nextPrev = Int32List(count);
  final Float32List out = _readQuantized2DDelta(
    buf,
    count,
    invQuantScale,
    outQuantized: nextPrev,
  );
  return (values: out, updatedPrevQ: nextPrev);
}
