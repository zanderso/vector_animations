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
    final List<String> strings = <String>[];
    final Map<String, int> stringMap = <String, int>{};

    int intern(String? value, {bool allowEmpty = false}) {
      if (value == null || (!allowEmpty && value.isEmpty)) return kNoResourceId;
      return stringMap.putIfAbsent(value, () {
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

    void checkU16Table(String name, int length) {
      if (length > kMaxResourceId) {
        throw StateError(
          'VANIM $name table ($length entries) exceeds uint16 limit '
          '($kMaxResourceId).',
        );
      }
    }

    checkU16Table('images', doc.images.length);
    checkU16Table('geometries', doc.geometries.length);
    checkU16Table('shaders', doc.shaders.length);
    checkU16Table('paints', doc.paints.length);
    checkU16Table('textConfigs', doc.textConfigs.length);
    checkU16Table('fonts', doc.fonts.length);
    checkU16Table('effects', doc.effects.length);
    checkU16Table('compositions', doc.compositions.length);
    checkU16Table('animations', doc.animations.length);
    checkU16Table('viewModels', doc.viewModels.length);

    final List<ImageAssetData> images = doc.images
        .map(
          (IrImageAsset i) => ImageAssetData(
            format: i.format,
            width: i.width,
            height: i.height,
            bytes: i.bytes,
            nameId: intern(i.name),
          ),
        )
        .toList();

    final List<GeometryData> geometries = doc.geometries
        .map(
          (IrGeometry g) => GeometryData(
            kind: g.kind,
            fillRule: g.fillRule,
            verbs: g.verbs.isEmpty ? null : Uint8List.fromList(g.verbs),
            coordinates: g.coordinates.isEmpty
                ? null
                : Float32List.fromList(g.coordinates),
            params: g.params.isEmpty ? null : Float32List.fromList(g.params),
            indices: g.indices.isEmpty ? null : Uint16List.fromList(g.indices),
          ),
        )
        .toList();

    final List<ShaderData> shaders = doc.shaders
        .map(
          (IrShader s) => ShaderData(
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
            stops: s.stops.isEmpty ? null : Float32List.fromList(s.stops),
            transform:
                s.transform == null ? null : Float32List.fromList(s.transform!),
            customShaderNameId: intern(s.customShaderName),
            customUniforms: s.customUniforms.isEmpty
                ? null
                : Float32List.fromList(s.customUniforms),
          ),
        )
        .toList();

    final List<PaintData> paints = doc.paints
        .map(
          (IrPaint p) => PaintData(
            style: p.style,
            color: p.color,
            opacity: p.opacity,
            blendMode: p.blendMode,
            shaderId: p.shaderId ?? kNoResourceId,
            strokeWidth: p.strokeWidth,
            strokeCap: p.strokeCap,
            strokeJoin: p.strokeJoin,
            miterLimit: p.miterLimit,
            dashArray:
                p.dashArray == null ? null : Float32List.fromList(p.dashArray!),
            dashOffset: p.dashOffset,
          ),
        )
        .toList();

    final List<TextConfigData> textConfigs = doc.textConfigs
        .map(
          (IrTextConfig t) => TextConfigData(
            textId: intern(t.text, allowEmpty: true),
            fontFamilyId: intern(t.fontFamily),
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
            runs: t.runs
                .map(
                  (IrTextRun r) => TextRunData(
                    textId: intern(r.text, allowEmpty: true),
                    fontFamilyId: intern(r.fontFamily),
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
                  ),
                )
                .toList(),
          ),
        )
        .toList();

    final List<FontAssetData> fonts = doc.fonts
        .map(
          (IrFontAsset f) => FontAssetData(
            nameId: intern(f.name),
            bytes: f.bytes,
          ),
        )
        .toList();

    final List<EffectData> effects = doc.effects
        .map(
          (IrEffect e) => EffectData(
            kind: e.kind,
            params: Float32List.fromList(e.params),
            intParams:
                e.intParams.isEmpty ? null : Uint32List.fromList(e.intParams),
          ),
        )
        .toList();

    final List<CompositionData> compositions = doc.compositions
        .map(
          (IrComposition c) => CompositionData(
            nameId: intern(c.name),
            width: c.width,
            height: c.height,
            clipToBounds: c.clipToBounds,
            nodes: c.nodes
                .map(
                  (IrNode n) => NodeData(
                    id: n.id,
                    kind: n.kind,
                    parentIndex: n.parentId,
                    nameId: intern(n.name),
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
                      affineMatrix: n.transform.affineMatrix == null
                          ? null
                          : Float32List.fromList(n.transform.affineMatrix!),
                    ),
                    matteMode: n.matteMode,
                    matteSourceNodeIndex: n.matteSourceNodeId,
                    isMatteSource: n.isMatteSource,
                    masks: n.masks
                        .map(
                          (IrMask m) => MaskData(
                            geometryId: m.geometryId,
                            mode: m.mode,
                            inverted: m.inverted,
                            opacity: m.opacity,
                          ),
                        )
                        .toList(),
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
                    precompAnimationIndex:
                        n.precompAnimationIndex ?? kNoResourceId,
                    boneLength: n.boneLength,
                    motionPathGeometryId:
                        n.motionPathGeometryId ?? kNoResourceId,
                    motionAutoOrient: n.motionAutoOrient,
                    soloActiveChild: n.soloActiveChild,
                    skinBinding: n.skinBinding,
                  ),
                )
                .toList(),
          ),
        )
        .toList();

    final List<AnimationClipData> animations = doc.animations
        .map(
          (IrAnimation a) => AnimationClipData(
            nameId: intern(a.name),
            compositionIndex: a.compositionIndex,
            fps: a.fps,
            inPoint: a.inPoint,
            outPoint: a.outPoint,
            loopMode: a.loopMode,
            speed: a.speed,
            tracks: a.tracks
                .map(
                  (IrTrack t) => TrackData(
                    targetKind: t.targetKind,
                    compositionIndex: t.compositionIndex,
                    targetId: t.targetId,
                    property: t.property,
                    valueType: t.valueType,
                    keyframes: t.keyframes
                        .map(
                          (IrKeyframe k) => KeyframeData(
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
                                ? intern(k.stringValue, allowEmpty: true)
                                : k.intValue,
                            floatListValue: k.floatListValue == null
                                ? null
                                : Float32List.fromList(k.floatListValue!),
                            spatialOutX: k.spatialOutX,
                            spatialOutY: k.spatialOutY,
                            spatialInX: k.spatialInX,
                            spatialInY: k.spatialInY,
                            hasSpatialTangents: k.hasSpatialTangents,
                          ),
                        )
                        .toList(),
                  ),
                )
                .toList(),
            events: a.events
                .map(
                  (IrAnimationEvent ev) => AnimationEventData(
                    frame: ev.frame,
                    nameId: intern(ev.name),
                  ),
                )
                .toList(),
          ),
        )
        .toList();

    final List<StateMachineData> stateMachines = doc.stateMachines
        .map(
          (IrStateMachine sm) => StateMachineData(
            nameId: intern(sm.name),
            compositionIndex: sm.compositionIndex,
            inputs: sm.inputs
                .map(
                  (IrStateMachineInput inp) => StateMachineInputData(
                    nameId: intern(inp.name),
                    kind: inp.kind,
                    defaultBool: inp.defaultBool,
                    defaultNumber: inp.defaultNumber,
                  ),
                )
                .toList(),
            layers: sm.layers
                .map(
                  (IrStateMachineLayer l) => StateMachineLayerData(
                    nameId: intern(l.name),
                    states: l.states
                        .map(
                          (IrState st) => StateData(
                            kind: st.kind,
                            nameId: intern(st.name),
                            animationIndex: st.animationIndex ?? kNoResourceId,
                            speed: st.speed,
                            blendInputIndex:
                                st.blendInputIndex ?? kNoResourceId,
                            blendVmPath: st.blendVmPath != null &&
                                    st.blendVmPath!.isNotEmpty
                                ? Uint16List.fromList(st.blendVmPath!)
                                : null,
                            blendAdditive: st.blendAdditive,
                            enterEventNameIds:
                                st.enterEvents.map(intern).toList(),
                            exitEventNameIds:
                                st.exitEvents.map(intern).toList(),
                            blendChildren: st.blendChildren
                                .map(
                                  (IrBlend1DChild bc) => Blend1DChildData(
                                    animationIndex: bc.animationIndex,
                                    value: bc.value,
                                    mixVmPath: bc.mixVmPath != null &&
                                            bc.mixVmPath!.isNotEmpty
                                        ? Uint16List.fromList(bc.mixVmPath!)
                                        : null,
                                  ),
                                )
                                .toList(),
                          ),
                        )
                        .toList(),
                    transitions: l.transitions
                        .map(
                          (IrStateTransition tr) => StateTransitionData(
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
                            conditions: tr.conditions
                                .map(
                                  (IrTransitionCondition c) =>
                                      TransitionConditionData(
                                    inputIndex: c.inputIndex,
                                    op: c.op,
                                    boolValue: c.boolValue,
                                    numberValue: c.numberValue,
                                  ),
                                )
                                .toList(),
                            startEventNameIds:
                                tr.startEvents.map(intern).toList(),
                            endEventNameIds: tr.endEvents.map(intern).toList(),
                          ),
                        )
                        .toList(),
                  ),
                )
                .toList(),
            listeners: sm.listeners
                .map(
                  (IrStateMachineListener lst) => StateMachineListenerData(
                    targetNodeIndex: lst.targetNodeId,
                    event: lst.event,
                    inputIndex: lst.inputIndex,
                    boolValue: lst.boolValue,
                    toggleBool: lst.toggleBool,
                    numberValue: lst.numberValue,
                    nestedPrecompNodeIndex:
                        lst.nestedPrecompNodeId ?? kNoResourceId,
                    fireEventNameId: intern(lst.fireEventName),
                    listenEventNameId: intern(lst.listenEventName),
                    alignTargetNodeIndex:
                        lst.alignTargetNodeId ?? kNoResourceId,
                  ),
                )
                .toList(),
          ),
        )
        .toList();

    final List<GeometrySkinData> skins = doc.skins
        .map(
          (IrGeometrySkin s) => GeometrySkinData(
            compositionIndex: s.compositionIndex,
            shapeNodeIndex: s.shapeNodeIndex,
            geometryId: s.geometryId,
            tendonBoneNodeIndices: Uint16List.fromList(s.tendonBoneNodeIndices),
            tendonInvBindMatrices:
                Float32List.fromList(s.tendonInvBindMatrices),
            baseCoords: Float32List.fromList(s.baseCoords),
            packedBoneIndices: Uint32List.fromList(s.packedBoneIndices),
            packedWeights: Uint32List.fromList(s.packedWeights),
          ),
        )
        .toList();

    final List<LiveConstraintData> liveConstraints = doc.liveConstraints
        .map(
          (IrLiveConstraint lc) => LiveConstraintData(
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
          ),
        )
        .toList();

    return VectorAnimationData(
      width: doc.width,
      height: doc.height,
      fps: doc.fps,
      inPoint: doc.inPoint,
      outPoint: doc.outPoint,
      flags: doc.codecFlags,
      strings: strings,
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
      viewModelEnums: doc.viewModelEnums
          .map(
            (IrViewModelEnum e) => ViewModelEnumData(
              nameId: intern(e.name),
              valueNameIds: e.values.map(intern).toList(),
            ),
          )
          .toList(),
      viewModels: doc.viewModels
          .map(
            (IrViewModelDef vm) => ViewModelDefData(
              nameId: intern(vm.name),
              defaultInstanceId: vm.defaultInstanceId,
              properties: vm.properties
                  .map(
                    (IrViewModelProperty p) => ViewModelPropertyData(
                      nameId: intern(p.name),
                      kind: p.kind,
                      refIndex: p.refIndex,
                    ),
                  )
                  .toList(),
            ),
          )
          .toList(),
      viewModelInstances: doc.viewModelInstances
          .map(
            (IrViewModelInstance inst) => ViewModelInstanceData(
              nameId: intern(inst.name),
              viewModelIndex: inst.viewModelIndex,
              values: inst.values
                  .map(
                    (IrViewModelInstanceValue v) => ViewModelInstanceValueData(
                      propertyIndex: v.propertyIndex,
                      numberValue: v.numberValue,
                      intValue: v.intValue,
                      stringValueId: intern(v.stringValue, allowEmpty: true),
                      listItemInstanceIndices: v.listItemInstanceIndices.isEmpty
                          ? const <int>[]
                          : List<int>.of(v.listItemInstanceIndices),
                    ),
                  )
                  .toList(),
            ),
          )
          .toList(),
      compositionViewModelIds: List<int>.of(doc.compositionViewModelIds),
      dataBindings: doc.dataBindings
          .map(
            (IrDataBind db) => DataBindData(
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
          )
          .toList(),
      artboardLists: doc.artboardLists
          .map(
            (IrArtboardList al) => ArtboardListData(
              compositionIndex: al.compositionIndex,
              hostNodeIndex: al.hostNodeId,
              itemCompositionIndex: al.itemCompositionIndex,
              maxItems: al.maxItems,
              sourcePath: Uint16List.fromList(al.sourcePath),
            ),
          )
          .toList(),
      vmTransitionConditions: doc.vmTransitionConditions
          .map(
            (IrVmTransitionCondition vc) => VmTransitionConditionData(
              stateMachineIndex: vc.stateMachineIndex,
              layerIndex: vc.layerIndex,
              transitionIndex: vc.transitionIndex,
              sourcePath: Uint16List.fromList(vc.sourcePath),
              kind: vc.kind,
              op: vc.op,
              compareValue: vc.compareValue,
              compareInt: vc.compareInt,
              compareToListIndex: vc.compareToListIndex,
              rhsSourcePath: vc.rhsSourcePath == null
                  ? null
                  : Uint16List.fromList(vc.rhsSourcePath!),
              compareStringId: intern(vc.compareString, allowEmpty: true),
            ),
          )
          .toList(),
      vmListenerActions: doc.vmListenerActions
          .map(
            (IrVmListenerAction va) => VmListenerActionData(
              triggerKind: va.triggerKind,
              op: va.op,
              targetPath: Uint16List.fromList(va.targetPath),
              stateMachineIndex: va.stateMachineIndex,
              targetNodeIndex: va.targetNodeId,
              pointerEvent: va.pointerEvent,
              animationIndex: va.triggerKind == VmActionTriggerKind.nestedEvent
                  ? intern(va.eventName)
                  : va.animationIndex,
              eventFrame: va.eventFrame,
              valuePath: va.valuePath == null
                  ? null
                  : Uint16List.fromList(va.valuePath!),
              stringValueId: intern(va.stringValue, allowEmpty: true),
              numberValue: va.numberValue,
              intValue: va.intValue,
            ),
          )
          .toList(),
      nestedStateMachines: doc.nestedStateMachines
          .map(
            (IrNestedStateMachine nsm) => NestedStateMachineData(
              compositionIndex: nsm.compositionIndex,
              precompNodeIndex: nsm.precompNodeId,
              targetStateMachineIndex: nsm.targetStateMachineIndex,
              boundVmPath: nsm.boundVmPath == null
                  ? null
                  : Uint16List.fromList(nsm.boundVmPath!),
              initialInputs: List<NestedInputInitData>.of(nsm.initialInputs),
              speed: nsm.speed,
            ),
          )
          .toList(),
      followPaths: doc.followPaths
          .map(
            (IrFollowPath fp) => FollowPathConstraintData(
              compositionIndex: fp.compositionIndex,
              ownerNodeIndex: fp.ownerNodeId,
              pathGeometryId: fp.pathGeometryId,
              pathShapeNodeIndex: fp.pathShapeNodeId,
              defaultDistance: fp.defaultDistance,
              strength: fp.strength,
              orient: fp.orient,
              offset: fp.offset,
            ),
          )
          .toList(),
      liveConstraints: liveConstraints,
      liveFlexNodes: doc.liveFlexNodes
          .map(
            (IrLiveFlexNode lf) => LiveFlexNodeData(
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
          )
          .toList(),
      defaultCompositionIndex: doc.defaultCompositionIndex,
      defaultAnimationIndex: doc.defaultAnimationIndex,
    );
  }

  /// Lowers [doc] and encodes it into a VANIM binary byte buffer.
  Uint8List emitBytes(IrDocument doc) => codec.encode(lowerToModel(doc));
}
