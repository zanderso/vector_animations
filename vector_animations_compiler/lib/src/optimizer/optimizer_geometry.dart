// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'optimizer.dart';

// ---------------------------------------------------------------------------
// Pass 3: Opacity Peephole (Canvas.saveLayer elimination)
// ---------------------------------------------------------------------------
int _runOpacityPeephole(IrDocument doc) {
  int eliminated = 0;
  final Set<(int, int)> animatedOpacityNodes = <(int, int)>{
    ..._findAnimatedNodes(
      doc,
      propertyFilter: <AnimatedProperty>{AnimatedProperty.opacity},
    ),
    for (final IrDataBind db in doc.dataBindings)
      if (db.targetKind == DataBindTargetKind.nodeOpacity)
        (db.compositionIndex, db.targetId),
  };
  final Set<(int, int)> artboardListHosts = <(int, int)>{
    for (final IrArtboardList al in doc.artboardLists)
      (al.compositionIndex, al.hostNodeId),
  };
  final ({
    Set<(int, int)> animatedOpacityNodes,
    Set<(int, int)> artboardListHosts,
    Set<int> animatedPaints,
    Map<int, int> paintRefCount,
  }) ctx = (
    animatedOpacityNodes: animatedOpacityNodes,
    artboardListHosts: artboardListHosts,
    animatedPaints: _collectAnimatedPaints(doc),
    paintRefCount: _countPaintReferences(doc),
  );

  for (int ci = 0; ci < doc.compositions.length; ci++) {
    eliminated += _peepholeCompositionOpacity(doc, ci, ctx);
  }
  return eliminated;
}

int _peepholeCompositionOpacity(
  IrDocument doc,
  int compIdx,
  ({
    Set<(int, int)> animatedOpacityNodes,
    Set<(int, int)> artboardListHosts,
    Set<int> animatedPaints,
    Map<int, int> paintRefCount,
  }) ctx,
) {
  int eliminated = 0;
  final IrComposition comp = doc.compositions[compIdx];
  final Map<int, List<IrNode>> childrenByParent = _buildChildMap(comp);
  for (final IrNode node in comp.nodes) {
    if (node.opacity >= 0.9999 ||
        node.opacity <= 0.0 ||
        !_canPushOpacityToChild(node, ctx.animatedOpacityNodes, compIdx)) {
      continue;
    }
    final List<IrNode> kids = childrenByParent[node.id] ?? const <IrNode>[];
    if (node.kind == NodeKind.shape &&
        node.paintIds.length == 1 &&
        kids.isEmpty) {
      if (_foldLeafShapeOpacity(
        doc,
        node,
        ctx.paintRefCount,
        ctx.animatedPaints,
      )) {
        eliminated++;
      }
      continue;
    }
    if (node.kind == NodeKind.group &&
        !ctx.artboardListHosts.contains((compIdx, node.id)) &&
        kids.length == 1 &&
        _canPushOpacityToChild(kids.first, ctx.animatedOpacityNodes, compIdx)) {
      kids.first.opacity *= node.opacity;
      node.opacity = 1.0;
      eliminated++;
    }
  }
  return eliminated;
}

Map<int, int> _countPaintReferences(IrDocument doc) {
  final Map<int, int> counts = <int, int>{};
  void inc(int pid) => counts[pid] = (counts[pid] ?? 0) + 1;
  for (final IrComposition comp in doc.compositions) {
    for (final IrNode n in comp.nodes) {
      for (final int pid in n.paintIds) {
        inc(pid);
      }
    }
  }
  for (final IrTextConfig tc in doc.textConfigs) {
    _forEachTextConfigPaintId(tc, inc);
  }
  return counts;
}

bool _canPushOpacityToChild(
  IrNode node,
  Set<(int, int)> animatedOpacityNodes,
  int compIdx,
) =>
    !animatedOpacityNodes.contains((compIdx, node.id)) &&
    node.blendMode == CodecBlendMode.srcOver &&
    node.effectIds.isEmpty &&
    node.masks.isEmpty &&
    node.matteMode == MatteMode.none;

bool _foldLeafShapeOpacity(
  IrDocument doc,
  IrNode node,
  Map<int, int> paintRefCount,
  Set<int> animatedPaints,
) {
  final int pid = node.paintIds.first;
  if (animatedPaints.contains(pid)) return false;
  if ((paintRefCount[pid] ?? 0) > 1) {
    final IrPaint orig = doc.paints[pid];
    final int newPid = doc.paints.length;
    doc.paints.add(
      IrPaint(
        style: orig.style,
        color: orig.color,
        opacity: orig.opacity * node.opacity,
        blendMode: orig.blendMode,
        shaderId: orig.shaderId,
        strokeWidth: orig.strokeWidth,
        strokeCap: orig.strokeCap,
        strokeJoin: orig.strokeJoin,
        miterLimit: orig.miterLimit,
        dashArray:
            orig.dashArray == null ? null : List<double>.of(orig.dashArray!),
        dashOffset: orig.dashOffset,
      ),
    );
    node.paintIds[0] = newPid;
    paintRefCount[pid] = paintRefCount[pid]! - 1;
    paintRefCount[newPid] = 1;
  } else {
    doc.paints[pid].opacity *= node.opacity;
  }
  node.opacity = 1.0;
  return true;
}

// ---------------------------------------------------------------------------
// Pass 4: Static Parametric Baking (Speed Mode)
// ---------------------------------------------------------------------------
void _runStaticParametricBaking(IrDocument doc) {
  final Set<int> animatedGeoms = <int>{
    ..._findAnimatedTargetIds(doc, TrackTargetKind.geometry),
    for (final IrDataBind db in doc.dataBindings)
      if (db.targetKind == DataBindTargetKind.layoutWidth) db.targetId,
    for (final IrLiveFlexNode lf in doc.liveFlexNodes)
      if (lf.rectGeometryId != kNoResourceId) lf.rectGeometryId,
  };
  for (int i = 0; i < doc.geometries.length; i++) {
    if (animatedGeoms.contains(i)) continue;
    final IrGeometry g = doc.geometries[i];
    final bool validBox =
        g.params.length >= 4 && g.params[2] > 0.0 && g.params[3] > 0.0;
    final bool shouldBake = switch (g.kind) {
      GeometryKind.rect || GeometryKind.ellipse => validBox,
      GeometryKind.polystar => true,
      _ => false,
    };
    if (shouldBake) {
      doc.geometries[i] = bakeParametricToPath(g);
    }
  }
}

// ---------------------------------------------------------------------------
// Pass 5: Transform Flattening
// ---------------------------------------------------------------------------
int _runTransformFlattening(IrDocument doc) {
  int flattened = 0;
  final Set<(int, int)> blockedNodes = <(int, int)>{
    ..._findAnimatedNodes(doc),
    ..._collectSkinnedNodes(doc),
    ..._findListenerNodes(doc),
  };
  final Set<int> animatedGeoms = _collectProtectedGeometries(doc);
  final Map<int, int> geomRefCount = _countGeometryReferences(doc);

  for (int ci = 0; ci < doc.compositions.length; ci++) {
    final IrComposition comp = doc.compositions[ci];
    final Map<int, List<IrNode>> children = _buildChildMap(comp);
    for (final IrNode node in comp.nodes) {
      if (!_isFlattenEligibleNode(node, ci, blockedNodes, children)) continue;
      if (_hasUnsafePaintForFlatten(doc, node)) continue;
      if (!_hasAllStaticUnsharedGeoms(doc, node, animatedGeoms, geomRefCount)) {
        continue;
      }
      final Affine2D mat = Affine2D.fromTransform(node.transform);
      for (final int gid in node.geometryIds) {
        mat.applyToCoordinates(doc.geometries[gid].coordinates);
      }
      node.transform = IrTransform();
      flattened++;
    }
  }
  return flattened;
}

Map<int, int> _countGeometryReferences(IrDocument doc) {
  final Map<int, int> counts = <int, int>{};
  void inc(int gid) => counts[gid] = (counts[gid] ?? 0) + 1;
  for (final IrComposition comp in doc.compositions) {
    for (final IrNode n in comp.nodes) {
      for (final int gid in n.geometryIds) {
        inc(gid);
      }
      for (final IrMask m in n.masks) {
        inc(m.geometryId);
      }
      if (n.motionPathGeometryId != null) inc(n.motionPathGeometryId!);
    }
  }
  return counts;
}

bool _isFlattenEligibleNode(
  IrNode node,
  int compIdx,
  Set<(int, int)> blockedNodes,
  Map<int, List<IrNode>> children,
) =>
    node.kind == NodeKind.shape &&
    !node.transform.isIdentity &&
    !blockedNodes.contains((compIdx, node.id)) &&
    !(children[node.id]?.isNotEmpty ?? false) &&
    node.masks.isEmpty &&
    node.effectIds.isEmpty &&
    node.skinBinding == null &&
    node.motionPathGeometryId == null;

bool _hasUnsafePaintForFlatten(IrDocument doc, IrNode node) {
  final bool hasNonUniformTransform =
      (node.transform.scaleX - 1.0).abs() > 1e-4 ||
          (node.transform.scaleY - 1.0).abs() > 1e-4 ||
          node.transform.skew.abs() > 1e-4 ||
          node.transform.affineMatrix != null;
  for (final int pid in node.paintIds) {
    final IrPaint p = doc.paints[pid];
    if (p.shaderId != null) return true;
    if (p.style == CodecPaintStyle.stroke && hasNonUniformTransform) {
      return true;
    }
  }
  return false;
}

bool _hasAllStaticUnsharedGeoms(
  IrDocument doc,
  IrNode node,
  Set<int> animatedGeoms,
  Map<int, int> geomRefCount,
) {
  if (node.geometryIds.isEmpty) return false;
  for (final int gid in node.geometryIds) {
    final IrGeometry g = doc.geometries[gid];
    if (g.kind != GeometryKind.staticPath ||
        animatedGeoms.contains(gid) ||
        (geomRefCount[gid] ?? 0) > 1) {
      return false;
    }
  }
  return true;
}

// ---------------------------------------------------------------------------
// Pass 6: Group Collapsing
// ---------------------------------------------------------------------------
void _runGroupCollapsing(IrDocument doc) {
  final Set<(int, int)> blockedNodes = <(int, int)>{
    ..._findAnimatedNodes(doc),
    ..._findListenerNodes(doc),
    ..._collectSkinnedNodes(doc, includeTendons: true),
  };
  final double minInPoint = _docFrameSpan(doc).minIn;

  for (int ci = 0; ci < doc.compositions.length; ci++) {
    final Set<int> collapsedIds = _collapseCompositionGroups(
      doc.compositions[ci],
      ci,
      blockedNodes,
      minInPoint,
    );
    if (collapsedIds.isNotEmpty) {
      _compactCompositionNodes(doc, ci, collapsedIds);
    }
  }
}

Set<int> _collapseCompositionGroups(
  IrComposition comp,
  int compIdx,
  Set<(int, int)> blockedNodes,
  double minInPoint,
) {
  final Set<int> matteSources = <int>{
    for (final IrNode n in comp.nodes)
      if (n.matteSourceNodeId >= 0) n.matteSourceNodeId,
  };
  final Set<int> soloParents = <int>{
    for (final IrNode n in comp.nodes)
      if (n.kind == NodeKind.solo) n.id,
  };
  final Set<int> collapsedIds = <int>{};
  for (final IrNode node in comp.nodes) {
    if (node.kind != NodeKind.group ||
        soloParents.contains(node.parentId) ||
        blockedNodes.contains((compIdx, node.id)) ||
        matteSources.contains(node.id) ||
        !_isIdentityPassthroughGroup(node, minInPoint)) {
      continue;
    }
    for (final IrNode other in comp.nodes) {
      if (other.parentId == node.id) other.parentId = node.parentId;
    }
    collapsedIds.add(node.id);
  }
  return collapsedIds;
}

bool _isIdentityPassthroughGroup(IrNode node, double minInPoint) =>
    !node.isMatteSource &&
    node.visible &&
    node.transform.isIdentity &&
    (node.opacity - 1.0).abs() <= 1e-4 &&
    node.blendMode == CodecBlendMode.srcOver &&
    node.masks.isEmpty &&
    node.effectIds.isEmpty &&
    node.matteMode == MatteMode.none &&
    node.motionPathGeometryId == null &&
    node.inFrame <= minInPoint &&
    node.outFrame.isInfinite;

// ---------------------------------------------------------------------------
// Pass 7: Path Simplification
// ---------------------------------------------------------------------------
void _runPathSimplification(IrDocument doc, double tolerance) {
  final Set<int> protectedGeoms = _collectProtectedGeometries(doc);
  final ({Set<int> motionPaths, Set<int> dotCapGeoms}) scan =
      _scanStrokeAndMotionGeoms(doc);
  protectedGeoms.addAll(scan.motionPaths);

  for (int i = 0; i < doc.geometries.length; i++) {
    final IrGeometry g = doc.geometries[i];
    if (g.kind != GeometryKind.staticPath ||
        protectedGeoms.contains(i) ||
        g.verbs.isEmpty) {
      continue;
    }
    _simplifyStaticPath(
      g,
      tolerance,
      preserveZeroLengthDots: scan.dotCapGeoms.contains(i),
    );
  }
}

({Set<int> motionPaths, Set<int> dotCapGeoms}) _scanStrokeAndMotionGeoms(
  IrDocument doc,
) {
  final Set<int> motionPaths = <int>{};
  final Set<int> dotCapGeoms = <int>{};
  for (final IrComposition comp in doc.compositions) {
    for (final IrNode n in comp.nodes) {
      if (n.motionPathGeometryId != null) {
        motionPaths.add(n.motionPathGeometryId!);
      }
      if (_nodeHasDotCapStroke(doc, n)) {
        dotCapGeoms.addAll(n.geometryIds);
      }
    }
  }
  return (motionPaths: motionPaths, dotCapGeoms: dotCapGeoms);
}

bool _nodeHasDotCapStroke(IrDocument doc, IrNode node) {
  for (final int pid in node.paintIds) {
    if (pid < 0 || pid >= doc.paints.length) continue;
    final IrPaint p = doc.paints[pid];
    if (p.style == CodecPaintStyle.stroke &&
        (p.strokeCap == CodecStrokeCap.round ||
            p.strokeCap == CodecStrokeCap.square)) {
      return true;
    }
  }
  return false;
}

void _simplifyStaticPath(
  IrGeometry g,
  double tolerance, {
  required bool preserveZeroLengthDots,
}) {
  final List<int> newVerbs = <int>[];
  final List<double> newCoords = <double>[];
  final List<(double, double)> mergedDropped = <(double, double)>[];
  final double flatTol = math.max(1e-4, tolerance);
  int ci = 0;
  double curX = 0.0, curY = 0.0;
  double subStartX = 0.0, subStartY = 0.0;
  bool hasPoint = false;

  for (int vi = 0; vi < g.verbs.length; vi++) {
    final int verb = g.verbs[vi];
    final int needed = PathVerb.coordinateCount(verb);
    if (ci + needed > g.coordinates.length) break;

    switch (verb) {
      case PathVerb.moveTo:
        final double x = g.coordinates[ci];
        final double y = g.coordinates[ci + 1];
        _emitSimplifiedMoveTo(newVerbs, newCoords, x, y);
        curX = subStartX = x;
        curY = subStartY = y;
        hasPoint = true;
        mergedDropped.clear();

      case PathVerb.lineTo:
        final double x = g.coordinates[ci];
        final double y = g.coordinates[ci + 1];
        final bool emitted = _emitSimplifiedLineTo(
          (verbs: newVerbs, coords: newCoords, dropped: mergedDropped),
          (curX: curX, curY: curY, x: x, y: y),
          (
            hasPoint: hasPoint,
            preserveDots: preserveZeroLengthDots,
            tolerance: tolerance,
          ),
        );
        if (emitted) {
          curX = x;
          curY = y;
        }

      case PathVerb.cubicTo || PathVerb.quadTo:
        mergedDropped.clear();
        (curX, curY) = _emitSimplifiedCurve(
          (verbs: newVerbs, coords: newCoords),
          verb,
          (src: g.coordinates, ci: ci),
          (curX: curX, curY: curY, hasPoint: hasPoint, flatTol: flatTol),
        );

      case PathVerb.close:
        mergedDropped.clear();
        newVerbs.add(PathVerb.close);
        curX = subStartX;
        curY = subStartY;
    }
    ci += needed;
  }

  g.verbs = newVerbs;
  g.coordinates = newCoords;
}

void _emitSimplifiedMoveTo(
  List<int> newVerbs,
  List<double> newCoords,
  double x,
  double y,
) {
  if (newVerbs.isNotEmpty && newVerbs.last == PathVerb.moveTo) {
    newCoords[newCoords.length - 2] = x;
    newCoords[newCoords.length - 1] = y;
  } else {
    newVerbs.add(PathVerb.moveTo);
    newCoords.addAll(<double>[x, y]);
  }
}

bool _emitSimplifiedLineTo(
  ({List<int> verbs, List<double> coords, List<(double, double)> dropped}) out,
  ({double curX, double curY, double x, double y}) seg,
  ({bool hasPoint, bool preserveDots, double tolerance}) cfg,
) {
  final double dist = math.sqrt(
    (seg.x - seg.curX) * (seg.x - seg.curX) +
        (seg.y - seg.curY) * (seg.y - seg.curY),
  );
  final bool isRoundCapDot = cfg.preserveDots &&
      out.verbs.isNotEmpty &&
      out.verbs.last == PathVerb.moveTo;
  if (cfg.hasPoint &&
      !isRoundCapDot &&
      dist <= math.max(1e-4, cfg.tolerance * 0.25)) {
    return false;
  }
  if (cfg.tolerance >= 0.0 &&
      out.verbs.length >= 2 &&
      out.verbs.last == PathVerb.lineTo &&
      out.coords.length >= 4) {
    final double mergeTol = math.max(1e-4, cfg.tolerance);
    final double ax = out.coords[out.coords.length - 4];
    final double ay = out.coords[out.coords.length - 3];
    final double bx = out.coords[out.coords.length - 2];
    final double by = out.coords[out.coords.length - 1];
    final bool canMerge =
        _pointSegmentDistance(bx, by, ax, ay, seg.x, seg.y) <= mergeTol &&
            out.dropped.every(
              ((double, double) d) =>
                  _pointSegmentDistance(d.$1, d.$2, ax, ay, seg.x, seg.y) <=
                  mergeTol,
            );
    if (canMerge) {
      out.dropped.add((bx, by));
      out.coords[out.coords.length - 2] = seg.x;
      out.coords[out.coords.length - 1] = seg.y;
      return true;
    }
  }
  out.dropped.clear();
  out.verbs.add(PathVerb.lineTo);
  out.coords.addAll(<double>[seg.x, seg.y]);
  return true;
}

(double, double) _emitSimplifiedCurve(
  ({List<int> verbs, List<double> coords}) out,
  int verb,
  ({List<double> src, int ci}) input,
  ({double curX, double curY, bool hasPoint, double flatTol}) ctx,
) {
  final bool isCubic = verb == PathVerb.cubicTo;
  final int ci = input.ci;
  final List<double> src = input.src;
  final double x = src[ci + (isCubic ? 4 : 2)];
  final double y = src[ci + (isCubic ? 5 : 3)];
  final bool isFlat = ctx.hasPoint &&
      _pointSegmentDistance(
            src[ci],
            src[ci + 1],
            ctx.curX,
            ctx.curY,
            x,
            y,
          ) <=
          ctx.flatTol &&
      (!isCubic ||
          _pointSegmentDistance(
                src[ci + 2],
                src[ci + 3],
                ctx.curX,
                ctx.curY,
                x,
                y,
              ) <=
              ctx.flatTol);
  if (isFlat) {
    if ((x - ctx.curX).abs() > 1e-4 || (y - ctx.curY).abs() > 1e-4) {
      out.verbs.add(PathVerb.lineTo);
      out.coords.addAll(<double>[x, y]);
    }
  } else {
    out.verbs.add(verb);
    out.coords.addAll(src.sublist(ci, ci + (isCubic ? 6 : 4)));
  }
  return (x, y);
}

double _pointSegmentDistance(
  double px,
  double py,
  double x1,
  double y1,
  double x2,
  double y2,
) {
  final double dx = x2 - x1;
  final double dy = y2 - y1;
  final double lenSq = dx * dx + dy * dy;
  if (lenSq < 1e-10) {
    return math.sqrt((px - x1) * (px - x1) + (py - y1) * (py - y1));
  }
  final double t = (((px - x1) * dx + (py - y1) * dy) / lenSq).clamp(0.0, 1.0);
  final double projX = x1 + t * dx;
  final double projY = y1 + t * dy;
  return math.sqrt((px - projX) * (px - projX) + (py - projY) * (py - projY));
}
