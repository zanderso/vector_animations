// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'flutter_gpu_backend.dart';

// -----------------------------------------------------------------------------
// SCENE TREE, OFFSCREEN EFFECTS, MASKS, IMAGE NODES & DRAW INSTANCES
// -----------------------------------------------------------------------------

bool _isProgrammableBlend(CodecBlendMode bm) =>
    bm.index >= CodecBlendMode.overlay.index &&
    bm.index <= CodecBlendMode.luminosity.index;

typedef _NodeTrackIds = ({
  int trPos,
  int trPosX,
  int trPosY,
  int trAnchor,
  int trScale,
  int trScaleX,
  int trScaleY,
  int trRot,
  int trSkew,
  int trSkewAxis,
  int trOpacity,
  int trVisible,
  int trAffine,
  int trMotion,
  int trSolo,
});

typedef _LayerEffects = ({
  IrEffect? blurFx,
  IrEffect? tintFx,
  IrEffect? shadowFx,
  IrEffect? fillOverlayFx,
  IrEffect? colorMatrixFx,
  int shadowFxId,
});

typedef _OffscreenSavedState = ({int clipMask, int clipDepth});

extension _GpuEmitterScene on _GpuEmitter {
  void _emitSubtree({
    required int compIdx,
    required IrNode node,
    required int gpuParentIdx,
    required bool parentIsSolo,
    required int soloOrdinal,
    required Affine2D staticWorldAffine,
    required double staticWorldOpacity,
    required bool ancestorIsStatic,
    required double timeOffset,
    required int timeRemapGpuTrack,
    required double timeRemapFps,
    required bool drawingAsMatte,
    required Map<int, int> compGpuNodes,
    int hierarchyDepth = 0,
  }) {
    if (node.isMatteSource && !drawingAsMatte) return;
    if (hierarchyDepth == 24) {
      warnings.add(
        'Node "${node.name ?? node.id}" at hierarchy depth ${hierarchyDepth + 1} '
        'exceeds the VGPU 24-level parent transform chain cap; ancestor '
        'transforms beyond 24 levels will be truncated.',
      );
    }

    final _NodeTrackIds tr = _lookupNodeTrackIds(compIdx, node.id);
    final (int motionStart, int motionCount) =
        (node.motionPathGeometryId != null && tr.trMotion >= 0)
            ? _internMotionPath(node.motionPathGeometryId!)
            : (0, 0);

    final double docIn = _clip?.inPoint ?? doc.inPoint;
    final double docOut = _clip?.outPoint ?? doc.outPoint;
    final bool hasLifetimeCutoff =
        node.inFrame > docIn + 1e-4 || node.outFrame < docOut - 1e-4;
    final bool subtreeIsStatic = ancestorIsStatic &&
        !_hasAnyNodeAnimTrack(tr) &&
        !hasLifetimeCutoff &&
        !parentIsSolo &&
        node.kind != NodeKind.solo &&
        node.visible &&
        node.masks.isEmpty &&
        node.matteMode == MatteMode.none &&
        node.blendMode == CodecBlendMode.srcOver;

    final Affine2D worldAffine =
        staticWorldAffine.multiply(Affine2D.fromTransform(node.transform));
    final double worldOpacity = staticWorldOpacity * node.opacity;
    final int gpuNodeIdx = nodeCount++;
    if (!drawingAsMatte) compGpuNodes.putIfAbsent(node.id, () => gpuNodeIdx);
    final bool parentTransformStatic =
        gpuParentIdx < 0 || _nodeWorldTransformStatic[gpuParentIdx];
    _nodeWorldTransformStatic.add(
      parentTransformStatic &&
          !_hasNodeTransformTrack(tr) &&
          !parentIsSolo &&
          node.kind != NodeKind.solo,
    );
    _nodeWorldAffine.add(worldAffine);

    final _LayerEffects effects = _collectLayerEffects(node);
    final bool needsGroupOpacityLayer = _shouldIsolateGroupOpacity(
      compIdx: compIdx,
      node: node,
      trOpacity: tr.trOpacity,
      effects: effects,
      drawingAsMatte: drawingAsMatte,
    );

    final double timeSlot = timeRemapGpuTrack >= 0 ? timeRemapFps : timeOffset;
    _appendNodeStaticRecord(
      node: node,
      gpuParentIdx: gpuParentIdx,
      parentIsSolo: parentIsSolo,
      soloOrdinal: soloOrdinal,
      tr: tr,
      motionStart: motionStart,
      motionCount: motionCount,
      timeOffset: timeOffset,
      timeRemapGpuTrack: timeRemapGpuTrack,
      timeSlot: timeSlot,
      docOut: docOut,
      needsGroupOpacityLayer: needsGroupOpacityLayer,
    );

    final _NodeEmitCtx ctx = (
      compIdx: compIdx,
      node: node,
      gpuNodeIdx: gpuNodeIdx,
      worldAffine: worldAffine,
      worldOpacity: worldOpacity,
      subtreeIsStatic: subtreeIsStatic,
      timeOffset: timeOffset,
      timeRemapGpuTrack: timeRemapGpuTrack,
      timeRemapFps: timeRemapFps,
      compGpuNodes: compGpuNodes,
      hierarchyDepth: hierarchyDepth,
    );

    if (needsGroupOpacityLayer) {
      _emitGroupOpacityLayer(
        ctx,
        staticWorldOpacity: staticWorldOpacity,
        trOpacity: tr.trOpacity,
        timeSlot: timeSlot,
      );
      return;
    }

    if (_shouldEmitMatteLayer(compIdx, node, drawingAsMatte)) {
      _emitMatteLayer(
        ctx,
        gpuParentIdx: gpuParentIdx,
        staticWorldAffine: staticWorldAffine,
        staticWorldOpacity: staticWorldOpacity,
      );
      return;
    }

    if (_shouldEmitPostEffectsLayer(node, effects)) {
      _emitPostEffectsLayer(ctx, effects: effects, timeSlot: timeSlot);
      return;
    }

    _emitNodeBodyAndChildren(ctx, drawingAsMatte: drawingAsMatte);
  }

  _NodeTrackIds _lookupNodeTrackIds(int compIdx, int nodeId) => (
        trPos: _findGpuTrack(
            TrackTargetKind.node, compIdx, nodeId, AnimatedProperty.position),
        trPosX: _findGpuTrack(
            TrackTargetKind.node, compIdx, nodeId, AnimatedProperty.positionX),
        trPosY: _findGpuTrack(
            TrackTargetKind.node, compIdx, nodeId, AnimatedProperty.positionY),
        trAnchor: _findGpuTrack(
            TrackTargetKind.node, compIdx, nodeId, AnimatedProperty.anchor),
        trScale: _findGpuTrack(
            TrackTargetKind.node, compIdx, nodeId, AnimatedProperty.scale),
        trScaleX: _findGpuTrack(
            TrackTargetKind.node, compIdx, nodeId, AnimatedProperty.scaleX),
        trScaleY: _findGpuTrack(
            TrackTargetKind.node, compIdx, nodeId, AnimatedProperty.scaleY),
        trRot: _findGpuTrack(
            TrackTargetKind.node, compIdx, nodeId, AnimatedProperty.rotation),
        trSkew: _findGpuTrack(
            TrackTargetKind.node, compIdx, nodeId, AnimatedProperty.skew),
        trSkewAxis: _findGpuTrack(
            TrackTargetKind.node, compIdx, nodeId, AnimatedProperty.skewAxis),
        trOpacity: _findGpuTrack(
            TrackTargetKind.node, compIdx, nodeId, AnimatedProperty.opacity),
        trVisible: _findGpuTrack(
            TrackTargetKind.node, compIdx, nodeId, AnimatedProperty.visible),
        trAffine: _findGpuTrack(TrackTargetKind.node, compIdx, nodeId,
            AnimatedProperty.affineMatrix),
        trMotion: _findGpuTrack(TrackTargetKind.node, compIdx, nodeId,
            AnimatedProperty.motionPathProgress),
        trSolo: _findGpuTrack(TrackTargetKind.node, compIdx, nodeId,
            AnimatedProperty.soloActiveChild),
      );

  _LayerEffects _collectLayerEffects(IrNode node) {
    IrEffect? blurFx;
    IrEffect? tintFx;
    IrEffect? shadowFx;
    IrEffect? fillOverlayFx;
    IrEffect? colorMatrixFx;
    int shadowFxId = -1;
    for (final int fxId in node.effectIds) {
      if (fxId < 0 || fxId >= doc.effects.length) continue;
      final IrEffect fx = doc.effects[fxId];
      switch (fx.kind) {
        case EffectKind.gaussianBlur:
          blurFx = fx;
        case EffectKind.tint:
          tintFx = fx;
        case EffectKind.dropShadow:
          shadowFx = fx;
          shadowFxId = fxId;
        case EffectKind.fillOverlay:
          fillOverlayFx = fx;
        case EffectKind.colorMatrix:
          colorMatrixFx = fx;
        default:
          break;
      }
    }
    return (
      blurFx: blurFx,
      tintFx: tintFx,
      shadowFx: shadowFx,
      fillOverlayFx: fillOverlayFx,
      colorMatrixFx: colorMatrixFx,
      shadowFxId: shadowFxId,
    );
  }

  bool _subtreeHasLayerEffects(
    int cIdx,
    IrNode rootNode, [
    Set<int>? visitedComps,
  ]) {
    final List<IrNode>? kids = _childrenByComp[cIdx][rootNode.id];
    if (kids == null) return false;
    for (final IrNode k in kids) {
      if (_nodeHasDirectLayerEffect(k)) return true;
      if (_precompHasLayerEffects(cIdx, k, visitedComps)) return true;
      if (_subtreeHasLayerEffects(cIdx, k, visitedComps)) return true;
    }
    return false;
  }

  bool _nodeHasDirectLayerEffect(IrNode node) {
    for (final int fxId in node.effectIds) {
      if (fxId < 0 || fxId >= doc.effects.length) continue;
      final EffectKind kind = doc.effects[fxId].kind;
      if (kind == EffectKind.gaussianBlur ||
          kind == EffectKind.tint ||
          kind == EffectKind.dropShadow ||
          kind == EffectKind.fillOverlay ||
          kind == EffectKind.colorMatrix) {
        return true;
      }
    }
    return false;
  }

  bool _precompHasLayerEffects(
    int cIdx,
    IrNode node,
    Set<int>? visitedComps,
  ) {
    if (node.kind != NodeKind.precomp) return false;
    final int? pi = node.precompIndex;
    if (pi == null || pi < 0 || pi >= doc.compositions.length) return false;
    final Set<int> seen = visitedComps ?? <int>{cIdx};
    if (!seen.add(pi)) return false;
    for (final IrNode sr in _rootsByComp[pi]) {
      if (_subtreeHasLayerEffects(pi, sr, seen)) return true;
    }
    return false;
  }

  bool _shouldIsolateGroupOpacity({
    required int compIdx,
    required IrNode node,
    required int trOpacity,
    required _LayerEffects effects,
    required bool drawingAsMatte,
  }) {
    final List<IrNode> directKids =
        _childrenByComp[compIdx][node.id] ?? const <IrNode>[];
    final bool wants = !drawingAsMatte &&
        node.kind == NodeKind.group &&
        directKids.length > 1 &&
        (node.opacity < 0.9999 || trOpacity >= 0) &&
        node.matteMode == MatteMode.none &&
        !_hasAnyLayerEffect(effects) &&
        !_subtreeHasLayerEffects(compIdx, node);
    if (!wants) return false;
    if (_offscreenDepth >= 2) {
      warnings.add(
        'Group opacity isolation on node "${node.name ?? node.id}" degraded '
        'to per-child opacity in VGPU because offscreen nesting depth reached '
        'the cap (2).',
      );
      return false;
    }
    return true;
  }

  void _appendNodeStaticRecord({
    required IrNode node,
    required int gpuParentIdx,
    required bool parentIsSolo,
    required int soloOrdinal,
    required _NodeTrackIds tr,
    required int motionStart,
    required int motionCount,
    required double timeOffset,
    required int timeRemapGpuTrack,
    required double timeSlot,
    required double docOut,
    required bool needsGroupOpacityLayer,
  }) {
    final IrTransform t = node.transform;
    final List<double>? af = t.affineMatrix;
    final bool hasAffine = af != null && af.length == 6;
    final List<double> m =
        hasAffine ? af : const <double>[1.0, 0.0, 0.0, 1.0, 0.0, 0.0];
    final int flags = _encodeNodeStaticFlags(
      node,
      hasAffine: hasAffine,
      parentIsSolo: parentIsSolo,
    );
    final double localOut =
        timeRemapGpuTrack >= 0 ? 1e9 : (docOut - timeOffset);
    final double safeOutFrame =
        (!node.outFrame.isFinite || node.outFrame >= localOut - 1e-4)
            ? 1e9
            : node.outFrame;

    nodeStatics
      ..add(t.posX)
      ..add(t.posY)
      ..add(t.anchorX)
      ..add(t.anchorY)
      ..add(t.scaleX)
      ..add(t.scaleY)
      ..add(t.rotation)
      ..add(t.skew)
      ..add(t.skewAxis)
      ..add(needsGroupOpacityLayer ? 1.0 : node.opacity)
      ..add(node.inFrame)
      ..add(safeOutFrame)
      ..addAll(m)
      ..add(timeSlot)
      ..add(motionStart.toDouble())
      ..add(_i2f(gpuParentIdx))
      ..add(_i2f(flags))
      ..add(_i2f(motionCount))
      ..add(
        _i2f(node.kind == NodeKind.solo ? node.soloActiveChild : soloOrdinal),
      )
      ..add(_i2f(tr.trPos))
      ..add(_i2f(tr.trPosX))
      ..add(_i2f(tr.trPosY))
      ..add(_i2f(tr.trAnchor))
      ..add(_i2f(tr.trScale))
      ..add(_i2f(tr.trScaleX))
      ..add(_i2f(tr.trScaleY))
      ..add(_i2f(tr.trRot))
      ..add(_i2f(tr.trSkew))
      ..add(_i2f(tr.trSkewAxis))
      ..add(_i2f(needsGroupOpacityLayer ? -1 : tr.trOpacity))
      ..add(_i2f(tr.trVisible))
      ..add(_i2f(tr.trAffine))
      ..add(_i2f(tr.trMotion))
      ..add(_i2f(tr.trSolo))
      ..add(_i2f(timeRemapGpuTrack));
  }

  _OffscreenSavedState _enterOffscreenScope() {
    _closeStaticBatch();
    _offscreenDepth++;
    final _OffscreenSavedState saved = (
      clipMask: _activeClipMask,
      clipDepth: _clipDepth,
    );
    _activeClipMask = 0;
    _clipDepth = 0;
    return saved;
  }

  void _exitOffscreenScope(_OffscreenSavedState saved) {
    _closeStaticBatch();
    _activeClipMask = saved.clipMask;
    _clipDepth = saved.clipDepth;
    _offscreenDepth--;
  }

  _OffscreenSavedState _beginNodeIntoOffscreenSlot0(
    _NodeEmitCtx ctx, {
    double? overrideWorldOpacity,
    bool ignoreNodeBlendMode = false,
  }) {
    final _OffscreenSavedState saved = _enterOffscreenScope();
    _emitCmd(VgpuCmdOp.beginOffscreen, 0);
    _emitNodeBodyAndChildren(
      (
        compIdx: ctx.compIdx,
        node: ctx.node,
        gpuNodeIdx: ctx.gpuNodeIdx,
        worldAffine: ctx.worldAffine,
        worldOpacity: overrideWorldOpacity ?? ctx.worldOpacity,
        subtreeIsStatic: false,
        timeOffset: ctx.timeOffset,
        timeRemapGpuTrack: ctx.timeRemapGpuTrack,
        timeRemapFps: ctx.timeRemapFps,
        compGpuNodes: ctx.compGpuNodes,
        hierarchyDepth: ctx.hierarchyDepth,
      ),
      ignoreNodeBlendMode: ignoreNodeBlendMode,
    );
    return saved;
  }

  void _emitGroupOpacityLayer(
    _NodeEmitCtx ctx, {
    required double staticWorldOpacity,
    required int trOpacity,
    required double timeSlot,
  }) {
    final IrNode node = ctx.node;
    if (_isProgrammableBlend(node.blendMode) &&
        (_offscreenDepth > 0 || _clipDepth > 0)) {
      warnings.add(
        'Programmable blend mode "${node.blendMode.name}" on group '
        '"${node.name ?? node.id}" is nested/clipped '
        '(offscreenDepth=$_offscreenDepth, clipDepth=$_clipDepth) and will '
        'fall back to srcOver in VGPU.',
      );
    }
    final _OffscreenSavedState saved = _beginNodeIntoOffscreenSlot0(
      ctx,
      overrideWorldOpacity: staticWorldOpacity,
    );
    _exitOffscreenScope(saved);
    _emitCmd(
      VgpuCmdOp.compositeOffscreen,
      0, // srcSlot
      -1, // matteSlot
      0, // blitMode = alpha blit
      node.blendMode.index,
      _activeClipMask,
      _f2i(node.opacity),
      trOpacity >= 0 ? (trOpacity + 1) : 0,
      ctx.timeRemapGpuTrack,
      _f2i(timeSlot),
      0,
    );
  }

  bool _shouldEmitMatteLayer(int compIdx, IrNode node, bool drawingAsMatte) {
    final bool wants = !drawingAsMatte &&
        node.matteMode != MatteMode.none &&
        node.matteSourceNodeId >= 0 &&
        _nodeByIdByComp[compIdx].containsKey(node.matteSourceNodeId);
    if (!wants) return false;
    if (_offscreenDepth >= 2) {
      warnings.add(
        'Track matte (${node.matteMode.name}) on node "${node.name ?? node.id}" '
        'skipped in VGPU because offscreen nesting depth reached the cap (2).',
      );
      return false;
    }
    return true;
  }

  void _warnUnsupportedProgrammableBlend(IrNode node, String contextLabel) {
    if (_isProgrammableBlend(node.blendMode)) {
      warnings.add(
        'Programmable blend mode "${node.blendMode.name}" on $contextLabel '
        '"${node.name ?? node.id}" is not supported in VGPU and will fall back '
        'to srcOver.',
      );
    }
  }

  void _emitMatteLayer(
    _NodeEmitCtx ctx, {
    required int gpuParentIdx,
    required Affine2D staticWorldAffine,
    required double staticWorldOpacity,
  }) {
    final IrNode node = ctx.node;
    _warnUnsupportedProgrammableBlend(node, 'track-matted node');
    final _OffscreenSavedState saved =
        _beginNodeIntoOffscreenSlot0(ctx, ignoreNodeBlendMode: true);
    _closeStaticBatch();

    _emitCmd(VgpuCmdOp.beginOffscreen, 1);
    _emitSubtree(
      compIdx: ctx.compIdx,
      node: _nodeByIdByComp[ctx.compIdx][node.matteSourceNodeId]!,
      gpuParentIdx: gpuParentIdx,
      parentIsSolo: false,
      soloOrdinal: 0,
      staticWorldAffine: staticWorldAffine,
      staticWorldOpacity: staticWorldOpacity,
      ancestorIsStatic: false,
      timeOffset: ctx.timeOffset,
      timeRemapGpuTrack: ctx.timeRemapGpuTrack,
      timeRemapFps: ctx.timeRemapFps,
      drawingAsMatte: true,
      compGpuNodes: ctx.compGpuNodes,
      hierarchyDepth: ctx.hierarchyDepth,
    );
    _exitOffscreenScope(saved);

    final int blitMode = switch (node.matteMode) {
      MatteMode.alpha => 1,
      MatteMode.alphaInverted => 2,
      MatteMode.luma => 3,
      MatteMode.lumaInverted => 4,
      MatteMode.none => 0,
    };
    _emitCmd(
      VgpuCmdOp.compositeOffscreen,
      0, // srcSlot
      1, // matteSlot
      blitMode,
      node.blendMode.index,
      _activeClipMask,
      _f2i(1.0), // alpha
      0,
      0,
      0,
      0,
    );
  }

  bool _shouldEmitPostEffectsLayer(IrNode node, _LayerEffects effects) {
    if (!_hasAnyLayerEffect(effects)) return false;
    if (_offscreenDepth > 0) {
      warnings.add(
        'Post-effects on node "${node.name ?? node.id}" skipped in VGPU '
        'because offscreen depth is $_offscreenDepth (> 0).',
      );
      return false;
    }
    return true;
  }

  void _emitPostEffectsLayer(
    _NodeEmitCtx ctx, {
    required _LayerEffects effects,
    required double timeSlot,
  }) {
    final IrNode node = ctx.node;
    _warnUnsupportedProgrammableBlend(node, 'post-effect node');
    final _OffscreenSavedState saved = _beginNodeIntoOffscreenSlot0(ctx);
    _exitOffscreenScope(saved);

    if (effects.shadowFx != null) {
      _emitDropShadowComposite(
        compIdx: ctx.compIdx,
        node: node,
        shadowFx: effects.shadowFx!,
        shadowFxId: effects.shadowFxId,
        timeSlot: timeSlot,
      );
    }

    int fgPasses = 0;
    for (final int fxId in node.effectIds) {
      if (fxId < 0 || fxId >= doc.effects.length) continue;
      if (_emitForegroundEffectComposite(
          ctx, fxId, doc.effects[fxId], timeSlot)) {
        fgPasses++;
      }
    }
    if (fgPasses == 0) {
      _emitCmd(
        VgpuCmdOp.compositeOffscreen,
        0,
        -1,
        0, // alpha blit
        node.blendMode.index,
        _activeClipMask,
        _f2i(1.0),
        0,
        0,
        0,
        0,
      );
    }
  }

  void _emitDropShadowComposite({
    required int compIdx,
    required IrNode node,
    required IrEffect shadowFx,
    required int shadowFxId,
    required double timeSlot,
  }) {
    final double dx = shadowFx.params.isNotEmpty ? shadowFx.params[0] : 0.0;
    final double dy = shadowFx.params.length > 1 ? shadowFx.params[1] : 0.0;
    final double sigma = shadowFx.params.length > 2 ? shadowFx.params[2] : 2.0;
    final int argb =
        shadowFx.intParams.isNotEmpty ? shadowFx.intParams.first : 0x80000000;
    final int dxQ = (dx * 16.0).round().clamp(-32768, 32767) & 0xFFFF;
    final int dyQ = (dy * 16.0).round().clamp(-32768, 32767) & 0xFFFF;
    final int packedOffset = (dxQ << 16) | dyQ;
    final int trPos = shadowFxId >= 0
        ? _findGpuTrack(TrackTargetKind.effect, compIdx, shadowFxId,
            AnimatedProperty.position)
        : -1;
    final int trCol = shadowFxId >= 0
        ? _findGpuTrack(
            TrackTargetKind.effect, compIdx, shadowFxId, AnimatedProperty.color)
        : -1;
    final int trSig = shadowFxId >= 0
        ? _findGpuTrack(TrackTargetKind.effect, compIdx, shadowFxId,
            AnimatedProperty.blurSigmaX)
        : -1;
    final int packedTracks = _packShadowTrackIndex(trPos, 'position', node) |
        (_packShadowTrackIndex(trCol, 'color', node) << 10) |
        (_packShadowTrackIndex(trSig, 'blurSigma', node) << 20);
    _emitCmd(
      VgpuCmdOp.compositeOffscreen,
      0,
      -1,
      7, // shadow tint + blur + offset
      node.blendMode.index,
      _activeClipMask,
      _f2i(1.0),
      _f2i(sigma),
      argb,
      packedOffset,
      packedTracks,
      _f2i(timeSlot),
    );
  }

  int _packShadowTrackIndex(int tr, String propName, IrNode node) {
    if (tr < 0) return 0;
    if (tr >= 1023) {
      warnings.add(
        'dropShadow $propName track index ($tr) on node '
        '"${node.name ?? node.id}" exceeds the 10-bit VGPU packed track '
        'limit (< 1023); falling back to static value.',
      );
      return 0;
    }
    return tr + 1;
  }

  bool _emitForegroundEffectComposite(
    _NodeEmitCtx ctx,
    int fxId,
    IrEffect fx,
    double timeSlot,
  ) {
    switch (fx.kind) {
      case EffectKind.fillOverlay:
        _emitFillOverlayComposite(ctx.node, fx);
        return true;
      case EffectKind.colorMatrix when fx.params.length >= 20:
        _emitColorMatrixComposite(ctx.node, fx);
        return true;
      case EffectKind.gaussianBlur:
        _emitGaussianBlurComposite(ctx, fxId, fx, timeSlot);
        return true;
      case EffectKind.tint:
        _emitTintComposite(ctx.node, fx);
        return true;
      default:
        return false;
    }
  }

  void _emitFillOverlayComposite(IrNode node, IrEffect fx) {
    final double op = fx.params.isNotEmpty ? fx.params[0].clamp(0.0, 1.0) : 1.0;
    final int rawC = fx.intParams.isNotEmpty ? fx.intParams.first : 0xFFFFFFFF;
    final int a = (((rawC >>> 24) & 0xFF) * op).round().clamp(0, 255);
    final int argb = (a << 24) | (rawC & 0x00FFFFFF);
    _emitCmd(
      VgpuCmdOp.compositeOffscreen,
      0,
      -1,
      8, // fillOverlay (srcATop)
      node.blendMode.index,
      _activeClipMask,
      _f2i(1.0),
      0,
      argb,
      0,
      0,
    );
  }

  void _emitColorMatrixComposite(IrNode node, IrEffect fx) {
    final List<double> m = fx.params;
    final List<String> reasons = _checkColorMatrixApproximation(m);
    if (reasons.isNotEmpty) {
      warnings.add(
        'EffectKind.colorMatrix on node "${node.name ?? node.id}" '
        'contains ${reasons.join(', ')}; VGPU approximates colorMatrix '
        'with clamped [0,1] diagonal scale + non-negative RGB bias only.',
      );
    }
    final int rS = (m[0] * 255.0).round().clamp(0, 255);
    final int gS = (m[6] * 255.0).round().clamp(0, 255);
    final int bS = (m[12] * 255.0).round().clamp(0, 255);
    final int aS = (m[18] * 255.0).round().clamp(0, 255);
    final int rB = m[4].round().clamp(0, 255);
    final int gB = m[9].round().clamp(0, 255);
    final int bB = m[14].round().clamp(0, 255);
    _emitCmd(
      VgpuCmdOp.compositeOffscreen,
      0,
      -1,
      9, // colorMatrix scale+bias
      node.blendMode.index,
      _activeClipMask,
      _f2i(1.0),
      0,
      (aS << 24) | (rS << 16) | (gS << 8) | bS,
      (0xFF << 24) | (rB << 16) | (gB << 8) | bB,
      0,
    );
  }

  void _emitGaussianBlurComposite(
    _NodeEmitCtx ctx,
    int fxId,
    IrEffect fx,
    double timeSlot,
  ) {
    final double sigma = fx.params.isNotEmpty ? fx.params[0] : 2.0;
    final double sigmaY = fx.params.length > 1 ? fx.params[1] : sigma;
    final int trSig = _findGpuTrack(
      TrackTargetKind.effect,
      ctx.compIdx,
      fxId,
      AnimatedProperty.blurSigmaX,
    );
    final int trSigY = _findGpuTrack(
      TrackTargetKind.effect,
      ctx.compIdx,
      fxId,
      AnimatedProperty.blurSigmaY,
    );
    if ((sigma - sigmaY).abs() > 1e-3 || trSigY >= 0) {
      warnings.add(
        'Anisotropic gaussianBlur (sigmaX=$sigma, sigmaY=$sigmaY) on '
        'node "${ctx.node.name ?? ctx.node.id}" is approximated as isotropic '
        '(sigmaX) in VGPU.',
      );
    }
    _emitCmd(
      VgpuCmdOp.compositeOffscreen,
      0,
      -1,
      5, // separable 2-pass blur
      ctx.node.blendMode.index,
      _activeClipMask,
      _f2i(1.0),
      _f2i(sigma),
      trSig >= 0 ? (trSig + 1) : 0,
      ctx.timeRemapGpuTrack,
      _f2i(timeSlot),
    );
  }

  void _emitTintComposite(IrNode node, IrEffect fx) {
    final double amt = fx.params.isNotEmpty ? fx.params[0] : 1.0;
    final int blk = fx.intParams.isNotEmpty ? fx.intParams[0] : 0xFF000000;
    final int wht = fx.intParams.length > 1 ? fx.intParams[1] : 0xFFFFFFFF;
    _emitCmd(
      VgpuCmdOp.compositeOffscreen,
      0,
      -1,
      6, // tint
      node.blendMode.index,
      _activeClipMask,
      _f2i(1.0),
      _f2i(amt),
      blk,
      wht,
      0,
    );
  }

  void _emitNodeBodyAndChildren(
    _NodeEmitCtx ctx, {
    bool drawingAsMatte = false,
    bool ignoreNodeBlendMode = false,
  }) {
    final int pushedClipBit = _pushNodeVectorMasks(ctx);

    switch (ctx.node.kind) {
      case NodeKind.shape:
        _emitShapeNode(ctx, ignoreNodeBlendMode: ignoreNodeBlendMode);
      case NodeKind.image:
        _emitImageNode(ctx);
      case NodeKind.precomp:
        _emitPrecompNode(ctx, drawingAsMatte: drawingAsMatte);
      case NodeKind.text:
        warnings.add(
            'Text node "${ctx.node.name ?? ctx.node.id}" omitted in VGPU.');
      case NodeKind.group:
      case NodeKind.nullNode:
      case NodeKind.bone:
      case NodeKind.solo:
        break;
    }

    final List<IrNode> kids =
        _childrenByComp[ctx.compIdx][ctx.node.id] ?? const <IrNode>[];
    final bool isSolo = ctx.node.kind == NodeKind.solo;
    for (int i = 0; i < kids.length; i++) {
      _emitSubtree(
        compIdx: ctx.compIdx,
        node: kids[i],
        gpuParentIdx: ctx.gpuNodeIdx,
        parentIsSolo: isSolo,
        soloOrdinal: i,
        staticWorldAffine: ctx.worldAffine,
        staticWorldOpacity: ctx.worldOpacity,
        ancestorIsStatic: ctx.subtreeIsStatic,
        timeOffset: ctx.timeOffset,
        timeRemapGpuTrack: ctx.timeRemapGpuTrack,
        timeRemapFps: ctx.timeRemapFps,
        drawingAsMatte: drawingAsMatte,
        compGpuNodes: ctx.compGpuNodes,
        hierarchyDepth: ctx.hierarchyDepth + 1,
      );
    }

    _popStencilClipBit(pushedClipBit);
  }

  int _pushNodeVectorMasks(_NodeEmitCtx ctx) {
    final IrNode node = ctx.node;
    if (node.masks.isEmpty) return 0;
    if (_clipDepth >= 2) {
      if (node.masks.any((IrMask m) => m.mode != MaskMode.none)) {
        warnings.add(
          'Vector mask(s) on node "${node.name ?? node.id}" skipped in VGPU '
          'because hardware stencil clip depth reached the cap (2).',
        );
      }
      return 0;
    }

    _closeStaticBatch();
    final int clipBit = _clipDepth == 0 ? 0x80 : 0x40;
    final int parentClipMask = _activeClipMask;
    bool firstMask = true;
    for (final IrMask mask in node.masks) {
      if (_tryEmitSingleVectorMask(
        ctx,
        mask,
        (clipBit: clipBit, parentMask: parentClipMask, isFirst: firstMask),
      )) {
        firstMask = false;
      }
    }
    if (firstMask) return 0;
    _activeClipMask |= clipBit;
    _clipDepth++;
    return clipBit;
  }

  bool _tryEmitSingleVectorMask(
    _NodeEmitCtx ctx,
    IrMask mask,
    ({int clipBit, int parentMask, bool isFirst}) clipState,
  ) {
    if (mask.mode == MaskMode.none ||
        mask.geometryId < 0 ||
        mask.geometryId >= doc.geometries.length) {
      return false;
    }
    final ({_StencilMeshInfo mesh, bool isDynamic}) resolved =
        _internMaskMesh(ctx, mask.geometryId);
    if (resolved.mesh.fanIndexCnt == 0) return false;

    final int maskInst = _allocSimpleNodeInstance(ctx.gpuNodeIdx);
    final int effectiveMode =
        clipState.isFirst ? MaskMode.add.index : mask.mode.index;
    final bool effectiveInverted =
        (clipState.isFirst && mask.mode == MaskMode.subtract)
            ? !mask.inverted
            : mask.inverted;
    _emitCmd(
      VgpuCmdOp.pushClip,
      resolved.mesh.fanIndexOff,
      resolved.mesh.fanIndexCnt,
      resolved.mesh.coverIndexOff,
      resolved.mesh.coverIndexCnt,
      maskInst,
      doc.geometries[mask.geometryId].fillRule.index,
      effectiveMode,
      effectiveInverted ? 1 : 0,
      clipState.clipBit,
      clipState.parentMask,
      resolved.isDynamic ? 1 : 0,
    );
    return true;
  }

  ({_StencilMeshInfo mesh, bool isDynamic}) _internMaskMesh(
    _NodeEmitCtx ctx,
    int geomId,
  ) {
    final bool hasMultiMorph = _hasAnyClipTrack(
      TrackTargetKind.geometry,
      ctx.compIdx,
      geomId,
      AnimatedProperty.pathVertices,
    );
    final int trMorph = _findGpuTrack(
      TrackTargetKind.geometry,
      ctx.compIdx,
      geomId,
      AnimatedProperty.pathVertices,
    );
    final double timeSlot =
        ctx.timeRemapGpuTrack >= 0 ? ctx.timeRemapFps : ctx.timeOffset;
    if (hasMultiMorph || trMorph >= 0) {
      return (
        mesh: _internMorphFill(
          geomId,
          trMorph,
          timeRemapGpuTrack: ctx.timeRemapGpuTrack,
          timeSlot: timeSlot,
        ),
        isDynamic: true,
      );
    }
    if (_hasAnimatedParametricTracks(ctx.compIdx, geomId, null)) {
      return (
        mesh: _internAnimatedParametricFill(
          compIdx: ctx.compIdx,
          geomId: geomId,
          roundFxId: null,
          baseRoundRadius: 0.0,
          timeRemapGpuTrack: ctx.timeRemapGpuTrack,
          timeSlot: timeSlot,
        ),
        isDynamic: true,
      );
    }
    if (_skinByGeomId.containsKey(geomId)) {
      return (
        mesh: _internSkinnedFill(
          gpuNodeIdx: ctx.gpuNodeIdx,
          geomIds: <int>[geomId],
          compGpuNodes: ctx.compGpuNodes,
        ),
        isDynamic: true,
      );
    }
    return (
      mesh: _emitStencilFillMesh(_flattenGeometry(doc.geometries[geomId])),
      isDynamic: false,
    );
  }

  void _emitPrecompNode(_NodeEmitCtx ctx, {required bool drawingAsMatte}) {
    final int? subCompIdx = ctx.node.precompIndex;
    if (subCompIdx == null ||
        subCompIdx < 0 ||
        subCompIdx >= doc.compositions.length) {
      return;
    }
    final int trRemap = _findGpuTrack(
      TrackTargetKind.node,
      ctx.compIdx,
      ctx.node.id,
      AnimatedProperty.timeRemap,
    );
    final double subTimeOffset;
    final int effRemap;
    if (ctx.timeRemapGpuTrack >= 0 &&
        (trRemap >= 0 || ctx.node.precompStartTime.abs() > 1e-4)) {
      effRemap = _composePrecompTimeTrack(
        outerRemapGpuTrack: ctx.timeRemapGpuTrack,
        outerTimeOffset: ctx.timeOffset,
        innerRemapGpuTrack: trRemap,
        innerStartTime: ctx.node.precompStartTime,
        fps: ctx.timeRemapFps,
      );
      subTimeOffset = 0.0;
    } else if (trRemap >= 0 && ctx.timeOffset.abs() > 1e-4) {
      effRemap = _composePrecompTimeTrack(
        outerRemapGpuTrack: -1,
        outerTimeOffset: ctx.timeOffset,
        innerRemapGpuTrack: trRemap,
        innerStartTime: 0.0,
        fps: ctx.timeRemapFps,
      );
      subTimeOffset = 0.0;
    } else {
      subTimeOffset =
          trRemap >= 0 ? 0.0 : (ctx.timeOffset + ctx.node.precompStartTime);
      effRemap = trRemap >= 0 ? trRemap : ctx.timeRemapGpuTrack;
    }
    final int precompClipBit =
        _tryPushPrecompBoundsClip(ctx, doc.compositions[subCompIdx]);

    final Map<int, int> subCompGpuNodes = <int, int>{};
    for (final IrNode subRoot in _rootsByComp[subCompIdx]) {
      _emitSubtree(
        compIdx: subCompIdx,
        node: subRoot,
        gpuParentIdx: ctx.gpuNodeIdx,
        parentIsSolo: false,
        soloOrdinal: 0,
        staticWorldAffine: ctx.worldAffine,
        staticWorldOpacity: ctx.worldOpacity,
        ancestorIsStatic:
            ctx.subtreeIsStatic && trRemap < 0 && precompClipBit == 0,
        timeOffset: subTimeOffset,
        timeRemapGpuTrack: effRemap,
        timeRemapFps: ctx.timeRemapFps,
        drawingAsMatte: drawingAsMatte,
        compGpuNodes: subCompGpuNodes,
        hierarchyDepth: ctx.hierarchyDepth + 1,
      );
    }
    _popStencilClipBit(precompClipBit);
  }

  int _tryPushPrecompBoundsClip(_NodeEmitCtx ctx, IrComposition subComp) {
    final bool wantsClip = subComp.clipToBounds &&
        !_isFullCanvasIdentityPrecomp(ctx, subComp) &&
        subComp.width > 0.0 &&
        subComp.height > 0.0 &&
        subComp.width < 10000.0 &&
        subComp.height < 10000.0;
    if (!wantsClip) return 0;
    if (_clipDepth >= 2) {
      warnings.add(
        'Precomp clipToBounds on node "${ctx.node.name ?? ctx.node.id}" skipped '
        'in VGPU because hardware stencil clip depth reached the cap (2).',
      );
      return 0;
    }

    _closeStaticBatch();
    final _StencilMeshInfo rectMesh = _emitStencilFillMesh(
      _flattenRect(<double>[0.0, 0.0, subComp.width, subComp.height]),
    );
    if (rectMesh.fanIndexCnt == 0) return 0;
    final int clipBit = _clipDepth == 0 ? 0x80 : 0x40;
    final int clipInst = _allocSimpleNodeInstance(ctx.gpuNodeIdx);
    _emitCmd(
      VgpuCmdOp.pushClip,
      rectMesh.fanIndexOff,
      rectMesh.fanIndexCnt,
      rectMesh.coverIndexOff,
      rectMesh.coverIndexCnt,
      clipInst,
      PathFillRule.nonZero.index,
      MaskMode.add.index,
      0,
      clipBit,
      _activeClipMask,
      0,
    );
    _activeClipMask |= clipBit;
    _clipDepth++;
    return clipBit;
  }

  bool _isFullCanvasIdentityPrecomp(_NodeEmitCtx ctx, IrComposition subComp) {
    final Affine2D wa = ctx.worldAffine;
    final bool geomMatches = (subComp.width - doc.width).abs() < 1e-2 &&
        (subComp.height - doc.height).abs() < 1e-2;
    final bool affineIdentity = (wa.a - 1.0).abs() < 1e-4 &&
        wa.b.abs() < 1e-4 &&
        wa.c.abs() < 1e-4 &&
        (wa.d - 1.0).abs() < 1e-4 &&
        wa.tx.abs() < 1e-2 &&
        wa.ty.abs() < 1e-2;
    if (!geomMatches || !affineIdentity) return false;
    return _findGpuTrack(TrackTargetKind.node, ctx.compIdx, ctx.node.id,
                AnimatedProperty.position) <
            0 &&
        _findGpuTrack(TrackTargetKind.node, ctx.compIdx, ctx.node.id,
                AnimatedProperty.scale) <
            0 &&
        _findGpuTrack(TrackTargetKind.node, ctx.compIdx, ctx.node.id,
                AnimatedProperty.rotation) <
            0;
  }

  void _popStencilClipBit(int clipBit) {
    if (clipBit == 0) return;
    _closeStaticBatch();
    _emitCmd(VgpuCmdOp.popClip, clipBit);
    _activeClipMask &= ~clipBit;
    _clipDepth--;
  }

  // ---------------------------------------------------------------------------
  // IMAGE NODE LOWERING
  // ---------------------------------------------------------------------------

  void _emitImageNode(_NodeEmitCtx ctx) {
    final IrNode node = ctx.node;
    final int? imgId = node.imageId;
    if (imgId == null || imgId < 0 || imgId >= doc.images.length) return;
    final IrImageAsset asset = doc.images[imgId];
    _warnUnsupportedProgrammableBlend(node, 'image node');

    if (_tryEmitUvMeshImageNode(ctx, imgId)) return;

    final double w =
        node.imageWidth > 0 ? node.imageWidth : asset.width.toDouble();
    final double h =
        node.imageHeight > 0 ? node.imageHeight : asset.height.toDouble();
    final int vBase = imageVerts.length ~/ 4;
    imageVerts
      ..addAll(<double>[0.0, 0.0, 0.0, 0.0])
      ..addAll(<double>[w, 0.0, 1.0, 0.0])
      ..addAll(<double>[w, h, 1.0, 1.0])
      ..addAll(<double>[0.0, h, 0.0, 1.0]);
    final int idxOff = imageIndices.length;
    imageIndices.addAll(<int>[
      vBase,
      vBase + 1,
      vBase + 2,
      vBase,
      vBase + 2,
      vBase + 3,
    ]);

    final int inst = _allocSimpleNodeInstance(ctx.gpuNodeIdx);
    _closeStaticBatch();
    _emitCmd(
      VgpuCmdOp.drawImage,
      idxOff,
      6,
      inst,
      1,
      imgId,
      node.blendMode.index,
      _activeClipMask,
    );
  }

  bool _tryEmitUvMeshImageNode(_NodeEmitCtx ctx, int imgId) {
    final IrNode node = ctx.node;
    if (node.geometryIds.isEmpty) return false;
    final int gid = node.geometryIds.first;
    if (gid < 0 || gid >= doc.geometries.length) return false;
    final IrGeometry geom = doc.geometries[gid];
    if (geom.kind != GeometryKind.uvMesh ||
        geom.coordinates.length < 6 ||
        geom.coordinates.length != geom.params.length ||
        geom.indices.length < 3) {
      return false;
    }

    final int vertCount = geom.coordinates.length ~/ 2;
    final int vBase = imageVerts.length ~/ 4;
    for (int i = 0; i < vertCount; i++) {
      imageVerts
        ..add(geom.coordinates[i * 2])
        ..add(geom.coordinates[i * 2 + 1])
        ..add(geom.params[i * 2])
        ..add(geom.params[i * 2 + 1]);
    }

    final ({int isMorph, int morphOutBase}) deform =
        _packUvMeshDeformation(ctx, gid, geom, vertCount);

    final int idxOff = imageIndices.length;
    final int indexBias = deform.isMorph != 0 ? 0 : vBase;
    for (final int triIdx in geom.indices) {
      imageIndices.add(indexBias + triIdx);
    }

    final int inst = _allocSimpleNodeInstance(ctx.gpuNodeIdx);
    _closeStaticBatch();
    _emitCmd(
      VgpuCmdOp.drawImage,
      idxOff,
      geom.indices.length,
      inst,
      1,
      imgId,
      node.blendMode.index,
      _activeClipMask,
      deform.isMorph,
      deform.morphOutBase,
      vBase,
    );
    return true;
  }

  ({int isMorph, int morphOutBase}) _packUvMeshDeformation(
    _NodeEmitCtx ctx,
    int gid,
    IrGeometry geom,
    int vertCount,
  ) {
    final int morphGpuTrack = _findGpuTrack(
      TrackTargetKind.geometry,
      ctx.compIdx,
      gid,
      AnimatedProperty.pathVertices,
    );
    final int? irTrackIdx = _trackLookup[(
      TrackTargetKind.geometry,
      ctx.compIdx,
      gid,
      AnimatedProperty.pathVertices,
    )];
    if (morphGpuTrack >= 0 && irTrackIdx != null) {
      final IrTrack tr = _irTracks[irTrackIdx];
      if (tr.keyframes.isNotEmpty) {
        return (
          isMorph: 1,
          morphOutBase: _packUvMeshMorphGroup(
            ctx,
            geom,
            tr,
            (vertCount: vertCount, morphGpuTrack: morphGpuTrack),
          ),
        );
      }
    }

    final IrGeometrySkin? uvSkin = _skinByGeomId[gid];
    if (uvSkin != null &&
        uvSkin.baseCoords.length == vertCount * 2 &&
        uvSkin.packedBoneIndices.length == vertCount &&
        uvSkin.packedWeights.length == vertCount) {
      return (
        isMorph: 1,
        morphOutBase: _emitSkinGroupRaw(
          gpuNodeIdx: ctx.gpuNodeIdx,
          skin: uvSkin,
          compGpuNodes: ctx.compGpuNodes,
          baseCoords: uvSkin.baseCoords,
          packedBoneIdxs: uvSkin.packedBoneIndices,
          packedWeights: uvSkin.packedWeights,
        ),
      );
    }
    return (isMorph: 0, morphOutBase: 0);
  }

  int _packUvMeshMorphGroup(
    _NodeEmitCtx ctx,
    IrGeometry geom,
    IrTrack tr,
    ({int vertCount, int morphGpuTrack}) spec,
  ) {
    final int vertCount = spec.vertCount;
    final int morphOutBase = morphVertCount;
    final int groupIdx = morphGroups.length ~/ 8;
    final int poseBase = morphPoses.length ~/ 2;
    for (final IrKeyframe kf in tr.keyframes) {
      final List<double> kfCoords = (kf.floatListValue != null &&
              kf.floatListValue!.length == vertCount * 2)
          ? kf.floatListValue!
          : geom.coordinates;
      morphPoses.addAll(kfCoords);
    }
    int restPoseIdx = 0;
    if (_multiClipCount > 1) {
      restPoseIdx = tr.keyframes.length;
      morphPoses.addAll(geom.coordinates);
    }
    final double timeSlot =
        ctx.timeRemapGpuTrack >= 0 ? ctx.timeRemapFps : ctx.timeOffset;
    morphGroups
      ..add(spec.morphGpuTrack)
      ..add(vertCount)
      ..add(poseBase)
      ..add(morphOutBase)
      ..add(ctx.timeRemapGpuTrack & 0xFFFFFFFF)
      ..add(_f2u(timeSlot))
      ..add(restPoseIdx)
      ..add(0);
    for (int lv = 0; lv < vertCount; lv++) {
      morphVertMap
        ..add(groupIdx)
        ..add(lv);
    }
    morphVertCount += vertCount;
    return morphOutBase;
  }

  // ---------------------------------------------------------------------------
  // DRAW INSTANCE & COMMAND EMISSION
  // ---------------------------------------------------------------------------

  void _allocDrawDefZero() {
    instanceCount++;
    for (int i = 0; i < 36; i++) {
      drawDefs.add(0.0);
    }
  }

  int _allocSimpleNodeInstance(int gpuNodeIdx) {
    final int id = instanceCount++;
    drawDefs
      ..addAll(const <double>[1.0, 1.0, 1.0, 1.0])
      ..addAll(const <double>[0.0, 0.0, 0.0, 0.0])
      ..addAll(const <double>[1.0, 0.0, 0.0, 0.0])
      ..addAll(const <double>[0.0, 1.0, 0.0, 0.0])
      ..add(_i2f(gpuNodeIdx))
      ..add(_i2f(-1))
      ..add(_i2f(0))
      ..add(_i2f(0))
      ..add(_i2f(-1))
      ..add(_i2f(-1))
      ..add(_i2f(-1))
      ..add(_i2f(-1))
      ..add(_i2f(-1))
      ..add(_i2f(-1))
      ..add(_i2f(-1))
      ..add(_i2f(-1))
      ..add(_i2f(-1))
      ..add(0.0)
      ..add(-1.0)
      ..add(0.0)
      ..add(_i2f(-1))
      ..add(_i2f(-1))
      ..add(0.0)
      ..add(0.0);
    return id;
  }

  int _allocPaintInstances({
    required int gpuNodeIdx,
    required int gpuRepIdx,
    required int maxCopies,
    required IrPaint paint,
    required IrShader? gradShader,
    required int gradLutRow,
    required double baseStrokeWidth,
    required bool hasTrim,
    required double baseTrimStart,
    required double baseTrimEnd,
    required double baseTrimOffset,
    required int trColor,
    required int trPaintOp,
    required int trStrokeW,
    required int trDashOff,
    int trDashArray = -1,
    int trGradRowV = -1,
    required int trGradStart,
    required int trGradEnd,
    required int trTrimStart,
    required int trTrimEnd,
    required int trTrimOffset,
  }) {
    final int firstInst = instanceCount;
    final int c = paint.color;
    final double r = ((c >>> 16) & 0xFF) / 255.0;
    final double g = ((c >>> 8) & 0xFF) / 255.0;
    final double b = (c & 0xFF) / 255.0;
    final double a = ((c >>> 24) & 0xFF) / 255.0;

    final ({
      double gsx,
      double gsy,
      double gex,
      double gey,
      double gradRad,
      double focalOffX,
      double focalOffY,
      int gradKind,
      int tileMode,
      double gradRowV,
    }) grad = _resolvePaintGradientParams(gradShader, gradLutRow, gradLutRows);

    final (double dashOn, double dashPeriod) = _resolvePaintDashParams(paint);
    int packedMeta = 0;
    if (gradLutRow >= 0) packedMeta |= (gradLutRow + 1) & 0xFFF;
    packedMeta |= (grad.gradKind & 7) << 12;
    packedMeta |= (grad.tileMode & 3) << 15;
    if (dashPeriod > 1e-4 || trDashArray >= 0) packedMeta |= 1 << 17;
    if (hasTrim) packedMeta |= 1 << 18;
    final double capFlag = switch (paint.strokeCap) {
      CodecStrokeCap.round => 1.0,
      CodecStrokeCap.square => -1.0,
      CodecStrokeCap.butt => 0.0,
    };

    for (int copy = 0; copy < maxCopies; copy++) {
      instanceCount++;
      drawDefs
        ..add(r)
        ..add(g)
        ..add(b)
        ..add(a)
        ..add(grad.gsx)
        ..add(grad.gsy)
        ..add(grad.gex)
        ..add(grad.gey)
        ..add(paint.opacity)
        ..add(baseStrokeWidth)
        ..add(paint.dashOffset)
        ..add(grad.gradRad)
        ..add(baseTrimStart)
        ..add(baseTrimEnd)
        ..add(baseTrimOffset)
        ..add(dashPeriod)
        ..add(_i2f(gpuNodeIdx))
        ..add(_i2f(gpuRepIdx))
        ..add(_i2f(copy))
        ..add(_i2f(packedMeta))
        ..add(_i2f(trColor))
        ..add(_i2f(trPaintOp))
        ..add(_i2f(trStrokeW))
        ..add(_i2f(trDashOff))
        ..add(_i2f(trGradStart))
        ..add(_i2f(trGradEnd))
        ..add(_i2f(trTrimStart))
        ..add(_i2f(trTrimEnd))
        ..add(_i2f(trTrimOffset))
        ..add(dashOn)
        ..add(grad.gradRowV)
        ..add(capFlag)
        ..add(_i2f(trDashArray))
        ..add(_i2f(trGradRowV))
        ..add(grad.focalOffX)
        ..add(grad.focalOffY);
    }
    return firstInst;
  }

  void _emitCmd(
    int op, [
    int a1 = 0,
    int a2 = 0,
    int a3 = 0,
    int a4 = 0,
    int a5 = 0,
    int a6 = 0,
    int a7 = 0,
    int a8 = 0,
    int a9 = 0,
    int a10 = 0,
    int a11 = 0,
  ]) {
    commands
      ..add(op)
      ..add(a1)
      ..add(a2)
      ..add(a3)
      ..add(a4)
      ..add(a5)
      ..add(a6)
      ..add(a7)
      ..add(a8)
      ..add(a9)
      ..add(a10)
      ..add(a11);
  }
}

// -----------------------------------------------------------------------------
// PURE SCENE & PAINT PARAMETER HELPERS
// -----------------------------------------------------------------------------

int _encodeNodeStaticFlags(
  IrNode node, {
  required bool hasAffine,
  required bool parentIsSolo,
}) {
  int flags = 0;
  if (node.visible) flags |= 1;
  if (hasAffine) flags |= 2;
  if (node.motionAutoOrient) flags |= 4;
  if (node.kind == NodeKind.solo) flags |= 8;
  if (parentIsSolo) flags |= 16;
  return flags;
}

bool _hasNodeTransformTrack(_NodeTrackIds tr) =>
    tr.trPos >= 0 ||
    tr.trPosX >= 0 ||
    tr.trPosY >= 0 ||
    tr.trAnchor >= 0 ||
    tr.trScale >= 0 ||
    tr.trScaleX >= 0 ||
    tr.trScaleY >= 0 ||
    tr.trRot >= 0 ||
    tr.trSkew >= 0 ||
    tr.trSkewAxis >= 0 ||
    tr.trAffine >= 0 ||
    tr.trMotion >= 0;

bool _hasAnyNodeAnimTrack(_NodeTrackIds tr) =>
    _hasNodeTransformTrack(tr) ||
    tr.trOpacity >= 0 ||
    tr.trVisible >= 0 ||
    tr.trSolo >= 0;

bool _hasAnyLayerEffect(_LayerEffects e) =>
    e.blurFx != null ||
    e.tintFx != null ||
    e.shadowFx != null ||
    e.fillOverlayFx != null ||
    e.colorMatrixFx != null;

List<String> _checkColorMatrixApproximation(List<double> m) {
  const List<int> offDiagIndices = <int>[
    1,
    2,
    3,
    5,
    7,
    8,
    10,
    11,
    13,
    15,
    16,
    17,
  ];
  const List<int> scaleIndices = <int>[0, 6, 12, 18];
  const List<int> rgbBiasIndices = <int>[4, 9, 14];
  final List<String> reasons = <String>[];
  if (offDiagIndices.any((int idx) => m[idx].abs() > 1e-4)) {
    reasons.add('off-diagonal terms');
  }
  if (scaleIndices.any((int idx) => m[idx] < -1e-4 || m[idx] > 1.0 + 1e-4)) {
    reasons.add('out-of-[0,1] scale terms');
  }
  if (rgbBiasIndices
          .any((int idx) => m[idx] < -1e-4 || m[idx] > 255.0 + 1e-4) ||
      m[19].abs() > 1e-4) {
    reasons.add('out-of-range/alpha bias terms');
  }
  return reasons;
}

({
  double gsx,
  double gsy,
  double gex,
  double gey,
  double gradRad,
  double focalOffX,
  double focalOffY,
  int gradKind,
  int tileMode,
  double gradRowV,
}) _resolvePaintGradientParams(
  IrShader? gradShader,
  int gradLutRow,
  int gradLutRows,
) {
  if (gradShader == null || gradLutRow < 0) {
    return (
      gsx: 0.0,
      gsy: 0.0,
      gex: 0.0,
      gey: 0.0,
      gradRad: 0.0,
      focalOffX: 0.0,
      focalOffY: 0.0,
      gradKind: 0,
      tileMode: 0,
      gradRowV: -1.0,
    );
  }
  final double gsx = gradShader.startX;
  final double gsy = gradShader.startY;
  final double gex = gradShader.endX;
  final double gey = gradShader.endY;
  double gradRad = gradShader.radius;
  if (gradShader.kind == ShaderKind.radialGradient && gradRad <= 1e-5) {
    final double dx = gex - gsx;
    final double dy = gey - gsy;
    gradRad = math.sqrt(dx * dx + dy * dy);
  }
  final bool hasFocal = gradShader.kind == ShaderKind.radialGradient &&
      gradShader.focalX != null &&
      gradShader.focalY != null;
  final int gradKind = switch (gradShader.kind) {
    ShaderKind.linearGradient => 0,
    ShaderKind.radialGradient => 1,
    ShaderKind.sweepGradient => 2,
    ShaderKind.customGlsl => 0,
  };
  return (
    gsx: gsx,
    gsy: gsy,
    gex: gex,
    gey: gey,
    gradRad: gradRad,
    focalOffX: hasFocal ? gradShader.focalX! - gsx : 0.0,
    focalOffY: hasFocal ? gradShader.focalY! - gsy : 0.0,
    gradKind: gradKind,
    tileMode: gradShader.tileMode.index,
    gradRowV: (gradLutRow + 0.5) / math.max(gradLutRows, 1),
  );
}

(double dashOn, double dashPeriod) _resolvePaintDashParams(IrPaint paint) {
  final List<double>? da = paint.dashArray;
  if (da == null || da.isEmpty) return (0.0, 0.0);
  final double dashOn = da[0].abs();
  final double dashOffLen = da.length > 1 ? da[1].abs() : dashOn;
  return (dashOn, dashOn + dashOffLen);
}
