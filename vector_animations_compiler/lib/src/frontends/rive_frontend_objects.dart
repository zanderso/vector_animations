// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'rive_frontend.dart';

typedef _LiveNestedSmSpec = (
  int parentCompIdx,
  int precompNodeId,
  int targetCompIdx,
  int nestedSmLocalIdx,
  List<int>? boundVmPath,
  List<NestedInputInitData> initialInputs,
  double speed,
);

typedef _LiveNestedSimpleSpec = (
  int parentCompIdx,
  int precompNodeId,
  int targetCompIdx,
  int localAnimIdx,
  double speed,
  bool isPlaying,
);

typedef _NestedRemapSpec = (
  int parentCompIdx,
  int precompNodeId,
  int targetCompIdx,
  int localAnimIdx,
);

typedef _PendingVmListItem = (
  IrViewModelInstanceValue listVal,
  int vmId,
  int localInstIdx,
);

typedef _ParsedRiveStream = ({
  List<List<_RivObject>> artboardGroups,
  List<_RiveConverterInfo> converters,
  Map<int, int> imageIdByRiveAssetId,
  Map<int, (double w, double h)> imageDeclaredSizeByDocIdx,
  Map<int, String> fontNameByRiveAssetId,
  Map<int, _TtfMetrics> fontMetricsByRiveAssetId,
  Map<int, int> audioIdByRiveAssetId,
  Map<int, double> audioVolumeByDocIdx,
  Map<int, Uint8List> scriptBytesByRiveAssetId,
});

int _findArtboardSceneEnd(List<_RivObject> abObjs) {
  for (int i = 1; i < abObjs.length; i++) {
    final int tk = abObjs[i].typeKey;
    if (tk == RiveTypeKey.linearAnimation || tk == RiveTypeKey.stateMachine) {
      return i;
    }
  }
  return abObjs.length;
}

_RiveConverterInfo _buildRiveConverterInfo(_RivObject obj) {
  final int? opType = obj.props.containsKey(683)
      ? obj.u32(683, 0)
      : switch (obj.typeKey) {
          500 => 0,
          514 || 515 => 2,
          _ => null,
        };
  final double defaultOpVal = (opType == 0 || opType == 1) ? 0.0 : 1.0;
  return _RiveConverterInfo(
    typeKey: obj.typeKey,
    name: obj.str(662),
    scaleParam: obj.flt(681, defaultOpVal),
    opType: opType,
    listVmIdx: obj.u32(816, 0),
    rangeMinIn: obj.flt(716, 0.0),
    rangeMaxIn: obj.flt(717, 100.0),
    hasExplicitRangeMaxIn: obj.props.containsKey(717),
    rangeMinOut: obj.flt(718, 0.0),
    rangeMaxOut: obj.flt(719, 1.0),
    rangeFlags: obj.u32(720, 0),
    toStringFlags: obj.u32(672, 0),
    toStringDecimals: obj.u32(673, 0),
    toStringColorFormat: obj.str(674),
    interpDuration: obj.typeKey == 534 ? obj.flt(756, 0.0) : 0.0,
    interpId: obj.typeKey == 534 ? obj.u32(757, -1) : -1,
  );
}

_RiveConverterInfo _withGroupChildren(
  _RiveConverterInfo c,
  List<int> childIds,
) =>
    _RiveConverterInfo(
      typeKey: c.typeKey,
      name: c.name,
      scaleParam: c.scaleParam,
      opType: c.opType,
      listVmIdx: c.listVmIdx,
      rangeMinIn: c.rangeMinIn,
      rangeMaxIn: c.rangeMaxIn,
      hasExplicitRangeMaxIn: c.hasExplicitRangeMaxIn,
      rangeMinOut: c.rangeMinOut,
      rangeMaxOut: c.rangeMaxOut,
      rangeFlags: c.rangeFlags,
      toStringFlags: c.toStringFlags,
      toStringDecimals: c.toStringDecimals,
      toStringColorFormat: c.toStringColorFormat,
      interpDuration: c.interpDuration,
      interpId: c.interpId,
      interpEasing: c.interpEasing,
      interpElasticDir: c.interpElasticDir,
      interpP1: c.interpP1,
      interpP2: c.interpP2,
      interpP3: c.interpP3,
      interpP4: c.interpP4,
      childConverterIds: List<int>.of(childIds),
      valuePath: c.valuePath,
    );

bool _isConverterTypeKey(int tk) => switch (tk) {
      490 ||
      499 ||
      500 ||
      504 ||
      514 ||
      515 ||
      519 ||
      534 ||
      535 ||
      536 ||
      568 ||
      617 =>
        true,
      _ => false,
    };

IrViewModelProperty? _buildVmProperty(_RivObject obj, int nextIdx) =>
    switch (obj.typeKey) {
      431 => IrViewModelProperty(
          name: obj.str(557) ?? 'num_$nextIdx',
          kind: ViewModelPropertyKind.number,
        ),
      443 => IrViewModelProperty(
          name: obj.str(557) ?? 'str_$nextIdx',
          kind: ViewModelPropertyKind.string,
        ),
      448 => IrViewModelProperty(
          name: obj.str(557) ?? 'bool_$nextIdx',
          kind: ViewModelPropertyKind.boolean,
        ),
      440 => IrViewModelProperty(
          name: obj.str(557) ?? 'color_$nextIdx',
          kind: ViewModelPropertyKind.color,
        ),
      439 => IrViewModelProperty(
          name: obj.str(557) ?? 'enum_$nextIdx',
          kind: ViewModelPropertyKind.enumVal,
          refIndex: obj.u32(574, 0),
        ),
      502 => IrViewModelProperty(
          name: obj.str(557) ?? 'trig_$nextIdx',
          kind: ViewModelPropertyKind.trigger,
        ),
      436 => IrViewModelProperty(
          name: obj.str(557) ?? 'vm_$nextIdx',
          kind: ViewModelPropertyKind.viewModel,
          refIndex: obj.u32(565, 0),
        ),
      434 || 564 => IrViewModelProperty(
          name: obj.str(557) ?? 'list_$nextIdx',
          kind: ViewModelPropertyKind.list,
          refIndex: obj.u32(565, 0),
        ),
      585 || 590 => IrViewModelProperty(
          name: obj.str(557) ?? 'asset_$nextIdx',
          kind: ViewModelPropertyKind.number,
        ),
      _ => null,
    };

IrViewModelInstanceValue? _buildVmInstanceValue(_RivObject obj) =>
    switch (obj.typeKey) {
      442 => IrViewModelInstanceValue(
          propertyIndex: obj.u32(554, 0),
          numberValue: obj.flt(575, 0.0),
        ),
      433 => IrViewModelInstanceValue(
          propertyIndex: obj.u32(554, 0),
          stringValue: obj.str(561) ?? '',
        ),
      449 => IrViewModelInstanceValue(
          propertyIndex: obj.u32(554, 0),
          intValue:
              obj.props.containsKey(593) ? obj.u32(593, 0) : obj.u32(562, 0),
        ),
      426 => IrViewModelInstanceValue(
          propertyIndex: obj.u32(554, 0),
          intValue: obj.u32(555, 0),
        ),
      432 => IrViewModelInstanceValue(
          propertyIndex: obj.u32(554, 0),
          intValue: obj.u32(560, 0),
        ),
      444 => IrViewModelInstanceValue(
          propertyIndex: obj.u32(554, 0),
          intValue: obj.u32(577, 0),
        ),
      501 => IrViewModelInstanceValue(propertyIndex: obj.u32(554, 0)),
      _ => null,
    };

bool _isOtherFileAsset(_RivObject obj) =>
    obj.typeKey == RiveTypeKey.scriptAsset ||
    (obj.typeKey != RiveTypeKey.fontAsset &&
        obj.typeKey != RiveTypeKey.imageAsset &&
        obj.typeKey != RiveTypeKey.audioAsset &&
        obj.props.containsKey(RivePropKey.fileAssetName));

int _reserveAudioAssetSlot(
  IrDocument doc,
  _RivObject obj,
  int listIdx,
  ({
    Map<int, int> audioIdByRiveAssetId,
    Map<int, double> audioVolumeByDocIdx,
  }) out,
) {
  final int rAssetId = obj.u32(RivePropKey.fileAssetId, listIdx);
  final String name = obj.str(RivePropKey.fileAssetName) ??
      obj.str(RivePropKey.name) ??
      'RiveAudio_$listIdx';
  final double vol = obj.flt(RivePropKey.audioAssetVolume, 1.0).clamp(0.0, 1.0);
  final int audioIdx = doc.audioAssets.length;
  doc.audioAssets.add(
    IrAudioAsset(
      format: probeAudioFormat(Uint8List(0), nameHint: name),
      name: name,
    ),
  );
  out.audioIdByRiveAssetId[listIdx] = audioIdx;
  out.audioIdByRiveAssetId.putIfAbsent(rAssetId, () => audioIdx);
  out.audioVolumeByDocIdx[audioIdx] = vol;
  return audioIdx;
}

void _replacePendingAudioAsset(
  IrDocument doc,
  int pendingAudioDocIdx,
  Uint8List rawBytes,
) {
  final String? existingName = doc.audioAssets[pendingAudioDocIdx].name;
  doc.audioAssets[pendingAudioDocIdx] = IrAudioAsset(
    format: probeAudioFormat(rawBytes, nameHint: existingName),
    bytes: rawBytes,
    name: existingName,
  );
}

void _registerEmbeddedFontAsset(
  IrDocument doc,
  Uint8List rawBytes,
  ({int listIdx, int riveId, String name}) pendingFont,
  ({
    Map<int, String> nameByAssetId,
    Map<int, _TtfMetrics> metricsByAssetId,
  }) out,
) {
  doc.fonts.add(IrFontAsset(name: pendingFont.name, bytes: rawBytes));
  final _TtfMetrics? ttfMetrics = _TtfMetrics.tryParse(rawBytes);
  if (pendingFont.listIdx >= 0) {
    out.nameByAssetId[pendingFont.listIdx] = pendingFont.name;
    if (ttfMetrics != null) {
      out.metricsByAssetId[pendingFont.listIdx] = ttfMetrics;
    }
  }
  if (pendingFont.riveId >= 0) {
    out.nameByAssetId.putIfAbsent(pendingFont.riveId, () => pendingFont.name);
    if (ttfMetrics != null) {
      out.metricsByAssetId.putIfAbsent(pendingFont.riveId, () => ttfMetrics);
    }
  }
}

void _replacePendingImageAsset(
  IrDocument doc,
  int pendingImageDocIdx,
  Uint8List rawBytes,
) {
  final (CodecImageFormat fmt, int iw, int ih) = inspectEncodedImage(rawBytes);
  final String? existingName = doc.images[pendingImageDocIdx].name;
  doc.images[pendingImageDocIdx] = IrImageAsset(
    format: fmt,
    width: iw,
    height: ih,
    bytes: rawBytes,
    name: existingName,
  );
}

({int listIdx, int riveId, String name}) _registerFontAssetHeader(
  _RivObject obj,
  int listIdx,
  Set<String> usedFontFamilyNames,
) {
  final int rAssetId = obj.u32(RivePropKey.fileAssetId, listIdx);
  String fontName = obj.str(RivePropKey.fileAssetName) ??
      obj.str(RivePropKey.name) ??
      'RiveFont_$listIdx';
  if (!usedFontFamilyNames.add(fontName)) {
    fontName = '${fontName}_$listIdx';
    usedFontFamilyNames.add(fontName);
  }
  return (listIdx: listIdx, riveId: rAssetId, name: fontName);
}

int _reserveImageAssetSlot(
  IrDocument doc,
  _RivObject obj,
  int listIdx,
  ({
    Map<int, int> imageIdByRiveAssetId,
    Map<int, (double w, double h)> imageDeclaredSizeByDocIdx,
  }) out,
) {
  final int rAssetId = obj.u32(RivePropKey.fileAssetId, listIdx);
  final String? assetName =
      obj.str(RivePropKey.fileAssetName) ?? obj.str(RivePropKey.name);
  final double declW = obj.flt(RivePropKey.drawableAssetWidth, 0.0);
  final double declH = obj.flt(RivePropKey.drawableAssetHeight, 0.0);
  // Reserve a 1x1 transparent RGBA8888 placeholder slot so out-of-band
  // referenced ImageAssets (without embedded `FileAssetContents`) still
  // emit valid `NodeKind.image` / `GeometryKind.uvMesh` draw commands
  // and accept runtime `setImage` / `setImageRgba` overrides.
  final int imgIdx = doc.images.length;
  doc.images.add(
    IrImageAsset(
      format: CodecImageFormat.rgba8888,
      width: 1,
      height: 1,
      bytes: Uint8List(4),
      name: assetName,
    ),
  );
  if (declW > 0.0 && declH > 0.0) {
    out.imageDeclaredSizeByDocIdx[imgIdx] = (declW, declH);
  }
  out.imageIdByRiveAssetId[listIdx] = imgIdx;
  out.imageIdByRiveAssetId.putIfAbsent(rAssetId, () => imgIdx);
  return imgIdx;
}

void _appendArtboardStreamObject(
  List<_RivObject> currentGroup,
  _RivObject obj,
) {
  // Attach out-of-band `DataBindContext` (447) to the immediately preceding
  // artboard object without shifting `artboard.objects` indices.
  if (obj.typeKey == RiveTypeKey.dataBindContext &&
      !obj.props.containsKey(RivePropKey.parentId)) {
    if (currentGroup.isNotEmpty) {
      currentGroup.last.dataBinds.add(obj);
    }
    return;
  }
  // Rive Data-Binding / ViewModel / Feather out-of-band objects do not occupy
  // a slot in `artboard.objects`.
  if (_isNonArtboardRuntimeObject(obj)) return;
  currentGroup.add(obj);
}

void _linkGlobalConverterInterpolators(
  List<_RiveConverterInfo> converters,
  List<_RivObject> globalInterpolators,
) {
  if (globalInterpolators.isEmpty) return;
  for (final _RiveConverterInfo c in converters) {
    if (c.typeKey != 534) continue;
    if (c.interpId < 0 || c.interpId >= globalInterpolators.length) continue;
    final _RivObject io = globalInterpolators[c.interpId];
    if (io.typeKey == RiveTypeKey.cubicInterpolator ||
        io.typeKey == RiveTypeKey.cubicValueInterpolator) {
      c.interpEasing = DataConverterEasing.cubic;
      c.interpP1 = io.flt(RivePropKey.interpX1, 0.42);
      c.interpP2 = io.flt(RivePropKey.interpY1, 0.0);
      c.interpP3 = io.flt(RivePropKey.interpX2, 0.58);
      c.interpP4 = io.flt(RivePropKey.interpY2, 1.0);
    } else if (io.typeKey == RiveTypeKey.elasticInterpolator) {
      c.interpEasing = DataConverterEasing.elastic;
      c.interpElasticDir = io.u32(RivePropKey.elasticEasingValue, 1);
      c.interpP1 = io.flt(RivePropKey.elasticAmplitude, 1.0);
      c.interpP2 = io.flt(RivePropKey.elasticPeriod, 0.4);
    }
  }
}

void _resolvePendingVmListItems(
  IrDocument doc,
  List<_PendingVmListItem> pendingVmListItems,
) {
  if (pendingVmListItems.isEmpty) return;
  final Map<int, List<int>> globalInstIndicesByVm = <int, List<int>>{};
  for (int gi = 0; gi < doc.viewModelInstances.length; gi++) {
    globalInstIndicesByVm
        .putIfAbsent(doc.viewModelInstances[gi].viewModelIndex, () => <int>[])
        .add(gi);
  }
  for (final (IrViewModelInstanceValue lv, int vmId, int localIdx)
      in pendingVmListItems) {
    final List<int>? locals = vmId >= 0 ? globalInstIndicesByVm[vmId] : null;
    if (locals != null && localIdx >= 0 && localIdx < locals.length) {
      lv.listItemInstanceIndices.add(locals[localIdx]);
      continue;
    }
    if (localIdx >= 0 && localIdx < doc.viewModelInstances.length) {
      lv.listItemInstanceIndices.add(localIdx);
    }
  }
}

void _applyConverterChildObject(
  _RivObject obj,
  _RiveConverterInfo? currentConverter,
  List<int> pendingGroupConverterIds,
) {
  switch (obj.typeKey) {
    case 498: // DataConverterGroupItem
      pendingGroupConverterIds.add(obj.u32(679, 0));
    case 541: // DataConverterFormulaOperation
      if (currentConverter != null && currentConverter.typeKey == 536) {
        currentConverter.formulaOp = obj.u32(775, 0);
      }
    case 543: // DataConverterFormulaOperand
      if (currentConverter != null &&
          currentConverter.typeKey == 536 &&
          obj.props.containsKey(777)) {
        currentConverter.formulaConst = obj.flt(777, 0.0);
      }
    case 447: // DataBindContext on global converter
      if (currentConverter != null) {
        final List<int> p = obj.pathIds(588);
        if (p.isNotEmpty) currentConverter.valuePath = p;
      }
  }
}

void _finishPendingGroupConverter(
  _RiveConverterInfo? curConv,
  List<_RiveConverterInfo> converters,
  List<int> pendingGroupConverterIds,
) {
  if (curConv != null &&
      curConv.typeKey == 499 &&
      pendingGroupConverterIds.isNotEmpty) {
    converters[converters.length - 1] =
        _withGroupChildren(curConv, pendingGroupConverterIds);
  }
  pendingGroupConverterIds.clear();
}

({
  _RiveConverterInfo? converter,
  IrViewModelEnum? enumDef,
  IrViewModelDef? vmDef,
  IrViewModelInstance? vmInst,
  IrViewModelInstanceValue? vmListVal,
}) _processGlobalDataBindingObject(
  _RivObject obj,
  IrDocument doc,
  ({
    List<_RiveConverterInfo> converters,
    List<int> pendingGroupConverterIds,
    List<_RivObject> globalInterpolators,
    List<_PendingVmListItem> pendingVmListItems,
  }) tables,
  ({
    _RiveConverterInfo? converter,
    IrViewModelEnum? enumDef,
    IrViewModelDef? vmDef,
    IrViewModelInstance? vmInst,
    IrViewModelInstanceValue? vmListVal,
  }) state,
) {
  _RiveConverterInfo? curConv = state.converter;
  IrViewModelEnum? curEnum = state.enumDef;
  IrViewModelDef? curVm = state.vmDef;
  IrViewModelInstance? curVmInst = state.vmInst;
  IrViewModelInstanceValue? curVmListVal =
      obj.typeKey == RiveTypeKey.viewModelInstanceListItem
          ? state.vmListVal
          : null;

  final int tk = obj.typeKey;
  if (_isConverterTypeKey(tk)) {
    _finishPendingGroupConverter(
      curConv,
      tables.converters,
      tables.pendingGroupConverterIds,
    );
    final _RiveConverterInfo ci = _buildRiveConverterInfo(obj);
    tables.converters.add(ci);
    return (
      converter: ci,
      enumDef: null,
      vmDef: null,
      vmInst: null,
      vmListVal: curVmListVal,
    );
  }
  if (curVm != null) {
    final IrViewModelProperty? vmProp =
        _buildVmProperty(obj, curVm.properties.length);
    if (vmProp != null) {
      curVm.properties.add(vmProp);
      return (
        converter: curConv,
        enumDef: curEnum,
        vmDef: curVm,
        vmInst: curVmInst,
        vmListVal: curVmListVal,
      );
    }
  }
  if (curVmInst != null) {
    final IrViewModelInstanceValue? vmVal = _buildVmInstanceValue(obj);
    if (vmVal != null) {
      curVmInst.values.add(vmVal);
      return (
        converter: curConv,
        enumDef: curEnum,
        vmDef: curVm,
        vmInst: curVmInst,
        vmListVal: curVmListVal,
      );
    }
  }
  switch (tk) {
    case RiveTypeKey.cubicInterpolator:
    case RiveTypeKey.cubicValueInterpolator:
    case RiveTypeKey.elasticInterpolator:
      tables.globalInterpolators.add(obj);
    case 438: // DataEnum
      _finishPendingGroupConverter(
        curConv,
        tables.converters,
        tables.pendingGroupConverterIds,
      );
      curConv = null;
      curVm = null;
      curVmInst = null;
      curEnum = IrViewModelEnum(
        name:
            obj.str(572) ?? obj.str(557) ?? 'Enum_${doc.viewModelEnums.length}',
      );
      doc.viewModelEnums.add(curEnum);
    case 445: // DataEnumValue
      curEnum?.values.add(
        obj.str(578) ?? obj.str(557) ?? 'Value_${curEnum.values.length}',
      );
    case 498:
    case 541:
    case 543:
    case 447:
      _applyConverterChildObject(
        obj,
        curConv,
        tables.pendingGroupConverterIds,
      );
    case 435: // ViewModel
      _finishPendingGroupConverter(
        curConv,
        tables.converters,
        tables.pendingGroupConverterIds,
      );
      curConv = null;
      curEnum = null;
      curVmInst = null;
      curVm = IrViewModelDef(
        name: obj.str(557) ?? 'ViewModel_${doc.viewModels.length}',
        defaultInstanceId: obj.u32(RivePropKey.vmDefaultInstanceId, 0),
      );
      doc.viewModels.add(curVm);
    case 437: // ViewModelInstance
      _finishPendingGroupConverter(
        curConv,
        tables.converters,
        tables.pendingGroupConverterIds,
      );
      curConv = null;
      curEnum = null;
      curVm = null;
      curVmInst = IrViewModelInstance(
        name: obj.str(RivePropKey.name) ??
            obj.str(557) ??
            'Instance_${doc.viewModelInstances.length}',
        viewModelIndex: obj.u32(566, 0),
      );
      doc.viewModelInstances.add(curVmInst);
    case 566: // ViewModelInstanceList
      if (curVmInst != null) {
        final IrViewModelInstanceValue lv =
            IrViewModelInstanceValue(propertyIndex: obj.u32(554, 0));
        curVmInst.values.add(lv);
        curVmListVal = lv;
      }
    case RiveTypeKey.viewModelInstanceListItem: // 427
      if (curVmListVal != null) {
        tables.pendingVmListItems.add(
          (curVmListVal, obj.u32(552, -1), obj.u32(553, 0)),
        );
      }
  }
  return (
    converter: curConv,
    enumDef: curEnum,
    vmDef: curVm,
    vmInst: curVmInst,
    vmListVal: curVmListVal,
  );
}

({
  bool handled,
  int fileAssetListIndex,
  int? pendingImageDocIdx,
  int? pendingAudioDocIdx,
  int? pendingScriptListIdx,
  ({int listIdx, int riveId, String name})? pendingFont,
}) _tryHandleBackboardAsset(
  _RivObject obj,
  IrDocument doc,
  ({
    int fileAssetListIndex,
    int? pendingImageDocIdx,
    int? pendingAudioDocIdx,
    int? pendingScriptListIdx,
    ({int listIdx, int riveId, String name})? pendingFont,
  }) state,
  ({
    Map<int, int> imageIdByRiveAssetId,
    Map<int, (double w, double h)> imageDeclaredSizeByDocIdx,
    Map<int, String> fontNameByRiveAssetId,
    Map<int, _TtfMetrics> fontMetricsByRiveAssetId,
    Set<String> usedFontFamilyNames,
    Map<int, int> audioIdByRiveAssetId,
    Map<int, double> audioVolumeByDocIdx,
    Map<int, Uint8List> scriptBytesByRiveAssetId,
    bool includeAudio,
  }) assets,
) {
  if (obj.typeKey == RiveTypeKey.fontAsset) {
    final pendingFont = _registerFontAssetHeader(
      obj,
      state.fileAssetListIndex,
      assets.usedFontFamilyNames,
    );
    return (
      handled: true,
      fileAssetListIndex: state.fileAssetListIndex + 1,
      pendingImageDocIdx: null,
      pendingAudioDocIdx: null,
      pendingScriptListIdx: null,
      pendingFont: pendingFont,
    );
  }
  if (obj.typeKey == RiveTypeKey.audioAsset) {
    final int? audioIdx = assets.includeAudio
        ? _reserveAudioAssetSlot(
            doc,
            obj,
            state.fileAssetListIndex,
            (
              audioIdByRiveAssetId: assets.audioIdByRiveAssetId,
              audioVolumeByDocIdx: assets.audioVolumeByDocIdx,
            ),
          )
        : null;
    return (
      handled: true,
      fileAssetListIndex: state.fileAssetListIndex + 1,
      pendingImageDocIdx: null,
      pendingAudioDocIdx: audioIdx,
      pendingScriptListIdx: null,
      pendingFont: null,
    );
  }
  if (obj.typeKey == RiveTypeKey.scriptAsset) {
    return (
      handled: true,
      fileAssetListIndex: state.fileAssetListIndex + 1,
      pendingImageDocIdx: null,
      pendingAudioDocIdx: null,
      pendingScriptListIdx: state.fileAssetListIndex,
      pendingFont: null,
    );
  }
  if (_isOtherFileAsset(obj)) {
    return (
      handled: true,
      fileAssetListIndex: state.fileAssetListIndex + 1,
      pendingImageDocIdx: null,
      pendingAudioDocIdx: null,
      pendingScriptListIdx: null,
      pendingFont: null,
    );
  }
  if (obj.typeKey == RiveTypeKey.imageAsset) {
    final int imgIdx = _reserveImageAssetSlot(
      doc,
      obj,
      state.fileAssetListIndex,
      (
        imageIdByRiveAssetId: assets.imageIdByRiveAssetId,
        imageDeclaredSizeByDocIdx: assets.imageDeclaredSizeByDocIdx,
      ),
    );
    return (
      handled: true,
      fileAssetListIndex: state.fileAssetListIndex + 1,
      pendingImageDocIdx: imgIdx,
      pendingAudioDocIdx: null,
      pendingScriptListIdx: null,
      pendingFont: null,
    );
  }
  if (obj.typeKey == RiveTypeKey.fileAssetContents) {
    return _handleFileAssetContents(obj, doc, state, assets);
  }
  return (
    handled: false,
    fileAssetListIndex: state.fileAssetListIndex,
    pendingImageDocIdx: state.pendingImageDocIdx,
    pendingAudioDocIdx: state.pendingAudioDocIdx,
    pendingScriptListIdx: state.pendingScriptListIdx,
    pendingFont: state.pendingFont,
  );
}

({
  bool handled,
  int fileAssetListIndex,
  int? pendingImageDocIdx,
  int? pendingAudioDocIdx,
  int? pendingScriptListIdx,
  ({int listIdx, int riveId, String name})? pendingFont,
}) _handleFileAssetContents(
  _RivObject obj,
  IrDocument doc,
  ({
    int fileAssetListIndex,
    int? pendingImageDocIdx,
    int? pendingAudioDocIdx,
    int? pendingScriptListIdx,
    ({int listIdx, int riveId, String name})? pendingFont,
  }) state,
  ({
    Map<int, int> imageIdByRiveAssetId,
    Map<int, (double w, double h)> imageDeclaredSizeByDocIdx,
    Map<int, String> fontNameByRiveAssetId,
    Map<int, _TtfMetrics> fontMetricsByRiveAssetId,
    Set<String> usedFontFamilyNames,
    Map<int, int> audioIdByRiveAssetId,
    Map<int, double> audioVolumeByDocIdx,
    Map<int, Uint8List> scriptBytesByRiveAssetId,
    bool includeAudio,
  }) assets,
) {
  final Object? rawBytes = obj.props[RivePropKey.fileAssetBytes];
  final Uint8List? payload =
      rawBytes is Uint8List && rawBytes.isNotEmpty ? rawBytes : null;
  if (state.pendingFont != null) {
    if (payload != null) {
      _registerEmbeddedFontAsset(doc, payload, state.pendingFont!, (
        nameByAssetId: assets.fontNameByRiveAssetId,
        metricsByAssetId: assets.fontMetricsByRiveAssetId,
      ));
    }
    return (
      handled: true,
      fileAssetListIndex: state.fileAssetListIndex,
      pendingImageDocIdx: state.pendingImageDocIdx,
      pendingAudioDocIdx: state.pendingAudioDocIdx,
      pendingScriptListIdx: state.pendingScriptListIdx,
      pendingFont: null,
    );
  }
  if (payload != null) {
    if (state.pendingAudioDocIdx != null) {
      _replacePendingAudioAsset(doc, state.pendingAudioDocIdx!, payload);
    } else if (state.pendingImageDocIdx != null) {
      _replacePendingImageAsset(doc, state.pendingImageDocIdx!, payload);
    } else if (state.pendingScriptListIdx != null) {
      assets.scriptBytesByRiveAssetId[state.pendingScriptListIdx!] = payload;
    }
  }
  return (
    handled: true,
    fileAssetListIndex: state.fileAssetListIndex,
    pendingImageDocIdx: null,
    pendingAudioDocIdx: null,
    pendingScriptListIdx: null,
    pendingFont: null,
  );
}

_ParsedRiveStream _parseGlobalObjectsAndArtboards(
  List<_RivObject> objects,
  IrDocument doc, {
  required bool includeAudio,
}) {
  final Map<int, int> imageIdByRiveAssetId = <int, int>{};
  final Map<int, (double w, double h)> imageDeclaredSizeByDocIdx =
      <int, (double w, double h)>{};
  final Map<int, String> fontNameByRiveAssetId = <int, String>{};
  final Map<int, _TtfMetrics> fontMetricsByRiveAssetId = <int, _TtfMetrics>{};
  final Set<String> usedFontFamilyNames = <String>{};
  final Map<int, int> audioIdByRiveAssetId = <int, int>{};
  final Map<int, double> audioVolumeByDocIdx = <int, double>{};
  final Map<int, Uint8List> scriptBytesByRiveAssetId = <int, Uint8List>{};
  final assets = (
    imageIdByRiveAssetId: imageIdByRiveAssetId,
    imageDeclaredSizeByDocIdx: imageDeclaredSizeByDocIdx,
    fontNameByRiveAssetId: fontNameByRiveAssetId,
    fontMetricsByRiveAssetId: fontMetricsByRiveAssetId,
    usedFontFamilyNames: usedFontFamilyNames,
    audioIdByRiveAssetId: audioIdByRiveAssetId,
    audioVolumeByDocIdx: audioVolumeByDocIdx,
    scriptBytesByRiveAssetId: scriptBytesByRiveAssetId,
    includeAudio: includeAudio,
  );
  final List<_RiveConverterInfo> converters = <_RiveConverterInfo>[];
  final List<int> pendingGroupConverterIds = <int>[];
  final List<_RivObject> globalInterpolators = <_RivObject>[];
  final List<_PendingVmListItem> pendingVmListItems = <_PendingVmListItem>[];
  final tables = (
    converters: converters,
    pendingGroupConverterIds: pendingGroupConverterIds,
    globalInterpolators: globalInterpolators,
    pendingVmListItems: pendingVmListItems,
  );
  final List<List<_RivObject>> artboardGroups = <List<_RivObject>>[];

  List<_RivObject>? currentGroup;
  var assetState = (
    fileAssetListIndex: 0,
    pendingImageDocIdx: null as int?,
    pendingAudioDocIdx: null as int?,
    pendingScriptListIdx: null as int?,
    pendingFont: null as ({int listIdx, int riveId, String name})?,
  );
  var dbState = (
    converter: null as _RiveConverterInfo?,
    enumDef: null as IrViewModelEnum?,
    vmDef: null as IrViewModelDef?,
    vmInst: null as IrViewModelInstance?,
    vmListVal: null as IrViewModelInstanceValue?,
  );

  void finalizePendingGroupConverter() {
    if (dbState.converter != null &&
        dbState.converter!.typeKey == 499 &&
        pendingGroupConverterIds.isNotEmpty) {
      converters[converters.length - 1] =
          _withGroupChildren(dbState.converter!, pendingGroupConverterIds);
    }
    pendingGroupConverterIds.clear();
    dbState = (
      converter: null,
      enumDef: dbState.enumDef,
      vmDef: dbState.vmDef,
      vmInst: dbState.vmInst,
      vmListVal: dbState.vmListVal,
    );
  }

  for (final _RivObject obj in objects) {
    if (obj.typeKey == RiveTypeKey.backboard) continue;
    if (obj.typeKey == RiveTypeKey.artboard) {
      finalizePendingGroupConverter();
      currentGroup = <_RivObject>[obj];
      artboardGroups.add(currentGroup);
      continue;
    }
    if (currentGroup != null) {
      _appendArtboardStreamObject(currentGroup, obj);
      continue;
    }
    final res = _tryHandleBackboardAsset(obj, doc, assetState, assets);
    assetState = (
      fileAssetListIndex: res.fileAssetListIndex,
      pendingImageDocIdx: res.pendingImageDocIdx,
      pendingAudioDocIdx: res.pendingAudioDocIdx,
      pendingScriptListIdx: res.pendingScriptListIdx,
      pendingFont: res.pendingFont,
    );
    if (!res.handled) {
      dbState = _processGlobalDataBindingObject(obj, doc, tables, dbState);
    }
  }
  finalizePendingGroupConverter();
  _linkGlobalConverterInterpolators(converters, globalInterpolators);
  _resolvePendingVmListItems(doc, pendingVmListItems);
  return (
    artboardGroups: artboardGroups,
    converters: converters,
    imageIdByRiveAssetId: imageIdByRiveAssetId,
    imageDeclaredSizeByDocIdx: imageDeclaredSizeByDocIdx,
    fontNameByRiveAssetId: fontNameByRiveAssetId,
    fontMetricsByRiveAssetId: fontMetricsByRiveAssetId,
    audioIdByRiveAssetId: audioIdByRiveAssetId,
    audioVolumeByDocIdx: audioVolumeByDocIdx,
    scriptBytesByRiveAssetId: scriptBytesByRiveAssetId,
  );
}

int _findNumberToListTargetVm(
  _RivObject artboardListObj,
  List<_RiveConverterInfo> converters, {
  bool requireProp800 = false,
  int fallback = -1,
}) {
  for (final _RivObject db in artboardListObj.dataBinds) {
    if (requireProp800 && db.u32(586, -1) != 800) continue;
    final int cid = db.u32(660, -1);
    if (cid >= 0 && cid < converters.length && converters[cid].typeKey == 568) {
      return converters[cid].listVmIdx;
    }
    if (requireProp800) break;
  }
  return fallback;
}

Set<int> _collectReachableArtboards(
  List<List<_RivObject>> artboardGroups,
  List<_RiveConverterInfo> converters,
  int rootAbIdx,
) {
  final Set<int> reachable = <int>{rootAbIdx};
  final List<int> queue = <int>[rootAbIdx];
  while (queue.isNotEmpty) {
    final int cur = queue.removeLast();
    for (final _RivObject o in artboardGroups[cur]) {
      _enqueueReferencedArtboards(o, artboardGroups, converters, (
        reachable: reachable,
        queue: queue,
      ));
    }
  }
  return reachable;
}

void _enqueueReferencedArtboards(
  _RivObject o,
  List<List<_RivObject>> artboardGroups,
  List<_RiveConverterInfo> converters,
  ({Set<int> reachable, List<int> queue}) bfs,
) {
  if (o.typeKey == RiveTypeKey.nestedArtboard ||
      o.typeKey == RiveTypeKey.nestedArtboardLeaf ||
      o.typeKey == RiveTypeKey.nestedArtboardLayout) {
    final int targetAb = o.u32(RivePropKey.nestedArtboardId, 0);
    if (targetAb >= 0 &&
        targetAb < artboardGroups.length &&
        bfs.reachable.add(targetAb)) {
      bfs.queue.add(targetAb);
    }
    return;
  }
  if (o.typeKey != RiveTypeKey.artboardList) return;
  final int targetVmIdx = _findNumberToListTargetVm(o, converters);
  final int expectedVm = targetVmIdx >= 0 ? targetVmIdx : 0;
  for (int abI = 0; abI < artboardGroups.length; abI++) {
    if (artboardGroups[abI].first.u32(583, -1) == expectedVm &&
        bfs.reachable.add(abI)) {
      bfs.queue.add(abI);
    }
  }
}

int _findRootArtboardIndex(
  List<List<_RivObject>> artboardGroups,
  String? artboardName,
) {
  if (artboardName == null) return 0;
  final int found = artboardGroups.indexWhere(
    (List<_RivObject> g) => g.first.str(RivePropKey.name) == artboardName,
  );
  if (found < 0) {
    final List<String> avail = <String>[
      for (final List<_RivObject> g in artboardGroups)
        g.first.str(RivePropKey.name) ?? '<unnamed>',
    ];
    throw ArgumentError(
      'Rive artboard "$artboardName" not found. Available artboards: '
      '${avail.join(", ")}',
    );
  }
  return found;
}

List<List<_RivObject>> _selectAndPruneArtboards(
  List<List<_RivObject>> artboardGroups,
  List<_RiveConverterInfo> converters,
  String? artboardName,
  bool pruneUnusedArtboards,
) {
  final int rootAbIdx = _findRootArtboardIndex(artboardGroups, artboardName);
  if (artboardName == null && !pruneUnusedArtboards) return artboardGroups;

  final Set<int> reachable =
      _collectReachableArtboards(artboardGroups, converters, rootAbIdx);
  if (reachable.length >= artboardGroups.length && rootAbIdx == 0) {
    return artboardGroups;
  }

  final List<int> order = <int>[
    rootAbIdx,
    for (int i = 0; i < artboardGroups.length; i++)
      if (i != rootAbIdx && reachable.contains(i)) i,
  ];
  final Map<int, int> abRemap = <int, int>{
    for (int ni = 0; ni < order.length; ni++) order[ni]: ni,
  };
  final List<List<_RivObject>> effective = <List<_RivObject>>[
    for (final int oldIdx in order) artboardGroups[oldIdx],
  ];
  _remapNestedArtboardIds(effective, abRemap);
  return effective;
}

void _remapNestedArtboardIds(
  List<List<_RivObject>> artboards,
  Map<int, int> abRemap,
) {
  for (final List<_RivObject> group in artboards) {
    for (final _RivObject o in group) {
      if (o.typeKey != RiveTypeKey.nestedArtboard &&
          o.typeKey != RiveTypeKey.nestedArtboardLeaf &&
          o.typeKey != RiveTypeKey.nestedArtboardLayout) {
        continue;
      }
      final int? mapped = abRemap[o.u32(RivePropKey.nestedArtboardId, 0)];
      if (mapped != null) o.props[RivePropKey.nestedArtboardId] = mapped;
    }
  }
}

List<_RivObject> _cloneArtboardGroup(
  List<_RivObject> src,
  double newW,
  double newH,
  String newName,
) {
  final List<_RivObject> cloned = <_RivObject>[];
  for (final _RivObject o in src) {
    final _RivObject copy = _RivObject(o.typeKey, Map<int, Object>.of(o.props));
    for (final _RivObject db in o.dataBinds) {
      copy.dataBinds.add(_RivObject(db.typeKey, Map<int, Object>.of(db.props)));
    }
    cloned.add(copy);
  }
  cloned.first.props[RivePropKey.width] = newW;
  cloned.first.props[RivePropKey.height] = newH;
  cloned.first.props[RivePropKey.name] = newName;
  return cloned;
}

bool _hasFillLayoutAncestor(
  List<_RivObject> g,
  int startObj,
  int sEnd,
  Set<int> fillLayoutObjs,
) {
  int cur = startObj;
  final Set<int> seen = <int>{};
  while (cur > 0 && cur < sEnd && seen.add(cur)) {
    if (fillLayoutObjs.contains(cur)) return true;
    cur = g[cur].u32(RivePropKey.parentId, 0);
  }
  return false;
}

bool _isFillScaledLayoutStyle(_RivObject styleObj) =>
    styleObj.u32(RivePropKey.layoutWidthScaleType, 0) == 1 ||
    styleObj.u32(RivePropKey.layoutHeightScaleType, 0) == 1;

bool _isLayoutParentOf(List<_RivObject> g, int objIdx, int sEnd) {
  final int p = g[objIdx].u32(RivePropKey.parentId, 0);
  return p > 0 && p < sEnd && g[p].typeKey == RiveTypeKey.layoutComponent;
}

bool _artboardStretchesWithBounds(List<_RivObject> g) {
  final int sEnd = _findArtboardSceneEnd(g);
  final Set<int> fillLayoutObjs = <int>{};
  for (int i = 1; i < sEnd; i++) {
    final int tk = g[i].typeKey;
    if (tk == RiveTypeKey.nSlicer) return true;
    if (tk == RiveTypeKey.layoutComponentStyle &&
        _isLayoutParentOf(g, i, sEnd) &&
        _isFillScaledLayoutStyle(g[i])) {
      fillLayoutObjs.add(g[i].u32(RivePropKey.parentId, 0));
    }
  }
  if (fillLayoutObjs.isEmpty) return false;
  for (int i = 1; i < sEnd; i++) {
    final int tk = g[i].typeKey;
    if ((tk == RiveTypeKey.fill || tk == RiveTypeKey.rootBone) &&
        _isLayoutParentOf(g, i, sEnd) &&
        _hasFillLayoutAncestor(
          g,
          g[i].u32(RivePropKey.parentId, 0),
          sEnd,
          fillLayoutObjs,
        )) {
      return true;
    }
  }
  return false;
}

void _specializeHostedArtboardListItem(
  List<_RivObject> specGroup,
  int targetAb,
  int newIdx,
  ({
    int origCount,
    double targetW,
    double targetH,
    List<(double w, double h)> origSizes,
    List<List<_RivObject>> mutableAbs,
    List<_RiveConverterInfo> converters,
    Map<int, int> specializedListItemByHost,
  }) ctx,
) {
  for (final _RivObject so in specGroup) {
    if (so.typeKey != RiveTypeKey.artboardList) continue;
    final int listVmIdx = _findNumberToListTargetVm(
      so,
      ctx.converters,
      requireProp800: true,
      fallback: 0,
    );
    int itemAbIdx = -1;
    for (int ai = 0; ai < ctx.origCount; ai++) {
      if (ai != targetAb &&
          ctx.mutableAbs[ai].first.u32(583, -1) == listVmIdx) {
        itemAbIdx = ai;
        break;
      }
    }
    if (itemAbIdx >= 0) {
      final int specItemIdx = ctx.mutableAbs.length;
      final String itemName =
          ctx.mutableAbs[itemAbIdx].first.str(RivePropKey.name) ??
              'Ab_$itemAbIdx';
      ctx.mutableAbs.add(
        _cloneArtboardGroup(
          ctx.mutableAbs[itemAbIdx],
          ctx.origSizes[itemAbIdx].$1,
          ctx.origSizes[itemAbIdx].$2,
          '__fit_${itemName}_${ctx.targetW.round()}x${ctx.targetH.round()}',
        ),
      );
      ctx.specializedListItemByHost[newIdx] = specItemIdx;
    }
    break;
  }
}

typedef _NestedLayoutSpecCtx = ({
  int origCount,
  List<(double w, double h)> origSizes,
  List<List<_RivObject>> mutableAbs,
  List<_RiveConverterInfo> converters,
  Map<int, _TtfMetrics> fontMetricsByRiveAssetId,
  Map<(int, int, int), int> specCache,
  Map<int, int> specializedListItemByHost,
  RiveFrontend frontend,
});

void _specializeArtboardNestedLayouts(int abIdx, _NestedLayoutSpecCtx ctx) {
  final List<_RivObject> abObjs = ctx.mutableAbs[abIdx];
  final int sEnd = _findArtboardSceneEnd(abObjs);
  bool hasNestedLayout = false;
  final Map<int, List<int>> kids = <int, List<int>>{};
  for (int i = 1; i < sEnd; i++) {
    if (abObjs[i].typeKey == RiveTypeKey.nestedArtboardLayout) {
      hasNestedLayout = true;
    }
    kids
        .putIfAbsent(abObjs[i].u32(RivePropKey.parentId, 0), () => <int>[])
        .add(i);
  }
  if (!hasNestedLayout) return;

  final preLayout = ctx.frontend._resolveRiveFlexLayout(
    abObjs: abObjs,
    sceneEnd: sEnd,
    childrenOf: kids,
    artboardWidth: ctx.origSizes[abIdx].$1,
    artboardHeight: ctx.origSizes[abIdx].$2,
    artboardSizes: ctx.origSizes,
    fontMetricsByRiveAssetId: ctx.fontMetricsByRiveAssetId,
    writeBack: false,
  );
  for (int i = 1; i < sEnd; i++) {
    _maybeSpecializeNestedLayoutObject(abObjs[i], abIdx, preLayout, ctx);
  }
}

void _maybeSpecializeNestedLayoutObject(
  _RivObject o,
  int abIdx,
  Map<int, ({double x, double y, double w, double h, bool visible})> preLayout,
  _NestedLayoutSpecCtx ctx,
) {
  if (o.typeKey != RiveTypeKey.nestedArtboardLayout) return;
  final int targetAb = o.u32(RivePropKey.nestedArtboardId, 0);
  if (targetAb < 0 || targetAb >= ctx.origCount || targetAb == abIdx) return;
  final bool fillW = o.u32(RivePropKey.nestedLayoutFit, 0) == 1;
  final bool fillH = o.u32(RivePropKey.nestedLayoutAlignment, 0) == 1;
  if ((!fillW && !fillH) ||
      !_artboardStretchesWithBounds(ctx.mutableAbs[targetAb])) {
    return;
  }
  final pBox = preLayout[o.u32(RivePropKey.parentId, 0)];
  final double targetW =
      fillW ? (pBox?.w ?? ctx.origSizes[abIdx].$1) : ctx.origSizes[targetAb].$1;
  final double targetH =
      fillH ? (pBox?.h ?? ctx.origSizes[abIdx].$2) : ctx.origSizes[targetAb].$2;
  if ((targetW - ctx.origSizes[targetAb].$1).abs() <= 1.0 &&
      (targetH - ctx.origSizes[targetAb].$2).abs() <= 1.0) {
    return;
  }
  final (int, int, int) key = (targetAb, targetW.round(), targetH.round());
  final int specIdx = ctx.specCache.putIfAbsent(key, () {
    final int newIdx = ctx.mutableAbs.length;
    final String origName =
        ctx.mutableAbs[targetAb].first.str(RivePropKey.name) ?? 'Ab_$targetAb';
    final List<_RivObject> specGroup = _cloneArtboardGroup(
      ctx.mutableAbs[targetAb],
      targetW,
      targetH,
      '__fit_${origName}_${targetW.round()}x${targetH.round()}',
    );
    ctx.mutableAbs.add(specGroup);
    _specializeHostedArtboardListItem(specGroup, targetAb, newIdx, (
      origCount: ctx.origCount,
      targetW: targetW,
      targetH: targetH,
      origSizes: ctx.origSizes,
      mutableAbs: ctx.mutableAbs,
      converters: ctx.converters,
      specializedListItemByHost: ctx.specializedListItemByHost,
    ));
    return newIdx;
  });
  o.props[RivePropKey.nestedArtboardId] = specIdx;
}

({
  List<List<_RivObject>> artboards,
  Map<int, int> specializedListItemByHost,
}) _specializeStretchedNestedLayouts(
  RiveFrontend frontend,
  List<List<_RivObject>> effectiveArtboards,
  List<_RiveConverterInfo> converters,
  Map<int, _TtfMetrics> fontMetricsByRiveAssetId,
) {
  final List<(double w, double h)> origSizes = <(double, double)>[
    for (final List<_RivObject> g in effectiveArtboards)
      (
        g.first.flt(RivePropKey.width, 500.0),
        g.first.flt(RivePropKey.height, 500.0),
      ),
  ];
  final Map<(int, int, int), int> specCache = <(int, int, int), int>{};
  final List<List<_RivObject>> mutableAbs =
      List<List<_RivObject>>.of(effectiveArtboards);
  final Map<int, int> specializedListItemByHost = <int, int>{};
  final int origCount = mutableAbs.length;
  final ctx = (
    origCount: origCount,
    origSizes: origSizes,
    mutableAbs: mutableAbs,
    converters: converters,
    fontMetricsByRiveAssetId: fontMetricsByRiveAssetId,
    specCache: specCache,
    specializedListItemByHost: specializedListItemByHost,
    frontend: frontend,
  );
  for (int abIdx = 0; abIdx < origCount; abIdx++) {
    _specializeArtboardNestedLayouts(abIdx, ctx);
  }
  return (
    artboards: mutableAbs,
    specializedListItemByHost: specializedListItemByHost,
  );
}

double _computeLinearAnimDurationSec(_RivObject o) {
  final double fps = o.u32(RivePropKey.animFps, 60).toDouble();
  final double dur = o.u32(RivePropKey.animDuration, 60).toDouble();
  final bool enableWork = o.u32(RivePropKey.animEnableWorkArea, 0) != 0;
  final double inP =
      enableWork ? o.u32(RivePropKey.animWorkStart, 0).toDouble() : 0.0;
  final double outP =
      enableWork ? o.u32(RivePropKey.animWorkEnd, dur.round()).toDouble() : dur;
  final double span = math.max(0.0, outP - inP);
  return fps > 0.0 ? span / fps : 1.0;
}

void _resolveLiveNestedStateMachines(
  IrDocument doc,
  List<_LiveNestedSmSpec> liveNestedSmSpecs,
  Map<int, List<int>> smIndicesByComp,
) {
  for (final (
        int parentCompIdx,
        int precompNodeId,
        int targetCompIdx,
        int nestedSmLocalIdx,
        List<int>? boundVmPath,
        List<NestedInputInitData> initialInputs,
        double speed,
      ) in liveNestedSmSpecs) {
    final List<int>? targetSms = smIndicesByComp[targetCompIdx];
    if (targetSms == null || targetSms.isEmpty) continue;
    final int resolvedSmIdx = nestedSmLocalIdx < targetSms.length
        ? targetSms[nestedSmLocalIdx]
        : targetSms.first;
    doc.nestedStateMachines.add(
      IrNestedStateMachine(
        compositionIndex: parentCompIdx,
        precompNodeId: precompNodeId,
        targetStateMachineIndex: resolvedSmIdx,
        boundVmPath: boundVmPath,
        initialInputs: initialInputs,
        speed: speed,
      ),
    );
  }
}

IrStateMachine _createSynthNestedSimpleSm(
  IrDocument doc,
  int targetCompIdx,
  int targetAnimIdx,
) =>
    IrStateMachine(
      name: '__nested_simple_${targetCompIdx}_$targetAnimIdx',
      compositionIndex: targetCompIdx,
      inputs: <IrStateMachineInput>[
        IrStateMachineInput(
          name: 'speed',
          kind: StateMachineInputKind.number,
          defaultNumber: 1.0,
        ),
        IrStateMachineInput(
          name: 'isPlaying',
          kind: StateMachineInputKind.boolean,
          defaultBool: false,
        ),
      ],
      layers: <IrStateMachineLayer>[
        IrStateMachineLayer(
          name: 'Simple',
          states: <IrState>[
            IrState(kind: StateKind.entry, name: 'Entry'),
            IrState(
              kind: StateKind.animation,
              name: doc.animations[targetAnimIdx].name,
              animationIndex: targetAnimIdx,
            ),
          ],
          transitions: <IrStateTransition>[
            IrStateTransition(fromStateIndex: 0, toStateIndex: 1),
          ],
        ),
      ],
    );

void _synthesizeNestedSimpleStateMachines(
  IrDocument doc,
  List<_LiveNestedSimpleSpec> liveNestedSimpleSpecs,
  Map<int, (int start, int end)> animRangeByComp,
) {
  final Map<(int, int), int> synthSimpleSmByCompAnim = <(int, int), int>{};
  for (final (
        int parentCompIdx,
        int precompNodeId,
        int targetCompIdx,
        int localAnimIdx,
        double speed,
        bool isPlaying,
      ) in liveNestedSimpleSpecs) {
    final (int aStart, int aEnd)? range = animRangeByComp[targetCompIdx];
    if (range == null || range.$1 >= range.$2) continue;
    final int targetAnimIdx =
        (range.$1 + localAnimIdx).clamp(range.$1, range.$2 - 1);
    final int synthSmIdx = synthSimpleSmByCompAnim.putIfAbsent(
      (targetCompIdx, targetAnimIdx),
      () {
        final int idx = doc.stateMachines.length;
        doc.stateMachines
            .add(_createSynthNestedSimpleSm(doc, targetCompIdx, targetAnimIdx));
        return idx;
      },
    );
    doc.nestedStateMachines.add(
      IrNestedStateMachine(
        compositionIndex: parentCompIdx,
        precompNodeId: precompNodeId,
        targetStateMachineIndex: synthSmIdx,
        initialInputs: <NestedInputInitData>[
          NestedInputInitData(inputIndex: 0, numberValue: speed),
          NestedInputInitData(inputIndex: 1, boolValue: isPlaying),
        ],
      ),
    );
  }
}

void _resolveNestedRemapAnimations(
  IrDocument doc,
  List<_NestedRemapSpec> nestedRemapSpecs,
  Map<int, (int start, int end)> animRangeByComp,
) {
  for (final (
        int parentCompIdx,
        int precompNodeId,
        int targetCompIdx,
        int localAnimIdx,
      ) in nestedRemapSpecs) {
    final (int aStart, int aEnd)? range = animRangeByComp[targetCompIdx];
    if (range == null || range.$1 >= range.$2) continue;
    final int targetAnimIdx =
        (range.$1 + localAnimIdx).clamp(range.$1, range.$2 - 1);
    if (parentCompIdx >= 0 &&
        parentCompIdx < doc.compositions.length &&
        precompNodeId >= 0 &&
        precompNodeId < doc.compositions[parentCompIdx].nodes.length) {
      doc.compositions[parentCompIdx].nodes[precompNodeId]
          .precompAnimationIndex = targetAnimIdx;
    }
  }
}

void _attachNestedEventHints(IrDocument doc) {
  for (final IrVmListenerAction va in doc.vmListenerActions) {
    if (va.triggerKind != VmActionTriggerKind.nestedEvent) continue;
    if (va.targetNodeId <= 0 ||
        va.stateMachineIndex < 0 ||
        va.stateMachineIndex >= doc.stateMachines.length) {
      continue;
    }
    final int smComp = doc.stateMachines[va.stateMachineIndex].compositionIndex;
    for (int ni = 0; ni < doc.nestedStateMachines.length; ni++) {
      final IrNestedStateMachine nsm = doc.nestedStateMachines[ni];
      if (nsm.compositionIndex == smComp &&
          nsm.precompNodeId == va.targetNodeId) {
        va.eventFrame = (ni + 1).toDouble();
        break;
      }
    }
  }
}

Map<int, String> _collectArtboardEventNames(List<_RivObject> g) =>
    <int, String>{
      for (int oi = 0; oi < g.length; oi++)
        if (g[oi].typeKey == RiveTypeKey.event ||
            g[oi].typeKey == 131 ||
            g[oi].typeKey == 407)
          oi: g[oi].str(RivePropKey.name) ?? 'Event_$oi',
    };

List<double> _collectArtboardAnimDurationsSec(List<_RivObject> g) => <double>[
      for (final _RivObject o in g)
        if (o.typeKey == RiveTypeKey.linearAnimation)
          _computeLinearAnimDurationSec(o),
    ];

({
  List<(double w, double h)> sizes,
  List<(double ox, double oy)> origins,
  List<int> vmIds,
  List<Map<int, String>> eventNames,
  List<List<double>> animDurationsSec,
}) _collectArtboardMetadata(List<List<_RivObject>> effectiveArtboards) => (
      sizes: <(double, double)>[
        for (final List<_RivObject> g in effectiveArtboards)
          (
            g.first.flt(RivePropKey.width, 500.0),
            g.first.flt(RivePropKey.height, 500.0),
          ),
      ],
      origins: <(double, double)>[
        for (final List<_RivObject> g in effectiveArtboards)
          (
            g.first.flt(RivePropKey.artboardOriginX, 0.0),
            g.first.flt(RivePropKey.artboardOriginY, 0.0),
          ),
      ],
      vmIds: <int>[
        for (final List<_RivObject> g in effectiveArtboards)
          g.first.props.containsKey(583)
              ? g.first.u32(583, kNoResourceId)
              : kNoResourceId,
      ],
      eventNames: <Map<int, String>>[
        for (final List<_RivObject> g in effectiveArtboards)
          _collectArtboardEventNames(g),
      ],
      animDurationsSec: <List<double>>[
        for (final List<_RivObject> g in effectiveArtboards)
          _collectArtboardAnimDurationsSec(g),
      ],
    );

extension _RiveFrontendObjects on RiveFrontend {
  IrDocument _lowerRiveObjects(
    List<_RivObject> objects, {
    bool enableNativeSkins = true,
    String? artboardName,
    bool pruneUnusedArtboards = false,
    bool includeAudio = true,
  }) {
    final IrDocument doc = IrDocument(
      width: 500.0,
      height: 500.0,
      fps: 60.0,
      inPoint: 0.0,
      outPoint: 60.0,
      sourceFormat: 'rive',
    );
    final _ParsedRiveStream parsed = _parseGlobalObjectsAndArtboards(
      objects,
      doc,
      includeAudio: includeAudio,
    );
    if (parsed.artboardGroups.isEmpty) {
      doc.compositions
          .add(IrComposition(width: 500, height: 500, name: 'empty'));
      return doc;
    }

    final List<List<_RivObject>> selected = _selectAndPruneArtboards(
      parsed.artboardGroups,
      parsed.converters,
      artboardName,
      pruneUnusedArtboards,
    );
    final specialized = _specializeStretchedNestedLayouts(
      this,
      selected,
      parsed.converters,
      parsed.fontMetricsByRiveAssetId,
    );
    final List<List<_RivObject>> effectiveArtboards = specialized.artboards;
    final meta = _collectArtboardMetadata(effectiveArtboards);
    if (doc.viewModels.isNotEmpty) {
      doc.compositionViewModelIds.addAll(meta.vmIds);
    }

    final List<(int, int, int)> nestedStateMachines = <(int, int, int)>[];
    final List<_LiveNestedSmSpec> liveNestedSmSpecs = <_LiveNestedSmSpec>[];
    final List<_NestedRemapSpec> nestedRemapSpecs = <_NestedRemapSpec>[];
    final List<_LiveNestedSimpleSpec> liveNestedSimpleSpecs =
        <_LiveNestedSimpleSpec>[];
    final Map<int, (int start, int end)> animRangeByComp = <int, (int, int)>{};
    final Map<int, List<int>> smIndicesByComp = <int, List<int>>{};
    final Map<int, Map<(int vmIdx, int propIdx), double>>
        layoutVmNumberOverridesByComp = <int, Map<(int, int), double>>{};

    for (int abIdx = 0; abIdx < effectiveArtboards.length; abIdx++) {
      final int animStart = doc.animations.length;
      final int smStart = doc.stateMachines.length;
      _lowerArtboard(
        effectiveArtboards[abIdx],
        abIdx,
        doc,
        totalArtboards: effectiveArtboards.length,
        artboardSizes: meta.sizes,
        artboardOrigins: meta.origins,
        artboardVmIds: meta.vmIds,
        artboardEventNames: meta.eventNames,
        artboardAnimDurationsSec: meta.animDurationsSec,
        converters: parsed.converters,
        imageIdByRiveAssetId: parsed.imageIdByRiveAssetId,
        imageDeclaredSizeByDocIdx: parsed.imageDeclaredSizeByDocIdx,
        fontNameByRiveAssetId: parsed.fontNameByRiveAssetId,
        fontMetricsByRiveAssetId: parsed.fontMetricsByRiveAssetId,
        nestedStateMachinesOut: nestedStateMachines,
        liveNestedSmSpecsOut: liveNestedSmSpecs,
        liveNestedSimpleSpecsOut: liveNestedSimpleSpecs,
        nestedRemapSpecsOut: nestedRemapSpecs,
        specializedListItemByHost: specialized.specializedListItemByHost,
        layoutVmNumberOverridesByComp: layoutVmNumberOverridesByComp,
        enableNativeSkins: enableNativeSkins,
      );
      animRangeByComp[abIdx] = (animStart, doc.animations.length);
      smIndicesByComp[abIdx] = <int>[
        for (int s = smStart; s < doc.stateMachines.length; s++) s,
      ];
    }

    _resolveLiveNestedStateMachines(doc, liveNestedSmSpecs, smIndicesByComp);
    _synthesizeNestedSimpleStateMachines(
      doc,
      liveNestedSimpleSpecs,
      animRangeByComp,
    );
    _resolveNestedRemapAnimations(doc, nestedRemapSpecs, animRangeByComp);
    _attachNestedEventHints(doc);
    if (doc.nestedStateMachines.isEmpty) {
      _propagateNestedStateMachineEntryPoses(
        doc: doc,
        nestedStateMachines: nestedStateMachines,
        animRangeByComp: animRangeByComp,
        smIndicesByComp: smIndicesByComp,
      );
    }

    if (includeAudio && parsed.audioIdByRiveAssetId.isNotEmpty) {
      _emitRiveAudioCues(
        doc,
        effectiveArtboards,
        parsed.audioIdByRiveAssetId,
        parsed.audioVolumeByDocIdx,
      );
      if (parsed.scriptBytesByRiveAssetId.isNotEmpty) {
        _lowerRiveScriptedAudioToggles(
          doc,
          effectiveArtboards,
          parsed.audioIdByRiveAssetId,
          parsed.audioVolumeByDocIdx,
          parsed.scriptBytesByRiveAssetId,
        );
      }
    }

    if (doc.compositions.isNotEmpty) {
      doc.width = doc.compositions.first.width;
      doc.height = doc.compositions.first.height;
    }
    if (doc.animations.isNotEmpty) {
      doc.fps = doc.animations.first.fps;
      doc.inPoint = doc.animations.first.inPoint;
      doc.outPoint = doc.animations.first.outPoint;
    }
    return doc;
  }
}

void _emitRiveAudioCues(
  IrDocument doc,
  List<List<_RivObject>> effectiveArtboards,
  Map<int, int> audioIdByRiveAssetId,
  Map<int, double> audioVolumeByDocIdx,
) {
  for (int abIdx = 0; abIdx < effectiveArtboards.length; abIdx++) {
    final List<_RivObject> abObjs = effectiveArtboards[abIdx];
    final int sceneEnd = _findArtboardSceneEnd(abObjs);
    for (int oi = 0; oi < sceneEnd; oi++) {
      final _RivObject o = abObjs[oi];
      if (o.typeKey != RiveTypeKey.audioEvent) continue;
      final int rAssetId = o.u32(RivePropKey.audioEventAssetId, -1);
      final int? docAudioId = audioIdByRiveAssetId[rAssetId];
      if (docAudioId == null) continue;
      final String eventName = o.str(RivePropKey.name) ?? 'Event_$oi';
      final double assetVol = audioVolumeByDocIdx[docAudioId] ?? 1.0;
      final double eventVol = o.flt(RivePropKey.audioAssetVolume, 1.0);
      doc.audioCues.add(
        IrAudioCue(
          assetId: docAudioId,
          kind: AudioCueKind.oneShot,
          compositionIndex: abIdx,
          eventName: eventName,
          volume: (assetVol * eventVol).clamp(0.0, 1.0),
        ),
      );
    }
  }
}

bool _bytesContainsUtf8(Uint8List haystack, String needle) {
  if (needle.isEmpty) return false;
  final List<int> pat = utf8.encode(needle);
  final int limit = haystack.length - pat.length;
  if (limit < 0) return false;
  final int first = pat[0];
  for (int i = 0; i <= limit; i++) {
    if (haystack[i] != first) continue;
    bool matched = true;
    for (int j = 1; j < pat.length; j++) {
      if (haystack[i + j] != pat[j]) {
        matched = false;
        break;
      }
    }
    if (matched) return true;
  }
  return false;
}

typedef _ScriptAudioTarget = ({
  int docAudioId,
  String playEventName,
  bool hasExistingCue,
  double volume,
});

_ScriptAudioTarget? _findScriptAudioEventTarget(
  Uint8List bytecode,
  List<_RivObject> abObjs,
  int sceneEnd,
  Map<int, int> audioIdByRiveAssetId,
  Map<int, double> audioVolumeByDocIdx,
) {
  for (int oi = 0; oi < sceneEnd; oi++) {
    final _RivObject o = abObjs[oi];
    if (o.typeKey != RiveTypeKey.audioEvent) continue;
    final String? evName = o.str(RivePropKey.name);
    if (evName == null ||
        evName.isEmpty ||
        !_bytesContainsUtf8(bytecode, evName)) {
      continue;
    }
    final int? docAudioId =
        audioIdByRiveAssetId[o.u32(RivePropKey.audioEventAssetId, -1)];
    if (docAudioId == null) continue;
    return (
      docAudioId: docAudioId,
      playEventName: evName,
      hasExistingCue: true,
      volume: audioVolumeByDocIdx[docAudioId] ?? 1.0,
    );
  }
  return null;
}

_ScriptAudioTarget? _findScriptAudioAssetTarget(
  Uint8List bytecode,
  IrDocument doc,
  Map<int, double> audioVolumeByDocIdx,
) {
  for (int ai = 0; ai < doc.audioAssets.length; ai++) {
    final String? name = doc.audioAssets[ai].name;
    if (name != null && name.isNotEmpty && _bytesContainsUtf8(bytecode, name)) {
      return (
        docAudioId: ai,
        playEventName: name,
        hasExistingCue: false,
        volume: audioVolumeByDocIdx[ai] ?? 1.0,
      );
    }
  }
  return null;
}

_ScriptAudioTarget? _findScriptAudioTarget(
  Uint8List bytecode,
  List<_RivObject> abObjs,
  int sceneEnd,
  IrDocument doc,
  Map<int, int> audioIdByRiveAssetId,
  Map<int, double> audioVolumeByDocIdx,
) {
  if (!_bytesContainsUtf8(bytecode, 'Audio') ||
      !_bytesContainsUtf8(bytecode, 'play')) {
    return null;
  }
  return _findScriptAudioEventTarget(
        bytecode,
        abObjs,
        sceneEnd,
        audioIdByRiveAssetId,
        audioVolumeByDocIdx,
      ) ??
      _findScriptAudioAssetTarget(bytecode, doc, audioVolumeByDocIdx);
}

bool _isValidVmBoolPath(IrDocument doc, List<int> path) {
  if (path.length < 2) return false;
  int vmIdx = path[0];
  if (vmIdx < 0 || vmIdx >= doc.viewModels.length) return false;
  for (int i = 1; i < path.length; i++) {
    final IrViewModelDef vm = doc.viewModels[vmIdx];
    final int pi = path[i];
    if (pi < 0 || pi >= vm.properties.length) return false;
    final IrViewModelProperty prop = vm.properties[pi];
    if (i == path.length - 1) return prop.kind == ViewModelPropertyKind.boolean;
    if (prop.kind != ViewModelPropertyKind.viewModel) return false;
    vmIdx = prop.refIndex;
    if (vmIdx < 0 || vmIdx >= doc.viewModels.length) return false;
  }
  return false;
}

bool _defaultVmBoolAtPath(IrDocument doc, List<int> path) {
  if (path.length != 2) return false;
  final int vmIdx = path[0];
  final int propIdx = path[1];
  if (vmIdx < 0 || vmIdx >= doc.viewModels.length) return false;
  final int defLocal = doc.viewModels[vmIdx].defaultInstanceId;
  int seen = 0;
  IrViewModelInstance? target;
  for (final IrViewModelInstance inst in doc.viewModelInstances) {
    if (inst.viewModelIndex != vmIdx) continue;
    target ??= inst;
    if (seen == defLocal) {
      target = inst;
      break;
    }
    seen++;
  }
  if (target == null) return false;
  for (final IrViewModelInstanceValue val in target.values) {
    if (val.propertyIndex == propIdx) return val.intValue != 0;
  }
  return false;
}

List<int>? _findScriptBoundBoolVmPath(
  List<_RivObject> abObjs,
  int sceneEnd,
  int scriptedObjIdx,
  Uint8List bytecode,
  IrDocument doc,
) {
  for (int oi = 0; oi < sceneEnd; oi++) {
    final _RivObject o = abObjs[oi];
    if (o.typeKey != RiveTypeKey.scriptInputBoolean) continue;
    if (o.u32(RivePropKey.parentId, -1) != scriptedObjIdx) continue;
    final String? propName = o.str(RivePropKey.name);
    if (propName == null ||
        propName.isEmpty ||
        !_bytesContainsUtf8(bytecode, propName)) {
      continue;
    }
    for (final _RivObject db in o.dataBinds) {
      final List<int> path = db.pathIds(588);
      if (_isValidVmBoolPath(doc, path)) return path;
    }
  }
  return null;
}

void _appendScriptAudioToggleLayer(
  IrDocument doc, {
  required int smIdx,
  required int scriptedObjIdx,
  required List<int> vmPath,
  required bool defaultBool,
  required String playEventName,
  required String? stopEventName,
}) {
  final IrStateMachine sm = doc.stateMachines[smIdx];
  final int layerIdx = sm.layers.length;
  final IrStateMachineLayer layer = IrStateMachineLayer(
    name: '__script_audio_$scriptedObjIdx',
    states: <IrState>[
      IrState(kind: StateKind.entry),
      IrState(kind: StateKind.animation),
      IrState(kind: StateKind.animation),
    ],
    transitions: <IrStateTransition>[
      IrStateTransition(fromStateIndex: 0, toStateIndex: defaultBool ? 2 : 1),
      IrStateTransition(
        fromStateIndex: 1,
        toStateIndex: 2,
        startEvents: <String>[playEventName],
      ),
      IrStateTransition(
        fromStateIndex: 2,
        toStateIndex: 1,
        startEvents:
            stopEventName != null ? <String>[stopEventName] : const <String>[],
      ),
    ],
  );
  sm.layers.add(layer);
  doc.vmTransitionConditions.add(
    IrVmTransitionCondition(
      stateMachineIndex: smIdx,
      layerIndex: layerIdx,
      transitionIndex: 1,
      sourcePath: vmPath,
      kind: VmConditionKind.boolCompare,
      op: ConditionOp.equal,
      compareInt: 1,
    ),
  );
  doc.vmTransitionConditions.add(
    IrVmTransitionCondition(
      stateMachineIndex: smIdx,
      layerIndex: layerIdx,
      transitionIndex: 2,
      sourcePath: vmPath,
      kind: VmConditionKind.boolCompare,
      op: ConditionOp.equal,
      compareInt: 0,
    ),
  );
}

void _lowerSingleScriptedAudioNode(
  IrDocument doc, {
  required int abIdx,
  required int smIdx,
  required List<_RivObject> abObjs,
  required int sceneEnd,
  required int scriptedObjIdx,
  required Uint8List bytecode,
  required Map<int, int> audioIdByRiveAssetId,
  required Map<int, double> audioVolumeByDocIdx,
}) {
  final _ScriptAudioTarget? target = _findScriptAudioTarget(
    bytecode,
    abObjs,
    sceneEnd,
    doc,
    audioIdByRiveAssetId,
    audioVolumeByDocIdx,
  );
  if (target == null) return;
  final List<int>? vmPath = _findScriptBoundBoolVmPath(
    abObjs,
    sceneEnd,
    scriptedObjIdx,
    bytecode,
    doc,
  );
  if (vmPath == null) return;
  if (!target.hasExistingCue) {
    doc.audioCues.add(
      IrAudioCue(
        assetId: target.docAudioId,
        kind: AudioCueKind.oneShot,
        compositionIndex: abIdx,
        eventName: target.playEventName,
        volume: target.volume,
      ),
    );
  }
  final String? stopEventName = _bytesContainsUtf8(bytecode, 'stop')
      ? '__script_audio_stop_${abIdx}_$scriptedObjIdx'
      : null;
  if (stopEventName != null) {
    doc.audioCues.add(
      IrAudioCue(
        assetId: target.docAudioId,
        kind: AudioCueKind.stop,
        compositionIndex: abIdx,
        eventName: stopEventName,
      ),
    );
  }
  _appendScriptAudioToggleLayer(
    doc,
    smIdx: smIdx,
    scriptedObjIdx: scriptedObjIdx,
    vmPath: vmPath,
    defaultBool: _defaultVmBoolAtPath(doc, vmPath),
    playEventName: target.playEventName,
    stopEventName: stopEventName,
  );
}

void _lowerRiveScriptedAudioToggles(
  IrDocument doc,
  List<List<_RivObject>> effectiveArtboards,
  Map<int, int> audioIdByRiveAssetId,
  Map<int, double> audioVolumeByDocIdx,
  Map<int, Uint8List> scriptBytesByRiveAssetId,
) {
  for (int abIdx = 0; abIdx < effectiveArtboards.length; abIdx++) {
    final int smIdx = doc.stateMachines.indexWhere(
      (IrStateMachine sm) => sm.compositionIndex == abIdx,
    );
    if (smIdx < 0) continue;
    final List<_RivObject> abObjs = effectiveArtboards[abIdx];
    final int sceneEnd = _findArtboardSceneEnd(abObjs);
    for (int oi = 0; oi < sceneEnd; oi++) {
      final _RivObject o = abObjs[oi];
      if (o.typeKey != RiveTypeKey.scriptedNode) continue;
      final Uint8List? bytecode =
          scriptBytesByRiveAssetId[o.u32(RivePropKey.scriptAssetId, -1)];
      if (bytecode == null) continue;
      _lowerSingleScriptedAudioNode(
        doc,
        abIdx: abIdx,
        smIdx: smIdx,
        abObjs: abObjs,
        sceneEnd: sceneEnd,
        scriptedObjIdx: oi,
        bytecode: bytecode,
        audioIdByRiveAssetId: audioIdByRiveAssetId,
        audioVolumeByDocIdx: audioVolumeByDocIdx,
      );
    }
  }
}
