// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'glsl_shader_backend.dart';

typedef _StrokeDistArgs = ({
  int gid,
  String pVar,
  String aaVar,
  String halfWidthExpr,
  int? trimFxId,
  ({String start, String end, String off}) trim,
  _DashPlan dash,
  double roundRadius,
});

typedef _NodeEmitCtx = ({
  int compIdx,
  IrComposition comp,
  List<List<int>> children,
  String parentMatVar,
  String parentOpacityExpr,
  CodecBlendMode inheritedBlend,
});

// ---------------------------------------------------------------------------
// Shared Repeater Loop Header Emitter (used by both tiled & direct modes)
// ---------------------------------------------------------------------------

({String effP, String effOp, String bodyIndent}) _emitRepeaterLoopHeader({
  required List<double> rp,
  required int uid,
  required String pVar,
  required String opExpr,
  required String indent,
  required StringBuffer buf,
}) {
  final int copies = rp[0].round().clamp(1, 32);
  final String ciVar = 'ci_$uid';
  final String repP = 'rp_$uid';
  final String repOp = 'rop_$uid';
  final String bodyIndent = '$indent  ';

  buf
    ..writeln('${indent}for (int $ciVar = 0; $ciVar < $copies; $ciVar++) {')
    ..writeln('${bodyIndent}float idx_$uid = float($ciVar) + ${_f(rp[1])};');
  final bool pureRotRep = rp[2].abs() < 1e-5 &&
      rp[3].abs() < 1e-5 &&
      rp[4].abs() < 1e-5 &&
      rp[5].abs() < 1e-5 &&
      (rp[6] - 1.0).abs() < 1e-5 &&
      (rp[7] - 1.0).abs() < 1e-5;
  if (pureRotRep) {
    buf
      ..writeln('${bodyIndent}float ra_$uid = -(${_f(rp[8])}) * idx_$uid;')
      ..writeln(
        '${bodyIndent}float rc_$uid = cos(ra_$uid), rs_$uid = sin(ra_$uid);',
      )
      ..writeln(
        '${bodyIndent}vec2 $repP = vec2(rc_$uid * $pVar.x - rs_$uid * $pVar.y, '
        'rs_$uid * $pVar.x + rc_$uid * $pVar.y);',
      );
  } else {
    buf.writeln(
      '${bodyIndent}vec2 $repP = (invAffine(trsMat(vec2(${_f(rp[2])}, ${_f(rp[3])}) * idx_$uid, '
      'vec2(${_f(rp[4])}, ${_f(rp[5])}), '
      'vec2(pow(${_f(rp[6])}, idx_$uid), pow(${_f(rp[7])}, idx_$uid)), '
      '${_f(rp[8])} * idx_$uid)) * vec3($pVar, 1.0)).xy;',
    );
  }
  buf.writeln(
    '${bodyIndent}float $repOp = ($opExpr) * mix(${_f(rp[9])}, ${_f(rp[10])}, '
    'float($ciVar) / ${_f(copies.toDouble())});',
  );
  return (effP: repP, effOp: repOp, bodyIndent: bodyIndent);
}

// ---------------------------------------------------------------------------
// Direct tree emitter (used for small scenes with < 8 drawable passes)
// ---------------------------------------------------------------------------

void _emitNode(
  int nodeIdx,
  _NodeEmitCtx ctx,
  StringBuffer buf,
  _EmitState st,
) {
  final IrNode node = ctx.comp.nodes[nodeIdx];
  if (node.isMatteSource) return;

  final int? visTrack = st.lookup(
    TrackTargetKind.node,
    ctx.compIdx,
    nodeIdx,
    AnimatedProperty.visible,
  );
  if ((!node.visible && visTrack == null) ||
      (visTrack != null && _isTrackAlwaysZero(visTrack, st))) {
    return;
  }

  final ({bool hasIn, bool hasOut}) range = _nodeFrameRangeFlags(node, st);
  final String opExpr = _nodeOpacityExpr(ctx.compIdx, nodeIdx, node, st);
  if (opExpr == '0.0' && visTrack == null) return;

  final int uid = st.nextUid();
  final String mVar = 'm_$uid';
  final String opVar = 'op_$uid';

  buf.writeln('  {');
  _emitNodeRangeAndVisOpen(node, range, visTrack, buf, st);
  buf
    ..writeln('    float $opVar = (${ctx.parentOpacityExpr}) * ($opExpr);')
    ..writeln('    if ($opVar > 0.002) {');

  _emitNodeMatrixDecl(nodeIdx, ctx, mVar, buf, st);
  final String maskExpr = _emitNodeLocalPtAndMasks(node, uid, mVar, buf, st);
  final CodecBlendMode effBlend = node.blendMode != CodecBlendMode.srcOver
      ? node.blendMode
      : ctx.inheritedBlend;
  final String childOpExpr = '($opVar * $maskExpr)';

  if (node.kind == NodeKind.shape &&
      node.geometryIds.isNotEmpty &&
      node.paintIds.isNotEmpty) {
    _emitShapeDraw(
      node,
      (
        uid: uid,
        pVar: 'p_$uid',
        aaVar: 'aa_$uid',
        opExpr: childOpExpr,
        inheritedBlend: effBlend,
        indent: '    ',
      ),
      buf,
      st,
    );
  }
  _emitPrecompSubtreeIfPresent(
      node,
      (
        uid: uid,
        compIdx: ctx.compIdx,
        mVar: mVar,
        childOpExpr: childOpExpr,
        effBlend: effBlend
      ),
      buf,
      st);
  _emitNodeChildren(
      nodeIdx,
      ctx,
      (uid: uid, mVar: mVar, childOpExpr: childOpExpr, effBlend: effBlend),
      buf,
      st);

  buf.writeln('    }');
  if (visTrack != null) buf.writeln('    }');
  if (range.hasIn || range.hasOut) buf.writeln('    }');
  buf.writeln('  }');
}

void _emitNodeRangeAndVisOpen(
  IrNode node,
  ({bool hasIn, bool hasOut}) range,
  int? visTrack,
  StringBuffer buf,
  _EmitState st,
) {
  final String fr = st.frameExpr;
  if (range.hasIn && range.hasOut) {
    buf.writeln(
      '    if ($fr >= ${_f(node.inFrame)} && $fr < ${_f(node.outFrame)}) {',
    );
  } else if (range.hasIn) {
    buf.writeln('    if ($fr >= ${_f(node.inFrame)}) {');
  } else if (range.hasOut) {
    buf.writeln('    if ($fr < ${_f(node.outFrame)}) {');
  }
  if (visTrack != null) {
    buf.writeln('    if (${_trackExpr(visTrack, st)} > 0.5) {');
  }
}

void _emitNodeMatrixDecl(
  int nodeIdx,
  _NodeEmitCtx ctx,
  String mVar,
  StringBuffer buf,
  _EmitState st,
) {
  final String localMatExpr =
      _nodeMatrixExpr(ctx.compIdx, nodeIdx, ctx.comp.nodes[nodeIdx], st);
  if (localMatExpr == 'mat3(1.0)') {
    buf.writeln('    mat3 $mVar = ${ctx.parentMatVar};');
  } else if (ctx.parentMatVar == 'mat3(1.0)') {
    buf.writeln('    mat3 $mVar = $localMatExpr;');
  } else {
    buf.writeln('    mat3 $mVar = ${ctx.parentMatVar} * ($localMatExpr);');
  }
}

String _emitNodeLocalPtAndMasks(
  IrNode node,
  int uid,
  String mVar,
  StringBuffer buf,
  _EmitState st,
) {
  if (node.kind == NodeKind.shape || node.masks.isNotEmpty) {
    final String invVar = 'inv_$uid';
    buf
      ..writeln('    mat3 $invVar = invAffine($mVar);')
      ..writeln('    vec2 p_$uid = ($invVar * vec3(pRoot, 1.0)).xy;')
      ..writeln(
        '    float aa_$uid = aaRoot * sqrt(0.5 * (dot($invVar[0].xy, $invVar[0].xy) + dot($invVar[1].xy, $invVar[1].xy)));',
      );
  }
  if (node.masks.isEmpty) return '1.0';
  final String maskVar = 'msk_$uid';
  _emitMasks(
    node.masks,
    (maskVar: maskVar, pVar: 'p_$uid', aaVar: 'aa_$uid', indent: '    '),
    buf,
    st,
  );
  return maskVar;
}

void _emitPrecompSubtreeIfPresent(
  IrNode node,
  ({
    int uid,
    int compIdx,
    String mVar,
    String childOpExpr,
    CodecBlendMode effBlend,
  }) parent,
  StringBuffer buf,
  _EmitState st,
) {
  final int? refIdx = node.precompIndex;
  if (node.kind != NodeKind.precomp ||
      refIdx == null ||
      refIdx < 0 ||
      refIdx >= st.doc.compositions.length ||
      refIdx == parent.compIdx) {
    return;
  }
  final IrComposition refComp = st.doc.compositions[refIdx];
  final ({List<List<int>> children, List<int> roots}) tree =
      _buildCompTree(refComp);
  final String savedFrameExpr = st.frameExpr;
  if (node.precompStartTime.abs() > 1e-4) {
    final String pfVar = 'pf_${parent.uid}';
    buf.writeln(
      '    float $pfVar = ($savedFrameExpr) - ${_f(node.precompStartTime)};',
    );
    st.frameExpr = pfVar;
  }
  final _NodeEmitCtx refCtx = (
    compIdx: refIdx,
    comp: refComp,
    children: tree.children,
    parentMatVar: parent.mVar,
    parentOpacityExpr: parent.childOpExpr,
    inheritedBlend: parent.effBlend,
  );
  for (final int r in tree.roots) {
    _emitNode(r, refCtx, buf, st);
  }
  st.frameExpr = savedFrameExpr;
}

void _emitNodeChildren(
  int nodeIdx,
  _NodeEmitCtx ctx,
  ({int uid, String mVar, String childOpExpr, CodecBlendMode effBlend}) parent,
  StringBuffer buf,
  _EmitState st,
) {
  final IrNode node = ctx.comp.nodes[nodeIdx];
  final List<int> kids = ctx.children[nodeIdx];
  final _NodeEmitCtx childCtx = (
    compIdx: ctx.compIdx,
    comp: ctx.comp,
    children: ctx.children,
    parentMatVar: parent.mVar,
    parentOpacityExpr: parent.childOpExpr,
    inheritedBlend: parent.effBlend,
  );
  if (node.kind == NodeKind.solo && kids.isNotEmpty) {
    final int? soloTr = st.lookup(
      TrackTargetKind.node,
      ctx.compIdx,
      nodeIdx,
      AnimatedProperty.soloActiveChild,
    );
    final String soloExpr = soloTr != null
        ? 'int(floor(${_trackExpr(soloTr, st)} + 0.5))'
        : '${node.soloActiveChild}';
    buf.writeln('    int solo_${parent.uid} = $soloExpr;');
    for (int ki = 0; ki < kids.length; ki++) {
      buf.writeln('    if (solo_${parent.uid} == $ki) {');
      _emitNode(kids[ki], childCtx, buf, st);
      buf.writeln('    }');
    }
    return;
  }
  for (final int childIdx in kids) {
    _emitNode(childIdx, childCtx, buf, st);
  }
}

void _emitMasks(
  List<IrMask> masks,
  ({String maskVar, String pVar, String aaVar, String indent}) target,
  StringBuffer buf,
  _EmitState st,
) {
  buf.writeln('${target.indent}float ${target.maskVar} = 1.0;');
  bool firstMask = true;
  for (final IrMask mask in masks) {
    if (mask.mode == MaskMode.none) continue;
    final String? sdExpr =
        _emitGeometryFillSdf(mask.geometryId, target.pVar, target.aaVar, st);
    if (sdExpr == null) continue;
    final String cov = 'covFill($sdExpr, ${target.aaVar})';
    final String baseCov = mask.inverted ? '(1.0 - $cov)' : cov;
    final String effCov = mask.opacity < 0.9999
        ? '($baseCov * ${_f(mask.opacity.clamp(0.0, 1.0))})'
        : baseCov;
    _emitMaskCombineOp(mask.mode, firstMask, target, effCov, buf, st);
    firstMask = false;
  }
}

void _emitMaskCombineOp(
  MaskMode mode,
  bool firstMask,
  ({String maskVar, String pVar, String aaVar, String indent}) target,
  String effCov,
  StringBuffer buf,
  _EmitState st,
) {
  final String ind = target.indent;
  final String mv = target.maskVar;
  if (mode == MaskMode.subtract) {
    buf.writeln('$ind$mv *= (1.0 - $effCov);');
  } else if (mode == MaskMode.add && !firstMask) {
    buf.writeln('$ind$mv = max($mv, $effCov);');
  } else if (mode == MaskMode.difference && !firstMask) {
    final String cVar = 'mc_${st.nextUid()}';
    buf
      ..writeln('${ind}float $cVar = $effCov;')
      ..writeln('$ind$mv = abs($mv - $cVar);');
  } else {
    buf.writeln('$ind$mv *= $effCov;');
  }
}

void _emitShapeDraw(
  IrNode node,
  ({
    int uid,
    String pVar,
    String aaVar,
    String opExpr,
    CodecBlendMode inheritedBlend,
    String indent,
  }) args,
  StringBuffer buf,
  _EmitState st,
) {
  final ({
    int? trimFxId,
    int? repeaterFxId,
    bool hasRepeater,
    double roundRadius,
  }) effects = _findLeafEffects(node, st);
  final ({String start, String end, String off}) trim =
      _trimEffectExprs(effects.trimFxId, st);

  String effP = args.pVar;
  String effOp = args.opExpr;
  String bodyIndent = args.indent;
  if (effects.hasRepeater) {
    final ({String effP, String effOp, String bodyIndent}) rep =
        _emitRepeaterLoopHeader(
      rp: st.doc.effects[effects.repeaterFxId!].params,
      uid: args.uid,
      pVar: args.pVar,
      opExpr: args.opExpr,
      indent: args.indent,
      buf: buf,
    );
    effP = rep.effP;
    effOp = rep.effOp;
    bodyIndent = rep.bodyIndent;
  }

  for (final int pid in node.paintIds) {
    if (pid >= st.doc.paints.length) continue;
    _emitShapePaintPass(
      node,
      pid,
      (
        effP: effP,
        aaVar: args.aaVar,
        effOp: effOp,
        inheritedBlend: args.inheritedBlend,
        bodyIndent: bodyIndent,
        trimFxId: effects.trimFxId,
        trim: trim,
        roundRadius: effects.roundRadius,
      ),
      buf,
      st,
    );
  }
  if (effects.hasRepeater) buf.writeln('${args.indent}}');
}

void _emitShapePaintPass(
  IrNode node,
  int pid,
  ({
    String effP,
    String aaVar,
    String effOp,
    CodecBlendMode inheritedBlend,
    String bodyIndent,
    int? trimFxId,
    ({String start, String end, String off}) trim,
    double roundRadius,
  }) ctx,
  StringBuffer buf,
  _EmitState st,
) {
  final IrPaint paint = st.doc.paints[pid];
  final String paintOpExpr =
      _paintScalarExpr(pid, AnimatedProperty.opacity, paint.opacity, st);
  final String colorExpr = _paintColorExpr(pid, paint, ctx.effP, st);
  final CodecBlendMode leafBlend = paint.blendMode != CodecBlendMode.srcOver
      ? paint.blendMode
      : ctx.inheritedBlend;
  if (_blendModeCode(leafBlend) >= 4) st.usedAdvancedBlends = true;
  final String blendFn = _blendFuncName(leafBlend);
  final String tailOp = '$paintOpExpr * ${ctx.effOp}';

  if (paint.style == CodecPaintStyle.fill) {
    _emitDirectFillGeoms(
      node.geometryIds,
      (
        effP: ctx.effP,
        aaVar: ctx.aaVar,
        bodyIndent: ctx.bodyIndent,
        blendFn: blendFn,
        colorExpr: colorExpr,
        tailOp: tailOp,
        roundRadius: ctx.roundRadius,
      ),
      buf,
      st,
    );
    return;
  }

  final _DashPlan dash = _resolvePaintDash(pid, paint, st);
  for (final int gid in node.geometryIds) {
    if (gid >= st.doc.geometries.length) continue;
    st.shapeCount++;
    _emitDirectStrokeGeom(
      (gid: gid, pid: pid, paint: paint),
      (
        effP: ctx.effP,
        aaVar: ctx.aaVar,
        bodyIndent: ctx.bodyIndent,
        blendFn: blendFn,
        colorExpr: colorExpr,
        tailOp: tailOp,
        trimFxId: ctx.trimFxId,
        trim: ctx.trim,
        dash: dash,
        roundRadius: ctx.roundRadius,
      ),
      buf,
      st,
    );
  }
}

void _emitDirectFillGeoms(
  List<int> geomIds,
  ({
    String effP,
    String aaVar,
    String bodyIndent,
    String blendFn,
    String colorExpr,
    String tailOp,
    double roundRadius,
  }) ctx,
  StringBuffer buf,
  _EmitState st,
) {
  if (_isCompoundEvenOddGeoms(geomIds, st)) {
    st.shapeCount++;
    final String fn = _ensureCompoundFillFn(
      geomIds,
      PathFillRule.evenOdd,
      st,
      roundRadius: ctx.roundRadius,
    );
    buf.writeln(
      '${ctx.bodyIndent}acc = ${ctx.blendFn}(acc, ${ctx.colorExpr}, '
      'covFill($fn(${ctx.effP}, ${ctx.aaVar}), ${ctx.aaVar}) * ${ctx.tailOp});',
    );
    return;
  }

  final List<String> sds = <String>[];
  for (final int gid in geomIds) {
    if (gid >= st.doc.geometries.length) continue;
    st.shapeCount++;
    final String? sdExpr = _emitGeometryFillSdf(
      gid,
      ctx.effP,
      ctx.aaVar,
      st,
      roundRadius: ctx.roundRadius,
    );
    if (sdExpr != null) sds.add(sdExpr);
  }
  if (sds.isEmpty) return;
  String unionSd = sds.first;
  for (int i = 1; i < sds.length; i++) {
    unionSd = 'min($unionSd, ${sds[i]})';
  }
  buf.writeln(
    '${ctx.bodyIndent}acc = ${ctx.blendFn}(acc, ${ctx.colorExpr}, '
    'covFill($unionSd, ${ctx.aaVar}) * ${ctx.tailOp});',
  );
}

String _directDashCallExpr(
  ({
    int gid,
    IrGeometry g,
    String pVar,
    String hwExpr,
    String padExpr,
    _DashPlan dash,
    double roundRadius,
    bool buttCap,
  }) args,
  _EmitState st,
) {
  final _DashPlan d = args.dash;
  final String hwArg = args.buttCap ? ', ${args.hwExpr}' : '';
  switch (d.mode) {
    case _DashMode.none:
      return '1e5';
    case _DashMode.singlePair:
      final String fn = _ensureDashStrokeFn(
        args.gid,
        args.g,
        st,
        buttCap: args.buttCap,
        roundRadius: args.roundRadius,
      );
      return '$fn(${args.pVar}, ${d.lenExpr}, ${d.periodExpr}, ${d.offExpr}$hwArg, ${args.padExpr})';
    case _DashMode.staticMulti:
      final String fn = _ensureMultiDashStrokeFn(
        args.gid,
        args.g,
        st,
        buttCap: args.buttCap,
        roundRadius: args.roundRadius,
      );
      return '$fn(${args.pVar}, ${d.spanStart}, ${d.spanCount}, ${d.periodExpr}, ${d.offExpr}$hwArg, ${args.padExpr})';
    case _DashMode.animMulti:
      final String fn = _ensureAnimDashStrokeFn(
        args.gid,
        args.g,
        st,
        buttCap: args.buttCap,
        roundRadius: args.roundRadius,
      );
      return '$fn(${args.pVar}, ${d.s01Expr}, ${d.s23Expr}, ${d.spanCount}, ${d.periodExpr}, ${d.offExpr}$hwArg, ${args.padExpr})';
  }
}

void _emitDirectStrokeGeom(
  ({int gid, int pid, IrPaint paint}) target,
  ({
    String effP,
    String aaVar,
    String bodyIndent,
    String blendFn,
    String colorExpr,
    String tailOp,
    int? trimFxId,
    ({String start, String end, String off}) trim,
    _DashPlan dash,
    double roundRadius,
  }) ctx,
  StringBuffer buf,
  _EmitState st,
) {
  final int? swTr = st.lookup(
    TrackTargetKind.paint,
    0,
    target.pid,
    AnimatedProperty.strokeWidth,
  );
  if (swTr == null && target.paint.strokeWidth <= 1e-4) return;
  final String swExpr = _paintScalarExpr(
    target.pid,
    AnimatedProperty.strokeWidth,
    target.paint.strokeWidth,
    st,
  );
  final String hwExpr = '(0.5 * ($swExpr))';
  final IrGeometry g = st.doc.geometries[target.gid];
  final int capCode = _strokeCapCode(target.paint.strokeCap);
  final bool hasDash = ctx.dash.mode != _DashMode.none;

  if (hasDash && target.paint.strokeCap == CodecStrokeCap.butt) {
    final String call = _directDashCallExpr(
      (
        gid: target.gid,
        g: g,
        pVar: ctx.effP,
        hwExpr: hwExpr,
        padExpr: '$hwExpr + 1.5 * ${ctx.aaVar}',
        dash: ctx.dash,
        roundRadius: ctx.roundRadius,
        buttCap: true,
      ),
      st,
    );
    buf.writeln(
      '${ctx.bodyIndent}acc = ${ctx.blendFn}(acc, ${ctx.colorExpr}, '
      'covFill($call, ${ctx.aaVar}) * ${ctx.tailOp});',
    );
    return;
  }

  String? cov;
  if (!hasDash &&
      ctx.trimFxId == null &&
      g.kind == GeometryKind.staticPath &&
      target.paint.strokeJoin == CodecStrokeJoin.miter) {
    final String fn = _ensureStaticStrokeVariantFn(
      target.gid,
      g,
      st,
      miter: true,
      roundRadius: ctx.roundRadius,
    );
    final String ml = _f(target.paint.miterLimit);
    cov = 'covFill($fn(${ctx.effP}, $hwExpr, $capCode, $ml, '
        '$hwExpr * $ml + 1.5 * ${ctx.aaVar}), ${ctx.aaVar})';
  } else if (!hasDash &&
      ctx.trimFxId == null &&
      g.kind == GeometryKind.staticPath &&
      capCode != 1) {
    final String fn = _ensureStaticStrokeVariantFn(
      target.gid,
      g,
      st,
      miter: false,
      roundRadius: ctx.roundRadius,
    );
    cov = 'covFill($fn(${ctx.effP}, $hwExpr, $capCode, '
        '$hwExpr + 1.5 * ${ctx.aaVar}), ${ctx.aaVar})';
  } else {
    final String? distExpr = _emitGeometryStrokeDist(
      (
        gid: target.gid,
        pVar: ctx.effP,
        aaVar: ctx.aaVar,
        halfWidthExpr: hwExpr,
        trimFxId: ctx.trimFxId,
        trim: ctx.trim,
        dash: ctx.dash,
        roundRadius: ctx.roundRadius,
      ),
      st,
    );
    if (distExpr == null) return;
    cov = 'covStroke($distExpr, 0.5 * ($swExpr), ${ctx.aaVar})';
  }
  buf.writeln(
    '${ctx.bodyIndent}acc = ${ctx.blendFn}(acc, ${ctx.colorExpr}, '
    '($swExpr > 1e-4 ? $cov : 0.0) * ${ctx.tailOp});',
  );
}

// ---------------------------------------------------------------------------
// Direct geometry SDF / Stroke wrappers (used in non-tiled / repeater / multi-mask)
// ---------------------------------------------------------------------------

String? _emitGeometryFillSdf(
  int gid,
  String pVar,
  String aaVar,
  _EmitState st, {
  double roundRadius = 0.0,
}) {
  final IrGeometry g = st.doc.geometries[gid];
  switch (g.kind) {
    case GeometryKind.rect:
      final (String ctr, String hs, String rad) =
          _rectParamExprs(gid, g, st, extraRound: roundRadius);
      return 'sdRRect($pVar, $ctr, $hs, $rad)';

    case GeometryKind.ellipse:
      final (String ctr, String rx, String ry) = _ellipseParamExprs(gid, g, st);
      if (rx == ry) return '(length($pVar - ($ctr)) - ($rx))';
      return 'sdEllipse($pVar - ($ctr), vec2($rx, $ry))';

    case GeometryKind.polystar:
      if (roundRadius > 0.05) {
        return '${_ensureStaticPathFn(gid, g, st, roundRadius: roundRadius)}($pVar, $aaVar)';
      }
      final (
        String ctr,
        String pts,
        String outerR,
        String innerR,
        String rotRad,
        bool isStar,
      ) = _polystarParamExprs(gid, g, st);
      return 'sdPolystar($pVar, $ctr, $pts, $outerR, $innerR, $rotRad, $isStar)';

    case GeometryKind.staticPath:
      return '${_ensureStaticPathFn(gid, g, st, roundRadius: roundRadius)}($pVar, $aaVar)';

    case GeometryKind.uvMesh:
      return '1e5';

    case GeometryKind.morphPath:
      final int? morphTr = st.lookup(
        TrackTargetKind.geometry,
        0,
        gid,
        AnimatedProperty.pathVertices,
      );
      if (morphTr == null) {
        return '${_ensureStaticPathFn(gid, g, st, roundRadius: roundRadius)}($pVar, $aaVar)';
      }
      final String fn = _ensureMorphPathFn(gid, g, st.tracks[morphTr], st);
      return '$fn($pVar, uFrame, $aaVar)';
  }
}

String? _emitGeometryStrokeDist(_StrokeDistArgs args, _EmitState st) {
  final IrGeometry g = st.doc.geometries[args.gid];
  if (args.dash.mode != _DashMode.none) {
    return _directDashCallExpr(
      (
        gid: args.gid,
        g: g,
        pVar: args.pVar,
        hwExpr: args.halfWidthExpr,
        padExpr: '${args.halfWidthExpr} + 1.5 * ${args.aaVar}',
        dash: args.dash,
        roundRadius: args.roundRadius,
        buttCap: false,
      ),
      st,
    );
  }
  if (args.trimFxId == null && g.kind != GeometryKind.uvMesh) {
    return _emitUntrimmedStrokeDist(args, g, st);
  }
  if (g.kind == GeometryKind.ellipse) {
    final (String ctr, String rx, String ry) =
        _ellipseParamExprs(args.gid, g, st);
    if (rx == ry) {
      return 'sdTrimCircle(${args.pVar}, $ctr, $rx, '
          '${args.trim.start}, ${args.trim.end}, ${args.trim.off})';
    }
  }
  final String fn = _ensureTrimStrokeFn(
    args.gid,
    g,
    st,
    roundRadius: args.roundRadius,
  );
  return '$fn(${args.pVar}, ${args.trim.start}, ${args.trim.end}, '
      '${args.trim.off}, ${args.halfWidthExpr} + 1.5 * ${args.aaVar})';
}

String? _emitUntrimmedStrokeDist(
  _StrokeDistArgs args,
  IrGeometry g,
  _EmitState st,
) {
  switch (g.kind) {
    case GeometryKind.rect || GeometryKind.ellipse || GeometryKind.polystar:
      final String? fillSdf = _emitGeometryFillSdf(
        args.gid,
        args.pVar,
        args.aaVar,
        st,
        roundRadius: args.roundRadius,
      );
      return fillSdf != null ? 'abs($fillSdf)' : null;
    case GeometryKind.staticPath:
      final String fn = _ensureStaticStrokeFn(
        args.gid,
        g,
        st,
        roundRadius: args.roundRadius,
      );
      return '$fn(${args.pVar}, ${args.halfWidthExpr} + 1.5 * ${args.aaVar})';
    case GeometryKind.morphPath:
      final int? morphTr = st.lookup(
        TrackTargetKind.geometry,
        0,
        args.gid,
        AnimatedProperty.pathVertices,
      );
      if (morphTr == null) {
        final String fn = _ensureStaticStrokeFn(
          args.gid,
          g,
          st,
          roundRadius: args.roundRadius,
        );
        return '$fn(${args.pVar}, ${args.halfWidthExpr} + 1.5 * ${args.aaVar})';
      }
      final String fn = _ensureMorphPathFn(args.gid, g, st.tracks[morphTr], st);
      return 'abs($fn(${args.pVar}, uFrame, ${args.halfWidthExpr} + ${args.aaVar}))';
    case GeometryKind.uvMesh:
      return null;
  }
}

String _emitPackedPathWrapperFn(
  ({String name, String params, String padExpr}) sig,
  int Function() packPid,
  String Function((int, int, int, int) meta) buildReturnExpr,
  _EmitState st,
) {
  if (!st.emittedFns.add(sig.name)) return sig.name;
  final int pid = packPid();
  final StringBuffer fn = st.geomHelpers;
  fn.writeln('float ${sig.name}(${sig.params}) {');
  if (pid < 0) {
    fn
      ..writeln('  return 1e5;')
      ..writeln('}');
    return sig.name;
  }
  final (double minX, double minY, double maxX, double maxY) = st.pathBBox[pid];
  final String pad = sig.padExpr;
  fn
    ..writeln(
      '  if (p.x < ${_f(minX)} - $pad || p.x > ${_f(maxX)} + $pad || '
      'p.y < ${_f(minY)} - $pad || p.y > ${_f(maxY)} + $pad) return 1e5;',
    )
    ..writeln('  return ${buildReturnExpr(st.pathMeta[pid])};')
    ..writeln('}');
  return sig.name;
}

String _fillSegsReturnExpr((int, int, int, int) m, _EmitState st) {
  st.needsEvalFillSegs = true;
  return 'evalFillSegs(p, ${m.$1}, ${m.$2}, ${m.$3 != 0})';
}

String _ensureStaticPathFn(
  int gid,
  IrGeometry g,
  _EmitState st, {
  double roundRadius = 0.0,
}) =>
    _emitPackedPathWrapperFn(
      (
        name: 'sdPath_$gid${_roundFnSuffix(roundRadius)}',
        params: 'vec2 p, float aa',
        padExpr: '1.5 * aa',
      ),
      () => _packFillPath(gid, g, st, roundRadius: roundRadius),
      ((int, int, int, int) m) => _fillSegsReturnExpr(m, st),
      st,
    );

String _ensureCompoundFillFn(
  List<int> geomIds,
  PathFillRule fillRule,
  _EmitState st, {
  double roundRadius = 0.0,
}) =>
    _emitPackedPathWrapperFn(
      (
        name:
            'sdComp_${geomIds.join('_')}_${fillRule == PathFillRule.evenOdd ? 1 : 0}${_roundFnSuffix(roundRadius)}',
        params: 'vec2 p, float aa',
        padExpr: '1.5 * aa',
      ),
      () => _packCompoundFillPath(
        geomIds,
        fillRule,
        st,
        roundRadius: roundRadius,
      ),
      ((int, int, int, int) m) => _fillSegsReturnExpr(m, st),
      st,
    );

String _ensureStaticStrokeFn(
  int gid,
  IrGeometry g,
  _EmitState st, {
  double roundRadius = 0.0,
}) =>
    _emitPackedPathWrapperFn(
      (
        name: 'stPath_$gid${_roundFnSuffix(roundRadius)}',
        params: 'vec2 p, float pad',
        padExpr: 'pad',
      ),
      () => _packStrokePath(gid, g, st, roundRadius: roundRadius),
      ((int, int, int, int) m) {
        st.needsEvalStrokeSegs = true;
        return 'evalStrokeSegs(p, ${m.$1}, ${m.$2})';
      },
      st,
    );

String _ensureStaticStrokeVariantFn(
  int gid,
  IrGeometry g,
  _EmitState st, {
  required bool miter,
  double roundRadius = 0.0,
}) =>
    _emitPackedPathWrapperFn(
      (
        name:
            '${miter ? 'stPathMiter_$gid' : 'stPathCap_$gid'}${_roundFnSuffix(roundRadius)}',
        params: miter
            ? 'vec2 p, float hw, int cap, float miterLim, float pad'
            : 'vec2 p, float hw, int cap, float pad',
        padExpr: 'pad',
      ),
      () => _packStrokePath(gid, g, st, roundRadius: roundRadius),
      ((int, int, int, int) m) {
        if (miter) {
          st.needsEvalStrokeSegsMiter = true;
          return 'evalStrokeSegsMiter(p, ${m.$1}, ${m.$2}, hw, cap, miterLim)';
        }
        st.needsEvalStrokeSegsCap = true;
        return 'evalStrokeSegsCap(p, ${m.$1}, ${m.$2}, hw, cap)';
      },
      st,
    );

String _ensureTrimStrokeFn(
  int gid,
  IrGeometry g,
  _EmitState st, {
  double roundRadius = 0.0,
}) =>
    _emitPackedPathWrapperFn(
      (
        name: 'trPath_$gid${_roundFnSuffix(roundRadius)}',
        params: 'vec2 p, float ts, float te, float toff, float pad',
        padExpr: 'pad',
      ),
      () => _packTrimPath(gid, g, st, roundRadius: roundRadius),
      ((int, int, int, int) m) {
        st.needsEvalTrimSegs = true;
        return 'evalTrimSegs(p, ${m.$1}, ${m.$2}, ${m.$3}, ts, te, toff)';
      },
      st,
    );

String _ensureDashStrokeFn(
  int gid,
  IrGeometry g,
  _EmitState st, {
  bool buttCap = false,
  double roundRadius = 0.0,
}) =>
    _emitPackedPathWrapperFn(
      (
        name:
            '${buttCap ? 'dsPathButt_$gid' : 'dsPath_$gid'}${_roundFnSuffix(roundRadius)}',
        params: buttCap
            ? 'vec2 p, float dashLen, float period, float offset, float hw, float pad'
            : 'vec2 p, float dashLen, float period, float offset, float pad',
        padExpr: 'pad',
      ),
      () => _packDashPath(gid, g, st, roundRadius: roundRadius),
      ((int, int, int, int) m) {
        if (buttCap) {
          st.needsEvalDashSegsButt = true;
          return 'evalDashSegsButt(p, ${m.$1}, ${m.$2}, ${m.$3}, dashLen, period, offset, hw)';
        }
        st.needsEvalDashSegs = true;
        return 'evalDashSegs(p, ${m.$1}, ${m.$2}, ${m.$3}, dashLen, period, offset)';
      },
      st,
    );

String _ensureMultiDashStrokeFn(
  int gid,
  IrGeometry g,
  _EmitState st, {
  bool buttCap = false,
  double roundRadius = 0.0,
}) =>
    _emitPackedPathWrapperFn(
      (
        name:
            '${buttCap ? 'dsMPathButt_$gid' : 'dsMPath_$gid'}${_roundFnSuffix(roundRadius)}',
        params: buttCap
            ? 'vec2 p, int dStart, int dCount, float period, float offset, float hw, float pad'
            : 'vec2 p, int dStart, int dCount, float period, float offset, float pad',
        padExpr: 'pad',
      ),
      () => _packDashPath(gid, g, st, roundRadius: roundRadius),
      ((int, int, int, int) m) {
        if (buttCap) {
          st.needsEvalDashMultiSegsButt = true;
          return 'evalDashMultiSegsButt(p, ${m.$1}, ${m.$2}, ${m.$3}, dStart, dCount, period, offset, hw)';
        }
        st.needsEvalDashMultiSegs = true;
        return 'evalDashMultiSegs(p, ${m.$1}, ${m.$2}, ${m.$3}, dStart, dCount, period, offset)';
      },
      st,
    );

String _ensureAnimDashStrokeFn(
  int gid,
  IrGeometry g,
  _EmitState st, {
  bool buttCap = false,
  double roundRadius = 0.0,
}) =>
    _emitPackedPathWrapperFn(
      (
        name:
            '${buttCap ? 'dsAPathButt_$gid' : 'dsAPath_$gid'}${_roundFnSuffix(roundRadius)}',
        params: buttCap
            ? 'vec2 p, vec4 s01, vec4 s23, int nSpans, float period, float offset, float hw, float pad'
            : 'vec2 p, vec4 s01, vec4 s23, int nSpans, float period, float offset, float pad',
        padExpr: 'pad',
      ),
      () => _packDashPath(gid, g, st, roundRadius: roundRadius),
      ((int, int, int, int) m) {
        if (buttCap) {
          st.needsEvalDashAnimSegsButt = true;
          return 'evalDashAnimSegsButt(p, ${m.$1}, ${m.$2}, ${m.$3}, s01, s23, nSpans, period, offset, hw)';
        }
        st.needsEvalDashAnimSegs = true;
        return 'evalDashAnimSegs(p, ${m.$1}, ${m.$2}, ${m.$3}, s01, s23, nSpans, period, offset)';
      },
      st,
    );

String _ensureMorphPathFn(
  int gid,
  IrGeometry g,
  IrTrack track,
  _EmitState st,
) =>
    _emitPackedPathWrapperFn(
      (
        name: 'sdMorph_$gid',
        params: 'vec2 p, float f, float aa',
        padExpr: '1.5 * aa',
      ),
      () => _packMorphPath(gid, g, track, st),
      ((int, int, int, int) m) {
        st.needsEvalMorph = true;
        return 'evalMorphPath(p, f, ${m.$1}, ${m.$2}, ${m.$3}, ${m.$4 >> 2}, ${(m.$4 & 1) != 0})';
      },
      st,
    );
