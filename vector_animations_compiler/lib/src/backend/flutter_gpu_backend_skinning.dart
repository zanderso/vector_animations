// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'flutter_gpu_backend.dart';

// -----------------------------------------------------------------------------
// GPU SKELETAL SKINNING BUFFER PACKING (`SkinEval`)
// -----------------------------------------------------------------------------

extension _GpuEmitterSkinning on _GpuEmitter {
  void _resolveSkinTendons() {
    for (final _PendingGpuSkinGroup pg in _pendingSkinGroups) {
      final List<int> tendonBones = pg.skin.tendonBoneNodeIndices;
      for (int t = 0; t < tendonBones.length; t++) {
        final int irBone = tendonBones[t];
        final int gpuBone =
            (irBone == kNoResourceId) ? -1 : (pg.compGpuNodes[irBone] ?? -1);
        skinTendons[(pg.tendonOff + t) * 8 + 3] = _i2f(gpuBone);
      }
    }
  }

  /// Appends a `SkinEval` group into `skinGroups`, `skinTendons`, `skinVertices`,
  /// `skinVertMap`, reserving output vertices in the shared `DynamicVertices`
  /// buffer (`morphVertCount`). Returns the allocated `outBase` vertex offset.
  int _emitSkinGroupRaw({
    required int gpuNodeIdx,
    required IrGeometrySkin? skin,
    required Map<int, int> compGpuNodes,
    required List<double> baseCoords,
    required List<int> packedBoneIdxs,
    required List<int> packedWeights,
  }) {
    final int vertCount = packedBoneIdxs.length;
    if (vertCount == 0) return morphVertCount;
    final int groupIdx = skinGroups.length ~/ 4;
    final int tendonOff = skinTendons.length ~/ 8;
    final int tendonCnt = skin != null ? skin.tendonBoneNodeIndices.length : 0;
    final int outBase = morphVertCount;

    skinGroups
      ..add(gpuNodeIdx & 0xFFFFFFFF)
      ..add(tendonOff)
      ..add(tendonCnt)
      ..add(outBase);

    if (skin != null && tendonCnt > 0) {
      final List<double> mats = skin.tendonInvBindMatrices;
      for (int t = 0; t < tendonCnt; t++) {
        final int bo = t * 6;
        // Row-major 2x3 packed into 2 vec4s:
        // [0] = (a, c, tx, i2f(boneNodeIdx)), [1] = (b, d, ty, 0.0)
        skinTendons
          ..add(mats[bo + 0])
          ..add(mats[bo + 2])
          ..add(mats[bo + 4])
          ..add(_i2f(-1))
          ..add(mats[bo + 1])
          ..add(mats[bo + 3])
          ..add(mats[bo + 5])
          ..add(0.0);
      }
      _pendingSkinGroups.add(
        _PendingGpuSkinGroup(
          tendonOff: tendonOff,
          skin: skin,
          compGpuNodes: compGpuNodes,
        ),
      );
    }

    for (int lv = 0; lv < vertCount; lv++) {
      skinVertices
        ..add(baseCoords[lv * 2])
        ..add(baseCoords[lv * 2 + 1])
        ..add(_u2f(packedBoneIdxs[lv]))
        ..add(_u2f(packedWeights[lv]));
      skinVertMap
        ..add(groupIdx)
        ..add(lv);
    }

    morphVertCount += vertCount;
    skinVertCount += vertCount;
    return outBase;
  }

  void _emitSkinGroupWithFans({
    required int gpuNodeIdx,
    required IrGeometrySkin? skin,
    required Map<int, int> compGpuNodes,
    required _SkinBatchBuffers batch,
  }) {
    if (batch.packedIdxs.isEmpty) return;
    final int outBase = _emitSkinGroupRaw(
      gpuNodeIdx: gpuNodeIdx,
      skin: skin,
      compGpuNodes: compGpuNodes,
      baseCoords: batch.baseCoords,
      packedBoneIdxs: batch.packedIdxs,
      packedWeights: batch.packedVals,
    );
    _appendFanIndices(outBase, batch.polyCounts);
  }

  _MorphMeshInfo _finalizeSkinMesh(int fanIdxOff, _Bounds2D bounds) {
    final int fanIdxCnt = fillIndices.length - fanIdxOff;
    if (fanIdxCnt == 0) return _emptyMorphMesh;
    // Generous cover quad so skeletal bone motion never clips out of bounds.
    final double pad = math.max(
              math.max(bounds.maxX - bounds.minX, bounds.maxY - bounds.minY),
              math.max(doc.width, doc.height),
            ) *
            2.0 +
        512.0;
    final (int coverOff, int coverCnt) = _emitCoverQuad(
      bounds.minX - pad,
      bounds.minY - pad,
      bounds.maxX + pad,
      bounds.maxY + pad,
    );
    return _MorphMeshInfo(
      fanIndexOff: fanIdxOff,
      fanIndexCnt: fanIdxCnt,
      coverIndexOff: coverOff,
      coverIndexCnt: coverCnt,
    );
  }

  /// Flattens a skinned path into contours carrying `(baseX, baseY)` in
  /// `skin.baseCoords` space, Bernstein-blended per-vertex bone weights, and
  /// rest-pose `(restX, restY)` for exact subdivision density & stroke scaling.
  List<_SkinnedContour> _flattenSkinnedPath(
    IrGeometry geom,
    IrGeometrySkin skin,
  ) {
    final List<double> restCoords = geom.coordinates;
    final List<double> baseCoords = skin.baseCoords;
    final List<int> pIdxs = skin.packedBoneIndices;
    final int pointCount = pIdxs.length;
    if (baseCoords.length != pointCount * 2 ||
        restCoords.length != pointCount * 2) {
      return const <_SkinnedContour>[];
    }

    final List<_SkinnedContour> out = <_SkinnedContour>[];
    final _SkinnedContourAccum cur = _SkinnedContourAccum();
    _SkinnedPtState cursorPt = _kZeroSkinnedPt;
    int ptCursor = 0;

    for (final int v in geom.verbs) {
      switch (v) {
        case PathVerb.moveTo:
          cur.flushInto(out, closed: false);
          if (ptCursor < pointCount) {
            cursorPt = _readSkinnedPt(skin, restCoords, ptCursor++);
            cur.push(cursorPt);
          }
        case PathVerb.lineTo:
          if (ptCursor < pointCount) {
            cursorPt = _readSkinnedPt(skin, restCoords, ptCursor++);
            cur.push(cursorPt);
          }
        case PathVerb.quadTo:
          final ({int cursor, _SkinnedPtState pt}) next = _stepSkinnedQuad(
            cur,
            skin,
            restCoords,
            (pt: cursorPt, cursor: ptCursor, limit: pointCount),
          );
          cursorPt = next.pt;
          ptCursor = next.cursor;
        case PathVerb.cubicTo:
          final ({int cursor, _SkinnedPtState pt}) next = _stepSkinnedCubic(
            cur,
            skin,
            restCoords,
            (pt: cursorPt, cursor: ptCursor, limit: pointCount),
          );
          cursorPt = next.pt;
          ptCursor = next.cursor;
        case PathVerb.close:
          cur.flushInto(out, closed: true);
      }
    }
    cur.flushInto(out, closed: false);
    return out;
  }

  ({int cursor, _SkinnedPtState pt}) _stepSkinnedQuad(
    _SkinnedContourAccum cur,
    IrGeometrySkin skin,
    List<double> restCoords,
    ({_SkinnedPtState pt, int cursor, int limit}) st,
  ) {
    if (st.cursor + 1 >= st.limit) return (cursor: st.cursor, pt: st.pt);
    final _SkinnedPtState p0 = st.pt;
    final _SkinnedPtState qPt = _readSkinnedPt(skin, restCoords, st.cursor);
    final _SkinnedPtState ePt = _readSkinnedPt(skin, restCoords, st.cursor + 1);
    final int steps = _quadSubdivCount(
      p0.rx,
      p0.ry,
      qPt.rx,
      qPt.ry,
      ePt.rx,
      ePt.ry,
    ).clamp(1, options.maxSubdivisionsPerCurve);
    for (int k = 1; k <= steps; k++) {
      final double t = k / steps;
      final double mt = 1.0 - t;
      final double w0 = mt * mt;
      final double w1 = 2.0 * mt * t;
      final double w2 = t * t;
      final (int bi, int bv) = k == steps
          ? (ePt.bi, ePt.bv)
          : _blendPackedWeights4(
              (p0.bi, p0.bv, w0),
              (qPt.bi, qPt.bv, w1),
              (ePt.bi, ePt.bv, w2),
              (0, 0, 0.0),
            );
      cur.push((
        bx: w0 * p0.bx + w1 * qPt.bx + w2 * ePt.bx,
        by: w0 * p0.by + w1 * qPt.by + w2 * ePt.by,
        rx: w0 * p0.rx + w1 * qPt.rx + w2 * ePt.rx,
        ry: w0 * p0.ry + w1 * qPt.ry + w2 * ePt.ry,
        bi: bi,
        bv: bv,
      ));
    }
    return (cursor: st.cursor + 2, pt: ePt);
  }

  ({int cursor, _SkinnedPtState pt}) _stepSkinnedCubic(
    _SkinnedContourAccum cur,
    IrGeometrySkin skin,
    List<double> restCoords,
    ({_SkinnedPtState pt, int cursor, int limit}) st,
  ) {
    if (st.cursor + 2 >= st.limit) return (cursor: st.cursor, pt: st.pt);
    final _SkinnedPtState p0 = st.pt;
    final _SkinnedPtState c1 = _readSkinnedPt(skin, restCoords, st.cursor);
    final _SkinnedPtState c2 = _readSkinnedPt(skin, restCoords, st.cursor + 1);
    final _SkinnedPtState ePt = _readSkinnedPt(skin, restCoords, st.cursor + 2);
    final int steps = _cubicSubdivCount(
      p0.rx,
      p0.ry,
      c1.rx,
      c1.ry,
      c2.rx,
      c2.ry,
      ePt.rx,
      ePt.ry,
    ).clamp(2, options.maxSubdivisionsPerCurve);
    for (int k = 1; k <= steps; k++) {
      final double t = k / steps;
      final double mt = 1.0 - t;
      final double w0 = mt * mt * mt;
      final double w1 = 3.0 * mt * mt * t;
      final double w2 = 3.0 * mt * t * t;
      final double w3 = t * t * t;
      final (int bi, int bv) = k == steps
          ? (ePt.bi, ePt.bv)
          : _blendPackedWeights4(
              (p0.bi, p0.bv, w0),
              (c1.bi, c1.bv, w1),
              (c2.bi, c2.bv, w2),
              (ePt.bi, ePt.bv, w3),
            );
      cur.push((
        bx: w0 * p0.bx + w1 * c1.bx + w2 * c2.bx + w3 * ePt.bx,
        by: w0 * p0.by + w1 * c1.by + w2 * c2.by + w3 * ePt.by,
        rx: w0 * p0.rx + w1 * c1.rx + w2 * c2.rx + w3 * ePt.rx,
        ry: w0 * p0.ry + w1 * c1.ry + w2 * c2.ry + w3 * ePt.ry,
        bi: bi,
        bv: bv,
      ));
    }
    return (cursor: st.cursor + 3, pt: ePt);
  }

  /// Interns a skinned (possibly multi-geometry) fill path into `SkinEval`
  /// buffers and returns stencil-cover fan + generous cover quad indices.
  _MorphMeshInfo _internSkinnedFill({
    required int gpuNodeIdx,
    required List<int> geomIds,
    required Map<int, int> compGpuNodes,
  }) {
    final int fanIdxOff = fillIndices.length;
    final _Bounds2D bounds = _Bounds2D();

    for (final int gid in geomIds) {
      if (gid < 0 || gid >= doc.geometries.length) continue;
      final IrGeometry g = doc.geometries[gid];
      final IrGeometrySkin? skin = _skinByGeomId[gid];
      final _SkinBatchBuffers batch = _collectSkinnedFillBatch(g, skin, bounds);
      _emitSkinGroupWithFans(
        gpuNodeIdx: gpuNodeIdx,
        skin: skin,
        compGpuNodes: compGpuNodes,
        batch: batch,
      );
    }

    return _finalizeSkinMesh(fanIdxOff, bounds);
  }

  _SkinBatchBuffers _collectSkinnedFillBatch(
    IrGeometry g,
    IrGeometrySkin? skin,
    _Bounds2D bounds,
  ) {
    final _SkinBatchBuffers batch = _SkinBatchBuffers();
    if (skin != null) {
      for (final _SkinnedContour c in _flattenSkinnedPath(g, skin)) {
        if (c.packedIdxs.length < 3) continue;
        bounds.includeFlatCoords(c.restCoords);
        batch.addSkinnedContour(c);
      }
      return batch;
    }
    for (final _Contour c in _flattenGeometry(g)) {
      if (c.points.length < 3) continue;
      bounds.includePoints(c.points);
      batch.addStaticPoly(c.points);
    }
    return batch;
  }

  /// Interns a skinned stroked path by expanding its base spine into ribbon
  /// polygons in base-coord space, assigning each ribbon vertex its spine
  /// point's bone weights, and rendering via GPU `SkinEval` + `StencilCover`.
  _MorphMeshInfo _internSkinnedStrokeAsFill({
    required int gpuNodeIdx,
    required List<int> geomIds,
    required Map<int, int> compGpuNodes,
    required double strokeWidth,
    required CodecStrokeCap cap,
    required CodecStrokeJoin join,
  }) {
    final int fanIdxOff = fillIndices.length;
    final _Bounds2D bounds = _Bounds2D();
    final double hw = strokeWidth * 0.5;
    final bool useConvexRound =
        cap == CodecStrokeCap.round || join == CodecStrokeJoin.round;

    for (final int gid in geomIds) {
      if (gid < 0 || gid >= doc.geometries.length) continue;
      final IrGeometry g = doc.geometries[gid];
      final IrGeometrySkin? skin = _skinByGeomId[gid];
      final _SkinBatchBuffers batch = _SkinBatchBuffers();
      if (skin != null) {
        for (final _SkinnedContour c in _flattenSkinnedPath(g, skin)) {
          _appendSkinnedContourStrokeRibbon(
            c,
            (hw: hw, cap: cap, useConvexRound: useConvexRound),
            batch,
            bounds,
          );
        }
      } else {
        _appendStaticCompanionStroke(
          _flattenGeometry(g),
          (hw: hw, cap: cap, useConvexRound: useConvexRound),
          batch,
          bounds,
        );
      }
      _emitSkinGroupWithFans(
        gpuNodeIdx: gpuNodeIdx,
        skin: skin,
        compGpuNodes: compGpuNodes,
        batch: batch,
      );
    }

    return _finalizeSkinMesh(fanIdxOff, bounds);
  }
}

// -----------------------------------------------------------------------------
// PURE SKINNING HELPERS & BATCH BUFFERS
// -----------------------------------------------------------------------------

typedef _SkinnedPtState = ({
  double bx,
  double by,
  double rx,
  double ry,
  int bi,
  int bv,
});

const _SkinnedPtState _kZeroSkinnedPt = (
  bx: 0.0,
  by: 0.0,
  rx: 0.0,
  ry: 0.0,
  bi: 0,
  bv: 0,
);

_SkinnedPtState _readSkinnedPt(
  IrGeometrySkin skin,
  List<double> restCoords,
  int index,
) =>
    (
      bx: skin.baseCoords[index * 2],
      by: skin.baseCoords[index * 2 + 1],
      rx: restCoords[index * 2],
      ry: restCoords[index * 2 + 1],
      bi: skin.packedBoneIndices[index],
      bv: skin.packedWeights[index],
    );

final class _SkinnedContourAccum {
  List<double> baseCoords = <double>[];
  List<double> restCoords = <double>[];
  List<int> packedIdxs = <int>[];
  List<int> packedVals = <int>[];

  void push(_SkinnedPtState p) {
    baseCoords
      ..add(p.bx)
      ..add(p.by);
    restCoords
      ..add(p.rx)
      ..add(p.ry);
    packedIdxs.add(p.bi);
    packedVals.add(p.bv);
  }

  void flushInto(List<_SkinnedContour> out, {required bool closed}) {
    if (packedIdxs.length >= 2) {
      out.add(
        _SkinnedContour(
          baseCoords: baseCoords,
          restCoords: restCoords,
          packedIdxs: packedIdxs,
          packedVals: packedVals,
          closed: closed,
        ),
      );
    }
    baseCoords = <double>[];
    restCoords = <double>[];
    packedIdxs = <int>[];
    packedVals = <int>[];
  }
}

final class _SkinBatchBuffers {
  final List<double> baseCoords = <double>[];
  final List<int> packedIdxs = <int>[];
  final List<int> packedVals = <int>[];
  final List<int> polyCounts = <int>[];

  void addSkinnedContour(_SkinnedContour c) {
    baseCoords.addAll(c.baseCoords);
    packedIdxs.addAll(c.packedIdxs);
    packedVals.addAll(c.packedVals);
    polyCounts.add(c.packedIdxs.length);
  }

  void addStaticPoly(List<(double, double)> poly) {
    for (final (double x, double y) in poly) {
      baseCoords
        ..add(x)
        ..add(y);
      packedIdxs.add(0);
      packedVals.add(0);
    }
    polyCounts.add(poly.length);
  }
}

void _accumulatePackedWeights(
  Map<int, double> acc,
  int pIdx,
  int pVal,
  double coeff,
) {
  if (coeff <= 1e-6 || pVal == 0) return;
  for (int k = 0; k < 4; k++) {
    final int shift = k * 8;
    final int wb = (pVal >>> shift) & 0xFF;
    if (wb == 0) continue;
    final int bi = (pIdx >>> shift) & 0xFF;
    acc[bi] = (acc[bi] ?? 0.0) + coeff * wb;
  }
}

/// Blends up to 4 weighted packed `(boneIdxs, boneWeights)` tuples, returning
/// top-4 bone weights normalized to sum to 255.
(int packedIdxs, int packedWeights) _blendPackedWeights4(
  (int idx, int w, double c) t0,
  (int idx, int w, double c) t1,
  (int idx, int w, double c) t2,
  (int idx, int w, double c) t3,
) {
  if (t0.$1 == t1.$1 &&
      t1.$1 == t2.$1 &&
      t2.$1 == t3.$1 &&
      t0.$2 == t1.$2 &&
      t1.$2 == t2.$2 &&
      t2.$2 == t3.$2) {
    return (t0.$1, t0.$2);
  }
  final Map<int, double> acc = <int, double>{};
  _accumulatePackedWeights(acc, t0.$1, t0.$2, t0.$3);
  _accumulatePackedWeights(acc, t1.$1, t1.$2, t1.$3);
  _accumulatePackedWeights(acc, t2.$1, t2.$2, t2.$3);
  _accumulatePackedWeights(acc, t3.$1, t3.$2, t3.$3);
  if (acc.isEmpty) return (0, 0);

  final List<MapEntry<int, double>> entries = acc.entries.toList()
    ..sort(
      (MapEntry<int, double> a, MapEntry<int, double> b) =>
          b.value.compareTo(a.value),
    );
  final int count = math.min(4, entries.length);
  double sum = 0.0;
  for (int i = 0; i < count; i++) {
    sum += entries[i].value;
  }
  if (sum <= 1e-6) return (0, 0);

  final List<int> bIdxs = List<int>.filled(4, 0);
  final List<int> bVals = List<int>.filled(4, 0);
  int intSum = 0;
  for (int i = 0; i < count; i++) {
    bIdxs[i] = entries[i].key & 0xFF;
    final int q = ((entries[i].value / sum) * 255.0).round().clamp(0, 255);
    bVals[i] = q;
    intSum += q;
  }
  if (intSum != 255 && count > 0) {
    bVals[0] = (bVals[0] + (255 - intSum)).clamp(0, 255);
  }
  int outIdx = 0;
  int outVal = 0;
  for (int i = 0; i < count; i++) {
    if (bVals[i] == 0) continue;
    final int shift = i * 8;
    outIdx |= (bIdxs[i] & 0xFF) << shift;
    outVal |= (bVals[i] & 0xFF) << shift;
  }
  return (outIdx, outVal);
}

void _appendSkinnedContourStrokeRibbon(
  _SkinnedContour c,
  ({double hw, CodecStrokeCap cap, bool useConvexRound}) style,
  _SkinBatchBuffers batch,
  _Bounds2D bounds,
) {
  final ({
    List<(double, double)> spine,
    List<int> spineIdxs,
    List<int> spineVals,
    double scale,
  })? extracted = _extractSkinnedSpine(c, bounds);
  if (extracted == null) return;
  final double baseHw = style.hw * extracted.scale;
  if (style.useConvexRound) {
    _appendSkinnedConvexRoundRibbon(extracted, c.closed, baseHw, batch);
  } else {
    _appendSkinnedOutlineRibbon(extracted, c.closed, baseHw, style.cap, batch);
  }
}

({
  List<(double, double)> spine,
  List<int> spineIdxs,
  List<int> spineVals,
  double scale,
})? _extractSkinnedSpine(_SkinnedContour c, _Bounds2D bounds) {
  final int nRaw = c.packedIdxs.length;
  if (nRaw < 2) return null;
  double baseLen = 0.0;
  double restLen = 0.0;
  final List<(double, double)> spine = <(double, double)>[];
  final List<int> spineIdxs = <int>[];
  final List<int> spineVals = <int>[];
  for (int i = 0; i < nRaw; i++) {
    final double bx = c.baseCoords[i * 2];
    final double by = c.baseCoords[i * 2 + 1];
    final double rx = c.restCoords[i * 2];
    final double ry = c.restCoords[i * 2 + 1];
    bounds.include(rx, ry);
    if (i > 0) {
      baseLen += _dist2d(
        bx,
        by,
        c.baseCoords[(i - 1) * 2],
        c.baseCoords[(i - 1) * 2 + 1],
      );
      restLen += _dist2d(
        rx,
        ry,
        c.restCoords[(i - 1) * 2],
        c.restCoords[(i - 1) * 2 + 1],
      );
    }
    if (spine.isEmpty ||
        (bx - spine.last.$1) * (bx - spine.last.$1) +
                (by - spine.last.$2) * (by - spine.last.$2) >
            1e-8) {
      spine.add((bx, by));
      spineIdxs.add(c.packedIdxs[i]);
      spineVals.add(c.packedVals[i]);
    }
  }
  if (c.closed && spine.length > 2) {
    final double dx = spine.last.$1 - spine.first.$1;
    final double dy = spine.last.$2 - spine.first.$2;
    if (dx * dx + dy * dy <= 1e-8) {
      spine.removeLast();
      spineIdxs.removeLast();
      spineVals.removeLast();
    }
  }
  if (spine.length < 2) return null;
  final double scale =
      restLen > 1e-4 ? (baseLen / restLen).clamp(1e-3, 1e3) : 1.0;
  return (
    spine: spine,
    spineIdxs: spineIdxs,
    spineVals: spineVals,
    scale: scale,
  );
}

double _dist2d(double x0, double y0, double x1, double y1) =>
    math.sqrt((x0 - x1) * (x0 - x1) + (y0 - y1) * (y0 - y1));

void _appendSkinnedConvexRoundRibbon(
  ({
    List<(double, double)> spine,
    List<int> spineIdxs,
    List<int> spineVals,
    double scale,
  }) sp,
  bool closed,
  double baseHw,
  _SkinBatchBuffers batch,
) {
  final int n = sp.spine.length;
  final int segCount = closed ? n : n - 1;
  for (int i = 0; i < segCount; i++) {
    final int j = (i + 1) % n;
    final (double x0, double y0) = sp.spine[i];
    final (double x1, double y1) = sp.spine[j];
    final double dx = x1 - x0;
    final double dy = y1 - y0;
    final double len = math.sqrt(dx * dx + dy * dy);
    if (len <= 1e-5) continue;
    final double nx = (-dy / len) * baseHw;
    final double ny = (dx / len) * baseHw;
    batch.baseCoords.addAll(<double>[
      x0 - nx,
      y0 - ny,
      x1 - nx,
      y1 - ny,
      x1 + nx,
      y1 + ny,
      x0 + nx,
      y0 + ny,
    ]);
    batch.packedIdxs.addAll(<int>[
      sp.spineIdxs[i],
      sp.spineIdxs[j],
      sp.spineIdxs[j],
      sp.spineIdxs[i],
    ]);
    batch.packedVals.addAll(<int>[
      sp.spineVals[i],
      sp.spineVals[j],
      sp.spineVals[j],
      sp.spineVals[i],
    ]);
    batch.polyCounts.add(4);
  }
  const int diskSegs = 10;
  for (int i = 0; i < n; i++) {
    final (double cx, double cy) = sp.spine[i];
    final int bi = sp.spineIdxs[i];
    final int bv = sp.spineVals[i];
    for (int k = 0; k < diskSegs; k++) {
      final double a = (2.0 * math.pi * k) / diskSegs;
      batch.baseCoords
        ..add(cx + math.cos(a) * baseHw)
        ..add(cy + math.sin(a) * baseHw);
      batch.packedIdxs.add(bi);
      batch.packedVals.add(bv);
    }
    batch.polyCounts.add(diskSegs);
  }
}

void _appendSkinnedOutlineRibbon(
  ({
    List<(double, double)> spine,
    List<int> spineIdxs,
    List<int> spineVals,
    double scale,
  }) sp,
  bool closed,
  double baseHw,
  CodecStrokeCap cap,
  _SkinBatchBuffers batch,
) {
  final List<(double, double)> outline = _buildClosedStrokeOutline(
    sp.spine,
    baseHw,
    closed: closed,
    cap: cap,
  );
  if (outline.length < 3) return;
  for (final (double ox, double oy) in outline) {
    int bestIdx = 0;
    double bestD2 = double.infinity;
    for (int si = 0; si < sp.spine.length; si++) {
      final double dx = ox - sp.spine[si].$1;
      final double dy = oy - sp.spine[si].$2;
      final double d2 = dx * dx + dy * dy;
      if (d2 < bestD2) {
        bestD2 = d2;
        bestIdx = si;
      }
    }
    batch.baseCoords
      ..add(ox)
      ..add(oy);
    batch.packedIdxs.add(sp.spineIdxs[bestIdx]);
    batch.packedVals.add(sp.spineVals[bestIdx]);
  }
  batch.polyCounts.add(outline.length);
}

void _appendStaticCompanionStroke(
  List<_Contour> staticContours,
  ({double hw, CodecStrokeCap cap, bool useConvexRound}) style,
  _SkinBatchBuffers batch,
  _Bounds2D bounds,
) {
  for (final _Contour c in staticContours) {
    final List<List<(double, double)>> polys = style.useConvexRound
        ? _buildConvexRoundStrokePolygons(c.points, style.hw, closed: c.closed)
        : <List<(double, double)>>[
            _buildClosedStrokeOutline(
              c.points,
              style.hw,
              closed: c.closed,
              cap: style.cap,
            ),
          ];
    for (final List<(double, double)> poly in polys) {
      if (poly.length < 3) continue;
      bounds.includePoints(poly);
      batch.addStaticPoly(poly);
    }
  }
}
