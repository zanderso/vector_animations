// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Lowers an [IrDocument] into the immutable [VectorAnimationData] codec model
/// and emits VANIM binary bytes via [VectorAnimationsCodec].
library;

import 'dart:typed_data';

import 'package:vector_animations_codec/vector_animations_codec.dart';

import '../ir/ir.dart';

/// Backend emitter converting [IrDocument] to [VectorAnimationData] and VANIM
/// binary bytes.
final class CodecEmitter {
  /// Creates a [CodecEmitter].
  const CodecEmitter({this.codec = const VectorAnimationsCodec()});

  /// Underlying binary codec instance.
  final VectorAnimationsCodec codec;

  /// Converts [doc] into an immutable [VectorAnimationData] model with an
  /// interned string table.
  VectorAnimationData lowerToModel(IrDocument doc) {
    _validateTableBounds(doc);
    final _StringInterner interner = _StringInterner();
    final List<ImageAssetData> images = <ImageAssetData>[
      for (final IrImageAsset i in doc.images)
        ImageAssetData(
          format: i.format,
          width: i.width,
          height: i.height,
          bytes: i.bytes,
          nameId: interner.intern(i.name),
        ),
    ];
    final List<GeometryData> geometries = <GeometryData>[
      for (final IrGeometry g in doc.geometries) _lowerGeometry(g),
    ];
    final List<ShaderData> shaders = <ShaderData>[
      for (final IrShader s in doc.shaders) _lowerShader(s, interner),
    ];
    final List<PaintData> paints = <PaintData>[
      for (final IrPaint p in doc.paints) _lowerPaint(p),
    ];
    final List<TextConfigData> textConfigs = <TextConfigData>[
      for (final IrTextConfig t in doc.textConfigs)
        _lowerTextConfig(t, interner),
    ];
    final List<FontAssetData> fonts = <FontAssetData>[
      for (final IrFontAsset f in doc.fonts)
        FontAssetData(nameId: interner.intern(f.name), bytes: f.bytes),
    ];
    final List<EffectData> effects = <EffectData>[
      for (final IrEffect e in doc.effects)
        EffectData(
          kind: e.kind,
          params: Float32List.fromList(e.params),
          intParams:
              e.intParams.isEmpty ? null : Uint32List.fromList(e.intParams),
        ),
    ];
    final List<CompositionData> compositions = <CompositionData>[
      for (final IrComposition c in doc.compositions)
        _lowerComposition(c, interner),
    ];
    final List<AnimationClipData> animations = <AnimationClipData>[
      for (final IrAnimation a in doc.animations) _lowerAnimation(a, interner),
    ];
    final List<StateMachineData> stateMachines = <StateMachineData>[
      for (final IrStateMachine sm in doc.stateMachines)
        _lowerStateMachine(sm, interner),
    ];
    final List<GeometrySkinData> skins = <GeometrySkinData>[
      for (final IrGeometrySkin s in doc.skins) _lowerSkin(s),
    ];
    final List<LiveConstraintData> liveConstraints = <LiveConstraintData>[
      for (final IrLiveConstraint lc in doc.liveConstraints)
        _lowerLiveConstraint(lc),
    ];

    return VectorAnimationData(
      width: doc.width,
      height: doc.height,
      fps: doc.fps,
      inPoint: doc.inPoint,
      outPoint: doc.outPoint,
      flags: doc.codecFlags,
      strings: interner.strings,
      images: images,
      geometries: geometries,
      shaders: shaders,
      paints: paints,
      textConfigs: textConfigs,
      effects: effects,
      compositions: compositions,
      animations: animations,
      stateMachines: stateMachines,
      skins: skins,
      fonts: fonts,
      viewModelEnums: _lowerViewModelEnums(doc.viewModelEnums, interner),
      viewModels: _lowerViewModels(doc.viewModels, interner),
      viewModelInstances:
          _lowerViewModelInstances(doc.viewModelInstances, interner),
      compositionViewModelIds: List<int>.of(doc.compositionViewModelIds),
      dataBindings: _lowerDataBindings(doc.dataBindings),
      artboardLists: _lowerArtboardLists(doc.artboardLists),
      vmTransitionConditions:
          _lowerVmTransitionConditions(doc.vmTransitionConditions, interner),
      vmListenerActions:
          _lowerVmListenerActions(doc.vmListenerActions, interner),
      nestedStateMachines: _lowerNestedStateMachines(doc.nestedStateMachines),
      followPaths: _lowerFollowPaths(doc.followPaths),
      liveConstraints: liveConstraints,
      liveFlexNodes: _lowerLiveFlexNodes(doc.liveFlexNodes),
      audioAssets: _lowerAudioAssets(doc.audioAssets, interner),
      audioCues: _lowerAudioCues(doc.audioCues, interner),
      defaultCompositionIndex: doc.defaultCompositionIndex,
      defaultAnimationIndex: doc.defaultAnimationIndex,
    );
  }

  /// Lowers [doc] and encodes it into a VANIM binary byte buffer.
  Uint8List emitBytes(IrDocument doc) => codec.encode(lowerToModel(doc));
}

List<AudioAssetData> _lowerAudioAssets(
  List<IrAudioAsset> assets,
  _StringInterner interner,
) =>
    <AudioAssetData>[
      for (final IrAudioAsset a in assets) _lowerAudioAsset(a, interner),
    ];

List<AudioCueData> _lowerAudioCues(
  List<IrAudioCue> cues,
  _StringInterner interner,
) =>
    <AudioCueData>[
      for (final IrAudioCue c in cues) _lowerAudioCue(c, interner),
    ];

AudioAssetData _lowerAudioAsset(IrAudioAsset a, _StringInterner interner) {
  final int nameId = interner.intern(a.name);
  final Uint8List? raw = a.bytes;
  if (raw == null) {
    return AudioAssetData.external(
      format: a.format,
      nameId: nameId,
      durationMs: a.durationMs,
    );
  }
  return AudioAssetData(
    format: a.format,
    bytes: raw,
    nameId: nameId,
    durationMs: a.durationMs,
  );
}

AudioCueData _lowerAudioCue(IrAudioCue c, _StringInterner interner) =>
    AudioCueData(
      assetId: c.assetId,
      kind: c.kind,
      compositionIndex: c.compositionIndex,
      animationIndex: c.animationIndex ?? kNoResourceId,
      eventNameId: interner.intern(c.eventName),
      startFrame: c.startFrame,
      endFrame: c.endFrame,
      clipOffsetMs: c.clipOffsetMs,
      volume: c.volume,
      loop: c.loop,
    );

final class _StringInterner {
  final List<String> strings = <String>[];
  final Map<String, int> _map = <String, int>{};

  int intern(String? value, {bool allowEmpty = false}) {
    if (value == null || (!allowEmpty && value.isEmpty)) return kNoResourceId;
    return _map.putIfAbsent(value, () {
      if (strings.length > kMaxResourceId) {
        throw StateError(
          'VANIM string table exceeds uint16 limit ($kMaxResourceId entries).',
        );
      }
      final int id = strings.length;
      strings.add(value);
      return id;
    });
  }
}

void _validateTableBounds(IrDocument doc) {
  final List<(String, int)> tables = <(String, int)>[
    ('images', doc.images.length),
    ('geometries', doc.geometries.length),
    ('shaders', doc.shaders.length),
    ('paints', doc.paints.length),
    ('textConfigs', doc.textConfigs.length),
    ('fonts', doc.fonts.length),
    ('audioAssets', doc.audioAssets.length),
    ('effects', doc.effects.length),
    ('compositions', doc.compositions.length),
    ('animations', doc.animations.length),
    ('viewModels', doc.viewModels.length),
  ];
  for (final (String name, int length) in tables) {
    if (length > kMaxResourceId) {
      throw StateError(
        'VANIM $name table ($length entries) exceeds uint16 limit '
        '($kMaxResourceId).',
      );
    }
  }
}

Float32List? _f32OrNull(List<double>? values) =>
    values == null ? null : Float32List.fromList(values);

Float32List? _nonEmptyF32(List<double> values) =>
    values.isEmpty ? null : Float32List.fromList(values);

Uint16List? _u16OrNull(List<int>? values) =>
    values == null ? null : Uint16List.fromList(values);

Uint16List? _nonEmptyU16(List<int>? values) =>
    values == null || values.isEmpty ? null : Uint16List.fromList(values);

GeometryData _lowerGeometry(IrGeometry g) => GeometryData(
      kind: g.kind,
      fillRule: g.fillRule,
      verbs: g.verbs.isEmpty ? null : Uint8List.fromList(g.verbs),
      coordinates: _nonEmptyF32(g.coordinates),
      params: _nonEmptyF32(g.params),
      indices: _nonEmptyU16(g.indices),
    );

ShaderData _lowerShader(IrShader s, _StringInterner interner) => ShaderData(
      kind: s.kind,
      tileMode: s.tileMode,
      startX: s.startX,
      startY: s.startY,
      endX: s.endX,
      endY: s.endY,
      radius: s.radius,
      focalX: s.focalX,
      focalY: s.focalY,
      focalRadius: s.focalRadius,
      colors: s.colors.isEmpty ? null : Uint32List.fromList(s.colors),
      stops: _nonEmptyF32(s.stops),
      transform: _f32OrNull(s.transform),
      customShaderNameId: interner.intern(s.customShaderName),
      customUniforms: _nonEmptyF32(s.customUniforms),
    );

PaintData _lowerPaint(IrPaint p) => PaintData(
      style: p.style,
      color: p.color,
      opacity: p.opacity,
      blendMode: p.blendMode,
      shaderId: p.shaderId ?? kNoResourceId,
      strokeWidth: p.strokeWidth,
      strokeCap: p.strokeCap,
      strokeJoin: p.strokeJoin,
      miterLimit: p.miterLimit,
      dashArray: _f32OrNull(p.dashArray),
      dashOffset: p.dashOffset,
    );

TextConfigData _lowerTextConfig(IrTextConfig t, _StringInterner interner) =>
    TextConfigData(
      textId: interner.intern(t.text, allowEmpty: true),
      fontFamilyId: interner.intern(t.fontFamily),
      fontSize: t.fontSize,
      fontWeight: t.fontWeight,
      italic: t.italic,
      letterSpacing: t.letterSpacing,
      lineHeight: t.lineHeight,
      textAlign: t.textAlign,
      fillPaintId: t.fillPaintId ?? kNoResourceId,
      strokePaintId: t.strokePaintId ?? kNoResourceId,
      boxWidth: t.boxWidth,
      boxHeight: t.boxHeight,
      verticalAlign: t.verticalAlign,
      baselineMode: t.baselineMode,
      overflow: t.overflow,
      strokeFirst: t.strokeFirst,
      runs: <TextRunData>[
        for (final IrTextRun r in t.runs) _lowerTextRun(r, interner),
      ],
    );

TextRunData _lowerTextRun(IrTextRun r, _StringInterner interner) => TextRunData(
      textId: interner.intern(r.text, allowEmpty: true),
      fontFamilyId: interner.intern(r.fontFamily),
      fontSize: r.fontSize,
      fontWeight: r.fontWeight,
      italic: r.italic,
      letterSpacing: r.letterSpacing,
      fillPaintId: r.fillPaintId ?? kNoResourceId,
      strokePaintId: r.strokePaintId ?? kNoResourceId,
      blurSigma: r.blurSigma,
      strokeFirst: r.strokeFirst,
      extraFillPaintIds: r.extraFillPaintIds.isEmpty
          ? const <int>[]
          : List<int>.of(r.extraFillPaintIds),
      extraFillBlurSigmas: r.extraFillBlurSigmas.isEmpty
          ? const <double>[]
          : List<double>.of(r.extraFillBlurSigmas),
    );

CompositionData _lowerComposition(IrComposition c, _StringInterner interner) =>
    CompositionData(
      nameId: interner.intern(c.name),
      width: c.width,
      height: c.height,
      clipToBounds: c.clipToBounds,
      nodes: <NodeData>[
        for (final IrNode n in c.nodes) _lowerNode(n, interner),
      ],
    );

NodeData _lowerNode(IrNode n, _StringInterner interner) => NodeData(
      id: n.id,
      kind: n.kind,
      parentIndex: n.parentId,
      nameId: interner.intern(n.name),
      inFrame: n.inFrame,
      outFrame: n.outFrame,
      visible: n.visible,
      opacity: n.opacity,
      blendMode: n.blendMode,
      transform: TransformData(
        anchorX: n.transform.anchorX,
        anchorY: n.transform.anchorY,
        posX: n.transform.posX,
        posY: n.transform.posY,
        scaleX: n.transform.scaleX,
        scaleY: n.transform.scaleY,
        rotation: n.transform.rotation,
        skew: n.transform.skew,
        skewAxis: n.transform.skewAxis,
        affineMatrix: _f32OrNull(n.transform.affineMatrix),
      ),
      matteMode: n.matteMode,
      matteSourceNodeIndex: n.matteSourceNodeId,
      isMatteSource: n.isMatteSource,
      masks: <MaskData>[
        for (final IrMask m in n.masks)
          MaskData(
            geometryId: m.geometryId,
            mode: m.mode,
            inverted: m.inverted,
            opacity: m.opacity,
          ),
      ],
      effectIds: List<int>.of(n.effectIds),
      isStaticSubtree: n.isStaticSubtree,
      geometryIds: List<int>.of(n.geometryIds),
      paintIds: List<int>.of(n.paintIds),
      imageId: n.imageId ?? kNoResourceId,
      imageWidth: n.imageWidth,
      imageHeight: n.imageHeight,
      textConfigId: n.textConfigId ?? kNoResourceId,
      precompIndex: n.precompIndex ?? kNoResourceId,
      precompStartTime: n.precompStartTime,
      precompAnimationIndex: n.precompAnimationIndex ?? kNoResourceId,
      boneLength: n.boneLength,
      motionPathGeometryId: n.motionPathGeometryId ?? kNoResourceId,
      motionAutoOrient: n.motionAutoOrient,
      soloActiveChild: n.soloActiveChild,
      skinBinding: n.skinBinding,
    );

AnimationClipData _lowerAnimation(IrAnimation a, _StringInterner interner) =>
    AnimationClipData(
      nameId: interner.intern(a.name),
      compositionIndex: a.compositionIndex,
      fps: a.fps,
      inPoint: a.inPoint,
      outPoint: a.outPoint,
      loopMode: a.loopMode,
      speed: a.speed,
      tracks: <TrackData>[
        for (final IrTrack t in a.tracks) _lowerTrack(t, interner),
      ],
      events: <AnimationEventData>[
        for (final IrAnimationEvent ev in a.events)
          AnimationEventData(
            frame: ev.frame,
            nameId: interner.intern(ev.name),
          ),
      ],
    );

TrackData _lowerTrack(IrTrack t, _StringInterner interner) => TrackData(
      targetKind: t.targetKind,
      compositionIndex: t.compositionIndex,
      targetId: t.targetId,
      property: t.property,
      valueType: t.valueType,
      keyframes: <KeyframeData>[
        for (final IrKeyframe k in t.keyframes)
          KeyframeData(
            frame: k.frame,
            valueType: k.valueType,
            interpolation: k.interpolation,
            easingX1: k.easingX1,
            easingY1: k.easingY1,
            easingX2: k.easingX2,
            easingY2: k.easingY2,
            scalarValue: k.scalarValue,
            vec2X: k.vec2X,
            vec2Y: k.vec2Y,
            colorValue: k.colorValue,
            boolValue: k.boolValue,
            intValue: k.stringValue != null
                ? interner.intern(k.stringValue, allowEmpty: true)
                : k.intValue,
            floatListValue: _f32OrNull(k.floatListValue),
            spatialOutX: k.spatialOutX,
            spatialOutY: k.spatialOutY,
            spatialInX: k.spatialInX,
            spatialInY: k.spatialInY,
            hasSpatialTangents: k.hasSpatialTangents,
          ),
      ],
    );

StateMachineData _lowerStateMachine(
  IrStateMachine sm,
  _StringInterner interner,
) =>
    StateMachineData(
      nameId: interner.intern(sm.name),
      compositionIndex: sm.compositionIndex,
      inputs: <StateMachineInputData>[
        for (final IrStateMachineInput inp in sm.inputs)
          StateMachineInputData(
            nameId: interner.intern(inp.name),
            kind: inp.kind,
            defaultBool: inp.defaultBool,
            defaultNumber: inp.defaultNumber,
          ),
      ],
      layers: <StateMachineLayerData>[
        for (final IrStateMachineLayer l in sm.layers)
          _lowerStateMachineLayer(l, interner),
      ],
      listeners: <StateMachineListenerData>[
        for (final IrStateMachineListener lst in sm.listeners)
          StateMachineListenerData(
            targetNodeIndex: lst.targetNodeId,
            event: lst.event,
            inputIndex: lst.inputIndex,
            boolValue: lst.boolValue,
            toggleBool: lst.toggleBool,
            numberValue: lst.numberValue,
            nestedPrecompNodeIndex: lst.nestedPrecompNodeId ?? kNoResourceId,
            fireEventNameId: interner.intern(lst.fireEventName),
            listenEventNameId: interner.intern(lst.listenEventName),
            alignTargetNodeIndex: lst.alignTargetNodeId ?? kNoResourceId,
          ),
      ],
    );

StateMachineLayerData _lowerStateMachineLayer(
  IrStateMachineLayer l,
  _StringInterner interner,
) =>
    StateMachineLayerData(
      nameId: interner.intern(l.name),
      states: <StateData>[
        for (final IrState st in l.states) _lowerState(st, interner),
      ],
      transitions: <StateTransitionData>[
        for (final IrStateTransition tr in l.transitions)
          _lowerStateTransition(tr, interner),
      ],
    );

StateData _lowerState(IrState st, _StringInterner interner) => StateData(
      kind: st.kind,
      nameId: interner.intern(st.name),
      animationIndex: st.animationIndex ?? kNoResourceId,
      speed: st.speed,
      blendInputIndex: st.blendInputIndex ?? kNoResourceId,
      blendVmPath: _nonEmptyU16(st.blendVmPath),
      blendAdditive: st.blendAdditive,
      enterEventNameIds: <int>[
        for (final String ev in st.enterEvents) interner.intern(ev),
      ],
      exitEventNameIds: <int>[
        for (final String ev in st.exitEvents) interner.intern(ev),
      ],
      blendChildren: <Blend1DChildData>[
        for (final IrBlend1DChild bc in st.blendChildren)
          Blend1DChildData(
            animationIndex: bc.animationIndex,
            value: bc.value,
            mixVmPath: _nonEmptyU16(bc.mixVmPath),
          ),
      ],
    );

StateTransitionData _lowerStateTransition(
  IrStateTransition tr,
  _StringInterner interner,
) =>
    StateTransitionData(
      fromStateIndex: tr.fromStateIndex,
      toStateIndex: tr.toStateIndex,
      durationSeconds: tr.durationSeconds,
      hasExitTime: tr.hasExitTime,
      exitTimeNormalized: tr.exitTimeNormalized,
      hasCubicEasing: tr.hasCubicEasing,
      hasElasticEasing: tr.hasElasticEasing,
      enableEarlyExit: tr.enableEarlyExit,
      easingX1: tr.easingX1,
      easingY1: tr.easingY1,
      easingX2: tr.easingX2,
      easingY2: tr.easingY2,
      conditions: <TransitionConditionData>[
        for (final IrTransitionCondition c in tr.conditions)
          TransitionConditionData(
            inputIndex: c.inputIndex,
            op: c.op,
            boolValue: c.boolValue,
            numberValue: c.numberValue,
          ),
      ],
      startEventNameIds: <int>[
        for (final String ev in tr.startEvents) interner.intern(ev),
      ],
      endEventNameIds: <int>[
        for (final String ev in tr.endEvents) interner.intern(ev),
      ],
    );

GeometrySkinData _lowerSkin(IrGeometrySkin s) => GeometrySkinData(
      compositionIndex: s.compositionIndex,
      shapeNodeIndex: s.shapeNodeIndex,
      geometryId: s.geometryId,
      tendonBoneNodeIndices: Uint16List.fromList(s.tendonBoneNodeIndices),
      tendonInvBindMatrices: Float32List.fromList(s.tendonInvBindMatrices),
      baseCoords: Float32List.fromList(s.baseCoords),
      packedBoneIndices: Uint32List.fromList(s.packedBoneIndices),
      packedWeights: Uint32List.fromList(s.packedWeights),
    );

LiveConstraintData _lowerLiveConstraint(IrLiveConstraint lc) =>
    LiveConstraintData(
      kind: lc.kind,
      compositionIndex: lc.compositionIndex,
      ownerNodeIndex: lc.ownerNodeId,
      targetNodeIndex: lc.targetNodeId,
      secondaryNodeIndex: lc.secondaryNodeId,
      flags: lc.flags,
      param0: lc.param0,
      param1: lc.param1,
      param2: lc.param2,
      param3: lc.param3,
      clampFlags: lc.clampFlags,
      minX: lc.minX,
      maxX: lc.maxX,
      minY: lc.minY,
      maxY: lc.maxY,
    );

List<ViewModelEnumData> _lowerViewModelEnums(
  List<IrViewModelEnum> enums,
  _StringInterner interner,
) =>
    <ViewModelEnumData>[
      for (final IrViewModelEnum e in enums)
        ViewModelEnumData(
          nameId: interner.intern(e.name),
          valueNameIds: <int>[
            for (final String v in e.values) interner.intern(v),
          ],
        ),
    ];

List<ViewModelDefData> _lowerViewModels(
  List<IrViewModelDef> viewModels,
  _StringInterner interner,
) =>
    <ViewModelDefData>[
      for (final IrViewModelDef vm in viewModels)
        ViewModelDefData(
          nameId: interner.intern(vm.name),
          defaultInstanceId: vm.defaultInstanceId,
          properties: <ViewModelPropertyData>[
            for (final IrViewModelProperty p in vm.properties)
              ViewModelPropertyData(
                nameId: interner.intern(p.name),
                kind: p.kind,
                refIndex: p.refIndex,
              ),
          ],
        ),
    ];

List<ViewModelInstanceData> _lowerViewModelInstances(
  List<IrViewModelInstance> instances,
  _StringInterner interner,
) =>
    <ViewModelInstanceData>[
      for (final IrViewModelInstance inst in instances)
        ViewModelInstanceData(
          nameId: interner.intern(inst.name),
          viewModelIndex: inst.viewModelIndex,
          values: <ViewModelInstanceValueData>[
            for (final IrViewModelInstanceValue v in inst.values)
              ViewModelInstanceValueData(
                propertyIndex: v.propertyIndex,
                numberValue: v.numberValue,
                intValue: v.intValue,
                stringValueId: interner.intern(v.stringValue, allowEmpty: true),
                listItemInstanceIndices: v.listItemInstanceIndices.isEmpty
                    ? const <int>[]
                    : List<int>.of(v.listItemInstanceIndices),
              ),
          ],
        ),
    ];

List<DataBindData> _lowerDataBindings(List<IrDataBind> bindings) =>
    <DataBindData>[
      for (final IrDataBind db in bindings)
        DataBindData(
          compositionIndex: db.compositionIndex,
          targetKind: db.targetKind,
          targetId: db.targetId,
          targetSubId: db.targetSubId,
          sourcePath: Uint16List.fromList(db.sourcePath),
          converterKind: db.converterKind,
          converterParam: db.converterParam,
          converterChain: db.converterChain.isEmpty
              ? const <DataConverterStepData>[]
              : List<DataConverterStepData>.of(db.converterChain),
        ),
    ];

List<ArtboardListData> _lowerArtboardLists(List<IrArtboardList> lists) =>
    <ArtboardListData>[
      for (final IrArtboardList al in lists)
        ArtboardListData(
          compositionIndex: al.compositionIndex,
          hostNodeIndex: al.hostNodeId,
          itemCompositionIndex: al.itemCompositionIndex,
          maxItems: al.maxItems,
          sourcePath: Uint16List.fromList(al.sourcePath),
        ),
    ];

List<VmTransitionConditionData> _lowerVmTransitionConditions(
  List<IrVmTransitionCondition> conditions,
  _StringInterner interner,
) =>
    <VmTransitionConditionData>[
      for (final IrVmTransitionCondition vc in conditions)
        VmTransitionConditionData(
          stateMachineIndex: vc.stateMachineIndex,
          layerIndex: vc.layerIndex,
          transitionIndex: vc.transitionIndex,
          sourcePath: Uint16List.fromList(vc.sourcePath),
          kind: vc.kind,
          op: vc.op,
          compareValue: vc.compareValue,
          compareInt: vc.compareInt,
          compareToListIndex: vc.compareToListIndex,
          rhsSourcePath: _u16OrNull(vc.rhsSourcePath),
          compareStringId: interner.intern(vc.compareString, allowEmpty: true),
        ),
    ];

List<VmListenerActionData> _lowerVmListenerActions(
  List<IrVmListenerAction> actions,
  _StringInterner interner,
) =>
    <VmListenerActionData>[
      for (final IrVmListenerAction va in actions)
        VmListenerActionData(
          triggerKind: va.triggerKind,
          op: va.op,
          targetPath: Uint16List.fromList(va.targetPath),
          stateMachineIndex: va.stateMachineIndex,
          targetNodeIndex: va.targetNodeId,
          pointerEvent: va.pointerEvent,
          animationIndex: va.triggerKind == VmActionTriggerKind.nestedEvent
              ? interner.intern(va.eventName)
              : va.animationIndex,
          eventFrame: va.eventFrame,
          valuePath: _u16OrNull(va.valuePath),
          stringValueId: interner.intern(va.stringValue, allowEmpty: true),
          numberValue: va.numberValue,
          intValue: va.intValue,
        ),
    ];

List<NestedStateMachineData> _lowerNestedStateMachines(
  List<IrNestedStateMachine> nested,
) =>
    <NestedStateMachineData>[
      for (final IrNestedStateMachine nsm in nested)
        NestedStateMachineData(
          compositionIndex: nsm.compositionIndex,
          precompNodeIndex: nsm.precompNodeId,
          targetStateMachineIndex: nsm.targetStateMachineIndex,
          boundVmPath: _u16OrNull(nsm.boundVmPath),
          initialInputs: List<NestedInputInitData>.of(nsm.initialInputs),
          speed: nsm.speed,
        ),
    ];

List<FollowPathConstraintData> _lowerFollowPaths(
  List<IrFollowPath> followPaths,
) =>
    <FollowPathConstraintData>[
      for (final IrFollowPath fp in followPaths)
        FollowPathConstraintData(
          compositionIndex: fp.compositionIndex,
          ownerNodeIndex: fp.ownerNodeId,
          pathGeometryId: fp.pathGeometryId,
          pathShapeNodeIndex: fp.pathShapeNodeId,
          defaultDistance: fp.defaultDistance,
          strength: fp.strength,
          orient: fp.orient,
          offset: fp.offset,
        ),
    ];

List<LiveFlexNodeData> _lowerLiveFlexNodes(List<IrLiveFlexNode> nodes) =>
    <LiveFlexNodeData>[
      for (final IrLiveFlexNode lf in nodes)
        LiveFlexNodeData(
          compositionIndex: lf.compositionIndex,
          nodeIndex: lf.nodeId,
          parentFlexIndex: lf.parentFlexIndex,
          rectGeometryIndex: lf.rectGeometryId,
          direction: lf.direction,
          wrap: lf.wrap,
          hAlign: lf.hAlign,
          vAlign: lf.vAlign,
          justifyMode: lf.justifyMode,
          widthScaleType: lf.widthScaleType,
          heightScaleType: lf.heightScaleType,
          widthUnit: lf.widthUnit,
          heightUnit: lf.heightUnit,
          alignSelf: lf.alignSelf,
          isAbsolute: lf.isAbsolute,
          clipToBounds: lf.clipToBounds,
          baseWidth: lf.baseWidth,
          baseHeight: lf.baseHeight,
          maxWidth: lf.maxWidth,
          maxHeight: lf.maxHeight,
          padLeft: lf.padLeft,
          padRight: lf.padRight,
          padTop: lf.padTop,
          padBottom: lf.padBottom,
          marginLeft: lf.marginLeft,
          marginRight: lf.marginRight,
          marginTop: lf.marginTop,
          marginBottom: lf.marginBottom,
          gapH: lf.gapH,
          gapV: lf.gapV,
          flexGrow: lf.flexGrow,
          flexShrink: lf.flexShrink,
          textNodeIndex: lf.textNodeIndex,
          posEdgeUnits: lf.posEdgeUnits,
          posLeft: lf.posLeft,
          posRight: lf.posRight,
          posTop: lf.posTop,
          posBottom: lf.posBottom,
        ),
    ];
