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
  IrDocument compile(Uint8List svgaBytes) {
    final bool isZip1x = svgaBytes.length >= 4 &&
        svgaBytes[0] == 0x50 &&
        svgaBytes[1] == 0x4B &&
        svgaBytes[2] == 0x03 &&
        svgaBytes[3] == 0x04;
    final _SvgaMovie movie = isZip1x
        ? _parseSvga1xZip(svgaBytes)
        : _parseMovieEntity(_maybeInflate(svgaBytes));

    final double width = movie.viewBoxWidth > 0 ? movie.viewBoxWidth : 500.0;
    final double height = movie.viewBoxHeight > 0 ? movie.viewBoxHeight : 500.0;
    final double fps = movie.fps > 0 ? movie.fps.toDouble() : 20.0;
    final double totalFrames = movie.frames > 0 ? movie.frames.toDouble() : 1.0;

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

    // Register embedded bitmap images (excluding MovieEntity.audios keys and
    // probing true encoded dimensions instead of movie viewBox dimensions).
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

    final int movieFrames = movie.frames > 0 ? movie.frames : 1;
    final double teleportThreshX = width * 0.20;
    final double teleportThreshY = height * 0.20;

    // Detect movie-wide camera/scene cuts where >= 3 visible sprites
    // simultaneously teleport (> 20% viewport jump) or flip handedness on the
    // exact same frame (e.g., `svga_posche` frame 8 -> 9). Holding all sprites
    // across a global camera cut prevents accompanying slow-moving elements
    // (petals, smoke) from drifting mid-cut while keeping isolated per-sprite
    // visibility toggles strictly scoped to that sprite.
    final List<int> globalTeleportCounts = List<int>.filled(movieFrames, 0);
    for (final _SvgaSprite sp in movie.sprites) {
      final int nf = sp.frames.length;
      for (int fi = 0; fi + 1 < nf && fi < movieFrames; fi++) {
        final _SvgaFrame f0 = sp.frames[fi];
        final _SvgaFrame f1 = sp.frames[fi + 1];
        if (f0.alpha <= 1e-4 || f1.alpha <= 1e-4) continue;
        final double dTx = (f1.transform[4] - f0.transform[4]).abs();
        final double dTy = (f1.transform[5] - f0.transform[5]).abs();
        final double det0 = f0.transform[0] * f0.transform[3] -
            f0.transform[1] * f0.transform[2];
        final double det1 = f1.transform[0] * f1.transform[3] -
            f1.transform[1] * f1.transform[2];
        if (dTx > teleportThreshX ||
            dTy > teleportThreshY ||
            det0 * det1 < 0.0) {
          globalTeleportCounts[fi]++;
        }
      }
    }
    final List<bool> globalCutFrame = List<bool>.generate(
      movieFrames,
      (int fi) => globalTeleportCounts[fi] >= 3,
    );

    List<bool> computeSpriteCutFrames(
      _SvgaSprite sprite,
      List<List<_SvgaShape>> perFrameShapes,
    ) {
      final int nf = sprite.frames.length;
      final List<bool> cutFrame = List<bool>.filled(nf, false);
      for (int fi = 0; fi + 1 < nf; fi++) {
        if (fi < movieFrames && globalCutFrame[fi]) {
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
        if (v0 && v1) {
          if (f0.clipPath != f1.clipPath) {
            cutFrame[fi] = true;
            continue;
          }
          if (perFrameShapes[fi].isNotEmpty &&
              perFrameShapes[fi + 1].isNotEmpty &&
              _shapesTopologySignature(perFrameShapes[fi]) !=
                  _shapesTopologySignature(perFrameShapes[fi + 1])) {
            cutFrame[fi] = true;
            continue;
          }
          final double dTx = (f1.transform[4] - f0.transform[4]).abs();
          final double dTy = (f1.transform[5] - f0.transform[5]).abs();
          final double det0 = f0.transform[0] * f0.transform[3] -
              f0.transform[1] * f0.transform[2];
          final double det1 = f1.transform[0] * f1.transform[3] -
              f1.transform[1] * f1.transform[2];
          if (dTx > teleportThreshX ||
              dTy > teleportThreshY ||
              det0 * det1 < 0.0) {
            cutFrame[fi] = true;
          }
        }
      }
      return cutFrame;
    }

    // Track matte sprite node indices by imageKey
    final Map<String, int> spriteNodeByKey = <String, int>{};
    final List<(IrNode, String)> pendingMattes = <(IrNode, String)>[];
    String? activeMatteGroupKey;
    int activeMatteGroupId = -1;

    for (int si = 0; si < movie.sprites.length; si++) {
      final _SvgaSprite sprite = movie.sprites[si];
      if (sprite.frames.isEmpty) continue;

      final int? imgId =
          sprite.imageKey.isNotEmpty ? imageIds[sprite.imageKey] : null;

      // Resolve effective per-frame shapes (expanding ShapeType.KEEP == 3 even
      // in mixed frames like `[KEEP, extraShape]`).
      final List<List<_SvgaShape>> perFrameShapes = <List<_SvgaShape>>[];
      List<_SvgaShape> lastNonKeep = const <_SvgaShape>[];
      for (final _SvgaFrame fr in sprite.frames) {
        if (fr.shapes.isEmpty) {
          perFrameShapes.add(const <_SvgaShape>[]);
          continue;
        }
        final bool hasKeep = fr.shapes.any((_SvgaShape s) => s.type == 3);
        final List<_SvgaShape> nonKeep =
            fr.shapes.where((_SvgaShape s) => s.type != 3).toList();
        if (hasKeep) {
          if (nonKeep.isEmpty) {
            perFrameShapes.add(lastNonKeep);
          } else {
            final List<_SvgaShape> merged = <_SvgaShape>[
              ...lastNonKeep,
              ...nonKeep,
            ];
            lastNonKeep = merged;
            perFrameShapes.add(merged);
          }
        } else if (nonKeep.isNotEmpty) {
          lastNonKeep = nonKeep;
          perFrameShapes.add(nonKeep);
        } else {
          perFrameShapes.add(lastNonKeep);
        }
      }

      List<_SvgaShape> activeShapes = const <_SvgaShape>[];
      for (final List<_SvgaShape> sList in perFrameShapes) {
        if (sList.isNotEmpty) {
          activeShapes = sList;
          break;
        }
      }

      // Skip sprites that have neither bitmap, shapes, nor a dynamic imageKey
      // BEFORE opening a matte group so dangling empty matte_group_* nodes are
      // never created!
      final bool isDynamicPlaceholder =
          imgId == null && activeShapes.isEmpty && sprite.imageKey.isNotEmpty;
      if (imgId == null && activeShapes.isEmpty && !isDynamicPlaceholder) {
        continue;
      }

      final List<bool> spriteCutFrame =
          computeSpriteCutFrames(sprite, perFrameShapes);

      // H-SVGA-1: Group contiguous sprites sharing an identical `matteKey`
      // under a single parent `NodeKind.group` with `matteSourceNodeId` so
      // VANIM and Flutter GPU composite the whole group in one matte pass!
      int spriteParentId = -1;
      bool matteAttachedToGroup = false;
      if (sprite.matteKey.isNotEmpty) {
        if (activeMatteGroupKey == sprite.matteKey && activeMatteGroupId >= 0) {
          spriteParentId = activeMatteGroupId;
          matteAttachedToGroup = true;
        } else {
          // Look ahead to see if the next non-empty renderable sprite shares this matteKey
          bool nextSharesMatte = false;
          for (int nj = si + 1; nj < movie.sprites.length; nj++) {
            final _SvgaSprite nextSp = movie.sprites[nj];
            if (nextSp.frames.isEmpty) continue;
            final bool nextHasContent = nextSp.imageKey.isNotEmpty ||
                nextSp.frames.any((_SvgaFrame f) => f.shapes.isNotEmpty);
            if (!nextHasContent) continue;
            nextSharesMatte = nextSp.matteKey == sprite.matteKey;
            break;
          }
          if (nextSharesMatte) {
            final int grpId = comp.nodes.length;
            final IrNode grpNode = IrNode(
              id: grpId,
              kind: NodeKind.group,
              parentId: -1,
              name: 'matte_group_${sprite.matteKey}',
            );
            comp.nodes.add(grpNode);
            pendingMattes.add((grpNode, sprite.matteKey));
            activeMatteGroupKey = sprite.matteKey;
            activeMatteGroupId = grpId;
            spriteParentId = grpId;
            matteAttachedToGroup = true;
          } else {
            activeMatteGroupKey = null;
            activeMatteGroupId = -1;
          }
        }
      } else {
        activeMatteGroupKey = null;
        activeMatteGroupId = -1;
      }

      // Compute first non-zero layout bounds
      double layoutW = width;
      double layoutH = height;
      for (final _SvgaFrame fr in sprite.frames) {
        if (fr.layoutWidth > 0 && fr.layoutHeight > 0) {
          layoutW = fr.layoutWidth;
          layoutH = fr.layoutHeight;
          break;
        }
      }

      final int nodeId = comp.nodes.length;
      final IrNode node;
      final List<IrNode> extraChildNodes = <IrNode>[];

      bool isIdentityMatrix(List<double>? m) =>
          m == null ||
          m.length < 6 ||
          ((m[0] - 1.0).abs() < 1e-5 &&
              m[1].abs() < 1e-5 &&
              m[2].abs() < 1e-5 &&
              (m[3] - 1.0).abs() < 1e-5 &&
              m[4].abs() < 1e-5 &&
              m[5].abs() < 1e-5);

      // Compute per-frame layout-adjusted bitmap local matrix
      // `Translate(layoutX, layoutY) * Scale(layoutW/baseW, layoutH/baseH)`.
      bool bitmapLayoutNeedsTransform = false;
      final List<List<double>> bitmapLayoutMats = <List<double>>[];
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
          bitmapLayoutNeedsTransform = true;
        }
        bitmapLayoutMats.add(<double>[sx, 0.0, 0.0, sy, lx, ly]);
      }

      List<double> mul2x3(List<double> a, List<double> b) => <double>[
            a[0] * b[0] + a[2] * b[1],
            a[1] * b[0] + a[3] * b[1],
            a[0] * b[2] + a[2] * b[3],
            a[1] * b[2] + a[3] * b[3],
            a[0] * b[4] + a[2] * b[5] + a[4],
            a[1] * b[4] + a[3] * b[5] + a[5],
          ];

      // Check whether clipPath varies across visible frames.
      final List<String> frameClips = <String>[
        for (final _SvgaFrame fr in sprite.frames) fr.clipPath,
      ];
      final Set<String> uniqueVisibleClips = <String>{};
      for (int fi = 0; fi < sprite.frames.length; fi++) {
        if (sprite.frames[fi].alpha > 1e-4) {
          uniqueVisibleClips.add(frameClips[fi]);
        }
      }
      final bool hasAnyClip = frameClips.any((String c) => c.isNotEmpty);
      final bool clipVaries = hasAnyClip && uniqueVisibleClips.length > 1;
      final bool hasBitmap = imgId != null || isDynamicPlaceholder;
      final bool isHybrid = hasBitmap && activeShapes.isNotEmpty;
      bool applyLayoutOnRootTransform = false;

      // Helper to attach vector shape child nodes under [parentGroupId].
      void emitShapeChildrenUnder(
        int parentGroupId,
        List<List<_SvgaShape>> shapesPerFrame,
      ) {
        final List<String> frameSigs = List<String>.generate(
          shapesPerFrame.length,
          (int fi) => _shapesTopologySignature(shapesPerFrame[fi]),
        );
        final String baseSig = _shapesTopologySignature(activeShapes);
        bool topologyVaries = false;
        for (int fi = 0; fi < frameSigs.length; fi++) {
          if (shapesPerFrame[fi].isNotEmpty && frameSigs[fi] != baseSig) {
            topologyVaries = true;
            break;
          }
        }
        if (topologyVaries) {
          final Map<String, List<int>> framesBySig = <String, List<int>>{};
          for (int fi = 0; fi < shapesPerFrame.length; fi++) {
            if (shapesPerFrame[fi].isEmpty) continue;
            framesBySig.putIfAbsent(frameSigs[fi], () => <int>[]).add(fi);
          }
          for (final MapEntry<String, List<int>> entry in framesBySig.entries) {
            final String sig = entry.key;
            final int repFrame = entry.value.first;
            final List<_SvgaShape> bucketShapes = shapesPerFrame[repFrame];
            final int bucketGroupId = nodeId + 1 + extraChildNodes.length;
            final bool firstVis =
                shapesPerFrame.first.isNotEmpty && frameSigs.first == sig;
            extraChildNodes.add(
              IrNode(
                id: bucketGroupId,
                kind: NodeKind.group,
                parentId: parentGroupId,
                visible: firstVis,
              ),
            );
            final List<IrKeyframe> visKfs = <IrKeyframe>[];
            bool? prevVis;
            for (int fi = 0; fi < shapesPerFrame.length; fi++) {
              final bool vis =
                  shapesPerFrame[fi].isNotEmpty && frameSigs[fi] == sig;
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
                  targetId: bucketGroupId,
                  property: AnimatedProperty.visible,
                  valueType: KeyframeValueType.boolVal,
                  keyframes: visKfs,
                ),
              );
            }
            final List<List<_SvgaShape>> bucketPerFrame =
                List<List<_SvgaShape>>.filled(
              shapesPerFrame.length,
              bucketShapes,
            );
            List<_SvgaShape> lastActive = bucketShapes;
            for (int fi = 0; fi < shapesPerFrame.length; fi++) {
              if (shapesPerFrame[fi].isNotEmpty && frameSigs[fi] == sig) {
                lastActive = shapesPerFrame[fi];
              }
              bucketPerFrame[fi] = lastActive;
            }
            for (int shi = 0; shi < bucketShapes.length; shi++) {
              final _SvgaShape shape = bucketShapes[shi];
              final IrGeometry? g =
                  _convertSvgaShape(shape, bakeTransform: false);
              if (g == null) continue;
              final int gid = doc.geometries.length;
              doc.geometries.add(g);
              final List<int> paintIds = <int>[];
              _appendSvgaPaintsWithLateAppearance(
                shape,
                shi,
                bucketPerFrame,
                doc,
                paintIds,
              );
              final int childId = nodeId + 1 + extraChildNodes.length;
              final IrNode childNode = IrNode(
                id: childId,
                kind: NodeKind.shape,
                parentId: bucketGroupId,
                geometryIds: <int>[gid],
                paintIds: paintIds,
                transform: !isIdentityMatrix(shape.transform)
                    ? IrTransform(
                        affineMatrix: List<double>.of(shape.transform!),
                      )
                    : IrTransform(),
              );
              extraChildNodes.add(childNode);
              _attachPerFrameShapeTracks(
                doc: doc,
                anim: anim,
                targetNode: childNode,
                isSpriteRoot: false,
                bakedShapeTransform: false,
                shi: shi,
                base: shape,
                perFrameShapes: bucketPerFrame,
                geomId: gid,
                paintIds: paintIds,
                cutFrames: spriteCutFrame,
              );
            }
          }
        } else {
          for (int shi = 0; shi < activeShapes.length; shi++) {
            final _SvgaShape shape = activeShapes[shi];
            final IrGeometry? g =
                _convertSvgaShape(shape, bakeTransform: false);
            if (g == null) continue;
            final int gid = doc.geometries.length;
            doc.geometries.add(g);
            final List<int> paintIds = <int>[];
            _appendSvgaPaintsWithLateAppearance(
              shape,
              shi,
              shapesPerFrame,
              doc,
              paintIds,
            );
            final int childId = nodeId + 1 + extraChildNodes.length;
            final IrNode childNode = IrNode(
              id: childId,
              kind: NodeKind.shape,
              parentId: parentGroupId,
              geometryIds: <int>[gid],
              paintIds: paintIds,
              transform: !isIdentityMatrix(shape.transform)
                  ? IrTransform(
                      affineMatrix: List<double>.of(shape.transform!),
                    )
                  : IrTransform(),
            );
            extraChildNodes.add(childNode);
            _attachPerFrameShapeTracks(
              doc: doc,
              anim: anim,
              targetNode: childNode,
              isSpriteRoot: false,
              bakedShapeTransform: false,
              shi: shi,
              base: shape,
              perFrameShapes: shapesPerFrame,
              geomId: gid,
              paintIds: paintIds,
              cutFrames: spriteCutFrame,
            );
          }
        }
      }

      if (hasBitmap && !isHybrid && !clipVaries) {
        node = IrNode(
          id: nodeId,
          kind: NodeKind.image,
          name: sprite.imageKey,
          imageId: imgId,
          imageWidth: layoutW,
          imageHeight: layoutH,
        );
        applyLayoutOnRootTransform = bitmapLayoutNeedsTransform;
      } else if (hasBitmap && !isHybrid && clipVaries) {
        // Animated per-frame clipPath on an image sprite: parent group holds
        // frame transform + opacity; each unique clipPath gets a masked child
        // toggled via an AnimatedProperty.visible hold track.
        node = IrNode(
          id: nodeId,
          kind: NodeKind.group,
          name: sprite.imageKey,
        );
        applyLayoutOnRootTransform = bitmapLayoutNeedsTransform;
        final List<String> clipVariants = uniqueVisibleClips.toList();
        for (final String clipD in clipVariants) {
          final int childId = nodeId + 1 + extraChildNodes.length;
          final List<IrMask> masks = <IrMask>[];
          if (clipD.isNotEmpty) {
            final (List<int> cv, List<double> cc) = parseSvgPathData(clipD);
            if (cv.isNotEmpty) {
              final int cgid = doc.geometries.length;
              doc.geometries.add(
                IrGeometry(
                  kind: GeometryKind.staticPath,
                  verbs: cv,
                  coordinates: cc,
                ),
              );
              masks.add(IrMask(geometryId: cgid, mode: MaskMode.intersect));
            }
          }
          final bool firstVisible =
              sprite.frames.first.alpha > 1e-4 && frameClips.first == clipD;
          extraChildNodes.add(
            IrNode(
              id: childId,
              kind: NodeKind.image,
              name: sprite.imageKey,
              parentId: nodeId,
              imageId: imgId,
              imageWidth: layoutW,
              imageHeight: layoutH,
              masks: masks,
              visible: firstVisible,
            ),
          );
          final List<IrKeyframe> visKfs = <IrKeyframe>[];
          bool? prevVis;
          for (int fi = 0; fi < sprite.frames.length; fi++) {
            final bool vis =
                sprite.frames[fi].alpha > 1e-4 && frameClips[fi] == clipD;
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
                targetId: childId,
                property: AnimatedProperty.visible,
                valueType: KeyframeValueType.boolVal,
                keyframes: visKfs,
              ),
            );
          }
        }
      } else if (isHybrid || clipVaries) {
        // Hybrid bitmap+shape sprite OR vector shape sprite with varying clipPath:
        // emit a group root and per-clipPath variant groups (or direct children).
        node = IrNode(
          id: nodeId,
          kind: NodeKind.group,
          name: sprite.imageKey.isNotEmpty ? sprite.imageKey : 'sprite_$si',
        );
        final List<String> clipVariants =
            clipVaries ? uniqueVisibleClips.toList() : const <String>[''];
        for (final String clipD in clipVariants) {
          int containerId = nodeId;
          if (clipVaries) {
            final int clipGrpId = nodeId + 1 + extraChildNodes.length;
            final List<IrMask> masks = <IrMask>[];
            if (clipD.isNotEmpty) {
              final (List<int> cv, List<double> cc) = parseSvgPathData(clipD);
              if (cv.isNotEmpty) {
                final int cgid = doc.geometries.length;
                doc.geometries.add(
                  IrGeometry(
                    kind: GeometryKind.staticPath,
                    verbs: cv,
                    coordinates: cc,
                  ),
                );
                masks.add(IrMask(geometryId: cgid, mode: MaskMode.intersect));
              }
            }
            final bool firstVis =
                sprite.frames.first.alpha > 1e-4 && frameClips.first == clipD;
            extraChildNodes.add(
              IrNode(
                id: clipGrpId,
                kind: NodeKind.group,
                parentId: nodeId,
                masks: masks,
                visible: firstVis,
              ),
            );
            final List<IrKeyframe> visKfs = <IrKeyframe>[];
            bool? prevVis;
            for (int fi = 0; fi < sprite.frames.length; fi++) {
              final bool vis =
                  sprite.frames[fi].alpha > 1e-4 && frameClips[fi] == clipD;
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
                  targetId: clipGrpId,
                  property: AnimatedProperty.visible,
                  valueType: KeyframeValueType.boolVal,
                  keyframes: visKfs,
                ),
              );
            }
            containerId = clipGrpId;
          }

          if (hasBitmap) {
            final int imgChildId = nodeId + 1 + extraChildNodes.length;
            final IrNode imgChild = IrNode(
              id: imgChildId,
              kind: NodeKind.image,
              name: sprite.imageKey,
              parentId: containerId,
              imageId: imgId,
              imageWidth: layoutW,
              imageHeight: layoutH,
              transform: bitmapLayoutNeedsTransform
                  ? IrTransform(
                      affineMatrix: List<double>.of(bitmapLayoutMats.first),
                    )
                  : IrTransform(),
            );
            extraChildNodes.add(imgChild);
            if (bitmapLayoutNeedsTransform && bitmapLayoutMats.length > 1) {
              final List<IrKeyframe> layoutKfs = <IrKeyframe>[
                for (int fi = 0; fi < bitmapLayoutMats.length; fi++)
                  IrKeyframe(
                    frame: fi.toDouble(),
                    valueType: KeyframeValueType.floatList,
                    interpolation: spriteCutFrame[fi]
                        ? InterpolationMode.hold
                        : InterpolationMode.linear,
                    floatListValue: List<double>.of(bitmapLayoutMats[fi]),
                  ),
              ];
              anim.tracks.add(
                IrTrack(
                  targetKind: TrackTargetKind.node,
                  targetId: imgChildId,
                  property: AnimatedProperty.affineMatrix,
                  valueType: KeyframeValueType.floatList,
                  keyframes: layoutKfs,
                ),
              );
            }
          }
          emitShapeChildrenUnder(containerId, perFrameShapes);
        }
      } else {
        // Pure vector shape sprite without varying clipPath
        final List<String> frameSigs = List<String>.generate(
          perFrameShapes.length,
          (int fi) => _shapesTopologySignature(perFrameShapes[fi]),
        );
        final String baseSig = _shapesTopologySignature(activeShapes);
        bool topologyVaries = false;
        for (int fi = 0; fi < frameSigs.length; fi++) {
          if (perFrameShapes[fi].isNotEmpty && frameSigs[fi] != baseSig) {
            topologyVaries = true;
            break;
          }
        }

        bool anyShapeTransformOrPosVaries = false;
        bool shapeCountVaries = false;
        for (int shi = 0; shi < activeShapes.length; shi++) {
          final _SvgaShape baseSh = activeShapes[shi];
          final List<double> bTf =
              baseSh.transform ?? const <double>[1, 0, 0, 1, 0, 0];
          final double bx = baseSh.type == 2 ? baseSh.ellipseX : baseSh.rectX;
          final double by = baseSh.type == 2 ? baseSh.ellipseY : baseSh.rectY;
          for (final List<_SvgaShape> fShapes in perFrameShapes) {
            if (fShapes.isNotEmpty && fShapes.length != activeShapes.length) {
              shapeCountVaries = true;
            }
            if (shi < fShapes.length) {
              final _SvgaShape fs = fShapes[shi];
              final double fx = fs.type == 2 ? fs.ellipseX : fs.rectX;
              final double fy = fs.type == 2 ? fs.ellipseY : fs.rectY;
              if ((fx - bx).abs() > 1e-4 || (fy - by).abs() > 1e-4) {
                anyShapeTransformOrPosVaries = true;
              }
              final List<double> fTf =
                  fs.transform ?? const <double>[1, 0, 0, 1, 0, 0];
              for (int k = 0; k < 6; k++) {
                if ((fTf[k] - bTf[k]).abs() > 1e-4) {
                  anyShapeTransformOrPosVaries = true;
                  break;
                }
              }
            }
          }
        }

        final bool useChildShapeNodes = topologyVaries ||
            shapeCountVaries ||
            activeShapes.length > 1 ||
            anyShapeTransformOrPosVaries;

        if (!useChildShapeNodes) {
          final _SvgaShape shape = activeShapes.first;
          final IrGeometry? g = _convertSvgaShape(shape, bakeTransform: true);
          final List<int> geomIds = <int>[];
          final List<int> paintIds = <int>[];
          if (g != null) {
            geomIds.add(doc.geometries.length);
            doc.geometries.add(g);
          }
          _appendSvgaPaintsWithLateAppearance(
            shape,
            0,
            perFrameShapes,
            doc,
            paintIds,
          );
          node = IrNode(
            id: nodeId,
            kind: NodeKind.shape,
            name: sprite.imageKey.isNotEmpty ? sprite.imageKey : 'sprite_$si',
            geometryIds: geomIds,
            paintIds: paintIds,
          );
          _attachPerFrameShapeTracks(
            doc: doc,
            anim: anim,
            targetNode: node,
            isSpriteRoot: true,
            bakedShapeTransform: true,
            shi: 0,
            base: shape,
            perFrameShapes: perFrameShapes,
            geomId: geomIds.isNotEmpty ? geomIds.first : null,
            paintIds: paintIds,
            cutFrames: spriteCutFrame,
          );
        } else {
          node = IrNode(
            id: nodeId,
            kind: NodeKind.group,
            name: sprite.imageKey.isNotEmpty ? sprite.imageKey : 'sprite_$si',
          );
          emitShapeChildrenUnder(nodeId, perFrameShapes);
        }
      }

      // Sanitize per-frame transforms on hidden (alpha == 0) frames: SVGA
      // exporters omit `transform` on invisible frames, leaving `[1,0,0,1,0,0]`
      // (top-left corner at 100% scale). Replace hidden frames' dummy identity
      // transforms with the nearest visible frame's transform, and emit HOLD
      // keyframes across per-sprite visibility cuts & large discontinuous
      // teleports so sprites never fly in from or out to `(0, 0)`!
      final int nFrames = sprite.frames.length;
      final List<List<double>> cleanTransforms = List<List<double>>.generate(
        nFrames,
        (int i) => applyLayoutOnRootTransform
            ? mul2x3(sprite.frames[i].transform, bitmapLayoutMats[i])
            : List<double>.of(sprite.frames[i].transform),
      );
      int firstVisible = -1;
      for (int fi = 0; fi < nFrames; fi++) {
        if (sprite.frames[fi].alpha > 1e-4) {
          firstVisible = fi;
          break;
        }
      }
      if (firstVisible >= 0) {
        for (int fi = 0; fi < firstVisible; fi++) {
          cleanTransforms[fi] = List<double>.of(cleanTransforms[firstVisible]);
        }
        List<double> lastVisTf = cleanTransforms[firstVisible];
        for (int fi = firstVisible + 1; fi < nFrames; fi++) {
          if (sprite.frames[fi].alpha > 1e-4) {
            lastVisTf = cleanTransforms[fi];
          } else {
            cleanTransforms[fi] = List<double>.of(lastVisTf);
          }
        }
      }

      // Apply first frame static defaults + static clipPath (when non-varying)
      final _SvgaFrame firstFrame = sprite.frames.first;
      node.opacity = firstFrame.alpha;
      node.transform =
          IrTransform(affineMatrix: List<double>.of(cleanTransforms.first));
      if (hasAnyClip && !clipVaries) {
        final String clipD =
            frameClips.firstWhere((String c) => c.isNotEmpty, orElse: () => '');
        if (clipD.isNotEmpty) {
          final (List<int> verbs, List<double> coords) =
              parseSvgPathData(clipD);
          if (verbs.isNotEmpty) {
            final int clipGeomId = doc.geometries.length;
            doc.geometries.add(
              IrGeometry(
                kind: GeometryKind.staticPath,
                verbs: verbs,
                coordinates: coords,
              ),
            );
            node.masks.add(
              IrMask(geometryId: clipGeomId, mode: MaskMode.intersect),
            );
          }
        }
      }

      if (sprite.imageKey.isNotEmpty) {
        spriteNodeByKey[sprite.imageKey] = nodeId;
      }
      if (spriteParentId >= 0) {
        node.parentId = spriteParentId;
      }
      if (sprite.matteKey.isNotEmpty && !matteAttachedToGroup) {
        pendingMattes.add((node, sprite.matteKey));
      }
      comp.nodes.add(node);
      comp.nodes.addAll(extraChildNodes);

      // Build opacity and affineMatrix keyframe tracks across frames.
      final List<IrKeyframe> alphaKfs = <IrKeyframe>[];
      final List<IrKeyframe> matrixKfs = <IrKeyframe>[];
      for (int fi = 0; fi < nFrames; fi++) {
        final _SvgaFrame fr = sprite.frames[fi];
        final bool visCur = fr.alpha > 1e-4;
        final bool isCut = !visCur || (fi < movieFrames && spriteCutFrame[fi]);

        alphaKfs.add(
          IrKeyframe(
            frame: fi.toDouble(),
            valueType: KeyframeValueType.scalar,
            interpolation:
                isCut ? InterpolationMode.hold : InterpolationMode.linear,
            scalarValue: fr.alpha,
          ),
        );
        matrixKfs.add(
          IrKeyframe(
            frame: fi.toDouble(),
            valueType: KeyframeValueType.floatList,
            interpolation:
                isCut ? InterpolationMode.hold : InterpolationMode.linear,
            floatListValue: List<double>.of(cleanTransforms[fi]),
          ),
        );
      }

      if (alphaKfs.length > 1) {
        anim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.node,
            targetId: nodeId,
            property: AnimatedProperty.opacity,
            valueType: KeyframeValueType.scalar,
            keyframes: alphaKfs,
          ),
        );
      }
      if (matrixKfs.length > 1) {
        anim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.node,
            targetId: nodeId,
            property: AnimatedProperty.affineMatrix,
            valueType: KeyframeValueType.floatList,
            keyframes: matrixKfs,
          ),
        );
      }
    }

    // Wire SVGA matte links
    for (final (IrNode target, String matteKey) in pendingMattes) {
      final int? matteIdx = spriteNodeByKey[matteKey];
      if (matteIdx != null) {
        target.matteMode = MatteMode.alpha;
        target.matteSourceNodeId = matteIdx;
        comp.nodes[matteIdx].isMatteSource = true;
      }
    }

    return doc;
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

    double shapeX(_SvgaShape s) => s.type == 2 ? s.ellipseX : s.rectX;
    double shapeY(_SvgaShape s) => s.type == 2 ? s.ellipseY : s.rectY;

    bool posChanges = false;
    bool sizeXChanges = false;
    bool sizeYChanges = false;
    bool cornerRadiusChanges = false;
    bool dashOffsetChanges = false;
    bool dashArrayChanges = false;
    bool fillChanges = false;
    bool strokeChanges = false;
    bool strokeWidthChanges = false;
    bool pathChanges = false;
    bool tfChanges = false;
    final List<double> baseTf =
        base.transform ?? const <double>[1, 0, 0, 1, 0, 0];

    InterpolationMode interpFor(int fi) =>
        (cutFrames != null && fi < cutFrames.length && cutFrames[fi])
            ? InterpolationMode.hold
            : InterpolationMode.linear;

    for (final List<_SvgaShape> fShapes in perFrameShapes) {
      if (shi >= fShapes.length) continue;
      final _SvgaShape fs = fShapes[shi];
      if ((shapeX(fs) - shapeX(base)).abs() > 1e-4 ||
          (shapeY(fs) - shapeY(base)).abs() > 1e-4) {
        posChanges = true;
      }
      if (base.type == 1 && fs.type == 1) {
        if ((fs.rectW - base.rectW).abs() > 1e-4) sizeXChanges = true;
        if ((fs.rectH - base.rectH).abs() > 1e-4) sizeYChanges = true;
        if ((fs.cornerRadius - base.cornerRadius).abs() > 1e-4) {
          cornerRadiusChanges = true;
        }
      } else if (base.type == 2 && fs.type == 2) {
        if ((fs.ellipseRx - base.ellipseRx).abs() > 1e-4) sizeXChanges = true;
        if ((fs.ellipseRy - base.ellipseRy).abs() > 1e-4) sizeYChanges = true;
      }
      if ((fs.lineDashOffset - base.lineDashOffset).abs() > 1e-4) {
        dashOffsetChanges = true;
      }
      if ((fs.lineDashI - base.lineDashI).abs() > 1e-4 ||
          (fs.lineDashII - base.lineDashII).abs() > 1e-4) {
        dashArrayChanges = true;
      }
      if (fs.fillColor != base.fillColor) fillChanges = true;
      if (fs.strokeColor != base.strokeColor) strokeChanges = true;
      if ((fs.strokeWidth - base.strokeWidth).abs() > 1e-4) {
        strokeWidthChanges = true;
      }
      if (base.type == 0 && fs.type == 0 && fs.pathD != base.pathD) {
        pathChanges = true;
      }
      final List<double> fTf = fs.transform ?? const <double>[1, 0, 0, 1, 0, 0];
      for (int k = 0; k < 6; k++) {
        if ((fTf[k] - baseTf[k]).abs() > 1e-4) {
          tfChanges = true;
          break;
        }
      }
    }

    if (posChanges && !isSpriteRoot) {
      final List<IrKeyframe> posKfs = <IrKeyframe>[];
      for (int fi = 0; fi < perFrameShapes.length; fi++) {
        final _SvgaShape fs =
            shi < perFrameShapes[fi].length ? perFrameShapes[fi][shi] : base;
        posKfs.add(
          IrKeyframe(
            frame: fi.toDouble(),
            valueType: KeyframeValueType.vec2,
            interpolation: interpFor(fi),
            vec2X: shapeX(fs) - shapeX(base),
            vec2Y: shapeY(fs) - shapeY(base),
          ),
        );
      }
      anim.tracks.add(
        IrTrack(
          targetKind: TrackTargetKind.node,
          targetId: targetNode.id,
          property: AnimatedProperty.position,
          valueType: KeyframeValueType.vec2,
          keyframes: posKfs,
        ),
      );
    }

    if (geomId != null && (base.type == 1 || base.type == 2)) {
      final IrGeometry geom = doc.geometries[geomId];
      if (geom.kind == GeometryKind.rect || geom.kind == GeometryKind.ellipse) {
        if (sizeXChanges) {
          anim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.geometry,
              targetId: geomId,
              property: AnimatedProperty.sizeX,
              valueType: KeyframeValueType.scalar,
              keyframes: <IrKeyframe>[
                for (int fi = 0; fi < perFrameShapes.length; fi++)
                  IrKeyframe(
                    frame: fi.toDouble(),
                    valueType: KeyframeValueType.scalar,
                    interpolation: interpFor(fi),
                    scalarValue: base.type == 1
                        ? (shi < perFrameShapes[fi].length
                            ? perFrameShapes[fi][shi].rectW
                            : base.rectW)
                        : (shi < perFrameShapes[fi].length
                            ? perFrameShapes[fi][shi].ellipseRx
                            : base.ellipseRx),
                  ),
              ],
            ),
          );
        }
        if (sizeYChanges) {
          anim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.geometry,
              targetId: geomId,
              property: AnimatedProperty.sizeY,
              valueType: KeyframeValueType.scalar,
              keyframes: <IrKeyframe>[
                for (int fi = 0; fi < perFrameShapes.length; fi++)
                  IrKeyframe(
                    frame: fi.toDouble(),
                    valueType: KeyframeValueType.scalar,
                    interpolation: interpFor(fi),
                    scalarValue: base.type == 1
                        ? (shi < perFrameShapes[fi].length
                            ? perFrameShapes[fi][shi].rectH
                            : base.rectH)
                        : (shi < perFrameShapes[fi].length
                            ? perFrameShapes[fi][shi].ellipseRy
                            : base.ellipseRy),
                  ),
              ],
            ),
          );
        }
        if (cornerRadiusChanges && geom.kind == GeometryKind.rect) {
          anim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.geometry,
              targetId: geomId,
              property: AnimatedProperty.cornerRadius,
              valueType: KeyframeValueType.scalar,
              keyframes: <IrKeyframe>[
                for (int fi = 0; fi < perFrameShapes.length; fi++)
                  IrKeyframe(
                    frame: fi.toDouble(),
                    valueType: KeyframeValueType.scalar,
                    interpolation: interpFor(fi),
                    scalarValue: shi < perFrameShapes[fi].length
                        ? perFrameShapes[fi][shi].cornerRadius
                        : base.cornerRadius,
                  ),
              ],
            ),
          );
        }
      }
    }

    if (tfChanges && !isSpriteRoot) {
      final List<IrKeyframe> tfKfs = <IrKeyframe>[];
      for (int fi = 0; fi < perFrameShapes.length; fi++) {
        final _SvgaShape fs =
            shi < perFrameShapes[fi].length ? perFrameShapes[fi][shi] : base;
        final List<double> m = fs.transform ?? const <double>[1, 0, 0, 1, 0, 0];
        tfKfs.add(
          IrKeyframe(
            frame: fi.toDouble(),
            valueType: KeyframeValueType.floatList,
            interpolation: interpFor(fi),
            floatListValue: List<double>.of(m),
          ),
        );
      }
      anim.tracks.add(
        IrTrack(
          targetKind: TrackTargetKind.node,
          targetId: targetNode.id,
          property: AnimatedProperty.affineMatrix,
          valueType: KeyframeValueType.floatList,
          keyframes: tfKfs,
        ),
      );
    }

    if (pathChanges && geomId != null) {
      final IrGeometry baseGeom = doc.geometries[geomId];
      final int expectedVerbs = baseGeom.verbs.length;
      final int expectedCoords = baseGeom.coordinates.length;
      bool topologyMatches = true;
      final List<List<double>> frameCoords = <List<double>>[];
      for (int fi = 0; fi < perFrameShapes.length; fi++) {
        final _SvgaShape fs =
            shi < perFrameShapes[fi].length ? perFrameShapes[fi][shi] : base;
        if (fs.pathD.isEmpty) {
          frameCoords.add(baseGeom.coordinates);
          continue;
        }
        final (List<int> v, List<double> c) = parseSvgPathData(fs.pathD);
        if (v.length != expectedVerbs || c.length != expectedCoords) {
          topologyMatches = false;
          break;
        }
        for (int vi = 0; vi < expectedVerbs; vi++) {
          if (v[vi] != baseGeom.verbs[vi]) {
            topologyMatches = false;
            break;
          }
        }
        if (!topologyMatches) break;
        if (bakedShapeTransform && fs.transform != null) {
          final List<double> m = fs.transform!;
          final Affine2D mat = Affine2D(m[0], m[1], m[2], m[3], m[4], m[5]);
          if (!mat.isIdentity) {
            mat.applyToCoordinates(c);
          }
        }
        frameCoords.add(c);
      }
      if (topologyMatches && frameCoords.length == perFrameShapes.length) {
        doc.geometries[geomId] = IrGeometry(
          kind: GeometryKind.morphPath,
          fillRule: baseGeom.fillRule,
          verbs: baseGeom.verbs,
          coordinates: baseGeom.coordinates,
        );
        final List<IrKeyframe> pathKfs = <IrKeyframe>[];
        for (int fi = 0; fi < frameCoords.length; fi++) {
          pathKfs.add(
            IrKeyframe(
              frame: fi.toDouble(),
              valueType: KeyframeValueType.floatList,
              interpolation: interpFor(fi),
              floatListValue: frameCoords[fi],
            ),
          );
        }
        anim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.geometry,
            targetId: geomId,
            property: AnimatedProperty.pathVertices,
            valueType: KeyframeValueType.floatList,
            keyframes: pathKfs,
          ),
        );
      }
    }

    if (fillChanges && fillPid != null) {
      final List<IrKeyframe> colKfs = <IrKeyframe>[];
      for (int fi = 0; fi < perFrameShapes.length; fi++) {
        final _SvgaShape fs =
            shi < perFrameShapes[fi].length ? perFrameShapes[fi][shi] : base;
        colKfs.add(
          IrKeyframe(
            frame: fi.toDouble(),
            valueType: KeyframeValueType.color,
            interpolation: interpFor(fi),
            colorValue: fs.fillColor ?? 0x00000000,
          ),
        );
      }
      anim.tracks.add(
        IrTrack(
          targetKind: TrackTargetKind.paint,
          targetId: fillPid,
          property: AnimatedProperty.color,
          valueType: KeyframeValueType.color,
          keyframes: colKfs,
        ),
      );
    }

    if (strokeChanges && strokePid != null) {
      final List<IrKeyframe> colKfs = <IrKeyframe>[];
      for (int fi = 0; fi < perFrameShapes.length; fi++) {
        final _SvgaShape fs =
            shi < perFrameShapes[fi].length ? perFrameShapes[fi][shi] : base;
        colKfs.add(
          IrKeyframe(
            frame: fi.toDouble(),
            valueType: KeyframeValueType.color,
            interpolation: interpFor(fi),
            colorValue: fs.strokeColor ?? 0x00000000,
          ),
        );
      }
      anim.tracks.add(
        IrTrack(
          targetKind: TrackTargetKind.paint,
          targetId: strokePid,
          property: AnimatedProperty.color,
          valueType: KeyframeValueType.color,
          keyframes: colKfs,
        ),
      );
    }

    if (strokeWidthChanges && strokePid != null) {
      final List<IrKeyframe> wKfs = <IrKeyframe>[];
      for (int fi = 0; fi < perFrameShapes.length; fi++) {
        final _SvgaShape fs =
            shi < perFrameShapes[fi].length ? perFrameShapes[fi][shi] : base;
        wKfs.add(
          IrKeyframe(
            frame: fi.toDouble(),
            valueType: KeyframeValueType.scalar,
            interpolation: interpFor(fi),
            scalarValue: fs.strokeWidth,
          ),
        );
      }
      anim.tracks.add(
        IrTrack(
          targetKind: TrackTargetKind.paint,
          targetId: strokePid,
          property: AnimatedProperty.strokeWidth,
          valueType: KeyframeValueType.scalar,
          keyframes: wKfs,
        ),
      );
    }

    if (dashOffsetChanges && strokePid != null) {
      final List<IrKeyframe> dashKfs = <IrKeyframe>[];
      for (int fi = 0; fi < perFrameShapes.length; fi++) {
        final _SvgaShape fs =
            shi < perFrameShapes[fi].length ? perFrameShapes[fi][shi] : base;
        dashKfs.add(
          IrKeyframe(
            frame: fi.toDouble(),
            valueType: KeyframeValueType.scalar,
            interpolation: interpFor(fi),
            scalarValue: -fs.lineDashOffset,
          ),
        );
      }
      anim.tracks.add(
        IrTrack(
          targetKind: TrackTargetKind.paint,
          targetId: strokePid,
          property: AnimatedProperty.dashOffset,
          valueType: KeyframeValueType.scalar,
          keyframes: dashKfs,
        ),
      );
    }

    if (dashArrayChanges && strokePid != null) {
      final List<IrKeyframe> dashArrKfs = <IrKeyframe>[];
      for (int fi = 0; fi < perFrameShapes.length; fi++) {
        final _SvgaShape fs =
            shi < perFrameShapes[fi].length ? perFrameShapes[fi][shi] : base;
        final List<double> arr = fs.lineDash;
        dashArrKfs.add(
          IrKeyframe(
            frame: fi.toDouble(),
            valueType: KeyframeValueType.floatList,
            interpolation: interpFor(fi),
            floatListValue:
                arr.isEmpty ? const <double>[1e6, 0.0] : List<double>.of(arr),
          ),
        );
      }
      anim.tracks.add(
        IrTrack(
          targetKind: TrackTargetKind.paint,
          targetId: strokePid,
          property: AnimatedProperty.dashArray,
          valueType: KeyframeValueType.floatList,
          keyframes: dashArrKfs,
        ),
      );
    }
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
    final int? initialFill = base.fillColor;
    bool hasAnyFill = initialFill != null;
    _SvgaShape? firstStrokeShape =
        (base.strokeColor != null && base.strokeWidth > 0) ? base : null;
    if (!hasAnyFill || firstStrokeShape == null) {
      for (final List<_SvgaShape> fShapes in perFrameShapes) {
        if (shi >= fShapes.length) continue;
        final _SvgaShape fs = fShapes[shi];
        if (!hasAnyFill && fs.fillColor != null) {
          hasAnyFill = true;
        }
        if (firstStrokeShape == null &&
            fs.strokeColor != null &&
            fs.strokeWidth > 0) {
          firstStrokeShape = fs;
        }
      }
    }
    if (hasAnyFill) {
      paintIds.add(doc.paints.length);
      doc.paints.add(
        IrPaint(style: CodecPaintStyle.fill, color: initialFill ?? 0x00000000),
      );
    }
    if (firstStrokeShape != null) {
      final bool activeAtBase =
          base.strokeColor != null && base.strokeWidth > 0;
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
          'SVGA 1.x movie.spec root must be a JSON object.');
    }
    final Map<String, Object?> root = decoded;

    double jNum(Object? v, [double fallback = 0.0]) =>
        v is num ? v.toDouble() : fallback;
    int jInt(Object? v, [int fallback = 0]) => v is num ? v.round() : fallback;
    int? jColor(Object? v) {
      if (v is! List<Object?> || v.length < 3) return null;
      final int r = (jNum(v[0]) * 255.0).round().clamp(0, 255);
      final int g = (jNum(v[1]) * 255.0).round().clamp(0, 255);
      final int b = (jNum(v[2]) * 255.0).round().clamp(0, 255);
      final int a = (v.length >= 4 ? jNum(v[3], 1.0) * 255.0 : 255.0)
          .round()
          .clamp(0, 255);
      return (a << 24) | (r << 16) | (g << 8) | b;
    }

    final _SvgaMovie movie = _SvgaMovie()
      ..version = (root['ver'] ?? '1.0').toString();

    final Object? movieObj = root['movie'];
    if (movieObj is Map<String, Object?>) {
      movie.fps = jInt(movieObj['fps'], 20);
      movie.frames = jInt(movieObj['frames'], 0);
      final Object? vb = movieObj['viewBox'];
      if (vb is Map<String, Object?>) {
        movie.viewBoxWidth = jNum(vb['width'], 500.0);
        movie.viewBoxHeight = jNum(vb['height'], 500.0);
      }
    }

    final Object? imagesObj = root['images'];
    if (imagesObj is Map<String, Object?>) {
      for (final MapEntry<String, Object?> e in imagesObj.entries) {
        final String ref = e.value?.toString() ?? '';
        if (ref.isEmpty) continue;
        final Uint8List? bytes = filesByName['$ref.png'] ??
            filesByName[ref] ??
            filesByName['$ref.jpg'] ??
            filesByName['$ref.jpeg'];
        if (bytes != null) {
          movie.images[e.key] = bytes;
        }
      }
    }

    final Object? spritesRaw = root['sprites'];
    if (spritesRaw is List<Object?>) {
      for (final Object? sRaw in spritesRaw) {
        if (sRaw is! Map<String, Object?>) continue;
        final _SvgaSprite sprite = _SvgaSprite()
          ..imageKey = (sRaw['imageKey'] ?? '').toString()
          ..matteKey = (sRaw['matteKey'] ?? '').toString();
        final Object? framesRaw = sRaw['frames'];
        if (framesRaw is List<Object?>) {
          for (final Object? fRaw in framesRaw) {
            final _SvgaFrame frame = _SvgaFrame();
            if (fRaw is Map<String, Object?>) {
              frame.alpha = jNum(fRaw['alpha'], 0.0);
              frame.clipPath = (fRaw['clipPath'] ?? '').toString();
              final Object? lay = fRaw['layout'];
              if (lay is Map<String, Object?>) {
                frame.layoutX = jNum(lay['x']);
                frame.layoutY = jNum(lay['y']);
                frame.layoutWidth = jNum(lay['width']);
                frame.layoutHeight = jNum(lay['height']);
              }
              final Object? tr = fRaw['transform'];
              if (tr is Map<String, Object?>) {
                frame.transform[0] = jNum(tr['a'], 1.0);
                frame.transform[1] = jNum(tr['b'], 0.0);
                frame.transform[2] = jNum(tr['c'], 0.0);
                frame.transform[3] = jNum(tr['d'], 1.0);
                frame.transform[4] = jNum(tr['tx'], 0.0);
                frame.transform[5] = jNum(tr['ty'], 0.0);
              }
              final Object? shapesRaw = fRaw['shapes'];
              if (shapesRaw is List<Object?>) {
                for (final Object? shRaw in shapesRaw) {
                  if (shRaw is! Map<String, Object?>) continue;
                  final _SvgaShape sh = _SvgaShape();
                  final String typeStr =
                      (shRaw['type'] ?? 'shape').toString().toLowerCase();
                  sh.type = switch (typeStr) {
                    'rect' => 1,
                    'ellipse' => 2,
                    'keep' => 3,
                    _ => 0,
                  };
                  final Object? args = shRaw['args'];
                  if (args is Map<String, Object?>) {
                    if (sh.type == 0) {
                      sh.pathD = (args['d'] ?? '').toString();
                    } else if (sh.type == 1) {
                      sh.rectX = jNum(args['x']);
                      sh.rectY = jNum(args['y']);
                      sh.rectW = jNum(args['width']);
                      sh.rectH = jNum(args['height']);
                      sh.cornerRadius = jNum(args['cornerRadius']);
                    } else if (sh.type == 2) {
                      sh.ellipseX = jNum(args['x']);
                      sh.ellipseY = jNum(args['y']);
                      sh.ellipseRx = jNum(args['radiusX']);
                      sh.ellipseRy = jNum(args['radiusY']);
                    }
                  }
                  final Object? styles = shRaw['styles'];
                  if (styles is Map<String, Object?>) {
                    sh.fillColor = jColor(styles['fill']);
                    sh.strokeColor = jColor(styles['stroke']);
                    sh.strokeWidth = jNum(styles['strokeWidth']);
                    sh.miterLimit = jNum(styles['miterLimit'], 4.0);
                    final String cap =
                        (styles['lineCap'] ?? '').toString().toLowerCase();
                    if (cap == 'round') sh.lineCap = CodecStrokeCap.round;
                    if (cap == 'square') sh.lineCap = CodecStrokeCap.square;
                    final String join =
                        (styles['lineJoin'] ?? '').toString().toLowerCase();
                    if (join == 'round') sh.lineJoin = CodecStrokeJoin.round;
                    if (join == 'bevel') sh.lineJoin = CodecStrokeJoin.bevel;
                    final Object? dash = styles['lineDash'];
                    if (dash is List<Object?> && dash.isNotEmpty) {
                      sh.lineDashI = jNum(dash[0]);
                      if (dash.length >= 2) sh.lineDashII = jNum(dash[1]);
                      if (dash.length >= 3) sh.lineDashOffset = jNum(dash[2]);
                    }
                  }
                  final Object? stTr = shRaw['transform'];
                  if (stTr is Map<String, Object?>) {
                    sh.transform = <double>[
                      jNum(stTr['a'], 1.0),
                      jNum(stTr['b'], 0.0),
                      jNum(stTr['c'], 0.0),
                      jNum(stTr['d'], 1.0),
                      jNum(stTr['tx'], 0.0),
                      jNum(stTr['ty'], 0.0),
                    ];
                  }
                  frame.shapes.add(sh);
                }
              }
            }
            sprite.frames.add(frame);
          }
        }
        movie.sprites.add(sprite);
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
          final _ProtoReader entry = _ProtoReader(r.readBytes());
          String key = '';
          Uint8List val = Uint8List(0);
          while (entry.hasMore) {
            final (int ef, int ew) = entry.readTag();
            if (ef == 1) {
              key = entry.readString();
            } else if (ef == 2) {
              val = Uint8List.fromList(entry.readBytes());
            } else {
              entry.skip(ew);
            }
          }
          if (key.isNotEmpty) movie.images[key] = val;
        case 4: // repeated SpriteEntity sprites
          movie.sprites.add(_parseSpriteEntity(r.readBytes()));
        case 5: // repeated AudioEntity audios { string audioKey = 1; ... }
          final _ProtoReader ar = _ProtoReader(r.readBytes());
          while (ar.hasMore) {
            final (int af, int aw) = ar.readTag();
            if (af == 1) {
              final String ak = ar.readString();
              if (ak.isNotEmpty) movie.audioKeys.add(ak);
            } else {
              ar.skip(aw);
            }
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
          final _ProtoReader lr = _ProtoReader(r.readBytes());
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
        case 3: // Transform (proto3: omitted float fields default to 0.0)
          final Uint8List trBytes = r.readBytes();
          if (trBytes.isNotEmpty) {
            fr.transform.fillRange(0, 6, 0.0);
            final _ProtoReader tr = _ProtoReader(trBytes);
            while (tr.hasMore) {
              final (int tf, int tw) = tr.readTag();
              switch (tf) {
                case 1:
                  fr.transform[0] = tr.readFloat();
                case 2:
                  fr.transform[1] = tr.readFloat();
                case 3:
                  fr.transform[2] = tr.readFloat();
                case 4:
                  fr.transform[3] = tr.readFloat();
                case 5:
                  fr.transform[4] = tr.readFloat();
                case 6:
                  fr.transform[5] = tr.readFloat();
                default:
                  tr.skip(tw);
              }
            }
          }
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
          final _ProtoReader sr = _ProtoReader(r.readBytes());
          while (sr.hasMore) {
            final (int sf, int sw) = sr.readTag();
            if (sf == 1) {
              s.pathD = sr.readString();
            } else {
              sr.skip(sw);
            }
          }
        case 3: // RectArgs { x=1, y=2, w=3, h=4, cornerRadius=5 }
          final _ProtoReader rr = _ProtoReader(r.readBytes());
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
        case 4: // EllipseArgs { x=1, y=2, rx=3, ry=4 }
          final _ProtoReader er = _ProtoReader(r.readBytes());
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
        case 10: // ShapeStyle
          _parseShapeStyle(r.readBytes(), s);
        case 11: // Transform (proto3: omitted float fields default to 0.0)
          final Uint8List trBytes = r.readBytes();
          if (trBytes.isNotEmpty) {
            final List<double> m = <double>[0, 0, 0, 0, 0, 0];
            final _ProtoReader tr = _ProtoReader(trBytes);
            while (tr.hasMore) {
              final (int tf, int tw) = tr.readTag();
              if (tf >= 1 && tf <= 6) {
                m[tf - 1] = tr.readFloat();
              } else {
                tr.skip(tw);
              }
            }
            s.transform = m;
          }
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
      final _ProtoWriter spw = _ProtoWriter();
      if (sp.imageKey.isNotEmpty) spw.writeString(1, sp.imageKey);
      for (final SvgaFrameSpec fr in sp.frames) {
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
          final _ProtoWriter shw = _ProtoWriter()..writeVarInt(1, sh.type);
          if (sh.type == 3) {
            // ShapeType.KEEP: inherit shapes from previous frame (no args/style)
            fw.writeBytes(5, shw.takeBytes());
            continue;
          }
          if (sh.type == 0) {
            final _ProtoWriter args = _ProtoWriter()..writeString(1, sh.pathD);
            shw.writeBytes(2, args.takeBytes());
          } else if (sh.type == 1) {
            final _ProtoWriter args = _ProtoWriter()
              ..writeFloat(1, sh.x)
              ..writeFloat(2, sh.y)
              ..writeFloat(3, sh.w)
              ..writeFloat(4, sh.h)
              ..writeFloat(5, sh.cornerRadius);
            shw.writeBytes(3, args.takeBytes());
          } else if (sh.type == 2) {
            final _ProtoWriter args = _ProtoWriter()
              ..writeFloat(1, sh.x)
              ..writeFloat(2, sh.y)
              ..writeFloat(3, sh.rx)
              ..writeFloat(4, sh.ry);
            shw.writeBytes(4, args.takeBytes());
          }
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
          shw.writeBytes(10, style.takeBytes());
          fw.writeBytes(5, shw.takeBytes());
        }
        spw.writeBytes(2, fw.takeBytes());
      }
      if (sp.matteKey.isNotEmpty) spw.writeString(3, sp.matteKey);
      root.writeBytes(4, spw.takeBytes());
    }

    return Uint8List.fromList(ZLibCodec().encode(root.takeBytes()));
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
  final List<_SvgaSprite> sprites = <_SvgaSprite>[];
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

  Uint8List readBytes() {
    final int len = readVarInt();
    if (len < 0 || len > _bytes.length - _pos) {
      throw FormatException(
        'Invalid SVGA protobuf length-delimited field length: $len '
        '(remaining: ${_bytes.length - _pos}).',
      );
    }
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
        final int len = readVarInt();
        if (len < 0 || len > _bytes.length - _pos) {
          throw FormatException(
            'Invalid SVGA protobuf skip length: $len '
            '(remaining: ${_bytes.length - _pos}).',
          );
        }
        _pos += len;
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
