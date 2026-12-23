// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'rive_frontend.dart';

int _ensureSceneObjAncestors(_ArtboardCtx ctx, int objIdx) {
  if (objIdx <= 0 || objIdx >= ctx.sceneEnd) return ctx.artboardNodeId;
  final List<int>? existing = ctx.nodeIdsByObjIdx[objIdx];
  if (existing != null && existing.isNotEmpty) return existing.first;
  final int pObj = ctx.abObjs[objIdx].u32(RivePropKey.parentId, 0);
  final int parentNid = _ensureSceneObjAncestors(ctx, pObj);
  final _RivObject bo = ctx.abObjs[objIdx];
  final bool isBone =
      bo.typeKey == RiveTypeKey.bone || bo.typeKey == RiveTypeKey.rootBone;
  final int nid = ctx.comp.nodes.length;
  _bindNodeObj(ctx, objIdx, nid);
  ctx.comp.nodes.add(
    IrNode(
      id: nid,
      kind: isBone ? NodeKind.bone : NodeKind.group,
      parentId: parentNid,
      name: bo.str(RivePropKey.name),
      boneLength: isBone ? bo.flt(RivePropKey.boneLength, 50.0) : 0.0,
      transform: _extractBoneOrNodeTransform(objIdx, ctx.abObjs),
    ),
  );
  return nid;
}

bool _isObjOrAncestorDynamic(_ArtboardCtx ctx, int objIdx) {
  int cur = objIdx;
  int guard = 0;
  while (cur > 0 && cur < ctx.sceneEnd && guard++ < 64) {
    if (ctx.keyed.keyedObjIds.contains(cur) ||
        ctx.abObjs[cur].dataBinds.isNotEmpty) {
      return true;
    }
    if (ctx.abObjs[cur].typeKey == RiveTypeKey.layoutComponent &&
        _hasKeyedLayoutStyle(ctx, cur)) {
      return true;
    }
    cur = ctx.abObjs[cur].u32(RivePropKey.parentId, 0);
  }
  return false;
}

bool _hasKeyedLayoutStyle(_ArtboardCtx ctx, int layoutObjIdx) {
  final int stId = ctx.abObjs[layoutObjIdx].u32(RivePropKey.layoutStyleId, -1);
  if (stId > 0 && stId < ctx.sceneEnd && ctx.keyed.keyedObjIds.contains(stId)) {
    return true;
  }
  for (final int ch in ctx.idx.childrenOf[layoutObjIdx] ?? const <int>[]) {
    if (ctx.abObjs[ch].typeKey == RiveTypeKey.layoutComponentStyle &&
        ctx.keyed.keyedObjIds.contains(ch)) {
      return true;
    }
  }
  return false;
}

bool _isSkinnedPathDynamic(_ArtboardCtx ctx, int pObj) {
  final int? skinObj = ctx.idx.skinByPathObj[pObj];
  if (skinObj == null || ctx.keyed.keyedActualVertexPaths.contains(pObj)) {
    return false;
  }
  for (final int tObj in ctx.idx.tendonsBySkinObj[skinObj] ?? const <int>[]) {
    final int bObj = ctx.abObjs[tObj].u32(RivePropKey.tendonBoneId, 0);
    if (bObj > 0 && bObj < ctx.sceneEnd && _isObjOrAncestorDynamic(ctx, bObj)) {
      return true;
    }
  }
  return false;
}

bool _hasSourceToTargetDataBind(_RivObject obj, int propKey) =>
    obj.dataBinds.any((_RivObject db) =>
        (db.u32(587, 0) & 1) == 0 && db.u32(586, -1) == propKey);

void _ensureNativeSkinBones(_ArtboardCtx ctx) {
  if (!ctx.enableNativeSkins || ctx.idx.skinByPathObj.isEmpty) return;
  for (final List<int> tendonObjs in ctx.idx.tendonsBySkinObj.values) {
    for (final int tObj in tendonObjs) {
      final int bObj = ctx.abObjs[tObj].u32(RivePropKey.tendonBoneId, 0);
      if (bObj > 0 && bObj < ctx.sceneEnd) {
        _ensureSceneObjAncestors(ctx, bObj);
      }
    }
  }
}

void _emitLiveFollowPathConstraints(_ArtboardCtx ctx) {
  for (final MapEntry<int, List<int>> entry
      in ctx.idx.constraintsByOwnerObj.entries) {
    for (final int cIdx in entry.value) {
      _tryEmitLiveFollowPath(ctx, entry.key, cIdx, entry.value.length);
    }
  }
}

void _tryEmitLiveFollowPath(
  _ArtboardCtx ctx,
  int ownerIdx,
  int cIdx,
  int ownerConstraintCount,
) {
  final _RivObject co = ctx.abObjs[cIdx];
  if (co.typeKey != RiveTypeKey.followPathConstraint) return;
  final bool hasDataBoundDist =
      _hasSourceToTargetDataBind(co, RivePropKey.followPathDistance);
  if (!hasDataBoundDist &&
      (ownerConstraintCount != 1 ||
          ctx.keyed.keyedNonDistConstraintObjs.contains(cIdx))) {
    return;
  }
  final double strength = co.flt(RivePropKey.constraintStrength, 1.0);
  if (!hasDataBoundDist && strength.abs() <= 1e-4) return;
  final List<int>? ownerNids = ctx.nodeIdsByObjIdx[ownerIdx];
  if (ownerNids == null || ownerNids.isEmpty) return;

  final ({int pObj, int shapeObj})? target =
      _resolveLiveFollowPathTarget(ctx, co, hasDataBoundDist);
  if (target == null) return;

  final int shapeNid = _ensureSceneObjAncestors(ctx, target.shapeObj);
  final int? gid = ctx.geomIdByObjIdx[target.pObj] ??
      _buildGeometryForPathObj(ctx, target.pObj, allowHidden: true);
  if (gid == null) return;

  ctx.liveFollowPathConstraintObjs.add(cIdx);
  ctx.liveFollowPathOwnerObjs.add(ownerIdx);
  final double defDist = co.flt(RivePropKey.followPathDistance, 0.0);
  final bool orient = co.u32(RivePropKey.followPathOrient, 1) != 0;
  final bool offset = co.u32(RivePropKey.followPathOffset, 0) != 0;
  for (final int ownerNid in ownerNids) {
    final int fpIdx = ctx.doc.followPaths.length;
    ctx.followPathIdsByObjIdx.putIfAbsent(cIdx, () => <int>[]).add(fpIdx);
    ctx.doc.followPaths.add(
      IrFollowPath(
        compositionIndex: ctx.compIdx,
        ownerNodeId: ownerNid,
        pathGeometryId: gid,
        pathShapeNodeId: shapeNid,
        defaultDistance: defDist,
        strength: strength,
        orient: orient,
        offset: offset,
      ),
    );
  }
}

({int pObj, int shapeObj})? _resolveLiveFollowPathTarget(
  _ArtboardCtx ctx,
  _RivObject co,
  bool hasDataBoundDist,
) {
  final int targetIdx = co.u32(RivePropKey.constraintTargetId, -1);
  if (targetIdx <= 0 || targetIdx >= ctx.sceneEnd) return null;
  final bool targetIsShape = ctx.abObjs[targetIdx].typeKey == RiveTypeKey.shape;
  final List<int> pathObjs = targetIsShape
      ? (ctx.idx.pathsByShapeObj[targetIdx] ?? const <int>[])
      : <int>[targetIdx];
  if (pathObjs.length != 1) return null;
  final int pObj = pathObjs.first;
  if (pObj <= 0 || pObj >= ctx.sceneEnd) return null;
  if (!hasDataBoundDist) {
    if (!ctx.enableNativeSkins ||
        ctx.idx.skinByPathObj.isEmpty ||
        ctx.abObjs[pObj].typeKey != RiveTypeKey.pointsPath ||
        !_isSkinnedPathDynamic(ctx, pObj)) {
      return null;
    }
  }
  final int pShapeObj =
      targetIsShape ? targetIdx : ctx.abObjs[pObj].u32(RivePropKey.parentId, 0);
  return (pObj: pObj, shapeObj: pShapeObj);
}

void _ensureHiddenFollowPathGeoms(_ArtboardCtx ctx) {
  for (final List<int> cList in ctx.idx.constraintsByOwnerObj.values) {
    for (final int cIdx in cList) {
      if (ctx.abObjs[cIdx].typeKey == RiveTypeKey.followPathConstraint) {
        _ensureFollowPathTargetGeoms(ctx, cIdx);
      }
    }
  }
}

void _ensureFollowPathTargetGeoms(_ArtboardCtx ctx, int cIdx) {
  final int tgt = ctx.abObjs[cIdx].u32(RivePropKey.constraintTargetId, -1);
  if (tgt <= 0 || tgt >= ctx.sceneEnd) return;
  final List<int> pathObjs = ctx.abObjs[tgt].typeKey == RiveTypeKey.shape
      ? (ctx.idx.pathsByShapeObj[tgt] ?? const <int>[])
      : <int>[tgt];
  for (final int pObj in pathObjs) {
    if (pObj > 0 &&
        pObj < ctx.sceneEnd &&
        !ctx.geomIdByObjIdx.containsKey(pObj)) {
      _buildGeometryForPathObj(ctx, pObj, allowHidden: true);
    }
  }
}

void _materializeNonDrawableTargets(_ArtboardCtx ctx) {
  for (final int jObj in ctx.idx.joystickObjs) {
    final int handleObj = ctx.abObjs[jObj].u32(313, -1);
    if (handleObj > 0 && handleObj < ctx.sceneEnd) {
      _ensureSceneObjAncestors(ctx, handleObj);
    }
  }
  if (ctx.doc.viewModels.isEmpty) return;
  for (int objIdx = 1; objIdx < ctx.sceneEnd; objIdx++) {
    final _RivObject o = ctx.abObjs[objIdx];
    if (o.dataBinds.isEmpty) continue;
    if (o.typeKey == RiveTypeKey.node || o.typeKey == RiveTypeKey.rootBone) {
      _ensureSceneObjAncestors(ctx, objIdx);
    }
  }
}

bool _isLiveConstraintType(int tk) =>
    tk == RiveTypeKey.ikConstraint ||
    tk == RiveTypeKey.distanceConstraint ||
    tk == RiveTypeKey.transformConstraint ||
    tk == RiveTypeKey.translationConstraint ||
    tk == RiveTypeKey.scaleConstraint ||
    tk == RiveTypeKey.rotationConstraint;

void _emitLiveRuntimeConstraints(_ArtboardCtx ctx) {
  if (ctx.idx.constraintsByOwnerObj.isEmpty) return;
  final Set<int> liveCursorObjs = <int>{...ctx.listeners.alignTargetObjIds};
  final List<int> liveConstraintOwners = <int>[];
  final Set<int> liveOwnerSet = <int>{};

  _propagateCursorLiveConstraints(
    ctx,
    liveCursorObjs,
    liveOwnerSet,
    liveConstraintOwners,
  );
  _promoteVmBoundStrengthOwners(ctx, liveOwnerSet, liveConstraintOwners);
  final Set<int> standaloneOwners = _promoteStandaloneTranslationOwners(
    ctx,
    liveOwnerSet,
    liveConstraintOwners,
  );
  final Set<int> dataBoundStrengthConstraints =
      _promoteDataBoundStrengthConstraints(
    ctx,
    standaloneOwners,
    liveOwnerSet,
    liveConstraintOwners,
  );
  if (liveConstraintOwners.isEmpty) return;

  final Set<int> animatedStrengthConstraints =
      _collectAnimatedStrengthConstraints(ctx, dataBoundStrengthConstraints);
  final List<int> sortedOwners =
      _topologicalSortConstraintOwners(ctx, liveConstraintOwners);

  for (final int ownerObj in sortedOwners) {
    _emitLiveConstraintsForOwner(
      ctx,
      ownerObj: ownerObj,
      isStandalone: standaloneOwners.contains(ownerObj),
      liveCursorObjs: liveCursorObjs,
      animatedStrengthConstraints: animatedStrengthConstraints,
    );
  }
}

void _propagateCursorLiveConstraints(
  _ArtboardCtx ctx,
  Set<int> liveCursorObjs,
  Set<int> liveOwnerSet,
  List<int> liveConstraintOwners,
) {
  if (liveCursorObjs.isEmpty) return;
  bool changed = true;
  while (changed) {
    changed = _expandCursorDescendants(ctx, liveCursorObjs);
    changed |= _collectCursorDrivenOwners(
      ctx,
      liveCursorObjs,
      liveOwnerSet,
      liveConstraintOwners,
    );
  }
}

bool _expandCursorDescendants(_ArtboardCtx ctx, Set<int> liveCursorObjs) {
  bool added = false;
  for (final int obj in liveCursorObjs.toList()) {
    for (final int child in ctx.idx.childrenOf[obj] ?? const <int>[]) {
      if (liveCursorObjs.add(child)) added = true;
    }
  }
  return added;
}

bool _collectCursorDrivenOwners(
  _ArtboardCtx ctx,
  Set<int> liveCursorObjs,
  Set<int> liveOwnerSet,
  List<int> liveConstraintOwners,
) {
  bool added = false;
  for (final MapEntry<int, List<int>> e
      in ctx.idx.constraintsByOwnerObj.entries) {
    if (liveOwnerSet.contains(e.key)) continue;
    final bool hitsCursor = e.value.any(
      (int cIdx) => liveCursorObjs.contains(
        ctx.abObjs[cIdx].u32(RivePropKey.constraintTargetId, -1),
      ),
    );
    if (!hitsCursor) continue;
    liveOwnerSet.add(e.key);
    liveConstraintOwners.add(e.key);
    if (liveCursorObjs.add(e.key)) added = true;
  }
  return added;
}

void _promoteVmBoundStrengthOwners(
  _ArtboardCtx ctx,
  Set<int> liveOwnerSet,
  List<int> liveConstraintOwners,
) {
  if (ctx.doc.viewModels.isEmpty) return;
  for (final MapEntry<int, List<int>> e
      in ctx.idx.constraintsByOwnerObj.entries) {
    if (liveOwnerSet.contains(e.key)) continue;
    final bool anyBound = e.value.any(
      (int cIdx) => _hasSourceToTargetDataBind(
        ctx.abObjs[cIdx],
        RivePropKey.constraintStrength,
      ),
    );
    if (anyBound) {
      liveOwnerSet.add(e.key);
      liveConstraintOwners.add(e.key);
    }
  }
}

Set<int> _promoteStandaloneTranslationOwners(
  _ArtboardCtx ctx,
  Set<int> liveOwnerSet,
  List<int> liveConstraintOwners,
) {
  final Set<int> standalone = <int>{};
  if (ctx.idx.skinByPathObj.isNotEmpty && !ctx.enableNativeSkins) {
    return standalone;
  }
  for (final MapEntry<int, List<int>> e
      in ctx.idx.constraintsByOwnerObj.entries) {
    final int ownerObj = e.key;
    if (liveOwnerSet.contains(ownerObj) || e.value.length != 1) continue;
    final int cIdx = e.value.first;
    final _RivObject co = ctx.abObjs[cIdx];
    if (!_isEligibleStandaloneTranslation(ctx, ownerObj, cIdx, co)) continue;
    standalone.add(ownerObj);
    liveOwnerSet.add(ownerObj);
    liveConstraintOwners.add(ownerObj);
  }
  return standalone;
}

bool _isEligibleStandaloneTranslation(
  _ArtboardCtx ctx,
  int ownerObj,
  int cIdx,
  _RivObject co,
) {
  if (co.typeKey != RiveTypeKey.translationConstraint ||
      ctx.keyed.keyedNonDistConstraintObjs.contains(cIdx)) {
    return false;
  }
  if (co.u32(RivePropKey.constraintMin, 0) != 0 ||
      co.u32(RivePropKey.constraintMax, 0) != 0 ||
      co.u32(RivePropKey.constraintMinY, 0) != 0 ||
      co.u32(RivePropKey.constraintMaxY, 0) != 0) {
    return false;
  }
  final int tgt = co.u32(RivePropKey.constraintTargetId, -1);
  if (tgt <= 0 || tgt >= ctx.sceneEnd || !_isObjOrAncestorDynamic(ctx, tgt)) {
    return false;
  }
  final int otk = ctx.abObjs[ownerObj].typeKey;
  return otk != RiveTypeKey.bone && otk != RiveTypeKey.rootBone;
}

Set<int> _promoteDataBoundStrengthConstraints(
  _ArtboardCtx ctx,
  Set<int> standaloneOwners,
  Set<int> liveOwnerSet,
  List<int> liveConstraintOwners,
) {
  final Set<int> boundSet = <int>{};
  for (final MapEntry<int, List<int>> e
      in ctx.idx.constraintsByOwnerObj.entries) {
    for (final int cIdx in e.value) {
      final _RivObject co = ctx.abObjs[cIdx];
      if (!_isLiveConstraintType(co.typeKey)) continue;
      if (!_hasSourceToTargetDataBind(co, RivePropKey.constraintStrength)) {
        continue;
      }
      boundSet.add(cIdx);
      standaloneOwners.add(e.key);
      if (liveOwnerSet.add(e.key)) liveConstraintOwners.add(e.key);
    }
  }
  return boundSet;
}

Set<int> _collectAnimatedStrengthConstraints(
  _ArtboardCtx ctx,
  Set<int> dataBoundStrengthConstraints,
) {
  final Set<int> animated = <int>{...dataBoundStrengthConstraints};
  int curKeyedObj = -1;
  for (int k = ctx.sceneEnd; k < ctx.abObjs.length; k++) {
    final _RivObject ko = ctx.abObjs[k];
    if (ko.typeKey == RiveTypeKey.keyedObject) {
      curKeyedObj = ko.u32(RivePropKey.keyedObjectId, -1);
    } else if (ko.typeKey == RiveTypeKey.keyedProperty &&
        ko.u32(RivePropKey.keyedPropertyKey, -1) ==
            RivePropKey.constraintStrength &&
        curKeyedObj >= 0) {
      animated.add(curKeyedObj);
    }
  }
  return animated;
}

List<int> _topologicalSortConstraintOwners(
  _ArtboardCtx ctx,
  List<int> liveConstraintOwners,
) {
  final Map<int, Set<int>> depsOf =
      _buildConstraintOwnerDeps(ctx, liveConstraintOwners);
  final List<int> sortedOwners = <int>[];
  final Set<int> placed = <int>{};
  final List<int> remaining = List<int>.of(liveConstraintOwners)
    ..sort(
      (int a, int b) =>
          _sceneObjDepth(ctx, a).compareTo(_sceneObjDepth(ctx, b)),
    );
  while (remaining.isNotEmpty) {
    int pickIdx =
        remaining.indexWhere((int c) => depsOf[c]!.every(placed.contains));
    if (pickIdx < 0) pickIdx = 0;
    final int chosen = remaining.removeAt(pickIdx);
    placed.add(chosen);
    sortedOwners.add(chosen);
  }
  return sortedOwners;
}

Map<int, Set<int>> _buildConstraintOwnerDeps(
  _ArtboardCtx ctx,
  List<int> liveConstraintOwners,
) {
  final Map<int, Set<int>> depsOf = <int, Set<int>>{
    for (final int o in liveConstraintOwners) o: <int>{},
  };
  for (final int v in liveConstraintOwners) {
    _addConstraintDepsForOwner(ctx, v, liveConstraintOwners, depsOf[v]!);
  }
  return depsOf;
}

void _addConstraintDepsForOwner(
  _ArtboardCtx ctx,
  int v,
  List<int> liveConstraintOwners,
  Set<int> outDeps,
) {
  for (final int cIdx in ctx.idx.constraintsByOwnerObj[v] ?? const <int>[]) {
    final int tgt = ctx.abObjs[cIdx].u32(RivePropKey.constraintTargetId, -1);
    if (tgt <= 0 || tgt >= ctx.sceneEnd) continue;
    for (final int u in liveConstraintOwners) {
      if (u != v && _isSceneObjAncestorOf(ctx, u, tgt)) {
        outDeps.add(u);
      }
    }
  }
}

int _sceneObjDepth(_ArtboardCtx ctx, int obj) {
  int d = 0;
  int cur = obj;
  while (cur > 0 && cur < ctx.sceneEnd && d < 64) {
    cur = ctx.abObjs[cur].u32(RivePropKey.parentId, 0);
    d++;
  }
  return d;
}

bool _isSceneObjAncestorOf(_ArtboardCtx ctx, int anc, int desc) {
  int cur = desc;
  int g = 0;
  while (cur > 0 && cur < ctx.sceneEnd && g++ < 64) {
    if (cur == anc) return true;
    cur = ctx.abObjs[cur].u32(RivePropKey.parentId, 0);
  }
  return false;
}

({int clampFlags, double minX, double maxX, double minY, double maxY})
    _readLiveConstraintClamps(_RivObject co, {required bool twoAxis}) {
  final bool hasMinX = co.u32(RivePropKey.constraintMin, 0) != 0;
  final bool hasMaxX = co.u32(RivePropKey.constraintMax, 0) != 0;
  final bool hasMinY = twoAxis && co.u32(RivePropKey.constraintMinY, 0) != 0;
  final bool hasMaxY = twoAxis && co.u32(RivePropKey.constraintMaxY, 0) != 0;
  final bool minMaxLocal = co.u32(RivePropKey.constraintMinMaxSpace, 0) == 1;
  final bool anyClamp = hasMinX || hasMaxX || hasMinY || hasMaxY;
  final int cf = (hasMinX ? 1 : 0) |
      (hasMaxX ? 2 : 0) |
      (hasMinY ? 4 : 0) |
      (hasMaxY ? 8 : 0) |
      (anyClamp && minMaxLocal ? 16 : 0);
  return (
    clampFlags: cf,
    minX: hasMinX ? co.flt(RivePropKey.constraintMinValue, 0.0) : 0.0,
    maxX: hasMaxX ? co.flt(RivePropKey.constraintMaxValue, 0.0) : 0.0,
    minY: hasMinY ? co.flt(RivePropKey.constraintMinValueY, 0.0) : 0.0,
    maxY: hasMaxY ? co.flt(RivePropKey.constraintMaxValueY, 0.0) : 0.0,
  );
}

void _emitLiveConstraintsForOwner(
  _ArtboardCtx ctx, {
  required int ownerObj,
  required bool isStandalone,
  required Set<int> liveCursorObjs,
  required Set<int> animatedStrengthConstraints,
}) {
  _ensureSceneObjAncestors(ctx, ownerObj);
  final List<int> ownerNids = ctx.nodeIdsByObjIdx[ownerObj] ?? const <int>[];
  if (ownerNids.isEmpty) return;

  for (final int cIdx
      in ctx.idx.constraintsByOwnerObj[ownerObj] ?? const <int>[]) {
    final _RivObject co = ctx.abObjs[cIdx];
    final int tgtObj = co.u32(RivePropKey.constraintTargetId, -1);
    if (tgtObj <= 0 || tgtObj >= ctx.sceneEnd) continue;
    if (!isStandalone && !liveCursorObjs.contains(tgtObj)) continue;
    final double strength = co.flt(RivePropKey.constraintStrength, 1.0);
    if (strength.abs() <= 1e-4 && !animatedStrengthConstraints.contains(cIdx)) {
      continue;
    }
    final int tgtNid = _ensureSceneObjAncestors(ctx, tgtObj);
    for (final int ownerNid in ownerNids) {
      _emitSingleLiveConstraint(
        ctx,
        ownerObj: ownerObj,
        ownerNid: ownerNid,
        cIdx: cIdx,
        tgtObj: tgtObj,
        tgtNid: tgtNid,
        strength: strength,
      );
    }
  }
}

void _recordLiveConstraint(
  _ArtboardCtx ctx,
  int ownerObj,
  int cIdx,
  IrLiveConstraint constraint,
) {
  ctx.liveConstraintOwnerObjs.add(ownerObj);
  final int lcIdx = ctx.doc.liveConstraints.length;
  ctx.liveConstraintIdsByObjIdx.putIfAbsent(cIdx, () => <int>[]).add(lcIdx);
  ctx.doc.liveConstraints.add(constraint);
}

void _emitSingleLiveConstraint(
  _ArtboardCtx ctx, {
  required int ownerObj,
  required int ownerNid,
  required int cIdx,
  required int tgtObj,
  required int tgtNid,
  required double strength,
}) {
  final _RivObject co = ctx.abObjs[cIdx];
  switch (co.typeKey) {
    case RiveTypeKey.distanceConstraint:
      final int dFlags = (co.u32(RivePropKey.distanceConstraintMode, 0) & 3) |
          (co.u32(RivePropKey.constraintDestSpace, 0) != 0 ? 8 : 0) |
          (co.u32(RivePropKey.constraintSourceSpace, 0) != 0 ? 16 : 0);
      _recordLiveConstraint(
        ctx,
        ownerObj,
        cIdx,
        IrLiveConstraint(
          kind: LiveConstraintKind.distance,
          compositionIndex: ctx.compIdx,
          ownerNodeId: ownerNid,
          targetNodeId: tgtNid,
          flags: dFlags,
          param0: co.flt(RivePropKey.distanceConstraintDist, 100.0),
          param1: strength.clamp(0.0, 1.0),
        ),
      );
    case RiveTypeKey.transformConstraint:
      final int tFlags =
          (co.u32(RivePropKey.constraintDestSpace, 0) != 0 ? 2 : 0) |
              (co.u32(RivePropKey.constraintSourceSpace, 0) != 0 ? 8 : 0);
      final (double cbL, double cbT, double cbW, double cbH) =
          _constraintTargetBounds(ctx.abObjs, tgtObj);
      _recordLiveConstraint(
        ctx,
        ownerObj,
        cIdx,
        IrLiveConstraint(
          kind: LiveConstraintKind.transform,
          compositionIndex: ctx.compIdx,
          ownerNodeId: ownerNid,
          targetNodeId: tgtNid,
          flags: tFlags,
          param0: strength,
          param1: cbL + cbW * co.flt(RivePropKey.constraintOriginX, 0.0),
          param2: cbT + cbH * co.flt(RivePropKey.constraintOriginY, 0.0),
        ),
      );
    case RiveTypeKey.translationConstraint:
      _emitTwoAxisLiveConstraint(
        ctx,
        kind: LiveConstraintKind.translation,
        ownerObj: ownerObj,
        ownerNid: ownerNid,
        cIdx: cIdx,
        tgtNid: tgtNid,
        strength: strength,
      );
    case RiveTypeKey.scaleConstraint:
      _emitTwoAxisLiveConstraint(
        ctx,
        kind: LiveConstraintKind.scale,
        ownerObj: ownerObj,
        ownerNid: ownerNid,
        cIdx: cIdx,
        tgtNid: tgtNid,
        strength: strength,
      );
    case RiveTypeKey.rotationConstraint:
      _emitRotationLiveConstraint(
        ctx,
        ownerObj: ownerObj,
        ownerNid: ownerNid,
        cIdx: cIdx,
        tgtNid: tgtNid,
        strength: strength,
      );
    case RiveTypeKey.ikConstraint:
      _emitIkLiveConstraint(
        ctx,
        ownerObj: ownerObj,
        ownerNid: ownerNid,
        cIdx: cIdx,
        tgtNid: tgtNid,
        strength: strength,
      );
  }
}

void _emitTwoAxisLiveConstraint(
  _ArtboardCtx ctx, {
  required LiveConstraintKind kind,
  required int ownerObj,
  required int ownerNid,
  required int cIdx,
  required int tgtNid,
  required double strength,
}) {
  final _RivObject co = ctx.abObjs[cIdx];
  final bool doesCopyX = co.u32(RivePropKey.constraintDoesCopy, 1) != 0;
  final bool doesCopyY = co.u32(RivePropKey.constraintDoesCopyY, 1) != 0;
  final int cFlags = (co.u32(RivePropKey.constraintOffset, 0) != 0 ? 1 : 0) |
      (co.u32(RivePropKey.constraintDestSpace, 0) != 0 ? 2 : 0) |
      (co.u32(RivePropKey.constraintSourceSpace, 0) != 0 ? 8 : 0) |
      (!doesCopyX ? 16 : 0) |
      (!doesCopyY ? 32 : 0);
  final cl = _readLiveConstraintClamps(co, twoAxis: true);
  _recordLiveConstraint(
    ctx,
    ownerObj,
    cIdx,
    IrLiveConstraint(
      kind: kind,
      compositionIndex: ctx.compIdx,
      ownerNodeId: ownerNid,
      targetNodeId: tgtNid,
      flags: cFlags,
      param0: strength,
      param1: doesCopyX ? co.flt(RivePropKey.constraintCopyFactor, 1.0) : 0.0,
      param2: doesCopyY ? co.flt(RivePropKey.constraintCopyFactorY, 1.0) : 0.0,
      clampFlags: cl.clampFlags,
      minX: cl.minX,
      maxX: cl.maxX,
      minY: cl.minY,
      maxY: cl.maxY,
    ),
  );
}

void _emitRotationLiveConstraint(
  _ArtboardCtx ctx, {
  required int ownerObj,
  required int ownerNid,
  required int cIdx,
  required int tgtNid,
  required double strength,
}) {
  final _RivObject co = ctx.abObjs[cIdx];
  final bool doesCopy = co.u32(RivePropKey.constraintDoesCopy, 1) != 0;
  final int cFlags = (co.u32(RivePropKey.constraintOffset, 0) != 0 ? 1 : 0) |
      (co.u32(RivePropKey.constraintDestSpace, 0) != 0 ? 2 : 0) |
      (co.u32(RivePropKey.constraintSourceSpace, 0) != 0 ? 8 : 0) |
      (!doesCopy ? 16 : 0);
  final cl = _readLiveConstraintClamps(co, twoAxis: false);
  _recordLiveConstraint(
    ctx,
    ownerObj,
    cIdx,
    IrLiveConstraint(
      kind: LiveConstraintKind.rotation,
      compositionIndex: ctx.compIdx,
      ownerNodeId: ownerNid,
      targetNodeId: tgtNid,
      flags: cFlags,
      param0: strength,
      param1: doesCopy ? co.flt(RivePropKey.constraintCopyFactor, 1.0) : 0.0,
      clampFlags: cl.clampFlags,
      minX: cl.minX,
      maxX: cl.maxX,
    ),
  );
}

void _emitIkLiveConstraint(
  _ArtboardCtx ctx, {
  required int ownerObj,
  required int ownerNid,
  required int cIdx,
  required int tgtNid,
  required double strength,
}) {
  final _RivObject co = ctx.abObjs[cIdx];
  final int parentBoneCount = co.u32(RivePropKey.ikParentBoneCount, 0);
  int secNid = kNoResourceId;
  if (parentBoneCount >= 1) {
    int curBoneObj = ctx.abObjs[ownerObj].u32(RivePropKey.parentId, 0);
    for (int step = 0;
        step < parentBoneCount && curBoneObj > 0 && curBoneObj < ctx.sceneEnd;
        step++) {
      ctx.liveConstraintOwnerObjs.add(curBoneObj);
      if (step == 0) {
        final int directParentNid = ctx.comp.nodes[ownerNid].parentId;
        secNid =
            (directParentNid >= 0 && directParentNid < ctx.comp.nodes.length)
                ? directParentNid
                : _ensureSceneObjAncestors(ctx, curBoneObj);
      } else {
        _ensureSceneObjAncestors(ctx, curBoneObj);
      }
      curBoneObj = ctx.abObjs[curBoneObj].u32(RivePropKey.parentId, 0);
    }
  }
  _recordLiveConstraint(
    ctx,
    ownerObj,
    cIdx,
    IrLiveConstraint(
      kind: LiveConstraintKind.ik,
      compositionIndex: ctx.compIdx,
      ownerNodeId: ownerNid,
      secondaryNodeId: secNid,
      targetNodeId: tgtNid,
      flags: co.u32(RivePropKey.ikInvertDirection, 0) != 0 ? 1 : 0,
      param0: strength.clamp(0.0, 1.0),
      param1: parentBoneCount.toDouble(),
    ),
  );
}

void _emitClipSpaceInverseConstraints(_ArtboardCtx ctx) {
  for (final (int adjId, int stepObj, int _, List<int> _)
      in ctx.clipSpaceNodes) {
    if (!ctx.liveFollowPathOwnerObjs.contains(stepObj) &&
        !ctx.liveConstraintOwnerObjs.contains(stepObj)) {
      continue;
    }
    final List<int>? stepNids = ctx.nodeIdsByObjIdx[stepObj];
    if (stepNids == null || stepNids.isEmpty) continue;
    ctx.doc.liveConstraints.add(
      IrLiveConstraint(
        kind: LiveConstraintKind.inverseLocal,
        compositionIndex: ctx.compIdx,
        ownerNodeId: adjId,
        targetNodeId: stepNids.first,
      ),
    );
  }
}

void _emitSceneDataBindingsAndLists(_ArtboardCtx ctx) {
  if (ctx.doc.viewModels.isEmpty) return;
  final List<IrDataBind> derivedVmRangeBinds = <IrDataBind>[];
  for (int objIdx = 0; objIdx < ctx.sceneEnd; objIdx++) {
    final _RivObject o = ctx.abObjs[objIdx];
    if (o.dataBinds.isEmpty) continue;
    for (final _RivObject db in o.dataBinds) {
      final int propKey = db.u32(586, -1);
      final int flags = db.u32(587, 0);
      final List<int> path = db.pathIds(588);
      if (!_isValidVmPath(ctx.doc, path)) continue;
      final int convId = db.u32(660, -1);
      if ((flags & 1) != 0) {
        _emitTargetToSourceDataBind(
          ctx,
          objIdx: objIdx,
          propKey: propKey,
          path: path,
          convId: convId,
          derivedVmRangeBinds: derivedVmRangeBinds,
        );
      } else {
        _emitSourceToTargetDataBind(
          ctx,
          objIdx: objIdx,
          propKey: propKey,
          path: path,
          convId: convId,
        );
      }
    }
  }
  ctx.doc.dataBindings.addAll(derivedVmRangeBinds);
}

void _collectConverterSteps(
  List<_RiveConverterInfo> converters,
  int cid,
  List<DataConverterStepData> out,
  Set<int> visited,
) {
  if (cid < 0 || cid >= converters.length || !visited.add(cid)) return;
  final _RiveConverterInfo c = converters[cid];
  switch (c.typeKey) {
    case 490: // DataConverterToString
      out.add(_buildToStringConverterStep(c));
    case 500: // DataConverterOperation
    case 514:
    case 515:
      final int opIdx = (c.opType ?? (c.typeKey == 500 ? 0 : 2))
          .clamp(0, DataConverterOp.values.length - 1);
      out.add(
        DataConverterStepData(
          kind: DataConverterStepKind.operation,
          flags: opIdx,
          p0: c.scaleParam,
        ),
      );
    case 519: // DataConverterRangeMapper
      out.add(
        DataConverterStepData(
          kind: DataConverterStepKind.rangeMapper,
          flags: c.rangeFlags,
          p0: c.rangeMinIn,
          p1: c.hasExplicitRangeMaxIn ? c.rangeMaxIn : 1.0,
          p2: c.rangeMinOut,
          p3: c.rangeMaxOut,
        ),
      );
    case 534: // DataConverterInterpolator
      if (c.interpDuration > 1e-4) {
        out.add(
          DataConverterStepData(
            kind: DataConverterStepKind.interpolate,
            flags: c.interpEasing.index | ((c.interpElasticDir & 0x03) << 4),
            p0: c.interpDuration,
            p1: c.interpP1,
            p2: c.interpP2,
            p3: c.interpP3,
            p4: c.interpP4,
          ),
        );
      }
    case 535: // DataConverterBooleanNegate
      out.add(
        const DataConverterStepData(kind: DataConverterStepKind.boolNegate),
      );
    case 617: // DataConverterBooleanToNumber
      out.add(
        const DataConverterStepData(
          kind: DataConverterStepKind.boolToNumber,
          p0: 1.0,
          p1: 0.0,
        ),
      );
    case 499: // DataConverterGroup
      for (final int childCid in c.childConverterIds) {
        _collectConverterSteps(converters, childCid, out, visited);
      }
  }
  visited.remove(cid);
}

DataConverterStepData _buildToStringConverterStep(_RiveConverterInfo c) {
  final int decimals = c.toStringDecimals.clamp(0, 15);
  final int roundBits = (c.toStringFlags & 0x03) << 4;
  final bool stripTrailing = (c.toStringFlags & 0x04) != 0;
  final bool hexFmt = (c.toStringFlags & 0x08) != 0 ||
      (c.toStringColorFormat != null &&
          c.toStringColorFormat!.toLowerCase().contains('hex'));
  return DataConverterStepData(
    kind: DataConverterStepKind.toStringFmt,
    flags:
        decimals | roundBits | (stripTrailing ? 0x40 : 0) | (hexFmt ? 0x80 : 0),
  );
}

typedef _ResolvedConverter = ({
  DataBindConverterKind kind,
  double param,
  List<DataConverterStepData> chain,
});

_ResolvedConverter _resolveDataBindConverter(
  List<_RiveConverterInfo> converters,
  int cid,
) {
  if (cid < 0 || cid >= converters.length) {
    return (
      kind: DataBindConverterKind.none,
      param: 0.0,
      chain: const <DataConverterStepData>[],
    );
  }
  final List<DataConverterStepData> steps = <DataConverterStepData>[];
  _collectConverterSteps(converters, cid, steps, <int>{});
  if (steps.isEmpty) {
    return (
      kind: DataBindConverterKind.none,
      param: 0.0,
      chain: const <DataConverterStepData>[],
    );
  }
  if (steps.length == 1) {
    final _ResolvedConverter? legacy =
        _matchSingleStepLegacyConverter(steps.first);
    if (legacy != null) return legacy;
  } else if (steps.length == 2 &&
      steps[0].kind == DataConverterStepKind.interpolate &&
      (steps[0].flags & 0x0F) == DataConverterEasing.linear.index &&
      steps[1].kind == DataConverterStepKind.toStringFmt &&
      steps[1].flags == 0) {
    return (
      kind: DataBindConverterKind.interpolateToStringInt,
      param: steps[0].p0,
      chain: const <DataConverterStepData>[],
    );
  }
  return (kind: DataBindConverterKind.none, param: 0.0, chain: steps);
}

_ResolvedConverter? _matchSingleStepLegacyConverter(DataConverterStepData s) {
  if (s.kind == DataConverterStepKind.toStringFmt && s.flags == 0) {
    return (
      kind: DataBindConverterKind.toStringInt,
      param: 0.0,
      chain: const <DataConverterStepData>[],
    );
  }
  if (s.kind == DataConverterStepKind.operation &&
      s.flags == DataConverterOp.mul.index) {
    return (
      kind: DataBindConverterKind.scale,
      param: s.p0,
      chain: const <DataConverterStepData>[],
    );
  }
  if (s.kind == DataConverterStepKind.operation &&
      s.flags == DataConverterOp.add.index) {
    return (
      kind: DataBindConverterKind.offset,
      param: s.p0,
      chain: const <DataConverterStepData>[],
    );
  }
  if (s.kind == DataConverterStepKind.boolToNumber &&
      s.p0 == 1.0 &&
      s.p1 == 0.0) {
    return (
      kind: DataBindConverterKind.boolToNumber,
      param: 1.0,
      chain: const <DataConverterStepData>[],
    );
  }
  if (s.kind == DataConverterStepKind.interpolate &&
      (s.flags & 0x0F) == DataConverterEasing.linear.index) {
    return (
      kind: DataBindConverterKind.interpolate,
      param: s.p0,
      chain: const <DataConverterStepData>[],
    );
  }
  return null;
}

void _emitTargetToSourceDataBind(
  _ArtboardCtx ctx, {
  required int objIdx,
  required int propKey,
  required List<int> path,
  required int convId,
  required List<IrDataBind> derivedVmRangeBinds,
}) {
  final int tk = ctx.abObjs[objIdx].typeKey;
  if (ctx.enableNativeSkins &&
      (tk == RiveTypeKey.shape || tk == RiveTypeKey.pointsPath) &&
      propKey == 781) {
    _emitVmPathLengthWriteBack(ctx, objIdx, tk, path);
    return;
  }
  if (_isPosWriteBackType(tk) &&
      (propKey == RivePropKey.x || propKey == RivePropKey.y) &&
      path.length == 2) {
    _emitNodePosWriteBack(ctx, objIdx, propKey, path);
    return;
  }
  if (tk == RiveTypeKey.customPropertyNumber &&
      propKey == RivePropKey.customPropNumberValue) {
    _emitCustomPropNumberWriteBack(
      ctx,
      objIdx,
      path,
      convId,
      derivedVmRangeBinds,
    );
  }
}

bool _isPosWriteBackType(int tk) =>
    tk == RiveTypeKey.node ||
    tk == RiveTypeKey.rootBone ||
    tk == RiveTypeKey.shape;

void _emitNodePosWriteBack(
  _ArtboardCtx ctx,
  int objIdx,
  int propKey,
  List<int> path,
) {
  final List<int>? nids = ctx.nodeIdsByObjIdx[objIdx];
  if (nids == null || nids.isEmpty) return;
  ctx.doc.dataBindings.add(
    IrDataBind(
      compositionIndex: ctx.compIdx,
      targetKind: propKey == RivePropKey.x
          ? DataBindTargetKind.vmNodePosX
          : DataBindTargetKind.vmNodePosY,
      targetId: (path[0] << 8) | (path[1] & 0xFF),
      targetSubId: nids.first,
      sourcePath: const <int>[],
    ),
  );
}

void _emitVmPathLengthWriteBack(
  _ArtboardCtx ctx,
  int objIdx,
  int tk,
  List<int> path,
) {
  final List<int> pathObjs = tk == RiveTypeKey.shape
      ? (ctx.idx.pathsByShapeObj[objIdx] ?? const <int>[])
      : <int>[objIdx];
  if (pathObjs.length != 1) return;
  final int pObj = pathObjs.first;
  if (pObj <= 0 ||
      pObj >= ctx.sceneEnd ||
      ctx.abObjs[pObj].typeKey != RiveTypeKey.pointsPath ||
      !ctx.idx.skinByPathObj.containsKey(pObj) ||
      ctx.keyed.keyedActualVertexPaths.contains(pObj)) {
    return;
  }
  final int pShapeObj = tk == RiveTypeKey.shape
      ? objIdx
      : ctx.abObjs[pObj].u32(RivePropKey.parentId, 0);
  _ensureSceneObjAncestors(ctx, pShapeObj);
  final int? gid = ctx.geomIdByObjIdx[pObj] ??
      _buildGeometryForPathObj(ctx, pObj, allowHidden: true);
  if (gid == null) return;
  ctx.doc.dataBindings.add(
    IrDataBind(
      compositionIndex: ctx.compIdx,
      targetKind: DataBindTargetKind.vmPathLength,
      targetId: (path[0] << 8) | (path[1] & 0xFF),
      targetSubId: gid,
      sourcePath: const <int>[],
    ),
  );
}

void _emitCustomPropNumberWriteBack(
  _ArtboardCtx ctx,
  int objIdx,
  List<int> path,
  int convId,
  List<IrDataBind> derivedVmRangeBinds,
) {
  if (convId < 0) {
    ctx.vmWriteBackByCustomPropObj[objIdx] = (path[0], path[1]);
    return;
  }
  if (convId >= ctx.converters.length) return;
  final _RiveConverterInfo c = ctx.converters[convId];
  final int destPacked = (path[0] << 8) | (path[1] & 0xFF);
  if (c.typeKey == 536 &&
      c.valuePath != null &&
      c.valuePath!.length >= 2 &&
      c.formulaOp == 1 &&
      c.formulaConst != null) {
    ctx.doc.dataBindings.add(
      IrDataBind(
        compositionIndex: ctx.compIdx,
        targetKind: DataBindTargetKind.vmNumber,
        targetId: destPacked,
        sourcePath: c.valuePath!,
        converterKind: DataBindConverterKind.subtractConst,
        converterParam: c.formulaConst!,
      ),
    );
    return;
  }
  if (c.typeKey == 499) {
    _emitCustomPropGroupRangeWriteBack(ctx, c, destPacked, derivedVmRangeBinds);
  }
}

void _emitCustomPropGroupRangeWriteBack(
  _ArtboardCtx ctx,
  _RiveConverterInfo c,
  int destPacked,
  List<IrDataBind> derivedVmRangeBinds,
) {
  List<int>? addPath;
  double maxIn = 100.0;
  List<int>? maxOutPath;
  for (final int childCid in c.childConverterIds) {
    if (childCid < 0 || childCid >= ctx.converters.length) continue;
    final _RiveConverterInfo cc = ctx.converters[childCid];
    if (cc.valuePath == null || cc.valuePath!.length < 2) continue;
    if (cc.typeKey == 500) {
      addPath = cc.valuePath;
    } else if (cc.typeKey == 519) {
      maxIn = cc.rangeMaxIn;
      maxOutPath = cc.valuePath;
    }
  }
  if (addPath == null || maxOutPath == null) return;
  derivedVmRangeBinds.add(
    IrDataBind(
      compositionIndex: ctx.compIdx,
      targetKind: DataBindTargetKind.vmNumber,
      targetId: destPacked,
      targetSubId: (maxOutPath[0] << 8) | (maxOutPath[1] & 0xFF),
      sourcePath: addPath,
      converterKind: DataBindConverterKind.rangeMapToVm,
      converterParam: maxIn,
    ),
  );
}

void _addDataBind(
  _ArtboardCtx ctx,
  DataBindTargetKind targetKind,
  int targetId,
  List<int> path,
  _ResolvedConverter conv, {
  int targetSubId = kNoResourceId,
}) {
  ctx.doc.dataBindings.add(
    IrDataBind(
      compositionIndex: ctx.compIdx,
      targetKind: targetKind,
      targetId: targetId,
      targetSubId: targetSubId,
      sourcePath: path,
      converterKind: conv.kind,
      converterParam: conv.param,
      converterChain: conv.chain,
    ),
  );
}

void _emitSourceToTargetDataBind(
  _ArtboardCtx ctx, {
  required int objIdx,
  required int propKey,
  required List<int> path,
  required int convId,
}) {
  final int tk = ctx.abObjs[objIdx].typeKey;
  final _ResolvedConverter conv =
      _resolveDataBindConverter(ctx.converters, convId);
  if (tk == RiveTypeKey.artboardList && propKey == 800) {
    _emitArtboardListBind(ctx, objIdx, path, convId);
    return;
  }
  if (_tryEmitPaintOrEffectDataBind(ctx, objIdx, tk, propKey, path, conv)) {
    return;
  }
  if (_tryEmitSpecialTargetDataBind(ctx, objIdx, tk, propKey, path, conv)) {
    return;
  }
  _tryEmitNodeTransformDataBind(ctx, objIdx, tk, propKey, path, conv);
}

bool _tryEmitPaintOrEffectDataBind(
  _ArtboardCtx ctx,
  int objIdx,
  int tk,
  int propKey,
  List<int> path,
  _ResolvedConverter conv,
) {
  if (_tryEmitPaintPropDataBind(ctx, objIdx, tk, propKey, path, conv)) {
    return true;
  }
  if (tk == RiveTypeKey.trimPath) {
    return _tryEmitTrimDataBind(ctx, objIdx, propKey, path, conv);
  }
  if (tk == RiveTypeKey.gradientStop) {
    return _tryEmitGradientStopDataBind(ctx, objIdx, propKey, path, conv);
  }
  if (tk == RiveTypeKey.linearGradient || tk == RiveTypeKey.radialGradient) {
    return _tryEmitGradientCoordDataBind(ctx, objIdx, propKey, path, conv);
  }
  return false;
}

bool _tryEmitPaintPropDataBind(
  _ArtboardCtx ctx,
  int objIdx,
  int tk,
  int propKey,
  List<int> path,
  _ResolvedConverter conv,
) {
  if (tk == RiveTypeKey.solidColor && propKey == RivePropKey.colorValue) {
    final int? pid = ctx.paintIdByObjIdx[objIdx];
    if (pid != null) {
      _addDataBind(ctx, DataBindTargetKind.paintColor, pid, path, conv);
    }
    return true;
  }
  if (_isPaintOrMutatorType(tk) && _isPaintOpacityProp(propKey)) {
    final int? pid = ctx.paintIdByObjIdx[objIdx];
    if (pid != null) {
      _addDataBind(
        ctx,
        DataBindTargetKind.paintOpacity,
        pid,
        path,
        _resolvePaintVisConverter(propKey, conv),
      );
    }
    return true;
  }
  if (tk == RiveTypeKey.stroke && propKey == RivePropKey.thickness) {
    final int? pid = ctx.paintIdByObjIdx[objIdx];
    if (pid != null) {
      _addDataBind(ctx, DataBindTargetKind.strokeThickness, pid, path, conv);
    }
    return true;
  }
  return false;
}

bool _isPaintOpacityProp(int propKey) =>
    propKey == RivePropKey.paintOpacity ||
    propKey == RivePropKey.opacity ||
    propKey == RivePropKey.paintIsVisible;

_ResolvedConverter _resolvePaintVisConverter(
  int propKey,
  _ResolvedConverter conv,
) {
  if (propKey == RivePropKey.paintIsVisible &&
      conv.kind == DataBindConverterKind.none &&
      conv.chain.isEmpty) {
    return (
      kind: DataBindConverterKind.boolToNumber,
      param: 1.0,
      chain: conv.chain,
    );
  }
  return conv;
}

bool _tryEmitGradientStopDataBind(
  _ArtboardCtx ctx,
  int objIdx,
  int propKey,
  List<int> path,
  _ResolvedConverter conv,
) {
  if (propKey != RivePropKey.stopColor && propKey != RivePropKey.stopPosition) {
    return false;
  }
  final (int sid, int stopIdx)? stopTarget = ctx.stopIndexByObjIdx[objIdx];
  if (stopTarget != null) {
    final DataBindTargetKind k = propKey == RivePropKey.stopColor
        ? DataBindTargetKind.gradientStopColor
        : DataBindTargetKind.gradientStopPos;
    _addDataBind(ctx, k, stopTarget.$1, path, conv, targetSubId: stopTarget.$2);
  }
  return true;
}

bool _isPaintOrMutatorType(int tk) =>
    tk == RiveTypeKey.fill ||
    tk == RiveTypeKey.stroke ||
    tk == RiveTypeKey.solidColor ||
    tk == RiveTypeKey.linearGradient ||
    tk == RiveTypeKey.radialGradient;

bool _tryEmitTrimDataBind(
  _ArtboardCtx ctx,
  int objIdx,
  int propKey,
  List<int> path,
  _ResolvedConverter conv,
) {
  final DataBindTargetKind? trimKind = switch (propKey) {
    RivePropKey.trimStart => DataBindTargetKind.trimStart,
    RivePropKey.trimEnd => DataBindTargetKind.trimEnd,
    RivePropKey.trimOffset => DataBindTargetKind.trimOffset,
    _ => null,
  };
  if (trimKind == null) return false;
  final int? fxId = ctx.effectIdByObjIdx[objIdx];
  if (fxId != null) _addDataBind(ctx, trimKind, fxId, path, conv);
  return true;
}

bool _tryEmitGradientCoordDataBind(
  _ArtboardCtx ctx,
  int objIdx,
  int propKey,
  List<int> path,
  _ResolvedConverter conv,
) {
  final DataBindTargetKind? gKind = switch (propKey) {
    RivePropKey.gradStartX => DataBindTargetKind.shaderGradStartX,
    RivePropKey.gradStartY => DataBindTargetKind.shaderGradStartY,
    RivePropKey.gradEndX => DataBindTargetKind.shaderGradEndX,
    RivePropKey.gradEndY => DataBindTargetKind.shaderGradEndY,
    _ => null,
  };
  if (gKind == null) return false;
  final int? sid = ctx.shaderIdByObjIdx[objIdx];
  if (sid != null) _addDataBind(ctx, gKind, sid, path, conv);
  return true;
}

bool _tryEmitSpecialTargetDataBind(
  _ArtboardCtx ctx,
  int objIdx,
  int tk,
  int propKey,
  List<int> path,
  _ResolvedConverter conv,
) {
  if (_tryEmitTextOrLayoutDataBind(ctx, objIdx, tk, propKey, path, conv)) {
    return true;
  }
  return _tryEmitConstraintOrNestedDataBind(
    ctx,
    objIdx,
    tk,
    propKey,
    path,
    conv,
  );
}

bool _tryEmitTextOrLayoutDataBind(
  _ArtboardCtx ctx,
  int objIdx,
  int tk,
  int propKey,
  List<int> path,
  _ResolvedConverter conv,
) {
  if (tk == RiveTypeKey.textValueRun && propKey == RivePropKey.textRunText) {
    final (int, int)? tr = ctx.textConfigRunByRunObj[objIdx];
    if (tr != null) {
      _addDataBind(
        ctx,
        DataBindTargetKind.textRun,
        tr.$1,
        path,
        conv,
        targetSubId: tr.$2,
      );
    }
    return true;
  }
  if (tk == RiveTypeKey.layoutComponent && propKey == RivePropKey.width) {
    _emitLayoutWidthDataBind(ctx, objIdx, path, conv);
    return true;
  }
  if (tk == RiveTypeKey.solo && propKey == RivePropKey.soloActiveComponentId) {
    for (final int nid in ctx.nodeIdsByObjIdx[objIdx] ?? const <int>[]) {
      _addDataBind(ctx, DataBindTargetKind.soloActiveChild, nid, path, conv);
    }
    return true;
  }
  return false;
}

void _emitLayoutWidthDataBind(
  _ArtboardCtx ctx,
  int objIdx,
  List<int> path,
  _ResolvedConverter conv,
) {
  final int? rectGid = ctx.layoutRectGeomIdByObjIdx[objIdx];
  if (rectGid == null) return;
  final int pObj = ctx.abObjs[objIdx].u32(RivePropKey.parentId, 0);
  final double parentW = pObj > 0 && pObj < ctx.sceneEnd
      ? ctx.abObjs[pObj].flt(RivePropKey.width, ctx.w)
      : ctx.w;
  _addDataBind(
    ctx,
    DataBindTargetKind.layoutWidth,
    rectGid,
    path,
    conv,
    targetSubId: parentW.round().clamp(1, 0xFFFE),
  );
}

bool _tryEmitConstraintOrNestedDataBind(
  _ArtboardCtx ctx,
  int objIdx,
  int tk,
  int propKey,
  List<int> path,
  _ResolvedConverter conv,
) {
  if (tk == RiveTypeKey.followPathConstraint &&
      propKey == RivePropKey.followPathDistance) {
    for (final int fpId in ctx.followPathIdsByObjIdx[objIdx] ?? const <int>[]) {
      _addDataBind(
        ctx,
        DataBindTargetKind.followPathDistance,
        fpId,
        path,
        conv,
      );
    }
    return true;
  }
  if (_isLiveConstraintType(tk) && propKey == RivePropKey.constraintStrength) {
    for (final int lcId
        in ctx.liveConstraintIdsByObjIdx[objIdx] ?? const <int>[]) {
      _addDataBind(
        ctx,
        DataBindTargetKind.constraintStrength,
        lcId,
        path,
        conv,
      );
    }
    return true;
  }
  if (tk == RiveTypeKey.nestedBool ||
      tk == RiveTypeKey.nestedNumber ||
      tk == RiveTypeKey.nestedTrigger) {
    final (int, int, bool)? niTarget = ctx.nestedInputByObjIdx[objIdx];
    if (niTarget != null) {
      _addDataBind(
        ctx,
        DataBindTargetKind.nestedInput,
        niTarget.$1,
        path,
        conv,
        targetSubId: niTarget.$2,
      );
    }
    return true;
  }
  return false;
}

void _tryEmitNodeTransformDataBind(
  _ArtboardCtx ctx,
  int objIdx,
  int tk,
  int propKey,
  List<int> path,
  _ResolvedConverter conv,
) {
  if (!_isDataBindableNodeType(tk)) return;
  final List<int>? nids = ctx.nodeIdsByObjIdx[objIdx];
  if (nids == null) return;
  final DataBindTargetKind? nKind = switch (propKey) {
    RivePropKey.scaleX => DataBindTargetKind.nodeScaleX,
    RivePropKey.scaleY => DataBindTargetKind.nodeScaleY,
    RivePropKey.x || RivePropKey.rootBoneX => DataBindTargetKind.nodePosX,
    RivePropKey.y || RivePropKey.rootBoneY => DataBindTargetKind.nodePosY,
    RivePropKey.opacity => DataBindTargetKind.nodeOpacity,
    RivePropKey.rotation => DataBindTargetKind.nodeRotation,
    RivePropKey.drawableFlags ||
    RivePropKey.paintIsVisible =>
      DataBindTargetKind.nodeVisible,
    _ => null,
  };
  if (nKind == null) return;
  for (final int nid in nids) {
    _addDataBind(ctx, nKind, nid, path, conv);
  }
}

bool _isDataBindableNodeType(int tk) => switch (tk) {
      RiveTypeKey.node ||
      RiveTypeKey.rootBone ||
      RiveTypeKey.shape ||
      RiveTypeKey.image ||
      RiveTypeKey.text ||
      RiveTypeKey.solo ||
      RiveTypeKey.layoutComponent ||
      RiveTypeKey.nestedArtboard ||
      RiveTypeKey.nestedArtboardLeaf ||
      RiveTypeKey.nestedArtboardLayout =>
        true,
      _ => false,
    };

void _emitArtboardListBind(
  _ArtboardCtx ctx,
  int objIdx,
  List<int> path,
  int convId,
) {
  final List<int>? nids = ctx.nodeIdsByObjIdx[objIdx];
  if (nids == null || nids.isEmpty) return;
  final int listVmIdx = _resolveArtboardListVmIdx(ctx, path, convId);
  final int itemCompIdx = _resolveArtboardListItemComp(ctx, listVmIdx);
  if (itemCompIdx < 0) return;
  ctx.hostedListItemComps.add(itemCompIdx);
  ctx.doc.artboardLists.add(
    IrArtboardList(
      compositionIndex: ctx.compIdx,
      hostNodeId: nids.first,
      itemCompositionIndex: itemCompIdx,
      sourcePath: path,
    ),
  );
}

int _resolveArtboardListVmIdx(_ArtboardCtx ctx, List<int> path, int convId) {
  if (convId >= 0 &&
      convId < ctx.converters.length &&
      ctx.converters[convId].typeKey == 568) {
    return ctx.converters[convId].listVmIdx;
  }
  final IrViewModelProperty? leafProp = _resolveLeafVmProperty(ctx.doc, path);
  if (leafProp != null &&
      leafProp.kind == ViewModelPropertyKind.list &&
      leafProp.refIndex < ctx.doc.viewModels.length) {
    return leafProp.refIndex;
  }
  return 0;
}

int _resolveArtboardListItemComp(_ArtboardCtx ctx, int listVmIdx) {
  final int? specialized = ctx.specializedListItemByHost[ctx.compIdx];
  if (specialized != null && specialized >= 0) return specialized;
  for (int ai = 0; ai < ctx.artboardVmIds.length; ai++) {
    if (ai != ctx.compIdx && ctx.artboardVmIds[ai] == listVmIdx) return ai;
  }
  return -1;
}
