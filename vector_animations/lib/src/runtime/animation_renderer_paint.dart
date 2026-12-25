// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'animation_renderer.dart';

final class _ShapeDrawStyle {
  const _ShapeDrawStyle({
    this.opacityScale = 1.0,
    this.blendModeOverride = CodecBlendMode.srcOver,
    this.maskBlurSigma,
    this.colorOverride,
  });

  static const _ShapeDrawStyle kDefault = _ShapeDrawStyle();

  final double opacityScale;
  final CodecBlendMode blendModeOverride;
  final double? maskBlurSigma;
  final ui.Color? colorOverride;

  _ShapeDrawStyle withOpacityScale(double opacity) => _ShapeDrawStyle(
        opacityScale: opacity,
        blendModeOverride: blendModeOverride,
        maskBlurSigma: maskBlurSigma,
        colorOverride: colorOverride,
      );
}

const _ShapePathModifiers _kNoShapeModifiers = _ShapePathModifiers();

ui.BlendMode _toUiBlendMode(CodecBlendMode m) => switch (m) {
      CodecBlendMode.srcOver => ui.BlendMode.srcOver,
      CodecBlendMode.multiply => ui.BlendMode.multiply,
      CodecBlendMode.screen => ui.BlendMode.screen,
      CodecBlendMode.overlay => ui.BlendMode.overlay,
      CodecBlendMode.darken => ui.BlendMode.darken,
      CodecBlendMode.lighten => ui.BlendMode.lighten,
      CodecBlendMode.colorDodge => ui.BlendMode.colorDodge,
      CodecBlendMode.colorBurn => ui.BlendMode.colorBurn,
      CodecBlendMode.hardLight => ui.BlendMode.hardLight,
      CodecBlendMode.softLight => ui.BlendMode.softLight,
      CodecBlendMode.difference => ui.BlendMode.difference,
      CodecBlendMode.exclusion => ui.BlendMode.exclusion,
      CodecBlendMode.hue => ui.BlendMode.hue,
      CodecBlendMode.saturation => ui.BlendMode.saturation,
      CodecBlendMode.color => ui.BlendMode.color,
      CodecBlendMode.luminosity => ui.BlendMode.luminosity,
      CodecBlendMode.plus => ui.BlendMode.plus,
      CodecBlendMode.dstIn => ui.BlendMode.dstIn,
      CodecBlendMode.dstOut => ui.BlendMode.dstOut,
      CodecBlendMode.srcIn => ui.BlendMode.srcIn,
      CodecBlendMode.srcATop => ui.BlendMode.srcATop,
      CodecBlendMode.clear => ui.BlendMode.clear,
    };

void _applyStrokeGeometry(ui.Paint paint, PaintData pd, double strokeWidth) {
  paint
    ..strokeWidth = strokeWidth
    ..strokeCap = switch (pd.strokeCap) {
      CodecStrokeCap.butt => ui.StrokeCap.butt,
      CodecStrokeCap.round => ui.StrokeCap.round,
      CodecStrokeCap.square => ui.StrokeCap.square,
    }
    ..strokeJoin = switch (pd.strokeJoin) {
      CodecStrokeJoin.miter => ui.StrokeJoin.miter,
      CodecStrokeJoin.round => ui.StrokeJoin.round,
      CodecStrokeJoin.bevel => ui.StrokeJoin.bevel,
    }
    ..strokeMiterLimit = pd.miterLimit;
}

ShaderData _buildDynamicShaderData(ShaderData base, EvaluatedShaderState ss) {
  final bool pointsChanged = (ss.startX - base.startX).abs() > 1e-6 ||
      (ss.startY - base.startY).abs() > 1e-6 ||
      (ss.endX - base.endX).abs() > 1e-6 ||
      (ss.endY - base.endY).abs() > 1e-6;
  final double radius =
      (base.kind == ShaderKind.radialGradient && pointsChanged)
          ? math.sqrt(
              (ss.endX - ss.startX) * (ss.endX - ss.startX) +
                  (ss.endY - ss.startY) * (ss.endY - ss.startY),
            )
          : base.radius;
  return ShaderData(
    kind: base.kind,
    tileMode: base.tileMode,
    startX: ss.startX,
    startY: ss.startY,
    endX: ss.endX,
    endY: ss.endY,
    radius: radius,
    focalX: base.focalX,
    focalY: base.focalY,
    focalRadius: base.focalRadius,
    colors: ss.colors ?? base.colors,
    stops: ss.stops ?? base.stops,
    transform: base.transform,
  );
}

void _applyRepeaterCopyTransform(ui.Canvas canvas, Float32List rp, double k) {
  final double ax = rp[2], ay = rp[3];
  final double px = rp[4], py = rp[5];
  final double sx = rp[6], sy = rp[7];
  final double rot = rp[8];
  if (px != 0.0 || py != 0.0) canvas.translate(px * k, py * k);
  if (ax != 0.0 || ay != 0.0) canvas.translate(ax, ay);
  if (rot != 0.0) canvas.rotate(rot * k);
  if (sx != 1.0 || sy != 1.0) {
    canvas.scale(math.pow(sx, k).toDouble(), math.pow(sy, k).toDouble());
  }
  if (ax != 0.0 || ay != 0.0) canvas.translate(-ax, -ay);
}

extension _AnimationRendererPaint on AnimationRenderer {
  bool _isSolidFillSubtree(int compIdx, int nodeIdx) {
    final NodeData n = animation.data.compositions[compIdx].nodes[nodeIdx];
    final List<int> kids = animation.childrenByComp[compIdx][nodeIdx];
    if (n.kind == NodeKind.shape) {
      return kids.isEmpty &&
          n.paintIds.length == 1 &&
          n.paintIds.first < animation.data.paints.length &&
          animation.data.paints[n.paintIds.first].style == CodecPaintStyle.fill;
    }
    if (n.kind != NodeKind.group || kids.isEmpty) return false;
    for (final int k in kids) {
      final NodeData kn = animation.data.compositions[compIdx].nodes[k];
      if (kn.blendMode != CodecBlendMode.srcOver ||
          kn.masks.isNotEmpty ||
          kn.matteMode != MatteMode.none ||
          _findNodeEffect(kn, EffectKind.gaussianBlur) != null) {
        return false;
      }
      if (!_isSolidFillSubtree(compIdx, k)) return false;
    }
    return true;
  }

  int _resolvePaintArgb(int paintId, int fallback) {
    if (paintId == kNoResourceId || paintId >= evaluator.paintStates.length) {
      return fallback;
    }
    final EvaluatedPaintState ps = evaluator.paintStates[paintId];
    final ui.Color? colorOverride = _activeTextColorOverride;
    final int baseColor = colorOverride != null &&
            _validShaderIdForPaint(paintId) == kNoResourceId
        ? colorOverride.toARGB32()
        : ps.color;
    final int a =
        (((baseColor >>> 24) & 0xFF) * ps.opacity).round().clamp(0, 255);
    return (a << 24) | (baseColor & 0x00FFFFFF);
  }

  int _validShaderIdForPaint(int paintId) {
    if (paintId == kNoResourceId || paintId >= animation.data.paints.length) {
      return kNoResourceId;
    }
    final int shaderId = animation.data.paints[paintId].shaderId;
    if (shaderId == kNoResourceId ||
        shaderId >= animation.staticShaders.length) {
      return kNoResourceId;
    }
    return shaderId;
  }

  ui.Shader? _shaderForId(int shaderId) {
    final EvaluatedShaderState ss = evaluator.shaderStates[shaderId];
    if (!ss.dirty) {
      return animation.staticShaders[shaderId];
    }
    final ui.Shader? dyn = buildShaderFromData(
      _buildDynamicShaderData(animation.data.shaders[shaderId], ss),
      data: animation.data,
      customShaderResolver: animation.customShaderResolver,
    );
    if (dyn != null) {
      _currFrameShaders.add(dyn);
    }
    return dyn;
  }

  ui.Shader? _resolvePaintShaderOnly(int paintId) {
    final int shaderId = _validShaderIdForPaint(paintId);
    if (shaderId == kNoResourceId) return null;
    return _shaderForId(shaderId);
  }

  (ui.Shader? shader, int shaderId, bool isDynamic) _resolvePaintShader(
    int paintId,
  ) {
    final int shaderId = _validShaderIdForPaint(paintId);
    if (shaderId == kNoResourceId) {
      return (null, kNoResourceId, false);
    }
    return (
      _shaderForId(shaderId),
      shaderId,
      evaluator.shaderStates[shaderId].dirty,
    );
  }

  _ShapePathModifiers _extractShapeModifiers(NodeData node) {
    if (node.effectIds.isEmpty) return _kNoShapeModifiers;
    int? trimFxId;
    int? roundFxId;
    List<int>? repeaterFxIds;
    for (final int fxId in node.effectIds) {
      if (fxId >= animation.data.effects.length) continue;
      switch (animation.data.effects[fxId].kind) {
        case EffectKind.trimPath:
          trimFxId = fxId;
        case EffectKind.roundCorners:
          roundFxId = fxId;
        case EffectKind.repeater:
          (repeaterFxIds ??= <int>[]).add(fxId);
        default:
          break;
      }
    }
    if (trimFxId == null && roundFxId == null && repeaterFxIds == null) {
      return _kNoShapeModifiers;
    }
    final double roundRadius =
        roundFxId != null && evaluator.effectStates[roundFxId].params.isNotEmpty
            ? evaluator.effectStates[roundFxId].params[0]
            : 0.0;
    return _ShapePathModifiers(
      roundRadius: roundRadius,
      trimFxId: trimFxId,
      repeaterFxIds: repeaterFxIds,
    );
  }

  void _paintRepeatedPath(
    ui.Canvas canvas,
    ui.Path drawPath,
    _RepeaterContext ctx,
    int depth,
  ) {
    if (depth < 0) {
      _drawPathWithPaints(
        canvas,
        drawPath,
        ctx.paintIds,
        ctx.style,
        staticDashCacheKey: ctx.staticDashCacheKey,
        qRound: ctx.qRound,
      );
      return;
    }
    final Float32List rp = evaluator.effectStates[ctx.repeaters[depth]].params;
    if (rp.length < 11) {
      _paintRepeatedPath(canvas, drawPath, ctx, depth - 1);
      return;
    }
    final int copies = rp[0].round().clamp(0, 128);
    final double off = rp[1];
    final double startOp = rp[9], endOp = rp[10];
    for (int i = 0; i < copies; i++) {
      final double op = startOp + (endOp - startOp) * (i / copies);
      canvas.save();
      _applyRepeaterCopyTransform(canvas, rp, i + off);
      _paintRepeatedPath(
        canvas,
        drawPath,
        ctx.withOpacityScale(op * ctx.style.opacityScale),
        depth - 1,
      );
      canvas.restore();
    }
  }

  void _paintShapeNode(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    _ShapeDrawStyle style,
  ) {
    final NodeData node = animation.data.compositions[compIdx].nodes[nodeIdx];
    if (node.geometryIds.isEmpty || node.paintIds.isEmpty) return;

    final _ShapePathModifiers mods = _extractShapeModifiers(node);
    final ui.Path drawPath =
        _buildNodeCombinedShapePath(compIdx, nodeIdx, node, mods);
    final int? staticDashKey = mods.trimFxId == null &&
            _areAllStaticGeometries(
              node.geometryIds,
              checkCoordOverrides: true,
            )
        ? ((compIdx << 20) | nodeIdx)
        : null;
    final int qRound = (mods.roundRadius * 100.0).round();

    // Apply one or more stacked Repeater modifiers with proper anchor pivot
    // `(t -> a -> rot -> scale -> -a)`. Outer repeaters wrap inner repeaters
    // (matching After Effects / Lottie shape stack order).
    final List<int>? repeaters = mods.repeaterFxIds;
    if (repeaters != null && repeaters.isNotEmpty) {
      _paintRepeatedPath(
        canvas,
        drawPath,
        _RepeaterContext(
          repeaters: repeaters,
          paintIds: node.paintIds,
          style: style,
          staticDashCacheKey: staticDashKey,
          qRound: qRound,
        ),
        repeaters.length - 1,
      );
      return;
    }

    _drawPathWithPaints(
      canvas,
      drawPath,
      node.paintIds,
      style,
      staticDashCacheKey: staticDashKey,
      qRound: qRound,
    );
  }

  void _drawStyledPath(
    ui.Canvas canvas,
    ui.Path targetPath,
    CodecBlendMode effectivePaintBlend,
    double? maskBlurSigma,
  ) {
    if (maskBlurSigma == null ||
        effectivePaintBlend == CodecBlendMode.srcOver) {
      canvas.drawPath(targetPath, _scratchPaint);
      return;
    }
    final ui.Rect pb = targetPath.getBounds();
    final ui.Rect? layerRect =
        pb.isFinite ? pb.inflate(maskBlurSigma * 3.5 + 2.0) : null;
    _configureLayerPaint(1.0, effectivePaintBlend);
    canvas.saveLayer(layerRect, _layerPaint);
    canvas.drawPath(targetPath, _scratchPaint);
    canvas.restore();
  }

  ui.Path _resolveDashedPath(
    ui.Path path,
    Float32List dashArr,
    double dashOffset,
    int pid,
    int? staticDashCacheKey,
    int qRound,
  ) {
    if (staticDashCacheKey == null || !dashOffset.isFinite) {
      return _applyDashPath(path, dashArr, dashOffset);
    }
    double totalPattern = 0.0;
    int dashHash = dashArr.length;
    for (int i = 0; i < dashArr.length; i++) {
      final double seg = math.max(0.5, dashArr[i]);
      totalPattern += seg;
      dashHash = Object.hash(dashHash, (seg * 100.0).round());
    }
    if (dashArr.length.isOdd) totalPattern *= 2.0;
    if (totalPattern <= 1e-3) return path;
    final int qOffset = ((dashOffset % totalPattern) * 100.0).round();
    final (int, int, int, int, int) key = (
      staticDashCacheKey,
      pid,
      dashHash,
      qOffset,
      qRound,
    );
    final ui.Path? cached = _dashedPathCache[key];
    if (cached != null) return cached;
    final ui.Path dashed = _applyDashPath(path, dashArr, dashOffset);
    if (_dashedPathCache.length >=
        AnimationRenderer._kMaxDashedPathCacheEntries) {
      _dashedPathCache.remove(_dashedPathCache.keys.first);
    }
    _dashedPathCache[key] = dashed;
    return dashed;
  }

  void _drawSinglePaintOnPath(
    ui.Canvas canvas,
    ui.Path path,
    int pid,
    _ShapeDrawStyle style, {
    int? staticDashCacheKey,
    int qRound = 0,
  }) {
    if (pid >= animation.data.paints.length) return;
    final PaintData pd = animation.data.paints[pid];
    final EvaluatedPaintState ps = evaluator.paintStates[pid];
    final double effOpacity = (ps.opacity * style.opacityScale).clamp(0.0, 1.0);
    if (effOpacity <= 1e-4) return;
    if (pd.style == CodecPaintStyle.stroke && ps.strokeWidth <= 1e-4) return;

    final ui.Shader? resolvedShader = _resolvePaintShaderOnly(pid);
    final int baseColor = resolvedShader == null && style.colorOverride != null
        ? style.colorOverride!.toARGB32()
        : ps.color;
    final int baseAlpha = (baseColor >>> 24) & 0xFF;
    final int finalAlpha = (baseAlpha * effOpacity).round().clamp(0, 255);
    final int argb = (finalAlpha << 24) | (baseColor & 0x00FFFFFF);

    final CodecBlendMode effectivePaintBlend =
        style.blendModeOverride != CodecBlendMode.srcOver
            ? style.blendModeOverride
            : pd.blendMode;
    final double? maskBlurSigma = style.maskBlurSigma;
    final bool isolateBlurBlend =
        maskBlurSigma != null && effectivePaintBlend != CodecBlendMode.srcOver;

    _scratchPaint
      ..style = pd.style == CodecPaintStyle.stroke
          ? ui.PaintingStyle.stroke
          : ui.PaintingStyle.fill
      ..color = ui.Color(argb)
      ..blendMode = isolateBlurBlend
          ? ui.BlendMode.srcOver
          : _toUiBlendMode(effectivePaintBlend)
      ..shader = resolvedShader
      ..colorFilter = null
      ..imageFilter = null
      ..maskFilter = maskBlurSigma != null
          ? ui.MaskFilter.blur(ui.BlurStyle.normal, maskBlurSigma)
          : null;

    ui.Path targetPath = path;
    if (pd.style == CodecPaintStyle.stroke) {
      _applyStrokeGeometry(_scratchPaint, pd, ps.strokeWidth);
      final Float32List? dashArr = ps.dashArray ?? pd.dashArray;
      if (dashArr != null && dashArr.isNotEmpty) {
        targetPath = _resolveDashedPath(
          path,
          dashArr,
          ps.dashOffset,
          pid,
          staticDashCacheKey,
          qRound,
        );
      }
    }
    _drawStyledPath(canvas, targetPath, effectivePaintBlend, maskBlurSigma);
  }

  void _drawPathWithPaints(
    ui.Canvas canvas,
    ui.Path path,
    List<int> paintIds,
    _ShapeDrawStyle style, {
    int? staticDashCacheKey,
    int qRound = 0,
  }) {
    for (int i = 0; i < paintIds.length; i++) {
      _drawSinglePaintOnPath(
        canvas,
        path,
        paintIds[i],
        style,
        staticDashCacheKey: staticDashCacheKey,
        qRound: qRound,
      );
    }
  }

  void _configureScratchImagePaint(_ShapeDrawStyle style) {
    final int alpha = (style.opacityScale * 255.0).round().clamp(0, 255);
    _scratchPaint
      ..color = ui.Color.fromARGB(alpha, 255, 255, 255)
      ..blendMode = _toUiBlendMode(style.blendModeOverride)
      ..filterQuality = ui.FilterQuality.high
      ..shader = null
      ..colorFilter = null
      ..imageFilter = null
      ..maskFilter = null;
  }

  ui.Image? _resolveNodeImage(NodeData node) {
    final Map<String, ui.Image>? overrides = _activeImageOverrides;
    if (overrides != null) {
      final String? nName = animation.data.stringAt(node.nameId);
      if (nName != null && overrides.containsKey(nName)) {
        return overrides[nName];
      }
      if (node.imageId != kNoResourceId &&
          node.imageId < animation.data.images.length) {
        final String? assetName =
            animation.data.stringAt(animation.data.images[node.imageId].nameId);
        if (assetName != null && overrides.containsKey(assetName)) {
          return overrides[assetName];
        }
      }
    }
    if (node.imageId == kNoResourceId ||
        node.imageId >= animation.decodedImages.length) {
      return null;
    }
    return animation.decodedImages[node.imageId];
  }

  ui.ImageShader _resolveUvMeshImageShader(int cacheKey, ui.Image img) {
    final ({ui.Image image, ui.ImageShader shader})? cached =
        _uvMeshImageShaders[cacheKey];
    if (cached != null) {
      if (identical(cached.image, img)) {
        return cached.shader;
      }
      _currFrameShaders.add(cached.shader);
    }
    final double invW = img.width > 0 ? 1.0 / img.width : 1.0;
    final double invH = img.height > 0 ? 1.0 / img.height : 1.0;
    _uvMeshMat4[0] = invW;
    _uvMeshMat4[5] = invH;
    final ui.ImageShader shader = ui.ImageShader(
      img,
      ui.TileMode.clamp,
      ui.TileMode.clamp,
      _uvMeshMat4,
    );
    _uvMeshImageShaders[cacheKey] = (image: img, shader: shader);
    return shader;
  }

  bool _tryPaintUvMeshImage(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    NodeData node,
    ui.Image img,
    _ShapeDrawStyle style,
  ) {
    if (node.geometryIds.isEmpty) return false;
    final int gid = node.geometryIds.first;
    if (gid >= animation.data.geometries.length) return false;
    final GeometryData geom = animation.data.geometries[gid];
    if (geom.kind != GeometryKind.uvMesh) return false;
    final Float32List? coords =
        evaluator.geometryCoordOverrides[gid] ?? geom.coordinates;
    final Float32List? uvs = geom.params;
    final Uint16List? indices = geom.indices;
    if (coords == null ||
        uvs == null ||
        indices == null ||
        coords.length < 6 ||
        coords.length != uvs.length ||
        indices.length < 3) {
      return false;
    }
    final ui.Vertices verts = ui.Vertices.raw(
      ui.VertexMode.triangles,
      coords,
      textureCoordinates: uvs,
      indices: indices,
    );
    final ui.ImageShader imgShader =
        _resolveUvMeshImageShader((compIdx << 20) | nodeIdx, img);
    _currFrameVertices.add(verts);
    final int meshAlpha = (style.opacityScale * 255.0).round().clamp(0, 255);
    _scratchPaint
      ..color = ui.Color.fromARGB(meshAlpha, 255, 255, 255)
      ..blendMode = _toUiBlendMode(style.blendModeOverride)
      ..maskFilter = null
      ..filterQuality = ui.FilterQuality.high
      ..shader = imgShader;
    canvas.drawVertices(verts, ui.BlendMode.srcOver, _scratchPaint);
    return true;
  }

  void _paintImageNode(
    ui.Canvas canvas,
    int compIdx,
    int nodeIdx,
    NodeData node,
    _ShapeDrawStyle style,
  ) {
    final ui.Image? img = _resolveNodeImage(node);
    if (img == null) return;
    // Deformable UV triangle mesh (`GeometryKind.uvMesh`, e.g. Rive `Mesh`)
    if (_tryPaintUvMeshImage(canvas, compIdx, nodeIdx, node, img, style)) {
      return;
    }

    final ui.Rect src =
        ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
    final ui.Rect dst = ui.Rect.fromLTWH(
      0,
      0,
      node.imageWidth > 0 ? node.imageWidth : img.width.toDouble(),
      node.imageHeight > 0 ? node.imageHeight : img.height.toDouble(),
    );
    _configureScratchImagePaint(style);
    canvas.drawImageRect(img, src, dst, _scratchPaint);
  }
}

final class _RepeaterContext {
  const _RepeaterContext({
    required this.repeaters,
    required this.paintIds,
    required this.style,
    this.staticDashCacheKey,
    this.qRound = 0,
  });

  final List<int> repeaters;
  final List<int> paintIds;
  final _ShapeDrawStyle style;
  final int? staticDashCacheKey;
  final int qRound;

  _RepeaterContext withOpacityScale(double opacity) => _RepeaterContext(
        repeaters: repeaters,
        paintIds: paintIds,
        style: style.withOpacityScale(opacity),
        staticDashCacheKey: staticDashCacheKey,
        qRound: qRound,
      );
}
