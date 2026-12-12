// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Compiles an optimized [IrDocument] directly into a self-contained Flutter
/// Impeller GLSL 460 fragment shader (`#version 460 core` +
/// `#include <flutter/runtime_effect.glsl>`) consumable via
/// `ui.FragmentProgram.fromAsset` and `ui.FragmentShader`.
///
/// Targets Impeller's native Metal / Vulkan / GLES3 backends (without SkSL
/// restrictions), applying six GPU-focused optimizations:
/// 1. **Global `const` segment & path tables (`SEGS`, `SEG_LENS`, `PATH_BBOX`,
///    `PATH_META`) & single-site dynamic loops**: evaluates all filled,
///    stroked, trimmed, dashed, and morphed paths through a single hoisted
///    call-site per kind after the item dispatcher, preventing `spirv-opt`
///    loop duplication (20×–80× smaller IPLR).
/// 2. **Preamble-hoisted `const` keyframe tables & `O(log N)` binary search**:
///    evaluates all unique scalar, vec2 (incl. spatial Bézier), color, and
///    affine-matrix tracks ONCE in uniform control flow at the top of `main()`
///    (enabling Metal AGX fragment-preamble hoisting to once per draw call)
///    and samples motion paths in `O(1)` via `MOTION_SAMP`.
/// 3. **Packed `const` morph vertex tables (`MORPH_V`, `KF_MORPH`)**: evaluates
///    path morphs via binary search + one dynamic vertex loop with zero
///    per-thread stack array copies.
/// 4. **Dynamic Repeater loops**: emits a single GLSL `for` loop instead of
///    unrolling repeated shape copies.
/// 5. **Compile-time 8×8 spatial tile grid culling (`TILE_RANGE`, `TILE_ITEMS`)
///    & native integer bitwise ops**: bins per-pass drawable items into 64
///    screen-space tiles using conservative animated world-space AABBs so each
///    fragment only visits shapes overlapping its tile, using bit-packed tile
///    headers and native `(wn & 1) != 0` even-odd winding.
/// 6. **Compile-time static transform inversion**: folds and pre-inverts static
///    ancestor transform chains into 2D affine multiply-adds + constant AA
///    scale, eliminating per-pixel `mat3` construction, `invAffine()`, and
///    `sqrt()`.
library;

import 'dart:math' as math;

import 'package:vector_animations_codec/vector_animations_codec.dart';

import '../ir/ir.dart';
import '../ir/path_math.dart';

/// Configuration options for [GlslShaderBackend].
final class GlslShaderOptions {
  /// Creates a [GlslShaderOptions].
  const GlslShaderOptions({
    this.flattenTolerance = 0.25,
    this.maxSubdivisionsPerCurve = 20,
    this.maxTotalSegments = 4000,
    this.clipIndex = 0,
    this.enableTileGrid = true,
    this.tileGridDim = 8,
  });

  /// Maximum chord error (in design-space units) when flattening quadratic and
  /// cubic Bézier curves into GPU polyline segments.
  final double flattenTolerance;

  /// Hard upper bound on subdivisions emitted for a single Bézier segment.
  final int maxSubdivisionsPerCurve;

  /// Soft budget for total flattened segments emitted into a single fragment
  /// shader before emitting a complexity warning.
  final int maxTotalSegments;

  /// Animation clip index to lower into the shader (defaults to clip 0).
  final int clipIndex;

  /// Whether to emit a compile-time spatial tile grid (`TILE_RANGE` /
  /// `TILE_ITEMS`) with hoisted single-site path evaluation for scenes with
  /// `>= 8` drawable passes.
  final bool enableTileGrid;

  /// Tile grid resolution per axis (default `8` → `8×8 = 64` tiles).
  final int tileGridDim;
}

/// Output produced by [GlslShaderBackend.emit].
final class GlslShaderOutput {
  /// Creates a [GlslShaderOutput].
  const GlslShaderOutput({
    required this.glslSource,
    required this.width,
    required this.height,
    required this.fps,
    required this.inPoint,
    required this.outPoint,
    required this.shapeCount,
    required this.segmentCount,
    required this.trackCount,
    required this.warnings,
  });

  /// Complete Flutter RuntimeEffect GLSL 460 fragment shader source (`.frag`).
  final String glslSource;

  /// Animation artboard width in design units.
  final double width;

  /// Animation artboard height in design units.
  final double height;

  /// Animation frame rate in frames per second.
  final double fps;

  /// Animation start frame.
  final double inPoint;

  /// Animation end frame.
  final double outPoint;

  /// Number of drawable shape passes emitted into the shader.
  final int shapeCount;

  /// Total number of flattened polyline segments emitted into the shader.
  final int segmentCount;

  /// Number of GPU keyframe tracks referenced by the shader.
  final int trackCount;

  /// Advisory warnings for IR features not supported or truncated in GLSL mode.
  final List<String> warnings;
}

/// Compiles an [IrDocument] into an Impeller-optimized Flutter
/// `FragmentProgram` GLSL 460 fragment shader.
final class GlslShaderBackend {
  /// Creates a [GlslShaderBackend] with optional [options].
  const GlslShaderBackend({this.options = const GlslShaderOptions()});

  /// Shader code-generation options.
  final GlslShaderOptions options;

  /// Emits a self-contained `.frag` GLSL 460 shader for [doc].
  GlslShaderOutput emit(IrDocument doc) {
    final List<String> warnings = <String>[];
    if (doc.compositions.isEmpty) {
      throw StateError('IrDocument contains no compositions.');
    }

    final IrComposition rootComp = doc.compositions.first;
    final IrAnimation? clip = doc.animations.isNotEmpty
        ? doc.animations[options.clipIndex.clamp(0, doc.animations.length - 1)]
        : null;

    final double width = doc.width > 0 ? doc.width : 512.0;
    final double height = doc.height > 0 ? doc.height : 512.0;
    final double fps = clip?.fps ?? doc.fps;
    final double inPoint = clip?.inPoint ?? doc.inPoint;
    final double outPoint = clip?.outPoint ?? doc.outPoint;

    if (doc.images.isNotEmpty) {
      warnings.add(
        'Embedded raster bitmaps (${doc.images.length} images) are omitted in '
        'pure-procedural GLSL mode.',
      );
    }
    if (doc.compositions.length > 1) {
      warnings.add(
        'Precompositions (${doc.compositions.length - 1}) are inlined only if '
        'referenced without time-remap; complex precomps may differ.',
      );
    }

    // Index tracks by (targetKind, compositionIndex, targetId, property)
    final Map<(TrackTargetKind, int, int, AnimatedProperty), int> trackLookup =
        <(TrackTargetKind, int, int, AnimatedProperty), int>{};
    final List<IrTrack> tracks = clip?.tracks ?? const <IrTrack>[];
    for (int i = 0; i < tracks.length; i++) {
      final IrTrack tr = tracks[i];
      trackLookup[(
        tr.targetKind,
        tr.compositionIndex,
        tr.targetId,
        tr.property
      )] = i;
    }

    final _EmitState st = _EmitState(
      doc: doc,
      width: width,
      height: height,
      inPoint: inPoint,
      outPoint: outPoint,
      tracks: tracks,
      trackLookup: trackLookup,
      warnings: warnings,
      options: options,
      effectiveTolerance:
          math.max(width, height) / 512.0 * options.flattenTolerance,
    );
    final int nonOpTableScalarTracks = tracks.where((IrTrack t) {
      if (t.property == AnimatedProperty.opacity) return false;
      if (t.valueType != KeyframeValueType.scalar &&
          t.valueType != KeyframeValueType.boolVal &&
          t.valueType != KeyframeValueType.intVal) {
        return false;
      }
      return _needsTableLookup(t);
    }).length;
    final int vec2TableTracks = tracks.where((IrTrack t) {
      return t.valueType == KeyframeValueType.vec2 && _needsTableLookup(t);
    }).length;
    final int colorTableTracks = tracks.where((IrTrack t) {
      return t.valueType == KeyframeValueType.color && _needsTableLookup(t);
    }).length;
    final bool singleComp = doc.compositions.length == 1;
    st.useScalarPreamble = singleComp && nonOpTableScalarTracks >= 6;
    st.useVec2Preamble = singleComp && vec2TableTracks >= 6;
    st.useColorPreamble = singleComp && colorTableTracks >= 6;

    // Build children adjacency table for root composition.
    final int nNodes = rootComp.nodes.length;
    final List<List<int>> children =
        List<List<int>>.generate(nNodes, (_) => <int>[]);
    final List<int> roots = <int>[];
    for (int i = 0; i < nNodes; i++) {
      final int p = rootComp.nodes[i].parentId;
      if (p < 0 || p >= nNodes) {
        roots.add(i);
      } else {
        children[p].add(i);
      }
    }

    // Collect per-pass drawable items in exact painter's order (skipping
    // statically invisible / zero-opacity nodes & empty paths).
    final List<_DrawPass> passes = <_DrawPass>[];
    for (final int r in roots) {
      _collectDrawPasses(
        compIdx: 0,
        comp: rootComp,
        nodeIdx: r,
        children: children,
        ancestors: const <_AncestorStep>[],
        out: passes,
        st: st,
      );
    }

    final int gridN = options.tileGridDim.clamp(4, 32);
    final int totalTiles = gridN * gridN;
    final List<List<int>> buckets =
        List<List<int>>.generate(totalTiles, (_) => <int>[]);
    int tileBucketEntries = 0;
    if (options.enableTileGrid && passes.length >= 8) {
      final double tileW = width / gridN;
      final double tileH = height / gridN;
      for (int passIdx = 0; passIdx < passes.length; passIdx++) {
        final (double minX, double minY, double maxX, double maxY) =
            _computeConservativeWorldBounds(rootComp, passes[passIdx], st);
        final int tx0 = (minX / tileW).floor().clamp(0, gridN - 1);
        final int ty0 = (minY / tileH).floor().clamp(0, gridN - 1);
        final int tx1 = (maxX / tileW).floor().clamp(0, gridN - 1);
        final int ty1 = (maxY / tileH).floor().clamp(0, gridN - 1);
        if (maxX >= 0.0 && minX <= width && maxY >= 0.0 && minY <= height) {
          for (int ty = ty0; ty <= ty1; ty++) {
            for (int tx = tx0; tx <= tx1; tx++) {
              buckets[ty * gridN + tx].add(passIdx);
              tileBucketEntries++;
            }
          }
        }
      }
    }
    final int matTrackCount = tracks
        .where(
          (IrTrack t) =>
              t.property == AnimatedProperty.affineMatrix &&
              t.keyframes.length > 1,
        )
        .length;
    final int morphPassCount = passes.where((_DrawPass p) {
      return p.geomIds.any((int gid) {
        return gid < doc.geometries.length &&
            doc.geometries[gid].kind == GeometryKind.morphPath &&
            st.lookup(TrackTargetKind.geometry, 0, gid,
                    AnimatedProperty.pathVertices) !=
                null;
      });
    }).length;
    final double cullRatio = passes.isNotEmpty
        ? 1.0 - (tileBucketEntries / totalTiles) / passes.length
        : 0.0;
    // Only emit the tile-grid `switch` dispatcher when spatial culling skips
    // >= 62% of passes (avoiding SIMD warp divergence on full-screen scenes),
    // or when many matrix/color tracks or morph passes benefit from single-site eval.
    final bool useTileGrid = singleComp &&
        options.enableTileGrid &&
        passes.length >= 8 &&
        (cullRatio >= 0.62 ||
            matTrackCount >= 8 ||
            morphPassCount >= 2 ||
            tracks.length >= 24);

    _collectFeatureWarnings(doc, tracks, useTileGrid, warnings);

    final StringBuffer mainBody = StringBuffer();
    List<int>? tileRanges;
    List<int>? tileItems;

    if (useTileGrid) {
      final StringBuffer casesBuf = StringBuffer();
      for (int passIdx = 0; passIdx < passes.length; passIdx++) {
        final _DrawPass pass = passes[passIdx];
        casesBuf.writeln('      case $passIdx: {');
        _emitDrawPassCase(
          compIdx: 0,
          comp: rootComp,
          pass: pass,
          buf: casesBuf,
          st: st,
        );
        casesBuf.writeln('        break;');
        casesBuf.writeln('      }');
      }

      tileRanges = List<int>.filled(totalTiles, 0);
      tileItems = <int>[];
      for (int t = 0; t < totalTiles; t++) {
        final int start = tileItems.length;
        final List<int> b = buckets[t];
        tileItems.addAll(b);
        tileRanges[t] = (start << 16) | (b.length & 0xFFFF);
      }

      if (tileItems.isNotEmpty) {
        final double invTileW = gridN / width;
        final double invTileH = gridN / height;
        mainBody
          ..writeln(
            '  ivec2 tc = clamp(ivec2(pRoot * vec2(${_f(invTileW)}, ${_f(invTileH)})), ivec2(0), ivec2(${gridN - 1}));',
          )
          ..writeln('  uint tr = TILE_RANGE[tc.y * $gridN + tc.x];')
          ..writeln('  int tStart = int(tr >> 16u);')
          ..writeln('  int tEnd = tStart + int(tr & 0xFFFFu);');
        if (st.usedHoistedOpTr) {
          mainBody
            ..writeln('  int lastOpTr = -1;')
            ..writeln('  float lastOpVal = 1.0;');
        }
        if (st.usedHoistedMatTr) {
          mainBody
            ..writeln('  int lastMatTr = -1;')
            ..writeln('  vec2 lastMatP = pRoot;')
            ..writeln('  float lastMatAA = aaRoot;');
        }
        mainBody
          ..writeln('  for (int ti = tStart; ti < tEnd; ti++) {')
          ..writeln('    int id = TILE_ITEMS[ti];')
          ..writeln('    int kind = 0;');
        if (st.usesPathTable) {
          mainBody.writeln('    int pathId = 0;');
        }
        mainBody
          ..writeln('    vec2 evalP = pRoot;')
          ..writeln('    float evalAA = aaRoot;')
          ..writeln('    vec4 evalCol = vec4(0.0);')
          ..writeln('    float evalOp = 1.0;');
        if (st.usedNonOverBlend) {
          mainBody.writeln('    int evalBlend = 0;');
        }
        if (st.usesEvalA) {
          mainBody.writeln('    vec4 evalA = vec4(0.0);');
        }
        if (st.usesEvalB) {
          mainBody.writeln('    float evalB = 0.0;');
        }
        if (st.usesEvalC) {
          mainBody.writeln('    float evalC = 0.0;');
        }
        if (st.usesEvalT) {
          mainBody.writeln('    vec3 evalT = vec3(0.0);');
        }
        if (st.usedHoistedMask) {
          mainBody
            ..writeln('    int maskPathId = -1;')
            ..writeln('    vec2 maskP = pRoot;')
            ..writeln('    float maskAA = aaRoot;')
            ..writeln('    bool maskInv = false;');
        }
        if (st.usedHoistedOpTr) {
          mainBody.writeln('    int opTr = -1;');
        }
        if (st.usedHoistedMatTr) {
          mainBody.writeln('    int matTr = -1;');
        }
        mainBody
          ..writeln('    switch (id) {')
          ..write(casesBuf)
          ..writeln('    }')
          ..writeln('    if (kind == 0 || evalOp <= 0.002) continue;');

        // Single-site hoisted opacity & affine-matrix track evaluators with
        // consecutive-pass caching (avoids double eval on fill+stroke pairs!).
        if (st.usedHoistedOpTr) {
          mainBody
            ..writeln('    if (opTr >= 0) {')
            ..writeln('      if (opTr != lastOpTr) {')
            ..writeln('        ivec2 r = TR_SCALAR[opTr];')
            ..writeln(
                '        lastOpVal = clamp(evalScalar(uFrame, r.x, r.y), 0.0, 1.0);')
            ..writeln('        lastOpTr = opTr;')
            ..writeln('      }')
            ..writeln('      evalOp *= lastOpVal;')
            ..writeln('      if (evalOp <= 0.002) continue;')
            ..writeln('    }');
        }
        if (st.usedHoistedMatTr) {
          mainBody
            ..writeln('    if (matTr >= 0) {')
            ..writeln('      if (matTr != lastMatTr) {')
            ..writeln('        ivec2 r = TR_MAT[matTr];')
            ..writeln('        vec4 ma;')
            ..writeln('        vec2 mb;')
            ..writeln('        evalMatOut(uFrame, r.x, r.y, ma, mb);')
            ..writeln('        mat3 invM = invAffine(toMat3(ma, mb));')
            ..writeln('        lastMatP = (invM * vec3(pRoot, 1.0)).xy;')
            ..writeln(
              '        lastMatAA = aaRoot * sqrt(0.5 * (dot(invM[0].xy, invM[0].xy) + dot(invM[1].xy, invM[1].xy)));',
            )
            ..writeln('        lastMatTr = matTr;')
            ..writeln('      }')
            ..writeln('      evalP = lastMatP;')
            ..writeln('      evalAA = lastMatAA;')
            ..writeln('    }');
        }

        // Single-site hoisted mask evaluator
        if (st.usedHoistedMask) {
          mainBody
            ..writeln('    if (maskPathId >= 0) {')
            ..writeln('      vec4 mb = PATH_BBOX[maskPathId];')
            ..writeln('      ivec4 mm = PATH_META[maskPathId];')
            ..writeln('      float mp = 1.5 * maskAA;')
            ..writeln('      float mc = 0.0;')
            ..writeln(
              '      if (maskP.x >= mb.x - mp && maskP.x <= mb.z + mp && maskP.y >= mb.y - mp && maskP.y <= mb.w + mp) {',
            )
            ..writeln(
              '        mc = covFill(evalFillSegs(maskP, mm.x, mm.y, mm.z != 0), maskAA);',
            )
            ..writeln('      }')
            ..writeln('      evalOp *= maskInv ? (1.0 - mc) : mc;')
            ..writeln('      if (evalOp <= 0.002) continue;')
            ..writeln('    }');
        }

        // Single-site hoisted geometry evaluator (1 loop per kind total!)
        mainBody.writeln('    float cov = 0.0;');
        bool firstKind = true;
        String kindBranch(int k) {
          final String kw = firstKind ? 'if' : 'else if';
          firstKind = false;
          return '    $kw (kind == $k) {';
        }

        if (st.usedKinds.contains(_EvalKind.fillSegs)) {
          mainBody
            ..writeln(kindBranch(_EvalKind.fillSegs))
            ..writeln('      vec4 bb = PATH_BBOX[pathId];')
            ..writeln('      ivec4 pm = PATH_META[pathId];')
            ..writeln('      float pad = 1.5 * evalAA;')
            ..writeln(
              '      if (evalP.x < bb.x - pad || evalP.x > bb.z + pad || evalP.y < bb.y - pad || evalP.y > bb.w + pad) continue;',
            )
            ..writeln(
              '      cov = covFill(evalFillSegs(evalP, pm.x, pm.y, pm.z != 0), evalAA);',
            )
            ..writeln('    }');
        }
        if (st.usedKinds.contains(_EvalKind.strokeSegs)) {
          mainBody
            ..writeln(kindBranch(_EvalKind.strokeSegs))
            ..writeln('      vec4 bb = PATH_BBOX[pathId];')
            ..writeln('      ivec4 pm = PATH_META[pathId];')
            ..writeln('      float hw = evalA.x;')
            ..writeln('      float pad = hw + 1.5 * evalAA;')
            ..writeln(
              '      if (evalP.x < bb.x - pad || evalP.x > bb.z + pad || evalP.y < bb.y - pad || evalP.y > bb.w + pad) continue;',
            );
          if (st.needsEvalStrokeSegsCap) {
            mainBody
              ..writeln('      int capMode = int(evalA.y + 0.5);')
              ..writeln(
                '      cov = capMode == 1 ? covStroke(evalStrokeSegs(evalP, pm.x, pm.y), hw, evalAA) : covFill(evalStrokeSegsCap(evalP, pm.x, pm.y, hw, capMode), evalAA);',
              );
          } else {
            mainBody.writeln(
              '      cov = covStroke(evalStrokeSegs(evalP, pm.x, pm.y), hw, evalAA);',
            );
          }
          mainBody.writeln('    }');
        }
        if (st.usedKinds.contains(_EvalKind.trimSegs)) {
          mainBody
            ..writeln(kindBranch(_EvalKind.trimSegs))
            ..writeln('      vec4 bb = PATH_BBOX[pathId];')
            ..writeln('      ivec4 pm = PATH_META[pathId];')
            ..writeln('      float hw = evalA.x;')
            ..writeln('      float pad = hw + 1.5 * evalAA;')
            ..writeln(
              '      if (evalP.x < bb.x - pad || evalP.x > bb.z + pad || evalP.y < bb.y - pad || evalP.y > bb.w + pad) continue;',
            )
            ..writeln(
              '      cov = covStroke(evalTrimSegs(evalP, pm.x, pm.y, pm.z, evalA.y, evalA.z, evalA.w), hw, evalAA);',
            )
            ..writeln('    }');
        }
        if (st.usedKinds.contains(_EvalKind.dashSegs)) {
          mainBody
            ..writeln(kindBranch(_EvalKind.dashSegs))
            ..writeln('      vec4 bb = PATH_BBOX[pathId];')
            ..writeln('      ivec4 pm = PATH_META[pathId];')
            ..writeln('      float hw = evalA.x;')
            ..writeln('      float pad = hw + 1.5 * evalAA;')
            ..writeln(
              '      if (evalP.x < bb.x - pad || evalP.x > bb.z + pad || evalP.y < bb.y - pad || evalP.y > bb.w + pad) continue;',
            );
          if (st.needsEvalDashSegsButt) {
            mainBody.writeln(
              '      cov = evalC < 0.5 ? covFill(evalDashSegsButt(evalP, pm.x, pm.y, pm.z, evalA.y, evalA.z, evalA.w, hw), evalAA) : covStroke(evalDashSegs(evalP, pm.x, pm.y, pm.z, evalA.y, evalA.z, evalA.w), hw, evalAA);',
            );
          } else {
            mainBody.writeln(
              '      cov = covStroke(evalDashSegs(evalP, pm.x, pm.y, pm.z, evalA.y, evalA.z, evalA.w), hw, evalAA);',
            );
          }
          mainBody.writeln('    }');
        }
        if (st.usedKinds.contains(_EvalKind.morphFill)) {
          mainBody
            ..writeln(kindBranch(_EvalKind.morphFill))
            ..writeln('      vec4 bb = PATH_BBOX[pathId];')
            ..writeln('      ivec4 pm = PATH_META[pathId];')
            ..writeln('      float pad = 1.5 * evalAA;')
            ..writeln(
              '      if (evalP.x < bb.x - pad || evalP.x > bb.z + pad || evalP.y < bb.y - pad || evalP.y > bb.w + pad) continue;',
            )
            ..writeln(
              '      cov = covFill(evalMorphPath(evalP, uFrame, pm.x, pm.y, pm.z, pm.w >> 2, (pm.w & 1) != 0), evalAA);',
            )
            ..writeln('    }');
        }
        if (st.usedKinds.contains(_EvalKind.morphStroke)) {
          mainBody
            ..writeln(kindBranch(_EvalKind.morphStroke))
            ..writeln('      vec4 bb = PATH_BBOX[pathId];')
            ..writeln('      ivec4 pm = PATH_META[pathId];')
            ..writeln('      float hw = evalA.x;')
            ..writeln('      if (hw <= 1e-4) continue;')
            ..writeln('      float pad = hw + 1.5 * evalAA;')
            ..writeln(
              '      if (evalP.x < bb.x - pad || evalP.x > bb.z + pad || evalP.y < bb.y - pad || evalP.y > bb.w + pad) continue;',
            )
            ..writeln('      int capMode = int(evalA.y + 0.5);')
            ..writeln(
              '      cov = covFill(evalMorphStroke(evalP, uFrame, pm.x, pm.y, pm.z, pm.w >> 2, (pm.w & 2) != 0, hw, capMode), evalAA);',
            )
            ..writeln('    }');
        }
        if (st.usedKinds.contains(_EvalKind.rrectFill)) {
          mainBody
            ..writeln(kindBranch(_EvalKind.rrectFill))
            ..writeln(
              '      cov = covFill(sdRRect(evalP, evalA.xy, evalA.zw, evalB), evalAA);',
            )
            ..writeln('    }');
        }
        if (st.usedKinds.contains(_EvalKind.rrectStroke)) {
          mainBody
            ..writeln(kindBranch(_EvalKind.rrectStroke))
            ..writeln(
              '      cov = covStroke(abs(sdRRect(evalP, evalA.xy, evalA.zw, evalB)), evalC, evalAA);',
            )
            ..writeln('    }');
        }
        if (st.usedKinds.contains(_EvalKind.ellipseFill)) {
          mainBody
            ..writeln(kindBranch(_EvalKind.ellipseFill))
            ..writeln(
              '      float sd = abs(evalA.z - evalA.w) < 1e-4 ? (length(evalP - evalA.xy) - evalA.z) : sdEllipse(evalP - evalA.xy, evalA.zw);',
            )
            ..writeln('      cov = covFill(sd, evalAA);')
            ..writeln('    }');
        }
        if (st.usedKinds.contains(_EvalKind.ellipseStroke)) {
          mainBody
            ..writeln(kindBranch(_EvalKind.ellipseStroke))
            ..writeln(
              '      float sd = abs(evalA.z - evalA.w) < 1e-4 ? (length(evalP - evalA.xy) - evalA.z) : sdEllipse(evalP - evalA.xy, evalA.zw);',
            )
            ..writeln('      cov = covStroke(abs(sd), evalC, evalAA);')
            ..writeln('    }');
        }
        if (st.usedKinds.contains(_EvalKind.trimCircle)) {
          mainBody
            ..writeln(kindBranch(_EvalKind.trimCircle))
            ..writeln(
              '      cov = covStroke(sdTrimCircle(evalP, evalA.xy, evalA.z, evalT.x, evalT.y, evalT.z), evalA.w, evalAA);',
            )
            ..writeln('    }');
        }

        mainBody.writeln('    if (cov <= 0.0) continue;');
        if (!st.usedNonOverBlend) {
          mainBody.writeln('    acc = blendOver(acc, evalCol, cov * evalOp);');
        } else if (st.usedAdvancedBlends) {
          mainBody.writeln(
            '    acc = blendByMode(acc, evalCol, cov * evalOp, evalBlend);',
          );
        } else {
          mainBody
            ..writeln(
              '    if (evalBlend == 1) acc = blendMultiply(acc, evalCol, cov * evalOp);',
            )
            ..writeln(
              '    else if (evalBlend == 2) acc = blendScreen(acc, evalCol, cov * evalOp);',
            )
            ..writeln(
              '    else if (evalBlend == 3) acc = blendPlus(acc, evalCol, cov * evalOp);',
            )
            ..writeln('    else acc = blendOver(acc, evalCol, cov * evalOp);');
        }
        mainBody.writeln('  }');
      }
    } else {
      for (final int r in roots) {
        _emitNode(
          compIdx: 0,
          comp: rootComp,
          nodeIdx: r,
          children: children,
          parentMatVar: 'mat3(1.0)',
          parentOpacityExpr: '1.0',
          buf: mainBody,
          st: st,
        );
      }
    }

    if (st.totalSegments > options.maxTotalSegments) {
      warnings.add(
        'Shader contains ${st.totalSegments} flattened segments (budget '
        '${options.maxTotalSegments}); GPU fragment ALU cost may be high.',
      );
    }

    // Assemble final Impeller GLSL 460 shader file.
    final StringBuffer glsl = StringBuffer()
      ..writeln('#version 460 core')
      ..writeln('#include <flutter/runtime_effect.glsl>')
      ..writeln()
      ..writeln(
        '// Generated by vector_animations_compiler (Impeller GLSL 460 Backend)',
      )
      ..writeln('// sourceFormat: ${doc.sourceFormat}')
      ..writeln(
        '// width: ${_f(width)}, height: ${_f(height)}, fps: ${_f(fps)}, '
        'inPoint: ${_f(inPoint)}, outPoint: ${_f(outPoint)}',
      )
      ..writeln(
        '// shapes: ${st.shapeCount}, segments: ${st.totalSegments}, '
        'tracks: ${st.usedTrackIds.length}, tileGrid: ${useTileGrid ? "${gridN}x$gridN" : "none"}',
      )
      ..writeln()
      ..writeln('uniform vec2 uSize;')
      ..writeln('uniform float uFrame;')
      ..writeln('uniform float uDpr;')
      ..writeln('out vec4 fragColor;')
      ..writeln();

    // Emit compact `const` GPU data tables (only what is actually used).
    _emitConstTables(glsl, st, tileRanges, tileItems);

    // Emit shared core math, binary-search track evaluators, & dynamic-loop SDFs.
    glsl.write(_kCoreHelpers);
    if (st.usedAdvancedBlends) {
      glsl.write(_kW3cBlendHelpers);
    }
    _emitDynamicEvaluators(glsl, st);

    // Emit geometry / gradient wrappers.
    if (st.geomHelpers.isNotEmpty) {
      glsl.write(st.geomHelpers);
    }

    // Emit main() (single-site scalar preamble only when >= 6 non-opacity table tracks)
    glsl.writeln('void main() {');
    if (st.preambleScalarRanges.isNotEmpty) {
      final int n = st.preambleScalarRanges.length;
      glsl
        ..writeln('  float trS[$n];')
        ..writeln('  for (int i = 0; i < $n; i++) {')
        ..writeln('    ivec2 r = TR_PRE_S[i];')
        ..writeln('    trS[i] = evalScalar(uFrame, r.x, r.y);')
        ..writeln('  }');
    }
    if (st.preambleVec2Ranges.isNotEmpty) {
      final int n = st.preambleVec2Ranges.length;
      glsl
        ..writeln('  vec2 trV[$n];')
        ..writeln('  for (int i = 0; i < $n; i++) {')
        ..writeln('    ivec2 r = TR_PRE_V[i];')
        ..writeln('    trV[i] = evalVec2(uFrame, r.x, r.y);')
        ..writeln('  }');
    }
    if (st.preambleColorRanges.isNotEmpty) {
      final int n = st.preambleColorRanges.length;
      glsl
        ..writeln('  vec4 trC[$n];')
        ..writeln('  for (int i = 0; i < $n; i++) {')
        ..writeln('    ivec2 r = TR_PRE_C[i];')
        ..writeln('    trC[i] = evalColor(uFrame, r.x, r.y);')
        ..writeln('  }');
    }
    glsl
      ..writeln('  vec2 frag = FlutterFragCoord().xy;')
      ..writeln('  float sx = uSize.x / ${_f(width)};')
      ..writeln('  float sy = uSize.y / ${_f(height)};')
      ..writeln('  float sc = min(sx, sy);')
      ..writeln(
        '  vec2 off = 0.5 * (uSize - vec2(${_f(width)}, ${_f(height)}) * sc);',
      )
      ..writeln('  vec2 pRoot = (frag - off) / max(sc, 1e-4);')
      ..writeln(
        '  if (pRoot.x < 0.0 || pRoot.y < 0.0 || '
        'pRoot.x > ${_f(width)} || pRoot.y > ${_f(height)}) {',
      )
      ..writeln('    fragColor = vec4(0.0);')
      ..writeln('    return;')
      ..writeln('  }')
      ..writeln('  float aaRoot = 1.0 / (max(sc, 1e-4) * max(uDpr, 1.0));')
      ..writeln('  vec4 acc = vec4(0.0);')
      ..write(mainBody)
      ..writeln('  fragColor = clamp(acc, 0.0, 1.0);')
      ..writeln('}');

    return GlslShaderOutput(
      glslSource: glsl.toString(),
      width: width,
      height: height,
      fps: fps,
      inPoint: inPoint,
      outPoint: outPoint,
      shapeCount: st.shapeCount,
      segmentCount: st.totalSegments,
      trackCount: st.usedTrackIds.length,
      warnings: warnings,
    );
  }

  void _collectFeatureWarnings(
    IrDocument doc,
    List<IrTrack> tracks,
    bool useTileGrid,
    List<String> warnings,
  ) {
    if (doc.skins.isNotEmpty) {
      warnings.add(
        'Skeletal skinning (${doc.skins.length} skin binding(s)) is not '
        'supported in GLSL mode; skinned shapes render in rest pose.',
      );
    }

    final int uvMeshCount = doc.geometries
        .where((IrGeometry g) => g.kind == GeometryKind.uvMesh)
        .length;
    if (uvMeshCount > 0) {
      warnings.add(
        'UV mesh geometries ($uvMeshCount GeometryKind.uvMesh) are omitted in '
        'GLSL mode.',
      );
    }

    int textNodeCount = 0;
    int lumaMatteCount = 0;
    int alphaMatteCount = 0;
    for (final IrComposition comp in doc.compositions) {
      for (final IrNode n in comp.nodes) {
        if (n.kind == NodeKind.text) textNodeCount++;
        if (n.matteMode == MatteMode.luma ||
            n.matteMode == MatteMode.lumaInverted) {
          lumaMatteCount++;
        } else if (n.matteMode == MatteMode.alpha ||
            n.matteMode == MatteMode.alphaInverted) {
          alphaMatteCount++;
        }
      }
    }
    if (textNodeCount > 0) {
      warnings.add(
        'Text nodes ($textNodeCount NodeKind.text) are omitted in GLSL mode.',
      );
    }

    int sweepCount = 0;
    int customShaderCount = 0;
    final Set<String> nonClampTileModes = <String>{};
    int radialFocalCount = 0;
    for (final IrShader sh in doc.shaders) {
      if (sh.kind == ShaderKind.sweepGradient) sweepCount++;
      if (sh.kind == ShaderKind.customGlsl) customShaderCount++;
      if (sh.tileMode != CodecTileMode.clamp) {
        nonClampTileModes.add(sh.tileMode.name);
      }
      if (sh.kind == ShaderKind.radialGradient) {
        final bool hasFocalOffset =
            (sh.focalX != null && (sh.focalX! - sh.startX).abs() > 1e-4) ||
                (sh.focalY != null && (sh.focalY! - sh.startY).abs() > 1e-4) ||
                sh.focalRadius.abs() > 1e-4;
        if (hasFocalOffset) radialFocalCount++;
      }
    }
    if (sweepCount > 0) {
      warnings.add(
        'Sweep gradients ($sweepCount ShaderKind.sweepGradient) are not '
        'supported in GLSL mode and fall back to radial gradients.',
      );
    }
    if (customShaderCount > 0) {
      warnings.add(
        'Custom GLSL shaders ($customShaderCount ShaderKind.customGlsl) are '
        'not supported in GLSL mode and fall back to radial gradients.',
      );
    }
    if (nonClampTileModes.isNotEmpty) {
      warnings.add(
        'Non-clamp shader tile modes (${nonClampTileModes.join(', ')}) are not '
        'supported in GLSL mode; CodecTileMode.clamp is always used.',
      );
    }
    if (radialFocalCount > 0) {
      warnings.add(
        'Radial gradient focal offsets ($radialFocalCount shader(s)) are '
        'ignored in GLSL mode.',
      );
    }

    final Set<String> unsupportedEffects = <String>{};
    for (final IrEffect fx in doc.effects) {
      if (fx.kind != EffectKind.trimPath && fx.kind != EffectKind.repeater) {
        unsupportedEffects.add(fx.kind.name);
      }
    }
    if (unsupportedEffects.isNotEmpty) {
      warnings.add(
        'Unsupported effects (${unsupportedEffects.join(', ')}) are omitted in '
        'GLSL mode.',
      );
    }

    if (lumaMatteCount > 0) {
      warnings.add(
        'Luminance track mattes ($lumaMatteCount MatteMode.luma/lumaInverted) '
        'are not supported in GLSL mode.',
      );
    }
    if (alphaMatteCount > 0 && !useTileGrid) {
      warnings.add(
        'Alpha track mattes ($alphaMatteCount) are skipped in non-tiled GLSL '
        'mode.',
      );
    }

    int longDashCount = 0;
    for (final IrPaint p in doc.paints) {
      if (p.dashArray != null && p.dashArray!.length > 2) {
        longDashCount++;
      }
    }
    for (final IrTrack tr in tracks) {
      if (tr.property == AnimatedProperty.dashArray &&
          tr.keyframes.any(
            (IrKeyframe k) => (k.floatListValue?.length ?? 0) > 2,
          )) {
        longDashCount++;
      }
    }
    if (longDashCount > 0) {
      warnings.add(
        'Multi-segment dash arrays (> 2 entries, $longDashCount occurrence(s)) '
        'are truncated to the first [dash, gap] pair in GLSL mode.',
      );
    }

    if (doc.compositions.any((IrComposition c) => !c.clipToBounds)) {
      warnings.add(
        'Composition clipToBounds == false is ignored in GLSL mode; output is '
        'always clipped to artboard bounds.',
      );
    }

    if (doc.stateMachines.isNotEmpty) {
      warnings.add(
        'State machines (${doc.stateMachines.length}) are omitted in GLSL mode.',
      );
    }
    if (doc.viewModels.isNotEmpty ||
        doc.viewModelInstances.isNotEmpty ||
        doc.viewModelEnums.isNotEmpty ||
        doc.vmTransitionConditions.isNotEmpty ||
        doc.vmListenerActions.isNotEmpty) {
      warnings.add(
        'Rive ViewModels (${doc.viewModels.length} def(s), '
        '${doc.viewModelInstances.length} instance(s)) are omitted in GLSL '
        'mode.',
      );
    }
    if (doc.dataBindings.isNotEmpty) {
      warnings.add(
        'Data bindings (${doc.dataBindings.length}) are omitted in GLSL mode.',
      );
    }
    if (doc.artboardLists.isNotEmpty) {
      warnings.add(
        'Artboard lists (${doc.artboardLists.length}) are omitted in GLSL mode.',
      );
    }
    if (doc.nestedStateMachines.isNotEmpty) {
      warnings.add(
        'Nested state machines (${doc.nestedStateMachines.length}) are omitted '
        'in GLSL mode.',
      );
    }
    if (doc.followPaths.isNotEmpty) {
      warnings.add(
        'Follow-path constraints (${doc.followPaths.length}) are omitted in '
        'GLSL mode.',
      );
    }
    if (doc.liveConstraints.isNotEmpty) {
      warnings.add(
        'Live constraints (${doc.liveConstraints.length}) are omitted in GLSL '
        'mode.',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Per-pass draw collection & dead-node / dead-path pruning
  // ---------------------------------------------------------------------------

  bool _isTrackAlwaysZero(int trackIdx, _EmitState st) {
    final IrTrack tr = st.tracks[trackIdx];
    if (tr.keyframes.isEmpty) return true;
    return switch (tr.valueType) {
      KeyframeValueType.boolVal =>
        tr.keyframes.every((IrKeyframe k) => !k.boolValue),
      KeyframeValueType.intVal =>
        tr.keyframes.every((IrKeyframe k) => k.intValue == 0),
      KeyframeValueType.scalar =>
        tr.keyframes.every((IrKeyframe k) => k.scalarValue <= 0.002),
      _ => false,
    };
  }

  void _collectDrawPasses({
    required int compIdx,
    required IrComposition comp,
    required int nodeIdx,
    required List<List<int>> children,
    required List<_AncestorStep> ancestors,
    required List<_DrawPass> out,
    required _EmitState st,
  }) {
    final IrNode node = comp.nodes[nodeIdx];
    if (node.isMatteSource) return;

    final int? visTrack = st.lookup(
      TrackTargetKind.node,
      compIdx,
      nodeIdx,
      AnimatedProperty.visible,
    );
    if (!node.visible && visTrack == null) return;
    if (visTrack != null && _isTrackAlwaysZero(visTrack, st)) return;

    final int? opTrack = st.lookup(
      TrackTargetKind.node,
      compIdx,
      nodeIdx,
      AnimatedProperty.opacity,
    );
    if (opTrack == null && node.opacity <= 0.002) return;
    if (opTrack != null && _isTrackAlwaysZero(opTrack, st)) return;

    final List<_AncestorStep> nextChain = <_AncestorStep>[
      ...ancestors,
      _AncestorStep(nodeIdx: nodeIdx, requiredSoloChild: null),
    ];

    if (node.kind == NodeKind.shape &&
        node.geometryIds.isNotEmpty &&
        node.paintIds.isNotEmpty) {
      for (final int pid in node.paintIds) {
        if (pid >= st.doc.paints.length) continue;
        final IrPaint paint = st.doc.paints[pid];
        final int? pOpTr = st.lookup(
          TrackTargetKind.paint,
          0,
          pid,
          AnimatedProperty.opacity,
        );
        if (pOpTr == null && paint.opacity <= 0.002) continue;
        if (pOpTr != null && _isTrackAlwaysZero(pOpTr, st)) continue;

        final bool isCompoundEvenOdd = paint.style == CodecPaintStyle.fill &&
            node.geometryIds.length > 1 &&
            node.geometryIds.any(
              (int id) =>
                  id < st.doc.geometries.length &&
                  st.doc.geometries[id].fillRule == PathFillRule.evenOdd,
            );
        if (isCompoundEvenOdd) {
          out.add(
            _DrawPass(
              chain: nextChain,
              paintId: pid,
              geomIds: node.geometryIds,
              isCompoundEvenOdd: true,
            ),
          );
          continue;
        }

        for (final int gid in node.geometryIds) {
          if (gid >= st.doc.geometries.length) continue;
          final IrGeometry g = st.doc.geometries[gid];
          // Skip empty fill passes on open 2-point stroke-only paths.
          if (paint.style == CodecPaintStyle.fill &&
              g.kind == GeometryKind.staticPath &&
              !_hasAnyClosedFillSubpath(g, st.effectiveTolerance)) {
            continue;
          }
          out.add(
            _DrawPass(
              chain: nextChain,
              paintId: pid,
              geomIds: <int>[gid],
              isCompoundEvenOdd: false,
            ),
          );
        }
      }
    }

    final List<int> kids = children[nodeIdx];
    if (node.kind == NodeKind.solo && kids.isNotEmpty) {
      for (int ki = 0; ki < kids.length; ki++) {
        final List<_AncestorStep> soloChain = <_AncestorStep>[
          ...ancestors,
          _AncestorStep(nodeIdx: nodeIdx, requiredSoloChild: ki),
        ];
        _collectDrawPasses(
          compIdx: compIdx,
          comp: comp,
          nodeIdx: kids[ki],
          children: children,
          ancestors: soloChain,
          out: out,
          st: st,
        );
      }
    } else {
      for (final int c in kids) {
        _collectDrawPasses(
          compIdx: compIdx,
          comp: comp,
          nodeIdx: c,
          children: children,
          ancestors: nextChain,
          out: out,
          st: st,
        );
      }
    }
  }

  bool _hasAnyClosedFillSubpath(IrGeometry g, double tol) {
    for (final List<(double, double)> poly
        in _flattenPath(g.verbs, g.coordinates, tol)) {
      if (poly.length >= 3) return true;
    }
    return false;
  }

  // ---------------------------------------------------------------------------
  // Tiled per-pass case emitter (hoists all path loops & single masks!)
  // ---------------------------------------------------------------------------

  void _emitDrawPassCase({
    required int compIdx,
    required IrComposition comp,
    required _DrawPass pass,
    required StringBuffer buf,
    required _EmitState st,
  }) {
    final List<_AncestorStep> chain = pass.chain;
    const String ind = '        ';

    // 1. Visibility, range, and solo guards (`break;` leaves `kind = 0`).
    for (final _AncestorStep step in chain) {
      final IrNode n = comp.nodes[step.nodeIdx];
      final bool hasIn = n.inFrame.isFinite &&
          n.inFrame > st.inPoint + 1e-4 &&
          n.inFrame > -1e6;
      final bool hasOut = n.outFrame.isFinite &&
          n.outFrame < st.outPoint - 1e-4 &&
          n.outFrame < 1e6;
      if (hasIn && hasOut) {
        buf.writeln(
          '${ind}if (uFrame < ${_f(n.inFrame)} || uFrame >= ${_f(n.outFrame)}) break;',
        );
      } else if (hasIn) {
        buf.writeln('${ind}if (uFrame < ${_f(n.inFrame)}) break;');
      } else if (hasOut) {
        buf.writeln('${ind}if (uFrame >= ${_f(n.outFrame)}) break;');
      }
      final int? visTr = st.lookup(
        TrackTargetKind.node,
        compIdx,
        step.nodeIdx,
        AnimatedProperty.visible,
      );
      if (visTr != null) {
        final String vExpr = _trackExpr(visTr, st);
        buf.writeln('${ind}if ($vExpr <= 0.5) break;');
      }
      if (step.requiredSoloChild != null) {
        final int? soloTr = st.lookup(
          TrackTargetKind.node,
          compIdx,
          step.nodeIdx,
          AnimatedProperty.soloActiveChild,
        );
        final String sExpr = soloTr != null
            ? 'int(floor(${_trackExpr(soloTr, st)} + 0.5))'
            : '${n.soloActiveChild}';
        buf.writeln('${ind}if ($sExpr != ${step.requiredSoloChild}) break;');
      }
    }

    // 2. Check leaf effects early so we know whether opacity/matrix can be hoisted.
    final IrNode leaf = comp.nodes[chain.last.nodeIdx];
    final IrPaint paint = st.doc.paints[pass.paintId];
    int? trimFxId;
    int? repeaterFxId;
    for (final int fxId in leaf.effectIds) {
      if (fxId < st.doc.effects.length) {
        final EffectKind k = st.doc.effects[fxId].kind;
        if (k == EffectKind.trimPath) trimFxId = fxId;
        if (k == EffectKind.repeater) repeaterFxId = fxId;
      }
    }
    final bool hasRepeater = repeaterFxId != null &&
        st.doc.effects[repeaterFxId].params.length >= 11 &&
        st.doc.effects[repeaterFxId].params[0].round().clamp(1, 32) > 1;

    // 3. Composed opacity across ancestor chain + paint opacity (hoist single
    //    multi-keyframe opacity track to single-site `opTr` when possible).
    double staticOpMul = 1.0;
    final List<int> dynOpTracks = <int>[];
    for (final _AncestorStep step in chain) {
      final IrNode n = comp.nodes[step.nodeIdx];
      final int? tr = st.lookup(
        TrackTargetKind.node,
        compIdx,
        step.nodeIdx,
        AnimatedProperty.opacity,
      );
      if (tr != null) {
        if (st.tracks[tr].keyframes.length == 1) {
          staticOpMul *=
              st.tracks[tr].keyframes.first.scalarValue.clamp(0.0, 1.0);
        } else {
          dynOpTracks.add(tr);
        }
      } else {
        staticOpMul *= n.opacity.clamp(0.0, 1.0);
      }
    }
    final int? pOpTr = st.lookup(
      TrackTargetKind.paint,
      0,
      pass.paintId,
      AnimatedProperty.opacity,
    );
    if (pOpTr != null) {
      if (st.tracks[pOpTr].keyframes.length == 1) {
        staticOpMul *=
            st.tracks[pOpTr].keyframes.first.scalarValue.clamp(0.0, 1.0);
      } else {
        dynOpTracks.add(pOpTr);
      }
    } else {
      staticOpMul *= paint.opacity.clamp(0.0, 1.0);
    }

    if (staticOpMul <= 0.002) {
      return;
    }

    if (!hasRepeater &&
        dynOpTracks.length == 1 &&
        _needsTableLookup(st.tracks[dynOpTracks.first])) {
      final int slot = _packScalarTrackSlot(dynOpTracks.first, st);
      st.usedHoistedOpTr = true;
      st.needsEvalScalar = true;
      buf.writeln('${ind}evalOp = ${_f(staticOpMul)};');
      buf.writeln('${ind}opTr = $slot;');
    } else if (dynOpTracks.isEmpty) {
      buf.writeln('${ind}evalOp = ${_f(staticOpMul)};');
    } else {
      final List<String> parts = <String>[
        if ((staticOpMul - 1.0).abs() > 1e-4) _f(staticOpMul),
        for (final int tr in dynOpTracks)
          'clamp(${_trackExpr(tr, st)}, 0.0, 1.0)',
      ];
      buf.writeln('${ind}evalOp = ${parts.join(' * ')};');
      buf.writeln('${ind}if (evalOp <= 0.002) break;');
    }

    // 4. Determine whether all masks on the chain can use the hoisted single-mask
    //    slot (0 masks, or 1 staticPath/polystar mask).
    final List<(int chainIdx, IrMask mask)> activeMasks = <(int, IrMask)>[];
    for (int ci = 0; ci < chain.length; ci++) {
      final IrNode n = comp.nodes[chain[ci].nodeIdx];
      for (final IrMask m in n.masks) {
        if (m.mode != MaskMode.none &&
            m.geometryId < st.doc.geometries.length) {
          activeMasks.add((ci, m));
        }
      }
    }
    int? hoistedMaskChainIdx;
    int? hoistedMaskPathId;
    bool hoistedMaskInv = false;
    if (activeMasks.length == 1) {
      final (int mCi, IrMask m) = activeMasks.first;
      final IrGeometry mg = st.doc.geometries[m.geometryId];
      if (m.opacity >= 0.9999 &&
          (mg.kind == GeometryKind.staticPath ||
              mg.kind == GeometryKind.polystar)) {
        final IrGeometry pathG =
            mg.kind == GeometryKind.polystar ? bakeParametricToPath(mg) : mg;
        final int pid = _packFillPath(m.geometryId, pathG, st);
        if (pid >= 0) {
          hoistedMaskChainIdx = mCi;
          hoistedMaskPathId = pid;
          hoistedMaskInv =
              m.mode == MaskMode.subtract ? !m.inverted : m.inverted;
        }
      }
    }

    final bool hasMatteInChain = chain.any((c) {
      final IrNode n = comp.nodes[c.nodeIdx];
      return (n.matteMode == MatteMode.alpha ||
              n.matteMode == MatteMode.alphaInverted) &&
          n.matteSourceNodeId >= 0;
    });

    // 5. Fast-path: hoist single pure `affineMatrix` track (e.g. SVGA sprites)
    //    out of `switch (id)` into single-site `matTr` evaluation!
    int? hoistedMatTrackIdx;
    if (activeMasks.isEmpty &&
        !hasMatteInChain &&
        !hasRepeater &&
        paint.shaderId == null) {
      int dynCount = 0;
      int? candTr;
      bool allOthersIdentity = true;
      for (int ci = 0; ci < chain.length; ci++) {
        final int nIdx = chain[ci].nodeIdx;
        final IrNode n = comp.nodes[nIdx];
        final Affine2D? stAff = _tryStaticNodeAffine(compIdx, nIdx, n, st);
        if (stAff != null) {
          if (!stAff.isIdentity) allOthersIdentity = false;
        } else {
          dynCount++;
          final int? mTr = st.lookup(
            TrackTargetKind.node,
            compIdx,
            nIdx,
            AnimatedProperty.affineMatrix,
          );
          if (mTr != null &&
              n.motionPathGeometryId == null &&
              st.tracks[mTr].keyframes.length > 1) {
            candTr = mTr;
          }
        }
      }
      if (dynCount == 1 && candTr != null && allOthersIdentity) {
        hoistedMatTrackIdx = candTr;
      }
    }

    final int uid = st.nextUid();
    if (hoistedMatTrackIdx != null) {
      final int slot = _packMatTrackSlot(hoistedMatTrackIdx, st);
      st.usedHoistedMatTr = true;
      st.needsEvalMat = true;
      buf.writeln('${ind}matTr = $slot;');
    } else {
      // Walk ancestor chain, folding & pre-inverting static transforms!
      final String mVar = 'm_$uid';
      bool matDeclared = false;
      Affine2D pendingStatic = Affine2D.identity;

      void flushStaticToMat() {
        if (pendingStatic.isIdentity) return;
        final String mLit = _affineToMat3(pendingStatic);
        if (!matDeclared) {
          buf.writeln('${ind}mat3 $mVar = $mLit;');
          matDeclared = true;
        } else {
          buf.writeln('$ind$mVar = $mVar * $mLit;');
        }
        pendingStatic = Affine2D.identity;
      }

      void emitLocalPoint(String pTarget, String aaTarget, int stepUid) {
        if (!matDeclared) {
          if (pendingStatic.isIdentity) {
            buf.writeln('$ind$pTarget = pRoot;');
            buf.writeln('$ind$aaTarget = aaRoot;');
            return;
          }
          final Affine2D? inv = _invertAffine(pendingStatic);
          if (inv != null) {
            final double aaScale = math.sqrt(
              0.5 *
                  (inv.a * inv.a +
                      inv.b * inv.b +
                      inv.c * inv.c +
                      inv.d * inv.d),
            );
            if (inv.b.abs() < 1e-6 && inv.c.abs() < 1e-6) {
              buf.writeln(
                '$ind$pTarget = pRoot * vec2(${_f(inv.a)}, ${_f(inv.d)}) + vec2(${_f(inv.tx)}, ${_f(inv.ty)});',
              );
            } else {
              buf.writeln(
                '$ind$pTarget = vec2(${_f(inv.a)} * pRoot.x + ${_f(inv.c)} * pRoot.y + ${_f(inv.tx)}, '
                '${_f(inv.b)} * pRoot.x + ${_f(inv.d)} * pRoot.y + ${_f(inv.ty)});',
              );
            }
            buf.writeln('$ind$aaTarget = aaRoot * ${_f(aaScale)};');
            return;
          }
        }
        flushStaticToMat();
        buf.writeln('${ind}mat3 inv_$stepUid = invAffine($mVar);');
        buf.writeln('$ind$pTarget = (inv_$stepUid * vec3(pRoot, 1.0)).xy;');
        buf.writeln(
          '$ind$aaTarget = aaRoot * sqrt(0.5 * (dot(inv_$stepUid[0].xy, inv_$stepUid[0].xy) + dot(inv_$stepUid[1].xy, inv_$stepUid[1].xy)));',
        );
      }

      for (int ci = 0; ci < chain.length; ci++) {
        final int nIdx = chain[ci].nodeIdx;
        final IrNode n = comp.nodes[nIdx];
        final bool isLeaf = ci == chain.length - 1;
        final Affine2D? staticLocal =
            _tryStaticNodeAffine(compIdx, nIdx, n, st);

        if (staticLocal != null) {
          pendingStatic = pendingStatic.multiply(staticLocal);
        } else {
          flushStaticToMat();
          final String dynMat = _nodeMatrixExpr(compIdx, nIdx, n, st);
          if (dynMat != 'mat3(1.0)') {
            if (!matDeclared) {
              buf.writeln('${ind}mat3 $mVar = $dynMat;');
              matDeclared = true;
            } else {
              buf.writeln('$ind$mVar = $mVar * ($dynMat);');
            }
          }
        }

        if (hoistedMaskChainIdx == ci && hoistedMaskPathId != null) {
          st.usedHoistedMask = true;
          st.usesPathTable = true;
          st.needsEvalFillSegs = true;
          emitLocalPoint('maskP', 'maskAA', st.nextUid());
          buf.writeln('${ind}maskPathId = $hoistedMaskPathId;');
          if (hoistedMaskInv) {
            buf.writeln('${ind}maskInv = true;');
          }
        } else if (n.masks.isNotEmpty) {
          final int stepUid = st.nextUid();
          buf.writeln('${ind}vec2 mp_$stepUid;');
          buf.writeln('${ind}float maa_$stepUid;');
          emitLocalPoint('mp_$stepUid', 'maa_$stepUid', stepUid);
          final String mskVar = 'msk_$stepUid';
          _emitMasks(n.masks, mskVar, 'mp_$stepUid', 'maa_$stepUid', buf, st,
              indent: ind);
          buf.writeln('${ind}evalOp *= $mskVar;');
          buf.writeln('${ind}if (evalOp <= 0.002) break;');
        }

        // Alpha track matte (e.g. Rive ClippingShape `__clip_matte_*` nodes)
        if ((n.matteMode == MatteMode.alpha ||
                n.matteMode == MatteMode.alphaInverted) &&
            n.matteSourceNodeId >= 0) {
          final int srcIdx = comp.nodes.indexWhere(
            (IrNode cand) => cand.id == n.matteSourceNodeId,
          );
          if (srcIdx >= 0) {
            final List<List<int>> matteShapeChains = <List<int>>[];
            void collectMatteShapes(int idx, List<int> prefix) {
              final IrNode mn = comp.nodes[idx];
              final List<int> nextPrefix = <int>[...prefix, idx];
              if (mn.kind == NodeKind.shape && mn.geometryIds.isNotEmpty) {
                matteShapeChains.add(nextPrefix);
              }
              for (int k = 0; k < comp.nodes.length; k++) {
                if (comp.nodes[k].parentId == mn.id) {
                  collectMatteShapes(k, nextPrefix);
                }
              }
            }

            // Matte sources with `parentId < 0` are evaluated in the target
            // node's parent coordinate space (matching `AnimationRenderer` and
            // `FlutterGpuBackend`).
            final List<int> srcAncestors = <int>[];
            if (comp.nodes[srcIdx].parentId < 0) {
              for (int ai = 0; ai < ci; ai++) {
                srcAncestors.add(chain[ai].nodeIdx);
              }
            } else {
              int curParentId = comp.nodes[srcIdx].parentId;
              while (curParentId >= 0) {
                final int pIdx = comp.nodes.indexWhere(
                  (IrNode cand) => cand.id == curParentId,
                );
                if (pIdx < 0) break;
                srcAncestors.insert(0, pIdx);
                curParentId = comp.nodes[pIdx].parentId;
              }
            }
            collectMatteShapes(srcIdx, srcAncestors);

            if (matteShapeChains.isNotEmpty) {
              final int matteUid = st.nextUid();
              final String matteCovVar = 'matteCov_$matteUid';
              buf.writeln('${ind}float $matteCovVar = 0.0;');
              for (int mci = 0; mci < matteShapeChains.length; mci++) {
                final List<int> mChain = matteShapeChains[mci];
                final IrNode mLeaf = comp.nodes[mChain.last];
                final List<int> packedPids = <int>[];
                for (final int mgid in mLeaf.geometryIds) {
                  if (mgid < 0 || mgid >= st.doc.geometries.length) continue;
                  final IrGeometry mg = st.doc.geometries[mgid];
                  final IrGeometry pathG =
                      (mg.kind == GeometryKind.staticPath ||
                              mg.kind == GeometryKind.morphPath)
                          ? mg
                          : bakeParametricToPath(mg);
                  final int pid = _packFillPath(mgid, pathG, st);
                  if (pid >= 0) packedPids.add(pid);
                }
                if (packedPids.isEmpty) continue;
                st.usesPathTable = true;
                st.needsEvalFillSegs = true;
                final int subUid = st.nextUid();
                Affine2D mStatic = Affine2D.identity;
                bool mDyn = false;
                for (final int mNodeIdx in mChain) {
                  final Affine2D? sa = _tryStaticNodeAffine(
                    compIdx,
                    mNodeIdx,
                    comp.nodes[mNodeIdx],
                    st,
                  );
                  if (sa != null) {
                    mStatic = mStatic.multiply(sa);
                  } else {
                    mDyn = true;
                    break;
                  }
                }
                final String mpVar = 'mtp_$subUid';
                final String maaVar = 'mtaa_$subUid';
                if (!mDyn) {
                  final Affine2D? inv = _invertAffine(mStatic);
                  if (inv == null) continue;
                  final double aaScale = math.sqrt(
                    0.5 *
                        (inv.a * inv.a +
                            inv.b * inv.b +
                            inv.c * inv.c +
                            inv.d * inv.d),
                  );
                  buf.writeln(
                    '${ind}vec2 $mpVar = vec2(${_f(inv.a)} * pRoot.x + ${_f(inv.c)} * pRoot.y + ${_f(inv.tx)}, '
                    '${_f(inv.b)} * pRoot.x + ${_f(inv.d)} * pRoot.y + ${_f(inv.ty)});',
                  );
                  buf.writeln('${ind}float $maaVar = aaRoot * ${_f(aaScale)};');
                } else {
                  final String mmVar = 'mm_$subUid';
                  buf.writeln('${ind}mat3 $mmVar = mat3(1.0);');
                  for (final int mNodeIdx in mChain) {
                    final String dm = _nodeMatrixExpr(
                      compIdx,
                      mNodeIdx,
                      comp.nodes[mNodeIdx],
                      st,
                    );
                    if (dm != 'mat3(1.0)') {
                      buf.writeln('$ind$mmVar = $mmVar * ($dm);');
                    }
                  }
                  buf.writeln('${ind}mat3 minv_$subUid = invAffine($mmVar);');
                  buf.writeln(
                      '${ind}vec2 $mpVar = (minv_$subUid * vec3(pRoot, 1.0)).xy;');
                  buf.writeln(
                    '${ind}float $maaVar = aaRoot * sqrt(0.5 * (dot(minv_$subUid[0].xy, minv_$subUid[0].xy) + dot(minv_$subUid[1].xy, minv_$subUid[1].xy)));',
                  );
                }
                for (final int pid in packedPids) {
                  buf.writeln(
                    '$ind$matteCovVar = max($matteCovVar, covFill(evalFillSegs($mpVar, PATH_META[$pid].x, PATH_META[$pid].y, PATH_META[$pid].z != 0), $maaVar));',
                  );
                }
              }
              if (n.matteMode == MatteMode.alphaInverted) {
                buf.writeln('$ind$matteCovVar = 1.0 - $matteCovVar;');
              }
              buf.writeln('${ind}evalOp *= $matteCovVar;');
              buf.writeln('${ind}if (evalOp <= 0.002) break;');
            }
          }
        }

        if (isLeaf) {
          emitLocalPoint('evalP', 'evalAA', uid);
        }
      }
    }

    // Fallback: Repeater pass evaluates inline inside its dynamic `for` loop.
    if (hasRepeater) {
      if (hoistedMaskPathId != null) {
        // Evaluate single mask before repeater loop so repeater uses masked evalOp.
        buf.writeln('${ind}if (maskPathId >= 0) {');
        buf.writeln('$ind  vec4 mb = PATH_BBOX[maskPathId];');
        buf.writeln('$ind  ivec4 mm = PATH_META[maskPathId];');
        buf.writeln('$ind  float mp = 1.5 * maskAA;');
        buf.writeln('$ind  float mc = 0.0;');
        buf.writeln(
          '$ind  if (maskP.x >= mb.x - mp && maskP.x <= mb.z + mp && maskP.y >= mb.y - mp && maskP.y <= mb.w + mp) '
          'mc = covFill(evalFillSegs(maskP, mm.x, mm.y, mm.z != 0), maskAA);',
        );
        buf.writeln('$ind  evalOp *= maskInv ? (1.0 - mc) : mc;');
        buf.writeln('$ind  maskPathId = -1;');
        buf.writeln('$ind  if (evalOp <= 0.002) break;');
        buf.writeln('$ind}');
      }
      _emitInlinePassDraw(
        node: leaf,
        pass: pass,
        uid: uid,
        pVar: 'evalP',
        aaVar: 'evalAA',
        opExpr: 'evalOp',
        trimFxId: trimFxId,
        repeaterFxId: repeaterFxId,
        buf: buf,
        st: st,
        indent: ind,
      );
      return; // `kind` stays 0 (already blended into `acc`)!
    }

    // 6. Hoisted single-site pass setup!
    st.shapeCount++;
    final String colorExpr = _paintColorExpr(pass.paintId, paint, 'evalP', st);
    buf.writeln('${ind}evalCol = $colorExpr;');

    CodecBlendMode chainBlend = CodecBlendMode.srcOver;
    for (final _AncestorStep step in pass.chain) {
      final CodecBlendMode b = comp.nodes[step.nodeIdx].blendMode;
      if (b != CodecBlendMode.srcOver) chainBlend = b;
    }
    final CodecBlendMode blend = paint.blendMode != CodecBlendMode.srcOver
        ? paint.blendMode
        : chainBlend;
    final int blendCode = _blendModeCode(blend);
    if (blendCode != 0) {
      st.usedNonOverBlend = true;
      if (blendCode >= 4) st.usedAdvancedBlends = true;
      buf.writeln('${ind}evalBlend = $blendCode;');
    }

    if (pass.isCompoundEvenOdd) {
      final int pid =
          _packCompoundFillPath(pass.geomIds, PathFillRule.evenOdd, st);
      if (pid < 0) return;
      st.usedKinds.add(_EvalKind.fillSegs);
      st.usesPathTable = true;
      st.needsEvalFillSegs = true;
      buf.writeln('${ind}kind = ${_EvalKind.fillSegs}; pathId = $pid;');
      return;
    }

    final int gid = pass.geomIds.first;
    final IrGeometry g = st.doc.geometries[gid];

    if (paint.style == CodecPaintStyle.fill) {
      switch (g.kind) {
        case GeometryKind.rect:
          final (String ctr, String hs, String rad) =
              _rectParamExprs(gid, g, st);
          st.usedKinds.add(_EvalKind.rrectFill);
          st.usesEvalA = true;
          st.usesEvalB = true;
          buf
            ..writeln('${ind}evalA = vec4($ctr, $hs);')
            ..writeln('${ind}evalB = $rad;')
            ..writeln('${ind}kind = ${_EvalKind.rrectFill};');

        case GeometryKind.ellipse:
          final (String ctr, String rx, String ry) =
              _ellipseParamExprs(gid, g, st);
          st.usedKinds.add(_EvalKind.ellipseFill);
          st.usesEvalA = true;
          buf
            ..writeln('${ind}evalA = vec4($ctr, $rx, $ry);')
            ..writeln('${ind}kind = ${_EvalKind.ellipseFill};');

        case GeometryKind.polystar:
        case GeometryKind.staticPath:
          final IrGeometry pathG =
              g.kind == GeometryKind.polystar ? bakeParametricToPath(g) : g;
          final int pid = _packFillPath(gid, pathG, st);
          if (pid < 0) return;
          st.usedKinds.add(_EvalKind.fillSegs);
          st.usesPathTable = true;
          st.needsEvalFillSegs = true;
          buf.writeln('${ind}kind = ${_EvalKind.fillSegs}; pathId = $pid;');

        case GeometryKind.uvMesh:
          break;

        case GeometryKind.morphPath:
          final int? morphTr = st.lookup(
            TrackTargetKind.geometry,
            0,
            gid,
            AnimatedProperty.pathVertices,
          );
          if (morphTr == null) {
            final int pid = _packFillPath(gid, g, st);
            if (pid < 0) return;
            st.usedKinds.add(_EvalKind.fillSegs);
            st.usesPathTable = true;
            st.needsEvalFillSegs = true;
            buf.writeln('${ind}kind = ${_EvalKind.fillSegs}; pathId = $pid;');
          } else {
            final int pid = _packMorphPath(gid, g, st.tracks[morphTr], st);
            if (pid < 0) return;
            st.usedKinds.add(_EvalKind.morphFill);
            st.usesPathTable = true;
            st.needsEvalMorph = true;
            buf.writeln('${ind}kind = ${_EvalKind.morphFill}; pathId = $pid;');
          }
      }
      return;
    }

    // Stroke pass
    final int? swTr = st.lookup(
      TrackTargetKind.paint,
      0,
      pass.paintId,
      AnimatedProperty.strokeWidth,
    );
    if (swTr == null && paint.strokeWidth <= 1e-4) {
      return;
    }
    final String swExpr = _paintScalarExpr(
      pass.paintId,
      AnimatedProperty.strokeWidth,
      paint.strokeWidth,
      st,
    );
    final String hwExpr = '0.5 * ($swExpr)';
    final int? dashArrTr = st.lookup(
      TrackTargetKind.paint,
      0,
      pass.paintId,
      AnimatedProperty.dashArray,
    );
    final bool hasDash =
        (paint.dashArray != null && paint.dashArray!.isNotEmpty) ||
            dashArrTr != null;

    if (hasDash) {
      final IrGeometry pathG = (g.kind == GeometryKind.staticPath ||
              g.kind == GeometryKind.morphPath)
          ? g
          : bakeParametricToPath(g);
      final int pid = _packDashPath(gid, pathG, st);
      if (pid < 0) return;
      final (String dashLenExpr, String periodExpr) =
          _paintDashExprs(pass.paintId, paint, st);
      final String dashOffExpr = _paintScalarExpr(
        pass.paintId,
        AnimatedProperty.dashOffset,
        paint.dashOffset,
        st,
      );
      st.usedKinds.add(_EvalKind.dashSegs);
      st.usesPathTable = true;
      st.usesEvalA = true;
      st.usesEvalC = true;
      st.needsEvalDashSegs = true;
      final bool isButtDash = paint.strokeCap == CodecStrokeCap.butt;
      if (isButtDash) {
        st.needsEvalDashSegsButt = true;
      }
      buf
        ..writeln(
          '${ind}evalA = vec4($hwExpr, $dashLenExpr, $periodExpr, $dashOffExpr);',
        )
        ..writeln('${ind}evalC = ${isButtDash ? '0.0' : '1.0'};')
        ..writeln('${ind}kind = ${_EvalKind.dashSegs}; pathId = $pid;');
      return;
    }

    if (trimFxId != null) {
      final IrEffect fx = st.doc.effects[trimFxId];
      final String tsExpr = _effectScalarExpr(
        trimFxId,
        AnimatedProperty.trimStart,
        fx.params.isNotEmpty ? fx.params[0] : 0.0,
        st,
      );
      final String teExpr = _effectScalarExpr(
        trimFxId,
        AnimatedProperty.trimEnd,
        fx.params.length > 1 ? fx.params[1] : 1.0,
        st,
      );
      final String toExpr = _effectScalarExpr(
        trimFxId,
        AnimatedProperty.trimOffset,
        fx.params.length > 2 ? fx.params[2] : 0.0,
        st,
      );
      if (g.kind == GeometryKind.ellipse) {
        final (String ctr, String rx, String ry) =
            _ellipseParamExprs(gid, g, st);
        if (rx == ry) {
          st.usedKinds.add(_EvalKind.trimCircle);
          st.usesEvalA = true;
          st.usesEvalT = true;
          buf
            ..writeln('${ind}evalA = vec4($ctr, $rx, $hwExpr);')
            ..writeln('${ind}evalT = vec3($tsExpr, $teExpr, $toExpr);')
            ..writeln('${ind}kind = ${_EvalKind.trimCircle};');
          return;
        }
      }
      final IrGeometry pathG = (g.kind == GeometryKind.staticPath ||
              g.kind == GeometryKind.morphPath)
          ? g
          : bakeParametricToPath(g);
      final int pid = _packTrimPath(gid, pathG, st);
      if (pid < 0) return;
      st.usedKinds.add(_EvalKind.trimSegs);
      st.usesPathTable = true;
      st.usesEvalA = true;
      st.needsEvalTrimSegs = true;
      buf
        ..writeln('${ind}evalA = vec4($hwExpr, $tsExpr, $teExpr, $toExpr);')
        ..writeln('${ind}kind = ${_EvalKind.trimSegs}; pathId = $pid;');
      return;
    }

    switch (g.kind) {
      case GeometryKind.rect:
        final (String ctr, String hs, String rad) = _rectParamExprs(gid, g, st);
        st.usedKinds.add(_EvalKind.rrectStroke);
        st.usesEvalA = true;
        st.usesEvalB = true;
        st.usesEvalC = true;
        buf
          ..writeln('${ind}evalA = vec4($ctr, $hs);')
          ..writeln('${ind}evalB = $rad;')
          ..writeln('${ind}evalC = $hwExpr;')
          ..writeln('${ind}kind = ${_EvalKind.rrectStroke};');

      case GeometryKind.ellipse:
        final (String ctr, String rx, String ry) =
            _ellipseParamExprs(gid, g, st);
        st.usedKinds.add(_EvalKind.ellipseStroke);
        st.usesEvalA = true;
        st.usesEvalC = true;
        buf
          ..writeln('${ind}evalA = vec4($ctr, $rx, $ry);')
          ..writeln('${ind}evalC = $hwExpr;')
          ..writeln('${ind}kind = ${_EvalKind.ellipseStroke};');

      case GeometryKind.polystar:
      case GeometryKind.staticPath:
        final IrGeometry pathG =
            g.kind == GeometryKind.polystar ? bakeParametricToPath(g) : g;
        final int pid = _packStrokePath(gid, pathG, st);
        if (pid < 0) return;
        st.usedKinds.add(_EvalKind.strokeSegs);
        st.usesPathTable = true;
        st.usesEvalA = true;
        st.needsEvalStrokeSegs = true;
        final int capCode = _strokeCapCode(paint.strokeCap);
        if (capCode != 1) st.needsEvalStrokeSegsCap = true;
        buf
          ..writeln('${ind}evalA.x = $hwExpr;')
          ..writeln('${ind}evalA.y = ${_f(capCode.toDouble())};')
          ..writeln('${ind}kind = ${_EvalKind.strokeSegs}; pathId = $pid;');

      case GeometryKind.uvMesh:
        break;

      case GeometryKind.morphPath:
        final int? morphTr = st.lookup(
          TrackTargetKind.geometry,
          0,
          gid,
          AnimatedProperty.pathVertices,
        );
        if (morphTr == null) {
          final int pid = _packStrokePath(gid, g, st);
          if (pid < 0) return;
          st.usedKinds.add(_EvalKind.strokeSegs);
          st.usesPathTable = true;
          st.usesEvalA = true;
          st.needsEvalStrokeSegs = true;
          final int capCode = _strokeCapCode(paint.strokeCap);
          if (capCode != 1) st.needsEvalStrokeSegsCap = true;
          buf
            ..writeln('${ind}evalA.x = $hwExpr;')
            ..writeln('${ind}evalA.y = ${_f(capCode.toDouble())};')
            ..writeln('${ind}kind = ${_EvalKind.strokeSegs}; pathId = $pid;');
        } else {
          final int pid = _packMorphPath(gid, g, st.tracks[morphTr], st);
          if (pid < 0) return;
          st.usedKinds.add(_EvalKind.morphStroke);
          st.usesPathTable = true;
          st.usesEvalA = true;
          st.needsEvalMorphStroke = true;
          final int capCode = _strokeCapCode(paint.strokeCap);
          buf
            ..writeln('${ind}evalA.x = $hwExpr;')
            ..writeln('${ind}evalA.y = ${_f(capCode.toDouble())};')
            ..writeln('${ind}kind = ${_EvalKind.morphStroke}; pathId = $pid;');
        }
    }
  }

  /// Inline pass emitter used for Repeater nodes inside tiled mode.
  void _emitInlinePassDraw({
    required IrNode node,
    required _DrawPass pass,
    required int uid,
    required String pVar,
    required String aaVar,
    required String opExpr,
    required int? trimFxId,
    required int repeaterFxId,
    required StringBuffer buf,
    required _EmitState st,
    required String indent,
  }) {
    String trimStartExpr = '0.0';
    String trimEndExpr = '1.0';
    String trimOffExpr = '0.0';
    if (trimFxId != null) {
      final IrEffect fx = st.doc.effects[trimFxId];
      trimStartExpr = _effectScalarExpr(
        trimFxId,
        AnimatedProperty.trimStart,
        fx.params.isNotEmpty ? fx.params[0] : 0.0,
        st,
      );
      trimEndExpr = _effectScalarExpr(
        trimFxId,
        AnimatedProperty.trimEnd,
        fx.params.length > 1 ? fx.params[1] : 1.0,
        st,
      );
      trimOffExpr = _effectScalarExpr(
        trimFxId,
        AnimatedProperty.trimOffset,
        fx.params.length > 2 ? fx.params[2] : 0.0,
        st,
      );
    }

    final List<double> rp = st.doc.effects[repeaterFxId].params;
    final int copies = rp[0].round().clamp(1, 32);
    final String ciVar = 'ci_$uid';
    final String repP = 'rp_$uid';
    final String repOp = 'rop_$uid';
    final String bodyIndent = '$indent  ';

    buf.writeln('${indent}for (int $ciVar = 0; $ciVar < $copies; $ciVar++) {');
    buf.writeln('${bodyIndent}float idx_$uid = float($ciVar) + ${_f(rp[1])};');
    final bool pureRotRep = rp[2].abs() < 1e-5 &&
        rp[3].abs() < 1e-5 &&
        rp[4].abs() < 1e-5 &&
        rp[5].abs() < 1e-5 &&
        (rp[6] - 1.0).abs() < 1e-5 &&
        (rp[7] - 1.0).abs() < 1e-5;
    if (pureRotRep) {
      buf
        ..writeln('${bodyIndent}float ra_$uid = -(${_f(rp[8])}) * idx_$uid;')
        ..writeln(
            '${bodyIndent}float rc_$uid = cos(ra_$uid), rs_$uid = sin(ra_$uid);')
        ..writeln(
          '${bodyIndent}vec2 $repP = vec2(rc_$uid * $pVar.x - rs_$uid * $pVar.y, rs_$uid * $pVar.x + rc_$uid * $pVar.y);',
        );
    } else {
      buf.writeln(
        '${bodyIndent}vec2 $repP = (invAffine(trsMat(vec2(${_f(rp[2])}, ${_f(rp[3])}) * idx_$uid, '
        'vec2(${_f(rp[4])}, ${_f(rp[5])}), '
        'vec2(pow(${_f(rp[6])}, idx_$uid), pow(${_f(rp[7])}, idx_$uid)), '
        '${_f(rp[8])} * idx_$uid)) * vec3($pVar, 1.0)).xy;',
      );
    }
    buf.writeln(
      '${bodyIndent}float $repOp = ($opExpr) * mix(${_f(rp[9])}, ${_f(rp[10])}, float($ciVar) / ${_f(copies.toDouble())});',
    );

    final IrPaint paint = st.doc.paints[pass.paintId];
    final String colorExpr = _paintColorExpr(pass.paintId, paint, repP, st);
    final CodecBlendMode repBlend = paint.blendMode != CodecBlendMode.srcOver
        ? paint.blendMode
        : node.blendMode;
    if (_blendModeCode(repBlend) >= 4) st.usedAdvancedBlends = true;
    final String blendFn = _blendFuncName(repBlend);

    if (pass.isCompoundEvenOdd) {
      st.shapeCount++;
      final String fn =
          _ensureCompoundFillFn(pass.geomIds, PathFillRule.evenOdd, st);
      final String cov = 'covFill($fn($repP, $aaVar), $aaVar)';
      buf.writeln(
          '${bodyIndent}acc = $blendFn(acc, $colorExpr, $cov * $repOp);');
    } else {
      final int gid = pass.geomIds.first;
      st.shapeCount++;
      if (paint.style == CodecPaintStyle.fill) {
        final String? sdExpr = _emitGeometryFillSdf(gid, repP, aaVar, st);
        if (sdExpr != null) {
          final String cov = 'covFill($sdExpr, $aaVar)';
          buf.writeln(
            '${bodyIndent}acc = $blendFn(acc, $colorExpr, $cov * $repOp);',
          );
        }
      } else {
        final int? dashArrTr = st.lookup(
          TrackTargetKind.paint,
          0,
          pass.paintId,
          AnimatedProperty.dashArray,
        );
        final bool hasDash =
            (paint.dashArray != null && paint.dashArray!.isNotEmpty) ||
                dashArrTr != null;
        final (String dashLenExpr, String dashPeriodExpr) =
            hasDash ? _paintDashExprs(pass.paintId, paint, st) : ('0.0', '0.0');
        final String dashOffExpr = hasDash
            ? _paintScalarExpr(
                pass.paintId,
                AnimatedProperty.dashOffset,
                paint.dashOffset,
                st,
              )
            : '0.0';
        final String swExpr = _paintScalarExpr(
          pass.paintId,
          AnimatedProperty.strokeWidth,
          paint.strokeWidth,
          st,
        );
        final String? distExpr = _emitGeometryStrokeDist(
          gid: gid,
          pVar: repP,
          aaVar: aaVar,
          halfWidthExpr: '(0.5 * ($swExpr))',
          hasTrim: trimFxId != null,
          trimStartExpr: trimStartExpr,
          trimEndExpr: trimEndExpr,
          trimOffExpr: trimOffExpr,
          hasDash: hasDash,
          dashLenExpr: dashLenExpr,
          dashPeriodExpr: dashPeriodExpr,
          dashOffExpr: dashOffExpr,
          st: st,
        );
        if (distExpr != null) {
          final String cov = 'covStroke($distExpr, 0.5 * ($swExpr), $aaVar)';
          buf.writeln(
            '${bodyIndent}acc = $blendFn(acc, $colorExpr, $cov * $repOp);',
          );
        }
      }
    }
    buf.writeln('$indent}');
  }

  // ---------------------------------------------------------------------------
  // Conservative animated world-space AABB calculation (per pass!)
  // ---------------------------------------------------------------------------

  (double, double, double, double) _computeConservativeWorldBounds(
    IrComposition comp,
    _DrawPass pass,
    _EmitState st,
  ) {
    final IrNode leaf = comp.nodes[pass.chain.last.nodeIdx];

    double lMinX = double.infinity, lMinY = double.infinity;
    double lMaxX = double.negativeInfinity, lMaxY = double.negativeInfinity;

    void includePt(double x, double y) {
      if (!x.isFinite || !y.isFinite) return;
      if (x < lMinX) lMinX = x;
      if (y < lMinY) lMinY = y;
      if (x > lMaxX) lMaxX = x;
      if (y > lMaxY) lMaxY = y;
    }

    for (final int gid in pass.geomIds) {
      if (gid >= st.doc.geometries.length) continue;
      final IrGeometry g = st.doc.geometries[gid];
      switch (g.kind) {
        case GeometryKind.rect:
          final (double x0, double x1) = _geomScalarBounds(
            gid,
            AnimatedProperty.positionX,
            g.params.isNotEmpty ? g.params[0] : 0.0,
            st,
            vec2Prop: AnimatedProperty.position,
            vec2Comp: 0,
          );
          final (double y0, double y1) = _geomScalarBounds(
            gid,
            AnimatedProperty.positionY,
            g.params.length > 1 ? g.params[1] : 0.0,
            st,
            vec2Prop: AnimatedProperty.position,
            vec2Comp: 1,
          );
          final (double _, double wMax) = _geomScalarBounds(
            gid,
            AnimatedProperty.sizeX,
            g.params.length > 2 ? g.params[2] : 0.0,
            st,
          );
          final (double _, double hMax) = _geomScalarBounds(
            gid,
            AnimatedProperty.sizeY,
            g.params.length > 3 ? g.params[3] : 0.0,
            st,
          );
          includePt(x0, y0);
          includePt(x1 + math.max(0.0, wMax), y1 + math.max(0.0, hMax));
        case GeometryKind.ellipse:
          final (double cx0, double cx1) = _geomScalarBounds(
            gid,
            AnimatedProperty.positionX,
            g.params.isNotEmpty ? g.params[0] : 0.0,
            st,
            vec2Prop: AnimatedProperty.position,
            vec2Comp: 0,
          );
          final (double cy0, double cy1) = _geomScalarBounds(
            gid,
            AnimatedProperty.positionY,
            g.params.length > 1 ? g.params[1] : 0.0,
            st,
            vec2Prop: AnimatedProperty.position,
            vec2Comp: 1,
          );
          final (double _, double rxMax) = _geomScalarBounds(
            gid,
            AnimatedProperty.sizeX,
            g.params.length > 2 ? g.params[2] : 0.0,
            st,
          );
          final (double _, double ryMax) = _geomScalarBounds(
            gid,
            AnimatedProperty.sizeY,
            g.params.length > 3 ? g.params[3] : 0.0,
            st,
          );
          includePt(cx0 - rxMax.abs(), cy0 - ryMax.abs());
          includePt(cx1 + rxMax.abs(), cy1 + ryMax.abs());
        case GeometryKind.polystar:
          final IrGeometry baked = bakeParametricToPath(g);
          for (int i = 0; i + 1 < baked.coordinates.length; i += 2) {
            includePt(baked.coordinates[i], baked.coordinates[i + 1]);
          }
        case GeometryKind.staticPath:
          for (int i = 0; i + 1 < g.coordinates.length; i += 2) {
            includePt(g.coordinates[i], g.coordinates[i + 1]);
          }
        case GeometryKind.morphPath:
        case GeometryKind.uvMesh:
          for (int i = 0; i + 1 < g.coordinates.length; i += 2) {
            includePt(g.coordinates[i], g.coordinates[i + 1]);
          }
          final int? mTr = st.lookup(
            TrackTargetKind.geometry,
            0,
            gid,
            AnimatedProperty.pathVertices,
          );
          if (mTr != null) {
            for (final IrKeyframe kf in st.tracks[mTr].keyframes) {
              final List<double>? coords = kf.floatListValue;
              if (coords != null) {
                for (int i = 0; i + 1 < coords.length; i += 2) {
                  includePt(coords[i], coords[i + 1]);
                }
              }
            }
          }
      }
    }

    if (!lMinX.isFinite || !lMaxX.isFinite) {
      return (0.0, 0.0, st.width, st.height);
    }

    double maxStroke = 0.0;
    final IrPaint p = st.doc.paints[pass.paintId];
    if (p.style == CodecPaintStyle.stroke) {
      maxStroke = math.max(maxStroke, p.strokeWidth);
      final int? swTr = st.lookup(
        TrackTargetKind.paint,
        0,
        pass.paintId,
        AnimatedProperty.strokeWidth,
      );
      if (swTr != null) {
        for (final IrKeyframe kf in st.tracks[swTr].keyframes) {
          maxStroke = math.max(maxStroke, kf.scalarValue.abs());
        }
      }
    }
    final double localPad = 0.5 * maxStroke + 4.0;
    lMinX -= localPad;
    lMinY -= localPad;
    lMaxX += localPad;
    lMaxY += localPad;

    for (final int fxId in leaf.effectIds) {
      if (fxId >= st.doc.effects.length) continue;
      final IrEffect fx = st.doc.effects[fxId];
      if (fx.kind == EffectKind.repeater && fx.params.length >= 11) {
        final int copies = fx.params[0].round().clamp(1, 32);
        final double off = fx.params[1];
        final double baseMinX = lMinX, baseMinY = lMinY;
        final double baseMaxX = lMaxX, baseMaxY = lMaxY;
        for (int ci = 0; ci < copies; ci++) {
          final double idx = ci + off;
          final Affine2D repM = Affine2D.fromTransform(
            IrTransform(
              posX: fx.params[2] * idx,
              posY: fx.params[3] * idx,
              anchorX: fx.params[4],
              anchorY: fx.params[5],
              scaleX: math.pow(fx.params[6], idx).toDouble(),
              scaleY: math.pow(fx.params[7], idx).toDouble(),
              rotation: fx.params[8] * idx,
            ),
          );
          for (final (double cx, double cy) in <(double, double)>[
            (baseMinX, baseMinY),
            (baseMaxX, baseMinY),
            (baseMaxX, baseMaxY),
            (baseMinX, baseMaxY),
          ]) {
            includePt(
              repM.a * cx + repM.c * cy + repM.tx,
              repM.b * cx + repM.d * cy + repM.ty,
            );
          }
        }
      }
    }

    final Set<double> sampleTimes = <double>{st.inPoint, st.outPoint};
    final double span = math.max(1.0, st.outPoint - st.inPoint);
    const int kUniformSamples = 48;
    for (int s = 0; s <= kUniformSamples; s++) {
      sampleTimes.add(st.inPoint + span * (s / kUniformSamples));
    }
    bool anyDynamic = false;
    for (final _AncestorStep step in pass.chain) {
      final IrNode n = comp.nodes[step.nodeIdx];
      if (n.motionPathGeometryId != null) anyDynamic = true;
      for (final AnimatedProperty prop in const <AnimatedProperty>[
        AnimatedProperty.affineMatrix,
        AnimatedProperty.position,
        AnimatedProperty.positionX,
        AnimatedProperty.positionY,
        AnimatedProperty.anchor,
        AnimatedProperty.scale,
        AnimatedProperty.scaleX,
        AnimatedProperty.scaleY,
        AnimatedProperty.rotation,
        AnimatedProperty.skew,
        AnimatedProperty.skewAxis,
        AnimatedProperty.motionPathProgress,
      ]) {
        final int? tr = st.lookup(TrackTargetKind.node, 0, step.nodeIdx, prop);
        if (tr != null) {
          anyDynamic = true;
          for (final IrKeyframe kf in st.tracks[tr].keyframes) {
            sampleTimes.add(kf.frame);
          }
        }
      }
    }

    final List<double> timesToEval =
        anyDynamic ? sampleTimes.toList() : <double>[st.inPoint];

    double wMinX = double.infinity, wMinY = double.infinity;
    double wMaxX = double.negativeInfinity, wMaxY = double.negativeInfinity;
    final List<(double, double)> corners = <(double, double)>[
      (lMinX, lMinY),
      (lMaxX, lMinY),
      (lMaxX, lMaxY),
      (lMinX, lMaxY),
    ];

    for (final double f in timesToEval) {
      Affine2D world = Affine2D.identity;
      for (final _AncestorStep step in pass.chain) {
        world = world.multiply(
          _evalNodeAffineAtFrame(
              0, step.nodeIdx, comp.nodes[step.nodeIdx], f, st),
        );
      }
      for (final (double cx, double cy) in corners) {
        final double wx = world.a * cx + world.c * cy + world.tx;
        final double wy = world.b * cx + world.d * cy + world.ty;
        if (!wx.isFinite || !wy.isFinite) {
          return (0.0, 0.0, st.width, st.height);
        }
        if (wx < wMinX) wMinX = wx;
        if (wy < wMinY) wMinY = wy;
        if (wx > wMaxX) wMaxX = wx;
        if (wy > wMaxY) wMaxY = wy;
      }
    }

    final double safetyMargin = math.max(st.width, st.height) * 0.02 + 4.0;
    return (
      wMinX - safetyMargin,
      wMinY - safetyMargin,
      wMaxX + safetyMargin,
      wMaxY + safetyMargin,
    );
  }

  (double, double) _geomScalarBounds(
    int gid,
    AnimatedProperty prop,
    double baseVal,
    _EmitState st, {
    AnimatedProperty? vec2Prop,
    int vec2Comp = 0,
  }) {
    double lo = baseVal, hi = baseVal;
    void add(double v) {
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }

    if (vec2Prop != null) {
      final int? vTr = st.lookup(TrackTargetKind.geometry, 0, gid, vec2Prop);
      if (vTr != null) {
        for (final IrKeyframe kf in st.tracks[vTr].keyframes) {
          add(vec2Comp == 0 ? kf.vec2X : kf.vec2Y);
        }
      }
    }
    final int? tr = st.lookup(TrackTargetKind.geometry, 0, gid, prop);
    if (tr != null) {
      for (final IrKeyframe kf in st.tracks[tr].keyframes) {
        add(kf.scalarValue);
      }
    }
    return (lo, hi);
  }

  Affine2D _evalNodeAffineAtFrame(
    int compIdx,
    int nodeIdx,
    IrNode node,
    double frame,
    _EmitState st,
  ) {
    Affine2D motionM = Affine2D.identity;
    final int? mpGid = node.motionPathGeometryId;
    if (mpGid != null && mpGid >= 0 && mpGid < st.doc.geometries.length) {
      final int? mpTr = st.lookup(
        TrackTargetKind.node,
        compIdx,
        nodeIdx,
        AnimatedProperty.motionPathProgress,
      );
      if (mpTr != null) {
        final double prog =
            _evalScalarTrackDart(st.tracks[mpTr], frame).clamp(0.0, 1.0);
        motionM = _sampleMotionPathDart(
          st.doc.geometries[mpGid],
          prog,
          node.motionAutoOrient,
          st.effectiveTolerance,
        );
      }
    }

    final int? matTr = st.lookup(
      TrackTargetKind.node,
      compIdx,
      nodeIdx,
      AnimatedProperty.affineMatrix,
    );
    if (matTr != null) {
      final List<double> m = _evalMatTrackDart(st.tracks[matTr], frame);
      return motionM.multiply(Affine2D(m[0], m[1], m[2], m[3], m[4], m[5]));
    }

    final IrTransform tf = node.transform;
    if (tf.affineMatrix != null && tf.affineMatrix!.length == 6) {
      final List<double> m = tf.affineMatrix!;
      return motionM.multiply(Affine2D(m[0], m[1], m[2], m[3], m[4], m[5]));
    }

    double posX = tf.posX, posY = tf.posY;
    final int? posTr = st.lookup(
        TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.position);
    if (posTr != null) {
      final (double x, double y) = _evalVec2TrackDart(st.tracks[posTr], frame);
      posX = x;
      posY = y;
    } else {
      final int? pxTr = st.lookup(
          TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.positionX);
      final int? pyTr = st.lookup(
          TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.positionY);
      if (pxTr != null) posX = _evalScalarTrackDart(st.tracks[pxTr], frame);
      if (pyTr != null) posY = _evalScalarTrackDart(st.tracks[pyTr], frame);
    }

    double ancX = tf.anchorX, ancY = tf.anchorY;
    final int? ancTr = st.lookup(
        TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.anchor);
    if (ancTr != null) {
      final (double x, double y) = _evalVec2TrackDart(st.tracks[ancTr], frame);
      ancX = x;
      ancY = y;
    }

    double sclX = tf.scaleX, sclY = tf.scaleY;
    final int? sclTr = st.lookup(
        TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.scale);
    if (sclTr != null) {
      final (double x, double y) = _evalVec2TrackDart(st.tracks[sclTr], frame);
      sclX = x;
      sclY = y;
    } else {
      final int? sxTr = st.lookup(
          TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.scaleX);
      final int? syTr = st.lookup(
          TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.scaleY);
      if (sxTr != null) sclX = _evalScalarTrackDart(st.tracks[sxTr], frame);
      if (syTr != null) sclY = _evalScalarTrackDart(st.tracks[syTr], frame);
    }

    final int? rotTr = st.lookup(
        TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.rotation);
    final double rot = rotTr != null
        ? _evalScalarTrackDart(st.tracks[rotTr], frame)
        : tf.rotation;

    final int? skTr = st.lookup(
        TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.skew);
    final int? skaTr = st.lookup(
        TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.skewAxis);
    final double sk =
        skTr != null ? _evalScalarTrackDart(st.tracks[skTr], frame) : tf.skew;
    final double ska = skaTr != null
        ? _evalScalarTrackDart(st.tracks[skaTr], frame)
        : tf.skewAxis;

    Affine2D local = Affine2D.translate(posX, posY);
    if (rot.abs() > 1e-6) local = local.multiply(Affine2D.rotate(rot));
    if (sk.abs() > 1e-6) {
      final double ang = ska - math.pi / 2.0;
      local = local
          .multiply(Affine2D.rotate(ang))
          .multiply(Affine2D(1.0, 0.0, math.tan(sk), 1.0, 0.0, 0.0))
          .multiply(Affine2D.rotate(-ang));
    }
    if ((sclX - 1.0).abs() > 1e-6 || (sclY - 1.0).abs() > 1e-6) {
      local = local.multiply(Affine2D.scale(sclX, sclY));
    }
    if (ancX.abs() > 1e-6 || ancY.abs() > 1e-6) {
      local = local.multiply(Affine2D.translate(-ancX, -ancY));
    }
    return motionM.multiply(local);
  }

  Affine2D? _tryStaticNodeAffine(
    int compIdx,
    int nodeIdx,
    IrNode node,
    _EmitState st,
  ) {
    if (node.motionPathGeometryId != null &&
        st.lookup(
              TrackTargetKind.node,
              compIdx,
              nodeIdx,
              AnimatedProperty.motionPathProgress,
            ) !=
            null) {
      return null;
    }
    for (final AnimatedProperty p in const <AnimatedProperty>[
      AnimatedProperty.affineMatrix,
      AnimatedProperty.position,
      AnimatedProperty.positionX,
      AnimatedProperty.positionY,
      AnimatedProperty.anchor,
      AnimatedProperty.scale,
      AnimatedProperty.scaleX,
      AnimatedProperty.scaleY,
      AnimatedProperty.rotation,
      AnimatedProperty.skew,
      AnimatedProperty.skewAxis,
    ]) {
      final int? tr = st.lookup(TrackTargetKind.node, compIdx, nodeIdx, p);
      if (tr != null && st.tracks[tr].keyframes.length > 1) {
        return null;
      }
    }
    return _evalNodeAffineAtFrame(compIdx, nodeIdx, node, st.inPoint, st);
  }

  static Affine2D? _invertAffine(Affine2D m) {
    final double det = m.a * m.d - m.b * m.c;
    if (!det.isFinite || det.abs() < 1e-7) return null;
    final double inv = 1.0 / det;
    final double ia = m.d * inv;
    final double ib = -m.b * inv;
    final double ic = -m.c * inv;
    final double id = m.a * inv;
    return Affine2D(
      ia,
      ib,
      ic,
      id,
      -(ia * m.tx + ic * m.ty),
      -(ib * m.tx + id * m.ty),
    );
  }

  // ---------------------------------------------------------------------------
  // Direct tree emitter (used for small scenes with < 8 drawable passes)
  // ---------------------------------------------------------------------------

  void _emitNode({
    required int compIdx,
    required IrComposition comp,
    required int nodeIdx,
    required List<List<int>> children,
    required String parentMatVar,
    required String parentOpacityExpr,
    CodecBlendMode inheritedBlend = CodecBlendMode.srcOver,
    required StringBuffer buf,
    required _EmitState st,
  }) {
    final IrNode node = comp.nodes[nodeIdx];
    if (node.isMatteSource) return;

    final int? visTrack = st.lookup(
      TrackTargetKind.node,
      compIdx,
      nodeIdx,
      AnimatedProperty.visible,
    );
    if (!node.visible && visTrack == null) return;
    if (visTrack != null && _isTrackAlwaysZero(visTrack, st)) return;

    final bool hasIn = node.inFrame.isFinite &&
        node.inFrame > st.inPoint + 1e-4 &&
        node.inFrame > -1e6;
    final bool hasOut = node.outFrame.isFinite &&
        node.outFrame < st.outPoint - 1e-4 &&
        node.outFrame < 1e6;
    final bool hasRange = hasIn || hasOut;
    final String opExpr = _nodeOpacityExpr(compIdx, nodeIdx, node, st);
    if (opExpr == '0.0' && visTrack == null) return;

    final int uid = st.nextUid();
    final String mVar = 'm_$uid';
    final String invVar = 'inv_$uid';
    final String opVar = 'op_$uid';
    final String fr = st.frameExpr;

    buf.writeln('  {');
    if (hasIn && hasOut) {
      buf.writeln(
        '    if ($fr >= ${_f(node.inFrame)} && $fr < ${_f(node.outFrame)}) {',
      );
    } else if (hasIn) {
      buf.writeln('    if ($fr >= ${_f(node.inFrame)}) {');
    } else if (hasOut) {
      buf.writeln('    if ($fr < ${_f(node.outFrame)}) {');
    }
    if (visTrack != null) {
      final String visE = _trackExpr(visTrack, st);
      buf.writeln('    if ($visE > 0.5) {');
    }

    buf.writeln('    float $opVar = ($parentOpacityExpr) * ($opExpr);');
    buf.writeln('    if ($opVar > 0.002) {');

    final String localMatExpr = _nodeMatrixExpr(compIdx, nodeIdx, node, st);
    if (localMatExpr == 'mat3(1.0)') {
      buf.writeln('    mat3 $mVar = $parentMatVar;');
    } else if (parentMatVar == 'mat3(1.0)') {
      buf.writeln('    mat3 $mVar = $localMatExpr;');
    } else {
      buf.writeln('    mat3 $mVar = $parentMatVar * ($localMatExpr);');
    }

    final bool needsLocalPt =
        node.kind == NodeKind.shape || node.masks.isNotEmpty;
    String maskExpr = '1.0';
    if (needsLocalPt) {
      buf.writeln('    mat3 $invVar = invAffine($mVar);');
      buf.writeln('    vec2 p_$uid = ($invVar * vec3(pRoot, 1.0)).xy;');
      buf.writeln(
        '    float aa_$uid = aaRoot * sqrt(0.5 * (dot($invVar[0].xy, $invVar[0].xy) + dot($invVar[1].xy, $invVar[1].xy)));',
      );
    }

    if (node.masks.isNotEmpty) {
      final String maskVar = 'msk_$uid';
      _emitMasks(node.masks, maskVar, 'p_$uid', 'aa_$uid', buf, st,
          indent: '    ');
      maskExpr = maskVar;
    }

    final CodecBlendMode effBlend = node.blendMode != CodecBlendMode.srcOver
        ? node.blendMode
        : inheritedBlend;

    if (node.kind == NodeKind.shape &&
        node.geometryIds.isNotEmpty &&
        node.paintIds.isNotEmpty) {
      _emitShapeDraw(
        node: node,
        uid: uid,
        pVar: 'p_$uid',
        aaVar: 'aa_$uid',
        opExpr: '($opVar * $maskExpr)',
        inheritedBlend: effBlend,
        buf: buf,
        st: st,
        indent: '    ',
      );
    }

    if (node.kind == NodeKind.precomp &&
        node.precompIndex != null &&
        node.precompIndex! >= 0 &&
        node.precompIndex! < st.doc.compositions.length &&
        node.precompIndex! != compIdx) {
      final int refIdx = node.precompIndex!;
      final IrComposition refComp = st.doc.compositions[refIdx];
      final int nRef = refComp.nodes.length;
      final List<List<int>> refChildren =
          List<List<int>>.generate(nRef, (_) => <int>[]);
      final List<int> refRoots = <int>[];
      for (int i = 0; i < nRef; i++) {
        final int p = refComp.nodes[i].parentId;
        if (p < 0 || p >= nRef) {
          refRoots.add(i);
        } else {
          refChildren[p].add(i);
        }
      }
      final String savedFrameExpr = st.frameExpr;
      final double stOff = node.precompStartTime;
      if (stOff.abs() > 1e-4) {
        final String pfVar = 'pf_$uid';
        buf.writeln(
          '    float $pfVar = ($savedFrameExpr) - ${_f(stOff)};',
        );
        st.frameExpr = pfVar;
      }
      for (final int r in refRoots) {
        _emitNode(
          compIdx: refIdx,
          comp: refComp,
          nodeIdx: r,
          children: refChildren,
          parentMatVar: mVar,
          parentOpacityExpr: '($opVar * $maskExpr)',
          inheritedBlend: effBlend,
          buf: buf,
          st: st,
        );
      }
      st.frameExpr = savedFrameExpr;
    }

    final List<int> kids = children[nodeIdx];
    if (node.kind == NodeKind.solo && kids.isNotEmpty) {
      final int? soloTr = st.lookup(
        TrackTargetKind.node,
        compIdx,
        nodeIdx,
        AnimatedProperty.soloActiveChild,
      );
      final String soloExpr = soloTr != null
          ? 'int(floor(${_trackExpr(soloTr, st)} + 0.5))'
          : '${node.soloActiveChild}';
      buf.writeln('    int solo_$uid = $soloExpr;');
      for (int ki = 0; ki < kids.length; ki++) {
        buf.writeln('    if (solo_$uid == $ki) {');
        _emitNode(
          compIdx: compIdx,
          comp: comp,
          nodeIdx: kids[ki],
          children: children,
          parentMatVar: mVar,
          parentOpacityExpr: '($opVar * $maskExpr)',
          inheritedBlend: effBlend,
          buf: buf,
          st: st,
        );
        buf.writeln('    }');
      }
    } else {
      for (final int childIdx in kids) {
        _emitNode(
          compIdx: compIdx,
          comp: comp,
          nodeIdx: childIdx,
          children: children,
          parentMatVar: mVar,
          parentOpacityExpr: '($opVar * $maskExpr)',
          inheritedBlend: effBlend,
          buf: buf,
          st: st,
        );
      }
    }

    buf.writeln('    }');
    if (visTrack != null) buf.writeln('    }');
    if (hasRange) buf.writeln('    }');
    buf.writeln('  }');
  }

  void _emitMasks(
    List<IrMask> masks,
    String maskVar,
    String pVar,
    String aaVar,
    StringBuffer buf,
    _EmitState st, {
    required String indent,
  }) {
    buf.writeln('${indent}float $maskVar = 1.0;');
    bool firstMask = true;
    for (final IrMask mask in masks) {
      if (mask.mode == MaskMode.none) continue;
      final String? sdExpr =
          _emitGeometryFillSdf(mask.geometryId, pVar, aaVar, st);
      if (sdExpr == null) continue;
      final String cov = 'covFill($sdExpr, $aaVar)';
      final String baseCov = mask.inverted ? '(1.0 - $cov)' : cov;
      final String effCov = mask.opacity < 0.9999
          ? '($baseCov * ${_f(mask.opacity.clamp(0.0, 1.0))})'
          : baseCov;
      if (mask.mode == MaskMode.subtract) {
        buf.writeln('$indent$maskVar *= (1.0 - $effCov);');
      } else if (mask.mode == MaskMode.add && !firstMask) {
        buf.writeln('$indent$maskVar = max($maskVar, $effCov);');
      } else if (mask.mode == MaskMode.difference && !firstMask) {
        final String cVar = 'mc_${st.nextUid()}';
        buf.writeln('${indent}float $cVar = $effCov;');
        buf.writeln('$indent$maskVar = abs($maskVar - $cVar);');
      } else {
        buf.writeln('$indent$maskVar *= $effCov;');
      }
      firstMask = false;
    }
  }

  void _emitShapeDraw({
    required IrNode node,
    required int uid,
    required String pVar,
    required String aaVar,
    required String opExpr,
    CodecBlendMode inheritedBlend = CodecBlendMode.srcOver,
    required StringBuffer buf,
    required _EmitState st,
    required String indent,
  }) {
    int? trimFxId;
    int? repeaterFxId;
    for (final int fxId in node.effectIds) {
      if (fxId < st.doc.effects.length) {
        final EffectKind k = st.doc.effects[fxId].kind;
        if (k == EffectKind.trimPath) trimFxId = fxId;
        if (k == EffectKind.repeater) repeaterFxId = fxId;
      }
    }

    String trimStartExpr = '0.0';
    String trimEndExpr = '1.0';
    String trimOffExpr = '0.0';
    if (trimFxId != null) {
      final IrEffect fx = st.doc.effects[trimFxId];
      trimStartExpr = _effectScalarExpr(
        trimFxId,
        AnimatedProperty.trimStart,
        fx.params.isNotEmpty ? fx.params[0] : 0.0,
        st,
      );
      trimEndExpr = _effectScalarExpr(
        trimFxId,
        AnimatedProperty.trimEnd,
        fx.params.length > 1 ? fx.params[1] : 1.0,
        st,
      );
      trimOffExpr = _effectScalarExpr(
        trimFxId,
        AnimatedProperty.trimOffset,
        fx.params.length > 2 ? fx.params[2] : 0.0,
        st,
      );
    }

    final bool hasRepeater = repeaterFxId != null &&
        st.doc.effects[repeaterFxId].params.length >= 11 &&
        st.doc.effects[repeaterFxId].params[0].round().clamp(1, 32) > 1;

    String effP = pVar;
    String effOp = opExpr;
    String bodyIndent = indent;

    if (hasRepeater) {
      final List<double> rp = st.doc.effects[repeaterFxId].params;
      final int copies = rp[0].round().clamp(1, 32);
      final String ciVar = 'ci_$uid';
      final String repP = 'rp_$uid';
      final String repOp = 'rop_$uid';
      buf.writeln(
          '${indent}for (int $ciVar = 0; $ciVar < $copies; $ciVar++) {');
      buf.writeln('$indent  float idx_$uid = float($ciVar) + ${_f(rp[1])};');
      final bool pureRotRep = rp[2].abs() < 1e-5 &&
          rp[3].abs() < 1e-5 &&
          rp[4].abs() < 1e-5 &&
          rp[5].abs() < 1e-5 &&
          (rp[6] - 1.0).abs() < 1e-5 &&
          (rp[7] - 1.0).abs() < 1e-5;
      if (pureRotRep) {
        buf
          ..writeln('$indent  float ra_$uid = -(${_f(rp[8])}) * idx_$uid;')
          ..writeln(
              '$indent  float rc_$uid = cos(ra_$uid), rs_$uid = sin(ra_$uid);')
          ..writeln(
            '$indent  vec2 $repP = vec2(rc_$uid * $pVar.x - rs_$uid * $pVar.y, rs_$uid * $pVar.x + rc_$uid * $pVar.y);',
          );
      } else {
        buf.writeln(
          '$indent  vec2 $repP = (invAffine(trsMat(vec2(${_f(rp[2])}, ${_f(rp[3])}) * idx_$uid, '
          'vec2(${_f(rp[4])}, ${_f(rp[5])}), '
          'vec2(pow(${_f(rp[6])}, idx_$uid), pow(${_f(rp[7])}, idx_$uid)), '
          '${_f(rp[8])} * idx_$uid)) * vec3($pVar, 1.0)).xy;',
        );
      }
      buf.writeln(
        '$indent  float $repOp = ($opExpr) * mix(${_f(rp[9])}, ${_f(rp[10])}, float($ciVar) / ${_f(copies.toDouble())});',
      );
      effP = repP;
      effOp = repOp;
      bodyIndent = '$indent  ';
    }

    for (final int pid in node.paintIds) {
      if (pid >= st.doc.paints.length) continue;
      final IrPaint paint = st.doc.paints[pid];
      final String paintOpExpr = _paintScalarExpr(
        pid,
        AnimatedProperty.opacity,
        paint.opacity,
        st,
      );
      final String colorExpr = _paintColorExpr(pid, paint, effP, st);
      final CodecBlendMode leafBlend = paint.blendMode != CodecBlendMode.srcOver
          ? paint.blendMode
          : inheritedBlend;
      if (_blendModeCode(leafBlend) >= 4) st.usedAdvancedBlends = true;
      final String blendFn = _blendFuncName(leafBlend);

      if (paint.style == CodecPaintStyle.fill &&
          node.geometryIds.length > 1 &&
          node.geometryIds.any(
            (int id) =>
                id < st.doc.geometries.length &&
                st.doc.geometries[id].fillRule == PathFillRule.evenOdd,
          )) {
        st.shapeCount++;
        final String fn =
            _ensureCompoundFillFn(node.geometryIds, PathFillRule.evenOdd, st);
        final String cov = 'covFill($fn($effP, $aaVar), $aaVar)';
        buf.writeln(
          '${bodyIndent}acc = $blendFn(acc, $colorExpr, $cov * $paintOpExpr * $effOp);',
        );
        continue;
      }

      final int? dashArrTr = paint.style == CodecPaintStyle.stroke
          ? st.lookup(TrackTargetKind.paint, 0, pid, AnimatedProperty.dashArray)
          : null;
      final bool hasDash = paint.style == CodecPaintStyle.stroke &&
          ((paint.dashArray != null && paint.dashArray!.isNotEmpty) ||
              dashArrTr != null);
      final (String dashLenExpr, String dashPeriodExpr) =
          hasDash ? _paintDashExprs(pid, paint, st) : ('0.0', '0.0');
      final String dashOffExpr = hasDash
          ? _paintScalarExpr(
              pid,
              AnimatedProperty.dashOffset,
              paint.dashOffset,
              st,
            )
          : '0.0';

      if (paint.style == CodecPaintStyle.fill && node.geometryIds.length > 1) {
        final List<String> sds = <String>[];
        for (final int gid in node.geometryIds) {
          if (gid >= st.doc.geometries.length) continue;
          st.shapeCount++;
          final String? sdExpr = _emitGeometryFillSdf(gid, effP, aaVar, st);
          if (sdExpr != null) sds.add(sdExpr);
        }
        if (sds.isNotEmpty) {
          String unionSd = sds.first;
          for (int i = 1; i < sds.length; i++) {
            unionSd = 'min($unionSd, ${sds[i]})';
          }
          final String cov = 'covFill($unionSd, $aaVar)';
          buf.writeln(
            '${bodyIndent}acc = $blendFn(acc, $colorExpr, $cov * $paintOpExpr * $effOp);',
          );
        }
        continue;
      }

      for (final int gid in node.geometryIds) {
        if (gid >= st.doc.geometries.length) continue;
        st.shapeCount++;
        if (paint.style == CodecPaintStyle.fill) {
          final String? sdExpr = _emitGeometryFillSdf(gid, effP, aaVar, st);
          if (sdExpr == null) continue;
          final String cov = 'covFill($sdExpr, $aaVar)';
          buf.writeln(
            '${bodyIndent}acc = $blendFn(acc, $colorExpr, $cov * $paintOpExpr * $effOp);',
          );
        } else {
          final int? swTr = st.lookup(
            TrackTargetKind.paint,
            0,
            pid,
            AnimatedProperty.strokeWidth,
          );
          if (swTr == null && paint.strokeWidth <= 1e-4) continue;
          final String swExpr = _paintScalarExpr(
            pid,
            AnimatedProperty.strokeWidth,
            paint.strokeWidth,
            st,
          );
          final IrGeometry g = st.doc.geometries[gid];
          final int capCode = _strokeCapCode(paint.strokeCap);
          if (hasDash && paint.strokeCap == CodecStrokeCap.butt) {
            final IrGeometry pathG = (g.kind == GeometryKind.staticPath ||
                    g.kind == GeometryKind.morphPath)
                ? g
                : bakeParametricToPath(g);
            final String fn = _ensureDashStrokeButtFn(gid, pathG, st);
            final String hwExpr = '(0.5 * ($swExpr))';
            final String cov =
                'covFill($fn($effP, $dashLenExpr, $dashPeriodExpr, $dashOffExpr, $hwExpr, $hwExpr + 1.5 * $aaVar), $aaVar)';
            buf.writeln(
              '${bodyIndent}acc = $blendFn(acc, $colorExpr, $cov * $paintOpExpr * $effOp);',
            );
            continue;
          }
          if (!hasDash &&
              trimFxId == null &&
              g.kind == GeometryKind.staticPath &&
              paint.strokeJoin == CodecStrokeJoin.miter) {
            final String fn = _ensureStaticStrokeMiterFn(gid, g, st);
            final String hwExpr = '(0.5 * ($swExpr))';
            final String ml = _f(paint.miterLimit);
            final String cov =
                'covFill($fn($effP, $hwExpr, $capCode, $ml, $hwExpr * $ml + 1.5 * $aaVar), $aaVar)';
            buf.writeln(
              '${bodyIndent}acc = $blendFn(acc, $colorExpr, ($swExpr > 1e-4 ? $cov : 0.0) * $paintOpExpr * $effOp);',
            );
            continue;
          }
          if (!hasDash &&
              trimFxId == null &&
              g.kind == GeometryKind.staticPath &&
              capCode != 1) {
            final String fn = _ensureStaticStrokeCapFn(gid, g, st);
            final String hwExpr = '(0.5 * ($swExpr))';
            final String cov =
                'covFill($fn($effP, $hwExpr, $capCode, $hwExpr + 1.5 * $aaVar), $aaVar)';
            buf.writeln(
              '${bodyIndent}acc = $blendFn(acc, $colorExpr, ($swExpr > 1e-4 ? $cov : 0.0) * $paintOpExpr * $effOp);',
            );
            continue;
          }
          final String? distExpr = _emitGeometryStrokeDist(
            gid: gid,
            pVar: effP,
            aaVar: aaVar,
            halfWidthExpr: '(0.5 * ($swExpr))',
            hasTrim: trimFxId != null,
            trimStartExpr: trimStartExpr,
            trimEndExpr: trimEndExpr,
            trimOffExpr: trimOffExpr,
            hasDash: hasDash,
            dashLenExpr: dashLenExpr,
            dashPeriodExpr: dashPeriodExpr,
            dashOffExpr: dashOffExpr,
            st: st,
          );
          if (distExpr == null) continue;
          final String cov = 'covStroke($distExpr, 0.5 * ($swExpr), $aaVar)';
          buf.writeln(
            '${bodyIndent}acc = $blendFn(acc, $colorExpr, ($swExpr > 1e-4 ? $cov : 0.0) * $paintOpExpr * $effOp);',
          );
        }
      }
    }

    if (hasRepeater) {
      buf.writeln('$indent}');
    }
  }

  // ---------------------------------------------------------------------------
  // Packed path table builders (`PATH_BBOX`, `PATH_META`, `SEGS`, `SEG_LENS`)
  // ---------------------------------------------------------------------------

  int _packFillPath(int gid, IrGeometry g, _EmitState st) {
    final String key = 'fill:$gid';
    final int? cached = st.packedPathIds[key];
    if (cached != null) return cached;

    final List<List<(double, double)>> rawSubpaths =
        _flattenPath(g.verbs, g.coordinates, st.effectiveTolerance);
    final List<List<(double, double)>> subpaths = <List<(double, double)>>[];
    for (final List<(double, double)> poly in rawSubpaths) {
      if (poly.length < 3) continue;
      final List<(double, double)> closed = List<(double, double)>.of(poly);
      final (double fx, double fy) = closed.first;
      final (double lx, double ly) = closed.last;
      if ((fx - lx).abs() > 1e-4 || (fy - ly).abs() > 1e-4) {
        closed.add((fx, fy));
      }
      if (closed.length >= 4) subpaths.add(closed);
    }

    final int segStart = st.segs.length;
    for (final List<(double, double)> poly in subpaths) {
      for (int i = 0; i + 1 < poly.length; i++) {
        final (double ax, double ay) = poly[i];
        final (double bx, double by) = poly[i + 1];
        if ((ax - bx).abs() < 1e-4 && (ay - by).abs() < 1e-4) continue;
        st.segs.add((ax, ay, bx, by));
        st.totalSegments++;
      }
    }
    final int segEnd = st.segs.length;
    if (segEnd == segStart) {
      return st.packedPathIds[key] = -1;
    }

    final (double minX, double minY, double maxX, double maxY) =
        _subpathsBounds(subpaths);
    final int pid = st.pathBBox.length;
    st.pathBBox.add((minX, minY, maxX, maxY));
    st.pathMeta
        .add((segStart, segEnd, g.fillRule == PathFillRule.evenOdd ? 1 : 0, 0));
    return st.packedPathIds[key] = pid;
  }

  int _packCompoundFillPath(
    List<int> geomIds,
    PathFillRule fillRule,
    _EmitState st,
  ) {
    final String key =
        'comp:${geomIds.join("_")}:${fillRule == PathFillRule.evenOdd ? 1 : 0}';
    final int? cached = st.packedPathIds[key];
    if (cached != null) return cached;

    final List<List<(double, double)>> subpaths = <List<(double, double)>>[];
    for (final int gid in geomIds) {
      if (gid >= st.doc.geometries.length) continue;
      final IrGeometry raw = st.doc.geometries[gid];
      final IrGeometry g = (raw.kind == GeometryKind.staticPath ||
              raw.kind == GeometryKind.morphPath)
          ? raw
          : bakeParametricToPath(raw);
      for (final List<(double, double)> poly
          in _flattenPath(g.verbs, g.coordinates, st.effectiveTolerance)) {
        if (poly.length < 3) continue;
        final List<(double, double)> closed = List<(double, double)>.of(poly);
        final (double fx, double fy) = closed.first;
        final (double lx, double ly) = closed.last;
        if ((fx - lx).abs() > 1e-4 || (fy - ly).abs() > 1e-4) {
          closed.add((fx, fy));
        }
        if (closed.length >= 4) subpaths.add(closed);
      }
    }

    final int segStart = st.segs.length;
    for (final List<(double, double)> poly in subpaths) {
      for (int i = 0; i + 1 < poly.length; i++) {
        final (double ax, double ay) = poly[i];
        final (double bx, double by) = poly[i + 1];
        if ((ax - bx).abs() < 1e-4 && (ay - by).abs() < 1e-4) continue;
        st.segs.add((ax, ay, bx, by));
        st.totalSegments++;
      }
    }
    final int segEnd = st.segs.length;
    if (segEnd == segStart) {
      return st.packedPathIds[key] = -1;
    }

    final (double minX, double minY, double maxX, double maxY) =
        _subpathsBounds(subpaths);
    final int pid = st.pathBBox.length;
    st.pathBBox.add((minX, minY, maxX, maxY));
    st.pathMeta
        .add((segStart, segEnd, fillRule == PathFillRule.evenOdd ? 1 : 0, 0));
    return st.packedPathIds[key] = pid;
  }

  int _packStrokePath(int gid, IrGeometry g, _EmitState st) {
    final String key = 'stroke:$gid';
    final int? cached = st.packedPathIds[key];
    if (cached != null) return cached;

    final List<List<(double, double)>> subpaths =
        _flattenPath(g.verbs, g.coordinates, st.effectiveTolerance);
    final int segStart = st.segs.length;
    for (final List<(double, double)> poly in subpaths) {
      for (int i = 0; i + 1 < poly.length; i++) {
        final (double ax, double ay) = poly[i];
        final (double bx, double by) = poly[i + 1];
        if ((ax - bx).abs() < 1e-4 && (ay - by).abs() < 1e-4) continue;
        st.segs.add((ax, ay, bx, by));
        st.totalSegments++;
      }
    }
    final int segEnd = st.segs.length;
    if (segEnd == segStart) {
      return st.packedPathIds[key] = -1;
    }

    final (double minX, double minY, double maxX, double maxY) =
        _subpathsBounds(subpaths);
    final int pid = st.pathBBox.length;
    st.pathBBox.add((minX, minY, maxX, maxY));
    st.pathMeta.add((segStart, segEnd, 0, 0));
    return st.packedPathIds[key] = pid;
  }

  int _packTrimPath(int gid, IrGeometry g, _EmitState st) {
    final String key = 'trim:$gid';
    final int? cached = st.packedPathIds[key];
    if (cached != null) return cached;

    final List<List<(double, double)>> subpaths =
        _flattenPath(g.verbs, g.coordinates, st.effectiveTolerance);
    double totalLen = 0.0;
    final List<(double, double, double, double, double, double)> raw =
        <(double, double, double, double, double, double)>[];
    for (final List<(double, double)> poly in subpaths) {
      for (int i = 0; i + 1 < poly.length; i++) {
        final (double ax, double ay) = poly[i];
        final (double bx, double by) = poly[i + 1];
        final double segLen =
            math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
        if (segLen < 1e-4) continue;
        raw.add((ax, ay, bx, by, totalLen, totalLen + segLen));
        totalLen += segLen;
      }
    }
    if (raw.isEmpty || totalLen <= 1e-4) {
      return st.packedPathIds[key] = -1;
    }

    final int segStart = st.segs.length;
    final int lenBase = st.segLens.length;
    for (final (
          double ax,
          double ay,
          double bx,
          double by,
          double l0,
          double l1
        ) in raw) {
      st.segs.add((ax, ay, bx, by));
      st.segLens.add((l0 / totalLen, l1 / totalLen));
      st.totalSegments++;
    }
    final int segEnd = st.segs.length;
    final (double minX, double minY, double maxX, double maxY) =
        _subpathsBounds(subpaths);
    final int pid = st.pathBBox.length;
    st.pathBBox.add((minX, minY, maxX, maxY));
    st.pathMeta.add((segStart, segEnd, lenBase, 0));
    return st.packedPathIds[key] = pid;
  }

  int _packDashPath(int gid, IrGeometry g, _EmitState st) {
    final String key = 'dash:$gid';
    final int? cached = st.packedPathIds[key];
    if (cached != null) return cached;

    final List<List<(double, double)>> subpaths =
        _flattenPath(g.verbs, g.coordinates, st.effectiveTolerance);
    final int segStart = st.segs.length;
    final int lenBase = st.segLens.length;
    for (final List<(double, double)> poly in subpaths) {
      double accLen = 0.0;
      for (int i = 0; i + 1 < poly.length; i++) {
        final (double ax, double ay) = poly[i];
        final (double bx, double by) = poly[i + 1];
        final double segLen =
            math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
        if (segLen < 1e-4) continue;
        st.segs.add((ax, ay, bx, by));
        st.segLens.add((accLen, accLen + segLen));
        st.totalSegments++;
        accLen += segLen;
      }
    }
    final int segEnd = st.segs.length;
    if (segEnd == segStart) {
      return st.packedPathIds[key] = -1;
    }
    final (double minX, double minY, double maxX, double maxY) =
        _subpathsBounds(subpaths);
    final int pid = st.pathBBox.length;
    st.pathBBox.add((minX, minY, maxX, maxY));
    st.pathMeta.add((segStart, segEnd, lenBase, 0));
    return st.packedPathIds[key] = pid;
  }

  int _packMorphPath(int gid, IrGeometry g, IrTrack track, _EmitState st) {
    final String key = 'morph:$gid';
    final int? cached = st.packedPathIds[key];
    if (cached != null) return cached;

    final List<IrKeyframe> rawKfs = track.keyframes;
    if (rawKfs.isEmpty) {
      return st.packedPathIds[key] = _packFillPath(gid, g, st);
    }

    // 1. Compute per-verb adaptive subdivision counts across all keyframes so
    //    every keyframe flattens to the exact same vertex count without wasting
    //    subdivisions on short or nearly-straight curves.
    final List<int> verbSubdivs = _computeMorphVerbSubdivs(
      g.verbs,
      rawKfs.map((IrKeyframe k) => k.floatListValue ?? g.coordinates).toList(),
      st.effectiveTolerance * 1.5,
    );

    final List<List<(double, double)>> rawPolys = <List<(double, double)>>[];
    for (final IrKeyframe kf in rawKfs) {
      final List<double> coords = kf.floatListValue ?? g.coordinates;
      rawPolys.add(_flattenPathByVerbSubdivs(g.verbs, coords, verbSubdivs));
    }

    // 2. Decimate linearly redundant morph keyframes via RDP while strictly
    //    preserving hold/cubic keyframes. Scale tolerance to the morph's own
    //    local bounding span (so scaled SVGA shapes like 150px artboards with
    //    170-unit local shapes decimate accurately).
    double rawMinX = double.infinity, rawMinY = double.infinity;
    double rawMaxX = double.negativeInfinity, rawMaxY = double.negativeInfinity;
    for (final List<(double, double)> flat in rawPolys) {
      for (final (double x, double y) in flat) {
        if (x < rawMinX) rawMinX = x;
        if (y < rawMinY) rawMinY = y;
        if (x > rawMaxX) rawMaxX = x;
        if (y > rawMaxY) rawMaxY = y;
      }
    }
    final double localSpan = (rawMinX.isFinite && rawMaxX.isFinite)
        ? math.max(rawMaxX - rawMinX, rawMaxY - rawMinY)
        : math.max(st.width, st.height);
    double morphRdpTol = rawKfs.length > 24
        ? math.max(0.20, localSpan * 0.002)
        : math.max(0.15, st.effectiveTolerance);
    final double initialRdpTol = morphRdpTol;
    List<int> keptIndices = _decimateMorphKeyframes(
      rawKfs,
      rawPolys,
      morphRdpTol,
    );
    // Keep packed `const vec2 MORPH_V[]` below Apple Metal's AGX compiler
    // register-spill threshold (~2,500 vec2s) by progressively loosening RDP
    // tolerance on very dense morph tracks.
    final int vertsPerPose = rawPolys.isNotEmpty ? rawPolys.first.length : 0;
    int loosenSteps = 0;
    while (vertsPerPose > 0 &&
        keptIndices.length > 16 &&
        keptIndices.length * vertsPerPose > 1024 &&
        morphRdpTol < localSpan * 0.05) {
      morphRdpTol *= 1.6;
      loosenSteps++;
      keptIndices = _decimateMorphKeyframes(rawKfs, rawPolys, morphRdpTol);
    }
    if (loosenSteps > 0) {
      st.warnings.add(
        'Morph geometry #$gid (${rawKfs.length} keyframes x $vertsPerPose '
        'vertices) underwent aggressive RDP decimation (tolerance '
        '${initialRdpTol.toStringAsFixed(2)} -> ${morphRdpTol.toStringAsFixed(2)}, '
        'kept ${keptIndices.length}/${rawKfs.length} keyframes) to fit GPU '
        'constant table budgets; visual fidelity may degrade.',
      );
    }

    final List<IrKeyframe> kfs = <IrKeyframe>[
      for (final int i in keptIndices) rawKfs[i],
    ];
    final List<List<(double, double)>> kfPolys = <List<(double, double)>>[
      for (final int i in keptIndices) rawPolys[i],
    ];

    double minX = double.infinity, minY = double.infinity;
    double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
    for (final List<(double, double)> flat in kfPolys) {
      for (final (double x, double y) in flat) {
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
      }
    }

    final int nVerts = kfPolys.first.length;
    if (nVerts < 2) {
      return st.packedPathIds[key] = -1;
    }

    final int kfStart = st.kfMorph.length;
    final int vBase = st.morphVerts.length;
    for (int ki = 0; ki < kfs.length; ki++) {
      final IrKeyframe kf = kfs[ki];
      final int interpCode = _interpCode(kf.interpolation);
      final int easeIdx = kf.interpolation == InterpolationMode.cubicBezier
          ? st.internEase(kf.easingX1, kf.easingY1, kf.easingX2, kf.easingY2)
          : -1;
      st.kfMorph
          .add((kf.frame, interpCode.toDouble(), easeIdx.toDouble(), 0.0));
      for (final (double x, double y) in kfPolys[ki]) {
        st.morphVerts.add((x, y));
      }
    }
    st.totalSegments += nVerts - 1;
    final int evenOddBit = g.fillRule == PathFillRule.evenOdd ? 1 : 0;
    final int closedBit = g.verbs.contains(PathVerb.close) ? 2 : 0;
    final int pid = st.pathBBox.length;
    st.pathBBox.add((minX, minY, maxX, maxY));
    st.pathMeta.add(
        (kfStart, kfs.length, vBase, (nVerts << 2) | closedBit | evenOddBit));
    return st.packedPathIds[key] = pid;
  }

  List<int> _computeMorphVerbSubdivs(
    List<int> verbs,
    List<List<double>> allCoords,
    double tol,
  ) {
    final int maxSub = allCoords.length > 24
        ? math.min(5, options.maxSubdivisionsPerCurve)
        : math.min(8, options.maxSubdivisionsPerCurve);
    final List<int> subdivs = List<int>.filled(verbs.length, 1);
    for (final List<double> coords in allCoords) {
      double cx = 0, cy = 0, sx = 0, sy = 0;
      int ci = 0;
      for (int vi = 0; vi < verbs.length; vi++) {
        switch (verbs[vi]) {
          case PathVerb.moveTo:
            cx = coords[ci++];
            cy = coords[ci++];
            sx = cx;
            sy = cy;
          case PathVerb.lineTo:
            cx = coords[ci++];
            cy = coords[ci++];
          case PathVerb.quadTo:
            final double qx = coords[ci++];
            final double qy = coords[ci++];
            final double ex = coords[ci++];
            final double ey = coords[ci++];
            final int s =
                _quadSteps(cx, cy, qx, qy, ex, ey, tol).clamp(2, maxSub);
            if (s > subdivs[vi]) subdivs[vi] = s;
            cx = ex;
            cy = ey;
          case PathVerb.cubicTo:
            final double x1 = coords[ci++];
            final double y1 = coords[ci++];
            final double x2 = coords[ci++];
            final double y2 = coords[ci++];
            final double ex = coords[ci++];
            final double ey = coords[ci++];
            final int s = _cubicSteps(cx, cy, x1, y1, x2, y2, ex, ey, tol)
                .clamp(2, maxSub);
            if (s > subdivs[vi]) subdivs[vi] = s;
            cx = ex;
            cy = ey;
          case PathVerb.close:
            cx = sx;
            cy = sy;
        }
      }
    }
    return subdivs;
  }

  List<(double, double)> _flattenPathByVerbSubdivs(
    List<int> verbs,
    List<double> coords,
    List<int> verbSubdivs,
  ) {
    final List<(double, double)> pts = <(double, double)>[];
    double cx = 0, cy = 0, sx = 0, sy = 0;
    int ci = 0;
    for (int vi = 0; vi < verbs.length; vi++) {
      final int subdivs = verbSubdivs[vi];
      switch (verbs[vi]) {
        case PathVerb.moveTo:
          cx = coords[ci++];
          cy = coords[ci++];
          sx = cx;
          sy = cy;
          pts.add((cx, cy));
        case PathVerb.lineTo:
          cx = coords[ci++];
          cy = coords[ci++];
          pts.add((cx, cy));
        case PathVerb.quadTo:
          final double qx = coords[ci++];
          final double qy = coords[ci++];
          final double ex = coords[ci++];
          final double ey = coords[ci++];
          for (int s = 1; s <= subdivs; s++) {
            final double t = s / subdivs;
            final double mt = 1 - t;
            pts.add((
              mt * mt * cx + 2 * mt * t * qx + t * t * ex,
              mt * mt * cy + 2 * mt * t * qy + t * t * ey,
            ));
          }
          cx = ex;
          cy = ey;
        case PathVerb.cubicTo:
          final double x1 = coords[ci++];
          final double y1 = coords[ci++];
          final double x2 = coords[ci++];
          final double y2 = coords[ci++];
          final double ex = coords[ci++];
          final double ey = coords[ci++];
          for (int s = 1; s <= subdivs; s++) {
            final double t = s / subdivs;
            final double mt = 1 - t;
            pts.add((
              mt * mt * mt * cx +
                  3 * mt * mt * t * x1 +
                  3 * mt * t * t * x2 +
                  t * t * t * ex,
              mt * mt * mt * cy +
                  3 * mt * mt * t * y1 +
                  3 * mt * t * t * y2 +
                  t * t * t * ey,
            ));
          }
          cx = ex;
          cy = ey;
        case PathVerb.close:
          pts.add((sx, sy));
          cx = sx;
          cy = sy;
      }
    }
    return pts;
  }

  List<int> _decimateMorphKeyframes(
    List<IrKeyframe> kfs,
    List<List<(double, double)>> polys,
    double tol,
  ) {
    final int n = kfs.length;
    if (n <= 3) return List<int>.generate(n, (int i) => i);
    final List<bool> keep = List<bool>.filled(n, false);
    keep[0] = true;
    keep[n - 1] = true;
    for (int i = 0; i < n; i++) {
      if (kfs[i].interpolation != InterpolationMode.linear) {
        keep[i] = true;
        if (i + 1 < n) keep[i + 1] = true;
      }
    }
    void rdp(int a, int b) {
      if (b <= a + 1) return;
      final double fA = kfs[a].frame;
      final double fSpan = math.max(1e-5, kfs[b].frame - fA);
      final List<(double, double)> pA = polys[a];
      final List<(double, double)> pB = polys[b];
      double maxErr = 0.0;
      int split = -1;
      for (int i = a + 1; i < b; i++) {
        final double t = ((kfs[i].frame - fA) / fSpan).clamp(0.0, 1.0);
        final List<(double, double)> pI = polys[i];
        double err = 0.0;
        for (int v = 0; v < pI.length; v++) {
          final double ex = pA[v].$1 + (pB[v].$1 - pA[v].$1) * t;
          final double ey = pA[v].$2 + (pB[v].$2 - pA[v].$2) * t;
          final double dx = (pI[v].$1 - ex).abs();
          final double dy = (pI[v].$2 - ey).abs();
          final double d = math.max(dx, dy);
          if (d > err) err = d;
        }
        if (err > maxErr) {
          maxErr = err;
          split = i;
        }
      }
      if (maxErr > tol && split > a && split < b) {
        keep[split] = true;
        rdp(a, split);
        rdp(split, b);
      }
    }

    int runStart = 0;
    for (int i = 1; i < n; i++) {
      if (keep[i]) {
        rdp(runStart, i);
        runStart = i;
      }
    }
    return <int>[
      for (int i = 0; i < n; i++)
        if (keep[i]) i
    ];
  }

  List<IrKeyframe> _decimateMatKeyframes(
    List<IrKeyframe> kfs, {
    required double posTol,
    required double linTol,
  }) {
    final int n = kfs.length;
    if (n <= 8) return kfs;
    final List<bool> keep = List<bool>.filled(n, false);
    keep[0] = true;
    keep[n - 1] = true;
    for (int i = 0; i < n; i++) {
      if (kfs[i].interpolation != InterpolationMode.linear) {
        keep[i] = true;
        if (i + 1 < n) keep[i + 1] = true;
      }
    }
    const List<double> id = <double>[1, 0, 0, 1, 0, 0];
    void rdp(int a, int b) {
      if (b <= a + 1) return;
      final double fA = kfs[a].frame;
      final double fSpan = math.max(1e-5, kfs[b].frame - fA);
      final List<double> mA = kfs[a].floatListValue ?? id;
      final List<double> mB = kfs[b].floatListValue ?? id;
      double maxNorm = 0.0;
      int split = -1;
      for (int i = a + 1; i < b; i++) {
        final double t = ((kfs[i].frame - fA) / fSpan).clamp(0.0, 1.0);
        final List<double> mI = kfs[i].floatListValue ?? id;
        double norm = 0.0;
        for (int c = 0; c < 4; c++) {
          final double d =
              (mI[c] - (mA[c] + (mB[c] - mA[c]) * t)).abs() / linTol;
          if (d > norm) norm = d;
        }
        for (int c = 4; c < 6; c++) {
          final double d =
              (mI[c] - (mA[c] + (mB[c] - mA[c]) * t)).abs() / posTol;
          if (d > norm) norm = d;
        }
        if (norm > maxNorm) {
          maxNorm = norm;
          split = i;
        }
      }
      if (maxNorm > 1.0 && split > a && split < b) {
        keep[split] = true;
        rdp(a, split);
        rdp(split, b);
      }
    }

    int runStart = 0;
    for (int i = 1; i < n; i++) {
      if (keep[i]) {
        rdp(runStart, i);
        runStart = i;
      }
    }
    return <IrKeyframe>[
      for (int i = 0; i < n; i++)
        if (keep[i]) kfs[i]
    ];
  }

  // ---------------------------------------------------------------------------
  // Direct geometry SDF / Stroke wrappers (used in non-tiled / repeater / multi-mask)
  // ---------------------------------------------------------------------------

  (String ctr, String hs, String rad) _rectParamExprs(
    int gid,
    IrGeometry g,
    _EmitState st,
  ) {
    final double x = g.params.isNotEmpty ? g.params[0] : 0.0;
    final double y = g.params.length > 1 ? g.params[1] : 0.0;
    final double w = g.params.length > 2 ? g.params[2] : 0.0;
    final double h = g.params.length > 3 ? g.params[3] : 0.0;
    final double rx = g.params.length > 4 ? g.params[4] : 0.0;
    final String posExpr = _geomPosExpr(gid, x, y, st);
    final String wExpr = _geomScalarExpr(gid, AnimatedProperty.sizeX, w, st);
    final String hExpr = _geomScalarExpr(gid, AnimatedProperty.sizeY, h, st);
    final String rExpr =
        _geomScalarExpr(gid, AnimatedProperty.cornerRadius, rx, st);
    final String hs = 'vec2(0.5 * ($wExpr), 0.5 * ($hExpr))';
    final String ctr = '($posExpr) + $hs';
    final String rad =
        'clamp($rExpr, 0.0, min(0.5 * ($wExpr), 0.5 * ($hExpr)))';
    return (ctr, hs, rad);
  }

  (String ctr, String rx, String ry) _ellipseParamExprs(
    int gid,
    IrGeometry g,
    _EmitState st,
  ) {
    final double cx = g.params.isNotEmpty ? g.params[0] : 0.0;
    final double cy = g.params.length > 1 ? g.params[1] : 0.0;
    final double rx = g.params.length > 2 ? g.params[2] : 0.0;
    final double ry = g.params.length > 3 ? g.params[3] : rx;
    final String ctrExpr = _geomPosExpr(gid, cx, cy, st);
    final String rxExpr = _geomScalarExpr(gid, AnimatedProperty.sizeX, rx, st);
    final String ryExpr = _geomScalarExpr(gid, AnimatedProperty.sizeY, ry, st);
    return (ctrExpr, rxExpr, ryExpr);
  }

  String? _emitGeometryFillSdf(
    int gid,
    String pVar,
    String aaVar,
    _EmitState st,
  ) {
    final IrGeometry g = st.doc.geometries[gid];
    switch (g.kind) {
      case GeometryKind.rect:
        final (String ctr, String hs, String rad) = _rectParamExprs(gid, g, st);
        return 'sdRRect($pVar, $ctr, $hs, $rad)';

      case GeometryKind.ellipse:
        final (String ctr, String rx, String ry) =
            _ellipseParamExprs(gid, g, st);
        if (rx == ry) {
          return '(length($pVar - ($ctr)) - ($rx))';
        }
        return 'sdEllipse($pVar - ($ctr), vec2($rx, $ry))';

      case GeometryKind.polystar:
        final (
          String ctr,
          String pts,
          String outerR,
          String innerR,
          String rotRad,
          bool isStar,
        ) = _polystarParamExprs(gid, g, st);
        return 'sdPolystar($pVar, $ctr, $pts, $outerR, $innerR, $rotRad, $isStar)';

      case GeometryKind.staticPath:
        final String fn = _ensureStaticPathFn(gid, g, st);
        return '$fn($pVar, $aaVar)';

      case GeometryKind.uvMesh:
        return '1e5';

      case GeometryKind.morphPath:
        final int? morphTr = st.lookup(
          TrackTargetKind.geometry,
          0,
          gid,
          AnimatedProperty.pathVertices,
        );
        if (morphTr == null) {
          final String fn = _ensureStaticPathFn(gid, g, st);
          return '$fn($pVar, $aaVar)';
        }
        final String fn = _ensureMorphPathFn(gid, g, st.tracks[morphTr], st);
        return '$fn($pVar, uFrame, $aaVar)';
    }
  }

  String? _emitGeometryStrokeDist({
    required int gid,
    required String pVar,
    required String aaVar,
    required String halfWidthExpr,
    required bool hasTrim,
    required String trimStartExpr,
    required String trimEndExpr,
    required String trimOffExpr,
    bool hasDash = false,
    String dashLenExpr = '0.0',
    String dashPeriodExpr = '0.0',
    String dashOffExpr = '0.0',
    required _EmitState st,
  }) {
    final IrGeometry g = st.doc.geometries[gid];
    if (hasDash) {
      final IrGeometry pathGeom = (g.kind == GeometryKind.staticPath ||
              g.kind == GeometryKind.morphPath)
          ? g
          : bakeParametricToPath(g);
      final String fn = _ensureDashStrokeFn(gid, pathGeom, st);
      return '$fn($pVar, $dashLenExpr, $dashPeriodExpr, $dashOffExpr, $halfWidthExpr + 1.5 * $aaVar)';
    }
    if (!hasTrim) {
      if (g.kind == GeometryKind.rect ||
          g.kind == GeometryKind.ellipse ||
          g.kind == GeometryKind.polystar) {
        final String? fillSdf = _emitGeometryFillSdf(gid, pVar, aaVar, st);
        return fillSdf != null ? 'abs($fillSdf)' : null;
      }
      if (g.kind == GeometryKind.staticPath) {
        final String fn = _ensureStaticStrokeFn(gid, g, st);
        return '$fn($pVar, $halfWidthExpr + 1.5 * $aaVar)';
      }
      if (g.kind == GeometryKind.morphPath) {
        final int? morphTr = st.lookup(
          TrackTargetKind.geometry,
          0,
          gid,
          AnimatedProperty.pathVertices,
        );
        if (morphTr == null) {
          final String fn = _ensureStaticStrokeFn(gid, g, st);
          return '$fn($pVar, $halfWidthExpr + 1.5 * $aaVar)';
        }
        final String fn = _ensureMorphPathFn(gid, g, st.tracks[morphTr], st);
        return 'abs($fn($pVar, uFrame, $halfWidthExpr + $aaVar))';
      }
    }

    if (g.kind == GeometryKind.ellipse) {
      final (String ctr, String rx, String ry) = _ellipseParamExprs(gid, g, st);
      if (rx == ry) {
        return 'sdTrimCircle($pVar, $ctr, $rx, $trimStartExpr, $trimEndExpr, $trimOffExpr)';
      }
    }

    final IrGeometry pathGeom =
        (g.kind == GeometryKind.staticPath || g.kind == GeometryKind.morphPath)
            ? g
            : bakeParametricToPath(g);
    final String fn = _ensureTrimStrokeFn(gid, pathGeom, st);
    return '$fn($pVar, $trimStartExpr, $trimEndExpr, $trimOffExpr, $halfWidthExpr + 1.5 * $aaVar)';
  }

  String _ensureStaticPathFn(int gid, IrGeometry g, _EmitState st) {
    final String name = 'sdPath_$gid';
    if (st.emittedFns.contains(name)) return name;
    st.emittedFns.add(name);

    final int pid = _packFillPath(gid, g, st);
    final StringBuffer fn = st.geomHelpers;
    fn.writeln('float $name(vec2 p, float aa) {');
    if (pid < 0) {
      fn
        ..writeln('  return 1e5;')
        ..writeln('}');
      return name;
    }
    final (double minX, double minY, double maxX, double maxY) =
        st.pathBBox[pid];
    final (int segStart, int segEnd, int eo, int _) = st.pathMeta[pid];
    st.needsEvalFillSegs = true;
    fn
      ..writeln(
        '  if (p.x < ${_f(minX)} - 1.5 * aa || p.x > ${_f(maxX)} + 1.5 * aa || '
        'p.y < ${_f(minY)} - 1.5 * aa || p.y > ${_f(maxY)} + 1.5 * aa) return 1e5;',
      )
      ..writeln('  return evalFillSegs(p, $segStart, $segEnd, ${eo != 0});')
      ..writeln('}');
    return name;
  }

  String _ensureCompoundFillFn(
    List<int> geomIds,
    PathFillRule fillRule,
    _EmitState st,
  ) {
    final String key = geomIds.join('_');
    final String name =
        'sdComp_${key}_${fillRule == PathFillRule.evenOdd ? 1 : 0}';
    if (st.emittedFns.contains(name)) return name;
    st.emittedFns.add(name);

    final int pid = _packCompoundFillPath(geomIds, fillRule, st);
    final StringBuffer fn = st.geomHelpers;
    fn.writeln('float $name(vec2 p, float aa) {');
    if (pid < 0) {
      fn
        ..writeln('  return 1e5;')
        ..writeln('}');
      return name;
    }
    final (double minX, double minY, double maxX, double maxY) =
        st.pathBBox[pid];
    final (int segStart, int segEnd, int eo, int _) = st.pathMeta[pid];
    st.needsEvalFillSegs = true;
    fn
      ..writeln(
        '  if (p.x < ${_f(minX)} - 1.5 * aa || p.x > ${_f(maxX)} + 1.5 * aa || '
        'p.y < ${_f(minY)} - 1.5 * aa || p.y > ${_f(maxY)} + 1.5 * aa) return 1e5;',
      )
      ..writeln('  return evalFillSegs(p, $segStart, $segEnd, ${eo != 0});')
      ..writeln('}');
    return name;
  }

  String _ensureStaticStrokeFn(int gid, IrGeometry g, _EmitState st) {
    final String name = 'stPath_$gid';
    if (st.emittedFns.contains(name)) return name;
    st.emittedFns.add(name);

    final int pid = _packStrokePath(gid, g, st);
    final StringBuffer fn = st.geomHelpers;
    fn.writeln('float $name(vec2 p, float pad) {');
    if (pid < 0) {
      fn
        ..writeln('  return 1e5;')
        ..writeln('}');
      return name;
    }
    final (double minX, double minY, double maxX, double maxY) =
        st.pathBBox[pid];
    final (int segStart, int segEnd, int _, int _) = st.pathMeta[pid];
    st.needsEvalStrokeSegs = true;
    fn
      ..writeln(
        '  if (p.x < ${_f(minX)} - pad || p.x > ${_f(maxX)} + pad || '
        'p.y < ${_f(minY)} - pad || p.y > ${_f(maxY)} + pad) return 1e5;',
      )
      ..writeln('  return evalStrokeSegs(p, $segStart, $segEnd);')
      ..writeln('}');
    return name;
  }

  String _ensureStaticStrokeCapFn(int gid, IrGeometry g, _EmitState st) {
    final String name = 'stPathCap_$gid';
    if (st.emittedFns.contains(name)) return name;
    st.emittedFns.add(name);

    final int pid = _packStrokePath(gid, g, st);
    final StringBuffer fn = st.geomHelpers;
    fn.writeln('float $name(vec2 p, float hw, int cap, float pad) {');
    if (pid < 0) {
      fn
        ..writeln('  return 1e5;')
        ..writeln('}');
      return name;
    }
    final (double minX, double minY, double maxX, double maxY) =
        st.pathBBox[pid];
    final (int segStart, int segEnd, int _, int _) = st.pathMeta[pid];
    st.needsEvalStrokeSegsCap = true;
    fn
      ..writeln(
        '  if (p.x < ${_f(minX)} - pad || p.x > ${_f(maxX)} + pad || '
        'p.y < ${_f(minY)} - pad || p.y > ${_f(maxY)} + pad) return 1e5;',
      )
      ..writeln('  return evalStrokeSegsCap(p, $segStart, $segEnd, hw, cap);')
      ..writeln('}');
    return name;
  }

  String _ensureStaticStrokeMiterFn(int gid, IrGeometry g, _EmitState st) {
    final String name = 'stPathMiter_$gid';
    if (st.emittedFns.contains(name)) return name;
    st.emittedFns.add(name);

    final int pid = _packStrokePath(gid, g, st);
    final StringBuffer fn = st.geomHelpers;
    fn.writeln(
        'float $name(vec2 p, float hw, int cap, float miterLim, float pad) {');
    if (pid < 0) {
      fn
        ..writeln('  return 1e5;')
        ..writeln('}');
      return name;
    }
    final (double minX, double minY, double maxX, double maxY) =
        st.pathBBox[pid];
    final (int segStart, int segEnd, int _, int _) = st.pathMeta[pid];
    st.needsEvalStrokeSegsMiter = true;
    fn
      ..writeln(
        '  if (p.x < ${_f(minX)} - pad || p.x > ${_f(maxX)} + pad || '
        'p.y < ${_f(minY)} - pad || p.y > ${_f(maxY)} + pad) return 1e5;',
      )
      ..writeln(
          '  return evalStrokeSegsMiter(p, $segStart, $segEnd, hw, cap, miterLim);')
      ..writeln('}');
    return name;
  }

  String _ensureTrimStrokeFn(int gid, IrGeometry g, _EmitState st) {
    final String name = 'trPath_$gid';
    if (st.emittedFns.contains(name)) return name;
    st.emittedFns.add(name);

    final int pid = _packTrimPath(gid, g, st);
    final StringBuffer fn = st.geomHelpers;
    fn.writeln(
      'float $name(vec2 p, float ts, float te, float toff, float pad) {',
    );
    if (pid < 0) {
      fn
        ..writeln('  return 1e5;')
        ..writeln('}');
      return name;
    }
    final (double minX, double minY, double maxX, double maxY) =
        st.pathBBox[pid];
    final (int segStart, int segEnd, int lenBase, int _) = st.pathMeta[pid];
    st.needsEvalTrimSegs = true;
    fn
      ..writeln(
        '  if (p.x < ${_f(minX)} - pad || p.x > ${_f(maxX)} + pad || '
        'p.y < ${_f(minY)} - pad || p.y > ${_f(maxY)} + pad) return 1e5;',
      )
      ..writeln(
        '  return evalTrimSegs(p, $segStart, $segEnd, $lenBase, ts, te, toff);',
      )
      ..writeln('}');
    return name;
  }

  String _ensureDashStrokeFn(int gid, IrGeometry g, _EmitState st) {
    final String name = 'dsPath_$gid';
    if (st.emittedFns.contains(name)) return name;
    st.emittedFns.add(name);

    final int pid = _packDashPath(gid, g, st);
    final StringBuffer fn = st.geomHelpers;
    fn.writeln(
      'float $name(vec2 p, float dashLen, float period, float offset, float pad) {',
    );
    if (pid < 0) {
      fn
        ..writeln('  return 1e5;')
        ..writeln('}');
      return name;
    }
    final (double minX, double minY, double maxX, double maxY) =
        st.pathBBox[pid];
    final (int segStart, int segEnd, int lenBase, int _) = st.pathMeta[pid];
    st.needsEvalDashSegs = true;
    fn
      ..writeln(
        '  if (p.x < ${_f(minX)} - pad || p.x > ${_f(maxX)} + pad || '
        'p.y < ${_f(minY)} - pad || p.y > ${_f(maxY)} + pad) return 1e5;',
      )
      ..writeln(
        '  return evalDashSegs(p, $segStart, $segEnd, $lenBase, dashLen, period, offset);',
      )
      ..writeln('}');
    return name;
  }

  String _ensureDashStrokeButtFn(int gid, IrGeometry g, _EmitState st) {
    final String name = 'dsPathButt_$gid';
    if (st.emittedFns.contains(name)) return name;
    st.emittedFns.add(name);

    final int pid = _packDashPath(gid, g, st);
    final StringBuffer fn = st.geomHelpers;
    fn.writeln(
      'float $name(vec2 p, float dashLen, float period, float offset, float hw, float pad) {',
    );
    if (pid < 0) {
      fn
        ..writeln('  return 1e5;')
        ..writeln('}');
      return name;
    }
    final (double minX, double minY, double maxX, double maxY) =
        st.pathBBox[pid];
    final (int segStart, int segEnd, int lenBase, int _) = st.pathMeta[pid];
    st.needsEvalDashSegsButt = true;
    fn
      ..writeln(
        '  if (p.x < ${_f(minX)} - pad || p.x > ${_f(maxX)} + pad || '
        'p.y < ${_f(minY)} - pad || p.y > ${_f(maxY)} + pad) return 1e5;',
      )
      ..writeln(
        '  return evalDashSegsButt(p, $segStart, $segEnd, $lenBase, dashLen, period, offset, hw);',
      )
      ..writeln('}');
    return name;
  }

  String _ensureMorphPathFn(
    int gid,
    IrGeometry g,
    IrTrack track,
    _EmitState st,
  ) {
    final String name = 'sdMorph_$gid';
    if (st.emittedFns.contains(name)) return name;
    st.emittedFns.add(name);

    final int pid = _packMorphPath(gid, g, track, st);
    final StringBuffer fn = st.geomHelpers;
    fn.writeln('float $name(vec2 p, float f, float aa) {');
    if (pid < 0) {
      fn
        ..writeln('  return 1e5;')
        ..writeln('}');
      return name;
    }
    final (double minX, double minY, double maxX, double maxY) =
        st.pathBBox[pid];
    final (int kfStart, int kfCount, int vBase, int packedV) = st.pathMeta[pid];
    final int nVerts = packedV >> 2;
    final bool evenOdd = (packedV & 1) != 0;
    st.needsEvalMorph = true;
    fn
      ..writeln(
        '  if (p.x < ${_f(minX)} - 1.5 * aa || p.x > ${_f(maxX)} + 1.5 * aa || '
        'p.y < ${_f(minY)} - 1.5 * aa || p.y > ${_f(maxY)} + 1.5 * aa) return 1e5;',
      )
      ..writeln(
        '  return evalMorphPath(p, f, $kfStart, $kfCount, $vBase, $nVerts, $evenOdd);',
      )
      ..writeln('}');
    return name;
  }

  // ---------------------------------------------------------------------------
  // Track expression lowering -> inline 2-kf fast-path & lazy `const` tables
  // ---------------------------------------------------------------------------

  bool _needsTableLookup(IrTrack track) {
    final List<IrKeyframe> kfs = track.keyframes;
    if (kfs.length <= 1) return false;
    if (kfs.length == 2 &&
        kfs.first.interpolation != InterpolationMode.cubicBezier &&
        !kfs.first.hasSpatialTangents) {
      return false;
    }
    return true;
  }

  int _packScalarTrackSlot(int trackIdx, _EmitState st) {
    final int? cached = st.scalarSlotByTrack[trackIdx];
    if (cached != null) return cached;
    st.usedTrackIds.add(trackIdx);
    final IrTrack track = st.tracks[trackIdx];
    final List<IrKeyframe> kfs = track.keyframes;
    final int start = st.kfScalar.length;
    for (final IrKeyframe k in kfs) {
      final double v = switch (track.valueType) {
        KeyframeValueType.boolVal => k.boolValue ? 1.0 : 0.0,
        KeyframeValueType.intVal => k.intValue.toDouble(),
        _ => k.scalarValue,
      };
      final int easeIdx = k.interpolation == InterpolationMode.cubicBezier
          ? st.internEase(k.easingX1, k.easingY1, k.easingX2, k.easingY2)
          : -1;
      st.kfScalar.add(
        (
          k.frame,
          v,
          _interpCode(k.interpolation).toDouble(),
          easeIdx.toDouble()
        ),
      );
    }
    final int slot = st.scalarTrackRanges.length;
    st.scalarTrackRanges.add((start, kfs.length));
    st.scalarSlotByTrack[trackIdx] = slot;
    st.needsEvalScalar = true;
    return slot;
  }

  int _packMatTrackSlot(int trackIdx, _EmitState st) {
    final int? cached = st.matSlotByTrack[trackIdx];
    if (cached != null) return cached;
    st.usedTrackIds.add(trackIdx);
    final IrTrack track = st.tracks[trackIdx];
    final double artDim = math.max(st.width, st.height);
    final List<IrKeyframe> matKfs = _decimateMatKeyframes(
      track.keyframes,
      posTol: math.max(0.25, artDim * 0.0022),
      linTol: 0.025,
    );
    final int start = st.kfMatA.length;
    for (final IrKeyframe k in matKfs) {
      final List<double> m =
          k.floatListValue ?? const <double>[1, 0, 0, 1, 0, 0];
      final int easeIdx = k.interpolation == InterpolationMode.cubicBezier
          ? st.internEase(k.easingX1, k.easingY1, k.easingX2, k.easingY2)
          : -1;
      final double packedMeta =
          _interpCode(k.interpolation) + 4.0 * (easeIdx + 1);
      st.kfMatA.add((
        k.frame,
        m.length >= 6 ? m[0] : 1.0,
        m.length >= 6 ? m[1] : 0.0,
        m.length >= 6 ? m[2] : 0.0,
      ));
      st.kfMatB.add((
        m.length >= 6 ? m[3] : 1.0,
        m.length >= 6 ? m[4] : 0.0,
        m.length >= 6 ? m[5] : 0.0,
        packedMeta,
      ));
    }
    final int slot = st.matTrackRanges.length;
    st.matTrackRanges.add((start, matKfs.length));
    st.matSlotByTrack[trackIdx] = slot;
    st.needsEvalMat = true;
    return slot;
  }

  String _trackExpr(int trackIdx, _EmitState st) {
    final (int, String) cacheKey = (trackIdx, st.frameExpr);
    final String? cached = st.trackExprCache[cacheKey];
    if (cached != null) return cached;
    st.usedTrackIds.add(trackIdx);
    final String fr = st.frameExpr;

    final IrTrack track = st.tracks[trackIdx];
    final List<IrKeyframe> kfs = track.keyframes;

    if (kfs.isEmpty) {
      final String zero = switch (track.valueType) {
        KeyframeValueType.scalar ||
        KeyframeValueType.boolVal ||
        KeyframeValueType.intVal =>
          '0.0',
        KeyframeValueType.vec2 => 'vec2(0.0)',
        KeyframeValueType.color => 'vec4(0.0)',
        KeyframeValueType.floatList => 'mat3(1.0)',
      };
      return st.trackExprCache[cacheKey] = zero;
    }

    if (kfs.length == 1) {
      final IrKeyframe k = kfs.first;
      final String lit = switch (track.valueType) {
        KeyframeValueType.scalar => _f(k.scalarValue),
        KeyframeValueType.boolVal => k.boolValue ? '1.0' : '0.0',
        KeyframeValueType.intVal => _f(k.intValue.toDouble()),
        KeyframeValueType.vec2 => 'vec2(${_f(k.vec2X)}, ${_f(k.vec2Y)})',
        KeyframeValueType.color => _argbVec4(k.colorValue),
        KeyframeValueType.floatList => _floatListToMat3(k.floatListValue),
      };
      return st.trackExprCache[cacheKey] = lit;
    }

    // 2-keyframe inline fast-path (linear or hold, no cubic/spatial): zero
    // table lookup, zero binary search, zero loop overhead!
    if (kfs.length == 2 &&
        kfs[0].interpolation != InterpolationMode.cubicBezier &&
        !kfs[0].hasSpatialTangents &&
        track.valueType != KeyframeValueType.floatList) {
      final IrKeyframe a = kfs[0];
      final IrKeyframe b = kfs[1];
      final bool isHold = a.interpolation == InterpolationMode.hold;
      final double span = math.max(1e-5, b.frame - a.frame);
      final String tExpr =
          'clamp(($fr - ${_f(a.frame)}) / ${_f(span)}, 0.0, 1.0)';
      switch (track.valueType) {
        case KeyframeValueType.scalar:
        case KeyframeValueType.boolVal:
        case KeyframeValueType.intVal:
          final double v0 = switch (track.valueType) {
            KeyframeValueType.boolVal => a.boolValue ? 1.0 : 0.0,
            KeyframeValueType.intVal => a.intValue.toDouble(),
            _ => a.scalarValue,
          };
          final double v1 = switch (track.valueType) {
            KeyframeValueType.boolVal => b.boolValue ? 1.0 : 0.0,
            KeyframeValueType.intVal => b.intValue.toDouble(),
            _ => b.scalarValue,
          };
          return st.trackExprCache[cacheKey] = isHold
              ? '($fr >= ${_f(b.frame)} ? ${_f(v1)} : ${_f(v0)})'
              : 'mix(${_f(v0)}, ${_f(v1)}, $tExpr)';
        case KeyframeValueType.vec2:
          final String p0 = 'vec2(${_f(a.vec2X)}, ${_f(a.vec2Y)})';
          final String p1 = 'vec2(${_f(b.vec2X)}, ${_f(b.vec2Y)})';
          return st.trackExprCache[cacheKey] = isHold
              ? '($fr >= ${_f(b.frame)} ? $p1 : $p0)'
              : 'mix($p0, $p1, $tExpr)';
        case KeyframeValueType.color:
          final String c0 = _argbVec4(a.colorValue);
          final String c1 = _argbVec4(b.colorValue);
          return st.trackExprCache[cacheKey] = isHold
              ? '($fr >= ${_f(b.frame)} ? $c1 : $c0)'
              : 'mix($c0, $c1, $tExpr)';
        case KeyframeValueType.floatList:
          break;
      }
    }

    switch (track.valueType) {
      case KeyframeValueType.scalar:
      case KeyframeValueType.boolVal:
      case KeyframeValueType.intVal:
        final int slot = _packScalarTrackSlot(trackIdx, st);
        final (int start, int count) = st.scalarTrackRanges[slot];
        if (st.useScalarPreamble && fr == 'uFrame') {
          final int pSlot = st.preambleScalarRanges.length;
          st.preambleScalarRanges.add((start, count));
          return st.trackExprCache[cacheKey] = 'trS[$pSlot]';
        }
        return st.trackExprCache[cacheKey] = 'evalScalar($fr, $start, $count)';

      case KeyframeValueType.vec2:
        final int start = st.kfVec2.length;
        for (final IrKeyframe k in kfs) {
          final int easeIdx = k.interpolation == InterpolationMode.cubicBezier
              ? st.internEase(k.easingX1, k.easingY1, k.easingX2, k.easingY2)
              : -1;
          final int spIdx = k.hasSpatialTangents
              ? st.addSpatial(
                  k.spatialOutX,
                  k.spatialOutY,
                  k.spatialInX,
                  k.spatialInY,
                )
              : -1;
          st.kfVec2.add(
            (
              k.frame,
              k.vec2X,
              k.vec2Y,
              _interpCode(k.interpolation).toDouble()
            ),
          );
          st.kfVec2Meta.add((easeIdx.toDouble(), spIdx.toDouble()));
        }
        st.needsEvalVec2 = true;
        if (st.useVec2Preamble && fr == 'uFrame') {
          final int pSlot = st.preambleVec2Ranges.length;
          st.preambleVec2Ranges.add((start, kfs.length));
          return st.trackExprCache[cacheKey] = 'trV[$pSlot]';
        }
        return st.trackExprCache[cacheKey] =
            'evalVec2($fr, $start, ${kfs.length})';

      case KeyframeValueType.color:
        final int start = st.kfColMeta.length;
        for (final IrKeyframe k in kfs) {
          final int easeIdx = k.interpolation == InterpolationMode.cubicBezier
              ? st.internEase(k.easingX1, k.easingY1, k.easingX2, k.easingY2)
              : -1;
          st.kfColMeta.add((
            k.frame,
            _interpCode(k.interpolation).toDouble(),
            easeIdx.toDouble(),
            0.0,
          ));
          st.kfColVal.add(k.colorValue);
        }
        st.needsEvalColor = true;
        if (st.useColorPreamble && fr == 'uFrame') {
          final int pSlot = st.preambleColorRanges.length;
          st.preambleColorRanges.add((start, kfs.length));
          return st.trackExprCache[cacheKey] = 'trC[$pSlot]';
        }
        return st.trackExprCache[cacheKey] =
            'evalColor($fr, $start, ${kfs.length})';

      case KeyframeValueType.floatList:
        final int slot = _packMatTrackSlot(trackIdx, st);
        final (int start, int count) = st.matTrackRanges[slot];
        return st.trackExprCache[cacheKey] = 'evalMat($fr, $start, $count)';
    }
  }

  // ---------------------------------------------------------------------------
  // Node / Paint / Motion-path expressions
  // ---------------------------------------------------------------------------

  String _nodeOpacityExpr(
      int compIdx, int nodeIdx, IrNode node, _EmitState st) {
    final int? tr = st.lookup(
      TrackTargetKind.node,
      compIdx,
      nodeIdx,
      AnimatedProperty.opacity,
    );
    if (tr != null) {
      return 'clamp(${_trackExpr(tr, st)}, 0.0, 1.0)';
    }
    return _f(node.opacity.clamp(0.0, 1.0));
  }

  String _nodeMatrixExpr(int compIdx, int nodeIdx, IrNode node, _EmitState st) {
    String? motionExpr;
    final int? mpGid = node.motionPathGeometryId;
    if (mpGid != null && mpGid >= 0 && mpGid < st.doc.geometries.length) {
      final int? mpTr = st.lookup(
        TrackTargetKind.node,
        compIdx,
        nodeIdx,
        AnimatedProperty.motionPathProgress,
      );
      if (mpTr != null) {
        motionExpr = _motionPathCallExpr(
          mpGid,
          progressExpr: _trackExpr(mpTr, st),
          autoOrient: node.motionAutoOrient,
          st: st,
        );
      }
    }

    String wrapMotion(String baseMat) {
      if (motionExpr == null) return baseMat;
      if (baseMat == 'mat3(1.0)') return motionExpr;
      return '($motionExpr * $baseMat)';
    }

    final int? matTr = st.lookup(
      TrackTargetKind.node,
      compIdx,
      nodeIdx,
      AnimatedProperty.affineMatrix,
    );
    if (matTr != null) {
      return wrapMotion(_trackExpr(matTr, st));
    }

    final IrTransform tf = node.transform;
    if (tf.affineMatrix != null && tf.affineMatrix!.length == 6) {
      final List<double> m = tf.affineMatrix!;
      if ((m[0] - 1).abs() < 1e-5 &&
          m[1].abs() < 1e-5 &&
          m[2].abs() < 1e-5 &&
          (m[3] - 1).abs() < 1e-5 &&
          m[4].abs() < 1e-5 &&
          m[5].abs() < 1e-5) {
        return wrapMotion('mat3(1.0)');
      }
      return wrapMotion(_floatListToMat3(m));
    }

    final int? posTr = st.lookup(
        TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.position);
    final int? pxTr = st.lookup(
        TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.positionX);
    final int? pyTr = st.lookup(
        TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.positionY);
    final int? ancTr = st.lookup(
        TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.anchor);
    final int? sclTr = st.lookup(
        TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.scale);
    final int? sxTr = st.lookup(
        TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.scaleX);
    final int? syTr = st.lookup(
        TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.scaleY);
    final int? rotTr = st.lookup(
        TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.rotation);
    final int? skTr = st.lookup(
        TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.skew);
    final int? skaTr = st.lookup(
        TrackTargetKind.node, compIdx, nodeIdx, AnimatedProperty.skewAxis);

    final bool anyAnim = posTr != null ||
        pxTr != null ||
        pyTr != null ||
        ancTr != null ||
        sclTr != null ||
        sxTr != null ||
        syTr != null ||
        rotTr != null ||
        skTr != null ||
        skaTr != null;

    if (!anyAnim && tf.isIdentity) return wrapMotion('mat3(1.0)');

    final String posExpr = posTr != null
        ? _trackExpr(posTr, st)
        : 'vec2(${pxTr != null ? _trackExpr(pxTr, st) : _f(tf.posX)}, '
            '${pyTr != null ? _trackExpr(pyTr, st) : _f(tf.posY)})';
    final String ancExpr = ancTr != null
        ? _trackExpr(ancTr, st)
        : 'vec2(${_f(tf.anchorX)}, ${_f(tf.anchorY)})';
    final String sclExpr = sclTr != null
        ? _trackExpr(sclTr, st)
        : 'vec2(${sxTr != null ? _trackExpr(sxTr, st) : _f(tf.scaleX)}, '
            '${syTr != null ? _trackExpr(syTr, st) : _f(tf.scaleY)})';
    final String rotExpr =
        rotTr != null ? _trackExpr(rotTr, st) : _f(tf.rotation);

    if (skTr != null || skaTr != null || tf.skew.abs() > 1e-5) {
      final String skExpr = skTr != null ? _trackExpr(skTr, st) : _f(tf.skew);
      final String skaExpr =
          skaTr != null ? _trackExpr(skaTr, st) : _f(tf.skewAxis);
      return wrapMotion(
        'trsSkewMat($posExpr, $ancExpr, $sclExpr, $rotExpr, $skExpr, $skaExpr)',
      );
    }

    return wrapMotion('trsMat($posExpr, $ancExpr, $sclExpr, $rotExpr)');
  }

  String _motionPathCallExpr(
    int gid, {
    required String progressExpr,
    required bool autoOrient,
    required _EmitState st,
  }) {
    final (int start, int kSamples)? cached = st.motionRangeByGid[gid];
    if (cached != null) {
      return cached.$2 == 0
          ? 'mat3(1.0)'
          : 'evalMotionMat($progressExpr, ${cached.$1}, ${cached.$2}, $autoOrient)';
    }

    final IrGeometry g = st.doc.geometries[gid];
    final List<List<(double, double)>> subpaths = _flattenPath(
      g.verbs,
      g.coordinates,
      math.min(st.effectiveTolerance, 0.35),
    );
    final List<((double, double), (double, double), double)> segs =
        <((double, double), (double, double), double)>[];
    double totalLen = 0.0;
    for (final List<(double, double)> poly in subpaths) {
      for (int i = 0; i + 1 < poly.length; i++) {
        final (double x0, double y0) = poly[i];
        final (double x1, double y1) = poly[i + 1];
        final double dx = x1 - x0;
        final double dy = y1 - y0;
        final double len = math.sqrt(dx * dx + dy * dy);
        if (len > 1e-5) {
          segs.add(((x0, y0), (x1, y1), len));
          totalLen += len;
        }
      }
    }

    if (segs.isEmpty || totalLen <= 1e-5) {
      st.motionRangeByGid[gid] = (0, 0);
      return 'mat3(1.0)';
    }

    const int kSamples = 48;
    final int start = st.motionSamples.length;
    for (int i = 0; i <= kSamples; i++) {
      final double target = (i / kSamples) * totalLen;
      double acc = 0.0;
      double px = segs.first.$1.$1;
      double py = segs.first.$1.$2;
      double dx = 1.0;
      double dy = 0.0;
      for (int si = 0; si < segs.length; si++) {
        final ((double, double) a, (double, double) b, double len) = segs[si];
        if (target <= acc + len || si == segs.length - 1) {
          final double frac = ((target - acc) / len).clamp(0.0, 1.0);
          px = a.$1 + (b.$1 - a.$1) * frac;
          py = a.$2 + (b.$2 - a.$2) * frac;
          dx = (b.$1 - a.$1) / len;
          dy = (b.$2 - a.$2) / len;
          break;
        }
        acc += len;
      }
      st.motionSamples.add((px, py, dx, dy));
    }
    st.motionRangeByGid[gid] = (start, kSamples);
    st.needsEvalMotion = true;
    return 'evalMotionMat($progressExpr, $start, $kSamples, $autoOrient)';
  }

  String _paintColorExpr(int pid, IrPaint paint, String pVar, _EmitState st) {
    final int? sid = paint.shaderId;
    if (sid != null && sid >= 0 && sid < st.doc.shaders.length) {
      final IrShader sh = st.doc.shaders[sid];
      return _shaderColorExpr(sid, sh, pVar, st);
    }
    final int? colTr = st.lookup(
      TrackTargetKind.paint,
      0,
      pid,
      AnimatedProperty.color,
    );
    if (colTr != null) {
      return _trackExpr(colTr, st);
    }
    return _argbVec4(paint.color);
  }

  String _shaderColorExpr(int sid, IrShader sh, String pVar, _EmitState st) {
    final String name = 'grad_$sid';
    final int? startTr = st.lookup(
      TrackTargetKind.shader,
      0,
      sid,
      AnimatedProperty.gradientStart,
    );
    final int? endTr = st.lookup(
      TrackTargetKind.shader,
      0,
      sid,
      AnimatedProperty.gradientEnd,
    );
    final int? stopsTr = st.lookup(
      TrackTargetKind.shader,
      0,
      sid,
      AnimatedProperty.gradientStops,
    );
    final bool animPts = startTr != null || endTr != null;
    final String aExpr = startTr != null
        ? _trackExpr(startTr, st)
        : 'vec2(${_f(sh.startX)}, ${_f(sh.startY)})';
    final String bExpr = endTr != null
        ? _trackExpr(endTr, st)
        : 'vec2(${_f(sh.endX)}, ${_f(sh.endY)})';

    if (!st.emittedFns.contains(name)) {
      st.emittedFns.add(name);
      final StringBuffer fn = st.geomHelpers;
      if (animPts) {
        fn.writeln('vec4 $name(vec2 p, vec2 a, vec2 b) {');
      } else {
        fn.writeln('vec4 $name(vec2 p) {');
      }
      if (sh.kind == ShaderKind.linearGradient) {
        if (!animPts) {
          fn
            ..writeln('  vec2 a = $aExpr;')
            ..writeln('  vec2 b = $bExpr;');
        }
        fn
          ..writeln('  vec2 ab = b - a;')
          ..writeln('  float denom = max(dot(ab, ab), 1e-5);')
          ..writeln('  float t = clamp(dot(p - a, ab) / denom, 0.0, 1.0);');
      } else {
        if (animPts) {
          fn
            ..writeln('  float rad = max(length(b - a), 1e-4);')
            ..writeln('  float t = clamp(length(p - a) / rad, 0.0, 1.0);');
        } else {
          final double rad = sh.radius > 1e-4
              ? sh.radius
              : math.sqrt(
                  (sh.endX - sh.startX) * (sh.endX - sh.startX) +
                      (sh.endY - sh.startY) * (sh.endY - sh.startY),
                );
          fn
            ..writeln('  vec2 c = $aExpr;')
            ..writeln(
              '  float t = clamp(length(p - c) / max(${_f(rad)}, 1e-4), 0.0, 1.0);',
            );
        }
      }
      if (stopsTr != null &&
          st.tracks[stopsTr].keyframes.isNotEmpty &&
          (st.tracks[stopsTr].keyframes.first.floatListValue?.length ?? 0) >=
              5) {
        st.usedTrackIds.add(stopsTr);
        final List<IrKeyframe> kfs = st.tracks[stopsTr].keyframes;
        int stopCount = kfs.first.floatListValue!.length ~/ 5;
        for (final IrKeyframe k in kfs) {
          final int c = (k.floatListValue?.length ?? 0) ~/ 5;
          if (c < stopCount) stopCount = c;
        }
        if (stopCount <= 0) {
          fn.writeln('  return vec4(1.0);');
        } else {
          final List<String> sExprs = <String>[];
          final List<String> cExprs = <String>[];
          for (int si = 0; si < stopCount; si++) {
            final int o = si * 5;
            // Pack stop offset scalar track (or static literal if invariant)
            final double sFirst = kfs.first.floatListValue![o];
            bool sConst = true;
            for (final IrKeyframe k in kfs) {
              if ((k.floatListValue![o] - sFirst).abs() > 1e-4) {
                sConst = false;
                break;
              }
            }
            if (sConst) {
              sExprs.add(_f(sFirst));
            } else {
              final int sStart = st.kfScalar.length;
              for (final IrKeyframe k in kfs) {
                final int easeIdx =
                    k.interpolation == InterpolationMode.cubicBezier
                        ? st.internEase(
                            k.easingX1, k.easingY1, k.easingX2, k.easingY2)
                        : -1;
                st.kfScalar.add((
                  k.frame,
                  k.floatListValue![o],
                  _interpCode(k.interpolation).toDouble(),
                  easeIdx.toDouble(),
                ));
              }
              st.needsEvalScalar = true;
              sExprs.add('evalScalar(uFrame, $sStart, ${kfs.length})');
            }

            // Pack stop RGBA color track (or static literal if invariant)
            int argbAt(IrKeyframe k) {
              final List<double> v = k.floatListValue!;
              final int ri = (v[o + 1] * 255.0).round().clamp(0, 255);
              final int gi = (v[o + 2] * 255.0).round().clamp(0, 255);
              final int bi = (v[o + 3] * 255.0).round().clamp(0, 255);
              final int ai = (v[o + 4] * 255.0).round().clamp(0, 255);
              return (ai << 24) | (ri << 16) | (gi << 8) | bi;
            }

            final int cFirst = argbAt(kfs.first);
            bool cConst = true;
            for (final IrKeyframe k in kfs) {
              if (argbAt(k) != cFirst) {
                cConst = false;
                break;
              }
            }
            if (cConst) {
              cExprs.add(_argbVec4(cFirst));
            } else {
              final int cStart = st.kfColMeta.length;
              for (final IrKeyframe k in kfs) {
                final int easeIdx =
                    k.interpolation == InterpolationMode.cubicBezier
                        ? st.internEase(
                            k.easingX1, k.easingY1, k.easingX2, k.easingY2)
                        : -1;
                st.kfColMeta.add((
                  k.frame,
                  _interpCode(k.interpolation).toDouble(),
                  easeIdx.toDouble(),
                  0.0,
                ));
                st.kfColVal.add(argbAt(k));
              }
              st.needsEvalColor = true;
              cExprs.add('evalColor(uFrame, $cStart, ${kfs.length})');
            }
          }
          for (int si = 0; si < stopCount; si++) {
            fn
              ..writeln('  float gs$si = ${sExprs[si]};')
              ..writeln('  vec4 gc$si = ${cExprs[si]};');
          }
          fn.writeln('  vec4 col = gc0;');
          for (int si = 0; si + 1 < stopCount; si++) {
            fn.writeln(
              '  if (t >= gs$si) col = mix(gc$si, gc${si + 1}, clamp((t - gs$si) / max(1e-4, gs${si + 1} - gs$si), 0.0, 1.0));',
            );
          }
          fn.writeln('  return col;');
        }
      } else if (sh.colors.isEmpty) {
        fn.writeln('  return vec4(1.0);');
      } else if (sh.colors.length == 1) {
        fn.writeln('  return ${_argbVec4(sh.colors.first)};');
      } else {
        fn.writeln('  vec4 col = ${_argbVec4(sh.colors.first)};');
        for (int i = 0; i + 1 < sh.colors.length; i++) {
          final double s0 =
              i < sh.stops.length ? sh.stops[i] : i / (sh.colors.length - 1);
          final double s1 = (i + 1) < sh.stops.length
              ? sh.stops[i + 1]
              : (i + 1) / (sh.colors.length - 1);
          final String c0 = _argbVec4(sh.colors[i]);
          final String c1 = _argbVec4(sh.colors[i + 1]);
          final double span = math.max(1e-4, s1 - s0);
          fn.writeln(
            '  if (t >= ${_f(s0)}) col = mix($c0, $c1, clamp((t - ${_f(s0)}) / ${_f(span)}, 0.0, 1.0));',
          );
        }
        fn.writeln('  return col;');
      }
      fn.writeln('}');
    }
    return animPts ? '$name($pVar, $aExpr, $bExpr)' : '$name($pVar)';
  }

  (String, String) _paintDashExprs(int pid, IrPaint paint, _EmitState st) {
    final int? dashTr =
        st.lookup(TrackTargetKind.paint, 0, pid, AnimatedProperty.dashArray);
    if (dashTr != null) {
      final (int, String) dashCacheKey = (dashTr, st.frameExpr);
      final String? cached = st.trackExprCache[dashCacheKey];
      final String vecExpr;
      if (cached != null) {
        vecExpr = cached;
      } else {
        st.usedTrackIds.add(dashTr);
        final List<IrKeyframe> kfs = st.tracks[dashTr].keyframes;
        (double, double) pairFor(IrKeyframe k) {
          final List<double> da = k.floatListValue ?? const <double>[];
          final double d = da.isNotEmpty ? math.max(0.5, da[0]) : 0.5;
          final double g = da.length > 1 ? math.max(0.5, da[1]) : d;
          return (d, d + g);
        }

        if (kfs.isEmpty) {
          vecExpr = 'vec2(1.0, 2.0)';
        } else if (kfs.length == 1) {
          final (double d, double p) = pairFor(kfs.first);
          vecExpr = 'vec2(${_f(d)}, ${_f(p)})';
        } else {
          final int start = st.kfVec2.length;
          for (final IrKeyframe k in kfs) {
            final (double d, double p) = pairFor(k);
            final int easeIdx = k.interpolation == InterpolationMode.cubicBezier
                ? st.internEase(k.easingX1, k.easingY1, k.easingX2, k.easingY2)
                : -1;
            st.kfVec2.add(
              (k.frame, d, p, _interpCode(k.interpolation).toDouble()),
            );
            st.kfVec2Meta.add((easeIdx.toDouble(), -1.0));
          }
          st.needsEvalVec2 = true;
          vecExpr = 'evalVec2(${st.frameExpr}, $start, ${kfs.length})';
        }
        st.trackExprCache[dashCacheKey] = vecExpr;
      }
      return ('max(($vecExpr).x, 0.5)', 'max(($vecExpr).y, 1.0)');
    }
    final List<double> da = paint.dashArray ?? const <double>[1.0, 1.0];
    final double dashLen = da.isNotEmpty ? math.max(0.5, da[0]) : 1.0;
    final double gapLen = da.length > 1 ? math.max(0.5, da[1]) : dashLen;
    return (_f(dashLen), _f(dashLen + gapLen));
  }

  String _paintScalarExpr(
    int pid,
    AnimatedProperty prop,
    double fallback,
    _EmitState st,
  ) {
    final int? tr = st.lookup(TrackTargetKind.paint, 0, pid, prop);
    return tr != null ? _trackExpr(tr, st) : _f(fallback);
  }

  String _geomScalarExpr(
    int gid,
    AnimatedProperty prop,
    double fallback,
    _EmitState st,
  ) {
    final int? tr = st.lookup(TrackTargetKind.geometry, 0, gid, prop);
    return tr != null ? _trackExpr(tr, st) : _f(fallback);
  }

  String _geomPosExpr(
      int gid, double fallbackX, double fallbackY, _EmitState st) {
    final int? posTr =
        st.lookup(TrackTargetKind.geometry, 0, gid, AnimatedProperty.position);
    if (posTr != null) return _trackExpr(posTr, st);
    final String xExpr =
        _geomScalarExpr(gid, AnimatedProperty.positionX, fallbackX, st);
    final String yExpr =
        _geomScalarExpr(gid, AnimatedProperty.positionY, fallbackY, st);
    return 'vec2($xExpr, $yExpr)';
  }

  String _effectScalarExpr(
    int fxId,
    AnimatedProperty prop,
    double fallback,
    _EmitState st,
  ) {
    final int? tr = st.lookup(TrackTargetKind.effect, 0, fxId, prop);
    return tr != null ? _trackExpr(tr, st) : _f(fallback);
  }

  // ---------------------------------------------------------------------------
  // Emit compact `const` GPU data tables & shared dynamic evaluators
  // ---------------------------------------------------------------------------

  void _emitIvec2Table(StringBuffer out, String name, List<(int, int)> rows) {
    if (rows.isEmpty) return;
    out.writeln('const ivec2 $name[${rows.length}] = ivec2[${rows.length}](');
    for (int i = 0; i < rows.length; i++) {
      final (int a, int b) = rows[i];
      out.write('  ivec2($a,$b)');
      out.writeln(i + 1 < rows.length ? ',' : ');');
    }
    out.writeln();
  }

  void _emitConstTables(
    StringBuffer out,
    _EmitState st,
    List<int>? tileRanges,
    List<int>? tileItems,
  ) {
    if (st.segs.isNotEmpty) {
      out.writeln(
          'const vec4 SEGS[${st.segs.length}] = vec4[${st.segs.length}](');
      for (int i = 0; i < st.segs.length; i++) {
        final (double ax, double ay, double bx, double by) = st.segs[i];
        out.write('  vec4(${_f(ax)},${_f(ay)},${_f(bx)},${_f(by)})');
        out.writeln(i + 1 < st.segs.length ? ',' : ');');
      }
      out.writeln();
    }
    if (st.segLens.isNotEmpty) {
      out.writeln(
        'const vec2 SEG_LENS[${st.segLens.length}] = vec2[${st.segLens.length}](',
      );
      for (int i = 0; i < st.segLens.length; i++) {
        final (double l0, double l1) = st.segLens[i];
        out.write('  vec2(${_f(l0)},${_f(l1)})');
        out.writeln(i + 1 < st.segLens.length ? ',' : ');');
      }
      out.writeln();
    }
    if (st.usesPathTable && st.pathBBox.isNotEmpty) {
      out.writeln(
        'const vec4 PATH_BBOX[${st.pathBBox.length}] = vec4[${st.pathBBox.length}](',
      );
      for (int i = 0; i < st.pathBBox.length; i++) {
        final (double x0, double y0, double x1, double y1) = st.pathBBox[i];
        out.write('  vec4(${_f(x0)},${_f(y0)},${_f(x1)},${_f(y1)})');
        out.writeln(i + 1 < st.pathBBox.length ? ',' : ');');
      }
      out.writeln(
        'const ivec4 PATH_META[${st.pathMeta.length}] = ivec4[${st.pathMeta.length}](',
      );
      for (int i = 0; i < st.pathMeta.length; i++) {
        final (int a, int b, int c, int d) = st.pathMeta[i];
        out.write('  ivec4($a,$b,$c,$d)');
        out.writeln(i + 1 < st.pathMeta.length ? ',' : ');');
      }
      out.writeln();
    }
    if (st.easeTable.isNotEmpty) {
      out.writeln(
        'const vec4 EASE[${st.easeTable.length}] = vec4[${st.easeTable.length}](',
      );
      for (int i = 0; i < st.easeTable.length; i++) {
        final (double x1, double y1, double x2, double y2) = st.easeTable[i];
        out.write('  vec4(${_f(x1)},${_f(y1)},${_f(x2)},${_f(y2)})');
        out.writeln(i + 1 < st.easeTable.length ? ',' : ');');
      }
      out.writeln();
    }
    if (st.spatialTable.isNotEmpty) {
      out.writeln(
        'const vec4 SPATIAL[${st.spatialTable.length}] = vec4[${st.spatialTable.length}](',
      );
      for (int i = 0; i < st.spatialTable.length; i++) {
        final (double ox, double oy, double ix, double iy) = st.spatialTable[i];
        out.write('  vec4(${_f(ox)},${_f(oy)},${_f(ix)},${_f(iy)})');
        out.writeln(i + 1 < st.spatialTable.length ? ',' : ');');
      }
      out.writeln();
    }
    if (st.kfScalar.isNotEmpty) {
      out.writeln(
        'const vec4 KF_SCALAR[${st.kfScalar.length}] = vec4[${st.kfScalar.length}](',
      );
      for (int i = 0; i < st.kfScalar.length; i++) {
        final (double f, double v, double m, double e) = st.kfScalar[i];
        out.write('  vec4(${_f(f)},${_f(v)},${_f(m)},${_f(e)})');
        out.writeln(i + 1 < st.kfScalar.length ? ',' : ');');
      }
      out.writeln();
      if (st.usedHoistedOpTr) {
        _emitIvec2Table(out, 'TR_SCALAR', st.scalarTrackRanges);
      }
      if (st.preambleScalarRanges.isNotEmpty) {
        _emitIvec2Table(out, 'TR_PRE_S', st.preambleScalarRanges);
      }
    }
    if (st.kfVec2.isNotEmpty) {
      out.writeln(
        'const vec4 KF_VEC2[${st.kfVec2.length}] = vec4[${st.kfVec2.length}](',
      );
      for (int i = 0; i < st.kfVec2.length; i++) {
        final (double f, double x, double y, double m) = st.kfVec2[i];
        out.write('  vec4(${_f(f)},${_f(x)},${_f(y)},${_f(m)})');
        out.writeln(i + 1 < st.kfVec2.length ? ',' : ');');
      }
      out.writeln(
        'const vec2 KF_VEC2_META[${st.kfVec2Meta.length}] = vec2[${st.kfVec2Meta.length}](',
      );
      for (int i = 0; i < st.kfVec2Meta.length; i++) {
        final (double e, double sp) = st.kfVec2Meta[i];
        out.write('  vec2(${_f(e)},${_f(sp)})');
        out.writeln(i + 1 < st.kfVec2Meta.length ? ',' : ');');
      }
      out.writeln();
      if (st.preambleVec2Ranges.isNotEmpty) {
        _emitIvec2Table(out, 'TR_PRE_V', st.preambleVec2Ranges);
      }
    }
    if (st.kfColMeta.isNotEmpty) {
      out.writeln(
        'const vec4 KF_COL_META[${st.kfColMeta.length}] = vec4[${st.kfColMeta.length}](',
      );
      for (int i = 0; i < st.kfColMeta.length; i++) {
        final (double f, double m, double e, double _) = st.kfColMeta[i];
        out.write('  vec4(${_f(f)},${_f(m)},${_f(e)},0.0)');
        out.writeln(i + 1 < st.kfColMeta.length ? ',' : ');');
      }
      out.writeln(
        'const vec4 KF_COL_VAL[${st.kfColVal.length}] = vec4[${st.kfColVal.length}](',
      );
      for (int i = 0; i < st.kfColVal.length; i++) {
        out.write('  ${_argbVec4(st.kfColVal[i])}');
        out.writeln(i + 1 < st.kfColVal.length ? ',' : ');');
      }
      out.writeln();
      if (st.preambleColorRanges.isNotEmpty) {
        _emitIvec2Table(out, 'TR_PRE_C', st.preambleColorRanges);
      }
    }
    if (st.kfMatA.isNotEmpty) {
      out.writeln(
        'const vec4 KF_MAT_A[${st.kfMatA.length}] = vec4[${st.kfMatA.length}](',
      );
      for (int i = 0; i < st.kfMatA.length; i++) {
        final (double f, double a, double b, double c) = st.kfMatA[i];
        out.write('  vec4(${_f(f)},${_f(a)},${_f(b)},${_f(c)})');
        out.writeln(i + 1 < st.kfMatA.length ? ',' : ');');
      }
      out.writeln(
        'const vec4 KF_MAT_B[${st.kfMatB.length}] = vec4[${st.kfMatB.length}](',
      );
      for (int i = 0; i < st.kfMatB.length; i++) {
        final (double d, double tx, double ty, double meta) = st.kfMatB[i];
        out.write('  vec4(${_f(d)},${_f(tx)},${_f(ty)},${_f(meta)})');
        out.writeln(i + 1 < st.kfMatB.length ? ',' : ');');
      }
      out.writeln();
      if (st.usedHoistedMatTr) {
        _emitIvec2Table(out, 'TR_MAT', st.matTrackRanges);
      }
    }
    if (st.kfMorph.isNotEmpty) {
      out.writeln(
        'const vec4 KF_MORPH[${st.kfMorph.length}] = vec4[${st.kfMorph.length}](',
      );
      for (int i = 0; i < st.kfMorph.length; i++) {
        final (double f, double m, double e, double _) = st.kfMorph[i];
        out.write('  vec4(${_f(f)},${_f(m)},${_f(e)},0.0)');
        out.writeln(i + 1 < st.kfMorph.length ? ',' : ');');
      }
      out.writeln(
        'const vec2 MORPH_V[${st.morphVerts.length}] = vec2[${st.morphVerts.length}](',
      );
      for (int i = 0; i < st.morphVerts.length; i++) {
        final (double x, double y) = st.morphVerts[i];
        out.write('  vec2(${_f(x)},${_f(y)})');
        out.writeln(i + 1 < st.morphVerts.length ? ',' : ');');
      }
      out.writeln();
    }
    if (st.motionSamples.isNotEmpty) {
      out.writeln(
        'const vec4 MOTION_SAMP[${st.motionSamples.length}] = vec4[${st.motionSamples.length}](',
      );
      for (int i = 0; i < st.motionSamples.length; i++) {
        final (double x, double y, double dx, double dy) = st.motionSamples[i];
        out.write('  vec4(${_f(x)},${_f(y)},${_f(dx)},${_f(dy)})');
        out.writeln(i + 1 < st.motionSamples.length ? ',' : ');');
      }
      out.writeln();
    }
    if (tileRanges != null && tileItems != null && tileItems.isNotEmpty) {
      out.writeln(
        'const uint TILE_RANGE[${tileRanges.length}] = uint[${tileRanges.length}](',
      );
      for (int i = 0; i < tileRanges.length; i++) {
        out.write('${tileRanges[i]}u');
        if (i + 1 < tileRanges.length) {
          out.write((i + 1) % 16 == 0 ? ',\n  ' : ',');
        } else {
          out.writeln(');');
        }
      }
      out.writeln(
        'const int TILE_ITEMS[${tileItems.length}] = int[${tileItems.length}](',
      );
      for (int i = 0; i < tileItems.length; i++) {
        out.write('${tileItems[i]}');
        if (i + 1 < tileItems.length) {
          out.write((i + 1) % 24 == 0 ? ',\n  ' : ',');
        } else {
          out.writeln(');');
        }
      }
      out.writeln();
    }
  }

  void _emitDynamicEvaluators(StringBuffer out, _EmitState st) {
    if (st.easeTable.isNotEmpty) {
      out.writeln('''
float applyInterp(float rawT, int mode, int easeIdx) {
  if (mode == 1) return 0.0;
  if (mode == 2 && easeIdx >= 0) {
    vec4 e = EASE[easeIdx];
    return solveCubicY(rawT, e.x, e.y, e.z, e.w);
  }
  return rawT;
}
''');
    } else {
      out.writeln('''
float applyInterp(float rawT, int mode, int easeIdx) {
  return mode == 1 ? 0.0 : rawT;
}
''');
    }

    int bsearchIters(int maxCount) {
      if (maxCount <= 2) return 1;
      return (maxCount - 1).bitLength.clamp(1, 12);
    }

    if (st.needsEvalScalar) {
      int maxScalarLen = 2;
      for (final (int _, int c) in st.scalarTrackRanges) {
        if (c > maxScalarLen) maxScalarLen = c;
      }
      if (st.scalarTrackRanges.isEmpty) {
        maxScalarLen = st.kfScalar.length;
      }
      final int sIters = bsearchIters(maxScalarLen);
      out.writeln('''
float evalScalar(float f, int start, int count) {
  int lo = start;
  int hi = start + count - 1;
  for (int it = 0; it < $sIters; it++) {
    if (lo + 1 >= hi) break;
    int mid = (lo + hi) >> 1;
    if (KF_SCALAR[mid].x <= f) lo = mid; else hi = mid;
  }
  vec4 a = KF_SCALAR[lo];
  vec4 b = KF_SCALAR[hi];
  float t = 0.0;
  if (f >= b.x) {
    t = 1.0;
  } else if (f > a.x) {
    float rawT = clamp((f - a.x) / max(b.x - a.x, 1e-5), 0.0, 1.0);
    t = applyInterp(rawT, int(a.z + 0.5), int(floor(a.w + 0.5)));
  }
  return mix(a.y, b.y, t);
}
''');
    }

    if (st.needsEvalVec2) {
      final int vIters = bsearchIters(st.kfVec2.length);
      final String spatialBranch = st.spatialTable.isNotEmpty
          ? '''
  int spIdx = int(floor(meta.y + 0.5));
  if (spIdx >= 0 && t > 0.0 && t < 1.0) {
    vec4 sp = SPATIAL[spIdx];
    return evalSpatialCubic(a.yz, b.yz, sp.xy, sp.zw, t);
  }'''
          : '';
      out.writeln('''
vec2 evalVec2(float f, int start, int count) {
  int lo = start;
  int hi = start + count - 1;
  for (int it = 0; it < $vIters; it++) {
    if (lo + 1 >= hi) break;
    int mid = (lo + hi) >> 1;
    if (KF_VEC2[mid].x <= f) lo = mid; else hi = mid;
  }
  vec4 a = KF_VEC2[lo];
  vec4 b = KF_VEC2[hi];
  vec2 meta = KF_VEC2_META[lo];
  float t = 0.0;
  if (f >= b.x) {
    t = 1.0;
  } else if (f > a.x) {
    float rawT = clamp((f - a.x) / max(b.x - a.x, 1e-5), 0.0, 1.0);
    t = applyInterp(rawT, int(a.w + 0.5), int(floor(meta.x + 0.5)));
  }$spatialBranch
  return mix(a.yz, b.yz, t);
}
''');
    }

    if (st.needsEvalColor) {
      final int cIters = bsearchIters(st.kfColMeta.length);
      out.writeln('''
vec4 evalColor(float f, int start, int count) {
  int lo = start;
  int hi = start + count - 1;
  for (int it = 0; it < $cIters; it++) {
    if (lo + 1 >= hi) break;
    int mid = (lo + hi) >> 1;
    if (KF_COL_META[mid].x <= f) lo = mid; else hi = mid;
  }
  vec4 a = KF_COL_META[lo];
  vec4 b = KF_COL_META[hi];
  float t = 0.0;
  if (f >= b.x) {
    t = 1.0;
  } else if (f > a.x) {
    float rawT = clamp((f - a.x) / max(b.x - a.x, 1e-5), 0.0, 1.0);
    t = applyInterp(rawT, int(a.y + 0.5), int(floor(a.z + 0.5)));
  }
  return mix(KF_COL_VAL[lo], KF_COL_VAL[hi], t);
}
''');
    }

    if (st.needsEvalMat) {
      int maxMatLen = 2;
      for (final (int _, int c) in st.matTrackRanges) {
        if (c > maxMatLen) maxMatLen = c;
      }
      if (st.matTrackRanges.isEmpty) {
        maxMatLen = st.kfMatA.length;
      }
      final int mIters = bsearchIters(maxMatLen);
      out.writeln('''
mat3 toMat3(vec4 a, vec2 tr) {
  return mat3(a.x, a.y, 0.0, a.z, a.w, 0.0, tr.x, tr.y, 1.0);
}
void evalMatOut(float f, int start, int count, out vec4 outA, out vec2 outB) {
  int lo = start;
  int hi = start + count - 1;
  for (int it = 0; it < $mIters; it++) {
    if (lo + 1 >= hi) break;
    int mid = (lo + hi) >> 1;
    if (KF_MAT_A[mid].x <= f) lo = mid; else hi = mid;
  }
  vec4 aa = KF_MAT_A[lo];
  vec4 ab = KF_MAT_B[lo];
  vec4 ba = KF_MAT_A[hi];
  vec4 bb = KF_MAT_B[hi];
  float t = 0.0;
  if (f >= ba.x) {
    t = 1.0;
  } else if (f > aa.x) {
    int packed = int(floor(ab.w + 0.5));
    int mode = packed & 3;
    int easeIdx = (packed >> 2) - 1;
    float rawT = clamp((f - aa.x) / max(ba.x - aa.x, 1e-5), 0.0, 1.0);
    t = applyInterp(rawT, mode, easeIdx);
  }
  outA = mix(vec4(aa.y, aa.z, aa.w, ab.x), vec4(ba.y, ba.z, ba.w, bb.x), t);
  outB = mix(ab.yz, bb.yz, t);
}
mat3 evalMat(float f, int start, int count) {
  vec4 a;
  vec2 b;
  evalMatOut(f, start, count, a, b);
  return toMat3(a, b);
}
''');
    }

    if (st.needsEvalMotion) {
      out.writeln('''
mat3 evalMotionMat(float progress, int start, int kSamples, bool autoOrient) {
  float s = clamp(progress, 0.0, 1.0) * float(kSamples);
  int idx = clamp(int(floor(s)), 0, kSamples - 1);
  float frac = clamp(s - float(idx), 0.0, 1.0);
  vec4 s0 = MOTION_SAMP[start + idx];
  vec4 s1 = MOTION_SAMP[start + idx + 1];
  vec2 pos = mix(s0.xy, s1.xy, frac);
  if (autoOrient) {
    vec2 tv = mix(s0.zw, s1.zw, frac);
    vec2 tanV = length(tv) > 1e-4 ? normalize(tv) : s0.zw;
    return mat3(tanV.x, tanV.y, 0.0, -tanV.y, tanV.x, 0.0, pos.x, pos.y, 1.0);
  }
  return mat3(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, pos.x, pos.y, 1.0);
}
''');
    }

    if (st.needsEvalFillSegs) {
      out.writeln('''
float evalFillSegs(vec2 p, int s, int e, bool evenOdd) {
  float d2 = 1e12;
  int wn = 0;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    segFillStep(p, sg.xy, sg.zw, d2, wn);
  }
  float sn = evenOdd ? (((wn & 1) != 0) ? -1.0 : 1.0) : ((wn != 0) ? -1.0 : 1.0);
  return sn * sqrt(d2);
}
''');
    }

    if (st.needsEvalStrokeSegs) {
      out.writeln('''
float evalStrokeSegs(vec2 p, int s, int e) {
  float d2 = 1e12;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    d2 = min(d2, segDist2(p, sg.xy, sg.zw));
  }
  return sqrt(d2);
}
''');
    }

    if (st.needsEvalStrokeSegsCap) {
      out.writeln('''
float evalStrokeSegsCap(vec2 p, int s, int e, float hw, int cap) {
  float sd = 1e5;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    vec2 d1 = sg.zw - sg.xy;
    float l1 = length(d1);
    if (l1 < 1e-3) continue;
    sd = min(sd, segCapSd(p, sg.xy, sg.zw, hw, cap));
    if (i + 1 < e) {
      vec4 nxt = SEGS[i + 1];
      vec2 d2 = nxt.zw - nxt.xy;
      float l2 = length(d2);
      if (length(nxt.xy - sg.zw) < 1e-2 && l2 > 1e-3) {
        if (dot(d1, d2) > -0.98 * l1 * l2) {
          sd = min(sd, length(p - sg.zw) - hw);
        }
      }
    }
  }
  return sd;
}
''');
    }

    if (st.needsEvalStrokeSegsMiter) {
      out.writeln('''
float evalStrokeSegsMiter(vec2 p, int s, int e, float hw, int cap, float miterLim) {
  float sd = 1e5;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    sd = min(sd, segCapSd(p, sg.xy, sg.zw, hw, cap));
    vec4 nxt = (i + 1 < e) ? SEGS[i + 1] : SEGS[s];
    if (length(sg.zw - nxt.xy) < 1e-2) {
      vec2 v = sg.zw;
      vec2 d1 = sg.zw - sg.xy;
      vec2 d2 = nxt.zw - nxt.xy;
      float l1 = length(d1);
      float l2 = length(d2);
      if (l1 > 1e-4 && l2 > 1e-4) {
        vec2 t1 = d1 / l1;
        vec2 t2 = d2 / l2;
        float cz = t1.x * t2.y - t1.y * t2.x;
        if (abs(cz) < 1e-3) {
          sd = min(sd, length(p - v) - hw);
        } else {
          float side = cz > 0.0 ? -1.0 : 1.0;
          vec2 n1 = vec2(-t1.y, t1.x) * side;
          vec2 n2 = vec2(-t2.y, t2.x) * side;
          vec2 bis = n1 + n2;
          float bLen = length(bis);
          float sinHalf = bLen * 0.5;
          float ratio = 1.0 / max(sinHalf, 1e-4);
          vec2 o1 = v + n1 * hw;
          vec2 o2 = v + n2 * hw;
          float backClip = max(-dot(p - v, t1), dot(p - v, t2));
          if (ratio <= miterLim) {
            float mSd = max(max(dot(p - o1, n1), dot(p - o2, n2)), backClip);
            sd = min(sd, mSd);
          } else if (bLen > 1e-4) {
            vec2 bn = bis / bLen;
            float bevSd = max(dot(p - o1, bn), backClip);
            sd = min(sd, bevSd);
          }
        }
      }
    }
  }
  return sd;
}
''');
    }

    if (st.needsEvalTrimSegs) {
      out.writeln('''
float evalTrimSegs(vec2 p, int s, int e, int lBase, float ts, float te, float toff) {
  float lo = clamp(min(ts, te), 0.0, 1.0);
  float hi = clamp(max(ts, te), 0.0, 1.0);
  if (hi - lo < 1e-4) return 1e5;
  float ns = lo + toff;
  float ne = hi + toff;
  float shift = floor(ns);
  ns -= shift;
  ne -= shift;
  float sw = ns;
  float ew = (ne <= 1.00001) ? min(ne, 1.0) : (ne - 1.0);
  bool full = (hi - lo) >= 0.999;
  float d2 = 1e12;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    vec2 ln = SEG_LENS[lBase + (i - s)];
    d2 = min(d2, trimSegDist2(p, sg.xy, sg.zw, ln.x, ln.y, sw, ew, full));
  }
  return sqrt(d2);
}
''');
    }

    if (st.needsEvalDashSegs) {
      out.writeln('''
float evalDashSegs(vec2 p, int s, int e, int lBase, float dashLen, float period, float offset) {
  float d2 = 1e12;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    vec2 ln = SEG_LENS[lBase + (i - s)];
    d2 = min(d2, dashSegDist2(p, sg.xy, sg.zw, ln.x, ln.y, dashLen, period, offset));
  }
  return sqrt(d2);
}
''');
    }

    if (st.needsEvalDashSegsButt) {
      out.writeln('''
float evalDashSegsButt(vec2 p, int s, int e, int lBase, float dashLen, float period, float offset, float hw) {
  float sd = 1e5;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    vec2 ln = SEG_LENS[lBase + (i - s)];
    sd = min(sd, dashSegSdButt(p, sg.xy, sg.zw, ln.x, ln.y, dashLen, period, offset, hw));
  }
  return sd;
}
''');
    }

    if (st.needsEvalMorph) {
      out.writeln('''
float evalMorphPath(vec2 p, float f, int kfStart, int kfCount, int vBase, int nVerts, bool evenOdd) {
  int lo = kfStart;
  int hi = kfStart + kfCount - 1;
  while (lo + 1 < hi) {
    int mid = (lo + hi) >> 1;
    if (KF_MORPH[mid].x <= f) lo = mid; else hi = mid;
  }
  vec4 a = KF_MORPH[lo];
  vec4 b = KF_MORPH[hi];
  float t = 0.0;
  if (f >= b.x) {
    t = 1.0;
  } else if (f > a.x) {
    float rawT = clamp((f - a.x) / max(b.x - a.x, 1e-5), 0.0, 1.0);
    t = applyInterp(rawT, int(a.y + 0.5), int(floor(a.z + 0.5)));
  }
  int offA = vBase + (lo - kfStart) * nVerts;
  int offB = vBase + (hi - kfStart) * nVerts;
  float d2 = 1e12;
  int wn = 0;
  vec2 firstPt = mix(MORPH_V[offA], MORPH_V[offB], t);
  vec2 prev = firstPt;
  for (int vi = 1; vi < nVerts; vi++) {
    vec2 curr = mix(MORPH_V[offA + vi], MORPH_V[offB + vi], t);
    segFillStep(p, prev, curr, d2, wn);
    prev = curr;
  }
  if (nVerts > 2 && length(prev - firstPt) > 1e-3) {
    segFillStep(p, prev, firstPt, d2, wn);
  }
  float sn = evenOdd ? (((wn & 1) != 0) ? -1.0 : 1.0) : ((wn != 0) ? -1.0 : 1.0);
  return sn * sqrt(d2);
}
''');
    }

    if (st.needsEvalMorphStroke) {
      out.writeln('''
float evalMorphStroke(vec2 p, float f, int kfStart, int kfCount, int vBase, int nVerts, bool closed, float hw, int cap) {
  int lo = kfStart;
  int hi = kfStart + kfCount - 1;
  while (lo + 1 < hi) {
    int mid = (lo + hi) >> 1;
    if (KF_MORPH[mid].x <= f) lo = mid; else hi = mid;
  }
  vec4 a = KF_MORPH[lo];
  vec4 b = KF_MORPH[hi];
  float t = 0.0;
  if (f >= b.x) {
    t = 1.0;
  } else if (f > a.x) {
    float rawT = clamp((f - a.x) / max(b.x - a.x, 1e-5), 0.0, 1.0);
    t = applyInterp(rawT, int(a.y + 0.5), int(floor(a.z + 0.5)));
  }
  int offA = vBase + (lo - kfStart) * nVerts;
  int offB = vBase + (hi - kfStart) * nVerts;
  float sd = 1e5;
  vec2 firstPt = mix(MORPH_V[offA], MORPH_V[offB], t);
  vec2 prev = firstPt;
  vec2 firstDir = vec2(0.0);
  vec2 lastDir = vec2(0.0);
  for (int vi = 1; vi < nVerts; vi++) {
    vec2 curr = mix(MORPH_V[offA + vi], MORPH_V[offB + vi], t);
    vec2 segD = curr - prev;
    float l1 = length(segD);
    if (l1 > 1e-3) {
      vec2 u1 = segD / l1;
      if (length(firstDir) < 0.5) firstDir = u1;
      if (cap != 1 && length(lastDir) > 0.5 && dot(lastDir, u1) > -0.95) {
        sd = min(sd, length(p - prev) - hw);
      }
      if (cap == 1) {
        sd = min(sd, sqrt(segDist2(p, prev, curr)) - hw);
      } else {
        sd = min(sd, segCapSd(p, prev, curr, hw, cap));
      }
      lastDir = u1;
      prev = curr;
    }
  }
  if (closed && nVerts > 2) {
    vec2 closeD = firstPt - prev;
    float cl = length(closeD);
    if (cl > 1e-3) {
      vec2 uc = closeD / cl;
      if (cap != 1 && length(lastDir) > 0.5 && dot(lastDir, uc) > -0.95) {
        sd = min(sd, length(p - prev) - hw);
      }
      if (cap == 1) {
        sd = min(sd, sqrt(segDist2(p, prev, firstPt)) - hw);
      } else {
        sd = min(sd, segCapSd(p, prev, firstPt, hw, cap));
      }
      lastDir = uc;
    }
    if (cap != 1 && length(lastDir) > 0.5 && length(firstDir) > 0.5 && dot(lastDir, firstDir) > -0.95) {
      sd = min(sd, length(p - firstPt) - hw);
    }
  }
  return sd;
}
''');
    }
  }

  // ---------------------------------------------------------------------------
  // Dart-side track & path evaluators (for exact compile-time tile AABBs)
  // ---------------------------------------------------------------------------

  static double _evalScalarTrackDart(IrTrack track, double f) {
    final List<IrKeyframe> kfs = track.keyframes;
    if (kfs.isEmpty) return 0.0;
    if (f <= kfs.first.frame) return kfs.first.scalarValue;
    if (f >= kfs.last.frame) return kfs.last.scalarValue;
    for (int i = 0; i + 1 < kfs.length; i++) {
      final IrKeyframe a = kfs[i];
      final IrKeyframe b = kfs[i + 1];
      if (f < b.frame) {
        final double t = _evalSegTDart(a, b, f);
        return a.scalarValue + (b.scalarValue - a.scalarValue) * t;
      }
    }
    return kfs.last.scalarValue;
  }

  static (double, double) _evalVec2TrackDart(IrTrack track, double f) {
    final List<IrKeyframe> kfs = track.keyframes;
    if (kfs.isEmpty) return (0.0, 0.0);
    if (f <= kfs.first.frame) return (kfs.first.vec2X, kfs.first.vec2Y);
    if (f >= kfs.last.frame) return (kfs.last.vec2X, kfs.last.vec2Y);
    for (int i = 0; i + 1 < kfs.length; i++) {
      final IrKeyframe a = kfs[i];
      final IrKeyframe b = kfs[i + 1];
      if (f < b.frame) {
        final double t = _evalSegTDart(a, b, f);
        if (a.hasSpatialTangents) {
          final double u = 1.0 - t;
          final double p1x = a.vec2X + a.spatialOutX;
          final double p1y = a.vec2Y + a.spatialOutY;
          final double p2x = b.vec2X + a.spatialInX;
          final double p2y = b.vec2Y + a.spatialInY;
          return (
            u * u * u * a.vec2X +
                3 * u * u * t * p1x +
                3 * u * t * t * p2x +
                t * t * t * b.vec2X,
            u * u * u * a.vec2Y +
                3 * u * u * t * p1y +
                3 * u * t * t * p2y +
                t * t * t * b.vec2Y,
          );
        }
        return (
          a.vec2X + (b.vec2X - a.vec2X) * t,
          a.vec2Y + (b.vec2Y - a.vec2Y) * t,
        );
      }
    }
    return (kfs.last.vec2X, kfs.last.vec2Y);
  }

  static List<double> _evalMatTrackDart(IrTrack track, double f) {
    final List<IrKeyframe> kfs = track.keyframes;
    const List<double> id = <double>[1, 0, 0, 1, 0, 0];
    if (kfs.isEmpty) return id;
    if (f <= kfs.first.frame) return kfs.first.floatListValue ?? id;
    if (f >= kfs.last.frame) return kfs.last.floatListValue ?? id;
    for (int i = 0; i + 1 < kfs.length; i++) {
      final IrKeyframe a = kfs[i];
      final IrKeyframe b = kfs[i + 1];
      if (f < b.frame) {
        final List<double> ma = a.floatListValue ?? id;
        final List<double> mb = b.floatListValue ?? id;
        final double t = _evalSegTDart(a, b, f);
        return List<double>.generate(6, (int k) => ma[k] + (mb[k] - ma[k]) * t);
      }
    }
    return kfs.last.floatListValue ?? id;
  }

  static double _evalSegTDart(IrKeyframe a, IrKeyframe b, double f) {
    if (a.interpolation == InterpolationMode.hold) return 0.0;
    final double span = math.max(1e-5, b.frame - a.frame);
    final double raw = ((f - a.frame) / span).clamp(0.0, 1.0);
    if (a.interpolation == InterpolationMode.cubicBezier) {
      return _solveCubicYDart(
          raw, a.easingX1, a.easingY1, a.easingX2, a.easingY2);
    }
    return raw;
  }

  static double _solveCubicYDart(
    double x,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {
    if (x <= 0.0) return 0.0;
    if (x >= 1.0) return 1.0;
    final double cx = 3.0 * x1;
    final double bx = 3.0 * (x2 - x1) - cx;
    final double ax = 1.0 - cx - bx;
    final double cy = 3.0 * y1;
    final double by = 3.0 * (y2 - y1) - cy;
    final double ay = 1.0 - cy - by;
    double t = x;
    for (int i = 0; i < 8; i++) {
      final double ex = ((ax * t + bx) * t + cx) * t - x;
      final double dx = (3.0 * ax * t + 2.0 * bx) * t + cx;
      if (dx.abs() < 1e-5) break;
      t = (t - ex / dx).clamp(0.0, 1.0);
    }
    return ((ay * t + by) * t + cy) * t;
  }

  Affine2D _sampleMotionPathDart(
    IrGeometry g,
    double progress,
    bool autoOrient,
    double tol,
  ) {
    final List<List<(double, double)>> subpaths =
        _flattenPath(g.verbs, g.coordinates, math.min(tol, 0.5));
    final List<((double, double), (double, double), double)> segs =
        <((double, double), (double, double), double)>[];
    double totalLen = 0.0;
    for (final List<(double, double)> poly in subpaths) {
      for (int i = 0; i + 1 < poly.length; i++) {
        final (double x0, double y0) = poly[i];
        final (double x1, double y1) = poly[i + 1];
        final double len =
            math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
        if (len > 1e-5) {
          segs.add(((x0, y0), (x1, y1), len));
          totalLen += len;
        }
      }
    }
    if (segs.isEmpty || totalLen <= 1e-5) return Affine2D.identity;
    final double target = progress * totalLen;
    double acc = 0.0;
    for (int si = 0; si < segs.length; si++) {
      final ((double, double) a, (double, double) b, double len) = segs[si];
      if (target <= acc + len || si == segs.length - 1) {
        final double frac = ((target - acc) / len).clamp(0.0, 1.0);
        final double px = a.$1 + (b.$1 - a.$1) * frac;
        final double py = a.$2 + (b.$2 - a.$2) * frac;
        if (!autoOrient) return Affine2D.translate(px, py);
        final double dx = (b.$1 - a.$1) / len;
        final double dy = (b.$2 - a.$2) / len;
        return Affine2D(dx, dy, -dy, dx, px, py);
      }
      acc += len;
    }
    return Affine2D.identity;
  }

  // ---------------------------------------------------------------------------
  // Path flattening helpers
  // ---------------------------------------------------------------------------

  List<List<(double, double)>> _flattenPath(
    List<int> verbs,
    List<double> coords,
    double tol,
  ) {
    final List<List<(double, double)>> subpaths = <List<(double, double)>>[];
    List<(double, double)>? cur;
    double cx = 0, cy = 0, sx = 0, sy = 0;
    int ci = 0;
    for (final int v in verbs) {
      switch (v) {
        case PathVerb.moveTo:
          if (cur != null && cur.length >= 2) subpaths.add(cur);
          cx = coords[ci++];
          cy = coords[ci++];
          sx = cx;
          sy = cy;
          cur = <(double, double)>[(cx, cy)];
        case PathVerb.lineTo:
          cx = coords[ci++];
          cy = coords[ci++];
          cur ??= <(double, double)>[(0, 0)];
          cur.add((cx, cy));
        case PathVerb.quadTo:
          final double qx = coords[ci++];
          final double qy = coords[ci++];
          final double ex = coords[ci++];
          final double ey = coords[ci++];
          cur ??= <(double, double)>[(cx, cy)];
          final int steps = _quadSteps(cx, cy, qx, qy, ex, ey, tol);
          for (int s = 1; s <= steps; s++) {
            final double t = s / steps;
            final double mt = 1 - t;
            cur.add((
              mt * mt * cx + 2 * mt * t * qx + t * t * ex,
              mt * mt * cy + 2 * mt * t * qy + t * t * ey,
            ));
          }
          cx = ex;
          cy = ey;
        case PathVerb.cubicTo:
          final double x1 = coords[ci++];
          final double y1 = coords[ci++];
          final double x2 = coords[ci++];
          final double y2 = coords[ci++];
          final double ex = coords[ci++];
          final double ey = coords[ci++];
          cur ??= <(double, double)>[(cx, cy)];
          final int steps = _cubicSteps(cx, cy, x1, y1, x2, y2, ex, ey, tol);
          for (int s = 1; s <= steps; s++) {
            final double t = s / steps;
            final double mt = 1 - t;
            cur.add((
              mt * mt * mt * cx +
                  3 * mt * mt * t * x1 +
                  3 * mt * t * t * x2 +
                  t * t * t * ex,
              mt * mt * mt * cy +
                  3 * mt * mt * t * y1 +
                  3 * mt * t * t * y2 +
                  t * t * t * ey,
            ));
          }
          cx = ex;
          cy = ey;
        case PathVerb.close:
          if (cur != null &&
              ((cx - sx).abs() > 1e-4 || (cy - sy).abs() > 1e-4)) {
            cur.add((sx, sy));
          }
          cx = sx;
          cy = sy;
      }
    }
    if (cur != null && cur.length >= 2) subpaths.add(cur);
    return subpaths;
  }

  int _quadSteps(
    double x0,
    double y0,
    double x1,
    double y1,
    double x2,
    double y2,
    double tol,
  ) {
    final double d = _pointLineDist(x1, y1, x0, y0, x2, y2);
    final int n = math.sqrt(d / math.max(0.01, tol)).ceil();
    return n.clamp(2, options.maxSubdivisionsPerCurve);
  }

  int _cubicSteps(
    double x0,
    double y0,
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
    double tol,
  ) {
    final double d1 = _pointLineDist(x1, y1, x0, y0, x3, y3);
    final double d2 = _pointLineDist(x2, y2, x0, y0, x3, y3);
    final double d = math.max(d1, d2);
    final int n = (math.sqrt(d / math.max(0.01, tol)) * 1.5).ceil();
    return n.clamp(2, options.maxSubdivisionsPerCurve);
  }

  static double _pointLineDist(
    double px,
    double py,
    double ax,
    double ay,
    double bx,
    double by,
  ) {
    final double dx = bx - ax;
    final double dy = by - ay;
    final double len = math.sqrt(dx * dx + dy * dy);
    if (len < 1e-5) {
      return math.sqrt((px - ax) * (px - ax) + (py - ay) * (py - ay));
    }
    return ((px - ax) * dy - (py - ay) * dx).abs() / len;
  }

  static (double, double, double, double) _subpathsBounds(
    List<List<(double, double)>> subpaths,
  ) {
    double minX = double.infinity, minY = double.infinity;
    double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
    for (final List<(double, double)> poly in subpaths) {
      for (final (double x, double y) in poly) {
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
      }
    }
    if (!minX.isFinite) return (0, 0, 0, 0);
    return (minX, minY, maxX, maxY);
  }

  // ---------------------------------------------------------------------------
  // Formatting helpers
  // ---------------------------------------------------------------------------

  static int _interpCode(InterpolationMode m) => switch (m) {
        InterpolationMode.hold => 1,
        InterpolationMode.cubicBezier => 2,
        InterpolationMode.linear => 0,
      };

  (
    String ctr,
    String pts,
    String outerR,
    String innerR,
    String rotRad,
    bool isStar
  ) _polystarParamExprs(int gid, IrGeometry g, _EmitState st) {
    final bool isStar = g.params.isNotEmpty && g.params[0] >= 0.5;
    final String pts = _geomScalarExpr(
      gid,
      AnimatedProperty.starPoints,
      g.params.length > 1 ? g.params[1] : 5.0,
      st,
    );
    final int? posTr = st.lookup(
      TrackTargetKind.geometry,
      0,
      gid,
      AnimatedProperty.position,
    );
    final String ctr = posTr != null
        ? _trackExpr(posTr, st)
        : 'vec2(${_f(g.params.length > 2 ? g.params[2] : 0.0)}, ${_f(g.params.length > 3 ? g.params[3] : 0.0)})';
    final String outerR = _geomScalarExpr(
      gid,
      AnimatedProperty.outerRadius,
      g.params.length > 4 ? g.params[4] : 50.0,
      st,
    );
    final String innerR = _geomScalarExpr(
      gid,
      AnimatedProperty.innerRadius,
      g.params.length > 5
          ? g.params[5]
          : (g.params.length > 4 ? g.params[4] * 0.5 : 25.0),
      st,
    );
    final String rotRad = _geomScalarExpr(
      gid,
      AnimatedProperty.starRotation,
      g.params.length > 8 ? g.params[8] : 0.0,
      st,
    );
    return (ctr, pts, outerR, innerR, rotRad, isStar);
  }

  static int _strokeCapCode(CodecStrokeCap cap) => switch (cap) {
        CodecStrokeCap.butt => 0,
        CodecStrokeCap.round => 1,
        CodecStrokeCap.square => 2,
      };

  static int _blendModeCode(CodecBlendMode m) => switch (m) {
        CodecBlendMode.multiply => 1,
        CodecBlendMode.screen => 2,
        CodecBlendMode.plus => 3,
        CodecBlendMode.overlay => 4,
        CodecBlendMode.darken => 5,
        CodecBlendMode.lighten => 6,
        CodecBlendMode.colorDodge => 7,
        CodecBlendMode.colorBurn => 8,
        CodecBlendMode.hardLight => 9,
        CodecBlendMode.softLight => 10,
        CodecBlendMode.difference => 11,
        CodecBlendMode.exclusion => 12,
        CodecBlendMode.hue => 13,
        CodecBlendMode.saturation => 14,
        CodecBlendMode.color => 15,
        CodecBlendMode.luminosity => 16,
        _ => 0,
      };

  static String _blendFuncName(CodecBlendMode m) => switch (m) {
        CodecBlendMode.multiply => 'blendMultiply',
        CodecBlendMode.screen => 'blendScreen',
        CodecBlendMode.plus => 'blendPlus',
        CodecBlendMode.overlay => 'blendOverlay',
        CodecBlendMode.darken => 'blendDarken',
        CodecBlendMode.lighten => 'blendLighten',
        CodecBlendMode.colorDodge => 'blendColorDodge',
        CodecBlendMode.colorBurn => 'blendColorBurn',
        CodecBlendMode.hardLight => 'blendHardLight',
        CodecBlendMode.softLight => 'blendSoftLight',
        CodecBlendMode.difference => 'blendDifference',
        CodecBlendMode.exclusion => 'blendExclusion',
        CodecBlendMode.hue => 'blendHue',
        CodecBlendMode.saturation => 'blendSaturation',
        CodecBlendMode.color => 'blendColor',
        CodecBlendMode.luminosity => 'blendLuminosity',
        _ => 'blendOver',
      };

  static String _floatListToMat3(List<double>? m) {
    if (m == null || m.length < 6) return 'mat3(1.0)';
    return 'mat3(${_f(m[0])}, ${_f(m[1])}, 0.0, '
        '${_f(m[2])}, ${_f(m[3])}, 0.0, '
        '${_f(m[4])}, ${_f(m[5])}, 1.0)';
  }

  static String _affineToMat3(Affine2D m) =>
      'mat3(${_f(m.a)}, ${_f(m.b)}, 0.0, '
      '${_f(m.c)}, ${_f(m.d)}, 0.0, '
      '${_f(m.tx)}, ${_f(m.ty)}, 1.0)';

  static String _argbVec4(int argb) {
    final double a = ((argb >>> 24) & 0xFF) / 255.0;
    final double r = ((argb >>> 16) & 0xFF) / 255.0;
    final double g = ((argb >>> 8) & 0xFF) / 255.0;
    final double b = (argb & 0xFF) / 255.0;
    return 'vec4(${_f(r)}, ${_f(g)}, ${_f(b)}, ${_f(a)})';
  }

  static String _f(double v) {
    if (!v.isFinite || v.abs() < 1e-6) return '0.0';
    final String s = v.toStringAsFixed(4);
    if (!s.contains('.')) return '$s.0';
    int end = s.length;
    while (end > 2 && s[end - 1] == '0' && s[end - 2] != '.') {
      end--;
    }
    return s.substring(0, end);
  }
}

abstract final class _EvalKind {
  static const int fillSegs = 1;
  static const int strokeSegs = 2;
  static const int trimSegs = 3;
  static const int dashSegs = 4;
  static const int morphFill = 5;
  static const int morphStroke = 6;
  static const int rrectFill = 7;
  static const int rrectStroke = 8;
  static const int ellipseFill = 9;
  static const int ellipseStroke = 10;
  static const int trimCircle = 11;
}

final class _AncestorStep {
  const _AncestorStep({
    required this.nodeIdx,
    required this.requiredSoloChild,
  });
  final int nodeIdx;
  final int? requiredSoloChild;
}

final class _DrawPass {
  const _DrawPass({
    required this.chain,
    required this.paintId,
    required this.geomIds,
    required this.isCompoundEvenOdd,
  });
  final List<_AncestorStep> chain;
  final int paintId;
  final List<int> geomIds;
  final bool isCompoundEvenOdd;
}

final class _EmitState {
  _EmitState({
    required this.doc,
    required this.width,
    required this.height,
    required this.inPoint,
    required this.outPoint,
    required this.tracks,
    required this.trackLookup,
    required this.warnings,
    required this.options,
    required this.effectiveTolerance,
  });

  final IrDocument doc;
  final double width;
  final double height;
  final double inPoint;
  final double outPoint;
  final List<IrTrack> tracks;
  final Map<(TrackTargetKind, int, int, AnimatedProperty), int> trackLookup;
  final List<String> warnings;
  final GlslShaderOptions options;
  final double effectiveTolerance;

  final Set<int> usedTrackIds = <int>{};
  final Map<(int, String), String> trackExprCache = <(int, String), String>{};
  String frameExpr = 'uFrame';
  final Set<String> emittedFns = <String>{};
  final StringBuffer geomHelpers = StringBuffer();

  // Global packed `const` GPU data tables
  final List<(double, double, double, double)> segs =
      <(double, double, double, double)>[];
  final List<(double, double)> segLens = <(double, double)>[];
  final List<(double, double, double, double)> pathBBox =
      <(double, double, double, double)>[];
  final List<(int, int, int, int)> pathMeta = <(int, int, int, int)>[];
  final Map<String, int> packedPathIds = <String, int>{};

  final List<(double, double, double, double)> easeTable =
      <(double, double, double, double)>[];
  final Map<String, int> _easeMap = <String, int>{};
  final List<(double, double, double, double)> spatialTable =
      <(double, double, double, double)>[];
  final List<(double, double, double, double)> kfScalar =
      <(double, double, double, double)>[];
  final List<(int, int)> scalarTrackRanges = <(int, int)>[];
  final Map<int, int> scalarSlotByTrack = <int, int>{};
  final List<(int, int)> preambleScalarRanges = <(int, int)>[];
  final List<(int, int)> preambleVec2Ranges = <(int, int)>[];
  final List<(int, int)> preambleColorRanges = <(int, int)>[];
  bool useScalarPreamble = false;
  bool useVec2Preamble = false;
  bool useColorPreamble = false;
  final List<(double, double, double, double)> kfVec2 =
      <(double, double, double, double)>[];
  final List<(double, double)> kfVec2Meta = <(double, double)>[];
  final List<(double, double, double, double)> kfColMeta =
      <(double, double, double, double)>[];
  final List<int> kfColVal = <int>[];
  final List<(double, double, double, double)> kfMatA =
      <(double, double, double, double)>[];
  final List<(double, double, double, double)> kfMatB =
      <(double, double, double, double)>[];
  final List<(int, int)> matTrackRanges = <(int, int)>[];
  final Map<int, int> matSlotByTrack = <int, int>{};
  final List<(double, double, double, double)> kfMorph =
      <(double, double, double, double)>[];
  final List<(double, double)> morphVerts = <(double, double)>[];
  final List<(double, double, double, double)> motionSamples =
      <(double, double, double, double)>[];
  final Map<int, (int, int)> motionRangeByGid = <int, (int, int)>{};

  final Set<int> usedKinds = <int>{};
  bool usesPathTable = false;
  bool usesEvalA = false;
  bool usesEvalB = false;
  bool usesEvalC = false;
  bool usesEvalT = false;
  bool usedNonOverBlend = false;
  bool usedAdvancedBlends = false;
  bool usedHoistedMask = false;
  bool usedHoistedOpTr = false;
  bool usedHoistedMatTr = false;

  bool needsEvalScalar = false;
  bool needsEvalVec2 = false;
  bool needsEvalColor = false;
  bool needsEvalMat = false;
  bool needsEvalMotion = false;
  bool needsEvalFillSegs = false;
  bool needsEvalStrokeSegs = false;
  bool needsEvalStrokeSegsCap = false;
  bool needsEvalStrokeSegsMiter = false;
  bool needsEvalTrimSegs = false;
  bool needsEvalDashSegs = false;
  bool needsEvalDashSegsButt = false;
  bool needsEvalMorph = false;
  bool needsEvalMorphStroke = false;

  int _uid = 0;
  int shapeCount = 0;
  int totalSegments = 0;

  int nextUid() => _uid++;

  int? lookup(TrackTargetKind k, int compIdx, int id, AnimatedProperty p) =>
      trackLookup[(k, compIdx, id, p)];

  int internEase(double x1, double y1, double x2, double y2) {
    final String key = '${x1.toStringAsFixed(4)},${y1.toStringAsFixed(4)},'
        '${x2.toStringAsFixed(4)},${y2.toStringAsFixed(4)}';
    return _easeMap.putIfAbsent(key, () {
      final int idx = easeTable.length;
      easeTable.add((x1, y1, x2, y2));
      return idx;
    });
  }

  int addSpatial(double ox, double oy, double ix, double iy) {
    final int idx = spatialTable.length;
    spatialTable.add((ox, oy, ix, iy));
    return idx;
  }
}

const String _kCoreHelpers = r'''
// --- Core Math, Easing, SDF & Blending Helpers ---
float solveCubicY(float x, float x1, float y1, float x2, float y2) {
  if (x <= 0.0) return 0.0;
  if (x >= 1.0) return 1.0;
  float cx = 3.0 * x1;
  float bx = 3.0 * (x2 - x1) - cx;
  float ax = 1.0 - cx - bx;
  float cy = 3.0 * y1;
  float by = 3.0 * (y2 - y1) - cy;
  float ay = 1.0 - cy - by;
  float t = x;
  for (int i = 0; i < 6; i++) {
    float ex = ((ax * t + bx) * t + cx) * t - x;
    float dx = (3.0 * ax * t + 2.0 * bx) * t + cx;
    if (abs(dx) < 1e-5) break;
    t = clamp(t - ex / dx, 0.0, 1.0);
  }
  return ((ay * t + by) * t + cy) * t;
}

vec2 evalSpatialCubic(vec2 p0, vec2 p3, vec2 outT, vec2 inT, float t) {
  float u = 1.0 - t;
  vec2 p1 = p0 + outT;
  vec2 p2 = p3 + inT;
  return u*u*u*p0 + 3.0*u*u*t*p1 + 3.0*u*t*t*p2 + t*t*t*p3;
}

mat3 trsMat(vec2 pos, vec2 anc, vec2 scl, float rot) {
  float c = cos(rot);
  float s = sin(rot);
  float a = c * scl.x;
  float b = s * scl.x;
  float c2 = -s * scl.y;
  float d = c * scl.y;
  float tx = pos.x - (a * anc.x + c2 * anc.y);
  float ty = pos.y - (b * anc.x + d * anc.y);
  return mat3(a, b, 0.0, c2, d, 0.0, tx, ty, 1.0);
}

mat3 trsSkewMat(vec2 pos, vec2 anc, vec2 scl, float rot, float sk, float skAxis) {
  mat3 tPos = mat3(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, pos.x, pos.y, 1.0);
  float cr = cos(rot), sr = sin(rot);
  mat3 mRot = mat3(cr, sr, 0.0, -sr, cr, 0.0, 0.0, 0.0, 1.0);
  float ang = skAxis;
  float ca = cos(ang), sa = sin(ang);
  mat3 rA = mat3(ca, sa, 0.0, -sa, ca, 0.0, 0.0, 0.0, 1.0);
  mat3 rNegA = mat3(ca, -sa, 0.0, sa, ca, 0.0, 0.0, 0.0, 1.0);
  mat3 mSk = mat3(1.0, 0.0, 0.0, tan(sk), 1.0, 0.0, 0.0, 0.0, 1.0);
  mat3 mScl = mat3(scl.x, 0.0, 0.0, 0.0, scl.y, 0.0, 0.0, 0.0, 1.0);
  mat3 tAnc = mat3(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, -anc.x, -anc.y, 1.0);
  return tPos * mRot * rA * mSk * rNegA * mScl * tAnc;
}

mat3 invAffine(mat3 m) {
  float a = m[0][0], b = m[0][1];
  float c = m[1][0], d = m[1][1];
  float tx = m[2][0], ty = m[2][1];
  float det = a * d - b * c;
  if (abs(det) < 1e-7) return mat3(0.0);
  float inv = 1.0 / det;
  float ia = d * inv;
  float ib = -b * inv;
  float ic = -c * inv;
  float id = a * inv;
  return mat3(ia, ib, 0.0, ic, id, 0.0, -(ia * tx + ic * ty), -(ib * tx + id * ty), 1.0);
}

float sdRRect(vec2 p, vec2 ctr, vec2 hs, float r) {
  vec2 q = abs(p - ctr) - hs + r;
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

float sdEllipse(vec2 p, vec2 ab) {
  vec2 s = max(abs(ab), vec2(1e-4));
  vec2 q = p / s;
  float k0 = length(q);
  float k1 = length(q / s);
  return k0 * (k0 - 1.0) / max(k1, 1e-5);
}

float sdPolystar(vec2 p, vec2 ctr, float pts, float outerR, float innerR, float rotRad, bool isStar) {
  float n = max(3.0, floor(pts + 0.5));
  vec2 d = p - ctr;
  float cr = cos(-rotRad), sr = sin(-rotRad);
  vec2 q = vec2(cr * d.x - sr * d.y, sr * d.x + cr * d.y);
  float sector = 6.2831853 / n;
  float halfSec = 0.5 * sector;
  float a = abs(mod(atan(q.x, -q.y) + halfSec, sector) - halfSec);
  vec2 fp = length(q) * vec2(sin(a), -cos(a));
  vec2 v0 = vec2(0.0, -outerR);
  float r1 = isStar ? innerR : (outerR * cos(halfSec));
  vec2 v1 = vec2(r1 * sin(halfSec), -r1 * cos(halfSec));
  vec2 e = v1 - v0;
  vec2 w = fp - v0;
  vec2 b = w - e * clamp(dot(w, e) / max(dot(e, e), 1e-6), 0.0, 1.0);
  float side = e.x * w.y - e.y * w.x;
  return (side >= 0.0 ? -1.0 : 1.0) * length(b);
}

float sdTrimCircle(vec2 p, vec2 ctr, float r, float ts, float te, float toff) {
  float lo = clamp(min(ts, te), 0.0, 1.0);
  float hi = clamp(max(ts, te), 0.0, 1.0);
  if (hi - lo < 1e-4) return 1e5;
  vec2 q = p - ctr;
  float radial = abs(length(q) - r);
  if (hi - lo >= 0.999) return radial;
  float ns = lo + toff;
  float ne = hi + toff;
  float shift = floor(ns);
  ns -= shift;
  ne -= shift;
  float sw = ns;
  float ew = (ne <= 1.00001) ? min(ne, 1.0) : (ne - 1.0);
  float u = fract(atan(q.x, -q.y) / 6.2831853);
  bool inside = sw <= ew ? (u >= sw && u <= ew) : (u >= sw || u <= ew);
  if (inside) return radial;
  float a0 = sw * 6.2831853;
  float a1 = ew * 6.2831853;
  vec2 p0 = r * vec2(sin(a0), -cos(a0));
  vec2 p1 = r * vec2(sin(a1), -cos(a1));
  return min(length(q - p0), length(q - p1));
}

float segDist2(vec2 p, vec2 a, vec2 b) {
  vec2 pa = p - a;
  vec2 ba = b - a;
  float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
  vec2 d = pa - ba * h;
  return dot(d, d);
}

float segCapSd(vec2 p, vec2 a, vec2 b, float hw, int cap) {
  if (cap == 1) return sqrt(segDist2(p, a, b)) - hw;
  vec2 ba = b - a;
  float len = length(ba);
  if (len < 1e-5) {
    return cap == 0 ? 1e5 : (max(abs(p.x - a.x), abs(p.y - a.y)) - hw);
  }
  vec2 dir = ba / len;
  vec2 rel = p - 0.5 * (a + b);
  float ext = cap == 2 ? hw : 0.0;
  vec2 q = abs(vec2(dot(rel, dir), dot(rel, vec2(-dir.y, dir.x)))) - vec2(0.5 * len + ext, hw);
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0);
}

void segFillStep(vec2 p, vec2 a, vec2 b, inout float d2, inout int wn) {
  d2 = min(d2, segDist2(p, a, b));
  if (a.y <= p.y) {
    if (b.y > p.y && ((b.x - a.x) * (p.y - a.y) - (p.x - a.x) * (b.y - a.y)) > 0.0) {
      wn += 1;
    }
  } else {
    if (b.y <= p.y && ((b.x - a.x) * (p.y - a.y) - (p.x - a.x) * (b.y - a.y)) < 0.0) {
      wn -= 1;
    }
  }
}

float trimSegDist2(vec2 p, vec2 a, vec2 b, float l0, float l1, float s, float e, bool full) {
  if (full) return segDist2(p, a, b);
  float span = max(l1 - l0, 1e-5);
  float best = 1e12;
  if (s <= e) {
    float c0 = max(l0, s);
    float c1 = min(l1, e);
    if (c1 > c0) {
      vec2 pa = mix(a, b, (c0 - l0) / span);
      vec2 pb = mix(a, b, (c1 - l0) / span);
      best = min(best, segDist2(p, pa, pb));
    }
  } else {
    float c0 = max(l0, s);
    float c1 = min(l1, 1.0);
    if (c1 > c0) {
      vec2 pa = mix(a, b, (c0 - l0) / span);
      vec2 pb = mix(a, b, (c1 - l0) / span);
      best = min(best, segDist2(p, pa, pb));
    }
    float d0 = max(l0, 0.0);
    float d1 = min(l1, e);
    if (d1 > d0) {
      vec2 pa = mix(a, b, (d0 - l0) / span);
      vec2 pb = mix(a, b, (d1 - l0) / span);
      best = min(best, segDist2(p, pa, pb));
    }
  }
  return best;
}

float dashSegDist2(vec2 p, vec2 a, vec2 b, float l0, float l1, float dashLen, float period, float offset) {
  float segLen = max(l1 - l0, 1e-5);
  vec2 pa = p - a;
  vec2 ba = b - a;
  float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
  float sProj = l0 + h * segLen;
  float kBase = floor((sProj + offset) / period);
  float best = 1e12;
  for (int dk = -1; dk <= 1; dk++) {
    float k = kBase + float(dk);
    float dStart = k * period - offset;
    float dEnd = dStart + dashLen;
    float c0 = max(l0, dStart);
    float c1 = min(l1, dEnd);
    if (c1 > c0) {
      vec2 qa = mix(a, b, (c0 - l0) / segLen);
      vec2 qb = mix(a, b, (c1 - l0) / segLen);
      best = min(best, segDist2(p, qa, qb));
    }
  }
  return best;
}

float dashSegSdButt(vec2 p, vec2 a, vec2 b, float l0, float l1, float dashLen, float period, float offset, float hw) {
  float segLen = max(l1 - l0, 1e-5);
  vec2 pa = p - a;
  vec2 ba = b - a;
  float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
  float sProj = l0 + h * segLen;
  float kBase = floor((sProj + offset) / period);
  float best = 1e5;
  for (int dk = -1; dk <= 1; dk++) {
    float k = kBase + float(dk);
    float dStart = k * period - offset;
    float dEnd = dStart + dashLen;
    float c0 = max(l0, dStart);
    float c1 = min(l1, dEnd);
    if (c1 > c0) {
      vec2 qa = mix(a, b, (c0 - l0) / segLen);
      vec2 qb = mix(a, b, (c1 - l0) / segLen);
      best = min(best, segCapSd(p, qa, qb, hw, 0));
    }
  }
  return best;
}

float covFill(float sd, float aa) {
  float r = 0.75 * aa;
  return smoothstep(r, -r, sd);
}

float covStroke(float dist, float hw, float aa) {
  float r = 0.75 * aa;
  return clamp(smoothstep(r, -r, dist - hw) - smoothstep(r, -r, dist + hw), 0.0, 1.0);
}

vec4 blendOver(vec4 dst, vec4 src, float cov) {
  float a = clamp(src.a * cov, 0.0, 1.0);
  vec3 sp = src.rgb * a;
  return vec4(sp + dst.rgb * (1.0 - a), a + dst.a * (1.0 - a));
}

vec4 blendMultiply(vec4 dst, vec4 src, float cov) {
  float a = clamp(src.a * cov, 0.0, 1.0);
  vec3 dstUnpremul = dst.a > 1e-4 ? dst.rgb / dst.a : vec3(0.0);
  vec3 blended = src.rgb * dstUnpremul;
  vec3 rgb = blended * a * dst.a + src.rgb * a * (1.0 - dst.a) + dst.rgb * (1.0 - a);
  return vec4(rgb, a + dst.a * (1.0 - a));
}

vec4 blendScreen(vec4 dst, vec4 src, float cov) {
  float a = clamp(src.a * cov, 0.0, 1.0);
  vec3 sp = src.rgb * a;
  vec3 rgb = sp + dst.rgb - sp * dst.rgb;
  return vec4(rgb, a + dst.a * (1.0 - a));
}

vec4 blendPlus(vec4 dst, vec4 src, float cov) {
  float a = clamp(src.a * cov, 0.0, 1.0);
  return clamp(vec4(dst.rgb + src.rgb * a, dst.a + a), 0.0, 1.0);
}
''';

/// Complete W3C Compositing & Blending Level 1 helper formulas emitted on
/// demand when any layer/paint uses an advanced blend mode (`H-GLSL-1`).
const String _kW3cBlendHelpers = r'''
vec4 _w3cComp(vec4 dst, vec4 src, float cov, vec3 b) {
  float a = clamp(src.a * cov, 0.0, 1.0);
  vec3 rgb = b * a * dst.a + src.rgb * a * (1.0 - dst.a) + dst.rgb * (1.0 - a);
  return vec4(rgb, a + dst.a * (1.0 - a));
}

vec3 _unpremul(vec4 c) {
  return c.a > 1e-4 ? clamp(c.rgb / c.a, 0.0, 1.0) : vec3(0.0);
}

float _blendHardLightCh(float cb, float cs) {
  return cs <= 0.5 ? (cb * 2.0 * cs) : (1.0 - 2.0 * (1.0 - cb) * (1.0 - cs));
}

float _blendColorDodgeCh(float cb, float cs) {
  if (cb <= 0.0) return 0.0;
  if (cs >= 1.0) return 1.0;
  return min(1.0, cb / max(1.0 - cs, 1e-5));
}

float _blendColorBurnCh(float cb, float cs) {
  if (cb >= 1.0) return 1.0;
  if (cs <= 0.0) return 0.0;
  return 1.0 - min(1.0, (1.0 - cb) / max(cs, 1e-5));
}

float _blendSoftLightCh(float cb, float cs) {
  if (cs <= 0.5) {
    return cb - (1.0 - 2.0 * cs) * cb * (1.0 - cb);
  }
  float d = cb <= 0.25 ? (((16.0 * cb - 12.0) * cb + 4.0) * cb) : sqrt(cb);
  return cb + (2.0 * cs - 1.0) * (d - cb);
}

float _w3cLum(vec3 c) { return dot(c, vec3(0.3, 0.59, 0.11)); }
float _w3cSat(vec3 c) { return max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b)); }

vec3 _w3cClipColor(vec3 c) {
  float l = _w3cLum(c);
  float n = min(c.r, min(c.g, c.b));
  float x = max(c.r, max(c.g, c.b));
  if (n < 0.0) c = l + ((c - l) * l) / max(l - n, 1e-5);
  if (x > 1.0) c = l + ((c - l) * (1.0 - l)) / max(x - l, 1e-5);
  return clamp(c, 0.0, 1.0);
}

vec3 _w3cSetLum(vec3 c, float l) {
  float d = l - _w3cLum(c);
  return _w3cClipColor(c + vec3(d));
}

vec3 _w3cSetSat(vec3 c, float s) {
  float mn = min(c.r, min(c.g, c.b));
  float mx = max(c.r, max(c.g, c.b));
  float delta = mx - mn;
  if (delta <= 1e-5) return vec3(0.0);
  return (c - vec3(mn)) * (s / delta);
}

vec4 blendOverlay(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  vec3 cs = src.rgb;
  vec3 b = vec3(_blendHardLightCh(cs.r, cb.r), _blendHardLightCh(cs.g, cb.g), _blendHardLightCh(cs.b, cb.b));
  return _w3cComp(dst, src, cov, b);
}

vec4 blendDarken(vec4 dst, vec4 src, float cov) {
  return _w3cComp(dst, src, cov, min(_unpremul(dst), src.rgb));
}

vec4 blendLighten(vec4 dst, vec4 src, float cov) {
  return _w3cComp(dst, src, cov, max(_unpremul(dst), src.rgb));
}

vec4 blendColorDodge(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  vec3 cs = src.rgb;
  return _w3cComp(dst, src, cov, vec3(_blendColorDodgeCh(cb.r, cs.r), _blendColorDodgeCh(cb.g, cs.g), _blendColorDodgeCh(cb.b, cs.b)));
}

vec4 blendColorBurn(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  vec3 cs = src.rgb;
  return _w3cComp(dst, src, cov, vec3(_blendColorBurnCh(cb.r, cs.r), _blendColorBurnCh(cb.g, cs.g), _blendColorBurnCh(cb.b, cs.b)));
}

vec4 blendHardLight(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  vec3 cs = src.rgb;
  return _w3cComp(dst, src, cov, vec3(_blendHardLightCh(cb.r, cs.r), _blendHardLightCh(cb.g, cs.g), _blendHardLightCh(cb.b, cs.b)));
}

vec4 blendSoftLight(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  vec3 cs = src.rgb;
  return _w3cComp(dst, src, cov, vec3(_blendSoftLightCh(cb.r, cs.r), _blendSoftLightCh(cb.g, cs.g), _blendSoftLightCh(cb.b, cs.b)));
}

vec4 blendDifference(vec4 dst, vec4 src, float cov) {
  return _w3cComp(dst, src, cov, abs(_unpremul(dst) - src.rgb));
}

vec4 blendExclusion(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  return _w3cComp(dst, src, cov, cb + src.rgb - 2.0 * cb * src.rgb);
}

vec4 blendHue(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  return _w3cComp(dst, src, cov, _w3cSetLum(_w3cSetSat(src.rgb, _w3cSat(cb)), _w3cLum(cb)));
}

vec4 blendSaturation(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  return _w3cComp(dst, src, cov, _w3cSetLum(_w3cSetSat(cb, _w3cSat(src.rgb)), _w3cLum(cb)));
}

vec4 blendColor(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  return _w3cComp(dst, src, cov, _w3cSetLum(src.rgb, _w3cLum(cb)));
}

vec4 blendLuminosity(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  return _w3cComp(dst, src, cov, _w3cSetLum(cb, _w3cLum(src.rgb)));
}

vec4 blendByMode(vec4 dst, vec4 src, float cov, int m) {
  if (m == 1) return blendMultiply(dst, src, cov);
  if (m == 2) return blendScreen(dst, src, cov);
  if (m == 3) return blendPlus(dst, src, cov);
  if (m == 4) return blendOverlay(dst, src, cov);
  if (m == 5) return blendDarken(dst, src, cov);
  if (m == 6) return blendLighten(dst, src, cov);
  if (m == 7) return blendColorDodge(dst, src, cov);
  if (m == 8) return blendColorBurn(dst, src, cov);
  if (m == 9) return blendHardLight(dst, src, cov);
  if (m == 10) return blendSoftLight(dst, src, cov);
  if (m == 11) return blendDifference(dst, src, cov);
  if (m == 12) return blendExclusion(dst, src, cov);
  if (m == 13) return blendHue(dst, src, cov);
  if (m == 14) return blendSaturation(dst, src, cov);
  if (m == 15) return blendColor(dst, src, cov);
  if (m == 16) return blendLuminosity(dst, src, cov);
  return blendOver(dst, src, cov);
}
''';
