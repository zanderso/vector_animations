// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'animation_evaluator.dart';

typedef _WorldBuffers = ({Float64List worlds, Uint8List done});

typedef _ConstraintCtx = ({
  int compIdx,
  Float64List worlds,
  Uint8List done,
  List<NodeData> nodes,
  List<EvaluatedNodeState> states,
});

extension _AnimationEvaluatorConstraints on AnimationEvaluator {
  _WorldBuffers? _ensureSkinWorldBuffers(int compIdx) {
    if (_skinWorldMatsByComp == null) _initSkinScratch();
    if (compIdx < 0 || compIdx >= _skinWorldMatsByComp!.length) return null;
    final Float64List? worlds = _skinWorldMatsByComp![compIdx];
    final Uint8List? done = _skinWorldDoneByComp![compIdx];
    if (worlds == null || done == null) return null;
    return (worlds: worlds, done: done);
  }

  _Mat2D _worldMatForNode(
    int compIdx,
    int nodeIdx,
    Float64List worlds,
    Uint8List done,
  ) {
    if (nodeIdx < 0 || nodeIdx >= done.length) return _kIdentityMat2D;
    _computeSkinNodeWorld(compIdx, nodeIdx, worlds, done);
    return _readMat2D(worlds, nodeIdx);
  }

  _Mat2D _parentWorldMat(int nodeIdx, _ConstraintCtx ctx) {
    final int pIdx = ctx.nodes[nodeIdx].parentIndex;
    if (pIdx < 0 || pIdx >= ctx.nodes.length) return _kIdentityMat2D;
    _computeSkinNodeWorld(ctx.compIdx, pIdx, ctx.worlds, ctx.done);
    return _readMat2D(ctx.worlds, pIdx);
  }

  (double, double) _worldToParentLocal(
    int nodeIdx,
    double wx,
    double wy,
    _ConstraintCtx ctx,
  ) {
    final int pIdx = ctx.nodes[nodeIdx].parentIndex;
    if (pIdx < 0 || pIdx >= ctx.nodes.length) return (wx, wy);
    _computeSkinNodeWorld(ctx.compIdx, pIdx, ctx.worlds, ctx.done);
    final (double a, double b, double c, double d, double tx, double ty) =
        _readMat2D(ctx.worlds, pIdx);
    final double det = a * d - b * c;
    if (det.abs() < 1e-8) return (wx - tx, wy - ty);
    final double invDet = 1.0 / det;
    final double dx = wx - tx;
    final double dy = wy - ty;
    return ((d * dx - c * dy) * invDet, (-b * dx + a * dy) * invDet);
  }

  void _setOwnerPosFromWorld(
    int ownerNodeIndex,
    double wx,
    double wy,
    _ConstraintCtx ctx,
  ) {
    final (double lx, double ly) =
        _worldToParentLocal(ownerNodeIndex, wx, wy, ctx);
    ctx.states[ownerNodeIndex].posX = lx;
    ctx.states[ownerNodeIndex].posY = ly;
  }

  /// Evaluates `nodePosX`/`nodePosY` DataBindings without advancing interpolator
  /// timers so live `JoystickHandle` constraints see current DataBound handle
  /// positions at `t=0` and on the exact tick a ViewModel property mutates.
  void _peekJoystickHandleDataBindings(int compIdx) {
    final ViewModelRuntime? vm = viewModelRuntime;
    if (vm == null || !_hasJoystickHandleConstraint(compIdx)) return;
    final LiveViewModelInstance? ctx =
        vmContext ?? vm.defaultInstanceForComposition(compIdx);
    final List<DataBindData> dbs = animation.data.dataBindings;
    final List<EvaluatedNodeState> states = nodeStatesByComp[compIdx];
    for (int dbIdx = 0; dbIdx < dbs.length; dbIdx++) {
      final DataBindData db = dbs[dbIdx];
      if (db.compositionIndex != compIdx || db.targetId >= states.length) {
        continue;
      }
      if (db.targetKind != DataBindTargetKind.nodePosX &&
          db.targetKind != DataBindTargetKind.nodePosY) {
        continue;
      }
      final double v = _peekDataBindNumber(vm, db, dbIdx, ctx);
      if (db.targetKind == DataBindTargetKind.nodePosX) {
        states[db.targetId].posX = v;
      } else {
        states[db.targetId].posY = v;
      }
    }
  }

  bool _hasJoystickHandleConstraint(int compIdx) {
    for (final LiveConstraintData lc in animation.data.liveConstraints) {
      if (lc.kind == LiveConstraintKind.joystickHandle &&
          lc.compositionIndex == compIdx) {
        return true;
      }
    }
    return false;
  }

  double _peekDataBindNumber(
    ViewModelRuntime vm,
    DataBindData db,
    int dbIdx,
    LiveViewModelInstance? ctx,
  ) {
    if (db.converterChain.isNotEmpty) {
      return vm.evalNumberBinding(
        db,
        context: ctx,
        interpolatorForStep: (int si, double initVal) =>
            _dbInterpolators[(dbIdx << 8) | (si & 0xFF)] ??
            DataBindInterpolatorState(initVal),
      );
    }
    final double raw = vm.evalNumberBinding(db, context: ctx);
    if (db.converterKind == DataBindConverterKind.interpolate ||
        db.converterKind == DataBindConverterKind.interpolateToStringInt) {
      final DataBindInterpolatorState? st = _dbInterpolators[dbIdx << 8];
      return st != null ? st.currentValue : raw;
    }
    return raw;
  }

  _ConstraintCtx? _buildConstraintCtx(int compIdx) {
    final _WorldBuffers? buf = _ensureSkinWorldBuffers(compIdx);
    if (buf == null) return null;
    return (
      compIdx: compIdx,
      worlds: buf.worlds,
      done: buf.done,
      nodes: animation.data.compositions[compIdx].nodes,
      states: nodeStatesByComp[compIdx],
    );
  }

  void _updateLiveJoystickHandles(int compIdx, StateMachineRunner sm) {
    final List<LiveConstraintData> lcs = animation.data.liveConstraints;
    if (lcs.isEmpty) return;
    final _WorldBuffers? buf = _ensureSkinWorldBuffers(compIdx);
    if (buf == null) return;
    bool computed = false;
    for (final LiveConstraintData lc in lcs) {
      if (lc.kind != LiveConstraintKind.joystickHandle ||
          lc.compositionIndex != compIdx ||
          lc.secondaryNodeIndex != sm.stateMachineIndex ||
          lc.ownerNodeIndex >= buf.done.length) {
        continue;
      }
      if (!computed) {
        buf.done.fillRange(0, buf.done.length, 0);
        computed = true;
      }
      _computeSkinNodeWorld(compIdx, lc.ownerNodeIndex, buf.worlds, buf.done);
      _applyJoystickHandleInputs(lc, buf.worlds, sm);
    }
  }

  void _resetLiveConstraintTargetsToStatic(int compIdx) {
    final List<LiveConstraintData> lcs = animation.data.liveConstraints;
    if (lcs.isEmpty) return;
    final List<NodeData> nodes = animation.data.compositions[compIdx].nodes;
    final List<EvaluatedNodeState> states = nodeStatesByComp[compIdx];
    for (final LiveConstraintData lc in lcs) {
      if (lc.compositionIndex != compIdx) continue;
      if (lc.kind == LiveConstraintKind.ik) {
        _resetIkConstraintTargets(lc, nodes, states);
        continue;
      }
      if ((lc.flags & 4) != 0 && _alignedNodePositions.isEmpty) continue;
      if (lc.ownerNodeIndex >= nodes.length) continue;
      _resetStandardConstraintTarget(
        lc.kind,
        nodes[lc.ownerNodeIndex].transform,
        states[lc.ownerNodeIndex],
      );
    }
  }

  void _evaluateInverseLocalConstraints(int compIdx) {
    final List<LiveConstraintData> lcs = animation.data.liveConstraints;
    if (lcs.isEmpty) return;
    final List<EvaluatedNodeState> states = nodeStatesByComp[compIdx];
    if (states.isEmpty) return;
    for (final LiveConstraintData lc in lcs) {
      if (lc.compositionIndex != compIdx ||
          lc.kind != LiveConstraintKind.inverseLocal) {
        continue;
      }
      if (lc.ownerNodeIndex >= states.length ||
          lc.targetNodeIndex >= states.length) {
        continue;
      }
      final _Mat2D local =
          _nodeStateEffectiveLocalAffine(states[lc.targetNodeIndex]);
      final _Mat2D? inv = _invert2D(local);
      if (inv == null) continue;
      final Float32List out = states[lc.ownerNodeIndex].affineScratch;
      out[0] = inv.$1;
      out[1] = inv.$2;
      out[2] = inv.$3;
      out[3] = inv.$4;
      out[4] = inv.$5;
      out[5] = inv.$6;
      states[lc.ownerNodeIndex].affineMatrix = out;
    }
  }

  void _evaluateLiveConstraints(int compIdx) {
    final List<LiveConstraintData> lcs = animation.data.liveConstraints;
    if (lcs.isEmpty) return;
    final _ConstraintCtx? ctx = _buildConstraintCtx(compIdx);
    if (ctx == null) return;
    for (int lcIdx = 0; lcIdx < lcs.length; lcIdx++) {
      final LiveConstraintData lc = lcs[lcIdx];
      if (lc.compositionIndex != compIdx ||
          lc.kind == LiveConstraintKind.joystickHandle ||
          lc.kind == LiveConstraintKind.inverseLocal ||
          lc.ownerNodeIndex >= ctx.nodes.length ||
          lc.targetNodeIndex >= ctx.nodes.length) {
        continue;
      }
      final double liveStr = _resolveConstraintStrength(lc, lcIdx);
      if (liveStr.abs() <= 1e-4) continue;
      ctx.done.fillRange(0, ctx.done.length, 0);
      _computeSkinNodeWorld(compIdx, lc.ownerNodeIndex, ctx.worlds, ctx.done);
      _computeSkinNodeWorld(compIdx, lc.targetNodeIndex, ctx.worlds, ctx.done);
      _dispatchLiveConstraint(lc, liveStr, ctx);
    }
  }

  double _resolveConstraintStrength(LiveConstraintData lc, int lcIdx) {
    final Float32List? liveStrengths = _liveConstraintStrengths;
    if (liveStrengths != null && lcIdx < liveStrengths.length) {
      return liveStrengths[lcIdx];
    }
    return lc.kind == LiveConstraintKind.distance ? lc.param1 : lc.param0;
  }

  void _dispatchLiveConstraint(
    LiveConstraintData lc,
    double strength,
    _ConstraintCtx ctx,
  ) {
    if (lc.kind != LiveConstraintKind.ik &&
        (lc.flags & 4) != 0 &&
        _alignedNodePositions.isEmpty) {
      return;
    }
    switch (lc.kind) {
      case LiveConstraintKind.translation:
        _solveTranslationConstraint(lc, strength, ctx);
      case LiveConstraintKind.rotation:
        _solveRotationConstraint(lc, strength, ctx);
      case LiveConstraintKind.scale:
        _solveScaleConstraint(lc, strength, ctx);
      case LiveConstraintKind.transform:
        _solveTransformConstraint(lc, strength, ctx);
      case LiveConstraintKind.distance:
        _solveDistanceConstraint(lc, strength, ctx);
      case LiveConstraintKind.ik:
        _solveIkConstraint(lc, strength, ctx);
      case LiveConstraintKind.joystickHandle || LiveConstraintKind.inverseLocal:
        break;
    }
  }

  void _solveTranslationConstraint(
    LiveConstraintData lc,
    double strength,
    _ConstraintCtx ctx,
  ) {
    final _ConstraintSpaceFlags fl = _constraintSpaceFlags(lc.flags);
    final int oo = lc.ownerNodeIndex * 6;
    final double ax = ctx.worlds[oo + 4];
    final double ay = ctx.worlds[oo + 5];
    final double sx = fl.srcLocal
        ? ctx.states[lc.targetNodeIndex].posX
        : ctx.worlds[lc.targetNodeIndex * 6 + 4];
    final double sy = fl.srcLocal
        ? ctx.states[lc.targetNodeIndex].posY
        : ctx.worlds[lc.targetNodeIndex * 6 + 5];
    final double baseX = fl.destLocal ? ctx.states[lc.ownerNodeIndex].posX : ax;
    final double baseY = fl.destLocal ? ctx.states[lc.ownerNodeIndex].posY : ay;
    double bx = _copyTranslateAxis(
      sx,
      lc.param1,
      baseX,
      (copy: fl.copyX, useOffset: fl.useOffset, clampFlags: lc.clampFlags),
    );
    double by = _copyTranslateAxis(
      sy,
      lc.param2,
      baseY,
      (copy: fl.copyY, useOffset: fl.useOffset, clampFlags: lc.clampFlags),
    );
    if (fl.destLocal) {
      (bx, by) =
          _transformPoint2D(_parentWorldMat(lc.ownerNodeIndex, ctx), bx, by);
    }
    if (lc.clampFlags != 0) {
      (bx, by) = _clampTranslationTarget(lc, bx, by, ctx);
    }
    _setOwnerPosFromWorld(
      lc.ownerNodeIndex,
      ax + (bx - ax) * strength,
      ay + (by - ay) * strength,
      ctx,
    );
  }

  (double, double) _clampTranslationTarget(
    LiveConstraintData lc,
    double bx,
    double by,
    _ConstraintCtx ctx,
  ) {
    final bool minMaxLocal = (lc.clampFlags & 16) != 0;
    if (minMaxLocal) {
      (bx, by) = _worldToParentLocal(lc.ownerNodeIndex, bx, by, ctx);
    }
    if ((lc.clampFlags & 2) != 0 && bx > lc.maxX) bx = lc.maxX;
    if ((lc.clampFlags & 1) != 0 && bx < lc.minX) bx = lc.minX;
    if ((lc.clampFlags & 8) != 0 && by > lc.maxY) by = lc.maxY;
    if ((lc.clampFlags & 4) != 0 && by < lc.minY) by = lc.minY;
    if (minMaxLocal) {
      (bx, by) =
          _transformPoint2D(_parentWorldMat(lc.ownerNodeIndex, ctx), bx, by);
    }
    return (bx, by);
  }

  void _solveRotationConstraint(
    LiveConstraintData lc,
    double strength,
    _ConstraintCtx ctx,
  ) {
    final _ConstraintSpaceFlags fl = _constraintSpaceFlags(lc.flags);
    final int oo = lc.ownerNodeIndex * 6;
    final double curWorld = math.atan2(ctx.worlds[oo + 1], ctx.worlds[oo]);
    final double srcAngle = fl.srcLocal
        ? ctx.states[lc.targetNodeIndex].rotation
        : math.atan2(
            ctx.worlds[lc.targetNodeIndex * 6 + 1],
            ctx.worlds[lc.targetNodeIndex * 6],
          );
    double rotB;
    if (!fl.copyX) {
      rotB = fl.destLocal ? 0.0 : curWorld;
    } else {
      rotB = srcAngle * lc.param1;
      if (fl.useOffset) {
        rotB +=
            fl.destLocal ? ctx.states[lc.ownerNodeIndex].rotation : curWorld;
      }
    }
    if (fl.destLocal) {
      rotB = _localRotToWorld(_parentWorldMat(lc.ownerNodeIndex, ctx), rotB);
    }
    if (lc.clampFlags != 0) {
      rotB = _clampRotationTarget(lc, rotB, ctx);
    }
    final double delta = _wrapAngle(curWorld, rotB) * strength;
    ctx.states[lc.ownerNodeIndex].rotation += delta;
  }

  double _clampRotationTarget(
    LiveConstraintData lc,
    double rotB,
    _ConstraintCtx ctx,
  ) {
    final bool minMaxLocal = (lc.clampFlags & 16) != 0;
    if (minMaxLocal) {
      final _Mat2D? invP = _invert2D(_parentWorldMat(lc.ownerNodeIndex, ctx));
      if (invP != null) {
        final _Mat2D local = _mul2D(invP, _rotMat2D(rotB));
        rotB = math.atan2(local.$2, local.$1);
      }
    }
    if ((lc.clampFlags & 2) != 0 && rotB > lc.maxX) rotB = lc.maxX;
    if ((lc.clampFlags & 1) != 0 && rotB < lc.minX) rotB = lc.minX;
    if (minMaxLocal) {
      rotB = _localRotToWorld(_parentWorldMat(lc.ownerNodeIndex, ctx), rotB);
    }
    return rotB;
  }

  void _solveScaleConstraint(
    LiveConstraintData lc,
    double strength,
    _ConstraintCtx ctx,
  ) {
    final _ConstraintSpaceFlags fl = _constraintSpaceFlags(lc.flags);
    final _Decomposed2D compA =
        _decompose2D(_readMat2D(ctx.worlds, lc.ownerNodeIndex));
    final _Decomposed2D? compT = fl.srcLocal
        ? null
        : _decompose2D(_readMat2D(ctx.worlds, lc.targetNodeIndex));
    final double srcSx = compT?.sx ?? ctx.states[lc.targetNodeIndex].scaleX;
    final double srcSy = compT?.sy ?? ctx.states[lc.targetNodeIndex].scaleY;
    double sxB = fl.copyX
        ? (srcSx *
            lc.param1 *
            (fl.useOffset ? ctx.states[lc.ownerNodeIndex].scaleX : 1.0))
        : (fl.destLocal ? 1.0 : compA.sx);
    double syB = fl.copyY
        ? (srcSy *
            lc.param2 *
            (fl.useOffset ? ctx.states[lc.ownerNodeIndex].scaleY : 1.0))
        : (fl.destLocal ? 1.0 : compA.sy);
    if (fl.destLocal) {
      (sxB, syB) = _localScaleToWorld(
        _parentWorldMat(lc.ownerNodeIndex, ctx),
        sxB,
        syB,
        ctx.states[lc.ownerNodeIndex].rotation,
      );
    }
    if (lc.clampFlags != 0) {
      (sxB, syB) = _clampScaleTarget(lc, compA, (sxB, syB), ctx);
    }
    final (double resSx, double resSy) = _worldScaleToParentLocal(
      lc.ownerNodeIndex,
      compA,
      (
        compA.sx + (sxB - compA.sx) * strength,
        compA.sy + (syB - compA.sy) * strength
      ),
      ctx,
    );
    ctx.states[lc.ownerNodeIndex].scaleX = resSx;
    ctx.states[lc.ownerNodeIndex].scaleY = resSy;
  }

  (double, double) _worldScaleToParentLocal(
    int ownerNodeIndex,
    _Decomposed2D compA,
    (double, double) worldScale,
    _ConstraintCtx ctx,
  ) {
    final _Mat2D? invP = _invert2D(_parentWorldMat(ownerNodeIndex, ctx));
    if (invP == null) return worldScale;
    final _Mat2D composed = _compose2D((
      x: compA.x,
      y: compA.y,
      sx: worldScale.$1,
      sy: worldScale.$2,
      rot: compA.rot,
      skew: compA.skew,
    ));
    final _Decomposed2D compL = _decompose2D(_mul2D(invP, composed));
    return (compL.sx, compL.sy);
  }

  (double, double) _clampScaleTarget(
    LiveConstraintData lc,
    _Decomposed2D compA,
    (double, double) scale,
    _ConstraintCtx ctx,
  ) {
    double sxB = scale.$1;
    double syB = scale.$2;
    final bool minMaxLocal = (lc.clampFlags & 16) != 0;
    if (minMaxLocal) {
      (sxB, syB) =
          _worldScaleToParentLocal(lc.ownerNodeIndex, compA, (sxB, syB), ctx);
    }
    if ((lc.clampFlags & 2) != 0 && sxB > lc.maxX) sxB = lc.maxX;
    if ((lc.clampFlags & 1) != 0 && sxB < lc.minX) sxB = lc.minX;
    if ((lc.clampFlags & 8) != 0 && syB > lc.maxY) syB = lc.maxY;
    if ((lc.clampFlags & 4) != 0 && syB < lc.minY) syB = lc.minY;
    if (minMaxLocal) {
      (sxB, syB) = _localScaleToWorld(
        _parentWorldMat(lc.ownerNodeIndex, ctx),
        sxB,
        syB,
        0.0,
      );
    }
    return (sxB, syB);
  }

  void _solveTransformConstraint(
    LiveConstraintData lc,
    double strength,
    _ConstraintCtx ctx,
  ) {
    final bool destLocal = (lc.flags & 2) != 0;
    final bool srcLocal = (lc.flags & 8) != 0;
    _Mat2D targetMat = _readMat2D(ctx.worlds, lc.targetNodeIndex);
    if (lc.param1 != 0.0 || lc.param2 != 0.0) {
      targetMat = (
        targetMat.$1,
        targetMat.$2,
        targetMat.$3,
        targetMat.$4,
        targetMat.$5 + targetMat.$1 * lc.param1 + targetMat.$3 * lc.param2,
        targetMat.$6 + targetMat.$2 * lc.param1 + targetMat.$4 * lc.param2,
      );
    }
    if (srcLocal) {
      final _Mat2D? invTp = _invert2D(_parentWorldMat(lc.targetNodeIndex, ctx));
      if (invTp != null) targetMat = _mul2D(invTp, targetMat);
    }
    final _Mat2D ownerParent = _parentWorldMat(lc.ownerNodeIndex, ctx);
    if (destLocal) {
      targetMat = _mul2D(ownerParent, targetMat);
    }
    final _Decomposed2D compA =
        _decompose2D(_readMat2D(ctx.worlds, lc.ownerNodeIndex));
    final _Decomposed2D compB = _decompose2D(targetMat);
    final double ti = 1.0 - strength;
    final _Decomposed2D blended = (
      x: compA.x * ti + compB.x * strength,
      y: compA.y * ti + compB.y * strength,
      sx: compA.sx * ti + compB.sx * strength,
      sy: compA.sy * ti + compB.sy * strength,
      rot: compA.rot + _wrapAngle(compA.rot, compB.rot) * strength,
      skew: compA.skew * ti + compB.skew * strength,
    );
    final _Mat2D? invOp = _invert2D(ownerParent);
    final _Decomposed2D outComp = invOp != null
        ? _decompose2D(_mul2D(invOp, _compose2D(blended)))
        : blended;
    ctx.states[lc.ownerNodeIndex]
      ..posX = outComp.x
      ..posY = outComp.y
      ..scaleX = outComp.sx
      ..scaleY = outComp.sy
      ..rotation = outComp.rot
      ..skew = outComp.skew;
  }

  void _solveDistanceConstraint(
    LiveConstraintData lc,
    double strength,
    _ConstraintCtx ctx,
  ) {
    final double desiredD = lc.param0;
    final int mode = lc.flags & 3;
    final bool destLocal = (lc.flags & 8) != 0;
    final bool srcLocal = (lc.flags & 16) != 0;
    final double ox = destLocal
        ? ctx.states[lc.ownerNodeIndex].posX
        : ctx.worlds[lc.ownerNodeIndex * 6 + 4];
    final double oy = destLocal
        ? ctx.states[lc.ownerNodeIndex].posY
        : ctx.worlds[lc.ownerNodeIndex * 6 + 5];
    final double tx = srcLocal
        ? ctx.states[lc.targetNodeIndex].posX
        : ctx.worlds[lc.targetNodeIndex * 6 + 4];
    final double ty = srcLocal
        ? ctx.states[lc.targetNodeIndex].posY
        : ctx.worlds[lc.targetNodeIndex * 6 + 5];
    final double dx = ox - tx;
    final double dy = oy - ty;
    final double curD = math.sqrt(dx * dx + dy * dy);
    final double nextD = switch (mode) {
      0 => curD > desiredD ? desiredD : curD,
      1 => curD < desiredD ? desiredD : curD,
      2 => desiredD,
      _ => curD,
    };
    if ((nextD - curD).abs() <= 1e-4) return;
    final double ux = curD > 1e-5 ? dx / curD : 1.0;
    final double uy = curD > 1e-5 ? dy / curD : 0.0;
    final double nx = ox + ((tx + ux * nextD) - ox) * strength;
    final double ny = oy + ((ty + uy * nextD) - oy) * strength;
    if (destLocal) {
      ctx.states[lc.ownerNodeIndex].posX = nx;
      ctx.states[lc.ownerNodeIndex].posY = ny;
    } else {
      _setOwnerPosFromWorld(lc.ownerNodeIndex, nx, ny, ctx);
    }
  }

  void _solveIkConstraint(
    LiveConstraintData lc,
    double strength,
    _ConstraintCtx ctx,
  ) {
    final int to = lc.targetNodeIndex * 6;
    final (double, double) targetWorld =
        (ctx.worlds[to + 4], ctx.worlds[to + 5]);
    final int parentBoneCount = lc.param1.round();

    if (parentBoneCount >= 2 &&
        _trySolveCcdIk(lc, strength, targetWorld, ctx)) {
      return;
    }
    if (lc.secondaryNodeIndex != kNoResourceId &&
        lc.secondaryNodeIndex < ctx.nodes.length) {
      final bool invert = (lc.flags & 1) != 0;
      final int b1 = lc.secondaryNodeIndex;
      final int b2 = lc.ownerNodeIndex;
      final (double twx, double twy) = targetWorld;
      _computeSkinNodeWorld(ctx.compIdx, b1, ctx.worlds, ctx.done);
      final (double pAx, double pAy) = _worldToParentLocal(
        b1,
        ctx.worlds[b1 * 6 + 4],
        ctx.worlds[b1 * 6 + 5],
        ctx,
      );
      final (double pCx, double pCy) = _worldToParentLocal(
        b1,
        ctx.worlds[b2 * 6 + 4],
        ctx.worlds[b2 * 6 + 5],
        ctx,
      );
      final double b2Len = ctx.states[b2].boneLength;
      final int b2o = b2 * 6;
      final (double pBx, double pBy) = _worldToParentLocal(
        b1,
        ctx.worlds[b2o] * b2Len + ctx.worlds[b2o + 4],
        ctx.worlds[b2o + 1] * b2Len + ctx.worlds[b2o + 5],
        ctx,
      );
      final (double pBTx, double pBTy) = _worldToParentLocal(b1, twx, twy, ctx);
      final double b1Len =
          math.sqrt((pCx - pAx) * (pCx - pAx) + (pCy - pAy) * (pCy - pAy));
      final double b2Eff =
          math.sqrt((pBx - pCx) * (pBx - pCx) + (pBy - pCy) * (pBy - pCy));
      final double d =
          math.sqrt((pBTx - pAx) * (pBTx - pAx) + (pBTy - pAy) * (pBTy - pAy));
      if (b1Len <= 1e-4 || b2Eff <= 1e-4 || d <= 1e-4) return;
      final double targetAngle = math.atan2(pBTy - pAy, pBTx - pAx);
      final double cosA =
          ((b1Len * b1Len + d * d - b2Eff * b2Eff) / (2.0 * b1Len * d))
              .clamp(-1.0, 1.0);
      final double angleA = math.acos(cosA);
      final double r1 =
          invert ? (targetAngle - angleA) : (targetAngle + angleA);
      final double cur1 = ctx.states[b1].rotation;
      ctx.states[b1].rotation = cur1 + _wrapAngle(cur1, r1) * strength;
      _recomputeWorld(b2, ctx);
      final (double t2x, double t2y) = _worldToParentLocal(b2, twx, twy, ctx);
      final double r2 =
          math.atan2(t2y - ctx.states[b2].posY, t2x - ctx.states[b2].posX);
      final double cur2 = ctx.states[b2].rotation;
      ctx.states[b2].rotation = cur2 + _wrapAngle(cur2, r2) * strength;
      return;
    }
    final int b1 = lc.ownerNodeIndex;
    final (double tx, double ty) =
        _worldToParentLocal(b1, targetWorld.$1, targetWorld.$2, ctx);
    final double dx = tx - ctx.states[b1].posX;
    final double dy = ty - ctx.states[b1].posY;
    if (dx * dx + dy * dy <= 1e-6) return;
    final double curRot = ctx.states[b1].rotation;
    ctx.states[b1].rotation =
        curRot + _wrapAngle(curRot, math.atan2(dy, dx)) * strength;
  }

  bool _trySolveCcdIk(
    LiveConstraintData lc,
    double strength,
    (double, double) targetWorld,
    _ConstraintCtx ctx,
  ) {
    final int parentBoneCount = lc.param1.round();
    final List<int> revChain = <int>[lc.ownerNodeIndex];
    int cur = ctx.nodes[lc.ownerNodeIndex].parentIndex;
    for (int step = 0;
        step < parentBoneCount && cur >= 0 && cur < ctx.nodes.length;
        step++) {
      revChain.add(cur);
      cur = ctx.nodes[cur].parentIndex;
    }
    if (revChain.length <= 2) return false;
    final List<int> chain = revChain.reversed.toList(growable: false);
    final int tipNode = chain.last;
    final double tipLen = ctx.states[tipNode].boneLength;
    final Float64List origRots = Float64List(chain.length);
    for (int i = 0; i < chain.length; i++) {
      origRots[i] = ctx.states[chain[i]].rotation;
    }
    _recomputeWorld(tipNode, ctx);
    final int ro = chain.first * 6;
    final int tipO = tipNode * 6;
    final double rwx = ctx.worlds[ro + 4];
    final double rwy = ctx.worlds[ro + 5];
    final double initEx = ctx.worlds[tipO] * tipLen + ctx.worlds[tipO + 4];
    final double initEy = ctx.worlds[tipO + 1] * tipLen + ctx.worlds[tipO + 5];
    final double cross = (initEx - rwx) * (targetWorld.$2 - rwy) -
        (initEy - rwy) * (targetWorld.$1 - rwx);
    if (cross.abs() < 1e-3) {
      final double nudge = (lc.flags & 1) != 0 ? -0.15 : 0.15;
      for (int i = 1; i < chain.length; i++) {
        ctx.states[chain[i]].rotation += nudge;
      }
    }
    _runCcdIterations(chain, tipLen, targetWorld, ctx);
    if ((strength - 1.0).abs() > 1e-4) {
      for (int i = 0; i < chain.length; i++) {
        final double solved = ctx.states[chain[i]].rotation;
        ctx.states[chain[i]].rotation =
            origRots[i] + _wrapAngle(origRots[i], solved) * strength;
      }
    }
    return true;
  }

  void _recomputeWorld(int nid, _ConstraintCtx ctx) {
    ctx.done.fillRange(0, ctx.done.length, 0);
    _computeSkinNodeWorld(ctx.compIdx, nid, ctx.worlds, ctx.done);
  }

  void _runCcdIterations(
    List<int> chain,
    double tipLen,
    (double, double) targetWorld,
    _ConstraintCtx ctx,
  ) {
    final int tipNode = chain.last;
    final int tipO = tipNode * 6;
    final (double twx, double twy) = targetWorld;
    const int maxIters = 12;
    for (int iter = 0; iter < maxIters; iter++) {
      _recomputeWorld(tipNode, ctx);
      final double ex0 = ctx.worlds[tipO] * tipLen + ctx.worlds[tipO + 4];
      final double ey0 = ctx.worlds[tipO + 1] * tipLen + ctx.worlds[tipO + 5];
      if ((twx - ex0) * (twx - ex0) + (twy - ey0) * (twy - ey0) < 1e-6) break;
      for (int bi = chain.length - 1; bi >= 0; bi--) {
        _recomputeWorld(tipNode, ctx);
        final int bNode = chain[bi];
        final int bo = bNode * 6;
        final double jx = ctx.worlds[bo + 4];
        final double jy = ctx.worlds[bo + 5];
        final double ex = ctx.worlds[tipO] * tipLen + ctx.worlds[tipO + 4];
        final double ey = ctx.worlds[tipO + 1] * tipLen + ctx.worlds[tipO + 5];
        final double edx = ex - jx;
        final double edy = ey - jy;
        final double tdx = twx - jx;
        final double tdy = twy - jy;
        if (edx * edx + edy * edy < 1e-8 || tdx * tdx + tdy * tdy < 1e-8) {
          continue;
        }
        double delta = _wrapAngle(math.atan2(edy, edx), math.atan2(tdy, tdx));
        final double det = ctx.worlds[bo] * ctx.worlds[bo + 3] -
            ctx.worlds[bo + 1] * ctx.worlds[bo + 2];
        if (det < 0.0) delta = -delta;
        ctx.states[bNode].rotation += delta;
      }
    }
  }

  void _initSkinScratch() {
    final List<GeometrySkinData> skins = animation.data.skins;
    _skinOutCoords = List<Float32List>.generate(
      skins.length,
      (int i) => Float32List(skins[i].baseCoords.length),
      growable: false,
    );
    final int numComps = animation.data.compositions.length;
    final List<bool> compHasSkin = List<bool>.filled(numComps, false);
    int maxTendons = 1;
    for (final GeometrySkinData s in skins) {
      if (s.compositionIndex < numComps) compHasSkin[s.compositionIndex] = true;
      if (s.tendonBoneNodeIndices.length > maxTendons) {
        maxTendons = s.tendonBoneNodeIndices.length;
      }
    }
    for (final FollowPathConstraintData fp in animation.data.followPaths) {
      if (fp.compositionIndex < numComps) {
        compHasSkin[fp.compositionIndex] = true;
      }
    }
    for (final LiveConstraintData lc in animation.data.liveConstraints) {
      if (lc.compositionIndex < numComps) {
        compHasSkin[lc.compositionIndex] = true;
      }
    }
    _skinWorldMatsByComp = List<Float64List?>.generate(
      numComps,
      (int ci) => compHasSkin[ci]
          ? Float64List(animation.data.compositions[ci].nodes.length * 6)
          : null,
      growable: false,
    );
    _skinWorldDoneByComp = List<Uint8List?>.generate(
      numComps,
      (int ci) => compHasSkin[ci]
          ? Uint8List(animation.data.compositions[ci].nodes.length)
          : null,
      growable: false,
    );
    _skinBoneMatScratch = Float64List(maxTendons * 6);
  }

  void _computeSkinNodeWorld(
    int compIdx,
    int nodeIdx,
    Float64List worlds,
    Uint8List done,
  ) {
    if (done[nodeIdx] != 0) return;
    done[nodeIdx] = 1;
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    final _Mat2D local =
        _nodeStateEffectiveLocalAffine(nodeStatesByComp[compIdx][nodeIdx]);
    final int pIdx = node.parentIndex;
    final _Mat2D world;
    if (pIdx >= 0 && pIdx < done.length) {
      _computeSkinNodeWorld(compIdx, pIdx, worlds, done);
      world = _mul2D(_readMat2D(worlds, pIdx), local);
    } else {
      world = local;
    }
    final int off = nodeIdx * 6;
    worlds[off] = world.$1;
    worlds[off + 1] = world.$2;
    worlds[off + 2] = world.$3;
    worlds[off + 3] = world.$4;
    worlds[off + 4] = world.$5;
    worlds[off + 5] = world.$6;
  }

  void _evaluateSkins({int? compFilter}) {
    final List<GeometrySkinData> skins = animation.data.skins;
    if (skins.isEmpty) return;
    if (_skinOutCoords == null) _initSkinScratch();
    final List<Uint8List?> doneByComp = _skinWorldDoneByComp!;
    for (int ci = 0; ci < doneByComp.length; ci++) {
      if (compFilter == null || ci == compFilter) {
        doneByComp[ci]?.fillRange(0, doneByComp[ci]!.length, 0);
      }
    }
    for (int si = 0; si < skins.length; si++) {
      final GeometrySkinData skin = skins[si];
      final int ci = skin.compositionIndex;
      if ((compFilter != null && ci != compFilter) ||
          skin.geometryId >= geometryCoordOverrides.length) {
        continue;
      }
      final _WorldBuffers? buf = _ensureSkinWorldBuffers(ci);
      if (buf != null) _evaluateSingleSkin(si, skin, buf);
    }
  }

  void _evaluateSingleSkin(
    int skinIndex,
    GeometrySkinData skin,
    _WorldBuffers buf,
  ) {
    final int ci = skin.compositionIndex;
    final _Mat2D invShape = (skin.shapeNodeIndex >= 0 &&
            skin.shapeNodeIndex < buf.done.length)
        ? (_invert2D(
              _worldMatForNode(ci, skin.shapeNodeIndex, buf.worlds, buf.done),
              detEps: 1e-12,
            ) ??
            _kIdentityMat2D)
        : _kIdentityMat2D;
    final Float64List boneMats = _skinBoneMatScratch!;
    _computeSkinBoneMats(skin, buf, boneMats);
    final Float32List out = _skinOutCoords![skinIndex];
    _applyLinearBlendSkinning(skin, boneMats, invShape, out);
    geometryCoordOverrides[skin.geometryId] = out;
  }

  void _computeSkinBoneMats(
    GeometrySkinData skin,
    _WorldBuffers buf,
    Float64List boneMats,
  ) {
    final int ci = skin.compositionIndex;
    final Uint16List tendonBones = skin.tendonBoneNodeIndices;
    final Float32List invBinds = skin.tendonInvBindMatrices;
    for (int t = 0; t < tendonBones.length; t++) {
      final int bNode = tendonBones[t];
      final int bo = t * 6;
      final _Mat2D invBind = (
        invBinds[bo],
        invBinds[bo + 1],
        invBinds[bo + 2],
        invBinds[bo + 3],
        invBinds[bo + 4],
        invBinds[bo + 5],
      );
      final _Mat2D m = (bNode != kNoResourceId && bNode < buf.done.length)
          ? _mul2D(
              _worldMatForNode(ci, bNode, buf.worlds, buf.done),
              invBind,
            )
          : invBind;
      boneMats[bo] = m.$1;
      boneMats[bo + 1] = m.$2;
      boneMats[bo + 2] = m.$3;
      boneMats[bo + 3] = m.$4;
      boneMats[bo + 4] = m.$5;
      boneMats[bo + 5] = m.$6;
    }
  }

  /// Evaluates live runtime [FollowPathConstraintData] bindings for [compIdx]
  /// after `_evaluateSkins()` so constrained nodes track runtime-skinned paths.
  void _evaluateFollowPaths(int compIdx) {
    final List<FollowPathConstraintData> fps = animation.data.followPaths;
    if (fps.isEmpty) return;
    final _ConstraintCtx? ctx = _buildConstraintCtx(compIdx);
    if (ctx == null) return;
    if (animation.data.skins.isEmpty) {
      ctx.done.fillRange(0, ctx.done.length, 0);
    }
    for (final FollowPathConstraintData fp in fps) {
      if (fp.compositionIndex != compIdx || fp.strength.abs() <= 1e-4) continue;
      if (fp.ownerNodeIndex >= ctx.nodes.length ||
          fp.pathGeometryId >= animation.data.geometries.length) {
        continue;
      }
      _evaluateSingleFollowPath(fp, ctx);
    }
  }

  void _evaluateSingleFollowPath(
    FollowPathConstraintData fp,
    _ConstraintCtx ctx,
  ) {
    final GeometryData geom = animation.data.geometries[fp.pathGeometryId];
    final Uint8List? verbs = geom.verbs;
    final Float32List? coords =
        geometryCoordOverrides[fp.pathGeometryId] ?? geom.coordinates;
    if (verbs == null || coords == null || verbs.isEmpty) return;

    final _Mat2D shapeMat = _worldMatForNode(
      ctx.compIdx,
      fp.pathShapeNodeIndex,
      ctx.worlds,
      ctx.done,
    );
    final ({
      List<double> ptX,
      List<double> ptY,
      List<double> cumLen,
      double totalLen,
    }) poly = _flattenWorldPolyline(verbs, coords, shapeMat);
    if (poly.ptX.length < 2) return;

    final NodeData ownerNode = ctx.nodes[fp.ownerNodeIndex];
    final EvaluatedNodeState ownerSt = ctx.states[fp.ownerNodeIndex];
    final double rawDist = ownerSt.motionPathProgress >= 0.0
        ? ownerSt.motionPathProgress
        : fp.defaultDistance;
    final ({double wx, double wy, double tanX, double tanY}) pt =
        _samplePolylineAt(poly, rawDist);

    final _Mat2D parentMat = _parentWorldMat(fp.ownerNodeIndex, ctx);
    final _Mat2D ownerWorld = _mul2D(parentMat, _ownerScaleRotAffine(ownerSt));
    final double dstX = fp.offset ? pt.wx + ownerNode.transform.posX : pt.wx;
    final double dstY = fp.offset ? pt.wy + ownerNode.transform.posY : pt.wy;
    final double outX = ownerWorld.$5 + (dstX - ownerWorld.$5) * fp.strength;
    final double outY = ownerWorld.$6 + (dstY - ownerWorld.$6) * fp.strength;
    final _Mat2D targetWorld =
        fp.orient && (pt.tanX * pt.tanX + pt.tanY * pt.tanY) > 1e-8
            ? _orientWorldMatrix(ownerWorld, pt.tanX, pt.tanY, fp.strength)
            : ownerWorld;

    final _Mat2D invParent =
        _invert2D(parentMat, detEps: 1e-12) ?? _kIdentityMat2D;
    final _Mat2D newLocal = _mul2D(
      invParent,
      (
        targetWorld.$1,
        targetWorld.$2,
        targetWorld.$3,
        targetWorld.$4,
        outX,
        outY
      ),
    );
    ownerSt.posX = newLocal.$5 +
        newLocal.$1 * ownerSt.anchorX +
        newLocal.$3 * ownerSt.anchorY;
    ownerSt.posY = newLocal.$6 +
        newLocal.$2 * ownerSt.anchorX +
        newLocal.$4 * ownerSt.anchorY;
    ownerSt.rotation = math.atan2(newLocal.$2, newLocal.$1);
    ownerSt.affineMatrix = null;

    final int oo = fp.ownerNodeIndex * 6;
    ctx.worlds[oo] = targetWorld.$1;
    ctx.worlds[oo + 1] = targetWorld.$2;
    ctx.worlds[oo + 2] = targetWorld.$3;
    ctx.worlds[oo + 3] = targetWorld.$4;
    ctx.worlds[oo + 4] = outX;
    ctx.worlds[oo + 5] = outY;
    ctx.done[fp.ownerNodeIndex] = 1;
  }
}

typedef _ConstraintSpaceFlags = ({
  bool useOffset,
  bool destLocal,
  bool srcLocal,
  bool copyX,
  bool copyY,
});

_ConstraintSpaceFlags _constraintSpaceFlags(int flags) => (
      useOffset: (flags & 1) != 0,
      destLocal: (flags & 2) != 0,
      srcLocal: (flags & 8) != 0,
      copyX: (flags & 16) == 0,
      copyY: (flags & 32) == 0,
    );

double _copyTranslateAxis(
  double src,
  double factor,
  double base,
  ({bool copy, bool useOffset, int clampFlags}) f,
) {
  if (!f.copy || (factor == 0.0 && f.clampFlags == 0)) return base;
  return src * factor + (f.useOffset ? base : 0.0);
}

void _applyJoystickHandleInputs(
  LiveConstraintData lc,
  Float64List worlds,
  StateMachineRunner sm,
) {
  final int wo = lc.ownerNodeIndex * 6;
  final double hw = lc.param2.abs() > 1e-4 ? lc.param2 : 50.0;
  final double hh = lc.param3.abs() > 1e-4 ? lc.param3 : 50.0;
  double nx = ((worlds[wo + 4] - lc.param0) / hw).clamp(-1.0, 1.0);
  double ny = ((worlds[wo + 5] - lc.param1) / hh).clamp(-1.0, 1.0);
  if ((lc.flags & 1) != 0) nx = -nx;
  if ((lc.flags & 2) != 0) ny = -ny;
  final int xInp = (lc.targetNodeIndex >> 8) & 0xFF;
  final int yInp = lc.targetNodeIndex & 0xFF;
  if (xInp != 0xFF) sm.setInputByIndex(xInp, numberValue: nx);
  if (yInp != 0xFF) sm.setInputByIndex(yInp, numberValue: ny);
}

void _resetIkConstraintTargets(
  LiveConstraintData lc,
  List<NodeData> nodes,
  List<EvaluatedNodeState> states,
) {
  if (lc.ownerNodeIndex < nodes.length) {
    states[lc.ownerNodeIndex].rotation =
        nodes[lc.ownerNodeIndex].transform.rotation;
  }
  if (lc.secondaryNodeIndex != kNoResourceId &&
      lc.secondaryNodeIndex < nodes.length) {
    states[lc.secondaryNodeIndex].rotation =
        nodes[lc.secondaryNodeIndex].transform.rotation;
  }
  final int parentBoneCount = lc.param1.round();
  if (parentBoneCount < 2 || lc.ownerNodeIndex >= nodes.length) return;
  int cur = nodes[lc.ownerNodeIndex].parentIndex;
  for (int step = 0;
      step < parentBoneCount && cur >= 0 && cur < nodes.length;
      step++) {
    states[cur].rotation = nodes[cur].transform.rotation;
    cur = nodes[cur].parentIndex;
  }
}

void _resetStandardConstraintTarget(
  LiveConstraintKind kind,
  TransformData t,
  EvaluatedNodeState st,
) {
  switch (kind) {
    case LiveConstraintKind.distance || LiveConstraintKind.translation:
      st.posX = t.posX;
      st.posY = t.posY;
    case LiveConstraintKind.rotation:
      st.rotation = t.rotation;
    case LiveConstraintKind.scale:
      st.scaleX = t.scaleX;
      st.scaleY = t.scaleY;
    case LiveConstraintKind.transform:
      st
        ..posX = t.posX
        ..posY = t.posY
        ..scaleX = t.scaleX
        ..scaleY = t.scaleY
        ..rotation = t.rotation
        ..skew = t.skew;
    case LiveConstraintKind.ik ||
          LiveConstraintKind.joystickHandle ||
          LiveConstraintKind.inverseLocal:
      break;
  }
}

double _localRotToWorld(_Mat2D parentMat, double rot) {
  final _Mat2D w = _mul2D(parentMat, _rotMat2D(rot));
  return math.atan2(w.$2, w.$1);
}

(double, double) _localScaleToWorld(
  _Mat2D parentMat,
  double sx,
  double sy,
  double rot,
) {
  final _Mat2D s =
      _compose2D((x: 0.0, y: 0.0, sx: sx, sy: sy, rot: rot, skew: 0.0));
  final _Decomposed2D compW = _decompose2D(_mul2D(parentMat, s));
  return (compW.sx, compW.sy);
}

void _applyLinearBlendSkinning(
  GeometrySkinData skin,
  Float64List boneMats,
  _Mat2D invShape,
  Float32List out,
) {
  final (
    double isa,
    double isb,
    double isc,
    double isd,
    double istx,
    double isty,
  ) = invShape;
  final Float32List baseCoords = skin.baseCoords;
  final Uint32List packedIdxs = skin.packedBoneIndices;
  final Uint32List packedVals = skin.packedWeights;
  final int tendonCount = skin.tendonBoneNodeIndices.length;
  final int pointCount = packedIdxs.length;
  const double inv255 = 1.0 / 255.0;
  for (int p = 0; p < pointCount; p++) {
    final int p2 = p * 2;
    final double x = baseCoords[p2];
    final double y = baseCoords[p2 + 1];
    final int pIdxs = packedIdxs[p];
    final int pVals = packedVals[p];
    double xx = 0.0, xy = 0.0, yx = 0.0, yy = 0.0, tx = 0.0, ty = 0.0;
    double wSum = 0.0;
    for (int k = 0; k < 4; k++) {
      final int shift = k * 8;
      final int wByte = (pVals >>> shift) & 0xFF;
      if (wByte == 0) continue;
      final int bIdx = (pIdxs >>> shift) & 0xFF;
      if (bIdx >= tendonCount) continue;
      final double w = wByte * inv255;
      final int bo = bIdx * 6;
      xx += boneMats[bo] * w;
      xy += boneMats[bo + 1] * w;
      yx += boneMats[bo + 2] * w;
      yy += boneMats[bo + 3] * w;
      tx += boneMats[bo + 4] * w;
      ty += boneMats[bo + 5] * w;
      wSum += w;
    }
    if (wSum < 1e-4) {
      out[p2] = x;
      out[p2 + 1] = y;
    } else {
      final double wx = xx * x + yx * y + tx;
      final double wy = xy * x + yy * y + ty;
      out[p2] = isa * wx + isc * wy + istx;
      out[p2 + 1] = isb * wx + isd * wy + isty;
    }
  }
}

({List<double> ptX, List<double> ptY, List<double> cumLen, double totalLen})
    _flattenWorldPolyline(
  Uint8List verbs,
  Float32List coords,
  _Mat2D shapeMat,
) {
  final List<double> ptX = <double>[];
  final List<double> ptY = <double>[];
  final List<double> cumLen = <double>[];
  double totalLen = 0.0;
  _visitWorldPath(verbs, coords, shapeMat, (double wx, double wy, bool _) {
    if (ptX.isNotEmpty) {
      final double dx = wx - ptX.last;
      final double dy = wy - ptY.last;
      final double d = math.sqrt(dx * dx + dy * dy);
      if (d <= 1e-7) return;
      totalLen += d;
    }
    ptX.add(wx);
    ptY.add(wy);
    cumLen.add(totalLen);
  });
  return (ptX: ptX, ptY: ptY, cumLen: cumLen, totalLen: totalLen);
}

({double wx, double wy, double tanX, double tanY}) _samplePolylineAt(
  ({
    List<double> ptX,
    List<double> ptY,
    List<double> cumLen,
    double totalLen
  }) poly,
  double rawDist,
) {
  final double frac = rawDist == 1.0
      ? 1.0
      : (rawDist < 0.0 || rawDist > 1.0)
          ? ((rawDist % 1.0) + 1.0) % 1.0
          : rawDist;
  final double targetDist = frac * poly.totalLen;
  int seg = 0;
  while (seg + 1 < poly.ptX.length - 1 && poly.cumLen[seg + 1] < targetDist) {
    seg++;
  }
  final double segLen = poly.cumLen[seg + 1] - poly.cumLen[seg];
  final double u = segLen > 1e-6
      ? ((targetDist - poly.cumLen[seg]) / segLen).clamp(0.0, 1.0)
      : 0.0;
  final double tanX = poly.ptX[seg + 1] - poly.ptX[seg];
  final double tanY = poly.ptY[seg + 1] - poly.ptY[seg];
  return (
    wx: poly.ptX[seg] + tanX * u,
    wy: poly.ptY[seg] + tanY * u,
    tanX: tanX,
    tanY: tanY,
  );
}

_Mat2D _ownerScaleRotAffine(EvaluatedNodeState st) {
  final double baseRot = st.rotation;
  final double cr0 = baseRot == 0.0 ? 1.0 : math.cos(baseRot);
  final double sr0 = baseRot == 0.0 ? 0.0 : math.sin(baseRot);
  final double la0 = cr0 * st.scaleX;
  final double lb0 = sr0 * st.scaleX;
  final double lc0 = -sr0 * st.scaleY;
  final double ld0 = cr0 * st.scaleY;
  final double ltx0 = st.posX - (la0 * st.anchorX + lc0 * st.anchorY);
  final double lty0 = st.posY - (lb0 * st.anchorX + ld0 * st.anchorY);
  return (la0, lb0, lc0, ld0, ltx0, lty0);
}

_Mat2D _orientWorldMatrix(
  _Mat2D ownerWorld,
  double tanX,
  double tanY,
  double strength,
) {
  final (double owa, double owb, double owc, double owd, double tx, double ty) =
      ownerWorld;
  final double wRot0 = math.atan2(owb, owa);
  final double denom = owa * owa + owb * owb;
  final double wSx = math.sqrt(denom);
  final double wSy = wSx == 0.0 ? 0.0 : (owa * owd - owc * owb) / wSx;
  final double wSkew = math.atan2(owa * owc + owb * owd, denom);
  final double targetRot = math.atan2(tanY, tanX);
  const double pi2 = math.pi * 2.0;
  double diff = (targetRot % pi2) - (wRot0 % pi2);
  if (diff > math.pi) diff -= pi2;
  if (diff < -math.pi) diff += pi2;
  final double rot = wRot0 + diff * strength;
  final double cr = math.cos(rot);
  final double sr = math.sin(rot);
  final double nwa = cr * wSx;
  final double nwb = sr * wSx;
  final double nwc = -sr * wSy + (wSkew != 0.0 ? nwa * wSkew : 0.0);
  final double nwd = cr * wSy + (wSkew != 0.0 ? nwb * wSkew : 0.0);
  return (nwa, nwb, nwc, nwd, tx, ty);
}
