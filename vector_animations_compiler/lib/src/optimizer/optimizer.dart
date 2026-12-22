// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Multi-pass IR optimization pipeline supporting Size, Speed, and Balanced
/// optimization goals.
///
/// Implements 12 dedicated compiler passes:
/// 1. Constant Folding (collapse invariant tracks into static values)
/// 2. Keyframe Reduction (error-bounded Ramer-Douglas-Peucker simplification)
/// 3. Opacity Peephole (`Canvas.saveLayer` elimination)
/// 4. Static Parametric Baking (speed mode pre-tessellation)
/// 5. Transform Flattening (bake static transforms into static paths)
/// 6. Group Collapsing (eliminate redundant pass-through containers)
/// 7. Path Simplification (remove zero-length & collinear segments)
/// 8. Dead Code Elimination (cull invisible nodes & unreferenced resources)
/// 9. Resource Deduplication (content-hash interning)
/// 10. Static Subtree Analysis (tag static subtrees for `ui.Picture` caching)
/// 11. Track Timeline Sorting (cache-coherent pre-order sorting)
/// 12. Encoding & Compression Configuration (codec flags for size vs. speed)
library;

import 'dart:math' as math;

import 'package:vector_animations_codec/vector_animations_codec.dart';

import '../ir/ir.dart';
import '../ir/path_math.dart';
import 'optimization_config.dart';

part 'optimizer_coalescing.dart';
part 'optimizer_dce.dart';
part 'optimizer_geometry.dart';
part 'optimizer_queries.dart';
part 'optimizer_tracks.dart';

/// Runs configured optimization passes over an [IrDocument] in-place and
/// returns an [OptimizationReport].
final class IrOptimizer {
  /// Creates an [IrOptimizer] with [config].
  const IrOptimizer(this.config);

  /// Active optimization configuration.
  final OptimizationConfig config;

  /// Optimizes [doc] in-place and returns pass metrics.
  OptimizationReport optimize(IrDocument doc) {
    final int nodesBefore = _countNodes(doc);
    final int tracksBefore = _countTracks(doc);
    final int kfsBefore = _countKeyframes(doc);
    final int geomsBefore = doc.geometries.length;
    final int paintsBefore = doc.paints.length;
    final int verbsBefore = _countVerbs(doc);

    final List<String> passesRun = <String>[];
    final ({
      int saveLayersEliminated,
      int transformsFlattened,
      int staticSubtreesTagged,
    }) counts = _runConfiguredPasses(doc, config, passesRun);

    // Pass 12: Encoding & Compression Flag Selection
    passesRun.add('EncodingConfigurationPass');
    doc.codecFlags = _selectCodecFlags(
      config,
      doc,
      counts.staticSubtreesTagged,
    );

    assert(_assertValidIrReferences(doc));

    return OptimizationReport(
      goal: config.goal,
      nodesBefore: nodesBefore,
      nodesAfter: _countNodes(doc),
      tracksBefore: tracksBefore,
      tracksAfter: _countTracks(doc),
      keyframesBefore: kfsBefore,
      keyframesAfter: _countKeyframes(doc),
      geometriesBefore: geomsBefore,
      geometriesAfter: doc.geometries.length,
      paintsBefore: paintsBefore,
      paintsAfter: doc.paints.length,
      pathVerbsBefore: verbsBefore,
      pathVerbsAfter: _countVerbs(doc),
      staticSubtreesTagged: counts.staticSubtreesTagged,
      saveLayersEliminated: counts.saveLayersEliminated,
      transformsFlattened: counts.transformsFlattened,
      passesRun: passesRun,
    );
  }
}

({
  int saveLayersEliminated,
  int transformsFlattened,
  int staticSubtreesTagged,
}) _runConfiguredPasses(
  IrDocument doc,
  OptimizationConfig config,
  List<String> passesRun,
) {
  int saveLayersEliminated = 0;
  int transformsFlattened = 0;
  int staticSubtreesTagged = 0;

  if (config.enableTrackSorting) {
    // Pass 0: Sort keyframes chronologically using a stable merge sort
    // before ConstantFolding and KeyframeReduction so out-of-order inputs
    // simplify accurately and equal-timestamp step pairs never flip.
    _runKeyframeSorting(doc);
  }
  if (config.enableConstantFolding) {
    passesRun.add('ConstantFoldingPass');
    _runConstantFolding(doc);
  }
  if (config.enableKeyframeReduction) {
    passesRun.add('KeyframeReductionPass');
    _runKeyframeReduction(
      doc,
      config.keyframeEpsilon,
      vertexEpsilon: config.vertexKeyframeEpsilon,
    );
  }
  if (config.enableOpacityPeephole) {
    passesRun.add('OpacityPeepholePass');
    saveLayersEliminated = _runOpacityPeephole(doc);
  }
  if (config.enableStaticParametricBaking) {
    passesRun.add('StaticParametricBakingPass');
    _runStaticParametricBaking(doc);
  }
  if (config.enableTransformFlattening) {
    passesRun.add('TransformFlatteningPass');
    transformsFlattened = _runTransformFlattening(doc);
  }
  if (config.enableGroupCollapsing) {
    passesRun.add('GroupCollapsingPass');
    _runGroupCollapsing(doc);
  }
  if (config.enablePathSimplification) {
    passesRun.add('PathSimplificationPass');
    _runPathSimplification(doc, config.pathSimplifyTolerance);
  }
  if (config.enableDeadCodeElimination) {
    passesRun.add('DeadCodeEliminationPass');
    _runDeadCodeElimination(doc);
  }
  if (config.enableResourceDeduplication) {
    passesRun.add('ResourceDeduplicationPass');
    _runResourceDeduplication(doc);
  }
  if (config.enableStaticSiblingCoalescing) {
    passesRun.add('StaticSiblingCoalescingPass');
    _runStaticSiblingCoalescingPass(doc, config);
  }
  if (config.enableStaticSubtreeAnalysis) {
    passesRun.add('StaticSubtreeAnalysisPass');
    staticSubtreesTagged = _runStaticSubtreeAnalysis(doc);
  }
  if (config.enableTrackSorting) {
    passesRun.add('TrackTimelineSortingPass');
    _runTrackSorting(doc);
  }
  return (
    saveLayersEliminated: saveLayersEliminated,
    transformsFlattened: transformsFlattened,
    staticSubtreesTagged: staticSubtreesTagged,
  );
}

void _runStaticSiblingCoalescingPass(
  IrDocument doc,
  OptimizationConfig config,
) {
  if (_runStaticSiblingCoalescing(doc) > 0 &&
      config.enableDeadCodeElimination) {
    _runDeadCodeElimination(doc);
  }
}

int _selectCodecFlags(
  OptimizationConfig config,
  IrDocument doc,
  int staticSubtreesTagged,
) {
  int flags = CodecFlags.none;
  if (config.useCompression) flags |= CodecFlags.compressed;
  if (config.useFp16Paths) flags |= CodecFlags.fp16Paths;
  if (config.useFp16Keyframes) flags |= CodecFlags.fp16Keyframes;
  if (config.useDeltaPaths) flags |= CodecFlags.deltaPaths;
  if (config.useDeltaFloatLists) flags |= CodecFlags.deltaFloatLists;
  if (staticSubtreesTagged > 0) flags |= CodecFlags.staticSubtreeHints;
  if (doc.stateMachines.isNotEmpty) flags |= CodecFlags.hasStateMachines;
  if (config.useFastEasingHints) flags |= CodecFlags.fastEasingHints;
  return flags;
}

bool _assertValidIrReferences(IrDocument doc) {
  final List<String> refErrors = doc.validateReferences();
  if (refErrors.isNotEmpty) {
    throw StateError(
      'IrOptimizer left dangling IR references:\n${refErrors.join('\n')}',
    );
  }
  return true;
}

int _countNodes(IrDocument doc) =>
    doc.compositions.fold(0, (int s, IrComposition c) => s + c.nodes.length);

int _countTracks(IrDocument doc) =>
    doc.animations.fold(0, (int s, IrAnimation a) => s + a.tracks.length);

int _countKeyframes(IrDocument doc) => doc.animations.fold(
      0,
      (int s, IrAnimation a) =>
          s + a.tracks.fold(0, (int ts, IrTrack t) => ts + t.keyframes.length),
    );

int _countVerbs(IrDocument doc) =>
    doc.geometries.fold(0, (int s, IrGeometry g) => s + g.verbs.length);
