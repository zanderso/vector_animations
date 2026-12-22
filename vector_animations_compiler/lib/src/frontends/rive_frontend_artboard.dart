// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'rive_frontend.dart';

typedef _ArtboardSceneIndex = ({
  Map<int, List<int>> childrenOf,
  Map<int, List<int>> verticesByPathObj,
  Map<int, List<int>> stopsByGradObj,
  Map<int, List<int>> pathsByShapeObj,
  Map<int, List<int>> fillsByContainerObj,
  Map<int, List<int>> strokesByContainerObj,
  Map<int, int> mutatorByPaintObj,
  Map<int, int> trimByStrokeObj,
  Map<int, int> dashEffectByStrokeObj,
  Map<int, List<int>> dashesByEffectObj,
  Map<int, int> featherByPaintObj,
  Map<int, int> layoutStyleByOwnerObj,
  Map<int, List<int>> textRunsByTextObj,
  Map<int, List<int>> textStylesByTextObj,
  Map<int, List<int>> textStyleAxesByStyleObj,
  Map<int, List<int>> clipsByNodeObj,
  Map<int, int> drawRulesByNodeObj,
  Map<int, List<int>> drawTargetsByRulesObj,
  Map<int, int> skinByPathObj,
  Map<int, int> meshByImageObj,
  Map<int, List<int>> meshVertsByMeshObj,
  Map<int, List<int>> tendonsBySkinObj,
  Map<int, int> weightByVertexObj,
  Map<int, List<int>> constraintsByOwnerObj,
  List<int> joystickObjs,
});

typedef _ArtboardKeyedScan = ({
  Set<int> keyedObjIds,
  Set<int> keyedTransformObjIds,
  Set<int> keyedRadiusVertexObjIds,
  Set<int> keyedActualVertexPaths,
  Set<int> keyedParamShapePaths,
  Set<int> keyedParamShapeCornerRadius,
  Set<int> keyedNonDistConstraintObjs,
  Set<int> keyedVertexPaths,
  Map<int, Set<int>> animatedDrawRuleTargets,
});

typedef _ArtboardListenerTargets = ({
  Set<int> targetObjIds,
  Set<int> subtreeObjIds,
  Set<int> ancestorObjIds,
  Set<int> alignTargetObjIds,
});

typedef _ArtboardCtx = ({
  List<_RivObject> abObjs,
  int sceneEnd,
  int compIdx,
  IrDocument doc,
  IrComposition comp,
  double w,
  double h,
  int artboardNodeId,
  int totalArtboards,
  List<(double w, double h)> artboardSizes,
  List<(double ox, double oy)> artboardOrigins,
  List<int> artboardVmIds,
  List<_RiveConverterInfo> converters,
  Map<int, int> imageIdByRiveAssetId,
  Map<int, (double w, double h)> imageDeclaredSizeByDocIdx,
  Map<int, String> fontNameByRiveAssetId,
  List<
      (
        int parentCompIdx,
        int targetCompIdx,
        int nestedSmIdx
      )> nestedStateMachinesOut,
  List<
      (
        int parentCompIdx,
        int precompNodeId,
        int targetCompIdx,
        int nestedSmLocalIdx,
        List<int>? boundVmPath,
        List<NestedInputInitData> initialInputs,
        double speed,
      )> liveNestedSmSpecsOut,
  List<
      (
        int parentCompIdx,
        int precompNodeId,
        int targetCompIdx,
        int localAnimIdx,
        double speed,
        bool isPlaying,
      )> liveNestedSimpleSpecsOut,
  List<
      (
        int parentCompIdx,
        int precompNodeId,
        int targetCompIdx,
        int localAnimIdx,
      )> nestedRemapSpecsOut,
  Map<int, int> specializedListItemByHost,
  bool enableNativeSkins,
  _ArtboardSceneIndex idx,
  _ArtboardListenerTargets listeners,
  _ArtboardKeyedScan keyed,
  List<Affine2D> staticWorld,
  bool hasSkeletalOrConstraints,
  Map<int, List<int>> nodeIdsByObjIdx,
  List<
      (
        int adjNodeId,
        int parentObjIdx,
        int lcaObjIdx,
        List<int> chain
      )> clipSpaceNodes,
  Map<int, List<int>> clipBypassNodeIdsByClipObj,
  Map<int, int> paintIdByObjIdx,
  Map<int, double> strokeWidthScaleByPaintId,
  List<
      (int paintId, int shapeObjIdx, double staticScale)> nonScaledStrokePaints,
  Map<int, int> shaderIdByObjIdx,
  Map<int, (int shaderId, int stopIndex)> stopIndexByObjIdx,
  Map<int, double> dashPathLenByEffectObj,
  Map<int, int> geomIdByObjIdx,
  Map<(int, PathFillRule), int> geomIdByObjAndRule,
  Map<int, List<int>> allGeomIdsByObjIdx,
  Map<int, int> effectIdByObjIdx,
  Map<int, Map<int, int>> soloChildIndexBySoloObj,
  Map<int, Map<int, List<int>>> soloGateNodesBySoloObj,
  Map<int, Map<int, List<int>>> drawRuleGateNodesByRuleObj,
  Map<int, _VertexAnimBinding> vertexAnimByPathObj,
  Map<
      int,
      (
        int geometryId,
        Affine2D transform,
        List<bool>? filletMask
      )> paramPolyAnimByPathObj,
  Map<
      int,
      (
        int precompNodeId,
        int targetCompIdx,
        int localAnimIdx
      )> nestedRemapToPrecompNode,
  Map<int, double> nestedSimpleSpeedByPrecompNode,
  Map<int, int> nestedSimpleAnimObjToPrecompNode,
  Map<int,
      (int precompNodeId, int inputIndex, bool isBool)> nestedInputByObjIdx,
  Set<int> nestedTriggerObjIds,
  Set<int> decoratedLayoutObjs,
  Map<int, int> layoutRectGeomIdByObjIdx,
  Map<int, (int textConfigId, int runIdx)> textConfigRunByRunObj,
  Set<int> liveFollowPathConstraintObjs,
  Set<int> liveFollowPathOwnerObjs,
  Map<int, List<int>> followPathIdsByObjIdx,
  Set<int> liveConstraintOwnerObjs,
  Map<int, List<int>> liveConstraintIdsByObjIdx,
  Map<int, (int vmIdx, int propIdx)> vmWriteBackByCustomPropObj,
  List<int> hostedListItemComps,
});

extension _RiveFrontendArtboard on RiveFrontend {
  void _lowerArtboard(
    List<_RivObject> abObjs,
    int compIdx,
    IrDocument doc, {
    required int totalArtboards,
    required List<(double w, double h)> artboardSizes,
    required List<(double ox, double oy)> artboardOrigins,
    required List<int> artboardVmIds,
    required List<Map<int, String>> artboardEventNames,
    required List<List<double>> artboardAnimDurationsSec,
    required List<_RiveConverterInfo> converters,
    required Map<int, int> imageIdByRiveAssetId,
    required Map<int, (double w, double h)> imageDeclaredSizeByDocIdx,
    required Map<int, String> fontNameByRiveAssetId,
    required Map<int, _TtfMetrics> fontMetricsByRiveAssetId,
    required List<(int parentCompIdx, int targetCompIdx, int nestedSmIdx)>
        nestedStateMachinesOut,
    required List<
            (
              int parentCompIdx,
              int precompNodeId,
              int targetCompIdx,
              int nestedSmLocalIdx,
              List<int>? boundVmPath,
              List<NestedInputInitData> initialInputs,
              double speed,
            )>
        liveNestedSmSpecsOut,
    required List<
            (
              int parentCompIdx,
              int precompNodeId,
              int targetCompIdx,
              int localAnimIdx,
              double speed,
              bool isPlaying,
            )>
        liveNestedSimpleSpecsOut,
    required List<
            (
              int parentCompIdx,
              int precompNodeId,
              int targetCompIdx,
              int localAnimIdx,
            )>
        nestedRemapSpecsOut,
    required Map<int, int> specializedListItemByHost,
    required Map<int, Map<(int vmIdx, int propIdx), double>>
        layoutVmNumberOverridesByComp,
    bool enableNativeSkins = true,
  }) {
    final _RivObject ab = abObjs.first;
    final double w = ab.flt(RivePropKey.width, 500.0);
    final double h = ab.flt(RivePropKey.height, 500.0);
    final double abOriginX = ab.flt(RivePropKey.artboardOriginX, 0.0);
    final double abOriginY = ab.flt(RivePropKey.artboardOriginY, 0.0);

    final IrComposition comp = IrComposition(
      name: ab.str(RivePropKey.name) ?? 'Artboard_$compIdx',
      width: w,
      height: h,
      clipToBounds: ab.u32(RivePropKey.clip, 1) != 0,
    );
    doc.compositions.add(comp);

    final int sceneEnd = _findArtboardSceneEnd(abObjs);
    final _ArtboardSceneIndex idx =
        _indexArtboardSceneObjects(abObjs, sceneEnd);
    final _ArtboardListenerTargets listeners = _collectListenerTargets(
      abObjs,
      sceneEnd,
      idx.childrenOf,
    );
    final Map<int, Map<int, Object>> origLayoutProps = _snapshotLayoutProps(
      abObjs,
      sceneEnd,
    );

    final Map<int, ({double x, double y, double w, double h, bool visible})>
        restFlexLayout = _resolveRiveFlexLayout(
      abObjs: abObjs,
      sceneEnd: sceneEnd,
      childrenOf: idx.childrenOf,
      artboardWidth: w,
      artboardHeight: h,
      artboardSizes: artboardSizes,
      doc: doc,
      fontMetricsByRiveAssetId: fontMetricsByRiveAssetId,
    );

    _applyHostVmNumberOverrides(
      abObjs,
      sceneEnd,
      doc,
      layoutVmNumberOverridesByComp[compIdx],
    );

    final _ArtboardKeyedScan keyed = _prescanAnimationKeyframes(
      abObjs,
      sceneEnd,
      idx.skinByPathObj,
    );
    final List<Affine2D> staticWorld = _computeStaticWorldTransforms(
      abObjs,
      sceneEnd,
      idx.childrenOf,
    );

    final int artboardNodeId = comp.nodes.length;
    comp.nodes.add(
      IrNode(
        id: artboardNodeId,
        kind: NodeKind.group,
        parentId: -1,
        name: ab.str(RivePropKey.name) ?? 'Artboard',
        opacity: ab.flt(RivePropKey.opacity, 1.0),
        transform: IrTransform(posX: w * abOriginX, posY: h * abOriginY),
      ),
    );

    final _ArtboardCtx ctx = (
      abObjs: abObjs,
      sceneEnd: sceneEnd,
      compIdx: compIdx,
      doc: doc,
      comp: comp,
      w: w,
      h: h,
      artboardNodeId: artboardNodeId,
      totalArtboards: totalArtboards,
      artboardSizes: artboardSizes,
      artboardOrigins: artboardOrigins,
      artboardVmIds: artboardVmIds,
      converters: converters,
      imageIdByRiveAssetId: imageIdByRiveAssetId,
      imageDeclaredSizeByDocIdx: imageDeclaredSizeByDocIdx,
      fontNameByRiveAssetId: fontNameByRiveAssetId,
      nestedStateMachinesOut: nestedStateMachinesOut,
      liveNestedSmSpecsOut: liveNestedSmSpecsOut,
      liveNestedSimpleSpecsOut: liveNestedSimpleSpecsOut,
      nestedRemapSpecsOut: nestedRemapSpecsOut,
      specializedListItemByHost: specializedListItemByHost,
      enableNativeSkins: enableNativeSkins,
      idx: idx,
      listeners: listeners,
      keyed: keyed,
      staticWorld: staticWorld,
      hasSkeletalOrConstraints:
          idx.skinByPathObj.isNotEmpty || idx.constraintsByOwnerObj.isNotEmpty,
      nodeIdsByObjIdx: <int, List<int>>{
        0: <int>[artboardNodeId],
      },
      clipSpaceNodes: <(int, int, int, List<int>)>[],
      clipBypassNodeIdsByClipObj: <int, List<int>>{},
      paintIdByObjIdx: <int, int>{},
      strokeWidthScaleByPaintId: <int, double>{},
      nonScaledStrokePaints: <(int, int, double)>[],
      shaderIdByObjIdx: <int, int>{},
      stopIndexByObjIdx: <int, (int, int)>{},
      dashPathLenByEffectObj: <int, double>{},
      geomIdByObjIdx: <int, int>{},
      geomIdByObjAndRule: <(int, PathFillRule), int>{},
      allGeomIdsByObjIdx: <int, List<int>>{},
      effectIdByObjIdx: <int, int>{},
      soloChildIndexBySoloObj: <int, Map<int, int>>{},
      soloGateNodesBySoloObj: <int, Map<int, List<int>>>{},
      drawRuleGateNodesByRuleObj: <int, Map<int, List<int>>>{},
      vertexAnimByPathObj: <int, _VertexAnimBinding>{},
      paramPolyAnimByPathObj: <int, (int, Affine2D, List<bool>?)>{},
      nestedRemapToPrecompNode: <int, (int, int, int)>{},
      nestedSimpleSpeedByPrecompNode: <int, double>{},
      nestedSimpleAnimObjToPrecompNode: <int, int>{},
      nestedInputByObjIdx: <int, (int, int, bool)>{},
      nestedTriggerObjIds: <int>{},
      decoratedLayoutObjs: <int>{},
      layoutRectGeomIdByObjIdx: <int, int>{},
      textConfigRunByRunObj: <int, (int, int)>{},
      liveFollowPathConstraintObjs: <int>{},
      liveFollowPathOwnerObjs: <int>{},
      followPathIdsByObjIdx: <int, List<int>>{},
      liveConstraintOwnerObjs: <int>{},
      liveConstraintIdsByObjIdx: <int, List<int>>{},
      vmWriteBackByCustomPropObj: <int, (int, int)>{},
      hostedListItemComps: <int>[],
    );

    _emitArtboardBackground(ctx, abOriginX, abOriginY);

    final bool useStandardTree = idx.drawRulesByNodeObj.isEmpty &&
        !_hasShapeInsideShape(abObjs, sceneEnd) &&
        keyed.animatedDrawRuleTargets.isEmpty;
    if (useStandardTree) {
      _emitStandardArtboardTree(ctx);
    } else {
      _emitFlatDrawOrderArtboard(ctx);
    }

    _ensureNativeSkinBones(ctx);
    _emitLiveFollowPathConstraints(ctx);
    _ensureHiddenFollowPathGeoms(ctx);
    _materializeNonDrawableTargets(ctx);
    _emitLiveRuntimeConstraints(ctx);
    _emitClipSpaceInverseConstraints(ctx);
    _emitSceneDataBindingsAndLists(ctx);

    final Map<(int, int), double> measuredPathLengths = <(int, int), double>{};
    _parseAnimationsAndStateMachines(
      ctx,
      artboardEventNames: artboardEventNames,
      artboardAnimDurationsSec: artboardAnimDurationsSec,
      fontMetricsByRiveAssetId: fontMetricsByRiveAssetId,
      origLayoutProps: origLayoutProps,
      restFlexLayout: restFlexLayout,
      measuredPathLengthsOut: measuredPathLengths,
    );

    if (measuredPathLengths.isNotEmpty && ctx.hostedListItemComps.isNotEmpty) {
      for (final int itemCompIdx in ctx.hostedListItemComps) {
        layoutVmNumberOverridesByComp
            .putIfAbsent(itemCompIdx, () => <(int, int), double>{})
            .addAll(measuredPathLengths);
      }
    }
  }
}

void _bindNodeObj(_ArtboardCtx ctx, int objIdx, int nid) {
  ctx.nodeIdsByObjIdx.putIfAbsent(objIdx, () => <int>[]).add(nid);
}

_ArtboardSceneIndex _indexArtboardSceneObjects(
  List<_RivObject> abObjs,
  int sceneEnd,
) {
  final _ArtboardSceneIndex idx = (
    childrenOf: <int, List<int>>{},
    verticesByPathObj: <int, List<int>>{},
    stopsByGradObj: <int, List<int>>{},
    pathsByShapeObj: <int, List<int>>{},
    fillsByContainerObj: <int, List<int>>{},
    strokesByContainerObj: <int, List<int>>{},
    mutatorByPaintObj: <int, int>{},
    trimByStrokeObj: <int, int>{},
    dashEffectByStrokeObj: <int, int>{},
    dashesByEffectObj: <int, List<int>>{},
    featherByPaintObj: <int, int>{},
    layoutStyleByOwnerObj: <int, int>{},
    textRunsByTextObj: <int, List<int>>{},
    textStylesByTextObj: <int, List<int>>{},
    textStyleAxesByStyleObj: <int, List<int>>{},
    clipsByNodeObj: <int, List<int>>{},
    drawRulesByNodeObj: <int, int>{},
    drawTargetsByRulesObj: <int, List<int>>{},
    skinByPathObj: <int, int>{},
    meshByImageObj: <int, int>{},
    meshVertsByMeshObj: <int, List<int>>{},
    tendonsBySkinObj: <int, List<int>>{},
    weightByVertexObj: <int, int>{},
    constraintsByOwnerObj: <int, List<int>>{},
    joystickObjs: <int>[],
  );
  for (int i = 1; i < sceneEnd; i++) {
    final _RivObject o = abObjs[i];
    final int parent = o.u32(RivePropKey.parentId, 0);
    idx.childrenOf.putIfAbsent(parent, () => <int>[]).add(i);
    _registerSceneObjectInIndex(idx, abObjs, sceneEnd, i);
  }
  return idx;
}

void _registerSceneObjectInIndex(
  _ArtboardSceneIndex idx,
  List<_RivObject> abObjs,
  int sceneEnd,
  int i,
) {
  final _RivObject o = abObjs[i];
  final int parent = o.u32(RivePropKey.parentId, 0);
  switch (o.typeKey) {
    case RiveTypeKey.straightVertex:
    case RiveTypeKey.cubicDetachedVertex:
    case RiveTypeKey.cubicMirroredVertex:
    case RiveTypeKey.cubicAsymmetricVertex:
      idx.verticesByPathObj.putIfAbsent(parent, () => <int>[]).add(i);
    case RiveTypeKey.gradientStop:
      idx.stopsByGradObj.putIfAbsent(parent, () => <int>[]).add(i);
    case RiveTypeKey.rectangle:
    case RiveTypeKey.ellipse:
    case RiveTypeKey.triangle:
    case RiveTypeKey.polygon:
    case RiveTypeKey.star:
    case RiveTypeKey.pointsPath:
      final int host = _findShapeHostForPath(abObjs, sceneEnd, parent);
      idx.pathsByShapeObj.putIfAbsent(host, () => <int>[]).add(i);
    case RiveTypeKey.fill:
      idx.fillsByContainerObj.putIfAbsent(parent, () => <int>[]).add(i);
    case RiveTypeKey.stroke:
      idx.strokesByContainerObj.putIfAbsent(parent, () => <int>[]).add(i);
    case RiveTypeKey.solidColor:
    case RiveTypeKey.linearGradient:
    case RiveTypeKey.radialGradient:
      idx.mutatorByPaintObj[parent] = i;
    case RiveTypeKey.trimPath:
      idx.trimByStrokeObj[parent] = i;
    case 506: // DashPathEffect
      idx.dashEffectByStrokeObj[parent] = i;
    case 507: // Dash
      idx.dashesByEffectObj.putIfAbsent(parent, () => <int>[]).add(i);
    case RiveTypeKey.feather:
      idx.featherByPaintObj[parent] = i;
    case RiveTypeKey.layoutComponentStyle:
      idx.layoutStyleByOwnerObj.putIfAbsent(parent, () => i);
    case RiveTypeKey.textValueRun:
      idx.textRunsByTextObj.putIfAbsent(parent, () => <int>[]).add(i);
    case RiveTypeKey.textStyle:
      idx.textStylesByTextObj.putIfAbsent(parent, () => <int>[]).add(i);
    case RiveTypeKey.textStyleAxis:
      idx.textStyleAxesByStyleObj.putIfAbsent(parent, () => <int>[]).add(i);
    case RiveTypeKey.clippingShape:
      idx.clipsByNodeObj.putIfAbsent(parent, () => <int>[]).add(i);
    case RiveTypeKey.drawRules:
      idx.drawRulesByNodeObj[parent] = i;
    case RiveTypeKey.drawTarget:
      idx.drawTargetsByRulesObj.putIfAbsent(parent, () => <int>[]).add(i);
    case RiveTypeKey.skin:
      idx.skinByPathObj[parent] = i;
    case RiveTypeKey.mesh:
      idx.meshByImageObj[parent] = i;
    case RiveTypeKey.meshVertex:
    case RiveTypeKey.contourMeshVertex:
      idx.meshVertsByMeshObj.putIfAbsent(parent, () => <int>[]).add(i);
    case RiveTypeKey.tendon:
      idx.tendonsBySkinObj.putIfAbsent(parent, () => <int>[]).add(i);
    case RiveTypeKey.weight:
    case RiveTypeKey.cubicWeight:
      idx.weightByVertexObj[parent] = i;
    case RiveTypeKey.ikConstraint:
    case RiveTypeKey.distanceConstraint:
    case RiveTypeKey.transformConstraint:
    case RiveTypeKey.translationConstraint:
    case RiveTypeKey.scaleConstraint:
    case RiveTypeKey.rotationConstraint:
    case RiveTypeKey.followPathConstraint:
      idx.constraintsByOwnerObj.putIfAbsent(parent, () => <int>[]).add(i);
    case RiveTypeKey.joystick:
      idx.joystickObjs.add(i);
  }
}

int _findShapeHostForPath(List<_RivObject> abObjs, int sceneEnd, int parent) {
  int shapeHost = parent;
  int hop = 0;
  while (shapeHost > 0 &&
      shapeHost < sceneEnd &&
      abObjs[shapeHost].typeKey != RiveTypeKey.shape &&
      hop++ < 16) {
    shapeHost = abObjs[shapeHost].u32(RivePropKey.parentId, 0);
  }
  if (shapeHost > 0 &&
      shapeHost < sceneEnd &&
      abObjs[shapeHost].typeKey == RiveTypeKey.shape) {
    return shapeHost;
  }
  return parent;
}

_ArtboardListenerTargets _collectListenerTargets(
  List<_RivObject> abObjs,
  int sceneEnd,
  Map<int, List<int>> childrenOf,
) {
  final Set<int> targetObjIds = <int>{};
  final Set<int> subtreeObjIds = <int>{};
  final Set<int> ancestorObjIds = <int>{};
  final Set<int> alignTargetObjIds = <int>{};

  void markSubtree(int objIdx) {
    if (!subtreeObjIds.add(objIdx)) return;
    for (final int c in childrenOf[objIdx] ?? const <int>[]) {
      markSubtree(c);
    }
  }

  for (int i = sceneEnd; i < abObjs.length; i++) {
    final _RivObject o = abObjs[i];
    if (o.typeKey == RiveTypeKey.stateMachineListener) {
      final int tObj = o.u32(RivePropKey.listenerTargetId, -1);
      if (tObj <= 0 || tObj >= sceneEnd) continue;
      targetObjIds.add(tObj);
      markSubtree(tObj);
      _markListenerAncestors(abObjs, sceneEnd, tObj, ancestorObjIds);
    } else if (o.typeKey == RiveTypeKey.listenerAlignTarget) {
      _recordAlignTarget(o, sceneEnd, alignTargetObjIds);
    }
  }
  return (
    targetObjIds: targetObjIds,
    subtreeObjIds: subtreeObjIds,
    ancestorObjIds: ancestorObjIds,
    alignTargetObjIds: alignTargetObjIds,
  );
}

void _recordAlignTarget(
  _RivObject o,
  int sceneEnd,
  Set<int> alignTargetObjIds,
) {
  final int aObj = o.u32(240, -1);
  if (aObj > 0 && aObj < sceneEnd) {
    alignTargetObjIds.add(aObj);
  }
}

void _markListenerAncestors(
  List<_RivObject> abObjs,
  int sceneEnd,
  int targetObj,
  Set<int> ancestorObjIds,
) {
  int p = abObjs[targetObj].u32(RivePropKey.parentId, 0);
  while (p > 0 && p < sceneEnd && ancestorObjIds.add(p)) {
    p = abObjs[p].u32(RivePropKey.parentId, 0);
  }
}

Map<int, Map<int, Object>> _snapshotLayoutProps(
  List<_RivObject> abObjs,
  int sceneEnd,
) {
  final Map<int, Map<int, Object>> orig = <int, Map<int, Object>>{};
  for (int i = 0; i < sceneEnd; i++) {
    final int tk = abObjs[i].typeKey;
    if (tk == RiveTypeKey.layoutComponent ||
        tk == RiveTypeKey.layoutComponentStyle ||
        tk == RiveTypeKey.nestedArtboardLayout) {
      orig[i] = Map<int, Object>.of(abObjs[i].props);
    }
  }
  return orig;
}

void _applyHostVmNumberOverrides(
  List<_RivObject> abObjs,
  int sceneEnd,
  IrDocument doc,
  Map<(int, int), double>? overrides,
) {
  if (overrides == null || overrides.isEmpty) return;
  for (int i = 1; i < sceneEnd; i++) {
    final _RivObject o = abObjs[i];
    if (o.dataBinds.isEmpty) continue;
    final int tk = o.typeKey;
    if (tk != RiveTypeKey.rootBone && tk != RiveTypeKey.node) continue;
    _applyVmOverridesToObj(o, doc, overrides);
  }
}

void _applyVmOverridesToObj(
  _RivObject o,
  IrDocument doc,
  Map<(int, int), double> overrides,
) {
  for (final _RivObject db in o.dataBinds) {
    if ((db.u32(587, 0) & 1) != 0) continue; // source-to-target only
    if (db.u32(660, -1) >= 0) continue; // direct binding only
    final int pk = db.u32(586, -1);
    if (pk != RivePropKey.rootBoneX &&
        pk != RivePropKey.rootBoneY &&
        pk != RivePropKey.x &&
        pk != RivePropKey.y) {
      continue;
    }
    final List<int> path = db.pathIds(588);
    if (!_isValidVmPath(doc, path)) continue;
    final double? resolved = overrides[(path[0], path[1])];
    if (resolved != null) {
      o.props[pk] = resolved;
    }
  }
}

_ArtboardKeyedScan _prescanAnimationKeyframes(
  List<_RivObject> abObjs,
  int sceneEnd,
  Map<int, int> skinByPathObj,
) {
  final _ArtboardKeyedScan scan = (
    keyedObjIds: <int>{},
    keyedTransformObjIds: <int>{},
    keyedRadiusVertexObjIds: <int>{},
    keyedActualVertexPaths: <int>{},
    keyedParamShapePaths: <int>{},
    keyedParamShapeCornerRadius: <int>{},
    keyedNonDistConstraintObjs: <int>{},
    keyedVertexPaths: <int>{...skinByPathObj.keys},
    animatedDrawRuleTargets: <int, Set<int>>{},
  );
  int curKeyObj = -1;
  int curKeyProp = -1;
  for (int i = sceneEnd; i < abObjs.length; i++) {
    final _RivObject o = abObjs[i];
    if (o.typeKey == RiveTypeKey.keyedObject) {
      curKeyObj = o.u32(RivePropKey.keyedObjectId, -1);
      curKeyProp = -1;
      _recordKeyedObject(scan, abObjs, sceneEnd, curKeyObj);
    } else if (o.typeKey == RiveTypeKey.keyedProperty &&
        curKeyObj >= 0 &&
        curKeyObj < sceneEnd) {
      curKeyProp = o.u32(RivePropKey.keyedPropertyKey, 0);
      _recordKeyedProperty(
          scan, abObjs[curKeyObj].typeKey, curKeyObj, curKeyProp);
    } else if (curKeyObj >= 0 &&
        curKeyObj < sceneEnd &&
        curKeyProp == RivePropKey.drawRulesTargetId &&
        abObjs[curKeyObj].typeKey == RiveTypeKey.drawRules &&
        o.typeKey == RiveTypeKey.keyFrameId) {
      final int defTgt =
          abObjs[curKeyObj].u32(RivePropKey.drawRulesTargetId, 0);
      final int kfTgt = o.u32(RivePropKey.kfIdValue, 0);
      scan.animatedDrawRuleTargets
          .putIfAbsent(curKeyObj, () => <int>{defTgt})
          .add(kfTgt);
    }
  }
  scan.animatedDrawRuleTargets.removeWhere((_, Set<int> s) => s.length < 2);
  return scan;
}

void _recordKeyedObject(
  _ArtboardKeyedScan scan,
  List<_RivObject> abObjs,
  int sceneEnd,
  int curKeyObj,
) {
  if (curKeyObj < 0 || curKeyObj >= sceneEnd) return;
  scan.keyedObjIds.add(curKeyObj);
  final int tk = abObjs[curKeyObj].typeKey;
  if (tk == RiveTypeKey.straightVertex ||
      tk == RiveTypeKey.cubicDetachedVertex ||
      tk == RiveTypeKey.cubicMirroredVertex ||
      tk == RiveTypeKey.cubicAsymmetricVertex) {
    final int pPath = abObjs[curKeyObj].u32(RivePropKey.parentId, 0);
    scan.keyedVertexPaths.add(pPath);
    scan.keyedActualVertexPaths.add(pPath);
  }
}

void _recordKeyedProperty(
  _ArtboardKeyedScan scan,
  int otk,
  int curKeyObj,
  int pk,
) {
  final bool isParamPoly = otk == RiveTypeKey.star ||
      otk == RiveTypeKey.polygon ||
      otk == RiveTypeKey.triangle;
  final bool isParamPolyProp = pk == RivePropKey.paramWidth ||
      pk == RivePropKey.paramHeight ||
      pk == RivePropKey.width ||
      pk == RivePropKey.height ||
      pk == RivePropKey.polygonCornerRadius ||
      pk == RivePropKey.starInnerRadius;
  if (isParamPoly && isParamPolyProp) {
    scan.keyedParamShapePaths.add(curKeyObj);
    if (pk == RivePropKey.polygonCornerRadius) {
      scan.keyedParamShapeCornerRadius.add(curKeyObj);
    }
  }
  if (pk == RivePropKey.x ||
      pk == RivePropKey.y ||
      pk == RivePropKey.rotation ||
      pk == RivePropKey.scaleX ||
      pk == RivePropKey.scaleY) {
    scan.keyedTransformObjIds.add(curKeyObj);
  } else if (pk == RivePropKey.vertexRadius) {
    scan.keyedRadiusVertexObjIds.add(curKeyObj);
  } else if (pk == RivePropKey.constraintStrength ||
      pk == RivePropKey.followPathOrient ||
      pk == RivePropKey.ikInvertDirection) {
    scan.keyedNonDistConstraintObjs.add(curKeyObj);
  }
}

List<Affine2D> _computeStaticWorldTransforms(
  List<_RivObject> abObjs,
  int sceneEnd,
  Map<int, List<int>> childrenOf,
) {
  final List<Affine2D> staticWorld = List<Affine2D>.filled(
    sceneEnd,
    Affine2D.identity,
  );
  void walk(int objIdx, Affine2D parentWorld) {
    final Affine2D local =
        objIdx == 0 ? Affine2D.identity : _objectLocalAffine(objIdx, abObjs);
    final Affine2D world = parentWorld.multiply(local);
    staticWorld[objIdx] = world;
    for (final int child in childrenOf[objIdx] ?? const <int>[]) {
      walk(child, world);
    }
  }

  walk(0, Affine2D.identity);
  return staticWorld;
}

void _emitArtboardBackground(
    _ArtboardCtx ctx, double abOriginX, double abOriginY) {
  final List<int> abFills = ctx.idx.fillsByContainerObj[0] ?? const <int>[];
  if (abFills.isEmpty) return;
  final List<int> bgPaintIds = <int>[];
  for (final int fIdx in abFills) {
    final int? pid = _buildPaintForObj(ctx, fIdx);
    if (pid != null) bgPaintIds.add(pid);
  }
  if (bgPaintIds.isEmpty) return;
  final int bgGeomId = ctx.doc.geometries.length;
  ctx.doc.geometries.add(
    IrGeometry(
      kind: GeometryKind.rect,
      params: <double>[
        -ctx.w * abOriginX,
        -ctx.h * abOriginY,
        ctx.w,
        ctx.h,
        0.0,
        0.0,
      ],
    ),
  );
  ctx.comp.nodes.add(
    IrNode(
      id: ctx.comp.nodes.length,
      kind: NodeKind.shape,
      parentId: ctx.artboardNodeId,
      name: '__artboard_bg',
      geometryIds: <int>[bgGeomId],
      paintIds: bgPaintIds,
    ),
  );
}

bool _hasShapeInsideShape(List<_RivObject> abObjs, int sceneEnd) {
  for (int i = 1; i < sceneEnd; i++) {
    if (abObjs[i].typeKey != RiveTypeKey.shape) continue;
    final Set<int> seen = <int>{i};
    int p = abObjs[i].u32(RivePropKey.parentId, 0);
    while (p > 0 && p < sceneEnd && seen.add(p)) {
      if (abObjs[p].typeKey == RiveTypeKey.shape) return true;
      p = abObjs[p].u32(RivePropKey.parentId, 0);
    }
  }
  return false;
}

bool _isStandardTreeNodeType(int tk) => switch (tk) {
      RiveTypeKey.node ||
      RiveTypeKey.shape ||
      RiveTypeKey.bone ||
      RiveTypeKey.rootBone ||
      RiveTypeKey.solo ||
      RiveTypeKey.image ||
      RiveTypeKey.text ||
      RiveTypeKey.nSlicer ||
      RiveTypeKey.nestedArtboard ||
      RiveTypeKey.nestedArtboardLeaf ||
      RiveTypeKey.layoutComponent ||
      RiveTypeKey.nestedArtboardLayout ||
      RiveTypeKey.artboardList ||
      RiveTypeKey.scriptedNode =>
        true,
      _ => false,
    };

bool _isSoloChildNodeType(int tk) => switch (tk) {
      RiveTypeKey.node ||
      RiveTypeKey.shape ||
      RiveTypeKey.solo ||
      RiveTypeKey.image ||
      RiveTypeKey.text ||
      RiveTypeKey.nSlicer ||
      RiveTypeKey.nestedArtboard ||
      RiveTypeKey.nestedArtboardLeaf ||
      RiveTypeKey.layoutComponent ||
      RiveTypeKey.nestedArtboardLayout ||
      RiveTypeKey.scriptedNode =>
        true,
      _ => false,
    };

bool _isDrawableWithFlags(int tk) =>
    tk == RiveTypeKey.shape ||
    tk == RiveTypeKey.image ||
    tk == RiveTypeKey.text ||
    tk == RiveTypeKey.nestedArtboard ||
    tk == RiveTypeKey.nestedArtboardLeaf ||
    tk == RiveTypeKey.nestedArtboardLayout;

void _emitStandardArtboardTree(_ArtboardCtx ctx) {
  final Set<int> emittedObjs = <int>{};
  final List<int> rootKids = ctx.idx.childrenOf[0] ?? const <int>[];
  for (int k = rootKids.length - 1; k >= 0; k--) {
    _emitStandardSubtree(ctx, rootKids[k], ctx.artboardNodeId, 0, emittedObjs);
  }
}

void _emitStandardSubtree(
  _ArtboardCtx ctx,
  int objIdx,
  int parentNodeId,
  int parentObjIdx,
  Set<int> emittedObjs,
) {
  if (!emittedObjs.add(objIdx)) return;
  final _RivObject o = ctx.abObjs[objIdx];
  final int tk = o.typeKey;
  if (!_isStandardTreeNodeType(tk)) return;

  final bool isListenerTarget = ctx.listeners.subtreeObjIds.contains(objIdx);
  final bool staticallyHidden = _isDrawableWithFlags(tk) &&
      (o.u32(RivePropKey.drawableFlags, 0) & 1) != 0;
  if (_shouldSkipHiddenNode(ctx, objIdx, staticallyHidden, isListenerTarget)) {
    return;
  }

  final _BuiltTextInfo? textInfo =
      tk == RiveTypeKey.text ? _buildTextConfigForObj(ctx, objIdx) : null;
  if (tk == RiveTypeKey.text && textInfo == null) return;

  final int nid = ctx.comp.nodes.length;
  _bindNodeObj(ctx, objIdx, nid);
  final IrTransform tf = _extractBoneOrNodeTransform(objIdx, ctx.abObjs);
  if (textInfo != null) {
    _applyTextNodeTransform(
      ctx,
      objIdx,
      parentObjIdx,
      tf,
      textInfo,
      useParentVAlign: true,
    );
  }

  ctx.comp.nodes.add(
    _createStandardIrNode(
      ctx,
      objIdx: objIdx,
      nid: nid,
      parentNodeId: parentNodeId,
      tf: tf,
      textInfo: textInfo,
      staticallyHidden: staticallyHidden,
      isListenerTarget: isListenerTarget,
    ),
  );

  final int effectiveParent = _attachClippingShapes(
    ctx,
    clipOwnerObjIdx: objIdx,
    targetNodeId: nid,
    parentNodeId: parentNodeId,
    parentObjIdx: parentObjIdx,
  );
  final int shapeSiblingParent =
      effectiveParent != nid ? effectiveParent : parentNodeId;

  if (tk == RiveTypeKey.shape) {
    _populateShapeNode(ctx, objIdx, nid, shapeSiblingParent);
  } else if (tk == RiveTypeKey.layoutComponent) {
    _populateLayoutComponentDecorations(ctx, objIdx, nid);
  }

  _emitStandardChildren(ctx, objIdx, nid, emittedObjs);
}

bool _shouldSkipHiddenNode(
  _ArtboardCtx ctx,
  int objIdx,
  bool staticallyHidden,
  bool isListenerTarget,
) =>
    staticallyHidden &&
    !ctx.keyed.keyedObjIds.contains(objIdx) &&
    !isListenerTarget;

IrNode _createStandardIrNode(
  _ArtboardCtx ctx, {
  required int objIdx,
  required int nid,
  required int parentNodeId,
  required IrTransform tf,
  required _BuiltTextInfo? textInfo,
  required bool staticallyHidden,
  required bool isListenerTarget,
}) {
  final _RivObject o = ctx.abObjs[objIdx];
  final int tk = o.typeKey;
  final _ResolvedImageProps img = tk == RiveTypeKey.image
      ? _resolveImageNodeProps(ctx, objIdx, tf)
      : _kEmptyImageProps;
  final int? precompIdx = _isNestedArtboardType(tk)
      ? _wireNestedArtboardNode(ctx, objIdx, nid, tf)
      : null;
  final bool isBone = tk == RiveTypeKey.bone || tk == RiveTypeKey.rootBone;
  return IrNode(
    id: nid,
    kind: _standardNodeKind(tk),
    parentId: parentNodeId,
    name: o.str(RivePropKey.name),
    opacity: (staticallyHidden && isListenerTarget)
        ? 0.0
        : o.flt(RivePropKey.opacity, 1.0),
    blendMode: _drawableBlendMode(o, tk),
    boneLength: isBone ? o.flt(RivePropKey.boneLength, 50.0) : 0.0,
    imageId: img.imageId,
    imageWidth: img.width,
    imageHeight: img.height,
    geometryIds: List<int>.of(img.meshGids),
    precompIndex: precompIdx,
    textConfigId: textInfo?.textConfigId,
    visible: !staticallyHidden || isListenerTarget,
    transform: tf,
  );
}

void _emitStandardChildren(
  _ArtboardCtx ctx,
  int objIdx,
  int nid,
  Set<int> emittedObjs,
) {
  final List<int> kids = ctx.idx.childrenOf[objIdx] ?? const <int>[];
  if (ctx.abObjs[objIdx].typeKey != RiveTypeKey.solo) {
    for (int k = kids.length - 1; k >= 0; k--) {
      _emitStandardSubtree(ctx, kids[k], nid, objIdx, emittedObjs);
    }
    return;
  }
  final Map<int, int> childIndexMap = <int, int>{};
  int childSlot = 0;
  for (int k = kids.length - 1; k >= 0; k--) {
    final int cObj = kids[k];
    if (_isSoloChildNodeType(ctx.abObjs[cObj].typeKey)) {
      childIndexMap[cObj] = childSlot++;
      _emitStandardSubtree(ctx, cObj, nid, objIdx, emittedObjs);
    }
  }
  ctx.soloChildIndexBySoloObj[objIdx] = childIndexMap;
  final int activeObjId =
      ctx.abObjs[objIdx].u32(RivePropKey.soloActiveComponentId, -1);
  ctx.comp.nodes[nid].soloActiveChild = childIndexMap[activeObjId] ?? 0;
}

NodeKind _standardNodeKind(int tk) => switch (tk) {
      RiveTypeKey.shape => NodeKind.shape,
      RiveTypeKey.bone || RiveTypeKey.rootBone => NodeKind.bone,
      RiveTypeKey.solo => NodeKind.solo,
      RiveTypeKey.image => NodeKind.image,
      RiveTypeKey.text => NodeKind.text,
      RiveTypeKey.nestedArtboard ||
      RiveTypeKey.nestedArtboardLeaf ||
      RiveTypeKey.nestedArtboardLayout =>
        NodeKind.precomp,
      _ => NodeKind.group,
    };

CodecBlendMode _drawableBlendMode(_RivObject o, int tk) {
  if (tk == RiveTypeKey.shape ||
      tk == RiveTypeKey.image ||
      tk == RiveTypeKey.text) {
    return _mapRiveBlendMode(o.u32(RivePropKey.blendModeValue, 3));
  }
  return CodecBlendMode.srcOver;
}

bool _isNestedArtboardType(int tk) =>
    tk == RiveTypeKey.nestedArtboard ||
    tk == RiveTypeKey.nestedArtboardLeaf ||
    tk == RiveTypeKey.nestedArtboardLayout;

typedef _ResolvedImageProps = ({
  int? imageId,
  double width,
  double height,
  List<int> meshGids,
});

const _ResolvedImageProps _kEmptyImageProps = (
  imageId: null,
  width: 0.0,
  height: 0.0,
  meshGids: <int>[],
);

_ResolvedImageProps _resolveImageNodeProps(
  _ArtboardCtx ctx,
  int objIdx,
  IrTransform tf,
) {
  final _RivObject o = ctx.abObjs[objIdx];
  final int rAssetId = o.u32(RivePropKey.imageAssetId, -1);
  final int? resolvedImgId = ctx.imageIdByRiveAssetId[rAssetId];
  final int? meshObjIdx = ctx.idx.meshByImageObj[objIdx];
  double imgW = 0.0;
  double imgH = 0.0;
  if (resolvedImgId != null && resolvedImgId < ctx.doc.images.length) {
    final IrImageAsset img = ctx.doc.images[resolvedImgId];
    final (double w, double h)? decl =
        ctx.imageDeclaredSizeByDocIdx[resolvedImgId];
    final bool hasIntrinsic = img.width > 1 || img.height > 1;
    imgW = hasIntrinsic
        ? img.width.toDouble()
        : (decl?.$1 ?? img.width.toDouble());
    imgH = hasIntrinsic
        ? img.height.toDouble()
        : (decl?.$2 ?? img.height.toDouble());
    if (meshObjIdx == null) {
      tf.anchorX += o.flt(RivePropKey.imageOriginX, 0.5) * imgW;
      tf.anchorY += o.flt(RivePropKey.imageOriginY, 0.5) * imgH;
    }
  }
  final List<int> meshGids = <int>[];
  if (meshObjIdx != null) {
    final int? meshGid = _buildUvMeshGeometry(
      meshObjIdx: meshObjIdx,
      abObjs: ctx.abObjs,
      meshVertsByMeshObj: ctx.idx.meshVertsByMeshObj,
      doc: ctx.doc,
      vertexAnimByPathObj: ctx.vertexAnimByPathObj,
    );
    if (meshGid != null) {
      meshGids.add(meshGid);
      ctx.geomIdByObjIdx[meshObjIdx] = meshGid;
    }
  }
  return (
    imageId: resolvedImgId,
    width: imgW,
    height: imgH,
    meshGids: meshGids,
  );
}

int? _wireNestedArtboardNode(
  _ArtboardCtx ctx,
  int objIdx,
  int nid,
  IrTransform tf,
) {
  final _RivObject o = ctx.abObjs[objIdx];
  final int targetAb = o.u32(RivePropKey.nestedArtboardId, 0);
  int? resolvedPrecompIdx;
  if (targetAb >= 0 &&
      targetAb < ctx.totalArtboards &&
      targetAb != ctx.compIdx) {
    resolvedPrecompIdx = targetAb;
    if (o.typeKey != RiveTypeKey.nestedArtboardLayout &&
        targetAb < ctx.artboardSizes.length &&
        targetAb < ctx.artboardOrigins.length) {
      final (double tw, double th) = ctx.artboardSizes[targetAb];
      final (double tox, double toy) = ctx.artboardOrigins[targetAb];
      tf.anchorX += tw * tox;
      tf.anchorY += th * toy;
    }
  }
  for (final int childObj in ctx.idx.childrenOf[objIdx] ?? const <int>[]) {
    _wireNestedArtboardChild(ctx, o, childObj, nid, resolvedPrecompIdx);
  }
  return resolvedPrecompIdx;
}

void _wireNestedArtboardChild(
  _ArtboardCtx ctx,
  _RivObject hostObj,
  int childObj,
  int nid,
  int? precompIdx,
) {
  final _RivObject co = ctx.abObjs[childObj];
  if (co.typeKey == RiveTypeKey.nestedSimpleAnimation) {
    final double spd = co.flt(RivePropKey.nestedSimpleSpeed, 1.0);
    if ((spd - 1.0).abs() > 1e-4) {
      ctx.nestedSimpleSpeedByPrecompNode[nid] = spd;
    }
    if (precompIdx != null) {
      final int localAnimIdx = co.u32(RivePropKey.nestedAnimationId, 0);
      final bool playing = co.u32(201, 0) != 0;
      ctx.nestedSimpleAnimObjToPrecompNode[childObj] = nid;
      ctx.liveNestedSimpleSpecsOut.add(
        (ctx.compIdx, nid, precompIdx, localAnimIdx, spd, playing),
      );
    }
  } else if (co.typeKey == RiveTypeKey.nestedRemapAnimation) {
    if (precompIdx != null) {
      final int localAnimIdx = co.u32(RivePropKey.nestedAnimationId, 0);
      ctx.nestedRemapToPrecompNode[childObj] = (nid, precompIdx, localAnimIdx);
      ctx.nestedRemapSpecsOut.add((ctx.compIdx, nid, precompIdx, localAnimIdx));
    }
  } else if (co.typeKey == RiveTypeKey.nestedStateMachine &&
      precompIdx != null) {
    final int smLocalIdx = co.u32(RivePropKey.nestedAnimationId, 0);
    ctx.nestedStateMachinesOut.add((ctx.compIdx, precompIdx, smLocalIdx));
    final List<int> bPath = hostObj.pathIds(582);
    final List<NestedInputInitData> inits = _collectNestedSmInputs(
      ctx,
      childObj,
      nid,
    );
    ctx.liveNestedSmSpecsOut.add((
      ctx.compIdx,
      nid,
      precompIdx,
      smLocalIdx,
      bPath.isEmpty ? null : bPath,
      inits,
      hostObj.flt(RivePropKey.nestedArtboardSpeed, 1.0),
    ));
  }
}

List<NestedInputInitData> _collectNestedSmInputs(
  _ArtboardCtx ctx,
  int smObjIdx,
  int nid,
) {
  final List<NestedInputInitData> inits = <NestedInputInitData>[];
  for (final int nChild in ctx.idx.childrenOf[smObjIdx] ?? const <int>[]) {
    final _RivObject nco = ctx.abObjs[nChild];
    final int inpIdx = nco.u32(237, 0);
    switch (nco.typeKey) {
      case RiveTypeKey.nestedNumber:
        ctx.nestedInputByObjIdx[nChild] = (nid, inpIdx, false);
        if (nco.props.containsKey(239)) {
          inits.add(
            NestedInputInitData(
              inputIndex: inpIdx,
              numberValue: nco.flt(239, 0.0),
            ),
          );
        }
      case RiveTypeKey.nestedBool:
        ctx.nestedInputByObjIdx[nChild] = (nid, inpIdx, true);
        if (nco.props.containsKey(238)) {
          inits.add(
            NestedInputInitData(
              inputIndex: inpIdx,
              boolValue: nco.u32(238, 0) != 0,
            ),
          );
        }
      case RiveTypeKey.nestedTrigger:
        ctx.nestedInputByObjIdx[nChild] = (nid, inpIdx, false);
        ctx.nestedTriggerObjIds.add(nChild);
    }
  }
  return inits;
}

void _emitFlatDrawOrderArtboard(_ArtboardCtx ctx) {
  final List<(int drawableObj, int? gateRuleObj, int? gateTargetId)>
      drawEntries = _buildFlatDrawEntries(ctx);
  final List<int> openChainObjs = <int>[0];
  final List<int> openChainNodeIds = <int>[ctx.artboardNodeId];
  for (final (int shapeObjIdx, int? gateRuleObj, int? gateTargetId)
      in drawEntries) {
    _emitFlatDrawableEntry(
      ctx,
      shapeObjIdx,
      gateRuleObj,
      gateTargetId,
      openChainObjs,
      openChainNodeIds,
    );
  }
}

List<(int drawableObj, int? gateRuleObj, int? gateTargetId)>
    _buildFlatDrawEntries(_ArtboardCtx ctx) {
  final Map<int, int?> effectiveRuleByDrawable = <int, int?>{};
  final List<int> drawOrderBackToFront = _computeRiveBackToFrontDrawOrder(
    abObjs: ctx.abObjs,
    sceneEnd: ctx.sceneEnd,
    childrenOf: ctx.idx.childrenOf,
    drawRulesByNodeObj: ctx.idx.drawRulesByNodeObj,
    drawTargetsByRulesObj: ctx.idx.drawTargetsByRulesObj,
    effectiveRuleByDrawableOut: effectiveRuleByDrawable,
  );

  final List<(int, int?, int?)> drawEntries = <(int, int?, int?)>[
    for (final int d in drawOrderBackToFront)
      if (effectiveRuleByDrawable[d] != null &&
          ctx.keyed.animatedDrawRuleTargets
              .containsKey(effectiveRuleByDrawable[d]))
        (
          d,
          effectiveRuleByDrawable[d]!,
          ctx.abObjs[effectiveRuleByDrawable[d]!]
              .u32(RivePropKey.drawRulesTargetId, 0),
        )
      else
        (d, null, null),
  ];

  for (final MapEntry<int, Set<int>> e
      in ctx.keyed.animatedDrawRuleTargets.entries) {
    _insertAltDrawRuleSlots(
      ctx,
      drawEntries,
      effectiveRuleByDrawable,
      e.key,
      e.value,
    );
  }
  return drawEntries;
}

void _insertAltDrawRuleSlots(
  _ArtboardCtx ctx,
  List<(int, int?, int?)> drawEntries,
  Map<int, int?> effectiveRuleByDrawable,
  int ruleObj,
  Set<int> altTargets,
) {
  final int defaultTgt =
      ctx.abObjs[ruleObj].u32(RivePropKey.drawRulesTargetId, 0);
  final Set<int> governedDrawables = <int>{
    for (final MapEntry<int, int?> de in effectiveRuleByDrawable.entries)
      if (de.value == ruleObj) de.key,
  };
  if (governedDrawables.isEmpty) return;

  for (final int altTgt in altTargets) {
    if (altTgt == defaultTgt) continue;
    final List<int> altOrder = _computeRiveBackToFrontDrawOrder(
      abObjs: ctx.abObjs,
      sceneEnd: ctx.sceneEnd,
      childrenOf: ctx.idx.childrenOf,
      drawRulesByNodeObj: ctx.idx.drawRulesByNodeObj,
      drawTargetsByRulesObj: ctx.idx.drawTargetsByRulesObj,
      ruleTargetOverrides: <int, int>{ruleObj: altTgt},
    );
    _spliceGovernedSlices(
      drawEntries,
      altOrder,
      governedDrawables,
      ruleObj,
      altTgt,
    );
  }
}

void _spliceGovernedSlices(
  List<(int, int?, int?)> drawEntries,
  List<int> altOrder,
  Set<int> governedDrawables,
  int ruleObj,
  int altTgt,
) {
  int idx = 0;
  while (idx < altOrder.length) {
    if (!governedDrawables.contains(altOrder[idx])) {
      idx++;
      continue;
    }
    final int? prevAnchor =
        _findPrevUngovernedAnchor(altOrder, idx, governedDrawables);
    final List<(int, int?, int?)> slice = <(int, int?, int?)>[];
    while (idx < altOrder.length && governedDrawables.contains(altOrder[idx])) {
      slice.add((altOrder[idx], ruleObj, altTgt));
      idx++;
    }
    final int insertPos = _findDrawEntryInsertPos(drawEntries, prevAnchor);
    drawEntries.insertAll(insertPos, slice);
  }
}

int? _findPrevUngovernedAnchor(
  List<int> altOrder,
  int idx,
  Set<int> governedDrawables,
) {
  for (int p = idx - 1; p >= 0; p--) {
    if (!governedDrawables.contains(altOrder[p])) return altOrder[p];
  }
  return null;
}

int _findDrawEntryInsertPos(
  List<(int, int?, int?)> drawEntries,
  int? prevAnchor,
) {
  if (prevAnchor == null) return 0;
  for (int k = drawEntries.length - 1; k >= 0; k--) {
    if (drawEntries[k].$1 == prevAnchor && drawEntries[k].$2 == null) {
      return k + 1;
    }
  }
  return 0;
}

int _maybeInsertSoloGate(
  _ArtboardCtx ctx,
  int parentObj,
  int childObj,
  int parentNid,
) {
  if (parentObj <= 0 || ctx.abObjs[parentObj].typeKey != RiveTypeKey.solo) {
    return parentNid;
  }
  int activeObjId =
      ctx.abObjs[parentObj].u32(RivePropKey.soloActiveComponentId, -1);
  if (activeObjId < 0) {
    final List<int> sKids = ctx.idx.childrenOf[parentObj] ?? const <int>[];
    if (sKids.isNotEmpty) activeObjId = sKids.last;
  }
  final int gateNid = ctx.comp.nodes.length;
  ctx.comp.nodes.add(
    IrNode(
      id: gateNid,
      kind: NodeKind.group,
      parentId: parentNid,
      name: '__solo_gate_${parentObj}_$childObj',
      visible: childObj == activeObjId,
    ),
  );
  ctx.soloGateNodesBySoloObj
      .putIfAbsent(parentObj, () => <int, List<int>>{})
      .putIfAbsent(childObj, () => <int>[])
      .add(gateNid);
  return gateNid;
}

void _syncFlatOpenAncestorChain(
  _ArtboardCtx ctx,
  int shapeObjIdx,
  List<int> openChainObjs,
  List<int> openChainNodeIds,
) {
  final List<int> desiredAncestors = <int>[];
  final Set<int> ancSeen = <int>{shapeObjIdx};
  int cur = ctx.abObjs[shapeObjIdx].u32(RivePropKey.parentId, 0);
  while (cur > 0 && cur < ctx.sceneEnd && ancSeen.add(cur)) {
    desiredAncestors.add(cur);
    cur = ctx.abObjs[cur].u32(RivePropKey.parentId, 0);
  }
  final List<int> chain = <int>[0, ...desiredAncestors.reversed];

  int common = 0;
  while (common < openChainObjs.length &&
      common < chain.length &&
      openChainObjs[common] == chain[common]) {
    common++;
  }
  openChainObjs.length = common;
  openChainNodeIds.length = common;

  for (int ci = common; ci < chain.length; ci++) {
    final int aObj = chain[ci];
    final _RivObject ao = ctx.abObjs[aObj];
    final int pObjIdx = openChainObjs.last;
    final int pNodeId =
        _maybeInsertSoloGate(ctx, pObjIdx, aObj, openChainNodeIds.last);
    final int gNid = ctx.comp.nodes.length;
    _bindNodeObj(ctx, aObj, gNid);
    final bool isBoneAnc =
        ao.typeKey == RiveTypeKey.bone || ao.typeKey == RiveTypeKey.rootBone;
    ctx.comp.nodes.add(
      IrNode(
        id: gNid,
        kind: isBoneAnc ? NodeKind.bone : NodeKind.group,
        parentId: pNodeId,
        name: ao.str(RivePropKey.name),
        opacity: ao.flt(RivePropKey.opacity, 1.0),
        boneLength: isBoneAnc ? ao.flt(RivePropKey.boneLength, 50.0) : 0.0,
        transform: _extractBoneOrNodeTransform(aObj, ctx.abObjs),
      ),
    );
    _attachClippingShapes(
      ctx,
      clipOwnerObjIdx: aObj,
      targetNodeId: gNid,
      parentNodeId: pNodeId,
      parentObjIdx: pObjIdx,
    );
    if (ao.typeKey == RiveTypeKey.layoutComponent) {
      _populateLayoutComponentDecorations(ctx, aObj, gNid);
    }
    openChainObjs.add(aObj);
    openChainNodeIds.add(gNid);
  }
}

int _maybeInsertDrawRuleGate(
  _ArtboardCtx ctx,
  int parentNodeId,
  int? gateRuleObj,
  int? gateTargetId,
) {
  if (gateRuleObj == null || gateTargetId == null) return parentNodeId;
  final int defaultTgt =
      ctx.abObjs[gateRuleObj].u32(RivePropKey.drawRulesTargetId, 0);
  final int drGateNid = ctx.comp.nodes.length;
  ctx.comp.nodes.add(
    IrNode(
      id: drGateNid,
      kind: NodeKind.group,
      parentId: parentNodeId,
      name: '__drawrule_gate_${gateRuleObj}_$gateTargetId',
      visible: gateTargetId == defaultTgt,
    ),
  );
  ctx.drawRuleGateNodesByRuleObj
      .putIfAbsent(gateRuleObj, () => <int, List<int>>{})
      .putIfAbsent(gateTargetId, () => <int>[])
      .add(drGateNid);
  return drGateNid;
}

void _emitFlatDrawableEntry(
  _ArtboardCtx ctx,
  int shapeObjIdx,
  int? gateRuleObj,
  int? gateTargetId,
  List<int> openChainObjs,
  List<int> openChainNodeIds,
) {
  final _RivObject so = ctx.abObjs[shapeObjIdx];
  final bool isListenerTarget =
      ctx.listeners.subtreeObjIds.contains(shapeObjIdx);
  final bool shapeHidden = (so.u32(RivePropKey.drawableFlags, 0) & 1) != 0;
  if (shapeHidden &&
      !ctx.keyed.keyedObjIds.contains(shapeObjIdx) &&
      !isListenerTarget) {
    return;
  }

  _syncFlatOpenAncestorChain(ctx, shapeObjIdx, openChainObjs, openChainNodeIds);
  final int parentObjIdx = openChainObjs.last;
  int parentNodeId = _maybeInsertSoloGate(
      ctx, parentObjIdx, shapeObjIdx, openChainNodeIds.last);
  parentNodeId =
      _maybeInsertDrawRuleGate(ctx, parentNodeId, gateRuleObj, gateTargetId);

  final int stk = so.typeKey;
  final _BuiltTextInfo? textInfo =
      stk == RiveTypeKey.text ? _buildTextConfigForObj(ctx, shapeObjIdx) : null;
  if (stk == RiveTypeKey.text && textInfo == null) return;

  final int shapeNid = ctx.comp.nodes.length;
  _bindNodeObj(ctx, shapeObjIdx, shapeNid);
  final IrTransform stf = _extractTransform(so);
  if (textInfo != null) {
    _applyTextNodeTransform(
      ctx,
      shapeObjIdx,
      parentObjIdx,
      stf,
      textInfo,
      useParentVAlign: false,
    );
  }
  final _ResolvedImageProps img = stk == RiveTypeKey.image
      ? _resolveImageNodeProps(ctx, shapeObjIdx, stf)
      : _kEmptyImageProps;
  final int? precompIdx = _isNestedArtboardType(stk)
      ? _wireNestedArtboardNode(ctx, shapeObjIdx, shapeNid, stf)
      : null;

  ctx.comp.nodes.add(
    IrNode(
      id: shapeNid,
      kind: switch (stk) {
        RiveTypeKey.image => NodeKind.image,
        RiveTypeKey.text => NodeKind.text,
        RiveTypeKey.nestedArtboard ||
        RiveTypeKey.nestedArtboardLeaf ||
        RiveTypeKey.nestedArtboardLayout =>
          NodeKind.precomp,
        RiveTypeKey.artboardList => NodeKind.group,
        _ => NodeKind.shape,
      },
      parentId: parentNodeId,
      name: so.str(RivePropKey.name),
      opacity: (shapeHidden && isListenerTarget)
          ? 0.0
          : so.flt(RivePropKey.opacity, 1.0),
      visible: !shapeHidden || isListenerTarget,
      blendMode: _drawableBlendMode(so, stk),
      imageId: img.imageId,
      imageWidth: img.width,
      imageHeight: img.height,
      geometryIds: List<int>.of(img.meshGids),
      precompIndex: precompIdx,
      textConfigId: textInfo?.textConfigId,
      transform: stf,
    ),
  );
  final int effectiveNode = _attachClippingShapes(
    ctx,
    clipOwnerObjIdx: shapeObjIdx,
    targetNodeId: shapeNid,
    parentNodeId: parentNodeId,
    parentObjIdx: parentObjIdx,
  );
  final int siblingParent =
      effectiveNode != shapeNid ? effectiveNode : parentNodeId;
  if (stk == RiveTypeKey.shape) {
    _populateShapeNode(ctx, shapeObjIdx, shapeNid, siblingParent);
  }
}
