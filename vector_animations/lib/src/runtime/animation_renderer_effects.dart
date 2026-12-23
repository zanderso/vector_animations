// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'animation_renderer.dart';

const ui.ColorFilter _kLumaMatteColorFilter = ui.ColorFilter.matrix(<double>[
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0.2126,
  0.7152,
  0.0722,
  0,
  0,
]);

bool _isLiveInnerFeatherEffect(EffectData fx) =>
    fx.kind == EffectKind.gaussianBlur &&
    fx.intParams != null &&
    fx.intParams!.isNotEmpty &&
    fx.intParams![0] == 1;

bool _isColorFilterEffectKind(EffectKind k) =>
    k == EffectKind.colorMatrix ||
    k == EffectKind.fillOverlay ||
    k == EffectKind.tint;

final class _GlslRasterTarget {
  const _GlslRasterTarget({
    required this.compBounds,
    required this.imgW,
    required this.imgH,
    required this.sx,
    required this.sy,
  });

  factory _GlslRasterTarget.fromBounds(ui.Rect compBounds, double ctmScale) {
    final double baseW = math.max(1.0, compBounds.width);
    final double baseH = math.max(1.0, compBounds.height);
    final double maxDim = math.max(baseW, baseH);
    const int maxTex = AnimationRenderer._kMaxGlslTextureDim;
    final double rasterScale =
        math.min(ctmScale, maxTex / maxDim).clamp(0.1, 4.0);
    final int imgW = (baseW * rasterScale).ceil().clamp(1, maxTex);
    final int imgH = (baseH * rasterScale).ceil().clamp(1, maxTex);
    return _GlslRasterTarget(
      compBounds: compBounds,
      imgW: imgW,
      imgH: imgH,
      sx: imgW / baseW,
      sy: imgH / baseH,
    );
  }

  final ui.Rect compBounds;
  final int imgW;
  final int imgH;
  final double sx;
  final double sy;

  ui.Rect get pixelRect =>
      ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble());
}

ui.Image _renderShaderToImage(
  ui.FragmentShader shader,
  _GlslRasterTarget target,
) {
  // Evaluate fragment shader in a 1:1 offscreen buffer so FlutterFragCoord()
  // matches exact local [0..imgW, 0..imgH] coordinates regardless of widget
  // offset, FittedBox scale, DPR, or ancestor transforms!
  final ui.PictureRecorder outRec = ui.PictureRecorder();
  final ui.Canvas outCanvas = ui.Canvas(outRec, target.pixelRect);
  outCanvas.drawRect(target.pixelRect, ui.Paint()..shader = shader);
  final ui.Picture outPic = outRec.endRecording();
  try {
    return outPic.toImageSync(target.imgW, target.imgH);
  } finally {
    outPic.dispose();
  }
}

ui.ColorFilter? _buildTintColorFilter(EffectData fx, Float32List p) {
  if (p.isEmpty || fx.intParams == null || fx.intParams!.length < 2) {
    return null;
  }
  final double amt = p[0].clamp(0.0, 1.0);
  if (amt <= 1e-4) return null;
  final int blk = fx.intParams![0];
  final int wht = fx.intParams![1];
  final double br = ((blk >>> 16) & 0xFF) / 255.0;
  final double bg = ((blk >>> 8) & 0xFF) / 255.0;
  final double bb = (blk & 0xFF) / 255.0;
  final double wr = ((wht >>> 16) & 0xFF) / 255.0;
  final double wg = ((wht >>> 8) & 0xFF) / 255.0;
  final double wb = (wht & 0xFF) / 255.0;
  final double dr = wr - br, dg = wg - bg, db = wb - bb;
  final double inv = 1.0 - amt;
  return ui.ColorFilter.matrix(<double>[
    inv + amt * 0.2126 * dr,
    amt * 0.7152 * dr,
    amt * 0.0722 * dr,
    0,
    amt * br * 255,
    amt * 0.2126 * dg,
    inv + amt * 0.7152 * dg,
    amt * 0.0722 * dg,
    0,
    amt * bg * 255,
    amt * 0.2126 * db,
    amt * 0.7152 * db,
    inv + amt * 0.0722 * db,
    0,
    amt * bb * 255,
    0,
    0,
    0,
    1,
    0,
  ]);
}

ui.ColorFilter? _buildSingleColorFilter(
  EffectData fx,
  Float32List p, {
  int? colorOverride,
  bool skipTint = false,
}) {
  if (fx.kind == EffectKind.colorMatrix && p.length == 20) {
    return ui.ColorFilter.matrix(p.toList());
  }
  if (fx.kind == EffectKind.fillOverlay &&
      (colorOverride != null ||
          (fx.intParams != null && fx.intParams!.isNotEmpty))) {
    final double op = p.isNotEmpty ? p[0].clamp(0.0, 1.0) : 1.0;
    final int c = colorOverride ?? fx.intParams!.first;
    final int a = (((c >>> 24) & 0xFF) * op).round().clamp(0, 255);
    return ui.ColorFilter.mode(
      ui.Color((a << 24) | (c & 0x00FFFFFF)),
      ui.BlendMode.srcATop,
    );
  }
  if (!skipTint && fx.kind == EffectKind.tint) {
    return _buildTintColorFilter(fx, p);
  }
  return null;
}

extension _AnimationRendererEffects on AnimationRenderer {
  double _canvasCtmScale(ui.Canvas canvas) {
    final Float64List m = canvas.getTransform();
    final double sx = math.sqrt(m[0] * m[0] + m[1] * m[1]);
    final double sy = math.sqrt(m[4] * m[4] + m[5] * m[5]);
    final double s = math.max(sx, sy);
    return s.isFinite && s > 1e-4 ? s.clamp(1.0, 4.0) : 1.0;
  }

  int? _liveInnerFeatherEffectId(NodeData node) {
    for (final int fxId in node.effectIds) {
      if (fxId < animation.data.effects.length &&
          _isLiveInnerFeatherEffect(animation.data.effects[fxId])) {
        return fxId;
      }
    }
    return null;
  }

  int? _findNodeEffect(NodeData node, EffectKind kind) {
    for (final int fxId in node.effectIds) {
      if (fxId < animation.data.effects.length &&
          animation.data.effects[fxId].kind == kind) {
        return fxId;
      }
    }
    return null;
  }

  void _configureLayerPaint(
    double opacity,
    CodecBlendMode blendMode, {
    ui.ImageFilter? imageFilter,
    ui.ColorFilter? colorFilter,
  }) {
    _layerPaint
      ..color = ui.Color.fromARGB(
        (opacity * 255.0).round().clamp(0, 255),
        255,
        255,
        255,
      )
      ..blendMode = _toUiBlendMode(blendMode)
      ..imageFilter = imageFilter
      ..colorFilter = colorFilter;
  }

  ui.Image _rasterizeToOffscreenImage(
    _GlslRasterTarget target,
    void Function(ui.Canvas) paintCallback,
  ) {
    final ui.PictureRecorder rec = ui.PictureRecorder();
    final ui.Canvas offCanvas = ui.Canvas(rec, target.pixelRect)
      ..scale(target.sx, target.sy);
    paintCallback(offCanvas);
    final ui.Picture pic = rec.endRecording();
    try {
      return pic.toImageSync(target.imgW, target.imgH);
    } finally {
      pic.dispose();
    }
  }

  void _drawTransientOffscreenImage(
    ui.Canvas canvas,
    ui.Image outImg,
    _GlslRasterTarget target,
    _ShapeDrawStyle style,
  ) {
    _currFrameImages.add(outImg);
    _configureScratchImagePaint(style);
    canvas.drawImageRect(
      outImg,
      target.pixelRect,
      target.compBounds,
      _scratchPaint,
    );
  }

  bool _tryCompositeGlslShader(
    ui.Canvas canvas,
    _GlslRasterTarget target,
    _ShapeDrawStyle style,
    ui.FragmentShader Function() createShader,
  ) {
    ui.FragmentShader? shader;
    ui.Image? outImg;
    try {
      shader = createShader();
      outImg = _renderShaderToImage(shader, target);
    } catch (_) {
      outImg?.dispose();
      return false;
    } finally {
      shader?.dispose();
    }
    _drawTransientOffscreenImage(canvas, outImg, target, style);
    return true;
  }

  void _paintDropShadow(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
  ) {
    final CompositionData comp = animation.data.compositions[compIdx];
    final NodeData node = comp.nodes[nodeIdx];
    final int? shadowFxId = _findNodeEffect(node, EffectKind.dropShadow);
    if (shadowFxId == null) return;

    final EffectData fx = animation.data.effects[shadowFxId];
    final EvaluatedEffectState fxState = evaluator.effectStates[shadowFxId];
    final Float32List p = fxState.params;
    final double dx = p.isNotEmpty ? p[0] : 2.0;
    final double dy = p.length > 1 ? p[1] : 2.0;
    final double sigma = p.length > 2 ? p[2] : 2.0;
    final int shadowArgb =
        fxState.colorOverride ?? fx.intParams?.firstOrNull ?? 0x80000000;
    final ui.Rect compBounds = ui.Rect.fromLTWH(0, 0, comp.width, comp.height);
    final ui.Rect? parentBounds =
        _estimateNodeParentSpaceBounds(compIdx, nodeIdx, pass);
    final ui.Rect shadowLayerBounds = parentBounds != null
        ? parentBounds.inflate(sigma * 3.5 + 2.0)
        : compBounds.inflate(dx.abs() + dy.abs() + sigma * 3.5 + 4.0);
    final CodecBlendMode effectiveShadowBlend =
        node.blendMode != CodecBlendMode.srcOver
            ? node.blendMode
            : pass.inheritedBlendMode;
    canvas.save();
    canvas.translate(dx, dy);
    canvas.saveLayer(
      shadowLayerBounds,
      ui.Paint()
        ..blendMode = _toUiBlendMode(effectiveShadowBlend)
        ..colorFilter = ui.ColorFilter.mode(
          ui.Color(shadowArgb),
          ui.BlendMode.srcIn,
        )
        ..imageFilter = sigma > 0.05
            ? ui.ImageFilter.blur(
                sigmaX: sigma,
                sigmaY: sigma,
                tileMode: ui.TileMode.decal,
              )
            : null,
    );
    _paintNodeUncached(
      canvas,
      compIdx,
      nodeIdx,
      pass.copyWith(
        ignorePostEffects: true,
        ignoreBlendMode: true,
        inheritedBlendMode: CodecBlendMode.srcOver,
      ),
    );
    canvas.restore();
    canvas.restore();
  }

  double? _resolveDirectMaskBlurSigma(
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
    CodecBlendMode effectiveBlendMode,
  ) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    if (pass.inheritedMaskBlurSigma != null ||
        node.effectIds.length != 1 ||
        node.masks.isNotEmpty) {
      return null;
    }
    if (effectiveBlendMode != CodecBlendMode.srcOver &&
        node.kind != NodeKind.shape &&
        !_canFoldBlendByComp[compIdx][nodeIdx]) {
      return null;
    }
    final int fxId = node.effectIds.first;
    if (fxId >= animation.data.effects.length ||
        animation.data.effects[fxId].kind != EffectKind.gaussianBlur) {
      return null;
    }
    final Float32List p = evaluator.effectStates[fxId].params;
    if (p.length < 2 || p[0] <= 0.05 || (p[0] - p[1]).abs() >= 0.01) {
      return null;
    }
    return _isSolidFillSubtree(compIdx, nodeIdx) ? p[0] : null;
  }

  ui.Rect _localMaskUniverse(
    int compIdx,
    int nodeIdx,
    ui.Path maskPath,
  ) {
    final CompositionData comp = animation.data.compositions[compIdx];
    final ui.Rect compBounds = ui.Rect.fromLTWH(0, 0, comp.width, comp.height);
    final _Affine2D localAff = _nodeLocalAffine(
      comp.nodes[nodeIdx],
      evaluator.nodeStatesByComp[compIdx][nodeIdx],
    );
    final ui.Rect invComp = _inverseTransformRect(compBounds, localAff);
    final ui.Rect mb = maskPath.getBounds();
    ui.Rect uni = compBounds.expandToInclude(invComp);
    if (mb.isFinite && !mb.isEmpty) {
      uni = uni.expandToInclude(mb);
    }
    return uni.inflate(512.0);
  }

  ui.Path _resolveMaskPath(
    int compIdx,
    int nodeIdx,
    MaskData mask, {
    bool forceInvert = false,
  }) {
    ui.Path maskPath = _resolveGeometryPath(mask.geometryId);
    if (mask.inverted) {
      maskPath = ui.Path.combine(
        ui.PathOperation.difference,
        ui.Path()..addRect(_localMaskUniverse(compIdx, nodeIdx, maskPath)),
        maskPath,
      );
    }
    if (forceInvert) {
      maskPath = ui.Path.combine(
        ui.PathOperation.difference,
        ui.Path()..addRect(_localMaskUniverse(compIdx, nodeIdx, maskPath)),
        maskPath,
      );
    }
    return maskPath;
  }

  ui.Path? _buildCombinedMaskPath(int compIdx, int nodeIdx) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    ui.Path? combinedMask;
    for (final MaskData mask in node.masks) {
      if (mask.mode == MaskMode.none) continue;
      final bool invertFirstSubtract =
          combinedMask == null && mask.mode == MaskMode.subtract;
      final ui.Path maskPath = _resolveMaskPath(
        compIdx,
        nodeIdx,
        mask,
        forceInvert: invertFirstSubtract,
      );
      if (combinedMask == null) {
        combinedMask = maskPath;
      } else {
        final ui.PathOperation op = switch (mask.mode) {
          MaskMode.add => ui.PathOperation.union,
          MaskMode.subtract => ui.PathOperation.difference,
          MaskMode.intersect => ui.PathOperation.intersect,
          MaskMode.difference => ui.PathOperation.xor,
          MaskMode.none => ui.PathOperation.union,
        };
        combinedMask = ui.Path.combine(op, combinedMask, maskPath);
      }
    }
    return combinedMask;
  }

  void _applyTranslucentMasks(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    ui.Rect? layerBounds,
  ) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    // Composite translucent vector masks via a dstIn alpha-matte layer.
    _matteLayerPaint
      ..blendMode = ui.BlendMode.dstIn
      ..colorFilter = null;
    canvas.saveLayer(layerBounds, _matteLayerPaint);
    bool firstMask = true;
    for (final MaskData mask in node.masks) {
      if (mask.mode == MaskMode.none) continue;
      final ui.Path maskPath = _resolveMaskPath(
        compIdx,
        nodeIdx,
        mask,
        forceInvert: firstMask && mask.mode == MaskMode.subtract,
      );
      final int alpha = (mask.opacity * 255.0).round().clamp(0, 255);
      final ui.BlendMode maskBlend = firstMask
          ? ui.BlendMode.srcOver
          : switch (mask.mode) {
              MaskMode.add => ui.BlendMode.srcOver,
              MaskMode.subtract => ui.BlendMode.dstOut,
              MaskMode.intersect => ui.BlendMode.dstIn,
              MaskMode.difference => ui.BlendMode.xor,
              MaskMode.none => ui.BlendMode.srcOver,
            };
      _scratchPaint
        ..style = ui.PaintingStyle.fill
        ..color = ui.Color.fromARGB(alpha, 255, 255, 255)
        ..blendMode = maskBlend
        ..shader = null
        ..colorFilter = null
        ..imageFilter = null
        ..maskFilter = null;
      canvas.drawPath(maskPath, _scratchPaint);
      firstMask = false;
    }
    canvas.restore();
  }

  bool _paintNodeWithGlslTint(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
  ) {
    final CompositionData comp = animation.data.compositions[compIdx];
    final NodeData node = comp.nodes[nodeIdx];
    final int? tintFxId = _findNodeEffect(node, EffectKind.tint);
    if (tintFxId == null) return false;

    final _GlslRasterTarget target = _GlslRasterTarget.fromBounds(
      ui.Rect.fromLTWH(0, 0, comp.width, comp.height),
      _canvasCtmScale(canvas),
    );
    ui.Image? srcImg;
    try {
      srcImg = _rasterizeToOffscreenImage(target, (ui.Canvas srcCanvas) {
        _paintNodeUncached(
          srcCanvas,
          compIdx,
          nodeIdx,
          pass.copyWith(
            ignorePostEffects: true,
            ignoreBlendMode: true,
            inheritedOpacity: 1.0,
            inheritedBlendMode: CodecBlendMode.srcOver,
            clearMaskBlurSigma: true,
          ),
        );
      });
      final EffectData fx = animation.data.effects[tintFxId];
      final Float32List p = evaluator.effectStates[tintFxId].params;
      final double amount = p.isNotEmpty ? p[0].clamp(0.0, 1.0) : 1.0;
      final int blk = fx.intParams != null && fx.intParams!.isNotEmpty
          ? fx.intParams![0]
          : 0xFF000000;
      final int wht = fx.intParams != null && fx.intParams!.length > 1
          ? fx.intParams![1]
          : 0xFFFFFFFF;
      final ui.Image capturedSrc = srcImg;
      final CodecBlendMode effectiveBlend =
          node.blendMode != CodecBlendMode.srcOver
              ? node.blendMode
              : pass.inheritedBlendMode;
      return _tryCompositeGlslShader(
        canvas,
        target,
        _ShapeDrawStyle(
          opacityScale: pass.inheritedOpacity,
          blendModeOverride: effectiveBlend,
        ),
        () => animation.tintEffectProgram!.fragmentShader()
          // ignore: deprecated_member_use
          ..setFloat(0, target.imgW.toDouble())
          // ignore: deprecated_member_use
          ..setFloat(1, target.imgH.toDouble())
          // ignore: deprecated_member_use
          ..setFloat(2, ((blk >>> 16) & 0xFF) / 255.0)
          // ignore: deprecated_member_use
          ..setFloat(3, ((blk >>> 8) & 0xFF) / 255.0)
          // ignore: deprecated_member_use
          ..setFloat(4, (blk & 0xFF) / 255.0)
          // ignore: deprecated_member_use
          ..setFloat(5, ((blk >>> 24) & 0xFF) / 255.0)
          // ignore: deprecated_member_use
          ..setFloat(6, ((wht >>> 16) & 0xFF) / 255.0)
          // ignore: deprecated_member_use
          ..setFloat(7, ((wht >>> 8) & 0xFF) / 255.0)
          // ignore: deprecated_member_use
          ..setFloat(8, (wht & 0xFF) / 255.0)
          // ignore: deprecated_member_use
          ..setFloat(9, ((wht >>> 24) & 0xFF) / 255.0)
          // ignore: deprecated_member_use
          ..setFloat(10, amount)
          ..setImageSampler(0, capturedSrc),
      );
    } catch (_) {
      // Fall back gracefully to ColorFilter.matrix if toImageSync is unavailable.
      return false;
    } finally {
      srcImg?.dispose();
    }
  }

  bool _tryPaintLumaMatteGlsl(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
  ) {
    final CompositionData comp = animation.data.compositions[compIdx];
    final NodeData node = comp.nodes[nodeIdx];
    final bool isInverted = node.matteMode == MatteMode.lumaInverted;
    final _GlslRasterTarget target = _GlslRasterTarget.fromBounds(
      ui.Rect.fromLTWH(0, 0, comp.width, comp.height),
      _canvasCtmScale(canvas),
    );
    ui.Image? srcImg;
    ui.Image? matteImg;
    try {
      srcImg = _rasterizeToOffscreenImage(target, (ui.Canvas srcCanvas) {
        _paintNodeUncached(
          srcCanvas,
          compIdx,
          nodeIdx,
          pass.copyWith(
            ignoreMatte: true,
            ignoreBlendMode: true,
            inheritedOpacity: 1.0,
            inheritedBlendMode: CodecBlendMode.srcOver,
            clearMaskBlurSigma: true,
          ),
        );
      });
      matteImg = _rasterizeToOffscreenImage(target, (ui.Canvas matteCanvas) {
        _paintNode(
          matteCanvas,
          compIdx,
          node.matteSourceNodeIndex,
          _NodePaintPass(
            frame: pass.frame,
            effectiveOutPoint: pass.effectiveOutPoint,
            drawingAsMatte: true,
          ),
        );
      });
      final ui.Image capturedSrc = srcImg;
      final ui.Image capturedMatte = matteImg;
      return _tryCompositeGlslShader(
        canvas,
        target,
        _ShapeDrawStyle(blendModeOverride: node.blendMode),
        () => animation.luminanceMatteProgram!.fragmentShader()
          // ignore: deprecated_member_use
          ..setFloat(0, target.imgW.toDouble())
          // ignore: deprecated_member_use
          ..setFloat(1, target.imgH.toDouble())
          // ignore: deprecated_member_use
          ..setFloat(2, isInverted ? 1.0 : 0.0)
          ..setImageSampler(0, capturedSrc)
          ..setImageSampler(1, capturedMatte),
      );
    } catch (_) {
      return false;
    } finally {
      srcImg?.dispose();
      matteImg?.dispose();
    }
  }

  void _paintNodeWithMatte(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
  ) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    final bool isLuma = node.matteMode == MatteMode.luma ||
        node.matteMode == MatteMode.lumaInverted;
    final bool isInverted = node.matteMode == MatteMode.alphaInverted ||
        node.matteMode == MatteMode.lumaInverted;

    // GPU GLSL shader path (`shaders/luminance_matte.frag`) for exact BT.709
    // alpha-modulated luminance mattes when the FragmentProgram is loaded.
    if (isLuma &&
        animation.luminanceMatteProgram != null &&
        _tryPaintLumaMatteGlsl(canvas, compIdx, nodeIdx, pass)) {
      return;
    }

    // Fast path: non-inverted opaque solid-vector alpha matte -> canvas.clipPath!
    // Eliminates BOTH offscreen saveLayer passes (2 -> 0) with exact coverage
    // for Rive ClippingShapes and solid Lottie alpha mattes.
    if (node.matteMode == MatteMode.alpha) {
      final (bool ok, ui.Path? clipPath) = _tryExtractOpaqueVectorMattePath(
        compIdx,
        node.matteSourceNodeIndex,
        pass,
        _kIdentityAffine,
      );
      if (ok) {
        if (clipPath == null) return;
        canvas.save();
        canvas.clipPath(clipPath);
        _paintNodeUncached(
          canvas,
          compIdx,
          nodeIdx,
          pass.copyWith(
            ignoreMatte: true,
            inheritedOpacity: 1.0,
            inheritedBlendMode: CodecBlendMode.srcOver,
            clearMaskBlurSigma: true,
          ),
        );
        canvas.restore();
        return;
      }
    }

    _paintMatteFallbackLayers(
      canvas,
      compIdx,
      nodeIdx,
      pass,
      isLuma: isLuma,
      isInverted: isInverted,
    );
  }

  void _paintMatteFallbackLayers(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass, {
    required bool isLuma,
    required bool isInverted,
  }) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    // Compute a tight parent-space bounding rect when available so Impeller
    // allocates a minimal offscreen render target instead of full-viewport!
    final ui.Rect? contentBounds =
        _estimateNodeParentSpaceBounds(compIdx, nodeIdx, pass);
    ui.Rect? matteLayerBounds = contentBounds;
    if (!isInverted && contentBounds != null) {
      final ui.Rect? srcMatteBounds = _estimateNodeParentSpaceBounds(
        compIdx,
        node.matteSourceNodeIndex,
        pass,
      );
      if (srcMatteBounds != null) {
        final ui.Rect inter = contentBounds.intersect(srcMatteBounds);
        if (inter.isEmpty) return;
        matteLayerBounds = inter;
      }
    }
    // Hoist `node.blendMode` onto the outer matte composite layer so modes like
    // `multiply` blend against the real backdrop after masking rather than
    // against a transparent offscreen buffer.
    final ui.Paint outerPaint = node.blendMode == CodecBlendMode.srcOver
        ? _plainLayerPaint
        : (ui.Paint()..blendMode = _toUiBlendMode(node.blendMode));
    canvas.saveLayer(matteLayerBounds, outerPaint);
    _paintNodeUncached(
      canvas,
      compIdx,
      nodeIdx,
      pass.copyWith(
        ignoreMatte: true,
        ignoreBlendMode: true,
        inheritedOpacity: 1.0,
        inheritedBlendMode: CodecBlendMode.srcOver,
        clearMaskBlurSigma: true,
      ),
    );

    _matteLayerPaint
      ..blendMode = isInverted ? ui.BlendMode.dstOut : ui.BlendMode.dstIn
      ..colorFilter = isLuma ? _kLumaMatteColorFilter : null;
    canvas.saveLayer(matteLayerBounds, _matteLayerPaint);
    _paintNode(
      canvas,
      compIdx,
      node.matteSourceNodeIndex,
      _NodePaintPass(
        frame: pass.frame,
        effectiveOutPoint: pass.effectiveOutPoint,
        drawingAsMatte: true,
      ),
    );
    canvas.restore();
    canvas.restore();
  }

  ({bool valid, int? trimFxId, int? roundFxId}) _extractMatteShapeModifiers(
    NodeData node,
  ) {
    int? trimFxId;
    int? roundFxId;
    for (final int fxId in node.effectIds) {
      if (fxId >= animation.data.effects.length) continue;
      final EffectKind k = animation.data.effects[fxId].kind;
      if (k == EffectKind.trimPath) {
        trimFxId = fxId;
      } else if (k == EffectKind.roundCorners) {
        roundFxId = fxId;
      } else {
        return (valid: false, trimFxId: null, roundFxId: null);
      }
    }
    return (valid: true, trimFxId: trimFxId, roundFxId: roundFxId);
  }

  (bool, ui.Path?) _extractOpaqueShapeMattePath(
    int compIdx,
    int nodeIdx,
    _ShapePathModifiers mods,
    _Affine2D mat,
  ) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    final List<int> kids = animation.childrenByComp[compIdx][nodeIdx];
    if (kids.isNotEmpty || node.geometryIds.isEmpty || node.paintIds.isEmpty) {
      return (false, null);
    }
    bool hasOpaqueFill = false;
    for (final int pid in node.paintIds) {
      if (pid >= animation.data.paints.length) return (false, null);
      final PaintData pd = animation.data.paints[pid];
      final EvaluatedPaintState ps = evaluator.paintStates[pid];
      if (pd.style != CodecPaintStyle.fill ||
          pd.blendMode != CodecBlendMode.srcOver ||
          pd.shaderId != kNoResourceId) {
        return (false, null);
      }
      final int alpha = (ps.color >>> 24) & 0xFF;
      if (alpha == 255 && ps.opacity >= 0.9999) {
        hasOpaqueFill = true;
      } else if (ps.opacity > 1e-4 && alpha > 0) {
        return (false, null);
      }
    }
    if (!hasOpaqueFill) return (true, null);

    ui.Path path = _buildNodeCombinedShapePath(compIdx, nodeIdx, node, mods);
    if (mat != _kIdentityAffine) {
      path = path.transform(_affineToMat4(mat));
    }
    return (true, path);
  }

  (bool, ui.Path?) _extractOpaqueGroupMattePath(
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
    _Affine2D mat,
  ) {
    final List<NestedPrecompRuntime>? listItems =
        evaluator.artboardListItemsFor(compIdx, nodeIdx);
    if (listItems != null && listItems.isNotEmpty) return (false, null);
    final List<int> kids = animation.childrenByComp[compIdx][nodeIdx];
    ui.Path? combined;
    for (int i = 0; i < kids.length; i++) {
      final (bool ok, ui.Path? childPath) =
          _tryExtractOpaqueVectorMattePath(compIdx, kids[i], pass, mat);
      if (!ok) return (false, null);
      if (childPath != null) {
        combined = combined == null
            ? childPath
            : ui.Path.combine(ui.PathOperation.union, combined, childPath);
      }
    }
    return (true, combined);
  }

  /// Extracts a single clip [ui.Path] in parent coordinates when [nodeIdx] is
  /// an opaque, unblurred solid-vector matte source.
  ///
  /// Returns `(true, path)` when safe to clip directly, `(true, null)` when
  /// the matte is completely invisible at `pass.frame`, or `(false, null)` to
  /// fall back to the offscreen `saveLayer` path.
  (bool, ui.Path?) _tryExtractOpaqueVectorMattePath(
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
    _Affine2D parentMat,
  ) {
    final CompositionData comp = animation.data.compositions[compIdx];
    if (nodeIdx < 0 || nodeIdx >= comp.nodes.length) return (false, null);
    final NodeData node = comp.nodes[nodeIdx];
    if (!_isNodeFrameActive(node, pass.frame, pass.effectiveOutPoint)) {
      return (true, null);
    }
    final EvaluatedNodeState st = evaluator.nodeStatesByComp[compIdx][nodeIdx];
    if (!st.visible || st.opacity <= 1e-4 || _isNodeHiddenByName(node)) {
      return (true, null);
    }
    if (st.opacity < 0.9999 ||
        node.masks.isNotEmpty ||
        node.matteMode != MatteMode.none ||
        node.blendMode != CodecBlendMode.srcOver) {
      return (false, null);
    }
    final (:bool valid, :int? trimFxId, :int? roundFxId) =
        _extractMatteShapeModifiers(node);
    if (!valid) return (false, null);

    final _Affine2D mat = _mulAffine(parentMat, _nodeLocalAffine(node, st));
    if (node.kind == NodeKind.shape) {
      final double roundRadius = roundFxId != null &&
              evaluator.effectStates[roundFxId].params.isNotEmpty
          ? evaluator.effectStates[roundFxId].params[0]
          : 0.0;
      return _extractOpaqueShapeMattePath(
        compIdx,
        nodeIdx,
        _ShapePathModifiers(roundRadius: roundRadius, trimFxId: trimFxId),
        mat,
      );
    }
    if (node.kind == NodeKind.group) {
      return _extractOpaqueGroupMattePath(compIdx, nodeIdx, pass, mat);
    }
    return (false, null);
  }

  double? _computeBlurInflationPad(
    NodeData node, {
    required bool includeBlurInflation,
  }) {
    double blurPad = 0.0;
    for (final int fxId in node.effectIds) {
      if (fxId >= animation.data.effects.length) continue;
      final EffectKind k = animation.data.effects[fxId].kind;
      if (k == EffectKind.repeater) return null;
      if (includeBlurInflation && k == EffectKind.gaussianBlur) {
        final Float32List p = evaluator.effectStates[fxId].params;
        if (p.isNotEmpty) {
          final double sx = p[0].abs();
          final double sy = p.length > 1 ? p[1].abs() : sx;
          blurPad = math.max(blurPad, math.max(sx, sy) * 3.5 + 2.0);
        }
      }
    }
    return blurPad;
  }

  double _computeShapeStrokePad(NodeData node) {
    double strokePad = 0.0;
    for (final int pid in node.paintIds) {
      if (pid >= animation.data.paints.length) continue;
      final PaintData pd = animation.data.paints[pid];
      if (pd.style == CodecPaintStyle.stroke) {
        final double sw = evaluator.paintStates[pid].strokeWidth;
        final double miterScale = pd.strokeJoin == CodecStrokeJoin.miter
            ? math.max(1.0, pd.miterLimit * 0.5)
            : 0.75;
        strokePad = math.max(strokePad, sw * miterScale + 2.0);
      }
    }
    return strokePad;
  }

  ui.Rect? _computeGeometryBoundsWithStroke(int gid, double strokePad) {
    final ui.Rect gb = _resolveGeometryPath(gid).getBounds();
    if (!gb.isFinite) return null;
    if (strokePad <= 0.0) return gb.isEmpty ? null : gb;
    // Horizontal/vertical stroked lines and round-cap dots have zero
    // width or height (`gb.isEmpty == true`) before stroke inflation!
    final bool hasGeometry = gid >= 0 &&
        gid < animation.data.geometries.length &&
        (animation.data.geometries[gid].kind != GeometryKind.staticPath ||
            (animation.data.geometries[gid].verbs?.isNotEmpty ?? false));
    return (!gb.isEmpty || hasGeometry) ? gb.inflate(strokePad) : null;
  }

  ui.Rect? _estimateShapeLocalBounds(
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
  ) {
    final CompositionData comp = animation.data.compositions[compIdx];
    final NodeData node = comp.nodes[nodeIdx];
    ui.Rect? bounds;
    if (_liveInnerFeatherEffectId(node) != null &&
        node.matteSourceNodeIndex >= 0 &&
        node.matteSourceNodeIndex < comp.nodes.length) {
      final ui.Rect? mb = _estimateNodeParentSpaceBounds(
        compIdx,
        node.matteSourceNodeIndex,
        pass,
      );
      if (mb != null && !mb.isEmpty) bounds = mb;
    }
    final double strokePad = _computeShapeStrokePad(node);
    for (final int gid in node.geometryIds) {
      final ui.Rect? next = _computeGeometryBoundsWithStroke(gid, strokePad);
      if (next != null && !next.isEmpty) {
        bounds = bounds == null ? next : bounds.expandToInclude(next);
      }
    }
    return bounds;
  }

  ui.Rect? _estimateImageLocalBounds(NodeData node) {
    if (node.geometryIds.isNotEmpty) return null;
    final ui.Image? decoded = node.imageId != kNoResourceId &&
            node.imageId < animation.decodedImages.length
        ? animation.decodedImages[node.imageId]
        : null;
    final double w = node.imageWidth > 0
        ? node.imageWidth
        : (decoded?.width.toDouble() ?? 0.0);
    final double h = node.imageHeight > 0
        ? node.imageHeight
        : (decoded?.height.toDouble() ?? 0.0);
    if (w <= 0 || h <= 0) return null;
    return ui.Rect.fromLTWH(0, 0, w, h);
  }

  (bool, ui.Rect?) _estimateChildrenLocalBounds(
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
    ui.Rect? initialBounds,
  ) {
    final CompositionData comp = animation.data.compositions[compIdx];
    final List<int> kids = animation.childrenByComp[compIdx][nodeIdx];
    ui.Rect? bounds = initialBounds;
    for (int i = 0; i < kids.length; i++) {
      final int kid = kids[i];
      final NodeData kn = comp.nodes[kid];
      if (kn.isMatteSource ||
          !_isNodeFrameActive(kn, pass.frame, pass.effectiveOutPoint)) {
        continue;
      }
      final ui.Rect? cb = _estimateNodeParentSpaceBounds(compIdx, kid, pass);
      if (cb == null) return (false, null);
      if (!cb.isEmpty) {
        bounds = bounds == null ? cb : bounds.expandToInclude(cb);
      }
    }
    return (true, bounds);
  }

  ({bool known, ui.Rect? bounds}) _estimateNodeOwnBounds(
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
  ) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    switch (node.kind) {
      case NodeKind.shape:
        return (
          known: true,
          bounds: _estimateShapeLocalBounds(compIdx, nodeIdx, pass),
        );
      case NodeKind.image:
        final ui.Rect? imgBounds = _estimateImageLocalBounds(node);
        return (known: imgBounds != null, bounds: imgBounds);
      case NodeKind.group:
        final List<NestedPrecompRuntime>? listItems =
            evaluator.artboardListItemsFor(compIdx, nodeIdx);
        return (known: listItems == null || listItems.isEmpty, bounds: null);
      case NodeKind.solo:
        final int? activeChild = _activeSoloChild(compIdx, nodeIdx);
        if (activeChild == null) return (known: true, bounds: null);
        final ui.Rect? cb =
            _estimateNodeParentSpaceBounds(compIdx, activeChild, pass);
        return (known: cb != null, bounds: cb);
      case NodeKind.nullNode:
      case NodeKind.bone:
        return (known: true, bounds: null);
      case NodeKind.text:
      case NodeKind.precomp:
        return (known: false, bounds: null);
    }
  }

  /// Estimates a conservative local-space bounding rect for [nodeIdx] so
  /// unavoidable `Canvas.saveLayer` calls allocate minimal offscreen textures.
  /// Returns `null` if bounds cannot be conservatively determined.
  ui.Rect? _estimateNodeLocalBounds(
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass, {
    bool includeBlurInflation = true,
  }) {
    final CompositionData comp = animation.data.compositions[compIdx];
    if (nodeIdx < 0 || nodeIdx >= comp.nodes.length) return null;
    final NodeData node = comp.nodes[nodeIdx];
    final EvaluatedNodeState st = evaluator.nodeStatesByComp[compIdx][nodeIdx];
    if (!st.visible || st.opacity <= 1e-4) return ui.Rect.zero;

    final double? blurPad = _computeBlurInflationPad(
      node,
      includeBlurInflation: includeBlurInflation,
    );
    if (blurPad == null) return null;

    final (:bool known, :ui.Rect? bounds) =
        _estimateNodeOwnBounds(compIdx, nodeIdx, pass);
    if (!known) return null;

    ui.Rect? totalBounds = bounds;
    if (node.kind != NodeKind.solo) {
      final (bool ok, ui.Rect? expanded) =
          _estimateChildrenLocalBounds(compIdx, nodeIdx, pass, totalBounds);
      if (!ok) return null;
      totalBounds = expanded;
    }
    if (totalBounds == null || totalBounds.isEmpty) return ui.Rect.zero;
    return totalBounds.inflate(blurPad + 2.0);
  }

  (double, double) _computeDropShadowPad(NodeData node) {
    double padX = 0.0;
    double padY = 0.0;
    for (final int fxId in node.effectIds) {
      if (fxId >= animation.data.effects.length ||
          animation.data.effects[fxId].kind != EffectKind.dropShadow) {
        continue;
      }
      final Float32List p = evaluator.effectStates[fxId].params;
      final double dx = p.isNotEmpty ? p[0].abs() : 2.0;
      final double dy = p.length > 1 ? p[1].abs() : 2.0;
      final double s = p.length > 2 ? p[2].abs() : 2.0;
      padX = math.max(padX, dx + s * 3.5 + 2.0);
      padY = math.max(padY, dy + s * 3.5 + 2.0);
    }
    return (padX, padY);
  }

  ui.Rect? _estimateNodeParentSpaceBounds(
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
  ) {
    final ui.Rect? local = _estimateNodeLocalBounds(compIdx, nodeIdx, pass);
    if (local == null) return null;
    if (local.isEmpty) return ui.Rect.zero;
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    final EvaluatedNodeState st = evaluator.nodeStatesByComp[compIdx][nodeIdx];
    final ui.Rect parentRect =
        _transformRect(local, _nodeLocalAffine(node, st));
    // Drop shadow offset & blur are applied in parent space (before local transform).
    final (double shadowPadX, double shadowPadY) = _computeDropShadowPad(node);
    if (shadowPadX <= 0.0 && shadowPadY <= 0.0) return parentRect;
    return ui.Rect.fromLTRB(
      parentRect.left - shadowPadX,
      parentRect.top - shadowPadY,
      parentRect.right + shadowPadX,
      parentRect.bottom + shadowPadY,
    );
  }

  ui.Path? _resolveLiveInnerFeatherPath(
    int compIdx,
    NodeData node,
    _NodePaintPass pass,
  ) {
    final CompositionData comp = animation.data.compositions[compIdx];
    if (node.matteSourceNodeIndex >= 0 &&
        node.matteSourceNodeIndex < comp.nodes.length) {
      final (bool ok, ui.Path? extracted) = _tryExtractOpaqueVectorMattePath(
        compIdx,
        node.matteSourceNodeIndex,
        pass,
        _kIdentityAffine,
      );
      return ok ? extracted : null;
    }
    if (node.geometryIds.isEmpty) return null;
    if (node.geometryIds.length == 1) {
      return _resolveGeometryPath(node.geometryIds.first);
    }
    ui.Path? combined;
    for (final int gid in node.geometryIds) {
      final ui.Path sub = _resolveGeometryPath(gid);
      combined = combined == null
          ? sub
          : ui.Path.combine(ui.PathOperation.union, combined, sub);
    }
    return combined;
  }

  void _paintLiveInnerFeatherNode(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    _NodePaintPass pass,
  ) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    final int? liveInnerFxId = _liveInnerFeatherEffectId(node);
    if (liveInnerFxId == null) return;

    final EvaluatedNodeState st = evaluator.nodeStatesByComp[compIdx][nodeIdx];
    final double combinedOpacity =
        (st.opacity * pass.inheritedOpacity).clamp(0.0, 1.0);
    if (combinedOpacity <= 1e-4 || node.paintIds.isEmpty) return;

    final ui.Path? liveShapePath =
        _resolveLiveInnerFeatherPath(compIdx, node, pass);
    if (liveShapePath == null) return;
    final ui.Rect sb = liveShapePath.getBounds();
    if (sb.isEmpty || !sb.isFinite) return;

    final Float32List p = evaluator.effectStates[liveInnerFxId].params;
    final double sigma = p.isNotEmpty ? p[0] : 0.0;
    final double offX = p.length >= 4 ? p[2] : 0.0;
    final double offY = p.length >= 4 ? p[3] : 0.0;
    final double pad =
        math.max(sigma * 3.5, 4.0) + math.max(offX.abs(), offY.abs()) + 4.0;
    final ui.Path compPath = ui.Path()
      ..fillType = ui.PathFillType.evenOdd
      ..addRect(sb.inflate(pad))
      ..addPath(liveShapePath, ui.Offset(offX, offY));

    final CodecBlendMode effectiveBlendMode =
        _resolveEffectiveBlendMode(node, pass);

    canvas.save();
    if (!_isIdentityNodeTransform(node, st)) {
      _applyNodeTransform(canvas, node, st);
    }
    canvas.clipPath(liveShapePath);
    if (effectiveBlendMode != CodecBlendMode.srcOver && sigma > 0.05) {
      // Impeller silently drops small/medium Bezier `drawPath` calls that
      // combine an advanced `BlendMode` with `MaskFilter.blur`; isolate the
      // blend onto a tight shape-bounded `saveLayer` and draw the blurred
      // complement with `srcOver` inside it.
      _configureLayerPaint(combinedOpacity, effectiveBlendMode);
      canvas.saveLayer(sb.inflate(2.0), _layerPaint);
      _drawPathWithPaints(
        canvas,
        compPath,
        node.paintIds,
        _ShapeDrawStyle(maskBlurSigma: sigma),
      );
      canvas.restore();
    } else {
      _drawPathWithPaints(
        canvas,
        compPath,
        node.paintIds,
        _ShapeDrawStyle(
          opacityScale: combinedOpacity,
          blendModeOverride: effectiveBlendMode,
          maskBlurSigma: sigma > 0.05 ? sigma : null,
        ),
      );
    }
    canvas.restore();
  }

  ui.Path _resolveStaticCombinedPath(int key, NodeData node) {
    if (node.geometryIds.length == 1) {
      return _resolveGeometryPath(node.geometryIds.first);
    }
    return _combinedStaticNodePaths.putIfAbsent(key, () {
      final ui.Path combined = ui.Path();
      for (final int gid in node.geometryIds) {
        combined.addPath(_resolveGeometryPath(gid), ui.Offset.zero);
      }
      return combined;
    });
  }

  ui.Image? _rasterizeBlurredShapeImage(
    ui.Path path,
    PaintData pd,
    double sigma,
    _BlurredRasterBox box,
  ) {
    final int baseAlpha = (pd.color >>> 24) & 0xFF;
    final int alpha = (baseAlpha * pd.opacity).round().clamp(0, 255);
    final int argb = (alpha << 24) | (pd.color & 0x00FFFFFF);
    final ui.Shader? resolvedShader = (pd.shaderId != kNoResourceId &&
            pd.shaderId < animation.staticShaders.length)
        ? animation.staticShaders[pd.shaderId]
        : null;
    try {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      final ui.Canvas off = ui.Canvas(
        rec,
        ui.Rect.fromLTWH(0, 0, box.imgW.toDouble(), box.imgH.toDouble()),
      )
        ..scale(box.rasterScale, box.rasterScale)
        ..translate(-box.padded.left, -box.padded.top);
      final ui.Paint layerPaint = ui.Paint()
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: ui.TileMode.decal,
        );
      off.saveLayer(box.dstRect, layerPaint);
      final ui.Paint fillPaint = ui.Paint()
        ..isAntiAlias = true
        ..style = ui.PaintingStyle.fill
        ..color = ui.Color(argb)
        ..shader = resolvedShader;
      off.drawPath(path, fillPaint);
      off.restore();
      final ui.Picture pic = rec.endRecording();
      try {
        return pic.toImageSync(box.imgW, box.imgH);
      } finally {
        pic.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  void _paintCachedBlurredShape(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    double opacityScale,
  ) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    final int key = (compIdx << 20) | nodeIdx;
    final PaintData pd = animation.data.paints[node.paintIds.first];
    final double desiredScale =
        _canvasCtmScale(canvas).ceilToDouble().clamp(1.0, 4.0);
    ({ui.Image image, ui.Rect dstRect, double rasterScale})? entry =
        animation.cachedBlurredShapes[key];

    if (entry == null || entry.rasterScale < desiredScale - 1e-3) {
      final ui.Path path = _resolveStaticCombinedPath(key, node);
      final ui.Rect bounds = path.getBounds();
      final double sigma =
          animation.data.effects[node.effectIds.first].params[0];
      final ui.Rect padded = bounds.inflate((sigma * 3.0).ceilToDouble());
      final double maxDim = math.max(padded.width, padded.height);
      if (bounds.isEmpty || !padded.isFinite || maxDim <= 0.0) return;

      final double rasterScale =
          math.min(desiredScale, 1024.0 / maxDim).clamp(0.1, 4.0);
      if (entry == null || rasterScale > entry.rasterScale + 1e-3) {
        final int imgW = (padded.width * rasterScale).ceil().clamp(1, 1024);
        final int imgH = (padded.height * rasterScale).ceil().clamp(1, 1024);
        final ui.Rect dstRect = ui.Rect.fromLTWH(
          padded.left,
          padded.top,
          imgW / rasterScale,
          imgH / rasterScale,
        );
        final ui.Image? img = _rasterizeBlurredShapeImage(
          path,
          pd,
          sigma,
          _BlurredRasterBox(
            padded: padded,
            dstRect: dstRect,
            rasterScale: rasterScale,
            imgW: imgW,
            imgH: imgH,
          ),
        );
        if (img == null) {
          // Graceful fallback to direct mask-filter blur when toImageSync fails.
          _paintShapeNode(
            canvas,
            compIdx,
            nodeIdx,
            _ShapeDrawStyle(opacityScale: opacityScale, maskBlurSigma: sigma),
          );
          return;
        }
        if (entry != null) {
          _prevFrameImages.add(entry.image);
        }
        entry = (image: img, dstRect: dstRect, rasterScale: rasterScale);
        animation.cachedBlurredShapes[key] = entry;
      }
    }

    if ((opacityScale * 255.0).round() <= 0) return;
    _configureScratchImagePaint(
      _ShapeDrawStyle(
          opacityScale: opacityScale, blendModeOverride: pd.blendMode),
    );
    canvas.drawImageRect(
      entry.image,
      ui.Rect.fromLTWH(
        0,
        0,
        entry.image.width.toDouble(),
        entry.image.height.toDouble(),
      ),
      entry.dstRect,
      _scratchPaint,
    );
  }

  ({bool hasBlur, int colorFxCount}) _inspectNodeFilterEffects(
    NodeData node, {
    required bool excludeLiveInnerFeather,
  }) {
    bool hasBlur = false;
    int colorFxCount = 0;
    for (final int fxId in node.effectIds) {
      if (fxId >= animation.data.effects.length) continue;
      final EffectData fx = animation.data.effects[fxId];
      if (fx.kind == EffectKind.gaussianBlur &&
          (!excludeLiveInnerFeather || !_isLiveInnerFeatherEffect(fx))) {
        hasBlur = true;
      }
      if (_isColorFilterEffectKind(fx.kind)) {
        colorFxCount++;
      }
    }
    return (hasBlur: hasBlur, colorFxCount: colorFxCount);
  }

  ui.ImageFilter? _buildSingleEffectImageFilter(
    EffectData fx,
    EvaluatedEffectState fxState, {
    required bool foldColorIntoImageFilter,
  }) {
    if (_isLiveInnerFeatherEffect(fx)) return null;
    final Float32List p = fxState.params;
    if (fx.kind == EffectKind.gaussianBlur &&
        p.length >= 2 &&
        (p[0] > 0.05 || p[1] > 0.05)) {
      return ui.ImageFilter.blur(
        sigmaX: p[0],
        sigmaY: p[1],
        tileMode: ui.TileMode.decal,
      );
    }
    if (!foldColorIntoImageFilter) return null;
    return _buildSingleColorFilter(
      fx,
      p,
      colorOverride: fxState.colorOverride,
      skipTint: animation.tintEffectProgram != null,
    );
  }

  ui.ImageFilter? _buildNodeImageFilter(NodeData node) {
    final (:bool hasBlur, :int colorFxCount) =
        _inspectNodeFilterEffects(node, excludeLiveInnerFeather: true);
    // When multiple filter primitives (e.g., blur + colorMatrix or chained
    // color filters from SVG `<filter>` DAGs) are present, compose them in
    // document order using `ui.ImageFilter.compose`.
    final bool foldColorIntoImageFilter = hasBlur || colorFxCount > 1;
    ui.ImageFilter? composed;
    for (final int fxId in node.effectIds) {
      if (fxId >= animation.data.effects.length) continue;
      final ui.ImageFilter? next = _buildSingleEffectImageFilter(
        animation.data.effects[fxId],
        evaluator.effectStates[fxId],
        foldColorIntoImageFilter: foldColorIntoImageFilter,
      );
      if (next != null) {
        composed = composed == null
            ? next
            : ui.ImageFilter.compose(outer: next, inner: composed);
      }
    }
    return composed;
  }

  ui.ColorFilter? _buildNodeColorFilter(
    NodeData node, {
    bool skipTint = false,
  }) {
    // If multi-effect composition folded color filters into `_buildNodeImageFilter`,
    // avoid double-applying them here.
    final (:bool hasBlur, :int colorFxCount) =
        _inspectNodeFilterEffects(node, excludeLiveInnerFeather: false);
    if (hasBlur || colorFxCount > 1) return null;

    for (final int fxId in node.effectIds) {
      if (fxId >= animation.data.effects.length) continue;
      final EffectData fx = animation.data.effects[fxId];
      final EvaluatedEffectState fxState = evaluator.effectStates[fxId];
      final ui.ColorFilter? cf = _buildSingleColorFilter(
        fx,
        fxState.params,
        colorOverride: fxState.colorOverride,
        skipTint: skipTint,
      );
      if (cf != null) return cf;
    }
    return null;
  }
}

final class _BlurredRasterBox {
  const _BlurredRasterBox({
    required this.padded,
    required this.dstRect,
    required this.rasterScale,
    required this.imgW,
    required this.imgH,
  });

  final ui.Rect padded;
  final ui.Rect dstRect;
  final double rasterScale;
  final int imgW;
  final int imgH;
}
