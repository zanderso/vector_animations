// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// SVGA 2.0 binary format compiler frontend (pure-Dart zlib + Protobuf wire
/// decoder) and test-fixture encoder.
///
/// Decodes SVGA 2.0 `MovieEntity` protobuf streams (matching the schema used by
/// `flutter_svga` / `SVGAPlayer`) directly into [IrDocument] with keyframed
/// per-sprite affine transforms, opacities, vector shapes (`SHAPE`, `RECT`,
/// `ELLIPSE`), clip paths, mattes, and embedded bitmap images.
library;

import 'dart:convert';
import 'dart:io' show ZLibCodec;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';

import '../ir/ir.dart';
import '../ir/path_math.dart';

/// Compiles SVGA 2.0 (zlib+Protobuf) and SVGA 1.x (ZIP `movie.spec` JSON + PNG)
/// assets into [IrDocument].
final class SvgaFrontend {
  /// Creates an [SvgaFrontend].
  const SvgaFrontend();

  static final ZLibCodec _zlib = ZLibCodec();

  /// Decodes an SVGA 2.0 (zlib/raw Protobuf) or SVGA 1.x (ZIP `movie.spec`)
  /// byte buffer into an [IrDocument].
  IrDocument compile(Uint8List svgaBytes, {bool includeAudio = true}) {
    final bool isZip1x = svgaBytes.length >= 4 &&
        svgaBytes[0] == 0x50 &&
        svgaBytes[1] == 0x4B &&
        svgaBytes[2] == 0x03 &&
        svgaBytes[3] == 0x04;
    final _SvgaMovie movie = isZip1x
        ? _parseSvga1xZip(svgaBytes)
        : _parseMovieEntity(_maybeInflate(svgaBytes));

    final double width = movie.effectiveWidth;
    final double height = movie.effectiveHeight;
    final double fps = movie.effectiveFps;
    final int movieFrames = movie.effectiveFrames;
    final double totalFrames = movieFrames.toDouble();

    final IrDocument doc = IrDocument(
      width: width,
      height: height,
      fps: fps,
      inPoint: 0.0,
      outPoint: totalFrames,
      sourceFormat: 'svga',
    );
    final IrComposition comp = IrComposition(
      name: 'svga_movie',
      width: width,
      height: height,
    );
    doc.compositions.add(comp);

    final IrAnimation anim = IrAnimation(
      name: 'svga_timeline',
      fps: fps,
      inPoint: 0.0,
      outPoint: totalFrames,
    );
    doc.animations.add(anim);

    final Map<String, int> imageIds =
        _registerMovieImages(doc, movie, width, height);
    if (includeAudio && movie.audios.isNotEmpty) {
      _registerMovieAudio(doc, movie, totalFrames);
    }
    final double teleportThreshX = width * 0.20;
    final double teleportThreshY = height * 0.20;
    final List<bool> globalCutFrame = _computeGlobalCutFrames(
      movie,
      movieFrames,
      (threshX: teleportThreshX, threshY: teleportThreshY),
    );

    final Map<String, int> spriteNodeByKey = <String, int>{};
    final List<(IrNode, String)> pendingMattes = <(IrNode, String)>[];
    ({String? key, int id}) activeMatteGroup = (key: null, id: -1);

    for (int si = 0; si < movie.sprites.length; si++) {
      final _SvgaSprite sprite = movie.sprites[si];
      if (sprite.frames.isEmpty) continue;

      final int? imgId =
          sprite.imageKey.isNotEmpty ? imageIds[sprite.imageKey] : null;
      final (:List<List<_SvgaShape>> perFrame, :List<_SvgaShape> activeShapes) =
          _resolvePerFrameShapes(sprite);

      // Skip sprites that have neither bitmap, shapes, nor a dynamic imageKey
      // BEFORE opening a matte group so dangling empty matte_group_* nodes are
      // never created!
      if (imgId == null && activeShapes.isEmpty && sprite.imageKey.isEmpty) {
        continue;
      }

      final (
        :int parentId,
        :bool attachedToGroup,
        :({String? key, int id}) nextGroup,
      ) = _resolveSpriteMatteGroup(
        movie.sprites,
        si,
        (
          comp: comp,
          pendingMattes: pendingMattes,
          activeGroup: activeMatteGroup,
        ),
      );
      activeMatteGroup = nextGroup;

      final List<bool> spriteCutFrame = _computeSpriteCutFrames(
        sprite,
        perFrame,
        (
          movieFrames: movieFrames,
          globalCut: globalCutFrame,
          threshX: teleportThreshX,
          threshY: teleportThreshY,
        ),
      );

      final _SpriteCompileInput input = _SpriteCompileInput(
        spriteIndex: si,
        sprite: sprite,
        imgId: imgId,
        hasBitmap: imgId != null || activeShapes.isEmpty,
        perFrameShapes: perFrame,
        activeShapes: activeShapes,
        spriteCutFrame: spriteCutFrame,
        movieFrames: movieFrames,
        width: width,
        height: height,
        spriteParentId: parentId,
        matteAttachedToGroup: attachedToGroup,
      );
      _compileSprite(
        input,
        (doc: doc, comp: comp, anim: anim),
        (spriteNodeByKey: spriteNodeByKey, pendingMattes: pendingMattes),
      );
    }

    _wirePendingSvgaMattes(comp, pendingMattes, spriteNodeByKey);
    return doc;
  }

  static void _wirePendingSvgaMattes(
    IrComposition comp,
    List<(IrNode, String)> pendingMattes,
    Map<String, int> spriteNodeByKey,
  ) {
    for (final (IrNode target, String matteKey) in pendingMattes) {
      final int? matteIdx = spriteNodeByKey[matteKey];
      if (matteIdx != null) {
        target.matteMode = MatteMode.alpha;
        target.matteSourceNodeId = matteIdx;
        comp.nodes[matteIdx].isMatteSource = true;
      }
    }
  }

  void _compileSprite(
    _SpriteCompileInput input,
    ({IrDocument doc, IrComposition comp, IrAnimation anim}) ir,
    ({
      Map<String, int> spriteNodeByKey,
      List<(IrNode, String)> pendingMattes,
    }) links,
  ) {
    final _SvgaSprite sprite = input.sprite;
    final (double layoutW, double layoutH) =
        _firstPositiveLayoutBounds(sprite, input.width, input.height);
    final (:List<List<double>> mats, :bool needsTransform) =
        _computeBitmapLayoutMats(sprite, layoutW, layoutH);

    final List<String> frameClips = <String>[
      for (final _SvgaFrame fr in sprite.frames) fr.clipPath,
    ];
    final Set<String> uniqueVisibleClips = <String>{
      for (int fi = 0; fi < sprite.frames.length; fi++)
        if (sprite.frames[fi].alpha > 1e-4) frameClips[fi],
    };
    final bool hasAnyClip = frameClips.any((String c) => c.isNotEmpty);
    final bool clipVaries = hasAnyClip && uniqueVisibleClips.length > 1;
    final bool isHybrid = input.hasBitmap && input.activeShapes.isNotEmpty;

    final int nodeId = ir.comp.nodes.length;
    final List<IrNode> extraChildNodes = <IrNode>[];
    final _SpriteBuildContext buildCtx = _SpriteBuildContext(
      input: input,
      doc: ir.doc,
      anim: ir.anim,
      nodeId: nodeId,
      extraChildNodes: extraChildNodes,
      layoutW: layoutW,
      layoutH: layoutH,
      bitmapLayoutMats: mats,
      bitmapLayoutNeedsTransform: needsTransform,
      frameClips: frameClips,
      uniqueVisibleClips: uniqueVisibleClips,
      clipVaries: clipVaries,
    );

    final (IrNode node, bool applyLayoutOnRootTransform) =
        _buildSpriteNode(buildCtx, isHybrid: isHybrid);

    final List<List<double>> cleanTransforms = _sanitizeSpriteTransforms(
      sprite,
      mats,
      applyLayoutOnRootTransform: applyLayoutOnRootTransform,
    );

    final _SvgaFrame firstFrame = sprite.frames.first;
    node.opacity = firstFrame.alpha;
    node.transform =
        IrTransform(affineMatrix: List<double>.of(cleanTransforms.first));
    if (hasAnyClip && !clipVaries) {
      final String clipD =
          frameClips.firstWhere((String c) => c.isNotEmpty, orElse: () => '');
      final IrMask? mask = _addClipMask(ir.doc, clipD);
      if (mask != null) node.masks.add(mask);
    }

    if (sprite.imageKey.isNotEmpty) {
      links.spriteNodeByKey[sprite.imageKey] = nodeId;
    }
    if (input.spriteParentId >= 0) {
      node.parentId = input.spriteParentId;
    }
    if (sprite.matteKey.isNotEmpty && !input.matteAttachedToGroup) {
      links.pendingMattes.add((node, sprite.matteKey));
    }
    ir.comp.nodes.add(node);
    ir.comp.nodes.addAll(extraChildNodes);

    _attachSpriteRootTracks(
      ir.anim,
      nodeId,
      (
        sprite: sprite,
        cleanTransforms: cleanTransforms,
        spriteCutFrame: input.spriteCutFrame,
        movieFrames: input.movieFrames,
      ),
    );
  }

  (IrNode, bool) _buildSpriteNode(
    _SpriteBuildContext ctx, {
    required bool isHybrid,
  }) {
    final _SvgaSprite sprite = ctx.input.sprite;
    if (ctx.input.hasBitmap && !isHybrid && !ctx.clipVaries) {
      return (
        IrNode(
          id: ctx.nodeId,
          kind: NodeKind.image,
          name: sprite.imageKey,
          imageId: ctx.input.imgId,
          imageWidth: ctx.layoutW,
          imageHeight: ctx.layoutH,
        ),
        ctx.bitmapLayoutNeedsTransform,
      );
    }
    if (ctx.input.hasBitmap && !isHybrid) {
      return (
        _buildVaryingClipImageSprite(ctx),
        ctx.bitmapLayoutNeedsTransform
      );
    }
    if (isHybrid || ctx.clipVaries) {
      return (_buildHybridOrClippedSprite(ctx), false);
    }
    return (_buildPureVectorSprite(ctx), false);
  }

  ({int childId, List<IrMask> masks, List<bool> visFlags}) _prepareClipVariant(
    _SpriteBuildContext ctx,
    String clipD,
  ) {
    final _SvgaSprite sprite = ctx.input.sprite;
    final int childId = ctx.nodeId + 1 + ctx.extraChildNodes.length;
    final IrMask? mask = _addClipMask(ctx.doc, clipD);
    final List<bool> visFlags = <bool>[
      for (int fi = 0; fi < sprite.frames.length; fi++)
        sprite.frames[fi].alpha > 1e-4 && ctx.frameClips[fi] == clipD,
    ];
    return (
      childId: childId,
      masks: mask != null ? <IrMask>[mask] : <IrMask>[],
      visFlags: visFlags,
    );
  }

  IrNode _buildVaryingClipImageSprite(_SpriteBuildContext ctx) {
    final _SvgaSprite sprite = ctx.input.sprite;
    final IrNode node = IrNode(
      id: ctx.nodeId,
      kind: NodeKind.group,
      name: sprite.imageKey,
    );
    for (final String clipD in ctx.uniqueVisibleClips) {
      final (:int childId, :List<IrMask> masks, :List<bool> visFlags) =
          _prepareClipVariant(ctx, clipD);
      ctx.extraChildNodes.add(
        IrNode(
          id: childId,
          kind: NodeKind.image,
          name: sprite.imageKey,
          parentId: ctx.nodeId,
          imageId: ctx.input.imgId,
          imageWidth: ctx.layoutW,
          imageHeight: ctx.layoutH,
          masks: masks,
          visible: visFlags.first,
        ),
      );
      _appendVisibilityTrack(ctx.anim, childId, visFlags);
    }
    return node;
  }

  IrNode _buildHybridOrClippedSprite(_SpriteBuildContext ctx) {
    final _SvgaSprite sprite = ctx.input.sprite;
    final IrNode node = IrNode(
      id: ctx.nodeId,
      kind: NodeKind.group,
      name: sprite.imageKey.isNotEmpty
          ? sprite.imageKey
          : 'sprite_${ctx.input.spriteIndex}',
    );
    final List<String> clipVariants =
        ctx.clipVaries ? ctx.uniqueVisibleClips.toList() : const <String>[''];
    for (final String clipD in clipVariants) {
      int containerId = ctx.nodeId;
      if (ctx.clipVaries) {
        containerId = _emitClipVariantGroup(ctx, clipD);
      }
      if (ctx.input.hasBitmap) {
        _emitHybridBitmapChild(ctx, containerId);
      }
      _emitShapeChildrenUnder(ctx, containerId, ctx.input.perFrameShapes);
    }
    return node;
  }

  int _emitClipVariantGroup(_SpriteBuildContext ctx, String clipD) {
    final (
      childId: int clipGrpId,
      :List<IrMask> masks,
      :List<bool> visFlags,
    ) = _prepareClipVariant(ctx, clipD);
    ctx.extraChildNodes.add(
      IrNode(
        id: clipGrpId,
        kind: NodeKind.group,
        parentId: ctx.nodeId,
        masks: masks,
        visible: visFlags.first,
      ),
    );
    _appendVisibilityTrack(ctx.anim, clipGrpId, visFlags);
    return clipGrpId;
  }

  void _emitHybridBitmapChild(_SpriteBuildContext ctx, int containerId) {
    final int imgChildId = ctx.nodeId + 1 + ctx.extraChildNodes.length;
    ctx.extraChildNodes.add(
      IrNode(
        id: imgChildId,
        kind: NodeKind.image,
        name: ctx.input.sprite.imageKey,
        parentId: containerId,
        imageId: ctx.input.imgId,
        imageWidth: ctx.layoutW,
        imageHeight: ctx.layoutH,
        transform: ctx.bitmapLayoutNeedsTransform
            ? IrTransform(
                affineMatrix: List<double>.of(ctx.bitmapLayoutMats.first),
              )
            : IrTransform(),
      ),
    );
    if (ctx.bitmapLayoutNeedsTransform && ctx.bitmapLayoutMats.length > 1) {
      _addFloatListTrack(
        ctx.anim,
        (
          kind: TrackTargetKind.node,
          targetId: imgChildId,
          prop: AnimatedProperty.affineMatrix,
        ),
        <List<double>>[
          for (final List<double> m in ctx.bitmapLayoutMats) List<double>.of(m),
        ],
        ctx.input.spriteCutFrame,
      );
    }
  }

  IrNode _buildPureVectorSprite(_SpriteBuildContext ctx) {
    final _SvgaSprite sprite = ctx.input.sprite;
    final List<_SvgaShape> activeShapes = ctx.input.activeShapes;
    final List<List<_SvgaShape>> perFrameShapes = ctx.input.perFrameShapes;
    final bool topologyVaries =
        _computeShapeTopology(perFrameShapes, activeShapes).varies;
    final bool useChildShapeNodes = topologyVaries ||
        activeShapes.length > 1 ||
        _anyShapeCountOrTransformVaries(activeShapes, perFrameShapes);

    final String nodeName = sprite.imageKey.isNotEmpty
        ? sprite.imageKey
        : 'sprite_${ctx.input.spriteIndex}';

    if (useChildShapeNodes) {
      final IrNode node = IrNode(
        id: ctx.nodeId,
        kind: NodeKind.group,
        name: nodeName,
      );
      _emitShapeChildrenUnder(ctx, ctx.nodeId, perFrameShapes);
      return node;
    }

    final _SvgaShape shape = activeShapes.first;
    final IrGeometry? g = _convertSvgaShape(shape, bakeTransform: true);
    final List<int> geomIds = <int>[];
    final List<int> paintIds = <int>[];
    if (g != null) {
      geomIds.add(ctx.doc.geometries.length);
      ctx.doc.geometries.add(g);
    }
    _appendSvgaPaintsWithLateAppearance(
      shape,
      0,
      perFrameShapes,
      ctx.doc,
      paintIds,
    );
    final IrNode node = IrNode(
      id: ctx.nodeId,
      kind: NodeKind.shape,
      name: nodeName,
      geometryIds: geomIds,
      paintIds: paintIds,
    );
    _attachPerFrameShapeTracks(
      doc: ctx.doc,
      anim: ctx.anim,
      targetNode: node,
      isSpriteRoot: true,
      bakedShapeTransform: true,
      shi: 0,
      base: shape,
      perFrameShapes: perFrameShapes,
      geomId: geomIds.isNotEmpty ? geomIds.first : null,
      paintIds: paintIds,
      cutFrames: ctx.input.spriteCutFrame,
    );
    return node;
  }

  void _emitShapeChildList(
    _SpriteBuildContext ctx,
    int parentId,
    List<_SvgaShape> baseShapes,
    List<List<_SvgaShape>> shapesPerFrame,
  ) {
    for (int shi = 0; shi < baseShapes.length; shi++) {
      final _SvgaShape shape = baseShapes[shi];
      final IrGeometry? g = _convertSvgaShape(shape, bakeTransform: false);
      if (g == null) continue;
      final int gid = ctx.doc.geometries.length;
      ctx.doc.geometries.add(g);
      final List<int> paintIds = <int>[];
      _appendSvgaPaintsWithLateAppearance(
        shape,
        shi,
        shapesPerFrame,
        ctx.doc,
        paintIds,
      );
      final int childId = ctx.nodeId + 1 + ctx.extraChildNodes.length;
      final List<double>? tf = shape.transform;
      final bool hasTransform = tf != null &&
          tf.length >= 6 &&
          ((tf[0] - 1.0).abs() >= 1e-5 ||
              tf[1].abs() >= 1e-5 ||
              tf[2].abs() >= 1e-5 ||
              (tf[3] - 1.0).abs() >= 1e-5 ||
              tf[4].abs() >= 1e-5 ||
              tf[5].abs() >= 1e-5);
      final IrNode childNode = IrNode(
        id: childId,
        kind: NodeKind.shape,
        parentId: parentId,
        geometryIds: <int>[gid],
        paintIds: paintIds,
        transform: hasTransform
            ? IrTransform(affineMatrix: List<double>.of(tf))
            : IrTransform(),
      );
      ctx.extraChildNodes.add(childNode);
      _attachPerFrameShapeTracks(
        doc: ctx.doc,
        anim: ctx.anim,
        targetNode: childNode,
        isSpriteRoot: false,
        bakedShapeTransform: false,
        shi: shi,
        base: shape,
        perFrameShapes: shapesPerFrame,
        geomId: gid,
        paintIds: paintIds,
        cutFrames: ctx.input.spriteCutFrame,
      );
    }
  }

  void _emitShapeChildrenUnder(
    _SpriteBuildContext ctx,
    int parentGroupId,
    List<List<_SvgaShape>> shapesPerFrame,
  ) {
    final (:List<String> frameSigs, :bool varies) =
        _computeShapeTopology(shapesPerFrame, ctx.input.activeShapes);
    if (!varies) {
      _emitShapeChildList(
        ctx,
        parentGroupId,
        ctx.input.activeShapes,
        shapesPerFrame,
      );
      return;
    }

    final Map<String, List<int>> framesBySig = <String, List<int>>{};
    for (int fi = 0; fi < shapesPerFrame.length; fi++) {
      if (shapesPerFrame[fi].isEmpty) continue;
      framesBySig.putIfAbsent(frameSigs[fi], () => <int>[]).add(fi);
    }

    for (final MapEntry<String, List<int>> entry in framesBySig.entries) {
      final String sig = entry.key;
      final List<_SvgaShape> bucketShapes = shapesPerFrame[entry.value.first];
      final int bucketGroupId = ctx.nodeId + 1 + ctx.extraChildNodes.length;
      final List<bool> visFlags = <bool>[
        for (int fi = 0; fi < shapesPerFrame.length; fi++)
          shapesPerFrame[fi].isNotEmpty && frameSigs[fi] == sig,
      ];
      ctx.extraChildNodes.add(
        IrNode(
          id: bucketGroupId,
          kind: NodeKind.group,
          parentId: parentGroupId,
          visible: visFlags.first,
        ),
      );
      _appendVisibilityTrack(ctx.anim, bucketGroupId, visFlags);

      final List<List<_SvgaShape>> bucketPerFrame =
          List<List<_SvgaShape>>.filled(shapesPerFrame.length, bucketShapes);
      List<_SvgaShape> lastActive = bucketShapes;
      for (int fi = 0; fi < shapesPerFrame.length; fi++) {
        if (visFlags[fi]) lastActive = shapesPerFrame[fi];
        bucketPerFrame[fi] = lastActive;
      }
      _emitShapeChildList(ctx, bucketGroupId, bucketShapes, bucketPerFrame);
    }
  }

  static String _shapesTopologySignature(List<_SvgaShape> shapes) {
    if (shapes.isEmpty) return '';
    final StringBuffer sb = StringBuffer()..write(shapes.length);
    for (final _SvgaShape s in shapes) {
      sb
        ..write('|')
        ..write(s.type);
      if (s.type == 0 && s.pathD.isNotEmpty) {
        final (List<int> verbs, _) = parseSvgPathData(s.pathD);
        sb
          ..write(':')
          ..write(verbs.join(','));
      }
    }
    return sb.toString();
  }

  void _attachPerFrameShapeTracks({
    required IrDocument doc,
    required IrAnimation anim,
    required IrNode targetNode,
    required bool isSpriteRoot,
    required bool bakedShapeTransform,
    required int shi,
    required _SvgaShape base,
    required List<List<_SvgaShape>> perFrameShapes,
    required int? geomId,
    required List<int> paintIds,
    List<bool>? cutFrames,
  }) {
    if (perFrameShapes.length <= 1) return;

    int? fillPid;
    int? strokePid;
    for (final int pid in paintIds) {
      if (doc.paints[pid].style == CodecPaintStyle.fill) fillPid ??= pid;
      if (doc.paints[pid].style == CodecPaintStyle.stroke) strokePid ??= pid;
    }

    final _ShapeChangeFlags changes =
        _detectShapeChanges(base, shi, perFrameShapes);
    final List<_SvgaShape> frames = perFrameShapes
        .map(
          (List<_SvgaShape> fShapes) =>
              shi < fShapes.length ? fShapes[shi] : base,
        )
        .toList();
    final ({List<_SvgaShape> frames, List<bool>? cutFrames}) data =
        (frames: frames, cutFrames: cutFrames);

    if (!isSpriteRoot) {
      _attachShapeNodeTracks(
        anim,
        (nodeId: targetNode.id, base: base, changes: changes),
        data,
      );
    }
    if (geomId != null) {
      _attachParametricGeomTracks(
        anim,
        doc.geometries[geomId],
        (geomId: geomId, base: base, changes: changes),
        data,
      );
      if (changes.path) {
        _attachMorphPathTrack(
          doc,
          anim,
          (geomId: geomId, bakedShapeTransform: bakedShapeTransform),
          data,
        );
      }
    }
    _attachShapePaintTracks(
      anim,
      (fillPid: fillPid, strokePid: strokePid, changes: changes),
      data,
    );
  }

  Uint8List _maybeInflate(Uint8List bytes) {
    // RFC 1950 zlib header check: CM == 8 (deflate), CINFO <= 7, FDICT == 0,
    // and (CMF * 256 + FLG) % 31 == 0.
    final bool isZlib = bytes.length >= 2 &&
        (bytes[0] & 0x0F) == 8 &&
        ((bytes[0] >> 4) & 0x0F) <= 7 &&
        (bytes[1] & 0x20) == 0 &&
        (((bytes[0] << 8) | bytes[1]) % 31) == 0;
    if (isZlib) {
      try {
        return Uint8List.fromList(_zlib.decode(bytes));
      } catch (e) {
        throw FormatException('Corrupt SVGA zlib stream: $e');
      }
    }
    return bytes;
  }

  void _appendSvgaPaintsWithLateAppearance(
    _SvgaShape base,
    int shi,
    List<List<_SvgaShape>> perFrameShapes,
    IrDocument doc,
    List<int> paintIds,
  ) {
    final (:bool hasAnyFill, :_SvgaShape? firstStrokeShape) =
        _scanLatePaintPresence(base, shi, perFrameShapes);
    if (hasAnyFill) {
      paintIds.add(doc.paints.length);
      doc.paints.add(
        IrPaint(
          style: CodecPaintStyle.fill,
          color: base.fillColor ?? 0x00000000,
        ),
      );
    }
    if (firstStrokeShape == null) return;
    final bool activeAtBase = _hasActiveStroke(base);
    final _SvgaShape styleSrc = activeAtBase ? base : firstStrokeShape;
    paintIds.add(doc.paints.length);
    doc.paints.add(
      IrPaint(
        style: CodecPaintStyle.stroke,
        color: base.strokeColor ?? 0x00000000,
        strokeWidth: activeAtBase ? base.strokeWidth : 0.0,
        strokeCap: styleSrc.lineCap,
        strokeJoin: styleSrc.lineJoin,
        miterLimit: styleSrc.miterLimit,
        dashArray: styleSrc.lineDash.isEmpty ? null : styleSrc.lineDash,
        dashOffset: -base.lineDashOffset,
      ),
    );
  }

  IrGeometry? _convertSvgaShape(_SvgaShape s, {bool bakeTransform = true}) {
    IrGeometry? geom;
    switch (s.type) {
      case 0: // SHAPE (SVG path)
        if (s.pathD.isEmpty) return null;
        final (List<int> verbs, List<double> coords) =
            parseSvgPathData(s.pathD);
        geom = IrGeometry(
          kind: GeometryKind.staticPath,
          verbs: verbs,
          coordinates: coords,
        );
      case 1: // RECT
        geom = IrGeometry(
          kind: GeometryKind.rect,
          params: <double>[
            s.rectX,
            s.rectY,
            s.rectW,
            s.rectH,
            s.cornerRadius,
            s.cornerRadius,
          ],
        );
      case 2: // ELLIPSE
        if (s.lineDash.isNotEmpty) {
          // Match `flutter_svga`'s `Path.addOval` which starts at 3 o'clock
          // clockwise so stroke dashes align identically.
          const double k = 0.5522847498307936;
          final double cx = s.ellipseX, cy = s.ellipseY;
          final double rx = s.ellipseRx, ry = s.ellipseRy;
          final double ox = rx * k, oy = ry * k;
          geom = IrGeometry(
            kind: GeometryKind.staticPath,
            verbs: <int>[
              PathVerb.moveTo,
              PathVerb.cubicTo,
              PathVerb.cubicTo,
              PathVerb.cubicTo,
              PathVerb.cubicTo,
              PathVerb.close,
            ],
            coordinates: <double>[
              cx + rx,
              cy,
              cx + rx,
              cy + oy,
              cx + ox,
              cy + ry,
              cx,
              cy + ry,
              cx - ox,
              cy + ry,
              cx - rx,
              cy + oy,
              cx - rx,
              cy,
              cx - rx,
              cy - oy,
              cx - ox,
              cy - ry,
              cx,
              cy - ry,
              cx + ox,
              cy - ry,
              cx + rx,
              cy - oy,
              cx + rx,
              cy,
            ],
          );
        } else {
          geom = IrGeometry(
            kind: GeometryKind.ellipse,
            params: <double>[s.ellipseX, s.ellipseY, s.ellipseRx, s.ellipseRy],
          );
        }
      default:
        return null;
    }
    if (bakeTransform && s.transform != null) {
      final List<double> m = s.transform!;
      final Affine2D mat = Affine2D(m[0], m[1], m[2], m[3], m[4], m[5]);
      if (!mat.isIdentity) {
        final IrGeometry baked = bakeParametricToPath(geom);
        mat.applyToCoordinates(baked.coordinates);
        return baked;
      }
    }
    return geom;
  }

  /// Parses an SVGA 1.x ZIP archive (`movie.spec` JSON + PNG assets) per the
  /// official `svga/SVGA-Format` 1.x specification into the shared [_SvgaMovie]
  /// AST.
  _SvgaMovie _parseSvga1xZip(Uint8List zipBytes) {
    final (:Map<String, Object?> root, :Map<String, Uint8List> filesByName) =
        _extractSvga1xArchive(zipBytes);
    final _SvgaMovie movie = _SvgaMovie()
      ..version = (root['ver'] ?? '1.0').toString();

    final Object? movieObj = root['movie'];
    if (movieObj is Map<String, Object?>) {
      movie.fps = _jInt(movieObj['fps'], 20);
      movie.frames = _jInt(movieObj['frames'], 0);
      final Object? vb = movieObj['viewBox'];
      if (vb is Map<String, Object?>) {
        movie.viewBoxWidth = _jNum(vb['width'], 500.0);
        movie.viewBoxHeight = _jNum(vb['height'], 500.0);
      }
    }

    _populateSvga1xImages(root['images'], filesByName, movie.images);

    final Object? spritesRaw = root['sprites'];
    if (spritesRaw is List<Object?>) {
      for (final Object? sRaw in spritesRaw) {
        if (sRaw is Map<String, Object?>) {
          movie.sprites.add(_parseSvga1xSprite(sRaw));
        }
      }
    }
    return movie;
  }

  _SvgaMovie _parseMovieEntity(Uint8List bytes) {
    final _SvgaMovie movie = _SvgaMovie();
    final _ProtoReader r = _ProtoReader(bytes);
    while (r.hasMore) {
      final (int field, int wire) = r.readTag();
      switch (field) {
        case 1: // version string
          movie.version = r.readString();
        case 2: // MovieParams
          _parseMovieParams(r.readBytes(), movie);
        case 3: // map<string, bytes> images
          final (String key, Uint8List val) =
              _parseProtoImageEntry(r.readBytes());
          if (key.isNotEmpty) movie.images[key] = val;
        case 4: // repeated SpriteEntity sprites
          movie.sprites.add(_parseSpriteEntity(r.readBytes()));
        case 5: // repeated AudioEntity audios
          final _SvgaAudio audio = _parseAudioEntity(r.readBytes());
          if (audio.audioKey.isNotEmpty) {
            movie.audioKeys.add(audio.audioKey);
            movie.audios.add(audio);
          }
        default:
          r.skip(wire);
      }
    }
    return movie;
  }

  void _parseMovieParams(Uint8List bytes, _SvgaMovie movie) {
    final _ProtoReader r = _ProtoReader(bytes);
    while (r.hasMore) {
      final (int field, int wire) = r.readTag();
      switch (field) {
        case 1:
          movie.viewBoxWidth = r.readFloat();
        case 2:
          movie.viewBoxHeight = r.readFloat();
        case 3:
          movie.fps = r.readVarInt();
        case 4:
          movie.frames = r.readVarInt();
        default:
          r.skip(wire);
      }
    }
  }

  _SvgaSprite _parseSpriteEntity(Uint8List bytes) {
    final _SvgaSprite sprite = _SvgaSprite();
    final _ProtoReader r = _ProtoReader(bytes);
    while (r.hasMore) {
      final (int field, int wire) = r.readTag();
      switch (field) {
        case 1:
          sprite.imageKey = r.readString();
        case 2:
          sprite.frames.add(_parseFrameEntity(r.readBytes()));
        case 3:
          sprite.matteKey = r.readString();
        default:
          r.skip(wire);
      }
    }
    return sprite;
  }

  _SvgaFrame _parseFrameEntity(Uint8List bytes) {
    final _SvgaFrame fr = _SvgaFrame();
    final _ProtoReader r = _ProtoReader(bytes);
    while (r.hasMore) {
      final (int field, int wire) = r.readTag();
      switch (field) {
        case 1:
          fr.alpha = r.readFloat();
        case 2: // Layout
          _parseProtoLayout(r.readBytes(), fr);
        case 3: // Transform (proto3: omitted float fields default to 0.0)
          final List<double>? mat = _parseProtoTransform(r.readBytes());
          if (mat != null) fr.transform.setAll(0, mat);
        case 4:
          fr.clipPath = r.readString();
        case 5:
          fr.shapes.add(_parseShapeEntity(r.readBytes()));
        default:
          r.skip(wire);
      }
    }
    return fr;
  }

  _SvgaShape _parseShapeEntity(Uint8List bytes) {
    final _SvgaShape s = _SvgaShape();
    final _ProtoReader r = _ProtoReader(bytes);
    while (r.hasMore) {
      final (int field, int wire) = r.readTag();
      switch (field) {
        case 1:
          s.type = r.readVarInt();
        case 2: // ShapeArgs { string d = 1 }
          s.pathD = _parseProtoStringField1(r.readBytes());
        case 3: // RectArgs { x=1, y=2, w=3, h=4, cornerRadius=5 }
          _parseProtoRectArgs(r.readBytes(), s);
        case 4: // EllipseArgs { x=1, y=2, rx=3, ry=4 }
          _parseProtoEllipseArgs(r.readBytes(), s);
        case 10: // ShapeStyle
          _parseShapeStyle(r.readBytes(), s);
        case 11: // Transform (proto3: omitted float fields default to 0.0)
          final List<double>? mat = _parseProtoTransform(r.readBytes());
          if (mat != null) s.transform = mat;
        default:
          r.skip(wire);
      }
    }
    return s;
  }

  void _parseShapeStyle(Uint8List bytes, _SvgaShape s) {
    final _ProtoReader r = _ProtoReader(bytes);
    while (r.hasMore) {
      final (int field, int wire) = r.readTag();
      switch (field) {
        case 1:
          s.fillColor = _parseRgbaColor(r.readBytes());
        case 2:
          s.strokeColor = _parseRgbaColor(r.readBytes());
        case 3:
          s.strokeWidth = r.readFloat();
        case 4:
          s.lineCap = CodecStrokeCap.values[r.readVarInt().clamp(0, 2)];
        case 5:
          s.lineJoin = CodecStrokeJoin.values[r.readVarInt().clamp(0, 2)];
        case 6:
          s.miterLimit = r.readFloat();
        case 7:
          s.lineDashI = r.readFloat();
        case 8:
          s.lineDashII = r.readFloat();
        case 9:
          s.lineDashOffset = r.readFloat();
        default:
          r.skip(wire);
      }
    }
  }

  int _parseRgbaColor(Uint8List bytes) {
    // Protobuf 3 default for omitted float fields (including alpha) is 0.0.
    double cr = 0, cg = 0, cb = 0, ca = 0;
    final _ProtoReader r = _ProtoReader(bytes);
    while (r.hasMore) {
      final (int f, int w) = r.readTag();
      switch (f) {
        case 1:
          cr = r.readFloat();
        case 2:
          cg = r.readFloat();
        case 3:
          cb = r.readFloat();
        case 4:
          ca = r.readFloat();
        default:
          r.skip(w);
      }
    }
    final int a = (ca * 255).round().clamp(0, 255);
    final int red = (cr * 255).round().clamp(0, 255);
    final int green = (cg * 255).round().clamp(0, 255);
    final int blue = (cb * 255).round().clamp(0, 255);
    return (a << 24) | (red << 16) | (green << 8) | blue;
  }
}

/// Helper builder that emits authentic, spec-compliant SVGA 2.0 zlib-compressed
/// protobuf binary streams (compatible with both [SvgaFrontend] and
/// `flutter_svga`).
final class SvgaBinaryWriter {
  /// Creates a [SvgaBinaryWriter].
  const SvgaBinaryWriter();

  /// Encodes a simple multi-sprite SVGA 2.0 binary file.
  static Uint8List encodeMovie({
    required double width,
    required double height,
    required int fps,
    required int frames,
    Map<String, Uint8List> images = const <String, Uint8List>{},
    required List<SvgaSpriteSpec> sprites,
  }) {
    final _ProtoWriter root = _ProtoWriter()..writeString(1, '2.0');

    final _ProtoWriter params = _ProtoWriter()
      ..writeFloat(1, width)
      ..writeFloat(2, height)
      ..writeVarInt(3, fps)
      ..writeVarInt(4, frames);
    root.writeBytes(2, params.takeBytes());

    for (final MapEntry<String, Uint8List> img in images.entries) {
      final _ProtoWriter mapEntry = _ProtoWriter()
        ..writeString(1, img.key)
        ..writeBytes(2, img.value);
      root.writeBytes(3, mapEntry.takeBytes());
    }

    for (final SvgaSpriteSpec sp in sprites) {
      root.writeBytes(4, _encodeSprite(sp));
    }

    return Uint8List.fromList(ZLibCodec().encode(root.takeBytes()));
  }

  static Uint8List _encodeSprite(SvgaSpriteSpec sp) {
    final _ProtoWriter spw = _ProtoWriter();
    if (sp.imageKey.isNotEmpty) spw.writeString(1, sp.imageKey);
    for (final SvgaFrameSpec fr in sp.frames) {
      spw.writeBytes(2, _encodeFrame(fr));
    }
    if (sp.matteKey.isNotEmpty) spw.writeString(3, sp.matteKey);
    return spw.takeBytes();
  }

  static Uint8List _encodeFrame(SvgaFrameSpec fr) {
    final _ProtoWriter fw = _ProtoWriter()..writeFloat(1, fr.alpha);
    final _ProtoWriter lw = _ProtoWriter()
      ..writeFloat(1, 0)
      ..writeFloat(2, 0)
      ..writeFloat(3, fr.width)
      ..writeFloat(4, fr.height);
    fw.writeBytes(2, lw.takeBytes());
    final _ProtoWriter tw = _ProtoWriter()
      ..writeFloat(1, fr.a)
      ..writeFloat(2, fr.b)
      ..writeFloat(3, fr.c)
      ..writeFloat(4, fr.d)
      ..writeFloat(5, fr.tx)
      ..writeFloat(6, fr.ty);
    fw.writeBytes(3, tw.takeBytes());
    if (fr.clipPath.isNotEmpty) fw.writeString(4, fr.clipPath);
    for (final SvgaShapeSpec sh in fr.shapes) {
      fw.writeBytes(5, _encodeShape(sh));
    }
    return fw.takeBytes();
  }

  static Uint8List _encodeShape(SvgaShapeSpec sh) {
    final _ProtoWriter shw = _ProtoWriter()..writeVarInt(1, sh.type);
    if (sh.type == 3) {
      // ShapeType.KEEP: inherit shapes from previous frame (no args/style)
      return shw.takeBytes();
    }
    switch (sh.type) {
      case 0:
        shw.writeBytes(
            2, (_ProtoWriter()..writeString(1, sh.pathD)).takeBytes());
      case 1:
        final _ProtoWriter args = _ProtoWriter()
          ..writeFloat(1, sh.x)
          ..writeFloat(2, sh.y)
          ..writeFloat(3, sh.w)
          ..writeFloat(4, sh.h)
          ..writeFloat(5, sh.cornerRadius);
        shw.writeBytes(3, args.takeBytes());
      case 2:
        final _ProtoWriter args = _ProtoWriter()
          ..writeFloat(1, sh.x)
          ..writeFloat(2, sh.y)
          ..writeFloat(3, sh.rx)
          ..writeFloat(4, sh.ry);
        shw.writeBytes(4, args.takeBytes());
    }
    shw.writeBytes(10, _encodeShapeStyle(sh));
    return shw.takeBytes();
  }

  static Uint8List _encodeShapeStyle(SvgaShapeSpec sh) {
    final _ProtoWriter style = _ProtoWriter();
    if (sh.fillArgb != null) {
      style.writeBytes(1, _encodeColor(sh.fillArgb!));
    }
    if (sh.strokeArgb != null) {
      style
        ..writeBytes(2, _encodeColor(sh.strokeArgb!))
        ..writeFloat(3, sh.strokeWidth);
      if (sh.lineCap != 0) style.writeVarInt(4, sh.lineCap);
      if (sh.lineJoin != 0) style.writeVarInt(5, sh.lineJoin);
      if (sh.lineDashI > 0) style.writeFloat(7, sh.lineDashI);
      if (sh.lineDashII > 0) style.writeFloat(8, sh.lineDashII);
      if (sh.lineDashIII != 0) style.writeFloat(9, sh.lineDashIII);
    }
    return style.takeBytes();
  }

  static Uint8List _encodeColor(int argb) {
    final double a = ((argb >>> 24) & 0xFF) / 255.0;
    final double r = ((argb >>> 16) & 0xFF) / 255.0;
    final double g = ((argb >>> 8) & 0xFF) / 255.0;
    final double b = (argb & 0xFF) / 255.0;
    return (_ProtoWriter()
          ..writeFloat(1, r)
          ..writeFloat(2, g)
          ..writeFloat(3, b)
          ..writeFloat(4, a))
        .takeBytes();
  }
}

/// Sprite descriptor for [SvgaBinaryWriter].
final class SvgaSpriteSpec {
  /// Creates a sprite specification.
  const SvgaSpriteSpec({
    this.imageKey = '',
    this.matteKey = '',
    required this.frames,
  });

  /// Image key or sprite identifier.
  final String imageKey;

  /// Optional matte source sprite key.
  final String matteKey;

  /// Per-frame states.
  final List<SvgaFrameSpec> frames;
}

/// Frame descriptor for [SvgaBinaryWriter].
final class SvgaFrameSpec {
  /// Creates a frame specification.
  const SvgaFrameSpec({
    this.alpha = 1.0,
    this.width = 100.0,
    this.height = 100.0,
    this.a = 1.0,
    this.b = 0.0,
    this.c = 0.0,
    this.d = 1.0,
    this.tx = 0.0,
    this.ty = 0.0,
    this.clipPath = '',
    this.shapes = const <SvgaShapeSpec>[],
  });

  /// Frame opacity.
  final double alpha;

  /// Layout width.
  final double width;

  /// Layout height.
  final double height;

  /// Affine matrix element `a`.
  final double a;

  /// Affine matrix element `b`.
  final double b;

  /// Affine matrix element `c`.
  final double c;

  /// Affine matrix element `d`.
  final double d;

  /// Affine translation `tx`.
  final double tx;

  /// Affine translation `ty`.
  final double ty;

  /// Optional SVG clip path.
  final String clipPath;

  /// Optional vector shapes drawn on this frame.
  final List<SvgaShapeSpec> shapes;
}

/// Shape descriptor for [SvgaBinaryWriter].
final class SvgaShapeSpec {
  /// Creates a shape specification (`type`: `0` path, `1` rect, `2` ellipse,
  /// `3` KEEP).
  const SvgaShapeSpec({
    required this.type,
    this.pathD = '',
    this.x = 0.0,
    this.y = 0.0,
    this.w = 0.0,
    this.h = 0.0,
    this.cornerRadius = 0.0,
    this.rx = 0.0,
    this.ry = 0.0,
    this.fillArgb,
    this.strokeArgb,
    this.strokeWidth = 2.0,
    this.lineCap = 0,
    this.lineJoin = 0,
    this.lineDashI = 0.0,
    this.lineDashII = 0.0,
    this.lineDashIII = 0.0,
  });

  /// SVGA shape type (`0` = path, `1` = rect, `2` = ellipse, `3` = KEEP).
  final int type;

  /// Stroke cap (`0` = butt, `1` = round, `2` = square).
  final int lineCap;

  /// Stroke join (`0` = miter, `1` = round, `2` = bevel).
  final int lineJoin;

  /// Dash segment length (`lineDashI`).
  final double lineDashI;

  /// Dash gap length (`lineDashII`).
  final double lineDashII;

  /// Dash phase offset (`lineDashIII`).
  final double lineDashIII;

  /// SVG path string.
  final String pathD;

  /// Rect X or ellipse CX.
  final double x;

  /// Rect Y or ellipse CY.
  final double y;

  /// Rect width.
  final double w;

  /// Rect height.
  final double h;

  /// Rect corner radius.
  final double cornerRadius;

  /// Ellipse radius X.
  final double rx;

  /// Ellipse radius Y.
  final double ry;

  /// Optional ARGB32 fill color.
  final int? fillArgb;

  /// Optional ARGB32 stroke color.
  final int? strokeArgb;

  /// Stroke width.
  final double strokeWidth;
}

final class _SvgaMovie {
  String version = '2.0';
  double viewBoxWidth = 0;
  double viewBoxHeight = 0;
  int fps = 20;
  int frames = 0;
  final Map<String, Uint8List> images = <String, Uint8List>{};
  final Set<String> audioKeys = <String>{};
  final List<_SvgaAudio> audios = <_SvgaAudio>[];
  final List<_SvgaSprite> sprites = <_SvgaSprite>[];

  double get effectiveWidth => viewBoxWidth > 0 ? viewBoxWidth : 500.0;
  double get effectiveHeight => viewBoxHeight > 0 ? viewBoxHeight : 500.0;
  double get effectiveFps => fps > 0 ? fps.toDouble() : 20.0;
  int get effectiveFrames => frames > 0 ? frames : 1;
}

final class _SvgaAudio {
  String audioKey = '';
  int startFrame = 0;
  int endFrame = 0;
  int startTime = 0;
  int totalTime = 0;
}

final class _SvgaSprite {
  String imageKey = '';
  String matteKey = '';
  final List<_SvgaFrame> frames = <_SvgaFrame>[];
}

final class _SvgaFrame {
  // Protobuf 3 default for omitted float field `alpha` is 0.0 (hidden frame).
  double alpha = 0.0;
  double layoutX = 0;
  double layoutY = 0;
  double layoutWidth = 0;
  double layoutHeight = 0;
  final List<double> transform = <double>[1, 0, 0, 1, 0, 0];
  String clipPath = '';
  final List<_SvgaShape> shapes = <_SvgaShape>[];
}

final class _SvgaShape {
  int type = 0;
  String pathD = '';
  double rectX = 0, rectY = 0, rectW = 0, rectH = 0, cornerRadius = 0;
  double ellipseX = 0, ellipseY = 0, ellipseRx = 0, ellipseRy = 0;
  int? fillColor;
  int? strokeColor;
  double strokeWidth = 0;
  CodecStrokeCap lineCap = CodecStrokeCap.butt;
  CodecStrokeJoin lineJoin = CodecStrokeJoin.miter;
  double miterLimit = 4.0;
  double lineDashI = 0.0;
  double lineDashII = 0.0;
  double lineDashOffset = 0.0;
  List<double>? transform;

  List<double> get lineDash => (lineDashI > 0.0 || lineDashII > 0.0)
      ? <double>[
          lineDashI < 1.0 ? 1.0 : lineDashI,
          lineDashII < 0.1 ? 0.1 : lineDashII,
        ]
      : const <double>[];

  List<double> get animatedLineDash =>
      lineDash.isEmpty ? const <double>[1e6, 0.0] : List<double>.of(lineDash);
}

final class _ProtoReader {
  _ProtoReader(this._bytes) : _data = ByteData.sublistView(_bytes);
  final Uint8List _bytes;
  final ByteData _data;
  int _pos = 0;

  bool get hasMore => _pos < _bytes.length;

  (int, int) readTag() {
    final int tag = readVarInt();
    final int field = tag >>> 3;
    final int wire = tag & 0x07;
    if (field <= 0) {
      throw const FormatException(
          'Invalid SVGA protobuf tag (field number 0).');
    }
    return (field, wire);
  }

  int readVarInt() {
    int result = 0;
    int shift = 0;
    while (_pos < _bytes.length) {
      if (shift >= 64) {
        throw const FormatException('SVGA protobuf varint overflow.');
      }
      final int b = _bytes[_pos++];
      result |= (b & 0x7F) << shift;
      if ((b & 0x80) == 0) return result;
      shift += 7;
    }
    throw const FormatException('Truncated SVGA protobuf varint.');
  }

  double readFloat() {
    if (_pos + 4 > _bytes.length) {
      throw const FormatException('Truncated SVGA protobuf float32.');
    }
    final double v = _data.getFloat32(_pos, Endian.little);
    _pos += 4;
    return v;
  }

  int _readCheckedLength(String kind) {
    final int len = readVarInt();
    if (len < 0 || len > _bytes.length - _pos) {
      throw FormatException(
        'Invalid SVGA protobuf $kind length: $len '
        '(remaining: ${_bytes.length - _pos}).',
      );
    }
    return len;
  }

  Uint8List readBytes() {
    final int len = _readCheckedLength('length-delimited field');
    final Uint8List slice = Uint8List.sublistView(_bytes, _pos, _pos + len);
    _pos += len;
    return slice;
  }

  String readString() => utf8.decode(readBytes(), allowMalformed: true);

  void skip(int wireType) {
    switch (wireType) {
      case 0:
        readVarInt();
      case 1:
        if (_pos + 8 > _bytes.length) {
          throw const FormatException('Truncated SVGA protobuf fixed64.');
        }
        _pos += 8;
      case 2:
        _pos += _readCheckedLength('skip');
      case 5:
        if (_pos + 4 > _bytes.length) {
          throw const FormatException('Truncated SVGA protobuf fixed32.');
        }
        _pos += 4;
      default:
        throw FormatException('Unknown SVGA protobuf wire type: $wireType');
    }
  }
}

final class _ProtoWriter {
  final BytesBuilder _buf = BytesBuilder();
  final ByteData _f32 = ByteData(4);

  void _writeVarIntRaw(int v) {
    int val = v;
    while (val >= 0x80) {
      _buf.addByte((val & 0x7F) | 0x80);
      val >>>= 7;
    }
    _buf.addByte(val & 0x7F);
  }

  void writeVarInt(int field, int v) {
    _writeVarIntRaw((field << 3) | 0);
    _writeVarIntRaw(v);
  }

  void writeFloat(int field, double v) {
    _writeVarIntRaw((field << 3) | 5);
    _f32.setFloat32(0, v, Endian.little);
    _buf.add(_f32.buffer.asUint8List());
  }

  void writeBytes(int field, Uint8List data) {
    _writeVarIntRaw((field << 3) | 2);
    _writeVarIntRaw(data.length);
    _buf.add(data);
  }

  void writeString(int field, String s) =>
      writeBytes(field, Uint8List.fromList(utf8.encode(s)));

  Uint8List takeBytes() => _buf.takeBytes();
}

const List<double> _kIdentity2x3 = <double>[1, 0, 0, 1, 0, 0];

final class _SpriteCompileInput {
  const _SpriteCompileInput({
    required this.spriteIndex,
    required this.sprite,
    required this.imgId,
    required this.hasBitmap,
    required this.perFrameShapes,
    required this.activeShapes,
    required this.spriteCutFrame,
    required this.movieFrames,
    required this.width,
    required this.height,
    required this.spriteParentId,
    required this.matteAttachedToGroup,
  });

  final int spriteIndex;
  final _SvgaSprite sprite;
  final int? imgId;
  final bool hasBitmap;
  final List<List<_SvgaShape>> perFrameShapes;
  final List<_SvgaShape> activeShapes;
  final List<bool> spriteCutFrame;
  final int movieFrames;
  final double width;
  final double height;
  final int spriteParentId;
  final bool matteAttachedToGroup;
}

final class _SpriteBuildContext {
  const _SpriteBuildContext({
    required this.input,
    required this.doc,
    required this.anim,
    required this.nodeId,
    required this.extraChildNodes,
    required this.layoutW,
    required this.layoutH,
    required this.bitmapLayoutMats,
    required this.bitmapLayoutNeedsTransform,
    required this.frameClips,
    required this.uniqueVisibleClips,
    required this.clipVaries,
  });

  final _SpriteCompileInput input;
  final IrDocument doc;
  final IrAnimation anim;
  final int nodeId;
  final List<IrNode> extraChildNodes;
  final double layoutW;
  final double layoutH;
  final List<List<double>> bitmapLayoutMats;
  final bool bitmapLayoutNeedsTransform;
  final List<String> frameClips;
  final Set<String> uniqueVisibleClips;
  final bool clipVaries;
}

final class _ShapeChangeFlags {
  const _ShapeChangeFlags({
    required this.pos,
    required this.sizeX,
    required this.sizeY,
    required this.cornerRadius,
    required this.dashOffset,
    required this.dashArray,
    required this.fill,
    required this.stroke,
    required this.strokeWidth,
    required this.path,
    required this.tf,
  });

  final bool pos;
  final bool sizeX;
  final bool sizeY;
  final bool cornerRadius;
  final bool dashOffset;
  final bool dashArray;
  final bool fill;
  final bool stroke;
  final bool strokeWidth;
  final bool path;
  final bool tf;
}

bool _affineMatricesDiffer(List<double>? a, List<double>? b) {
  final List<double> ma = a ?? _kIdentity2x3;
  final List<double> mb = b ?? _kIdentity2x3;
  for (int k = 0; k < 6; k++) {
    if ((ma[k] - mb[k]).abs() > 1e-4) return true;
  }
  return false;
}

double _shapePosX(_SvgaShape s) => s.type == 2 ? s.ellipseX : s.rectX;
double _shapePosY(_SvgaShape s) => s.type == 2 ? s.ellipseY : s.rectY;

bool _hasActiveStroke(_SvgaShape s) =>
    s.strokeColor != null && s.strokeWidth > 0;

bool _isFrameTeleport(
  _SvgaFrame f0,
  _SvgaFrame f1,
  double threshX,
  double threshY,
) {
  final double dTx = (f1.transform[4] - f0.transform[4]).abs();
  final double dTy = (f1.transform[5] - f0.transform[5]).abs();
  final double det0 =
      f0.transform[0] * f0.transform[3] - f0.transform[1] * f0.transform[2];
  final double det1 =
      f1.transform[0] * f1.transform[3] - f1.transform[1] * f1.transform[2];
  return dTx > threshX || dTy > threshY || det0 * det1 < 0.0;
}

Map<String, int> _registerMovieImages(
  IrDocument doc,
  _SvgaMovie movie,
  double width,
  double height,
) {
  final Map<String, int> imageIds = <String, int>{};
  for (final MapEntry<String, Uint8List> entry in movie.images.entries) {
    if (movie.audioKeys.contains(entry.key)) continue;
    final (CodecImageFormat imgFmt, int probedW, int probedH) =
        inspectEncodedImage(
      entry.value,
      fallbackWidth: width.round(),
      fallbackHeight: height.round(),
    );
    imageIds[entry.key] = doc.images.length;
    doc.images.add(
      IrImageAsset(
        format: imgFmt,
        width: probedW > 0 ? probedW : width.round(),
        height: probedH > 0 ? probedH : height.round(),
        bytes: entry.value,
        name: entry.key,
      ),
    );
  }
  return imageIds;
}

_SvgaAudio _parseAudioEntity(Uint8List bytes) {
  final _SvgaAudio audio = _SvgaAudio();
  final _ProtoReader r = _ProtoReader(bytes);
  while (r.hasMore) {
    final (int field, int wire) = r.readTag();
    switch (field) {
      case 1:
        audio.audioKey = r.readString();
      case 2:
        audio.startFrame = r.readVarInt();
      case 3:
        audio.endFrame = r.readVarInt();
      case 4:
        audio.startTime = r.readVarInt();
      case 5:
        audio.totalTime = r.readVarInt();
      default:
        r.skip(wire);
    }
  }
  return audio;
}

void _registerMovieAudio(
  IrDocument doc,
  _SvgaMovie movie,
  double totalFrames,
) {
  final Map<String, int> audioIdByKey = <String, int>{};
  for (final _SvgaAudio audio in movie.audios) {
    final int assetId = audioIdByKey.putIfAbsent(audio.audioKey, () {
      final Uint8List? raw = movie.images[audio.audioKey];
      final Uint8List? payload = (raw != null && raw.isNotEmpty) ? raw : null;
      final CodecAudioFormat fmt = probeAudioFormat(
        payload ?? Uint8List(0),
        nameHint: audio.audioKey,
      );
      final int id = doc.audioAssets.length;
      doc.audioAssets.add(
        IrAudioAsset(
          format: fmt,
          bytes: payload,
          name: audio.audioKey,
          durationMs: audio.totalTime > 0 ? audio.totalTime : 0,
        ),
      );
      return id;
    });
    final double startFrame = audio.startFrame.toDouble();
    final double endFrame = audio.endFrame > audio.startFrame
        ? audio.endFrame.toDouble()
        : totalFrames;
    doc.audioCues.add(
      IrAudioCue(
        assetId: assetId,
        kind: AudioCueKind.ranged,
        compositionIndex: 0,
        animationIndex: 0,
        startFrame: startFrame,
        endFrame: endFrame,
        clipOffsetMs: audio.startTime > 0 ? audio.startTime : 0,
      ),
    );
  }
}

List<bool> _computeGlobalCutFrames(
  _SvgaMovie movie,
  int movieFrames,
  ({double threshX, double threshY}) thresh,
) {
  final List<int> counts = List<int>.filled(movieFrames, 0);
  for (final _SvgaSprite sp in movie.sprites) {
    final int nf = sp.frames.length;
    for (int fi = 0; fi + 1 < nf && fi < movieFrames; fi++) {
      final _SvgaFrame f0 = sp.frames[fi];
      final _SvgaFrame f1 = sp.frames[fi + 1];
      if (f0.alpha <= 1e-4 || f1.alpha <= 1e-4) continue;
      if (_isFrameTeleport(f0, f1, thresh.threshX, thresh.threshY)) {
        counts[fi]++;
      }
    }
  }
  return List<bool>.generate(movieFrames, (int fi) => counts[fi] >= 3);
}

List<bool> _computeSpriteCutFrames(
  _SvgaSprite sprite,
  List<List<_SvgaShape>> perFrameShapes,
  ({int movieFrames, List<bool> globalCut, double threshX, double threshY}) cfg,
) {
  final int nf = sprite.frames.length;
  final List<bool> cutFrame = List<bool>.filled(nf, false);
  for (int fi = 0; fi + 1 < nf; fi++) {
    if (fi < cfg.movieFrames && cfg.globalCut[fi]) {
      cutFrame[fi] = true;
      continue;
    }
    final _SvgaFrame f0 = sprite.frames[fi];
    final _SvgaFrame f1 = sprite.frames[fi + 1];
    final bool v0 = f0.alpha > 1e-4;
    final bool v1 = f1.alpha > 1e-4;
    if (v0 != v1) {
      cutFrame[fi] = true;
      continue;
    }
    if (!v0) continue;
    final bool shapeTopologyChanged = perFrameShapes[fi].isNotEmpty &&
        perFrameShapes[fi + 1].isNotEmpty &&
        SvgaFrontend._shapesTopologySignature(perFrameShapes[fi]) !=
            SvgaFrontend._shapesTopologySignature(perFrameShapes[fi + 1]);
    if (f0.clipPath != f1.clipPath ||
        shapeTopologyChanged ||
        _isFrameTeleport(f0, f1, cfg.threshX, cfg.threshY)) {
      cutFrame[fi] = true;
    }
  }
  return cutFrame;
}

({List<List<_SvgaShape>> perFrame, List<_SvgaShape> activeShapes})
    _resolvePerFrameShapes(_SvgaSprite sprite) {
  final List<List<_SvgaShape>> perFrame = <List<_SvgaShape>>[];
  List<_SvgaShape> lastNonKeep = const <_SvgaShape>[];
  List<_SvgaShape> firstActive = const <_SvgaShape>[];
  for (final _SvgaFrame fr in sprite.frames) {
    if (fr.shapes.isEmpty) {
      perFrame.add(const <_SvgaShape>[]);
      continue;
    }
    final bool hasKeep = fr.shapes.any((_SvgaShape s) => s.type == 3);
    final List<_SvgaShape> nonKeep =
        fr.shapes.where((_SvgaShape s) => s.type != 3).toList();
    final List<_SvgaShape> resolved;
    if (hasKeep && nonKeep.isNotEmpty) {
      resolved = <_SvgaShape>[...lastNonKeep, ...nonKeep];
      lastNonKeep = resolved;
    } else if (!hasKeep && nonKeep.isNotEmpty) {
      resolved = nonKeep;
      lastNonKeep = nonKeep;
    } else {
      resolved = lastNonKeep;
    }
    perFrame.add(resolved);
    if (firstActive.isEmpty && resolved.isNotEmpty) firstActive = resolved;
  }
  return (perFrame: perFrame, activeShapes: firstActive);
}

bool _nextRenderableSpriteSharesMatte(List<_SvgaSprite> sprites, int si) {
  final String matteKey = sprites[si].matteKey;
  for (int nj = si + 1; nj < sprites.length; nj++) {
    final _SvgaSprite nextSp = sprites[nj];
    if (nextSp.frames.isEmpty) continue;
    final bool nextHasContent = nextSp.imageKey.isNotEmpty ||
        nextSp.frames.any((_SvgaFrame f) => f.shapes.isNotEmpty);
    if (!nextHasContent) continue;
    return nextSp.matteKey == matteKey;
  }
  return false;
}

({int parentId, bool attachedToGroup, ({String? key, int id}) nextGroup})
    _resolveSpriteMatteGroup(
  List<_SvgaSprite> sprites,
  int si,
  ({
    IrComposition comp,
    List<(IrNode, String)> pendingMattes,
    ({String? key, int id}) activeGroup,
  }) state,
) {
  final String matteKey = sprites[si].matteKey;
  if (matteKey.isEmpty) {
    return (
      parentId: -1,
      attachedToGroup: false,
      nextGroup: (key: null, id: -1)
    );
  }
  if (state.activeGroup.key == matteKey && state.activeGroup.id >= 0) {
    return (
      parentId: state.activeGroup.id,
      attachedToGroup: true,
      nextGroup: state.activeGroup,
    );
  }
  if (!_nextRenderableSpriteSharesMatte(sprites, si)) {
    return (
      parentId: -1,
      attachedToGroup: false,
      nextGroup: (key: null, id: -1)
    );
  }
  final int grpId = state.comp.nodes.length;
  final IrNode grpNode = IrNode(
    id: grpId,
    kind: NodeKind.group,
    parentId: -1,
    name: 'matte_group_$matteKey',
  );
  state.comp.nodes.add(grpNode);
  state.pendingMattes.add((grpNode, matteKey));
  return (
    parentId: grpId,
    attachedToGroup: true,
    nextGroup: (key: matteKey, id: grpId),
  );
}

(double, double) _firstPositiveLayoutBounds(
  _SvgaSprite sprite,
  double defaultW,
  double defaultH,
) {
  for (final _SvgaFrame fr in sprite.frames) {
    if (fr.layoutWidth > 0 && fr.layoutHeight > 0) {
      return (fr.layoutWidth, fr.layoutHeight);
    }
  }
  return (defaultW, defaultH);
}

({List<List<double>> mats, bool needsTransform}) _computeBitmapLayoutMats(
  _SvgaSprite sprite,
  double layoutW,
  double layoutH,
) {
  bool needsTransform = false;
  final List<List<double>> mats = <List<double>>[];
  for (final _SvgaFrame fr in sprite.frames) {
    final double fw = fr.layoutWidth > 0 ? fr.layoutWidth : layoutW;
    final double fh = fr.layoutHeight > 0 ? fr.layoutHeight : layoutH;
    final double sx = layoutW > 1e-4 ? fw / layoutW : 1.0;
    final double sy = layoutH > 1e-4 ? fh / layoutH : 1.0;
    final double lx = fr.layoutX;
    final double ly = fr.layoutY;
    if ((sx - 1.0).abs() > 1e-4 ||
        (sy - 1.0).abs() > 1e-4 ||
        lx.abs() > 1e-4 ||
        ly.abs() > 1e-4) {
      needsTransform = true;
    }
    mats.add(<double>[sx, 0.0, 0.0, sy, lx, ly]);
  }
  return (mats: mats, needsTransform: needsTransform);
}

({List<String> frameSigs, bool varies}) _computeShapeTopology(
  List<List<_SvgaShape>> perFrameShapes,
  List<_SvgaShape> activeShapes,
) {
  final List<String> frameSigs = List<String>.generate(
    perFrameShapes.length,
    (int fi) => SvgaFrontend._shapesTopologySignature(perFrameShapes[fi]),
  );
  final String baseSig = SvgaFrontend._shapesTopologySignature(activeShapes);
  bool varies = false;
  for (int fi = 0; fi < frameSigs.length; fi++) {
    if (perFrameShapes[fi].isNotEmpty && frameSigs[fi] != baseSig) {
      varies = true;
      break;
    }
  }
  return (frameSigs: frameSigs, varies: varies);
}

bool _anyShapeCountOrTransformVaries(
  List<_SvgaShape> activeShapes,
  List<List<_SvgaShape>> perFrameShapes,
) {
  for (final List<_SvgaShape> fShapes in perFrameShapes) {
    if (fShapes.isNotEmpty && fShapes.length != activeShapes.length) {
      return true;
    }
  }
  for (int shi = 0; shi < activeShapes.length; shi++) {
    final _SvgaShape baseSh = activeShapes[shi];
    final double bx = _shapePosX(baseSh);
    final double by = _shapePosY(baseSh);
    for (final List<_SvgaShape> fShapes in perFrameShapes) {
      if (shi >= fShapes.length) continue;
      final _SvgaShape fs = fShapes[shi];
      if ((_shapePosX(fs) - bx).abs() > 1e-4 ||
          (_shapePosY(fs) - by).abs() > 1e-4 ||
          _affineMatricesDiffer(fs.transform, baseSh.transform)) {
        return true;
      }
    }
  }
  return false;
}

IrMask? _addClipMask(IrDocument doc, String clipD) {
  if (clipD.isEmpty) return null;
  final (List<int> cv, List<double> cc) = parseSvgPathData(clipD);
  if (cv.isEmpty) return null;
  final int cgid = doc.geometries.length;
  doc.geometries.add(
    IrGeometry(kind: GeometryKind.staticPath, verbs: cv, coordinates: cc),
  );
  return IrMask(geometryId: cgid, mode: MaskMode.intersect);
}

void _appendVisibilityTrack(
  IrAnimation anim,
  int targetId,
  List<bool> visiblePerFrame,
) {
  final List<IrKeyframe> visKfs = <IrKeyframe>[];
  bool? prevVis;
  for (int fi = 0; fi < visiblePerFrame.length; fi++) {
    final bool vis = visiblePerFrame[fi];
    if (prevVis == null || vis != prevVis) {
      visKfs.add(
        IrKeyframe(
          frame: fi.toDouble(),
          valueType: KeyframeValueType.boolVal,
          interpolation: InterpolationMode.hold,
          boolValue: vis,
        ),
      );
      prevVis = vis;
    }
  }
  if (visKfs.length > 1) {
    anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.node,
        targetId: targetId,
        property: AnimatedProperty.visible,
        valueType: KeyframeValueType.boolVal,
        keyframes: visKfs,
      ),
    );
  }
}

List<List<double>> _sanitizeSpriteTransforms(
  _SvgaSprite sprite,
  List<List<double>> bitmapLayoutMats, {
  required bool applyLayoutOnRootTransform,
}) {
  final int nFrames = sprite.frames.length;
  final List<List<double>> clean =
      List<List<double>>.generate(nFrames, (int i) {
    final List<double> a = sprite.frames[i].transform;
    if (!applyLayoutOnRootTransform) return List<double>.of(a);
    final List<double> b = bitmapLayoutMats[i];
    return <double>[
      a[0] * b[0] + a[2] * b[1],
      a[1] * b[0] + a[3] * b[1],
      a[0] * b[2] + a[2] * b[3],
      a[1] * b[2] + a[3] * b[3],
      a[0] * b[4] + a[2] * b[5] + a[4],
      a[1] * b[4] + a[3] * b[5] + a[5],
    ];
  });
  final int firstVisible =
      sprite.frames.indexWhere((_SvgaFrame f) => f.alpha > 1e-4);
  if (firstVisible < 0) return clean;
  for (int fi = 0; fi < firstVisible; fi++) {
    clean[fi] = List<double>.of(clean[firstVisible]);
  }
  List<double> lastVisTf = clean[firstVisible];
  for (int fi = firstVisible + 1; fi < nFrames; fi++) {
    if (sprite.frames[fi].alpha > 1e-4) {
      lastVisTf = clean[fi];
    } else {
      clean[fi] = List<double>.of(lastVisTf);
    }
  }
  return clean;
}

void _attachSpriteRootTracks(
  IrAnimation anim,
  int nodeId,
  ({
    _SvgaSprite sprite,
    List<List<double>> cleanTransforms,
    List<bool> spriteCutFrame,
    int movieFrames,
  }) ctx,
) {
  final int nFrames = ctx.sprite.frames.length;
  if (nFrames <= 1) return;
  final List<bool> isCut = List<bool>.generate(
    nFrames,
    (int fi) =>
        ctx.sprite.frames[fi].alpha <= 1e-4 ||
        (fi < ctx.movieFrames && ctx.spriteCutFrame[fi]),
  );
  _addScalarTrack(
    anim,
    (
      kind: TrackTargetKind.node,
      targetId: nodeId,
      prop: AnimatedProperty.opacity,
    ),
    <double>[for (final _SvgaFrame fr in ctx.sprite.frames) fr.alpha],
    isCut,
  );
  _addFloatListTrack(
    anim,
    (
      kind: TrackTargetKind.node,
      targetId: nodeId,
      prop: AnimatedProperty.affineMatrix,
    ),
    <List<double>>[
      for (final List<double> m in ctx.cleanTransforms) List<double>.of(m),
    ],
    isCut,
  );
}

InterpolationMode _interpModeFor(List<bool>? cutFrames, int fi) =>
    (cutFrames != null && fi < cutFrames.length && cutFrames[fi])
        ? InterpolationMode.hold
        : InterpolationMode.linear;

void _addScalarTrack(
  IrAnimation anim,
  ({TrackTargetKind kind, int targetId, AnimatedProperty prop}) target,
  List<double> values,
  List<bool>? cutFrames,
) {
  anim.tracks.add(
    IrTrack(
      targetKind: target.kind,
      targetId: target.targetId,
      property: target.prop,
      valueType: KeyframeValueType.scalar,
      keyframes: <IrKeyframe>[
        for (int fi = 0; fi < values.length; fi++)
          IrKeyframe(
            frame: fi.toDouble(),
            valueType: KeyframeValueType.scalar,
            interpolation: _interpModeFor(cutFrames, fi),
            scalarValue: values[fi],
          ),
      ],
    ),
  );
}

void _addColorTrack(
  IrAnimation anim,
  int paintId,
  List<int> colors,
  List<bool>? cutFrames,
) {
  anim.tracks.add(
    IrTrack(
      targetKind: TrackTargetKind.paint,
      targetId: paintId,
      property: AnimatedProperty.color,
      valueType: KeyframeValueType.color,
      keyframes: <IrKeyframe>[
        for (int fi = 0; fi < colors.length; fi++)
          IrKeyframe(
            frame: fi.toDouble(),
            valueType: KeyframeValueType.color,
            interpolation: _interpModeFor(cutFrames, fi),
            colorValue: colors[fi],
          ),
      ],
    ),
  );
}

void _addFloatListTrack(
  IrAnimation anim,
  ({TrackTargetKind kind, int targetId, AnimatedProperty prop}) target,
  List<List<double>> values,
  List<bool>? cutFrames,
) {
  anim.tracks.add(
    IrTrack(
      targetKind: target.kind,
      targetId: target.targetId,
      property: target.prop,
      valueType: KeyframeValueType.floatList,
      keyframes: <IrKeyframe>[
        for (int fi = 0; fi < values.length; fi++)
          IrKeyframe(
            frame: fi.toDouble(),
            valueType: KeyframeValueType.floatList,
            interpolation: _interpModeFor(cutFrames, fi),
            floatListValue: values[fi],
          ),
      ],
    ),
  );
}

const int _kChgPos = 1 << 0;
const int _kChgSizeX = 1 << 1;
const int _kChgSizeY = 1 << 2;
const int _kChgCornerRadius = 1 << 3;
const int _kChgDashOffset = 1 << 4;
const int _kChgDashArray = 1 << 5;
const int _kChgFill = 1 << 6;
const int _kChgStroke = 1 << 7;
const int _kChgStrokeWidth = 1 << 8;
const int _kChgPath = 1 << 9;
const int _kChgTf = 1 << 10;

int _bitIf(bool cond, int bit) => cond ? bit : 0;

bool _diffGt1e4(double a, double b) => (a - b).abs() > 1e-4;

_ShapeChangeFlags _detectShapeChanges(
  _SvgaShape base,
  int shi,
  List<List<_SvgaShape>> perFrameShapes,
) {
  int flags = 0;

  for (final List<_SvgaShape> fShapes in perFrameShapes) {
    if (shi >= fShapes.length) continue;
    final _SvgaShape fs = fShapes[shi];
    flags |= _bitIf(
      _diffGt1e4(_shapePosX(fs), _shapePosX(base)) ||
          _diffGt1e4(_shapePosY(fs), _shapePosY(base)),
      _kChgPos,
    );
    if (base.type == 1 && fs.type == 1) {
      flags |= _bitIf(_diffGt1e4(fs.rectW, base.rectW), _kChgSizeX);
      flags |= _bitIf(_diffGt1e4(fs.rectH, base.rectH), _kChgSizeY);
      flags |= _bitIf(
        _diffGt1e4(fs.cornerRadius, base.cornerRadius),
        _kChgCornerRadius,
      );
    } else if (base.type == 2 && fs.type == 2) {
      flags |= _bitIf(_diffGt1e4(fs.ellipseRx, base.ellipseRx), _kChgSizeX);
      flags |= _bitIf(_diffGt1e4(fs.ellipseRy, base.ellipseRy), _kChgSizeY);
    }
    flags |= _bitIf(
      _diffGt1e4(fs.lineDashOffset, base.lineDashOffset),
      _kChgDashOffset,
    );
    flags |= _bitIf(
      _diffGt1e4(fs.lineDashI, base.lineDashI) ||
          _diffGt1e4(fs.lineDashII, base.lineDashII),
      _kChgDashArray,
    );
    flags |= _bitIf(fs.fillColor != base.fillColor, _kChgFill);
    flags |= _bitIf(fs.strokeColor != base.strokeColor, _kChgStroke);
    flags |= _bitIf(
      _diffGt1e4(fs.strokeWidth, base.strokeWidth),
      _kChgStrokeWidth,
    );
    flags |= _bitIf(
      base.type == 0 && fs.type == 0 && fs.pathD != base.pathD,
      _kChgPath,
    );
    flags |=
        _bitIf(_affineMatricesDiffer(fs.transform, base.transform), _kChgTf);
  }

  return _ShapeChangeFlags(
    pos: (flags & _kChgPos) != 0,
    sizeX: (flags & _kChgSizeX) != 0,
    sizeY: (flags & _kChgSizeY) != 0,
    cornerRadius: (flags & _kChgCornerRadius) != 0,
    dashOffset: (flags & _kChgDashOffset) != 0,
    dashArray: (flags & _kChgDashArray) != 0,
    fill: (flags & _kChgFill) != 0,
    stroke: (flags & _kChgStroke) != 0,
    strokeWidth: (flags & _kChgStrokeWidth) != 0,
    path: (flags & _kChgPath) != 0,
    tf: (flags & _kChgTf) != 0,
  );
}

void _attachShapeNodeTracks(
  IrAnimation anim,
  ({int nodeId, _SvgaShape base, _ShapeChangeFlags changes}) spec,
  ({List<_SvgaShape> frames, List<bool>? cutFrames}) data,
) {
  if (spec.changes.pos) {
    final double bx = _shapePosX(spec.base);
    final double by = _shapePosY(spec.base);
    anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.node,
        targetId: spec.nodeId,
        property: AnimatedProperty.position,
        valueType: KeyframeValueType.vec2,
        keyframes: <IrKeyframe>[
          for (int fi = 0; fi < data.frames.length; fi++)
            IrKeyframe(
              frame: fi.toDouble(),
              valueType: KeyframeValueType.vec2,
              interpolation: _interpModeFor(data.cutFrames, fi),
              vec2X: _shapePosX(data.frames[fi]) - bx,
              vec2Y: _shapePosY(data.frames[fi]) - by,
            ),
        ],
      ),
    );
  }
  if (spec.changes.tf) {
    _addFloatListTrack(
      anim,
      (
        kind: TrackTargetKind.node,
        targetId: spec.nodeId,
        prop: AnimatedProperty.affineMatrix,
      ),
      data.frames
          .map(
              (_SvgaShape fs) => List<double>.of(fs.transform ?? _kIdentity2x3))
          .toList(),
      data.cutFrames,
    );
  }
}

void _attachParametricGeomTracks(
  IrAnimation anim,
  IrGeometry geom,
  ({int geomId, _SvgaShape base, _ShapeChangeFlags changes}) spec,
  ({List<_SvgaShape> frames, List<bool>? cutFrames}) data,
) {
  final bool isRect = spec.base.type == 1;
  if (!isRect && spec.base.type != 2) return;
  if (geom.kind != GeometryKind.rect && geom.kind != GeometryKind.ellipse) {
    return;
  }
  if (spec.changes.sizeX) {
    _addScalarTrack(
      anim,
      (
        kind: TrackTargetKind.geometry,
        targetId: spec.geomId,
        prop: AnimatedProperty.sizeX,
      ),
      data.frames
          .map((_SvgaShape fs) => isRect ? fs.rectW : fs.ellipseRx)
          .toList(),
      data.cutFrames,
    );
  }
  if (spec.changes.sizeY) {
    _addScalarTrack(
      anim,
      (
        kind: TrackTargetKind.geometry,
        targetId: spec.geomId,
        prop: AnimatedProperty.sizeY,
      ),
      data.frames
          .map((_SvgaShape fs) => isRect ? fs.rectH : fs.ellipseRy)
          .toList(),
      data.cutFrames,
    );
  }
  if (spec.changes.cornerRadius && geom.kind == GeometryKind.rect) {
    _addScalarTrack(
      anim,
      (
        kind: TrackTargetKind.geometry,
        targetId: spec.geomId,
        prop: AnimatedProperty.cornerRadius,
      ),
      data.frames.map((_SvgaShape fs) => fs.cornerRadius).toList(),
      data.cutFrames,
    );
  }
}

void _attachMorphPathTrack(
  IrDocument doc,
  IrAnimation anim,
  ({int geomId, bool bakedShapeTransform}) spec,
  ({List<_SvgaShape> frames, List<bool>? cutFrames}) data,
) {
  final IrGeometry baseGeom = doc.geometries[spec.geomId];
  final List<List<double>> frameCoords = <List<double>>[];
  for (final _SvgaShape fs in data.frames) {
    if (fs.pathD.isEmpty) {
      frameCoords.add(baseGeom.coordinates);
      continue;
    }
    final (List<int> v, List<double> c) = parseSvgPathData(fs.pathD);
    if (!_verbsMatch(v, baseGeom.verbs) ||
        c.length != baseGeom.coordinates.length) {
      return;
    }
    if (spec.bakedShapeTransform && fs.transform != null) {
      final List<double> m = fs.transform!;
      final Affine2D mat = Affine2D(m[0], m[1], m[2], m[3], m[4], m[5]);
      if (!mat.isIdentity) mat.applyToCoordinates(c);
    }
    frameCoords.add(c);
  }
  doc.geometries[spec.geomId] = IrGeometry(
    kind: GeometryKind.morphPath,
    fillRule: baseGeom.fillRule,
    verbs: baseGeom.verbs,
    coordinates: baseGeom.coordinates,
  );
  _addFloatListTrack(
    anim,
    (
      kind: TrackTargetKind.geometry,
      targetId: spec.geomId,
      prop: AnimatedProperty.pathVertices,
    ),
    frameCoords,
    data.cutFrames,
  );
}

bool _verbsMatch(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

void _attachShapePaintTracks(
  IrAnimation anim,
  ({int? fillPid, int? strokePid, _ShapeChangeFlags changes}) spec,
  ({List<_SvgaShape> frames, List<bool>? cutFrames}) data,
) {
  final int? fillPid = spec.fillPid;
  if (spec.changes.fill && fillPid != null) {
    _addColorTrack(
      anim,
      fillPid,
      data.frames.map((_SvgaShape fs) => fs.fillColor ?? 0x00000000).toList(),
      data.cutFrames,
    );
  }
  final int? strokePid = spec.strokePid;
  if (strokePid == null) return;
  if (spec.changes.stroke) {
    _addColorTrack(
      anim,
      strokePid,
      data.frames.map((_SvgaShape fs) => fs.strokeColor ?? 0x00000000).toList(),
      data.cutFrames,
    );
  }
  if (spec.changes.strokeWidth) {
    _addScalarTrack(
      anim,
      (
        kind: TrackTargetKind.paint,
        targetId: strokePid,
        prop: AnimatedProperty.strokeWidth,
      ),
      data.frames.map((_SvgaShape fs) => fs.strokeWidth).toList(),
      data.cutFrames,
    );
  }
  if (spec.changes.dashOffset) {
    _addScalarTrack(
      anim,
      (
        kind: TrackTargetKind.paint,
        targetId: strokePid,
        prop: AnimatedProperty.dashOffset,
      ),
      data.frames.map((_SvgaShape fs) => -fs.lineDashOffset).toList(),
      data.cutFrames,
    );
  }
  if (spec.changes.dashArray) {
    _addFloatListTrack(
      anim,
      (
        kind: TrackTargetKind.paint,
        targetId: strokePid,
        prop: AnimatedProperty.dashArray,
      ),
      data.frames.map((_SvgaShape fs) => fs.animatedLineDash).toList(),
      data.cutFrames,
    );
  }
}

({bool hasAnyFill, _SvgaShape? firstStrokeShape}) _scanLatePaintPresence(
  _SvgaShape base,
  int shi,
  List<List<_SvgaShape>> perFrameShapes,
) {
  bool hasAnyFill = base.fillColor != null;
  _SvgaShape? firstStrokeShape = _hasActiveStroke(base) ? base : null;
  if (hasAnyFill && firstStrokeShape != null) {
    return (hasAnyFill: true, firstStrokeShape: firstStrokeShape);
  }
  for (final List<_SvgaShape> fShapes in perFrameShapes) {
    if (shi >= fShapes.length) continue;
    final _SvgaShape fs = fShapes[shi];
    if (!hasAnyFill && fs.fillColor != null) hasAnyFill = true;
    if (firstStrokeShape == null && _hasActiveStroke(fs)) {
      firstStrokeShape = fs;
    }
    if (hasAnyFill && firstStrokeShape != null) break;
  }
  return (hasAnyFill: hasAnyFill, firstStrokeShape: firstStrokeShape);
}

// --- SVGA 1.x ZIP / JSON helpers ---

double _jNum(Object? v, [double fallback = 0.0]) =>
    v is num ? v.toDouble() : fallback;

int _jInt(Object? v, [int fallback = 0]) => v is num ? v.round() : fallback;

int? _jColor(Object? v) {
  if (v is! List<Object?> || v.length < 3) return null;
  final int r = (_jNum(v[0]) * 255.0).round().clamp(0, 255);
  final int g = (_jNum(v[1]) * 255.0).round().clamp(0, 255);
  final int b = (_jNum(v[2]) * 255.0).round().clamp(0, 255);
  final int a =
      (v.length >= 4 ? _jNum(v[3], 1.0) * 255.0 : 255.0).round().clamp(0, 255);
  return (a << 24) | (r << 16) | (g << 8) | b;
}

List<double>? _jTransform(Object? raw) {
  if (raw is! Map<String, Object?>) return null;
  return <double>[
    _jNum(raw['a'], 1.0),
    _jNum(raw['b'], 0.0),
    _jNum(raw['c'], 0.0),
    _jNum(raw['d'], 1.0),
    _jNum(raw['tx'], 0.0),
    _jNum(raw['ty'], 0.0),
  ];
}

({Map<String, Object?> root, Map<String, Uint8List> filesByName})
    _extractSvga1xArchive(Uint8List zipBytes) {
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(zipBytes);
  } catch (e) {
    throw FormatException('Invalid SVGA 1.x ZIP archive: $e');
  }
  ArchiveFile? specFile;
  final Map<String, Uint8List> filesByName = <String, Uint8List>{};
  for (final ArchiveFile f in archive.files) {
    if (!f.isFile) continue;
    final String name = f.name.replaceAll('\\', '/');
    final int slash = name.lastIndexOf('/');
    final String base = slash >= 0 ? name.substring(slash + 1) : name;
    if (base == 'movie.spec') {
      specFile = f;
    } else {
      final Uint8List data = Uint8List.fromList(f.content as List<int>);
      filesByName[name] = data;
      filesByName.putIfAbsent(base, () => data);
    }
  }
  if (specFile == null) {
    throw const FormatException(
      'SVGA 1.x ZIP archive is missing required movie.spec entry.',
    );
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(specFile.content as List<int>));
  } catch (e) {
    throw FormatException('Malformed SVGA 1.x movie.spec JSON: $e');
  }
  if (decoded is! Map<String, Object?>) {
    throw const FormatException(
      'SVGA 1.x movie.spec root must be a JSON object.',
    );
  }
  return (root: decoded, filesByName: filesByName);
}

void _populateSvga1xImages(
  Object? imagesObj,
  Map<String, Uint8List> filesByName,
  Map<String, Uint8List> outImages,
) {
  if (imagesObj is! Map<String, Object?>) return;
  for (final MapEntry<String, Object?> e in imagesObj.entries) {
    final String ref = e.value?.toString() ?? '';
    if (ref.isEmpty) continue;
    final Uint8List? bytes = filesByName['$ref.png'] ??
        filesByName[ref] ??
        filesByName['$ref.jpg'] ??
        filesByName['$ref.jpeg'];
    if (bytes != null) outImages[e.key] = bytes;
  }
}

_SvgaSprite _parseSvga1xSprite(Map<String, Object?> sRaw) {
  final _SvgaSprite sprite = _SvgaSprite()
    ..imageKey = (sRaw['imageKey'] ?? '').toString()
    ..matteKey = (sRaw['matteKey'] ?? '').toString();
  final Object? framesRaw = sRaw['frames'];
  if (framesRaw is List<Object?>) {
    for (final Object? fRaw in framesRaw) {
      sprite.frames.add(_parseSvga1xFrame(fRaw));
    }
  }
  return sprite;
}

_SvgaFrame _parseSvga1xFrame(Object? fRaw) {
  final _SvgaFrame frame = _SvgaFrame();
  if (fRaw is! Map<String, Object?>) return frame;
  frame.alpha = _jNum(fRaw['alpha'], 0.0);
  frame.clipPath = (fRaw['clipPath'] ?? '').toString();
  final Object? lay = fRaw['layout'];
  if (lay is Map<String, Object?>) {
    frame.layoutX = _jNum(lay['x']);
    frame.layoutY = _jNum(lay['y']);
    frame.layoutWidth = _jNum(lay['width']);
    frame.layoutHeight = _jNum(lay['height']);
  }
  final List<double>? tr = _jTransform(fRaw['transform']);
  if (tr != null) frame.transform.setAll(0, tr);
  final Object? shapesRaw = fRaw['shapes'];
  if (shapesRaw is List<Object?>) {
    for (final Object? shRaw in shapesRaw) {
      if (shRaw is Map<String, Object?>) {
        frame.shapes.add(_parseSvga1xShape(shRaw));
      }
    }
  }
  return frame;
}

_SvgaShape _parseSvga1xShape(Map<String, Object?> shRaw) {
  final _SvgaShape sh = _SvgaShape();
  final String typeStr = (shRaw['type'] ?? 'shape').toString().toLowerCase();
  sh.type = switch (typeStr) {
    'rect' => 1,
    'ellipse' => 2,
    'keep' => 3,
    _ => 0,
  };
  final Object? args = shRaw['args'];
  if (args is Map<String, Object?>) {
    switch (sh.type) {
      case 0:
        sh.pathD = (args['d'] ?? '').toString();
      case 1:
        sh.rectX = _jNum(args['x']);
        sh.rectY = _jNum(args['y']);
        sh.rectW = _jNum(args['width']);
        sh.rectH = _jNum(args['height']);
        sh.cornerRadius = _jNum(args['cornerRadius']);
      case 2:
        sh.ellipseX = _jNum(args['x']);
        sh.ellipseY = _jNum(args['y']);
        sh.ellipseRx = _jNum(args['radiusX']);
        sh.ellipseRy = _jNum(args['radiusY']);
    }
  }
  final Object? styles = shRaw['styles'];
  if (styles is Map<String, Object?>) {
    _parseSvga1xShapeStyle(styles, sh);
  }
  sh.transform = _jTransform(shRaw['transform']);
  return sh;
}

void _parseSvga1xShapeStyle(Map<String, Object?> styles, _SvgaShape sh) {
  sh.fillColor = _jColor(styles['fill']);
  sh.strokeColor = _jColor(styles['stroke']);
  sh.strokeWidth = _jNum(styles['strokeWidth']);
  sh.miterLimit = _jNum(styles['miterLimit'], 4.0);
  sh.lineCap = switch ((styles['lineCap'] ?? '').toString().toLowerCase()) {
    'round' => CodecStrokeCap.round,
    'square' => CodecStrokeCap.square,
    _ => CodecStrokeCap.butt,
  };
  sh.lineJoin = switch ((styles['lineJoin'] ?? '').toString().toLowerCase()) {
    'round' => CodecStrokeJoin.round,
    'bevel' => CodecStrokeJoin.bevel,
    _ => CodecStrokeJoin.miter,
  };
  final Object? dash = styles['lineDash'];
  if (dash is List<Object?> && dash.isNotEmpty) {
    sh.lineDashI = _jNum(dash[0]);
    if (dash.length >= 2) sh.lineDashII = _jNum(dash[1]);
    if (dash.length >= 3) sh.lineDashOffset = _jNum(dash[2]);
  }
}

// --- SVGA 2.0 Protobuf message helpers ---

(String, Uint8List) _parseProtoImageEntry(Uint8List bytes) {
  final _ProtoReader entry = _ProtoReader(bytes);
  String key = '';
  Uint8List val = Uint8List(0);
  while (entry.hasMore) {
    final (int ef, int ew) = entry.readTag();
    switch (ef) {
      case 1:
        key = entry.readString();
      case 2:
        val = Uint8List.fromList(entry.readBytes());
      default:
        entry.skip(ew);
    }
  }
  return (key, val);
}

String _parseProtoStringField1(Uint8List bytes) {
  final _ProtoReader r = _ProtoReader(bytes);
  String value = '';
  while (r.hasMore) {
    final (int field, int wire) = r.readTag();
    if (field == 1) {
      value = r.readString();
    } else {
      r.skip(wire);
    }
  }
  return value;
}

void _parseProtoLayout(Uint8List bytes, _SvgaFrame fr) {
  final _ProtoReader lr = _ProtoReader(bytes);
  while (lr.hasMore) {
    final (int lf, int lw) = lr.readTag();
    switch (lf) {
      case 1:
        fr.layoutX = lr.readFloat();
      case 2:
        fr.layoutY = lr.readFloat();
      case 3:
        fr.layoutWidth = lr.readFloat();
      case 4:
        fr.layoutHeight = lr.readFloat();
      default:
        lr.skip(lw);
    }
  }
}

List<double>? _parseProtoTransform(Uint8List bytes) {
  if (bytes.isEmpty) return null;
  final List<double> m = <double>[0, 0, 0, 0, 0, 0];
  final _ProtoReader tr = _ProtoReader(bytes);
  while (tr.hasMore) {
    final (int tf, int tw) = tr.readTag();
    if (tf >= 1 && tf <= 6) {
      m[tf - 1] = tr.readFloat();
    } else {
      tr.skip(tw);
    }
  }
  return m;
}

void _parseProtoRectArgs(Uint8List bytes, _SvgaShape s) {
  final _ProtoReader rr = _ProtoReader(bytes);
  while (rr.hasMore) {
    final (int rf, int rw) = rr.readTag();
    switch (rf) {
      case 1:
        s.rectX = rr.readFloat();
      case 2:
        s.rectY = rr.readFloat();
      case 3:
        s.rectW = rr.readFloat();
      case 4:
        s.rectH = rr.readFloat();
      case 5:
        s.cornerRadius = rr.readFloat();
      default:
        rr.skip(rw);
    }
  }
}

void _parseProtoEllipseArgs(Uint8List bytes, _SvgaShape s) {
  final _ProtoReader er = _ProtoReader(bytes);
  while (er.hasMore) {
    final (int ef, int ew) = er.readTag();
    switch (ef) {
      case 1:
        s.ellipseX = er.readFloat();
      case 2:
        s.ellipseY = er.readFloat();
      case 3:
        s.ellipseRx = er.readFloat();
      case 4:
        s.ellipseRy = er.readFloat();
      default:
        er.skip(ew);
    }
  }
}
