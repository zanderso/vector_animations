// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'animation_evaluator.dart';

typedef _DataBindEnv = ({
  ViewModelRuntime vm,
  LiveViewModelInstance? ctx,
  int compIdx,
  double dtSeconds,
});

extension _AnimationEvaluatorBindings on AnimationEvaluator {
  void _advanceNestedForCompositionImpl(
    int compIdx,
    double dtSeconds, {
    Set<int>? visitedComps,
  }) {
    final VectorAnimationData data = animation.data;
    if (data.nestedStateMachines.isEmpty && data.artboardLists.isEmpty) return;
    final Set<int> visited = visitedComps ?? <int>{compIdx};
    final LiveViewModelInstance? parentCtx =
        vmContext ?? viewModelRuntime?.defaultInstanceForComposition(compIdx);

    _advanceNestedStateMachines(compIdx, dtSeconds, visited, parentCtx);
    _advanceArtboardLists(compIdx, dtSeconds, visited, parentCtx);

    if (!_isNestedInstance) {
      viewModelRuntime?.consumeTriggers();
    }
  }

  bool _isHiddenBySolo(int compIdx, int nodeIdx) {
    final List<NodeData> nodes = animation.data.compositions[compIdx].nodes;
    final List<EvaluatedNodeState> states = nodeStatesByComp[compIdx];
    final List<List<int>> childrenByNode = animation.childrenByComp[compIdx];
    int cur = nodeIdx;
    int guard = 0;
    while (cur >= 0 && cur < nodes.length && guard++ < 64) {
      final int p = nodes[cur].parentIndex;
      if (p < 0 || p >= nodes.length) break;
      if (nodes[p].kind == NodeKind.solo) {
        final List<int> kids = childrenByNode[p];
        if (kids.isNotEmpty) {
          final int activeIdx =
              states[p].soloActiveChild.clamp(0, kids.length - 1);
          if (kids[activeIdx] != cur) return true;
        }
      }
      cur = p;
    }
    return false;
  }

  void _advanceNestedStateMachines(
    int compIdx,
    double dtSeconds,
    Set<int> visited,
    LiveViewModelInstance? parentCtx,
  ) {
    final VectorAnimationData data = animation.data;
    for (final NestedStateMachineData nsm in data.nestedStateMachines) {
      if (nsm.compositionIndex != compIdx) continue;
      if (nsm.targetStateMachineIndex >= data.stateMachines.length) continue;
      final StateMachineData childSmData =
          data.stateMachines[nsm.targetStateMachineIndex];
      final int targetComp = childSmData.compositionIndex;
      if (visited.contains(targetComp)) continue;

      final (int, int) key = (compIdx, nsm.precompNodeIndex);
      if (_isHiddenBySolo(compIdx, nsm.precompNodeIndex)) {
        _nestedPrecomps.remove(key);
        continue;
      }
      final NestedPrecompRuntime inst = _nestedPrecomps[key] ??=
          _createNestedPrecompRuntime(nsm, childSmData, parentCtx);
      _applyNestedInputOverridesTo(compIdx, nsm.precompNodeIndex, inst.runner);
      inst.evaluator.advanceStateMachine(
        dtSeconds * nsm.speed,
        visitedComps: <int>{...visited, targetComp},
      );
      _bubbleNestedEvents(inst.runner, nsm.precompNodeIndex);
    }
  }

  NestedPrecompRuntime _createNestedPrecompRuntime(
    NestedStateMachineData nsm,
    StateMachineData childSmData,
    LiveViewModelInstance? parentCtx,
  ) {
    final int targetComp = childSmData.compositionIndex;
    final LiveViewModelInstance? childCtx =
        _resolveNestedVmContext(nsm.boundVmPath, targetComp, parentCtx);
    final AnimationEvaluator subEval = AnimationEvaluator(
      animation,
      sharedViewModelRuntime: viewModelRuntime,
      vmContext: childCtx,
      isNestedInstance: true,
      scopedCompositionIndex: targetComp,
    );
    final StateMachineRunner childRunner = StateMachineRunner(
      animation.data,
      childSmData,
      stateMachineIndex: nsm.targetStateMachineIndex,
      vmRuntime: viewModelRuntime,
      vmContext: childCtx,
    );
    for (final NestedInputInitData init in nsm.initialInputs) {
      childRunner.setInputByIndex(
        init.inputIndex,
        numberValue: init.numberValue,
        boolValue: init.boolValue,
      );
    }
    subEval.stateMachine = childRunner;
    return NestedPrecompRuntime(
      targetCompositionIndex: targetComp,
      evaluator: subEval,
      runner: childRunner,
      isSimpleAnimation: childRunner.isNestedSimpleAnimation,
    );
  }

  LiveViewModelInstance? _resolveNestedVmContext(
    List<int>? boundVmPath,
    int targetComp,
    LiveViewModelInstance? parentCtx,
  ) {
    final ViewModelRuntime? vm = viewModelRuntime;
    if (vm == null) return null;
    if (boundVmPath != null && boundVmPath.length >= 2) {
      final LiveViewModelInstance? resolved =
          vm.resolveNestedInstance(boundVmPath, context: parentCtx);
      final List<int> compVmIds = animation.data.compositionViewModelIds;
      final int expectedVm =
          targetComp < compVmIds.length ? compVmIds[targetComp] : kNoResourceId;
      if (resolved != null &&
          (expectedVm == kNoResourceId ||
              resolved.viewModelIndex == expectedVm)) {
        return resolved;
      }
    }
    return vm.defaultInstanceForComposition(targetComp);
  }

  void _applyNestedInputOverridesTo(
    int compIdx,
    int precompNodeIndex,
    StateMachineRunner runner,
  ) {
    if (_nestedInputOverrides.isEmpty) return;
    for (final MapEntry<(int, int, int),
            ({double? numVal, bool? boolVal})> entry
        in _nestedInputOverrides.entries) {
      if (entry.key.$1 == compIdx && entry.key.$2 == precompNodeIndex) {
        runner.setInputByIndex(
          entry.key.$3,
          numberValue: entry.value.numVal,
          boolValue: entry.value.boolVal,
        );
      }
    }
  }

  void _bubbleNestedEvents(StateMachineRunner childRunner, int hostNodeIndex) {
    final StateMachineRunner? parentSm = stateMachine;
    if (!childRunner.hasPendingFiredEvents || parentSm == null) return;
    for (final String evName in childRunner.drainPendingEvents()) {
      parentSm.handleNestedEvent(hostNodeIndex, evName, bubbleToHost: true);
    }
  }

  void _advanceArtboardLists(
    int compIdx,
    double dtSeconds,
    Set<int> visited,
    LiveViewModelInstance? parentCtx,
  ) {
    final VectorAnimationData data = animation.data;
    for (final ArtboardListData al in data.artboardLists) {
      if (al.compositionIndex != compIdx) continue;
      if (al.itemCompositionIndex >= data.compositions.length) continue;
      if (visited.contains(al.itemCompositionIndex)) continue;
      final List<NestedPrecompRuntime> list =
          _syncArtboardListItems(al, compIdx, parentCtx);
      final Set<int> childVisited = <int>{...visited, al.itemCompositionIndex};
      for (final NestedPrecompRuntime item in list) {
        item.evaluator.advanceStateMachine(
          dtSeconds,
          visitedComps: childVisited,
        );
        _bubbleNestedEvents(item.runner, al.hostNodeIndex);
      }
    }
  }

  List<NestedPrecompRuntime> _syncArtboardListItems(
    ArtboardListData al,
    int compIdx,
    LiveViewModelInstance? parentCtx,
  ) {
    final VectorAnimationData data = animation.data;
    final int itemSmIdx = data.stateMachines.indexWhere(
      (StateMachineData sm) => sm.compositionIndex == al.itemCompositionIndex,
    );
    final StateMachineData itemSmData = itemSmIdx >= 0
        ? data.stateMachines[itemSmIdx]
        : StateMachineData(
            nameId: kNoResourceId,
            compositionIndex: al.itemCompositionIndex,
            inputs: const <StateMachineInputData>[],
            layers: const <StateMachineLayerData>[],
            listeners: const <StateMachineListenerData>[],
          );

    final ViewModelRuntime? vm = viewModelRuntime;
    final ViewModelPropertyKind? srcKind =
        vm?.propertyKindAt(al.sourcePath, context: parentCtx);
    final List<LiveViewModelInstance>? listBacking =
        srcKind == ViewModelPropertyKind.list
            ? vm!.getList(al.sourcePath, context: parentCtx)
            : null;
    final int rawCount = listBacking != null
        ? listBacking.length
        : (vm != null
            ? vm.getNumber(al.sourcePath, context: parentCtx).round()
            : 0);
    final int desiredCount = rawCount.clamp(0, al.maxItems);
    final ({int comp, int smIdx, StateMachineData smData}) spec = (
      comp: al.itemCompositionIndex,
      smIdx: itemSmIdx,
      smData: itemSmData,
    );
    final List<NestedPrecompRuntime> list = _artboardListItems.putIfAbsent(
      (compIdx, al.hostNodeIndex),
      () => <NestedPrecompRuntime>[],
    );
    while (list.length > desiredCount) {
      list.removeLast();
    }
    for (int i = 0; i < desiredCount; i++) {
      final LiveViewModelInstance? desiredCtx = listBacking != null
          ? listBacking[i]
          : vm?.defaultInstanceForComposition(al.itemCompositionIndex);
      if (i >= list.length) {
        list.add(_buildArtboardListItem(spec, i, desiredCtx));
        continue;
      }
      if (listBacking != null &&
          !identical(list[i].evaluator.vmContext, desiredCtx)) {
        list[i] = _buildArtboardListItem(spec, i, desiredCtx);
      }
    }
    return list;
  }

  NestedPrecompRuntime _buildArtboardListItem(
    ({int comp, int smIdx, StateMachineData smData}) spec,
    int itemIdx,
    LiveViewModelInstance? itemCtx,
  ) {
    final AnimationEvaluator subEval = AnimationEvaluator(
      animation,
      sharedViewModelRuntime: viewModelRuntime,
      vmContext: itemCtx,
      isNestedInstance: true,
      scopedCompositionIndex: spec.comp,
    );
    final StateMachineRunner childRunner = StateMachineRunner(
      animation.data,
      spec.smData,
      stateMachineIndex: spec.smIdx,
      vmRuntime: viewModelRuntime,
      vmContext: itemCtx,
      listIndex: itemIdx,
    );
    subEval.stateMachine = childRunner;
    return NestedPrecompRuntime(
      targetCompositionIndex: spec.comp,
      evaluator: subEval,
      runner: childRunner,
      listIndex: itemIdx,
    );
  }

  void _applyDataBindingsImpl(int compIdx, {double dtSeconds = 0.0}) {
    final ViewModelRuntime? vm = viewModelRuntime;
    if (vm == null || animation.data.dataBindings.isEmpty) return;
    final _DataBindEnv env = (
      vm: vm,
      ctx: vmContext ?? vm.defaultInstanceForComposition(compIdx),
      compIdx: compIdx,
      dtSeconds: dtSeconds,
    );
    final List<DataBindData> dbs = animation.data.dataBindings;
    for (int dbIdx = 0; dbIdx < dbs.length; dbIdx++) {
      final DataBindData db = dbs[dbIdx];
      if (db.compositionIndex != compIdx) continue;
      switch (db.targetKind) {
        case DataBindTargetKind.textRun:
          _applyTextRunDataBinding(db, dbIdx, env);
        case DataBindTargetKind.paintColor ||
              DataBindTargetKind.paintOpacity ||
              DataBindTargetKind.strokeThickness:
          _applyPaintDataBinding(db, dbIdx, env);
        case DataBindTargetKind.trimStart:
          _setEffectParam(db.targetId, 0, _evalDataBindNumber(db, dbIdx, env));
        case DataBindTargetKind.trimEnd:
          _setEffectParam(db.targetId, 1, _evalDataBindNumber(db, dbIdx, env));
        case DataBindTargetKind.trimOffset:
          _setEffectParam(db.targetId, 2, _evalDataBindNumber(db, dbIdx, env));
        case DataBindTargetKind.gradientStopColor ||
              DataBindTargetKind.gradientStopPos ||
              DataBindTargetKind.shaderGradStartX ||
              DataBindTargetKind.shaderGradStartY ||
              DataBindTargetKind.shaderGradEndX ||
              DataBindTargetKind.shaderGradEndY:
          _applyShaderDataBinding(db, dbIdx, env);
        case DataBindTargetKind.layoutWidth:
          _applyLayoutWidthDataBinding(db, dbIdx, env);
        case DataBindTargetKind.nodeScaleX ||
              DataBindTargetKind.nodeScaleY ||
              DataBindTargetKind.nodePosX ||
              DataBindTargetKind.nodePosY ||
              DataBindTargetKind.nodeOpacity ||
              DataBindTargetKind.nodeRotation ||
              DataBindTargetKind.nodeVisible ||
              DataBindTargetKind.soloActiveChild:
          _applyNodeDataBinding(db, dbIdx, env);
        case DataBindTargetKind.constraintStrength:
          if (_liveConstraintStrengths != null &&
              db.targetId < _liveConstraintStrengths!.length) {
            _liveConstraintStrengths![db.targetId] =
                _evalDataBindNumber(db, dbIdx, env);
          }
        case DataBindTargetKind.followPathDistance:
          _applyFollowPathDataBinding(db, dbIdx, env);
        case DataBindTargetKind.nestedInput:
          _applyNestedInputDataBinding(db, dbIdx, env);
        case DataBindTargetKind.vmNumber ||
              DataBindTargetKind.vmNodePosX ||
              DataBindTargetKind.vmNodePosY:
          _applyVmWritebackDataBinding(db, dbIdx, env);
        case DataBindTargetKind.vmPathLength:
          break;
      }
    }
  }

  DataBindInterpolatorState _dataBindInterpolatorForStep(
    int dbIdx,
    int stepIdx,
    double initVal,
  ) =>
      _dbInterpolators.putIfAbsent(
        (dbIdx << 8) | (stepIdx & 0xFF),
        () => DataBindInterpolatorState(initVal),
      );

  double _evalDataBindNumber(DataBindData db, int dbIdx, _DataBindEnv env) {
    if (db.converterChain.isNotEmpty) {
      return env.vm.evalNumberBinding(
        db,
        context: env.ctx,
        interpolatorForStep: (int stepIdx, double initVal) =>
            _dataBindInterpolatorForStep(dbIdx, stepIdx, initVal),
        dtSeconds: env.dtSeconds,
      );
    }
    final double raw = env.vm.evalNumberBinding(db, context: env.ctx);
    if (db.converterKind == DataBindConverterKind.interpolate ||
        db.converterKind == DataBindConverterKind.interpolateToStringInt) {
      final DataBindInterpolatorState st =
          _dataBindInterpolatorForStep(dbIdx, 0, raw);
      return st.step(raw, db.converterParam, env.dtSeconds);
    }
    return raw;
  }

  void _setEffectParam(int targetId, int paramIdx, double value) {
    if (targetId < effectStates.length &&
        effectStates[targetId].params.length > paramIdx) {
      effectStates[targetId].params[paramIdx] = value;
    }
  }

  void _applyTextRunDataBinding(DataBindData db, int dbIdx, _DataBindEnv env) {
    final (int, int) key = (db.targetId, db.targetSubId);
    if (_hostTextRunOverrides.containsKey(key) ||
        _keyedTextRunsThisTick.contains(key)) {
      return;
    }
    if (db.converterChain.isNotEmpty) {
      textRunOverrides[key] = env.vm.evalStringBinding(
        db,
        context: env.ctx,
        interpolatorForStep: (int stepIdx, double initVal) =>
            _dataBindInterpolatorForStep(dbIdx, stepIdx, initVal),
        dtSeconds: env.dtSeconds,
      );
    } else if (db.converterKind ==
        DataBindConverterKind.interpolateToStringInt) {
      textRunOverrides[key] =
          _evalDataBindNumber(db, dbIdx, env).round().toString();
    } else {
      textRunOverrides[key] = env.vm.evalStringBinding(db, context: env.ctx);
    }
  }

  void _applyPaintDataBinding(
    DataBindData db,
    int dbIdx,
    _DataBindEnv env,
  ) {
    if (db.targetId >= paintStates.length) return;
    final EvaluatedPaintState p = paintStates[db.targetId];
    switch (db.targetKind) {
      case DataBindTargetKind.paintColor:
        p.color = env.vm.getColor(db.sourcePath, context: env.ctx);
      case DataBindTargetKind.paintOpacity:
        p.opacity = _evalDataBindNumber(db, dbIdx, env).clamp(0.0, 1.0);
      case DataBindTargetKind.strokeThickness:
        p.strokeWidth = math.max(0.0, _evalDataBindNumber(db, dbIdx, env));
      default:
        break;
    }
  }

  void _applyShaderDataBinding(
    DataBindData db,
    int dbIdx,
    _DataBindEnv env,
  ) {
    if (db.targetId >= shaderStates.length) return;
    final EvaluatedShaderState ss = shaderStates[db.targetId];
    switch (db.targetKind) {
      case DataBindTargetKind.gradientStopColor:
        _applyGradientStopColorBinding(db, ss, env.vm, env.ctx);
      case DataBindTargetKind.gradientStopPos:
        _applyGradientStopPosBinding(
            db, ss, _evalDataBindNumber(db, dbIdx, env));
      case DataBindTargetKind.shaderGradStartX:
        ss.startX = _evalDataBindNumber(db, dbIdx, env);
        ss.dirty = true;
      case DataBindTargetKind.shaderGradStartY:
        ss.startY = _evalDataBindNumber(db, dbIdx, env);
        ss.dirty = true;
      case DataBindTargetKind.shaderGradEndX:
        ss.endX = _evalDataBindNumber(db, dbIdx, env);
        ss.dirty = true;
      case DataBindTargetKind.shaderGradEndY:
        ss.endY = _evalDataBindNumber(db, dbIdx, env);
        ss.dirty = true;
      default:
        break;
    }
  }

  void _applyGradientStopColorBinding(
    DataBindData db,
    EvaluatedShaderState ss,
    ViewModelRuntime vm,
    LiveViewModelInstance? ctx,
  ) {
    final Uint32List? baseColors = animation.data.shaders[db.targetId].colors;
    final int stopIdx = db.targetSubId;
    if (baseColors == null || stopIdx < 0 || stopIdx >= baseColors.length) {
      return;
    }
    if (ss.colors == null) {
      if (ss._colorScratch == null ||
          ss._colorScratch!.length != baseColors.length) {
        ss._colorScratch = Uint32List(baseColors.length);
      }
      ss._colorScratch!.setAll(0, baseColors);
      ss.colors = ss._colorScratch;
    }
    ss.colors![stopIdx] = vm.getColor(db.sourcePath, context: ctx);
    ss.dirty = true;
  }

  void _applyGradientStopPosBinding(
    DataBindData db,
    EvaluatedShaderState ss,
    double value,
  ) {
    final Float32List? baseStops = animation.data.shaders[db.targetId].stops;
    final int stopIdx = db.targetSubId;
    if (baseStops == null || stopIdx < 0 || stopIdx >= baseStops.length) {
      return;
    }
    if (ss.stops == null) {
      if (ss._stopScratch == null ||
          ss._stopScratch!.length != baseStops.length) {
        ss._stopScratch = Float32List(baseStops.length);
      }
      ss._stopScratch!.setAll(0, baseStops);
      ss.stops = ss._stopScratch;
    }
    ss.stops![stopIdx] = value.clamp(0.0, 1.0);
    ss.dirty = true;
  }

  void _applyLayoutWidthDataBinding(
    DataBindData db,
    int dbIdx,
    _DataBindEnv env,
  ) {
    if (db.targetId >= geometryParamOverrides.length) return;
    final Float32List? params = geometryParamOverrides[db.targetId];
    if (params != null && params.length >= 4 && db.targetSubId > 0) {
      final double pct = _evalDataBindNumber(db, dbIdx, env).clamp(0.0, 100.0);
      params[2] = db.targetSubId * (pct / 100.0);
    }
  }

  void _applyNodeDataBinding(
    DataBindData db,
    int dbIdx,
    _DataBindEnv env,
  ) {
    final List<EvaluatedNodeState> states = nodeStatesByComp[env.compIdx];
    if (db.targetId >= states.length) return;
    final EvaluatedNodeState st = states[db.targetId];
    switch (db.targetKind) {
      case DataBindTargetKind.nodeScaleX:
        st.scaleX = _evalDataBindNumber(db, dbIdx, env);
      case DataBindTargetKind.nodeScaleY:
        st.scaleY = _evalDataBindNumber(db, dbIdx, env);
      case DataBindTargetKind.nodePosX:
        st.posX = _evalDataBindNumber(db, dbIdx, env);
      case DataBindTargetKind.nodePosY:
        st.posY = _evalDataBindNumber(db, dbIdx, env);
      case DataBindTargetKind.nodeOpacity:
        st.opacity = _evalDataBindNumber(db, dbIdx, env).clamp(0.0, 1.0);
      case DataBindTargetKind.nodeRotation:
        st.rotation = _evalDataBindNumber(db, dbIdx, env);
      case DataBindTargetKind.nodeVisible:
        st.visible = env.vm.evalBoolBinding(db, context: env.ctx);
      case DataBindTargetKind.soloActiveChild:
        st.soloActiveChild = env.vm.evalIntBinding(db, context: env.ctx);
      default:
        break;
    }
  }

  void _applyFollowPathDataBinding(
    DataBindData db,
    int dbIdx,
    _DataBindEnv env,
  ) {
    if (db.targetId >= animation.data.followPaths.length) return;
    final int ownerNid = animation.data.followPaths[db.targetId].ownerNodeIndex;
    final List<EvaluatedNodeState> states = nodeStatesByComp[env.compIdx];
    if (ownerNid < states.length) {
      states[ownerNid].motionPathProgress = _evalDataBindNumber(db, dbIdx, env);
    }
  }

  void _applyNestedInputDataBinding(
    DataBindData db,
    int dbIdx,
    _DataBindEnv env,
  ) {
    final ViewModelPropertyKind? pKind =
        env.vm.propertyKindAt(db.sourcePath, context: env.ctx);
    final NestedPrecompRuntime? nested =
        _nestedPrecomps[(env.compIdx, db.targetId)];
    final (int, int, int) nKey = (env.compIdx, db.targetId, db.targetSubId);
    if (pKind == ViewModelPropertyKind.trigger) {
      if (env.vm.isTriggerFired(db.sourcePath, context: env.ctx)) {
        nested?.runner.setInputByIndex(db.targetSubId, boolValue: true);
      }
      return;
    }
    if (pKind == ViewModelPropertyKind.boolean &&
        db.converterKind == DataBindConverterKind.none &&
        db.converterChain.isEmpty) {
      final bool bv = env.vm.evalBoolBinding(db, context: env.ctx);
      _nestedInputOverrides[nKey] = (numVal: null, boolVal: bv);
      nested?.runner.setInputByIndex(db.targetSubId, boolValue: bv);
      return;
    }
    final double nv = _evalDataBindNumber(db, dbIdx, env);
    final bool bv = nv != 0.0;
    _nestedInputOverrides[nKey] = (numVal: nv, boolVal: bv);
    nested?.runner.setInputByIndex(
      db.targetSubId,
      numberValue: nv,
      boolValue: bv,
    );
  }

  void _applyVmWritebackDataBinding(
    DataBindData db,
    int dbIdx,
    _DataBindEnv env,
  ) {
    final double? val;
    if (db.targetKind == DataBindTargetKind.vmNumber) {
      val = _evalDataBindNumber(db, dbIdx, env);
    } else {
      final List<EvaluatedNodeState> states = nodeStatesByComp[env.compIdx];
      if (db.targetSubId >= states.length) return;
      val = db.targetKind == DataBindTargetKind.vmNodePosX
          ? states[db.targetSubId].posX
          : states[db.targetSubId].posY;
    }
    env.vm.setNumber(
      <int>[db.targetId >> 8, db.targetId & 0xFF],
      val,
      context: env.ctx,
    );
  }

  /// Measures live deformed world arc lengths for `DataBindTargetKind.vmPathLength`
  /// bindings after `_evaluateSkins()` and writes them into the ViewModel.
  void _applyVmPathLengthBindings(int compIdx) {
    final ViewModelRuntime? vm = viewModelRuntime;
    final List<DataBindData> dbs = animation.data.dataBindings;
    if (vm == null || !_hasVmPathLengthBinding(dbs, compIdx)) return;

    final ({Float64List worlds, Uint8List done})? buffers =
        _ensureSkinWorldBuffers(compIdx);
    _skinShapeNodeByGeomId ??= <int, int>{
      for (final GeometrySkinData s in animation.data.skins)
        s.geometryId: s.shapeNodeIndex,
    };
    final LiveViewModelInstance? ctx =
        vmContext ?? vm.defaultInstanceForComposition(compIdx);
    for (final DataBindData db in dbs) {
      if (db.compositionIndex != compIdx ||
          db.targetKind != DataBindTargetKind.vmPathLength) {
        continue;
      }
      final double totalLen =
          _measureDeformedWorldPathLength(compIdx, db.targetSubId, buffers);
      if (totalLen > 1e-3) {
        vm.setNumber(
          <int>[db.targetId >> 8, db.targetId & 0xFF],
          totalLen,
          context: ctx,
        );
      }
    }
  }

  double _measureDeformedWorldPathLength(
    int compIdx,
    int gid,
    ({Float64List worlds, Uint8List done})? buffers,
  ) {
    if (gid == kNoResourceId || gid >= animation.data.geometries.length) {
      return 0.0;
    }
    final GeometryData geom = animation.data.geometries[gid];
    final Uint8List? verbs = geom.verbs;
    final Float32List? coords = geometryCoordOverrides[gid] ?? geom.coordinates;
    if (verbs == null || coords == null || verbs.isEmpty) return 0.0;

    final int? shapeNid = _skinShapeNodeByGeomId![gid];
    final _Mat2D mat = (shapeNid != null && buffers != null)
        ? _worldMatForNode(compIdx, shapeNid, buffers.worlds, buffers.done)
        : _kIdentityMat2D;

    double totalLen = 0.0;
    double px = 0.0, py = 0.0;
    _visitWorldPath(verbs, coords, mat, (double x, double y, bool isMove) {
      if (!isMove) {
        totalLen += math.sqrt((x - px) * (x - px) + (y - py) * (y - py));
      }
      px = x;
      py = y;
    });
    return totalLen;
  }

  double? _defaultNestedInputNumber(
    int compIdx,
    int precompNodeIdx,
    int inputIdx,
  ) {
    final VectorAnimationData data = animation.data;
    for (final NestedStateMachineData nsm in data.nestedStateMachines) {
      if (nsm.compositionIndex != compIdx ||
          nsm.precompNodeIndex != precompNodeIdx) {
        continue;
      }
      for (final NestedInputInitData init in nsm.initialInputs) {
        if (init.inputIndex == inputIdx) return init.numberValue;
      }
      if (nsm.targetStateMachineIndex < data.stateMachines.length) {
        final StateMachineData smData =
            data.stateMachines[nsm.targetStateMachineIndex];
        if (inputIdx >= 0 && inputIdx < smData.inputs.length) {
          return smData.inputs[inputIdx].defaultNumber;
        }
      }
    }
    return null;
  }
}

bool _hasVmPathLengthBinding(List<DataBindData> dbs, int compIdx) {
  for (final DataBindData db in dbs) {
    if (db.compositionIndex == compIdx &&
        db.targetKind == DataBindTargetKind.vmPathLength) {
      return true;
    }
  }
  return false;
}
