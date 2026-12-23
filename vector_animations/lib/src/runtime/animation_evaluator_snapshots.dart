// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'animation_evaluator.dart';

extension _AnimationEvaluatorSnapshots on AnimationEvaluator {
  _ClipDirtyTargets _dirtyTargetsForClip(int animationIndex) {
    final List<_ClipDirtyTargets?> cache = _dirtyTargetsByClip ??=
        List<_ClipDirtyTargets?>.filled(animation.data.animations.length, null);
    final _ClipDirtyTargets? existing = cache[animationIndex];
    if (existing != null) return existing;

    final VectorAnimationData data = animation.data;
    final AnimationClipData clip = data.animations[animationIndex];
    final Set<int> nodeKeys = <int>{};
    final List<int> nodeComps = <int>[];
    final List<int> nodeIds = <int>[];
    final Set<int> paints = <int>{};
    final Set<int> shaders = <int>{};
    final Set<int> effects = <int>{};
    final Set<int> geoms = <int>{};
    bool hasTextRuns = false;
    bool hasNestedInputs = false;

    for (final TrackData tr in clip.tracks) {
      switch (tr.targetKind) {
        case TrackTargetKind.node:
          _recordDirtyNodeTrack(tr, nodeKeys, nodeComps, nodeIds);
        case TrackTargetKind.paint:
          _addIfInRange(paints, tr.targetId, data.paints.length);
        case TrackTargetKind.shader:
          _addIfInRange(shaders, tr.targetId, data.shaders.length);
        case TrackTargetKind.effect:
          _addIfInRange(effects, tr.targetId, data.effects.length);
        case TrackTargetKind.geometry:
          _addIfInRange(geoms, tr.targetId, data.geometries.length);
        case TrackTargetKind.textRun:
          hasTextRuns = true;
        case TrackTargetKind.nestedInput:
          hasNestedInputs = true;
        case TrackTargetKind.viewModelProperty:
        case TrackTargetKind.liveConstraint:
        case TrackTargetKind.liveFlex:
          break;
      }
    }
    final _ClipDirtyTargets built = _ClipDirtyTargets(
      nodeComps: Int32List.fromList(nodeComps),
      nodeIds: Int32List.fromList(nodeIds),
      paintIds: Int32List.fromList(paints.toList(growable: false)),
      shaderIds: Int32List.fromList(shaders.toList(growable: false)),
      effectIds: Int32List.fromList(effects.toList(growable: false)),
      geomIds: Int32List.fromList(geoms.toList(growable: false)),
      hasTextRuns: hasTextRuns,
      hasNestedInputs: hasNestedInputs,
    );
    cache[animationIndex] = built;
    return built;
  }

  void _recordDirtyNodeTrack(
    TrackData tr,
    Set<int> nodeKeys,
    List<int> nodeComps,
    List<int> nodeIds,
  ) {
    final VectorAnimationData data = animation.data;
    final int ci = tr.compositionIndex;
    final int ni = tr.targetId;
    if (ci < 0 ||
        ci >= data.compositions.length ||
        ni < 0 ||
        ni >= data.compositions[ci].nodes.length) {
      return;
    }
    if (_ownedComps != null && !_ownedComps.contains(ci)) return;
    if (nodeKeys.add((ci << 20) | ni)) {
      nodeComps.add(ci);
      nodeIds.add(ni);
    }
  }

  void _resetDirtyTargetsForClip(int animationIndex) {
    final VectorAnimationData data = animation.data;
    final _ClipDirtyTargets dirty = _dirtyTargetsForClip(animationIndex);
    final Int32List nComps = dirty.nodeComps;
    final Int32List nIds = dirty.nodeIds;
    for (int i = 0; i < nIds.length; i++) {
      final int ci = nComps[i];
      final int ni = nIds[i];
      nodeStatesByComp[ci][ni].resetFrom(data.compositions[ci].nodes[ni]);
    }
    for (final int pid in dirty.paintIds) {
      paintStates[pid].resetFrom(data.paints[pid]);
    }
    for (final int sid in dirty.shaderIds) {
      shaderStates[sid].resetFrom(data.shaders[sid]);
    }
    for (final int eid in dirty.effectIds) {
      effectStates[eid].resetFrom(data.effects[eid]);
    }
    for (final int gid in dirty.geomIds) {
      _resetGeometryOverride(gid);
    }
    if (dirty.hasNestedInputs && _nestedInputOverrides.isNotEmpty) {
      _nestedInputOverrides.clear();
    }
    if (dirty.hasTextRuns) {
      _resetTextRunState();
    }
  }

  void _resetGeometryOverride(int gid) {
    geometryCoordOverrides[gid] = null;
    final Float32List? base = animation.data.geometries[gid].params;
    final Float32List? dst = geometryParamOverrides[gid];
    if (base != null && dst != null) {
      dst.setAll(0, base);
    }
  }

  void _resetCompNodes(int ci) {
    final List<NodeData> nodes = animation.data.compositions[ci].nodes;
    final List<EvaluatedNodeState> states = nodeStatesByComp[ci];
    for (int ni = 0; ni < nodes.length; ni++) {
      states[ni].resetFrom(nodes[ni]);
    }
  }

  void _resetTextRunState() {
    if (textRunOverrides.isNotEmpty) textRunOverrides.clear();
    if (_hostTextRunOverrides.isNotEmpty) {
      textRunOverrides.addAll(_hostTextRunOverrides);
    }
    if (_keyedTextRunsThisTick.isNotEmpty) _keyedTextRunsThisTick.clear();
    if (textRunModifiers.isNotEmpty) textRunModifiers.clear();
  }

  List<List<List<int>>>? _buildCompTrackIndicesByClip() {
    final VectorAnimationData data = animation.data;
    if (data.compositions.length <= 1 || data.animations.isEmpty) return null;
    final int numComps = data.compositions.length;
    final _CompResources resources = _collectCompResources(data);

    return List<List<List<int>>>.generate(
      data.animations.length,
      (int animIdx) {
        final List<TrackData> tracks = data.animations[animIdx].tracks;
        return List<List<int>>.generate(
          numComps,
          (int ci) {
            final List<int> list = <int>[];
            for (int ti = 0; ti < tracks.length; ti++) {
              final TrackData tr = tracks[ti];
              final bool belongs = switch (tr.targetKind) {
                TrackTargetKind.geometry =>
                  resources.geoms[ci].contains(tr.targetId),
                TrackTargetKind.paint =>
                  resources.paints[ci].contains(tr.targetId),
                TrackTargetKind.effect =>
                  resources.effects[ci].contains(tr.targetId),
                TrackTargetKind.shader =>
                  resources.shaders[ci].contains(tr.targetId),
                TrackTargetKind.node ||
                TrackTargetKind.nestedInput ||
                TrackTargetKind.viewModelProperty ||
                TrackTargetKind.textRun ||
                TrackTargetKind.liveConstraint ||
                TrackTargetKind.liveFlex =>
                  tr.compositionIndex == ci,
              };
              if (belongs) list.add(ti);
            }
            return list;
          },
          growable: false,
        );
      },
      growable: false,
    );
  }

  void _captureStateSnapshot() {
    _captureNodeSnapshots();
    _captureResourceSnapshots();
    _captureOverrideSnapshots();
  }

  void _captureNodeSnapshots() {
    _snapNodeScalars = List<List<Float64List>>.generate(
      nodeStatesByComp.length,
      (int ci) => List<Float64List>.generate(
        nodeStatesByComp[ci].length,
        (int ni) {
          final EvaluatedNodeState s = nodeStatesByComp[ci][ni];
          return Float64List.fromList(<double>[
            s.posX,
            s.posY,
            s.anchorX,
            s.anchorY,
            s.scaleX,
            s.scaleY,
            s.rotation,
            s.skew,
            s.skewAxis,
            s.opacity,
            s.boneLength,
            s.motionPathProgress,
            s.timeRemapSeconds,
          ]);
        },
      ),
    );
    _snapNodeInts = <List<int>>[
      for (final List<EvaluatedNodeState> comp in nodeStatesByComp)
        <int>[for (final EvaluatedNodeState s in comp) s.soloActiveChild],
    ];
    _snapNodeBools = <List<bool>>[
      for (final List<EvaluatedNodeState> comp in nodeStatesByComp)
        <bool>[for (final EvaluatedNodeState s in comp) s.visible],
    ];
    _snapNodeAffines = <List<Float32List?>>[
      for (final List<EvaluatedNodeState> comp in nodeStatesByComp)
        <Float32List?>[
          for (final EvaluatedNodeState s in comp) _copyFloat32(s.affineMatrix),
        ],
    ];
  }

  void _captureResourceSnapshots() {
    final int geomLen = animation.data.geometries.length;
    _snapPaintScalars = List<Float64List>.generate(
      paintStates.length,
      (int i) => Float64List.fromList(<double>[
        paintStates[i].opacity,
        paintStates[i].strokeWidth,
        paintStates[i].dashOffset,
      ]),
    );
    _snapPaintColors = <int>[
      for (final EvaluatedPaintState p in paintStates) p.color,
    ];
    _snapPaintDashArrays = <Float32List?>[
      for (final EvaluatedPaintState p in paintStates)
        _copyFloat32(p.dashArray),
    ];
    _snapGeomCoords = List<Float32List?>.generate(
      geomLen,
      (int i) => _copyFloat32(geometryCoordOverrides[i]),
    );
    _snapGeomParams = List<Float32List?>.generate(
      geomLen,
      (int i) => _copyFloat32(geometryParamOverrides[i]),
    );
    _snapEffectParams = List<Float32List>.generate(
      effectStates.length,
      (int i) => Float32List.fromList(effectStates[i].params),
    );
    _snapEffectColors = <int?>[
      for (final EvaluatedEffectState e in effectStates) e.colorOverride,
    ];
    _snapShaderEndpoints = List<Float64List>.generate(
      shaderStates.length,
      (int i) => Float64List.fromList(<double>[
        shaderStates[i].startX,
        shaderStates[i].startY,
        shaderStates[i].endX,
        shaderStates[i].endY,
      ]),
    );
    _snapShaderColors = <Uint32List?>[
      for (final EvaluatedShaderState s in shaderStates)
        s.colors != null ? Uint32List.fromList(s.colors!) : null,
    ];
    _snapShaderStops = <Float32List?>[
      for (final EvaluatedShaderState s in shaderStates) _copyFloat32(s.stops),
    ];
  }

  void _captureOverrideSnapshots() {
    _snapNestedInputs =
        Map<(int, int, int), ({double? numVal, bool? boolVal})>.of(
      _nestedInputOverrides,
    );
    _snapTextRunModifiers = textRunModifiers.isEmpty
        ? null
        : <(int, int), Float64List>{
            for (final MapEntry<(int, int), EvaluatedTextRunModifier> e
                in textRunModifiers.entries)
              e.key: Float64List.fromList(<double>[
                e.value.dx,
                e.value.dy,
                e.value.scaleX,
                e.value.scaleY,
                e.value.rotation,
                e.value.opacity,
              ]),
          };
    _snapLiveConstraintStrengths = _copyFloat32(_liveConstraintStrengths);
    if (_lfWidth != null) {
      _snapLfWidth = Float64List.fromList(_lfWidth!);
      _snapLfHeight = Float64List.fromList(_lfHeight!);
      _snapLfGapH = Float64List.fromList(_lfGapH!);
      _snapLfGapV = Float64List.fromList(_lfGapV!);
    }
  }

  void _restoreClipTargetsFromSnapshot(int animIndex) {
    if (_snapNodeScalars == null ||
        animIndex < 0 ||
        animIndex >= animation.data.animations.length) {
      return;
    }
    final AnimationClipData clip = animation.data.animations[animIndex];
    for (final TrackData tr in clip.tracks) {
      switch (tr.targetKind) {
        case TrackTargetKind.node:
          _restoreNodeSnapshotTrack(tr);
        case TrackTargetKind.paint:
          _restorePaintSnapshotTrack(tr);
        case TrackTargetKind.geometry:
          _restoreGeometrySnapshotTrack(tr);
        case TrackTargetKind.effect:
          if (tr.targetId < effectStates.length) {
            effectStates[tr.targetId]
                .params
                .setAll(0, _snapEffectParams![tr.targetId]);
            effectStates[tr.targetId].colorOverride =
                _snapEffectColors![tr.targetId];
          }
        case TrackTargetKind.shader:
          _restoreShaderSnapshotTrack(tr);
        case TrackTargetKind.nestedInput:
          _restoreNestedInputSnapshotTrack(tr);
        case TrackTargetKind.viewModelProperty:
          break;
        case TrackTargetKind.textRun:
          _restoreTextRunSnapshotTrack(tr);
        case TrackTargetKind.liveConstraint:
          if (_liveConstraintStrengths != null &&
              _snapLiveConstraintStrengths != null &&
              tr.targetId < _liveConstraintStrengths!.length) {
            _liveConstraintStrengths![tr.targetId] =
                _snapLiveConstraintStrengths![tr.targetId];
          }
        case TrackTargetKind.liveFlex:
          _restoreLiveFlexSnapshotTrack(tr);
      }
    }
  }

  void _restoreNodeSnapshotTrack(TrackData tr) {
    if (tr.compositionIndex >= nodeStatesByComp.length) return;
    final List<EvaluatedNodeState> compStates =
        nodeStatesByComp[tr.compositionIndex];
    if (tr.targetId >= compStates.length) return;
    final EvaluatedNodeState st = compStates[tr.targetId];
    final Float64List sc = _snapNodeScalars![tr.compositionIndex][tr.targetId];
    switch (tr.property) {
      case AnimatedProperty.positionX || AnimatedProperty.flexOffsetX:
        st.posX = sc[0];
      case AnimatedProperty.positionY || AnimatedProperty.flexOffsetY:
        st.posY = sc[1];
      case AnimatedProperty.position:
        st.posX = sc[0];
        st.posY = sc[1];
      case AnimatedProperty.anchor:
        st.anchorX = sc[2];
        st.anchorY = sc[3];
      case AnimatedProperty.scale:
        st.scaleX = sc[4];
        st.scaleY = sc[5];
      case AnimatedProperty.scaleX:
        st.scaleX = sc[4];
      case AnimatedProperty.scaleY:
        st.scaleY = sc[5];
      case AnimatedProperty.rotation:
        st.rotation = sc[6];
      case AnimatedProperty.skew:
        st.skew = sc[7];
      case AnimatedProperty.skewAxis:
        st.skewAxis = sc[8];
      case AnimatedProperty.opacity:
        st.opacity = sc[9];
      case AnimatedProperty.boneLength:
        st.boneLength = sc[10];
      case AnimatedProperty.motionPathProgress:
        st.motionPathProgress = sc[11];
      case AnimatedProperty.timeRemap:
        st.timeRemapSeconds = sc[12];
      case AnimatedProperty.visible:
        st.visible = _snapNodeBools![tr.compositionIndex][tr.targetId];
      case AnimatedProperty.soloActiveChild:
        st.soloActiveChild = _snapNodeInts![tr.compositionIndex][tr.targetId];
      case AnimatedProperty.affineMatrix:
        final Float32List? a =
            _snapNodeAffines![tr.compositionIndex][tr.targetId];
        if (a != null) {
          st.affineScratch.setAll(0, a);
          st.affineMatrix = st.affineScratch;
        } else {
          st.affineMatrix = null;
        }
      default:
        break;
    }
  }

  void _restorePaintSnapshotTrack(TrackData tr) {
    if (tr.targetId >= paintStates.length) return;
    final EvaluatedPaintState p = paintStates[tr.targetId];
    final Float64List sc = _snapPaintScalars![tr.targetId];
    switch (tr.property) {
      case AnimatedProperty.color:
        p.color = _snapPaintColors![tr.targetId];
      case AnimatedProperty.opacity:
        p.opacity = sc[0];
      case AnimatedProperty.strokeWidth:
        p.strokeWidth = sc[1];
      case AnimatedProperty.dashOffset:
        p.dashOffset = sc[2];
      case AnimatedProperty.dashArray:
        final Float32List? snap = _snapPaintDashArrays?[tr.targetId];
        if (snap == null) {
          p.dashArray = null;
          return;
        }
        Float32List? dst = p._dashScratch;
        if (dst == null || dst.length != snap.length) {
          dst = Float32List(snap.length);
          p._dashScratch = dst;
        }
        dst.setAll(0, snap);
        p.dashArray = dst;
      default:
        break;
    }
  }

  void _restoreGeometrySnapshotTrack(TrackData tr) {
    if (tr.targetId >= geometryCoordOverrides.length) return;
    if (tr.property == AnimatedProperty.pathVertices) {
      final Float32List? snap = _snapGeomCoords![tr.targetId];
      if (snap == null) {
        geometryCoordOverrides[tr.targetId] = null;
      } else {
        geometryCoordOverrides[tr.targetId] ??= Float32List(snap.length);
        geometryCoordOverrides[tr.targetId]!.setAll(0, snap);
      }
      return;
    }
    final Float32List? snap = _snapGeomParams![tr.targetId];
    final Float32List? dst = geometryParamOverrides[tr.targetId];
    if (snap != null && dst != null && snap.length == dst.length) {
      dst.setAll(0, snap);
    }
  }

  void _restoreShaderSnapshotTrack(TrackData tr) {
    if (tr.targetId >= shaderStates.length) return;
    final EvaluatedShaderState s = shaderStates[tr.targetId];
    final Float64List ep = _snapShaderEndpoints![tr.targetId];
    s.startX = ep[0];
    s.startY = ep[1];
    s.endX = ep[2];
    s.endY = ep[3];
    final Uint32List? sc = _snapShaderColors![tr.targetId];
    final Float32List? ss = _snapShaderStops![tr.targetId];
    if (sc != null && ss != null) {
      s.colors = Uint32List.fromList(sc);
      s.stops = Float32List.fromList(ss);
    } else {
      s.colors = null;
      s.stops = null;
    }
    s.dirty = true;
  }

  void _restoreNestedInputSnapshotTrack(TrackData tr) {
    final (int, int, int) nKey =
        (tr.compositionIndex, tr.targetId >> 6, tr.targetId & 0x3F);
    final ({double? numVal, bool? boolVal})? snapVal = _snapNestedInputs?[nKey];
    if (snapVal != null) {
      _nestedInputOverrides[nKey] = snapVal;
    } else {
      _nestedInputOverrides.remove(nKey);
    }
  }

  void _restoreTextRunSnapshotTrack(TrackData tr) {
    final (int, int) tKey = (tr.targetId >> 6, tr.targetId & 0x3F);
    if (tr.property == AnimatedProperty.textValue) {
      textRunOverrides.remove(tKey);
      return;
    }
    final Float64List? snap = _snapTextRunModifiers?[tKey];
    final EvaluatedTextRunModifier? mod = snap != null
        ? textRunModifiers.putIfAbsent(tKey, EvaluatedTextRunModifier.new)
        : textRunModifiers[tKey];
    if (mod == null) return;
    switch (tr.property) {
      case AnimatedProperty.positionX:
        mod.dx = snap?[0] ?? 0.0;
      case AnimatedProperty.positionY:
        mod.dy = snap?[1] ?? 0.0;
      case AnimatedProperty.scaleX:
        mod.scaleX = snap?[2] ?? 1.0;
      case AnimatedProperty.scaleY:
        mod.scaleY = snap?[3] ?? 1.0;
      case AnimatedProperty.rotation:
        mod.rotation = snap?[4] ?? 0.0;
      case AnimatedProperty.opacity:
        mod.opacity = snap?[5] ?? 1.0;
      default:
        break;
    }
  }

  void _restoreLiveFlexSnapshotTrack(TrackData tr) {
    if (_lfWidth == null ||
        _snapLfWidth == null ||
        tr.targetId >= _lfWidth!.length) {
      return;
    }
    switch (tr.property) {
      case AnimatedProperty.flexGapX:
        _lfGapH![tr.targetId] = _snapLfGapH![tr.targetId];
      case AnimatedProperty.flexGapY:
        _lfGapV![tr.targetId] = _snapLfGapV![tr.targetId];
      case AnimatedProperty.sizeX:
        _lfWidth![tr.targetId] = _snapLfWidth![tr.targetId];
      case AnimatedProperty.sizeY:
        _lfHeight![tr.targetId] = _snapLfHeight![tr.targetId];
      default:
        break;
    }
  }
}

void _addIfInRange(Set<int> set, int id, int length) {
  if (id >= 0 && id < length) set.add(id);
}

Float32List? _copyFloat32(Float32List? src) =>
    src != null ? Float32List.fromList(src) : null;

typedef _CompResources = ({
  List<Set<int>> geoms,
  List<Set<int>> paints,
  List<Set<int>> effects,
  List<Set<int>> shaders,
});

_CompResources _collectCompResources(VectorAnimationData data) {
  final int numComps = data.compositions.length;
  final _CompResources res = (
    geoms: List<Set<int>>.generate(numComps, (_) => <int>{}),
    paints: List<Set<int>>.generate(numComps, (_) => <int>{}),
    effects: List<Set<int>>.generate(numComps, (_) => <int>{}),
    shaders: List<Set<int>>.generate(numComps, (_) => <int>{}),
  );
  for (int ci = 0; ci < numComps; ci++) {
    for (final NodeData n in data.compositions[ci].nodes) {
      _collectNodeResources(n, ci, data.paints, res);
    }
  }
  return res;
}

void _collectNodeResources(
  NodeData n,
  int ci,
  List<PaintData> paints,
  _CompResources res,
) {
  res.geoms[ci].addAll(n.geometryIds);
  for (final MaskData m in n.masks) {
    res.geoms[ci].add(m.geometryId);
  }
  res.paints[ci].addAll(n.paintIds);
  for (final int pid in n.paintIds) {
    if (pid < paints.length) {
      final int sid = paints[pid].shaderId;
      if (sid >= 0) res.shaders[ci].add(sid);
    }
  }
  res.effects[ci].addAll(n.effectIds);
}
