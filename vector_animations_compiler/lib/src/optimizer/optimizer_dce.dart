// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'optimizer.dart';

typedef _UsedResources = ({
  Set<int> geoms,
  Set<int> paints,
  Set<int> shaders,
  Set<int> effects,
  Set<int> images,
  Set<int> textConfigs,
});

// ---------------------------------------------------------------------------
// Pass 8: Dead Code & Unused Resource Elimination
// ---------------------------------------------------------------------------
void _runDeadCodeElimination(IrDocument doc) {
  final Set<(int, int)> keepNodes = <(int, int)>{
    ..._findAnimatedNodes(doc),
    ..._findListenerNodes(doc),
  };

  for (int ci = 0; ci < doc.compositions.length; ci++) {
    final IrComposition comp = doc.compositions[ci];
    final Set<int> protected = _collectProtectedCompositionNodes(doc, ci);
    final Set<int> dead =
        _collectDeadCompositionNodes(comp, ci, protected, keepNodes);
    if (dead.isNotEmpty) {
      _compactCompositionNodes(doc, ci, dead);
    }
  }

  _pruneUnusedResources(doc);
}

Set<int> _collectProtectedCompositionNodes(IrDocument doc, int compIdx) {
  final IrComposition comp = doc.compositions[compIdx];
  final Set<int> protected = <int>{};
  _addNodeIntrinsicProtections(comp, protected);
  _addSkinProtections(doc, compIdx, protected);
  _addStateMachineListenerProtections(doc, compIdx, protected);
  _addLiveConstraintProtections(doc, compIdx, protected);
  _addHostAndFollowProtections(doc, compIdx, protected);
  _addDataBindAndActionProtections(doc, compIdx, protected);
  _propagateProtectedAncestors(comp, protected);
  return protected;
}

void _addValidNodeId(Set<int> target, int? id) {
  if (id != null && id != kNoResourceId && id >= 0) target.add(id);
}

void _addNodeIntrinsicProtections(IrComposition comp, Set<int> protected) {
  for (final IrNode n in comp.nodes) {
    if (n.matteSourceNodeId >= 0) protected.add(n.matteSourceNodeId);
    if (n.kind == NodeKind.bone) protected.add(n.id);
    final SkinBindingData? skin = n.skinBinding;
    if (skin == null) continue;
    for (final int bId in skin.boneNodeIndices) {
      _addValidNodeId(protected, bId);
    }
  }
}

void _addSkinProtections(IrDocument doc, int compIdx, Set<int> protected) {
  for (final IrGeometrySkin s in doc.skins) {
    if (s.compositionIndex != compIdx) continue;
    if (s.shapeNodeIndex >= 0) protected.add(s.shapeNodeIndex);
    for (final int bId in s.tendonBoneNodeIndices) {
      _addValidNodeId(protected, bId);
    }
  }
}

void _addStateMachineListenerProtections(
  IrDocument doc,
  int compIdx,
  Set<int> protected,
) {
  for (final IrStateMachine sm in doc.stateMachines) {
    if (sm.compositionIndex != compIdx) continue;
    for (final IrStateMachineListener l in sm.listeners) {
      _addValidNodeId(protected, l.targetNodeId);
      _addValidNodeId(protected, l.nestedPrecompNodeId);
      _addValidNodeId(protected, l.alignTargetNodeId);
    }
  }
}

void _addLiveConstraintProtections(
  IrDocument doc,
  int compIdx,
  Set<int> protected,
) {
  for (final IrLiveConstraint lc in doc.liveConstraints) {
    if (lc.compositionIndex != compIdx) continue;
    if (lc.ownerNodeId >= 0) protected.add(lc.ownerNodeId);
    if (lc.kind == LiveConstraintKind.joystickHandle) continue;
    if (lc.targetNodeId >= 0) protected.add(lc.targetNodeId);
    _addValidNodeId(protected, lc.secondaryNodeId);
  }
}

void _addHostAndFollowProtections(
  IrDocument doc,
  int compIdx,
  Set<int> protected,
) {
  for (final IrArtboardList al in doc.artboardLists) {
    if (al.compositionIndex == compIdx) {
      _addValidNodeId(protected, al.hostNodeId);
    }
  }
  for (final IrNestedStateMachine nsm in doc.nestedStateMachines) {
    if (nsm.compositionIndex == compIdx) {
      _addValidNodeId(protected, nsm.precompNodeId);
    }
  }
  for (final IrFollowPath fp in doc.followPaths) {
    if (fp.compositionIndex != compIdx) continue;
    _addValidNodeId(protected, fp.ownerNodeId);
    _addValidNodeId(protected, fp.pathShapeNodeId);
  }
  for (final IrLiveFlexNode lf in doc.liveFlexNodes) {
    if (lf.compositionIndex != compIdx) continue;
    _addValidNodeId(protected, lf.nodeId);
    _addValidNodeId(protected, lf.textNodeIndex);
  }
}

void _addDataBindAndActionProtections(
  IrDocument doc,
  int compIdx,
  Set<int> protected,
) {
  for (final IrDataBind db in doc.dataBindings) {
    if (db.compositionIndex != compIdx) continue;
    if (_isNodeDataBindTarget(db.targetKind)) {
      protected.add(db.targetId);
    } else if (db.targetKind == DataBindTargetKind.vmNodePosX ||
        db.targetKind == DataBindTargetKind.vmNodePosY) {
      _addValidNodeId(protected, db.targetSubId);
    }
  }
  for (final IrVmListenerAction va in doc.vmListenerActions) {
    if (va.triggerKind == VmActionTriggerKind.pointer &&
        va.stateMachineIndex < doc.stateMachines.length &&
        doc.stateMachines[va.stateMachineIndex].compositionIndex == compIdx &&
        va.targetNodeId != kNoResourceId) {
      protected.add(va.targetNodeId);
    }
  }
}

void _propagateProtectedAncestors(IrComposition comp, Set<int> protected) {
  bool added = true;
  while (added) {
    added = false;
    for (final IrNode node in comp.nodes) {
      if (node.kind == NodeKind.solo && protected.add(node.id)) {
        added = true;
      }
      if (protected.contains(node.id) &&
          node.parentId >= 0 &&
          protected.add(node.parentId)) {
        added = true;
      }
    }
  }
}

Set<int> _collectDeadCompositionNodes(
  IrComposition comp,
  int compIdx,
  Set<int> protected,
  Set<(int, int)> keepNodes,
) {
  final Set<int> dead = <int>{};
  for (final IrNode node in comp.nodes) {
    final bool hasSoloParent = node.parentId >= 0 &&
        node.parentId < comp.nodes.length &&
        comp.nodes[node.parentId].kind == NodeKind.solo;
    if (keepNodes.contains((compIdx, node.id)) ||
        protected.contains(node.id) ||
        hasSoloParent) {
      continue;
    }
    if ((!node.visible || node.opacity <= 1e-4) && node.kind != NodeKind.bone) {
      dead.add(node.id);
    }
  }
  _propagateDeadDescendants(comp, dead, protected);
  return dead;
}

void _propagateDeadDescendants(
  IrComposition comp,
  Set<int> dead,
  Set<int> protected,
) {
  bool changed = true;
  while (changed) {
    changed = false;
    for (final IrNode node in comp.nodes) {
      if (!dead.contains(node.id) &&
          node.parentId >= 0 &&
          dead.contains(node.parentId) &&
          !protected.contains(node.id)) {
        dead.add(node.id);
        changed = true;
      }
    }
  }
}

// ---------------------------------------------------------------------------
// Unused Resource Tree-Shaking
// ---------------------------------------------------------------------------
void _pruneUnusedResources(IrDocument doc) {
  final _UsedResources used = _collectUsedResources(doc);

  final Map<int, int>? geomMap =
      _compactResourceList(doc.geometries, used.geoms);
  if (geomMap != null) _remapGeometryIds(doc, geomMap);

  final Map<int, int>? paintMap = _compactResourceList(doc.paints, used.paints);
  if (paintMap != null) _remapPaintIds(doc, paintMap);

  final Map<int, int>? shaderMap =
      _compactResourceList(doc.shaders, used.shaders);
  if (shaderMap != null) _remapShaderIds(doc, shaderMap);

  final Map<int, int>? effectMap =
      _compactResourceList(doc.effects, used.effects);
  if (effectMap != null) _remapEffectIds(doc, effectMap);

  final Map<int, int>? imageMap = _compactResourceList(doc.images, used.images);
  if (imageMap != null) _remapImageIds(doc, imageMap);

  final Map<int, int>? tcMap =
      _compactResourceList(doc.textConfigs, used.textConfigs);
  if (tcMap != null) _remapTextConfigIds(doc, tcMap);

  _pruneUnusedFonts(doc);
  _pruneUnusedAudioAssets(doc);
}

void _addFontFamily(Set<String> target, String? family) {
  if (family != null && family.isNotEmpty) target.add(family);
}

void _pruneUnusedFonts(IrDocument doc) {
  if (doc.fonts.isEmpty) return;
  final Set<String> usedFamilies = <String>{};
  for (final IrTextConfig tc in doc.textConfigs) {
    _addFontFamily(usedFamilies, tc.fontFamily);
    for (final IrTextRun run in tc.runs) {
      _addFontFamily(usedFamilies, run.fontFamily);
    }
  }
  doc.fonts.removeWhere((IrFontAsset f) => !usedFamilies.contains(f.name));
}

void _pruneUnusedAudioAssets(IrDocument doc) {
  doc.audioCues.removeWhere(
    (IrAudioCue cue) =>
        cue.assetId < 0 || cue.assetId >= doc.audioAssets.length,
  );
  if (doc.audioAssets.isEmpty) return;
  final Set<int> usedAudio = <int>{
    for (final IrAudioCue cue in doc.audioCues) cue.assetId,
  };
  final Map<int, int>? audioMap =
      _compactResourceList(doc.audioAssets, usedAudio);
  if (audioMap == null) return;
  for (final IrAudioCue cue in doc.audioCues) {
    cue.assetId = audioMap[cue.assetId]!;
  }
}

_UsedResources _collectUsedResources(IrDocument doc) {
  final _UsedResources used = (
    geoms: _collectSkinnedGeometries(doc),
    paints: <int>{},
    shaders: <int>{},
    effects: <int>{},
    images: <int>{},
    textConfigs: <int>{},
  );
  for (final IrComposition comp in doc.compositions) {
    for (final IrNode n in comp.nodes) {
      _collectNodeUsedResources(doc, n, used);
    }
  }
  for (final int pid in used.paints) {
    if (pid < doc.paints.length && doc.paints[pid].shaderId != null) {
      used.shaders.add(doc.paints[pid].shaderId!);
    }
  }
  return used;
}

void _collectNodeUsedResources(
  IrDocument doc,
  IrNode n,
  _UsedResources used,
) {
  used.geoms.addAll(n.geometryIds);
  used.paints.addAll(n.paintIds);
  used.effects.addAll(n.effectIds);
  if (n.imageId != null) used.images.add(n.imageId!);
  if (n.motionPathGeometryId != null) {
    used.geoms.add(n.motionPathGeometryId!);
  }
  for (final IrMask m in n.masks) {
    used.geoms.add(m.geometryId);
  }
  if (n.textConfigId != null && n.textConfigId! < doc.textConfigs.length) {
    used.textConfigs.add(n.textConfigId!);
    _forEachTextConfigPaintId(
      doc.textConfigs[n.textConfigId!],
      used.paints.add,
    );
  }
}

// ---------------------------------------------------------------------------
// Node Compaction & Resource ID Remapping
// ---------------------------------------------------------------------------
void _compactCompositionNodes(
  IrDocument doc,
  int compIdx,
  Set<int> removedIds,
) {
  final Map<int, int> idMap =
      _rebuildCompactedNodes(doc.compositions[compIdx], removedIds);
  _remapCompTracksAndListeners(doc, compIdx, idMap);
  _remapCompSkinsAndHosts(doc, compIdx, idMap);
  _remapCompLiveConstraints(doc, compIdx, idMap);
  _remapCompBindingsAndActions(doc, compIdx, idMap);
}

Map<int, int> _rebuildCompactedNodes(
  IrComposition comp,
  Set<int> removedIds,
) {
  final Map<int, int> idMap = <int, int>{};
  final List<IrNode> kept = <IrNode>[];
  for (final IrNode n in comp.nodes) {
    if (!removedIds.contains(n.id)) {
      idMap[n.id] = kept.length;
      kept.add(n);
    }
  }
  for (int i = 0; i < kept.length; i++) {
    final IrNode n = kept[i];
    n.id = i;
    n.parentId = n.parentId >= 0 ? (idMap[n.parentId] ?? -1) : -1;
    n.matteSourceNodeId =
        n.matteSourceNodeId >= 0 ? (idMap[n.matteSourceNodeId] ?? -1) : -1;
    _remapBoneIndexList(n.skinBinding?.boneNodeIndices, idMap);
  }
  comp.nodes
    ..clear()
    ..addAll(kept);
  return idMap;
}

void _remapBoneIndexList(List<int>? indices, Map<int, int> idMap) {
  if (indices == null) return;
  for (int b = 0; b < indices.length; b++) {
    final int orig = indices[b];
    if (orig != kNoResourceId) {
      indices[b] = idMap[orig] ?? kNoResourceId;
    }
  }
}

void _remapCompTracksAndListeners(
  IrDocument doc,
  int compIdx,
  Map<int, int> idMap,
) {
  for (final IrAnimation anim in doc.animations) {
    anim.tracks.removeWhere(
      (IrTrack t) => _remapCompTrack(t, compIdx, idMap),
    );
  }
  for (final IrStateMachine sm in doc.stateMachines) {
    if (sm.compositionIndex != compIdx) continue;
    sm.listeners.removeWhere(
      (IrStateMachineListener l) => _remapSmListener(l, idMap),
    );
  }
}

bool _remapCompTrack(IrTrack t, int compIdx, Map<int, int> idMap) {
  if (t.compositionIndex != compIdx) return false;
  if (t.targetKind == TrackTargetKind.node) {
    final int? newId = idMap[t.targetId];
    if (newId == null) return true;
    t.targetId = newId;
    return false;
  }
  if (t.targetKind == TrackTargetKind.nestedInput) {
    final int? newPrecomp = idMap[t.targetId >> 6];
    if (newPrecomp == null) return true;
    t.targetId = (newPrecomp << 6) | (t.targetId & 0x3F);
    return false;
  }
  return false;
}

bool _remapSmListener(IrStateMachineListener l, Map<int, int> idMap) {
  if (l.targetNodeId != kNoResourceId) {
    final int? newId = idMap[l.targetNodeId];
    if (newId == null) return true;
    l.targetNodeId = newId;
  }
  if (l.nestedPrecompNodeId != null) {
    final int? newNested = idMap[l.nestedPrecompNodeId!];
    if (newNested == null) return true;
    l.nestedPrecompNodeId = newNested;
  }
  if (l.alignTargetNodeId != null) {
    final int? newAlign = idMap[l.alignTargetNodeId!];
    if (newAlign == null) return true;
    l.alignTargetNodeId = newAlign;
  }
  return false;
}

void _remapCompSkinsAndHosts(
  IrDocument doc,
  int compIdx,
  Map<int, int> idMap,
) {
  doc.skins.removeWhere((IrGeometrySkin s) {
    if (s.compositionIndex != compIdx) return false;
    final int? newShape = idMap[s.shapeNodeIndex];
    if (newShape == null) return true;
    s.shapeNodeIndex = newShape;
    _remapBoneIndexList(s.tendonBoneNodeIndices, idMap);
    return false;
  });
  doc.artboardLists.removeWhere((IrArtboardList al) {
    if (al.compositionIndex != compIdx) return false;
    final int? newHost = idMap[al.hostNodeId];
    if (newHost == null) return true;
    al.hostNodeId = newHost;
    return false;
  });
  doc.nestedStateMachines.removeWhere((IrNestedStateMachine nsm) {
    if (nsm.compositionIndex != compIdx) return false;
    final int? newNid = idMap[nsm.precompNodeId];
    if (newNid == null) return true;
    nsm.precompNodeId = newNid;
    return false;
  });
}

void _remapCompLiveConstraints(
  IrDocument doc,
  int compIdx,
  Map<int, int> idMap,
) {
  final Map<int, int> lcMap = <int, int>{};
  final List<IrLiveConstraint> kept = <IrLiveConstraint>[];
  for (int i = 0; i < doc.liveConstraints.length; i++) {
    final IrLiveConstraint lc = doc.liveConstraints[i];
    if (lc.compositionIndex != compIdx || _remapLiveConstraint(lc, idMap)) {
      lcMap[i] = kept.length;
      kept.add(lc);
    }
  }
  if (kept.length < doc.liveConstraints.length) {
    doc.liveConstraints
      ..clear()
      ..addAll(kept);
    _remapTracksByKind(doc, TrackTargetKind.liveConstraint, lcMap);
  }
}

bool _remapLiveConstraint(IrLiveConstraint lc, Map<int, int> idMap) {
  final int? newOwner = idMap[lc.ownerNodeId];
  if (newOwner == null) return false;
  int newTarget = lc.targetNodeId;
  int newSec = lc.secondaryNodeId;
  if (lc.kind != LiveConstraintKind.joystickHandle) {
    final int? mappedTarget = idMap[lc.targetNodeId];
    if (mappedTarget == null) return false;
    newTarget = mappedTarget;
    if (lc.secondaryNodeId != kNoResourceId) {
      final int? mappedSec = idMap[lc.secondaryNodeId];
      if (mappedSec == null) return false;
      newSec = mappedSec;
    }
  }
  lc.ownerNodeId = newOwner;
  lc.targetNodeId = newTarget;
  lc.secondaryNodeId = newSec;
  return true;
}

void _remapCompBindingsAndActions(
  IrDocument doc,
  int compIdx,
  Map<int, int> idMap,
) {
  doc.followPaths.removeWhere((IrFollowPath fp) {
    if (fp.compositionIndex != compIdx) return false;
    final int? newOwner = idMap[fp.ownerNodeId];
    final int? newShape = idMap[fp.pathShapeNodeId];
    if (newOwner == null || newShape == null) return true;
    fp.ownerNodeId = newOwner;
    fp.pathShapeNodeId = newShape;
    return false;
  });
  for (final IrLiveFlexNode lf in doc.liveFlexNodes) {
    if (lf.compositionIndex != compIdx) continue;
    lf.nodeId = idMap[lf.nodeId] ?? lf.nodeId;
    if (lf.textNodeIndex >= 0) {
      lf.textNodeIndex = idMap[lf.textNodeIndex] ?? lf.textNodeIndex;
    }
  }
  doc.dataBindings.removeWhere(
    (IrDataBind db) => _remapCompNodeDataBind(db, compIdx, idMap),
  );
  doc.vmListenerActions.removeWhere(
    (IrVmListenerAction va) => _remapCompVmAction(doc, va, compIdx, idMap),
  );
}

bool _remapCompNodeDataBind(IrDataBind db, int compIdx, Map<int, int> idMap) {
  if (db.compositionIndex != compIdx) return false;
  if (db.targetKind == DataBindTargetKind.vmNodePosX ||
      db.targetKind == DataBindTargetKind.vmNodePosY) {
    if (db.targetSubId == kNoResourceId) return false;
    final int? newSub = idMap[db.targetSubId];
    if (newSub == null) return true;
    db.targetSubId = newSub;
    return false;
  }
  if (!_isNodeDataBindTarget(db.targetKind)) return false;
  final int? newNid = idMap[db.targetId];
  if (newNid == null) return true;
  db.targetId = newNid;
  return false;
}

bool _remapCompVmAction(
  IrDocument doc,
  IrVmListenerAction va,
  int compIdx,
  Map<int, int> idMap,
) {
  if (va.triggerKind != VmActionTriggerKind.pointer ||
      va.stateMachineIndex >= doc.stateMachines.length ||
      doc.stateMachines[va.stateMachineIndex].compositionIndex != compIdx ||
      va.targetNodeId == kNoResourceId) {
    return false;
  }
  final int? newNid = idMap[va.targetNodeId];
  if (newNid == null) return true;
  va.targetNodeId = newNid;
  return false;
}

void _remapDataBindingsByKind(
  IrDocument doc,
  Set<DataBindTargetKind> kinds,
  Map<int, int> map,
) {
  doc.dataBindings.removeWhere((IrDataBind db) {
    if (!kinds.contains(db.targetKind)) return false;
    final int? mapped = map[db.targetId];
    if (mapped == null) return true;
    db.targetId = mapped;
    return false;
  });
}

void _remapGeometryIds(IrDocument doc, Map<int, int> map) {
  _remapGeometryMetadataRefs(doc, map);
  _remapGeometryDataBindings(doc, map);
  for (final IrComposition c in doc.compositions) {
    for (final IrNode n in c.nodes) {
      for (int i = 0; i < n.geometryIds.length; i++) {
        n.geometryIds[i] = map[n.geometryIds[i]]!;
      }
      for (final IrMask m in n.masks) {
        m.geometryId = map[m.geometryId]!;
      }
      if (n.motionPathGeometryId != null) {
        n.motionPathGeometryId = map[n.motionPathGeometryId!];
      }
    }
  }
  _remapTracksByKind(doc, TrackTargetKind.geometry, map);
}

void _remapGeometryMetadataRefs(IrDocument doc, Map<int, int> map) {
  doc.skins.removeWhere((IrGeometrySkin s) {
    final int? mapped = map[s.geometryId];
    if (mapped == null) return true;
    s.geometryId = mapped;
    return false;
  });
  doc.followPaths.removeWhere((IrFollowPath fp) {
    final int? mapped = map[fp.pathGeometryId];
    if (mapped == null) return true;
    fp.pathGeometryId = mapped;
    return false;
  });
  for (final IrLiveFlexNode lf in doc.liveFlexNodes) {
    if (lf.rectGeometryId != kNoResourceId) {
      lf.rectGeometryId = map[lf.rectGeometryId] ?? kNoResourceId;
    }
  }
}

void _remapGeometryDataBindings(IrDocument doc, Map<int, int> map) {
  doc.dataBindings.removeWhere((IrDataBind db) {
    if (db.targetKind == DataBindTargetKind.layoutWidth) {
      final int? mapped = map[db.targetId];
      if (mapped == null) return true;
      db.targetId = mapped;
      return false;
    }
    if (db.targetKind == DataBindTargetKind.vmPathLength &&
        db.targetSubId != kNoResourceId) {
      final int? mapped = map[db.targetSubId];
      if (mapped == null) return true;
      db.targetSubId = mapped;
      return false;
    }
    return false;
  });
}

void _remapPaintIds(IrDocument doc, Map<int, int> map) {
  for (final IrComposition c in doc.compositions) {
    for (final IrNode n in c.nodes) {
      for (int i = 0; i < n.paintIds.length; i++) {
        n.paintIds[i] = map[n.paintIds[i]]!;
      }
    }
  }
  _remapTextConfigPaintIds(doc.textConfigs, map);
  _remapTracksByKind(doc, TrackTargetKind.paint, map);
  _remapDataBindingsByKind(
    doc,
    const <DataBindTargetKind>{
      DataBindTargetKind.paintColor,
      DataBindTargetKind.paintOpacity,
      DataBindTargetKind.strokeThickness,
    },
    map,
  );
}

void _remapTextConfigPaintIds(List<IrTextConfig> configs, Map<int, int> map) {
  for (final IrTextConfig tc in configs) {
    if (tc.fillPaintId != null) tc.fillPaintId = map[tc.fillPaintId!];
    if (tc.strokePaintId != null) tc.strokePaintId = map[tc.strokePaintId!];
    for (final IrTextRun r in tc.runs) {
      _remapTextRunPaintIds(r, map);
    }
  }
}

void _remapTextRunPaintIds(IrTextRun r, Map<int, int> map) {
  if (r.fillPaintId != null) r.fillPaintId = map[r.fillPaintId!];
  if (r.strokePaintId != null) r.strokePaintId = map[r.strokePaintId!];
  for (int ei = 0; ei < r.extraFillPaintIds.length; ei++) {
    r.extraFillPaintIds[ei] =
        map[r.extraFillPaintIds[ei]] ?? r.extraFillPaintIds[ei];
  }
}

void _remapShaderIds(IrDocument doc, Map<int, int> map) {
  for (final IrPaint p in doc.paints) {
    if (p.shaderId != null) p.shaderId = map[p.shaderId!];
  }
  _remapTracksByKind(doc, TrackTargetKind.shader, map);
  _remapDataBindingsByKind(
    doc,
    const <DataBindTargetKind>{
      DataBindTargetKind.shaderGradStartX,
      DataBindTargetKind.shaderGradStartY,
      DataBindTargetKind.shaderGradEndX,
      DataBindTargetKind.shaderGradEndY,
      DataBindTargetKind.gradientStopColor,
      DataBindTargetKind.gradientStopPos,
    },
    map,
  );
}

void _remapEffectIds(IrDocument doc, Map<int, int> map) {
  for (final IrComposition c in doc.compositions) {
    for (final IrNode n in c.nodes) {
      n.effectIds.replaceRange(
        0,
        n.effectIds.length,
        n.effectIds.map((int id) => map[id]!).toList(),
      );
    }
  }
  _remapTracksByKind(doc, TrackTargetKind.effect, map);
}

void _remapImageIds(IrDocument doc, Map<int, int> map) {
  for (final IrComposition c in doc.compositions) {
    for (final IrNode n in c.nodes) {
      if (n.imageId != null) n.imageId = map[n.imageId!];
    }
  }
}

void _remapTextConfigIds(IrDocument doc, Map<int, int> map) {
  for (final IrComposition c in doc.compositions) {
    for (final IrNode n in c.nodes) {
      if (n.textConfigId != null) n.textConfigId = map[n.textConfigId!];
    }
  }
  for (final IrAnimation a in doc.animations) {
    a.tracks.removeWhere((IrTrack t) {
      if (t.targetKind != TrackTargetKind.textRun) return false;
      final int? newTcId = map[t.targetId >> 6];
      if (newTcId == null) return true;
      t.targetId = (newTcId << 6) | (t.targetId & 0x3F);
      return false;
    });
  }
  _remapDataBindingsByKind(
    doc,
    const <DataBindTargetKind>{DataBindTargetKind.textRun},
    map,
  );
}
