// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'animation_renderer.dart';

final class _PointerDispatchTarget {
  const _PointerDispatchTarget({
    required this.compositionIndex,
    required this.localPoint,
    required this.runner,
  });

  final int compositionIndex;
  final ui.Offset localPoint;
  final StateMachineRunner runner;
}

extension _AnimationRendererPointer on AnimationRenderer {
  List<NestedPrecompRuntime> _nestedRuntimesAtNode(
    int compositionIndex,
    int nodeIdx,
  ) {
    final NodeData n =
        animation.data.compositions[compositionIndex].nodes[nodeIdx];
    if (n.kind == NodeKind.precomp) {
      final NestedPrecompRuntime? nested =
          evaluator.nestedInstanceFor(compositionIndex, nodeIdx);
      return nested != null
          ? <NestedPrecompRuntime>[nested]
          : const <NestedPrecompRuntime>[];
    }
    if (n.kind == NodeKind.group) {
      return evaluator.artboardListItemsFor(compositionIndex, nodeIdx) ??
          const <NestedPrecompRuntime>[];
    }
    return const <NestedPrecompRuntime>[];
  }

  /// Transforms composition-space `(px, py)` into [nodeIdx]'s local coordinate
  /// space by inverting the exact forward node transform chain (including
  /// `motionPath`, `affineMatrix`, `skew`/`skewAxis`, `rotation`, `scale`, and
  /// `anchor`).
  (double, double) _toNodeLocal(
    int compositionIndex,
    int nodeIdx,
    double px,
    double py,
  ) {
    final CompositionData comp = animation.data.compositions[compositionIndex];
    final List<EvaluatedNodeState> states =
        evaluator.nodeStatesByComp[compositionIndex];
    final List<int> chain = <int>[];
    int cur = nodeIdx;
    while (cur >= 0 && cur < comp.nodes.length) {
      chain.add(cur);
      cur = comp.nodes[cur].parentIndex;
    }
    double x = px, y = py;
    for (int i = chain.length - 1; i >= 0; i--) {
      final int idx = chain[i];
      final (double a, double b, double c, double d, double tx, double ty) =
          _nodeLocalAffine(comp.nodes[idx], states[idx]);
      final double det = a * d - b * c;
      if (det.abs() > 1e-8) {
        final double dx = x - tx;
        final double dy = y - ty;
        final double invDet = 1.0 / det;
        x = (d * dx - c * dy) * invDet;
        y = (-b * dx + a * dy) * invDet;
      }
    }
    return (x, y);
  }

  bool _isNodeActiveAtFrame(int compositionIndex, NodeData node) {
    final double frame = evaluator.lastEvaluatedFrame(compositionIndex);
    if (frame.isNaN) return true;
    return _isNodeFrameActive(node, frame, animation.data.outPoint);
  }

  bool _evaluateMasksHit(
    List<MaskData> masks,
    ui.Offset localPt, {
    required bool requireAnyActive,
  }) {
    bool hasActive = false;
    for (final MaskData m in masks) {
      if (m.mode == MaskMode.none) continue;
      hasActive = true;
      final bool inPath = _resolveGeometryPath(m.geometryId).contains(localPt);
      if (m.inverted ? !inPath : inPath) return true;
    }
    return !requireAnyActive && !hasActive;
  }

  bool _isSoloChildActive(int compositionIndex, int parentIdx, int childIdx) {
    final CompositionData comp = animation.data.compositions[compositionIndex];
    if (parentIdx < 0 ||
        parentIdx >= comp.nodes.length ||
        comp.nodes[parentIdx].kind != NodeKind.solo) {
      return true;
    }
    final List<int> soloKids =
        animation.childrenByComp[compositionIndex][parentIdx];
    final int activeSlot =
        evaluator.nodeStatesByComp[compositionIndex][parentIdx].soloActiveChild;
    return activeSlot >= 0 &&
        activeSlot < soloKids.length &&
        soloKids[activeSlot] == childIdx;
  }

  bool _isHitChainVisible(
    int compositionIndex,
    int nid,
    ui.Offset localPoint,
  ) {
    final CompositionData comp = animation.data.compositions[compositionIndex];
    final List<EvaluatedNodeState> states =
        evaluator.nodeStatesByComp[compositionIndex];
    int cur = nid;
    while (cur >= 0 && cur < comp.nodes.length) {
      final NodeData n = comp.nodes[cur];
      if (!states[cur].visible || !_isNodeActiveAtFrame(compositionIndex, n)) {
        return false;
      }
      // Enforce ancestor clip masks (when an ancestor has masks AND geometries/children).
      if (cur != nid && n.masks.isNotEmpty) {
        final (double lx, double ly) =
            _toNodeLocal(compositionIndex, cur, localPoint.dx, localPoint.dy);
        if (!_evaluateMasksHit(
          n.masks,
          ui.Offset(lx, ly),
          requireAnyActive: false,
        )) {
          return false;
        }
      }
      final int parentIdx = n.parentIndex;
      if (!_isSoloChildActive(compositionIndex, parentIdx, cur)) {
        return false;
      }
      cur = parentIdx;
    }
    return true;
  }

  bool _hitsNodeLocalBounds(NodeData node, ui.Offset localPt) {
    for (final int gid in node.geometryIds) {
      if (_resolveGeometryPath(gid).contains(localPt)) return true;
    }
    // LayoutComponents with clip masks act as hitboxes for their layout rect.
    if (node.geometryIds.isEmpty &&
        node.masks.isNotEmpty &&
        _evaluateMasksHit(node.masks, localPt, requireAnyActive: true)) {
      return true;
    }
    if (node.kind == NodeKind.image &&
        node.imageWidth > 0.0 &&
        node.imageHeight > 0.0) {
      return localPt.dx >= 0.0 &&
          localPt.dy >= 0.0 &&
          localPt.dx <= node.imageWidth &&
          localPt.dy <= node.imageHeight;
    }
    if (node.kind == NodeKind.precomp &&
        node.precompIndex < animation.data.compositions.length) {
      final CompositionData sub =
          animation.data.compositions[node.precompIndex];
      return localPt.dx >= 0.0 &&
          localPt.dy >= 0.0 &&
          localPt.dx <= sub.width &&
          localPt.dy <= sub.height;
    }
    return false;
  }

  bool _hitTestSubtree(
    int compositionIndex,
    int nid,
    ui.Offset localPoint,
  ) {
    final CompositionData comp = animation.data.compositions[compositionIndex];
    final List<EvaluatedNodeState> states =
        evaluator.nodeStatesByComp[compositionIndex];
    final NodeData node = comp.nodes[nid];
    if (!states[nid].visible || !_isNodeActiveAtFrame(compositionIndex, node)) {
      return false;
    }
    final (double lx, double ly) =
        _toNodeLocal(compositionIndex, nid, localPoint.dx, localPoint.dy);
    final ui.Offset localPt = ui.Offset(lx, ly);
    // If this node has both masks and geometries/children, require point inside mask.
    if (node.masks.isNotEmpty &&
        node.geometryIds.isNotEmpty &&
        !_evaluateMasksHit(node.masks, localPt, requireAnyActive: false)) {
      return false;
    }
    if (_hitsNodeLocalBounds(node, localPt)) return true;
    if (node.kind == NodeKind.solo) {
      final int? activeChild = _activeSoloChild(compositionIndex, nid);
      return activeChild != null &&
          _hitTestSubtree(compositionIndex, activeChild, localPoint);
    }
    final List<int> kids = animation.childrenByComp[compositionIndex][nid];
    for (final int childId in kids) {
      if (_hitTestSubtree(compositionIndex, childId, localPoint)) return true;
    }
    return false;
  }

  bool _matchesArtboardFallback(
    CompositionData comp,
    int nid,
    ui.Offset localPoint,
  ) {
    final bool inArtboard = localPoint.dx >= 0.0 &&
        localPoint.dy >= 0.0 &&
        localPoint.dx <= comp.width &&
        localPoint.dy <= comp.height;
    if (!inArtboard) return false;
    if (nid == kNoResourceId) return true;
    // Only apply the full-artboard fallback to node 0 when node 0 is an
    // artboard root container group (not a concrete shape with its own bounds).
    if (nid == 0 && comp.nodes.isNotEmpty) {
      final NodeData root = comp.nodes[0];
      return root.kind == NodeKind.group &&
          root.parentIndex == -1 &&
          root.geometryIds.isEmpty;
    }
    return false;
  }

  List<int> _collectListenerCandidateIds(
    StateMachineData machine,
    int smIdx,
  ) {
    final List<int> ids = <int>[];
    for (final StateMachineListenerData l in machine.listeners) {
      if (l.listenEventNameId == kNoResourceId) {
        ids.add(l.targetNodeIndex);
      }
    }
    if (smIdx >= 0) {
      for (final VmListenerActionData va in animation.data.vmListenerActions) {
        if (va.triggerKind == VmActionTriggerKind.pointer &&
            va.stateMachineIndex == smIdx) {
          ids.add(va.targetNodeIndex);
        }
      }
    }
    return ids;
  }

  bool _isListenerNodeHit(
    int compositionIndex,
    int nid,
    ui.Offset localPoint,
  ) {
    final CompositionData comp = animation.data.compositions[compositionIndex];
    if (nid == kNoResourceId) {
      return _matchesArtboardFallback(comp, nid, localPoint);
    }
    if (nid < 0 || nid >= comp.nodes.length) return false;
    if (!_isHitChainVisible(compositionIndex, nid, localPoint)) return false;
    return _hitTestSubtree(compositionIndex, nid, localPoint) ||
        _matchesArtboardFallback(comp, nid, localPoint);
  }

  List<int> _collectHitListenerNodes(
    int compositionIndex,
    ui.Offset localPoint,
    StateMachineData machine,
    int smIdx,
  ) {
    final List<int> hits = <int>[];
    final Set<int> checked = <int>{};
    for (final int nid in _collectListenerCandidateIds(machine, smIdx)) {
      if (checked.add(nid) &&
          _isListenerNodeHit(compositionIndex, nid, localPoint)) {
        hits.add(nid);
      }
    }
    return hits;
  }

  void _clearDragAlignedNodes(StateMachineRunner runner) {
    final Set<(int, int)>? aligned = _dragAlignedNodesByRunner.remove(runner);
    if (aligned == null) return;
    for (final (int compIdx, int nid) in aligned) {
      evaluator.clearAlignedNodePosition(compIdx, nid);
    }
  }

  bool _dispatchPointerExit(_PointerDispatchTarget target) {
    bool handled = false;
    final Set<int>? prevHovered = _hoveredNodesByRunner[target.runner];
    if (prevHovered != null && prevHovered.isNotEmpty) {
      for (final int nid in prevHovered.toList()) {
        target.runner.handlePointerEvent(PointerListenerEvent.pointerExit, nid);
        handled = true;
      }
      prevHovered.clear();
    }
    _pressedNodesByRunner[target.runner]?.clear();
    final Set<int>? prevDragged = _draggedNodesByRunner.remove(target.runner);
    if (prevDragged != null) {
      for (final int nid in prevDragged) {
        target.runner.handlePointerEvent(PointerListenerEvent.dragEnd, nid);
        handled = true;
      }
    }
    _clearDragAlignedNodes(target.runner);
    final List<NodeData> nodes =
        animation.data.compositions[target.compositionIndex].nodes;
    for (int nid = 0; nid < nodes.length; nid++) {
      for (final NestedPrecompRuntime nested
          in _nestedRuntimesAtNode(target.compositionIndex, nid)) {
        final AnimationRenderer childRenderer =
            _rendererForNested(nested.evaluator);
        if (childRenderer.dispatchPointerEvent(
          PointerListenerEvent.pointerExit,
          target.localPoint,
          nested.runner,
          compositionIndex: nested.targetCompositionIndex,
        )) {
          handled = true;
        }
      }
    }
    return handled;
  }

  bool _applyAlignListeners(
    _PointerDispatchTarget target,
    PointerListenerEvent ev,
    int hitNid, {
    bool trackDragRelease = false,
  }) {
    bool handled = false;
    final CompositionData comp =
        animation.data.compositions[target.compositionIndex];
    for (final StateMachineListenerData l in target.runner.machine.listeners) {
      if (l.listenEventNameId != kNoResourceId ||
          l.alignTargetNodeIndex == kNoResourceId ||
          l.targetNodeIndex != hitNid ||
          l.event != ev) {
        continue;
      }
      final int alignNid = l.alignTargetNodeIndex;
      if (alignNid < 0 || alignNid >= comp.nodes.length) continue;
      final int pIdx = comp.nodes[alignNid].parentIndex;
      final (double px, double py) = pIdx >= 0
          ? _toNodeLocal(
              target.compositionIndex,
              pIdx,
              target.localPoint.dx,
              target.localPoint.dy,
            )
          : (target.localPoint.dx, target.localPoint.dy);
      evaluator.setAlignedNodePosition(
          target.compositionIndex, alignNid, px, py);
      if (trackDragRelease) {
        _dragAlignedNodesByRunner
            .putIfAbsent(target.runner, () => <(int, int)>{})
            .add((target.compositionIndex, alignNid));
      }
      handled = true;
    }
    return handled;
  }

  bool _dispatchDragMove(_PointerDispatchTarget target) {
    final Set<int>? pressed = _pressedNodesByRunner[target.runner];
    if (pressed == null || pressed.isEmpty) return false;
    bool handled = false;
    final Set<int> dragged =
        _draggedNodesByRunner.putIfAbsent(target.runner, () => <int>{});
    for (final int nid in pressed) {
      if (dragged.add(nid)) {
        target.runner.handlePointerEvent(PointerListenerEvent.dragStart, nid);
        _applyAlignListeners(
          target,
          PointerListenerEvent.dragStart,
          nid,
          trackDragRelease: true,
        );
      }
      target.runner.handlePointerEvent(PointerListenerEvent.drag, nid);
      _applyAlignListeners(
        target,
        PointerListenerEvent.drag,
        nid,
        trackDragRelease: true,
      );
      handled = true;
    }
    return handled;
  }

  bool _dispatchHoverPointerEvent(
    _PointerDispatchTarget target,
    PointerListenerEvent event,
    Set<int> hitNodes,
  ) {
    bool handled = false;
    final Set<int> hovered =
        _hoveredNodesByRunner.putIfAbsent(target.runner, () => <int>{});
    for (final int prev in hovered.toList()) {
      if (!hitNodes.contains(prev)) {
        hovered.remove(prev);
        target.runner
            .handlePointerEvent(PointerListenerEvent.pointerExit, prev);
        handled = true;
      }
    }
    for (final int nid in hitNodes) {
      if (hovered.add(nid)) {
        target.runner
            .handlePointerEvent(PointerListenerEvent.pointerEnter, nid);
        _applyAlignListeners(target, PointerListenerEvent.pointerEnter, nid);
        handled = true;
      }
      if (event == PointerListenerEvent.pointerMove) {
        target.runner.handlePointerEvent(PointerListenerEvent.pointerMove, nid);
        _applyAlignListeners(target, PointerListenerEvent.pointerMove, nid);
        handled = true;
      }
    }
    if (event == PointerListenerEvent.pointerMove &&
        _dispatchDragMove(target)) {
      handled = true;
    }
    return handled;
  }

  bool _dispatchButtonPointerEvent(
    _PointerDispatchTarget target,
    PointerListenerEvent event,
    Set<int> hitNodes,
  ) {
    if (event == PointerListenerEvent.pointerDown) {
      _pressedNodesByRunner[target.runner] = Set<int>.of(hitNodes);
      _draggedNodesByRunner.remove(target.runner);
      if (hitNodes.isNotEmpty) {
        _hoveredNodesByRunner
            .putIfAbsent(target.runner, () => <int>{})
            .addAll(hitNodes);
      }
    }
    final Set<int>? pressedOnUp = event == PointerListenerEvent.pointerUp
        ? Set<int>.of(_pressedNodesByRunner[target.runner] ?? const <int>{})
        : null;
    final Set<int>? draggedOnUp = event == PointerListenerEvent.pointerUp
        ? _draggedNodesByRunner.remove(target.runner)
        : null;
    if (event == PointerListenerEvent.pointerUp) {
      _pressedNodesByRunner[target.runner]?.clear();
      _clearDragAlignedNodes(target.runner);
    }
    bool handled = false;
    if (draggedOnUp != null) {
      for (final int nid in draggedOnUp) {
        target.runner.handlePointerEvent(PointerListenerEvent.dragEnd, nid);
        _applyAlignListeners(target, PointerListenerEvent.dragEnd, nid);
        handled = true;
      }
    }
    for (final int nid in hitNodes) {
      target.runner.handlePointerEvent(event, nid);
      _applyAlignListeners(target, event, nid);
      if (pressedOnUp != null && pressedOnUp.contains(nid)) {
        target.runner.handlePointerEvent(PointerListenerEvent.click, nid);
        _applyAlignListeners(target, PointerListenerEvent.click, nid);
      }
      handled = true;
    }
    return handled;
  }

  bool _forwardPointerToNestedRuntime(
    StateMachineRunner parentRunner,
    int nid,
    NestedPrecompRuntime nested,
    _NestedPointerForward fwd,
  ) {
    bool handled = _rendererForNested(nested.evaluator).dispatchPointerEvent(
      fwd.event,
      fwd.childPoint,
      nested.runner,
      compositionIndex: nested.targetCompositionIndex,
    );
    if (nested.runner.hasPendingFiredEvents) {
      for (final String evName in nested.runner.drainFiredEvents()) {
        if (parentRunner.handleNestedEvent(nid, evName, bubbleToHost: true)) {
          handled = true;
        }
      }
    }
    return handled;
  }

  bool _forwardPointerToNestedChildren(
    _PointerDispatchTarget target,
    PointerListenerEvent event,
  ) {
    bool handled = false;
    final List<NodeData> nodes =
        animation.data.compositions[target.compositionIndex].nodes;
    for (int nid = 0; nid < nodes.length; nid++) {
      final List<NestedPrecompRuntime> runtimes =
          _nestedRuntimesAtNode(target.compositionIndex, nid);
      if (runtimes.isEmpty) continue;
      if (!_isHitChainVisible(
        target.compositionIndex,
        nid,
        target.localPoint,
      )) {
        continue;
      }
      final (double lx, double ly) = _toNodeLocal(
        target.compositionIndex,
        nid,
        target.localPoint.dx,
        target.localPoint.dy,
      );
      final _NestedPointerForward fwd = _NestedPointerForward(
        event: event,
        childPoint: ui.Offset(lx, ly),
      );
      for (final NestedPrecompRuntime nested in runtimes) {
        if (_forwardPointerToNestedRuntime(target.runner, nid, nested, fwd)) {
          handled = true;
        }
      }
    }
    return handled;
  }
}

final class _NestedPointerForward {
  const _NestedPointerForward({
    required this.event,
    required this.childPoint,
  });

  final PointerListenerEvent event;
  final ui.Offset childPoint;
}
