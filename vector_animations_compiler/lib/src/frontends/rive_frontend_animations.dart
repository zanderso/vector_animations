// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'rive_frontend.dart';

typedef _AnimParseCtx = ({
  _ArtboardCtx ab,
  List<Map<int, String>> artboardEventNames,
  List<List<double>> artboardAnimDurationsSec,
  Map<int, _TtfMetrics> fontMetricsByRiveAssetId,
  Map<int, Map<int, Object>> origLayoutProps,
  Map<int,
      ({double x, double y, double w, double h, bool visible})> restFlexLayout,
  Map<(int, int), double>? measuredPathLengthsOut,
  Set<int> listenerTargetHitboxObjIds,
  int animBaseIdx,
  bool hasMultiLayerSm,
  Set<int> artboardDisplayControlledOwners,
  Map<int, int> liveFlexIndexByObjIdx,
  List<IrKeyframe> pendingKeyframes,
  List<_RivObject?> pendingElastic,
  List<bool> pendingValueInterp,
  Map<int, Map<int, List<IrKeyframe>>> pendingDashLengthTracks,
  Map<int, Map<int, List<IrKeyframe>>> pendingGradTracks,
  Map<int, Map<int, Map<int, List<IrKeyframe>>>> pendingGradStopTracks,
  Map<IrAnimation,
      Map<int, Map<int, List<IrKeyframe>>>> pendingJoystickTracksByAnim,
  Map<int, Map<int, Map<int, List<IrKeyframe>>>> pendingVertexTracks,
  Map<int, Map<int, List<IrKeyframe>>> pendingParamPolyTracks,
  Map<(int, AnimatedProperty), List<IrKeyframe>> pendingObjTracks,
  Map<(int, int), List<IrKeyframe>> pendingConstraintTracks,
  Map<(int, int), List<IrKeyframe>> pendingLayoutTracks,
  Map<int, List<(int animIdx, double frame)>> eventFramesByEventObj,
  List<
      (
        IrStateMachine sm,
        IrStateMachineLayer layer,
        IrStateTransition tr
      )> vmGatedTransitions,
});

final class _AnimStreamCursor {
  IrAnimation? currentAnim;
  int currentKeyedObjId = -1;
  int currentKeyedPropKey = -1;
  IrStateMachine? currentSm;
  IrStateMachineLayer? currentLayer;
  IrState? currentState;
  IrStateTransition? currentTransition;
  List<int>? lastLayerBindableNumPath;
  List<int> currentListenerTargetNodeIds = const <int>[];
  PointerListenerEvent? currentListenerEvent;
  bool currentListenerIsEventListener = false;
  int currentListenerEventObjId = -1;
  String? currentListenerListenEventName;
}

typedef _LayoutAnimScan = ({
  Set<int> displayControlledOwners,
  Set<int> displayAnimatedLayoutObjs,
  Set<int> displayAnimatedStyleObjs,
  Set<int> gapAnimatedLayoutObjs,
  Set<int> unmodeledLayoutAnimatedOwners,
  int displayControlledClips,
});

void _parseAnimationsAndStateMachines(
  _ArtboardCtx ab, {
  required List<Map<int, String>> artboardEventNames,
  required List<List<double>> artboardAnimDurationsSec,
  required Map<int, _TtfMetrics> fontMetricsByRiveAssetId,
  required Map<int, Map<int, Object>> origLayoutProps,
  required Map<int, ({double x, double y, double w, double h, bool visible})>
      restFlexLayout,
  required Map<(int, int), double>? measuredPathLengthsOut,
}) {
  final int animBaseIdx = ab.doc.animations.length;
  int smLayerCount = 0;
  for (int k = ab.sceneEnd; k < ab.abObjs.length; k++) {
    if (ab.abObjs[k].typeKey == RiveTypeKey.stateMachineLayer) smLayerCount++;
  }
  final bool hasMultiLayerSm = smLayerCount >= 2;
  final _LayoutAnimScan layoutScan = _scanAnimatedLayoutControl(
    ab.abObjs,
    ab.sceneEnd,
    hasMultiLayerSm,
  );
  final Map<int, int> liveFlexIndexByObjIdx = <int, int>{};
  if (restFlexLayout.isNotEmpty) {
    _buildLiveFlexTree(
      ab,
      layoutScan: layoutScan,
      hasMultiLayerSm: hasMultiLayerSm,
      origLayoutProps: origLayoutProps,
      restFlexLayout: restFlexLayout,
      fontMetricsByRiveAssetId: fontMetricsByRiveAssetId,
      liveFlexIndexByObjIdx: liveFlexIndexByObjIdx,
    );
  }

  final _AnimParseCtx ctx = (
    ab: ab,
    artboardEventNames: artboardEventNames,
    artboardAnimDurationsSec: artboardAnimDurationsSec,
    fontMetricsByRiveAssetId: fontMetricsByRiveAssetId,
    origLayoutProps: origLayoutProps,
    restFlexLayout: restFlexLayout,
    measuredPathLengthsOut: measuredPathLengthsOut,
    listenerTargetHitboxObjIds: <int>{
      ...ab.listeners.subtreeObjIds,
      ...ab.listeners.ancestorObjIds,
    },
    animBaseIdx: animBaseIdx,
    hasMultiLayerSm: hasMultiLayerSm,
    artboardDisplayControlledOwners: layoutScan.displayControlledOwners,
    liveFlexIndexByObjIdx: liveFlexIndexByObjIdx,
    pendingKeyframes: <IrKeyframe>[],
    pendingElastic: <_RivObject?>[],
    pendingValueInterp: <bool>[],
    pendingDashLengthTracks: <int, Map<int, List<IrKeyframe>>>{},
    pendingGradTracks: <int, Map<int, List<IrKeyframe>>>{},
    pendingGradStopTracks: <int, Map<int, Map<int, List<IrKeyframe>>>>{},
    pendingJoystickTracksByAnim: <IrAnimation,
        Map<int, Map<int, List<IrKeyframe>>>>{},
    pendingVertexTracks: <int, Map<int, Map<int, List<IrKeyframe>>>>{},
    pendingParamPolyTracks: <int, Map<int, List<IrKeyframe>>>{},
    pendingObjTracks: <(int, AnimatedProperty), List<IrKeyframe>>{},
    pendingConstraintTracks: <(int, int), List<IrKeyframe>>{},
    pendingLayoutTracks: <(int, int), List<IrKeyframe>>{},
    eventFramesByEventObj: <int, List<(int, double)>>{},
    vmGatedTransitions: <(
      IrStateMachine,
      IrStateMachineLayer,
      IrStateTransition
    )>[],
  );
  final _AnimStreamCursor cur = _AnimStreamCursor();

  for (int i = ab.sceneEnd; i < ab.abObjs.length; i++) {
    _dispatchAnimOrSmObject(ctx, cur, i);
  }
  _flushPendingTrack(ctx, cur);
  _flushAnimationExtras(ctx, cur);

  if (ab.doc.animations.length == animBaseIdx && ab.hasSkeletalOrConstraints) {
    _invokeSkeletalBake(
      ctx,
      IrAnimation(
        fps: 60.0,
        inPoint: 0.0,
        outPoint: 0.0,
        compositionIndex: ab.compIdx,
      ),
      isPrimaryAnim: true,
    );
  }
  _synthesizeVmGatedInputs(ctx);
  final Set<int> keyedJoystickObjs = _bakeKeyframedJoysticks(ctx);
  final Set<(int, int)> smBoundJoystickAxes =
      _lowerSingleAxisJoystickBlends(ctx);
  _attachJoystick2DLayers(ctx, keyedJoystickObjs, smBoundJoystickAxes);
}

void _dispatchAnimOrSmObject(_AnimParseCtx ctx, _AnimStreamCursor cur, int i) {
  final int tk = ctx.ab.abObjs[i].typeKey;
  if (_tryHandleAnimationObject(ctx, cur, i, tk)) return;
  if (_tryHandleStateMachineStructureObject(ctx, cur, i, tk)) return;
  _tryHandleStateMachineListenerObject(ctx, cur, i, tk);
}

_LayoutAnimScan _scanAnimatedLayoutControl(
  List<_RivObject> abObjs,
  int sceneEnd,
  bool hasMultiLayerSm,
) {
  final _LayoutAnimScan scan = (
    displayControlledOwners: <int>{},
    displayAnimatedLayoutObjs: <int>{},
    displayAnimatedStyleObjs: <int>{},
    gapAnimatedLayoutObjs: <int>{},
    unmodeledLayoutAnimatedOwners: <int>{},
    displayControlledClips: 0,
  );
  int kObj = -1;
  bool clipHadDisplay = false;
  int displayControlledClips = 0;

  for (int k = sceneEnd; k < abObjs.length; k++) {
    final _RivObject ko = abObjs[k];
    if (ko.typeKey == RiveTypeKey.linearAnimation) {
      if (clipHadDisplay) displayControlledClips++;
      clipHadDisplay = false;
      kObj = -1;
    } else if (ko.typeKey == RiveTypeKey.keyedObject) {
      kObj = ko.u32(RivePropKey.keyedObjectId, -1);
    } else if (ko.typeKey == RiveTypeKey.keyedProperty &&
        kObj > 0 &&
        kObj < sceneEnd) {
      final int pk = ko.u32(RivePropKey.keyedPropertyKey, -1);
      if (_recordAnimatedLayoutProp(
        scan,
        abObjs,
        sceneEnd,
        kObj,
        pk,
        hasMultiLayerSm,
      )) {
        clipHadDisplay = true;
      }
    }
  }
  if (clipHadDisplay) displayControlledClips++;
  return (
    displayControlledOwners: scan.displayControlledOwners,
    displayAnimatedLayoutObjs: scan.displayAnimatedLayoutObjs,
    displayAnimatedStyleObjs: scan.displayAnimatedStyleObjs,
    gapAnimatedLayoutObjs: scan.gapAnimatedLayoutObjs,
    unmodeledLayoutAnimatedOwners: scan.unmodeledLayoutAnimatedOwners,
    displayControlledClips: displayControlledClips,
  );
}

bool _recordAnimatedLayoutProp(
  _LayoutAnimScan scan,
  List<_RivObject> abObjs,
  int sceneEnd,
  int kObj,
  int pk,
  bool hasMultiLayerSm,
) {
  final bool isStyle = abObjs[kObj].typeKey == RiveTypeKey.layoutComponentStyle;
  final int owner = isStyle ? abObjs[kObj].u32(RivePropKey.parentId, 0) : kObj;
  final bool validOwner = owner > 0 &&
      owner < sceneEnd &&
      abObjs[owner].typeKey == RiveTypeKey.layoutComponent;

  if (hasMultiLayerSm && pk == RivePropKey.layoutDisplay) {
    if (isStyle) scan.displayAnimatedStyleObjs.add(kObj);
    if (validOwner) scan.displayAnimatedLayoutObjs.add(owner);
    _addLayoutAncestors(
      abObjs,
      sceneEnd,
      owner,
      scan.displayControlledOwners,
    );
    return true;
  }
  if (hasMultiLayerSm && (pk == 498 || pk == 499)) {
    if (validOwner) scan.gapAnimatedLayoutObjs.add(owner);
    return false;
  }
  if (isStyle &&
      validOwner &&
      _isUnmodeledLayoutStyleProp(pk, hasMultiLayerSm)) {
    scan.unmodeledLayoutAnimatedOwners.add(owner);
  }
  return false;
}

bool _isUnmodeledLayoutStyleProp(int pk, bool hasMultiLayerSm) => switch (pk) {
      508 ||
      509 ||
      510 ||
      511 ||
      RivePropKey.layoutPosLeft ||
      RivePropKey.layoutPosRight ||
      RivePropKey.layoutPosTop ||
      RivePropKey.layoutPosBottom ||
      RivePropKey.layoutWidthScaleType ||
      RivePropKey.layoutHeightScaleType =>
        true,
      RivePropKey.layoutDisplay => !hasMultiLayerSm,
      _ => false,
    };

void _addLayoutAncestors(
  List<_RivObject> abObjs,
  int sceneEnd,
  int startObj,
  Set<int> out,
) {
  int cur = startObj;
  int guard = 0;
  while (cur > 0 && cur < sceneEnd && guard++ < 32) {
    if (abObjs[cur].typeKey == RiveTypeKey.layoutComponent) out.add(cur);
    cur = abObjs[cur].u32(RivePropKey.parentId, 0);
  }
}

typedef _LiveFlexEnv = ({
  _ArtboardCtx ab,
  Map<int, Map<int, Object>> origLayoutProps,
  Map<int,
      ({double x, double y, double w, double h, bool visible})> restFlexLayout,
  Map<int, ({double x, double y, double w, double h, bool visible})> allVisFlex,
  Map<int, int> dataBoundTextLeafByLayoutObj,
  Set<int> dynamicContainerObjs,
  Map<int, int> liveFlexIndexByObjIdx,
});

int? _origStyleIdOf(
  _ArtboardCtx ab,
  Map<int, Map<int, Object>> origLayoutProps,
  int ownerObj,
) {
  final Object? rawSid = origLayoutProps[ownerObj]?[RivePropKey.layoutStyleId];
  if (rawSid is int &&
      rawSid > 0 &&
      rawSid < ab.sceneEnd &&
      ab.abObjs[rawSid].typeKey == RiveTypeKey.layoutComponentStyle) {
    return rawSid;
  }
  for (final int c in ab.idx.childrenOf[ownerObj] ?? const <int>[]) {
    if (ab.abObjs[c].typeKey == RiveTypeKey.layoutComponentStyle) return c;
  }
  return null;
}

int _u32Orig(
  Map<int, Map<int, Object>> origLayoutProps,
  int objIdx,
  int propKey,
  int def,
) {
  final Object? v = origLayoutProps[objIdx]?[propKey];
  return v is int ? v : def;
}

double _fltOrig(
  Map<int, Map<int, Object>> origLayoutProps,
  int objIdx,
  int propKey,
  double def,
) {
  final Object? v = origLayoutProps[objIdx]?[propKey];
  if (v is double) return v;
  if (v is int) return v.toDouble();
  return def;
}

void _buildLiveFlexTree(
  _ArtboardCtx ab, {
  required _LayoutAnimScan layoutScan,
  required bool hasMultiLayerSm,
  required Map<int, Map<int, Object>> origLayoutProps,
  required Map<int, ({double x, double y, double w, double h, bool visible})>
      restFlexLayout,
  required Map<int, _TtfMetrics> fontMetricsByRiveAssetId,
  required Map<int, int> liveFlexIndexByObjIdx,
}) {
  final Map<int, int> dataBoundTextLeafByLayoutObj =
      _collectDataBoundTextFlexLeaves(ab, origLayoutProps);

  final ({Set<int> containers, bool enableDisplayFlex}) displayInfo =
      _collectDisplayDynamicContainers(
    ab,
    layoutScan,
    hasMultiLayerSm,
    origLayoutProps,
  );
  final Set<int> dynamicContainerObjs = displayInfo.containers;
  final Set<int> dynamicTextRootObjs = _collectDynamicTextFlexRoots(
    ab,
    layoutScan: layoutScan,
    enableDisplayFlex: displayInfo.enableDisplayFlex,
    dataBoundTextLeafByLayoutObj: dataBoundTextLeafByLayoutObj,
    dynamicContainerObjs: dynamicContainerObjs,
  );
  if (!displayInfo.enableDisplayFlex && dynamicTextRootObjs.isEmpty) return;

  for (final int gObj in layoutScan.gapAnimatedLayoutObjs) {
    if (dynamicContainerObjs.contains(gObj)) {
      _addLayoutAncestors(
        ab.abObjs,
        ab.sceneEnd,
        ab.abObjs[gObj].u32(RivePropKey.parentId, 0),
        dynamicContainerObjs,
      );
    }
  }

  final Map<int, Map<int, Object>> allVisOv = <int, Map<int, Object>>{
    for (final int sid in layoutScan.displayAnimatedStyleObjs)
      sid: <int, Object>{RivePropKey.layoutDisplay: 0},
  };
  final Map<int, ({double x, double y, double w, double h, bool visible})>
      allVisFlex = const RiveFrontend()._resolveRiveFlexLayout(
    abObjs: ab.abObjs,
    sceneEnd: ab.sceneEnd,
    childrenOf: ab.idx.childrenOf,
    artboardWidth: ab.w,
    artboardHeight: ab.h,
    artboardSizes: ab.artboardSizes,
    doc: ab.doc,
    fontMetricsByRiveAssetId: fontMetricsByRiveAssetId,
    baseProps: origLayoutProps,
    propOverrides: allVisOv,
    writeBack: false,
  );

  final _LiveFlexEnv env = (
    ab: ab,
    origLayoutProps: origLayoutProps,
    restFlexLayout: restFlexLayout,
    allVisFlex: allVisFlex,
    dataBoundTextLeafByLayoutObj: dataBoundTextLeafByLayoutObj,
    dynamicContainerObjs: dynamicContainerObjs,
    liveFlexIndexByObjIdx: liveFlexIndexByObjIdx,
  );
  final List<int> rootCandidates = dynamicContainerObjs.where((int o) {
    final int p = ab.abObjs[o].u32(RivePropKey.parentId, 0);
    return p <= 0 ||
        p >= ab.sceneEnd ||
        ab.abObjs[p].typeKey != RiveTypeKey.layoutComponent;
  }).toList()
    ..sort();
  for (final int rootObj in rootCandidates) {
    _emitLiveFlexSubtree(
      env,
      rootObj,
      -1,
      isDynamicTextTree: dynamicTextRootObjs.contains(rootObj),
    );
  }
}

Map<int, int> _collectDataBoundTextFlexLeaves(
  _ArtboardCtx ab,
  Map<int, Map<int, Object>> origLayoutProps,
) {
  final Map<int, int> out = <int, int>{};
  for (int o = 1; o < ab.sceneEnd; o++) {
    if (ab.abObjs[o].typeKey != RiveTypeKey.textValueRun) continue;
    final bool hasTextBind = ab.abObjs[o].dataBinds
        .any((_RivObject db) => db.u32(586, -1) == RivePropKey.textRunText);
    if (!hasTextBind) continue;
    final int textObj = ab.abObjs[o].u32(RivePropKey.parentId, 0);
    if (textObj <= 0 ||
        textObj >= ab.sceneEnd ||
        ab.abObjs[textObj].typeKey != RiveTypeKey.text) {
      continue;
    }
    final int layoutObj = ab.abObjs[textObj].u32(RivePropKey.parentId, 0);
    if (layoutObj <= 0 ||
        layoutObj >= ab.sceneEnd ||
        ab.abObjs[layoutObj].typeKey != RiveTypeKey.layoutComponent) {
      continue;
    }
    if (_hasHugOrWrapAncestor(ab, origLayoutProps, layoutObj)) {
      out[layoutObj] = textObj;
    }
  }
  return out;
}

bool _hasHugOrWrapAncestor(
  _ArtboardCtx ab,
  Map<int, Map<int, Object>> origLayoutProps,
  int startObj,
) {
  int p = startObj;
  int guard = 0;
  while (p > 0 && p < ab.sceneEnd && guard++ < 32) {
    if (ab.abObjs[p].typeKey == RiveTypeKey.layoutComponent) {
      final int? sid = _origStyleIdOf(ab, origLayoutProps, p);
      if (sid != null &&
          (_u32Orig(origLayoutProps, sid, RivePropKey.layoutWidthScaleType,
                      0) ==
                  2 ||
              _u32Orig(origLayoutProps, sid, RivePropKey.layoutHeightScaleType,
                      0) ==
                  2 ||
              _u32Orig(origLayoutProps, sid, 604, 0) != 0)) {
        return true;
      }
    }
    p = ab.abObjs[p].u32(RivePropKey.parentId, 0);
  }
  return false;
}

({Set<int> containers, bool enableDisplayFlex})
    _collectDisplayDynamicContainers(
  _ArtboardCtx ab,
  _LayoutAnimScan layoutScan,
  bool hasMultiLayerSm,
  Map<int, Map<int, Object>> origLayoutProps,
) {
  final Set<int> containers = <int>{};
  if (!hasMultiLayerSm || layoutScan.displayAnimatedLayoutObjs.isEmpty) {
    return (containers: containers, enableDisplayFlex: false);
  }
  bool anyWrapDynamic = false;
  for (final int dObj in layoutScan.displayAnimatedLayoutObjs) {
    if (_markDisplayLayoutAncestors(ab, origLayoutProps, dObj, containers)) {
      anyWrapDynamic = true;
    }
  }
  final bool enable = anyWrapDynamic || layoutScan.displayControlledClips >= 2;
  if (!enable) containers.clear();
  return (containers: containers, enableDisplayFlex: enable);
}

bool _markDisplayLayoutAncestors(
  _ArtboardCtx ab,
  Map<int, Map<int, Object>> origLayoutProps,
  int dObj,
  Set<int> containers,
) {
  bool sawWrap = false;
  int p = ab.abObjs[dObj].u32(RivePropKey.parentId, 0);
  int guard = 0;
  while (p > 0 && p < ab.sceneEnd && guard++ < 32) {
    if (ab.abObjs[p].typeKey == RiveTypeKey.layoutComponent) {
      containers.add(p);
      final int? sid = _origStyleIdOf(ab, origLayoutProps, p);
      if (sid != null && _u32Orig(origLayoutProps, sid, 604, 0) != 0) {
        sawWrap = true;
      }
    }
    p = ab.abObjs[p].u32(RivePropKey.parentId, 0);
  }
  return sawWrap;
}

Set<int> _collectDynamicTextFlexRoots(
  _ArtboardCtx ab, {
  required _LayoutAnimScan layoutScan,
  required bool enableDisplayFlex,
  required Map<int, int> dataBoundTextLeafByLayoutObj,
  required Set<int> dynamicContainerObjs,
}) {
  final Set<int> roots = <int>{};
  for (final int leafObj in dataBoundTextLeafByLayoutObj.keys) {
    int top = leafObj;
    int p = ab.abObjs[leafObj].u32(RivePropKey.parentId, 0);
    int guard = 0;
    while (p > 0 &&
        p < ab.sceneEnd &&
        ab.abObjs[p].typeKey == RiveTypeKey.layoutComponent &&
        guard++ < 32) {
      top = p;
      p = ab.abObjs[p].u32(RivePropKey.parentId, 0);
    }
    if (!dynamicContainerObjs.contains(top) &&
        _subtreeHasUnmodeledLayoutAnim(
          ab,
          layoutScan,
          enableDisplayFlex,
          top,
        )) {
      continue;
    }
    roots.add(top);
    _addLayoutAncestors(ab.abObjs, ab.sceneEnd, leafObj, dynamicContainerObjs);
  }
  return roots;
}

bool _subtreeHasUnmodeledLayoutAnim(
  _ArtboardCtx ab,
  _LayoutAnimScan layoutScan,
  bool enableDisplayFlex,
  int rootObj,
) {
  if (layoutScan.unmodeledLayoutAnimatedOwners.contains(rootObj)) return true;
  if (!enableDisplayFlex &&
      layoutScan.displayAnimatedLayoutObjs.contains(rootObj)) {
    return true;
  }
  for (final int c in ab.idx.childrenOf[rootObj] ?? const <int>[]) {
    if (ab.abObjs[c].typeKey == RiveTypeKey.layoutComponent &&
        _subtreeHasUnmodeledLayoutAnim(ab, layoutScan, enableDisplayFlex, c)) {
      return true;
    }
  }
  return false;
}

int _packPosEdgeUnits(Map<int, Map<int, Object>> origLayoutProps, int? sid) {
  if (sid == null) return 0;
  final Map<int, Object>? props = origLayoutProps[sid];
  int uL = _u32Orig(origLayoutProps, sid, 621, 0);
  int uR = _u32Orig(origLayoutProps, sid, 622, 0);
  int uT = _u32Orig(origLayoutProps, sid, 623, 0);
  int uB = _u32Orig(origLayoutProps, sid, 624, 0);
  if (uL == 0 && uR == 0) {
    if (props?.containsKey(RivePropKey.layoutPosLeft) ?? false) uL = 1;
    if (props?.containsKey(RivePropKey.layoutPosRight) ?? false) uR = 1;
  }
  if (uT == 0 && uB == 0) {
    if (props?.containsKey(RivePropKey.layoutPosTop) ?? false) uT = 1;
    if (props?.containsKey(RivePropKey.layoutPosBottom) ?? false) uB = 1;
  }
  return (uL & 3) | ((uR & 3) << 2) | ((uT & 3) << 4) | ((uB & 3) << 6);
}

(int hAlign, int vAlign, int justifyMode) _decodeAlignOrig(
  int alignType, {
  int? explicitJustify,
}) {
  int h;
  int v;
  int jm = 0;
  if (alignType >= 9 && alignType <= 17) {
    final int band = (alignType - 9) ~/ 3;
    h = v = (alignType - 9) % 3;
    jm = band + 1;
  } else {
    final int a = alignType.clamp(0, 8);
    h = a % 3;
    v = a ~/ 3;
  }
  if (explicitJustify != null && explicitJustify >= 3 && explicitJustify <= 5) {
    jm = explicitJustify - 2;
  }
  return (h, v, jm);
}

void _emitLiveFlexSubtree(
  _LiveFlexEnv env,
  int objIdx,
  int parentFlexIdx, {
  required bool isDynamicTextTree,
}) {
  if (env.liveFlexIndexByObjIdx.containsKey(objIdx)) return;
  final List<int>? nids = env.ab.nodeIdsByObjIdx[objIdx];
  if (nids == null || nids.isEmpty) return;

  final bool hasLayoutChildren =
      (env.ab.idx.childrenOf[objIdx] ?? const <int>[]).any(
    (int c) => env.ab.abObjs[c].typeKey == RiveTypeKey.layoutComponent,
  );
  final bool isContainer =
      env.dynamicContainerObjs.contains(objIdx) && hasLayoutChildren;
  final int myIdx = env.ab.doc.liveFlexNodes.length;
  env.liveFlexIndexByObjIdx[objIdx] = myIdx;
  env.ab.doc.liveFlexNodes.add(
    _buildIrLiveFlexNode(
      env,
      objIdx: objIdx,
      nid: nids.first,
      parentFlexIdx: parentFlexIdx,
      isContainer: isContainer,
      isDynamicTextTree: isDynamicTextTree,
    ),
  );
  if (!isContainer) return;

  for (final int child in env.ab.idx.childrenOf[objIdx] ?? const <int>[]) {
    if (env.ab.abObjs[child].typeKey != RiveTypeKey.layoutComponent) continue;
    final int? csid = _origStyleIdOf(env.ab, env.origLayoutProps, child);
    final bool cAbs =
        csid != null && _u32Orig(env.origLayoutProps, csid, 597, 1) == 2;
    if (cAbs && !env.dynamicContainerObjs.contains(child)) continue;
    _emitLiveFlexSubtree(
      env,
      child,
      myIdx,
      isDynamicTextTree: isDynamicTextTree,
    );
  }
}

IrLiveFlexNode _buildIrLiveFlexNode(
  _LiveFlexEnv env, {
  required int objIdx,
  required int nid,
  required int parentFlexIdx,
  required bool isContainer,
  required bool isDynamicTextTree,
}) {
  final Map<int, Map<int, Object>> orig = env.origLayoutProps;
  final int? sid = _origStyleIdOf(env.ab, orig, objIdx);
  final bool isRoot = parentFlexIdx < 0;
  final int textNodeIdx = _resolveBoundTextNodeIdx(env, objIdx);
  final st = _readLiveFlexStyleProps(orig, sid);
  final sizing = _resolveLiveFlexSizing(
    env,
    objIdx: objIdx,
    sid: sid,
    isRoot: isRoot,
    isContainer: isContainer,
    isDynamicTextTree: isDynamicTextTree,
    textNodeIdx: textNodeIdx,
  );
  final bool emitPosInsets = st.isAbsolute && (!isRoot || isDynamicTextTree);
  final pos = _readLiveFlexPosInsets(orig, sid, emitPosInsets: emitPosInsets);

  return IrLiveFlexNode(
    compositionIndex: env.ab.compIdx,
    nodeId: nid,
    parentFlexIndex: parentFlexIdx,
    rectGeometryId: env.ab.layoutRectGeomIdByObjIdx[objIdx] ?? kNoResourceId,
    direction: st.direction,
    wrap: st.wrap,
    hAlign: st.hAlign,
    vAlign: st.vAlign,
    justifyMode: st.justifyMode,
    widthScaleType: sizing.wScale,
    heightScaleType: sizing.hScale,
    widthUnit: st.widthUnit,
    heightUnit: st.heightUnit,
    alignSelf: st.alignSelf,
    isAbsolute: emitPosInsets,
    clipToBounds: _u32Orig(orig, objIdx, RivePropKey.layoutClip, 0) != 0,
    baseWidth: sizing.baseW,
    baseHeight: sizing.baseH,
    maxWidth: st.maxWidth,
    maxHeight: st.maxHeight,
    padLeft: st.padLeft,
    padRight: st.padRight,
    padTop: st.padTop,
    padBottom: st.padBottom,
    marginLeft: st.marginLeft,
    marginRight: st.marginRight,
    marginTop: st.marginTop,
    marginBottom: st.marginBottom,
    gapH: st.gapH,
    gapV: st.gapV,
    flexGrow: st.flexGrow,
    flexShrink: st.flexShrink,
    textNodeIndex: textNodeIdx,
    posEdgeUnits: pos.units,
    posLeft: pos.left,
    posRight: pos.right,
    posTop: pos.top,
    posBottom: pos.bottom,
  );
}

int _resolveBoundTextNodeIdx(_LiveFlexEnv env, int objIdx) {
  final int? boundTextObj = env.dataBoundTextLeafByLayoutObj[objIdx];
  if (boundTextObj == null) return -1;
  final List<int>? textNids = env.ab.nodeIdsByObjIdx[boundTextObj];
  return (textNids != null && textNids.isNotEmpty) ? textNids.first : -1;
}

({
  int direction,
  int wrap,
  int hAlign,
  int vAlign,
  int justifyMode,
  int widthUnit,
  int heightUnit,
  int alignSelf,
  bool isAbsolute,
  double maxWidth,
  double maxHeight,
  double padLeft,
  double padRight,
  double padTop,
  double padBottom,
  double marginLeft,
  double marginRight,
  double marginTop,
  double marginBottom,
  double gapH,
  double gapV,
  double flexGrow,
  double flexShrink,
}) _readLiveFlexStyleProps(Map<int, Map<int, Object>> orig, int? sid) {
  if (sid == null) {
    return (
      direction: 2,
      wrap: 0,
      hAlign: 0,
      vAlign: 0,
      justifyMode: 0,
      widthUnit: 1,
      heightUnit: 1,
      alignSelf: 0,
      isAbsolute: false,
      maxWidth: 0.0,
      maxHeight: 0.0,
      padLeft: 0.0,
      padRight: 0.0,
      padTop: 0.0,
      padBottom: 0.0,
      marginLeft: 0.0,
      marginRight: 0.0,
      marginTop: 0.0,
      marginBottom: 0.0,
      gapH: 0.0,
      gapV: 0.0,
      flexGrow: 0.0,
      flexShrink: 0.0,
    );
  }
  final int alignType = _u32Orig(orig, sid, 632, 0);
  final int? expJust =
      (orig[sid]?.containsKey(RivePropKey.layoutJustifyContent) ?? false)
          ? _u32Orig(orig, sid, RivePropKey.layoutJustifyContent, 0)
          : null;
  final (int hAlign, int vAlign, int justifyMode) =
      _decodeAlignOrig(alignType, explicitJustify: expJust);
  return (
    direction: _u32Orig(orig, sid, 598, 2),
    wrap: _u32Orig(orig, sid, 604, 0),
    hAlign: hAlign,
    vAlign: vAlign,
    justifyMode: justifyMode,
    widthUnit: _u32Orig(orig, sid, 607, 1),
    heightUnit: _u32Orig(orig, sid, 608, 1),
    alignSelf: _u32Orig(orig, sid, RivePropKey.layoutAlignSelf, 0),
    isAbsolute: _u32Orig(orig, sid, 597, 1) == 2,
    maxWidth:
        _u32Orig(orig, sid, 629, 0) == 1 ? _fltOrig(orig, sid, 500, 0.0) : 0.0,
    maxHeight:
        _u32Orig(orig, sid, 630, 0) == 1 ? _fltOrig(orig, sid, 501, 0.0) : 0.0,
    padLeft: _fltOrig(orig, sid, 512, 0.0),
    padRight: _fltOrig(orig, sid, 513, 0.0),
    padTop: _fltOrig(orig, sid, 514, 0.0),
    padBottom: _fltOrig(orig, sid, 515, 0.0),
    marginLeft: _fltOrig(orig, sid, 508, 0.0),
    marginRight: _fltOrig(orig, sid, 509, 0.0),
    marginTop: _fltOrig(orig, sid, 510, 0.0),
    marginBottom: _fltOrig(orig, sid, 511, 0.0),
    gapH: _fltOrig(orig, sid, 498, 0.0),
    gapV: _fltOrig(orig, sid, 499, 0.0),
    flexGrow:
        math.max(0.0, _fltOrig(orig, sid, RivePropKey.layoutFlexGrow, 0.0)),
    flexShrink:
        math.max(0.0, _fltOrig(orig, sid, RivePropKey.layoutFlexShrink, 0.0)),
  );
}

({int units, double left, double right, double top, double bottom})
    _readLiveFlexPosInsets(
  Map<int, Map<int, Object>> orig,
  int? sid, {
  required bool emitPosInsets,
}) {
  if (!emitPosInsets || sid == null) {
    return (units: 0, left: 0.0, right: 0.0, top: 0.0, bottom: 0.0);
  }
  return (
    units: _packPosEdgeUnits(orig, sid),
    left: _fltOrig(orig, sid, RivePropKey.layoutPosLeft, 0.0),
    right: _fltOrig(orig, sid, RivePropKey.layoutPosRight, 0.0),
    top: _fltOrig(orig, sid, RivePropKey.layoutPosTop, 0.0),
    bottom: _fltOrig(orig, sid, RivePropKey.layoutPosBottom, 0.0),
  );
}

({int wScale, int hScale, double baseW, double baseH}) _resolveLiveFlexSizing(
  _LiveFlexEnv env, {
  required int objIdx,
  required int? sid,
  required bool isRoot,
  required bool isContainer,
  required bool isDynamicTextTree,
  required int textNodeIdx,
}) {
  final Map<int, Map<int, Object>> orig = env.origLayoutProps;
  final int origWScale = sid != null
      ? _u32Orig(orig, sid, RivePropKey.layoutWidthScaleType, 0)
      : 0;
  final int origHScale = sid != null
      ? _u32Orig(orig, sid, RivePropKey.layoutHeightScaleType, 0)
      : 0;
  final double origW = _fltOrig(orig, objIdx, RivePropKey.width, 0.0);
  final double origH = _fltOrig(orig, objIdx, RivePropKey.height, 0.0);
  if (isRoot) {
    final bool keepHug = isDynamicTextTree &&
        (origWScale == 2 || origHScale == 2 || textNodeIdx >= 0);
    return (
      wScale: keepHug ? origWScale : 0,
      hScale: keepHug ? origHScale : 0,
      baseW: env.restFlexLayout[objIdx]?.w ?? origW,
      baseH: env.restFlexLayout[objIdx]?.h ?? origH,
    );
  }
  return _resolveNonRootFlexSizing(
    env,
    objIdx: objIdx,
    origWScale: origWScale,
    origHScale: origHScale,
    origW: origW,
    origH: origH,
    liveItem: isContainer || textNodeIdx >= 0,
  );
}

({int wScale, int hScale, double baseW, double baseH})
    _resolveNonRootFlexSizing(
  _LiveFlexEnv env, {
  required int objIdx,
  required int origWScale,
  required int origHScale,
  required double origW,
  required double origH,
  required bool liveItem,
}) {
  final visBox = env.allVisFlex[objIdx] ?? env.restFlexLayout[objIdx];
  final double baseW = (visBox?.w ?? 0.0) > 0.0 ? visBox!.w : origW;
  final double baseH = (visBox?.h ?? 0.0) > 0.0 ? visBox!.h : origH;
  return (
    wScale: liveItem ? origWScale : (origWScale == 1 ? 1 : 0),
    hScale: liveItem ? origHScale : (origHScale == 1 ? 1 : 0),
    baseW: baseW,
    baseH: baseH,
  );
}
