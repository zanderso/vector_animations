// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'flutter_gpu_backend.dart';

// -----------------------------------------------------------------------------
// TRACK PACKING, GRADIENT LUT BAKING, MOTION PATHS & CPU TRACK EVALUATION
// -----------------------------------------------------------------------------

typedef _GradLutEntry = (
  double frame,
  int row,
  InterpolationMode mode,
  double x1,
  double y1,
  double x2,
  double y2,
);

extension _GpuEmitterTracks on _GpuEmitter {
  int? _lookupIrTrack(
    TrackTargetKind kind,
    int compIdx,
    int targetId,
    AnimatedProperty prop,
  ) =>
      _trackLookup[(
        kind,
        kind == TrackTargetKind.node ? compIdx : 0,
        targetId,
        prop,
      )];

  IrTrack? _lookupTrackInClip(
    int clipIdx,
    TrackTargetKind kind,
    int compIdx,
    int targetId,
    AnimatedProperty prop,
  ) {
    final int keyComp = kind == TrackTargetKind.node ? compIdx : 0;
    if (_clipTrackLookups.isNotEmpty &&
        clipIdx >= 0 &&
        clipIdx < _clipTrackLookups.length) {
      return _clipTrackLookups[clipIdx][(kind, keyComp, targetId, prop)];
    }
    if (clipIdx == 0) {
      final int? idx = _trackLookup[(kind, keyComp, targetId, prop)];
      return idx != null ? _irTracks[idx] : null;
    }
    return null;
  }

  bool _hasAnyClipTrack(
    TrackTargetKind kind,
    int compIdx,
    int targetId,
    AnimatedProperty prop,
  ) {
    if (_clipTrackLookups.isNotEmpty) {
      final int keyComp = kind == TrackTargetKind.node ? compIdx : 0;
      final (TrackTargetKind, int, int, AnimatedProperty) key =
          (kind, keyComp, targetId, prop);
      for (final Map<(TrackTargetKind, int, int, AnimatedProperty), IrTrack> m
          in _clipTrackLookups) {
        if (m.containsKey(key)) return true;
      }
      return false;
    }
    return _lookupIrTrack(kind, compIdx, targetId, prop) != null;
  }

  int _internTrackFromIr(IrTrack tr) {
    final int gpuIdx = trackHeaders.length ~/ 4;
    final (int kfOff, int kfCnt, int vtype, int stride) =
        _appendTrackKeyframes(tr);
    trackHeaders
      ..add(kfOff)
      ..add(kfCnt)
      ..add(vtype)
      ..add(stride);
    return gpuIdx;
  }

  int _findGpuTrack(
    TrackTargetKind kind,
    int compIdx,
    int targetId,
    AnimatedProperty prop,
  ) {
    if (_multiClipStride > 0 &&
        prop != AnimatedProperty.pathVertices &&
        prop != AnimatedProperty.gradientStops) {
      final int keyComp = kind == TrackTargetKind.node ? compIdx : 0;
      final int? slot = _multiClipTrackSlots[(kind, keyComp, targetId, prop)];
      if (slot != null) return slot;
    }
    final int? irIdx = _lookupIrTrack(kind, compIdx, targetId, prop);
    if (irIdx == null) return -1;
    return _internTrack(irIdx);
  }

  (int kfOffset, int kfCount, int vtype, int stride) _appendTrackKeyframes(
    IrTrack tr, {
    double frameShift = 0.0,
  }) {
    final int kfOffset = kfFloats.length;
    final ({int vtype, int stride}) layout = _resolveTrackLayout(tr);
    bool warnedMultiSegmentDash = false;

    for (final IrKeyframe kf in tr.keyframes) {
      kfFloats
        ..add(kf.frame + frameShift)
        ..add(_interpolationModeFloat(kf.interpolation))
        ..add(kf.easingX1)
        ..add(kf.easingY1)
        ..add(kf.easingX2)
        ..add(kf.easingY2);
      warnedMultiSegmentDash = _appendTrackKeyframeValue(
        tr,
        kf,
        layout.vtype,
        warnedMultiSegmentDash: warnedMultiSegmentDash,
      );
    }
    return (kfOffset, tr.keyframes.length, layout.vtype, layout.stride);
  }

  bool _appendTrackKeyframeValue(
    IrTrack tr,
    IrKeyframe kf,
    int vtype, {
    required bool warnedMultiSegmentDash,
  }) {
    switch (vtype) {
      case 0:
        kfFloats.add(kf.scalarValue);
      case 1:
        if (tr.property == AnimatedProperty.dashArray) {
          return _appendDashArrayKeyframe(
            tr,
            kf,
            warnedMultiSegmentDash: warnedMultiSegmentDash,
          );
        }
        kfFloats
          ..add(kf.vec2X)
          ..add(kf.vec2Y);
      case 2:
        final int c = kf.colorValue;
        kfFloats
          ..add(((c >>> 16) & 0xFF) / 255.0)
          ..add(((c >>> 8) & 0xFF) / 255.0)
          ..add((c & 0xFF) / 255.0)
          ..add(((c >>> 24) & 0xFF) / 255.0);
      case 3:
        _appendAffineMatrixKeyframe(kf);
      case 4:
        kfFloats.add(
          tr.valueType == KeyframeValueType.boolVal
              ? (kf.boolValue ? 1.0 : 0.0)
              : kf.intValue.toDouble(),
        );
      case 5:
        kfFloats
          ..add(kf.vec2X)
          ..add(kf.vec2Y)
          ..add(kf.spatialOutX)
          ..add(kf.spatialOutY)
          ..add(kf.spatialInX)
          ..add(kf.spatialInY);
      case 6:
        // Timing-only header for morph tracks; pose coords live in morphPoses
        break;
      case 7:
        return _appendMultiSegmentDashKeyframe(
          tr,
          kf,
          warnedMultiSegmentDash: warnedMultiSegmentDash,
        );
    }
    return warnedMultiSegmentDash;
  }

  void _appendAffineMatrixKeyframe(IrKeyframe kf) {
    const List<double> identity = <double>[1, 0, 0, 1, 0, 0];
    final List<double> m = kf.floatListValue ?? identity;
    for (int i = 0; i < 6; i++) {
      kfFloats.add(i < m.length ? m[i] : identity[i]);
    }
  }

  bool _appendDashArrayKeyframe(
    IrTrack tr,
    IrKeyframe kf, {
    required bool warnedMultiSegmentDash,
  }) {
    final List<double> da = kf.floatListValue ?? const <double>[];
    final double dashOn = da.isNotEmpty ? da[0].abs() : 0.0;
    final double dashOffLen = da.length > 1 ? da[1].abs() : dashOn;
    kfFloats
      ..add(dashOn)
      ..add(dashOn + dashOffLen);
    return warnedMultiSegmentDash;
  }

  bool _appendMultiSegmentDashKeyframe(
    IrTrack tr,
    IrKeyframe kf, {
    required bool warnedMultiSegmentDash,
  }) {
    final ({List<double> segs, bool truncated, int rawNormalizedLen}) norm =
        _normalizeDashPattern(kf.floatListValue ?? const <double>[]);
    bool warned = warnedMultiSegmentDash;
    if (norm.truncated && !warned) {
      warned = true;
      warnings.add(
        'Animated dashArray track on paint #${tr.targetId} normalizes to '
        '${norm.rawNormalizedLen} segments; VGPU truncates dynamic dashArray '
        'to $_kMaxGpuDashSegments segments.',
      );
    }
    kfFloats.add(norm.segs.length.toDouble());
    for (int i = 0; i < _kMaxGpuDashSegments; i++) {
      kfFloats.add(i < norm.segs.length ? norm.segs[i] : 0.0);
    }
    return warned;
  }

  int _internTrack(int irIdx, {double frameShift = 0.0}) {
    if (frameShift.abs() < 1e-5) {
      final int? existing = _irTrackToGpuTrack[irIdx];
      if (existing != null) return existing;
    }

    final IrTrack tr = _irTracks[irIdx];
    final int gpuIdx = trackHeaders.length ~/ 4;
    final (int kfOffset, int kfCount, int vtype, int stride) =
        _appendTrackKeyframes(tr, frameShift: frameShift);

    trackHeaders
      ..add(kfOffset)
      ..add(kfCount)
      ..add(vtype)
      ..add(stride);

    if (frameShift.abs() < 1e-5) {
      _irTrackToGpuTrack[irIdx] = gpuIdx;
    }
    return gpuIdx;
  }

  // ---------------------------------------------------------------------------
  // GRADIENT LUT (256 RGBA8 texels per row)
  // ---------------------------------------------------------------------------

  int _bakeGradientLutRow(IrShader sh) =>
      _bakeGradientStopsRow(sh.colors, sh.stops);

  int _bakeGradientStopsRow(List<int> colors, List<double> stops) {
    final int row = gradLutRows++;
    const int width = 256;

    if (colors.isEmpty) {
      for (int i = 0; i < width; i++) {
        gradLutBytes.addAll(const <int>[255, 255, 255, 255]);
      }
      return row;
    }

    final List<double> normStops = stops.length == colors.length
        ? stops
        : List<double>.generate(
            colors.length,
            (int i) => colors.length <= 1 ? 0.0 : i / (colors.length - 1),
          );

    for (int x = 0; x < width; x++) {
      final (int c0, int c1, double frac) =
          _sampleGradientStops(colors, normStops, x / (width - 1));
      gradLutBytes
        ..add(_lerpChannel((c0 >>> 16) & 0xFF, (c1 >>> 16) & 0xFF, frac))
        ..add(_lerpChannel((c0 >>> 8) & 0xFF, (c1 >>> 8) & 0xFF, frac))
        ..add(_lerpChannel(c0 & 0xFF, c1 & 0xFF, frac))
        ..add(_lerpChannel((c0 >>> 24) & 0xFF, (c1 >>> 24) & 0xFF, frac));
    }
    return row;
  }

  int _bakePackedGradientRow(List<double> a, List<double> b, double u) {
    final int n = math.min(a.length, b.length) ~/ 5;
    final List<int> cols = List<int>.filled(n, 0xFFFFFFFF);
    final List<double> stps = List<double>.filled(n, 0.0);
    for (int i = 0; i < n; i++) {
      final int o = i * 5;
      stps[i] = (a[o] + (b[o] - a[o]) * u).clamp(0.0, 1.0);
      final int ri = _lerpNormalizedByte(a[o + 1], b[o + 1], u);
      final int gi = _lerpNormalizedByte(a[o + 2], b[o + 2], u);
      final int bi = _lerpNormalizedByte(a[o + 3], b[o + 3], u);
      final int ai = _lerpNormalizedByte(a[o + 4], b[o + 4], u);
      cols[i] = (ai << 24) | (ri << 16) | (gi << 8) | bi;
    }
    return _bakeGradientStopsRow(cols, stps);
  }

  List<_GradLutEntry> _bakeAnimatedGradientLutRows(IrTrack tr) {
    final List<IrKeyframe> kfs = tr.keyframes;
    final List<_GradLutEntry> out = <_GradLutEntry>[];

    for (int i = 0; i < kfs.length; i++) {
      final IrKeyframe kf = kfs[i];
      final List<double>? av = kf.floatListValue;
      if (av == null || av.length < 5) continue;
      final int row = _bakePackedGradientRow(av, av, 0.0);
      if (i + 1 >= kfs.length) {
        out.add((kf.frame, row, InterpolationMode.hold, 0, 0, 1, 1));
        break;
      }
      final IrKeyframe nxt = kfs[i + 1];
      final List<double>? bv = nxt.floatListValue;
      final bool subdiv = bv != null &&
          kf.interpolation != InterpolationMode.hold &&
          out.length < 28 &&
          _packedGradientStopsMove(av, bv);
      if (!subdiv) {
        out.add((
          kf.frame,
          row,
          kf.interpolation,
          kf.easingX1,
          kf.easingY1,
          kf.easingX2,
          kf.easingY2,
        ));
        continue;
      }
      // Subdivide moving-stop spans into 4 sub-rows so gradient bands slide cleanly
      const int steps = 4;
      out.add((kf.frame, row, InterpolationMode.linear, 0, 0, 1, 1));
      for (int s = 1; s < steps; s++) {
        final double raw = s / steps;
        final double u = kf.interpolation == InterpolationMode.cubicBezier
            ? _solveCubicEaseCpu(
                raw, kf.easingX1, kf.easingY1, kf.easingX2, kf.easingY2)
            : raw;
        final int subRow = _bakePackedGradientRow(av, bv, u);
        final double subFrame = kf.frame + (nxt.frame - kf.frame) * raw;
        out.add((subFrame, subRow, InterpolationMode.linear, 0, 0, 1, 1));
      }
    }
    return out;
  }

  int _appendGradRowVKeyframes(List<_GradLutEntry> entries) {
    final int kfOffset = kfFloats.length;
    final double denom = math.max(gradLutRows, 1).toDouble();
    for (final _GradLutEntry e in entries) {
      kfFloats
        ..add(e.$1)
        ..add(_interpolationModeFloat(e.$3))
        ..add(e.$4)
        ..add(e.$5)
        ..add(e.$6)
        ..add(e.$7)
        ..add((e.$2 + 0.5) / denom);
    }
    return kfOffset;
  }

  int _internGradRowVTrack(List<_GradLutEntry> entries) {
    final int gpuIdx = trackHeaders.length ~/ 4;
    final int kfOffset = _appendGradRowVKeyframes(entries);
    trackHeaders
      ..add(kfOffset)
      ..add(entries.length)
      ..add(0) // scalar
      ..add(7);
    return gpuIdx;
  }

  // ---------------------------------------------------------------------------
  // MOTION PATH SAMPLING (65 uniform arc-length samples)
  // ---------------------------------------------------------------------------

  (int start, int count) _internMotionPath(int geomId) {
    final (int, int)? cached = _motionCache[geomId];
    if (cached != null) return cached;
    if (geomId < 0 || geomId >= doc.geometries.length) return (0, 0);

    final List<(double, double)> pts = <(double, double)>[];
    for (final _Contour c in _flattenGeometry(doc.geometries[geomId])) {
      pts.addAll(c.points);
      if (c.closed && c.points.isNotEmpty) pts.add(c.points.first);
    }
    if (pts.length < 2) return (0, 0);

    final _ArcLengthPolyline arc = _ArcLengthPolyline.from(pts, closed: false);
    if (arc.totalLength < 1e-6) return (0, 0);

    const int nSamples = 65;
    final int start = motionSamples.length ~/ 4;
    for (int s = 0; s < nSamples; s++) {
      final (double x, double y, double angle) =
          _sampleMotionPathTangent(arc, arc.totalLength * (s / (nSamples - 1)));
      motionSamples
        ..add(x)
        ..add(y)
        ..add(angle)
        ..add(0.0);
    }
    _motionCache[geomId] = (start, nSamples);
    return (start, nSamples);
  }

  // ---------------------------------------------------------------------------
  // CPU TRACK EVALUATION & PRECOMP TIME COMPOSITION
  // ---------------------------------------------------------------------------

  /// Evaluates a flat GPU scalar track at [frame] on the CPU during compilation.
  double _evalGpuScalarTrackCpu(
    int gpuTrackIdx,
    double frame,
    double fallback,
  ) {
    if (gpuTrackIdx < 0 || gpuTrackIdx * 4 + 3 >= trackHeaders.length) {
      return fallback;
    }
    final int base = trackHeaders[gpuTrackIdx * 4];
    final int cnt = trackHeaders[gpuTrackIdx * 4 + 1];
    final int stride = trackHeaders[gpuTrackIdx * 4 + 3];
    if (cnt <= 0 || base + 6 >= kfFloats.length) return fallback;
    if (cnt == 1 || frame <= kfFloats[base]) return kfFloats[base + 6];
    final int last = base + (cnt - 1) * stride;
    if (frame >= kfFloats[last]) return kfFloats[last + 6];

    int lo = 0;
    int hi = cnt - 1;
    while (lo + 1 < hi) {
      final int mid = (lo + hi) >> 1;
      if (kfFloats[base + mid * stride] <= frame) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final int k0 = base + lo * stride;
    final int k1 = base + hi * stride;
    final double mode = kfFloats[k0 + 1];
    if (mode < 0.5) return kfFloats[k0 + 6];
    final double t0 = kfFloats[k0];
    final double t1 = kfFloats[k1];
    double u = t1 > t0 ? ((frame - t0) / (t1 - t0)).clamp(0.0, 1.0) : 0.0;
    if (mode > 1.5) {
      u = _solveCubicEaseCpu(
        u,
        kfFloats[k0 + 2],
        kfFloats[k0 + 3],
        kfFloats[k0 + 4],
        kfFloats[k0 + 5],
      );
    }
    return kfFloats[k0 + 6] + (kfFloats[k1 + 6] - kfFloats[k0 + 6]) * u;
  }

  /// Composes nested precomp `timeRemap` tracks and `precompStartTime` offsets
  /// into a single flat GPU scalar track (`rootFrame -> innerSubSeconds`).
  int _composePrecompTimeTrack({
    required int outerRemapGpuTrack,
    required double outerTimeOffset,
    required int innerRemapGpuTrack,
    required double innerStartTime,
    required double fps,
  }) {
    final double safeFps = fps > 1e-4 ? fps : 60.0;
    final double f0 = _clip?.inPoint ?? doc.inPoint;
    final double clipOut = _clip?.outPoint ?? doc.outPoint;
    final double f1 = clipOut > f0 ? clipOut : f0 + 1.0;

    final Set<double> sampleSet = <double>{f0, f1};
    _collectGpuTrackKnots(outerRemapGpuTrack, f0, f1, sampleSet);
    const int kUniformSteps = 96;
    for (int i = 1; i < kUniformSteps; i++) {
      sampleSet.add(f0 + (f1 - f0) * (i / kUniformSteps));
    }
    final List<double> samples = sampleSet.toList()..sort();

    final int gpuIdx = trackHeaders.length ~/ 4;
    final int kfOffset = kfFloats.length;
    for (final double rootFrame in samples) {
      final double outerFrame = outerRemapGpuTrack >= 0
          ? _evalGpuScalarTrackCpu(outerRemapGpuTrack, rootFrame, 0.0) * safeFps
          : (rootFrame - outerTimeOffset);
      final double innerSeconds = innerRemapGpuTrack >= 0
          ? _evalGpuScalarTrackCpu(innerRemapGpuTrack, outerFrame, 0.0)
          : (outerFrame - innerStartTime) / safeFps;
      kfFloats
        ..add(rootFrame)
        ..add(1.0) // linear
        ..add(0.0)
        ..add(0.0)
        ..add(1.0)
        ..add(1.0)
        ..add(innerSeconds);
    }
    trackHeaders
      ..add(kfOffset)
      ..add(samples.length)
      ..add(0) // scalar
      ..add(7);
    return gpuIdx;
  }

  void _collectGpuTrackKnots(
    int trIdx,
    double f0,
    double f1,
    Set<double> sampleSet,
  ) {
    if (trIdx < 0 || trIdx * 4 + 3 >= trackHeaders.length) return;
    final int base = trackHeaders[trIdx * 4];
    final int cnt = trackHeaders[trIdx * 4 + 1];
    final int stride = trackHeaders[trIdx * 4 + 3];
    for (int i = 0; i < cnt; i++) {
      final double kf = kfFloats[base + i * stride];
      if (kf >= f0 && kf <= f1) sampleSet.add(kf);
    }
  }

  int _emitSyntheticLinearTimingTrack(List<double> frames) {
    final int gpuIdx = trackHeaders.length ~/ 4;
    final int kfOffset = kfFloats.length;
    for (final double f in frames) {
      kfFloats
        ..add(f)
        ..add(1.0) // linear
        ..add(0.0)
        ..add(0.0)
        ..add(1.0)
        ..add(1.0);
    }
    trackHeaders
      ..add(kfOffset)
      ..add(frames.length)
      ..add(6) // morph timing-only header
      ..add(6);
    return gpuIdx;
  }
}

// -----------------------------------------------------------------------------
// PURE TRACK, GRADIENT & EASING HELPERS
// -----------------------------------------------------------------------------

double _interpolationModeFloat(InterpolationMode mode) => switch (mode) {
      InterpolationMode.hold => 0.0,
      InterpolationMode.linear => 1.0,
      InterpolationMode.cubicBezier => 2.0,
    };

const int _kMaxGpuDashSegments = 8;

/// Normalizes a raw `dashArray` to an even number of non-negative segment
/// lengths (repeating odd-length arrays once per SVG/Canvas2D spec) and caps
/// at [_kMaxGpuDashSegments] (4 dash-gap pairs) for `StrokeParams`.
({List<double> segs, bool truncated, int rawNormalizedLen})
    _normalizeDashPattern(List<double> raw) {
  if (raw.isEmpty) {
    return (segs: const <double>[], truncated: false, rawNormalizedLen: 0);
  }
  final int baseLen = raw.length;
  final int normLen = baseLen.isOdd ? baseLen * 2 : baseLen;
  final bool truncated = normLen > _kMaxGpuDashSegments;
  final int cappedLen = truncated ? _kMaxGpuDashSegments : normLen;
  final List<double> out = List<double>.generate(
    cappedLen,
    (int i) => raw[i % baseLen].abs(),
    growable: false,
  );
  return (segs: out, truncated: truncated, rawNormalizedLen: normLen);
}

bool _dashTrackNeedsMultiSegment(IrTrack tr) {
  for (final IrKeyframe kf in tr.keyframes) {
    final List<double>? da = kf.floatListValue;
    if (da == null || da.isEmpty) continue;
    final int normLen = da.length.isOdd ? da.length * 2 : da.length;
    if (normLen > 2) return true;
  }
  return false;
}

({int vtype, int stride}) _resolveTrackLayout(IrTrack tr) {
  switch (tr.valueType) {
    case KeyframeValueType.scalar:
      return (vtype: 0, stride: 7);
    case KeyframeValueType.vec2:
      final bool hasSpatial =
          tr.keyframes.any((IrKeyframe kf) => kf.hasSpatialTangents);
      return hasSpatial ? (vtype: 5, stride: 12) : (vtype: 1, stride: 8);
    case KeyframeValueType.color:
      return (vtype: 2, stride: 10);
    case KeyframeValueType.floatList:
      if (tr.property == AnimatedProperty.affineMatrix) {
        return (vtype: 3, stride: 12);
      }
      if (tr.property == AnimatedProperty.dashArray) {
        return _dashTrackNeedsMultiSegment(tr)
            ? (vtype: 7, stride: 15)
            : (vtype: 1, stride: 8);
      }
      return (vtype: 6, stride: 6);
    case KeyframeValueType.boolVal:
    case KeyframeValueType.intVal:
      return (vtype: 4, stride: 7);
  }
}

int _lerpChannel(int a, int b, double frac) =>
    (a + (b - a) * frac).round().clamp(0, 255);

int _lerpNormalizedByte(double a, double b, double u) =>
    ((a + (b - a) * u) * 255.0).round().clamp(0, 255);

(int c0, int c1, double frac) _sampleGradientStops(
  List<int> colors,
  List<double> normStops,
  double t,
) {
  if (t <= normStops.first) return (colors.first, colors.first, 0.0);
  if (t >= normStops.last) return (colors.last, colors.last, 0.0);
  for (int s = 0; s < normStops.length - 1; s++) {
    if (t >= normStops[s] && t <= normStops[s + 1]) {
      final double span = normStops[s + 1] - normStops[s];
      return (
        colors[s],
        colors[s + 1],
        span > 1e-6 ? (t - normStops[s]) / span : 0.0,
      );
    }
  }
  return (colors.first, colors.first, 0.0);
}

bool _packedGradientStopsMove(List<double> av, List<double> bv) {
  if (bv.length < 5) return false;
  final int n = math.min(av.length, bv.length) ~/ 5;
  for (int s = 0; s < n; s++) {
    if ((bv[s * 5] - av[s * 5]).abs() > 0.02) return true;
  }
  return false;
}

(double x, double y, double angle) _sampleMotionPathTangent(
  _ArcLengthPolyline arc,
  double target,
) {
  int seg = 0;
  while (seg + 1 < arc.cum.length - 1 && arc.cum[seg + 1] < target) {
    seg++;
  }
  final double segLen = arc.cum[seg + 1] - arc.cum[seg];
  final double u =
      segLen > 1e-6 ? ((target - arc.cum[seg]) / segLen).clamp(0.0, 1.0) : 0.0;
  final double dx = arc.ring[seg + 1].$1 - arc.ring[seg].$1;
  final double dy = arc.ring[seg + 1].$2 - arc.ring[seg].$2;
  return (
    arc.ring[seg].$1 + dx * u,
    arc.ring[seg].$2 + dy * u,
    // Tangent angle matching dart:ui PathMetric tangent angle (-atan2(dy, dx))
    -math.atan2(dy, dx),
  );
}

({IrKeyframe a, IrKeyframe b, double u})? _findIrKeyframeSpan(
  List<IrKeyframe> kfs,
  double frame,
) {
  for (int i = 0; i < kfs.length - 1; i++) {
    final IrKeyframe a = kfs[i];
    final IrKeyframe b = kfs[i + 1];
    if (frame < a.frame || frame > b.frame) continue;
    if (a.interpolation == InterpolationMode.hold) {
      return (a: a, b: b, u: 0.0);
    }
    final double span = b.frame - a.frame;
    double u = span > 1e-6 ? ((frame - a.frame) / span).clamp(0.0, 1.0) : 0.0;
    if (a.interpolation == InterpolationMode.cubicBezier) {
      u = _solveCubicEaseCpu(u, a.easingX1, a.easingY1, a.easingX2, a.easingY2);
    }
    return (a: a, b: b, u: u);
  }
  return null;
}

double _evalIrScalarAt(IrTrack tr, double frame) {
  final List<IrKeyframe> kfs = tr.keyframes;
  if (kfs.isEmpty) return 0.0;
  if (kfs.length == 1 || frame <= kfs.first.frame) return kfs.first.scalarValue;
  if (frame >= kfs.last.frame) return kfs.last.scalarValue;
  final ({IrKeyframe a, IrKeyframe b, double u})? span =
      _findIrKeyframeSpan(kfs, frame);
  if (span == null) return kfs.last.scalarValue;
  return span.a.scalarValue +
      (span.b.scalarValue - span.a.scalarValue) * span.u;
}

(double, double) _evalIrVec2At(IrTrack tr, double frame) {
  final List<IrKeyframe> kfs = tr.keyframes;
  if (kfs.isEmpty) return (0.0, 0.0);
  if (kfs.length == 1 || frame <= kfs.first.frame) {
    return (kfs.first.vec2X, kfs.first.vec2Y);
  }
  if (frame >= kfs.last.frame) return (kfs.last.vec2X, kfs.last.vec2Y);
  final ({IrKeyframe a, IrKeyframe b, double u})? span =
      _findIrKeyframeSpan(kfs, frame);
  if (span == null) return (kfs.last.vec2X, kfs.last.vec2Y);
  return (
    span.a.vec2X + (span.b.vec2X - span.a.vec2X) * span.u,
    span.a.vec2Y + (span.b.vec2Y - span.a.vec2Y) * span.u,
  );
}

List<double> _evalIrFloatListAt(
  IrTrack tr,
  double frame,
  List<double> fallback,
) {
  final List<IrKeyframe> kfs = tr.keyframes;
  if (kfs.isEmpty) return fallback;
  if (kfs.length == 1 || frame <= kfs.first.frame) {
    return kfs.first.floatListValue ?? fallback;
  }
  if (frame >= kfs.last.frame) {
    return kfs.last.floatListValue ?? fallback;
  }
  final ({IrKeyframe a, IrKeyframe b, double u})? span =
      _findIrKeyframeSpan(kfs, frame);
  if (span == null) return kfs.last.floatListValue ?? fallback;
  final List<double> va = span.a.floatListValue ?? fallback;
  final List<double> vb = span.b.floatListValue ?? fallback;
  if (span.a.interpolation == InterpolationMode.hold ||
      va.length != vb.length) {
    return va;
  }
  return List<double>.generate(
    va.length,
    (int j) => va[j] + (vb[j] - va[j]) * span.u,
  );
}

double _solveCubicEaseCpu(
  double x,
  double x1,
  double y1,
  double x2,
  double y2,
) {
  if (x <= 0.0) return 0.0;
  if (x >= 1.0) return 1.0;
  if ((x1 - y1).abs() < 1e-5 && (x2 - y2).abs() < 1e-5) return x;
  final double ax = 3.0 * x1 - 3.0 * x2 + 1.0;
  final double bx = 3.0 * x2 - 6.0 * x1;
  final double cx = 3.0 * x1;
  double t = x;
  bool converged = false;
  for (int i = 0; i < 6; i++) {
    final double xt = ((ax * t + bx) * t + cx) * t - x;
    if (xt.abs() < 1e-5) {
      converged = true;
      break;
    }
    final double dxt = (3.0 * ax * t + 2.0 * bx) * t + cx;
    if (dxt.abs() < 1e-6) break;
    t = (t - xt / dxt).clamp(0.0, 1.0);
  }
  if (!converged) {
    t = _bisectCubicEaseX(ax, bx, cx, x);
  }
  final double mt = 1.0 - t;
  return 3.0 * mt * mt * t * y1 + 3.0 * mt * t * t * y2 + t * t * t;
}

double _bisectCubicEaseX(double ax, double bx, double cx, double x) {
  double lo = 0.0, hi = 1.0;
  for (int i = 0; i < 16; i++) {
    final double mid = 0.5 * (lo + hi);
    final double xt = ((ax * mid + bx) * mid + cx) * mid;
    if (xt < x) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return 0.5 * (lo + hi);
}
