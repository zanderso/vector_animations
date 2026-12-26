// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'flutter_gpu_animation.dart';

const int _kMaxSinglePassOffscreens = 24;
const int _kChunkOffscreenBudget = 8;

final class _FrameViewport {
  const _FrameViewport({
    required this.scaleX,
    required this.scaleY,
    required this.offsetX,
    required this.offsetY,
    required this.scissor,
  });

  final double scaleX;
  final double scaleY;
  final double offsetX;
  final double offsetY;
  final gpu.Scissor scissor;
}

final class _FrameRenderCtx {
  const _FrameRenderCtx({
    required this.cb,
    required this.frame,
    required this.width,
    required this.height,
    required this.scissor,
    this.prebaked,
  });

  final gpu.CommandBuffer cb;
  final double frame;
  final int width;
  final int height;
  final gpu.Scissor scissor;
  final Map<int, (gpu.Texture src, gpu.Texture matte)>? prebaked;
}

_FrameViewport _computeFrameViewport(VgpuData d, int w, int h) {
  // BoxFit.contain viewport transform (design space -> OpenGL/Impeller NDC: +Y up)
  final double srcW = d.width > 0 ? d.width : w.toDouble();
  final double srcH = d.height > 0 ? d.height : h.toDouble();
  final double fitScale = math.min(w / srcW, h / srcH);
  final double padX = (w - srcW * fitScale) * 0.5;
  final double padY = (h - srcH * fitScale) * 0.5;
  final double scaleX = (2.0 * fitScale) / w;
  final double scaleY = -(2.0 * fitScale) / h;
  final double offsetX = (2.0 * padX) / w - 1.0;
  final double offsetY = 1.0 - (2.0 * padY) / h;

  final int scX = padX.floor().clamp(0, w);
  final int scY = padY.floor().clamp(0, h);
  final int scW = (srcW * fitScale).ceil().clamp(0, w - scX);
  final int scH = (srcH * fitScale).ceil().clamp(0, h - scY);
  final gpu.Scissor scissor = d.clipToBounds
      ? gpu.Scissor(x: scX, y: scY, width: scW, height: scH)
      : gpu.Scissor(x: 0, y: 0, width: w, height: h);
  return _FrameViewport(
    scaleX: scaleX,
    scaleY: scaleY,
    offsetX: offsetX,
    offsetY: offsetY,
    scissor: scissor,
  );
}

bool _isProgCompositeCmd(Int32List cmds, int off) {
  if (cmds[off + 3] != 0) return false;
  final int blendIdx = cmds[off + 4];
  return blendIdx >= CodecBlendMode.overlay.index &&
      blendIdx <= CodecBlendMode.luminosity.index;
}

bool _hasNextCompositeStage(
  Int32List cmds,
  int ci,
  int endCmd,
  int blitMode,
) =>
    blitMode >= 5 &&
    ci + 1 < endCmd &&
    cmds[(ci + 1) * kVgpuCommandStride] == VgpuCmdOp.compositeOffscreen;

bool _closesOffscreenBlock(
  Int32List cmds,
  int ci,
  int cmdCount,
  int offDepth,
) =>
    offDepth > 0 &&
    (offDepth != 1 ||
        !_hasNextCompositeStage(
          cmds,
          ci,
          cmdCount,
          cmds[ci * kVgpuCommandStride + 3],
        ));

({
  List<(int slot, int start, int end)> subPasses,
  List<int> compIndices,
  int nextIndex,
})? _findOffscreenSubPasses(Int32List cmds, int start, int end) {
  final List<(int slot, int start, int end)> subPasses = <(int, int, int)>[];
  int curSlot = 0;
  int curStart = start + 1;
  int depth = 1;
  int i = start + 1;
  int compIdx = -1;
  while (i < end) {
    final int op2 = cmds[i * kVgpuCommandStride];
    if (op2 == VgpuCmdOp.beginOffscreen) {
      final int slot2 = cmds[i * kVgpuCommandStride + 1];
      if (slot2 == 0) {
        depth++;
      } else if (depth == 1) {
        subPasses.add((curSlot, curStart, i));
        curSlot = slot2;
        curStart = i + 1;
      }
    } else if (op2 == VgpuCmdOp.compositeOffscreen) {
      if (depth == 1) {
        subPasses.add((curSlot, curStart, i));
        compIdx = i;
        break;
      }
      depth--;
    }
    i++;
  }
  if (compIdx < 0) return null;
  final List<int> compIndices = <int>[compIdx];
  while (_hasNextCompositeStage(
    cmds,
    i,
    end,
    cmds[i * kVgpuCommandStride + 3],
  )) {
    i++;
    compIndices.add(i);
  }
  return (subPasses: subPasses, compIndices: compIndices, nextIndex: i);
}

int _nextClipDepth(int op, int offDepth, int clipDepth) {
  if (offDepth != 0) return clipDepth;
  if (op == VgpuCmdOp.pushClip) return clipDepth + 1;
  if (op == VgpuCmdOp.popClip && clipDepth > 0) return clipDepth - 1;
  return clipDepth;
}

({int offDepth, int topStart, bool emitProg}) _stepOffscreenDepth(
  VgpuData d,
  int ci,
  ({int offDepth, int clipDepth, int topStart}) state,
) {
  final Int32List cmds = d.commands;
  final int off = ci * kVgpuCommandStride;
  final int op = cmds[off];
  if (op == VgpuCmdOp.beginOffscreen && cmds[off + 1] == 0) {
    final int topStart = state.offDepth == 0 ? ci : state.topStart;
    return (offDepth: state.offDepth + 1, topStart: topStart, emitProg: false);
  }
  if (op != VgpuCmdOp.compositeOffscreen ||
      !_closesOffscreenBlock(cmds, ci, d.commandCount, state.offDepth)) {
    return (
      offDepth: state.offDepth,
      topStart: state.topStart,
      emitProg: false,
    );
  }
  final bool emitProg = state.offDepth == 1 &&
      state.clipDepth == 0 &&
      _isProgCompositeCmd(cmds, off);
  final int nextDepth = state.offDepth - 1;
  return (
    offDepth: nextDepth,
    topStart: nextDepth == 0 ? -1 : state.topStart,
    emitProg: emitProg,
  );
}

List<(int start, int end, int progCompIdx)> _planOffscreenChunks(VgpuData d) {
  // Each chunk is `(start, end, progBlendCompIdx)`. When
  // `progBlendCompIdx >= 0`, the chunk consists solely of a top-level
  // offscreen block whose `compositeOffscreen` requires programmable W3C
  // blending against `prevAccum`.
  final List<(int start, int end, int progCompIdx)> chunks =
      <(int, int, int)>[];
  int chunkStart = 0;
  int clipDepth = 0;
  int offDepth = 0;
  int curTopOffStart = -1;
  int chunkOffscreens = 0;

  for (int ci = 0; ci < d.commandCount; ci++) {
    final int op = d.commands[ci * kVgpuCommandStride];
    clipDepth = _nextClipDepth(op, offDepth, clipDepth);
    final int prevOffDepth = offDepth;
    final int prevTopStart = curTopOffStart;
    final ({int offDepth, int topStart, bool emitProg}) step =
        _stepOffscreenDepth(
      d,
      ci,
      (offDepth: offDepth, clipDepth: clipDepth, topStart: curTopOffStart),
    );
    offDepth = step.offDepth;
    curTopOffStart = step.topStart;
    if (prevOffDepth == 0 && offDepth == 1) chunkOffscreens++;

    if (step.emitProg && prevTopStart >= chunkStart) {
      if (prevTopStart > chunkStart) {
        chunks.add((chunkStart, prevTopStart, -1));
      }
      chunks.add((prevTopStart, ci + 1, ci));
      chunkStart = ci + 1;
      chunkOffscreens = 0;
      continue;
    }

    final bool flushBudget = clipDepth == 0 &&
        offDepth == 0 &&
        chunkOffscreens >= _kChunkOffscreenBudget;
    if (ci == d.commandCount - 1 || flushBudget) {
      chunks.add((chunkStart, ci + 1, -1));
      chunkStart = ci + 1;
      chunkOffscreens = 0;
    }
  }
  return chunks;
}

extension _FlutterGpuRenderPassExt on FlutterGpuRenderer {
  (double effectiveMainFrame, int morphDispatchCount) _populateFrameUniforms(
    double frame,
    _FrameViewport vp,
  ) {
    final VgpuData d = animation.data;
    final double effectiveMainFrame =
        _activeClips.isNotEmpty ? _activeClips.last.$2 : frame;
    final int morphDispatchCount = d.morphVertMap.length ~/ 2;
    _frameUniformScratch[0] = vp.scaleX;
    _frameUniformScratch[1] = vp.scaleY;
    _frameUniformScratch[2] = vp.offsetX;
    _frameUniformScratch[3] = vp.offsetY;
    _frameUniformScratch[4] = effectiveMainFrame;
    _frameUniformScratch[5] = d.nodeCount.toDouble();
    _frameUniformScratch[6] = d.instanceCount.toDouble();
    _frameUniformScratch[7] = morphDispatchCount.toDouble();
    _frameUniformScratch.fillRange(8, 40, 0.0);
    if (d.clipCount > 1 && _activeClips.isNotEmpty) {
      final int nClips = math.min(_activeClips.length, 8);
      for (int i = 0; i < nClips; i++) {
        final (int cIdx, double cFrame, double cWeight) = _activeClips[i];
        _frameUniformScratch[8 + i * 4 + 0] =
            cIdx.clamp(0, d.clipCount - 1).toDouble();
        _frameUniformScratch[8 + i * 4 + 1] = cFrame;
        _frameUniformScratch[8 + i * 4 + 2] = cWeight;
      }
      _frameUniformScratch[11] = d.clipCount.toDouble();
      _frameUniformScratch[15] = d.clipTrackStride.toDouble();
    }
    _frameUniformScratch[19] = d.skinVertCount.toDouble();
    _frameUniformScratch[23] = d.morphPosesHalf != null ? 1.0 : 0.0;
    return (effectiveMainFrame, morphDispatchCount);
  }

  void _encodeComputePass(gpu.CommandBuffer cb, int morphDispatchCount) {
    final VgpuData d = animation.data;
    final FlutterGpuPipelineCache p = animation.pipelines;
    final gpu.BufferView frameUbo = _hostBuffer!.emplace(
      _frameUniformScratch.buffer.asByteData(),
    );
    final gpu.ComputePass cp = cb.createComputePass();
    if (d.nodeCount > 0) {
      cp.bindPipeline(p.nodeEvalPipeline!);
      cp.bindSet(_nodeEvalSet!);
      cp.bindUniform(p.nodeEvalFrameSlot!, frameUbo);
      cp.dispatch((d.nodeCount + 63) >> 6);
    }
    if (d.instanceCount > 0) {
      cp.bindPipeline(p.instanceEvalPipeline!);
      cp.bindSet(_instanceEvalSet!);
      cp.bindUniform(p.instanceEvalFrameSlot!, frameUbo);
      cp.dispatch((d.instanceCount + 63) >> 6);
    }
    if (morphDispatchCount > 0 && _morphEvalSet != null) {
      cp.bindPipeline(p.morphEvalPipeline!);
      cp.bindSet(_morphEvalSet!);
      cp.bindUniform(p.morphEvalFrameSlot!, frameUbo);
      cp.dispatch((morphDispatchCount + 63) >> 6);
    }
    if (d.skinVertCount > 0 && _skinEvalSet != null) {
      cp.bindPipeline(p.skinEvalPipeline!);
      cp.bindSet(_skinEvalSet!);
      cp.bindUniform(p.skinEvalFrameSlot!, frameUbo);
      cp.dispatch((d.skinVertCount + 63) >> 6);
    }
    cp.end();
  }

  gpu.RenderPass _openRenderPass(
    _FrameRenderCtx rc,
    gpu.Texture resolveTex,
    gpu.Texture? msaaTex,
    gpu.Texture dsTex,
  ) {
    final bool msaa = sampleCount == 4;
    final gpu.ColorAttachment colorAtt = msaa && msaaTex != null
        ? gpu.ColorAttachment(
            texture: msaaTex,
            resolveTexture: resolveTex,
            loadAction: gpu.LoadAction.clear,
            storeAction: gpu.StoreAction.multisampleResolve,
          )
        : gpu.ColorAttachment(
            texture: resolveTex,
            loadAction: gpu.LoadAction.clear,
            storeAction: gpu.StoreAction.store,
          );
    // NOTE: Impeller's Vulkan backend uses depthLoadAction for the combined
    // depth-stencil attachment clear op, so BOTH depthLoadAction and
    // stencilLoadAction MUST be LoadAction.clear!
    final gpu.DepthStencilAttachment dsAtt = gpu.DepthStencilAttachment(
      texture: dsTex,
      depthLoadAction: gpu.LoadAction.clear,
      depthStoreAction: gpu.StoreAction.dontCare,
      stencilLoadAction: gpu.LoadAction.clear,
      stencilStoreAction: gpu.StoreAction.dontCare,
      stencilClearValue: 0,
    );
    final gpu.RenderPass rp = rc.cb.createRenderPass(
      gpu.RenderTarget.singleColor(colorAtt, depthStencilAttachment: dsAtt),
    );
    rp.setScissor(rc.scissor);
    rp.setCullMode(gpu.CullMode.none);
    rp.setWindingOrder(gpu.WindingOrder.clockwise);
    rp.setPrimitiveType(gpu.PrimitiveType.triangle);
    rp.setColorBlendEnable(true);
    rp.setColorBlendEquation(FlutterGpuRenderer._srcOverBlend);
    rp.setStencilConfig(FlutterGpuRenderer._stencilAlwaysKeep);
    return rp;
  }

  gpu.BufferView _instanceView(int instOffset, int instCount) => gpu.BufferView(
        _instanceOutBuf!,
        offsetInBytes: instOffset * 96,
        lengthInBytes: instCount * 96,
      );

  gpu.BufferView _cmdInstanceAt(int ci, int instOff, int k) =>
      _cmdInstView[ci] ?? _instanceView(instOff + k, 1);

  void _resetPassState({bool initial = false}) {
    _boundPipelineTag = 0;
    _boundSlot0Tag = 0;
    _boundTexTag = 0;
    _boundBlendTag = initial ? CodecBlendMode.srcOver.index : -1;
    _boundStencilTag = initial ? 0 : -1;
  }

  void _ensurePipeline(
    gpu.RenderPass rp,
    int tag, {
    int desiredTexTag = 0,
    int imageIdx = -1,
  }) {
    final FlutterGpuPipelineCache p = animation.pipelines;
    if (_boundPipelineTag != tag) {
      rp.clearBindings();
      _boundSlot0Tag = 0;
      _boundTexTag = 0;
      switch (tag) {
        case 1:
          rp.bindPipeline(p.staticFillPipeline);
        case 2:
          rp.bindPipeline(p.fillPipeline);
        case 3:
          rp.bindPipeline(p.stencilPipeline);
        case 4:
          rp.bindPipeline(p.strokePipeline);
        case 5:
          rp.bindPipeline(p.imagePipeline);
        case 6:
          rp.bindPipeline(p.imageMorphPipeline);
      }
      _boundPipelineTag = tag;
    }
    if (desiredTexTag != 0 && _boundTexTag != desiredTexTag) {
      if (desiredTexTag == 1) {
        rp.bindSet(animation.fillLutBindingSet, slot: 0);
      } else if (desiredTexTag == 2) {
        rp.bindSet(animation.strokeLutBindingSet, slot: 0);
      } else if (imageIdx >= 0) {
        rp.bindSet(animation.imageBindingSets[imageIdx], slot: 0);
      }
      _boundTexTag = desiredTexTag;
    }
  }

  void _bindSlot0(gpu.RenderPass rp, int tag, gpu.BufferView view) {
    if (_boundSlot0Tag != tag) {
      rp.bindVertexBuffer(view, slot: 0);
      _boundSlot0Tag = tag;
    }
  }

  void _applyBlend(gpu.RenderPass rp, int blendIdx) {
    if (_boundBlendTag != blendIdx) {
      rp.setColorBlendEquation(FlutterGpuRenderer._blendEquationFor(blendIdx));
      _boundBlendTag = blendIdx;
    }
  }

  void _applyNoColorWrite(gpu.RenderPass rp) {
    if (_boundBlendTag != -2) {
      rp.setColorBlendEquation(FlutterGpuRenderer._noColorWriteBlend);
      _boundBlendTag = -2;
    }
  }

  void _applyDirectClipStencil(gpu.RenderPass rp, int clipMask) {
    if (_boundStencilTag == clipMask) return;
    if (clipMask == 0) {
      rp.setStencilConfig(FlutterGpuRenderer._stencilAlwaysKeep);
    } else {
      rp.setStencilReference(clipMask);
      rp.setStencilConfig(FlutterGpuRenderer._directClipStencil(clipMask));
    }
    _boundStencilTag = clipMask;
  }

  void _finishIndexedDraw(
    gpu.RenderPass rp,
    int ci,
    (int idxCnt, int instCnt) counts,
    (int blendIdx, int clipMask) state,
  ) {
    rp.bindIndexBuffer(_cmdIdxView0[ci]!, gpu.IndexType.int32);
    _applyBlend(rp, state.$1);
    _applyDirectClipStencil(rp, state.$2);
    rp.drawIndexed(counts.$1, instanceCount: counts.$2);
  }

  double _evalAnimatedOpacity(int off, double frame, double fallback) {
    final VgpuData d = animation.data;
    final Int32List cmds = d.commands;
    if (cmds[off + 7] <= 0) return fallback;
    // Animated group opacity track stored as (gpuTrackIdx + 1) in arg[7], with
    // optional timeRemap track in arg[8] and timeSlot (fps or offset) in arg[9].
    final int trOp = cmds[off + 7] - 1;
    final int trRemap = cmds[off + 8];
    final double tSlot = _i2f(cmds[off + 9]);
    final double effFrame = trRemap >= 0
        ? _evalMultiClipScalarTrack(d, trRemap, frame, 0.0) * tSlot
        : (frame - tSlot);
    return _evalMultiClipScalarTrack(d, trOp, effFrame, fallback)
        .clamp(0.0, 1.0);
  }

  (int trPos, int trCol, int trSig) _decodeShadowTracks(
    VgpuData d,
    int packedTracks,
  ) {
    if (packedTracks == 0) return (-1, -1, -1);
    if (packedTracks > 0) {
      return (
        (packedTracks & 0x3FF) - 1,
        ((packedTracks >>> 10) & 0x3FF) - 1,
        ((packedTracks >>> 20) & 0x3FF) - 1,
      );
    }
    final int extOff = -1 - packedTracks;
    if (extOff < 0 || extOff + 2 >= d.keyframeFloats.length) {
      return (-1, -1, -1);
    }
    return (
      d.keyframeFloats[extOff].round(),
      d.keyframeFloats[extOff + 1].round(),
      d.keyframeFloats[extOff + 2].round(),
    );
  }

  (double dirX, double dirY, int color) _evalDropShadowParams(
    _FrameRenderCtx rc,
    int off,
  ) {
    final VgpuData d = animation.data;
    final Int32List cmds = d.commands;
    int c0 = cmds[off + 8];
    final int c1 = cmds[off + 9];
    final int c2 = cmds[off + 10];
    final int c3 = cmds[off + 11];
    double dx = 0.0;
    double dy = 0.0;
    if (c1 != 0) {
      // Packed signed 12.4 fixed-point (dx, dy) in design pixels
      final int rawDx = (c1 >>> 16) & 0xFFFF;
      final int rawDy = c1 & 0xFFFF;
      dx = (rawDx >= 0x8000 ? rawDx - 0x10000 : rawDx) / 16.0;
      dy = (rawDy >= 0x8000 ? rawDy - 0x10000 : rawDy) / 16.0;
    }
    if (c2 != 0) {
      final double effFrame = rc.frame - _i2f(c3);
      final (int trPos, int trCol, _) = _decodeShadowTracks(d, c2);
      if (trPos >= 0) {
        (dx, dy) = _evalMultiClipVec2Track(d, trPos, effFrame, dx, dy);
      }
      if (trCol >= 0) {
        c0 = _evalMultiClipColorTrack(d, trCol, effFrame, c0);
      }
    }
    final double dirX = dx / (d.width > 1e-3 ? d.width : rc.width.toDouble());
    final double dirY =
        dy / (d.height > 1e-3 ? d.height : rc.height.toDouble());
    return (dirX, dirY, c0);
  }

  void _encodeDrawStaticBatch(gpu.RenderPass rp, int ci, int off) {
    final Int32List cmds = animation.data.commands;
    _ensurePipeline(rp, 1);
    _bindSlot0(rp, 1, _staticVertsView!);
    rp.bindVertexBuffer(_instZeroView!, slot: 1);
    _finishIndexedDraw(
        rp, ci, (cmds[off + 2], 1), (cmds[off + 3], cmds[off + 4]));
  }

  void _encodeDrawFillDirect(gpu.RenderPass rp, int ci, int off) {
    final Int32List cmds = animation.data.commands;
    final bool isMorph = cmds[off + 7] != 0;
    _ensurePipeline(rp, 2, desiredTexTag: 1);
    _bindSlot0(
      rp,
      isMorph ? 3 : 2,
      isMorph ? _dynamicMorphView! : _fillVertsView!,
    );
    rp.bindVertexBuffer(_cmdInstView[ci]!, slot: 1);
    _finishIndexedDraw(
      rp,
      ci,
      (cmds[off + 2], cmds[off + 4]),
      (cmds[off + 5], cmds[off + 6]),
    );
  }

  void _encodeDrawFillStencilCover(gpu.RenderPass rp, int ci, int off) {
    final Int32List cmds = animation.data.commands;
    final int fanIdxCnt = cmds[off + 2];
    final int covIdxCnt = cmds[off + 4];
    final int instOff = cmds[off + 5];
    final int instCnt = cmds[off + 6];
    final bool isEvenOdd = cmds[off + 7] == PathFillRule.evenOdd.index;
    final int blendIdx = cmds[off + 8];
    final int clipMask = cmds[off + 9];
    final bool isMorph = cmds[off + 10] != 0;
    final gpu.BufferView fanIdxView = _cmdIdxView0[ci]!;
    final gpu.BufferView covIdxView = _cmdIdxView1[ci]!;

    for (int k = 0; k < instCnt; k++) {
      final gpu.BufferView curInst = _cmdInstanceAt(ci, instOff, k);
      // Step 1: Stencil fan into winding bits 0x3F (respecting clipMask!)
      _ensurePipeline(rp, 3);
      _bindSlot0(
        rp,
        isMorph ? 3 : 2,
        isMorph ? _dynamicMorphView! : _fillVertsView!,
      );
      rp.bindVertexBuffer(curInst, slot: 1);
      rp.bindIndexBuffer(fanIdxView, gpu.IndexType.int32);
      _applyNoColorWrite(rp);
      rp.setStencilReference(clipMask);
      if (isEvenOdd) {
        rp.setStencilConfig(
          FlutterGpuRenderer._fanEvenOddStencil(clipMask),
          targetFace: gpu.StencilFace.both,
        );
      } else {
        rp.setStencilConfig(
          FlutterGpuRenderer._fanNzFrontStencil(clipMask),
          targetFace: gpu.StencilFace.front,
        );
        rp.setStencilConfig(
          FlutterGpuRenderer._fanNzBackStencil(clipMask),
          targetFace: gpu.StencilFace.back,
        );
      }
      rp.drawIndexed(fanIdxCnt);

      // Step 2: Cover quad shades non-zero winding & clears bits 0x3F!
      _ensurePipeline(rp, 2, desiredTexTag: 1);
      _bindSlot0(rp, 2, _fillVertsView!);
      rp.bindVertexBuffer(curInst, slot: 1);
      rp.bindIndexBuffer(covIdxView, gpu.IndexType.int32);
      _applyBlend(rp, blendIdx);
      rp.setStencilReference(0);
      rp.setStencilConfig(
        isEvenOdd
            ? FlutterGpuRenderer._stencilCoverEvenOdd
            : FlutterGpuRenderer._stencilCoverNonZero,
        targetFace: gpu.StencilFace.both,
      );
      rp.drawIndexed(covIdxCnt);
      _boundStencilTag = -1;
    }
  }

  gpu.BufferView _resolveStrokeParamsView(_FrameRenderCtx rc, int off) {
    final FlutterGpuPipelineCache p = animation.pipelines;
    final VgpuData d = animation.data;
    final int dashArg = d.commands[off + 10];
    if (dashArg == 0) return p.defaultStrokeParamsView;

    final Float32List kf = d.keyframeFloats;
    int segCount = 0;
    if (dashArg > 0) {
      final int descOff = dashArg - 1;
      if (descOff < 0 || descOff + 9 > kf.length) {
        return p.defaultStrokeParamsView;
      }
      segCount = kf[descOff].round().clamp(0, 8);
      for (int i = 0; i < 8; i++) {
        _strokeUniformScratch[i] = math.max(0.0, kf[descOff + 1 + i]);
      }
    } else {
      final int metaOff = -1 - dashArg;
      if (metaOff < 0 || metaOff + 12 > kf.length) {
        return p.defaultStrokeParamsView;
      }
      final int trDash = kf[metaOff].round();
      final int trRemap = kf[metaOff + 1].round();
      final double timeSlot = kf[metaOff + 2];
      final int baseSegCount = kf[metaOff + 3].round().clamp(0, 8);
      for (int i = 0; i < 8; i++) {
        _strokeUniformScratch[i] = math.max(0.0, kf[metaOff + 4 + i]);
      }
      final double effFrame = _resolveTimeRemapFrame(
        d,
        rc.frame,
        trRemap,
        timeSlot,
      );
      segCount = _evalMultiClipDashPatternTrack(
        d,
        trDash,
        effFrame,
        _strokeUniformScratch,
        baseSegCount,
      );
    }

    double period = 0.0;
    for (int i = 0; i < segCount; i++) {
      period += _strokeUniformScratch[i];
    }
    _strokeUniformScratch[8] = segCount.toDouble();
    _strokeUniformScratch[9] = period;
    _strokeUniformScratch[10] = 0.0;
    _strokeUniformScratch[11] = 0.0;
    return _hostBuffer!.emplace(_strokeUniformScratch.buffer.asByteData());
  }

  void _encodeDrawStroke(
    gpu.RenderPass rp,
    _FrameRenderCtx rc,
    int ci,
    int off,
  ) {
    final Int32List cmds = animation.data.commands;
    final int idxCnt = cmds[off + 2];
    final int instOff = cmds[off + 3];
    final int instCnt = cmds[off + 4];
    final int blendIdx = cmds[off + 5];
    final int clipMask = cmds[off + 6];
    final bool needsGuard = cmds[off + 7] != 0;
    final gpu.BufferView strokeParamsView = _resolveStrokeParamsView(rc, off);
    final gpu.UniformSlot strokeParamsSlot =
        animation.pipelines.strokeParamsSlot;

    if (!needsGuard) {
      _ensurePipeline(rp, 4, desiredTexTag: 2);
      rp.bindUniform(strokeParamsSlot, strokeParamsView);
      _bindSlot0(rp, 4, _strokeVertsView!);
      rp.bindVertexBuffer(_cmdInstView[ci]!, slot: 1);
      _finishIndexedDraw(rp, ci, (idxCnt, instCnt), (blendIdx, clipMask));
      return;
    }

    final int covIdxCnt = cmds[off + 9];
    final gpu.BufferView stIdxView = _cmdIdxView0[ci]!;
    final gpu.BufferView covIdxView = _cmdIdxView1[ci]!;
    for (int k = 0; k < instCnt; k++) {
      final gpu.BufferView curInst = _cmdInstanceAt(ci, instOff, k);
      _ensurePipeline(rp, 4, desiredTexTag: 2);
      rp.bindUniform(strokeParamsSlot, strokeParamsView);
      _bindSlot0(rp, 4, _strokeVertsView!);
      rp.bindVertexBuffer(curInst, slot: 1);
      rp.bindIndexBuffer(stIdxView, gpu.IndexType.int32);
      _applyBlend(rp, blendIdx);
      rp.setStencilReference(clipMask);
      rp.setStencilConfig(
        FlutterGpuRenderer._strokeGuardStencil(clipMask),
        targetFace: gpu.StencilFace.both,
      );
      rp.drawIndexed(idxCnt);

      _ensurePipeline(rp, 3);
      _bindSlot0(rp, 2, _fillVertsView!);
      rp.bindVertexBuffer(curInst, slot: 1);
      rp.bindIndexBuffer(covIdxView, gpu.IndexType.int32);
      _applyNoColorWrite(rp);
      rp.setStencilReference(0);
      rp.setStencilConfig(
        FlutterGpuRenderer._stencilStrokeGuardClear,
        targetFace: gpu.StencilFace.both,
      );
      rp.drawIndexed(covIdxCnt);
      _boundStencilTag = -1;
    }
  }

  void _encodeDrawImage(gpu.RenderPass rp, int ci, int off) {
    final Int32List cmds = animation.data.commands;
    final int imgIdx = cmds[off + 5];
    if (_hiddenImageIndices.contains(imgIdx) ||
        imgIdx < 0 ||
        imgIdx >= animation.imageBindingSets.length) {
      return;
    }
    final bool isMorph = cmds[off + 8] != 0;
    final int pipeTag = isMorph ? 6 : 5;
    final gpu.BindingSet? overrideSet = _imageOverrideSets[imgIdx];
    if (overrideSet != null) {
      _ensurePipeline(rp, pipeTag);
      rp.bindSet(overrideSet, slot: 0);
      _boundTexTag = -1;
    } else {
      _ensurePipeline(
        rp,
        pipeTag,
        desiredTexTag: 100 + imgIdx,
        imageIdx: imgIdx,
      );
    }
    if (isMorph) {
      final int posByteOff = cmds[off + 9] * 8;
      final int uvByteOff = cmds[off + 10] * 16;
      rp.bindVertexBuffer(
        gpu.BufferView(
          _dynamicMorphVertBuf!,
          offsetInBytes: posByteOff,
          lengthInBytes: _dynamicMorphVertBuf!.sizeInBytes - posByteOff,
        ),
        slot: 0,
      );
      rp.bindVertexBuffer(
        gpu.BufferView(
          animation._imageVertsBuf!,
          offsetInBytes: uvByteOff,
          lengthInBytes: animation._imageVertsBuf!.sizeInBytes - uvByteOff,
        ),
        slot: 1,
      );
      rp.bindVertexBuffer(_cmdInstView[ci]!, slot: 2);
      _boundSlot0Tag = -1;
    } else {
      _bindSlot0(rp, 5, _imageVertsView!);
      rp.bindVertexBuffer(_cmdInstView[ci]!, slot: 1);
    }
    _finishIndexedDraw(
      rp,
      ci,
      (cmds[off + 2], cmds[off + 4]),
      (cmds[off + 6], cmds[off + 7]),
    );
  }

  void _encodePushClip(gpu.RenderPass rp, int off) {
    final Int32List cmds = animation.data.commands;
    _boundBlendTag = -1;
    _boundStencilTag = -1;
    final int fanIdxCnt = cmds[off + 2];
    final bool isEvenOdd = cmds[off + 6] == PathFillRule.evenOdd.index;
    final MaskMode mode = MaskMode.values[cmds[off + 7]];
    final bool inverted = cmds[off + 8] != 0;
    final int clipBit = cmds[off + 9];
    final bool isMorph = cmds[off + 11] != 0;

    _ensurePipeline(rp, 3);
    rp.bindVertexBuffer(isMorph ? _dynamicMorphView! : _fillVertsView!,
        slot: 0);
    _boundSlot0Tag = isMorph ? 3 : 2;
    rp.bindVertexBuffer(_instanceView(cmds[off + 5], 1), slot: 1);
    rp.bindIndexBuffer(
      gpu.BufferView(
        animation._fillIndicesBuf!,
        offsetInBytes: cmds[off + 1] * 4,
        lengthInBytes: fanIdxCnt * 4,
      ),
      gpu.IndexType.int32,
    );
    rp.setColorBlendEnable(true);
    rp.setColorBlendEquation(FlutterGpuRenderer._noColorWriteBlend);
    rp.setStencilReference(0);
    if (isEvenOdd) {
      rp.setStencilConfig(
        FlutterGpuRenderer._stencilFanEvenOddUnclipped,
        targetFace: gpu.StencilFace.both,
      );
    } else {
      rp.setStencilConfig(
        FlutterGpuRenderer._stencilFanNonZeroFrontUnclipped,
        targetFace: gpu.StencilFace.front,
      );
      rp.setStencilConfig(
        FlutterGpuRenderer._stencilFanNonZeroBackUnclipped,
        targetFace: gpu.StencilFace.back,
      );
    }
    rp.drawIndexed(fanIdxCnt);

    rp.bindVertexBuffer(_fsCoverView!, slot: 0);
    _boundSlot0Tag = 6;
    rp.bindVertexBuffer(_instZeroView!, slot: 1);
    final int wMask = isEvenOdd ? 0x01 : 0x3F;
    final gpu.CompareFunction insideCmp =
        inverted ? gpu.CompareFunction.equal : gpu.CompareFunction.notEqual;
    final gpu.CompareFunction outsideCmp =
        inverted ? gpu.CompareFunction.notEqual : gpu.CompareFunction.equal;

    void applyMaskOp(gpu.CompareFunction cmp, gpu.StencilOperation passOp) {
      rp.setStencilConfig(
        FlutterGpuRenderer._stencilKeepOp(cmp, passOp, wMask, clipBit),
        targetFace: gpu.StencilFace.both,
      );
      rp.draw(6);
    }

    rp.setStencilReference(0);
    switch (mode) {
      case MaskMode.add:
      case MaskMode.none:
        applyMaskOp(insideCmp, gpu.StencilOperation.zero);
        applyMaskOp(insideCmp, gpu.StencilOperation.invert);
      case MaskMode.subtract:
        applyMaskOp(insideCmp, gpu.StencilOperation.zero);
      case MaskMode.intersect:
        applyMaskOp(outsideCmp, gpu.StencilOperation.zero);
      case MaskMode.difference:
        applyMaskOp(insideCmp, gpu.StencilOperation.invert);
    }

    rp.setStencilConfig(
      FlutterGpuRenderer._stencilZeroMask(0x3F),
      targetFace: gpu.StencilFace.both,
    );
    rp.draw(6);
  }

  void _encodePopClip(gpu.RenderPass rp, int off) {
    _boundBlendTag = -1;
    _boundStencilTag = -1;
    final int clipBit = animation.data.commands[off + 1];
    _ensurePipeline(rp, 3);
    rp.bindVertexBuffer(_fsCoverView!, slot: 0);
    _boundSlot0Tag = 6;
    rp.bindVertexBuffer(_instZeroView!, slot: 1);
    rp.setColorBlendEnable(true);
    rp.setColorBlendEquation(FlutterGpuRenderer._noColorWriteBlend);
    rp.setStencilReference(0);
    rp.setStencilConfig(
      FlutterGpuRenderer._stencilZeroMask(clipBit),
      targetFace: gpu.StencilFace.both,
    );
    rp.draw(6);
  }

  void _encodeCmdRange(
    gpu.RenderPass rp,
    _FrameRenderCtx rc,
    int startCmd,
    int endCmd,
  ) {
    _resetPassState(initial: true);
    final Int32List cmds = animation.data.commands;
    final bool hasPrebaked = rc.prebaked != null;
    int skipDepth = 0;

    for (int ci = startCmd; ci < endCmd; ci++) {
      final int off = ci * kVgpuCommandStride;
      final int op = cmds[off];

      if (hasPrebaked) {
        if (op == VgpuCmdOp.beginOffscreen ||
            op == VgpuCmdOp.compositeOffscreen) {
          skipDepth = _handlePrebakedOffscreen(rp, rc, (ci, endCmd, skipDepth));
          continue;
        }
        if (skipDepth > 0) continue;
      }

      switch (op) {
        case VgpuCmdOp.drawStaticBatch:
          _encodeDrawStaticBatch(rp, ci, off);
        case VgpuCmdOp.drawFillDirect:
          _encodeDrawFillDirect(rp, ci, off);
        case VgpuCmdOp.drawFillStencilCover:
          _encodeDrawFillStencilCover(rp, ci, off);
        case VgpuCmdOp.drawStroke:
          _encodeDrawStroke(rp, rc, ci, off);
        case VgpuCmdOp.drawImage:
          _encodeDrawImage(rp, ci, off);
        case VgpuCmdOp.pushClip:
          _encodePushClip(rp, off);
        case VgpuCmdOp.popClip:
          _encodePopClip(rp, off);
      }
    }
  }

  int _handlePrebakedOffscreen(
    gpu.RenderPass rp,
    _FrameRenderCtx rc,
    (int ci, int endCmd, int skipDepth) state,
  ) {
    final (int ci, int endCmd, int skipDepth) = state;
    final Int32List cmds = animation.data.commands;
    final int off = ci * kVgpuCommandStride;
    if (cmds[off] == VgpuCmdOp.beginOffscreen) {
      return cmds[off + 1] == 0 ? skipDepth + 1 : skipDepth;
    }
    if (skipDepth > 1) return skipDepth - 1;
    final int blitMode = cmds[off + 3];
    final int nextDepth =
        skipDepth == 1 && !_hasNextCompositeStage(cmds, ci, endCmd, blitMode)
            ? 0
            : skipDepth;
    final (gpu.Texture, gpu.Texture)? pair = rc.prebaked?[ci];
    if (pair == null) return nextDepth;

    final double param0 = _i2f(cmds[off + 6]);
    double effMode = blitMode.toDouble();
    double alphaOrSigma = blitMode == 5 ? _i2f(cmds[off + 7]) : param0;
    if (blitMode == 0) {
      alphaOrSigma = _evalAnimatedOpacity(off, rc.frame, param0);
    } else if (blitMode == 5) {
      // Full 2D blur already prebaked in Pass A via `_runSeparableBlur`.
      effMode = 0.0;
      alphaOrSigma = param0;
    }
    int c0 = cmds[off + 8];
    double dirX = 0.0;
    double dirY = 0.0;
    if (blitMode == 7) {
      (dirX, dirY, c0) = _evalDropShadowParams(rc, off);
    }
    rp.clearBindings();
    _resetPassState();
    _drawBlitQuad(
      rp,
      srcTex: pair.$1,
      matteTex: pair.$2,
      mode: effMode,
      alphaOrSigma: alphaOrSigma,
      dirX: dirX,
      dirY: dirY,
      c0: c0,
      c1: cmds[off + 9],
      blendIdx: cmds[off + 4],
      clipMask: cmds[off + 5],
      colorMatrixOffset: blitMode == 10 ? c0 : -1,
    );
    rp.clearBindings();
    _resetPassState();
    return nextDepth;
  }

  List<double> _blurStages(double sigma) {
    if (sigma <= 1e-3) return const <double>[];
    if (sigma > 12.0) {
      return <double>[8.0, math.sqrt(sigma * sigma - 64.0)];
    }
    return <double>[sigma];
  }

  gpu.Texture _runSeparableBlur(
    _FrameRenderCtx rc,
    gpu.Texture inputTex,
    double sigmaX,
    double sigmaY, {
    bool preserveInput = false,
  }) {
    final List<(double sigma, double dirX, double dirY)> passes =
        <(double, double, double)>[];
    for (final double sx in _blurStages(sigmaX)) {
      passes.add((sx, 1.0 / rc.width, 0.0));
    }
    for (final double sy in _blurStages(sigmaY)) {
      passes.add((sy, 0.0, 1.0 / rc.height));
    }
    if (passes.isEmpty) return inputTex;

    final int n = passes.length;
    final gpu.Texture dstTex = (preserveInput || n.isOdd)
        ? _ensureOffscreenPoolTex(_offscreenPoolCursor++)
        : inputTex;
    gpu.Texture? scratchTex;
    gpu.Texture cur = inputTex;
    for (int i = 0; i < n; i++) {
      final bool writeToDst = ((n - 1 - i) & 1) == 0;
      final gpu.Texture target =
          writeToDst ? dstTex : (scratchTex ??= _ensureBlurScratchTex());
      _runBlurAxisPass(rc, cur, target, passes[i]);
      cur = target;
    }
    return cur;
  }

  void _runBlurAxisPass(
    _FrameRenderCtx rc,
    gpu.Texture src,
    gpu.Texture dst,
    (double sigma, double dirX, double dirY) params,
  ) {
    final gpu.RenderPass pass = _openRenderPass(
      rc,
      dst,
      _offscreenMsaa,
      _offscreenDs!,
    );
    _drawBlitQuad(
      pass,
      srcTex: src,
      matteTex: animation.pipelines.dummyTexture,
      mode: 5.0,
      alphaOrSigma: params.$1,
      dirX: params.$2,
      dirY: params.$3,
      c0: 0,
      c1: 0,
      blendIdx: CodecBlendMode.srcOver.index,
      clipMask: 0,
    );
    pass.end();
  }

  double _evalBlurEffFrame(VgpuData d, Int32List cmds, int cOff, double frame) {
    final int trRemap = cmds[cOff + 9];
    final double tSlot = _i2f(cmds[cOff + 10]);
    return trRemap >= 0
        ? _evalMultiClipScalarTrack(d, trRemap, frame, 0.0) * tSlot
        : (frame - tSlot);
  }

  double _evalShadowSigmaPx(int cOff, double frame, double designScale) {
    final VgpuData d = animation.data;
    final Int32List cmds = d.commands;
    final double param1 = _i2f(cmds[cOff + 7]);
    final (_, _, int trSig) = _decodeShadowTracks(d, cmds[cOff + 10]);
    if (trSig < 0) return param1 * designScale;
    return _evalMultiClipScalarTrack(
          d,
          trSig,
          frame - _i2f(cmds[cOff + 11]),
          param1,
        ) *
        designScale;
  }

  (double sigmaXPx, double sigmaYPx) _evalBlurSigmasPx(
    int cOff,
    double frame,
    double designScale,
  ) {
    final VgpuData d = animation.data;
    final Int32List cmds = d.commands;
    final double baseSigX = _i2f(cmds[cOff + 7]);
    final int trSigXPlus1 = cmds[cOff + 8];
    final double sigX = trSigXPlus1 > 0
        ? _evalMultiClipScalarTrack(
            d,
            trSigXPlus1 - 1,
            _evalBlurEffFrame(d, cmds, cOff, frame),
            baseSigX,
          )
        : baseSigX;
    double sigY = sigX;
    final int anisoArg11 = cmds[cOff + 11];
    if (anisoArg11 > 0 && anisoArg11 < d.keyframeFloats.length) {
      final int anisoOff = anisoArg11 - 1;
      final double baseSigY = d.keyframeFloats[anisoOff];
      final int trSigYPlus1 = d.keyframeFloats[anisoOff + 1].round();
      sigY = trSigYPlus1 > 0
          ? _evalMultiClipScalarTrack(
              d,
              trSigYPlus1 - 1,
              _evalBlurEffFrame(d, cmds, cOff, frame),
              baseSigY,
            )
          : baseSigY;
    }
    return (sigX * designScale, sigY * designScale);
  }

  gpu.Texture _allocPoolTexIf(bool needed) => needed
      ? _ensureOffscreenPoolTex(_offscreenPoolCursor++)
      : animation.pipelines.dummyTexture;

  void _prebakeOffscreenRange(_FrameRenderCtx rc, int start, int end) {
    final Int32List cmds = animation.data.commands;
    final Map<int, (gpu.Texture src, gpu.Texture matte)> prebakedMap =
        rc.prebaked!;
    int i = start;
    while (i < end) {
      final int off = i * kVgpuCommandStride;
      if (cmds[off] != VgpuCmdOp.beginOffscreen || cmds[off + 1] != 0) {
        i++;
        continue;
      }
      final parsed = _findOffscreenSubPasses(cmds, i, end);
      if (parsed == null) break;
      i = parsed.nextIndex + 1;

      // Allocate output target textures for this block first so any inner
      // nested offscreen textures can be recycled immediately after each
      // subpass resolves.
      final gpu.Texture srcTex =
          _allocPoolTexIf(parsed.subPasses.any((e) => e.$1 == 0));
      final gpu.Texture matteTex =
          _allocPoolTexIf(parsed.subPasses.any((e) => e.$1 != 0));

      final int innerCursorStart = _offscreenPoolCursor;
      for (final (int slot, int s, int e) in parsed.subPasses) {
        _prebakeOffscreenRange(rc, s, e);
        final gpu.RenderPass opPass = _openRenderPass(
          rc,
          slot == 0 ? srcTex : matteTex,
          _offscreenMsaa,
          _offscreenDs!,
        );
        _encodeCmdRange(opPass, rc, s, e);
        opPass.end();
        _offscreenPoolCursor = innerCursorStart;
        prebakedMap.removeWhere((int k, _) => k >= s && k < e);
      }

      _bakeCompositeStages(rc, parsed.compIndices, (srcTex, matteTex));
    }
  }

  void _bakeCompositeStages(
    _FrameRenderCtx rc,
    List<int> compIndices,
    (gpu.Texture src, gpu.Texture matte) textures,
  ) {
    final (gpu.Texture srcTex, gpu.Texture matteTex) = textures;
    final double designW = animation.data.width;
    final double designScale = designW > 1e-3 ? (rc.width / designW) : 1.0;
    final Int32List cmds = animation.data.commands;
    final Map<int, (gpu.Texture src, gpu.Texture matte)> prebakedMap =
        rc.prebaked!;
    gpu.Texture curFgTex = srcTex;

    for (int ciIdx = 0; ciIdx < compIndices.length; ciIdx++) {
      final int cIdx = compIndices[ciIdx];
      final bool isLast = ciIdx == compIndices.length - 1;
      final int cOff = cIdx * kVgpuCommandStride;
      switch (cmds[cOff + 3]) {
        case 7:
          final double shSigmaPx =
              _evalShadowSigmaPx(cOff, rc.frame, designScale);
          prebakedMap[cIdx] = (
            _runSeparableBlur(
              rc,
              srcTex,
              shSigmaPx,
              shSigmaPx,
              preserveInput: true,
            ),
            matteTex,
          );
        case 5:
          final (double sigXPx, double sigYPx) =
              _evalBlurSigmasPx(cOff, rc.frame, designScale);
          curFgTex = _runSeparableBlur(rc, curFgTex, sigXPx, sigYPx);
          if (isLast) prebakedMap[cIdx] = (curFgTex, matteTex);
        default:
          if (isLast) {
            prebakedMap[cIdx] = (curFgTex, matteTex);
          } else {
            curFgTex = _runMidCompositePass(rc, cOff, (curFgTex, matteTex));
          }
      }
    }
  }

  gpu.Texture _runMidCompositePass(
    _FrameRenderCtx rc,
    int cOff,
    (gpu.Texture src, gpu.Texture matte) textures,
  ) {
    final Int32List cmds = animation.data.commands;
    final int blitMode = cmds[cOff + 3];
    final int c0 = cmds[cOff + 8];
    final gpu.Texture nextTex = _ensureOffscreenPoolTex(_offscreenPoolCursor++);
    final gpu.RenderPass midPass = _openRenderPass(
      rc,
      nextTex,
      _offscreenMsaa,
      _offscreenDs!,
    );
    _drawBlitQuad(
      midPass,
      srcTex: textures.$1,
      matteTex: textures.$2,
      mode: blitMode.toDouble(),
      alphaOrSigma: _i2f(cmds[cOff + 6]),
      dirX: 0.0,
      dirY: 0.0,
      c0: c0,
      c1: cmds[cOff + 9],
      blendIdx: CodecBlendMode.srcOver.index,
      clipMask: 0,
      colorMatrixOffset: blitMode == 10 ? c0 : -1,
    );
    midPass.end();
    return nextTex;
  }

  void _renderSingleMainPass(
    _FrameRenderCtx rc,
    gpu.GpuSurfaceFrame surfaceFrame,
  ) {
    dev.Timeline.startSync('VGPU.mainRenderPass');
    final gpu.RenderPass mainRp = _openRenderPass(
      rc,
      surfaceFrame.colorTexture,
      _msaaColorTex,
      _depthStencilTex!,
    );
    _encodeCmdRange(mainRp, rc, 0, animation.data.commandCount);
    mainRp.end();
    dev.Timeline.finishSync();
  }

  void _renderChunkedOffscreens(
    _FrameRenderCtx rc,
    gpu.GpuSurfaceFrame surfaceFrame,
  ) {
    dev.Timeline.startSync('VGPU.mainRenderPass');
    final VgpuData d = animation.data;
    final Int32List cmds = d.commands;
    final Map<int, (gpu.Texture src, gpu.Texture matte)> prebakedMap =
        rc.prebaked!;
    final List<(int start, int end, int progCompIdx)> chunks =
        _planOffscreenChunks(d);
    gpu.Texture? prevAccum;
    bool useB = false;

    for (int idx = 0; idx < chunks.length; idx++) {
      final (int cStart, int cEnd, int progCompIdx) = chunks[idx];
      final bool isLastChunk = idx == chunks.length - 1;
      prebakedMap.clear();
      _offscreenPoolCursor = 0;
      _prebakeOffscreenRange(rc, cStart, cEnd);

      final (gpu.Texture dstTex, gpu.Texture? msaaTex, gpu.Texture dsTex) =
          isLastChunk
              ? (surfaceFrame.colorTexture, _msaaColorTex, _depthStencilTex!)
              : (_ensureChunkAccumTex(useB), _offscreenMsaa, _offscreenDs!);
      final gpu.RenderPass chunkRp =
          _openRenderPass(rc, dstTex, msaaTex, dsTex);
      if (progCompIdx < 0) {
        if (prevAccum != null) {
          _drawBlitQuad(
            chunkRp,
            srcTex: prevAccum,
            matteTex: animation.pipelines.dummyTexture,
            mode: 0.0,
            alphaOrSigma: 1.0,
            dirX: 0.0,
            dirY: 0.0,
            c0: 0,
            c1: 0,
            blendIdx: CodecBlendMode.srcOver.index,
            clipMask: 0,
          );
          chunkRp.clearBindings();
        }
        _encodeCmdRange(chunkRp, rc, cStart, cEnd);
      } else if (prebakedMap[progCompIdx]
          case final (gpu.Texture, gpu.Texture) pair) {
        final int cOff = progCompIdx * kVgpuCommandStride;
        final double alpha =
            _evalAnimatedOpacity(cOff, rc.frame, _i2f(cmds[cOff + 6]));
        _drawBlitQuad(
          chunkRp,
          srcTex: pair.$1,
          matteTex: prevAccum ?? animation.pipelines.dummyTexture,
          mode: prevAccum != null ? (100.0 + cmds[cOff + 4]) : 0.0,
          alphaOrSigma: alpha,
          dirX: 0.0,
          dirY: 0.0,
          c0: 0,
          c1: 0,
          blendIdx: CodecBlendMode.srcOver.index,
          clipMask: 0,
        );
      }
      chunkRp.end();
      prevAccum = dstTex;
      useB = !useB;
    }
    dev.Timeline.finishSync();
  }
}
