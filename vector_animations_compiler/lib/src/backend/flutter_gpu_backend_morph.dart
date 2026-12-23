// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'flutter_gpu_backend.dart';

// -----------------------------------------------------------------------------
// MORPH PATH GPU BUFFER PACKING (`MorphEval`)
// -----------------------------------------------------------------------------

extension _GpuEmitterMorph on _GpuEmitter {
  void _appendFanIndices(int baseVertex, Iterable<int> polyLengths) {
    int cursor = baseVertex;
    for (final int n in polyLengths) {
      for (int i = 1; i + 1 < n; i++) {
        fillIndices
          ..add(cursor)
          ..add(cursor + i)
          ..add(cursor + i + 1);
      }
      cursor += n;
    }
  }

  /// Accumulates per-verb quad/cubic subdivision maxima across a morph pose's
  /// coordinates so all poses share identical flattened vertex topology.
  void _accumulateVerbSubdivs(
    List<int> verbs,
    List<double> coords,
    List<int> subdivs,
  ) {
    int ci = 0;
    double cx = 0.0, cy = 0.0;
    for (int vi = 0; vi < verbs.length; vi++) {
      switch (verbs[vi]) {
        case PathVerb.moveTo:
        case PathVerb.lineTo:
          cx = coords[ci++];
          cy = coords[ci++];
        case PathVerb.quadTo:
          final double qx = coords[ci++], qy = coords[ci++];
          final double x = coords[ci++], y = coords[ci++];
          subdivs[vi] = math.max(
            subdivs[vi],
            _quadSubdivCount(cx, cy, qx, qy, x, y).clamp(1, 20),
          );
          cx = x;
          cy = y;
        case PathVerb.cubicTo:
          final double c1x = coords[ci++], c1y = coords[ci++];
          final double c2x = coords[ci++], c2y = coords[ci++];
          final double x = coords[ci++], y = coords[ci++];
          subdivs[vi] = math.max(
            subdivs[vi],
            _cubicSubdivCount(cx, cy, c1x, c1y, c2x, c2y, x, y).clamp(1, 20),
          );
          cx = x;
          cy = y;
        case PathVerb.close:
          break;
      }
    }
  }

  void _writePolysPose(
    Iterable<List<(double, double)>> polys,
    int poseVertCount,
  ) {
    int written = 0;
    for (final List<(double, double)> poly in polys) {
      for (final (double x, double y) in poly) {
        morphPoses
          ..add(x)
          ..add(y);
        written++;
      }
    }
    while (written < poseVertCount) {
      morphPoses
        ..add(0.0)
        ..add(0.0);
      written++;
    }
  }

  void _writeContoursPose(List<_Contour> cs, int poseVertCount) =>
      _writePolysPose(cs.map((_Contour c) => c.points), poseVertCount);

  void _writePaddedMorphPoly(
    List<(double, double)> poly,
    int poseVertCount,
    _Bounds2D bounds,
  ) {
    for (int i = 0; i < poseVertCount; i++) {
      final (double x, double y) = i < poly.length ? poly[i] : poly.last;
      bounds.include(x, y);
      morphPoses
        ..add(x)
        ..add(y);
    }
  }

  /// Finalizes a morph group header, vertex map, triangle fan indices, and
  /// conservative cover quad. Shared across single-morph, multi-morph,
  /// multi-clip, and animated parametric shapes.
  _MorphMeshInfo _finalizeMorphGroup({
    required int gpuTrackIdx,
    required int poseVertCount,
    required int poseBase,
    required int outVertOffset,
    required int groupIdx,
    required int timeRemapGpuTrack,
    required double timeSlot,
    required int extraWord0,
    required int extraWord1,
    required Iterable<int> fanPolyLengths,
    required _Bounds2D bounds,
  }) {
    morphGroups
      ..add(gpuTrackIdx)
      ..add(poseVertCount)
      ..add(poseBase)
      ..add(outVertOffset)
      ..add(timeRemapGpuTrack & 0xFFFFFFFF)
      ..add(_f2u(timeSlot))
      ..add(extraWord0)
      ..add(extraWord1);

    for (int lv = 0; lv < poseVertCount; lv++) {
      morphVertMap
        ..add(groupIdx)
        ..add(lv);
    }
    morphVertCount += poseVertCount;

    final int fanIdxOff = fillIndices.length;
    _appendFanIndices(outVertOffset, fanPolyLengths);
    final int fanIdxCnt = fillIndices.length - fanIdxOff;
    final (int coverOff, int coverCnt) = _emitCoverQuad(
      bounds.minX - 2.0,
      bounds.minY - 2.0,
      bounds.maxX + 2.0,
      bounds.maxY + 2.0,
    );
    return _MorphMeshInfo(
      fanIndexOff: fanIdxOff,
      fanIndexCnt: fanIdxCnt,
      coverIndexOff: coverOff,
      coverIndexCnt: coverCnt,
    );
  }

  _MorphMeshInfo _internMorphFill(
    int geomId,
    int gpuTrackIdx, {
    int timeRemapGpuTrack = -1,
    double timeSlot = 0.0,
  }) {
    final int timeKey = (timeSlot * 1000).round();
    final (int, int, int, int, int) cacheKey =
        (geomId, 0, 0, timeRemapGpuTrack, timeKey);
    final _MorphMeshInfo? cached = _morphMeshCache[cacheKey];
    if (cached != null) return cached;

    final IrGeometry geom = doc.geometries[geomId];
    if (_multiClipCount > 1 && _clipTrackLookups.isNotEmpty) {
      final _MorphMeshInfo? multiClip = _tryInternMultiClipMorphFill(
        geomId: geomId,
        geom: geom,
        gpuTrackIdx: gpuTrackIdx,
        timeRemapGpuTrack: timeRemapGpuTrack,
        timeSlot: timeSlot,
      );
      if (multiClip != null) {
        _morphMeshCache[cacheKey] = multiClip;
        return multiClip;
      }
    }

    final IrTrack tr = _findGeometryPathTrack(geomId)!;
    final int expectedCoords = _expectedVerbCoordCount(geom.verbs);
    final List<int> subdivs = List<int>.filled(geom.verbs.length, 1);
    final bool uniform = tr.keyframes.isNotEmpty &&
        _accumulateKeyframesSubdivs(
          geom.verbs,
          tr.keyframes,
          expectedCoords,
          subdivs,
        );

    final _MorphMeshInfo info = !uniform
        ? _internVariableTopologyMorphFill(
            geom: geom,
            tr: tr,
            expectedCoords: expectedCoords,
            gpuTrackIdx: gpuTrackIdx,
            timeRemapGpuTrack: timeRemapGpuTrack,
            timeSlot: timeSlot,
          )
        : _internUniformMorphFill(
            geom: geom,
            tr: tr,
            subdivs: subdivs,
            gpuTrackIdx: gpuTrackIdx,
            timeRemapGpuTrack: timeRemapGpuTrack,
            timeSlot: timeSlot,
          );
    _morphMeshCache[cacheKey] = info;
    return info;
  }

  _MorphMeshInfo? _tryInternMultiClipMorphFill({
    required int geomId,
    required IrGeometry geom,
    required int gpuTrackIdx,
    required int timeRemapGpuTrack,
    required double timeSlot,
  }) {
    final Map<int, IrTrack> clipTracks = _collectClipPathTracks(geomId);
    if (clipTracks.isEmpty) return null;

    final int expectedCoords = _expectedVerbCoordCount(geom.verbs);
    if (geom.coordinates.length != expectedCoords) return null;
    final List<int> subdivs = List<int>.filled(geom.verbs.length, 1);
    _accumulateVerbSubdivs(geom.verbs, geom.coordinates, subdivs);
    for (final IrTrack ct in clipTracks.values) {
      if (!_accumulateKeyframesSubdivs(
        geom.verbs,
        ct.keyframes,
        expectedCoords,
        subdivs,
      )) {
        return null;
      }
    }

    final List<_Contour> restContours = _flattenPathVerbs(
      geom.verbs,
      geom.coordinates,
      fixedSubdivsPerVerb: subdivs,
    );
    final int poseVertCount = _countContoursVerts(restContours);
    if (poseVertCount < 3) return _emptyMorphMesh;

    final _Bounds2D bounds = _Bounds2D()..includeContours(restContours);
    final int outVertOffset = morphVertCount;
    final int groupIdx = morphGroups.length ~/ 8;
    final int restPoseBase = morphPoses.length ~/ 2;
    _writeContoursPose(restContours, poseVertCount);

    final int clipEntryBase = morphClipEntries.length ~/ 2;
    for (int ci = 0; ci < _multiClipCount; ci++) {
      final IrTrack? ct = clipTracks[ci];
      if (ct == null) {
        morphClipEntries
          ..add(0xFFFFFFFF)
          ..add(0);
        continue;
      }
      final int clipPoseBase = morphPoses.length ~/ 2;
      for (final IrKeyframe kf in ct.keyframes) {
        final List<_Contour> cs = _flattenPathVerbs(
          geom.verbs,
          kf.floatListValue!,
          fixedSubdivsPerVerb: subdivs,
        );
        bounds.includeContours(cs);
        _writeContoursPose(cs, poseVertCount);
      }
      morphClipEntries
        ..add(_internTrackFromIr(ct))
        ..add(clipPoseBase);
    }

    return _finalizeMorphGroup(
      gpuTrackIdx: gpuTrackIdx >= 0 ? gpuTrackIdx : 0xFFFFFFFF,
      poseVertCount: poseVertCount,
      poseBase: restPoseBase,
      outVertOffset: outVertOffset,
      groupIdx: groupIdx,
      timeRemapGpuTrack: timeRemapGpuTrack,
      timeSlot: timeSlot,
      extraWord0: clipEntryBase,
      extraWord1: 0xFFFFFFFE,
      fanPolyLengths: restContours.map((_Contour c) => c.points.length),
      bounds: bounds,
    );
  }

  _MorphMeshInfo _internVariableTopologyMorphFill({
    required IrGeometry geom,
    required IrTrack tr,
    required int expectedCoords,
    required int gpuTrackIdx,
    required int timeRemapGpuTrack,
    required double timeSlot,
  }) {
    final List<List<(double, double)>> posePolys = <List<(double, double)>>[];
    int maxVerts = 0;
    for (final IrKeyframe kf in tr.keyframes) {
      final List<double>? coords = kf.floatListValue;
      final List<_Contour> cs =
          coords != null && coords.length == expectedCoords
              ? _flattenPathVerbs(geom.verbs, coords)
              : _flattenGeometry(geom);
      final List<(double, double)> flat = <(double, double)>[
        for (final _Contour c in cs) ...c.points,
      ];
      if (flat.length > maxVerts) maxVerts = flat.length;
      posePolys.add(flat);
    }
    if (maxVerts < 3 || posePolys.isEmpty) {
      final _StencilMeshInfo st = _emitStencilFillMesh(_flattenGeometry(geom));
      return _MorphMeshInfo(
        fanIndexOff: st.fanIndexOff,
        fanIndexCnt: st.fanIndexCnt,
        coverIndexOff: st.coverIndexOff,
        coverIndexCnt: st.coverIndexCnt,
      );
    }
    return _packMorphPoses(
      gpuTrackIdx: gpuTrackIdx,
      poses: posePolys
          .map((List<(double, double)> p) => _resampleClosed(p, maxVerts))
          .toList(),
      timeRemapGpuTrack: timeRemapGpuTrack,
      timeSlot: timeSlot,
    );
  }

  _MorphMeshInfo _internUniformMorphFill({
    required IrGeometry geom,
    required IrTrack tr,
    required List<int> subdivs,
    required int gpuTrackIdx,
    required int timeRemapGpuTrack,
    required double timeSlot,
  }) {
    final List<List<_Contour>> posesContours = <List<_Contour>>[];
    final _Bounds2D bounds = _Bounds2D();
    for (final IrKeyframe kf in tr.keyframes) {
      final List<_Contour> cs = _flattenPathVerbs(
        geom.verbs,
        kf.floatListValue!,
        fixedSubdivsPerVerb: subdivs,
      );
      posesContours.add(cs);
      bounds.includeContours(cs);
    }

    final List<_Contour> refContours = posesContours.first;
    final int poseVertCount = _countContoursVerts(refContours);
    if (poseVertCount < 3) return _emptyMorphMesh;

    final int outVertOffset = morphVertCount;
    final int groupIdx = morphGroups.length ~/ 8;
    final int poseBase = morphPoses.length ~/ 2;
    for (final List<_Contour> cs in posesContours) {
      _writeContoursPose(cs, poseVertCount);
    }

    return _finalizeMorphGroup(
      gpuTrackIdx: gpuTrackIdx,
      poseVertCount: poseVertCount,
      poseBase: poseBase,
      outVertOffset: outVertOffset,
      groupIdx: groupIdx,
      timeRemapGpuTrack: timeRemapGpuTrack,
      timeSlot: timeSlot,
      extraWord0: 0,
      extraWord1: 0,
      fanPolyLengths: refContours.map((_Contour c) => c.points.length),
      bounds: bounds,
    );
  }

  /// Expands a morphed stroked path (including dashed morph strokes, `H-GPU-4`)
  /// into closed outline polygons per pose so `MorphEval` evaluates it on GPU
  /// and `StencilCover` renders it.
  _MorphMeshInfo _internMorphStrokeAsFill(
    int geomId,
    int gpuTrackIdx,
    double strokeWidth, {
    int compIdx = 0,
    int? paintId,
    List<double>? dashArray,
    double dashOffset = 0.0,
    CodecStrokeCap cap = CodecStrokeCap.butt,
    bool hasTrim = false,
    int? trimFxId,
    double baseTrimStart = 0.0,
    double baseTrimEnd = 1.0,
    double baseTrimOffset = 0.0,
    int timeRemapGpuTrack = -1,
    double timeSlot = 0.0,
  }) {
    final int? irStrokeW = paintId != null
        ? _lookupIrTrack(TrackTargetKind.paint, compIdx, paintId,
            AnimatedProperty.strokeWidth)
        : null;
    final ({int? trS, int? trE, int? trO}) trimTracks =
        hasTrim && trimFxId != null
            ? _lookupTrimEffectTracks(compIdx, trimFxId)
            : (trS: null, trE: null, trO: null);
    final bool hasDash = dashArray != null && dashArray.isNotEmpty;
    final int dashHash = hasDash
        ? Object.hashAll(
            <Object>[...dashArray, (dashOffset * 100).round(), cap])
        : 0;
    final int trimHash = hasTrim
        ? Object.hash(
            trimFxId ?? -1,
            (baseTrimStart * 1000).round(),
            (baseTrimEnd * 1000).round(),
            (baseTrimOffset * 1000).round(),
          )
        : 0;
    final int widthKey = (strokeWidth * 100).round() ^
        (dashHash * 31) ^
        (trimHash * 131) ^
        ((irStrokeW ?? -1) * 997);
    final (int, int, int, int, int) cacheKey =
        (geomId, 1, widthKey, timeRemapGpuTrack, (timeSlot * 1000).round());
    final _MorphMeshInfo? cached = _morphMeshCache[cacheKey];
    if (cached != null) return cached;

    final ({IrTrack tr, int ownerClip})? resolved =
        _findGeometryPathTrackWithClip(geomId);
    if (resolved == null) {
      _morphMeshCache[cacheKey] = _emptyMorphMesh;
      return _emptyMorphMesh;
    }

    final IrGeometry geom = doc.geometries[geomId];
    final List<int> subdivs = _computeBestEffortSubdivs(geom, resolved.tr);
    final ({List<double> frames, int gpuTrack, bool dense}) sampling =
        _resolveMorphStrokeSampling(
      tr: resolved.tr,
      gpuTrackIdx: gpuTrackIdx,
      extraTracks: <int?>[
        irStrokeW,
        trimTracks.trS,
        trimTracks.trE,
        trimTracks.trO,
      ],
    );

    final _Bounds2D bounds = _Bounds2D();
    final List<List<List<(double, double)>>> poseOutlines =
        _sampleMorphStrokePoseOutlines(
      geom: geom,
      tr: resolved.tr,
      subdivs: subdivs,
      sampling: sampling,
      includeRestPose: resolved.ownerClip > 0,
      strokeWidth: strokeWidth,
      irStrokeW: irStrokeW,
      trimTracks: trimTracks,
      dashArray: dashArray,
      dashOffset: dashOffset,
      cap: cap,
      hasTrim: hasTrim,
      baseTrimStart: baseTrimStart,
      baseTrimEnd: baseTrimEnd,
      baseTrimOffset: baseTrimOffset,
      bounds: bounds,
    );

    if (poseOutlines.isEmpty ||
        poseOutlines.every((List<List<(double, double)>> o) => o.isEmpty)) {
      _morphMeshCache[cacheKey] = _emptyMorphMesh;
      return _emptyMorphMesh;
    }
    final ({List<int> slotVertCounts, int poseVertCount}) slots =
        _computeStrokePoseSlotCounts(poseOutlines);
    final int outVertOffset = morphVertCount;
    final int groupIdx = morphGroups.length ~/ 8;
    final int poseBase = morphPoses.length ~/ 2;
    for (final List<List<(double, double)>> outlines in poseOutlines) {
      _writeEqualizedStrokePose(outlines, slots.slotVertCounts);
    }
    final _MorphMeshInfo info = _finalizeMorphGroup(
      gpuTrackIdx: sampling.gpuTrack,
      poseVertCount: slots.poseVertCount,
      poseBase: poseBase,
      outVertOffset: outVertOffset,
      groupIdx: groupIdx,
      timeRemapGpuTrack: timeRemapGpuTrack,
      timeSlot: timeSlot,
      extraWord0: resolved.ownerClip > 0 ? sampling.frames.length : 0,
      extraWord1: resolved.ownerClip,
      fanPolyLengths: slots.slotVertCounts,
      bounds: bounds,
    );
    _morphMeshCache[cacheKey] = info;
    return info;
  }

  _MorphMeshInfo _packMorphPoses({
    required int gpuTrackIdx,
    required List<List<(double, double)>> poses,
    List<(double, double)>? restPose,
    int timeRemapGpuTrack = -1,
    double timeSlot = 0.0,
  }) {
    if (poses.isEmpty || poses.first.length < 3) return _emptyMorphMesh;
    final int poseVertCount = poses.first.length;
    final int outVertOffset = morphVertCount;
    final int groupIdx = morphGroups.length ~/ 8;
    final int poseBase = morphPoses.length ~/ 2;
    final _Bounds2D bounds = _Bounds2D();

    for (final List<(double, double)> poly in poses) {
      _writePaddedMorphPoly(poly, poseVertCount, bounds);
    }
    int restPoseIdx = 0;
    if (restPose != null && restPose.length >= 3) {
      restPoseIdx = poses.length;
      _writePaddedMorphPoly(restPose, poseVertCount, bounds);
    }

    return _finalizeMorphGroup(
      gpuTrackIdx: gpuTrackIdx,
      poseVertCount: poseVertCount,
      poseBase: poseBase,
      outVertOffset: outVertOffset,
      groupIdx: groupIdx,
      timeRemapGpuTrack: timeRemapGpuTrack,
      timeSlot: timeSlot,
      extraWord0: restPoseIdx,
      extraWord1: 0,
      fanPolyLengths: <int>[poseVertCount],
      bounds: bounds,
    );
  }

  _MorphMeshInfo _internMultiMorphFill({
    required int compIdx,
    required List<int> geomIds,
    required double roundRadius,
    int timeRemapGpuTrack = -1,
    double timeSlot = 0.0,
  }) {
    final List<double> frames = _sampleMultiMorphFrames(compIdx, geomIds);
    if (frames.isEmpty) return _emptyMorphMesh;

    final Map<int, List<int>> subdivsByGeom =
        _computeMultiMorphSubdivs(compIdx, geomIds);
    final List<List<_Contour>> posesContours = <List<_Contour>>[];
    final _Bounds2D bounds = _Bounds2D();

    for (final double f in frames) {
      final List<_Contour> frameContours = <_Contour>[];
      for (final _Contour c in _flattenMultiMorphFrame(
        compIdx,
        geomIds,
        f,
        subdivsByGeom,
        roundRadius,
      )) {
        if (c.points.length < 3) continue;
        frameContours.add(c);
        bounds.includePoints(c.points);
      }
      posesContours.add(frameContours);
    }
    if (posesContours.isEmpty || posesContours.first.isEmpty) {
      return _emptyMorphMesh;
    }

    final List<_Contour> refContours = posesContours.first;
    final List<List<(double, double)>> refPolys = <List<(double, double)>>[
      for (final _Contour c in refContours) c.points,
    ];
    final List<List<List<(double, double)>>> posePolys =
        <List<List<(double, double)>>>[
      for (final List<_Contour> cs in posesContours)
        <List<(double, double)>>[for (final _Contour c in cs) c.points],
    ];
    return _packRefMatchedMultiMorphPoses(
      frames: frames,
      refPolys: refPolys,
      posePolys: posePolys,
      timeRemapGpuTrack: timeRemapGpuTrack,
      timeSlot: timeSlot,
      bounds: bounds,
    );
  }

  _MorphMeshInfo _internMultiMorphStrokeAsFill({
    required int compIdx,
    required List<int> geomIds,
    int? paintId,
    required double roundRadius,
    required double strokeWidth,
    List<double>? dashArray,
    double dashOffset = 0.0,
    CodecStrokeCap cap = CodecStrokeCap.butt,
    bool hasTrim = false,
    double baseTrimStart = 0.0,
    double baseTrimEnd = 1.0,
    double baseTrimOffset = 0.0,
    int timeRemapGpuTrack = -1,
    double timeSlot = 0.0,
  }) {
    final int? irStrokeW = paintId != null
        ? _lookupIrTrack(TrackTargetKind.paint, compIdx, paintId,
            AnimatedProperty.strokeWidth)
        : null;
    final List<double> frames = _sampleMultiMorphFrames(
      compIdx,
      geomIds,
      extraTrackIdx: irStrokeW,
    );
    if (frames.isEmpty) return _emptyMorphMesh;

    final Map<int, List<int>> subdivsByGeom =
        _computeMultiMorphSubdivs(compIdx, geomIds);
    final double hw = strokeWidth * 0.5;
    final List<List<List<(double, double)>>> poseOutlines =
        <List<List<(double, double)>>>[];
    final _Bounds2D bounds = _Bounds2D();

    for (final double f in frames) {
      final double curHw = irStrokeW != null
          ? math.max(0.0, _evalIrScalarAt(_irTracks[irStrokeW], f)) * 0.5
          : hw;
      final List<List<(double, double)>> outlines = <List<(double, double)>>[];
      for (final _Contour c in _flattenMultiMorphFrame(
        compIdx,
        geomIds,
        f,
        subdivsByGeom,
        roundRadius,
      )) {
        _appendContourStrokeOutlines(
          c,
          (
            halfWidth: curHw,
            cap: cap,
            dashArray: dashArray,
            dashOffset: dashOffset,
            hasTrim: hasTrim,
            trimStart: baseTrimStart,
            trimEnd: baseTrimEnd,
            trimOffset: baseTrimOffset,
          ),
          outlines,
          bounds,
        );
      }
      poseOutlines.add(outlines);
    }
    if (poseOutlines.isEmpty || poseOutlines.first.isEmpty) {
      return _emptyMorphMesh;
    }

    return _packRefMatchedMultiMorphPoses(
      frames: frames,
      refPolys: poseOutlines.first,
      posePolys: poseOutlines,
      timeRemapGpuTrack: timeRemapGpuTrack,
      timeSlot: timeSlot,
      bounds: bounds,
    );
  }

  List<double> _sampleMultiMorphFrames(
    int compIdx,
    List<int> geomIds, {
    int? extraTrackIdx,
  }) {
    final Set<double> keyFrames = <double>{};
    bool hasCubic = false;
    for (final int gid in geomIds) {
      final int? idx = _lookupIrTrack(
        TrackTargetKind.geometry,
        compIdx,
        gid,
        AnimatedProperty.pathVertices,
      );
      if (idx != null && _collectTrackFrames(_irTracks[idx], keyFrames)) {
        hasCubic = true;
      }
    }
    if (extraTrackIdx != null &&
        _collectTrackFrames(_irTracks[extraTrackIdx], keyFrames)) {
      hasCubic = true;
    }
    final List<double> sorted = keyFrames.toList()..sort();
    if (sorted.length < 2) return sorted;
    final List<double> samples = <double>[];
    for (int i = 0; i < sorted.length - 1; i++) {
      final double t0 = sorted[i];
      final double span = sorted[i + 1] - t0;
      final int sub = (span / 3.0).ceil().clamp(hasCubic ? 6 : 2, 16);
      for (int s = 0; s < sub; s++) {
        samples.add(t0 + span * (s / sub));
      }
    }
    samples.add(sorted.last);
    return samples;
  }

  Map<int, List<int>> _computeMultiMorphSubdivs(
    int compIdx,
    List<int> geomIds,
  ) {
    final Map<int, List<int>> out = <int, List<int>>{};
    for (final int gid in geomIds) {
      if (gid < 0 || gid >= doc.geometries.length) continue;
      final int? idx = _lookupIrTrack(
        TrackTargetKind.geometry,
        compIdx,
        gid,
        AnimatedProperty.pathVertices,
      );
      if (idx == null) continue;
      out[gid] = _computeBestEffortSubdivs(doc.geometries[gid], _irTracks[idx]);
    }
    return out;
  }

  // --- Internal morph helpers ---

  IrTrack? _findGeometryPathTrack(int geomId) {
    for (final MapEntry<(TrackTargetKind, int, int, AnimatedProperty), int> e
        in _trackLookup.entries) {
      if (e.key.$1 == TrackTargetKind.geometry &&
          e.key.$3 == geomId &&
          e.key.$4 == AnimatedProperty.pathVertices) {
        return _irTracks[e.value];
      }
    }
    return null;
  }

  Map<int, IrTrack> _collectClipPathTracks(int geomId) {
    final Map<int, IrTrack> clipTracks = <int, IrTrack>{};
    for (int ci = 0; ci < _multiClipCount; ci++) {
      final IrTrack? ct = _lookupTrackInClip(
        ci,
        TrackTargetKind.geometry,
        0,
        geomId,
        AnimatedProperty.pathVertices,
      );
      if (ct != null && ct.keyframes.isNotEmpty) clipTracks[ci] = ct;
    }
    return clipTracks;
  }

  ({IrTrack tr, int ownerClip})? _findGeometryPathTrackWithClip(int geomId) {
    final IrTrack? active = _findGeometryPathTrack(geomId);
    if (active != null) return (tr: active, ownerClip: 0);
    if (_multiClipCount <= 1 || _clipTrackLookups.isEmpty) return null;
    final Map<int, IrTrack> clipTracks = _collectClipPathTracks(geomId);
    if (clipTracks.isEmpty) return null;
    final MapEntry<int, IrTrack> first = clipTracks.entries.first;
    return (tr: first.value, ownerClip: first.key);
  }

  bool _accumulateKeyframesSubdivs(
    List<int> verbs,
    List<IrKeyframe> keyframes,
    int expectedCoords,
    List<int> subdivs,
  ) {
    for (final IrKeyframe kf in keyframes) {
      final List<double>? coords = kf.floatListValue;
      if (coords == null || coords.length != expectedCoords) return false;
      _accumulateVerbSubdivs(verbs, coords, subdivs);
    }
    return true;
  }

  List<int> _computeBestEffortSubdivs(IrGeometry geom, IrTrack tr) {
    final List<int> subdivs = List<int>.filled(geom.verbs.length, 1);
    final int expectedCoords = _expectedVerbCoordCount(geom.verbs);
    for (final IrKeyframe kf in tr.keyframes) {
      final List<double> coords = kf.floatListValue ?? geom.coordinates;
      if (coords.length == expectedCoords) {
        _accumulateVerbSubdivs(geom.verbs, coords, subdivs);
      }
    }
    return subdivs;
  }

  ({int? trS, int? trE, int? trO}) _lookupTrimEffectTracks(
    int compIdx,
    int trimFxId,
  ) =>
      (
        trS: _lookupIrTrack(
          TrackTargetKind.effect,
          compIdx,
          trimFxId,
          AnimatedProperty.trimStart,
        ),
        trE: _lookupIrTrack(
          TrackTargetKind.effect,
          compIdx,
          trimFxId,
          AnimatedProperty.trimEnd,
        ),
        trO: _lookupIrTrack(
          TrackTargetKind.effect,
          compIdx,
          trimFxId,
          AnimatedProperty.trimOffset,
        ),
      );

  ({List<double> frames, int gpuTrack, bool dense})
      _resolveMorphStrokeSampling({
    required IrTrack tr,
    required int gpuTrackIdx,
    required List<int?> extraTracks,
  }) {
    final bool hasExtra = extraTracks.any((int? t) => t != null);
    final bool needsDense = hasExtra || _hasLongOrCubicMorphSpan(tr.keyframes);
    if (!needsDense) {
      final List<double> frames = <double>[
        for (final IrKeyframe kf in tr.keyframes) kf.frame,
      ];
      return (
        frames: frames,
        gpuTrack: gpuTrackIdx >= 0
            ? gpuTrackIdx
            : _emitSyntheticLinearTimingTrack(frames),
        dense: false,
      );
    }

    final Set<double> kfSet = <double>{
      for (final IrKeyframe kf in tr.keyframes) kf.frame,
    };
    for (final int? tid in extraTracks) {
      if (tid != null) _collectTrackFrames(_irTracks[tid], kfSet);
    }
    final List<double> dense = _subdivideDenseMorphFrames(
      kfSet.toList()..sort(),
    );
    return (
      frames: dense,
      gpuTrack: _emitSyntheticLinearTimingTrack(dense),
      dense: true,
    );
  }

  double _evalOptionalIrScalar(
          int? irTrackIdx, double frame, double fallback) =>
      irTrackIdx != null
          ? _evalIrScalarAt(_irTracks[irTrackIdx], frame)
          : fallback;

  List<List<List<(double, double)>>> _sampleMorphStrokePoseOutlines({
    required IrGeometry geom,
    required IrTrack tr,
    required List<int> subdivs,
    required ({List<double> frames, int gpuTrack, bool dense}) sampling,
    required bool includeRestPose,
    required double strokeWidth,
    required int? irStrokeW,
    required ({int? trS, int? trE, int? trO}) trimTracks,
    required List<double>? dashArray,
    required double dashOffset,
    required CodecStrokeCap cap,
    required bool hasTrim,
    required double baseTrimStart,
    required double baseTrimEnd,
    required double baseTrimOffset,
    required _Bounds2D bounds,
  }) {
    final int totalPoses =
        includeRestPose ? sampling.frames.length + 1 : sampling.frames.length;
    final List<List<List<(double, double)>>> poseOutlines =
        <List<List<(double, double)>>>[];

    for (int fi = 0; fi < totalPoses; fi++) {
      final bool isRestPose = includeRestPose && fi == sampling.frames.length;
      final double f = isRestPose ? 0.0 : sampling.frames[fi];
      final List<double> coords = isRestPose
          ? geom.coordinates
          : (sampling.dense
              ? _evalIrFloatListAt(tr, f, geom.coordinates)
              : (tr.keyframes[fi].floatListValue ?? geom.coordinates));
      final double curHw =
          math.max(0.0, _evalOptionalIrScalar(irStrokeW, f, strokeWidth)) * 0.5;
      final List<List<(double, double)>> outlines = <List<(double, double)>>[];
      if (curHw > 1e-4) {
        final _StrokeOutlineSpec spec = (
          halfWidth: curHw,
          cap: cap,
          dashArray: dashArray,
          dashOffset: dashOffset,
          hasTrim: hasTrim,
          trimStart: _evalOptionalIrScalar(trimTracks.trS, f, baseTrimStart),
          trimEnd: _evalOptionalIrScalar(trimTracks.trE, f, baseTrimEnd),
          trimOffset: _evalOptionalIrScalar(trimTracks.trO, f, baseTrimOffset),
        );
        final List<_Contour> cs = _flattenPathVerbs(
          geom.verbs,
          coords,
          fixedSubdivsPerVerb: subdivs,
        );
        for (final _Contour c in cs) {
          _appendContourStrokeOutlines(c, spec, outlines, bounds);
        }
      }
      poseOutlines.add(outlines);
    }
    return poseOutlines;
  }

  void _writeEqualizedStrokePose(
    List<List<(double, double)>> outlines,
    List<int> slotVertCounts,
  ) {
    for (int si = 0; si < slotVertCounts.length; si++) {
      final int targetN = slotVertCounts[si];
      if (si < outlines.length && outlines[si].length >= 3) {
        final List<(double, double)> poly = outlines[si].length == targetN
            ? outlines[si]
            : _resamplePolygon(outlines[si], targetN);
        for (final (double x, double y) in poly) {
          morphPoses
            ..add(x)
            ..add(y);
        }
      } else {
        for (int k = 0; k < targetN; k++) {
          morphPoses
            ..add(0.0)
            ..add(0.0);
        }
      }
    }
  }

  List<_Contour> _flattenMultiMorphFrame(
    int compIdx,
    List<int> geomIds,
    double frame,
    Map<int, List<int>> subdivsByGeom,
    double roundRadius,
  ) {
    final List<_Contour> out = <_Contour>[];
    for (final int gid in geomIds) {
      if (gid < 0 || gid >= doc.geometries.length) continue;
      final IrGeometry g = doc.geometries[gid];
      final int? irIdx = _lookupIrTrack(
        TrackTargetKind.geometry,
        compIdx,
        gid,
        AnimatedProperty.pathVertices,
      );
      if (irIdx != null) {
        final List<double> coords =
            _evalIrFloatListAt(_irTracks[irIdx], frame, g.coordinates);
        out.addAll(
          _flattenPathVerbs(
            g.verbs,
            coords,
            fixedSubdivsPerVerb: subdivsByGeom[gid],
          ),
        );
      } else {
        out.addAll(_flattenGeometry(g, roundRadius: roundRadius));
      }
    }
    return out;
  }

  _MorphMeshInfo _packRefMatchedMultiMorphPoses({
    required List<double> frames,
    required List<List<(double, double)>> refPolys,
    required List<List<List<(double, double)>>> posePolys,
    required int timeRemapGpuTrack,
    required double timeSlot,
    required _Bounds2D bounds,
  }) {
    int poseVertCount = 0;
    for (final List<(double, double)> poly in refPolys) {
      poseVertCount += poly.length;
    }
    final int gpuTrack = _emitSyntheticLinearTimingTrack(frames);
    final int outVertOffset = morphVertCount;
    final int groupIdx = morphGroups.length ~/ 8;
    final int poseBase = morphPoses.length ~/ 2;

    for (final List<List<(double, double)>> polys in posePolys) {
      final List<List<(double, double)>> matched = <List<(double, double)>>[];
      for (int i = 0; i < refPolys.length; i++) {
        final List<(double, double)> src =
            i < polys.length ? polys[i] : refPolys[i];
        final int targetLen = refPolys[i].length;
        matched.add(
          src.length == targetLen ? src : _resampleClosed(src, targetLen),
        );
      }
      _writePolysPose(matched, poseVertCount);
    }

    return _finalizeMorphGroup(
      gpuTrackIdx: gpuTrack,
      poseVertCount: poseVertCount,
      poseBase: poseBase,
      outVertOffset: outVertOffset,
      groupIdx: groupIdx,
      timeRemapGpuTrack: timeRemapGpuTrack,
      timeSlot: timeSlot,
      extraWord0: 0,
      extraWord1: 0,
      fanPolyLengths: refPolys.map((List<(double, double)> p) => p.length),
      bounds: bounds,
    );
  }
}

// -----------------------------------------------------------------------------
// PURE MORPH HELPERS
// -----------------------------------------------------------------------------

int _expectedVerbCoordCount(List<int> verbs) {
  int total = 0;
  for (final int v in verbs) {
    total += PathVerb.coordinateCount(v);
  }
  return total;
}

int _countContoursVerts(List<_Contour> contours) {
  int total = 0;
  for (final _Contour c in contours) {
    total += c.points.length;
  }
  return total;
}

bool _hasLongOrCubicMorphSpan(List<IrKeyframe> kfs) {
  for (int i = 0; i + 1 < kfs.length; i++) {
    final IrKeyframe a = kfs[i];
    if (a.interpolation == InterpolationMode.hold) continue;
    if (a.interpolation == InterpolationMode.cubicBezier ||
        kfs[i + 1].frame - a.frame > 3.0) {
      return true;
    }
  }
  return false;
}

bool _collectTrackFrames(IrTrack tr, Set<double> keyFrames) {
  bool hasCubic = false;
  for (final IrKeyframe kf in tr.keyframes) {
    keyFrames.add(kf.frame);
    if (kf.interpolation == InterpolationMode.cubicBezier) hasCubic = true;
  }
  return hasCubic;
}

List<double> _subdivideDenseMorphFrames(List<double> sorted) {
  final List<double> dense = <double>[];
  for (int i = 0; i < sorted.length; i++) {
    dense.add(sorted[i]);
    if (i + 1 >= sorted.length) continue;
    final double span = sorted[i + 1] - sorted[i];
    if (span <= 1.0) continue;
    final int sub = (span / 2.0).ceil().clamp(2, 14);
    for (int s = 1; s < sub; s++) {
      dense.add(sorted[i] + span * (s / sub));
    }
  }
  return dense;
}

({List<int> slotVertCounts, int poseVertCount}) _computeStrokePoseSlotCounts(
  List<List<List<(double, double)>>> poseOutlines,
) {
  int maxSlots = 0;
  for (final List<List<(double, double)>> pose in poseOutlines) {
    maxSlots = math.max(maxSlots, pose.length);
  }
  final List<int> slotVertCounts = List<int>.filled(maxSlots, 3);
  for (final List<List<(double, double)>> pose in poseOutlines) {
    for (int si = 0; si < pose.length; si++) {
      slotVertCounts[si] = math.max(slotVertCounts[si], pose[si].length);
    }
  }
  int poseVertCount = 0;
  for (final int vc in slotVertCounts) {
    poseVertCount += vc;
  }
  return (slotVertCounts: slotVertCounts, poseVertCount: poseVertCount);
}
