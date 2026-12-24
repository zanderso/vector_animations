// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'animation_renderer.dart';

typedef _RendererAnalysisBundle = ({
  List<List<bool>> canFoldOpacityByComp,
  List<List<bool>> canFoldBlendByComp,
  List<List<bool>> canCacheBlurredShapeByComp,
  List<List<bool>> staticSubtreeEligibleByComp,
});

_RendererAnalysisBundle _computeRendererAnalysisTables(
  CompiledAnimation anim,
) =>
    (
      canFoldOpacityByComp: _computeOpacityFoldability(anim),
      canFoldBlendByComp: _computeBlendFoldability(anim),
      canCacheBlurredShapeByComp: _computeBlurredShapeCacheability(anim),
      staticSubtreeEligibleByComp: _computeStaticSubtreeEligibility(anim),
    );

List<List<bool>> _computeStaticSubtreeEligibility(CompiledAnimation anim) {
  final VectorAnimationData data = anim.data;
  double minIn = data.inPoint;
  double maxOut = data.outPoint;
  for (final AnimationClipData clip in data.animations) {
    if (clip.inPoint < minIn) minIn = clip.inPoint;
    if (clip.outPoint > maxOut) maxOut = clip.outPoint;
  }
  return List<List<bool>>.generate(
    data.compositions.length,
    (int ci) => _computeCompStaticSubtreeEligibility(anim, ci, minIn, maxOut),
  );
}

List<bool> _computeCompStaticSubtreeEligibility(
  CompiledAnimation anim,
  int compIndex,
  double minIn,
  double maxOut,
) {
  final List<NodeData> nodes = anim.data.compositions[compIndex].nodes;
  final List<List<int>> kidsByNode = anim.childrenByComp[compIndex];
  final List<bool> fullSpan = List<bool>.filled(nodes.length, false);
  final List<bool> visited = List<bool>.filled(nodes.length, false);

  bool checkFullSpan(int idx) {
    if (visited[idx]) return fullSpan[idx];
    visited[idx] = true;
    final NodeData n = nodes[idx];
    if (n.inFrame > minIn + 1e-4 || n.outFrame < maxOut - 1e-4) {
      return fullSpan[idx] = false;
    }
    for (final int kid in kidsByNode[idx]) {
      if (!checkFullSpan(kid)) {
        return fullSpan[idx] = false;
      }
    }
    return fullSpan[idx] = true;
  }

  return List<bool>.generate(
    nodes.length,
    (int i) => nodes[i].isStaticSubtree && checkFullSpan(i),
  );
}

bool _nodeHasNonFoldableEffect(NodeData node, List<EffectData> effects) {
  for (final int fxId in node.effectIds) {
    if (fxId >= effects.length) continue;
    final bool nonFoldable = switch (effects[fxId].kind) {
      EffectKind.gaussianBlur ||
      EffectKind.dropShadow ||
      EffectKind.colorMatrix ||
      EffectKind.tint ||
      EffectKind.fillOverlay ||
      EffectKind.repeater =>
        true,
      _ => false,
    };
    if (nonFoldable) return true;
  }
  return false;
}

List<List<bool>> _computeOpacityFoldability(CompiledAnimation anim) {
  final int compCount = anim.data.compositions.length;
  return List<List<bool>>.generate(
    compCount,
    (int ci) => _computeCompOpacityFoldability(anim, ci),
  );
}

List<bool> _computeCompOpacityFoldability(
  CompiledAnimation anim,
  int compIndex,
) {
  final List<NodeData> nodes = anim.data.compositions[compIndex].nodes;
  final List<List<int>> kidsByNode = anim.childrenByComp[compIndex];
  final List<EffectData> effects = anim.data.effects;
  final List<bool> memo = List<bool>.filled(nodes.length, false);
  final List<bool> visited = List<bool>.filled(nodes.length, false);

  bool canFold(int idx) {
    if (visited[idx]) return memo[idx];
    visited[idx] = true;
    final NodeData n = nodes[idx];
    if (n.blendMode != CodecBlendMode.srcOver ||
        n.matteMode != MatteMode.none ||
        n.isMatteSource ||
        _nodeHasNonFoldableEffect(n, effects)) {
      return memo[idx] = false;
    }
    final List<int> kids = kidsByNode[idx];
    return memo[idx] = switch (n.kind) {
      NodeKind.shape => kids.isEmpty && n.paintIds.length == 1,
      NodeKind.image => kids.isEmpty && n.geometryIds.isEmpty,
      NodeKind.group => kids.length == 1 && canFold(kids.first),
      _ => false,
    };
  }

  for (int i = 0; i < nodes.length; i++) {
    canFold(i);
  }
  return memo;
}

List<List<bool>> _computeBlendFoldability(CompiledAnimation anim) {
  final int compCount = anim.data.compositions.length;
  return List<List<bool>>.generate(
    compCount,
    (int ci) => _computeCompBlendFoldability(anim, ci),
  );
}

List<bool> _computeCompBlendFoldability(
  CompiledAnimation anim,
  int compIndex,
) {
  final List<NodeData> nodes = anim.data.compositions[compIndex].nodes;
  final List<List<int>> kidsByNode = anim.childrenByComp[compIndex];
  final List<EffectData> effects = anim.data.effects;
  final List<PaintData> paints = anim.data.paints;

  bool canFoldLeaf(NodeData n, List<int> kids, bool isRoot) {
    // Do not fold non-srcOver blend modes directly onto a `MaskFilter.blur`
    // `drawPath`: Impeller silently drops small/medium arbitrary Bezier paths
    // when advanced BlendModes (e.g. `lighten`, `softLight`) are combined
    // with `MaskFilter.blur` without a `saveLayer`.
    if ((!isRoot && n.blendMode != CodecBlendMode.srcOver) ||
        n.matteMode != MatteMode.none ||
        n.isMatteSource ||
        n.masks.isNotEmpty ||
        _nodeHasNonFoldableEffect(n, effects)) {
      return false;
    }
    return switch (n.kind) {
      NodeKind.shape => kids.isEmpty &&
          n.paintIds.length == 1 &&
          n.paintIds.first < paints.length &&
          paints[n.paintIds.first].blendMode == CodecBlendMode.srcOver,
      NodeKind.image => kids.isEmpty && n.geometryIds.isEmpty,
      NodeKind.group => kids.length == 1 &&
          canFoldLeaf(nodes[kids.first], kidsByNode[kids.first], false),
      _ => false,
    };
  }

  return List<bool>.generate(
    nodes.length,
    (int i) => canFoldLeaf(nodes[i], kidsByNode[i], true),
  );
}

final class _AnimatedBlurBlockers {
  const _AnimatedBlurBlockers({
    required this.effects,
    required this.geoms,
    required this.paints,
    required this.shaders,
    required this.animTfNodesByComp,
  });

  final Set<int> effects;
  final Set<int> geoms;
  final Set<int> paints;
  final Set<int> shaders;
  final List<Set<int>> animTfNodesByComp;
}

bool _isAnimatedTransformProperty(AnimatedProperty prop) => switch (prop) {
      AnimatedProperty.positionX ||
      AnimatedProperty.positionY ||
      AnimatedProperty.position ||
      AnimatedProperty.anchor ||
      AnimatedProperty.scale ||
      AnimatedProperty.scaleX ||
      AnimatedProperty.scaleY ||
      AnimatedProperty.rotation ||
      AnimatedProperty.skew ||
      AnimatedProperty.skewAxis ||
      AnimatedProperty.affineMatrix ||
      AnimatedProperty.motionPathProgress ||
      AnimatedProperty.flexOffsetX ||
      AnimatedProperty.flexOffsetY =>
        true,
      _ => false,
    };

void _collectTrackAnimatedBlockers(
  VectorAnimationData data,
  _AnimatedBlurBlockers blockers,
) {
  final int compCount = data.compositions.length;
  for (final AnimationClipData clip in data.animations) {
    for (final TrackData tr in clip.tracks) {
      switch (tr.targetKind) {
        case TrackTargetKind.effect:
          blockers.effects.add(tr.targetId);
        case TrackTargetKind.geometry:
          blockers.geoms.add(tr.targetId);
        case TrackTargetKind.paint:
          blockers.paints.add(tr.targetId);
        case TrackTargetKind.shader:
          blockers.shaders.add(tr.targetId);
        case TrackTargetKind.node:
          if (tr.compositionIndex < compCount &&
              _isAnimatedTransformProperty(tr.property)) {
            blockers.animTfNodesByComp[tr.compositionIndex].add(tr.targetId);
          }
        default:
          break;
      }
    }
  }
}

void _addAnimTfBlocker(
  _AnimatedBlurBlockers blockers,
  int compIndex,
  int nodeIndex,
) {
  if (compIndex >= 0 && compIndex < blockers.animTfNodesByComp.length) {
    blockers.animTfNodesByComp[compIndex].add(nodeIndex);
  }
}

void _collectPathAndListenerBlockers(
  VectorAnimationData data,
  _AnimatedBlurBlockers blockers,
) {
  for (final FollowPathConstraintData fp in data.followPaths) {
    _addAnimTfBlocker(blockers, fp.compositionIndex, fp.ownerNodeIndex);
  }
  for (final StateMachineData sm in data.stateMachines) {
    for (final StateMachineListenerData l in sm.listeners) {
      if (l.alignTargetNodeIndex != kNoResourceId) {
        _addAnimTfBlocker(
            blockers, sm.compositionIndex, l.alignTargetNodeIndex);
      }
    }
  }
}

void _collectLiveConstraintAndFlexBlockers(
  VectorAnimationData data,
  _AnimatedBlurBlockers blockers,
) {
  for (final LiveConstraintData lc in data.liveConstraints) {
    _addAnimTfBlocker(blockers, lc.compositionIndex, lc.ownerNodeIndex);
    if (lc.kind != LiveConstraintKind.joystickHandle &&
        lc.secondaryNodeIndex != kNoResourceId) {
      _addAnimTfBlocker(blockers, lc.compositionIndex, lc.secondaryNodeIndex);
    }
  }
  for (final LiveFlexNodeData lf in data.liveFlexNodes) {
    _addAnimTfBlocker(blockers, lf.compositionIndex, lf.nodeIndex);
    if (lf.textNodeIndex >= 0) {
      _addAnimTfBlocker(blockers, lf.compositionIndex, lf.textNodeIndex);
    }
    if (lf.rectGeometryIndex != kNoResourceId) {
      blockers.geoms.add(lf.rectGeometryIndex);
    }
  }
}

void _collectDataBindAnimatedBlockers(
  VectorAnimationData data,
  _AnimatedBlurBlockers blockers,
) {
  for (final DataBindData db in data.dataBindings) {
    switch (db.targetKind) {
      case DataBindTargetKind.layoutWidth:
        blockers.geoms.add(db.targetId);
      case DataBindTargetKind.paintColor:
      case DataBindTargetKind.paintOpacity:
      case DataBindTargetKind.strokeThickness:
        blockers.paints.add(db.targetId);
      case DataBindTargetKind.shaderGradStartX:
      case DataBindTargetKind.shaderGradStartY:
      case DataBindTargetKind.shaderGradEndX:
      case DataBindTargetKind.shaderGradEndY:
      case DataBindTargetKind.gradientStopColor:
      case DataBindTargetKind.gradientStopPos:
        blockers.shaders.add(db.targetId);
      case DataBindTargetKind.nodeScaleX:
      case DataBindTargetKind.nodeScaleY:
      case DataBindTargetKind.nodePosX:
      case DataBindTargetKind.nodePosY:
      case DataBindTargetKind.nodeRotation:
      case DataBindTargetKind.nodeVisible:
      case DataBindTargetKind.soloActiveChild:
      case DataBindTargetKind.nestedInput:
        _addAnimTfBlocker(blockers, db.compositionIndex, db.targetId);
      case DataBindTargetKind.followPathDistance:
        if (db.targetId < data.followPaths.length) {
          final FollowPathConstraintData fp = data.followPaths[db.targetId];
          _addAnimTfBlocker(blockers, fp.compositionIndex, fp.ownerNodeIndex);
        }
      case DataBindTargetKind.constraintStrength:
        if (db.targetId < data.liveConstraints.length) {
          final LiveConstraintData lc = data.liveConstraints[db.targetId];
          _addAnimTfBlocker(blockers, lc.compositionIndex, lc.ownerNodeIndex);
        }
      default:
        break;
    }
  }
}

bool _isBlurCacheableShapeNode(
  VectorAnimationData data,
  NodeData node,
  List<int> kids,
  _AnimatedBlurBlockers blockers,
) {
  if (node.kind != NodeKind.shape ||
      kids.isNotEmpty ||
      node.masks.isNotEmpty ||
      node.matteMode != MatteMode.none ||
      node.isMatteSource ||
      node.blendMode != CodecBlendMode.srcOver ||
      node.geometryIds.isEmpty ||
      node.paintIds.length != 1 ||
      node.effectIds.length != 1) {
    return false;
  }
  final int fxId = node.effectIds.first;
  if (fxId >= data.effects.length || blockers.effects.contains(fxId)) {
    return false;
  }
  final EffectData fx = data.effects[fxId];
  if (fx.kind != EffectKind.gaussianBlur ||
      _isLiveInnerFeatherEffect(fx) ||
      fx.params.length < 2 ||
      fx.params[0] <= 0.05 ||
      (fx.params[0] - fx.params[1]).abs() >= 0.01) {
    return false;
  }
  final int pid = node.paintIds.first;
  if (pid >= data.paints.length || blockers.paints.contains(pid)) {
    return false;
  }
  final PaintData pd = data.paints[pid];
  if (pd.style != CodecPaintStyle.fill) return false;
  if (pd.shaderId != kNoResourceId && blockers.shaders.contains(pd.shaderId)) {
    return false;
  }
  for (final int gid in node.geometryIds) {
    if (gid >= data.geometries.length ||
        blockers.geoms.contains(gid) ||
        data.geometries[gid].kind == GeometryKind.morphPath ||
        data.geometries[gid].kind == GeometryKind.uvMesh) {
      return false;
    }
  }
  return true;
}

List<bool> _computeCompBlurredShapeCacheability(
  CompiledAnimation anim,
  int compIndex,
  _AnimatedBlurBlockers blockers,
) {
  final VectorAnimationData data = anim.data;
  final List<NodeData> nodes = data.compositions[compIndex].nodes;
  final List<List<int>> kidsByNode = anim.childrenByComp[compIndex];
  final Set<int> animTfs = blockers.animTfNodesByComp[compIndex];
  final List<bool> out = List<bool>.filled(nodes.length, false);
  if (animTfs.isEmpty) return out;

  final List<bool> hasAnimAnc = List<bool>.filled(nodes.length, false);
  final List<bool> visited = List<bool>.filled(nodes.length, false);
  bool checkAnimAnc(int idx) {
    if (idx < 0 || idx >= nodes.length) return false;
    if (visited[idx]) return hasAnimAnc[idx];
    visited[idx] = true;
    if (animTfs.contains(idx)) return hasAnimAnc[idx] = true;
    return hasAnimAnc[idx] = checkAnimAnc(nodes[idx].parentIndex);
  }

  for (int ni = 0; ni < nodes.length; ni++) {
    if (checkAnimAnc(ni) &&
        _isBlurCacheableShapeNode(data, nodes[ni], kidsByNode[ni], blockers)) {
      out[ni] = true;
    }
  }
  return out;
}

List<List<bool>> _computeBlurredShapeCacheability(CompiledAnimation anim) {
  final VectorAnimationData data = anim.data;
  final List<CompositionData> comps = data.compositions;
  if (data.effects.isEmpty) {
    return List<List<bool>>.generate(
      comps.length,
      (int ci) => List<bool>.filled(comps[ci].nodes.length, false),
    );
  }
  final _AnimatedBlurBlockers blockers = _AnimatedBlurBlockers(
    effects: <int>{},
    geoms: <int>{for (final GeometrySkinData s in data.skins) s.geometryId},
    paints: <int>{},
    shaders: <int>{},
    animTfNodesByComp: List<Set<int>>.generate(comps.length, (_) => <int>{}),
  );
  _collectTrackAnimatedBlockers(data, blockers);
  _collectPathAndListenerBlockers(data, blockers);
  _collectLiveConstraintAndFlexBlockers(data, blockers);
  _collectDataBindAnimatedBlockers(data, blockers);

  return List<List<bool>>.generate(
    comps.length,
    (int ci) => _computeCompBlurredShapeCacheability(anim, ci, blockers),
  );
}
