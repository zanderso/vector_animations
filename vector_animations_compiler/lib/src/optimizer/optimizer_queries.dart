// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'optimizer.dart';

Map<int, List<IrNode>> _buildChildMap(IrComposition comp) {
  final Map<int, List<IrNode>> map = <int, List<IrNode>>{};
  for (final IrNode n in comp.nodes) {
    if (n.parentId >= 0) {
      map.putIfAbsent(n.parentId, () => <IrNode>[]).add(n);
    }
  }
  return map;
}

Set<(int, int)> _findAnimatedNodes(
  IrDocument doc, {
  Set<AnimatedProperty>? propertyFilter,
}) {
  final Set<(int, int)> result = <(int, int)>{};
  for (final IrAnimation anim in doc.animations) {
    for (final IrTrack t in anim.tracks) {
      if (t.targetKind == TrackTargetKind.node &&
          (propertyFilter == null || propertyFilter.contains(t.property))) {
        result.add((t.compositionIndex, t.targetId));
      }
    }
  }
  return result;
}

Set<int> _findAnimatedTargetIds(IrDocument doc, TrackTargetKind kind) {
  final Set<int> ids = <int>{};
  for (final IrAnimation anim in doc.animations) {
    for (final IrTrack t in anim.tracks) {
      if (t.targetKind == kind) ids.add(t.targetId);
    }
  }
  return ids;
}

bool _isNodeDataBindTarget(DataBindTargetKind kind) => switch (kind) {
      DataBindTargetKind.nodeScaleX ||
      DataBindTargetKind.nodeScaleY ||
      DataBindTargetKind.nodePosX ||
      DataBindTargetKind.nodePosY ||
      DataBindTargetKind.nodeOpacity ||
      DataBindTargetKind.nodeRotation =>
        true,
      _ => false,
    };

Set<int> _collectAnimatedPaints(IrDocument doc) => <int>{
      ..._findAnimatedTargetIds(doc, TrackTargetKind.paint),
      for (final IrDataBind db in doc.dataBindings)
        if (db.targetKind == DataBindTargetKind.paintColor) db.targetId,
    };

Set<int> _collectProtectedGeometries(
  IrDocument doc, {
  bool includeLayoutWidth = false,
}) =>
    <int>{
      ..._findAnimatedTargetIds(doc, TrackTargetKind.geometry),
      ..._collectSkinnedGeometries(doc),
      if (includeLayoutWidth)
        for (final IrDataBind db in doc.dataBindings)
          if (db.targetKind == DataBindTargetKind.layoutWidth) db.targetId,
    };

Set<int> _collectSkinnedGeometries(IrDocument doc) => <int>{
      for (final IrGeometrySkin s in doc.skins) s.geometryId,
      for (final IrFollowPath fp in doc.followPaths) fp.pathGeometryId,
      for (final IrLiveFlexNode lf in doc.liveFlexNodes)
        if (lf.rectGeometryId != kNoResourceId) lf.rectGeometryId,
      for (final IrDataBind db in doc.dataBindings)
        if (db.targetKind == DataBindTargetKind.vmPathLength &&
            db.targetSubId != kNoResourceId)
          db.targetSubId,
    };

Set<(int, int)> _collectSkinnedNodes(
  IrDocument doc, {
  bool includeTendons = false,
  bool includeFollowAndFlex = true,
}) =>
    <(int, int)>{
      ..._collectSkinShapeNodes(doc, includeTendons: includeTendons),
      if (includeFollowAndFlex) ..._collectFollowAndFlexNodes(doc),
    };

Set<(int, int)> _collectSkinShapeNodes(
  IrDocument doc, {
  required bool includeTendons,
}) =>
    <(int, int)>{
      for (final IrGeometrySkin s in doc.skins) ...<(int, int)>[
        (s.compositionIndex, s.shapeNodeIndex),
        if (includeTendons)
          for (final int bId in s.tendonBoneNodeIndices)
            if (bId != kNoResourceId) (s.compositionIndex, bId),
      ],
    };

Set<(int, int)> _collectFollowAndFlexNodes(IrDocument doc) => <(int, int)>{
      for (final IrFollowPath fp in doc.followPaths) ...<(int, int)>[
        (fp.compositionIndex, fp.ownerNodeId),
        (fp.compositionIndex, fp.pathShapeNodeId),
      ],
      for (final IrLiveFlexNode lf in doc.liveFlexNodes) ...<(int, int)>[
        (lf.compositionIndex, lf.nodeId),
        if (lf.textNodeIndex >= 0) (lf.compositionIndex, lf.textNodeIndex),
      ],
    };

Set<(int, int)> _findListenerNodes(IrDocument doc) {
  final Set<(int, int)> ids = <(int, int)>{};
  _addStateMachineListenerNodes(doc, ids);
  _addRuntimeHostAndFollowNodes(doc, ids);
  _addConstraintAndBindListenerNodes(doc, ids);
  return ids;
}

void _addStateMachineListenerNodes(IrDocument doc, Set<(int, int)> ids) {
  for (final IrStateMachine sm in doc.stateMachines) {
    for (final IrStateMachineListener l in sm.listeners) {
      ids.add((sm.compositionIndex, l.targetNodeId));
      if (l.nestedPrecompNodeId != null) {
        ids.add((sm.compositionIndex, l.nestedPrecompNodeId!));
      }
      if (l.alignTargetNodeId != null) {
        ids.add((sm.compositionIndex, l.alignTargetNodeId!));
      }
    }
  }
  for (final IrVmListenerAction va in doc.vmListenerActions) {
    if (va.triggerKind == VmActionTriggerKind.pointer &&
        va.stateMachineIndex < doc.stateMachines.length &&
        va.targetNodeId != kNoResourceId) {
      ids.add((
        doc.stateMachines[va.stateMachineIndex].compositionIndex,
        va.targetNodeId,
      ));
    }
  }
}

void _addRuntimeHostAndFollowNodes(IrDocument doc, Set<(int, int)> ids) {
  for (final IrArtboardList al in doc.artboardLists) {
    ids.add((al.compositionIndex, al.hostNodeId));
  }
  for (final IrNestedStateMachine nsm in doc.nestedStateMachines) {
    ids.add((nsm.compositionIndex, nsm.precompNodeId));
  }
  for (final IrFollowPath fp in doc.followPaths) {
    ids.add((fp.compositionIndex, fp.ownerNodeId));
    ids.add((fp.compositionIndex, fp.pathShapeNodeId));
  }
  for (final IrLiveFlexNode lf in doc.liveFlexNodes) {
    ids.add((lf.compositionIndex, lf.nodeId));
    if (lf.textNodeIndex >= 0) {
      ids.add((lf.compositionIndex, lf.textNodeIndex));
    }
  }
}

void _addConstraintAndBindListenerNodes(IrDocument doc, Set<(int, int)> ids) {
  for (final IrLiveConstraint lc in doc.liveConstraints) {
    ids.add((lc.compositionIndex, lc.ownerNodeId));
    if (lc.kind != LiveConstraintKind.joystickHandle) {
      ids.add((lc.compositionIndex, lc.targetNodeId));
      if (lc.secondaryNodeId != kNoResourceId) {
        ids.add((lc.compositionIndex, lc.secondaryNodeId));
      }
    }
  }
  for (final IrDataBind db in doc.dataBindings) {
    if (_isNodeDataBindTarget(db.targetKind)) {
      ids.add((db.compositionIndex, db.targetId));
    } else if ((db.targetKind == DataBindTargetKind.vmNodePosX ||
            db.targetKind == DataBindTargetKind.vmNodePosY) &&
        db.targetSubId != kNoResourceId &&
        db.targetSubId >= 0) {
      ids.add((db.compositionIndex, db.targetSubId));
    }
  }
}

void _forEachTextConfigPaintId(
  IrTextConfig tc,
  void Function(int paintId) visit,
) {
  if (tc.fillPaintId != null) visit(tc.fillPaintId!);
  if (tc.strokePaintId != null) visit(tc.strokePaintId!);
  for (final IrTextRun r in tc.runs) {
    if (r.fillPaintId != null) visit(r.fillPaintId!);
    if (r.strokePaintId != null) visit(r.strokePaintId!);
    for (final int epid in r.extraFillPaintIds) {
      visit(epid);
    }
  }
}

Map<int, int>? _compactResourceList<T>(List<T> items, Set<int> used) {
  if (used.length >= items.length) return null;
  final Map<int, int> map = <int, int>{};
  final List<T> kept = <T>[];
  for (int i = 0; i < items.length; i++) {
    if (used.contains(i)) {
      map[i] = kept.length;
      kept.add(items[i]);
    }
  }
  items
    ..clear()
    ..addAll(kept);
  return map;
}

void _remapTracksByKind(
  IrDocument doc,
  TrackTargetKind kind,
  Map<int, int> map,
) {
  for (final IrAnimation a in doc.animations) {
    a.tracks.removeWhere((IrTrack t) {
      if (t.targetKind != kind) return false;
      final int? mapped = map[t.targetId];
      if (mapped == null) return true;
      t.targetId = mapped;
      return false;
    });
  }
}

({double minIn, double maxOut}) _docFrameSpan(IrDocument doc) {
  double minIn = doc.inPoint;
  double maxOut = doc.outPoint;
  for (final IrAnimation anim in doc.animations) {
    if (anim.inPoint < minIn) minIn = anim.inPoint;
    if (anim.outPoint > maxOut) maxOut = anim.outPoint;
  }
  return (minIn: minIn, maxOut: maxOut);
}
