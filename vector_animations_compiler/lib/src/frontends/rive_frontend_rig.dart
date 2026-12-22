// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'rive_frontend.dart';

typedef _RigClipSpaceNode = (
  int adjNodeId,
  int parentObjIdx,
  int lcaObjIdx,
  List<int> chain,
);

typedef _RigBakeEnv = ({
  List<_RivObject> abObjs,
  int sceneEnd,
  int compIdx,
  IrDocument doc,
  IrAnimation anim,
  bool isPrimaryAnim,
  Map<int, List<int>> nodeIdsByObjIdx,
  Map<int, int> geomIdByObjIdx,
  Map<int, _VertexAnimBinding> vertexAnimByPathObj,
  Map<int, Map<int, Map<int, List<IrKeyframe>>>> pendingVertexTracks,
  Map<int, int> skinByPathObj,
  Map<int, List<int>> tendonsBySkinObj,
  Map<int, int> weightByVertexObj,
  Map<int, List<int>> constraintsByOwnerObj,
  Map<(int, AnimatedProperty), List<IrKeyframe>> rawObjTracks,
  Map<(int, int), List<IrKeyframe>> rawConstraintTracks,
  Set<int> keyedTransformObjIds,
  Set<int> keyedRadiusVertexObjIds,
  Set<int> keyedActualVertexPaths,
  Map<int, List<int>> pathsByShapeObj,
  Map<int, List<int>> verticesByPathObj,
  Map<(int, AnimatedProperty), IrTrack> nodeTracks,
  Map<int, List<int>> ikChainByConstraintObj,
  List<int> sortedConstraintOwners,
  Set<int> affectedConstraintObjs,
  Set<int> liveFollowPathConstraintObjs,
  Set<int> liveFollowPathOwnerObjs,
  Set<int> liveConstraintOwnerObjs,
  bool enableNativeSkins,
});

typedef _RigWorldFrame = ({
  List<IrTransform> baseLocalTfs,
  List<Affine2D> localAffines,
  List<Affine2D> world,
  List<bool> computed,
  double frame,
  bool ignoreTracks,
});

typedef _DecomposedAffine = ({
  double x,
  double y,
  double scaleX,
  double scaleY,
  double rotation,
  double skew,
});

double _rigEvalKfsScalar(List<IrKeyframe>? kfs, double f, double fallback) {
  if (kfs == null || kfs.isEmpty) return fallback;
  if (f <= kfs.first.frame) return kfs.first.scalarValue;
  if (f >= kfs.last.frame) return kfs.last.scalarValue;
  for (int i = 0; i + 1 < kfs.length; i++) {
    final IrKeyframe a = kfs[i], b = kfs[i + 1];
    if (f > b.frame) continue;
    if (a.interpolation == InterpolationMode.hold) return a.scalarValue;
    final double span = b.frame - a.frame;
    double u = span > 1e-6 ? ((f - a.frame) / span).clamp(0.0, 1.0) : 0.0;
    if (a.interpolation == InterpolationMode.cubicBezier) {
      u = sampleCubicEasingCurve(
        u,
        a.easingX1,
        a.easingY1,
        a.easingX2,
        a.easingY2,
      );
    }
    return a.scalarValue + (b.scalarValue - a.scalarValue) * u;
  }
  return kfs.last.scalarValue;
}

double _rigEvalObjScalar(
  _RigBakeEnv env,
  int objIdx,
  AnimatedProperty prop,
  double f,
  double fallback,
) {
  final List<IrKeyframe>? raw = env.rawObjTracks[(objIdx, prop)];
  if (raw != null && raw.isNotEmpty) return _rigEvalKfsScalar(raw, f, fallback);
  final List<int>? nids = env.nodeIdsByObjIdx[objIdx];
  if (nids != null && nids.isNotEmpty) {
    return _rigEvalKfsScalar(
      env.nodeTracks[(nids.first, prop)]?.keyframes,
      f,
      fallback,
    );
  }
  return fallback;
}

double _rigEvalConstraintScalar(
  _RigBakeEnv env,
  int cIdx,
  int propKey,
  _RigWorldFrame wf,
  double fallback,
) {
  if (wf.ignoreTracks) return fallback;
  final List<IrKeyframe>? kfs = env.rawConstraintTracks[(cIdx, propKey)];
  return kfs != null && kfs.isNotEmpty
      ? _rigEvalKfsScalar(kfs, wf.frame, fallback)
      : fallback;
}

bool _rigEvalConstraintBool(
  _RigBakeEnv env,
  int cIdx,
  int propKey,
  _RigWorldFrame wf,
  bool fallback,
) {
  if (wf.ignoreTracks) return fallback;
  final List<IrKeyframe>? kfs = env.rawConstraintTracks[(cIdx, propKey)];
  if (kfs == null || kfs.isEmpty) return fallback;
  if (wf.frame <= kfs.first.frame) return kfs.first.boolValue;
  for (int i = 0; i + 1 < kfs.length; i++) {
    if (wf.frame < kfs[i + 1].frame) return kfs[i].boolValue;
  }
  return kfs.last.boolValue;
}

Set<int> _collectRigRelevantObjs(
  List<_RivObject> abObjs,
  int sceneEnd,
  Map<int, List<int>> constraintsByOwnerObj,
) {
  final Set<int> rigRelevantObjs = <int>{...constraintsByOwnerObj.keys};
  for (final List<int> cIdxs in constraintsByOwnerObj.values) {
    for (final int cIdx in cIdxs) {
      int tgt = abObjs[cIdx].u32(RivePropKey.constraintTargetId, -1);
      int guard = 0;
      while (tgt > 0 && tgt < sceneEnd && guard++ < 64) {
        if (!rigRelevantObjs.add(tgt)) break;
        tgt = abObjs[tgt].u32(RivePropKey.parentId, 0);
      }
    }
  }
  return rigRelevantObjs;
}

bool _hasDenseRigTracks(
  double fStart,
  double fEnd,
  ({
    Map<int, List<int>> constraintsByOwnerObj,
    Map<(int, AnimatedProperty), List<IrKeyframe>> rawObjTracks,
    Map<(int, int), List<IrKeyframe>> rawConstraintTracks,
    Set<int> rigRelevantObjs,
  }) tracks,
) {
  if ((fEnd - fStart) > 120.0 || tracks.rawConstraintTracks.isNotEmpty) {
    return true;
  }
  final bool hasConstraints = tracks.constraintsByOwnerObj.isNotEmpty;
  for (final entry in tracks.rawObjTracks.entries) {
    if (entry.value.length > 12) return true;
    if (hasConstraints &&
        tracks.rigRelevantObjs.contains(entry.key.$1) &&
        entry.value.length >= 2) {
      return true;
    }
  }
  return false;
}

void _collectConstraintSampleFrames(
  Map<(int, int), List<IrKeyframe>> rawConstraintTracks,
  double fStart,
  double fEnd,
  List<double> rawSamples,
) {
  for (final List<IrKeyframe> kfs in rawConstraintTracks.values) {
    for (final IrKeyframe kf in kfs) {
      if (kf.frame < fStart || kf.frame > fEnd) continue;
      rawSamples.add(kf.frame);
      if (kf.interpolation == InterpolationMode.hold &&
          kf.frame > fStart + 0.02) {
        rawSamples.add(kf.frame - 0.01);
      }
    }
  }
}

void _collectObjKeyframeTimestamps(
  Map<(int, AnimatedProperty), List<IrKeyframe>> rawObjTracks,
  Set<int> rigRelevantObjs,
  ({bool smallRig, double fStart, double fEnd}) cfg,
  List<double> rawSamples,
) {
  final Set<double> kfFrames = <double>{};
  for (final entry in rawObjTracks.entries) {
    if (!cfg.smallRig && !rigRelevantObjs.contains(entry.key.$1)) continue;
    for (final IrKeyframe kf in entry.value) {
      if (kf.frame >= cfg.fStart && kf.frame <= cfg.fEnd) {
        kfFrames.add(kf.frame);
      }
    }
  }
  if (kfFrames.length <= 64) rawSamples.addAll(kfFrames);
}

List<double> _buildRigSampleFrames(
  IrAnimation anim,
  List<_RivObject> abObjs,
  int sceneEnd,
  ({
    Map<int, List<int>> constraintsByOwnerObj,
    Map<(int, AnimatedProperty), List<IrKeyframe>> rawObjTracks,
    Map<(int, int), List<IrKeyframe>> rawConstraintTracks,
  }) tracks,
) {
  final double fStart = anim.inPoint;
  final double fEnd = anim.outPoint > fStart ? anim.outPoint : fStart;
  if (fEnd - fStart < 1e-4) return <double>[fStart];

  final Set<int> rigRelevantObjs =
      _collectRigRelevantObjs(abObjs, sceneEnd, tracks.constraintsByOwnerObj);
  final bool dense = _hasDenseRigTracks(fStart, fEnd, (
    constraintsByOwnerObj: tracks.constraintsByOwnerObj,
    rawObjTracks: tracks.rawObjTracks,
    rawConstraintTracks: tracks.rawConstraintTracks,
    rigRelevantObjs: rigRelevantObjs,
  ));
  final int steps = dense
      ? (fEnd - fStart).ceil().clamp(16, 96)
      : ((fEnd - fStart) / 3.0).ceil().clamp(8, 24);
  final List<double> rawSamples = <double>[
    for (int s = 0; s <= steps; s++) fStart + (fEnd - fStart) * (s / steps),
  ];
  _collectConstraintSampleFrames(
    tracks.rawConstraintTracks,
    fStart,
    fEnd,
    rawSamples,
  );
  _collectObjKeyframeTimestamps(
    tracks.rawObjTracks,
    rigRelevantObjs,
    (
      smallRig:
          tracks.rawObjTracks.length + tracks.rawConstraintTracks.length <= 32,
      fStart: fStart,
      fEnd: fEnd,
    ),
    rawSamples,
  );
  rawSamples.sort();
  final List<double> sampleFrames = <double>[];
  for (final double f in rawSamples) {
    if (sampleFrames.isEmpty || (f - sampleFrames.last).abs() > 1e-3) {
      sampleFrames.add(f);
    }
  }
  return sampleFrames;
}

List<int> _buildIkBoneChain(
  List<_RivObject> abObjs,
  int sceneEnd,
  int tipIdx,
  int parentBoneCount,
) {
  final List<int> rev = <int>[tipIdx];
  int cur = tipIdx;
  int rem = parentBoneCount;
  bool hitRoot = abObjs[cur].typeKey == RiveTypeKey.rootBone;
  while (!hitRoot && rem > 0) {
    final int p = abObjs[cur].u32(RivePropKey.parentId, 0);
    if (p <= 0 || p >= sceneEnd) break;
    final int ptk = abObjs[p].typeKey;
    if (ptk != RiveTypeKey.bone && ptk != RiveTypeKey.rootBone) break;
    rem--;
    cur = p;
    rev.add(cur);
    hitRoot = ptk == RiveTypeKey.rootBone;
  }
  return rev.reversed.toList(growable: false);
}

({Map<int, List<int>> ikChains, Set<int> affectedOwners}) _collectIkChains(
  List<_RivObject> abObjs,
  int sceneEnd,
  Map<int, List<int>> constraintsByOwnerObj,
) {
  final Set<int> affected = <int>{...constraintsByOwnerObj.keys};
  final Map<int, List<int>> chains = <int, List<int>>{};
  for (final entry in constraintsByOwnerObj.entries) {
    for (final int cIdx in entry.value) {
      final _RivObject co = abObjs[cIdx];
      if (co.typeKey != RiveTypeKey.ikConstraint) continue;
      final List<int> chain = _buildIkBoneChain(
        abObjs,
        sceneEnd,
        entry.key,
        co.u32(RivePropKey.ikParentBoneCount, 0),
      );
      chains[cIdx] = chain;
      affected.addAll(chain);
    }
  }
  return (ikChains: chains, affectedOwners: affected);
}

List<int> _sortConstraintOwnersTopologically(
  List<_RivObject> abObjs,
  int sceneEnd,
  Map<int, List<int>> constraintsByOwnerObj,
) {
  final List<int> sorted = <int>[];
  final Set<int> ownerSet = constraintsByOwnerObj.keys.toSet();
  final Set<int> visited = <int>{};
  final Set<int> visiting = <int>{};

  void visitChain(int start, int exclude) {
    int cur = start;
    int guard = 0;
    while (cur > 0 && cur < sceneEnd && guard++ < 64) {
      if (cur != exclude && ownerSet.contains(cur)) {
        _visitConstraintOwner(
          cur,
          abObjs,
          sceneEnd,
          (
            constraintsByOwnerObj: constraintsByOwnerObj,
            ownerSet: ownerSet,
            visited: visited,
            visiting: visiting,
            sorted: sorted,
          ),
        );
      }
      cur = abObjs[cur].u32(RivePropKey.parentId, 0);
    }
  }

  for (final int owner in constraintsByOwnerObj.keys) {
    visitChain(owner, -1);
  }
  return sorted;
}

typedef _RigTopoState = ({
  Map<int, List<int>> constraintsByOwnerObj,
  Set<int> ownerSet,
  Set<int> visited,
  Set<int> visiting,
  List<int> sorted,
});

void _visitConstraintOwner(
  int owner,
  List<_RivObject> abObjs,
  int sceneEnd,
  _RigTopoState state,
) {
  if (!state.ownerSet.contains(owner) || state.visited.contains(owner)) return;
  if (!state.visiting.add(owner)) return;
  _visitAncestorOwners(
    abObjs[owner].u32(RivePropKey.parentId, 0),
    -1,
    abObjs,
    sceneEnd,
    state,
  );
  for (final int cIdx in state.constraintsByOwnerObj[owner] ?? const <int>[]) {
    _visitAncestorOwners(
      abObjs[cIdx].u32(RivePropKey.constraintTargetId, -1),
      owner,
      abObjs,
      sceneEnd,
      state,
    );
  }
  state.visiting.remove(owner);
  state.visited.add(owner);
  state.sorted.add(owner);
}

void _visitAncestorOwners(
  int start,
  int exclude,
  List<_RivObject> abObjs,
  int sceneEnd,
  _RigTopoState state,
) {
  int cur = start;
  int guard = 0;
  while (cur > 0 && cur < sceneEnd && guard++ < 64) {
    if (cur != exclude && state.ownerSet.contains(cur)) {
      _visitConstraintOwner(cur, abObjs, sceneEnd, state);
    }
    cur = abObjs[cur].u32(RivePropKey.parentId, 0);
  }
}

Affine2D _resolveRigWorldMatrix(
  _RigBakeEnv env,
  _RigWorldFrame wf,
  int idx,
  Set<int> visiting,
) {
  if (idx <= 0 || idx >= env.sceneEnd) return Affine2D.identity;
  if (wf.computed[idx]) return wf.world[idx];
  if (!visiting.add(idx)) return Affine2D.identity;
  final int p = env.abObjs[idx].u32(RivePropKey.parentId, 0);
  final Affine2D pw = (p > 0 && p < env.sceneEnd)
      ? _resolveRigWorldMatrix(env, wf, p, visiting)
      : Affine2D.identity;
  final Affine2D res = pw.multiply(wf.localAffines[idx]);
  visiting.remove(idx);
  wf.computed[idx] = true;
  return wf.world[idx] = res;
}

void _recomputeRigWorldMatrices(_RigBakeEnv env, _RigWorldFrame wf) {
  wf.computed.fillRange(0, env.sceneEnd, false);
  final Set<int> visiting = <int>{};
  for (int i = 1; i < env.sceneEnd; i++) {
    _resolveRigWorldMatrix(env, wf, i, visiting);
  }
}

Affine2D _rigParentWorld(_RigBakeEnv env, _RigWorldFrame wf, int idx) {
  final int p = env.abObjs[idx].u32(RivePropKey.parentId, 0);
  return (p > 0 && p < env.sceneEnd) ? wf.world[p] : Affine2D.identity;
}

void _commitRigWorld(
  _RigBakeEnv env,
  _RigWorldFrame wf,
  int idx,
  Affine2D newWorld,
) {
  final Affine2D invPw =
      _rigParentWorld(env, wf, idx).invert() ?? Affine2D.identity;
  wf.localAffines[idx] = invPw.multiply(newWorld);
  _recomputeRigWorldMatrices(env, wf);
}

void _setIkChainRot(
  _RigBakeEnv env,
  _RigWorldFrame wf,
  int bIdx,
  _DecomposedAffine c,
  double rot,
) {
  wf.localAffines[bIdx] = _composeAffine(
    x: c.x,
    y: c.y,
    scaleX: c.scaleX,
    scaleY: c.scaleY,
    rotation: rot,
    skew: c.skew,
  );
  _recomputeRigWorldMatrices(env, wf);
}

void _solveIk2Link(
  _RigBakeEnv env,
  _RigWorldFrame wf,
  ({
    List<int> chain,
    List<_DecomposedAffine> chainComps,
    List<Affine2D> chainInvParent,
    List<double> solvedAngles,
    double targetWx,
    double targetWy,
    bool invert,
  }) ik,
  int li1,
  int li2,
) {
  final int b1 = ik.chain[li1];
  final int firstChildLi = li1 + 1;
  final int firstChild = ik.chain[firstChildLi];
  final int b2 = ik.chain[li2];
  final Affine2D iworld = ik.chainInvParent[li1];

  final (double pAx, double pAy) =
      iworld.apply(wf.world[b1].tx, wf.world[b1].ty);
  final (double pCx, double pCy) =
      iworld.apply(wf.world[firstChild].tx, wf.world[firstChild].ty);
  final double b2Len = _rigEvalObjScalar(
    env,
    b2,
    AnimatedProperty.boneLength,
    wf.frame,
    env.abObjs[b2].flt(RivePropKey.boneLength, 0.0),
  );
  final (double tipWx, double tipWy) = wf.world[b2].apply(b2Len, 0.0);
  final (double pBx, double pBy) = iworld.apply(tipWx, tipWy);
  final (double pBTx, double pBTy) = iworld.apply(ik.targetWx, ik.targetWy);

  final double a =
      math.sqrt((pBx - pCx) * (pBx - pCx) + (pBy - pCy) * (pBy - pCy));
  final double b =
      math.sqrt((pCx - pAx) * (pCx - pAx) + (pCy - pAy) * (pCy - pAy));
  final double cvx = pBTx - pAx, cvy = pBTy - pAy;
  final double c = math.sqrt(cvx * cvx + cvy * cvy);
  if (b <= 1e-6 || c <= 1e-6) return;

  final double angA =
      math.acos(((-a * a + b * b + c * c) / (2.0 * b * c)).clamp(-1.0, 1.0));
  final double angC = a > 1e-6
      ? math.acos(((a * a + b * b - c * c) / (2.0 * a * b)).clamp(-1.0, 1.0))
      : 0.0;
  final double cvAngle = math.atan2(cvy, cvx);

  double angleCorrection = 0.0;
  if (env.abObjs[b2].u32(RivePropKey.parentId, 0) != b1 &&
      li1 + 2 < ik.chain.length) {
    final Affine2D secondInv = ik.chainInvParent[li1 + 2];
    final double dx = tipWx - wf.world[firstChild].tx;
    final double dy = tipWy - wf.world[firstChild].ty;
    angleCorrection = -math.atan2(
      secondInv.b * dx + secondInv.d * dy,
      secondInv.a * dx + secondInv.c * dy,
    );
  }
  final double r1 = ik.invert ? cvAngle - angA : angA + cvAngle;
  final double r2 =
      (ik.invert ? -angC + math.pi : angC - math.pi) + angleCorrection;
  _setIkChainRot(env, wf, b1, ik.chainComps[li1], r1);
  _setIkChainRot(env, wf, firstChild, ik.chainComps[firstChildLi], r2);
  ik.solvedAngles[li1] = r1;
  ik.solvedAngles[firstChildLi] = r2;
}

void _solveIkConstraint(
  _RigBakeEnv env,
  _RigWorldFrame wf,
  ({int ownerIdx, int cIdx, int targetIdx, double strength}) args,
) {
  if (args.targetIdx <= 0 || args.targetIdx >= env.sceneEnd) return;
  final List<int> chain =
      env.ikChainByConstraintObj[args.cIdx] ?? <int>[args.ownerIdx];
  if (chain.isEmpty) return;
  final _RivObject co = env.abObjs[args.cIdx];
  final bool invert = _rigEvalConstraintBool(
    env,
    args.cIdx,
    RivePropKey.ikInvertDirection,
    wf,
    co.u32(RivePropKey.ikInvertDirection, 0) != 0,
  );
  final double targetWx = wf.world[args.targetIdx].tx;
  final double targetWy = wf.world[args.targetIdx].ty;
  final List<_DecomposedAffine> chainComps = <_DecomposedAffine>[];
  final List<Affine2D> chainInvParent = <Affine2D>[];
  final List<double> solvedAngles = List<double>.filled(chain.length, 0.0);
  for (int li = 0; li < chain.length; li++) {
    final int bIdx = chain[li];
    final Affine2D invPw =
        _rigParentWorld(env, wf, bIdx).invert() ?? Affine2D.identity;
    chainInvParent.add(invPw);
    final dec = _decomposeAffine(invPw.multiply(wf.world[bIdx]));
    chainComps.add(dec);
    solvedAngles[li] = dec.rotation;
  }

  final ik = (
    chain: chain,
    chainComps: chainComps,
    chainInvParent: chainInvParent,
    solvedAngles: solvedAngles,
    targetWx: targetWx,
    targetWy: targetWy,
    invert: invert,
  );
  if (chain.length == 1) {
    final int b0 = chain.first;
    final Affine2D iw = chainInvParent[0];
    final double dx = targetWx - wf.world[b0].tx;
    final double dy = targetWy - wf.world[b0].ty;
    final double r = math.atan2(iw.b * dx + iw.d * dy, iw.a * dx + iw.c * dy);
    _setIkChainRot(env, wf, b0, chainComps[0], r);
    solvedAngles[0] = r;
  } else if (chain.length == 2) {
    _solveIk2Link(env, wf, ik, 0, 1);
  } else {
    final int last = chain.length - 1;
    for (int li = 0; li < last; li++) {
      _solveIk2Link(env, wf, ik, li, last);
      for (int j = li + 1; j < last; j++) {
        chainInvParent[j] =
            _rigParentWorld(env, wf, chain[j]).invert() ?? Affine2D.identity;
      }
    }
  }

  if (args.strength < 0.9999) {
    for (int li = 0; li < chain.length; li++) {
      final double fromA = chainComps[li].rotation;
      final double diff = _wrapAngleDiff(fromA, solvedAngles[li]);
      _setIkChainRot(
        env,
        wf,
        chain[li],
        chainComps[li],
        fromA + diff * args.strength,
      );
    }
  }
}

double _clampOptionalBounds(
  double v,
  bool hasMin,
  double minVal,
  bool hasMax,
  double maxVal,
) {
  double out = v;
  if (hasMax && out > maxVal) out = maxVal;
  if (hasMin && out < minVal) out = minVal;
  return out;
}

Affine2D? _readConstraintTargetMatrix(
  _RigBakeEnv env,
  _RigWorldFrame wf,
  int targetIdx,
  bool srcLocal,
) {
  final Affine2D tb = wf.world[targetIdx];
  if (!srcLocal) return tb;
  final Affine2D? invTp = _rigParentWorld(env, wf, targetIdx).invert();
  return invTp?.multiply(tb);
}

double _clampConstraintSingle(_RivObject co, double v) => _clampOptionalBounds(
      v,
      co.u32(RivePropKey.constraintMin, 0) != 0,
      co.flt(RivePropKey.constraintMinValue, 0.0),
      co.u32(RivePropKey.constraintMax, 0) != 0,
      co.flt(RivePropKey.constraintMaxValue, 0.0),
    );

(double, double) _clampConstraintXY(_RivObject co, double x, double y) => (
      _clampConstraintSingle(co, x),
      _clampOptionalBounds(
        y,
        co.u32(RivePropKey.constraintMinY, 0) != 0,
        co.flt(RivePropKey.constraintMinValueY, 0.0),
        co.u32(RivePropKey.constraintMaxY, 0) != 0,
        co.flt(RivePropKey.constraintMaxValueY, 0.0),
      ),
    );

double _copyConstraintAxis(
  double srcVal,
  double factor,
  ({
    bool doesCopy,
    bool dstLocal,
    bool offset,
    double fallback,
    double localBase,
    bool multiplicative
  }) cfg,
) {
  if (!cfg.doesCopy) {
    return cfg.dstLocal ? (cfg.multiplicative ? 1.0 : 0.0) : cfg.fallback;
  }
  final double scaled = srcVal * factor;
  if (!cfg.offset) return scaled;
  return cfg.multiplicative ? scaled * cfg.localBase : scaled + cfg.localBase;
}

void _solveTranslationConstraint(
  _RigBakeEnv env,
  _RigWorldFrame wf,
  ({int ownerIdx, _RivObject co, int targetIdx, double strength}) args,
) {
  final _RivObject co = args.co;
  final bool srcLocal = co.u32(RivePropKey.constraintSourceSpace, 0) == 1;
  final bool dstLocal = co.u32(RivePropKey.constraintDestSpace, 0) == 1;
  final bool minMaxLocal = co.u32(RivePropKey.constraintMinMaxSpace, 0) == 1;
  final Affine2D ow = wf.world[args.ownerIdx];
  final double ax = ow.tx, ay = ow.ty;
  double bx = ax, by = ay;

  if (args.targetIdx > 0 && args.targetIdx < env.sceneEnd) {
    final Affine2D? tb =
        _readConstraintTargetMatrix(env, wf, args.targetIdx, srcLocal);
    if (tb == null) return;
    final bool offset = co.u32(RivePropKey.constraintOffset, 0) != 0;
    bx = _copyConstraintAxis(
      tb.tx,
      co.flt(RivePropKey.constraintCopyFactor, 1.0),
      (
        doesCopy: co.u32(RivePropKey.constraintDoesCopy, 1) != 0,
        dstLocal: dstLocal,
        offset: offset,
        fallback: ax,
        localBase: wf.baseLocalTfs[args.ownerIdx].posX,
        multiplicative: false,
      ),
    );
    by = _copyConstraintAxis(
      tb.ty,
      co.flt(RivePropKey.constraintCopyFactorY, 1.0),
      (
        doesCopy: co.u32(RivePropKey.constraintDoesCopyY, 1) != 0,
        dstLocal: dstLocal,
        offset: offset,
        fallback: ay,
        localBase: wf.baseLocalTfs[args.ownerIdx].posY,
        multiplicative: false,
      ),
    );
    if (dstLocal) {
      (bx, by) = _rigParentWorld(env, wf, args.ownerIdx).apply(bx, by);
    }
  }
  if (minMaxLocal) {
    final Affine2D? invOp = _rigParentWorld(env, wf, args.ownerIdx).invert();
    if (invOp == null) return;
    (bx, by) = invOp.apply(bx, by);
  }
  (bx, by) = _clampConstraintXY(co, bx, by);
  if (minMaxLocal) {
    (bx, by) = _rigParentWorld(env, wf, args.ownerIdx).apply(bx, by);
  }
  final double ti = 1.0 - args.strength;
  _commitRigWorld(
    env,
    wf,
    args.ownerIdx,
    Affine2D(
      ow.a,
      ow.b,
      ow.c,
      ow.d,
      ax * ti + bx * args.strength,
      ay * ti + by * args.strength,
    ),
  );
}

void _solveRotationConstraint(
  _RigBakeEnv env,
  _RigWorldFrame wf,
  ({int ownerIdx, _RivObject co, int targetIdx, double strength}) args,
) {
  final _RivObject co = args.co;
  final bool srcLocal = co.u32(RivePropKey.constraintSourceSpace, 0) == 1;
  final bool dstLocal = co.u32(RivePropKey.constraintDestSpace, 0) == 1;
  final bool minMaxLocal = co.u32(RivePropKey.constraintMinMaxSpace, 0) == 1;
  final compA = _decomposeAffine(wf.world[args.ownerIdx]);
  double rotB = compA.rotation;

  if (args.targetIdx > 0 && args.targetIdx < env.sceneEnd) {
    final Affine2D? tb =
        _readConstraintTargetMatrix(env, wf, args.targetIdx, srcLocal);
    if (tb == null) return;
    final compB0 = _decomposeAffine(tb);
    rotB = _copyConstraintAxis(
      compB0.rotation,
      co.flt(RivePropKey.constraintCopyFactor, 1.0),
      (
        doesCopy: co.u32(RivePropKey.constraintDoesCopy, 1) != 0,
        dstLocal: dstLocal,
        offset: co.u32(RivePropKey.constraintOffset, 0) != 0,
        fallback: compA.rotation,
        localBase: wf.baseLocalTfs[args.ownerIdx].rotation,
        multiplicative: false,
      ),
    );
    if (dstLocal) {
      rotB = _decomposeAffine(
        _rigParentWorld(env, wf, args.ownerIdx).multiply(
          _composeAffine(
            x: compB0.x,
            y: compB0.y,
            scaleX: compB0.scaleX,
            scaleY: compB0.scaleY,
            rotation: rotB,
            skew: compB0.skew,
          ),
        ),
      ).rotation;
    }
  }
  if (minMaxLocal) {
    final Affine2D? invOp = _rigParentWorld(env, wf, args.ownerIdx).invert();
    if (invOp == null) return;
    rotB = _decomposeAffine(
      invOp.multiply(
        _composeAffine(
          x: compA.x,
          y: compA.y,
          scaleX: compA.scaleX,
          scaleY: compA.scaleY,
          rotation: rotB,
          skew: compA.skew,
        ),
      ),
    ).rotation;
  }
  rotB = _clampConstraintSingle(co, rotB);
  if (minMaxLocal) {
    rotB = _decomposeAffine(
      _rigParentWorld(env, wf, args.ownerIdx).multiply(
        _composeAffine(
            x: 0.0, y: 0.0, scaleX: 1.0, scaleY: 1.0, rotation: rotB),
      ),
    ).rotation;
  }
  final double diff = _wrapAngleDiff(compA.rotation, rotB);
  _commitRigWorld(
    env,
    wf,
    args.ownerIdx,
    _composeAffine(
      x: compA.x,
      y: compA.y,
      scaleX: compA.scaleX,
      scaleY: compA.scaleY,
      rotation: compA.rotation + diff * args.strength,
      skew: compA.skew,
    ),
  );
}

void _solveScaleConstraint(
  _RigBakeEnv env,
  _RigWorldFrame wf,
  ({int ownerIdx, _RivObject co, int targetIdx, double strength}) args,
) {
  final _RivObject co = args.co;
  final bool srcLocal = co.u32(RivePropKey.constraintSourceSpace, 0) == 1;
  final bool dstLocal = co.u32(RivePropKey.constraintDestSpace, 0) == 1;
  final bool minMaxLocal = co.u32(RivePropKey.constraintMinMaxSpace, 0) == 1;
  final compA = _decomposeAffine(wf.world[args.ownerIdx]);
  double sxB = compA.scaleX, syB = compA.scaleY;

  if (args.targetIdx > 0 && args.targetIdx < env.sceneEnd) {
    final Affine2D? tb =
        _readConstraintTargetMatrix(env, wf, args.targetIdx, srcLocal);
    if (tb == null) return;
    final compB0 = _decomposeAffine(tb);
    final bool offset = co.u32(RivePropKey.constraintOffset, 0) != 0;
    sxB = _copyConstraintAxis(
      compB0.scaleX,
      co.flt(RivePropKey.constraintCopyFactor, 1.0),
      (
        doesCopy: co.u32(RivePropKey.constraintDoesCopy, 1) != 0,
        dstLocal: dstLocal,
        offset: offset,
        fallback: compA.scaleX,
        localBase: wf.baseLocalTfs[args.ownerIdx].scaleX,
        multiplicative: true,
      ),
    );
    syB = _copyConstraintAxis(
      compB0.scaleY,
      co.flt(RivePropKey.constraintCopyFactorY, 1.0),
      (
        doesCopy: co.u32(RivePropKey.constraintDoesCopyY, 1) != 0,
        dstLocal: dstLocal,
        offset: offset,
        fallback: compA.scaleY,
        localBase: wf.baseLocalTfs[args.ownerIdx].scaleY,
        multiplicative: true,
      ),
    );
    if (dstLocal) {
      final compW = _decomposeAffine(
        _rigParentWorld(env, wf, args.ownerIdx).multiply(
          _composeAffine(
            x: compB0.x,
            y: compB0.y,
            scaleX: sxB,
            scaleY: syB,
            rotation: compB0.rotation,
            skew: compB0.skew,
          ),
        ),
      );
      sxB = compW.scaleX;
      syB = compW.scaleY;
    }
  }
  if (minMaxLocal) {
    final Affine2D? invOp = _rigParentWorld(env, wf, args.ownerIdx).invert();
    if (invOp == null) return;
    final compL = _decomposeAffine(
      invOp.multiply(
        _composeAffine(
          x: compA.x,
          y: compA.y,
          scaleX: sxB,
          scaleY: syB,
          rotation: compA.rotation,
          skew: compA.skew,
        ),
      ),
    );
    sxB = compL.scaleX;
    syB = compL.scaleY;
  }
  (sxB, syB) = _clampConstraintXY(co, sxB, syB);
  if (minMaxLocal) {
    final compW = _decomposeAffine(
      _rigParentWorld(env, wf, args.ownerIdx).multiply(
        _composeAffine(x: 0.0, y: 0.0, scaleX: sxB, scaleY: syB, rotation: 0.0),
      ),
    );
    sxB = compW.scaleX;
    syB = compW.scaleY;
  }
  final double ti = 1.0 - args.strength;
  _commitRigWorld(
    env,
    wf,
    args.ownerIdx,
    _composeAffine(
      x: compA.x,
      y: compA.y,
      scaleX: compA.scaleX * ti + sxB * args.strength,
      scaleY: compA.scaleY * ti + syB * args.strength,
      rotation: compA.rotation,
      skew: compA.skew,
    ),
  );
}

void _solveTransformConstraint(
  _RigBakeEnv env,
  _RigWorldFrame wf,
  ({int ownerIdx, _RivObject co, int targetIdx, double strength}) args,
) {
  if (args.targetIdx <= 0 || args.targetIdx >= env.sceneEnd) return;
  final _RivObject co = args.co;
  final bool srcLocal = co.u32(RivePropKey.constraintSourceSpace, 0) == 1;
  final bool dstLocal = co.u32(RivePropKey.constraintDestSpace, 0) == 1;
  final (double cbL, double cbT, double cbW, double cbH) =
      _constraintTargetBounds(env.abObjs, args.targetIdx);
  final double oxPx = cbL + cbW * co.flt(RivePropKey.constraintOriginX, 0.0);
  final double oyPx = cbT + cbH * co.flt(RivePropKey.constraintOriginY, 0.0);
  Affine2D tb = wf.world[args.targetIdx];
  if (oxPx != 0.0 || oyPx != 0.0) {
    tb = Affine2D(
      tb.a,
      tb.b,
      tb.c,
      tb.d,
      tb.tx + tb.a * oxPx + tb.c * oyPx,
      tb.ty + tb.b * oxPx + tb.d * oyPx,
    );
  }
  if (srcLocal) {
    final Affine2D? invTp = _rigParentWorld(env, wf, args.targetIdx).invert();
    if (invTp == null) return;
    tb = invTp.multiply(tb);
  }
  if (dstLocal) {
    tb = _rigParentWorld(env, wf, args.ownerIdx).multiply(tb);
  }
  final compA = _decomposeAffine(wf.world[args.ownerIdx]);
  final compB = _decomposeAffine(tb);
  final double ti = 1.0 - args.strength;
  final double rotDiff = _wrapAngleDiff(compA.rotation, compB.rotation);
  _commitRigWorld(
    env,
    wf,
    args.ownerIdx,
    _composeAffine(
      x: compA.x * ti + compB.x * args.strength,
      y: compA.y * ti + compB.y * args.strength,
      scaleX: compA.scaleX * ti + compB.scaleX * args.strength,
      scaleY: compA.scaleY * ti + compB.scaleY * args.strength,
      rotation: compA.rotation + rotDiff * args.strength,
      skew: compA.skew * ti + compB.skew * args.strength,
    ),
  );
}

void _solveDistanceConstraint(
  _RigBakeEnv env,
  _RigWorldFrame wf,
  ({int ownerIdx, _RivObject co, int targetIdx, double strength}) args,
) {
  if (args.targetIdx <= 0 || args.targetIdx >= env.sceneEnd) return;
  final _RivObject co = args.co;
  final double desiredD = co.flt(RivePropKey.distanceConstraintDist, 100.0);
  final int mode = co.u32(RivePropKey.distanceConstraintMode, 0);
  final bool srcLocal = co.u32(RivePropKey.constraintSourceSpace, 0) == 1;
  final bool dstLocal = co.u32(RivePropKey.constraintDestSpace, 0) == 1;
  final Affine2D ow = wf.world[args.ownerIdx];
  double ox = ow.tx, oy = ow.ty;
  if (dstLocal) {
    final Affine2D? invOp = _rigParentWorld(env, wf, args.ownerIdx).invert();
    if (invOp == null) return;
    final Affine2D ol = invOp.multiply(ow);
    ox = ol.tx;
    oy = ol.ty;
  }
  final Affine2D? tw =
      _readConstraintTargetMatrix(env, wf, args.targetIdx, srcLocal);
  if (tw == null) return;
  final double dx = ox - tw.tx, dy = oy - tw.ty;
  final double curD = math.sqrt(dx * dx + dy * dy);
  double nextD = curD;
  if (mode == 0 && curD > desiredD) nextD = desiredD;
  if (mode == 1 && curD < desiredD) nextD = desiredD;
  if (mode == 2) nextD = desiredD;
  if ((nextD - curD).abs() <= 1e-4) return;
  final double ux = curD > 1e-5 ? dx / curD : 1.0;
  final double uy = curD > 1e-5 ? dy / curD : 0.0;
  double nx = ox + ((tw.tx + ux * nextD) - ox) * args.strength;
  double ny = oy + ((tw.ty + uy * nextD) - oy) * args.strength;
  if (dstLocal) {
    (nx, ny) = _rigParentWorld(env, wf, args.ownerIdx).apply(nx, ny);
  }
  _commitRigWorld(
      env, wf, args.ownerIdx, Affine2D(ow.a, ow.b, ow.c, ow.d, nx, ny));
}

bool _isTargetInMovedSubtree(
  _RigBakeEnv env,
  int targetIdx,
  Set<int>? movedTargets,
) {
  if (movedTargets == null) return true;
  int cur = targetIdx;
  final Set<int> seen = <int>{};
  while (cur > 0 && cur < env.sceneEnd && seen.add(cur)) {
    if (movedTargets.contains(cur)) return true;
    cur = env.abObjs[cur].u32(RivePropKey.parentId, 0);
  }
  return false;
}

void _applyOwnerNonFollowPathConstraints(
  _RigBakeEnv env,
  _RigWorldFrame wf,
  int ownerIdx,
  Set<int>? movedTargets,
) {
  for (final int cIdx in env.constraintsByOwnerObj[ownerIdx] ?? const <int>[]) {
    final _RivObject co = env.abObjs[cIdx];
    if (co.typeKey == RiveTypeKey.followPathConstraint) continue;
    final int targetIdx = co.u32(RivePropKey.constraintTargetId, -1);
    if (!_isTargetInMovedSubtree(env, targetIdx, movedTargets)) continue;
    final double rawStrength = _rigEvalConstraintScalar(
      env,
      cIdx,
      RivePropKey.constraintStrength,
      wf,
      co.flt(RivePropKey.constraintStrength, 1.0),
    );
    final double strength = co.typeKey == RiveTypeKey.ikConstraint
        ? rawStrength.clamp(0.0, 1.0)
        : rawStrength;
    if (strength.abs() <= 1e-4) continue;
    _dispatchNonFollowPathConstraint(env, wf, (
      ownerIdx: ownerIdx,
      cIdx: cIdx,
      co: co,
      targetIdx: targetIdx,
      strength: strength,
    ));
  }
}

void _applyNonFollowPathConstraints(
  _RigBakeEnv env,
  _RigWorldFrame wf, {
  Set<int>? movedTargets,
}) {
  for (final int ownerIdx in env.sortedConstraintOwners) {
    if (ownerIdx > 0 && ownerIdx < env.sceneEnd) {
      _applyOwnerNonFollowPathConstraints(env, wf, ownerIdx, movedTargets);
    }
  }
}

void _dispatchNonFollowPathConstraint(
  _RigBakeEnv env,
  _RigWorldFrame wf,
  ({
    int ownerIdx,
    int cIdx,
    _RivObject co,
    int targetIdx,
    double strength
  }) args,
) {
  switch (args.co.typeKey) {
    case RiveTypeKey.ikConstraint:
      _solveIkConstraint(env, wf, (
        ownerIdx: args.ownerIdx,
        cIdx: args.cIdx,
        targetIdx: args.targetIdx,
        strength: args.strength,
      ));
    case RiveTypeKey.translationConstraint:
      _solveTranslationConstraint(env, wf, (
        ownerIdx: args.ownerIdx,
        co: args.co,
        targetIdx: args.targetIdx,
        strength: args.strength,
      ));
    case RiveTypeKey.rotationConstraint:
      _solveRotationConstraint(env, wf, (
        ownerIdx: args.ownerIdx,
        co: args.co,
        targetIdx: args.targetIdx,
        strength: args.strength,
      ));
    case RiveTypeKey.scaleConstraint:
      _solveScaleConstraint(env, wf, (
        ownerIdx: args.ownerIdx,
        co: args.co,
        targetIdx: args.targetIdx,
        strength: args.strength,
      ));
    case RiveTypeKey.transformConstraint:
      _solveTransformConstraint(env, wf, (
        ownerIdx: args.ownerIdx,
        co: args.co,
        targetIdx: args.targetIdx,
        strength: args.strength,
      ));
    case RiveTypeKey.distanceConstraint:
      _solveDistanceConstraint(env, wf, (
        ownerIdx: args.ownerIdx,
        co: args.co,
        targetIdx: args.targetIdx,
        strength: args.strength,
      ));
  }
}

({Affine2D skinMat, List<Affine2D> boneMats}) _buildWorldSkinMatrices(
  _RigBakeEnv env,
  int skinObjIdx,
  List<Affine2D> world,
) {
  final _RivObject sk = env.abObjs[skinObjIdx];
  final Affine2D sMat = Affine2D(
    sk.flt(RivePropKey.skinXx, 1.0),
    sk.flt(RivePropKey.skinYx, 0.0),
    sk.flt(RivePropKey.skinXy, 0.0),
    sk.flt(RivePropKey.skinYy, 1.0),
    sk.flt(RivePropKey.skinTx, 0.0),
    sk.flt(RivePropKey.skinTy, 0.0),
  );
  final List<Affine2D> boneMats = <Affine2D>[Affine2D.identity];
  for (final int tObj in env.tendonsBySkinObj[skinObjIdx] ?? const <int>[]) {
    final _RivObject to = env.abObjs[tObj];
    final int bObj = to.u32(RivePropKey.tendonBoneId, 0);
    final double tx = to.flt(RivePropKey.tendonTx, 0.0);
    final double rawXx = to.flt(RivePropKey.tendonXx, 1.0);
    final Affine2D bindM = Affine2D(
      tx == 0.0 && rawXx == 0.0 ? 1.0 : rawXx,
      to.flt(RivePropKey.tendonYx, 0.0),
      to.flt(RivePropKey.tendonXy, 0.0),
      to.flt(RivePropKey.tendonYy, 1.0),
      tx,
      to.flt(RivePropKey.tendonTy, 0.0),
    );
    final Affine2D invB = bindM.invert() ?? Affine2D.identity;
    final Affine2D bw =
        (bObj > 0 && bObj < env.sceneEnd) ? world[bObj] : Affine2D.identity;
    boneMats.add(bw.multiply(invB));
  }
  return (skinMat: sMat, boneMats: boneMats);
}

(double, double) _deformPointToWorld(
  ({double px, double py, int idxWord, int valWord}) pt,
  ({Affine2D skinMat, List<Affine2D> boneMats, Affine2D fallbackWorld}) skin,
) {
  final (double sx, double sy) = skin.skinMat.apply(pt.px, pt.py);
  double wx = 0.0, wy = 0.0, wSum = 0.0;
  for (int slot = 0; slot < 4; slot++) {
    final int wByte = (pt.valWord >>> (slot * 8)) & 0xFF;
    if (wByte == 0) continue;
    final int bIdx = (pt.idxWord >>> (slot * 8)) & 0xFF;
    final double wf = wByte / 255.0;
    final Affine2D bm =
        bIdx < skin.boneMats.length ? skin.boneMats[bIdx] : Affine2D.identity;
    final (double bx, double by) = bm.apply(sx, sy);
    wx += bx * wf;
    wy += by * wf;
    wSum += wf;
  }
  if (wSum <= 1e-5) return skin.fallbackWorld.apply(pt.px, pt.py);
  return (wx, wy);
}

List<_RiveVertex> _deformSkinnedVerticesToWorld(
  _RigBakeEnv env,
  List<int> vIdxs,
  int skinObjIdx,
  ({List<Affine2D> world, int pShapeObj}) ctx,
) {
  final mats = _buildWorldSkinMatrices(env, skinObjIdx, ctx.world);
  final skin = (
    skinMat: mats.skinMat,
    boneMats: mats.boneMats,
    fallbackWorld: ctx.world[ctx.pShapeObj],
  );
  final List<_RiveVertex> verts = <_RiveVertex>[];
  for (final int vi in vIdxs) {
    final _RiveVertex bv = _vertexFromObj(env.abObjs[vi]);
    final int? wObj = env.weightByVertexObj[vi];
    if (wObj == null) {
      final (double wx, double wy) = skin.fallbackWorld.apply(bv.x, bv.y);
      verts.add(_RiveVertex.straight(wx, wy, bv.radius));
      continue;
    }
    final _RivObject wo = env.abObjs[wObj];
    final int wVals = wo.u32(RivePropKey.weightValues, 255);
    final int wIdxs = wo.u32(RivePropKey.weightIndices, 1);
    final (double wx, double wy) = _deformPointToWorld(
      (px: bv.x, py: bv.y, idxWord: wIdxs, valWord: wVals),
      skin,
    );
    if (!bv.isCubic) {
      verts.add(_RiveVertex.straight(wx, wy, bv.radius));
      continue;
    }
    final bool isCubicW = wo.typeKey == RiveTypeKey.cubicWeight;
    final (double inX, double inY) = _deformPointToWorld(
      (
        px: bv.inX,
        py: bv.inY,
        idxWord: isCubicW ? wo.u32(RivePropKey.cubicWeightInIndices, 1) : wIdxs,
        valWord:
            isCubicW ? wo.u32(RivePropKey.cubicWeightInValues, 255) : wVals,
      ),
      skin,
    );
    final (double outX, double outY) = _deformPointToWorld(
      (
        px: bv.outX,
        py: bv.outY,
        idxWord:
            isCubicW ? wo.u32(RivePropKey.cubicWeightOutIndices, 1) : wIdxs,
        valWord:
            isCubicW ? wo.u32(RivePropKey.cubicWeightOutValues, 255) : wVals,
      ),
      skin,
    );
    verts.add(_RiveVertex.cubic(wx, wy, inX, inY, outX, outY));
  }
  return verts;
}

void _appendFollowPathPointsPath(
  _RigBakeEnv env,
  List<Affine2D> world,
  int pShapeObj,
  int pObj,
  List<(double, double)> worldPts,
) {
  final List<int> vIdxs = env.verticesByPathObj[pObj] ?? const <int>[];
  if (vIdxs.isEmpty) return;
  final bool closed = env.abObjs[pObj].u32(RivePropKey.isClosed, 0) != 0;
  final int? skinObjIdx = env.skinByPathObj[pObj];
  final List<_RiveVertex> verts = skinObjIdx != null
      ? _deformSkinnedVerticesToWorld(
          env,
          vIdxs,
          skinObjIdx,
          (world: world, pShapeObj: pShapeObj),
        )
      : <_RiveVertex>[
          for (final int vi in vIdxs) _vertexFromObj(env.abObjs[vi])
        ];
  final (List<int> verbs, List<double> coords) =
      _buildExactRiveVerticesPath(verts, closed);
  if (skinObjIdx == null) world[pObj].applyToCoordinates(coords);
  final List<List<(double, double)>> polys = flattenGeometryToPolygons(
    IrGeometry(
        kind: GeometryKind.staticPath, verbs: verbs, coordinates: coords),
  );
  if (polys.isNotEmpty) worldPts.addAll(polys.first);
}

void _appendFollowPathGeomPoints(
  _RigBakeEnv env,
  List<Affine2D> world,
  int pShapeObj,
  int pObj,
  List<(double, double)> worldPts,
) {
  final int? pathGid = env.geomIdByObjIdx[pObj];
  if (pathGid == null || pathGid >= env.doc.geometries.length) return;
  final List<List<(double, double)>> polys =
      flattenGeometryToPolygons(env.doc.geometries[pathGid]);
  if (polys.isEmpty) return;
  for (final (double lx, double ly) in polys.first) {
    worldPts.add(world[pShapeObj].apply(lx, ly));
  }
}

void _appendFollowPathTargetPoints(
  _RigBakeEnv env,
  List<Affine2D> world,
  int targetIdx,
  int pObj,
  List<(double, double)> worldPts,
) {
  final _RivObject po = env.abObjs[pObj];
  final int pShapeObj = env.abObjs[targetIdx].typeKey == RiveTypeKey.shape
      ? targetIdx
      : po.u32(RivePropKey.parentId, 0);
  if (po.typeKey == RiveTypeKey.pointsPath) {
    _appendFollowPathPointsPath(env, world, pShapeObj, pObj, worldPts);
  } else {
    _appendFollowPathGeomPoints(env, world, pShapeObj, pObj, worldPts);
  }
  final bool pathClosed = po.typeKey != RiveTypeKey.pointsPath ||
      po.u32(RivePropKey.isClosed, 0) != 0;
  if (pathClosed && worldPts.length >= 2) {
    final double dx = worldPts.last.$1 - worldPts.first.$1;
    final double dy = worldPts.last.$2 - worldPts.first.$2;
    if (dx * dx + dy * dy > 1e-6) worldPts.add(worldPts.first);
  }
}

({double wx, double wy, double tanX, double tanY}) _samplePolylineAtFraction(
  List<(double, double)> worldPts,
  double rawDist,
) {
  final List<double> cumLen = List<double>.filled(worldPts.length, 0.0);
  double totalLen = 0.0;
  for (int pi = 1; pi < worldPts.length; pi++) {
    final double dx = worldPts[pi].$1 - worldPts[pi - 1].$1;
    final double dy = worldPts[pi].$2 - worldPts[pi - 1].$2;
    totalLen += math.sqrt(dx * dx + dy * dy);
    cumLen[pi] = totalLen;
  }
  // Rive wraps negative/overflow distance modulo 1.0 when > 1 or < 0, keeping
  // 1.0 exact at the end of an open path.
  final double frac = rawDist == 1.0
      ? 1.0
      : (rawDist < 0.0 || rawDist > 1.0)
          ? ((rawDist % 1.0) + 1.0) % 1.0
          : rawDist;
  final double targetDist = frac * totalLen;
  int seg = 0;
  while (seg + 1 < worldPts.length - 1 && cumLen[seg + 1] < targetDist) {
    seg++;
  }
  final double segLen = cumLen[seg + 1] - cumLen[seg];
  final double u = segLen > 1e-6
      ? ((targetDist - cumLen[seg]) / segLen).clamp(0.0, 1.0)
      : 0.0;
  final double tanX = worldPts[seg + 1].$1 - worldPts[seg].$1;
  final double tanY = worldPts[seg + 1].$2 - worldPts[seg].$2;
  return (
    wx: worldPts[seg].$1 + tanX * u,
    wy: worldPts[seg].$2 + tanY * u,
    tanX: tanX,
    tanY: tanY,
  );
}

void _commitFollowPathTransform(
  _RigBakeEnv env,
  _RigWorldFrame wf,
  int ownerIdx,
  ({
    ({double wx, double wy, double tanX, double tanY}) sample,
    bool orient,
    bool offset,
    double strength,
  }) args,
) {
  final double dstX = args.offset
      ? args.sample.wx + wf.baseLocalTfs[ownerIdx].posX
      : args.sample.wx;
  final double dstY = args.offset
      ? args.sample.wy + wf.baseLocalTfs[ownerIdx].posY
      : args.sample.wy;
  final Affine2D ow = wf.world[ownerIdx];
  final double outX = ow.tx + (dstX - ow.tx) * args.strength;
  final double outY = ow.ty + (dstY - ow.ty) * args.strength;
  if (args.orient &&
      (args.sample.tanX * args.sample.tanX +
              args.sample.tanY * args.sample.tanY) >
          1e-8) {
    final compA = _decomposeAffine(ow);
    final double targetRot = math.atan2(args.sample.tanY, args.sample.tanX);
    final double rot = compA.rotation +
        _wrapAngleDiff(compA.rotation, targetRot) * args.strength;
    _commitRigWorld(
      env,
      wf,
      ownerIdx,
      _composeAffine(
        x: outX,
        y: outY,
        scaleX: compA.scaleX,
        scaleY: compA.scaleY,
        rotation: rot,
        skew: compA.skew,
      ),
    );
    return;
  }
  _commitRigWorld(
    env,
    wf,
    ownerIdx,
    Affine2D(ow.a, ow.b, ow.c, ow.d, outX, outY),
  );
}

bool _solveSingleFollowPathConstraint(
  _RigBakeEnv env,
  _RigWorldFrame wf,
  int ownerIdx,
  int cIdx,
) {
  final _RivObject co = env.abObjs[cIdx];
  if (co.typeKey != RiveTypeKey.followPathConstraint ||
      env.liveFollowPathConstraintObjs.contains(cIdx)) {
    return false;
  }
  final double strength = _rigEvalConstraintScalar(
    env,
    cIdx,
    RivePropKey.constraintStrength,
    wf,
    co.flt(RivePropKey.constraintStrength, 1.0),
  );
  if (strength.abs() <= 1e-4) return false;
  final int targetIdx = co.u32(RivePropKey.constraintTargetId, -1);
  if (targetIdx <= 0 || targetIdx >= env.sceneEnd) return false;

  final List<int> pathObjs = env.abObjs[targetIdx].typeKey == RiveTypeKey.shape
      ? (env.pathsByShapeObj[targetIdx] ?? const <int>[])
      : <int>[targetIdx];
  final List<(double, double)> worldPts = <(double, double)>[];
  for (final int pObj in pathObjs) {
    if (pObj > 0 && pObj < env.sceneEnd) {
      _appendFollowPathTargetPoints(env, wf.world, targetIdx, pObj, worldPts);
    }
  }
  if (worldPts.length < 2) return false;

  final double rawDist = _rigEvalConstraintScalar(
    env,
    cIdx,
    RivePropKey.followPathDistance,
    wf,
    co.flt(RivePropKey.followPathDistance, 0.0),
  );
  _commitFollowPathTransform(env, wf, ownerIdx, (
    sample: _samplePolylineAtFraction(worldPts, rawDist),
    orient: _rigEvalConstraintBool(
      env,
      cIdx,
      RivePropKey.followPathOrient,
      wf,
      co.u32(RivePropKey.followPathOrient, 1) != 0,
    ),
    offset: co.u32(RivePropKey.followPathOffset, 0) != 0,
    strength: strength,
  ));
  return true;
}

IrTransform _evalRigObjectBaseLocalTf(
  _RigBakeEnv env,
  int i,
  double f,
  bool ignoreTracks,
) {
  final IrTransform base = _extractBoneOrNodeTransform(i, env.abObjs);
  if (ignoreTracks) return base;
  if (env.abObjs[i].typeKey == RiveTypeKey.bone) {
    final int pObj = env.abObjs[i].u32(RivePropKey.parentId, 0);
    if (pObj > 0 && pObj < env.sceneEnd) {
      base.posX = _rigEvalObjScalar(
          env, pObj, AnimatedProperty.boneLength, f, base.posX);
    }
  }
  base.posX =
      _rigEvalObjScalar(env, i, AnimatedProperty.positionX, f, base.posX);
  base.posY =
      _rigEvalObjScalar(env, i, AnimatedProperty.positionY, f, base.posY);
  base.rotation =
      _rigEvalObjScalar(env, i, AnimatedProperty.rotation, f, base.rotation);
  base.scaleX =
      _rigEvalObjScalar(env, i, AnimatedProperty.scaleX, f, base.scaleX);
  base.scaleY =
      _rigEvalObjScalar(env, i, AnimatedProperty.scaleY, f, base.scaleY);
  return base;
}

List<Affine2D> _evalRigWorldMatricesAt(
  _RigBakeEnv env,
  double f, {
  bool ignoreTracks = false,
}) {
  final List<IrTransform> baseLocalTfs = List<IrTransform>.generate(
    env.sceneEnd,
    (int i) => _evalRigObjectBaseLocalTf(env, i, f, ignoreTracks),
  );
  final _RigWorldFrame wf = (
    baseLocalTfs: baseLocalTfs,
    localAffines: List<Affine2D>.generate(
      env.sceneEnd,
      (int i) =>
          i == 0 ? Affine2D.identity : Affine2D.fromTransform(baseLocalTfs[i]),
    ),
    world: List<Affine2D>.filled(env.sceneEnd, Affine2D.identity),
    computed: List<bool>.filled(env.sceneEnd, false),
    frame: f,
    ignoreTracks: ignoreTracks,
  );
  _recomputeRigWorldMatrices(env, wf);
  _applyNonFollowPathConstraints(env, wf);

  final Set<int> movedByFollowPath = <int>{};
  for (final int ownerIdx in env.sortedConstraintOwners) {
    if (ownerIdx <= 0 || ownerIdx >= env.sceneEnd) continue;
    for (final int cIdx
        in env.constraintsByOwnerObj[ownerIdx] ?? const <int>[]) {
      if (_solveSingleFollowPathConstraint(env, wf, ownerIdx, cIdx)) {
        movedByFollowPath.add(ownerIdx);
      }
    }
  }
  if (movedByFollowPath.isNotEmpty) {
    _applyNonFollowPathConstraints(env, wf, movedTargets: movedByFollowPath);
  }
  return wf.world;
}

List<_RiveVertex> _transformStraightVerticesToWorld(
  List<_RivObject> abObjs,
  List<int> vIdxs,
  Affine2D worldMat,
) =>
    <_RiveVertex>[
      for (final int vi in vIdxs)
        _transformSingleVertexToWorld(_vertexFromObj(abObjs[vi]), worldMat),
    ];

_RiveVertex _transformSingleVertexToWorld(_RiveVertex bv, Affine2D worldMat) {
  final (double wx, double wy) = worldMat.apply(bv.x, bv.y);
  return _RiveVertex.straight(wx, wy, bv.radius);
}

double _measureSkinnedPathWorldLength(
  _RigBakeEnv env,
  List<Affine2D> restWorld,
  int ownerObjIdx,
  int ownerTypeKey,
) {
  final List<int> pathObjs = ownerTypeKey == RiveTypeKey.shape
      ? (env.pathsByShapeObj[ownerObjIdx] ?? const <int>[])
      : <int>[ownerObjIdx];
  double totalLen = 0.0;
  for (final int pObj in pathObjs) {
    if (pObj <= 0 || pObj >= env.sceneEnd) continue;
    final _RivObject po = env.abObjs[pObj];
    if (po.typeKey != RiveTypeKey.pointsPath) continue;
    final List<int> vIdxs = env.verticesByPathObj[pObj] ?? const <int>[];
    if (vIdxs.isEmpty) continue;
    final int pShapeObj = ownerTypeKey == RiveTypeKey.shape
        ? ownerObjIdx
        : po.u32(RivePropKey.parentId, 0);
    final int? skinObjIdx = env.skinByPathObj[pObj];
    final List<_RiveVertex> verts = skinObjIdx != null
        ? _deformSkinnedVerticesToWorld(
            env,
            vIdxs,
            skinObjIdx,
            (world: restWorld, pShapeObj: pShapeObj),
          )
        : _transformStraightVerticesToWorld(env.abObjs, vIdxs, restWorld[pObj]);
    final (List<int> verbs, List<double> coords) = _buildExactRiveVerticesPath(
      verts,
      po.u32(RivePropKey.isClosed, 0) != 0,
    );
    totalLen += _estimatePathArcLength(verbs, coords);
  }
  return totalLen;
}

void _recordObjectPathLengthDataBinds(
  _RigBakeEnv env,
  List<Affine2D> restWorld,
  int objIdx,
  Map<(int, int), double> measuredPathLengthsOut,
) {
  final _RivObject o = env.abObjs[objIdx];
  for (final _RivObject db in o.dataBinds) {
    if ((db.u32(587, 0) & 1) == 0 || db.u32(586, -1) != 781) continue;
    final List<int> path = db.pathIds(588);
    if (!_isValidVmPath(env.doc, path)) continue;
    final double totalLen =
        _measureSkinnedPathWorldLength(env, restWorld, objIdx, o.typeKey);
    if (totalLen > 1e-3) {
      measuredPathLengthsOut[(path[0], path[1])] = totalLen;
    }
  }
}

void _measurePathLengthDataBinds(
  _RigBakeEnv env,
  List<Affine2D> restWorld,
  Map<(int, int), double>? measuredPathLengthsOut,
) {
  if (!env.isPrimaryAnim || measuredPathLengthsOut == null) return;
  for (int objIdx = 0; objIdx < env.sceneEnd; objIdx++) {
    final _RivObject o = env.abObjs[objIdx];
    final int tk = o.typeKey;
    if (o.dataBinds.isNotEmpty &&
        (tk == RiveTypeKey.shape || tk == RiveTypeKey.pointsPath)) {
      _recordObjectPathLengthDataBinds(
        env,
        restWorld,
        objIdx,
        measuredPathLengthsOut,
      );
    }
  }
}

bool _isRigTransformProp(AnimatedProperty p) => switch (p) {
      AnimatedProperty.positionX ||
      AnimatedProperty.positionY ||
      AnimatedProperty.rotation ||
      AnimatedProperty.scaleX ||
      AnimatedProperty.scaleY ||
      AnimatedProperty.boneLength ||
      AnimatedProperty.affineMatrix =>
        true,
      _ => false,
    };

List<int> _rigAncestorChainOf(_RigBakeEnv env, int objIdx) {
  final List<int> rev = <int>[];
  final Set<int> seen = <int>{};
  int cur = objIdx;
  while (cur >= 0 && cur < env.sceneEnd && seen.add(cur)) {
    rev.add(cur);
    if (cur == 0) break;
    cur = env.abObjs[cur].u32(RivePropKey.parentId, 0);
  }
  if (rev.isEmpty || rev.last != 0) rev.add(0);
  return rev.reversed.toList(growable: false);
}

int _rigLcaOfObjs(_RigBakeEnv env, Iterable<int> objs) {
  List<int>? common;
  for (final int o in objs) {
    if (o <= 0 || o >= env.sceneEnd) continue;
    final List<int> chain = _rigAncestorChainOf(env, o);
    if (common == null) {
      common = List<int>.of(chain);
      continue;
    }
    int k = 0;
    while (k < common.length && k < chain.length && common[k] == chain[k]) {
      k++;
    }
    common.length = k;
    if (common.isEmpty) return 0;
  }
  return (common == null || common.isEmpty) ? 0 : common.last;
}

typedef _RigAffectCache = ({
  Set<int> animatedNodeIds,
  Set<int> rawAnimatedObjIds,
  Map<(int, int), bool> memo,
  Set<(int, int)> visiting,
});

bool _isRigObjAffectedViaConstraints(
  _RigBakeEnv env,
  _RigAffectCache cache,
  int startObj,
  int stopAnc,
) {
  for (final int cIdx in env.constraintsByOwnerObj[startObj] ?? const <int>[]) {
    final int tgt = env.abObjs[cIdx].u32(RivePropKey.constraintTargetId, -1);
    if (tgt > 0 &&
        tgt < env.sceneEnd &&
        _isRigObjAffectedBelowLca(env, cache, tgt, stopAnc)) {
      return true;
    }
    final List<int>? chain = env.ikChainByConstraintObj[cIdx];
    if (chain != null &&
        chain.any(
            (int b) => _isRigObjAffectedBelowLca(env, cache, b, stopAnc))) {
      return true;
    }
  }
  for (final ce in env.ikChainByConstraintObj.entries) {
    if (!ce.value.contains(startObj)) continue;
    final int tgt = env.abObjs[ce.key].u32(RivePropKey.constraintTargetId, -1);
    if (tgt > 0 &&
        tgt < env.sceneEnd &&
        _isRigObjAffectedBelowLca(env, cache, tgt, stopAnc)) {
      return true;
    }
  }
  return false;
}

bool _isRigObjAffectedBelowLca(
  _RigBakeEnv env,
  _RigAffectCache cache,
  int startObj,
  int stopAnc,
) {
  if (startObj <= 0 || startObj >= env.sceneEnd || startObj == stopAnc) {
    return false;
  }
  final (int, int) key = (startObj, stopAnc);
  final bool? cached = cache.memo[key];
  if (cached != null) return cached;
  if (!cache.visiting.add(key)) return false;

  bool res = cache.rawAnimatedObjIds.contains(startObj);
  if (!res) {
    final List<int>? nids = env.nodeIdsByObjIdx[startObj];
    res = nids != null && nids.any(cache.animatedNodeIds.contains);
  }
  if (!res) {
    final int p = env.abObjs[startObj].u32(RivePropKey.parentId, 0);
    if (p > 0 && p < env.sceneEnd && p != stopAnc) {
      res = _isRigObjAffectedBelowLca(env, cache, p, stopAnc);
    }
  }
  if (!res) {
    res = _isRigObjAffectedViaConstraints(env, cache, startObj, stopAnc);
  }
  cache.visiting.remove(key);
  return cache.memo[key] = res;
}

void _replaceRigNodeTrack(
  IrAnimation anim,
  int compIdx,
  int nodeId,
  ({
    AnimatedProperty prop,
    KeyframeValueType valueType,
    List<IrKeyframe> keyframes,
  }) track,
) {
  anim.tracks.removeWhere(
    (IrTrack t) =>
        t.targetKind == TrackTargetKind.node &&
        t.compositionIndex == compIdx &&
        t.targetId == nodeId &&
        t.property == track.prop,
  );
  anim.tracks.add(
    IrTrack(
      targetKind: TrackTargetKind.node,
      compositionIndex: compIdx,
      targetId: nodeId,
      property: track.prop,
      valueType: track.valueType,
      keyframes: track.keyframes,
    ),
  );
}

int? _singleFullWeightBone(int packedIdxs, int packedVals, int tendonCount) {
  int found = -1;
  for (int k = 0; k < 4; k++) {
    final int wByte = (packedVals >>> (k * 8)) & 0xFF;
    if (wByte == 0) continue;
    if (wByte != 255 || found != -1) return null;
    final int bIdx = (packedIdxs >>> (k * 8)) & 0xFF;
    if (bIdx <= 0 || bIdx > tendonCount) return null;
    found = bIdx;
  }
  return found > 0 ? found : null;
}

int? _detectSingleBoneSkin(
  _RigBakeEnv env,
  int pathObjIdx,
  _VertexAnimBinding binding,
  ({bool isUvMesh, int tendonCount}) info,
) {
  if (info.isUvMesh ||
      env.keyedActualVertexPaths.contains(pathObjIdx) ||
      binding.vertexObjIdxs.isEmpty) {
    return null;
  }
  int? commonBone;
  for (final int vObjIdx in binding.vertexObjIdxs) {
    final int? wObjIdx = env.weightByVertexObj[vObjIdx];
    if (wObjIdx == null) return null;
    final _RivObject wo = env.abObjs[wObjIdx];
    final int? bMain = _singleFullWeightBone(
      wo.u32(RivePropKey.weightIndices, 1),
      wo.u32(RivePropKey.weightValues, 255),
      info.tendonCount,
    );
    if (bMain == null || (commonBone != null && commonBone != bMain)) {
      return null;
    }
    commonBone = bMain;
    if (wo.typeKey != RiveTypeKey.cubicWeight) continue;
    final int? bIn = _singleFullWeightBone(
      wo.u32(RivePropKey.cubicWeightInIndices, 1),
      wo.u32(RivePropKey.cubicWeightInValues, 255),
      info.tendonCount,
    );
    final int? bOut = _singleFullWeightBone(
      wo.u32(RivePropKey.cubicWeightOutIndices, 1),
      wo.u32(RivePropKey.cubicWeightOutValues, 255),
      info.tendonCount,
    );
    if (bIn != commonBone || bOut != commonBone) return null;
  }
  return commonBone;
}

int? _findRigidSkinShapeNode(
  _RigBakeEnv env,
  int shapeObjIdx,
  int geometryId,
) {
  if (env.keyedTransformObjIds.contains(shapeObjIdx) ||
      env.constraintsByOwnerObj.containsKey(shapeObjIdx)) {
    return null;
  }
  final List<int>? sNids = env.nodeIdsByObjIdx[shapeObjIdx];
  if (sNids == null || sNids.length != 1) return null;
  final int sNid = sNids.first;
  final IrComposition comp = env.doc.compositions[env.compIdx];
  if (sNid < 0 || sNid >= comp.nodes.length) return null;
  final IrNode sn = comp.nodes[sNid];
  final bool hasChildren = comp.nodes.any((IrNode c) => c.parentId == sNid);
  final bool hasGradient = sn.paintIds.any(
    (int pid) =>
        pid < 0 ||
        pid >= env.doc.paints.length ||
        env.doc.paints[pid].shaderId != null,
  );
  final bool simpleLeaf = sn.kind == NodeKind.shape &&
      sn.geometryIds.length == 1 &&
      sn.geometryIds.first == geometryId &&
      sn.masks.isEmpty &&
      !sn.isMatteSource &&
      !hasChildren &&
      !hasGradient;
  return simpleLeaf ? sNid : null;
}

typedef _SkinBakeSpec = ({
  int pathObjIdx,
  int shapeObjIdx,
  int skinSpaceObjIdx,
  bool isUvMesh,
  _VertexAnimBinding binding,
  Affine2D skinMat,
  List<(int boneObjIdx, Affine2D invBind)> tendons,
  Map<int, Map<int, List<IrKeyframe>>>? vTracks,
});

(double, double) _deformSkinPoint(
  ({double x, double y, int packedIndices, int packedValues}) pt,
  ({Affine2D skinMat, List<Affine2D> boneMats, Affine2D invShape}) mats,
) {
  final (double sx, double sy) = mats.skinMat.apply(pt.x, pt.y);
  double xx = 0.0, xy = 0.0, yx = 0.0, yy = 0.0, tx = 0.0, ty = 0.0, wSum = 0.0;
  for (int k = 0; k < 4; k++) {
    final int wByte = (pt.packedValues >>> (k * 8)) & 0xFF;
    if (wByte == 0) continue;
    final int bIdx = (pt.packedIndices >>> (k * 8)) & 0xFF;
    if (bIdx >= mats.boneMats.length) continue;
    final double w = wByte / 255.0;
    final Affine2D bm = mats.boneMats[bIdx];
    xx += bm.a * w;
    xy += bm.b * w;
    yx += bm.c * w;
    yy += bm.d * w;
    tx += bm.tx * w;
    ty += bm.ty * w;
    wSum += w;
  }
  if (wSum < 1e-4) return (pt.x, pt.y);
  return mats.invShape.apply(xx * sx + yx * sy + tx, xy * sx + yy * sy + ty);
}

_RiveVertex _deformSinglePathVertex(
  _RigBakeEnv env,
  int vObjIdx,
  _RiveVertex baseV,
  ({Affine2D skinMat, List<Affine2D> boneMats, Affine2D invShape}) mats,
) {
  final int? wObjIdx = env.weightByVertexObj[vObjIdx];
  if (wObjIdx == null) return baseV;
  final _RivObject wo = env.abObjs[wObjIdx];
  final int wVals = wo.u32(RivePropKey.weightValues, 255);
  final int wIdxs = wo.u32(RivePropKey.weightIndices, 1);
  final (double nx, double ny) = _deformSkinPoint(
    (x: baseV.x, y: baseV.y, packedIndices: wIdxs, packedValues: wVals),
    mats,
  );
  if (!baseV.isCubic) return _RiveVertex.straight(nx, ny, baseV.radius);
  final bool isCubicW = wo.typeKey == RiveTypeKey.cubicWeight;
  final (double inX, double inY) = _deformSkinPoint(
    (
      x: baseV.inX,
      y: baseV.inY,
      packedIndices:
          isCubicW ? wo.u32(RivePropKey.cubicWeightInIndices, 1) : wIdxs,
      packedValues:
          isCubicW ? wo.u32(RivePropKey.cubicWeightInValues, 255) : wVals,
    ),
    mats,
  );
  final (double outX, double outY) = _deformSkinPoint(
    (
      x: baseV.outX,
      y: baseV.outY,
      packedIndices:
          isCubicW ? wo.u32(RivePropKey.cubicWeightOutIndices, 1) : wIdxs,
      packedValues:
          isCubicW ? wo.u32(RivePropKey.cubicWeightOutValues, 255) : wVals,
    ),
    mats,
  );
  return _RiveVertex.cubic(nx, ny, inX, inY, outX, outY);
}

_RiveVertex _sampleSkinBaseVertex(
  _RigBakeEnv env,
  _SkinBakeSpec spec,
  int vObjIdx,
  double? vertexFrame,
) =>
    (vertexFrame != null && spec.vTracks != null)
        ? _vertexFromObjAtFrame(
            env.abObjs[vObjIdx],
            spec.vTracks![vObjIdx],
            vertexFrame,
          )
        : _vertexFromObj(env.abObjs[vObjIdx]);

List<double> _skinUvMeshAtWorld(
  _RigBakeEnv env,
  _SkinBakeSpec spec,
  ({Affine2D skinMat, List<Affine2D> boneMats, Affine2D invShape}) mats,
  double? vertexFrame,
) {
  final List<double> meshCoords = <double>[];
  for (final int vObjIdx in spec.binding.vertexObjIdxs) {
    final _RiveVertex baseV =
        _sampleSkinBaseVertex(env, spec, vObjIdx, vertexFrame);
    final int? wObjIdx = env.weightByVertexObj[vObjIdx];
    if (wObjIdx == null) {
      meshCoords
        ..add(baseV.x)
        ..add(baseV.y);
      continue;
    }
    final _RivObject wo = env.abObjs[wObjIdx];
    final (double nx, double ny) = _deformSkinPoint(
      (
        x: baseV.x,
        y: baseV.y,
        packedIndices: wo.u32(RivePropKey.weightIndices, 1),
        packedValues: wo.u32(RivePropKey.weightValues, 255),
      ),
      mats,
    );
    meshCoords
      ..add(nx)
      ..add(ny);
  }
  return meshCoords;
}

(List<int>, List<double>) _skinPathAtWorld(
  _RigBakeEnv env,
  _SkinBakeSpec spec,
  List<Affine2D> world, {
  double? vertexFrame,
}) {
  final Affine2D shapeWorld =
      (spec.skinSpaceObjIdx > 0 && spec.skinSpaceObjIdx < env.sceneEnd)
          ? world[spec.skinSpaceObjIdx]
          : Affine2D.identity;
  final mats = (
    skinMat: spec.skinMat,
    invShape: shapeWorld.invert() ?? Affine2D.identity,
    // Per Rive `Skin.update`: index 0 is identity (skin root), tendons are 1-based.
    boneMats: <Affine2D>[
      Affine2D.identity,
      for (final (int bObj, Affine2D invBind) in spec.tendons)
        (bObj > 0 && bObj < env.sceneEnd ? world[bObj] : Affine2D.identity)
            .multiply(invBind),
    ],
  );
  if (spec.isUvMesh) {
    return (const <int>[], _skinUvMeshAtWorld(env, spec, mats, vertexFrame));
  }
  final List<_RiveVertex> deformedVerts = <_RiveVertex>[
    for (final int vObjIdx in spec.binding.vertexObjIdxs)
      _deformSinglePathVertex(
        env,
        vObjIdx,
        _sampleSkinBaseVertex(env, spec, vObjIdx, vertexFrame),
        mats,
      ),
  ];
  return _buildUniformCubicVerticesPath(
    deformedVerts,
    spec.binding.closed,
    filletMask: spec.binding.filletMask,
  );
}

bool _hasDeformingSkinnedFillet(_RigBakeEnv env, _SkinBakeSpec spec) {
  if (spec.isUvMesh) return false;
  final List<int> vIdxs = spec.binding.vertexObjIdxs;
  final int vn = vIdxs.length;
  (int, int) weightPair(int vObj) {
    final int? wObj = env.weightByVertexObj[vObj];
    if (wObj == null) return (0, 0);
    return (
      env.abObjs[wObj].u32(RivePropKey.weightIndices, 1),
      env.abObjs[wObj].u32(RivePropKey.weightValues, 255),
    );
  }

  for (int i = 0; i < vn; i++) {
    final int vObj = vIdxs[i];
    final _RiveVertex v = _vertexFromObj(env.abObjs[vObj]);
    final bool isFillet = !v.isCubic &&
        (spec.binding.closed || (i > 0 && i < vn - 1)) &&
        (v.radius > 0.0 || env.keyedRadiusVertexObjIds.contains(vObj));
    if (!isFillet) continue;
    if (env.keyedRadiusVertexObjIds.contains(vObj)) return true;
    final (int, int) curW = weightPair(vObj);
    if (curW != weightPair(vIdxs[(i - 1 + vn) % vn]) ||
        curW != weightPair(vIdxs[(i + 1) % vn])) {
      return true;
    }
  }
  return false;
}

void _addNativeSkinPoint(
  _RigBakeEnv env,
  ({
    List<double> baseCoords,
    List<int> packedIdxs,
    List<int> packedVals,
  }) out,
  double x,
  double y,
  ({int vObjIdx, bool isIn, bool isOut}) pt,
) {
  out.baseCoords
    ..add(x)
    ..add(y);
  final int? wObjIdx = env.weightByVertexObj[pt.vObjIdx];
  if (wObjIdx == null) {
    out.packedIdxs.add(0);
    out.packedVals.add(0);
    return;
  }
  final _RivObject wo = env.abObjs[wObjIdx];
  if (pt.isIn && wo.typeKey == RiveTypeKey.cubicWeight) {
    out.packedIdxs.add(wo.u32(RivePropKey.cubicWeightInIndices, 1));
    out.packedVals.add(wo.u32(RivePropKey.cubicWeightInValues, 255));
  } else if (pt.isOut && wo.typeKey == RiveTypeKey.cubicWeight) {
    out.packedIdxs.add(wo.u32(RivePropKey.cubicWeightOutIndices, 1));
    out.packedVals.add(wo.u32(RivePropKey.cubicWeightOutValues, 255));
  } else {
    out.packedIdxs.add(wo.u32(RivePropKey.weightIndices, 1));
    out.packedVals.add(wo.u32(RivePropKey.weightValues, 255));
  }
}

void _emitNativeSkinPathBaseCoords(
  _RigBakeEnv env,
  _SkinBakeSpec spec,
  ({
    List<double> baseCoords,
    List<int> packedIdxs,
    List<int> packedVals,
  }) out,
) {
  final List<int> vIdxs = spec.binding.vertexObjIdxs;
  final List<_RiveVertex> bVerts = <_RiveVertex>[
    for (final int vObjIdx in vIdxs) _vertexFromObj(env.abObjs[vObjIdx]),
  ];
  final int n = bVerts.length;
  if (n < 2) return;
  final List<bool> useFillet =
      (spec.binding.filletMask != null && spec.binding.filletMask!.length == n)
          ? spec.binding.filletMask!
          : List<bool>.generate(
              n,
              (int i) =>
                  !bVerts[i].isCubic &&
                  bVerts[i].radius > 0 &&
                  (spec.binding.closed || (i > 0 && i < n - 1)),
              growable: false,
            );
  final List<_UniformVertexGeom> geom = List<_UniformVertexGeom>.generate(
    n,
    (int i) =>
        _computeUniformVertexGeom(bVerts, i, spec.binding.closed, useFillet[i]),
    growable: false,
  );

  void emitFillet(int i) {
    if (!useFillet[i]) return;
    final pt = (vObjIdx: vIdxs[i], isIn: false, isOut: false);
    _addNativeSkinPoint(env, out, geom[i].fc1X, geom[i].fc1Y, pt);
    _addNativeSkinPoint(env, out, geom[i].fc2X, geom[i].fc2Y, pt);
    _addNativeSkinPoint(env, out, geom[i].exX, geom[i].exY, pt);
  }

  void emitEdge(int prevIdx, int nextIdx) {
    if (bVerts[prevIdx].isCubic || bVerts[nextIdx].isCubic) {
      _addNativeSkinPoint(env, out, geom[prevIdx].outHX, geom[prevIdx].outHY, (
        vObjIdx: vIdxs[prevIdx],
        isIn: false,
        isOut: bVerts[prevIdx].isCubic,
      ));
      _addNativeSkinPoint(env, out, geom[nextIdx].inHX, geom[nextIdx].inHY, (
        vObjIdx: vIdxs[nextIdx],
        isIn: bVerts[nextIdx].isCubic,
        isOut: false,
      ));
    }
    _addNativeSkinPoint(env, out, geom[nextIdx].enX, geom[nextIdx].enY, (
      vObjIdx: vIdxs[nextIdx],
      isIn: false,
      isOut: false,
    ));
  }

  _addNativeSkinPoint(env, out, geom[0].enX, geom[0].enY, (
    vObjIdx: vIdxs[0],
    isIn: false,
    isOut: false,
  ));
  emitFillet(0);
  for (int i = 1; i < n; i++) {
    emitEdge(i - 1, i);
    emitFillet(i);
  }
  if (spec.binding.closed) emitEdge(n - 1, 0);
}

bool _canEmitNativeGeometrySkin(_RigBakeEnv env, _SkinBakeSpec spec) {
  if (!env.enableNativeSkins ||
      env.keyedActualVertexPaths.contains(spec.pathObjIdx) ||
      _hasDeformingSkinnedFillet(env, spec) ||
      spec.binding.vertexObjIdxs.isEmpty ||
      spec.binding.geometryId >= env.doc.geometries.length) {
    return false;
  }
  final List<int>? shapeNids = env.nodeIdsByObjIdx[spec.shapeObjIdx];
  if (shapeNids == null || shapeNids.isEmpty) return false;
  return spec.tendons.every(
    ((int, Affine2D) t) =>
        t.$1 > 0 &&
        t.$1 < env.sceneEnd &&
        (env.nodeIdsByObjIdx[t.$1]?.isNotEmpty ?? false),
  );
}

bool _tryEmitNativeGeometrySkin(
  _RigBakeEnv env,
  _SkinBakeSpec spec,
  List<double> restCoords,
) {
  if (!_canEmitNativeGeometrySkin(env, spec)) return false;
  if (env.doc.skins
      .any((IrGeometrySkin s) => s.geometryId == spec.binding.geometryId)) {
    return true;
  }
  final List<int> tendonNodes = <int>[
    0,
    for (final (int bObj, Affine2D _) in spec.tendons)
      env.nodeIdsByObjIdx[bObj]!.first,
  ];
  final List<double> tendonMats = <double>[
    spec.skinMat.a,
    spec.skinMat.b,
    spec.skinMat.c,
    spec.skinMat.d,
    spec.skinMat.tx,
    spec.skinMat.ty,
    for (final (int _, Affine2D invBind) in spec.tendons) ...<double>[
      invBind.multiply(spec.skinMat).a,
      invBind.multiply(spec.skinMat).b,
      invBind.multiply(spec.skinMat).c,
      invBind.multiply(spec.skinMat).d,
      invBind.multiply(spec.skinMat).tx,
      invBind.multiply(spec.skinMat).ty,
    ],
  ];
  final out = (
    baseCoords: <double>[],
    packedIdxs: <int>[],
    packedVals: <int>[],
  );
  if (spec.isUvMesh) {
    for (final int vObjIdx in spec.binding.vertexObjIdxs) {
      final _RiveVertex bv = _vertexFromObj(env.abObjs[vObjIdx]);
      _addNativeSkinPoint(env, out, bv.x, bv.y, (
        vObjIdx: vObjIdx,
        isIn: false,
        isOut: false,
      ));
    }
  } else {
    _emitNativeSkinPathBaseCoords(env, spec, out);
  }
  if (out.baseCoords.length != restCoords.length || out.baseCoords.isEmpty) {
    return false;
  }
  if (!spec.isUvMesh) {
    env.doc.geometries[spec.binding.geometryId].kind = GeometryKind.morphPath;
  }
  final List<int>? pathNids = env.nodeIdsByObjIdx[spec.pathObjIdx];
  env.doc.skins.add(
    IrGeometrySkin(
      compositionIndex: env.compIdx,
      shapeNodeIndex: (pathNids != null && pathNids.isNotEmpty)
          ? pathNids.first
          : env.nodeIdsByObjIdx[spec.shapeObjIdx]!.first,
      geometryId: spec.binding.geometryId,
      tendonBoneNodeIndices: tendonNodes,
      tendonInvBindMatrices: tendonMats,
      baseCoords: out.baseCoords,
      packedBoneIndices: out.packedIdxs,
      packedWeights: out.packedVals,
    ),
  );
  return true;
}

Affine2D _evalSingleBoneDeform(
  int sceneEnd,
  int shapeObjIdx,
  (int boneObjIdx, Affine2D invBind) tendon,
  ({Affine2D skinMat, List<Affine2D> world}) args,
) {
  final Affine2D shapeW = (shapeObjIdx > 0 && shapeObjIdx < sceneEnd)
      ? args.world[shapeObjIdx]
      : Affine2D.identity;
  final Affine2D invShape = shapeW.invert() ?? Affine2D.identity;
  final int bObj = tendon.$1;
  final Affine2D boneW =
      (bObj > 0 && bObj < sceneEnd) ? args.world[bObj] : Affine2D.identity;
  return invShape.multiply(boneW.multiply(tendon.$2)).multiply(args.skinMat);
}

bool _isRigidRelativeMatrix(Affine2D m) {
  final double sx2 = m.a * m.a + m.b * m.b;
  final double sy2 = m.c * m.c + m.d * m.d;
  final double dot = m.a * m.c + m.b * m.d;
  return (sx2 - 1.0).abs() <= 1e-2 &&
      (sy2 - 1.0).abs() <= 1e-2 &&
      dot.abs() <= 1e-2;
}

bool _tryEmitRigidSingleBoneSkin(
  _RigBakeEnv env,
  _SkinBakeSpec spec,
  _RigAffectCache affectCache,
  ({
    int rigidShapeNid,
    int singleBoneIdx,
    List<double> sampleFrames,
    List<List<Affine2D>> worldsByFrame,
    List<Affine2D> restWorld,
  }) args,
) {
  final tendon = spec.tendons[args.singleBoneIdx - 1];
  final Affine2D? invRestDeform = _evalSingleBoneDeform(
    env.sceneEnd,
    spec.shapeObjIdx,
    tendon,
    (skinMat: spec.skinMat, world: args.restWorld),
  ).invert();
  if (invRestDeform == null) return false;
  final IrNode sn = env.doc.compositions[env.compIdx].nodes[args.rigidShapeNid];
  final bool hasStroke = sn.paintIds.any(
    (int pid) =>
        pid >= 0 &&
        pid < env.doc.paints.length &&
        env.doc.paints[pid].style == CodecPaintStyle.stroke,
  );
  final Affine2D shapeRestLocal = Affine2D.fromTransform(sn.transform);
  final List<IrKeyframe> matKfs = <IrKeyframe>[];
  bool differsFromRest = false;
  for (int fi = 0; fi < args.sampleFrames.length; fi++) {
    final Affine2D relM = _evalSingleBoneDeform(
      env.sceneEnd,
      spec.shapeObjIdx,
      tendon,
      (skinMat: spec.skinMat, world: args.worldsByFrame[fi]),
    ).multiply(invRestDeform);
    if (hasStroke && !_isRigidRelativeMatrix(relM)) return false;
    differsFromRest |= !_isNearIdentityAffine(relM);
    final Affine2D localM = shapeRestLocal.multiply(relM);
    matKfs.add(
      IrKeyframe(
        frame: args.sampleFrames[fi],
        valueType: KeyframeValueType.floatList,
        interpolation: InterpolationMode.linear,
        floatListValue: <double>[
          localM.a,
          localM.b,
          localM.c,
          localM.d,
          localM.tx,
          localM.ty,
        ],
      ),
    );
  }
  if (env.isPrimaryAnim &&
      spec.binding.geometryId < env.doc.geometries.length) {
    env.doc.geometries[spec.binding.geometryId].kind = GeometryKind.staticPath;
  }
  final int bObj = tendon.$1;
  final int skinLca = _rigLcaOfObjs(env, <int>[spec.shapeObjIdx, bObj]);
  final bool skinAffected = differsFromRest ||
      _isRigObjAffectedBelowLca(env, affectCache, spec.shapeObjIdx, skinLca) ||
      _isRigObjAffectedBelowLca(env, affectCache, bObj, skinLca);
  if (matKfs.length > 1 && skinAffected) {
    _replaceRigNodeTrack(env.anim, env.compIdx, args.rigidShapeNid, (
      prop: AnimatedProperty.affineMatrix,
      valueType: KeyframeValueType.floatList,
      keyframes: matKfs,
    ));
  }
  return true;
}

bool _coordsDifferFromRest(List<double> coords, List<double> restCoords) {
  if (coords.length != restCoords.length) return true;
  for (int ci = 0; ci < coords.length; ci++) {
    if ((coords[ci] - restCoords[ci]).abs() > 1e-3) return true;
  }
  return false;
}

void _bakeSingleSkinnedPath(
  _RigBakeEnv env,
  int pathObjIdx,
  int skinObjIdx,
  ({
    _RigAffectCache affectCache,
    List<double> sampleFrames,
    List<List<Affine2D>> worldsByFrame,
    List<Affine2D> restWorld,
  }) bake,
) {
  final _VertexAnimBinding? binding = env.vertexAnimByPathObj[pathObjIdx];
  if (binding == null) return;
  final List<int> tendonObjs =
      env.tendonsBySkinObj[skinObjIdx] ?? const <int>[];
  if (tendonObjs.isEmpty) return;

  final _RivObject skinObj = env.abObjs[skinObjIdx];
  final Affine2D skinMat = Affine2D(
    skinObj.flt(RivePropKey.skinXx, 1.0),
    skinObj.flt(RivePropKey.skinXy, 0.0),
    skinObj.flt(RivePropKey.skinYx, 0.0),
    skinObj.flt(RivePropKey.skinYy, 1.0),
    skinObj.flt(RivePropKey.skinTx, 0.0),
    skinObj.flt(RivePropKey.skinTy, 0.0),
  );
  final List<(int, Affine2D)> tendons = <(int, Affine2D)>[
    for (final int tObj in tendonObjs)
      (
        env.abObjs[tObj].u32(RivePropKey.tendonBoneId, 0),
        Affine2D(
              env.abObjs[tObj].flt(RivePropKey.tendonXx, 1.0),
              env.abObjs[tObj].flt(RivePropKey.tendonXy, 0.0),
              env.abObjs[tObj].flt(RivePropKey.tendonYx, 0.0),
              env.abObjs[tObj].flt(RivePropKey.tendonYy, 1.0),
              env.abObjs[tObj].flt(RivePropKey.tendonTx, 0.0),
              env.abObjs[tObj].flt(RivePropKey.tendonTy, 0.0),
            ).invert() ??
            Affine2D.identity,
      ),
  ];
  final int shapeObjIdx = env.abObjs[pathObjIdx].u32(RivePropKey.parentId, 0);
  final List<int>? pathNids = env.nodeIdsByObjIdx[pathObjIdx];
  final _SkinBakeSpec spec = (
    pathObjIdx: pathObjIdx,
    shapeObjIdx: shapeObjIdx,
    skinSpaceObjIdx:
        (pathNids != null && pathNids.isNotEmpty) ? pathObjIdx : shapeObjIdx,
    isUvMesh: env.abObjs[pathObjIdx].typeKey == RiveTypeKey.mesh,
    binding: binding,
    skinMat: skinMat,
    tendons: tendons,
    vTracks: env.pendingVertexTracks[pathObjIdx],
  );

  final (List<int> restVerbs, List<double> restCoords) =
      _skinPathAtWorld(env, spec, bake.restWorld);
  if (env.isPrimaryAnim && binding.geometryId < env.doc.geometries.length) {
    if (!spec.isUvMesh) {
      env.doc.geometries[binding.geometryId].verbs = restVerbs;
    }
    env.doc.geometries[binding.geometryId].coordinates = restCoords;
  }
  if (_tryEmitNativeGeometrySkin(env, spec, restCoords)) return;

  final int? singleBoneIdx = _detectSingleBoneSkin(
    env,
    pathObjIdx,
    binding,
    (isUvMesh: spec.isUvMesh, tendonCount: tendons.length),
  );
  final int? rigidShapeNid = singleBoneIdx != null
      ? _findRigidSkinShapeNode(env, shapeObjIdx, binding.geometryId)
      : null;
  if (rigidShapeNid != null &&
      singleBoneIdx != null &&
      _tryEmitRigidSingleBoneSkin(env, spec, bake.affectCache, (
        rigidShapeNid: rigidShapeNid,
        singleBoneIdx: singleBoneIdx,
        sampleFrames: bake.sampleFrames,
        worldsByFrame: bake.worldsByFrame,
        restWorld: bake.restWorld,
      ))) {
    return;
  }

  _bakeSkinMorphKeyframes(env, spec, restCoords, (
    sampleFrames: bake.sampleFrames,
    worldsByFrame: bake.worldsByFrame,
  ));
}

void _bakeSkinMorphKeyframes(
  _RigBakeEnv env,
  _SkinBakeSpec spec,
  List<double> restCoords,
  ({List<double> sampleFrames, List<List<Affine2D>> worldsByFrame}) frames,
) {
  final List<IrKeyframe> morphKfs = <IrKeyframe>[];
  bool morphDiffersFromRest = false;
  for (int fi = 0; fi < frames.sampleFrames.length; fi++) {
    final double f = frames.sampleFrames[fi];
    final (List<int> _, List<double> coords) =
        _skinPathAtWorld(env, spec, frames.worldsByFrame[fi], vertexFrame: f);
    if (!morphDiffersFromRest && _coordsDifferFromRest(coords, restCoords)) {
      morphDiffersFromRest = true;
    }
    morphKfs.add(
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.floatList,
        interpolation: InterpolationMode.linear,
        floatListValue: coords,
      ),
    );
  }
  if (morphKfs.length <= 1) return;
  if (!spec.isUvMesh && spec.binding.geometryId < env.doc.geometries.length) {
    env.doc.geometries[spec.binding.geometryId].kind = GeometryKind.morphPath;
  }
  if (spec.vTracks == null && !morphDiffersFromRest) return;
  env.anim.tracks.removeWhere(
    (IrTrack t) =>
        t.targetKind == TrackTargetKind.geometry &&
        t.targetId == spec.binding.geometryId &&
        t.property == AnimatedProperty.pathVertices,
  );
  env.anim.tracks.add(
    IrTrack(
      targetKind: TrackTargetKind.geometry,
      compositionIndex: env.compIdx,
      targetId: spec.binding.geometryId,
      property: AnimatedProperty.pathVertices,
      valueType: KeyframeValueType.floatList,
      keyframes: morphKfs,
    ),
  );
}

void _adjustNonScaledStrokePaints(
  _RigBakeEnv env,
  List<Affine2D> restWorld,
  List<(int paintId, int shapeObjIdx, double staticScale)>
      nonScaledStrokePaints,
) {
  if (!env.isPrimaryAnim || nonScaledStrokePaints.isEmpty) return;
  for (final (int pid, int shapeObjIdx, double staticScale)
      in nonScaledStrokePaints) {
    if (pid < 0 ||
        pid >= env.doc.paints.length ||
        shapeObjIdx <= 0 ||
        shapeObjIdx >= restWorld.length) {
      continue;
    }
    final Affine2D rw = restWorld[shapeObjIdx];
    final double rsx = math.sqrt(rw.a * rw.a + rw.b * rw.b);
    final double rsy = math.sqrt(rw.c * rw.c + rw.d * rw.d);
    final double restScale = (rsx + rsy) * 0.5;
    if (restScale > 1e-4 && (restScale - staticScale).abs() > 1e-4) {
      env.doc.paints[pid].strokeWidth *= staticScale / restScale;
    }
  }
}

const List<AnimatedProperty> _kTransProps = <AnimatedProperty>[
  AnimatedProperty.positionX,
  AnimatedProperty.positionY,
];
const List<AnimatedProperty> _kRotProps = <AnimatedProperty>[
  AnimatedProperty.rotation,
];
const List<AnimatedProperty> _kScaleProps = <AnimatedProperty>[
  AnimatedProperty.scaleX,
  AnimatedProperty.scaleY,
];
const List<AnimatedProperty> _kAllTfProps = <AnimatedProperty>[
  AnimatedProperty.positionX,
  AnimatedProperty.positionY,
  AnimatedProperty.rotation,
  AnimatedProperty.scaleX,
  AnimatedProperty.scaleY,
];

bool _rawObjHasAnyTrack(
  _RigBakeEnv env,
  int oIdx,
  List<AnimatedProperty> props,
) {
  for (final AnimatedProperty p in props) {
    if (env.rawObjTracks.containsKey((oIdx, p))) return true;
  }
  return false;
}

bool _constraintHasAnimatedProp(_RigBakeEnv env, int cIdx) =>
    env.rawConstraintTracks
        .containsKey((cIdx, RivePropKey.constraintStrength)) ||
    env.rawConstraintTracks
        .containsKey((cIdx, RivePropKey.followPathDistance)) ||
    env.rawConstraintTracks.containsKey((cIdx, RivePropKey.followPathOrient)) ||
    env.rawConstraintTracks.containsKey((cIdx, RivePropKey.ikInvertDirection));

typedef _ConstraintOwnerFlags = ({
  List<int> ownerGroupObjs,
  bool hasLocalSpaceOrTargetless,
  bool hasAnimatedConstraintProp,
  bool affectsTrans,
  bool affectsRot,
  bool affectsScale,
  bool targetTransKeyed,
  bool targetRotKeyed,
  bool targetScaleKeyed,
});

({bool affectsRot, bool hasAnimatedProp, bool targetRotKeyed})
    _collectIkChainOwnerFlags(
  _RigBakeEnv env,
  int ownerIdx,
  List<int> ownerGroupObjs,
) {
  bool affectsRot = false, hasAnimatedProp = false, targetRotKeyed = false;
  for (final ce in env.ikChainByConstraintObj.entries) {
    if (!ce.value.contains(ownerIdx)) continue;
    affectsRot = true;
    ownerGroupObjs.addAll(ce.value);
    hasAnimatedProp |= env.rawConstraintTracks
            .containsKey((ce.key, RivePropKey.constraintStrength)) ||
        env.rawConstraintTracks
            .containsKey((ce.key, RivePropKey.ikInvertDirection));
    final int tgt = env.abObjs[ce.key].u32(RivePropKey.constraintTargetId, -1);
    if (tgt > 0 && tgt < env.sceneEnd) {
      ownerGroupObjs.add(tgt);
      targetRotKeyed |= _rawObjHasAnyTrack(env, tgt, _kAllTfProps);
    }
  }
  return (
    affectsRot: affectsRot,
    hasAnimatedProp: hasAnimatedProp,
    targetRotKeyed: targetRotKeyed,
  );
}

({
  bool trans,
  bool rot,
  bool scale,
  bool tgtTrans,
  bool tgtRot,
  bool tgtScale,
}) _classifyConstraintAxes(
        _RigBakeEnv env, int typeKey, int tgt, bool validTgt) =>
    switch (typeKey) {
      RiveTypeKey.translationConstraint || RiveTypeKey.distanceConstraint => (
          trans: true,
          rot: false,
          scale: false,
          tgtTrans: validTgt && _rawObjHasAnyTrack(env, tgt, _kTransProps),
          tgtRot: false,
          tgtScale: false,
        ),
      RiveTypeKey.rotationConstraint => (
          trans: false,
          rot: true,
          scale: false,
          tgtTrans: false,
          tgtRot: validTgt && _rawObjHasAnyTrack(env, tgt, _kRotProps),
          tgtScale: false,
        ),
      RiveTypeKey.ikConstraint => (
          trans: false,
          rot: true,
          scale: false,
          tgtTrans: false,
          tgtRot: validTgt && _rawObjHasAnyTrack(env, tgt, _kAllTfProps),
          tgtScale: false,
        ),
      RiveTypeKey.scaleConstraint => (
          trans: false,
          rot: false,
          scale: true,
          tgtTrans: false,
          tgtRot: false,
          tgtScale: validTgt && _rawObjHasAnyTrack(env, tgt, _kScaleProps),
        ),
      RiveTypeKey.followPathConstraint => (
          trans: true,
          rot: true,
          scale: false,
          tgtTrans: false,
          tgtRot: false,
          tgtScale: false,
        ),
      RiveTypeKey.transformConstraint => (
          trans: true,
          rot: true,
          scale: true,
          tgtTrans: validTgt && _rawObjHasAnyTrack(env, tgt, _kTransProps),
          tgtRot: validTgt && _rawObjHasAnyTrack(env, tgt, _kRotProps),
          tgtScale: validTgt && _rawObjHasAnyTrack(env, tgt, _kScaleProps),
        ),
      _ => (
          trans: false,
          rot: false,
          scale: false,
          tgtTrans: false,
          tgtRot: false,
          tgtScale: false,
        ),
    };

_ConstraintOwnerFlags _analyzeConstraintOwnerFlags(
  _RigBakeEnv env,
  int ownerIdx,
  int parentObj,
) {
  final List<int> ownerGroupObjs = <int>[ownerIdx, parentObj];
  bool hasLocalSpaceOrTargetless = false;
  bool hasAnimatedConstraintProp = false;
  bool affectsTrans = false, affectsRot = false, affectsScale = false;
  bool targetTransKeyed = false,
      targetRotKeyed = false,
      targetScaleKeyed = false;

  for (final int cIdx in env.constraintsByOwnerObj[ownerIdx] ?? const <int>[]) {
    final _RivObject co = env.abObjs[cIdx];
    final int tgt = co.u32(RivePropKey.constraintTargetId, -1);
    final bool validTgt = tgt > 0 && tgt < env.sceneEnd;
    final ax = _classifyConstraintAxes(env, co.typeKey, tgt, validTgt);
    affectsTrans |= ax.trans;
    affectsRot |= ax.rot;
    affectsScale |= ax.scale;
    targetTransKeyed |= ax.tgtTrans;
    targetRotKeyed |= ax.tgtRot;
    targetScaleKeyed |= ax.tgtScale;
    hasAnimatedConstraintProp |= _constraintHasAnimatedProp(env, cIdx);
    if (!validTgt ||
        co.u32(RivePropKey.constraintSourceSpace, 0) != 0 ||
        co.u32(RivePropKey.constraintDestSpace, 0) != 0) {
      hasLocalSpaceOrTargetless = true;
    } else {
      ownerGroupObjs.add(tgt);
    }
    final List<int>? chain = env.ikChainByConstraintObj[cIdx];
    if (chain != null) ownerGroupObjs.addAll(chain);
  }
  final ikFl = _collectIkChainOwnerFlags(env, ownerIdx, ownerGroupObjs);
  return (
    ownerGroupObjs: ownerGroupObjs,
    hasLocalSpaceOrTargetless: hasLocalSpaceOrTargetless,
    hasAnimatedConstraintProp:
        hasAnimatedConstraintProp || ikFl.hasAnimatedProp,
    affectsTrans: affectsTrans,
    affectsRot: affectsRot || ikFl.affectsRot,
    affectsScale: affectsScale,
    targetTransKeyed: targetTransKeyed,
    targetRotKeyed: targetRotKeyed || ikFl.targetRotKeyed,
    targetScaleKeyed: targetScaleKeyed,
  );
}

({
  List<IrKeyframe> pxKfs,
  List<IrKeyframe> pyKfs,
  List<IrKeyframe> rotKfs,
  List<IrKeyframe> sxKfs,
  List<IrKeyframe> syKfs,
  bool pxDiff,
  bool pyDiff,
  bool rotDiff,
  bool sxDiff,
  bool syDiff,
}) _sampleConstrainedOwnerKfs(
  _RigBakeEnv env,
  int ownerIdx,
  int parentObj,
  _DecomposedAffine restDec,
  ({List<double> sampleFrames, List<List<Affine2D>> worldsByFrame}) frames,
) {
  final List<IrKeyframe> pxKfs = <IrKeyframe>[];
  final List<IrKeyframe> pyKfs = <IrKeyframe>[];
  final List<IrKeyframe> rotKfs = <IrKeyframe>[];
  final List<IrKeyframe> sxKfs = <IrKeyframe>[];
  final List<IrKeyframe> syKfs = <IrKeyframe>[];
  bool pxDiff = false,
      pyDiff = false,
      rotDiff = false,
      sxDiff = false,
      syDiff = false;
  double prevRot = restDec.rotation;

  for (int fi = 0; fi < frames.sampleFrames.length; fi++) {
    final double f = frames.sampleFrames[fi];
    final List<Affine2D> world = frames.worldsByFrame[fi];
    final Affine2D pw = (parentObj > 0 && parentObj < env.sceneEnd)
        ? world[parentObj]
        : Affine2D.identity;
    final dec = _decomposeAffine(
      (pw.invert() ?? Affine2D.identity).multiply(world[ownerIdx]),
    );
    // Anchor frame 0 to `restDec.rotation` so every clip in a Blend1D shares
    // the exact same `2pi` branch (eliminating 180° leg flips).
    final double unwrappedRot = fi == 0
        ? restDec.rotation + _wrapAngleDiff(restDec.rotation, dec.rotation)
        : prevRot + _wrapAngleDiff(prevRot, dec.rotation);
    prevRot = unwrappedRot;
    pxKfs.add(IrKeyframe(
        frame: f, valueType: KeyframeValueType.scalar, scalarValue: dec.x));
    pyKfs.add(IrKeyframe(
        frame: f, valueType: KeyframeValueType.scalar, scalarValue: dec.y));
    rotKfs.add(IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.scalar,
        scalarValue: unwrappedRot));
    sxKfs.add(IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.scalar,
        scalarValue: dec.scaleX));
    syKfs.add(IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.scalar,
        scalarValue: dec.scaleY));
    pxDiff |= (dec.x - restDec.x).abs() > 1e-3;
    pyDiff |= (dec.y - restDec.y).abs() > 1e-3;
    rotDiff |= _wrapAngleDiff(restDec.rotation, unwrappedRot).abs() > 1e-3;
    sxDiff |= (dec.scaleX - restDec.scaleX).abs() > 1e-3;
    syDiff |= (dec.scaleY - restDec.scaleY).abs() > 1e-3;
  }
  return (
    pxKfs: pxKfs,
    pyKfs: pyKfs,
    rotKfs: rotKfs,
    sxKfs: sxKfs,
    syKfs: syKfs,
    pxDiff: pxDiff,
    pyDiff: pyDiff,
    rotDiff: rotDiff,
    sxDiff: sxDiff,
    syDiff: syDiff,
  );
}

bool _shouldEmitConstraintChannel(
  _RigBakeEnv env,
  int ownerIdx,
  AnimatedProperty prop,
  ({bool diff, bool extra, bool affectsAxis, bool targetAxisKeyed}) c,
) =>
    c.diff ||
    c.extra ||
    (c.affectsAxis &&
        (c.targetAxisKeyed || env.rawObjTracks.containsKey((ownerIdx, prop))));

void _writeConstrainedOwnerNodes(
  _RigBakeEnv env,
  List<int> nids,
  _DecomposedAffine restDec,
  ({
    bool emitAny,
    List<
        (
          AnimatedProperty prop,
          bool emit,
          bool diff,
          List<IrKeyframe> kfs
        )> channels,
  }) out,
) {
  final IrComposition comp = env.doc.compositions[env.compIdx];
  for (final int nid in nids) {
    if (env.isPrimaryAnim && nid < comp.nodes.length) {
      comp.nodes[nid].transform
        ..posX = restDec.x
        ..posY = restDec.y
        ..rotation = restDec.rotation
        ..scaleX = restDec.scaleX
        ..scaleY = restDec.scaleY;
    }
    if (!out.emitAny) continue;
    for (final (
          AnimatedProperty prop,
          bool emit,
          bool diff,
          List<IrKeyframe> kfs
        ) in out.channels) {
      if (!emit) continue;
      _replaceRigNodeTrack(env.anim, env.compIdx, nid, (
        prop: prop,
        valueType: KeyframeValueType.scalar,
        keyframes: diff ? kfs : <IrKeyframe>[kfs.first],
      ));
    }
  }
}

bool _isConstrainedOwnerAffected(
  _RigBakeEnv env,
  int ownerIdx,
  _ConstraintOwnerFlags fl,
  ({
    bool localDiff,
    bool parentBoneLenKeyed,
    bool targetHasReset,
    _RigAffectCache affectCache,
  }) ctx,
) {
  if (ctx.localDiff || ctx.parentBoneLenKeyed || ctx.targetHasReset) {
    return true;
  }
  if (!_rawObjHasAnyTrack(env, ownerIdx, _kAllTfProps)) return false;
  if (fl.hasAnimatedConstraintProp) return true;
  final int ownerLca =
      fl.hasLocalSpaceOrTargetless ? 0 : _rigLcaOfObjs(env, fl.ownerGroupObjs);
  return _isRigObjAffectedBelowLca(
    env,
    ctx.affectCache,
    ownerIdx,
    ownerLca == ownerIdx ? 0 : ownerLca,
  );
}

void _bakeSingleConstrainedOwner(
  _RigBakeEnv env,
  int ownerIdx,
  ({
    _RigAffectCache affectCache,
    List<double> sampleFrames,
    List<List<Affine2D>> worldsByFrame,
    List<Affine2D> restWorld,
  }) bake,
) {
  if (env.liveFollowPathOwnerObjs.contains(ownerIdx) ||
      env.liveConstraintOwnerObjs.contains(ownerIdx)) {
    return;
  }
  final List<int>? nids = env.nodeIdsByObjIdx[ownerIdx];
  if (nids == null || nids.isEmpty) return;
  final int parentObj = env.abObjs[ownerIdx].u32(RivePropKey.parentId, 0);
  final Affine2D restPw = (parentObj > 0 && parentObj < env.sceneEnd)
      ? bake.restWorld[parentObj]
      : Affine2D.identity;
  final _DecomposedAffine restDec = _decomposeAffine(
    (restPw.invert() ?? Affine2D.identity).multiply(bake.restWorld[ownerIdx]),
  );
  final s = _sampleConstrainedOwnerKfs(env, ownerIdx, parentObj, restDec, (
    sampleFrames: bake.sampleFrames,
    worldsByFrame: bake.worldsByFrame,
  ));
  if (s.pxKfs.isEmpty) return;

  final _ConstraintOwnerFlags fl =
      _analyzeConstraintOwnerFlags(env, ownerIdx, parentObj);
  final bool parentBoneLenKeyed = env.abObjs[ownerIdx].typeKey ==
          RiveTypeKey.bone &&
      parentObj > 0 &&
      env.rawObjTracks.containsKey((parentObj, AnimatedProperty.boneLength));
  final bool targetHasReset =
      fl.targetTransKeyed || fl.targetRotKeyed || fl.targetScaleKeyed;
  final bool ownerAffected = _isConstrainedOwnerAffected(env, ownerIdx, fl, (
    localDiff: s.pxDiff || s.pyDiff || s.rotDiff || s.sxDiff || s.syDiff,
    parentBoneLenKeyed: parentBoneLenKeyed,
    targetHasReset: targetHasReset,
    affectCache: bake.affectCache,
  ));
  _writeConstrainedOwnerNodes(env, nids, restDec, (
    emitAny: (s.pxKfs.length > 1 || targetHasReset) && ownerAffected,
    channels: <(AnimatedProperty, bool, bool, List<IrKeyframe>)>[
      (
        AnimatedProperty.positionX,
        _shouldEmitConstraintChannel(
            env, ownerIdx, AnimatedProperty.positionX, (
          diff: s.pxDiff,
          extra: parentBoneLenKeyed,
          affectsAxis: fl.affectsTrans,
          targetAxisKeyed: fl.targetTransKeyed,
        )),
        s.pxDiff,
        s.pxKfs,
      ),
      (
        AnimatedProperty.positionY,
        _shouldEmitConstraintChannel(
            env, ownerIdx, AnimatedProperty.positionY, (
          diff: s.pyDiff,
          extra: false,
          affectsAxis: fl.affectsTrans,
          targetAxisKeyed: fl.targetTransKeyed,
        )),
        s.pyDiff,
        s.pyKfs,
      ),
      (
        AnimatedProperty.rotation,
        _shouldEmitConstraintChannel(env, ownerIdx, AnimatedProperty.rotation, (
          diff: s.rotDiff,
          extra: false,
          affectsAxis: fl.affectsRot,
          targetAxisKeyed: fl.targetRotKeyed,
        )),
        s.rotDiff,
        s.rotKfs,
      ),
      (
        AnimatedProperty.scaleX,
        _shouldEmitConstraintChannel(env, ownerIdx, AnimatedProperty.scaleX, (
          diff: s.sxDiff,
          extra: false,
          affectsAxis: fl.affectsScale,
          targetAxisKeyed: fl.targetScaleKeyed,
        )),
        s.sxDiff,
        s.sxKfs,
      ),
      (
        AnimatedProperty.scaleY,
        _shouldEmitConstraintChannel(env, ownerIdx, AnimatedProperty.scaleY, (
          diff: s.syDiff,
          extra: false,
          affectsAxis: fl.affectsScale,
          targetAxisKeyed: fl.targetScaleKeyed,
        )),
        s.syDiff,
        s.syKfs,
      ),
    ],
  ));
}

bool _isPureTranslationAffine(Affine2D m) =>
    (m.a - 1.0).abs() < 1e-4 &&
    m.b.abs() < 1e-4 &&
    m.c.abs() < 1e-4 &&
    (m.d - 1.0).abs() < 1e-4;

bool _affinesDiffer(Affine2D a, Affine2D b) =>
    (a.a - b.a).abs() > 1e-4 ||
    (a.b - b.b).abs() > 1e-4 ||
    (a.c - b.c).abs() > 1e-4 ||
    (a.d - b.d).abs() > 1e-4 ||
    (a.tx - b.tx).abs() > 1e-3 ||
    (a.ty - b.ty).abs() > 1e-3;

void _bakeClipSpaceCompensationNodes(
  _RigBakeEnv env,
  List<_RigClipSpaceNode> clipSpaceNodes,
  ({
    List<double> sampleFrames,
    List<List<Affine2D>> worldsByFrame,
    List<Affine2D> restWorld,
  }) frames,
) {
  final IrComposition comp = env.doc.compositions[env.compIdx];
  for (final (int adjNodeId, int parentObjIdx, int lcaObjIdx, List<int> _)
      in clipSpaceNodes) {
    if (adjNodeId < 0 ||
        adjNodeId >= comp.nodes.length ||
        parentObjIdx < 0 ||
        parentObjIdx >= env.sceneEnd ||
        lcaObjIdx < 0 ||
        lcaObjIdx >= env.sceneEnd) {
      continue;
    }
    final Affine2D restRel =
        (frames.restWorld[parentObjIdx].invert() ?? Affine2D.identity)
            .multiply(frames.restWorld[lcaObjIdx]);
    if (env.isPrimaryAnim) {
      final dec = _decomposeAffine(restRel);
      comp.nodes[adjNodeId].transform
        ..posX = dec.x
        ..posY = dec.y
        ..rotation = dec.rotation
        ..scaleX = dec.scaleX
        ..scaleY = dec.scaleY
        ..skew = dec.skew;
    }
    _emitClipSpaceNodeTracks(
      env,
      adjNodeId,
      (parentObjIdx: parentObjIdx, lcaObjIdx: lcaObjIdx, restRel: restRel),
      (sampleFrames: frames.sampleFrames, worldsByFrame: frames.worldsByFrame),
    );
  }
}

void _emitClipSpaceNodeTracks(
  _RigBakeEnv env,
  int adjNodeId,
  ({int parentObjIdx, int lcaObjIdx, Affine2D restRel}) target,
  ({List<double> sampleFrames, List<List<Affine2D>> worldsByFrame}) frames,
) {
  final List<IrKeyframe> invKfs = <IrKeyframe>[];
  final List<IrKeyframe> txKfs = <IrKeyframe>[];
  final List<IrKeyframe> tyKfs = <IrKeyframe>[];
  bool differsFromRest = false, txDiffers = false, tyDiffers = false;
  bool pureTranslation = _isPureTranslationAffine(target.restRel);
  for (int fi = 0; fi < frames.sampleFrames.length; fi++) {
    final List<Affine2D> world = frames.worldsByFrame[fi];
    final Affine2D rel =
        (world[target.parentObjIdx].invert() ?? Affine2D.identity)
            .multiply(world[target.lcaObjIdx]);
    pureTranslation &= _isPureTranslationAffine(rel);
    txDiffers |= (rel.tx - target.restRel.tx).abs() > 1e-3;
    tyDiffers |= (rel.ty - target.restRel.ty).abs() > 1e-3;
    differsFromRest |= _affinesDiffer(rel, target.restRel);
    final double f = frames.sampleFrames[fi];
    txKfs.add(IrKeyframe(
      frame: f,
      valueType: KeyframeValueType.scalar,
      interpolation: InterpolationMode.linear,
      scalarValue: rel.tx,
    ));
    tyKfs.add(IrKeyframe(
      frame: f,
      valueType: KeyframeValueType.scalar,
      interpolation: InterpolationMode.linear,
      scalarValue: rel.ty,
    ));
    invKfs.add(IrKeyframe(
      frame: f,
      valueType: KeyframeValueType.floatList,
      interpolation: InterpolationMode.linear,
      floatListValue: <double>[rel.a, rel.b, rel.c, rel.d, rel.tx, rel.ty],
    ));
  }
  if (!differsFromRest || invKfs.isEmpty) return;
  if (pureTranslation) {
    if (txDiffers) {
      _replaceRigNodeTrack(env.anim, env.compIdx, adjNodeId, (
        prop: AnimatedProperty.positionX,
        valueType: KeyframeValueType.scalar,
        keyframes: txKfs,
      ));
    }
    if (tyDiffers) {
      _replaceRigNodeTrack(env.anim, env.compIdx, adjNodeId, (
        prop: AnimatedProperty.positionY,
        valueType: KeyframeValueType.scalar,
        keyframes: tyKfs,
      ));
    }
    return;
  }
  _replaceRigNodeTrack(env.anim, env.compIdx, adjNodeId, (
    prop: AnimatedProperty.affineMatrix,
    valueType: KeyframeValueType.floatList,
    keyframes: invKfs,
  ));
}

extension _RiveFrontendRig on RiveFrontend {
  /// H-RIV-2: Evaluates analytic IK (`IKConstraint`),
  /// `TranslationConstraint`/`RotationConstraint`/`ScaleConstraint`,
  /// `TransformConstraint`/`DistanceConstraint`/`FollowPathConstraint`, and
  /// Linear Blend Skinning (`Skin`/`Tendon`/`Weight`/`CubicWeight`) across
  /// sampled timeline frames, baking deformed contours into `morphPath`
  /// (`pathVertices`) tracks and constrained transforms into node tracks so
  /// VANIM, GLSL, and Flutter GPU render rigged Rive characters accurately at
  /// zero runtime skeletal cost.
  void _bakeSkeletalRigAndConstraints({
    required List<_RivObject> abObjs,
    required int sceneEnd,
    required int compIdx,
    required IrDocument doc,
    required IrAnimation anim,
    required bool isPrimaryAnim,
    required Map<int, List<int>> nodeIdsByObjIdx,
    required Map<int, int> geomIdByObjIdx,
    required Map<int, _VertexAnimBinding> vertexAnimByPathObj,
    required Map<int, Map<int, Map<int, List<IrKeyframe>>>> pendingVertexTracks,
    required Map<int, int> skinByPathObj,
    required Map<int, List<int>> tendonsBySkinObj,
    required Map<int, int> weightByVertexObj,
    required Map<int, List<int>> constraintsByOwnerObj,
    required Map<(int, AnimatedProperty), List<IrKeyframe>> rawObjTracks,
    required Map<(int, int), List<IrKeyframe>> rawConstraintTracks,
    required Set<int> keyedTransformObjIds,
    required Set<int> keyedRadiusVertexObjIds,
    required Set<int> keyedActualVertexPaths,
    required Map<int, List<int>> pathsByShapeObj,
    required Map<int, List<int>> verticesByPathObj,
    List<_RigClipSpaceNode> clipSpaceNodes = const <_RigClipSpaceNode>[],
    Map<(int, int), double>? measuredPathLengthsOut,
    Set<int> liveFollowPathConstraintObjs = const <int>{},
    Set<int> liveFollowPathOwnerObjs = const <int>{},
    Set<int> liveConstraintOwnerObjs = const <int>{},
    List<(int paintId, int shapeObjIdx, double staticScale)>
        nonScaledStrokePaints = const <(int, int, double)>[],
    bool enableNativeSkins = true,
  }) {
    final Map<(int, AnimatedProperty), IrTrack> nodeTracks =
        <(int, AnimatedProperty), IrTrack>{
      for (final IrTrack tr in anim.tracks)
        if (tr.targetKind == TrackTargetKind.node &&
            tr.compositionIndex == compIdx)
          (tr.targetId, tr.property): tr,
    };
    final List<double> sampleFrames = _buildRigSampleFrames(
      anim,
      abObjs,
      sceneEnd,
      (
        constraintsByOwnerObj: constraintsByOwnerObj,
        rawObjTracks: rawObjTracks,
        rawConstraintTracks: rawConstraintTracks,
      ),
    );
    final ikInfo = _collectIkChains(abObjs, sceneEnd, constraintsByOwnerObj);
    final List<int> sortedOwners = _sortConstraintOwnersTopologically(
        abObjs, sceneEnd, constraintsByOwnerObj);
    final _RigBakeEnv env = (
      abObjs: abObjs,
      sceneEnd: sceneEnd,
      compIdx: compIdx,
      doc: doc,
      anim: anim,
      isPrimaryAnim: isPrimaryAnim,
      nodeIdsByObjIdx: nodeIdsByObjIdx,
      geomIdByObjIdx: geomIdByObjIdx,
      vertexAnimByPathObj: vertexAnimByPathObj,
      pendingVertexTracks: pendingVertexTracks,
      skinByPathObj: skinByPathObj,
      tendonsBySkinObj: tendonsBySkinObj,
      weightByVertexObj: weightByVertexObj,
      constraintsByOwnerObj: constraintsByOwnerObj,
      rawObjTracks: rawObjTracks,
      rawConstraintTracks: rawConstraintTracks,
      keyedTransformObjIds: keyedTransformObjIds,
      keyedRadiusVertexObjIds: keyedRadiusVertexObjIds,
      keyedActualVertexPaths: keyedActualVertexPaths,
      pathsByShapeObj: pathsByShapeObj,
      verticesByPathObj: verticesByPathObj,
      nodeTracks: nodeTracks,
      ikChainByConstraintObj: ikInfo.ikChains,
      sortedConstraintOwners: sortedOwners,
      affectedConstraintObjs: ikInfo.affectedOwners,
      liveFollowPathConstraintObjs: liveFollowPathConstraintObjs,
      liveFollowPathOwnerObjs: liveFollowPathOwnerObjs,
      liveConstraintOwnerObjs: liveConstraintOwnerObjs,
      enableNativeSkins: enableNativeSkins,
    );

    final List<List<Affine2D>> worldsByFrame = <List<Affine2D>>[
      for (final double f in sampleFrames) _evalRigWorldMatricesAt(env, f),
    ];
    final List<Affine2D> restWorld =
        _evalRigWorldMatricesAt(env, 0.0, ignoreTracks: true);
    _measurePathLengthDataBinds(env, restWorld, measuredPathLengthsOut);

    final _RigAffectCache affectCache = (
      animatedNodeIds: <int>{
        for (final (int nid, AnimatedProperty p) in nodeTracks.keys)
          if (_isRigTransformProp(p)) nid,
      },
      rawAnimatedObjIds: <int>{
        for (final (int oid, AnimatedProperty _) in rawObjTracks.keys) oid,
      },
      memo: <(int, int), bool>{},
      visiting: <(int, int)>{},
    );
    final bake = (
      affectCache: affectCache,
      sampleFrames: sampleFrames,
      worldsByFrame: worldsByFrame,
      restWorld: restWorld,
    );

    for (final entry in skinByPathObj.entries) {
      _bakeSingleSkinnedPath(env, entry.key, entry.value, bake);
    }
    _adjustNonScaledStrokePaints(env, restWorld, nonScaledStrokePaints);
    for (final int ownerIdx in env.affectedConstraintObjs) {
      _bakeSingleConstrainedOwner(env, ownerIdx, bake);
    }
    _bakeClipSpaceCompensationNodes(env, clipSpaceNodes, (
      sampleFrames: sampleFrames,
      worldsByFrame: worldsByFrame,
      restWorld: restWorld,
    ));
  }
}
