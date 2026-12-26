// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'flutter_gpu_backend.dart';

// -----------------------------------------------------------------------------
// STATIC BATCHING, WORLD-AABB COALESCING (`H-GPU-2`) & DEAD NODE PRUNING (`H-GPU-1`)
// -----------------------------------------------------------------------------

typedef _Aabb4 = (double minX, double minY, double maxX, double maxY);

extension _GpuEmitterStaticBatch on _GpuEmitter {
  void _ensureStaticBatchOpen(int blendMode) {
    if (_openStaticBatchCmdOffset != null &&
        _openStaticBlendMode == blendMode &&
        _openStaticClipMask == _activeClipMask) {
      return;
    }
    _closeStaticBatch();
    _openStaticBatchCmdOffset = commands.length;
    _openStaticBlendMode = blendMode;
    _openStaticClipMask = _activeClipMask;
    _staticBatchCount++;
    _emitCmd(
      VgpuCmdOp.drawStaticBatch,
      staticIndices.length,
      0, // updated as triangles are appended
      blendMode,
      _activeClipMask,
    );
  }

  void _closeStaticBatch() {
    if (_openStaticBatchCmdOffset == null) return;
    final int startIdx = commands[_openStaticBatchCmdOffset! + 1];
    final int count = staticIndices.length - startIdx;
    if (count == 0) {
      commands.removeRange(
        _openStaticBatchCmdOffset!,
        _openStaticBatchCmdOffset! + kVgpuCommandStride,
      );
      _staticBatchCount--;
    } else {
      commands[_openStaticBatchCmdOffset! + 2] = count;
    }
    _openStaticBatchCmdOffset = null;
    _openStaticBlendMode = -1;
    _openStaticClipMask = -1;
  }

  void _appendConvexToStaticBatch(
    List<(double, double)> pts,
    Affine2D world,
    double r,
    double g,
    double b,
    double a,
    int blendMode,
  ) {
    if (pts.length < 3) return;
    _ensureStaticBatchOpen(blendMode);
    final int baseV = staticVerts.length ~/ 6;
    final (double cx, double cy) = _polygonCentroid(pts);
    final (double wcx, double wcy) = world.apply(cx, cy);
    staticVerts.addAll(<double>[wcx, wcy, r, g, b, a]);
    for (final (double x, double y) in pts) {
      final (double wx, double wy) = world.apply(x, y);
      staticVerts.addAll(<double>[wx, wy, r, g, b, a]);
    }
    final int n = pts.length;
    for (int i = 0; i < n; i++) {
      staticIndices
        ..add(baseV)
        ..add(baseV + 1 + i)
        ..add(baseV + 1 + ((i + 1) % n));
    }
  }

  void _appendTriangulatedToStaticBatch(
    List<(double, double)> pts,
    List<int> tris,
    Affine2D world,
    double r,
    double g,
    double b,
    double a,
    int blendMode,
  ) {
    if (pts.length < 3 || tris.length < 3) return;
    _ensureStaticBatchOpen(blendMode);
    final int baseV = staticVerts.length ~/ 6;
    for (final (double x, double y) in pts) {
      final (double wx, double wy) = world.apply(x, y);
      staticVerts.addAll(<double>[wx, wy, r, g, b, a]);
    }
    for (final int idx in tris) {
      staticIndices.add(baseV + idx);
    }
  }

  void _appendStrokeToStaticBatch(
    List<_Contour> contours,
    double width,
    CodecStrokeCap cap,
    CodecStrokeJoin join,
    double miterLimit,
    Affine2D world,
    double r,
    double g,
    double b,
    double a,
    int blendMode,
  ) {
    final List<double> tmpVerts = <double>[];
    final List<int> tmpIndices = <int>[];
    _tessellateStrokeInto(
      contours: contours,
      halfWidth: width * 0.5,
      cap: cap,
      join: join,
      miterLimit: miterLimit,
      trimSequential: false,
      outVerts: tmpVerts,
      outIndices: tmpIndices,
    );
    if (tmpIndices.isEmpty) return;

    _ensureStaticBatchOpen(blendMode);
    final int baseV = staticVerts.length ~/ 6;
    final int vCount = tmpVerts.length ~/ 8;
    for (int i = 0; i < vCount; i++) {
      final double lx = tmpVerts[i * 8 + 0] + tmpVerts[i * 8 + 2];
      final double ly = tmpVerts[i * 8 + 1] + tmpVerts[i * 8 + 3];
      final (double wx, double wy) = world.apply(lx, ly);
      staticVerts.addAll(<double>[wx, wy, r, g, b, a]);
    }
    for (final int idx in tmpIndices) {
      staticIndices.add(baseV + idx);
    }
  }

  /// Conservative world-AABB static-batch coalescing (`H-GPU-2`).
  ///
  /// Merges `drawStaticBatch` commands separated by non-overlapping draw
  /// commands (guaranteed 0.0000 RMS delta since overlapping painter's order is
  /// strictly preserved with a 4 px AA safety margin).
  void _coalesceStaticBatches() {
    final int cmdCount = commands.length ~/ kVgpuCommandStride;
    if (cmdCount < 3 || _staticBatchCount < 2) return;

    final List<List<int>> cmdRows = <List<int>>[
      for (int ci = 0; ci < cmdCount; ci++)
        commands.sublist(
          ci * kVgpuCommandStride,
          (ci + 1) * kVgpuCommandStride,
        ),
    ];
    final List<_Aabb4?> aabbs = List<_Aabb4?>.filled(cmdCount, null);
    final List<bool> isBarrier = List<bool>.filled(cmdCount, true);
    final Map<int, List<(int start, int count)>> batchSlices =
        <int, List<(int, int)>>{};

    for (int ci = 0; ci < cmdCount; ci++) {
      final List<int> r = cmdRows[ci];
      if (r[0] == VgpuCmdOp.drawStaticBatch) {
        batchSlices[ci] = <(int, int)>[(r[1], r[2])];
      }
      final _Aabb4? wb = _computeCommandWorldAabb(r);
      if (wb != null) {
        aabbs[ci] = wb;
        isBarrier[ci] = false;
      }
    }

    final List<bool> removed = List<bool>.filled(cmdCount, false);
    bool anyMerged = false;
    for (int j = 1; j < cmdCount; j++) {
      if (removed[j] ||
          cmdRows[j][0] != VgpuCmdOp.drawStaticBatch ||
          isBarrier[j] ||
          aabbs[j] == null) {
        continue;
      }
      if (_tryCoalesceStaticBatchAt(
        j,
        cmdRows,
        (aabbs: aabbs, isBarrier: isBarrier, removed: removed),
        batchSlices,
      )) {
        anyMerged = true;
      }
    }
    if (!anyMerged) return;
    _rebuildCompactedStaticBatches(cmdRows, removed, batchSlices);
  }

  _Aabb4? _computeCommandWorldAabb(List<int> r) {
    final int op = r[0];
    if (op == VgpuCmdOp.drawStaticBatch) {
      return r[4] == 0
          ? _indexedVertsAabb(staticIndices, staticVerts, 6, r[1], r[2])
          : null;
    }
    final (
      int instIdx,
      List<int> idx,
      List<double> verts,
      int stride,
      int off,
      int cnt
    )? spec = switch (op) {
      VgpuCmdOp.drawFillDirect when r[4] == 1 && r[6] == 0 && r[7] == 0 => (
          r[3],
          fillIndices,
          fillVerts,
          2,
          r[1],
          r[2],
        ),
      VgpuCmdOp.drawFillStencilCover when r[6] == 1 && r[9] == 0 => (
          r[5],
          fillIndices,
          fillVerts,
          2,
          r[3],
          r[4],
        ),
      VgpuCmdOp.drawStroke when r[4] == 1 && r[6] == 0 => (
          r[3],
          fillIndices,
          fillVerts,
          2,
          r[8],
          r[9],
        ),
      VgpuCmdOp.drawImage when r[4] == 1 && r[6] == 0 && r[2] > 0 => (
          r[3],
          imageIndices,
          imageVerts,
          4,
          r[1],
          r[2],
        ),
      _ => null,
    };
    if (spec == null) return null;
    return _resolveSingleInstanceAabb(
      spec.$1,
      _indexedVertsAabb(spec.$2, spec.$3, spec.$4, spec.$5, spec.$6),
    );
  }

  _Aabb4? _resolveSingleInstanceAabb(int firstInst, _Aabb4? localBox) {
    if (localBox == null) return null;
    final int gNode = _f2i(drawDefs[firstInst * 36 + 16]);
    final int gRep = _f2i(drawDefs[firstInst * 36 + 17]);
    if (gRep >= 0) return null;
    return _evalGpuNodeConservativeAabb(gNode, localBox);
  }

  _Aabb4? _evalGpuNodeConservativeAabb(int gpuNodeIdx, _Aabb4 local) {
    if (gpuNodeIdx < 0 || gpuNodeIdx >= nodeCount) return null;
    if (_nodeWorldTransformStatic[gpuNodeIdx]) {
      return _transformAabb(local, _nodeWorldAffine[gpuNodeIdx]);
    }
    final int nBase = gpuNodeIdx * 40;
    final int parentIdx = _f2i(nodeStatics[nBase + 20]);
    if (parentIdx >= 0 && !_nodeWorldTransformStatic[parentIdx]) return null;
    if (!_nodeSupportsConservativeTrsAabb(nBase)) return null;

    final Affine2D parentWorld =
        parentIdx >= 0 ? _nodeWorldAffine[parentIdx] : Affine2D.identity;
    final _Aabb4 localMotion = _computeTrsMotionBounds(nBase, local);
    return _transformAabb(localMotion, parentWorld);
  }

  bool _nodeSupportsConservativeTrsAabb(int nBase) {
    final int nFlags = _f2i(nodeStatics[nBase + 21]);
    final int trAnchor = _f2i(nodeStatics[nBase + 27]);
    final int trSkew = _f2i(nodeStatics[nBase + 32]);
    final int trAffine = _f2i(nodeStatics[nBase + 36]);
    final int trMotion = _f2i(nodeStatics[nBase + 37]);
    final int trTimeRemap = _f2i(nodeStatics[nBase + 39]);
    return (nFlags & 2) == 0 &&
        trAnchor < 0 &&
        trSkew < 0 &&
        nodeStatics[nBase + 7].abs() <= 1e-4 &&
        trAffine < 0 &&
        trMotion < 0 &&
        trTimeRemap < 0;
  }

  _Aabb4 _computeTrsMotionBounds(int nBase, _Aabb4 local) {
    final double basePx = nodeStatics[nBase + 0];
    final double basePy = nodeStatics[nBase + 1];
    final double baseAx = nodeStatics[nBase + 2];
    final double baseAy = nodeStatics[nBase + 3];
    final double baseSx = nodeStatics[nBase + 4];
    final double baseSy = nodeStatics[nBase + 5];
    final double baseRot = nodeStatics[nBase + 6];

    final (double pMinX0, double pMaxX0, double pMinY0, double pMaxY0) =
        _gpuTrackVec2Range(_f2i(nodeStatics[nBase + 24]), basePx, basePy);
    final int trPosX = _f2i(nodeStatics[nBase + 25]);
    final int trPosY = _f2i(nodeStatics[nBase + 26]);
    final (double pMinX, double pMaxX) =
        trPosX >= 0 ? _gpuTrackScalarRange(trPosX, basePx) : (pMinX0, pMaxX0);
    final (double pMinY, double pMaxY) =
        trPosY >= 0 ? _gpuTrackScalarRange(trPosY, basePy) : (pMinY0, pMaxY0);

    final (double sMinX0, double sMaxX0, double sMinY0, double sMaxY0) =
        _gpuTrackVec2Range(_f2i(nodeStatics[nBase + 28]), baseSx, baseSy);
    final int trScaleX = _f2i(nodeStatics[nBase + 29]);
    final int trScaleY = _f2i(nodeStatics[nBase + 30]);
    final (double sMinX, double sMaxX) = trScaleX >= 0
        ? _gpuTrackScalarRange(trScaleX, baseSx)
        : (sMinX0, sMaxX0);
    final (double sMinY, double sMaxY) = trScaleY >= 0
        ? _gpuTrackScalarRange(trScaleY, baseSy)
        : (sMinY0, sMaxY0);

    final double maxAbsSx = math.max(sMinX.abs(), sMaxX.abs());
    final double maxAbsSy = math.max(sMinY.abs(), sMaxY.abs());
    final double maxDx = math.max(
      (local.$1 - baseAx).abs() * maxAbsSx,
      (local.$3 - baseAx).abs() * maxAbsSx,
    );
    final double maxDy = math.max(
      (local.$2 - baseAy).abs() * maxAbsSy,
      (local.$4 - baseAy).abs() * maxAbsSy,
    );
    final int trRot = _f2i(nodeStatics[nBase + 31]);
    final double rad = (trRot >= 0 || baseRot.abs() > 1e-4)
        ? math.sqrt(maxDx * maxDx + maxDy * maxDy)
        : 0.0;
    final double rx = rad > 0.0 ? rad : maxDx;
    final double ry = rad > 0.0 ? rad : maxDy;
    return (pMinX - rx, pMinY - ry, pMaxX + rx, pMaxY + ry);
  }

  (double, double) _gpuTrackScalarRange(int gpuTr, double fallback) {
    if (gpuTr < 0) return (fallback, fallback);
    final int hOff = gpuTr * 4;
    final int kfBase = trackHeaders[hOff];
    final int kfCnt = trackHeaders[hOff + 1];
    final int stride = trackHeaders[hOff + 3];
    if (kfCnt == 0) return (fallback, fallback);
    double mn = double.infinity, mx = double.negativeInfinity;
    for (int k = 0; k < kfCnt; k++) {
      final double v = kfFloats[kfBase + k * stride + 6];
      if (v < mn) mn = v;
      if (v > mx) mx = v;
    }
    return (mn, mx);
  }

  (double, double, double, double) _gpuTrackVec2Range(
    int gpuTr,
    double fx,
    double fy,
  ) {
    if (gpuTr < 0) return (fx, fx, fy, fy);
    final int hOff = gpuTr * 4;
    final int kfBase = trackHeaders[hOff];
    final int kfCnt = trackHeaders[hOff + 1];
    final int vType = trackHeaders[hOff + 2];
    final int stride = trackHeaders[hOff + 3];
    if (kfCnt == 0) return (fx, fx, fy, fy);
    final _Bounds2D bounds = _Bounds2D();
    for (int k = 0; k < kfCnt; k++) {
      final int off = kfBase + k * stride + 6;
      final double x = kfFloats[off], y = kfFloats[off + 1];
      bounds.include(x, y);
      if (vType == 5) {
        // Spatial Bezier control points bound the curve by convex hull!
        bounds.include(x + kfFloats[off + 2], y + kfFloats[off + 3]);
      }
    }
    return (bounds.minX, bounds.maxX, bounds.minY, bounds.maxY);
  }

  bool _tryCoalesceStaticBatchAt(
    int j,
    List<List<int>> cmdRows,
    ({List<_Aabb4?> aabbs, List<bool> isBarrier, List<bool> removed}) st,
    Map<int, List<(int start, int count)>> batchSlices,
  ) {
    final int blendJ = cmdRows[j][3];
    final int clipJ = cmdRows[j][4];
    bool mergedAny = false;

    for (int i = j - 1; i >= 0; i--) {
      if (st.removed[i]) continue;
      if (st.isBarrier[i]) break;
      if (cmdRows[i][0] != VgpuCmdOp.drawStaticBatch ||
          cmdRows[i][3] != blendJ ||
          cmdRows[i][4] != clipJ ||
          st.aabbs[i] == null) {
        continue;
      }
      final _Aabb4 boxI = st.aabbs[i]!;
      final _Aabb4 boxJ = st.aabbs[j]!;
      final ({bool aDisjoint, bool bDisjoint}) rel =
          _checkInterveningDisjoint(i, j, boxI, boxJ, st.aabbs, st.removed);
      if (rel.bDisjoint) {
        batchSlices[i]!.addAll(batchSlices[j]!);
        st.aabbs[i] = _unionAabb(boxI, boxJ);
        st.removed[j] = true;
        _staticBatchCount--;
        return true;
      }
      if (rel.aDisjoint) {
        batchSlices[j]!.insertAll(0, batchSlices[i]!);
        st.aabbs[j] = _unionAabb(boxI, boxJ);
        st.removed[i] = true;
        _staticBatchCount--;
        mergedAny = true;
      }
    }
    return mergedAny;
  }

  void _rebuildCompactedStaticBatches(
    List<List<int>> cmdRows,
    List<bool> removed,
    Map<int, List<(int start, int count)>> batchSlices,
  ) {
    final List<int> newStaticIndices = <int>[];
    final List<int> newCommands = <int>[];
    for (int ci = 0; ci < cmdRows.length; ci++) {
      if (removed[ci]) continue;
      final List<int> r = cmdRows[ci];
      if (r[0] == VgpuCmdOp.drawStaticBatch) {
        final int newStart = newStaticIndices.length;
        for (final (int s, int c) in batchSlices[ci]!) {
          for (int k = s; k < s + c; k++) {
            newStaticIndices.add(staticIndices[k]);
          }
        }
        r[1] = newStart;
        r[2] = newStaticIndices.length - newStart;
      }
      newCommands.addAll(r);
    }
    staticIndices
      ..clear()
      ..addAll(newStaticIndices);
    commands
      ..clear()
      ..addAll(newCommands);
  }

  /// Prunes dead static nodes from `nodeStatics` SSBO after static batching
  /// (`H-GPU-1`). Any node not referenced by any `drawDef` (directly or as an
  /// ancestor) is dropped, shrinking `NodeStatics` SSBO size and `node_eval.comp`
  /// workgroups with zero visual change.
  void _pruneDeadNodes() {
    if (nodeCount == 0) return;
    final List<bool> alive = _markLiveGpuNodes();
    final Int32List remap = Int32List(nodeCount);
    int newCount = 0;
    for (int ni = 0; ni < nodeCount; ni++) {
      remap[ni] = alive[ni] ? newCount++ : -1;
    }
    if (newCount == nodeCount) return;

    _compactNodeStaticsBuffer(alive, remap);
    _remapLiveGpuNodeRefs(remap);
    nodeCount = newCount;
  }

  List<bool> _markLiveGpuNodes() {
    final List<bool> alive = List<bool>.filled(nodeCount, false);
    for (int ii = 1; ii < instanceCount; ii++) {
      _markNodeIfInBounds(alive, _f2i(drawDefs[ii * 36 + 16]));
    }
    for (int g = 0; g < skinGroups.length; g += 4) {
      _markNodeIfInBounds(alive, skinGroups[g].toSigned(32));
    }
    for (int t = 0; t < skinTendons.length; t += 8) {
      _markNodeIfInBounds(alive, _f2i(skinTendons[t + 3]));
    }
    // Pre-order guarantees `parentIdx < ni`, so one reverse pass marks ancestors.
    for (int ni = nodeCount - 1; ni >= 0; ni--) {
      if (alive[ni]) {
        _markNodeIfInBounds(alive, _f2i(nodeStatics[ni * 40 + 20]));
      }
    }
    return alive;
  }

  void _markNodeIfInBounds(List<bool> alive, int idx) {
    if (idx >= 0 && idx < nodeCount) alive[idx] = true;
  }

  void _compactNodeStaticsBuffer(List<bool> alive, Int32List remap) {
    final List<double> compacted = <double>[];
    for (int ni = 0; ni < nodeCount; ni++) {
      if (!alive[ni]) continue;
      final int base = ni * 40;
      for (int k = 0; k < 40; k++) {
        if (k == 20) {
          final int oldParent = _f2i(nodeStatics[base + 20]);
          final int newParent =
              (oldParent >= 0 && oldParent < nodeCount) ? remap[oldParent] : -1;
          compacted.add(_i2f(newParent));
        } else {
          compacted.add(nodeStatics[base + k]);
        }
      }
    }
    nodeStatics
      ..clear()
      ..addAll(compacted);
  }

  void _remapLiveGpuNodeRefs(Int32List remap) {
    for (int ii = 1; ii < instanceCount; ii++) {
      final int oldNode = _f2i(drawDefs[ii * 36 + 16]);
      if (oldNode >= 0 && oldNode < nodeCount) {
        drawDefs[ii * 36 + 16] = _i2f(remap[oldNode]);
      }
    }
    for (int g = 0; g < skinGroups.length; g += 4) {
      final int oldShape = skinGroups[g].toSigned(32);
      if (oldShape >= 0 && oldShape < nodeCount) {
        skinGroups[g] = remap[oldShape];
      }
    }
    for (int t = 0; t < skinTendons.length; t += 8) {
      final int oldBone = _f2i(skinTendons[t + 3]);
      if (oldBone >= 0 && oldBone < nodeCount) {
        skinTendons[t + 3] = _i2f(remap[oldBone]);
      }
    }
  }
}

// -----------------------------------------------------------------------------
// PURE STATIC BATCH AABB HELPERS
// -----------------------------------------------------------------------------

_Aabb4? _indexedVertsAabb(
  List<int> indices,
  List<double> verts,
  int stride,
  int idxOff,
  int idxCnt,
) {
  if (idxCnt <= 0) return null;
  final _Bounds2D bounds = _Bounds2D();
  for (int i = idxOff; i < idxOff + idxCnt; i++) {
    final int vi = indices[i] * stride;
    if (vi + 1 >= verts.length) continue;
    bounds.include(verts[vi], verts[vi + 1]);
  }
  return bounds.minX.isFinite
      ? (bounds.minX, bounds.minY, bounds.maxX, bounds.maxY)
      : null;
}

_Aabb4? _transformAabb(_Aabb4 local, Affine2D m) {
  if (!local.$1.isFinite || !local.$3.isFinite) return null;
  final _Bounds2D bounds = _Bounds2D()
    ..include(
      m.a * local.$1 + m.c * local.$2 + m.tx,
      m.b * local.$1 + m.d * local.$2 + m.ty,
    )
    ..include(
      m.a * local.$3 + m.c * local.$2 + m.tx,
      m.b * local.$3 + m.d * local.$2 + m.ty,
    )
    ..include(
      m.a * local.$3 + m.c * local.$4 + m.tx,
      m.b * local.$3 + m.d * local.$4 + m.ty,
    )
    ..include(
      m.a * local.$1 + m.c * local.$4 + m.tx,
      m.b * local.$1 + m.d * local.$4 + m.ty,
    );
  return (bounds.minX, bounds.minY, bounds.maxX, bounds.maxY);
}

bool _aabbsOverlapPadded(_Aabb4 a, _Aabb4 b) {
  const double pad = 4.0;
  return !(a.$3 + pad < b.$1 ||
      b.$3 + pad < a.$1 ||
      a.$4 + pad < b.$2 ||
      b.$4 + pad < a.$2);
}

_Aabb4 _unionAabb(_Aabb4 a, _Aabb4 b) => (
      math.min(a.$1, b.$1),
      math.min(a.$2, b.$2),
      math.max(a.$3, b.$3),
      math.max(a.$4, b.$4),
    );

({bool aDisjoint, bool bDisjoint}) _checkInterveningDisjoint(
  int i,
  int j,
  _Aabb4 boxI,
  _Aabb4 boxJ,
  List<_Aabb4?> aabbs,
  List<bool> removed,
) {
  bool bDisjoint = true;
  bool aDisjoint = true;
  for (int k = i + 1; k < j; k++) {
    if (removed[k]) continue;
    final _Aabb4? bk = aabbs[k];
    if (bk == null) return (aDisjoint: false, bDisjoint: false);
    if (bDisjoint && _aabbsOverlapPadded(boxJ, bk)) bDisjoint = false;
    if (aDisjoint && _aabbsOverlapPadded(boxI, bk)) aDisjoint = false;
    if (!bDisjoint && !aDisjoint) break;
  }
  return (aDisjoint: aDisjoint, bDisjoint: bDisjoint);
}
