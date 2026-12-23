// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'codec.dart';

void _writeViewModelsSection(
  AnimationWriteBuffer out,
  VectorAnimationData data,
) {
  final bool hasViewModelData = data.viewModels.isNotEmpty ||
      data.viewModelEnums.isNotEmpty ||
      data.viewModelInstances.isNotEmpty ||
      data.dataBindings.isNotEmpty ||
      data.artboardLists.isNotEmpty ||
      data.vmTransitionConditions.isNotEmpty ||
      data.vmListenerActions.isNotEmpty;
  if (!hasViewModelData) return;

  out.putUint8(SectionTag.viewModels);
  out.putVarUint(data.viewModelEnums.length);
  for (final ViewModelEnumData en in data.viewModelEnums) {
    out.putUint16(en.nameId);
    _writeUint16IntList(out, en.valueNameIds);
  }
  _writeViewModelDefs(out, data.viewModels);
  _writeViewModelInstances(out, data.viewModelInstances);
  _writeUint16IntList(out, data.compositionViewModelIds);
  _writeDataBindings(out, data.dataBindings);
  out.putVarUint(data.artboardLists.length);
  for (final ArtboardListData al in data.artboardLists) {
    out
      ..putVarUint(al.compositionIndex)
      ..putVarUint(al.hostNodeIndex)
      ..putVarUint(al.itemCompositionIndex)
      ..putVarUint(al.maxItems);
    _writeUint16List(out, al.sourcePath);
  }
  _writeVmTransitionConditions(out, data.vmTransitionConditions);
  _writeVmListenerActions(out, data.vmListenerActions);
}

void _writeViewModelDefs(
  AnimationWriteBuffer out,
  List<ViewModelDefData> viewModels,
) {
  out.putVarUint(viewModels.length);
  for (final ViewModelDefData vm in viewModels) {
    final bool hasDefInst = vm.defaultInstanceId > 0;
    out
      ..putUint16(vm.nameId)
      ..putVarUint(vm.properties.length | (hasDefInst ? 0x40000000 : 0));
    if (hasDefInst) {
      out.putVarUint(vm.defaultInstanceId);
    }
    for (final ViewModelPropertyData prop in vm.properties) {
      out
        ..putUint16(prop.nameId)
        ..putUint8(prop.kind.index)
        ..putUint16(prop.refIndex);
    }
  }
}

void _writeViewModelInstances(
  AnimationWriteBuffer out,
  List<ViewModelInstanceData> instances,
) {
  out.putVarUint(instances.length);
  for (final ViewModelInstanceData inst in instances) {
    out
      ..putUint16(inst.nameId)
      ..putVarUint(inst.viewModelIndex)
      ..putVarUint(inst.values.length);
    for (final ViewModelInstanceValueData v in inst.values) {
      final bool hasList = v.listItemInstanceIndices.isNotEmpty;
      out
        ..putVarUint(v.propertyIndex | (hasList ? 0x40000000 : 0))
        ..putFloat32(v.numberValue)
        ..putUint32(v.intValue)
        ..putUint16(v.stringValueId);
      if (hasList) {
        out.putVarUint(v.listItemInstanceIndices.length);
        for (final int itemInstIdx in v.listItemInstanceIndices) {
          out.putVarUint(itemInstIdx);
        }
      }
    }
  }
}

void _writeDataBindings(
  AnimationWriteBuffer out,
  List<DataBindData> dataBindings,
) {
  out.putVarUint(dataBindings.length);
  for (final DataBindData db in dataBindings) {
    final bool hasChain = db.converterChain.isNotEmpty;
    out
      ..putVarUint(db.compositionIndex)
      ..putUint8(db.targetKind.index)
      ..putVarUint(db.targetId)
      ..putUint16(db.targetSubId);
    _writeUint16List(out, db.sourcePath);
    out
      ..putUint8(db.converterKind.index | (hasChain ? 0x80 : 0))
      ..putFloat32(db.converterParam);
    if (hasChain) {
      out.putVarUint(db.converterChain.length);
      for (final DataConverterStepData step in db.converterChain) {
        out
          ..putUint8(step.kind.index)
          ..putVarUint(step.flags)
          ..putFloat32(step.p0)
          ..putFloat32(step.p1)
          ..putFloat32(step.p2)
          ..putFloat32(step.p3)
          ..putFloat32(step.p4);
      }
    }
  }
}

void _writeVmTransitionConditions(
  AnimationWriteBuffer out,
  List<VmTransitionConditionData> conditions,
) {
  out.putVarUint(conditions.length);
  for (final VmTransitionConditionData vc in conditions) {
    final Uint16List? rhsPath = vc.rhsSourcePath;
    final bool hasRhsPath = rhsPath != null && rhsPath.isNotEmpty;
    final bool hasCmpStr = vc.compareStringId != kNoResourceId;
    final int condFlags = (vc.compareToListIndex ? 0x01 : 0) |
        (hasRhsPath ? 0x02 : 0) |
        (hasCmpStr ? 0x04 : 0);
    out
      ..putVarUint(vc.stateMachineIndex)
      ..putVarUint(vc.layerIndex)
      ..putVarUint(vc.transitionIndex)
      ..putUint8(vc.kind.index)
      ..putUint8(vc.op.index)
      ..putFloat32(vc.compareValue)
      ..putUint32(vc.compareInt)
      ..putUint8(condFlags);
    _writeUint16List(out, vc.sourcePath);
    if (hasRhsPath) {
      _writeUint16List(out, rhsPath);
    }
    if (hasCmpStr) {
      out.putUint16(vc.compareStringId);
    }
  }
}

void _writeVmListenerActions(
  AnimationWriteBuffer out,
  List<VmListenerActionData> actions,
) {
  out.putVarUint(actions.length);
  for (final VmListenerActionData va in actions) {
    out
      ..putUint8(va.triggerKind.index)
      ..putUint8(va.op.index)
      ..putVarUint(va.stateMachineIndex)
      ..putUint16(va.targetNodeIndex)
      ..putUint8(va.pointerEvent.index)
      ..putUint16(va.animationIndex)
      ..putFloat32(va.eventFrame)
      ..putUint16(va.stringValueId)
      ..putFloat32(va.numberValue)
      ..putUint32(va.intValue);
    _writeUint16List(out, va.targetPath);
    final Uint16List? vp = va.valuePath;
    if (vp != null) {
      _writeUint16List(out, vp);
    } else {
      out.putVarUint(0);
    }
  }
}

({
  List<ViewModelEnumData> viewModelEnums,
  List<ViewModelDefData> viewModels,
  List<ViewModelInstanceData> viewModelInstances,
  List<int> compositionViewModelIds,
  List<DataBindData> dataBindings,
  List<ArtboardListData> artboardLists,
  List<VmTransitionConditionData> vmTransitionConditions,
  List<VmListenerActionData> vmListenerActions,
}) _readViewModelsSection(AnimationReadBuffer buf) {
  final int enumCount = buf.getVarUint();
  buf.requireCount(enumCount, minBytesPerItem: 3);
  final List<ViewModelEnumData> viewModelEnums =
      List<ViewModelEnumData>.generate(
    enumCount,
    (_) => ViewModelEnumData(
      nameId: buf.getUint16(),
      valueNameIds: _readUint16IntList(buf),
    ),
  );
  final List<ViewModelDefData> viewModels = _readViewModelDefs(buf);
  final List<ViewModelInstanceData> viewModelInstances =
      _readViewModelInstances(buf);
  final List<int> compositionViewModelIds = _readUint16IntList(buf);
  final List<DataBindData> dataBindings = _readDataBindings(buf);
  final int alCount = buf.getVarUint();
  buf.requireCount(alCount, minBytesPerItem: 5);
  final List<ArtboardListData> artboardLists = List<ArtboardListData>.generate(
    alCount,
    (_) => ArtboardListData(
      compositionIndex: buf.getVarUint(),
      hostNodeIndex: buf.getVarUint(),
      itemCompositionIndex: buf.getVarUint(),
      maxItems: buf.getVarUint(),
      sourcePath: _readUint16List(buf),
    ),
  );
  final List<VmTransitionConditionData> vmTransitionConditions =
      _readVmTransitionConditions(buf);
  final List<VmListenerActionData> vmListenerActions =
      _readVmListenerActions(buf);
  return (
    viewModelEnums: viewModelEnums,
    viewModels: viewModels,
    viewModelInstances: viewModelInstances,
    compositionViewModelIds: compositionViewModelIds,
    dataBindings: dataBindings,
    artboardLists: artboardLists,
    vmTransitionConditions: vmTransitionConditions,
    vmListenerActions: vmListenerActions,
  );
}

List<ViewModelDefData> _readViewModelDefs(AnimationReadBuffer buf) {
  final int vmCount = buf.getVarUint();
  buf.requireCount(vmCount, minBytesPerItem: 3);
  return List<ViewModelDefData>.generate(vmCount, (_) {
    final int nameId = buf.getUint16();
    final int rawPropCount = buf.getVarUint();
    final bool hasDefInst = (rawPropCount & 0x40000000) != 0;
    final int propCount = rawPropCount & ~0x40000000;
    final int defInstId = hasDefInst ? buf.getVarUint() : 0;
    buf.requireCount(propCount, minBytesPerItem: 5);
    final List<ViewModelPropertyData> props =
        List<ViewModelPropertyData>.generate(
      propCount,
      (_) => ViewModelPropertyData(
        nameId: buf.getUint16(),
        kind: _readEnum(
          buf,
          ViewModelPropertyKind.values,
          'ViewModelPropertyKind',
        ),
        refIndex: buf.getUint16(),
      ),
    );
    return ViewModelDefData(
      nameId: nameId,
      properties: props,
      defaultInstanceId: defInstId,
    );
  });
}

List<ViewModelInstanceData> _readViewModelInstances(AnimationReadBuffer buf) {
  final int instCount = buf.getVarUint();
  buf.requireCount(instCount, minBytesPerItem: 4);
  return List<ViewModelInstanceData>.generate(instCount, (_) {
    final int nameId = buf.getUint16();
    final int vmIndex = buf.getVarUint();
    final int valCount = buf.getVarUint();
    buf.requireCount(valCount, minBytesPerItem: 11);
    final List<ViewModelInstanceValueData> vals =
        List<ViewModelInstanceValueData>.generate(valCount, (_) {
      final int rawPropIdx = buf.getVarUint();
      final bool hasList = (rawPropIdx & 0x40000000) != 0;
      final int propIdx = rawPropIdx & ~0x40000000;
      final double numVal = buf.getFloat32();
      final int intVal = buf.getUint32();
      final int strId = buf.getUint16();
      List<int> listItems = const <int>[];
      if (hasList) {
        final int listCount = buf.getVarUint();
        buf.requireCount(listCount, minBytesPerItem: 1);
        listItems = List<int>.generate(listCount, (_) => buf.getVarUint());
      }
      return ViewModelInstanceValueData(
        propertyIndex: propIdx,
        numberValue: numVal,
        intValue: intVal,
        stringValueId: strId,
        listItemInstanceIndices: listItems,
      );
    });
    return ViewModelInstanceData(
      nameId: nameId,
      viewModelIndex: vmIndex,
      values: vals,
    );
  });
}

List<DataBindData> _readDataBindings(AnimationReadBuffer buf) {
  final int dbCount = buf.getVarUint();
  buf.requireCount(dbCount, minBytesPerItem: 11);
  return List<DataBindData>.generate(dbCount, (_) {
    final int compIdx = buf.getVarUint();
    final DataBindTargetKind tKind =
        _readEnum(buf, DataBindTargetKind.values, 'DataBindTargetKind');
    final int tId = buf.getVarUint();
    final int tSubId = buf.getUint16();
    final Uint16List path = _readUint16List(buf);
    final int rawCKind = buf.getUint8();
    final DataBindConverterKind cKind = _enumAt(
      rawCKind & 0x7F,
      DataBindConverterKind.values,
      'DataBindConverterKind',
    );
    final double cParam = buf.getFloat32();
    List<DataConverterStepData> chain = const <DataConverterStepData>[];
    if ((rawCKind & 0x80) != 0) {
      final int stepCount = buf.getVarUint();
      buf.requireCount(stepCount, minBytesPerItem: 22);
      chain = List<DataConverterStepData>.generate(
        stepCount,
        (_) => DataConverterStepData(
          kind: _readEnum(
            buf,
            DataConverterStepKind.values,
            'DataConverterStepKind',
          ),
          flags: buf.getVarUint(),
          p0: buf.getFloat32(),
          p1: buf.getFloat32(),
          p2: buf.getFloat32(),
          p3: buf.getFloat32(),
          p4: buf.getFloat32(),
        ),
      );
    }
    return DataBindData(
      compositionIndex: compIdx,
      targetKind: tKind,
      targetId: tId,
      targetSubId: tSubId,
      sourcePath: path,
      converterKind: cKind,
      converterParam: cParam,
      converterChain: chain,
    );
  });
}

List<VmTransitionConditionData> _readVmTransitionConditions(
  AnimationReadBuffer buf,
) {
  final int vcCount = buf.getVarUint();
  buf.requireCount(vcCount, minBytesPerItem: 15);
  return List<VmTransitionConditionData>.generate(vcCount, (_) {
    final int smIdx = buf.getVarUint();
    final int layerIdx = buf.getVarUint();
    final int trIdx = buf.getVarUint();
    final VmConditionKind kind =
        _readEnum(buf, VmConditionKind.values, 'VmConditionKind');
    final ConditionOp op = _readEnum(buf, ConditionOp.values, 'ConditionOp');
    final double cmpVal = buf.getFloat32();
    final int cmpInt = buf.getUint32();
    final int condFlags = buf.getUint8();
    final Uint16List path = _readUint16List(buf);
    final Uint16List? rhsPath =
        (condFlags & 0x02) != 0 ? _readUint16List(buf) : null;
    final int cmpStrId =
        (condFlags & 0x04) != 0 ? buf.getUint16() : kNoResourceId;
    return VmTransitionConditionData(
      stateMachineIndex: smIdx,
      layerIndex: layerIdx,
      transitionIndex: trIdx,
      kind: kind,
      op: op,
      compareValue: cmpVal,
      compareInt: cmpInt,
      compareToListIndex: (condFlags & 0x01) != 0,
      sourcePath: path,
      rhsSourcePath: rhsPath,
      compareStringId: cmpStrId,
    );
  });
}

List<VmListenerActionData> _readVmListenerActions(AnimationReadBuffer buf) {
  final int vaCount = buf.getVarUint();
  buf.requireCount(vaCount, minBytesPerItem: 24);
  return List<VmListenerActionData>.generate(
    vaCount,
    (_) => VmListenerActionData(
      triggerKind:
          _readEnum(buf, VmActionTriggerKind.values, 'VmActionTriggerKind'),
      op: _readEnum(buf, VmActionOp.values, 'VmActionOp'),
      stateMachineIndex: buf.getVarUint(),
      targetNodeIndex: buf.getUint16(),
      pointerEvent:
          _readEnum(buf, PointerListenerEvent.values, 'PointerListenerEvent'),
      animationIndex: buf.getUint16(),
      eventFrame: buf.getFloat32(),
      stringValueId: buf.getUint16(),
      numberValue: buf.getFloat32(),
      intValue: buf.getUint32(),
      targetPath: _readUint16List(buf),
      valuePath: _readOptionalUint16List(buf),
    ),
  );
}

void _writeNestedStateMachinesSection(
  AnimationWriteBuffer out,
  List<NestedStateMachineData> nestedStateMachines,
) {
  if (nestedStateMachines.isEmpty) return;
  out
    ..putUint8(SectionTag.nestedStateMachines)
    ..putVarUint(nestedStateMachines.length);
  for (final NestedStateMachineData nsm in nestedStateMachines) {
    _writeNestedStateMachine(out, nsm);
  }
}

void _writeNestedStateMachine(
  AnimationWriteBuffer out,
  NestedStateMachineData nsm,
) {
  out
    ..putVarUint(nsm.compositionIndex)
    ..putVarUint(nsm.precompNodeIndex)
    ..putVarUint(nsm.targetStateMachineIndex);
  final Uint16List? bp = nsm.boundVmPath;
  final int bpLen = bp?.length ?? 0;
  final bool hasSpeed = (nsm.speed - 1.0).abs() > 1e-5;
  final int speedBit = hasSpeed ? 0x40 : 0;
  if (bpLen < 64) {
    out.putVarUint(bpLen | speedBit);
  } else {
    out
      ..putVarUint(0x80 | speedBit)
      ..putVarUint(bpLen);
  }
  if (bp != null) {
    for (int i = 0; i < bp.length; i++) {
      out.putUint16(bp[i]);
    }
  }
  if (hasSpeed) {
    out.putFloat32(nsm.speed);
  }
  out.putVarUint(nsm.initialInputs.length);
  for (final NestedInputInitData init in nsm.initialInputs) {
    out
      ..putVarUint(init.inputIndex)
      ..putFloat32(init.numberValue)
      ..putBool(init.boolValue);
  }
}

List<NestedStateMachineData> _readNestedStateMachinesSection(
  AnimationReadBuffer buf,
) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 5);
  return List<NestedStateMachineData>.generate(count, (_) {
    final int compIdx = buf.getVarUint();
    final int precompNid = buf.getVarUint();
    final int targetSm = buf.getVarUint();
    final int bpHeader = buf.getVarUint();
    final bool hasSpeed = (bpHeader & 0x40) != 0;
    final int bpLen =
        (bpHeader & 0x80) != 0 ? buf.getVarUint() : (bpHeader & 0x3F);
    buf.requireCount(bpLen, minBytesPerItem: 2);
    Uint16List? bp;
    if (bpLen > 0) {
      bp = Uint16List(bpLen);
      for (int i = 0; i < bpLen; i++) {
        bp[i] = buf.getUint16();
      }
    }
    final double speed = hasSpeed ? buf.getFloat32() : 1.0;
    final int initCount = buf.getVarUint();
    buf.requireCount(initCount, minBytesPerItem: 6);
    final List<NestedInputInitData> inits = List<NestedInputInitData>.generate(
      initCount,
      (_) => NestedInputInitData(
        inputIndex: buf.getVarUint(),
        numberValue: buf.getFloat32(),
        boolValue: buf.getBool(),
      ),
    );
    return NestedStateMachineData(
      compositionIndex: compIdx,
      precompNodeIndex: precompNid,
      targetStateMachineIndex: targetSm,
      boundVmPath: bp,
      initialInputs: inits,
      speed: speed,
    );
  });
}

void _writeFollowPathsSection(
  AnimationWriteBuffer out,
  List<FollowPathConstraintData> followPaths,
) {
  if (followPaths.isEmpty) return;
  out
    ..putUint8(SectionTag.followPaths)
    ..putVarUint(followPaths.length);
  for (final FollowPathConstraintData fp in followPaths) {
    final int flagsByte = (fp.orient ? 1 : 0) | (fp.offset ? 2 : 0);
    out
      ..putVarUint(fp.compositionIndex)
      ..putVarUint(fp.ownerNodeIndex)
      ..putVarUint(fp.pathGeometryId)
      ..putVarUint(fp.pathShapeNodeIndex)
      ..putFloat32(fp.defaultDistance)
      ..putFloat32(fp.strength)
      ..putUint8(flagsByte);
  }
}

List<FollowPathConstraintData> _readFollowPathsSection(
  AnimationReadBuffer buf,
) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 13);
  return List<FollowPathConstraintData>.generate(count, (_) {
    final int compIdx = buf.getVarUint();
    final int ownerNid = buf.getVarUint();
    final int pathGid = buf.getVarUint();
    final int pathShapeNid = buf.getVarUint();
    final double defaultDist = buf.getFloat32();
    final double strength = buf.getFloat32();
    final int flagsByte = buf.getUint8();
    return FollowPathConstraintData(
      compositionIndex: compIdx,
      ownerNodeIndex: ownerNid,
      pathGeometryId: pathGid,
      pathShapeNodeIndex: pathShapeNid,
      defaultDistance: defaultDist,
      strength: strength,
      orient: (flagsByte & 1) != 0,
      offset: (flagsByte & 2) != 0,
    );
  });
}

void _writeLiveConstraintsSection(
  AnimationWriteBuffer out,
  List<LiveConstraintData> liveConstraints,
) {
  if (liveConstraints.isEmpty) return;
  out
    ..putUint8(SectionTag.liveConstraints)
    ..putVarUint(liveConstraints.length);
  for (final LiveConstraintData lc in liveConstraints) {
    _writeLiveConstraint(out, lc);
  }
}

void _writeLiveConstraint(AnimationWriteBuffer out, LiveConstraintData lc) {
  final bool hasClamp = lc.clampFlags != 0;
  final int wireFlags = (lc.flags & 0x7F) | (hasClamp ? 0x80 : 0);
  out
    ..putUint8(lc.kind.index)
    ..putVarUint(lc.compositionIndex)
    ..putVarUint(lc.ownerNodeIndex)
    ..putVarUint(lc.targetNodeIndex)
    ..putUint16(lc.secondaryNodeIndex)
    ..putUint8(wireFlags)
    ..putFloat32(lc.param0)
    ..putFloat32(lc.param1)
    ..putFloat32(lc.param2)
    ..putFloat32(lc.param3);
  if (!hasClamp) return;
  out.putUint8(lc.clampFlags);
  if ((lc.clampFlags & 1) != 0) out.putFloat32(lc.minX);
  if ((lc.clampFlags & 2) != 0) out.putFloat32(lc.maxX);
  if ((lc.clampFlags & 4) != 0) out.putFloat32(lc.minY);
  if ((lc.clampFlags & 8) != 0) out.putFloat32(lc.maxY);
}

List<LiveConstraintData> _readLiveConstraintsSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 23);
  return List<LiveConstraintData>.generate(
    count,
    (_) => _readLiveConstraint(buf),
  );
}

LiveConstraintData _readLiveConstraint(AnimationReadBuffer buf) {
  final LiveConstraintKind kind =
      _readEnum(buf, LiveConstraintKind.values, 'LiveConstraintKind');
  final int compIdx = buf.getVarUint();
  final int ownerNid = buf.getVarUint();
  final int targetNid = buf.getVarUint();
  final int secNid = buf.getUint16();
  final int rawFlags = buf.getUint8();
  final double param0 = buf.getFloat32();
  final double param1 = buf.getFloat32();
  final double param2 = buf.getFloat32();
  final double param3 = buf.getFloat32();
  int clampFlags = 0;
  double minX = 0.0;
  double maxX = 0.0;
  double minY = 0.0;
  double maxY = 0.0;
  if ((rawFlags & 0x80) != 0) {
    clampFlags = buf.getUint8();
    if ((clampFlags & 1) != 0) minX = buf.getFloat32();
    if ((clampFlags & 2) != 0) maxX = buf.getFloat32();
    if ((clampFlags & 4) != 0) minY = buf.getFloat32();
    if ((clampFlags & 8) != 0) maxY = buf.getFloat32();
  }
  return LiveConstraintData(
    kind: kind,
    compositionIndex: compIdx,
    ownerNodeIndex: ownerNid,
    targetNodeIndex: targetNid,
    secondaryNodeIndex: secNid,
    flags: rawFlags & 0x7F,
    param0: param0,
    param1: param1,
    param2: param2,
    param3: param3,
    clampFlags: clampFlags,
    minX: minX,
    maxX: maxX,
    minY: minY,
    maxY: maxY,
  );
}

void _writeLiveFlexLayoutsSection(
  AnimationWriteBuffer out,
  List<LiveFlexNodeData> liveFlexNodes,
) {
  if (liveFlexNodes.isEmpty) return;
  out
    ..putUint8(SectionTag.liveFlexLayouts)
    ..putVarUint(liveFlexNodes.length);
  for (final LiveFlexNodeData lf in liveFlexNodes) {
    _writeLiveFlexNode(out, lf);
  }
}

void _writeLiveFlexNode(AnimationWriteBuffer out, LiveFlexNodeData lf) {
  final int packed0 = (lf.direction & 0x3) |
      ((lf.wrap & 0x3) << 2) |
      ((lf.hAlign & 0x3) << 4) |
      ((lf.vAlign & 0x3) << 6) |
      ((lf.justifyMode & 0x3) << 8) |
      ((lf.widthScaleType & 0x3) << 10) |
      ((lf.heightScaleType & 0x3) << 12) |
      (lf.isAbsolute ? (1 << 14) : 0) |
      (lf.clipToBounds ? (1 << 15) : 0);
  final bool hasExtras = lf.textNodeIndex >= 0 ||
      lf.posEdgeUnits != 0 ||
      lf.posLeft != 0.0 ||
      lf.posRight != 0.0 ||
      lf.posTop != 0.0 ||
      lf.posBottom != 0.0;
  final int packed1 = (lf.widthUnit & 0x3) |
      ((lf.heightUnit & 0x3) << 2) |
      ((lf.alignSelf & 0x7) << 4) |
      (hasExtras ? 0x80 : 0);
  final List<double> metrics = <double>[
    lf.baseWidth,
    lf.baseHeight,
    lf.maxWidth,
    lf.maxHeight,
    lf.padLeft,
    lf.padRight,
    lf.padTop,
    lf.padBottom,
    lf.marginLeft,
    lf.marginRight,
    lf.marginTop,
    lf.marginBottom,
    lf.gapH,
    lf.gapV,
    lf.flexGrow,
    lf.flexShrink,
  ];
  int mask = 0;
  for (int i = 0; i < metrics.length; i++) {
    if (metrics[i] != 0.0) mask |= 1 << i;
  }
  out
    ..putVarUint(lf.compositionIndex)
    ..putVarUint(lf.nodeIndex)
    ..putVarUint(lf.parentFlexIndex < 0 ? 0 : lf.parentFlexIndex + 1)
    ..putVarUint(
      lf.rectGeometryIndex == kNoResourceId ? 0 : lf.rectGeometryIndex + 1,
    )
    ..putUint16(packed0)
    ..putUint8(packed1)
    ..putUint16(mask);
  for (int i = 0; i < metrics.length; i++) {
    if ((mask & (1 << i)) != 0) out.putFloat32(metrics[i]);
  }
  if (hasExtras) {
    _writeLiveFlexExtras(out, lf);
  }
}

void _writeLiveFlexExtras(AnimationWriteBuffer out, LiveFlexNodeData lf) {
  final List<double> edgePos = <double>[
    lf.posLeft,
    lf.posRight,
    lf.posTop,
    lf.posBottom,
  ];
  int extMask = 0;
  if (lf.textNodeIndex >= 0) extMask |= 1 << 0;
  if (lf.posEdgeUnits != 0) extMask |= 1 << 1;
  for (int i = 0; i < edgePos.length; i++) {
    if (edgePos[i] != 0.0) extMask |= 1 << (i + 2);
  }
  out.putUint8(extMask);
  if ((extMask & (1 << 0)) != 0) out.putVarUint(lf.textNodeIndex);
  if ((extMask & (1 << 1)) != 0) out.putUint8(lf.posEdgeUnits);
  for (int i = 0; i < edgePos.length; i++) {
    if ((extMask & (1 << (i + 2))) != 0) out.putFloat32(edgePos[i]);
  }
}

List<LiveFlexNodeData> _readLiveFlexLayoutsSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 9);
  return List<LiveFlexNodeData>.generate(count, (_) => _readLiveFlexNode(buf));
}

LiveFlexNodeData _readLiveFlexNode(AnimationReadBuffer buf) {
  final int compIdx = buf.getVarUint();
  final int nodeIdx = buf.getVarUint();
  final int rawParent = buf.getVarUint();
  final int rawRectGeom = buf.getVarUint();
  final int packed0 = buf.getUint16();
  final int packed1 = buf.getUint8();
  final int mask = buf.getUint16();
  final Float32List m = Float32List(16);
  for (int i = 0; i < 16; i++) {
    if ((mask & (1 << i)) != 0) m[i] = buf.getFloat32();
  }
  int textNodeIndex = -1;
  int posEdgeUnits = 0;
  final Float32List edgePos = Float32List(4);
  if ((packed1 & 0x80) != 0) {
    final int extMask = buf.getUint8();
    if ((extMask & (1 << 0)) != 0) textNodeIndex = buf.getVarUint();
    if ((extMask & (1 << 1)) != 0) posEdgeUnits = buf.getUint8();
    for (int i = 0; i < 4; i++) {
      if ((extMask & (1 << (i + 2))) != 0) edgePos[i] = buf.getFloat32();
    }
  }
  return LiveFlexNodeData(
    compositionIndex: compIdx,
    nodeIndex: nodeIdx,
    parentFlexIndex: rawParent == 0 ? -1 : rawParent - 1,
    rectGeometryIndex: rawRectGeom == 0 ? kNoResourceId : rawRectGeom - 1,
    direction: packed0 & 0x3,
    wrap: (packed0 >>> 2) & 0x3,
    hAlign: (packed0 >>> 4) & 0x3,
    vAlign: (packed0 >>> 6) & 0x3,
    justifyMode: (packed0 >>> 8) & 0x3,
    widthScaleType: (packed0 >>> 10) & 0x3,
    heightScaleType: (packed0 >>> 12) & 0x3,
    isAbsolute: (packed0 & (1 << 14)) != 0,
    clipToBounds: (packed0 & (1 << 15)) != 0,
    widthUnit: packed1 & 0x3,
    heightUnit: (packed1 >>> 2) & 0x3,
    alignSelf: (packed1 >>> 4) & 0x7,
    baseWidth: m[0],
    baseHeight: m[1],
    maxWidth: m[2],
    maxHeight: m[3],
    padLeft: m[4],
    padRight: m[5],
    padTop: m[6],
    padBottom: m[7],
    marginLeft: m[8],
    marginRight: m[9],
    marginTop: m[10],
    marginBottom: m[11],
    gapH: m[12],
    gapV: m[13],
    flexGrow: m[14],
    flexShrink: m[15],
    textNodeIndex: textNodeIndex,
    posEdgeUnits: posEdgeUnits,
    posLeft: edgePos[0],
    posRight: edgePos[1],
    posTop: edgePos[2],
    posBottom: edgePos[3],
  );
}
