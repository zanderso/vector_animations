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

part 'glsl_shader_bounds.dart';
part 'glsl_shader_direct.dart';
part 'glsl_shader_packing.dart';
part 'glsl_shader_passes.dart';
part 'glsl_shader_tables.dart';
part 'glsl_shader_tracks.dart';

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
    final List<String> warnings = _initialDocumentWarnings(doc);
    final List<IrTrack> tracks = clip?.tracks ?? const <IrTrack>[];

    final _EmitState st = _createEmitState(
      doc,
      (width: width, height: height, inPoint: inPoint, outPoint: outPoint),
      tracks,
      (warnings: warnings, options: options),
    );
    final ({List<List<int>> children, List<int> roots}) rootTree =
        _buildCompTree(rootComp);
    final List<_DrawPass> passes = <_DrawPass>[];
    for (final int r in rootTree.roots) {
      _collectDrawPasses(
        (compIdx: 0, comp: rootComp, children: rootTree.children),
        r,
        const <_AncestorStep>[],
        (out: passes, st: st),
      );
    }

    final int gridN = options.tileGridDim.clamp(4, 32);
    final ({List<List<int>> buckets, bool useTileGrid}) tiling =
        _planTileGrid(rootComp, passes, gridN, st);
    _collectFeatureWarnings(doc, tracks, tiling.useTileGrid, warnings);

    final StringBuffer mainBody = StringBuffer();
    List<int>? tileRanges;
    List<int>? tileItems;
    if (tiling.useTileGrid) {
      (tileRanges, tileItems) = _emitTiledMainBody(
        rootComp,
        (passes: passes, buckets: tiling.buckets, gridN: gridN),
        mainBody,
        st,
      );
    } else {
      final _NodeEmitCtx rootCtx = (
        compIdx: 0,
        comp: rootComp,
        children: rootTree.children,
        parentMatVar: 'mat3(1.0)',
        parentOpacityExpr: '1.0',
        inheritedBlend: CodecBlendMode.srcOver,
      );
      for (final int r in rootTree.roots) {
        _emitNode(r, rootCtx, mainBody, st);
      }
    }

    if (st.totalSegments > options.maxTotalSegments) {
      warnings.add(
        'Shader contains ${st.totalSegments} flattened segments (budget '
        '${options.maxTotalSegments}); GPU fragment ALU cost may be high.',
      );
    }

    final String glslSource = _assembleGlslSource(
      (
        doc: doc,
        fps: fps,
        useTileGrid: tiling.useTileGrid,
        gridN: gridN,
      ),
      (mainBody: mainBody, tileRanges: tileRanges, tileItems: tileItems),
      st,
    );
    return GlslShaderOutput(
      glslSource: glslSource,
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
}

// ---------------------------------------------------------------------------
// Top-level Emit Orchestration & Assembly Helpers
// ---------------------------------------------------------------------------

List<String> _initialDocumentWarnings(IrDocument doc) {
  final List<String> warnings = <String>[];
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
  return warnings;
}

_EmitState _createEmitState(
  IrDocument doc,
  ({double width, double height, double inPoint, double outPoint}) dims,
  List<IrTrack> tracks,
  ({List<String> warnings, GlslShaderOptions options}) cfg,
) {
  final Map<(TrackTargetKind, int, int, AnimatedProperty), int> trackLookup =
      <(TrackTargetKind, int, int, AnimatedProperty), int>{};
  for (int i = 0; i < tracks.length; i++) {
    final IrTrack tr = tracks[i];
    trackLookup[(
      tr.targetKind,
      tr.compositionIndex,
      tr.targetId,
      tr.property,
    )] = i;
  }
  final _EmitState st = _EmitState(
    doc: doc,
    width: dims.width,
    height: dims.height,
    inPoint: dims.inPoint,
    outPoint: dims.outPoint,
    tracks: tracks,
    trackLookup: trackLookup,
    warnings: cfg.warnings,
    options: cfg.options,
    effectiveTolerance: math.max(dims.width, dims.height) /
        512.0 *
        cfg.options.flattenTolerance,
  );
  _configurePreambleFlags(doc.compositions.length == 1, tracks, st);
  return st;
}

void _configurePreambleFlags(
  bool singleComp,
  List<IrTrack> tracks,
  _EmitState st,
) {
  if (!singleComp) return;
  int scalarCount = 0;
  int vec2Count = 0;
  int colorCount = 0;
  for (final IrTrack t in tracks) {
    if (!_needsTableLookup(t)) continue;
    switch (t.valueType) {
      case KeyframeValueType.scalar ||
            KeyframeValueType.boolVal ||
            KeyframeValueType.intVal:
        if (t.property != AnimatedProperty.opacity) scalarCount++;
      case KeyframeValueType.vec2:
        vec2Count++;
      case KeyframeValueType.color:
        colorCount++;
      case KeyframeValueType.floatList:
        break;
    }
  }
  st.useScalarPreamble = scalarCount >= 6;
  st.useVec2Preamble = vec2Count >= 6;
  st.useColorPreamble = colorCount >= 6;
}

({List<List<int>> buckets, bool useTileGrid}) _planTileGrid(
  IrComposition rootComp,
  List<_DrawPass> passes,
  int gridN,
  _EmitState st,
) {
  final int totalTiles = gridN * gridN;
  final List<List<int>> buckets =
      List<List<int>>.generate(totalTiles, (_) => <int>[]);
  final int tileBucketEntries =
      (st.options.enableTileGrid && passes.length >= 8)
          ? _binPassesIntoTiles(
              rootComp, passes, (buckets: buckets, gridN: gridN), st)
          : 0;

  final int matTrackCount = st.tracks
      .where(
        (IrTrack t) =>
            t.property == AnimatedProperty.affineMatrix &&
            t.keyframes.length > 1,
      )
      .length;
  final int morphPassCount = passes
      .where(
        (_DrawPass p) => p.geomIds.any(
          (int gid) =>
              gid < st.doc.geometries.length &&
              st.doc.geometries[gid].kind == GeometryKind.morphPath &&
              st.lookup(
                    TrackTargetKind.geometry,
                    0,
                    gid,
                    AnimatedProperty.pathVertices,
                  ) !=
                  null,
        ),
      )
      .length;
  final double cullRatio = passes.isNotEmpty
      ? 1.0 - (tileBucketEntries / totalTiles) / passes.length
      : 0.0;

  final bool useTileGrid = st.doc.compositions.length == 1 &&
      st.options.enableTileGrid &&
      passes.length >= 8 &&
      (cullRatio >= 0.62 ||
          matTrackCount >= 8 ||
          morphPassCount >= 2 ||
          st.tracks.length >= 24);
  return (buckets: buckets, useTileGrid: useTileGrid);
}

int _binPassesIntoTiles(
  IrComposition rootComp,
  List<_DrawPass> passes,
  ({List<List<int>> buckets, int gridN}) grid,
  _EmitState st,
) {
  final double tileW = st.width / grid.gridN;
  final double tileH = st.height / grid.gridN;
  int entries = 0;
  for (int passIdx = 0; passIdx < passes.length; passIdx++) {
    final (double minX, double minY, double maxX, double maxY) =
        _computeConservativeWorldBounds(rootComp, passes[passIdx], st);
    if (maxX < 0.0 || minX > st.width || maxY < 0.0 || minY > st.height) {
      continue;
    }
    final int tx0 = (minX / tileW).floor().clamp(0, grid.gridN - 1);
    final int ty0 = (minY / tileH).floor().clamp(0, grid.gridN - 1);
    final int tx1 = (maxX / tileW).floor().clamp(0, grid.gridN - 1);
    final int ty1 = (maxY / tileH).floor().clamp(0, grid.gridN - 1);
    for (int ty = ty0; ty <= ty1; ty++) {
      for (int tx = tx0; tx <= tx1; tx++) {
        grid.buckets[ty * grid.gridN + tx].add(passIdx);
        entries++;
      }
    }
  }
  return entries;
}

(List<int> tileRanges, List<int> tileItems) _emitTiledMainBody(
  IrComposition rootComp,
  ({List<_DrawPass> passes, List<List<int>> buckets, int gridN}) grid,
  StringBuffer mainBody,
  _EmitState st,
) {
  final StringBuffer casesBuf = StringBuffer();
  for (int passIdx = 0; passIdx < grid.passes.length; passIdx++) {
    final StringBuffer passBuf = StringBuffer();
    _emitDrawPassCase(
      (compIdx: 0, comp: rootComp),
      grid.passes[passIdx],
      passBuf,
      st,
    );
    final String compactBody = passBuf
        .toString()
        .replaceAll('\n        ', '\n  ')
        .replaceFirst(RegExp(r'^        '), '  ');
    casesBuf
      ..writeln('case $passIdx:{')
      ..write(compactBody)
      ..writeln('  break;}');
  }

  final int totalTiles = grid.gridN * grid.gridN;
  final List<int> tileRanges = List<int>.filled(totalTiles, 0);
  final List<int> tileItems = <int>[];
  final Map<String, int> bucketStartCache = <String, int>{};
  for (int t = 0; t < totalTiles; t++) {
    final List<int> b = grid.buckets[t];
    if (b.isEmpty) continue;
    final int start = bucketStartCache.putIfAbsent(b.join(','), () {
      final int s = tileItems.length;
      tileItems.addAll(b);
      return s;
    });
    tileRanges[t] = (start << 16) | (b.length & 0xFFFF);
  }

  if (tileItems.isNotEmpty) {
    _emitTiledLoopHeader(mainBody, grid.gridN, casesBuf, st);
    _emitTiledHoistedEvaluators(mainBody, st);
    _emitTiledKindDispatch(mainBody, st);
    _emitTiledBlendFooter(mainBody, st);
  }
  return (tileRanges, tileItems);
}

void _emitTiledLoopHeader(
  StringBuffer mainBody,
  int gridN,
  StringBuffer casesBuf,
  _EmitState st,
) {
  final double invTileW = gridN / st.width;
  final double invTileH = gridN / st.height;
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
  if (st.usesPathTable) mainBody.writeln('    int pathId = 0;');
  mainBody
    ..writeln('    vec2 evalP = pRoot;')
    ..writeln('    float evalAA = aaRoot;')
    ..writeln('    vec4 evalCol = vec4(0.0);')
    ..writeln('    float evalOp = 1.0;');
  if (st.usedNonOverBlend) mainBody.writeln('    int evalBlend = 0;');
  if (st.usesEvalA) mainBody.writeln('    vec4 evalA = vec4(0.0);');
  if (st.usesEvalB) mainBody.writeln('    float evalB = 0.0;');
  if (st.usesEvalC) mainBody.writeln('    float evalC = 0.0;');
  if (st.usesEvalT) mainBody.writeln('    vec3 evalT = vec3(0.0);');
  if (st.usesDashAnim) {
    mainBody
      ..writeln('    vec4 evalS01 = vec4(0.0);')
      ..writeln('    vec4 evalS23 = vec4(0.0);');
  }
  if (st.usedHoistedMask) {
    mainBody
      ..writeln('    int maskPathId = -1;')
      ..writeln('    vec2 maskP = pRoot;')
      ..writeln('    float maskAA = aaRoot;')
      ..writeln('    bool maskInv = false;');
  }
  if (st.usedHoistedOpTr) mainBody.writeln('    int opTr = -1;');
  if (st.usedHoistedMatTr) mainBody.writeln('    int matTr = -1;');
  mainBody
    ..writeln('    switch (id) {')
    ..write(casesBuf)
    ..writeln('    }')
    ..writeln('    if (kind == 0 || evalOp <= 0.002) continue;');
}

void _emitTiledHoistedEvaluators(StringBuffer mainBody, _EmitState st) {
  if (st.usedHoistedOpTr) {
    mainBody
      ..writeln('    if (opTr >= 0) {')
      ..writeln('      if (opTr != lastOpTr) {')
      ..writeln('        ivec2 r = TR_SCALAR[opTr];')
      ..writeln(
        '        lastOpVal = clamp(evalScalar(uFrame, r.x, r.y), 0.0, 1.0);',
      )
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
}

void _emitTiledPathBBoxGuard(
  StringBuffer buf, {
  bool withHalfWidth = false,
  bool checkHwZero = false,
}) {
  buf
    ..writeln('      vec4 bb = PATH_BBOX[pathId];')
    ..writeln('      ivec4 pm = PATH_META[pathId];');
  if (withHalfWidth) {
    buf.writeln('      float hw = evalA.x;');
    if (checkHwZero) buf.writeln('      if (hw <= 1e-4) continue;');
    buf.writeln('      float pad = hw + 1.5 * evalAA;');
  } else {
    buf.writeln('      float pad = 1.5 * evalAA;');
  }
  buf.writeln(
    '      if (evalP.x < bb.x - pad || evalP.x > bb.z + pad || evalP.y < bb.y - pad || evalP.y > bb.w + pad) continue;',
  );
}

void _emitTiledKindDispatch(StringBuffer mainBody, _EmitState st) {
  mainBody.writeln('    float cov = 0.0;');
  bool firstKind = true;
  bool openKind(int k) {
    if (!st.usedKinds.contains(k)) return false;
    final String kw = firstKind ? 'if' : 'else if';
    firstKind = false;
    mainBody.writeln('    $kw (kind == $k) {');
    return true;
  }

  _emitTiledPathKinds(mainBody, openKind, st);
  _emitTiledParametricKinds(mainBody, openKind);
}

void _emitTiledPathKinds(
  StringBuffer mainBody,
  bool Function(int kind) openKind,
  _EmitState st,
) {
  if (openKind(_EvalKind.fillSegs)) {
    _emitTiledPathBBoxGuard(mainBody);
    mainBody
      ..writeln(
        '      cov = covFill(evalFillSegs(evalP, pm.x, pm.y, pm.z != 0), evalAA);',
      )
      ..writeln('    }');
  }
  if (openKind(_EvalKind.strokeSegs)) {
    _emitTiledPathBBoxGuard(mainBody, withHalfWidth: true);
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
  if (openKind(_EvalKind.trimSegs)) {
    _emitTiledPathBBoxGuard(mainBody, withHalfWidth: true);
    mainBody
      ..writeln(
        '      cov = covStroke(evalTrimSegs(evalP, pm.x, pm.y, pm.z, evalA.y, evalA.z, evalA.w), hw, evalAA);',
      )
      ..writeln('    }');
  }
  _emitTiledDashKinds(mainBody, openKind, st);
  if (openKind(_EvalKind.morphFill)) {
    _emitTiledPathBBoxGuard(mainBody);
    mainBody
      ..writeln(
        '      cov = covFill(evalMorphPath(evalP, uFrame, pm.x, pm.y, pm.w >> 2, (pm.w & 1) != 0), evalAA);',
      )
      ..writeln('    }');
  }
  if (openKind(_EvalKind.morphStroke)) {
    _emitTiledPathBBoxGuard(mainBody, withHalfWidth: true, checkHwZero: true);
    mainBody
      ..writeln('      int capMode = int(evalA.y + 0.5);')
      ..writeln(
        '      cov = covFill(evalMorphStroke(evalP, uFrame, pm.x, pm.y, pm.w >> 2, (pm.w & 2) != 0, hw, capMode), evalAA);',
      )
      ..writeln('    }');
  }
}

void _emitTiledDashKinds(
  StringBuffer mainBody,
  bool Function(int kind) openKind,
  _EmitState st,
) {
  if (openKind(_EvalKind.dashSegs)) {
    _emitTiledDashKindBody(
      mainBody,
      hasButt: st.needsEvalDashSegsButt,
      buttCall:
          'evalDashSegsButt(evalP, pm.x, pm.y, pm.z, evalA.y, evalA.z, evalA.w, hw)',
      roundCall:
          'evalDashSegs(evalP, pm.x, pm.y, pm.z, evalA.y, evalA.z, evalA.w)',
    );
  }
  if (openKind(_EvalKind.dashMultiSegs)) {
    _emitTiledDashKindBody(
      mainBody,
      hasButt: st.needsEvalDashMultiSegsButt,
      buttCall:
          'evalDashMultiSegsButt(evalP, pm.x, pm.y, pm.z, int(evalA.y + 0.5), int(evalA.z + 0.5), evalA.w, evalB, hw)',
      roundCall:
          'evalDashMultiSegs(evalP, pm.x, pm.y, pm.z, int(evalA.y + 0.5), int(evalA.z + 0.5), evalA.w, evalB)',
    );
  }
  if (openKind(_EvalKind.dashAnimSegs)) {
    _emitTiledDashKindBody(
      mainBody,
      hasButt: st.needsEvalDashAnimSegsButt,
      buttCall:
          'evalDashAnimSegsButt(evalP, pm.x, pm.y, pm.z, evalS01, evalS23, int(evalA.y + 0.5), evalA.z, evalA.w, hw)',
      roundCall:
          'evalDashAnimSegs(evalP, pm.x, pm.y, pm.z, evalS01, evalS23, int(evalA.y + 0.5), evalA.z, evalA.w)',
    );
  }
}

void _emitTiledDashKindBody(
  StringBuffer mainBody, {
  required bool hasButt,
  required String buttCall,
  required String roundCall,
}) {
  _emitTiledPathBBoxGuard(mainBody, withHalfWidth: true);
  if (hasButt) {
    mainBody.writeln(
      '      cov = evalC < 0.5 ? covFill($buttCall, evalAA) : covStroke($roundCall, hw, evalAA);',
    );
  } else {
    mainBody.writeln('      cov = covStroke($roundCall, hw, evalAA);');
  }
  mainBody.writeln('    }');
}

void _emitTiledParametricKinds(
  StringBuffer mainBody,
  bool Function(int kind) openKind,
) {
  if (openKind(_EvalKind.rrectFill)) {
    mainBody
      ..writeln(
          '      cov = covFill(sdRRect(evalP, evalA.xy, evalA.zw, evalB), evalAA);')
      ..writeln('    }');
  }
  if (openKind(_EvalKind.rrectStroke)) {
    mainBody
      ..writeln(
          '      cov = covStroke(abs(sdRRect(evalP, evalA.xy, evalA.zw, evalB)), evalC, evalAA);')
      ..writeln('    }');
  }
  if (openKind(_EvalKind.ellipseFill)) {
    mainBody
      ..writeln(
        '      float sd = abs(evalA.z - evalA.w) < 1e-4 ? (length(evalP - evalA.xy) - evalA.z) : sdEllipse(evalP - evalA.xy, evalA.zw);',
      )
      ..writeln('      cov = covFill(sd, evalAA);')
      ..writeln('    }');
  }
  if (openKind(_EvalKind.ellipseStroke)) {
    mainBody
      ..writeln(
        '      float sd = abs(evalA.z - evalA.w) < 1e-4 ? (length(evalP - evalA.xy) - evalA.z) : sdEllipse(evalP - evalA.xy, evalA.zw);',
      )
      ..writeln('      cov = covStroke(abs(sd), evalC, evalAA);')
      ..writeln('    }');
  }
  if (openKind(_EvalKind.trimCircle)) {
    mainBody
      ..writeln(
        '      cov = covStroke(sdTrimCircle(evalP, evalA.xy, evalA.z, evalT.x, evalT.y, evalT.z), evalA.w, evalAA);',
      )
      ..writeln('    }');
  }
}

void _emitTiledBlendFooter(StringBuffer mainBody, _EmitState st) {
  mainBody.writeln('    if (cov <= 0.0) continue;');
  if (!st.usedNonOverBlend) {
    mainBody.writeln('    acc = blendOver(acc, evalCol, cov * evalOp);');
  } else if (st.usedAdvancedBlends) {
    mainBody.writeln(
      '    acc = blendByMode(acc, evalCol, cov * evalOp, evalBlend);',
    );
  } else {
    const List<(int, String)> basicBlends = <(int, String)>[
      (1, 'blendMultiply'),
      (2, 'blendScreen'),
      (3, 'blendPlus'),
    ];
    bool first = true;
    for (final (int code, String fn) in basicBlends) {
      if (!st.usedBlendModes.contains(code)) continue;
      final String kw = first ? 'if' : 'else if';
      first = false;
      mainBody.writeln(
        '    $kw (evalBlend == $code) acc = $fn(acc, evalCol, cov * evalOp);',
      );
    }
    final String fallback = first ? '    ' : '    else ';
    mainBody.writeln('${fallback}acc = blendOver(acc, evalCol, cov * evalOp);');
  }
  mainBody.writeln('  }');
}

void _emitPreambleLoop(
  StringBuffer glsl,
  int count,
  ({String type, String arr, String table, String evalFn}) spec,
) {
  if (count <= 0) return;
  glsl
    ..writeln('  ${spec.type} ${spec.arr}[$count];')
    ..writeln('  for (int i = 0; i < $count; i++) {')
    ..writeln('    ivec2 r = ${spec.table}[i];')
    ..writeln('    ${spec.arr}[i] = ${spec.evalFn}(uFrame, r.x, r.y);')
    ..writeln('  }');
}

String _assembleGlslSource(
  ({IrDocument doc, double fps, bool useTileGrid, int gridN}) meta,
  ({StringBuffer mainBody, List<int>? tileRanges, List<int>? tileItems}) body,
  _EmitState st,
) {
  final StringBuffer glsl = StringBuffer()
    ..writeln('#version 460 core')
    ..writeln('#include <flutter/runtime_effect.glsl>')
    ..writeln()
    ..writeln(
      '// Generated by vector_animations_compiler (Impeller GLSL 460 Backend)',
    )
    ..writeln('// sourceFormat: ${meta.doc.sourceFormat}')
    ..writeln(
      '// width: ${_f(st.width)}, height: ${_f(st.height)}, fps: ${_f(meta.fps)}, '
      'inPoint: ${_f(st.inPoint)}, outPoint: ${_f(st.outPoint)}',
    )
    ..writeln(
      '// shapes: ${st.shapeCount}, segments: ${st.totalSegments}, '
      'tracks: ${st.usedTrackIds.length}, tileGrid: ${meta.useTileGrid ? "${meta.gridN}x${meta.gridN}" : "none"}',
    )
    ..writeln()
    ..writeln('uniform vec2 uSize;')
    ..writeln('uniform float uFrame;')
    ..writeln('uniform float uDpr;')
    ..writeln('out vec4 fragColor;')
    ..writeln();

  _emitConstTables(glsl, st, body.tileRanges, body.tileItems);
  final StringBuffer dynEvalBuf = StringBuffer();
  _emitDynamicEvaluators(dynEvalBuf, st);
  final String dynEvalStr = dynEvalBuf.toString();
  final String geomHelperStr = st.geomHelpers.toString();
  final String mainBodyStr = body.mainBody.toString();
  _emitUsedCoreHelpers(glsl, '$dynEvalStr\n$geomHelperStr\n$mainBodyStr', st);
  if (dynEvalStr.isNotEmpty) glsl.write(dynEvalStr);
  if (geomHelperStr.isNotEmpty) glsl.write(geomHelperStr);

  glsl.writeln('void main() {');
  _emitPreambleLoop(
    glsl,
    st.preambleScalarRanges.length,
    (type: 'float', arr: 'trS', table: 'TR_PRE_S', evalFn: 'evalScalar'),
  );
  _emitPreambleLoop(
    glsl,
    st.preambleVec2Ranges.length,
    (type: 'vec2', arr: 'trV', table: 'TR_PRE_V', evalFn: 'evalVec2'),
  );
  _emitPreambleLoop(
    glsl,
    st.preambleColorRanges.length,
    (type: 'vec4', arr: 'trC', table: 'TR_PRE_C', evalFn: 'evalColor'),
  );
  glsl
    ..writeln('  vec2 frag = FlutterFragCoord().xy;')
    ..writeln('  float sx = uSize.x / ${_f(st.width)};')
    ..writeln('  float sy = uSize.y / ${_f(st.height)};')
    ..writeln('  float sc = min(sx, sy);')
    ..writeln(
      '  vec2 off = 0.5 * (uSize - vec2(${_f(st.width)}, ${_f(st.height)}) * sc);',
    )
    ..writeln('  vec2 pRoot = (frag - off) / max(sc, 1e-4);')
    ..writeln(
      '  if (pRoot.x < 0.0 || pRoot.y < 0.0 || '
      'pRoot.x > ${_f(st.width)} || pRoot.y > ${_f(st.height)}) {',
    )
    ..writeln('    fragColor = vec4(0.0);')
    ..writeln('    return;')
    ..writeln('  }')
    ..writeln('  float aaRoot = 1.0 / (max(sc, 1e-4) * max(uDpr, 1.0));')
    ..writeln('  vec4 acc = vec4(0.0);')
    ..write(body.mainBody)
    ..writeln('  fragColor = clamp(acc, 0.0, 1.0);')
    ..writeln('}');
  return glsl.toString();
}

// ---------------------------------------------------------------------------
// Feature Warning Collection
// ---------------------------------------------------------------------------

void _collectFeatureWarnings(
  IrDocument doc,
  List<IrTrack> tracks,
  bool useTileGrid,
  List<String> warnings,
) {
  final ({int textCount, int lumaMattes, int alphaMattes}) nodeStats =
      _scanNodeFeatureStats(doc);
  _addGeometryAndNodeWarnings(doc, nodeStats, warnings);
  _addShaderFeatureWarnings(doc, warnings);
  _addEffectMatteAndDashWarnings(
      doc, tracks, (useTileGrid: useTileGrid, stats: nodeStats), warnings);
  _addRuntimeAndInteractiveWarnings(doc, warnings);
}

({int textCount, int lumaMattes, int alphaMattes}) _scanNodeFeatureStats(
  IrDocument doc,
) {
  int textCount = 0;
  int lumaMattes = 0;
  int alphaMattes = 0;
  for (final IrComposition comp in doc.compositions) {
    for (final IrNode n in comp.nodes) {
      if (n.kind == NodeKind.text) textCount++;
      if (n.matteMode == MatteMode.luma ||
          n.matteMode == MatteMode.lumaInverted) {
        lumaMattes++;
      } else if (n.matteMode == MatteMode.alpha ||
          n.matteMode == MatteMode.alphaInverted) {
        alphaMattes++;
      }
    }
  }
  return (
    textCount: textCount,
    lumaMattes: lumaMattes,
    alphaMattes: alphaMattes
  );
}

void _addGeometryAndNodeWarnings(
  IrDocument doc,
  ({int textCount, int lumaMattes, int alphaMattes}) stats,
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
  if (stats.textCount > 0) {
    warnings.add(
      'Text nodes (${stats.textCount} NodeKind.text) are omitted in GLSL mode.',
    );
  }
}

void _addShaderFeatureWarnings(IrDocument doc, List<String> warnings) {
  int customShaderCount = 0;
  int radialFocalRadiusCount = 0;
  for (final IrShader sh in doc.shaders) {
    if (sh.kind == ShaderKind.customGlsl) customShaderCount++;
    if (sh.kind == ShaderKind.radialGradient && _hasRadialFocalRadius(sh)) {
      radialFocalRadiusCount++;
    }
  }
  if (customShaderCount > 0) {
    warnings.add(
      'Custom GLSL shaders ($customShaderCount ShaderKind.customGlsl) are '
      'not supported in GLSL mode and fall back to radial gradients.',
    );
  }
  if (radialFocalRadiusCount > 0) {
    warnings.add(
      'Radial gradient focal radius ($radialFocalRadiusCount shader(s) with '
      'focalRadius > 0) is not supported in GLSL mode.',
    );
  }
}

bool _hasRadialFocalRadius(IrShader sh) => sh.focalRadius.abs() > 1e-4;

bool _isEffectRoundAnimated(int fxId, List<IrTrack> tracks) => tracks.any(
      (IrTrack t) =>
          t.targetKind == TrackTargetKind.effect &&
          t.targetId == fxId &&
          t.property == AnimatedProperty.roundRadius &&
          t.keyframes.length > 1,
    );

void _addEffectMatteAndDashWarnings(
  IrDocument doc,
  List<IrTrack> tracks,
  ({
    bool useTileGrid,
    ({int textCount, int lumaMattes, int alphaMattes}) stats
  }) ctx,
  List<String> warnings,
) {
  final Set<String> unsupportedEffects = <String>{};
  for (int fxIdx = 0; fxIdx < doc.effects.length; fxIdx++) {
    final IrEffect fx = doc.effects[fxIdx];
    if (fx.kind == EffectKind.trimPath || fx.kind == EffectKind.repeater) {
      continue;
    }
    if (fx.kind == EffectKind.roundCorners) {
      if (_isEffectRoundAnimated(fxIdx, tracks)) {
        unsupportedEffects.add('animated roundCorners');
      }
      continue;
    }
    unsupportedEffects.add(fx.kind.name);
  }
  if (unsupportedEffects.isNotEmpty) {
    warnings.add(
      'Unsupported effects (${unsupportedEffects.join(', ')}) are omitted in '
      'GLSL mode.',
    );
  }
  if (ctx.stats.lumaMattes > 0) {
    warnings.add(
      'Luminance track mattes (${ctx.stats.lumaMattes} MatteMode.luma/lumaInverted) '
      'are not supported in GLSL mode.',
    );
  }
  if (ctx.stats.alphaMattes > 0 && !ctx.useTileGrid) {
    warnings.add(
      'Alpha track mattes (${ctx.stats.alphaMattes}) are skipped in non-tiled GLSL '
      'mode.',
    );
  }
  final int longAnimDashCount = _countOverlongAnimatedDashArrays(tracks);
  if (longAnimDashCount > 0) {
    warnings.add(
      'Animated dash arrays (> 8 normalized entries, $longAnimDashCount '
      'occurrence(s)) are truncated to the first 4 [dash, gap] pairs in GLSL '
      'mode.',
    );
  }
}

int _countOverlongAnimatedDashArrays(List<IrTrack> tracks) {
  int count = 0;
  for (final IrTrack tr in tracks) {
    if (tr.property == AnimatedProperty.dashArray &&
        tr.keyframes.any(
          (IrKeyframe k) =>
              _normalizeDashArray(k.floatListValue ?? const <double>[]).length >
              8,
        )) {
      count++;
    }
  }
  return count;
}

void _addRuntimeAndInteractiveWarnings(IrDocument doc, List<String> warnings) {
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
// Internal Emitter Data Structures
// ---------------------------------------------------------------------------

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
  static const int dashMultiSegs = 12;
  static const int dashAnimSegs = 13;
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
  final Map<String, (int, int)> packedSegRanges = <String, (int, int)>{};
  final Map<String, int> morphPoseOffsets = <String, int>{};
  final Set<int> usedBlendModes = <int>{};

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
  final List<(double, double)> dashSpans = <(double, double)>[];
  final Map<String, (int, int)> _dashSpanCache = <String, (int, int)>{};

  final Set<int> usedKinds = <int>{};
  bool usesPathTable = false;
  bool usesEvalA = false;
  bool usesEvalB = false;
  bool usesEvalC = false;
  bool usesEvalT = false;
  bool usesDashAnim = false;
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
  bool needsEvalDashMultiSegs = false;
  bool needsEvalDashMultiSegsButt = false;
  bool needsEvalDashAnimSegs = false;
  bool needsEvalDashAnimSegsButt = false;
  bool needsEvalMorph = false;
  bool needsEvalMorphStroke = false;

  int _uid = 0;
  int shapeCount = 0;
  int totalSegments = 0;

  int nextUid() => _uid++;

  int? lookup(TrackTargetKind k, int compIdx, int id, AnimatedProperty p) =>
      trackLookup[(k, compIdx, id, p)];

  (int, int) internDashSpans(List<(double, double)> spans) {
    final String key = spans
        .map(((double, double) s) =>
            '${s.$1.toStringAsFixed(4)}:${s.$2.toStringAsFixed(4)}')
        .join(',');
    return _dashSpanCache.putIfAbsent(key, () {
      final int start = dashSpans.length;
      dashSpans.addAll(spans);
      return (start, spans.length);
    });
  }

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
