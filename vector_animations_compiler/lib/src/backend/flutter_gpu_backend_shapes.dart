// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'flutter_gpu_backend.dart';

// -----------------------------------------------------------------------------
// SHAPE NODE LOWERING (FILLS, STROKES, TRIM, DASHES, REPEATERS, MORPHS)
// -----------------------------------------------------------------------------

enum _ShapeGeomMode {
  staticContours,
  singleMorph,
  multiMorph,
  animatedParametric,
  skinned,
}

typedef _ShapeModifiers = ({
  int? trimFxId,
  int? roundFxId,
  double roundRadius,
  int gpuRepIdx,
  int maxCopies,
  bool hasTrim,
  double baseTrimStart,
  double baseTrimEnd,
  double baseTrimOffset,
  bool trimSequential,
  int trTrimStart,
  int trTrimEnd,
  int trTrimOffset,
});

typedef _ShapeGeomInfo = ({
  _ShapeGeomMode mode,
  List<_Contour> combinedContours,
  PathFillRule fillRule,
});

typedef _ResolvedPaintPass = ({
  int paintId,
  IrPaint paint,
  IrShader? gradShader,
  int gradLutRow,
  int trColor,
  int trPaintOp,
  int trStrokeW,
  int trDashOff,
  int trDashArray,
  int trGradStart,
  int trGradEnd,
  int trGradRowV,
  bool paintIsStatic,
  CodecBlendMode effBlend,
  CodecBlendMode drawBlend,
  bool isProgBlend,
  bool useProgBlendOffscreen,
});

extension _GpuEmitterShapes on _GpuEmitter {
  void _emitShapeNode(_NodeEmitCtx ctx, {bool ignoreNodeBlendMode = false}) {
    final IrNode node = ctx.node;
    if (node.geometryIds.isEmpty || node.paintIds.isEmpty) return;
    final _ShapeModifiers mods = _setupShapeModifiers(ctx.compIdx, node);
    final _ShapeGeomInfo geom = _classifyAndFlattenShapeGeom(
      ctx.compIdx,
      node,
      mods.roundFxId,
      mods.roundRadius,
    );

    for (final int pid in node.paintIds) {
      if (pid < 0 || pid >= doc.paints.length) continue;
      final _ResolvedPaintPass pass = _resolveShapePaintPass(
        compIdx: ctx.compIdx,
        node: node,
        paintId: pid,
        ignoreNodeBlendMode: ignoreNodeBlendMode,
      );
      if (pass.paint.style == CodecPaintStyle.fill) {
        _emitShapeFillPass(ctx, mods, geom, pass);
      } else if (pass.paint.style == CodecPaintStyle.stroke) {
        _emitShapeStrokePass(ctx, mods, geom, pass);
      }
    }
  }

  _ShapeModifiers _setupShapeModifiers(int compIdx, IrNode node) {
    int? trimFxId;
    int? roundFxId;
    int? repeaterFxId;
    for (final int fxId in node.effectIds) {
      if (fxId < 0 || fxId >= doc.effects.length) continue;
      switch (doc.effects[fxId].kind) {
        case EffectKind.trimPath:
          trimFxId = fxId;
        case EffectKind.roundCorners:
          roundFxId = fxId;
        case EffectKind.repeater:
          repeaterFxId = fxId;
        default:
          break;
      }
    }

    final double roundRadius =
        (roundFxId != null && doc.effects[roundFxId].params.isNotEmpty)
            ? doc.effects[roundFxId].params[0]
            : 0.0;
    final (int gpuRepIdx, int maxCopies) =
        _setupShapeRepeater(compIdx, repeaterFxId);
    final ({
      double baseStart,
      double baseEnd,
      double baseOffset,
      bool sequential,
      int trStart,
      int trEnd,
      int trOffset,
    }) trim = _setupShapeTrim(compIdx, trimFxId);

    return (
      trimFxId: trimFxId,
      roundFxId: roundFxId,
      roundRadius: roundRadius,
      gpuRepIdx: gpuRepIdx,
      maxCopies: maxCopies,
      hasTrim: trimFxId != null,
      baseTrimStart: trim.baseStart,
      baseTrimEnd: trim.baseEnd,
      baseTrimOffset: trim.baseOffset,
      trimSequential: trim.sequential,
      trTrimStart: trim.trStart,
      trTrimEnd: trim.trEnd,
      trTrimOffset: trim.trOffset,
    );
  }

  (int gpuRepIdx, int maxCopies) _setupShapeRepeater(
    int compIdx,
    int? repeaterFxId,
  ) {
    if (repeaterFxId == null) return (-1, 1);
    final IrEffect repFx = doc.effects[repeaterFxId];
    if (repFx.params.length < 11) return (-1, 1);

    final int trCopies = _findGpuTrack(
      TrackTargetKind.effect,
      compIdx,
      repeaterFxId,
      AnimatedProperty.repeaterCopies,
    );
    final int trOffset = _findGpuTrack(
      TrackTargetKind.effect,
      compIdx,
      repeaterFxId,
      AnimatedProperty.repeaterOffset,
    );
    int maxCopies = repFx.params[0].round().clamp(1, 128);
    if (trCopies >= 0) {
      final int? irIdx = _lookupIrTrack(
        TrackTargetKind.effect,
        compIdx,
        repeaterFxId,
        AnimatedProperty.repeaterCopies,
      );
      if (irIdx != null) {
        for (final IrKeyframe kf in _irTracks[irIdx].keyframes) {
          maxCopies = math.max(maxCopies, kf.scalarValue.round().clamp(1, 128));
        }
      }
    }
    final List<double> p = repFx.params;
    final int gpuRepIdx = repeaterCount++;
    repeaterDefs.addAll(<double>[
      p[0],
      p[1],
      p[9],
      p[10],
      p[2],
      p[3],
      p[4],
      p[5],
      p[6],
      p[7],
      p[8],
      _i2f(trCopies),
      _i2f(trOffset),
      maxCopies.toDouble(),
      0.0,
      0.0,
    ]);
    return (gpuRepIdx, maxCopies);
  }

  ({
    double baseStart,
    double baseEnd,
    double baseOffset,
    bool sequential,
    int trStart,
    int trEnd,
    int trOffset,
  }) _setupShapeTrim(int compIdx, int? trimFxId) {
    if (trimFxId == null) {
      return (
        baseStart: 0.0,
        baseEnd: 1.0,
        baseOffset: 0.0,
        sequential: false,
        trStart: -1,
        trEnd: -1,
        trOffset: -1,
      );
    }
    final IrEffect tfx = doc.effects[trimFxId];
    final bool hasParams = tfx.params.length >= 3;
    return (
      baseStart: hasParams ? tfx.params[0] : 0.0,
      baseEnd: hasParams ? tfx.params[1] : 1.0,
      baseOffset: hasParams ? tfx.params[2] : 0.0,
      sequential: hasParams &&
          (tfx.intParams.isNotEmpty ? tfx.intParams.first : 0) ==
              TrimPathMode.individually.index,
      trStart: _findGpuTrack(
        TrackTargetKind.effect,
        compIdx,
        trimFxId,
        AnimatedProperty.trimStart,
      ),
      trEnd: _findGpuTrack(
        TrackTargetKind.effect,
        compIdx,
        trimFxId,
        AnimatedProperty.trimEnd,
      ),
      trOffset: _findGpuTrack(
        TrackTargetKind.effect,
        compIdx,
        trimFxId,
        AnimatedProperty.trimOffset,
      ),
    );
  }

  _ShapeGeomInfo _classifyAndFlattenShapeGeom(
    int compIdx,
    IrNode node,
    int? roundFxId,
    double roundRadius,
  ) {
    final _ShapeGeomMode mode =
        _classifyShapeGeomMode(compIdx, node, roundFxId);
    if (mode == _ShapeGeomMode.singleMorph ||
        mode == _ShapeGeomMode.animatedParametric) {
      return (
        mode: mode,
        combinedContours: const <_Contour>[],
        fillRule: doc.geometries[node.geometryIds.first].fillRule,
      );
    }

    final List<_Contour> combinedContours = <_Contour>[];
    PathFillRule fillRule = PathFillRule.nonZero;
    final bool flatten = mode == _ShapeGeomMode.staticContours;
    for (final int gid in node.geometryIds) {
      if (gid < 0 || gid >= doc.geometries.length) continue;
      final IrGeometry g = doc.geometries[gid];
      if (g.fillRule == PathFillRule.evenOdd) fillRule = PathFillRule.evenOdd;
      if (flatten) {
        combinedContours.addAll(_flattenGeometry(g, roundRadius: roundRadius));
      }
    }
    return (
      mode: mode,
      combinedContours: combinedContours,
      fillRule: fillRule,
    );
  }

  _ShapeGeomMode _classifyShapeGeomMode(
    int compIdx,
    IrNode node,
    int? roundFxId,
  ) {
    final int? singleGeomId =
        node.geometryIds.length == 1 ? node.geometryIds.first : null;
    if (singleGeomId != null &&
        _hasAnyClipTrack(
          TrackTargetKind.geometry,
          compIdx,
          singleGeomId,
          AnimatedProperty.pathVertices,
        )) {
      return _ShapeGeomMode.singleMorph;
    }
    if (node.geometryIds.length > 1 &&
        node.geometryIds.any(
          (int gid) => _hasAnyClipTrack(
            TrackTargetKind.geometry,
            compIdx,
            gid,
            AnimatedProperty.pathVertices,
          ),
        )) {
      return _ShapeGeomMode.multiMorph;
    }
    if (singleGeomId != null &&
        _hasAnimatedParametricTracks(compIdx, singleGeomId, roundFxId)) {
      return _ShapeGeomMode.animatedParametric;
    }
    if (node.geometryIds.any(_skinByGeomId.containsKey)) {
      return _ShapeGeomMode.skinned;
    }
    return _ShapeGeomMode.staticContours;
  }

  _ResolvedPaintPass _resolveShapePaintPass({
    required int compIdx,
    required IrNode node,
    required int paintId,
    required bool ignoreNodeBlendMode,
  }) {
    final IrPaint paint = doc.paints[paintId];
    final int trColor = _findGpuTrack(
        TrackTargetKind.paint, compIdx, paintId, AnimatedProperty.color);
    final int trPaintOp = _findGpuTrack(
        TrackTargetKind.paint, compIdx, paintId, AnimatedProperty.opacity);
    final int trStrokeW = _findGpuTrack(
        TrackTargetKind.paint, compIdx, paintId, AnimatedProperty.strokeWidth);
    final int trDashOff = _findGpuTrack(
        TrackTargetKind.paint, compIdx, paintId, AnimatedProperty.dashOffset);
    final int trDashArray = _findGpuTrack(
        TrackTargetKind.paint, compIdx, paintId, AnimatedProperty.dashArray);

    final ({
      IrShader? shader,
      int lutRow,
      int trStart,
      int trEnd,
      int trRowV,
    }) grad = _resolvePaintShader(compIdx, paint);

    final bool paintIsStatic = trColor < 0 &&
        trPaintOp < 0 &&
        trStrokeW < 0 &&
        trDashOff < 0 &&
        trDashArray < 0 &&
        grad.trStart < 0 &&
        grad.trEnd < 0 &&
        grad.trRowV < 0 &&
        grad.shader == null &&
        paint.blendMode == CodecBlendMode.srcOver;

    final CodecBlendMode effBlend =
        (!ignoreNodeBlendMode && node.blendMode != CodecBlendMode.srcOver)
            ? node.blendMode
            : paint.blendMode;
    final bool isProgBlend = _isProgrammableBlend(effBlend);
    final bool useProgBlendOffscreen =
        isProgBlend && _offscreenDepth == 0 && _clipDepth == 0;
    if (isProgBlend && (_offscreenDepth > 0 || _clipDepth > 0)) {
      warnings.add(
        'Programmable blend mode "${effBlend.name}" on node '
        '"${node.name ?? node.id}" is nested/clipped '
        '(offscreenDepth=$_offscreenDepth, clipDepth=$_clipDepth) and will '
        'fall back to srcOver in VGPU.',
      );
    }

    return (
      paintId: paintId,
      paint: paint,
      gradShader: grad.shader,
      gradLutRow: grad.lutRow,
      trColor: trColor,
      trPaintOp: trPaintOp,
      trStrokeW: trStrokeW,
      trDashOff: trDashOff,
      trDashArray: trDashArray,
      trGradStart: grad.trStart,
      trGradEnd: grad.trEnd,
      trGradRowV: grad.trRowV,
      paintIsStatic: paintIsStatic,
      effBlend: effBlend,
      drawBlend: useProgBlendOffscreen ? CodecBlendMode.srcOver : effBlend,
      isProgBlend: isProgBlend,
      useProgBlendOffscreen: useProgBlendOffscreen,
    );
  }

  ({
    IrShader? shader,
    int lutRow,
    int trStart,
    int trEnd,
    int trRowV,
  }) _resolvePaintShader(int compIdx, IrPaint paint) {
    final int? sid = paint.shaderId;
    if (sid == null ||
        sid < 0 ||
        sid >= doc.shaders.length ||
        !_shaderIdToLutRow.containsKey(sid)) {
      return (shader: null, lutRow: -1, trStart: -1, trEnd: -1, trRowV: -1);
    }
    return (
      shader: doc.shaders[sid],
      lutRow: _shaderIdToLutRow[sid]!,
      trStart: _findGpuTrack(
          TrackTargetKind.shader, compIdx, sid, AnimatedProperty.gradientStart),
      trEnd: _findGpuTrack(
          TrackTargetKind.shader, compIdx, sid, AnimatedProperty.gradientEnd),
      trRowV: _shaderIdToGradRowVTrack[sid] ?? -1,
    );
  }

  int _allocFillPaintInstances(
    int gpuNodeIdx,
    _ShapeModifiers mods,
    _ResolvedPaintPass pass,
  ) =>
      _allocPaintInstances(
        gpuNodeIdx: gpuNodeIdx,
        gpuRepIdx: mods.gpuRepIdx,
        maxCopies: mods.maxCopies,
        paint: pass.paint,
        gradShader: pass.gradShader,
        gradLutRow: pass.gradLutRow,
        baseStrokeWidth: 0.0,
        hasTrim: false,
        baseTrimStart: 0.0,
        baseTrimEnd: 1.0,
        baseTrimOffset: 0.0,
        trColor: pass.trColor,
        trPaintOp: pass.trPaintOp,
        trStrokeW: -1,
        trDashOff: -1,
        trGradStart: pass.trGradStart,
        trGradEnd: pass.trGradEnd,
        trGradRowV: pass.trGradRowV,
        trTrimStart: -1,
        trTrimEnd: -1,
        trTrimOffset: -1,
      );

  void _emitProgBlendCompositeIfNeeded(_ResolvedPaintPass pass) {
    if (!pass.useProgBlendOffscreen) return;
    _emitCmd(
      VgpuCmdOp.compositeOffscreen,
      0,
      -1,
      0,
      pass.effBlend.index,
      _activeClipMask,
      _f2i(1.0),
      0,
      0,
      0,
      0,
    );
  }

  void _emitShapeFillPass(
    _NodeEmitCtx ctx,
    _ShapeModifiers mods,
    _ShapeGeomInfo geom,
    _ResolvedPaintPass pass,
  ) {
    if (geom.mode != _ShapeGeomMode.staticContours) {
      _emitDynamicFillPass(ctx, mods, geom, pass);
      return;
    }
    if (geom.combinedContours.isEmpty) return;

    final ({
      bool isSimpleConvex,
      List<(double, double)>? earVerts,
      List<int>? earTris,
    }) tri = _classifyStaticFillTriangulation(
      geom.combinedContours,
      geom.fillRule,
    );
    final bool isDirectMesh = tri.isSimpleConvex || tri.earTris != null;
    final bool canMergeStatic = options.enableStaticBatching &&
        isDirectMesh &&
        ctx.subtreeIsStatic &&
        pass.paintIsStatic &&
        mods.gpuRepIdx < 0 &&
        !mods.hasTrim &&
        pass.effBlend == CodecBlendMode.srcOver;

    if (canMergeStatic) {
      final double effAlpha = (((pass.paint.color >>> 24) & 0xFF) / 255.0) *
          pass.paint.opacity *
          ctx.worldOpacity;
      if (effAlpha > 1e-4) {
        final double r = ((pass.paint.color >>> 16) & 0xFF) / 255.0;
        final double g = ((pass.paint.color >>> 8) & 0xFF) / 255.0;
        final double b = (pass.paint.color & 0xFF) / 255.0;
        final double clampedA = effAlpha.clamp(0.0, 1.0);
        if (tri.isSimpleConvex) {
          _appendConvexToStaticBatch(
            geom.combinedContours.first.points,
            ctx.worldAffine,
            r,
            g,
            b,
            clampedA,
            pass.effBlend.index,
          );
        } else {
          _appendTriangulatedToStaticBatch(
            tri.earVerts!,
            tri.earTris!,
            ctx.worldAffine,
            r,
            g,
            b,
            clampedA,
            pass.effBlend.index,
          );
        }
      }
      return;
    }

    final int firstInst = _allocFillPaintInstances(ctx.gpuNodeIdx, mods, pass);
    _closeStaticBatch();
    if (isDirectMesh) {
      _emitDirectFillDrawCmd(geom.combinedContours, tri, firstInst, mods, pass);
    } else {
      _emitStencilFillDrawCmd(geom, firstInst, mods, pass);
    }
  }

  void _emitDynamicFillPass(
    _NodeEmitCtx ctx,
    _ShapeModifiers mods,
    _ShapeGeomInfo geom,
    _ResolvedPaintPass pass,
  ) {
    final double timeSlot =
        ctx.timeRemapGpuTrack >= 0 ? ctx.timeRemapFps : ctx.timeOffset;
    final _MorphMeshInfo mi = switch (geom.mode) {
      _ShapeGeomMode.skinned => _internSkinnedFill(
          gpuNodeIdx: ctx.gpuNodeIdx,
          geomIds: ctx.node.geometryIds,
          compGpuNodes: ctx.compGpuNodes,
        ),
      _ShapeGeomMode.multiMorph => _internMultiMorphFill(
          compIdx: ctx.compIdx,
          geomIds: ctx.node.geometryIds,
          roundRadius: mods.roundRadius,
          timeRemapGpuTrack: ctx.timeRemapGpuTrack,
          timeSlot: timeSlot,
        ),
      _ShapeGeomMode.singleMorph => _internMorphFill(
          ctx.node.geometryIds.first,
          _findGpuTrack(
            TrackTargetKind.geometry,
            ctx.compIdx,
            ctx.node.geometryIds.first,
            AnimatedProperty.pathVertices,
          ),
          timeRemapGpuTrack: ctx.timeRemapGpuTrack,
          timeSlot: timeSlot,
        ),
      _ShapeGeomMode.animatedParametric => _internAnimatedParametricFill(
          compIdx: ctx.compIdx,
          geomId: ctx.node.geometryIds.first,
          roundFxId: mods.roundFxId,
          baseRoundRadius: mods.roundRadius,
          timeRemapGpuTrack: ctx.timeRemapGpuTrack,
          timeSlot: timeSlot,
        ),
      _ShapeGeomMode.staticContours => _emptyMorphMesh,
    };
    if (mi.fanIndexCnt == 0) return;

    final int firstInst = _allocFillPaintInstances(ctx.gpuNodeIdx, mods, pass);
    _closeStaticBatch();
    if (pass.useProgBlendOffscreen) _emitCmd(VgpuCmdOp.beginOffscreen, 0);
    if (mi.isConvexDirect) {
      _emitCmd(
        VgpuCmdOp.drawFillDirect,
        mi.fanIndexOff,
        mi.fanIndexCnt,
        firstInst,
        mods.maxCopies,
        pass.drawBlend.index,
        pass.useProgBlendOffscreen ? 0 : _activeClipMask,
        1, // isMorph
      );
    } else {
      _emitCmd(
        VgpuCmdOp.drawFillStencilCover,
        mi.fanIndexOff,
        mi.fanIndexCnt,
        mi.coverIndexOff,
        mi.coverIndexCnt,
        firstInst,
        mods.maxCopies,
        geom.fillRule.index,
        pass.drawBlend.index,
        pass.useProgBlendOffscreen ? 0 : _activeClipMask,
        1, // isMorph
      );
    }
    _emitProgBlendCompositeIfNeeded(pass);
  }

  void _emitDirectFillDrawCmd(
    List<_Contour> contours,
    ({
      bool isSimpleConvex,
      List<(double, double)>? earVerts,
      List<int>? earTris,
    }) tri,
    int firstInst,
    _ShapeModifiers mods,
    _ResolvedPaintPass pass,
  ) {
    final (int idxOff, int idxCnt) = tri.isSimpleConvex
        ? _emitDirectConvexFillMesh(contours.first.points)
        : _emitDirectTriangulatedFillMesh(tri.earVerts!, tri.earTris!);
    if (idxCnt <= 0) return;
    if (pass.useProgBlendOffscreen) _emitCmd(VgpuCmdOp.beginOffscreen, 0);
    _emitCmd(
      VgpuCmdOp.drawFillDirect,
      idxOff,
      idxCnt,
      firstInst,
      mods.maxCopies,
      pass.drawBlend.index,
      pass.useProgBlendOffscreen ? 0 : _activeClipMask,
      0,
    );
    _emitProgBlendCompositeIfNeeded(pass);
  }

  void _emitStencilFillDrawCmd(
    _ShapeGeomInfo geom,
    int firstInst,
    _ShapeModifiers mods,
    _ResolvedPaintPass pass,
  ) {
    final _StencilMeshInfo mesh = _emitStencilFillMesh(geom.combinedContours);
    if (mesh.fanIndexCnt <= 0) return;
    if (pass.useProgBlendOffscreen) _emitCmd(VgpuCmdOp.beginOffscreen, 0);
    _emitCmd(
      VgpuCmdOp.drawFillStencilCover,
      mesh.fanIndexOff,
      mesh.fanIndexCnt,
      mesh.coverIndexOff,
      mesh.coverIndexCnt,
      firstInst,
      mods.maxCopies,
      geom.fillRule.index,
      pass.drawBlend.index,
      pass.useProgBlendOffscreen ? 0 : _activeClipMask,
      0,
    );
    _emitProgBlendCompositeIfNeeded(pass);
  }

  ({
    bool isSimpleConvex,
    List<(double, double)>? earVerts,
    List<int>? earTris,
  }) _classifyStaticFillTriangulation(
    List<_Contour> combinedContours,
    PathFillRule fillRule,
  ) {
    final bool isSimpleConvex = combinedContours.length == 1 &&
        _isConvexPolygon(combinedContours.first.points);
    if (isSimpleConvex || !options.enableEarClipping) {
      return (isSimpleConvex: isSimpleConvex, earVerts: null, earTris: null);
    }
    if (combinedContours.length == 1) {
      final List<int>? tris =
          _earClipSimplePolygon(combinedContours.first.points);
      return tris != null
          ? (
              isSimpleConvex: false,
              earVerts: combinedContours.first.points,
              earTris: tris,
            )
          : (isSimpleConvex: false, earVerts: null, earTris: null);
    }
    if (combinedContours.length >= 2 && combinedContours.length <= 24) {
      final (List<(double, double)>, List<int>)? bridged =
          _earClipContoursWithHoles(combinedContours, fillRule);
      if (bridged != null) {
        return (
          isSimpleConvex: false,
          earVerts: bridged.$1,
          earTris: bridged.$2,
        );
      }
    }
    return (isSimpleConvex: false, earVerts: null, earTris: null);
  }

  void _emitShapeStrokePass(
    _NodeEmitCtx ctx,
    _ShapeModifiers mods,
    _ShapeGeomInfo geom,
    _ResolvedPaintPass pass,
  ) {
    if (geom.mode != _ShapeGeomMode.staticContours) {
      _emitDynamicStrokePass(ctx, mods, geom.mode, pass);
      return;
    }
    if (geom.combinedContours.isEmpty) return;

    final double baseWidth = pass.paint.strokeWidth > 1e-4
        ? pass.paint.strokeWidth
        : (pass.trStrokeW >= 0 ? 1.0 : 0.0);
    if (baseWidth <= 1e-4) return;

    final double effAlpha = (((pass.paint.color >>> 24) & 0xFF) / 255.0) *
        pass.paint.opacity *
        ctx.worldOpacity;
    final bool isOpaque =
        effAlpha >= 0.996 && pass.trColor < 0 && pass.trPaintOp < 0;
    if (_canMergeStaticStroke(ctx.subtreeIsStatic, isOpaque, mods, pass)) {
      _appendStrokeToStaticBatch(
        geom.combinedContours,
        baseWidth,
        pass.paint.strokeCap,
        pass.paint.strokeJoin,
        pass.paint.miterLimit,
        ctx.worldAffine,
        ((pass.paint.color >>> 16) & 0xFF) / 255.0,
        ((pass.paint.color >>> 8) & 0xFF) / 255.0,
        (pass.paint.color & 0xFF) / 255.0,
        1.0,
        pass.effBlend.index,
      );
      return;
    }

    final ({
      List<_Contour> contours,
      IrPaint effectivePaint,
      int multiDashArg
    }) strokePrep = _prepareStrokeDash(ctx, geom.combinedContours, mods, pass);
    final _StrokeMeshInfo sm = _emitStrokeMesh(
      strokePrep.contours,
      baseWidth: baseWidth,
      cap: pass.paint.strokeCap,
      join: pass.paint.strokeJoin,
      miterLimit: pass.paint.miterLimit,
      trimSequential: mods.trimSequential,
    );
    if (sm.indexCnt == 0) return;

    final int firstInst = _allocPaintInstances(
      gpuNodeIdx: ctx.gpuNodeIdx,
      gpuRepIdx: mods.gpuRepIdx,
      maxCopies: mods.maxCopies,
      paint: strokePrep.effectivePaint,
      gradShader: pass.gradShader,
      gradLutRow: pass.gradLutRow,
      baseStrokeWidth: baseWidth,
      hasTrim: mods.hasTrim,
      baseTrimStart: mods.baseTrimStart,
      baseTrimEnd: mods.baseTrimEnd,
      baseTrimOffset: mods.baseTrimOffset,
      trColor: pass.trColor,
      trPaintOp: pass.trPaintOp,
      trStrokeW: pass.trStrokeW,
      trDashOff: pass.trDashOff,
      trDashArray: strokePrep.multiDashArg != 0 ? -1 : pass.trDashArray,
      trGradStart: pass.trGradStart,
      trGradEnd: pass.trGradEnd,
      trGradRowV: pass.trGradRowV,
      trTrimStart: mods.trTrimStart,
      trTrimEnd: mods.trTrimEnd,
      trTrimOffset: mods.trTrimOffset,
    );

    final bool needsStencilGuard =
        !isOpaque || !ctx.subtreeIsStatic || pass.gradShader != null;
    _closeStaticBatch();
    if (pass.useProgBlendOffscreen) _emitCmd(VgpuCmdOp.beginOffscreen, 0);
    _emitCmd(
      VgpuCmdOp.drawStroke,
      sm.indexOff,
      sm.indexCnt,
      firstInst,
      mods.maxCopies,
      pass.drawBlend.index,
      pass.useProgBlendOffscreen ? 0 : _activeClipMask,
      needsStencilGuard ? 1 : 0,
      sm.coverIndexOff,
      sm.coverIndexCnt,
      strokePrep.multiDashArg,
    );
    _emitProgBlendCompositeIfNeeded(pass);
  }

  bool _canMergeStaticStroke(
    bool subtreeIsStatic,
    bool isOpaque,
    _ShapeModifiers mods,
    _ResolvedPaintPass pass,
  ) {
    final bool hasDash =
        (pass.paint.dashArray != null && pass.paint.dashArray!.isNotEmpty) ||
            pass.trDashArray >= 0;
    return options.enableStaticBatching &&
        subtreeIsStatic &&
        pass.paintIsStatic &&
        isOpaque &&
        mods.gpuRepIdx < 0 &&
        !mods.hasTrim &&
        !hasDash &&
        pass.effBlend == CodecBlendMode.srcOver;
  }

  void _emitDynamicStrokePass(
    _NodeEmitCtx ctx,
    _ShapeModifiers mods,
    _ShapeGeomMode mode,
    _ResolvedPaintPass pass,
  ) {
    final double sw = pass.paint.strokeWidth > 0 ? pass.paint.strokeWidth : 1.0;
    final double timeSlot =
        ctx.timeRemapGpuTrack >= 0 ? ctx.timeRemapFps : ctx.timeOffset;
    final _MorphMeshInfo mi = switch (mode) {
      _ShapeGeomMode.skinned => _internSkinnedStrokeAsFill(
          gpuNodeIdx: ctx.gpuNodeIdx,
          geomIds: ctx.node.geometryIds,
          compGpuNodes: ctx.compGpuNodes,
          strokeWidth: sw,
          cap: pass.paint.strokeCap,
          join: pass.paint.strokeJoin,
        ),
      _ShapeGeomMode.multiMorph => _internMultiMorphStrokeAsFill(
          compIdx: ctx.compIdx,
          geomIds: ctx.node.geometryIds,
          paintId: pass.paintId,
          roundRadius: mods.roundRadius,
          strokeWidth: sw,
          dashArray: pass.paint.dashArray,
          dashOffset: pass.paint.dashOffset,
          cap: pass.paint.strokeCap,
          hasTrim: mods.hasTrim,
          baseTrimStart: mods.baseTrimStart,
          baseTrimEnd: mods.baseTrimEnd,
          baseTrimOffset: mods.baseTrimOffset,
          timeRemapGpuTrack: ctx.timeRemapGpuTrack,
          timeSlot: timeSlot,
        ),
      _ShapeGeomMode.singleMorph => _internMorphStrokeAsFill(
          ctx.node.geometryIds.first,
          _findGpuTrack(
            TrackTargetKind.geometry,
            ctx.compIdx,
            ctx.node.geometryIds.first,
            AnimatedProperty.pathVertices,
          ),
          sw,
          compIdx: ctx.compIdx,
          paintId: pass.paintId,
          dashArray: pass.paint.dashArray,
          dashOffset: pass.paint.dashOffset,
          cap: pass.paint.strokeCap,
          hasTrim: mods.hasTrim,
          trimFxId: mods.trimFxId,
          baseTrimStart: mods.baseTrimStart,
          baseTrimEnd: mods.baseTrimEnd,
          baseTrimOffset: mods.baseTrimOffset,
          timeRemapGpuTrack: ctx.timeRemapGpuTrack,
          timeSlot: timeSlot,
        ),
      _ShapeGeomMode.animatedParametric =>
        _internAnimatedParametricStrokeAsFill(
          compIdx: ctx.compIdx,
          geomId: ctx.node.geometryIds.first,
          paintId: pass.paintId,
          roundFxId: mods.roundFxId,
          baseRoundRadius: mods.roundRadius,
          trimFxId: mods.trimFxId,
          baseTrimStart: mods.baseTrimStart,
          baseTrimEnd: mods.baseTrimEnd,
          baseTrimOffset: mods.baseTrimOffset,
          strokeWidth: sw,
          cap: pass.paint.strokeCap,
          timeRemapGpuTrack: ctx.timeRemapGpuTrack,
          timeSlot: timeSlot,
        ),
      _ShapeGeomMode.staticContours => _emptyMorphMesh,
    };
    if (mi.fanIndexCnt == 0) return;

    final int firstInst = _allocFillPaintInstances(ctx.gpuNodeIdx, mods, pass);
    _closeStaticBatch();
    if (pass.isProgBlend && _offscreenDepth == 0 && _clipDepth == 0) {
      warnings.add(
        'Programmable blend mode "${pass.effBlend.name}" on dynamic/morphed '
        'stroke "${ctx.node.name ?? ctx.node.id}" is not supported in VGPU and '
        'will fall back to srcOver.',
      );
    }
    _emitCmd(
      VgpuCmdOp.drawFillStencilCover,
      mi.fanIndexOff,
      mi.fanIndexCnt,
      mi.coverIndexOff,
      mi.coverIndexCnt,
      firstInst,
      mods.maxCopies,
      PathFillRule.nonZero.index,
      pass.effBlend.index,
      _activeClipMask,
      1, // isMorph
    );
  }

  bool _paintHasMultiSegmentDashTrack(int compIdx, int paintId) {
    if (_clipTrackLookups.isNotEmpty) {
      for (int ci = 0; ci < _clipTrackLookups.length; ci++) {
        final IrTrack? tr = _lookupTrackInClip(
          ci,
          TrackTargetKind.paint,
          compIdx,
          paintId,
          AnimatedProperty.dashArray,
        );
        if (tr != null && _dashTrackNeedsMultiSegment(tr)) return true;
      }
      return false;
    }
    final int? irIdx = _lookupIrTrack(
      TrackTargetKind.paint,
      compIdx,
      paintId,
      AnimatedProperty.dashArray,
    );
    return irIdx != null && _dashTrackNeedsMultiSegment(_irTracks[irIdx]);
  }

  IrPaint _copyPaintWithoutDashArray(IrPaint src, {required bool keepOffset}) =>
      IrPaint(
        style: src.style,
        color: src.color,
        opacity: src.opacity,
        strokeWidth: src.strokeWidth,
        strokeCap: src.strokeCap,
        strokeJoin: src.strokeJoin,
        miterLimit: src.miterLimit,
        dashOffset: keepOffset ? src.dashOffset : 0.0,
        shaderId: src.shaderId,
        blendMode: src.blendMode,
      );

  int _encodeMultiSegmentDashDescriptor(
    _NodeEmitCtx ctx,
    _ResolvedPaintPass pass,
    List<double> baseSegs,
  ) {
    if (pass.trDashArray < 0) {
      final int descOff = kfFloats.length;
      kfFloats.add(baseSegs.length.toDouble());
      for (int i = 0; i < _kMaxGpuDashSegments; i++) {
        kfFloats.add(i < baseSegs.length ? baseSegs[i] : 0.0);
      }
      return descOff + 1;
    }
    final double timeSlot =
        ctx.timeRemapGpuTrack >= 0 ? ctx.timeRemapFps : ctx.timeOffset;
    final int metaOff = kfFloats.length;
    kfFloats
      ..add(pass.trDashArray.toDouble())
      ..add(ctx.timeRemapGpuTrack.toDouble())
      ..add(timeSlot)
      ..add(baseSegs.length.toDouble());
    for (int i = 0; i < _kMaxGpuDashSegments; i++) {
      kfFloats.add(i < baseSegs.length ? baseSegs[i] : 0.0);
    }
    return -1 - metaOff;
  }

  List<_Contour> _expandStaticDashContours(
    List<_Contour> contours,
    List<double> rawDash,
    double dashOffset,
  ) =>
      <_Contour>[
        for (final _Contour c in contours)
          for (final List<(double, double)> dPts
              in _dashPolyline(c.points, c.closed, rawDash, dashOffset))
            if (dPts.length >= 2) _Contour(dPts, closed: false),
      ];

  ({List<_Contour> contours, IrPaint effectivePaint, int multiDashArg})
      _prepareStrokeDash(
    _NodeEmitCtx ctx,
    List<_Contour> combinedContours,
    _ShapeModifiers mods,
    _ResolvedPaintPass pass,
  ) {
    final List<double> rawDash = pass.paint.dashArray ?? const <double>[];
    final ({List<double> segs, bool truncated, int rawNormalizedLen}) norm =
        _normalizeDashPattern(rawDash);
    final bool trackMulti = _paintHasMultiSegmentDashTrack(
      ctx.compIdx,
      pass.paintId,
    );
    if (norm.rawNormalizedLen <= 2 && !trackMulti) {
      return (
        contours: combinedContours,
        effectivePaint: pass.paint,
        multiDashArg: 0,
      );
    }

    // Patterns > 8 segments: statically expand when non-animated, otherwise
    // warn and truncate to 8 segments on GPU.
    if (norm.truncated) {
      final bool canExpand =
          pass.trDashArray < 0 && pass.trDashOff < 0 && !mods.hasTrim;
      if (canExpand) {
        return (
          contours: _expandStaticDashContours(
            combinedContours,
            rawDash,
            pass.paint.dashOffset,
          ),
          effectivePaint:
              _copyPaintWithoutDashArray(pass.paint, keepOffset: false),
          multiDashArg: 0,
        );
      }
      warnings.add(
        'Multi-segment dashArray (${norm.rawNormalizedLen} normalized '
        'segments) on node "${ctx.node.name ?? ctx.node.id}" exceeds the '
        'VGPU $_kMaxGpuDashSegments-segment limit and will be truncated to '
        '$_kMaxGpuDashSegments segments.',
      );
    }

    final int multiDashArg = _encodeMultiSegmentDashDescriptor(
      ctx,
      pass,
      norm.segs,
    );
    return (
      contours: combinedContours,
      effectivePaint: _copyPaintWithoutDashArray(pass.paint, keepOffset: true),
      multiDashArg: multiDashArg,
    );
  }
}
