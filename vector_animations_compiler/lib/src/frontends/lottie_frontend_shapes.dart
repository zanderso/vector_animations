// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'lottie_frontend.dart';

typedef _SubgroupTransformProps = ({
  Map<String, Object?>? pProp,
  Map<String, Object?>? aProp,
  Map<String, Object?>? sProp,
  Map<String, Object?>? rProp,
  Map<String, Object?>? skProp,
  Map<String, Object?>? saProp,
  bool isAnimated,
});

typedef _ShapeGroupAccum = ({
  List<int> geomIds,
  List<(int itemIdx, int paintId)> indexedPaints,
  List<int> effectIds,
  List<Map<String, Object?>> animRepeaters,
  List<(int itemIdx, Map<String, Object?> raw)> subGroups,
  Set<int> absorbedSubGroups,
  List<(int itemIdx, String kind, Map<String, Object?> raw)> geoModifiers,
});

typedef _SubgroupBakeTarget = ({
  int parentNodeId,
  int compIdx,
  List<int> paintIds,
  PathFillRule fillRule,
});

// ---------------------------------------------------------------------------
// Shared subgroup transform & morph-path helpers
// ---------------------------------------------------------------------------

bool _hasNonOpaqueSubgroupOpacity(Map<String, Object?> tr) {
  final Map<String, Object?>? oProp = _asMapOrNull(tr['o']);
  if (oProp == null) return false;
  return _isAnimatedProp(oProp) ||
      (_staticScalar(oProp, 100.0) - 100.0).abs() > 0.1;
}

_SubgroupTransformProps _extractSubgroupTransform(Map<String, Object?> tr) {
  final Map<String, Object?>? pProp = _asMapOrNull(tr['p']);
  final Map<String, Object?>? aProp = _asMapOrNull(tr['a']);
  final Map<String, Object?>? sProp = _asMapOrNull(tr['s']);
  final Map<String, Object?>? rProp = _asMapOrNull(tr['r'] ?? tr['rz']);
  final Map<String, Object?>? skProp = _asMapOrNull(tr['sk']);
  final Map<String, Object?>? saProp = _asMapOrNull(tr['sa']);
  final bool isAnimated = <Map<String, Object?>?>[
    pProp,
    aProp,
    sProp,
    rProp,
    skProp,
    saProp,
  ].any((Map<String, Object?>? p) => p != null && _isAnimatedProp(p));
  return (
    pProp: pProp,
    aProp: aProp,
    sProp: sProp,
    rProp: rProp,
    skProp: skProp,
    saProp: saProp,
    isAnimated: isAnimated,
  );
}

Affine2D _evalSubgroupAffineAt(_SubgroupTransformProps tr, double frame) {
  final (double px, double py) = _sampleAnimatedVec2(tr.pProp, frame, 0.0, 0.0);
  final (double ax, double ay) = _sampleAnimatedVec2(tr.aProp, frame, 0.0, 0.0);
  final (double sx, double sy) =
      _sampleAnimatedVec2(tr.sProp, frame, 100.0, 100.0);
  return Affine2D.fromTransform(
    IrTransform(
      posX: px,
      posY: py,
      anchorX: ax,
      anchorY: ay,
      scaleX: sx * 0.01,
      scaleY: sy * 0.01,
      rotation: _sampleAnimatedScalar(tr.rProp, frame, 0.0) * math.pi / 180.0,
      skew: -_sampleAnimatedScalar(tr.skProp, frame, 0.0) * math.pi / 180.0,
      skewAxis: -_sampleAnimatedScalar(tr.saProp, frame, 0.0) * math.pi / 180.0,
    ),
  );
}

void _collectSubgroupTransformKnots(
  _SubgroupTransformProps tr,
  Set<double> knots,
) {
  for (final Map<String, Object?>? p in <Map<String, Object?>?>[
    tr.pProp,
    tr.aProp,
    tr.sProp,
    tr.rProp,
    tr.skProp,
    tr.saProp,
  ]) {
    _collectPropKnots(p, knots);
  }
}

List<double> _sampleFramesFromKnotsOrSpan(
  Set<double> knots,
  IrDocument doc, {
  double stepFrames = 3.0,
  int maxSteps = 24,
}) {
  if (knots.length >= 2) {
    return _buildSubdividedSampleFrames(
      knots,
      stepFrames: stepFrames,
      maxSteps: maxSteps,
    );
  }
  final double f0 = doc.inPoint;
  final double span = math.max(1.0, doc.outPoint - f0);
  return <double>[for (int s = 0; s <= 16; s++) f0 + span * (s / 16.0)];
}

void _emitMorphPathTrack(
  int gid,
  List<double> frames,
  List<List<double>> coords,
  _LottieContext ctx, {
  int compIdx = 0,
}) {
  final int count = math.min(frames.length, coords.length);
  if (count <= 1) return;
  ctx.anim.tracks.add(
    IrTrack(
      targetKind: TrackTargetKind.geometry,
      compositionIndex: compIdx,
      targetId: gid,
      property: AnimatedProperty.pathVertices,
      valueType: KeyframeValueType.floatList,
      keyframes: <IrKeyframe>[
        for (int k = 0; k < count; k++)
          IrKeyframe(
            frame: frames[k],
            valueType: KeyframeValueType.floatList,
            interpolation: InterpolationMode.linear,
            floatListValue: coords[k],
          ),
      ],
    ),
  );
}

int _addStaticPathGeometry(
  PathFillRule fillRule,
  List<int> verbs,
  List<double> coords,
  _LottieContext ctx,
) {
  final int gid = ctx.doc.geometries.length;
  ctx.doc.geometries.add(
    IrGeometry(
      kind: GeometryKind.staticPath,
      fillRule: fillRule,
      verbs: verbs,
      coordinates: coords,
    ),
  );
  return gid;
}

int _addFixedTopologyMorphGeometry(
  PathFillRule fillRule,
  List<int> verbs,
  List<double> frames,
  List<List<double>> coords,
  _LottieContext ctx, {
  int compIdx = 0,
}) {
  final int gid = ctx.doc.geometries.length;
  ctx.doc.geometries.add(
    IrGeometry(
      kind: GeometryKind.morphPath,
      fillRule: fillRule,
      verbs: verbs,
      coordinates: coords.first,
    ),
  );
  _emitMorphPathTrack(gid, frames, coords, ctx, compIdx: compIdx);
  return gid;
}

int _addHarmonizedMorphGeometry(
  PathFillRule fillRule,
  List<(List<int>, List<double>)> poses,
  List<double> frames,
  _LottieContext ctx,
) {
  final (List<int> verbs, List<List<double>> coords) =
      harmonizeMorphPaths(poses);
  return _addFixedTopologyMorphGeometry(fillRule, verbs, frames, coords, ctx);
}

void _replaceGeometryWithHarmonizedMorph(
  int gid,
  List<(List<int>, List<double>)> poses,
  List<double> frames,
  _LottieContext ctx,
) {
  if (poses.length < 2) return;
  final (List<int> verbs, List<List<double>> coords) =
      harmonizeMorphPaths(poses);
  final PathFillRule fillRule = ctx.doc.geometries[gid].fillRule;
  ctx.doc.geometries[gid] = IrGeometry(
    kind: GeometryKind.morphPath,
    fillRule: fillRule,
    verbs: verbs,
    coordinates: coords.first,
  );
  _removeGeometryTracks(gid, ctx);
  _emitMorphPathTrack(gid, frames, coords, ctx);
}

// ---------------------------------------------------------------------------
// Subgroup baking & Merge Paths (`mm`)
// ---------------------------------------------------------------------------

/// Pushing an outer paint down into a child node with an animated/non-uniform
/// scale would wrongly squash the stroke width or gradient. Instead, bake the
/// child's transform into a `morphPath` in outer space.
bool _tryBakeSubgroupWithOuterPaints(
  Map<String, Object?> sub,
  _SubgroupBakeTarget target,
  _LottieContext ctx,
) {
  if (target.paintIds.isEmpty || _int(sub['bm'], 0) != 0) return false;
  final bool hasSpaceSensitivePaint = target.paintIds.any((int pid) {
    if (pid < 0 || pid >= ctx.doc.paints.length) return false;
    final IrPaint p = ctx.doc.paints[pid];
    return p.style == CodecPaintStyle.stroke || p.shaderId != null;
  });
  if (!hasSpaceSensitivePaint) return false;

  final ({
    List<Map<String, Object?>> staticShapes,
    Map<String, Object?>? subTr
  })? extracted = _extractBakeableSubgroupParts(_list(sub['it']));
  if (extracted == null ||
      extracted.staticShapes.isEmpty ||
      extracted.subTr == null ||
      _hasNonOpaqueSubgroupOpacity(extracted.subTr!)) {
    return false;
  }

  final _SubgroupTransformProps trProps =
      _extractSubgroupTransform(extracted.subTr!);
  final (double ssx, double ssy) = _staticVec2(trProps.sProp, 100.0, 100.0);
  if (!trProps.isAnimated && (ssx - ssy).abs() <= 0.1) return false;

  final Set<double> kfFrames = <double>{};
  _collectSubgroupTransformKnots(trProps, kfFrames);
  final List<double> sampleFrames = kfFrames.length >= 2
      ? _buildSubdividedSampleFrames(kfFrames, stepFrames: 2.0, maxSteps: 24)
      : <double>[kfFrames.isNotEmpty ? kfFrames.first : 0.0];

  final List<int> bakedGids = _bakeSubgroupStaticShapes(
    extracted.staticShapes,
    trProps,
    sampleFrames,
    target,
    ctx,
  );
  if (bakedGids.isEmpty) return false;

  final IrComposition comp = ctx.doc.compositions[target.compIdx];
  comp.nodes.add(
    IrNode(
      id: comp.nodes.length,
      kind: NodeKind.shape,
      parentId: target.parentNodeId,
      name: sub['nm'] as String?,
      geometryIds: bakedGids,
      paintIds: target.paintIds,
    ),
  );
  return true;
}

({List<Map<String, Object?>> staticShapes, Map<String, Object?>? subTr})?
    _extractBakeableSubgroupParts(List<Object?> items) {
  final List<Map<String, Object?>> staticShapes = <Map<String, Object?>>[];
  Map<String, Object?>? subTr;
  for (final Object? raw in items) {
    if (raw is! Map<String, Object?> || raw['hd'] == true) continue;
    final String ty = (raw['ty'] as String?) ?? '';
    if (ty == 'sh') {
      final Map<String, Object?>? ks = _asMapOrNull(raw['ks']);
      if (ks == null ||
          _isAnimatedProp(ks) ||
          ks['k'] is! Map<String, Object?>) {
        return null;
      }
      staticShapes.add(ks['k']! as Map<String, Object?>);
    } else if (ty == 'tr') {
      subTr = raw;
    } else {
      return null;
    }
  }
  return (staticShapes: staticShapes, subTr: subTr);
}

List<int> _bakeSubgroupStaticShapes(
  List<Map<String, Object?>> staticShapes,
  _SubgroupTransformProps trProps,
  List<double> sampleFrames,
  _SubgroupBakeTarget target,
  _LottieContext ctx,
) {
  final List<int> bakedGids = <int>[];
  for (final Map<String, Object?> bezMap in staticShapes) {
    final (List<int> verbs, List<double> baseCoords) =
        _lottieBezierToPath(bezMap, preserveCubicTopology: true);
    if (verbs.isEmpty) continue;
    if (sampleFrames.length <= 1) {
      final List<double> c = List<double>.of(baseCoords);
      _evalSubgroupAffineAt(trProps, sampleFrames.first).applyToCoordinates(c);
      bakedGids.add(_addStaticPathGeometry(target.fillRule, verbs, c, ctx));
      continue;
    }
    final List<List<double>> coords = <List<double>>[
      for (final double f in sampleFrames)
        List<double>.of(baseCoords)
          ..let((List<double> c) =>
              _evalSubgroupAffineAt(trProps, f).applyToCoordinates(c)),
    ];
    bakedGids.add(
      _addFixedTopologyMorphGeometry(
        target.fillRule,
        verbs,
        sampleFrames,
        coords,
        ctx,
        compIdx: target.compIdx,
      ),
    );
  }
  return bakedGids;
}

extension _ListLetExt<T> on T {
  void let(void Function(T) fn) => fn(this);
}

/// Checks whether a child `gr` subgroup contains only geometry items
/// (`sh`/`rc`/`el`/`sr`/`gr`/`mm`/`op`/`zz`/`pb`/`tw`/`tr`) with no local
/// paints, repeaters, non-default blend mode, or non-100% opacity, so it can
/// be absorbed into an outer `mm` (Merge Paths) boolean operation.
bool _canAbsorbSubgroupForMerge(Map<String, Object?> sub) {
  if (_int(sub['bm'], 0) != 0) return false;
  for (final Object? raw in _list(sub['it'])) {
    if (raw is! Map<String, Object?> || raw['hd'] == true) continue;
    final String ty = (raw['ty'] as String?) ?? '';
    switch (ty) {
      case 'sh' || 'rc' || 'el' || 'sr' || 'mm' || 'op' || 'zz' || 'pb' || 'tw':
        break;
      case 'tr':
        if (_hasNonOpaqueSubgroupOpacity(raw)) return false;
      case 'gr':
        if (!_canAbsorbSubgroupForMerge(raw)) return false;
      default:
        return false;
    }
  }
  return true;
}

/// Compiles a paint-free `gr` subgroup into geometry IDs transformed into the
/// parent group's coordinate space so an outer `mm` (Merge Paths) can boolean-
/// merge shapes across child `gr` subgroups.
List<int> _extractGeometriesFromSubgroupForMerge(
  Map<String, Object?> sub,
  PathFillRule fillRule,
  _LottieContext ctx,
) {
  final List<int> localGids = <int>[];
  Map<String, Object?>? tr;
  for (final Object? raw in _list(sub['it'])) {
    if (raw is! Map<String, Object?> || raw['hd'] == true) continue;
    final String ty = (raw['ty'] as String?) ?? '';
    switch (ty) {
      case 'gr':
        localGids.addAll(
          _extractGeometriesFromSubgroupForMerge(raw, fillRule, ctx),
        );
      case 'tr':
        tr = raw;
      case 'sh' || 'rc' || 'el' || 'sr':
        final int? gid = _compilePrimitiveShapeItem(ty, raw, fillRule, ctx);
        if (gid != null) localGids.add(gid);
      case 'mm':
        final int mmMode = _int(raw['mm'], 1);
        if (mmMode >= 2 && mmMode <= 5 && localGids.length >= 2) {
          _applyMergePathsModifier(localGids, mmMode, fillRule, ctx);
        }
      case 'op' || 'zz' || 'pb' || 'tw':
        _applyGeometricShapeModifier(localGids, raw, ctx, kind: ty);
    }
  }
  if (localGids.isEmpty || tr == null) return localGids;
  _transformMergedSubgroupGeometries(localGids, tr, ctx);
  return localGids;
}

int? _compilePrimitiveShapeItem(
  String ty,
  Map<String, Object?> raw,
  PathFillRule fillRule,
  _LottieContext ctx,
) =>
    switch (ty) {
      'sh' => _compileShapePathProperty(_asMapOrNull(raw['ks']), fillRule, ctx),
      'rc' => _compileRectShape(raw, fillRule, ctx),
      'el' => _compileEllipseShape(raw, fillRule, ctx),
      'sr' => _compilePolystarShape(raw, fillRule, ctx),
      _ => null,
    };

void _transformMergedSubgroupGeometries(
  List<int> localGids,
  Map<String, Object?> tr,
  _LottieContext ctx,
) {
  final _SubgroupTransformProps trProps = _extractSubgroupTransform(tr);
  final Affine2D staticM = _evalSubgroupAffineAt(trProps, ctx.doc.inPoint);
  if (!trProps.isAnimated && staticM.isIdentity) return;

  for (final int gid in localGids) {
    if (gid < 0 || gid >= ctx.doc.geometries.length) continue;
    final bool gAnim = _isGeometryAnimated(gid, ctx);
    if (!trProps.isAnimated && !gAnim) {
      final IrGeometry baked = bakeParametricToPath(ctx.doc.geometries[gid]);
      final List<double> c = List<double>.of(baked.coordinates);
      staticM.applyToCoordinates(c);
      ctx.doc.geometries[gid] = IrGeometry(
        kind: GeometryKind.staticPath,
        fillRule: baked.fillRule,
        verbs: List<int>.of(baked.verbs),
        coordinates: c,
      );
      continue;
    }
    _bakeAnimatedSubgroupTransformForGeom(gid, trProps, ctx);
  }
}

void _bakeAnimatedSubgroupTransformForGeom(
  int gid,
  _SubgroupTransformProps trProps,
  _LottieContext ctx,
) {
  final Set<double> knots = <double>{};
  _collectSubgroupTransformKnots(trProps, knots);
  _collectGeometryTrackKnots(gid, ctx, knots);
  final List<double> frames = _sampleFramesFromKnotsOrSpan(knots, ctx.doc);
  final List<(List<int>, List<double>)> poses = <(List<int>, List<double>)>[];
  final List<double> validFrames = <double>[];
  for (final double fr in frames) {
    final IrGeometry baked =
        bakeParametricToPath(_sampleGeometryAtFrame(gid, fr, ctx));
    if (baked.verbs.isEmpty) continue;
    final List<double> c = List<double>.of(baked.coordinates);
    _evalSubgroupAffineAt(trProps, fr).applyToCoordinates(c);
    poses.add((baked.verbs, c));
    validFrames.add(fr);
  }
  _replaceGeometryWithHarmonizedMorph(gid, poses, validFrames, ctx);
}

/// Applies Lottie Merge Paths (`ty: "mm"`) boolean CSG (`mm`: 2=add, 3=sub,
/// 4=intersect, 5=xor) on both static and animated (`morphPath` / animated
/// parametric) geometries.
void _applyMergePathsModifier(
  List<int> geomIds,
  int mmMode,
  PathFillRule fillRule,
  _LottieContext ctx,
) {
  if (mmMode < 2 || mmMode > 5 || geomIds.length < 2) return;
  if (!geomIds.any((int id) => _isGeometryAnimated(id, ctx))) {
    final IrGeometry? merged = booleanMergeGeometries(
      <IrGeometry>[
        for (final int id in geomIds)
          if (id >= 0 && id < ctx.doc.geometries.length) ctx.doc.geometries[id],
      ],
      mmMode,
      fillRule: fillRule,
    );
    if (merged != null && merged.verbs.isNotEmpty) {
      final int newGid = ctx.doc.geometries.length;
      ctx.doc.geometries.add(merged);
      geomIds
        ..clear()
        ..add(newGid);
    }
    return;
  }
  _applyAnimatedMergePaths(geomIds, mmMode, fillRule, ctx);
}

void _applyAnimatedMergePaths(
  List<int> geomIds,
  int mmMode,
  PathFillRule fillRule,
  _LottieContext ctx,
) {
  final Set<double> knots = <double>{};
  for (final int id in geomIds) {
    _collectGeometryTrackKnots(id, ctx, knots);
  }
  final List<double> sampleFrames =
      _sampleFramesFromKnotsOrSpan(knots, ctx.doc);
  final List<(List<int>, List<double>)> poses = <(List<int>, List<double>)>[];
  final List<double> validFrames = <double>[];
  for (final double fr in sampleFrames) {
    final IrGeometry? merged = booleanMergeGeometries(
      <IrGeometry>[
        for (final int id in geomIds)
          if (id >= 0 && id < ctx.doc.geometries.length)
            _sampleGeometryAtFrame(id, fr, ctx),
      ],
      mmMode,
      fillRule: fillRule,
    );
    if (merged != null && merged.verbs.isNotEmpty) {
      poses.add((merged.verbs, merged.coordinates));
      validFrames.add(fr);
    }
  }
  if (poses.isEmpty) return;

  final int newGid = poses.length >= 2
      ? _addHarmonizedMorphGeometry(fillRule, poses, validFrames, ctx)
      : _addStaticPathGeometry(fillRule, poses.first.$1, poses.first.$2, ctx);
  geomIds
    ..clear()
    ..add(newGid);
}

/// Clones [geomIds] with [newFillRule], duplicating any geometry tracks so
/// sibling fills with distinct winding rules (`r: 1` vs `r: 2`) do not
/// clobber each other.
List<int> _cloneGeometriesWithFillRule(
  List<int> geomIds,
  PathFillRule newFillRule,
  _LottieContext ctx,
) {
  final List<int> cloned = <int>[];
  for (final int gid in geomIds) {
    if (gid < 0 || gid >= ctx.doc.geometries.length) continue;
    final IrGeometry src = ctx.doc.geometries[gid];
    final int newGid = ctx.doc.geometries.length;
    ctx.doc.geometries.add(
      IrGeometry(
        kind: src.kind,
        fillRule: newFillRule,
        verbs: List<int>.of(src.verbs),
        coordinates: List<double>.of(src.coordinates),
        params: List<double>.of(src.params),
        indices: List<int>.of(src.indices),
      ),
    );
    final List<IrTrack> srcTracks = ctx.anim.tracks
        .where(
          (IrTrack t) =>
              t.targetKind == TrackTargetKind.geometry && t.targetId == gid,
        )
        .toList();
    for (final IrTrack t in srcTracks) {
      ctx.anim.tracks.add(
        IrTrack(
          targetKind: t.targetKind,
          compositionIndex: t.compositionIndex,
          targetId: newGid,
          property: t.property,
          valueType: t.valueType,
          keyframes: List<IrKeyframe>.of(t.keyframes),
        ),
      );
    }
    cloned.add(newGid);
  }
  return cloned;
}

// ---------------------------------------------------------------------------
// Shape group compilation (`_compileShapeItems`)
// ---------------------------------------------------------------------------

void _compileShapeItems(
  List<Object?> items,
  int parentNodeId,
  int compIdx,
  _LottieContext ctx, {
  List<int> behindPaints = const <int>[],
  List<int> frontPaints = const <int>[],
  PathFillRule inheritedFillRule = PathFillRule.nonZero,
}) {
  final IrComposition comp = ctx.doc.compositions[compIdx];
  final PathFillRule groupFillRule =
      _resolveGroupFillRule(items, inheritedFillRule);
  final _ShapeGroupAccum acc = (
    geomIds: <int>[],
    indexedPaints: <(int, int)>[],
    effectIds: <int>[],
    animRepeaters: <Map<String, Object?>>[],
    subGroups: <(int, Map<String, Object?>)>[],
    absorbedSubGroups: <int>{},
    geoModifiers: <(int, String, Map<String, Object?>)>[],
  );
  final Map<String, Object?>? groupTransform =
      _collectShapeGroupItems(items, groupFillRule, acc, ctx);

  int effectiveParent = parentNodeId;
  if (groupTransform != null) {
    final int gId = comp.nodes.length;
    final IrNode grp = IrNode(
      id: gId,
      kind: NodeKind.group,
      parentId: parentNodeId,
    );
    _parseTransform(groupTransform, grp, compIdx, ctx);
    comp.nodes.add(grp);
    effectiveParent = gId;
  }

  final int childStartIdx = comp.nodes.length;
  _emitShapeSubGroups(
    acc,
    effectiveParent,
    compIdx,
    ctx,
    behindPaints: behindPaints,
    frontPaints: frontPaints,
    groupFillRule: groupFillRule,
  );

  final List<int> allPaints = <int>[
    ...behindPaints,
    for (int pi = acc.indexedPaints.length - 1; pi >= 0; pi--)
      acc.indexedPaints[pi].$2,
    ...frontPaints,
  ];
  final int directLeafStart = comp.nodes.length;
  if (acc.geomIds.isNotEmpty && allPaints.isNotEmpty) {
    _emitLeafShapeNodes(
      comp,
      effectiveParent,
      acc.geomIds,
      allPaints,
      acc.effectIds,
      groupFillRule,
      ctx,
    );
  }
  if (acc.effectIds.isNotEmpty) {
    // Propagate group-level trim/round/repeater modifiers down to every
    // descendant shape node created within child subgroups of this group.
    for (int ni = childStartIdx; ni < directLeafStart; ni++) {
      if (comp.nodes[ni].kind == NodeKind.shape) {
        comp.nodes[ni].effectIds.addAll(acc.effectIds);
      }
    }
  }
  for (final Map<String, Object?> rpRaw in acc.animRepeaters) {
    _applyAnimatedRepeaterToSubtree(
      rpRaw,
      (
        comp: comp,
        compIdx: compIdx,
        parentNodeId: effectiveParent,
        ctx: ctx,
      ),
      childStartIdx,
    );
  }
}

PathFillRule _resolveGroupFillRule(
  List<Object?> items,
  PathFillRule inherited,
) {
  for (final Object? raw in items) {
    if (raw is! Map<String, Object?> || raw['hd'] == true) continue;
    final String ty = (raw['ty'] as String?) ?? '';
    if (ty == 'fl' || ty == 'gf') {
      return _int(raw['r'], 1) == 2
          ? PathFillRule.evenOdd
          : PathFillRule.nonZero;
    }
  }
  return inherited;
}

Map<String, Object?>? _collectShapeGroupItems(
  List<Object?> items,
  PathFillRule groupFillRule,
  _ShapeGroupAccum acc,
  _LottieContext ctx,
) {
  Map<String, Object?>? groupTransform;
  for (int idx = 0; idx < items.length; idx++) {
    final Object? raw = items[idx];
    if (raw is! Map<String, Object?> || raw['hd'] == true) continue;
    final String ty = (raw['ty'] as String?) ?? '';
    switch (ty) {
      case 'gr':
        acc.subGroups.add((idx, raw));
      case 'tr':
        groupTransform = raw;
      case 'sh' || 'rc' || 'el' || 'sr':
        final int? gid =
            _compilePrimitiveShapeItem(ty, raw, groupFillRule, ctx);
        if (gid != null) acc.geomIds.add(gid);
      case 'fl':
        acc.indexedPaints.add((idx, _compileFill(raw, ctx)));
      case 'st':
        acc.indexedPaints.add((idx, _compileStroke(raw, ctx)));
      case 'gf':
        acc.indexedPaints.add((idx, _compileGradientFill(raw, ctx)));
      case 'gs':
        acc.indexedPaints.add((idx, _compileGradientStroke(raw, ctx)));
      case 'tm':
        acc.effectIds.add(_compileTrimPath(raw, ctx));
      case 'rd':
        acc.effectIds.add(_compileRoundCorners(raw, ctx));
      case 'rp':
        if (_shouldUnrollRepeater(raw)) {
          acc.animRepeaters.add(raw);
        } else {
          acc.effectIds.add(_compileRepeater(raw, ctx));
        }
      case 'mm':
        _applyGroupMergePaths(idx, raw, groupFillRule, acc, ctx);
      case 'op' || 'zz' || 'pb' || 'tw':
        acc.geoModifiers.add((idx, ty, raw));
        _applyGeometricShapeModifier(acc.geomIds, raw, ctx, kind: ty);
    }
  }
  return groupTransform;
}

void _applyGroupMergePaths(
  int idx,
  Map<String, Object?> raw,
  PathFillRule groupFillRule,
  _ShapeGroupAccum acc,
  _LottieContext ctx,
) {
  final int mmMode = _int(raw['mm'], 1);
  if (mmMode < 2 || mmMode > 5) return;
  for (final (int subIdx, Map<String, Object?> sub) in acc.subGroups) {
    if (subIdx >= idx ||
        acc.absorbedSubGroups.contains(subIdx) ||
        !_canAbsorbSubgroupForMerge(sub)) {
      continue;
    }
    final List<int> subGids =
        _extractGeometriesFromSubgroupForMerge(sub, groupFillRule, ctx);
    if (subGids.isNotEmpty) {
      acc.geomIds.addAll(subGids);
      acc.absorbedSubGroups.add(subIdx);
    }
  }
  if (acc.geomIds.length >= 2) {
    _applyMergePathsModifier(acc.geomIds, mmMode, groupFillRule, ctx);
  }
}

void _emitShapeSubGroups(
  _ShapeGroupAccum acc,
  int effectiveParent,
  int compIdx,
  _LottieContext ctx, {
  required List<int> behindPaints,
  required List<int> frontPaints,
  required PathFillRule groupFillRule,
}) {
  final IrComposition comp = ctx.doc.compositions[compIdx];
  // Emit nested groups in reverse (Lottie painter order within groups),
  // propagating parent-level paints in exact painter order.
  for (int i = acc.subGroups.length - 1; i >= 0; i--) {
    final (int subOrigIdx, Map<String, Object?> sub) = acc.subGroups[i];
    if (acc.absorbedSubGroups.contains(subOrigIdx)) continue;
    final (:List<int> subBehind, :List<int> subFront) =
        _partitionSubgroupPaints(
      acc.indexedPaints,
      subOrigIdx,
      behindPaints,
      frontPaints,
    );
    final int subNodeStart = comp.nodes.length;
    final bool baked = _tryBakeSubgroupWithOuterPaints(
      sub,
      (
        parentNodeId: effectiveParent,
        compIdx: compIdx,
        paintIds: <int>[...subBehind, ...subFront],
        fillRule: groupFillRule,
      ),
      ctx,
    );
    if (!baked) {
      final int subId = comp.nodes.length;
      comp.nodes.add(
        IrNode(
          id: subId,
          kind: NodeKind.group,
          parentId: effectiveParent,
          name: sub['nm'] as String?,
          blendMode: _mapBlendMode(_int(sub['bm'], 0)),
        ),
      );
      _compileShapeItems(
        _list(sub['it']),
        subId,
        compIdx,
        ctx,
        behindPaints: subBehind,
        frontPaints: subFront,
        inheritedFillRule: groupFillRule,
      );
    }
    if (acc.geoModifiers.isNotEmpty) {
      _propagateGeoModifiersToSubgroup(
        comp,
        subNodeStart,
        subOrigIdx,
        acc.geoModifiers,
        ctx,
      );
    }
  }
}

({List<int> subBehind, List<int> subFront}) _partitionSubgroupPaints(
  List<(int itemIdx, int paintId)> indexedPaints,
  int subOrigIdx,
  List<int> behindPaints,
  List<int> frontPaints,
) =>
    (
      subBehind: <int>[
        ...behindPaints,
        for (int pi = indexedPaints.length - 1; pi >= 0; pi--)
          if (indexedPaints[pi].$1 > subOrigIdx) indexedPaints[pi].$2,
      ],
      subFront: <int>[
        for (int pi = indexedPaints.length - 1; pi >= 0; pi--)
          if (indexedPaints[pi].$1 < subOrigIdx) indexedPaints[pi].$2,
        ...frontPaints,
      ],
    );

void _propagateGeoModifiersToSubgroup(
  IrComposition comp,
  int subNodeStart,
  int subOrigIdx,
  List<(int itemIdx, String kind, Map<String, Object?> raw)> geoModifiers,
  _LottieContext ctx,
) {
  final List<int> subDescGeomIds = <int>[];
  final Set<int> seenSubGids = <int>{};
  for (int ni = subNodeStart; ni < comp.nodes.length; ni++) {
    if (comp.nodes[ni].kind != NodeKind.shape) continue;
    for (final int gid in comp.nodes[ni].geometryIds) {
      if (seenSubGids.add(gid)) subDescGeomIds.add(gid);
    }
  }
  if (subDescGeomIds.isEmpty) return;
  for (final (int modIdx, String modKind, Map<String, Object?> modRaw)
      in geoModifiers) {
    if (modIdx > subOrigIdx) {
      _applyGeometricShapeModifier(
        subDescGeomIds,
        modRaw,
        ctx,
        kind: modKind,
      );
    }
  }
}

void _emitLeafShapeNodes(
  IrComposition comp,
  int effectiveParent,
  List<int> geomIds,
  List<int> allPaints,
  List<int> effectIds,
  PathFillRule groupFillRule,
  _LottieContext ctx,
) {
  final Set<PathFillRule> distinctRules = <PathFillRule>{
    for (final int pid in allPaints)
      if (ctx.fillRuleByPaintId[pid] case final PathFillRule r) r,
  };
  if (distinctRules.length <= 1) {
    if (distinctRules.length == 1) {
      _setGeometriesFillRule(geomIds, distinctRules.first, ctx);
    }
    comp.nodes.add(
      IrNode(
        id: comp.nodes.length,
        kind: NodeKind.shape,
        parentId: effectiveParent,
        geometryIds: geomIds,
        paintIds: allPaints,
        effectIds: effectIds,
      ),
    );
    return;
  }

  final List<(PathFillRule, List<int>)> runs =
      _splitPaintsByFillRuleRuns(allPaints, groupFillRule, ctx);
  bool reusedPrimaryGeoms = false;
  for (final (PathFillRule runRule, List<int> runPaints) in runs) {
    final List<int> runGeoms;
    if (!reusedPrimaryGeoms) {
      _setGeometriesFillRule(geomIds, runRule, ctx);
      runGeoms = geomIds;
      reusedPrimaryGeoms = true;
    } else {
      runGeoms = _cloneGeometriesWithFillRule(geomIds, runRule, ctx);
    }
    comp.nodes.add(
      IrNode(
        id: comp.nodes.length,
        kind: NodeKind.shape,
        parentId: effectiveParent,
        geometryIds: runGeoms,
        paintIds: runPaints,
        effectIds: List<int>.of(effectIds),
      ),
    );
  }
}

void _setGeometriesFillRule(
  List<int> geomIds,
  PathFillRule rule,
  _LottieContext ctx,
) {
  for (final int gid in geomIds) {
    if (gid >= 0 && gid < ctx.doc.geometries.length) {
      ctx.doc.geometries[gid].fillRule = rule;
    }
  }
}

List<(PathFillRule, List<int>)> _splitPaintsByFillRuleRuns(
  List<int> allPaints,
  PathFillRule fallbackRule,
  _LottieContext ctx,
) {
  final List<(PathFillRule, List<int>)> runs = <(PathFillRule, List<int>)>[];
  PathFillRule? curRule;
  List<int> curPaints = <int>[];
  for (final int pid in allPaints) {
    final PathFillRule? pr = ctx.fillRuleByPaintId[pid];
    if (pr != null && curRule != null && pr != curRule) {
      runs.add((curRule, curPaints));
      curPaints = <int>[pid];
      curRule = pr;
    } else {
      if (pr != null) curRule = pr;
      curPaints.add(pid);
    }
  }
  if (curPaints.isNotEmpty) {
    runs.add((curRule ?? fallbackRule, curPaints));
  }
  return runs;
}

// ---------------------------------------------------------------------------
// Parametric primitives (`rc`, `el`, `sr`) & Bezier paths (`sh`)
// ---------------------------------------------------------------------------

(List<int>, List<double>) _buildCcwRectPath(
  double px,
  double py,
  double sx,
  double sy,
  double r, {
  bool forceRoundedTopology = false,
}) {
  final double hw = sx * 0.5;
  final double hh = sy * 0.5;
  final double cr = r.clamp(0.0, math.min(hw.abs(), hh.abs()));
  const double k = 0.5522847498307936;
  final double x0 = px - hw, y0 = py - hh, x1 = px + hw, y1 = py + hh;
  if (!forceRoundedTopology && cr <= 1e-4) {
    return (
      <int>[
        PathVerb.moveTo,
        PathVerb.lineTo,
        PathVerb.lineTo,
        PathVerb.lineTo,
        PathVerb.close,
      ],
      <double>[x1, y0, x0, y0, x0, y1, x1, y1],
    );
  }
  final double o = cr * (1.0 - k);
  return (
    <int>[
      PathVerb.moveTo,
      PathVerb.lineTo,
      PathVerb.cubicTo,
      PathVerb.lineTo,
      PathVerb.cubicTo,
      PathVerb.lineTo,
      PathVerb.cubicTo,
      PathVerb.lineTo,
      PathVerb.cubicTo,
      PathVerb.close,
    ],
    <double>[
      x1 - cr,
      y0,
      x0 + cr,
      y0,
      x0 + o,
      y0,
      x0,
      y0 + o,
      x0,
      y0 + cr,
      x0,
      y1 - cr,
      x0,
      y1 - o,
      x0 + o,
      y1,
      x0 + cr,
      y1,
      x1 - cr,
      y1,
      x1 - o,
      y1,
      x1,
      y1 - o,
      x1,
      y1 - cr,
      x1,
      y0 + cr,
      x1,
      y0 + o,
      x1 - o,
      y0,
      x1 - cr,
      y0,
    ],
  );
}

(List<int>, List<double>) _buildCcwEllipsePath(
  double px,
  double py,
  double sx,
  double sy,
) {
  const double k = 0.5522847498307936;
  final double rx = sx * 0.5;
  final double ry = sy * 0.5;
  final double ox = rx * k;
  final double oy = ry * k;
  return (
    <int>[
      PathVerb.moveTo,
      PathVerb.cubicTo,
      PathVerb.cubicTo,
      PathVerb.cubicTo,
      PathVerb.cubicTo,
      PathVerb.close,
    ],
    <double>[
      px,
      py - ry,
      px - ox,
      py - ry,
      px - rx,
      py - oy,
      px - rx,
      py,
      px - rx,
      py + oy,
      px - ox,
      py + ry,
      px,
      py + ry,
      px + ox,
      py + ry,
      px + rx,
      py + oy,
      px + rx,
      py,
      px + rx,
      py - oy,
      px + ox,
      py - ry,
      px,
      py - ry,
    ],
  );
}

(List<int>, List<double>) _buildPolystarPath({
  required bool isStar,
  required double points,
  required double cx,
  required double cy,
  required double outerR,
  required double innerR,
  required double outerRound,
  required double innerRound,
  required double rotation,
  required bool ccw,
  bool forceCubic = false,
}) {
  final int pts = math.max(3, points.round());
  final bool hasRound = forceCubic ||
      outerRound.abs() > 1e-4 ||
      (isStar && innerRound.abs() > 1e-4);
  final int totalVerts = isStar ? pts * 2 : pts;
  final double dirSign = ccw ? -1.0 : 1.0;
  final double step = dirSign * (2.0 * math.pi) / totalVerts;
  if (!hasRound) {
    final List<int> verbs = <int>[];
    final List<double> coords = <double>[];
    for (int i = 0; i < totalVerts; i++) {
      final double angle = rotation - math.pi / 2.0 + i * step;
      final double r = (isStar && i.isOdd) ? innerR : outerR;
      verbs.add(i == 0 ? PathVerb.moveTo : PathVerb.lineTo);
      coords
          .addAll(<double>[cx + math.cos(angle) * r, cy + math.sin(angle) * r]);
    }
    verbs.add(PathVerb.close);
    return (verbs, coords);
  }
  return _buildRoundedPolystarPath(
    pts: pts,
    totalVerts: totalVerts,
    isStar: isStar,
    cx: cx,
    cy: cy,
    outerR: outerR,
    innerR: innerR,
    outerRound: outerRound,
    innerRound: innerRound,
    rotation: rotation,
    dirSign: dirSign,
    step: step,
  );
}

(List<int>, List<double>) _buildRoundedPolystarPath({
  required int pts,
  required int totalVerts,
  required bool isStar,
  required double cx,
  required double cy,
  required double outerR,
  required double innerR,
  required double outerRound,
  required double innerRound,
  required double rotation,
  required double dirSign,
  required double step,
}) {
  final List<(double x, double y, double tx, double ty)> verts =
      <(double, double, double, double)>[];
  for (int i = 0; i < totalVerts; i++) {
    final double angle = rotation - math.pi / 2.0 + i * step;
    final bool isInner = isStar && i.isOdd;
    final double r = isInner ? innerR : outerR;
    final double round = isInner ? innerRound : outerRound;
    final double tLen = (math.pi * r / pts) * (round / 100.0) * 0.5;
    verts.add((
      cx + math.cos(angle) * r,
      cy + math.sin(angle) * r,
      -math.sin(angle) * tLen * dirSign,
      math.cos(angle) * tLen * dirSign,
    ));
  }
  final List<int> verbs = <int>[PathVerb.moveTo];
  final List<double> coords = <double>[verts.first.$1, verts.first.$2];
  for (int i = 0; i < totalVerts; i++) {
    final (double x0, double y0, double tx0, double ty0) = verts[i];
    final (double x1, double y1, double tx1, double ty1) =
        verts[(i + 1) % totalVerts];
    verbs.add(PathVerb.cubicTo);
    coords.addAll(<double>[x0 + tx0, y0 + ty0, x1 - tx1, y1 - ty1, x1, y1]);
  }
  verbs.add(PathVerb.close);
  return (verbs, coords);
}

int _compileRectShape(
  Map<String, Object?> raw,
  PathFillRule fillRule,
  _LottieContext ctx,
) {
  final (double px, double py) = _staticVec2(raw['p'], 0, 0);
  final (double sx, double sy) = _staticVec2(raw['s'], 100, 100);
  final double r = _staticScalar(raw['r'], 0);
  final Map<String, Object?>? pProp = _asMapOrNull(raw['p']);
  final Map<String, Object?>? sProp = _asMapOrNull(raw['s']);
  final Map<String, Object?>? rProp = _asMapOrNull(raw['r']);
  final bool pAnim = pProp != null && _isAnimatedProp(pProp);
  final bool sAnim = sProp != null && _isAnimatedProp(sProp);
  final bool rAnim = rProp != null && _isAnimatedProp(rProp);

  if (_int(raw['d'], 1) == 3) {
    return _compileCcwRectShape(
      raw,
      fillRule,
      ctx,
      isAnimated: pAnim || sAnim || rAnim,
    );
  }

  final int gid = ctx.doc.geometries.length;
  ctx.doc.geometries.add(
    IrGeometry(
      kind: GeometryKind.rect,
      fillRule: fillRule,
      params: <double>[px - sx / 2, py - sy / 2, sx, sy, r, r],
    ),
  );
  if (sAnim) {
    _parseVec2AsScalarTracks(
      sProp,
      TrackTargetKind.geometry,
      gid,
      AnimatedProperty.sizeX,
      AnimatedProperty.sizeY,
      ctx: ctx,
    );
  }
  if (pAnim || sAnim) {
    // Lottie rects are anchored at center `p` with size `s`, while IR rect
    // params store top-left `(x, y) = (px - sx / 2, py - sy / 2)`.
    _emitRectTopLeftTrack(
      gid,
      (
        staticPx: px,
        staticPy: py,
        staticSx: sx,
        staticSy: sy,
        pProp: pAnim ? pProp : null,
        sProp: sAnim ? sProp : null,
      ),
      ctx,
    );
  }
  _parseScalarProperty(
    rProp,
    TrackTargetKind.geometry,
    gid,
    AnimatedProperty.cornerRadius,
    ctx: ctx,
  );
  return gid;
}

int _compileCcwRectShape(
  Map<String, Object?> raw,
  PathFillRule fillRule,
  _LottieContext ctx, {
  required bool isAnimated,
}) {
  final (double px, double py) = _staticVec2(raw['p'], 0, 0);
  final (double sx, double sy) = _staticVec2(raw['s'], 100, 100);
  final double r = _staticScalar(raw['r'], 0);
  if (!isAnimated) {
    final (List<int> verbs, List<double> coords) =
        _buildCcwRectPath(px, py, sx, sy, r);
    return _addStaticPathGeometry(fillRule, verbs, coords, ctx);
  }
  final Map<String, Object?>? pProp = _asMapOrNull(raw['p']);
  final Map<String, Object?>? sProp = _asMapOrNull(raw['s']);
  final Map<String, Object?>? rProp = _asMapOrNull(raw['r']);
  final Set<double> knots = <double>{};
  _collectPropKnots(pProp, knots);
  _collectPropKnots(sProp, knots);
  _collectPropKnots(rProp, knots);
  final List<double> sampleFrames = knots.length >= 2
      ? _buildSubdividedSampleFrames(knots, stepFrames: 2.0, maxSteps: 24)
      : <double>[ctx.doc.inPoint, ctx.doc.outPoint];
  final bool anyRounded = r > 1e-4 ||
      sampleFrames.any((double f) => _sampleAnimatedScalar(rProp, f, r) > 1e-4);
  List<int> baseVerbs = const <int>[];
  final List<List<double>> coords = <List<double>>[];
  for (final double f in sampleFrames) {
    final (double fx, double fy) = _sampleAnimatedVec2(pProp, f, px, py);
    final (double fsx, double fsy) = _sampleAnimatedVec2(sProp, f, sx, sy);
    final (List<int> v, List<double> c) = _buildCcwRectPath(
      fx,
      fy,
      fsx,
      fsy,
      _sampleAnimatedScalar(rProp, f, r),
      forceRoundedTopology: anyRounded,
    );
    if (baseVerbs.isEmpty) baseVerbs = v;
    coords.add(c);
  }
  return _addFixedTopologyMorphGeometry(
    fillRule,
    baseVerbs,
    sampleFrames,
    coords,
    ctx,
  );
}

typedef _RectTopLeftSpec = ({
  double staticPx,
  double staticPy,
  double staticSx,
  double staticSy,
  Map<String, Object?>? pProp,
  Map<String, Object?>? sProp,
});

void _emitRectTopLeftTrack(
  int gid,
  _RectTopLeftSpec spec,
  _LottieContext ctx,
) {
  if (spec.pProp == null && spec.sProp != null) {
    // Only `s` is animated: preserve exact keyframes & Bezier easing of `s`!
    _parseVec2AsScalarTracks(
      spec.sProp!,
      TrackTargetKind.geometry,
      gid,
      AnimatedProperty.positionX,
      AnimatedProperty.positionY,
      scale: -0.5,
      offsetX: spec.staticPx,
      offsetY: spec.staticPy,
      ctx: ctx,
    );
    return;
  }
  if (spec.pProp != null && spec.sProp == null) {
    // Only `p` is animated: preserve exact keyframes & Bezier easing of `p`!
    _parseVec2AsScalarTracks(
      spec.pProp!,
      TrackTargetKind.geometry,
      gid,
      AnimatedProperty.positionX,
      AnimatedProperty.positionY,
      offsetX: -spec.staticSx * 0.5,
      offsetY: -spec.staticSy * 0.5,
      ctx: ctx,
    );
    return;
  }

  // Both `p` and `s` are animated: sample `(px(t) - sx(t)/2, py(t) - sy(t)/2)`
  // over the union of keyframe times (subdividing spans with non-linear easing).
  final List<IrKeyframe> pKfs = _extractVec2Keyframes(spec.pProp!);
  final List<IrKeyframe> sKfs = _extractVec2Keyframes(spec.sProp!);
  if (pKfs.isEmpty && sKfs.isEmpty) return;

  final List<double> sampleTimes = _rectTopLeftSampleTimes(pKfs, sKfs);
  final List<IrKeyframe> posKfs = <IrKeyframe>[];
  for (final double t in sampleTimes) {
    final (double px, double py) =
        _evalVec2KeyframesAt(pKfs, t, spec.staticPx, spec.staticPy);
    final (double sx, double sy) =
        _evalVec2KeyframesAt(sKfs, t, spec.staticSx, spec.staticSy);
    posKfs.add(
      IrKeyframe(
        frame: t,
        valueType: KeyframeValueType.vec2,
        vec2X: px - sx * 0.5,
        vec2Y: py - sy * 0.5,
      ),
    );
  }
  _addIrTrack(
    ctx,
    (kind: TrackTargetKind.geometry, id: gid, compIdx: 0),
    AnimatedProperty.position,
    KeyframeValueType.vec2,
    posKfs,
  );
}

List<double> _rectTopLeftSampleTimes(
  List<IrKeyframe> pKfs,
  List<IrKeyframe> sKfs,
) {
  final Set<double> timeSet = <double>{
    for (final IrKeyframe k in pKfs) k.frame,
    for (final IrKeyframe k in sKfs) k.frame,
  };
  final List<double> times = timeSet.toList()..sort();
  final bool anyCubic = pKfs.any(
        (IrKeyframe k) => k.interpolation == InterpolationMode.cubicBezier,
      ) ||
      sKfs.any(
        (IrKeyframe k) => k.interpolation == InterpolationMode.cubicBezier,
      );
  if (!anyCubic) return times;
  final List<double> sampleTimes = <double>[];
  for (int i = 0; i < times.length; i++) {
    sampleTimes.add(times[i]);
    if (i + 1 >= times.length) continue;
    final double span = times[i + 1] - times[i];
    if (span <= 2.0) continue;
    final int steps = (span / 2.0).ceil();
    for (int step = 1; step < steps; step++) {
      sampleTimes.add(times[i] + span * (step / steps));
    }
  }
  return sampleTimes;
}

int _compileEllipseShape(
  Map<String, Object?> raw,
  PathFillRule fillRule,
  _LottieContext ctx,
) {
  final (double px, double py) = _staticVec2(raw['p'], 0, 0);
  final (double sx, double sy) = _staticVec2(raw['s'], 100, 100);
  final Map<String, Object?>? pProp = _asMapOrNull(raw['p']);
  final Map<String, Object?>? sProp = _asMapOrNull(raw['s']);

  if (_int(raw['d'], 1) == 3) {
    final bool isAnim = (pProp != null && _isAnimatedProp(pProp)) ||
        (sProp != null && _isAnimatedProp(sProp));
    if (!isAnim) {
      final (List<int> verbs, List<double> coords) =
          _buildCcwEllipsePath(px, py, sx, sy);
      return _addStaticPathGeometry(fillRule, verbs, coords, ctx);
    }
    final Set<double> knots = <double>{};
    _collectPropKnots(pProp, knots);
    _collectPropKnots(sProp, knots);
    final List<double> sampleFrames = knots.length >= 2
        ? _buildSubdividedSampleFrames(knots, stepFrames: 2.0, maxSteps: 24)
        : <double>[ctx.doc.inPoint, ctx.doc.outPoint];
    List<int> baseVerbs = const <int>[];
    final List<List<double>> coords = <List<double>>[];
    for (final double f in sampleFrames) {
      final (double fx, double fy) = _sampleAnimatedVec2(pProp, f, px, py);
      final (double fsx, double fsy) = _sampleAnimatedVec2(sProp, f, sx, sy);
      final (List<int> v, List<double> c) =
          _buildCcwEllipsePath(fx, fy, fsx, fsy);
      if (baseVerbs.isEmpty) baseVerbs = v;
      coords.add(c);
    }
    return _addFixedTopologyMorphGeometry(
      fillRule,
      baseVerbs,
      sampleFrames,
      coords,
      ctx,
    );
  }

  final int gid = ctx.doc.geometries.length;
  ctx.doc.geometries.add(
    IrGeometry(
      kind: GeometryKind.ellipse,
      fillRule: fillRule,
      params: <double>[px, py, sx / 2, sy / 2],
    ),
  );
  _parseVec2Property(
    pProp,
    TrackTargetKind.geometry,
    gid,
    AnimatedProperty.position,
    ctx: ctx,
  );
  if (sProp != null) {
    _parseVec2AsScalarTracks(
      sProp,
      TrackTargetKind.geometry,
      gid,
      AnimatedProperty.sizeX,
      AnimatedProperty.sizeY,
      scale: 0.5,
      ctx: ctx,
    );
  }
  return gid;
}

typedef _PolystarStaticParams = ({
  bool isStar,
  bool isCcw,
  double pts,
  double cx,
  double cy,
  double or,
  double ir,
  double os,
  double isRound,
  double rotDeg,
});

_PolystarStaticParams _readPolystarStaticParams(Map<String, Object?> raw) {
  final (double cx, double cy) = _staticVec2(raw['p'], 0, 0);
  final double or = _staticScalar(raw['or'], 50.0);
  return (
    isStar: _int(raw['sy'], 1) == 1,
    isCcw: _int(raw['d'], 1) == 3,
    pts: _staticScalar(raw['pt'], 5.0),
    cx: cx,
    cy: cy,
    or: or,
    ir: _staticScalar(raw['ir'], or * 0.5),
    os: _staticScalar(raw['os'], 0.0),
    isRound: _staticScalar(raw['is'], 0.0),
    rotDeg: _staticScalar(raw['r'], 0.0),
  );
}

int _compilePolystarShape(
  Map<String, Object?> raw,
  PathFillRule fillRule,
  _LottieContext ctx,
) {
  final _PolystarStaticParams sp = _readPolystarStaticParams(raw);
  final Map<String, Object?>? osProp = _asMapOrNull(raw['os']);
  final Map<String, Object?>? isProp = _asMapOrNull(raw['is']);
  final bool osAnim = osProp != null && _isAnimatedProp(osProp);
  final bool isAnim = sp.isStar && isProp != null && _isAnimatedProp(isProp);

  // Bake CCW polystars (`d == 3`) and animated roundness (`os`/`is`) into
  // staticPath / harmonized morphPath so winding and roundness animate cleanly.
  if (sp.isCcw || osAnim || isAnim) {
    return _compileBakedPolystarShape(raw, sp, fillRule, ctx);
  }

  final int gid = ctx.doc.geometries.length;
  ctx.doc.geometries.add(
    IrGeometry(
      kind: GeometryKind.polystar,
      fillRule: fillRule,
      params: <double>[
        sp.isStar ? 1.0 : 0.0,
        sp.pts,
        sp.cx,
        sp.cy,
        sp.or,
        sp.ir,
        sp.os,
        sp.isRound,
        sp.rotDeg * math.pi / 180.0,
      ],
    ),
  );
  _parseScalarProperty(
      raw['pt'], TrackTargetKind.geometry, gid, AnimatedProperty.starPoints,
      ctx: ctx);
  _parseVec2Property(
      raw['p'], TrackTargetKind.geometry, gid, AnimatedProperty.position,
      ctx: ctx);
  _parseScalarProperty(
      raw['or'], TrackTargetKind.geometry, gid, AnimatedProperty.outerRadius,
      ctx: ctx);
  _parseScalarProperty(
      raw['ir'], TrackTargetKind.geometry, gid, AnimatedProperty.innerRadius,
      ctx: ctx);
  _parseScalarProperty(
    raw['r'],
    TrackTargetKind.geometry,
    gid,
    AnimatedProperty.starRotation,
    scale: math.pi / 180.0,
    ctx: ctx,
  );
  return gid;
}

int _compileBakedPolystarShape(
  Map<String, Object?> raw,
  _PolystarStaticParams sp,
  PathFillRule fillRule,
  _LottieContext ctx,
) {
  final Map<String, Object?>? ptProp = _asMapOrNull(raw['pt']);
  final Map<String, Object?>? pProp = _asMapOrNull(raw['p']);
  final Map<String, Object?>? orProp = _asMapOrNull(raw['or']);
  final Map<String, Object?>? irProp =
      sp.isStar ? _asMapOrNull(raw['ir']) : null;
  final Map<String, Object?>? osProp = _asMapOrNull(raw['os']);
  final Map<String, Object?>? isProp =
      sp.isStar ? _asMapOrNull(raw['is']) : null;
  final Map<String, Object?>? rProp = _asMapOrNull(raw['r']);
  final List<Map<String, Object?>?> allProps = <Map<String, Object?>?>[
    ptProp,
    pProp,
    orProp,
    irProp,
    osProp,
    isProp,
    rProp,
  ];

  final bool anyAnim = allProps
      .any((Map<String, Object?>? p) => p != null && _isAnimatedProp(p));
  if (!anyAnim) {
    final (List<int> verbs, List<double> coords) = _buildPolystarPath(
      isStar: sp.isStar,
      points: sp.pts,
      cx: sp.cx,
      cy: sp.cy,
      outerR: sp.or,
      innerR: sp.ir,
      outerRound: sp.os,
      innerRound: sp.isRound,
      rotation: sp.rotDeg * math.pi / 180.0,
      ccw: sp.isCcw,
    );
    return _addStaticPathGeometry(fillRule, verbs, coords, ctx);
  }

  final Set<double> knots = <double>{};
  for (final Map<String, Object?>? p in allProps) {
    _collectPropKnots(p, knots);
  }
  final List<double> sampleFrames = knots.length >= 2
      ? _buildSubdividedSampleFrames(knots, stepFrames: 2.0, maxSteps: 24)
      : <double>[ctx.doc.inPoint, ctx.doc.outPoint];
  final bool forceCubic = (osProp != null && _isAnimatedProp(osProp)) ||
      (isProp != null && _isAnimatedProp(isProp)) ||
      sp.os.abs() > 1e-4 ||
      (sp.isStar && sp.isRound.abs() > 1e-4);
  final List<(List<int>, List<double>)> poses = <(List<int>, List<double>)>[
    for (final double f in sampleFrames)
      _samplePolystarPoseAt(raw, sp, f, forceCubic: forceCubic),
  ];
  return _addHarmonizedMorphGeometry(fillRule, poses, sampleFrames, ctx);
}

(List<int>, List<double>) _samplePolystarPoseAt(
  Map<String, Object?> raw,
  _PolystarStaticParams sp,
  double f, {
  required bool forceCubic,
}) {
  final (double fCx, double fCy) =
      _sampleAnimatedVec2(_asMapOrNull(raw['p']), f, sp.cx, sp.cy);
  return _buildPolystarPath(
    isStar: sp.isStar,
    points: _sampleAnimatedScalar(_asMapOrNull(raw['pt']), f, sp.pts),
    cx: fCx,
    cy: fCy,
    outerR: _sampleAnimatedScalar(_asMapOrNull(raw['or']), f, sp.or),
    innerR: sp.isStar
        ? _sampleAnimatedScalar(_asMapOrNull(raw['ir']), f, sp.ir)
        : sp.ir,
    outerRound: _sampleAnimatedScalar(_asMapOrNull(raw['os']), f, sp.os),
    innerRound: sp.isStar
        ? _sampleAnimatedScalar(_asMapOrNull(raw['is']), f, sp.isRound)
        : sp.isRound,
    rotation: _sampleAnimatedScalar(_asMapOrNull(raw['r']), f, sp.rotDeg) *
        math.pi /
        180.0,
    ccw: sp.isCcw,
    forceCubic: forceCubic,
  );
}

int? _compileShapePathProperty(
  Map<String, Object?>? prop,
  PathFillRule fillRule,
  _LottieContext ctx,
) {
  if (prop == null) return null;
  final Object? k = prop['k'];
  if (!_isAnimatedProp(prop) && k is Map<String, Object?>) {
    final (List<int> verbs, List<double> coords) = _lottieBezierToPath(k);
    return _addStaticPathGeometry(fillRule, verbs, coords, ctx);
  }
  if (k is! List<Object?> || k.isEmpty) return null;

  final List<(List<int>, List<double>)> rawShapes =
      <(List<int>, List<double>)>[];
  final List<IrKeyframe> kfs = <IrKeyframe>[];
  for (final _RawKeyframeEntry kf in _iterRawKeyframes(k)) {
    final Map<String, Object?>? bezMap = _extractBezierMap(kf.src);
    if (bezMap == null) continue;
    final (List<int> v, List<double> c) =
        _lottieBezierToPath(bezMap, preserveCubicTopology: true);
    if (v.isEmpty) continue;
    rawShapes.add((v, c));
    final _EasingSpec e = _parseEasingSpec(kf.item);
    kfs.add(
      IrKeyframe(
        frame: kf.frame,
        valueType: KeyframeValueType.floatList,
        interpolation: e.mode,
        easingX1: e.x1,
        easingY1: e.y1,
        easingX2: e.x2,
        easingY2: e.y2,
        floatListValue: c,
      ),
    );
  }
  if (rawShapes.isEmpty) return null;
  // H-IR-5: Harmonize mismatched vertex/segment counts across morph keyframes
  // via De Casteljau cubic subdivision so all 3 backends morph cleanly.
  final (List<int> baseVerbs, List<List<double>> harmonizedCoords) =
      harmonizeMorphPaths(rawShapes);
  for (int i = 0; i < kfs.length && i < harmonizedCoords.length; i++) {
    kfs[i].floatListValue = harmonizedCoords[i];
  }
  final int gid = ctx.doc.geometries.length;
  ctx.doc.geometries.add(
    IrGeometry(
      kind: kfs.length > 1 ? GeometryKind.morphPath : GeometryKind.staticPath,
      fillRule: fillRule,
      verbs: baseVerbs,
      coordinates: harmonizedCoords.first,
    ),
  );
  _addIrTrack(
    ctx,
    (kind: TrackTargetKind.geometry, id: gid, compIdx: 0),
    AnimatedProperty.pathVertices,
    KeyframeValueType.floatList,
    kfs,
  );
  return gid;
}

Map<String, Object?>? _extractBezierMap(Object? src) {
  if (src is List<Object?> &&
      src.isNotEmpty &&
      src.first is Map<String, Object?>) {
    return src.first! as Map<String, Object?>;
  }
  return src is Map<String, Object?> ? src : null;
}

(double, double) _bezierVertex(List<Object?> list, int i) {
  if (i >= list.length) return (0.0, 0.0);
  final Object? item = list[i];
  if (item is List<Object?> && item.length >= 2) {
    return (_num(item[0], 0.0), _num(item[1], 0.0));
  }
  return (0.0, 0.0);
}

(List<int>, List<double>) _lottieBezierToPath(
  Map<String, Object?> bez, {
  bool preserveCubicTopology = false,
}) {
  final List<Object?> verts = _list(bez['v']);
  final List<Object?> inTangents = _list(bez['i']);
  final List<Object?> outTangents = _list(bez['o']);
  final bool closed = bez['c'] == true;
  if (verts.isEmpty) return (<int>[], <double>[]);

  final (double x0, double y0) = _bezierVertex(verts, 0);
  final List<int> verbs = <int>[PathVerb.moveTo];
  final List<double> coords = <double>[x0, y0];

  for (int i = 1; i < verts.length; i++) {
    final (double px, double py) = _bezierVertex(verts, i - 1);
    final (double ox, double oy) = _bezierVertex(outTangents, i - 1);
    final (double nx, double ny) = _bezierVertex(verts, i);
    final (double ix, double iy) = _bezierVertex(inTangents, i);
    if (!preserveCubicTopology && _isZeroTangent(ox, oy, ix, iy)) {
      verbs.add(PathVerb.lineTo);
      coords.addAll(<double>[nx, ny]);
    } else {
      verbs.add(PathVerb.cubicTo);
      coords.addAll(<double>[px + ox, py + oy, nx + ix, ny + iy, nx, ny]);
    }
  }

  if (closed && verts.length > 1) {
    final int last = verts.length - 1;
    final (double px, double py) = _bezierVertex(verts, last);
    final (double ox, double oy) = _bezierVertex(outTangents, last);
    final (double ix, double iy) = _bezierVertex(inTangents, 0);
    if (!preserveCubicTopology && _isZeroTangent(ox, oy, ix, iy)) {
      // Straight closing edge: `PathVerb.close` closes directly to (x0, y0)
      // with an intact miter join at vertex 0.
      verbs.add(PathVerb.close);
    } else {
      verbs.add(PathVerb.cubicTo);
      coords.addAll(<double>[px + ox, py + oy, x0 + ix, y0 + iy, x0, y0]);
      verbs.add(PathVerb.close);
    }
  }
  return (verbs, coords);
}

bool _isZeroTangent(double ox, double oy, double ix, double iy) =>
    ox.abs() < 1e-6 && oy.abs() < 1e-6 && ix.abs() < 1e-6 && iy.abs() < 1e-6;

// ---------------------------------------------------------------------------
// Shape modifiers: Trim Path (`tm`), Round Corners (`rd`), Geometric (`op`/`zz`/`pb`/`tw`)
// ---------------------------------------------------------------------------

int _compileTrimPath(Map<String, Object?> raw, _LottieContext ctx) {
  final double s = _staticScalar(raw['s'], 0.0) / 100.0;
  final double e = _staticScalar(raw['e'], 100.0) / 100.0;
  final double o = _staticScalar(raw['o'], 0.0) / 360.0;
  final int mode = _int(raw['m'], 1) == 2
      ? TrimPathMode.individually.index
      : TrimPathMode.simultaneously.index;
  final int fxId = ctx.doc.effects.length;
  ctx.doc.effects.add(
    IrEffect(
      kind: EffectKind.trimPath,
      params: <double>[s, e, o],
      intParams: <int>[mode],
    ),
  );
  _parseScalarProperty(
      raw['s'], TrackTargetKind.effect, fxId, AnimatedProperty.trimStart,
      scale: 0.01, ctx: ctx);
  _parseScalarProperty(
      raw['e'], TrackTargetKind.effect, fxId, AnimatedProperty.trimEnd,
      scale: 0.01, ctx: ctx);
  _parseScalarProperty(
      raw['o'], TrackTargetKind.effect, fxId, AnimatedProperty.trimOffset,
      scale: 1.0 / 360.0, ctx: ctx);
  return fxId;
}

int _compileRoundCorners(Map<String, Object?> raw, _LottieContext ctx) {
  final int fxId = ctx.doc.effects.length;
  ctx.doc.effects.add(
    IrEffect(
      kind: EffectKind.roundCorners,
      params: <double>[_staticScalar(raw['r'], 0.0)],
    ),
  );
  _parseScalarProperty(
    raw['r'],
    TrackTargetKind.effect,
    fxId,
    AnimatedProperty.roundRadius,
    ctx: ctx,
  );
  return fxId;
}

void _applyGeometricShapeModifier(
  List<int> geomIds,
  Map<String, Object?> raw,
  _LottieContext ctx, {
  required String kind,
}) {
  if (geomIds.isEmpty) return;

  final (:bool isAnim, :Set<double> knots) =
      _inspectGeoModifierAnimation(kind, raw);
  for (final int gid in geomIds) {
    if (gid < 0 || gid >= ctx.doc.geometries.length) continue;
    final IrGeometry base = ctx.doc.geometries[gid];
    final bool geomIsAnim = _isGeometryAnimated(gid, ctx);
    if (!isAnim && !geomIsAnim) {
      final IrGeometry transformed =
          _evalGeoModifierOnce(kind, raw, base, ctx.doc.inPoint);
      if (transformed.verbs.isNotEmpty) {
        ctx.doc.geometries[gid] = transformed;
      }
      continue;
    }
    _bakeAnimatedGeoModifierForGeom(
      gid,
      kind,
      raw,
      knots,
      ctx,
    );
  }
}

({bool isAnim, Set<double> knots}) _inspectGeoModifierAnimation(
  String kind,
  Map<String, Object?> raw,
) {
  final List<String> keys = switch (kind) {
    'op' => const <String>['a', 'ml'],
    'zz' => const <String>['s', 'r', 'pt'],
    'pb' => const <String>['a'],
    'tw' => const <String>['a', 'c'],
    _ => const <String>[],
  };
  bool isAnim = false;
  final Set<double> knots = <double>{};
  for (final String k in keys) {
    final Map<String, Object?>? prop = _asMapOrNull(raw[k]);
    if (prop != null && _isAnimatedProp(prop)) {
      isAnim = true;
      _collectPropKnots(prop, knots);
    }
  }
  return (isAnim: isAnim, knots: knots);
}

double _evalGeoModifierPropAt(Object? prop, double frame, double fallback) {
  if (prop is num) return prop.toDouble();
  if (prop is! Map<String, Object?>) return fallback;
  return _sampleAnimatedScalar(prop, frame, fallback);
}

IrGeometry _evalGeoModifierOnce(
  String kind,
  Map<String, Object?> raw,
  IrGeometry g,
  double frame,
) =>
    switch (kind) {
      'op' => applyOffsetPathModifier(
          g,
          amount: _evalGeoModifierPropAt(raw['a'], frame, 0.0),
          lineJoin: _int(raw['lj'], 1),
          miterLimit: _evalGeoModifierPropAt(raw['ml'], frame, 4.0),
        ),
      'zz' => applyZigZagModifier(
          g,
          size: _evalGeoModifierPropAt(raw['s'], frame, 0.0),
          ridges: _evalGeoModifierPropAt(raw['r'], frame, 1.0),
          pointType: _evalGeoModifierPropAt(raw['pt'], frame, 1.0).round(),
        ),
      'pb' => applyPuckerBloatModifier(
          g,
          amountPercent: _evalGeoModifierPropAt(raw['a'], frame, 0.0),
        ),
      'tw' => () {
          final (double cx, double cy) =
              _sampleAnimatedVec2(_asMapOrNull(raw['c']), frame, 0.0, 0.0);
          return applyTwistModifier(
            g,
            angleDegrees: _evalGeoModifierPropAt(raw['a'], frame, 0.0),
            centerX: cx,
            centerY: cy,
          );
        }(),
      _ => g,
    };

void _bakeAnimatedGeoModifierForGeom(
  int gid,
  String kind,
  Map<String, Object?> raw,
  Set<double> modKnots,
  _LottieContext ctx,
) {
  final IrGeometry base = ctx.doc.geometries[gid];
  final bool geomIsAnim = _isGeometryAnimated(gid, ctx);
  final Set<double> allKnots = Set<double>.of(modKnots);
  if (geomIsAnim) _collectGeometryTrackKnots(gid, ctx, allKnots);
  final List<double> sampleFrames =
      _sampleFramesFromKnotsOrSpan(allKnots, ctx.doc);

  final List<(List<int>, List<double>)> poses = <(List<int>, List<double>)>[];
  final List<double> frames = <double>[];
  for (final double fr in sampleFrames) {
    final IrGeometry inputAtFrame =
        geomIsAnim ? _sampleGeometryAtFrame(gid, fr, ctx) : base;
    final IrGeometry tg = _evalGeoModifierOnce(kind, raw, inputAtFrame, fr);
    final (List<int>, List<double>)? pose = tg.verbs.isNotEmpty
        ? (tg.verbs, tg.coordinates)
        : _flattenGeometryToPathPose(tg);
    if (pose != null) {
      poses.add(pose);
      frames.add(fr);
    }
  }
  _replaceGeometryWithHarmonizedMorph(gid, poses, frames, ctx);
}

(List<int>, List<double>)? _flattenGeometryToPathPose(IrGeometry tg) {
  // Zero-effect frame on a parametric geometry (e.g. `op.a == 0` or `tw.a == 0`):
  // flatten the unmodified parametric shape to path verbs so the frame is
  // preserved instead of dropped.
  final List<List<(double, double)>> polys =
      flattenGeometryToPolygons(tg, tolerance: 0.25);
  if (polys.isEmpty) return null;
  final List<int> v = <int>[];
  final List<double> c = <double>[];
  for (final List<(double, double)> poly in polys) {
    if (poly.length < 2) continue;
    v.add(PathVerb.moveTo);
    c
      ..add(poly.first.$1)
      ..add(poly.first.$2);
    for (int pi = 1; pi < poly.length; pi++) {
      v.add(PathVerb.lineTo);
      c
        ..add(poly[pi].$1)
        ..add(poly[pi].$2);
    }
    v.add(PathVerb.close);
  }
  return v.isEmpty ? null : (v, c);
}
