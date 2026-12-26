// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'flutter_gpu_backend.dart';

// -----------------------------------------------------------------------------
// ANIMATED PARAMETRIC SHAPES -> GPU MORPH EVAL
// -----------------------------------------------------------------------------

const List<AnimatedProperty> _kParametricProps = <AnimatedProperty>[
  AnimatedProperty.position,
  AnimatedProperty.positionX,
  AnimatedProperty.positionY,
  AnimatedProperty.sizeX,
  AnimatedProperty.sizeY,
  AnimatedProperty.cornerRadius,
  AnimatedProperty.outerRadius,
  AnimatedProperty.innerRadius,
  AnimatedProperty.starPoints,
  AnimatedProperty.starRotation,
];

extension _GpuEmitterParametric on _GpuEmitter {
  IrTrack? _lookupTrackForClipOrActive(
    int? clipIdx,
    TrackTargetKind kind,
    int compIdx,
    int targetId,
    AnimatedProperty prop,
  ) {
    if (clipIdx != null) {
      return _lookupTrackInClip(clipIdx, kind, compIdx, targetId, prop);
    }
    final int? idx = _lookupIrTrack(kind, compIdx, targetId, prop);
    return idx != null ? _irTracks[idx] : null;
  }

  bool _hasAnimatedParametricTracks(int compIdx, int geomId, int? roundFxId) {
    if (geomId < 0 || geomId >= doc.geometries.length) return false;
    final GeometryKind k = doc.geometries[geomId].kind;
    if (roundFxId != null &&
        _hasAnyClipTrack(TrackTargetKind.effect, compIdx, roundFxId,
            AnimatedProperty.roundRadius)) {
      return k == GeometryKind.rect ||
          k == GeometryKind.polystar ||
          k == GeometryKind.staticPath;
    }
    if (k != GeometryKind.rect &&
        k != GeometryKind.ellipse &&
        k != GeometryKind.polystar) {
      return false;
    }
    for (final AnimatedProperty prop in _kParametricProps) {
      if (_hasAnyClipTrack(TrackTargetKind.geometry, compIdx, geomId, prop)) {
        return true;
      }
    }
    return false;
  }

  List<double> _sampleParametricFrames(
    int compIdx,
    int geomId,
    int? roundFxId, {
    int? clipIdx,
  }) {
    final Set<double> keyFrames = <double>{};
    bool hasCubic = false;
    for (final AnimatedProperty prop in _kParametricProps) {
      final IrTrack? tr = _lookupTrackForClipOrActive(
        clipIdx,
        TrackTargetKind.geometry,
        compIdx,
        geomId,
        prop,
      );
      if (tr != null && _collectTrackFrames(tr, keyFrames)) hasCubic = true;
    }
    if (roundFxId != null) {
      final IrTrack? tr = _lookupTrackForClipOrActive(
        clipIdx,
        TrackTargetKind.effect,
        compIdx,
        roundFxId,
        AnimatedProperty.roundRadius,
      );
      if (tr != null && _collectTrackFrames(tr, keyFrames)) hasCubic = true;
    }
    final List<double> sorted = keyFrames.toList()..sort();
    if (sorted.length < 2) return sorted;
    final int sub = hasCubic ? 8 : 6;
    final List<double> samples = <double>[];
    for (int i = 0; i < sorted.length - 1; i++) {
      final double t0 = sorted[i];
      final double t1 = sorted[i + 1];
      for (int s = 0; s < sub; s++) {
        samples.add(t0 + (t1 - t0) * (s / sub));
      }
    }
    samples.add(sorted.last);
    return samples;
  }

  List<(double, double)> _evalParametricFixedContour(
    IrGeometry g,
    int compIdx,
    int geomId,
    int? roundFxId,
    double baseRoundRadius,
    double frame, {
    bool applyTracks = true,
    int? clipIdx,
  }) {
    final List<double> p = List<double>.of(g.params);
    double rRad = baseRoundRadius;

    if (applyTracks) {
      rRad = _applyParametricTracksAtFrame(
        g: g,
        params: p,
        compIdx: compIdx,
        geomId: geomId,
        roundFxId: roundFxId,
        baseRoundRadius: baseRoundRadius,
        frame: frame,
        clipIdx: clipIdx,
      );
    }

    if (g.kind == GeometryKind.rect && p.length >= 4) {
      final double x = p[0], y = p[1], w = p[2], h = p[3];
      final double rx =
          math.max(p.length > 4 ? p[4] : 0.0, rRad).clamp(0.0, w.abs() * 0.5);
      final double ry =
          math.max(p.length > 5 ? p[5] : rx, rRad).clamp(0.0, h.abs() * 0.5);
      return _buildRoundedRectPoints(
        (x: x, y: y, w: w, h: h, rx: rx, ry: ry),
        12,
      );
    }

    if (g.kind == GeometryKind.ellipse && p.length >= 4) {
      return _sampleEllipsePoints(p[0], p[1], p[2].abs(), p[3].abs(), 64);
    }

    if (g.kind == GeometryKind.staticPath) {
      final List<_Contour> cs = _flattenGeometry(g, roundRadius: rRad);
      return cs.isNotEmpty ? cs.first.points : const <(double, double)>[];
    }

    final List<_Contour> cs = rRad > 0.05
        ? _roundContours(_flattenPolystar(p), rRad)
        : _flattenPolystar(p);
    return cs.isNotEmpty ? cs.first.points : const <(double, double)>[];
  }

  double _applyParametricTracksAtFrame({
    required IrGeometry g,
    required List<double> params,
    required int compIdx,
    required int geomId,
    required int? roundFxId,
    required double baseRoundRadius,
    required double frame,
    required int? clipIdx,
  }) {
    for (final AnimatedProperty prop in _kParametricProps) {
      final IrTrack? tr = _lookupTrackForClipOrActive(
        clipIdx,
        TrackTargetKind.geometry,
        compIdx,
        geomId,
        prop,
      );
      if (tr == null) continue;
      if (prop == AnimatedProperty.position && params.length >= 2) {
        final (double px, double py) = _evalIrVec2At(tr, frame);
        params[0] = px;
        params[1] = py;
      } else {
        _applyParametricScalarProp(
          g.kind,
          params,
          prop,
          _evalIrScalarAt(tr, frame),
        );
      }
    }
    if (roundFxId == null) return baseRoundRadius;
    final IrTrack? tr = _lookupTrackForClipOrActive(
      clipIdx,
      TrackTargetKind.effect,
      compIdx,
      roundFxId,
      AnimatedProperty.roundRadius,
    );
    return tr != null ? _evalIrScalarAt(tr, frame) : baseRoundRadius;
  }

  _MorphMeshInfo _internAnimatedParametricFill({
    required int compIdx,
    required int geomId,
    required int? roundFxId,
    required double baseRoundRadius,
    int timeRemapGpuTrack = -1,
    double timeSlot = 0.0,
  }) {
    final int timeKey = (timeSlot * 1000).round();
    final (int, int, int, int, int) cacheKey =
        (geomId, 2, roundFxId ?? -1, timeRemapGpuTrack, timeKey);
    final _MorphMeshInfo? cached = _morphMeshCache[cacheKey];
    if (cached != null) return cached;

    final IrGeometry g = doc.geometries[geomId];
    if (_multiClipCount > 1 && _clipTrackLookups.isNotEmpty) {
      final _MorphMeshInfo? multiClip = _tryInternMultiClipParametricFill(
        g: g,
        compIdx: compIdx,
        geomId: geomId,
        roundFxId: roundFxId,
        baseRoundRadius: baseRoundRadius,
        timeRemapGpuTrack: timeRemapGpuTrack,
        timeSlot: timeSlot,
      );
      if (multiClip != null) {
        _morphMeshCache[cacheKey] = multiClip;
        return multiClip;
      }
    }

    final List<double> frames =
        _sampleParametricFrames(compIdx, geomId, roundFxId);
    final List<List<(double, double)>> rawPoses = frames
        .map(
          (double f) => _evalParametricFixedContour(
            g,
            compIdx,
            geomId,
            roundFxId,
            baseRoundRadius,
            f,
          ),
        )
        .toList();
    final int maxV = _maxPolyLength(rawPoses);
    final List<List<(double, double)>> poses = _resampleAllClosed(
      rawPoses,
      maxV,
    );
    List<(double, double)>? restPose;
    if (_multiClipCount > 1 && maxV >= 3) {
      final List<(double, double)> rawRest = _evalParametricFixedContour(
        g,
        compIdx,
        geomId,
        roundFxId,
        baseRoundRadius,
        0.0,
        applyTracks: false,
      );
      if (rawRest.length >= 3) {
        restPose =
            rawRest.length == maxV ? rawRest : _resampleClosed(rawRest, maxV);
      }
    }
    final _MorphMeshInfo info = _packMorphPoses(
      gpuTrackIdx: _emitSyntheticLinearTimingTrack(frames),
      poses: poses,
      restPose: restPose,
      timeRemapGpuTrack: timeRemapGpuTrack,
      timeSlot: timeSlot,
      allowDirectConvex: restPose == null && g.kind != GeometryKind.staticPath,
    );
    _morphMeshCache[cacheKey] = info;
    return info;
  }

  _MorphMeshInfo? _tryInternMultiClipParametricFill({
    required IrGeometry g,
    required int compIdx,
    required int geomId,
    required int? roundFxId,
    required double baseRoundRadius,
    required int timeRemapGpuTrack,
    required double timeSlot,
  }) {
    final List<(double, double)> rawRest = _evalParametricFixedContour(
      g,
      compIdx,
      geomId,
      roundFxId,
      baseRoundRadius,
      0.0,
      applyTracks: false,
    );
    int maxV = rawRest.length;
    final Map<int, (List<double> frames, List<List<(double, double)>> poses)>
        perClip = <int, (List<double>, List<List<(double, double)>>)>{};

    for (int ci = 0; ci < _multiClipCount; ci++) {
      final List<double> cFrames = _sampleParametricFrames(
        compIdx,
        geomId,
        roundFxId,
        clipIdx: ci,
      );
      if (cFrames.isEmpty) continue;
      final List<List<(double, double)>> cPoses = cFrames
          .map(
            (double f) => _evalParametricFixedContour(
              g,
              compIdx,
              geomId,
              roundFxId,
              baseRoundRadius,
              f,
              clipIdx: ci,
            ),
          )
          .toList();
      maxV = math.max(maxV, _maxPolyLength(cPoses));
      perClip[ci] = (cFrames, cPoses);
    }
    if (maxV < 3 || perClip.isEmpty) return null;

    final int outVertOffset = morphVertCount;
    final int groupIdx = morphGroups.length ~/ 8;
    final int restPoseBase = morphPoses.length ~/ 2;
    final _Bounds2D bounds = _Bounds2D();

    _writePaddedMorphPoly(
      rawRest.length == maxV ? rawRest : _resampleClosed(rawRest, maxV),
      maxV,
      bounds,
    );
    final int clipEntryBase = morphClipEntries.length ~/ 2;
    for (int ci = 0; ci < _multiClipCount; ci++) {
      final (List<double> cFrames, List<List<(double, double)>> cPoses)? entry =
          perClip[ci];
      if (entry == null) {
        morphClipEntries
          ..add(0xFFFFFFFF)
          ..add(0);
        continue;
      }
      final int clipPoseBase = morphPoses.length ~/ 2;
      for (final List<(double, double)> poly in entry.$2) {
        _writePaddedMorphPoly(
          poly.length == maxV ? poly : _resampleClosed(poly, maxV),
          maxV,
          bounds,
        );
      }
      morphClipEntries
        ..add(_emitSyntheticLinearTimingTrack(entry.$1))
        ..add(clipPoseBase);
    }

    return _finalizeMorphGroup(
      gpuTrackIdx: 0xFFFFFFFF,
      poseVertCount: maxV,
      poseBase: restPoseBase,
      outVertOffset: outVertOffset,
      groupIdx: groupIdx,
      timeRemapGpuTrack: timeRemapGpuTrack,
      timeSlot: timeSlot,
      extraWord0: clipEntryBase,
      extraWord1: 0xFFFFFFFE,
      fanPolyLengths: <int>[maxV],
      bounds: bounds,
    );
  }

  _MorphMeshInfo _internAnimatedParametricStrokeAsFill({
    required int compIdx,
    required int geomId,
    required int paintId,
    required int? roundFxId,
    required double baseRoundRadius,
    int? trimFxId,
    double baseTrimStart = 0.0,
    double baseTrimEnd = 1.0,
    double baseTrimOffset = 0.0,
    required double strokeWidth,
    CodecStrokeCap cap = CodecStrokeCap.butt,
    int timeRemapGpuTrack = -1,
    double timeSlot = 0.0,
  }) {
    final int? trSw = _lookupIrTrack(
      TrackTargetKind.paint,
      compIdx,
      paintId,
      AnimatedProperty.strokeWidth,
    );
    final int widthKey =
        trSw != null ? -(paintId + 1) : (strokeWidth * 100).round();
    final (int, int, int, int, int) cacheKey = (
      geomId,
      3 + ((trimFxId ?? -1) + 1) * 1000 + cap.index * 100,
      widthKey,
      timeRemapGpuTrack,
      (timeSlot * 1000).round(),
    );
    final _MorphMeshInfo? cached = _morphMeshCache[cacheKey];
    if (cached != null) return cached;

    final ({int? trS, int? trE, int? trO}) trimTracks = trimFxId != null
        ? _lookupTrimEffectTracks(compIdx, trimFxId)
        : (trS: null, trE: null, trO: null);
    final Set<double> kfSet = <double>{
      ..._sampleParametricFrames(compIdx, geomId, roundFxId),
    };
    _addSubdividedTrackFrames(
      kfSet,
      <int?>[trSw, trimTracks.trS, trimTracks.trE, trimTracks.trO],
    );

    final IrGeometry g = doc.geometries[geomId];
    final List<double> frames = kfSet.toList()..sort();
    final List<List<(double, double)>> rawOutlines = <List<(double, double)>>[
      for (final double f in frames)
        _evalParametricStrokeOutlineAtFrame(
          g: g,
          compIdx: compIdx,
          geomId: geomId,
          roundFxId: roundFxId,
          baseRoundRadius: baseRoundRadius,
          trSw: trSw,
          strokeWidth: strokeWidth,
          hasTrim: trimFxId != null,
          trimTracks: trimTracks,
          baseTrimStart: baseTrimStart,
          baseTrimEnd: baseTrimEnd,
          baseTrimOffset: baseTrimOffset,
          cap: cap,
          frame: f,
        ),
    ];
    final int maxV = _maxPolyLength(rawOutlines);
    final _MorphMeshInfo info = _packMorphPoses(
      gpuTrackIdx: _emitSyntheticLinearTimingTrack(frames),
      poses: _resampleAllClosed(rawOutlines, maxV),
      timeRemapGpuTrack: timeRemapGpuTrack,
      timeSlot: timeSlot,
    );
    _morphMeshCache[cacheKey] = info;
    return info;
  }

  void _addSubdividedTrackFrames(Set<double> kfSet, List<int?> trackIds) {
    for (final int? tid in trackIds) {
      if (tid == null) continue;
      final List<IrKeyframe> kfs = _irTracks[tid].keyframes;
      for (int i = 0; i < kfs.length; i++) {
        kfSet.add(kfs[i].frame);
        if (i + 1 < kfs.length) {
          final double t0 = kfs[i].frame;
          final double t1 = kfs[i + 1].frame;
          for (int s = 1; s < 6; s++) {
            kfSet.add(t0 + (t1 - t0) * (s / 6));
          }
        }
      }
    }
  }

  List<(double, double)> _evalParametricStrokeOutlineAtFrame({
    required IrGeometry g,
    required int compIdx,
    required int geomId,
    required int? roundFxId,
    required double baseRoundRadius,
    required int? trSw,
    required double strokeWidth,
    required bool hasTrim,
    required ({int? trS, int? trE, int? trO}) trimTracks,
    required double baseTrimStart,
    required double baseTrimEnd,
    required double baseTrimOffset,
    required CodecStrokeCap cap,
    required double frame,
  }) {
    final double sw = trSw != null
        ? _evalIrScalarAt(_irTracks[trSw], frame).clamp(0.0, 1e6)
        : strokeWidth;
    final double hw = sw * 0.5;
    final List<(double, double)> c = _evalParametricFixedContour(
      g,
      compIdx,
      geomId,
      roundFxId,
      baseRoundRadius,
      frame,
    );
    if (hw <= 1e-4) return <(double, double)>[c.first, c.first, c.first];
    if (!hasTrim) return _buildClosedStrokeOutline(c, hw, closed: true);

    final double ts = trimTracks.trS != null
        ? _evalIrScalarAt(_irTracks[trimTracks.trS!], frame)
        : baseTrimStart;
    final double te = trimTracks.trE != null
        ? _evalIrScalarAt(_irTracks[trimTracks.trE!], frame)
        : baseTrimEnd;
    final double to = trimTracks.trO != null
        ? _evalIrScalarAt(_irTracks[trimTracks.trO!], frame)
        : baseTrimOffset;
    final double tMin = math.min(ts, te);
    final double tMax = math.max(ts, te);
    final double span = tMax - tMin;
    if (span <= 1e-4) return <(double, double)>[c.first, c.first, c.first];
    if (span >= 0.9999) return _buildClosedStrokeOutline(c, hw, closed: true);
    final List<(double, double)> sliced =
        _sliceTrimmedClosedContour(c, tMin + to, tMax + to);
    return _buildClosedStrokeOutline(sliced, hw, closed: false, cap: cap);
  }
}

// -----------------------------------------------------------------------------
// PURE PARAMETRIC HELPERS
// -----------------------------------------------------------------------------

void _applyParametricScalarProp(
  GeometryKind kind,
  List<double> p,
  AnimatedProperty prop,
  double v,
) {
  switch (kind) {
    case GeometryKind.rect when p.length >= 6:
    case GeometryKind.ellipse when p.length >= 4:
      switch (prop) {
        case AnimatedProperty.positionX:
          p[0] = v;
        case AnimatedProperty.positionY:
          p[1] = v;
        case AnimatedProperty.sizeX:
          p[2] = v;
        case AnimatedProperty.sizeY:
          p[3] = v;
        case AnimatedProperty.cornerRadius when kind == GeometryKind.rect:
          p[4] = v;
          p[5] = v;
        default:
          break;
      }
    case GeometryKind.polystar when p.length >= 6:
      switch (prop) {
        case AnimatedProperty.starPoints:
          p[1] = v;
        case AnimatedProperty.outerRadius:
          p[4] = v;
        case AnimatedProperty.innerRadius:
          p[5] = v;
        case AnimatedProperty.starRotation when p.length > 8:
          p[8] = v;
        default:
          break;
      }
    default:
      break;
  }
}

int _maxPolyLength(List<List<(double, double)>> polys) {
  int maxV = 0;
  for (final List<(double, double)> p in polys) {
    if (p.length > maxV) maxV = p.length;
  }
  return maxV;
}

List<List<(double, double)>> _resampleAllClosed(
  List<List<(double, double)>> polys,
  int targetLen,
) =>
    <List<(double, double)>>[
      for (final List<(double, double)> p in polys)
        p.length == targetLen ? p : _resampleClosed(p, targetLen),
    ];
