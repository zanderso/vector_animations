// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'rive_frontend.dart';

int? _buildPaintForObj(
  _ArtboardCtx ctx,
  int paintObjIdx, {
  List<int>? shapeGeomIds,
}) {
  final _RivObject po = ctx.abObjs[paintObjIdx];
  final bool isVisible = po.u32(RivePropKey.paintIsVisible, 1) != 0;
  final bool isFill = po.typeKey == RiveTypeKey.fill;
  final CodecBlendMode paintBlend = _mapRiveBlendMode(
    po.u32(RivePropKey.paintBlendMode, 3),
  );
  final int? mutIdx = ctx.idx.mutatorByPaintObj[paintObjIdx];
  final ({int color, double opacity, int? shaderId}) resolved =
      _resolvePaintMutator(ctx, mutIdx, isVisible ? 1.0 : 0.0);

  final ({
    double width,
    double scale,
    double staticScale,
    int shapeObj
  }) stroke = _computeStrokeWidthForPaint(ctx, po, isFill);
  final ({List<double>? dashArray, double dashOffset}) dash = isFill
      ? (dashArray: null, dashOffset: 0.0)
      : _computeStrokeDashConfig(ctx, paintObjIdx, shapeGeomIds);

  final int pid = ctx.doc.paints.length;
  ctx.doc.paints.add(
    IrPaint(
      style: isFill ? CodecPaintStyle.fill : CodecPaintStyle.stroke,
      color: resolved.color,
      opacity: resolved.opacity,
      blendMode: paintBlend,
      shaderId: resolved.shaderId,
      strokeWidth: stroke.width,
      strokeCap: isFill
          ? CodecStrokeCap.butt
          : CodecStrokeCap.values[po.u32(RivePropKey.strokeCap, 0).clamp(0, 2)],
      strokeJoin: isFill
          ? CodecStrokeJoin.miter
          : CodecStrokeJoin
              .values[po.u32(RivePropKey.strokeJoin, 0).clamp(0, 2)],
      dashArray: dash.dashArray,
      dashOffset: dash.dashOffset,
    ),
  );
  if (stroke.scale != 1.0) {
    ctx.strokeWidthScaleByPaintId[pid] = stroke.scale;
  }
  if (stroke.shapeObj > 0) {
    ctx.nonScaledStrokePaints.add((pid, stroke.shapeObj, stroke.staticScale));
  }
  ctx.paintIdByObjIdx[paintObjIdx] = pid;
  if (mutIdx != null) {
    ctx.paintIdByObjIdx[mutIdx] = pid;
  }
  return pid;
}

({int color, double opacity, int? shaderId}) _resolvePaintMutator(
  _ArtboardCtx ctx,
  int? mutIdx,
  double baseOpacity,
) {
  if (mutIdx == null) {
    return (color: 0xFF747474, opacity: baseOpacity, shaderId: null);
  }
  final _RivObject mut = ctx.abObjs[mutIdx];
  if (mut.typeKey == RiveTypeKey.solidColor) {
    return (
      color: mut.u32(RivePropKey.colorValue, 0xFF747474),
      opacity: baseOpacity,
      shaderId: null,
    );
  }
  if (mut.typeKey != RiveTypeKey.linearGradient &&
      mut.typeKey != RiveTypeKey.radialGradient) {
    return (color: 0xFF747474, opacity: baseOpacity, shaderId: null);
  }
  final int shaderId = _buildGradientShaderForMutator(ctx, mutIdx, mut);
  return (
    color: 0xFFFFFFFF,
    opacity: baseOpacity * mut.flt(RivePropKey.paintOpacity, 1.0),
    shaderId: shaderId,
  );
}

int _buildGradientShaderForMutator(
  _ArtboardCtx ctx,
  int mutIdx,
  _RivObject mut,
) {
  final double sx = mut.flt(RivePropKey.gradStartX, 0.0);
  final double sy = mut.flt(RivePropKey.gradStartY, 0.0);
  final double ex = mut.flt(RivePropKey.gradEndX, 0.0);
  final double ey = mut.flt(RivePropKey.gradEndY, 0.0);

  final List<int> stopIdxs =
      List<int>.of(ctx.idx.stopsByGradObj[mutIdx] ?? const <int>[]);
  stopIdxs.sort(
    (int a, int b) => ctx.abObjs[a]
        .flt(RivePropKey.stopPosition, 0.0)
        .compareTo(ctx.abObjs[b].flt(RivePropKey.stopPosition, 0.0)),
  );
  final List<int> colors = <int>[];
  final List<double> stops = <double>[];
  for (final int si in stopIdxs) {
    colors.add(ctx.abObjs[si].u32(RivePropKey.stopColor, 0xFFFFFFFF));
    stops.add(
      ctx.abObjs[si].flt(RivePropKey.stopPosition, 0.0).clamp(0.0, 1.0),
    );
  }
  if (colors.isEmpty) {
    colors.addAll(<int>[0xFFFFFFFF, 0xFF000000]);
    stops.addAll(<double>[0.0, 1.0]);
  } else if (colors.length == 1) {
    colors.add(colors.first);
    stops.add(1.0);
  }
  final double radius =
      math.sqrt((ex - sx) * (ex - sx) + (ey - sy) * (ey - sy));
  final int shaderId = ctx.doc.shaders.length;
  ctx.doc.shaders.add(
    IrShader(
      kind: mut.typeKey == RiveTypeKey.radialGradient
          ? ShaderKind.radialGradient
          : ShaderKind.linearGradient,
      startX: sx,
      startY: sy,
      endX: ex,
      endY: ey,
      radius: radius,
      colors: colors,
      stops: stops,
    ),
  );
  ctx.shaderIdByObjIdx[mutIdx] = shaderId;
  for (int siIdx = 0; siIdx < stopIdxs.length; siIdx++) {
    ctx.stopIndexByObjIdx[stopIdxs[siIdx]] = (shaderId, siIdx);
  }
  return shaderId;
}

({double width, double scale, double staticScale, int shapeObj})
    _computeStrokeWidthForPaint(
  _ArtboardCtx ctx,
  _RivObject po,
  bool isFill,
) {
  if (isFill) {
    return (width: 1.0, scale: 1.0, staticScale: 0.0, shapeObj: -1);
  }
  double strokeWidth = po.flt(RivePropKey.thickness, 1.0);
  double strokeWidthScale = 1.0;
  double nonScaledStaticScale = 0.0;
  int nonScaledShapeObj = -1;
  if (po.u32(RivePropKey.transformAffectsStroke, 1) == 0) {
    final int shapeObjIdx = po.u32(RivePropKey.parentId, 0);
    if (shapeObjIdx > 0 && shapeObjIdx < ctx.sceneEnd) {
      final Affine2D w = ctx.staticWorld[shapeObjIdx];
      final double sx = math.sqrt(w.a * w.a + w.b * w.b);
      final double sy = math.sqrt(w.c * w.c + w.d * w.d);
      final double avgScale = (sx + sy) * 0.5;
      nonScaledShapeObj = shapeObjIdx;
      nonScaledStaticScale = avgScale > 1e-4 ? avgScale : 1.0;
      if (avgScale > 1e-4 && (avgScale - 1.0).abs() > 1e-4) {
        strokeWidthScale = 1.0 / avgScale;
        strokeWidth *= strokeWidthScale;
      }
    }
  }
  return (
    width: strokeWidth,
    scale: strokeWidthScale,
    staticScale: nonScaledStaticScale,
    shapeObj: nonScaledShapeObj,
  );
}

({List<double>? dashArray, double dashOffset}) _computeStrokeDashConfig(
  _ArtboardCtx ctx,
  int paintObjIdx,
  List<int>? shapeGeomIds,
) {
  final int? dashEffObj = ctx.idx.dashEffectByStrokeObj[paintObjIdx];
  if (dashEffObj == null) return (dashArray: null, dashOffset: 0.0);

  final _RivObject de = ctx.abObjs[dashEffObj];
  final List<int> dashObjs =
      ctx.idx.dashesByEffectObj[dashEffObj] ?? const <int>[];
  final bool offsetIsPct = de.u32(RivePropKey.dashOffsetIsPercentage, 0) != 0;
  final bool anyDashIsPct = dashObjs.any(
    (int dObj) =>
        ctx.abObjs[dObj].u32(RivePropKey.dashLengthIsPercentage, 0) != 0,
  );
  double shapePathLen = 0.0;
  if ((offsetIsPct || anyDashIsPct) &&
      shapeGeomIds != null &&
      shapeGeomIds.isNotEmpty) {
    shapePathLen = _estimateGeometriesArcLength(ctx.doc, shapeGeomIds);
    if (shapePathLen > 1e-4) {
      ctx.dashPathLenByEffectObj[dashEffObj] = shapePathLen;
    }
  }
  final double rawOffset = de.flt(690, 0.0);
  final double dashOffset = -(offsetIsPct && shapePathLen > 1e-4
      ? rawOffset * shapePathLen
      : rawOffset);
  final List<double> dVals = _collectDashLengths(ctx, dashObjs, shapePathLen);
  return (dashArray: dVals.isEmpty ? null : dVals, dashOffset: dashOffset);
}

List<double> _collectDashLengths(
  _ArtboardCtx ctx,
  List<int> dashObjs,
  double shapePathLen,
) {
  final List<double> dVals = <double>[];
  for (final int dObj in dashObjs) {
    final double rawLen = ctx.abObjs[dObj].flt(692, 0.0);
    final bool isPct =
        ctx.abObjs[dObj].u32(RivePropKey.dashLengthIsPercentage, 0) != 0;
    final double len =
        (isPct && shapePathLen > 1e-4) ? rawLen * shapePathLen : rawLen;
    if (len > 1e-3) dVals.add(len);
  }
  if (dVals.length == 1) dVals.add(dVals.first);
  return dVals;
}

int? _buildGeometryForPathObj(
  _ArtboardCtx ctx,
  int pathObjIdx, {
  PathFillRule fillRule = PathFillRule.nonZero,
  Affine2D? extraTransform,
  bool ignorePathTransform = false,
  bool allowHidden = false,
}) {
  final _RivObject po = ctx.abObjs[pathObjIdx];
  if (!allowHidden && (po.u32(RivePropKey.pathFlags, 0) & 1) != 0) {
    return null;
  }

  final IrTransform pathTf =
      ignorePathTransform ? IrTransform() : _extractTransform(po);
  final Affine2D totalAffine = _composePathToShapeAffine(
    ctx,
    po,
    pathTf,
    extraTransform,
  );
  final bool isAnimParam = ctx.keyed.keyedObjIds.contains(pathObjIdx);
  final bool isAnimParamPoly =
      ctx.keyed.keyedParamShapePaths.contains(pathObjIdx);
  final bool isAnimVerts =
      ctx.keyed.keyedVertexPaths.contains(pathObjIdx) || isAnimParamPoly;

  final int? directParamGid = _tryBuildAnimatedParamPrimitive(
    ctx,
    pathObjIdx,
    po,
    pathTf,
    fillRule: fillRule,
    isAnimParam: isAnimParam,
    extraTransform: extraTransform,
  );
  if (directParamGid != null) return directParamGid;

  final ({List<_RiveVertex>? verts, bool closed}) built =
      _extractRivePathVertices(ctx, pathObjIdx, po);
  final List<_RiveVertex>? pathVerts = built.verts;
  if (pathVerts == null || pathVerts.isEmpty) return null;

  final List<int> pathVIdxs =
      ctx.idx.verticesByPathObj[pathObjIdx] ?? const <int>[];
  final List<bool>? filletMask = _buildVertexFilletMask(
    ctx,
    pathObjIdx,
    pathVerts,
    pathVIdxs,
    closed: built.closed,
    isAnimVerts: isAnimVerts,
    isAnimParamPoly: isAnimParamPoly,
  );
  final (List<int> verbs, List<double> coords) = isAnimVerts
      ? _buildUniformCubicVerticesPath(
          pathVerts,
          built.closed,
          filletMask: filletMask,
        )
      : _buildExactRiveVerticesPath(pathVerts, built.closed);
  if (!totalAffine.isIdentity) {
    totalAffine.applyToCoordinates(coords);
  }

  final int gid = ctx.doc.geometries.length;
  ctx.doc.geometries.add(
    IrGeometry(
      kind: isAnimVerts ? GeometryKind.morphPath : GeometryKind.staticPath,
      fillRule: fillRule,
      verbs: verbs,
      coordinates: coords,
    ),
  );
  if (extraTransform == null) {
    _registerBuiltGeometry(
      ctx,
      pathObjIdx,
      gid,
      fillRule,
      totalAffine: totalAffine,
      pathVIdxs: pathVIdxs,
      closed: built.closed,
      isAnimVerts: isAnimVerts,
      isAnimParamPoly: isAnimParamPoly,
      filletMask: filletMask,
    );
  }
  return gid;
}

Affine2D _composePathToShapeAffine(
  _ArtboardCtx ctx,
  _RivObject po,
  IrTransform pathTf,
  Affine2D? extraTransform,
) {
  Affine2D localAffine = Affine2D.fromTransform(pathTf);
  int anc = po.u32(RivePropKey.parentId, 0);
  int hop = 0;
  while (anc > 0 &&
      anc < ctx.sceneEnd &&
      ctx.abObjs[anc].typeKey != RiveTypeKey.shape &&
      hop++ < 16) {
    localAffine = _objectLocalAffine(anc, ctx.abObjs).multiply(localAffine);
    anc = ctx.abObjs[anc].u32(RivePropKey.parentId, 0);
  }
  return extraTransform != null
      ? extraTransform.multiply(localAffine)
      : localAffine;
}

({double w, double h, double ox, double oy}) _readParamShapeBox(
  _RivObject po, {
  required bool centered,
}) {
  final double w =
      po.flt(RivePropKey.paramWidth, po.flt(RivePropKey.width, 0.0));
  final double h =
      po.flt(RivePropKey.paramHeight, po.flt(RivePropKey.height, 0.0));
  final double baseOx = -po.flt(RivePropKey.paramOriginX, 0.5) * w;
  final double baseOy = -po.flt(RivePropKey.paramOriginY, 0.5) * h;
  final double ox = centered ? baseOx + w / 2.0 : baseOx;
  final double oy = centered ? baseOy + h / 2.0 : baseOy;
  return (w: w, h: h, ox: ox, oy: oy);
}

int? _tryBuildAnimatedParamPrimitive(
  _ArtboardCtx ctx,
  int pathObjIdx,
  _RivObject po,
  IrTransform pathTf, {
  required PathFillRule fillRule,
  required bool isAnimParam,
  required Affine2D? extraTransform,
}) {
  if (!isAnimParam ||
      extraTransform != null ||
      pathTf.rotation != 0 ||
      pathTf.scaleX != 1 ||
      pathTf.scaleY != 1) {
    return null;
  }
  if (po.typeKey == RiveTypeKey.rectangle) {
    if (po.u32(RivePropKey.linkCornerRadius, 1) == 0) return null;
    final b = _readParamShapeBox(po, centered: false);
    final double rTL = po.flt(RivePropKey.cornerRadius, 0.0);
    return _recordPrimitiveGeometry(
      ctx,
      pathObjIdx,
      fillRule,
      IrGeometry(
        kind: GeometryKind.rect,
        fillRule: fillRule,
        params: <double>[
          pathTf.posX + b.ox,
          pathTf.posY + b.oy,
          b.w,
          b.h,
          rTL,
          rTL
        ],
      ),
    );
  }
  if (po.typeKey == RiveTypeKey.ellipse) {
    final b = _readParamShapeBox(po, centered: true);
    return _recordPrimitiveGeometry(
      ctx,
      pathObjIdx,
      fillRule,
      IrGeometry(
        kind: GeometryKind.ellipse,
        fillRule: fillRule,
        params: <double>[
          pathTf.posX + b.ox,
          pathTf.posY + b.oy,
          b.w / 2.0,
          b.h / 2.0
        ],
      ),
    );
  }
  return null;
}

int _recordPrimitiveGeometry(
  _ArtboardCtx ctx,
  int pathObjIdx,
  PathFillRule fillRule,
  IrGeometry geom,
) {
  final int gid = ctx.doc.geometries.length;
  ctx.doc.geometries.add(geom);
  ctx.geomIdByObjAndRule[(pathObjIdx, fillRule)] = gid;
  ctx.geomIdByObjIdx.putIfAbsent(pathObjIdx, () => gid);
  ctx.allGeomIdsByObjIdx.putIfAbsent(pathObjIdx, () => <int>[]).add(gid);
  return gid;
}

({List<_RiveVertex>? verts, bool closed}) _extractRivePathVertices(
  _ArtboardCtx ctx,
  int pathObjIdx,
  _RivObject po,
) {
  switch (po.typeKey) {
    case RiveTypeKey.rectangle:
      return (verts: _buildRectVerts(po), closed: true);
    case RiveTypeKey.ellipse:
      return (verts: _buildEllipseVerts(po), closed: true);
    case RiveTypeKey.triangle:
      return (verts: _buildTriangleVerts(po), closed: true);
    case RiveTypeKey.polygon:
      return (verts: _buildPolygonVerts(po), closed: true);
    case RiveTypeKey.star:
      return (verts: _buildStarVerts(po), closed: true);
    case RiveTypeKey.pointsPath:
      final bool closed = po.u32(RivePropKey.isClosed, 0) != 0;
      final List<int> vIdxs =
          ctx.idx.verticesByPathObj[pathObjIdx] ?? const <int>[];
      return (
        verts: <_RiveVertex>[
          for (final int vi in vIdxs) _vertexFromObj(ctx.abObjs[vi]),
        ],
        closed: closed,
      );
    default:
      return (verts: null, closed: true);
  }
}

List<_RiveVertex> _buildRectVerts(_RivObject po) {
  final b = _readParamShapeBox(po, centered: false);
  final bool linked = po.u32(RivePropKey.linkCornerRadius, 1) != 0;
  final double rTL = po.flt(RivePropKey.cornerRadius, 0.0);
  final double rTR = linked ? rTL : po.flt(RivePropKey.cornerRadiusTR, 0.0);
  final double rBR = linked ? rTL : po.flt(RivePropKey.cornerRadiusBR, 0.0);
  final double rBL = linked ? rTL : po.flt(RivePropKey.cornerRadiusBL, 0.0);
  return <_RiveVertex>[
    _RiveVertex.straight(b.ox, b.oy, rTL),
    _RiveVertex.straight(b.ox + b.w, b.oy, rTR),
    _RiveVertex.straight(b.ox + b.w, b.oy + b.h, rBR),
    _RiveVertex.straight(b.ox, b.oy + b.h, rBL),
  ];
}

List<_RiveVertex> _buildEllipseVerts(_RivObject po) {
  final b = _readParamShapeBox(po, centered: true);
  final double rx = b.w / 2.0;
  final double ry = b.h / 2.0;
  return <_RiveVertex>[
    _RiveVertex.cubic(
      b.ox,
      b.oy - ry,
      b.ox - rx * _kCircleConstant,
      b.oy - ry,
      b.ox + rx * _kCircleConstant,
      b.oy - ry,
    ),
    _RiveVertex.cubic(
      b.ox + rx,
      b.oy,
      b.ox + rx,
      b.oy - ry * _kCircleConstant,
      b.ox + rx,
      b.oy + ry * _kCircleConstant,
    ),
    _RiveVertex.cubic(
      b.ox,
      b.oy + ry,
      b.ox + rx * _kCircleConstant,
      b.oy + ry,
      b.ox - rx * _kCircleConstant,
      b.oy + ry,
    ),
    _RiveVertex.cubic(
      b.ox - rx,
      b.oy,
      b.ox - rx,
      b.oy + ry * _kCircleConstant,
      b.ox - rx,
      b.oy - ry * _kCircleConstant,
    ),
  ];
}

List<_RiveVertex> _buildTriangleVerts(_RivObject po) {
  final b = _readParamShapeBox(po, centered: false);
  return <_RiveVertex>[
    _RiveVertex.straight(b.ox + b.w / 2.0, b.oy, 0.0),
    _RiveVertex.straight(b.ox + b.w, b.oy + b.h, 0.0),
    _RiveVertex.straight(b.ox, b.oy + b.h, 0.0),
  ];
}

List<_RiveVertex> _buildPolygonVerts(_RivObject po) {
  final b = _readParamShapeBox(po, centered: true);
  final int pts = po.u32(RivePropKey.polygonPoints, 5).clamp(3, 64);
  final double cr = po.flt(RivePropKey.polygonCornerRadius, 0.0);
  return _buildRegularPolyRing(pts, b.ox, b.oy, b.w / 2.0, b.h / 2.0, cr);
}

List<_RiveVertex> _buildStarVerts(_RivObject po) {
  final b = _readParamShapeBox(po, centered: true);
  final int pts = po.u32(RivePropKey.polygonPoints, 5).clamp(3, 64);
  final double cr = po.flt(RivePropKey.polygonCornerRadius, 0.0);
  final double innerRatio = po.flt(RivePropKey.starInnerRadius, 0.5);
  return _buildStarPolyRing(
      pts, b.ox, b.oy, b.w / 2.0, b.h / 2.0, innerRatio, cr);
}

List<bool>? _buildVertexFilletMask(
  _ArtboardCtx ctx,
  int pathObjIdx,
  List<_RiveVertex> pathVerts,
  List<int> pathVIdxs, {
  required bool closed,
  required bool isAnimVerts,
  required bool isAnimParamPoly,
}) {
  if (!isAnimVerts) return null;
  final bool paramPolyHasRadius = isAnimParamPoly &&
      (ctx.keyed.keyedParamShapeCornerRadius.contains(pathObjIdx) ||
          pathVerts.any((_RiveVertex v) => v.radius > 0.0));
  return List<bool>.generate(
    pathVerts.length,
    (int i) =>
        !pathVerts[i].isCubic &&
        (closed || (i > 0 && i < pathVerts.length - 1)) &&
        (paramPolyHasRadius ||
            pathVerts[i].radius > 0.0 ||
            (i < pathVIdxs.length &&
                ctx.keyed.keyedRadiusVertexObjIds.contains(pathVIdxs[i]))),
    growable: false,
  );
}

void _registerBuiltGeometry(
  _ArtboardCtx ctx,
  int pathObjIdx,
  int gid,
  PathFillRule fillRule, {
  required Affine2D totalAffine,
  required List<int> pathVIdxs,
  required bool closed,
  required bool isAnimVerts,
  required bool isAnimParamPoly,
  required List<bool>? filletMask,
}) {
  ctx.geomIdByObjAndRule[(pathObjIdx, fillRule)] = gid;
  ctx.geomIdByObjIdx.putIfAbsent(pathObjIdx, () => gid);
  ctx.allGeomIdsByObjIdx.putIfAbsent(pathObjIdx, () => <int>[]).add(gid);
  if (isAnimParamPoly) {
    ctx.paramPolyAnimByPathObj.putIfAbsent(
      pathObjIdx,
      () => (gid, totalAffine, filletMask),
    );
  } else if (isAnimVerts) {
    ctx.vertexAnimByPathObj.putIfAbsent(
      pathObjIdx,
      () => _VertexAnimBinding(
        geometryId: gid,
        vertexObjIdxs: pathVIdxs,
        closed: closed,
        transform: totalAffine,
        filletMask: filletMask,
      ),
    );
  }
}

int? _getOrBuildPathGeometry(
  _ArtboardCtx ctx,
  int pathObjIdx, {
  PathFillRule fillRule = PathFillRule.nonZero,
  bool ignorePathTransform = false,
  bool allowHidden = false,
}) {
  final int? existing = ctx.geomIdByObjAndRule[(pathObjIdx, fillRule)];
  if (existing != null) return existing;
  return _buildGeometryForPathObj(
    ctx,
    pathObjIdx,
    fillRule: fillRule,
    ignorePathTransform: ignorePathTransform,
    allowHidden: allowHidden,
  );
}

List<int> _collectSourceShapes(_ArtboardCtx ctx, int sourceObjIdx) {
  final List<int> result = <int>[];
  final Set<int> walkVisited = <int>{};
  void walk(int idx) {
    if (idx < 0 || idx >= ctx.sceneEnd || !walkVisited.add(idx)) return;
    if (ctx.abObjs[idx].typeKey == RiveTypeKey.shape) result.add(idx);
    for (final int c in ctx.idx.childrenOf[idx] ?? const <int>[]) {
      walk(c);
    }
  }

  walk(sourceObjIdx);
  return result;
}

int _attachClippingShapes(
  _ArtboardCtx ctx, {
  required int clipOwnerObjIdx,
  required int targetNodeId,
  required int parentNodeId,
  required int parentObjIdx,
}) {
  final List<int> clips =
      ctx.idx.clipsByNodeObj[clipOwnerObjIdx] ?? const <int>[];
  if (clips.isEmpty) return targetNodeId;

  final List<IrMask> staticMasksForNode = <IrMask>[];
  final List<IrMask> staticMasksForParent = <IrMask>[];
  final List<(int, int, PathFillRule, bool)> animatedClips =
      <(int, int, PathFillRule, bool)>[];

  final bool ownerAnimated = ctx.keyed.keyedObjIds.contains(clipOwnerObjIdx);
  final Affine2D? invOwnerWorld = ctx.staticWorld[clipOwnerObjIdx].invert();
  final Affine2D? invParentWorld = ctx.staticWorld[parentObjIdx].invert();

  for (final int clipObjIdx in clips) {
    _processSingleClipShape(
      ctx,
      clipObjIdx: clipObjIdx,
      targetNodeId: targetNodeId,
      parentObjIdx: parentObjIdx,
      ownerAnimated: ownerAnimated,
      invOwnerWorld: invOwnerWorld,
      invParentWorld: invParentWorld,
      staticMasksForNode: staticMasksForNode,
      staticMasksForParent: staticMasksForParent,
      animatedClips: animatedClips,
    );
  }

  if (staticMasksForNode.isNotEmpty) {
    ctx.comp.nodes[targetNodeId].masks.addAll(staticMasksForNode);
  }

  int outerNodeId = targetNodeId;
  if (staticMasksForParent.isNotEmpty) {
    final int wrapperId = ctx.comp.nodes.length;
    ctx.comp.nodes.add(
      IrNode(
        id: wrapperId,
        kind: NodeKind.group,
        parentId: parentNodeId,
        name: '__clip_wrap_$clipOwnerObjIdx',
        masks: staticMasksForParent,
      ),
    );
    ctx.comp.nodes[targetNodeId].parentId = wrapperId;
    outerNodeId = wrapperId;
  }

  for (int acIdx = 0; acIdx < animatedClips.length; acIdx++) {
    outerNodeId = _emitAnimatedClipMatte(
      ctx,
      clipOwnerObjIdx: clipOwnerObjIdx,
      outerNodeId: outerNodeId,
      parentObjIdx: parentObjIdx,
      acIdx: acIdx,
      clipSpec: animatedClips[acIdx],
    );
  }
  return outerNodeId;
}

void _processSingleClipShape(
  _ArtboardCtx ctx, {
  required int clipObjIdx,
  required int targetNodeId,
  required int parentObjIdx,
  required bool ownerAnimated,
  required Affine2D? invOwnerWorld,
  required Affine2D? invParentWorld,
  required List<IrMask> staticMasksForNode,
  required List<IrMask> staticMasksForParent,
  required List<(int, int, PathFillRule, bool)> animatedClips,
}) {
  final _RivObject co = ctx.abObjs[clipObjIdx];
  final bool clipVisAnimated = ctx.keyed.keyedObjIds.contains(clipObjIdx);
  if (co.u32(RivePropKey.clippingIsVisible, 1) == 0 && !clipVisAnimated) return;
  final int sourceObj = co.u32(RivePropKey.clippingSourceId, -1);
  if (sourceObj < 0 || sourceObj >= ctx.sceneEnd) return;
  final PathFillRule rule = co.u32(RivePropKey.clippingFillRule, 0) == 1
      ? PathFillRule.evenOdd
      : PathFillRule.nonZero;

  final List<int> srcShapes = _collectSourceShapes(ctx, sourceObj);
  if (srcShapes.isEmpty) {
    if (co.u32(RivePropKey.clippingIsVisible, 1) != 0 && !clipVisAnimated) {
      ctx.comp.nodes[targetNodeId].visible = false;
    }
    return;
  }

  if (clipVisAnimated ||
      _isClipSourceRelativelyAnimated(
          ctx, parentObjIdx, sourceObj, srcShapes)) {
    animatedClips.add((clipObjIdx, sourceObj, rule, clipVisAnimated));
    return;
  }

  final IrMask? mask = _buildStaticClipMask(
    ctx,
    targetNodeId: targetNodeId,
    ownerAnimated: ownerAnimated,
    invOwnerWorld: invOwnerWorld,
    invParentWorld: invParentWorld,
    srcShapes: srcShapes,
    rule: rule,
  );
  if (mask == null) return;
  if (ownerAnimated) {
    staticMasksForParent.add(mask);
  } else {
    staticMasksForNode.add(mask);
  }
}

bool _isClipSourceRelativelyAnimated(
  _ArtboardCtx ctx,
  int parentObjIdx,
  int sourceObj,
  List<int> srcShapes,
) {
  final Set<int> ownerAncestors = _collectObjAncestors(ctx, parentObjIdx);
  final bool sourceAnimated = srcShapes.any(
    (int s) =>
        _hasAnimatedObjUpToStopSet(ctx, s, ownerAncestors) ||
        (ctx.idx.pathsByShapeObj[s]?.any(
              (int p) =>
                  ctx.keyed.keyedObjIds.contains(p) ||
                  ctx.keyed.keyedVertexPaths.contains(p),
            ) ??
            false),
  );
  if (sourceAnimated) return true;

  final Set<int> sourceAncestors = <int>{
    0,
    ..._collectObjAncestors(ctx, sourceObj)
  };
  int pa = parentObjIdx;
  final Set<int> pSeen = <int>{};
  while (pa > 0 &&
      pa < ctx.sceneEnd &&
      !sourceAncestors.contains(pa) &&
      pSeen.add(pa)) {
    if (ctx.keyed.keyedObjIds.contains(pa) ||
        ctx.idx.constraintsByOwnerObj.containsKey(pa)) {
      return true;
    }
    pa = ctx.abObjs[pa].u32(RivePropKey.parentId, 0);
  }
  return false;
}

Set<int> _collectObjAncestors(_ArtboardCtx ctx, int startObj) {
  final Set<int> out = <int>{};
  int cur = startObj;
  while (cur > 0 && cur < ctx.sceneEnd && out.add(cur)) {
    cur = ctx.abObjs[cur].u32(RivePropKey.parentId, 0);
  }
  return out;
}

bool _hasAnimatedObjUpToStopSet(
  _ArtboardCtx ctx,
  int startObj,
  Set<int> stopSet,
) {
  final Set<int> seen = <int>{};
  int c = startObj;
  while (c > 0 && c < ctx.sceneEnd && !stopSet.contains(c) && seen.add(c)) {
    if (ctx.keyed.keyedObjIds.contains(c)) return true;
    c = ctx.abObjs[c].u32(RivePropKey.parentId, 0);
  }
  return false;
}

IrMask? _buildStaticClipMask(
  _ArtboardCtx ctx, {
  required int targetNodeId,
  required bool ownerAnimated,
  required Affine2D? invOwnerWorld,
  required Affine2D? invParentWorld,
  required List<int> srcShapes,
  required PathFillRule rule,
}) {
  Affine2D? invTarget = ownerAnimated ? invParentWorld : invOwnerWorld;
  if (!ownerAnimated && invTarget != null) {
    final IrTransform nt = ctx.comp.nodes[targetNodeId].transform;
    if (nt.anchorX.abs() > 1e-4 || nt.anchorY.abs() > 1e-4) {
      invTarget = Affine2D(1.0, 0.0, 0.0, 1.0, nt.anchorX, nt.anchorY)
          .multiply(invTarget);
    }
  }
  if (invTarget == null) return null;

  final List<int> combinedVerbs = <int>[];
  final List<double> combinedCoords = <double>[];
  for (final int sObj in srcShapes) {
    final Affine2D rel = invTarget.multiply(ctx.staticWorld[sObj]);
    for (final int pObj in ctx.idx.pathsByShapeObj[sObj] ?? const <int>[]) {
      final int? tmpGid = _buildGeometryForPathObj(
        ctx,
        pObj,
        fillRule: rule,
        extraTransform: rel,
      );
      if (tmpGid != null) {
        final IrGeometry g = ctx.doc.geometries.removeLast();
        combinedVerbs.addAll(g.verbs);
        combinedCoords.addAll(g.coordinates);
      }
    }
  }
  if (combinedVerbs.isEmpty) return null;
  final int maskGid = ctx.doc.geometries.length;
  ctx.doc.geometries.add(
    IrGeometry(
      kind: GeometryKind.staticPath,
      fillRule: rule,
      verbs: combinedVerbs,
      coordinates: combinedCoords,
    ),
  );
  return IrMask(geometryId: maskGid, mode: MaskMode.intersect);
}

int _emitAnimatedClipMatte(
  _ArtboardCtx ctx, {
  required int clipOwnerObjIdx,
  required int outerNodeId,
  required int parentObjIdx,
  required int acIdx,
  required (int, int, PathFillRule, bool) clipSpec,
}) {
  final (
    int clipObjIdx,
    int sourceObj,
    PathFillRule rule,
    bool clipVisAnimated
  ) = clipSpec;
  int resolvedOuter = outerNodeId;
  if (acIdx > 0) {
    final int nextWrapId = ctx.comp.nodes.length;
    ctx.comp.nodes.add(
      IrNode(
        id: nextWrapId,
        kind: NodeKind.group,
        parentId: ctx.comp.nodes[resolvedOuter].parentId,
        name: '__clip_matte_nest_${clipOwnerObjIdx}_$acIdx',
      ),
    );
    ctx.comp.nodes[resolvedOuter].parentId = nextWrapId;
    resolvedOuter = nextWrapId;
  }
  final int whitePaintId = ctx.doc.paints.length;
  ctx.doc.paints.add(IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF));

  final ({List<int> srcChain, int lca}) lcaInfo =
      _findClipSourceLcaChain(ctx, parentObjIdx, sourceObj);
  int matteParent = ctx.artboardNodeId;
  int matteRootId = -1;
  if (clipVisAnimated) {
    matteRootId = _emitClipBypassMatteRoot(
      ctx,
      clipOwnerObjIdx,
      clipObjIdx,
      whitePaintId,
    );
    matteParent = matteRootId;
  }

  if (parentObjIdx != lcaInfo.lca) {
    final ({int matteRootId, int matteParent}) sp = _emitClipSpaceInverseChain(
      ctx,
      clipOwnerObjIdx: clipOwnerObjIdx,
      parentObjIdx: parentObjIdx,
      lca: lcaInfo.lca,
      matteRootId: matteRootId,
      matteParent: matteParent,
    );
    matteRootId = sp.matteRootId;
    matteParent = sp.matteParent;
  }

  if (lcaInfo.srcChain.isEmpty && sourceObj > 0 && sourceObj < ctx.sceneEnd) {
    final int nid = _emitClipLcaSourceNode(
      ctx,
      clipOwnerObjIdx: clipOwnerObjIdx,
      sourceObj: sourceObj,
      matteParent: matteParent,
      isRoot: matteRootId == -1,
      rule: rule,
      whitePaintId: whitePaintId,
    );
    if (matteRootId == -1) matteRootId = nid;
    matteParent = nid;
  }

  for (int k = lcaInfo.srcChain.length - 1; k >= 0; k--) {
    final int aObj = lcaInfo.srcChain[k];
    final int nid = _emitClipChainStepNode(
      ctx,
      clipOwnerObjIdx: clipOwnerObjIdx,
      aObj: aObj,
      isSource: k == 0,
      matteParent: matteParent,
      isRoot: matteRootId == -1,
      rule: rule,
      whitePaintId: whitePaintId,
    );
    if (matteRootId == -1) matteRootId = nid;
    matteParent = nid;
  }
  if (matteRootId >= 0) {
    ctx.comp.nodes[resolvedOuter].matteMode = MatteMode.alpha;
    ctx.comp.nodes[resolvedOuter].matteSourceNodeId = matteRootId;
  }
  return resolvedOuter;
}

({List<int> srcChain, int lca}) _findClipSourceLcaChain(
  _ArtboardCtx ctx,
  int parentObjIdx,
  int sourceObj,
) {
  final Set<int> parentAncestors = <int>{
    0,
    ..._collectObjAncestors(ctx, parentObjIdx),
  };
  final List<int> srcChain = <int>[];
  final Set<int> srcVisited = <int>{};
  int cur = sourceObj;
  int lca = 0;
  while (cur > 0 && cur < ctx.sceneEnd && srcVisited.add(cur)) {
    if (parentAncestors.contains(cur)) {
      lca = cur;
      break;
    }
    srcChain.add(cur);
    cur = ctx.abObjs[cur].u32(RivePropKey.parentId, 0);
  }
  return (srcChain: srcChain, lca: lca);
}

int _emitClipBypassMatteRoot(
  _ArtboardCtx ctx,
  int clipOwnerObjIdx,
  int clipObjIdx,
  int whitePaintId,
) {
  final int wrapId = ctx.comp.nodes.length;
  ctx.comp.nodes.add(
    IrNode(
      id: wrapId,
      kind: NodeKind.group,
      parentId: ctx.artboardNodeId,
      name: '__clip_matte_root_${clipOwnerObjIdx}_$clipObjIdx',
      isMatteSource: true,
    ),
  );
  final int bypassGeomId = ctx.doc.geometries.length;
  ctx.doc.geometries.add(
    IrGeometry(
      kind: GeometryKind.rect,
      params: <double>[-10000.0, -10000.0, 20000.0, 20000.0, 0.0, 0.0],
    ),
  );
  final int bypassNid = ctx.comp.nodes.length;
  final bool initBypass =
      ctx.abObjs[clipObjIdx].u32(RivePropKey.clippingIsVisible, 1) == 0;
  ctx.comp.nodes.add(
    IrNode(
      id: bypassNid,
      kind: NodeKind.shape,
      parentId: wrapId,
      name: '__clip_bypass_${clipOwnerObjIdx}_$clipObjIdx',
      visible: initBypass,
      geometryIds: <int>[bypassGeomId],
      paintIds: <int>[whitePaintId],
    ),
  );
  ctx.clipBypassNodeIdsByClipObj
      .putIfAbsent(clipObjIdx, () => <int>[])
      .add(bypassNid);
  return wrapId;
}

({int matteRootId, int matteParent}) _emitClipSpaceInverseChain(
  _ArtboardCtx ctx, {
  required int clipOwnerObjIdx,
  required int parentObjIdx,
  required int lca,
  required int matteRootId,
  required int matteParent,
}) {
  final List<int> parentToLcaChain = <int>[];
  final Set<int> pSeen = <int>{};
  int pCur = parentObjIdx;
  while (pCur > 0 && pCur < ctx.sceneEnd && pCur != lca && pSeen.add(pCur)) {
    parentToLcaChain.add(pCur);
    pCur = ctx.abObjs[pCur].u32(RivePropKey.parentId, 0);
  }
  int curRoot = matteRootId;
  int curParent = matteParent;
  for (int ci = 0; ci < parentToLcaChain.length; ci++) {
    final int stepObj = parentToLcaChain[ci];
    final int stepPar =
        (ci + 1 < parentToLcaChain.length) ? parentToLcaChain[ci + 1] : lca;
    final Affine2D? invStep = ctx.staticWorld[stepObj].invert();
    final Affine2D stepRel = invStep != null
        ? invStep.multiply(ctx.staticWorld[stepPar])
        : Affine2D.identity;
    final bool stepIsIdent = invStep != null && _isNearIdentityAffine(stepRel);
    if (!stepIsIdent ||
        ctx.keyed.keyedObjIds.contains(stepObj) ||
        ctx.hasSkeletalOrConstraints) {
      final dec = _decomposeAffine(stepRel);
      final int adjId = ctx.comp.nodes.length;
      ctx.comp.nodes.add(
        IrNode(
          id: adjId,
          kind: NodeKind.group,
          parentId: curParent,
          name: '__clip_matte_space_${clipOwnerObjIdx}_$stepObj',
          isMatteSource: curRoot == -1,
          transform: IrTransform(
            posX: dec.x,
            posY: dec.y,
            rotation: dec.rotation,
            scaleX: dec.scaleX,
            scaleY: dec.scaleY,
            skew: dec.skew,
          ),
        ),
      );
      if (curRoot == -1) curRoot = adjId;
      curParent = adjId;
      ctx.clipSpaceNodes.add((adjId, stepObj, stepPar, <int>[stepObj]));
    }
  }
  return (matteRootId: curRoot, matteParent: curParent);
}

bool _isNearIdentityAffine(Affine2D m) =>
    (m.a - 1.0).abs() < 1e-4 &&
    m.b.abs() < 1e-4 &&
    m.c.abs() < 1e-4 &&
    (m.d - 1.0).abs() < 1e-4 &&
    m.tx.abs() < 1e-3 &&
    m.ty.abs() < 1e-3;

int _emitClipLcaSourceNode(
  _ArtboardCtx ctx, {
  required int clipOwnerObjIdx,
  required int sourceObj,
  required int matteParent,
  required bool isRoot,
  required PathFillRule rule,
  required int whitePaintId,
}) {
  final int nid = ctx.comp.nodes.length;
  final bool isShape = ctx.abObjs[sourceObj].typeKey == RiveTypeKey.shape;
  ctx.comp.nodes.add(
    IrNode(
      id: nid,
      kind: isShape ? NodeKind.shape : NodeKind.group,
      parentId: matteParent,
      name: '__clip_matte_${clipOwnerObjIdx}_$sourceObj',
      isMatteSource: isRoot,
    ),
  );
  if (isShape) {
    _emitMatteShapeContent(
      ctx,
      clipOwnerObjIdx,
      sourceObj,
      nid,
      rule,
      whitePaintId,
    );
  } else {
    _emitDescendantMatteShapes(
      ctx,
      clipOwnerObjIdx,
      sourceObj,
      nid,
      rule,
      whitePaintId,
    );
  }
  return nid;
}

int _emitClipChainStepNode(
  _ArtboardCtx ctx, {
  required int clipOwnerObjIdx,
  required int aObj,
  required bool isSource,
  required int matteParent,
  required bool isRoot,
  required PathFillRule rule,
  required int whitePaintId,
}) {
  final int nid = ctx.comp.nodes.length;
  final bool isShape = ctx.abObjs[aObj].typeKey == RiveTypeKey.shape;
  ctx.comp.nodes.add(
    IrNode(
      id: nid,
      kind: isShape ? NodeKind.shape : NodeKind.group,
      parentId: matteParent,
      name: '__clip_matte_${clipOwnerObjIdx}_$aObj',
      isMatteSource: isRoot,
      transform: _extractBoneOrNodeTransform(aObj, ctx.abObjs),
    ),
  );
  if (isShape) {
    _emitMatteShapeContent(ctx, clipOwnerObjIdx, aObj, nid, rule, whitePaintId);
  }
  _bindNodeObj(ctx, aObj, nid);
  if (isSource && !isShape) {
    _emitDescendantMatteShapes(
      ctx,
      clipOwnerObjIdx,
      aObj,
      nid,
      rule,
      whitePaintId,
    );
  }
  return nid;
}

void _emitMatteShapeContent(
  _ArtboardCtx ctx,
  int clipOwnerObjIdx,
  int shapeObj,
  int matteNodeId,
  PathFillRule rule,
  int whitePaintId,
) {
  final List<int> sPaths = ctx.idx.pathsByShapeObj[shapeObj] ?? const <int>[];
  if (sPaths.any(ctx.keyed.keyedTransformObjIds.contains)) {
    _emitAnimPathMatteChildren(
      ctx,
      clipOwnerObjIdx,
      sPaths,
      matteNodeId,
      rule,
      whitePaintId,
    );
    return;
  }
  final List<int> gids = <int>[];
  for (final int pObj in sPaths) {
    final int? gid = _getOrBuildPathGeometry(
      ctx,
      pObj,
      fillRule: rule,
      ignorePathTransform: false,
    );
    if (gid != null) gids.add(gid);
  }
  ctx.comp.nodes[matteNodeId].geometryIds.addAll(gids);
  if (gids.isNotEmpty) {
    ctx.comp.nodes[matteNodeId].paintIds.add(whitePaintId);
  }
}

void _emitAnimPathMatteChildren(
  _ArtboardCtx ctx,
  int clipOwnerObjIdx,
  List<int> sPaths,
  int matteNodeId,
  PathFillRule rule,
  int whitePaintId,
) {
  ctx.comp.nodes[matteNodeId].kind = NodeKind.group;
  for (final int pObj in sPaths) {
    final bool animTf = ctx.keyed.keyedTransformObjIds.contains(pObj);
    final int? gid = _getOrBuildPathGeometry(
      ctx,
      pObj,
      fillRule: rule,
      ignorePathTransform: animTf,
    );
    if (gid == null) continue;
    final int childNid = ctx.comp.nodes.length;
    ctx.comp.nodes.add(
      IrNode(
        id: childNid,
        kind: NodeKind.shape,
        parentId: matteNodeId,
        name: '__clip_matte_path_${clipOwnerObjIdx}_$pObj',
        transform: animTf ? _extractTransform(ctx.abObjs[pObj]) : IrTransform(),
        geometryIds: <int>[gid],
        paintIds: <int>[whitePaintId],
      ),
    );
    if (animTf) _bindNodeObj(ctx, pObj, childNid);
  }
}

void _emitDescendantMatteShapes(
  _ArtboardCtx ctx,
  int clipOwnerObjIdx,
  int rootObj,
  int rootMatteNid,
  PathFillRule rule,
  int whitePaintId,
) {
  final Map<int, int> descNodeByObj = <int, int>{rootObj: rootMatteNid};
  for (final int sObj in _collectSourceShapes(ctx, rootObj)) {
    if (sObj == rootObj) continue;
    final List<int>? chain = _collectChainUpTo(ctx, sObj, rootObj);
    if (chain == null) continue;
    int pNid = rootMatteNid;
    for (int ci = chain.length - 1; ci >= 0; ci--) {
      final int mObj = chain[ci];
      if (ci > 0) {
        pNid = _ensureDescendantMatteGroup(
          ctx,
          clipOwnerObjIdx,
          mObj,
          pNid,
          descNodeByObj,
        );
      } else {
        final int snid = ctx.comp.nodes.length;
        ctx.comp.nodes.add(
          IrNode(
            id: snid,
            kind: NodeKind.shape,
            parentId: pNid,
            name: '__clip_matte_shape_$sObj',
            transform: _extractBoneOrNodeTransform(sObj, ctx.abObjs),
          ),
        );
        _emitMatteShapeContent(
          ctx,
          clipOwnerObjIdx,
          sObj,
          snid,
          rule,
          whitePaintId,
        );
        _bindNodeObj(ctx, sObj, snid);
        descNodeByObj[sObj] = snid;
      }
    }
  }
}

List<int>? _collectChainUpTo(_ArtboardCtx ctx, int startObj, int stopObj) {
  final List<int> chain = <int>[];
  int c = startObj;
  final Set<int> seen = <int>{};
  while (c > 0 && c < ctx.sceneEnd && c != stopObj && seen.add(c)) {
    chain.add(c);
    c = ctx.abObjs[c].u32(RivePropKey.parentId, 0);
  }
  return c == stopObj ? chain : null;
}

int _ensureDescendantMatteGroup(
  _ArtboardCtx ctx,
  int clipOwnerObjIdx,
  int mObj,
  int pNid,
  Map<int, int> descNodeByObj,
) {
  final int? existing = descNodeByObj[mObj];
  if (existing != null) return existing;
  final int midNid = ctx.comp.nodes.length;
  ctx.comp.nodes.add(
    IrNode(
      id: midNid,
      kind: NodeKind.group,
      parentId: pNid,
      name: '__clip_matte_grp_${clipOwnerObjIdx}_$mObj',
      transform: _extractBoneOrNodeTransform(mObj, ctx.abObjs),
    ),
  );
  _bindNodeObj(ctx, mObj, midNid);
  descNodeByObj[mObj] = midNid;
  return midNid;
}

typedef _ShapeFillSpec = (
  int paintId,
  int? featherObjIdx,
  CodecBlendMode blend
);
typedef _ShapeStrokeSpec = (
  int paintId,
  int? trimFxId,
  int? featherObjIdx,
  CodecBlendMode blend
);

void _attachPaintsToShapeNode(
  _ArtboardCtx ctx, {
  required int containerObjIdx,
  required int targetShapeNodeId,
  required int shapeNodeId,
  required int parentNodeId,
  required int? singleAnimatedPathObjIdx,
  int? splitMatteGroupId,
}) {
  final List<int> geomIds = ctx.comp.nodes[targetShapeNodeId].geometryIds;
  if (geomIds.isEmpty) return;

  final fillCol = _collectShapeFills(ctx, containerObjIdx);
  final strokeCol = _collectShapeStrokes(ctx, containerObjIdx, geomIds);

  if (fillCol.specialBeforePlain || strokeCol.orderSensitive) {
    _emitOrderedShapePaints(
      ctx,
      containerObjIdx: containerObjIdx,
      targetShapeNodeId: targetShapeNodeId,
      geomIds: geomIds,
      orderedFills: fillCol.ordered,
      orderedStrokes: strokeCol.ordered,
      splitMatteGroupId: splitMatteGroupId,
    );
    return;
  }

  if (fillCol.plainIds.isEmpty &&
      strokeCol.plainIds.isEmpty &&
      strokeCol.trimmed.isEmpty &&
      strokeCol.special.isEmpty &&
      fillCol.special.length == 1 &&
      _tryAttachSingleSpecialFillDirect(
        ctx,
        targetShapeNodeId,
        fillCol.special.first,
      )) {
    return;
  }

  _attachPlainAndTrimmedPaints(
    ctx,
    containerObjIdx: containerObjIdx,
    targetShapeNodeId: targetShapeNodeId,
    shapeNodeId: shapeNodeId,
    parentNodeId: parentNodeId,
    singleAnimatedPathObjIdx: singleAnimatedPathObjIdx,
    geomIds: geomIds,
    plainFillPaintIds: fillCol.plainIds,
    plainStrokePaintIds: strokeCol.plainIds,
    trimmedStrokes: strokeCol.trimmed,
    hasSpecialFills: fillCol.special.isNotEmpty,
  );

  for (int si = 0; si < fillCol.special.length; si++) {
    _emitSpecialFillChild(
      ctx,
      containerObjIdx: containerObjIdx,
      targetShapeNodeId: targetShapeNodeId,
      geomIds: geomIds,
      spec: fillCol.special[si],
      si: si,
      splitMatteGroupId: splitMatteGroupId,
    );
  }
  for (int si = 0; si < strokeCol.special.length; si++) {
    _emitSpecialStrokeChild(
      ctx,
      containerObjIdx: containerObjIdx,
      targetShapeNodeId: targetShapeNodeId,
      geomIds: geomIds,
      spec: strokeCol.special[si],
      si: si,
    );
  }
}

({
  List<_ShapeFillSpec> ordered,
  List<int> plainIds,
  List<_ShapeFillSpec> special,
  bool specialBeforePlain,
}) _collectShapeFills(_ArtboardCtx ctx, int containerObjIdx) {
  final List<int> fills =
      ctx.idx.fillsByContainerObj[containerObjIdx] ?? const <int>[];
  final List<_ShapeFillSpec> ordered = <_ShapeFillSpec>[];
  final List<int> plainIds = <int>[];
  final List<_ShapeFillSpec> special = <_ShapeFillSpec>[];
  bool seenSpecial = false;
  bool specialBeforePlain = false;

  for (final int fIdx in fills) {
    final int? pid = _buildPaintForObj(ctx, fIdx);
    if (pid == null) continue;
    final int? featherObjIdx = ctx.idx.featherByPaintObj[fIdx];
    final CodecBlendMode fillBlend = _mapRiveBlendMode(
      ctx.abObjs[fIdx].u32(RivePropKey.paintBlendMode, 3),
    );
    ordered.add((pid, featherObjIdx, fillBlend));
    if (featherObjIdx != null || fillBlend != CodecBlendMode.srcOver) {
      seenSpecial = true;
      special.add((pid, featherObjIdx, fillBlend));
    } else {
      if (seenSpecial) specialBeforePlain = true;
      plainIds.add(pid);
    }
  }
  return (
    ordered: ordered,
    plainIds: plainIds,
    special: special,
    specialBeforePlain: specialBeforePlain,
  );
}

({
  List<_ShapeStrokeSpec> ordered,
  List<int> plainIds,
  List<(int, int)> trimmed,
  List<_ShapeStrokeSpec> special,
  bool orderSensitive,
}) _collectShapeStrokes(
  _ArtboardCtx ctx,
  int containerObjIdx,
  List<int> geomIds,
) {
  final List<int> strokes =
      ctx.idx.strokesByContainerObj[containerObjIdx] ?? const <int>[];
  final List<_ShapeStrokeSpec> ordered = <_ShapeStrokeSpec>[];
  final List<int> plainIds = <int>[];
  final List<(int, int)> trimmed = <(int, int)>[];
  final List<_ShapeStrokeSpec> special = <_ShapeStrokeSpec>[];
  bool seenNonPlain = false;
  bool orderSensitive = false;

  for (final int sIdx in strokes) {
    final int? pid = _buildPaintForObj(ctx, sIdx, shapeGeomIds: geomIds);
    if (pid == null) continue;
    final int? featherObjIdx = _resolveActiveStrokeFeather(ctx, sIdx);
    final CodecBlendMode strokeBlend = _mapRiveBlendMode(
      ctx.abObjs[sIdx].u32(RivePropKey.paintBlendMode, 3),
    );
    final int? trimFxId = _buildStrokeTrimEffect(ctx, sIdx);
    ordered.add((pid, trimFxId, featherObjIdx, strokeBlend));
    if (featherObjIdx != null || strokeBlend != CodecBlendMode.srcOver) {
      seenNonPlain = true;
      special.add((pid, trimFxId, featherObjIdx, strokeBlend));
    } else if (trimFxId != null) {
      seenNonPlain = true;
      trimmed.add((pid, trimFxId));
    } else {
      if (seenNonPlain) orderSensitive = true;
      plainIds.add(pid);
    }
  }
  return (
    ordered: ordered,
    plainIds: plainIds,
    trimmed: trimmed,
    special: special,
    orderSensitive: orderSensitive,
  );
}

int? _resolveActiveStrokeFeather(_ArtboardCtx ctx, int strokeObjIdx) {
  final int? featherObjIdx = ctx.idx.featherByPaintObj[strokeObjIdx];
  if (featherObjIdx == null) return null;
  final _RivObject fo = ctx.abObjs[featherObjIdx];
  final double fSigma = fo.flt(RivePropKey.featherStrength, 12.0) * 0.5;
  final double fOffX = fo.flt(RivePropKey.featherOffsetX, 0.0);
  final double fOffY = fo.flt(RivePropKey.featherOffsetY, 0.0);
  if (fSigma <= 0.25 &&
      !ctx.keyed.keyedObjIds.contains(featherObjIdx) &&
      fOffX == 0.0 &&
      fOffY == 0.0) {
    return null;
  }
  return featherObjIdx;
}

int? _buildStrokeTrimEffect(_ArtboardCtx ctx, int strokeObjIdx) {
  final int? trimObjIdx = ctx.idx.trimByStrokeObj[strokeObjIdx];
  if (trimObjIdx == null) return null;
  final _RivObject to = ctx.abObjs[trimObjIdx];
  final int modeRaw = to.u32(RivePropKey.trimMode, 0);
  final int fxId = ctx.doc.effects.length;
  ctx.doc.effects.add(
    IrEffect(
      kind: EffectKind.trimPath,
      params: <double>[
        to.flt(RivePropKey.trimStart, 0.0),
        to.flt(RivePropKey.trimEnd, 0.0),
        to.flt(RivePropKey.trimOffset, 0.0),
      ],
      intParams: <int>[
        modeRaw == 1
            ? TrimPathMode.individually.index
            : TrimPathMode.simultaneously.index,
      ],
    ),
  );
  ctx.effectIdByObjIdx[trimObjIdx] = fxId;
  return fxId;
}

(double, double) _resolveFeatherLocalOffset(
  _ArtboardCtx ctx,
  int containerObjIdx,
  _RivObject fo,
) {
  final double offX = fo.flt(RivePropKey.featherOffsetX, 0.0);
  final double offY = fo.flt(RivePropKey.featherOffsetY, 0.0);
  final int space = fo.u32(RivePropKey.featherSpace, 0);
  if (space == 0 && (offX != 0.0 || offY != 0.0)) {
    final Affine2D? invW = ctx.staticWorld[containerObjIdx].invert();
    if (invW != null) {
      return (invW.a * offX + invW.c * offY, invW.b * offX + invW.d * offY);
    }
  }
  return (offX, offY);
}

int? _maybeAddFeatherBlurEffect(_ArtboardCtx ctx, int fObjIdx, double sigma) {
  if (sigma <= 0.25 && !ctx.keyed.keyedObjIds.contains(fObjIdx)) return null;
  final int blurFxId = ctx.doc.effects.length;
  ctx.doc.effects.add(
    IrEffect(kind: EffectKind.gaussianBlur, params: <double>[sigma, sigma]),
  );
  ctx.effectIdByObjIdx[fObjIdx] = blurFxId;
  return blurFxId;
}

int? _buildInnerFeatherComplement(
  _ArtboardCtx ctx,
  int containerObjIdx,
  List<int> shapeGeomIds,
  (double, double) localOff,
  double strength,
) {
  if (shapeGeomIds.length > 1) return null;
  if (ctx.abObjs[containerObjIdx].typeKey == RiveTypeKey.layoutComponent &&
      (_hasSourceToTargetDataBind(
              ctx.abObjs[containerObjIdx], RivePropKey.width) ||
          _hasSourceToTargetDataBind(
            ctx.abObjs[containerObjIdx],
            RivePropKey.height,
          ))) {
    return null;
  }

  final List<int> innerVerbs = <int>[];
  final List<double> innerCoords = <double>[];
  final List<double> bounds = <double>[
    double.infinity,
    double.infinity,
    double.negativeInfinity,
    double.negativeInfinity,
  ];
  for (final int gid in shapeGeomIds) {
    if (gid < 0 || gid >= ctx.doc.geometries.length) return null;
    if (!_appendGeomToFeatherContour(
      ctx.doc.geometries[gid],
      localOff.$1,
      localOff.$2,
      innerVerbs,
      innerCoords,
      bounds,
    )) {
      return null;
    }
  }
  if (!bounds[0].isFinite || !bounds[2].isFinite || innerVerbs.isEmpty) {
    return null;
  }
  final double pad = math.max(strength * 1.5, 4.0) +
      math.max(localOff.$1.abs(), localOff.$2.abs()) +
      4.0;
  final double ox0 = bounds[0] - pad;
  final double oy0 = bounds[1] - pad;
  final double ox1 = bounds[2] + pad;
  final double oy1 = bounds[3] + pad;
  final int compGid = ctx.doc.geometries.length;
  ctx.doc.geometries.add(
    IrGeometry(
      kind: GeometryKind.staticPath,
      fillRule: PathFillRule.evenOdd,
      verbs: <int>[
        PathVerb.moveTo,
        PathVerb.lineTo,
        PathVerb.lineTo,
        PathVerb.lineTo,
        PathVerb.close,
        ...innerVerbs,
      ],
      coordinates: <double>[
        ox0,
        oy0,
        ox1,
        oy0,
        ox1,
        oy1,
        ox0,
        oy1,
        ...innerCoords
      ],
    ),
  );
  return compGid;
}

bool _appendGeomToFeatherContour(
  IrGeometry g,
  double localOffX,
  double localOffY,
  List<int> innerVerbs,
  List<double> innerCoords,
  List<double> bounds,
) {
  void addShiftedPt(double x, double y) {
    if (x < bounds[0]) bounds[0] = x;
    if (y < bounds[1]) bounds[1] = y;
    if (x > bounds[2]) bounds[2] = x;
    if (y > bounds[3]) bounds[3] = y;
    innerCoords
      ..add(x + localOffX)
      ..add(y + localOffY);
  }

  switch (g.kind) {
    case GeometryKind.staticPath:
      innerVerbs.addAll(g.verbs);
      for (int i = 0; i + 1 < g.coordinates.length; i += 2) {
        addShiftedPt(g.coordinates[i], g.coordinates[i + 1]);
      }
      return true;
    case GeometryKind.rect:
      return _appendRectToFeatherContour(g, innerVerbs, addShiftedPt);
    case GeometryKind.ellipse:
      return _appendEllipseToFeatherContour(g, innerVerbs, addShiftedPt);
    default:
      return false;
  }
}

bool _appendRectToFeatherContour(
  IrGeometry g,
  List<int> innerVerbs,
  void Function(double, double) addShiftedPt,
) {
  if (g.params.length < 4) return false;
  final double rx = g.params[0];
  final double ry = g.params[1];
  final double rw = g.params[2];
  final double rh = g.params[3];
  final double radX =
      (g.params.length > 4 ? g.params[4] : 0.0).clamp(0.0, rw * 0.5);
  final double radY =
      (g.params.length > 5 ? g.params[5] : radX).clamp(0.0, rh * 0.5);
  if (radX <= 1e-4 && radY <= 1e-4) {
    innerVerbs.addAll(const <int>[
      PathVerb.moveTo,
      PathVerb.lineTo,
      PathVerb.lineTo,
      PathVerb.lineTo,
      PathVerb.close,
    ]);
    addShiftedPt(rx, ry);
    addShiftedPt(rx + rw, ry);
    addShiftedPt(rx + rw, ry + rh);
    addShiftedPt(rx, ry + rh);
    return true;
  }
  final double kx = radX * _kCircleConstant;
  final double ky = radY * _kCircleConstant;
  final double x1 = rx + rw;
  final double y1 = ry + rh;
  innerVerbs.addAll(const <int>[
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
  ]);
  addShiftedPt(rx + radX, ry);
  addShiftedPt(x1 - radX, ry);
  addShiftedPt(x1 - radX + kx, ry);
  addShiftedPt(x1, ry + radY - ky);
  addShiftedPt(x1, ry + radY);
  addShiftedPt(x1, y1 - radY);
  addShiftedPt(x1, y1 - radY + ky);
  addShiftedPt(x1 - radX + kx, y1);
  addShiftedPt(x1 - radX, y1);
  addShiftedPt(rx + radX, y1);
  addShiftedPt(rx + radX - kx, y1);
  addShiftedPt(rx, y1 - radY + ky);
  addShiftedPt(rx, y1 - radY);
  addShiftedPt(rx, ry + radY);
  addShiftedPt(rx, ry + radY - ky);
  addShiftedPt(rx + radX - kx, ry);
  addShiftedPt(rx + radX, ry);
  return true;
}

bool _appendEllipseToFeatherContour(
  IrGeometry g,
  List<int> innerVerbs,
  void Function(double, double) addShiftedPt,
) {
  if (g.params.length < 4) return false;
  final double cx = g.params[0];
  final double cy = g.params[1];
  final double erx = g.params[2];
  final double ery = g.params[3];
  final double kx = erx * _kCircleConstant;
  final double ky = ery * _kCircleConstant;
  innerVerbs.addAll(const <int>[
    PathVerb.moveTo,
    PathVerb.cubicTo,
    PathVerb.cubicTo,
    PathVerb.cubicTo,
    PathVerb.cubicTo,
    PathVerb.close,
  ]);
  addShiftedPt(cx, cy - ery);
  addShiftedPt(cx + kx, cy - ery);
  addShiftedPt(cx + erx, cy - ky);
  addShiftedPt(cx + erx, cy);
  addShiftedPt(cx + erx, cy + ky);
  addShiftedPt(cx + kx, cy + ery);
  addShiftedPt(cx, cy + ery);
  addShiftedPt(cx - kx, cy + ery);
  addShiftedPt(cx - erx, cy + ky);
  addShiftedPt(cx - erx, cy);
  addShiftedPt(cx - erx, cy - ky);
  addShiftedPt(cx - kx, cy - ery);
  addShiftedPt(cx, cy - ery);
  return true;
}

void _emitSpecialFillChild(
  _ArtboardCtx ctx, {
  required int containerObjIdx,
  required int targetShapeNodeId,
  required List<int> geomIds,
  required _ShapeFillSpec spec,
  required int si,
  int? splitMatteGroupId,
}) {
  final (int pid, int? fObjIdx, CodecBlendMode fillBlend) = spec;
  if (fillBlend != CodecBlendMode.srcOver) {
    ctx.doc.paints[pid].blendMode = CodecBlendMode.srcOver;
  }
  if (fObjIdx == null) {
    ctx.comp.nodes.add(
      IrNode(
        id: ctx.comp.nodes.length,
        kind: NodeKind.shape,
        parentId: targetShapeNodeId,
        name: '__fill_blend_${containerObjIdx}_$si',
        blendMode: fillBlend,
        geometryIds: List<int>.of(geomIds),
        paintIds: <int>[pid],
      ),
    );
    return;
  }
  final _RivObject fo = ctx.abObjs[fObjIdx];
  final double strength = fo.flt(RivePropKey.featherStrength, 12.0);
  final (double localOffX, double localOffY) =
      _resolveFeatherLocalOffset(ctx, containerObjIdx, fo);
  final double sigma = strength * 0.5;
  if (fo.u32(RivePropKey.featherInner, 0) != 0) {
    _emitInnerFeatherFillChild(
      ctx,
      containerObjIdx: containerObjIdx,
      targetShapeNodeId: targetShapeNodeId,
      geomIds: geomIds,
      pid: pid,
      fObjIdx: fObjIdx,
      fillBlend: fillBlend,
      si: si,
      localOff: (localOffX, localOffY),
      strength: strength,
      sigma: sigma,
      splitMatteGroupId: splitMatteGroupId,
    );
    return;
  }
  final int? blurFxId = _maybeAddFeatherBlurEffect(ctx, fObjIdx, sigma);
  ctx.comp.nodes.add(
    IrNode(
      id: ctx.comp.nodes.length,
      kind: NodeKind.shape,
      parentId: targetShapeNodeId,
      name: '__outer_feather_${containerObjIdx}_$si',
      blendMode: fillBlend,
      transform: IrTransform(posX: localOffX, posY: localOffY),
      geometryIds: List<int>.of(geomIds),
      paintIds: <int>[pid],
      effectIds: <int>[if (blurFxId != null) blurFxId],
    ),
  );
}

void _emitInnerFeatherFillChild(
  _ArtboardCtx ctx, {
  required int containerObjIdx,
  required int targetShapeNodeId,
  required List<int> geomIds,
  required int pid,
  required int fObjIdx,
  required CodecBlendMode fillBlend,
  required int si,
  required (double, double) localOff,
  required double strength,
  required double sigma,
  int? splitMatteGroupId,
}) {
  final int? compGid = splitMatteGroupId != null
      ? null
      : _buildInnerFeatherComplement(
          ctx,
          containerObjIdx,
          geomIds,
          localOff,
          strength,
        );
  if (compGid != null) {
    final int? blurFxId = _maybeAddFeatherBlurEffect(ctx, fObjIdx, sigma);
    final int clipGrpId = ctx.comp.nodes.length;
    ctx.comp.nodes.add(
      IrNode(
        id: clipGrpId,
        kind: NodeKind.group,
        parentId: targetShapeNodeId,
        name: '__inner_feather_clip_${containerObjIdx}_$si',
        masks: <IrMask>[
          for (final int gid in geomIds)
            IrMask(geometryId: gid, mode: MaskMode.add),
        ],
      ),
    );
    ctx.comp.nodes.add(
      IrNode(
        id: ctx.comp.nodes.length,
        kind: NodeKind.shape,
        parentId: clipGrpId,
        name: '__inner_feather_rim_${containerObjIdx}_$si',
        blendMode: fillBlend,
        geometryIds: <int>[compGid],
        paintIds: <int>[pid],
        effectIds: <int>[if (blurFxId != null) blurFxId],
      ),
    );
    return;
  }
  final int liveFxId = ctx.doc.effects.length;
  ctx.doc.effects.add(
    IrEffect(
      kind: EffectKind.gaussianBlur,
      params: <double>[sigma, sigma, localOff.$1, localOff.$2],
      intParams: <int>[1],
    ),
  );
  ctx.effectIdByObjIdx[fObjIdx] = liveFxId;
  ctx.comp.nodes.add(
    IrNode(
      id: ctx.comp.nodes.length,
      kind: NodeKind.shape,
      parentId: targetShapeNodeId,
      name: '__inner_feather_rim_${containerObjIdx}_$si',
      blendMode: fillBlend,
      matteMode: splitMatteGroupId != null ? MatteMode.alpha : MatteMode.none,
      matteSourceNodeId: splitMatteGroupId ?? -1,
      geometryIds:
          splitMatteGroupId != null ? const <int>[] : List<int>.of(geomIds),
      paintIds: <int>[pid],
      effectIds: <int>[liveFxId],
    ),
  );
}

void _emitSpecialStrokeChild(
  _ArtboardCtx ctx, {
  required int containerObjIdx,
  required int targetShapeNodeId,
  required List<int> geomIds,
  required _ShapeStrokeSpec spec,
  required int si,
}) {
  final (int spid, int? tfx, int? fObjIdx, CodecBlendMode sBlend) = spec;
  double localOffX = 0.0;
  double localOffY = 0.0;
  final List<int> fxIds = <int>[if (tfx != null) tfx];
  if (fObjIdx != null) {
    final _RivObject fo = ctx.abObjs[fObjIdx];
    (localOffX, localOffY) =
        _resolveFeatherLocalOffset(ctx, containerObjIdx, fo);
    final double sigma = fo.flt(RivePropKey.featherStrength, 12.0) * 0.5;
    final int? blurFxId = _maybeAddFeatherBlurEffect(ctx, fObjIdx, sigma);
    if (blurFxId != null) {
      ctx.doc.paints[spid].strokeCap = CodecStrokeCap.round;
      ctx.doc.paints[spid].strokeJoin = CodecStrokeJoin.round;
      fxIds.add(blurFxId);
    }
  }
  ctx.comp.nodes.add(
    IrNode(
      id: ctx.comp.nodes.length,
      kind: NodeKind.shape,
      parentId: targetShapeNodeId,
      name: '__special_stroke_${containerObjIdx}_$si',
      blendMode: sBlend,
      transform: IrTransform(posX: localOffX, posY: localOffY),
      geometryIds: List<int>.of(geomIds),
      paintIds: <int>[spid],
      effectIds: fxIds,
    ),
  );
}

void _emitOrderedShapePaints(
  _ArtboardCtx ctx, {
  required int containerObjIdx,
  required int targetShapeNodeId,
  required List<int> geomIds,
  required List<_ShapeFillSpec> orderedFills,
  required List<_ShapeStrokeSpec> orderedStrokes,
  int? splitMatteGroupId,
}) {
  final _RivObject so = ctx.abObjs[containerObjIdx];
  for (int fi = 0; fi < orderedFills.length; fi++) {
    final _ShapeFillSpec spec = orderedFills[fi];
    if (spec.$2 != null || spec.$3 != CodecBlendMode.srcOver) {
      _emitSpecialFillChild(
        ctx,
        containerObjIdx: containerObjIdx,
        targetShapeNodeId: targetShapeNodeId,
        geomIds: geomIds,
        spec: spec,
        si: fi,
        splitMatteGroupId: splitMatteGroupId,
      );
    } else {
      ctx.comp.nodes.add(
        IrNode(
          id: ctx.comp.nodes.length,
          kind: NodeKind.shape,
          parentId: targetShapeNodeId,
          name: '__fill_ordered_${containerObjIdx}_$fi',
          geometryIds: List<int>.of(geomIds),
          paintIds: <int>[spec.$1],
        ),
      );
    }
  }
  for (int si = 0; si < orderedStrokes.length; si++) {
    final _ShapeStrokeSpec spec = orderedStrokes[si];
    if (spec.$3 != null || spec.$4 != CodecBlendMode.srcOver) {
      _emitSpecialStrokeChild(
        ctx,
        containerObjIdx: containerObjIdx,
        targetShapeNodeId: targetShapeNodeId,
        geomIds: geomIds,
        spec: spec,
        si: si,
      );
    } else if (spec.$2 != null) {
      ctx.comp.nodes.add(
        IrNode(
          id: ctx.comp.nodes.length,
          kind: NodeKind.shape,
          parentId: targetShapeNodeId,
          name: '${so.str(RivePropKey.name) ?? 'Shape'}_trimStroke',
          geometryIds: List<int>.of(geomIds),
          paintIds: <int>[spec.$1],
          effectIds: <int>[spec.$2!],
        ),
      );
    } else {
      ctx.comp.nodes.add(
        IrNode(
          id: ctx.comp.nodes.length,
          kind: NodeKind.shape,
          parentId: targetShapeNodeId,
          name: '__stroke_ordered_${containerObjIdx}_$si',
          geometryIds: List<int>.of(geomIds),
          paintIds: <int>[spec.$1],
        ),
      );
    }
  }
}

bool _tryAttachSingleSpecialFillDirect(
  _ArtboardCtx ctx,
  int targetShapeNodeId,
  _ShapeFillSpec spec,
) {
  final (int pid, int? fObjIdx, CodecBlendMode fillBlend) = spec;
  if (fObjIdx != null) {
    final _RivObject fo = ctx.abObjs[fObjIdx];
    if (fo.u32(RivePropKey.featherInner, 0) != 0 ||
        fo.flt(RivePropKey.featherOffsetX, 0.0) != 0.0 ||
        fo.flt(RivePropKey.featherOffsetY, 0.0) != 0.0) {
      return false;
    }
  }
  if (fillBlend != CodecBlendMode.srcOver) {
    ctx.doc.paints[pid].blendMode = CodecBlendMode.srcOver;
    ctx.comp.nodes[targetShapeNodeId].blendMode = fillBlend;
  }
  ctx.comp.nodes[targetShapeNodeId].paintIds.add(pid);
  if (fObjIdx != null) {
    final double sigma =
        ctx.abObjs[fObjIdx].flt(RivePropKey.featherStrength, 12.0) * 0.5;
    final int? blurFxId = _maybeAddFeatherBlurEffect(ctx, fObjIdx, sigma);
    if (blurFxId != null) {
      ctx.comp.nodes[targetShapeNodeId].effectIds.add(blurFxId);
    }
  }
  return true;
}

void _attachPlainAndTrimmedPaints(
  _ArtboardCtx ctx, {
  required int containerObjIdx,
  required int targetShapeNodeId,
  required int shapeNodeId,
  required int parentNodeId,
  required int? singleAnimatedPathObjIdx,
  required List<int> geomIds,
  required List<int> plainFillPaintIds,
  required List<int> plainStrokePaintIds,
  required List<(int, int)> trimmedStrokes,
  required bool hasSpecialFills,
}) {
  if (trimmedStrokes.isEmpty) {
    ctx.comp.nodes[targetShapeNodeId].paintIds
      ..addAll(plainFillPaintIds)
      ..addAll(plainStrokePaintIds);
    return;
  }
  if (plainFillPaintIds.isEmpty &&
      plainStrokePaintIds.isEmpty &&
      !hasSpecialFills &&
      trimmedStrokes.length == 1) {
    ctx.comp.nodes[targetShapeNodeId].paintIds.add(trimmedStrokes.first.$1);
    ctx.comp.nodes[targetShapeNodeId].effectIds.add(trimmedStrokes.first.$2);
    return;
  }
  ctx.comp.nodes[targetShapeNodeId].paintIds
    ..addAll(plainFillPaintIds)
    ..addAll(plainStrokePaintIds);
  for (final (int spid, int tfx) in trimmedStrokes) {
    _emitTrimmedStrokeSibling(
      ctx,
      containerObjIdx: containerObjIdx,
      targetShapeNodeId: targetShapeNodeId,
      shapeNodeId: shapeNodeId,
      parentNodeId: parentNodeId,
      singleAnimatedPathObjIdx: singleAnimatedPathObjIdx,
      geomIds: geomIds,
      spid: spid,
      tfx: tfx,
    );
  }
}

void _emitTrimmedStrokeSibling(
  _ArtboardCtx ctx, {
  required int containerObjIdx,
  required int targetShapeNodeId,
  required int shapeNodeId,
  required int parentNodeId,
  required int? singleAnimatedPathObjIdx,
  required List<int> geomIds,
  required int spid,
  required int tfx,
}) {
  final _RivObject so = ctx.abObjs[containerObjIdx];
  final bool isSubPath = targetShapeNodeId != shapeNodeId;
  final int strokeNid = ctx.comp.nodes.length;
  ctx.comp.nodes.add(
    IrNode(
      id: strokeNid,
      kind: NodeKind.shape,
      parentId: isSubPath ? shapeNodeId : parentNodeId,
      name: '${so.str(RivePropKey.name) ?? 'Shape'}_trimStroke',
      opacity: isSubPath ? 1.0 : so.flt(RivePropKey.opacity, 1.0),
      blendMode: isSubPath
          ? CodecBlendMode.srcOver
          : _mapRiveBlendMode(so.u32(RivePropKey.blendModeValue, 3)),
      transform: isSubPath
          ? ctx.comp.nodes[targetShapeNodeId].transform
          : _extractTransform(so),
      geometryIds: List<int>.of(geomIds),
      paintIds: <int>[spid],
      effectIds: <int>[tfx],
      masks: isSubPath
          ? const <IrMask>[]
          : List<IrMask>.of(ctx.comp.nodes[shapeNodeId].masks),
    ),
  );
  if (isSubPath && singleAnimatedPathObjIdx != null) {
    _bindNodeObj(ctx, singleAnimatedPathObjIdx, strokeNid);
  } else {
    _bindNodeObj(ctx, containerObjIdx, strokeNid);
  }
}

void _populateShapeNode(
  _ArtboardCtx ctx,
  int shapeObjIdx,
  int shapeNodeId,
  int parentNodeId,
) {
  final PathFillRule fillRule = _resolveShapeFillRule(ctx, shapeObjIdx);
  final List<int> shapePaths =
      ctx.idx.pathsByShapeObj[shapeObjIdx] ?? const <int>[];
  final bool hasAnimatedPathTransform = shapePaths.any(
    (int p) =>
        ctx.keyed.keyedTransformObjIds.contains(p) ||
        ctx.idx.constraintsByOwnerObj.containsKey(p),
  );

  if (shapePaths.length == 1 && hasAnimatedPathTransform) {
    _populateSingleAnimatedPathShape(
      ctx,
      shapeObjIdx,
      shapeNodeId,
      parentNodeId,
      shapePaths.first,
      fillRule,
    );
    return;
  }
  if (shapePaths.length > 1 && hasAnimatedPathTransform) {
    _populateMultiAnimatedPathShape(
      ctx,
      shapeObjIdx,
      shapeNodeId,
      parentNodeId,
      shapePaths,
      fillRule,
    );
    return;
  }

  final bool allowHiddenHitbox =
      ctx.listeners.subtreeObjIds.contains(shapeObjIdx);
  final bool allPathsHiddenHitbox = allowHiddenHitbox &&
      shapePaths.isNotEmpty &&
      shapePaths.every(
        (int p) => (ctx.abObjs[p].u32(RivePropKey.pathFlags, 0) & 1) != 0,
      );
  final List<int> geomIds = <int>[];
  for (final int pObj in shapePaths) {
    final int? gid = _getOrBuildPathGeometry(
      ctx,
      pObj,
      fillRule: fillRule,
      ignorePathTransform: false,
      allowHidden: allowHiddenHitbox,
    );
    if (gid != null) geomIds.add(gid);
  }
  ctx.comp.nodes[shapeNodeId].geometryIds.addAll(geomIds);
  if (!allPathsHiddenHitbox) {
    _attachPaintsToShapeNode(
      ctx,
      containerObjIdx: shapeObjIdx,
      targetShapeNodeId: shapeNodeId,
      shapeNodeId: shapeNodeId,
      parentNodeId: parentNodeId,
      singleAnimatedPathObjIdx: null,
    );
  }
}

PathFillRule _resolveShapeFillRule(_ArtboardCtx ctx, int shapeObjIdx) {
  for (final int fIdx
      in ctx.idx.fillsByContainerObj[shapeObjIdx] ?? const <int>[]) {
    if (ctx.abObjs[fIdx].u32(RivePropKey.fillRule, 0) == 1) {
      return PathFillRule.evenOdd;
    }
  }
  return PathFillRule.nonZero;
}

void _populateSingleAnimatedPathShape(
  _ArtboardCtx ctx,
  int shapeObjIdx,
  int shapeNodeId,
  int parentNodeId,
  int pObj,
  PathFillRule fillRule,
) {
  ctx.comp.nodes[shapeNodeId].kind = NodeKind.group;
  final int childNid = _emitAnimatedPathChildNode(
    ctx,
    pObj: pObj,
    parentNodeId: shapeNodeId,
    fillRule: fillRule,
    animTf: true,
  );
  _attachPaintsToShapeNode(
    ctx,
    containerObjIdx: shapeObjIdx,
    targetShapeNodeId: childNid,
    shapeNodeId: shapeNodeId,
    parentNodeId: parentNodeId,
    singleAnimatedPathObjIdx: pObj,
  );
}

int _emitAnimatedPathChildNode(
  _ArtboardCtx ctx, {
  required int pObj,
  required int parentNodeId,
  required PathFillRule fillRule,
  required bool animTf,
  List<int>? paintIds,
}) {
  final _RivObject po = ctx.abObjs[pObj];
  final int childNid = ctx.comp.nodes.length;
  ctx.comp.nodes.add(
    IrNode(
      id: childNid,
      kind: NodeKind.shape,
      parentId: parentNodeId,
      name: po.str(RivePropKey.name),
      transform: animTf ? _extractTransform(po) : IrTransform(),
      paintIds: paintIds ?? <int>[],
    ),
  );
  if (animTf) _bindNodeObj(ctx, pObj, childNid);
  final int? gid = _getOrBuildPathGeometry(
    ctx,
    pObj,
    fillRule: fillRule,
    ignorePathTransform: animTf,
  );
  if (gid != null) {
    ctx.comp.nodes[childNid].geometryIds.add(gid);
  }
  return childNid;
}

void _populateMultiAnimatedPathShape(
  _ArtboardCtx ctx,
  int shapeObjIdx,
  int shapeNodeId,
  int parentNodeId,
  List<int> shapePaths,
  PathFillRule fillRule,
) {
  ctx.comp.nodes[shapeNodeId].kind = NodeKind.group;
  final bool hasShapeStrokes =
      (ctx.idx.strokesByContainerObj[shapeObjIdx] ?? const <int>[]).isNotEmpty;
  if (_hasShapeSpaceGradFill(ctx, shapeObjIdx) && !hasShapeStrokes) {
    _populateMultiPathGradMatteShape(
      ctx,
      shapeObjIdx,
      shapeNodeId,
      parentNodeId,
      shapePaths,
      fillRule,
    );
    return;
  }

  final List<int> childNids = <int>[
    for (final int pObj in shapePaths)
      _emitAnimatedPathChildNode(
        ctx,
        pObj: pObj,
        parentNodeId: shapeNodeId,
        fillRule: fillRule,
        animTf: ctx.keyed.keyedTransformObjIds.contains(pObj) ||
            ctx.idx.constraintsByOwnerObj.containsKey(pObj),
      ),
  ];
  if (childNids.isEmpty) return;
  _attachMultiPathSiblingPaints(
    ctx,
    shapeObjIdx: shapeObjIdx,
    shapeNodeId: shapeNodeId,
    parentNodeId: parentNodeId,
    shapePaths: shapePaths,
    childNids: childNids,
  );
}

bool _hasShapeSpaceGradFill(_ArtboardCtx ctx, int shapeObjIdx) =>
    (ctx.idx.fillsByContainerObj[shapeObjIdx] ?? const <int>[]).any((int fObj) {
      final int? mIdx = ctx.idx.mutatorByPaintObj[fObj];
      if (mIdx == null) return false;
      final int mtk = ctx.abObjs[mIdx].typeKey;
      return mtk == RiveTypeKey.linearGradient ||
          mtk == RiveTypeKey.radialGradient;
    });

void _attachMultiPathSiblingPaints(
  _ArtboardCtx ctx, {
  required int shapeObjIdx,
  required int shapeNodeId,
  required int parentNodeId,
  required List<int> shapePaths,
  required List<int> childNids,
}) {
  final int firstChild = childNids.first;
  final int nodesBefore = ctx.comp.nodes.length;
  _attachPaintsToShapeNode(
    ctx,
    containerObjIdx: shapeObjIdx,
    targetShapeNodeId: firstChild,
    shapeNodeId: shapeNodeId,
    parentNodeId: parentNodeId,
    singleAnimatedPathObjIdx:
        ctx.keyed.keyedTransformObjIds.contains(shapePaths.first)
            ? shapePaths.first
            : null,
  );
  if (ctx.comp.nodes.length > nodesBefore) {
    for (int ci = 1; ci < childNids.length; ci++) {
      _attachPaintsToShapeNode(
        ctx,
        containerObjIdx: shapeObjIdx,
        targetShapeNodeId: childNids[ci],
        shapeNodeId: shapeNodeId,
        parentNodeId: parentNodeId,
        singleAnimatedPathObjIdx:
            ctx.keyed.keyedTransformObjIds.contains(shapePaths[ci])
                ? shapePaths[ci]
                : null,
      );
    }
    return;
  }
  final IrNode first = ctx.comp.nodes[firstChild];
  for (int ci = 1; ci < childNids.length; ci++) {
    final IrNode sibling = ctx.comp.nodes[childNids[ci]];
    sibling.paintIds.addAll(first.paintIds);
    sibling.effectIds.addAll(first.effectIds);
    sibling.blendMode = first.blendMode;
  }
}

void _populateMultiPathGradMatteShape(
  _ArtboardCtx ctx,
  int shapeObjIdx,
  int shapeNodeId,
  int parentNodeId,
  List<int> shapePaths,
  PathFillRule fillRule,
) {
  final int whitePaintId = ctx.doc.paints.length;
  ctx.doc.paints.add(IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF));
  final int matteGrpId = ctx.comp.nodes.length;
  ctx.comp.nodes.add(
    IrNode(
      id: matteGrpId,
      kind: NodeKind.group,
      parentId: shapeNodeId,
      name: '__shape_grad_matte_$shapeObjIdx',
      isMatteSource: true,
    ),
  );
  for (final int pObj in shapePaths) {
    _emitAnimatedPathChildNode(
      ctx,
      pObj: pObj,
      parentNodeId: matteGrpId,
      fillRule: fillRule,
      animTf: ctx.keyed.keyedTransformObjIds.contains(pObj) ||
          ctx.idx.constraintsByOwnerObj.containsKey(pObj),
      paintIds: <int>[whitePaintId],
    );
  }
  final int gradRectGid = ctx.doc.geometries.length;
  final double span = math.max(ctx.w, ctx.h) * 2.0 + 1000.0;
  ctx.doc.geometries.add(
    IrGeometry(
      kind: GeometryKind.rect,
      params: <double>[-span, -span, span * 2.0, span * 2.0, 0.0, 0.0],
    ),
  );
  final int fillHostId = ctx.comp.nodes.length;
  ctx.comp.nodes.add(
    IrNode(
      id: fillHostId,
      kind: NodeKind.shape,
      parentId: shapeNodeId,
      name: '__shape_grad_fill_$shapeObjIdx',
      matteMode: MatteMode.alpha,
      matteSourceNodeId: matteGrpId,
      geometryIds: <int>[gradRectGid],
    ),
  );
  _attachPaintsToShapeNode(
    ctx,
    containerObjIdx: shapeObjIdx,
    targetShapeNodeId: fillHostId,
    shapeNodeId: shapeNodeId,
    parentNodeId: parentNodeId,
    singleAnimatedPathObjIdx: null,
    splitMatteGroupId: matteGrpId,
  );
}

void _populateLayoutComponentDecorations(
  _ArtboardCtx ctx,
  int layoutObjIdx,
  int layoutNodeId,
) {
  if (!ctx.decoratedLayoutObjs.add(layoutObjIdx)) return;
  final _RivObject lo = ctx.abObjs[layoutObjIdx];
  final double lw = lo.flt(RivePropKey.width, 0.0);
  final double lh = lo.flt(RivePropKey.height, 0.0);
  final bool hasClip = lo.u32(RivePropKey.layoutClip, 0) != 0;
  final ({double tl, double tr, double bl, double br, bool differ}) corners =
      _resolveLayoutCornerRadii(ctx, lo, layoutObjIdx);

  if (lw <= 1e-3 || lh <= 1e-3) {
    if (hasClip) {
      ctx.comp.nodes[layoutNodeId].visible = false;
      final int rectGid = ctx.doc.geometries.length;
      ctx.doc.geometries.add(
        IrGeometry(
          kind: GeometryKind.rect,
          params: <double>[
            0.0,
            0.0,
            math.max(0.0, lw),
            math.max(0.0, lh),
            corners.tl,
            corners.tl,
          ],
        ),
      );
      ctx.layoutRectGeomIdByObjIdx[layoutObjIdx] = rectGid;
      ctx.comp.nodes[layoutNodeId].masks.add(
        IrMask(geometryId: rectGid, mode: MaskMode.intersect),
      );
    }
    return;
  }

  final bool hasPaints =
      (ctx.idx.fillsByContainerObj[layoutObjIdx]?.isNotEmpty ?? false) ||
          (ctx.idx.strokesByContainerObj[layoutObjIdx]?.isNotEmpty ?? false);
  final bool isListenerTarget =
      ctx.listeners.targetObjIds.contains(layoutObjIdx);
  if (!hasClip && !hasPaints && !isListenerTarget) return;

  final double cr = corners.tl.clamp(0.0, math.min(lw, lh) * 0.5);
  final int rectGid = ctx.doc.geometries.length;
  ctx.doc.geometries.add(
    corners.differ
        ? _buildIndividualCornerRectGeometry(
            lw,
            lh,
            tl: corners.tl,
            tr: corners.tr,
            br: corners.br,
            bl: corners.bl,
          )
        : IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[0.0, 0.0, lw, lh, cr, cr],
          ),
  );
  ctx.layoutRectGeomIdByObjIdx[layoutObjIdx] = rectGid;
  if (hasClip) {
    ctx.comp.nodes[layoutNodeId].masks.add(
      IrMask(geometryId: rectGid, mode: MaskMode.intersect),
    );
  }
  if (hasPaints) {
    final int bgNid = ctx.comp.nodes.length;
    ctx.comp.nodes.add(
      IrNode(
        id: bgNid,
        kind: NodeKind.shape,
        parentId: layoutNodeId,
        name: '__layout_bg_$layoutObjIdx',
        geometryIds: <int>[rectGid],
      ),
    );
    _attachPaintsToShapeNode(
      ctx,
      containerObjIdx: layoutObjIdx,
      targetShapeNodeId: bgNid,
      shapeNodeId: bgNid,
      parentNodeId: layoutNodeId,
      singleAnimatedPathObjIdx: null,
    );
  } else if (isListenerTarget && !hasClip) {
    ctx.comp.nodes[layoutNodeId].geometryIds.add(rectGid);
  }
}

({double tl, double tr, double bl, double br, bool differ})
    _resolveLayoutCornerRadii(
  _ArtboardCtx ctx,
  _RivObject lo,
  int layoutObjIdx,
) {
  final int styleId = lo.u32(
    RivePropKey.layoutStyleId,
    ctx.idx.layoutStyleByOwnerObj[layoutObjIdx] ?? -1,
  );
  if (styleId <= 0 || styleId >= ctx.sceneEnd) {
    return (tl: 0.0, tr: 0.0, bl: 0.0, br: 0.0, differ: false);
  }
  final _RivObject so = ctx.abObjs[styleId];
  final double rawCrTL = so.flt(RivePropKey.layoutCornerRadiusTL, 0.0);
  final bool hasIndividual =
      so.u32(RivePropKey.layoutCornerRadiusLinked, 1) == 0 ||
          so.props.containsKey(RivePropKey.layoutCornerRadiusTR) ||
          so.props.containsKey(RivePropKey.layoutCornerRadiusBL) ||
          so.props.containsKey(RivePropKey.layoutCornerRadiusBR);
  final double rawCrTR = hasIndividual
      ? so.flt(RivePropKey.layoutCornerRadiusTR, rawCrTL)
      : rawCrTL;
  final double rawCrBL = hasIndividual
      ? so.flt(RivePropKey.layoutCornerRadiusBL, rawCrTL)
      : rawCrTL;
  final double rawCrBR = hasIndividual
      ? so.flt(RivePropKey.layoutCornerRadiusBR, rawCrTL)
      : rawCrTL;
  final bool differ = (rawCrTL - rawCrTR).abs() > 1e-3 ||
      (rawCrTL - rawCrBL).abs() > 1e-3 ||
      (rawCrTL - rawCrBR).abs() > 1e-3;
  return (tl: rawCrTL, tr: rawCrTR, bl: rawCrBL, br: rawCrBR, differ: differ);
}
