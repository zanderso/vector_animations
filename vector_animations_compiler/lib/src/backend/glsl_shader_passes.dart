// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'glsl_shader_backend.dart';

typedef _HoistedMaskPlan = ({
  List<(int chainIdx, IrMask mask)> activeMasks,
  int? chainIdx,
  int? pathId,
  bool inverted,
});

// ---------------------------------------------------------------------------
// Per-pass draw collection & dead-node / dead-path pruning
// ---------------------------------------------------------------------------

bool _isTrackAlwaysZero(int trackIdx, _EmitState st) {
  final IrTrack tr = st.tracks[trackIdx];
  if (tr.keyframes.isEmpty) return true;
  return switch (tr.valueType) {
    KeyframeValueType.boolVal =>
      tr.keyframes.every((IrKeyframe k) => !k.boolValue),
    KeyframeValueType.intVal =>
      tr.keyframes.every((IrKeyframe k) => k.intValue == 0),
    KeyframeValueType.scalar =>
      tr.keyframes.every((IrKeyframe k) => k.scalarValue <= 0.002),
    _ => false,
  };
}

bool _isNodeVisuallyActive(
    int compIdx, int nodeIdx, IrNode node, _EmitState st) {
  if (node.isMatteSource) return false;
  final int? visTrack = st.lookup(
    TrackTargetKind.node,
    compIdx,
    nodeIdx,
    AnimatedProperty.visible,
  );
  if ((!node.visible && visTrack == null) ||
      (visTrack != null && _isTrackAlwaysZero(visTrack, st))) {
    return false;
  }
  final int? opTrack = st.lookup(
    TrackTargetKind.node,
    compIdx,
    nodeIdx,
    AnimatedProperty.opacity,
  );
  if ((opTrack == null && node.opacity <= 0.002) ||
      (opTrack != null && _isTrackAlwaysZero(opTrack, st))) {
    return false;
  }
  return true;
}

void _collectDrawPasses(
  ({int compIdx, IrComposition comp, List<List<int>> children}) tree,
  int nodeIdx,
  List<_AncestorStep> ancestors,
  ({List<_DrawPass> out, _EmitState st}) sink,
) {
  final IrNode node = tree.comp.nodes[nodeIdx];
  if (!_isNodeVisuallyActive(tree.compIdx, nodeIdx, node, sink.st)) return;

  final List<_AncestorStep> nextChain = <_AncestorStep>[
    ...ancestors,
    _AncestorStep(nodeIdx: nodeIdx, requiredSoloChild: null),
  ];

  if (node.kind == NodeKind.shape &&
      node.geometryIds.isNotEmpty &&
      node.paintIds.isNotEmpty) {
    _collectShapeDrawPasses(node, nextChain, sink.out, sink.st);
  }

  final List<int> kids = tree.children[nodeIdx];
  if (node.kind == NodeKind.solo && kids.isNotEmpty) {
    for (int ki = 0; ki < kids.length; ki++) {
      final List<_AncestorStep> soloChain = <_AncestorStep>[
        ...ancestors,
        _AncestorStep(nodeIdx: nodeIdx, requiredSoloChild: ki),
      ];
      _collectDrawPasses(tree, kids[ki], soloChain, sink);
    }
  } else {
    for (final int c in kids) {
      _collectDrawPasses(tree, c, nextChain, sink);
    }
  }
}

void _collectShapeDrawPasses(
  IrNode node,
  List<_AncestorStep> chain,
  List<_DrawPass> out,
  _EmitState st,
) {
  for (final int pid in node.paintIds) {
    if (pid >= st.doc.paints.length) continue;
    final IrPaint paint = st.doc.paints[pid];
    final int? pOpTr =
        st.lookup(TrackTargetKind.paint, 0, pid, AnimatedProperty.opacity);
    if ((pOpTr == null && paint.opacity <= 0.002) ||
        (pOpTr != null && _isTrackAlwaysZero(pOpTr, st))) {
      continue;
    }
    if (paint.style == CodecPaintStyle.fill &&
        _isCompoundEvenOddGeoms(node.geometryIds, st)) {
      out.add(
        _DrawPass(
          chain: chain,
          paintId: pid,
          geomIds: node.geometryIds,
          isCompoundEvenOdd: true,
        ),
      );
      continue;
    }
    _appendSingleGeomPasses(
        node.geometryIds,
        (chain: chain, pid: pid, isFill: paint.style == CodecPaintStyle.fill),
        out,
        st);
  }
}

void _appendSingleGeomPasses(
  List<int> geomIds,
  ({List<_AncestorStep> chain, int pid, bool isFill}) ctx,
  List<_DrawPass> out,
  _EmitState st,
) {
  for (final int gid in geomIds) {
    if (gid >= st.doc.geometries.length) continue;
    final IrGeometry g = st.doc.geometries[gid];
    if (ctx.isFill &&
        g.kind == GeometryKind.staticPath &&
        !_hasAnyClosedFillSubpath(g, st)) {
      continue;
    }
    out.add(
      _DrawPass(
        chain: ctx.chain,
        paintId: ctx.pid,
        geomIds: <int>[gid],
        isCompoundEvenOdd: false,
      ),
    );
  }
}

bool _hasAnyClosedFillSubpath(IrGeometry g, _EmitState st) {
  for (final List<(double, double)> poly in _flattenPath(
    g.verbs,
    g.coordinates,
    st.effectiveTolerance,
    st.options.maxSubdivisionsPerCurve,
  )) {
    if (poly.length >= 3) return true;
  }
  return false;
}

// ---------------------------------------------------------------------------
// Tiled per-pass case emitter (hoists all path loops & single masks!)
// ---------------------------------------------------------------------------

void _emitDrawPassCase(
  ({int compIdx, IrComposition comp}) target,
  _DrawPass pass,
  StringBuffer buf,
  _EmitState st,
) {
  const String ind = '        ';
  _emitPassGuards(target, pass.chain, buf, st);

  final IrNode leaf = target.comp.nodes[pass.chain.last.nodeIdx];
  final IrPaint paint = st.doc.paints[pass.paintId];
  final ({
    int? trimFxId,
    int? repeaterFxId,
    bool hasRepeater,
    double roundRadius,
  }) effects = _findLeafEffects(leaf, st);

  if (!_emitPassOpacity(target, pass, effects.hasRepeater, buf, st)) return;

  final _HoistedMaskPlan maskPlan =
      _planHoistedMask(target.comp, pass.chain, st);
  final bool hasMatteInChain = pass.chain.any((_AncestorStep c) {
    final IrNode n = target.comp.nodes[c.nodeIdx];
    return (n.matteMode == MatteMode.alpha ||
            n.matteMode == MatteMode.alphaInverted) &&
        n.matteSourceNodeId >= 0;
  });

  final int? hoistedMatTrackIdx = (maskPlan.activeMasks.isEmpty &&
          !hasMatteInChain &&
          !effects.hasRepeater &&
          paint.shaderId == null)
      ? _findHoistedAffineTrack(target, pass.chain, st)
      : null;

  final int uid = st.nextUid();
  if (hoistedMatTrackIdx != null) {
    final int slot = _packMatTrackSlot(hoistedMatTrackIdx, st);
    st.usedHoistedMatTr = true;
    st.needsEvalMat = true;
    buf.writeln('${ind}matTr = $slot;');
  } else {
    _emitPassTransformChain(
        target, pass.chain, (uid: uid, maskPlan: maskPlan), buf, st);
  }

  if (effects.hasRepeater) {
    _emitTiledRepeaterFallback(
      leaf,
      pass,
      (
        uid: uid,
        maskPlan: maskPlan,
        trimFxId: effects.trimFxId,
        repeaterFxId: effects.repeaterFxId!,
        roundRadius: effects.roundRadius,
      ),
      buf,
      st,
    );
    return;
  }

  _emitTiledPassSetup(
    target.comp,
    pass,
    (trimFxId: effects.trimFxId, roundRadius: effects.roundRadius),
    buf,
    st,
  );
}

void _emitPassGuards(
  ({int compIdx, IrComposition comp}) target,
  List<_AncestorStep> chain,
  StringBuffer buf,
  _EmitState st,
) {
  const String ind = '        ';
  for (final _AncestorStep step in chain) {
    final IrNode n = target.comp.nodes[step.nodeIdx];
    final ({bool hasIn, bool hasOut}) range = _nodeFrameRangeFlags(n, st);
    if (range.hasIn && range.hasOut) {
      buf.writeln(
        '${ind}if (uFrame < ${_f(n.inFrame)} || uFrame >= ${_f(n.outFrame)}) break;',
      );
    } else if (range.hasIn) {
      buf.writeln('${ind}if (uFrame < ${_f(n.inFrame)}) break;');
    } else if (range.hasOut) {
      buf.writeln('${ind}if (uFrame >= ${_f(n.outFrame)}) break;');
    }
    final int? visTr = st.lookup(
      TrackTargetKind.node,
      target.compIdx,
      step.nodeIdx,
      AnimatedProperty.visible,
    );
    if (visTr != null) {
      buf.writeln('${ind}if (${_trackExpr(visTr, st)} <= 0.5) break;');
    }
    if (step.requiredSoloChild != null) {
      final int? soloTr = st.lookup(
        TrackTargetKind.node,
        target.compIdx,
        step.nodeIdx,
        AnimatedProperty.soloActiveChild,
      );
      final String sExpr = soloTr != null
          ? 'int(floor(${_trackExpr(soloTr, st)} + 0.5))'
          : '${n.soloActiveChild}';
      buf.writeln('${ind}if ($sExpr != ${step.requiredSoloChild}) break;');
    }
  }
}

bool _emitPassOpacity(
  ({int compIdx, IrComposition comp}) target,
  _DrawPass pass,
  bool hasRepeater,
  StringBuffer buf,
  _EmitState st,
) {
  const String ind = '        ';
  double staticOpMul = 1.0;
  final List<int> dynOpTracks = <int>[];

  void foldOpacityTrack(int? tr, double staticVal) {
    if (tr == null) {
      staticOpMul *= staticVal.clamp(0.0, 1.0);
    } else if (st.tracks[tr].keyframes.length == 1) {
      staticOpMul *= st.tracks[tr].keyframes.first.scalarValue.clamp(0.0, 1.0);
    } else {
      dynOpTracks.add(tr);
    }
  }

  for (final _AncestorStep step in pass.chain) {
    foldOpacityTrack(
      st.lookup(
        TrackTargetKind.node,
        target.compIdx,
        step.nodeIdx,
        AnimatedProperty.opacity,
      ),
      target.comp.nodes[step.nodeIdx].opacity,
    );
  }
  foldOpacityTrack(
    st.lookup(TrackTargetKind.paint, 0, pass.paintId, AnimatedProperty.opacity),
    st.doc.paints[pass.paintId].opacity,
  );
  if (staticOpMul <= 0.002) return false;

  if (!hasRepeater &&
      dynOpTracks.length == 1 &&
      _needsTableLookup(st.tracks[dynOpTracks.first])) {
    final int slot = _packScalarTrackSlot(dynOpTracks.first, st);
    st.usedHoistedOpTr = true;
    st.needsEvalScalar = true;
    _emitStaticOpacityIfNonUnit(staticOpMul, buf);
    buf.writeln('${ind}opTr = $slot;');
  } else if (dynOpTracks.isEmpty) {
    _emitStaticOpacityIfNonUnit(staticOpMul, buf);
  } else {
    _emitDynamicOpacityExpr(staticOpMul, dynOpTracks, buf, st);
  }
  return true;
}

void _emitStaticOpacityIfNonUnit(double staticOpMul, StringBuffer buf) {
  if ((staticOpMul - 1.0).abs() > 1e-4) {
    buf.writeln('        evalOp = ${_f(staticOpMul)};');
  }
}

void _emitDynamicOpacityExpr(
  double staticOpMul,
  List<int> dynOpTracks,
  StringBuffer buf,
  _EmitState st,
) {
  final List<String> parts = <String>[
    if ((staticOpMul - 1.0).abs() > 1e-4) _f(staticOpMul),
    for (final int tr in dynOpTracks) 'clamp(${_trackExpr(tr, st)}, 0.0, 1.0)',
  ];
  buf
    ..writeln('        evalOp = ${parts.join(' * ')};')
    ..writeln('        if (evalOp <= 0.002) break;');
}

_HoistedMaskPlan _planHoistedMask(
  IrComposition comp,
  List<_AncestorStep> chain,
  _EmitState st,
) {
  final List<(int, IrMask)> activeMasks = <(int, IrMask)>[];
  for (int ci = 0; ci < chain.length; ci++) {
    for (final IrMask m in comp.nodes[chain[ci].nodeIdx].masks) {
      if (m.mode != MaskMode.none && m.geometryId < st.doc.geometries.length) {
        activeMasks.add((ci, m));
      }
    }
  }
  if (activeMasks.length != 1) {
    return (
      activeMasks: activeMasks,
      chainIdx: null,
      pathId: null,
      inverted: false
    );
  }
  final (int mCi, IrMask m) = activeMasks.first;
  final IrGeometry mg = st.doc.geometries[m.geometryId];
  if (m.opacity < 0.9999 ||
      (mg.kind != GeometryKind.staticPath &&
          mg.kind != GeometryKind.polystar)) {
    return (
      activeMasks: activeMasks,
      chainIdx: null,
      pathId: null,
      inverted: false
    );
  }
  final IrGeometry pathG =
      mg.kind == GeometryKind.polystar ? bakeParametricToPath(mg) : mg;
  final int pid = _packFillPath(m.geometryId, pathG, st);
  if (pid < 0) {
    return (
      activeMasks: activeMasks,
      chainIdx: null,
      pathId: null,
      inverted: false
    );
  }
  return (
    activeMasks: activeMasks,
    chainIdx: mCi,
    pathId: pid,
    inverted: m.mode == MaskMode.subtract ? !m.inverted : m.inverted,
  );
}

int? _findHoistedAffineTrack(
  ({int compIdx, IrComposition comp}) target,
  List<_AncestorStep> chain,
  _EmitState st,
) {
  int dynCount = 0;
  int? candTr;
  bool allOthersIdentity = true;
  for (final _AncestorStep step in chain) {
    final int nIdx = step.nodeIdx;
    final IrNode n = target.comp.nodes[nIdx];
    final Affine2D? stAff = _tryStaticNodeAffine(target.compIdx, nIdx, n, st);
    if (stAff != null) {
      if (!stAff.isIdentity) allOthersIdentity = false;
      continue;
    }
    dynCount++;
    final int? mTr = st.lookup(
      TrackTargetKind.node,
      target.compIdx,
      nIdx,
      AnimatedProperty.affineMatrix,
    );
    if (mTr != null &&
        n.motionPathGeometryId == null &&
        st.tracks[mTr].keyframes.length > 1) {
      candTr = mTr;
    }
  }
  return (dynCount == 1 && candTr != null && allOthersIdentity) ? candTr : null;
}

void _emitPassTransformChain(
  ({int compIdx, IrComposition comp}) target,
  List<_AncestorStep> chain,
  ({int uid, _HoistedMaskPlan maskPlan}) plan,
  StringBuffer buf,
  _EmitState st,
) {
  final String mVar = 'm_${plan.uid}';
  bool matDeclared = false;
  Affine2D pendingStatic = Affine2D.identity;

  for (int ci = 0; ci < chain.length; ci++) {
    final int nIdx = chain[ci].nodeIdx;
    final IrNode n = target.comp.nodes[nIdx];
    final Affine2D? staticLocal =
        _tryStaticNodeAffine(target.compIdx, nIdx, n, st);
    if (staticLocal != null) {
      pendingStatic = pendingStatic.multiply(staticLocal);
    } else {
      (matDeclared, pendingStatic) =
          _flushStaticAffine(mVar, matDeclared, pendingStatic, buf);
      matDeclared = _emitDynMatMultiply(
        mVar,
        matDeclared,
        _nodeMatrixExpr(target.compIdx, nIdx, n, st),
        buf,
      );
    }

    (matDeclared, pendingStatic) = _emitStepMasks(
      (n: n, ci: ci, mVar: mVar, maskPlan: plan.maskPlan),
      (matDeclared: matDeclared, pendingStatic: pendingStatic),
      buf,
      st,
    );
    _emitAlphaMatteIfPresent(target, chain, ci, buf, st);
    if (ci == chain.length - 1) {
      (matDeclared, pendingStatic) = _emitLocalPoint(
        (pTarget: 'evalP', aaTarget: 'evalAA', stepUid: plan.uid, mVar: mVar),
        (matDeclared: matDeclared, pendingStatic: pendingStatic),
        buf,
      );
    }
  }
}

(bool matDeclared, Affine2D pendingStatic) _flushStaticAffine(
  String mVar,
  bool matDeclared,
  Affine2D pendingStatic,
  StringBuffer buf,
) {
  const String ind = '        ';
  if (pendingStatic.isIdentity) return (matDeclared, pendingStatic);
  final String mLit =
      'mat3(${_f(pendingStatic.a)}, ${_f(pendingStatic.b)}, 0.0, '
      '${_f(pendingStatic.c)}, ${_f(pendingStatic.d)}, 0.0, '
      '${_f(pendingStatic.tx)}, ${_f(pendingStatic.ty)}, 1.0)';
  if (!matDeclared) {
    buf.writeln('${ind}mat3 $mVar = $mLit;');
  } else {
    buf.writeln('$ind$mVar = $mVar * $mLit;');
  }
  return (true, Affine2D.identity);
}

bool _emitDynMatMultiply(
  String mVar,
  bool matDeclared,
  String dynMat,
  StringBuffer buf,
) {
  const String ind = '        ';
  if (dynMat == 'mat3(1.0)') return matDeclared;
  if (!matDeclared) {
    buf.writeln('${ind}mat3 $mVar = $dynMat;');
    return true;
  }
  buf.writeln('$ind$mVar = $mVar * ($dynMat);');
  return true;
}

(bool matDeclared, Affine2D pendingStatic) _emitLocalPoint(
  ({String pTarget, String aaTarget, int stepUid, String mVar}) dst,
  ({bool matDeclared, Affine2D pendingStatic}) state,
  StringBuffer buf,
) {
  const String ind = '        ';
  if (!state.matDeclared) {
    if (state.pendingStatic.isIdentity) {
      buf
        ..writeln('$ind${dst.pTarget} = pRoot;')
        ..writeln('$ind${dst.aaTarget} = aaRoot;');
      return (false, state.pendingStatic);
    }
    final Affine2D? inv = _invertAffine(state.pendingStatic);
    if (inv != null) {
      _emitStaticInvLocalPoint(dst.pTarget, dst.aaTarget, inv, buf);
      return (false, state.pendingStatic);
    }
  }
  final (bool dec, Affine2D pend) = _flushStaticAffine(
    dst.mVar,
    state.matDeclared,
    state.pendingStatic,
    buf,
  );
  final int sid = dst.stepUid;
  buf
    ..writeln('${ind}mat3 inv_$sid = invAffine(${dst.mVar});')
    ..writeln('$ind${dst.pTarget} = (inv_$sid * vec3(pRoot, 1.0)).xy;')
    ..writeln(
      '$ind${dst.aaTarget} = aaRoot * sqrt(0.5 * (dot(inv_$sid[0].xy, inv_$sid[0].xy) + dot(inv_$sid[1].xy, inv_$sid[1].xy)));',
    );
  return (dec, pend);
}

void _emitStaticInvLocalPoint(
  String pTarget,
  String aaTarget,
  Affine2D inv,
  StringBuffer buf,
) {
  const String ind = '        ';
  final double aaScale = _affineAaScale(inv);
  if (inv.b.abs() < 1e-6 && inv.c.abs() < 1e-6) {
    buf.writeln(
      '$ind$pTarget = pRoot * vec2(${_f(inv.a)}, ${_f(inv.d)}) + vec2(${_f(inv.tx)}, ${_f(inv.ty)});',
    );
  } else {
    buf.writeln(
      '$ind$pTarget = vec2(${_f(inv.a)} * pRoot.x + ${_f(inv.c)} * pRoot.y + ${_f(inv.tx)}, '
      '${_f(inv.b)} * pRoot.x + ${_f(inv.d)} * pRoot.y + ${_f(inv.ty)});',
    );
  }
  buf.writeln('$ind$aaTarget = aaRoot * ${_f(aaScale)};');
}

(bool matDeclared, Affine2D pendingStatic) _emitStepMasks(
  ({IrNode n, int ci, String mVar, _HoistedMaskPlan maskPlan}) step,
  ({bool matDeclared, Affine2D pendingStatic}) state,
  StringBuffer buf,
  _EmitState st,
) {
  const String ind = '        ';
  if (step.maskPlan.chainIdx == step.ci && step.maskPlan.pathId != null) {
    st.usedHoistedMask = true;
    st.usesPathTable = true;
    st.needsEvalFillSegs = true;
    final (bool dec, Affine2D pend) = _emitLocalPoint(
      (
        pTarget: 'maskP',
        aaTarget: 'maskAA',
        stepUid: st.nextUid(),
        mVar: step.mVar
      ),
      state,
      buf,
    );
    buf.writeln('${ind}maskPathId = ${step.maskPlan.pathId};');
    if (step.maskPlan.inverted) buf.writeln('${ind}maskInv = true;');
    return (dec, pend);
  }
  if (step.n.masks.isEmpty) return (state.matDeclared, state.pendingStatic);
  final int stepUid = st.nextUid();
  buf
    ..writeln('${ind}vec2 mp_$stepUid;')
    ..writeln('${ind}float maa_$stepUid;');
  final (bool dec, Affine2D pend) = _emitLocalPoint(
    (
      pTarget: 'mp_$stepUid',
      aaTarget: 'maa_$stepUid',
      stepUid: stepUid,
      mVar: step.mVar
    ),
    state,
    buf,
  );
  final String mskVar = 'msk_$stepUid';
  _emitMasks(
    step.n.masks,
    (maskVar: mskVar, pVar: 'mp_$stepUid', aaVar: 'maa_$stepUid', indent: ind),
    buf,
    st,
  );
  buf
    ..writeln('${ind}evalOp *= $mskVar;')
    ..writeln('${ind}if (evalOp <= 0.002) break;');
  return (dec, pend);
}

void _emitAlphaMatteIfPresent(
  ({int compIdx, IrComposition comp}) target,
  List<_AncestorStep> chain,
  int ci,
  StringBuffer buf,
  _EmitState st,
) {
  final IrNode n = target.comp.nodes[chain[ci].nodeIdx];
  if ((n.matteMode != MatteMode.alpha &&
          n.matteMode != MatteMode.alphaInverted) ||
      n.matteSourceNodeId < 0) {
    return;
  }
  final int srcIdx = target.comp.nodes.indexWhere(
    (IrNode cand) => cand.id == n.matteSourceNodeId,
  );
  if (srcIdx < 0) return;

  final List<List<int>> matteShapeChains =
      _collectMatteShapeChains(target.comp, chain, ci, srcIdx);
  if (matteShapeChains.isEmpty) return;

  const String ind = '        ';
  final int matteUid = st.nextUid();
  final String matteCovVar = 'matteCov_$matteUid';
  buf.writeln('${ind}float $matteCovVar = 0.0;');
  for (final List<int> mChain in matteShapeChains) {
    _emitSingleMatteShapeChain(target, mChain, matteCovVar, buf, st);
  }
  if (n.matteMode == MatteMode.alphaInverted) {
    buf.writeln('$ind$matteCovVar = 1.0 - $matteCovVar;');
  }
  buf
    ..writeln('${ind}evalOp *= $matteCovVar;')
    ..writeln('${ind}if (evalOp <= 0.002) break;');
}

List<List<int>> _collectMatteShapeChains(
  IrComposition comp,
  List<_AncestorStep> chain,
  int ci,
  int srcIdx,
) {
  final List<int> srcAncestors = <int>[];
  if (comp.nodes[srcIdx].parentId < 0) {
    for (int ai = 0; ai < ci; ai++) {
      srcAncestors.add(chain[ai].nodeIdx);
    }
  } else {
    int curParentId = comp.nodes[srcIdx].parentId;
    while (curParentId >= 0) {
      final int pIdx =
          comp.nodes.indexWhere((IrNode cand) => cand.id == curParentId);
      if (pIdx < 0) break;
      srcAncestors.insert(0, pIdx);
      curParentId = comp.nodes[pIdx].parentId;
    }
  }
  final List<List<int>> out = <List<int>>[];
  _walkMatteShapes(comp, srcIdx, srcAncestors, out);
  return out;
}

void _walkMatteShapes(
  IrComposition comp,
  int idx,
  List<int> prefix,
  List<List<int>> out,
) {
  final IrNode mn = comp.nodes[idx];
  final List<int> nextPrefix = <int>[...prefix, idx];
  if (mn.kind == NodeKind.shape && mn.geometryIds.isNotEmpty) {
    out.add(nextPrefix);
  }
  for (int k = 0; k < comp.nodes.length; k++) {
    if (comp.nodes[k].parentId == mn.id) {
      _walkMatteShapes(comp, k, nextPrefix, out);
    }
  }
}

void _emitSingleMatteShapeChain(
  ({int compIdx, IrComposition comp}) target,
  List<int> mChain,
  String matteCovVar,
  StringBuffer buf,
  _EmitState st,
) {
  const String ind = '        ';
  final List<int> packedPids = <int>[];
  for (final int mgid in target.comp.nodes[mChain.last].geometryIds) {
    if (mgid < 0 || mgid >= st.doc.geometries.length) continue;
    final int pid =
        _packFillPath(mgid, _asPathGeometry(st.doc.geometries[mgid]), st);
    if (pid >= 0) packedPids.add(pid);
  }
  if (packedPids.isEmpty) return;
  st.usesPathTable = true;
  st.needsEvalFillSegs = true;
  final int subUid = st.nextUid();
  final String mpVar = 'mtp_$subUid';
  final String maaVar = 'mtaa_$subUid';
  if (!_emitMatteChainTransform(target, mChain, subUid, buf, st)) return;
  for (final int pid in packedPids) {
    buf.writeln(
      '$ind$matteCovVar = max($matteCovVar, covFill(evalFillSegs($mpVar, PATH_META[$pid].x, PATH_META[$pid].y, PATH_META[$pid].z != 0), $maaVar));',
    );
  }
}

bool _emitMatteChainTransform(
  ({int compIdx, IrComposition comp}) target,
  List<int> mChain,
  int subUid,
  StringBuffer buf,
  _EmitState st,
) {
  const String ind = '        ';
  Affine2D mStatic = Affine2D.identity;
  bool mDyn = false;
  for (final int mNodeIdx in mChain) {
    final Affine2D? sa = _tryStaticNodeAffine(
      target.compIdx,
      mNodeIdx,
      target.comp.nodes[mNodeIdx],
      st,
    );
    if (sa == null) {
      mDyn = true;
      break;
    }
    mStatic = mStatic.multiply(sa);
  }
  final String mpVar = 'mtp_$subUid';
  final String maaVar = 'mtaa_$subUid';
  if (!mDyn) {
    final Affine2D? inv = _invertAffine(mStatic);
    if (inv == null) return false;
    final double aaScale = _affineAaScale(inv);
    buf
      ..writeln(
        '${ind}vec2 $mpVar = vec2(${_f(inv.a)} * pRoot.x + ${_f(inv.c)} * pRoot.y + ${_f(inv.tx)}, '
        '${_f(inv.b)} * pRoot.x + ${_f(inv.d)} * pRoot.y + ${_f(inv.ty)});',
      )
      ..writeln('${ind}float $maaVar = aaRoot * ${_f(aaScale)};');
    return true;
  }
  final String mmVar = 'mm_$subUid';
  buf.writeln('${ind}mat3 $mmVar = mat3(1.0);');
  for (final int mNodeIdx in mChain) {
    final String dm = _nodeMatrixExpr(
      target.compIdx,
      mNodeIdx,
      target.comp.nodes[mNodeIdx],
      st,
    );
    if (dm != 'mat3(1.0)') buf.writeln('$ind$mmVar = $mmVar * ($dm);');
  }
  buf
    ..writeln('${ind}mat3 minv_$subUid = invAffine($mmVar);')
    ..writeln('${ind}vec2 $mpVar = (minv_$subUid * vec3(pRoot, 1.0)).xy;')
    ..writeln(
      '${ind}float $maaVar = aaRoot * sqrt(0.5 * (dot(minv_$subUid[0].xy, minv_$subUid[0].xy) + dot(minv_$subUid[1].xy, minv_$subUid[1].xy)));',
    );
  return true;
}

void _emitTiledRepeaterFallback(
  IrNode leaf,
  _DrawPass pass,
  ({
    int uid,
    _HoistedMaskPlan maskPlan,
    int? trimFxId,
    int repeaterFxId,
    double roundRadius,
  }) cfg,
  StringBuffer buf,
  _EmitState st,
) {
  const String ind = '        ';
  if (cfg.maskPlan.pathId != null) {
    buf
      ..writeln('${ind}if (maskPathId >= 0) {')
      ..writeln('$ind  vec4 mb = PATH_BBOX[maskPathId];')
      ..writeln('$ind  ivec4 mm = PATH_META[maskPathId];')
      ..writeln('$ind  float mp = 1.5 * maskAA;')
      ..writeln('$ind  float mc = 0.0;')
      ..writeln(
        '$ind  if (maskP.x >= mb.x - mp && maskP.x <= mb.z + mp && maskP.y >= mb.y - mp && maskP.y <= mb.w + mp) '
        'mc = covFill(evalFillSegs(maskP, mm.x, mm.y, mm.z != 0), maskAA);',
      )
      ..writeln('$ind  evalOp *= maskInv ? (1.0 - mc) : mc;')
      ..writeln('$ind  maskPathId = -1;')
      ..writeln('$ind  if (evalOp <= 0.002) break;')
      ..writeln('$ind}');
  }
  final ({String start, String end, String off}) trim =
      _trimEffectExprs(cfg.trimFxId, st);
  final ({String effP, String effOp, String bodyIndent}) rep =
      _emitRepeaterLoopHeader(
    rp: st.doc.effects[cfg.repeaterFxId].params,
    uid: cfg.uid,
    pVar: 'evalP',
    opExpr: 'evalOp',
    indent: ind,
    buf: buf,
  );
  final IrPaint paint = st.doc.paints[pass.paintId];
  final String colorExpr = _paintColorExpr(pass.paintId, paint, rep.effP, st);
  final CodecBlendMode repBlend = paint.blendMode != CodecBlendMode.srcOver
      ? paint.blendMode
      : leaf.blendMode;
  if (_blendModeCode(repBlend) >= 4) st.usedAdvancedBlends = true;
  final String blendFn = _blendFuncName(repBlend);

  st.shapeCount++;
  String? covExpr;
  if (pass.isCompoundEvenOdd) {
    final String fn = _ensureCompoundFillFn(
      pass.geomIds,
      PathFillRule.evenOdd,
      st,
      roundRadius: cfg.roundRadius,
    );
    covExpr = 'covFill($fn(${rep.effP}, evalAA), evalAA)';
  } else if (paint.style == CodecPaintStyle.fill) {
    final String? sdExpr = _emitGeometryFillSdf(
      pass.geomIds.first,
      rep.effP,
      'evalAA',
      st,
      roundRadius: cfg.roundRadius,
    );
    covExpr = sdExpr != null ? 'covFill($sdExpr, evalAA)' : null;
  } else {
    final _DashPlan dash = _resolvePaintDash(pass.paintId, paint, st);
    final String swExpr = _paintScalarExpr(
      pass.paintId,
      AnimatedProperty.strokeWidth,
      paint.strokeWidth,
      st,
    );
    final String? distExpr = _emitGeometryStrokeDist(
      (
        gid: pass.geomIds.first,
        pVar: rep.effP,
        aaVar: 'evalAA',
        halfWidthExpr: '(0.5 * ($swExpr))',
        trimFxId: cfg.trimFxId,
        trim: trim,
        dash: dash,
        roundRadius: cfg.roundRadius,
      ),
      st,
    );
    covExpr = distExpr != null
        ? 'covStroke($distExpr, 0.5 * ($swExpr), evalAA)'
        : null;
  }
  if (covExpr != null) {
    buf.writeln(
      '${rep.bodyIndent}acc = $blendFn(acc, $colorExpr, $covExpr * ${rep.effOp});',
    );
  }
  buf.writeln('$ind}');
}

void _emitTiledPassSetup(
  IrComposition comp,
  _DrawPass pass,
  ({int? trimFxId, double roundRadius}) fx,
  StringBuffer buf,
  _EmitState st,
) {
  const String ind = '        ';
  final IrPaint paint = st.doc.paints[pass.paintId];
  st.shapeCount++;
  buf.writeln(
    '${ind}evalCol = ${_paintColorExpr(pass.paintId, paint, 'evalP', st)};',
  );

  CodecBlendMode chainBlend = CodecBlendMode.srcOver;
  for (final _AncestorStep step in pass.chain) {
    final CodecBlendMode b = comp.nodes[step.nodeIdx].blendMode;
    if (b != CodecBlendMode.srcOver) chainBlend = b;
  }
  final CodecBlendMode blend =
      paint.blendMode != CodecBlendMode.srcOver ? paint.blendMode : chainBlend;
  final int blendCode = _blendModeCode(blend);
  if (blendCode != 0) {
    st.usedNonOverBlend = true;
    st.usedBlendModes.add(blendCode);
    if (blendCode >= 4) st.usedAdvancedBlends = true;
    buf.writeln('${ind}evalBlend = $blendCode;');
  }

  if (pass.isCompoundEvenOdd) {
    _emitTiledFillSegsAssign(
      _packCompoundFillPath(
        pass.geomIds,
        PathFillRule.evenOdd,
        st,
        roundRadius: fx.roundRadius,
      ),
      buf,
      st,
    );
    return;
  }

  final int gid = pass.geomIds.first;
  if (paint.style == CodecPaintStyle.fill) {
    _emitTiledGeomCase(
      gid,
      st.doc.geometries[gid],
      null,
      buf,
      st,
      roundRadius: fx.roundRadius,
    );
  } else {
    _emitTiledStrokeCase(
      pass.paintId,
      paint,
      (gid: gid, trimFxId: fx.trimFxId, roundRadius: fx.roundRadius),
      buf,
      st,
    );
  }
}

void _emitTiledFillSegsAssign(int pid, StringBuffer buf, _EmitState st) {
  if (pid < 0) return;
  st.usedKinds.add(_EvalKind.fillSegs);
  st.usesPathTable = true;
  st.needsEvalFillSegs = true;
  buf.writeln('        kind = ${_EvalKind.fillSegs}; pathId = $pid;');
}

void _emitTiledStrokePathAssign(
  int pid,
  int evalKind,
  ({IrPaint paint, String hwExpr}) cfg,
  StringBuffer buf,
  _EmitState st,
) {
  const String ind = '        ';
  if (pid < 0) return;
  st.usedKinds.add(evalKind);
  st.usesPathTable = true;
  st.usesEvalA = true;
  final int capCode = _strokeCapCode(cfg.paint.strokeCap);
  if (evalKind == _EvalKind.morphStroke) {
    st.needsEvalMorphStroke = true;
  } else {
    st.needsEvalStrokeSegs = true;
    if (capCode != 1) st.needsEvalStrokeSegsCap = true;
  }
  buf.writeln('${ind}evalA.x = ${cfg.hwExpr};');
  if (capCode != 0) {
    buf.writeln('${ind}evalA.y = ${_f(capCode.toDouble())};');
  }
  buf.writeln('${ind}kind = $evalKind; pathId = $pid;');
}

void _emitTiledGeomCase(
  int gid,
  IrGeometry g,
  ({IrPaint paint, String hwExpr})? strokeCfg,
  StringBuffer buf,
  _EmitState st, {
  double roundRadius = 0.0,
}) {
  switch (g.kind) {
    case GeometryKind.rect || GeometryKind.ellipse:
      _emitTiledParametricGeomCase(
        gid,
        g,
        strokeCfg,
        buf,
        st,
        roundRadius: roundRadius,
      );
    case GeometryKind.polystar || GeometryKind.staticPath:
      final (double cx, double cy, double rx, double ry)? ellipse =
          roundRadius <= 0.05 ? _tryDetectStaticEllipse(g) : null;
      final bool useAnalyticEllipse = ellipse != null &&
          (strokeCfg == null ||
              (ellipse.$3 - ellipse.$4).abs() <=
                  0.01 * math.max(ellipse.$3, ellipse.$4));
      if (useAnalyticEllipse) {
        final int k =
            strokeCfg != null ? _EvalKind.ellipseStroke : _EvalKind.ellipseFill;
        st.usedKinds.add(k);
        st.usesEvalA = true;
        buf.writeln(
          '        evalA = vec4(${_f(ellipse.$1)},${_f(ellipse.$2)},${_f(ellipse.$3)},${_f(ellipse.$4)});',
        );
        if (strokeCfg != null) {
          st.usesEvalC = true;
          buf.writeln('        evalC = ${strokeCfg.hwExpr};');
        }
        buf.writeln('        kind = $k;');
      } else if (strokeCfg != null) {
        _emitTiledStrokePathAssign(
          _packStrokePath(gid, g, st, roundRadius: roundRadius),
          _EvalKind.strokeSegs,
          strokeCfg,
          buf,
          st,
        );
      } else {
        _emitTiledFillSegsAssign(
          _packFillPath(gid, g, st, roundRadius: roundRadius),
          buf,
          st,
        );
      }
    case GeometryKind.uvMesh:
      break;
    case GeometryKind.morphPath:
      _emitTiledMorphGeomCase(
        gid,
        g,
        strokeCfg,
        buf,
        st,
        roundRadius: roundRadius,
      );
  }
}

void _emitTiledParametricGeomCase(
  int gid,
  IrGeometry g,
  ({IrPaint paint, String hwExpr})? strokeCfg,
  StringBuffer buf,
  _EmitState st, {
  double roundRadius = 0.0,
}) {
  const String ind = '        ';
  final bool isRect = g.kind == GeometryKind.rect;
  final int k = switch ((isRect, strokeCfg != null)) {
    (true, true) => _EvalKind.rrectStroke,
    (true, false) => _EvalKind.rrectFill,
    (false, true) => _EvalKind.ellipseStroke,
    (false, false) => _EvalKind.ellipseFill,
  };
  st.usedKinds.add(k);
  st.usesEvalA = true;
  if (isRect) {
    final (String ctr, String hs, String rad) =
        _rectParamExprs(gid, g, st, extraRound: roundRadius);
    st.usesEvalB = true;
    buf
      ..writeln('${ind}evalA = vec4($ctr, $hs);')
      ..writeln('${ind}evalB = $rad;');
  } else {
    final (String ctr, String rx, String ry) = _ellipseParamExprs(gid, g, st);
    buf.writeln('${ind}evalA = vec4($ctr, $rx, $ry);');
  }
  if (strokeCfg != null) {
    st.usesEvalC = true;
    buf.writeln('${ind}evalC = ${strokeCfg.hwExpr};');
  }
  buf.writeln('${ind}kind = $k;');
}

void _emitTiledMorphGeomCase(
  int gid,
  IrGeometry g,
  ({IrPaint paint, String hwExpr})? strokeCfg,
  StringBuffer buf,
  _EmitState st, {
  double roundRadius = 0.0,
}) {
  final int? morphTr = st.lookup(
    TrackTargetKind.geometry,
    0,
    gid,
    AnimatedProperty.pathVertices,
  );
  if (morphTr == null) {
    if (strokeCfg != null) {
      _emitTiledStrokePathAssign(
        _packStrokePath(gid, g, st, roundRadius: roundRadius),
        _EvalKind.strokeSegs,
        strokeCfg,
        buf,
        st,
      );
    } else {
      _emitTiledFillSegsAssign(
        _packFillPath(gid, g, st, roundRadius: roundRadius),
        buf,
        st,
      );
    }
    return;
  }
  final int pid = _packMorphPath(gid, g, st.tracks[morphTr], st);
  if (pid < 0) return;
  if (strokeCfg != null) {
    _emitTiledStrokePathAssign(pid, _EvalKind.morphStroke, strokeCfg, buf, st);
    return;
  }
  st.usedKinds.add(_EvalKind.morphFill);
  st.usesPathTable = true;
  st.needsEvalMorph = true;
  buf.writeln('        kind = ${_EvalKind.morphFill}; pathId = $pid;');
}

void _emitTiledStrokeCase(
  int paintId,
  IrPaint paint,
  ({int gid, int? trimFxId, double roundRadius}) target,
  StringBuffer buf,
  _EmitState st,
) {
  final int? swTr = st.lookup(
    TrackTargetKind.paint,
    0,
    paintId,
    AnimatedProperty.strokeWidth,
  );
  if (swTr == null && paint.strokeWidth <= 1e-4) return;
  final String hwExpr = swTr == null
      ? _f(0.5 * paint.strokeWidth)
      : '0.5 * (${_paintScalarExpr(paintId, AnimatedProperty.strokeWidth, paint.strokeWidth, st)})';
  final IrGeometry g = st.doc.geometries[target.gid];

  final _DashPlan dash = _resolvePaintDash(paintId, paint, st);
  if (dash.mode != _DashMode.none) {
    _emitTiledDashStroke(
      target.gid,
      g,
      (
        paint: paint,
        hwExpr: hwExpr,
        dash: dash,
        roundRadius: target.roundRadius,
      ),
      buf,
      st,
    );
    return;
  }
  if (target.trimFxId != null) {
    _emitTiledTrimStroke(
      target.gid,
      g,
      (
        trimFxId: target.trimFxId!,
        hwExpr: hwExpr,
        roundRadius: target.roundRadius,
      ),
      buf,
      st,
    );
    return;
  }
  _emitTiledGeomCase(
    target.gid,
    g,
    (paint: paint, hwExpr: hwExpr),
    buf,
    st,
    roundRadius: target.roundRadius,
  );
}

void _emitTiledDashStroke(
  int gid,
  IrGeometry g,
  ({
    IrPaint paint,
    String hwExpr,
    _DashPlan dash,
    double roundRadius,
  }) cfg,
  StringBuffer buf,
  _EmitState st,
) {
  const String ind = '        ';
  final int pid = _packDashPath(gid, g, st, roundRadius: cfg.roundRadius);
  if (pid < 0) return;
  st.usesPathTable = true;
  st.usesEvalA = true;
  st.usesEvalC = true;
  final bool isButtDash = cfg.paint.strokeCap == CodecStrokeCap.butt;
  final _DashPlan d = cfg.dash;
  switch (d.mode) {
    case _DashMode.none:
      return;
    case _DashMode.singlePair:
      st.usedKinds.add(_EvalKind.dashSegs);
      st.needsEvalDashSegs = true;
      if (isButtDash) st.needsEvalDashSegsButt = true;
      buf
        ..writeln(
          '${ind}evalA = vec4(${cfg.hwExpr}, ${d.lenExpr}, ${d.periodExpr}, ${d.offExpr});',
        )
        ..writeln('${ind}evalC = ${isButtDash ? '0.0' : '1.0'};')
        ..writeln('${ind}kind = ${_EvalKind.dashSegs}; pathId = $pid;');
    case _DashMode.staticMulti:
      st.usedKinds.add(_EvalKind.dashMultiSegs);
      st.usesEvalB = true;
      st.needsEvalDashMultiSegs = true;
      if (isButtDash) st.needsEvalDashMultiSegsButt = true;
      buf
        ..writeln(
          '${ind}evalA = vec4(${cfg.hwExpr}, ${_f(d.spanStart.toDouble())}, ${_f(d.spanCount.toDouble())}, ${d.periodExpr});',
        )
        ..writeln('${ind}evalB = ${d.offExpr};')
        ..writeln('${ind}evalC = ${isButtDash ? '0.0' : '1.0'};')
        ..writeln('${ind}kind = ${_EvalKind.dashMultiSegs}; pathId = $pid;');
    case _DashMode.animMulti:
      st.usedKinds.add(_EvalKind.dashAnimSegs);
      st.usesDashAnim = true;
      st.needsEvalDashAnimSegs = true;
      if (isButtDash) st.needsEvalDashAnimSegsButt = true;
      buf
        ..writeln('${ind}evalS01 = ${d.s01Expr};')
        ..writeln('${ind}evalS23 = ${d.s23Expr};')
        ..writeln(
          '${ind}evalA = vec4(${cfg.hwExpr}, ${_f(d.spanCount.toDouble())}, ${d.periodExpr}, ${d.offExpr});',
        )
        ..writeln('${ind}evalC = ${isButtDash ? '0.0' : '1.0'};')
        ..writeln('${ind}kind = ${_EvalKind.dashAnimSegs}; pathId = $pid;');
  }
}

void _emitTiledTrimStroke(
  int gid,
  IrGeometry g,
  ({int trimFxId, String hwExpr, double roundRadius}) cfg,
  StringBuffer buf,
  _EmitState st,
) {
  const String ind = '        ';
  final ({String start, String end, String off}) trim =
      _trimEffectExprs(cfg.trimFxId, st);
  if (g.kind == GeometryKind.ellipse) {
    final (String ctr, String rx, String ry) = _ellipseParamExprs(gid, g, st);
    if (rx == ry) {
      st.usedKinds.add(_EvalKind.trimCircle);
      st.usesEvalA = true;
      st.usesEvalT = true;
      buf
        ..writeln('${ind}evalA = vec4($ctr, $rx, ${cfg.hwExpr});')
        ..writeln(
          '${ind}evalT = vec3(${trim.start}, ${trim.end}, ${trim.off});',
        )
        ..writeln('${ind}kind = ${_EvalKind.trimCircle};');
      return;
    }
  }
  final int pid = _packTrimPath(gid, g, st, roundRadius: cfg.roundRadius);
  if (pid < 0) return;
  st.usedKinds.add(_EvalKind.trimSegs);
  st.usesPathTable = true;
  st.usesEvalA = true;
  st.needsEvalTrimSegs = true;
  buf
    ..writeln(
      '${ind}evalA = vec4(${cfg.hwExpr}, ${trim.start}, ${trim.end}, ${trim.off});',
    )
    ..writeln('${ind}kind = ${_EvalKind.trimSegs}; pathId = $pid;');
}
