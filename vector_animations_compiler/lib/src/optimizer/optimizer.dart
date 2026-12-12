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
      if (_runStaticSiblingCoalescing(doc) > 0 &&
          config.enableDeadCodeElimination) {
        _runDeadCodeElimination(doc);
      }
    }

    if (config.enableStaticSubtreeAnalysis) {
      passesRun.add('StaticSubtreeAnalysisPass');
      staticSubtreesTagged = _runStaticSubtreeAnalysis(doc);
    }

    if (config.enableTrackSorting) {
      passesRun.add('TrackTimelineSortingPass');
      _runTrackSorting(doc);
    }

    // Pass 12: Encoding & Compression Flag Selection
    passesRun.add('EncodingConfigurationPass');
    int flags = CodecFlags.none;
    if (config.useCompression) flags |= CodecFlags.compressed;
    if (config.useFp16Paths) flags |= CodecFlags.fp16Paths;
    if (config.useFp16Keyframes) flags |= CodecFlags.fp16Keyframes;
    if (config.useDeltaPaths) flags |= CodecFlags.deltaPaths;
    if (config.useDeltaFloatLists) flags |= CodecFlags.deltaFloatLists;
    if (staticSubtreesTagged > 0) flags |= CodecFlags.staticSubtreeHints;
    if (doc.stateMachines.isNotEmpty) flags |= CodecFlags.hasStateMachines;
    if (config.useFastEasingHints) flags |= CodecFlags.fastEasingHints;
    doc.codecFlags = flags;

    assert(() {
      final List<String> refErrors = doc.validateReferences();
      if (refErrors.isNotEmpty) {
        throw StateError(
          'IrOptimizer left dangling IR references:\n${refErrors.join('\n')}',
        );
      }
      return true;
    }());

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
      staticSubtreesTagged: staticSubtreesTagged,
      saveLayersEliminated: saveLayersEliminated,
      transformsFlattened: transformsFlattened,
      passesRun: passesRun,
    );
  }

  // ---------------------------------------------------------------------------
  // Pass 1: Constant Folding
  // ---------------------------------------------------------------------------
  void _runConstantFolding(IrDocument doc) {
    for (final IrAnimation anim in doc.animations) {
      anim.tracks.removeWhere((IrTrack track) {
        if (track.keyframes.isEmpty) return true;
        if (!_isConstantTrack(track, 1e-4)) return false;

        // Only fold into static IR property when there is a single animation
        // (multi-animation state machines may intentionally hold a constant
        // pose per clip) AND the target property is actually supported.
        if (doc.animations.length == 1 && doc.stateMachines.isEmpty) {
          return _applyConstantKeyframeToDocument(
              doc, track, track.keyframes.first);
        }
        return false;
      });
    }
  }

  bool _isSensitiveNormalizedProperty(AnimatedProperty property) =>
      property == AnimatedProperty.scale ||
      property == AnimatedProperty.scaleX ||
      property == AnimatedProperty.scaleY ||
      property == AnimatedProperty.rotation ||
      property == AnimatedProperty.skew ||
      property == AnimatedProperty.skewAxis ||
      property == AnimatedProperty.constraintStrength ||
      property == AnimatedProperty.motionPathProgress ||
      property == AnimatedProperty.trimStart ||
      property == AnimatedProperty.trimEnd ||
      property == AnimatedProperty.trimOffset;

  bool _hasCubicOvershoot(IrKeyframe kf) =>
      kf.interpolation == InterpolationMode.cubicBezier &&
      (kf.easingY1 < 0.0 ||
          kf.easingY1 > 1.0 ||
          kf.easingY2 < 0.0 ||
          kf.easingY2 > 1.0);

  bool _isConstantTrack(IrTrack track, double eps) {
    if (track.keyframes.length <= 1) return true;
    final IrKeyframe first = track.keyframes.first;
    if (first.hasSpatialTangents) return false;
    final bool isAffineMatrix = track.property == AnimatedProperty.affineMatrix;
    final double effectiveEps =
        _isSensitiveNormalizedProperty(track.property) ? eps / 200.0 : eps;
    for (int i = 1; i < track.keyframes.length; i++) {
      final IrKeyframe k = track.keyframes[i];
      final IrKeyframe prev = track.keyframes[i - 1];
      if (k.hasSpatialTangents) return false;
      final double checkEps = _hasCubicOvershoot(prev) ? 0.0 : effectiveEps;
      if (!_kfValuesClose(
        track.valueType,
        first,
        k,
        checkEps,
        isAffineMatrix: isAffineMatrix,
      )) {
        return false;
      }
    }
    return true;
  }

  bool _applyConstantKeyframeToDocument(
    IrDocument doc,
    IrTrack track,
    IrKeyframe kf,
  ) {
    switch (track.targetKind) {
      case TrackTargetKind.node:
        if (track.compositionIndex >= doc.compositions.length) return false;
        final IrComposition comp = doc.compositions[track.compositionIndex];
        if (track.targetId >= comp.nodes.length) return false;
        final IrNode node = comp.nodes[track.targetId];
        switch (track.property) {
          case AnimatedProperty.positionX:
            node.transform.posX = kf.scalarValue;
            return true;
          case AnimatedProperty.positionY:
            node.transform.posY = kf.scalarValue;
            return true;
          case AnimatedProperty.position:
            node.transform.posX = kf.vec2X;
            node.transform.posY = kf.vec2Y;
            return true;
          case AnimatedProperty.anchor:
            node.transform.anchorX = kf.vec2X;
            node.transform.anchorY = kf.vec2Y;
            return true;
          case AnimatedProperty.scale:
            node.transform.scaleX = kf.vec2X;
            node.transform.scaleY = kf.vec2Y;
            return true;
          case AnimatedProperty.scaleX:
            node.transform.scaleX = kf.scalarValue;
            return true;
          case AnimatedProperty.scaleY:
            node.transform.scaleY = kf.scalarValue;
            return true;
          case AnimatedProperty.rotation:
            node.transform.rotation = kf.scalarValue;
            return true;
          case AnimatedProperty.skew:
            node.transform.skew = kf.scalarValue;
            return true;
          case AnimatedProperty.skewAxis:
            node.transform.skewAxis = kf.scalarValue;
            return true;
          case AnimatedProperty.opacity:
            node.opacity = kf.scalarValue;
            return true;
          case AnimatedProperty.visible:
            node.visible = kf.boolValue;
            return true;
          case AnimatedProperty.soloActiveChild:
            node.soloActiveChild = kf.intValue;
            return true;
          case AnimatedProperty.boneLength:
            node.boneLength = kf.scalarValue;
            return true;
          case AnimatedProperty.affineMatrix:
            if (kf.floatListValue != null && kf.floatListValue!.length == 6) {
              node.transform.affineMatrix = List<double>.of(kf.floatListValue!);
              return true;
            }
            return false;
          default:
            return false;
        }
      case TrackTargetKind.paint:
        if (track.targetId >= doc.paints.length) return false;
        final IrPaint paint = doc.paints[track.targetId];
        switch (track.property) {
          case AnimatedProperty.color:
            paint.color = kf.colorValue;
            return true;
          case AnimatedProperty.opacity:
            paint.opacity = kf.scalarValue;
            return true;
          case AnimatedProperty.strokeWidth:
            paint.strokeWidth = kf.scalarValue;
            return true;
          case AnimatedProperty.dashOffset:
            paint.dashOffset = kf.scalarValue;
            return true;
          case AnimatedProperty.dashArray:
            if (kf.floatListValue != null) {
              paint.dashArray = List<double>.of(kf.floatListValue!);
              return true;
            }
            return false;
          default:
            return false;
        }
      case TrackTargetKind.geometry:
        if (track.targetId >= doc.geometries.length) return false;
        final IrGeometry g = doc.geometries[track.targetId];
        if (track.property == AnimatedProperty.pathVertices &&
            kf.floatListValue != null) {
          g.coordinates = List<double>.of(kf.floatListValue!);
          if (g.kind != GeometryKind.uvMesh) {
            g.kind = GeometryKind.staticPath;
          }
          return true;
        }
        if (g.kind == GeometryKind.rect && g.params.length >= 6) {
          if (track.property == AnimatedProperty.sizeX) {
            g.params[2] = kf.scalarValue;
            return true;
          }
          if (track.property == AnimatedProperty.sizeY) {
            g.params[3] = kf.scalarValue;
            return true;
          }
          if (track.property == AnimatedProperty.cornerRadius) {
            g.params[4] = kf.scalarValue;
            g.params[5] = kf.scalarValue;
            return true;
          }
        } else if (g.kind == GeometryKind.ellipse && g.params.length >= 4) {
          if (track.property == AnimatedProperty.sizeX) {
            g.params[2] = kf.scalarValue;
            return true;
          }
          if (track.property == AnimatedProperty.sizeY) {
            g.params[3] = kf.scalarValue;
            return true;
          }
        }
        return false;
      case TrackTargetKind.effect:
        if (track.targetId >= doc.effects.length) return false;
        final IrEffect fx = doc.effects[track.targetId];
        if (fx.kind == EffectKind.trimPath && fx.params.length >= 3) {
          if (track.property == AnimatedProperty.trimStart) {
            fx.params[0] = kf.scalarValue;
            return true;
          }
          if (track.property == AnimatedProperty.trimEnd) {
            fx.params[1] = kf.scalarValue;
            return true;
          }
          if (track.property == AnimatedProperty.trimOffset) {
            fx.params[2] = kf.scalarValue;
            return true;
          }
        } else if (fx.kind == EffectKind.roundCorners && fx.params.isNotEmpty) {
          if (track.property == AnimatedProperty.roundRadius) {
            fx.params[0] = kf.scalarValue;
            return true;
          }
        }
        return false;
      case TrackTargetKind.shader:
        if (track.targetId >= doc.shaders.length) return false;
        final IrShader sh = doc.shaders[track.targetId];
        switch (track.property) {
          case AnimatedProperty.gradientStart:
            sh.startX = kf.vec2X;
            sh.startY = kf.vec2Y;
            return true;
          case AnimatedProperty.gradientEnd:
            sh.endX = kf.vec2X;
            sh.endY = kf.vec2Y;
            return true;
          case AnimatedProperty.gradientStops:
            final List<double>? vals = kf.floatListValue;
            if (vals != null && vals.length >= 5) {
              final int count = vals.length ~/ 5;
              sh.stops
                ..clear()
                ..addAll(List<double>.generate(count, (int i) => vals[i * 5]));
              sh.colors
                ..clear()
                ..addAll(List<int>.generate(count, (int i) {
                  final int r = (vals[i * 5 + 1] * 255.0).round().clamp(0, 255);
                  final int g = (vals[i * 5 + 2] * 255.0).round().clamp(0, 255);
                  final int b = (vals[i * 5 + 3] * 255.0).round().clamp(0, 255);
                  final int a = (vals[i * 5 + 4] * 255.0).round().clamp(0, 255);
                  return (a << 24) | (r << 16) | (g << 8) | b;
                }));
              return true;
            }
            return false;
          default:
            return false;
        }
      case TrackTargetKind.nestedInput:
      case TrackTargetKind.viewModelProperty:
      case TrackTargetKind.textRun:
      case TrackTargetKind.liveConstraint:
      case TrackTargetKind.liveFlex:
        return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Pass 2: Keyframe Reduction (Error-Bounded RDP & Duplicate Removal)
  // ---------------------------------------------------------------------------
  void _runKeyframeReduction(
    IrDocument doc,
    double epsilon, {
    double vertexEpsilon = 0.0,
  }) {
    for (final IrAnimation anim in doc.animations) {
      for (final IrTrack track in anim.tracks) {
        if (track.keyframes.length < 2) continue;

        final bool isAffineMatrix =
            track.property == AnimatedProperty.affineMatrix;
        final bool isSensitiveNormalized =
            _isSensitiveNormalizedProperty(track.property);
        final bool isUnitColorChannel =
            track.property == AnimatedProperty.opacity ||
                track.property == AnimatedProperty.gradientStops;
        final double effectiveEps =
            (track.property == AnimatedProperty.pathVertices &&
                    vertexEpsilon > 0.0)
                ? vertexEpsilon
                : isSensitiveNormalized
                    ? epsilon / 200.0
                    : isUnitColorChannel
                        ? math.min(epsilon, 0.01)
                        : epsilon;

        // Collapse constant-within-epsilon tracks (e.g., multi-clip state
        // machine poses) to a single keyframe, preserving cubic overshoots
        // whenever endpoint values differ at all.
        bool allClose = !track.keyframes.first.hasSpatialTangents;
        if (allClose) {
          final IrKeyframe first = track.keyframes.first;
          for (int i = 1; i < track.keyframes.length; i++) {
            final IrKeyframe k = track.keyframes[i];
            final IrKeyframe prev = track.keyframes[i - 1];
            final double checkEps =
                _hasCubicOvershoot(prev) ? 0.0 : effectiveEps;
            if (k.hasSpatialTangents ||
                !_kfValuesClose(
                  track.valueType,
                  first,
                  k,
                  checkEps,
                  isAffineMatrix: isAffineMatrix,
                )) {
              allClose = false;
              break;
            }
          }
        }
        if (allClose) {
          final IrKeyframe first = track.keyframes.first;
          track.keyframes
            ..clear()
            ..add(first);
          continue;
        }

        if (track.keyframes.length <= 2) continue;

        // Strip consecutive duplicate hold/value triples (A, A, A -> A, A)
        // while preserving interpolation mode transitions (e.g. linear <-> hold)
        // and cubic Bezier overshoots.
        final List<IrKeyframe> deduped = <IrKeyframe>[track.keyframes.first];
        for (int i = 1; i < track.keyframes.length - 1; i++) {
          final IrKeyframe prev = deduped.last;
          final IrKeyframe curr = track.keyframes[i];
          final IrKeyframe next = track.keyframes[i + 1];
          final double prevEps = _hasCubicOvershoot(prev) ? 0.0 : effectiveEps;
          final double currEps = _hasCubicOvershoot(curr) ? 0.0 : effectiveEps;
          if (prev.interpolation == curr.interpolation &&
              _kfValuesClose(
                track.valueType,
                prev,
                curr,
                prevEps,
                isAffineMatrix: isAffineMatrix,
              ) &&
              _kfValuesClose(
                track.valueType,
                curr,
                next,
                currEps,
                isAffineMatrix: isAffineMatrix,
              ) &&
              !prev.hasSpatialTangents &&
              !curr.hasSpatialTangents) {
            continue;
          }
          deduped.add(curr);
        }
        deduped.add(track.keyframes.last);

        // Apply Ramer-Douglas-Peucker simplification within contiguous linear
        // runs (never simplifying across hold or cubicBezier boundaries).
        final List<IrKeyframe> simplified = _rdpSimplifyKeyframes(
          track.valueType,
          deduped,
          effectiveEps,
          isAffineMatrix: isAffineMatrix,
        );

        // Trim redundant flat tail keyframes (..., B@t1, B@t2 -> ..., B@t1)
        // comparing against the ORIGINAL final keyframe to prevent staircase
        // drift, and preserving cubic overshoot segments.
        final IrKeyframe originalLast = simplified.last;
        while (simplified.length >= 2) {
          final IrKeyframe prev = simplified[simplified.length - 2];
          final IrKeyframe last = simplified.last;
          final double tailEps = _hasCubicOvershoot(prev) ? 0.0 : effectiveEps;
          if (!prev.hasSpatialTangents &&
              !last.hasSpatialTangents &&
              _kfValuesClose(
                track.valueType,
                prev,
                originalLast,
                tailEps,
                isAffineMatrix: isAffineMatrix,
              )) {
            simplified.removeLast();
          } else {
            break;
          }
        }

        track.keyframes
          ..clear()
          ..addAll(simplified);
      }
    }
  }

  List<IrKeyframe> _rdpSimplifyKeyframes(
    KeyframeValueType type,
    List<IrKeyframe> kfs,
    double epsilon, {
    bool isAffineMatrix = false,
  }) {
    if (kfs.length <= 2) return kfs;
    if (type != KeyframeValueType.scalar &&
        type != KeyframeValueType.vec2 &&
        type != KeyframeValueType.floatList) {
      return kfs;
    }

    final List<bool> keep = List<bool>.filled(kfs.length, false);
    keep[0] = true;
    keep[kfs.length - 1] = true;

    void subdivide(int start, int end) {
      if (end - start <= 1) return;
      final IrKeyframe a = kfs[start];
      final IrKeyframe b = kfs[end];
      final double span = b.frame - a.frame;
      double maxErr = -1.0;
      int maxIdx = -1;
      for (int i = start + 1; i < end; i++) {
        final double t = span > 1e-6 ? (kfs[i].frame - a.frame) / span : 0.0;
        final double err = _interpError(
          type,
          a,
          b,
          kfs[i],
          t,
          isAffineMatrix: isAffineMatrix,
        );
        if (err > maxErr) {
          maxErr = err;
          maxIdx = i;
        }
      }
      if (maxErr > epsilon && maxIdx > start) {
        keep[maxIdx] = true;
        subdivide(start, maxIdx);
        subdivide(maxIdx, end);
      }
    }

    // Partition into contiguous linear-without-spatial-tangents spans so
    // hold/bezier keyframes act as pinned hard boundaries.
    int runStart = 0;
    for (int i = 0; i < kfs.length - 1; i++) {
      final bool isLinearSeg =
          kfs[i].interpolation == InterpolationMode.linear &&
              !kfs[i].hasSpatialTangents;
      if (!isLinearSeg) {
        if (i > runStart) {
          keep[runStart] = true;
          keep[i] = true;
          subdivide(runStart, i);
        }
        keep[i] = true;
        keep[i + 1] = true;
        runStart = i + 1;
      }
    }
    if (kfs.length - 1 > runStart) {
      keep[runStart] = true;
      keep[kfs.length - 1] = true;
      subdivide(runStart, kfs.length - 1);
    }

    final List<IrKeyframe> out = <IrKeyframe>[];
    for (int i = 0; i < kfs.length; i++) {
      if (keep[i]) out.add(kfs[i]);
    }
    return out;
  }

  double _interpError(
    KeyframeValueType type,
    IrKeyframe a,
    IrKeyframe b,
    IrKeyframe actual,
    double t, {
    bool isAffineMatrix = false,
  }) {
    switch (type) {
      case KeyframeValueType.scalar:
        final double pred = a.scalarValue + (b.scalarValue - a.scalarValue) * t;
        return (actual.scalarValue - pred).abs();
      case KeyframeValueType.vec2:
        final double px = a.vec2X + (b.vec2X - a.vec2X) * t;
        final double py = a.vec2Y + (b.vec2Y - a.vec2Y) * t;
        return math.max((actual.vec2X - px).abs(), (actual.vec2Y - py).abs());
      case KeyframeValueType.floatList:
        final List<double>? av = a.floatListValue;
        final List<double>? bv = b.floatListValue;
        final List<double>? cv = actual.floatListValue;
        if (av == null ||
            bv == null ||
            cv == null ||
            av.length != bv.length ||
            av.length != cv.length) {
          return double.infinity;
        }
        double maxE = 0.0;
        for (int i = 0; i < av.length; i++) {
          final double pred = av[i] + (bv[i] - av[i]) * t;
          // For 2x3 affine matrices `[a, b, c, d, tx, ty]`, scale/rotation
          // terms (0..3) multiply coordinates by ~200px, so weight them
          // accordingly against pixel epsilon.
          final double weight = (isAffineMatrix && i < 4) ? 200.0 : 1.0;
          final double e = (cv[i] - pred).abs() * weight;
          if (e > maxE) maxE = e;
        }
        return maxE;
      default:
        return double.infinity;
    }
  }

  bool _kfValuesClose(
    KeyframeValueType type,
    IrKeyframe a,
    IrKeyframe b,
    double eps, {
    bool isAffineMatrix = false,
  }) {
    switch (type) {
      case KeyframeValueType.scalar:
        return (a.scalarValue - b.scalarValue).abs() <= eps;
      case KeyframeValueType.vec2:
        return (a.vec2X - b.vec2X).abs() <= eps &&
            (a.vec2Y - b.vec2Y).abs() <= eps;
      case KeyframeValueType.color:
        return a.colorValue == b.colorValue;
      case KeyframeValueType.boolVal:
        return a.boolValue == b.boolValue;
      case KeyframeValueType.intVal:
        return a.intValue == b.intValue && a.stringValue == b.stringValue;
      case KeyframeValueType.floatList:
        final List<double>? av = a.floatListValue;
        final List<double>? bv = b.floatListValue;
        if (av == null || bv == null || av.length != bv.length) return false;
        for (int i = 0; i < av.length; i++) {
          final double weight = (isAffineMatrix && i < 4) ? 200.0 : 1.0;
          if ((av[i] - bv[i]).abs() * weight > eps) return false;
        }
        return true;
    }
  }

  // ---------------------------------------------------------------------------
  // Pass 3: Opacity Peephole (Canvas.saveLayer elimination)
  // ---------------------------------------------------------------------------
  int _runOpacityPeephole(IrDocument doc) {
    int eliminated = 0;
    final Set<(int, int)> animatedOpacityNodes = <(int, int)>{
      ..._findAnimatedNodes(
        doc,
        propertyFilter: <AnimatedProperty>{AnimatedProperty.opacity},
      ),
      for (final IrDataBind db in doc.dataBindings)
        if (db.targetKind == DataBindTargetKind.nodeOpacity)
          (db.compositionIndex, db.targetId),
    };
    final Set<(int, int)> artboardListHosts = <(int, int)>{
      for (final IrArtboardList al in doc.artboardLists)
        (al.compositionIndex, al.hostNodeId),
    };
    final Set<int> animatedPaints = <int>{
      ..._findAnimatedTargetIds(doc, TrackTargetKind.paint),
      for (final IrDataBind db in doc.dataBindings)
        if (db.targetKind == DataBindTargetKind.paintColor) db.targetId,
    };

    // Count paint references (including IrTextConfig & IrTextRun) so we clone
    // before mutating shared paints.
    final Map<int, int> paintRefCount = <int, int>{};
    for (final IrComposition comp in doc.compositions) {
      for (final IrNode n in comp.nodes) {
        for (final int pid in n.paintIds) {
          paintRefCount[pid] = (paintRefCount[pid] ?? 0) + 1;
        }
      }
    }
    for (final IrTextConfig tc in doc.textConfigs) {
      if (tc.fillPaintId != null) {
        paintRefCount[tc.fillPaintId!] =
            (paintRefCount[tc.fillPaintId!] ?? 0) + 1;
      }
      if (tc.strokePaintId != null) {
        paintRefCount[tc.strokePaintId!] =
            (paintRefCount[tc.strokePaintId!] ?? 0) + 1;
      }
      for (final IrTextRun r in tc.runs) {
        if (r.fillPaintId != null) {
          paintRefCount[r.fillPaintId!] =
              (paintRefCount[r.fillPaintId!] ?? 0) + 1;
        }
        if (r.strokePaintId != null) {
          paintRefCount[r.strokePaintId!] =
              (paintRefCount[r.strokePaintId!] ?? 0) + 1;
        }
        for (final int epid in r.extraFillPaintIds) {
          paintRefCount[epid] = (paintRefCount[epid] ?? 0) + 1;
        }
      }
    }

    for (int ci = 0; ci < doc.compositions.length; ci++) {
      final IrComposition comp = doc.compositions[ci];
      final Map<int, List<IrNode>> childrenByParent = _buildChildMap(comp);

      for (final IrNode node in comp.nodes) {
        if (node.opacity >= 0.9999 || node.opacity <= 0.0) continue;
        if (animatedOpacityNodes.contains((ci, node.id))) continue;
        if (node.blendMode != CodecBlendMode.srcOver ||
            node.effectIds.isNotEmpty ||
            node.masks.isNotEmpty ||
            node.matteMode != MatteMode.none) {
          continue;
        }

        // Case A: Leaf shape node with a single paint and no children -> fold opacity into paint
        final List<IrNode> kids = childrenByParent[node.id] ?? const <IrNode>[];
        if (node.kind == NodeKind.shape &&
            node.paintIds.length == 1 &&
            kids.isEmpty) {
          final int pid = node.paintIds.first;
          if (!animatedPaints.contains(pid)) {
            if ((paintRefCount[pid] ?? 0) > 1) {
              final IrPaint orig = doc.paints[pid];
              final int newPid = doc.paints.length;
              doc.paints.add(
                IrPaint(
                  style: orig.style,
                  color: orig.color,
                  opacity: orig.opacity * node.opacity,
                  blendMode: orig.blendMode,
                  shaderId: orig.shaderId,
                  strokeWidth: orig.strokeWidth,
                  strokeCap: orig.strokeCap,
                  strokeJoin: orig.strokeJoin,
                  miterLimit: orig.miterLimit,
                  dashArray: orig.dashArray == null
                      ? null
                      : List<double>.of(orig.dashArray!),
                  dashOffset: orig.dashOffset,
                ),
              );
              node.paintIds[0] = newPid;
              paintRefCount[pid] = paintRefCount[pid]! - 1;
              paintRefCount[newPid] = 1;
            } else {
              doc.paints[pid].opacity *= node.opacity;
            }
            node.opacity = 1.0;
            eliminated++;
          }
          continue;
        }

        // Case B: Group with exactly 1 child -> push opacity down if child has
        // compatible compositing (srcOver, no filters/mattes/masks) and is not
        // an ArtboardList host (which mounts dynamic runtime children).
        if (node.kind == NodeKind.group &&
            !artboardListHosts.contains((ci, node.id)) &&
            kids.length == 1) {
          final IrNode child = kids.first;
          if (!animatedOpacityNodes.contains((ci, child.id)) &&
              child.blendMode == CodecBlendMode.srcOver &&
              child.effectIds.isEmpty &&
              child.masks.isEmpty &&
              child.matteMode == MatteMode.none) {
            child.opacity *= node.opacity;
            node.opacity = 1.0;
            eliminated++;
          }
        }
      }
    }
    return eliminated;
  }

  // ---------------------------------------------------------------------------
  // Pass 4: Static Parametric Baking (Speed Mode)
  // ---------------------------------------------------------------------------
  void _runStaticParametricBaking(IrDocument doc) {
    final Set<int> animatedGeoms = <int>{
      ..._findAnimatedTargetIds(doc, TrackTargetKind.geometry),
      for (final IrDataBind db in doc.dataBindings)
        if (db.targetKind == DataBindTargetKind.layoutWidth) db.targetId,
      for (final IrLiveFlexNode lf in doc.liveFlexNodes)
        if (lf.rectGeometryId != kNoResourceId) lf.rectGeometryId,
    };
    for (int i = 0; i < doc.geometries.length; i++) {
      final IrGeometry g = doc.geometries[i];
      if (animatedGeoms.contains(i)) continue;
      if (g.kind == GeometryKind.rect) {
        if (g.params.length < 4 || g.params[2] <= 0.0 || g.params[3] <= 0.0) {
          continue;
        }
        doc.geometries[i] = bakeParametricToPath(g);
      } else if (g.kind == GeometryKind.ellipse) {
        if (g.params.length < 4 || g.params[2] <= 0.0 || g.params[3] <= 0.0) {
          continue;
        }
        doc.geometries[i] = bakeParametricToPath(g);
      } else if (g.kind == GeometryKind.polystar) {
        doc.geometries[i] = bakeParametricToPath(g);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Pass 5: Transform Flattening
  // ---------------------------------------------------------------------------
  int _runTransformFlattening(IrDocument doc) {
    int flattened = 0;
    final Set<int> skinnedGeoms = <int>{
      for (final IrGeometrySkin s in doc.skins) s.geometryId,
      for (final IrFollowPath fp in doc.followPaths) fp.pathGeometryId,
      for (final IrLiveFlexNode lf in doc.liveFlexNodes)
        if (lf.rectGeometryId != kNoResourceId) lf.rectGeometryId,
      for (final IrDataBind db in doc.dataBindings)
        if (db.targetKind == DataBindTargetKind.vmPathLength &&
            db.targetSubId != kNoResourceId)
          db.targetSubId,
    };
    final Set<(int, int)> skinnedNodes = <(int, int)>{
      for (final IrGeometrySkin s in doc.skins)
        (s.compositionIndex, s.shapeNodeIndex),
      for (final IrFollowPath fp in doc.followPaths) ...<(int, int)>[
        (fp.compositionIndex, fp.ownerNodeId),
        (fp.compositionIndex, fp.pathShapeNodeId),
      ],
      for (final IrLiveFlexNode lf in doc.liveFlexNodes) ...<(int, int)>[
        (lf.compositionIndex, lf.nodeId),
        if (lf.textNodeIndex >= 0) (lf.compositionIndex, lf.textNodeIndex),
      ],
    };
    final Set<(int, int)> animatedNodes = _findAnimatedNodes(doc);
    final Set<int> animatedGeoms = <int>{
      ..._findAnimatedTargetIds(doc, TrackTargetKind.geometry),
      ...skinnedGeoms,
    };
    final Set<(int, int)> listenerNodes = _findListenerNodes(doc);

    // Count geometry references (including masks and motion paths)
    final Map<int, int> geomRefCount = <int, int>{};
    for (final IrComposition comp in doc.compositions) {
      for (final IrNode n in comp.nodes) {
        for (final int gid in n.geometryIds) {
          geomRefCount[gid] = (geomRefCount[gid] ?? 0) + 1;
        }
        for (final IrMask m in n.masks) {
          geomRefCount[m.geometryId] = (geomRefCount[m.geometryId] ?? 0) + 1;
        }
        if (n.motionPathGeometryId != null) {
          geomRefCount[n.motionPathGeometryId!] =
              (geomRefCount[n.motionPathGeometryId!] ?? 0) + 1;
        }
      }
    }

    for (int ci = 0; ci < doc.compositions.length; ci++) {
      final IrComposition comp = doc.compositions[ci];
      final Map<int, List<IrNode>> children = _buildChildMap(comp);

      for (final IrNode node in comp.nodes) {
        if (node.kind != NodeKind.shape) continue;
        if (node.transform.isIdentity) continue;
        if (animatedNodes.contains((ci, node.id))) continue;
        if (skinnedNodes.contains((ci, node.id))) continue;
        if (listenerNodes.contains((ci, node.id))) continue;
        if ((children[node.id]?.isNotEmpty ?? false)) continue;
        if (node.masks.isNotEmpty ||
            node.effectIds.isNotEmpty ||
            node.skinBinding != null ||
            node.motionPathGeometryId != null) {
          continue;
        }
        // Do not bake transform if any paint uses a gradient shader (gradient
        // coordinates are in local shape space) or non-uniform stroke scaling.
        bool unsafePaint = false;
        for (final int pid in node.paintIds) {
          final IrPaint p = doc.paints[pid];
          if (p.shaderId != null) {
            unsafePaint = true;
            break;
          }
          if (p.style == CodecPaintStyle.stroke &&
              ((node.transform.scaleX - 1.0).abs() > 1e-4 ||
                  (node.transform.scaleY - 1.0).abs() > 1e-4 ||
                  node.transform.skew.abs() > 1e-4 ||
                  node.transform.affineMatrix != null)) {
            unsafePaint = true;
            break;
          }
        }
        if (unsafePaint) continue;

        bool allStaticUnshared = node.geometryIds.isNotEmpty;
        for (final int gid in node.geometryIds) {
          final IrGeometry g = doc.geometries[gid];
          if (g.kind != GeometryKind.staticPath ||
              animatedGeoms.contains(gid) ||
              (geomRefCount[gid] ?? 0) > 1) {
            allStaticUnshared = false;
            break;
          }
        }
        if (!allStaticUnshared) continue;

        final Affine2D mat = Affine2D.fromTransform(node.transform);
        for (final int gid in node.geometryIds) {
          mat.applyToCoordinates(doc.geometries[gid].coordinates);
        }
        node.transform = IrTransform();
        flattened++;
      }
    }
    return flattened;
  }

  // ---------------------------------------------------------------------------
  // Pass 6: Group Collapsing
  // ---------------------------------------------------------------------------
  void _runGroupCollapsing(IrDocument doc) {
    final Set<(int, int)> animatedNodes = _findAnimatedNodes(doc);
    final Set<(int, int)> listenerNodes = _findListenerNodes(doc);
    final Set<(int, int)> skinnedNodes = <(int, int)>{
      for (final IrGeometrySkin s in doc.skins) ...<(int, int)>[
        (s.compositionIndex, s.shapeNodeIndex),
        for (final int bId in s.tendonBoneNodeIndices)
          if (bId != kNoResourceId) (s.compositionIndex, bId),
      ],
      for (final IrFollowPath fp in doc.followPaths) ...<(int, int)>[
        (fp.compositionIndex, fp.ownerNodeId),
        (fp.compositionIndex, fp.pathShapeNodeId),
      ],
      for (final IrLiveFlexNode lf in doc.liveFlexNodes) ...<(int, int)>[
        (lf.compositionIndex, lf.nodeId),
        if (lf.textNodeIndex >= 0) (lf.compositionIndex, lf.textNodeIndex),
      ],
    };

    double minInPoint = doc.inPoint;
    for (final IrAnimation anim in doc.animations) {
      if (anim.inPoint < minInPoint) minInPoint = anim.inPoint;
    }

    for (int ci = 0; ci < doc.compositions.length; ci++) {
      final IrComposition comp = doc.compositions[ci];
      final Set<int> matteSources = <int>{};
      for (final IrNode n in comp.nodes) {
        if (n.matteSourceNodeId >= 0) matteSources.add(n.matteSourceNodeId);
      }

      final Set<int> soloParents = <int>{
        for (final IrNode n in comp.nodes)
          if (n.kind == NodeKind.solo) n.id,
      };
      final Set<int> collapsedIds = <int>{};
      for (final IrNode node in comp.nodes) {
        if (node.kind != NodeKind.group) continue;
        if (soloParents.contains(node.parentId)) continue;
        if (animatedNodes.contains((ci, node.id))) continue;
        if (skinnedNodes.contains((ci, node.id))) continue;
        if (listenerNodes.contains((ci, node.id))) continue;
        if (matteSources.contains(node.id) || node.isMatteSource) continue;
        if (!node.visible ||
            !node.transform.isIdentity ||
            (node.opacity - 1.0).abs() > 1e-4 ||
            node.blendMode != CodecBlendMode.srcOver ||
            node.masks.isNotEmpty ||
            node.effectIds.isNotEmpty ||
            node.matteMode != MatteMode.none ||
            node.motionPathGeometryId != null ||
            node.inFrame > minInPoint ||
            !node.outFrame.isInfinite) {
          continue;
        }

        // Re-parent direct children to this group's parent
        for (final IrNode other in comp.nodes) {
          if (other.parentId == node.id) {
            other.parentId = node.parentId;
          }
        }
        collapsedIds.add(node.id);
      }

      if (collapsedIds.isNotEmpty) {
        _compactCompositionNodes(doc, ci, collapsedIds);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Pass 7: Path Simplification
  // ---------------------------------------------------------------------------
  void _runPathSimplification(IrDocument doc, double tolerance) {
    final Set<int> protectedGeoms = <int>{
      ..._findAnimatedTargetIds(doc, TrackTargetKind.geometry),
      for (final IrGeometrySkin s in doc.skins) s.geometryId,
      for (final IrFollowPath fp in doc.followPaths) fp.pathGeometryId,
      for (final IrLiveFlexNode lf in doc.liveFlexNodes)
        if (lf.rectGeometryId != kNoResourceId) lf.rectGeometryId,
      for (final IrDataBind db in doc.dataBindings)
        if (db.targetKind == DataBindTargetKind.vmPathLength &&
            db.targetSubId != kNoResourceId)
          db.targetSubId,
    };
    final Set<int> roundOrSquareStrokedGeoms = <int>{};
    for (final IrComposition comp in doc.compositions) {
      for (final IrNode n in comp.nodes) {
        if (n.motionPathGeometryId != null) {
          protectedGeoms.add(n.motionPathGeometryId!);
        }
        bool hasDotCapStroke = false;
        for (final int pid in n.paintIds) {
          if (pid >= 0 && pid < doc.paints.length) {
            final IrPaint p = doc.paints[pid];
            if (p.style == CodecPaintStyle.stroke &&
                (p.strokeCap == CodecStrokeCap.round ||
                    p.strokeCap == CodecStrokeCap.square)) {
              hasDotCapStroke = true;
              break;
            }
          }
        }
        if (hasDotCapStroke) {
          roundOrSquareStrokedGeoms.addAll(n.geometryIds);
        }
      }
    }

    for (int i = 0; i < doc.geometries.length; i++) {
      final IrGeometry g = doc.geometries[i];
      if (g.kind != GeometryKind.staticPath || protectedGeoms.contains(i)) {
        continue;
      }
      if (g.verbs.isEmpty) continue;

      final bool preserveZeroLengthDots = roundOrSquareStrokedGeoms.contains(i);
      final List<int> newVerbs = <int>[];
      final List<double> newCoords = <double>[];
      final List<(double, double)> mergedDropped = <(double, double)>[];
      int ci = 0;
      double curX = 0.0, curY = 0.0;
      double subStartX = 0.0, subStartY = 0.0;
      bool hasPoint = false;

      for (int vi = 0; vi < g.verbs.length; vi++) {
        final int verb = g.verbs[vi];
        final int needed = PathVerb.coordinateCount(verb);
        if (ci + needed > g.coordinates.length) break;

        switch (verb) {
          case PathVerb.moveTo:
            final double x = g.coordinates[ci];
            final double y = g.coordinates[ci + 1];
            // Collapse consecutive duplicate moveTo
            if (newVerbs.isNotEmpty && newVerbs.last == PathVerb.moveTo) {
              newCoords[newCoords.length - 2] = x;
              newCoords[newCoords.length - 1] = y;
            } else {
              newVerbs.add(PathVerb.moveTo);
              newCoords.addAll(<double>[x, y]);
            }
            curX = x;
            curY = y;
            subStartX = x;
            subStartY = y;
            hasPoint = true;
            mergedDropped.clear();

          case PathVerb.lineTo:
            final double x = g.coordinates[ci];
            final double y = g.coordinates[ci + 1];
            final double dist = math.sqrt(
              (x - curX) * (x - curX) + (y - curY) * (y - curY),
            );
            final bool isRoundCapDot = preserveZeroLengthDots &&
                newVerbs.isNotEmpty &&
                newVerbs.last == PathVerb.moveTo;
            if (hasPoint &&
                !isRoundCapDot &&
                dist <= math.max(1e-4, tolerance * 0.25)) {
              // Drop zero-length micro-segment
              ci += needed;
              continue;
            }
            // Merge collinear consecutive lineTo segments using true
            // point-to-segment distance and verifying all previously dropped
            // vertices in this merged run to prevent cumulative drift and
            // preserve 180-degree needle spikes.
            if (tolerance >= 0.0 &&
                newVerbs.length >= 2 &&
                newVerbs.last == PathVerb.lineTo &&
                newCoords.length >= 4) {
              final double ax = newCoords[newCoords.length - 4];
              final double ay = newCoords[newCoords.length - 3];
              final double bx = newCoords[newCoords.length - 2];
              final double by = newCoords[newCoords.length - 1];
              final double mergeTol = math.max(1e-4, tolerance);
              bool canMerge =
                  _pointSegmentDistance(bx, by, ax, ay, x, y) <= mergeTol;
              if (canMerge) {
                for (final (double dx, double dy) in mergedDropped) {
                  if (_pointSegmentDistance(dx, dy, ax, ay, x, y) > mergeTol) {
                    canMerge = false;
                    break;
                  }
                }
              }
              if (canMerge) {
                mergedDropped.add((bx, by));
                newCoords[newCoords.length - 2] = x;
                newCoords[newCoords.length - 1] = y;
                curX = x;
                curY = y;
                ci += needed;
                continue;
              }
            }
            mergedDropped.clear();
            newVerbs.add(PathVerb.lineTo);
            newCoords.addAll(<double>[x, y]);
            curX = x;
            curY = y;

          case PathVerb.cubicTo:
            mergedDropped.clear();
            final double c1x = g.coordinates[ci];
            final double c1y = g.coordinates[ci + 1];
            final double c2x = g.coordinates[ci + 2];
            final double c2y = g.coordinates[ci + 3];
            final double x = g.coordinates[ci + 4];
            final double y = g.coordinates[ci + 5];
            // Demote degenerate straight cubic Bézier to lineTo (saves 4 floats!)
            // using point-to-segment distance so collinear overshoots/loops are
            // preserved.
            final double flatTol = math.max(1e-4, tolerance);
            if (hasPoint &&
                _pointSegmentDistance(c1x, c1y, curX, curY, x, y) <= flatTol &&
                _pointSegmentDistance(c2x, c2y, curX, curY, x, y) <= flatTol) {
              if ((x - curX).abs() > 1e-4 || (y - curY).abs() > 1e-4) {
                newVerbs.add(PathVerb.lineTo);
                newCoords.addAll(<double>[x, y]);
              }
            } else {
              newVerbs.add(PathVerb.cubicTo);
              newCoords.addAll(<double>[c1x, c1y, c2x, c2y, x, y]);
            }
            curX = x;
            curY = y;

          case PathVerb.quadTo:
            mergedDropped.clear();
            final double qx = g.coordinates[ci];
            final double qy = g.coordinates[ci + 1];
            final double x = g.coordinates[ci + 2];
            final double y = g.coordinates[ci + 3];
            final double flatTol = math.max(1e-4, tolerance);
            if (hasPoint &&
                _pointSegmentDistance(qx, qy, curX, curY, x, y) <= flatTol) {
              if ((x - curX).abs() > 1e-4 || (y - curY).abs() > 1e-4) {
                newVerbs.add(PathVerb.lineTo);
                newCoords.addAll(<double>[x, y]);
              }
            } else {
              newVerbs.add(PathVerb.quadTo);
              newCoords.addAll(<double>[qx, qy, x, y]);
            }
            curX = x;
            curY = y;

          case PathVerb.close:
            mergedDropped.clear();
            newVerbs.add(PathVerb.close);
            curX = subStartX;
            curY = subStartY;
        }
        ci += needed;
      }

      g.verbs = newVerbs;
      g.coordinates = newCoords;
    }
  }

  double _pointSegmentDistance(
    double px,
    double py,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {
    final double dx = x2 - x1;
    final double dy = y2 - y1;
    final double lenSq = dx * dx + dy * dy;
    if (lenSq < 1e-10) {
      return math.sqrt((px - x1) * (px - x1) + (py - y1) * (py - y1));
    }
    final double t =
        (((px - x1) * dx + (py - y1) * dy) / lenSq).clamp(0.0, 1.0);
    final double projX = x1 + t * dx;
    final double projY = y1 + t * dy;
    return math.sqrt((px - projX) * (px - projX) + (py - projY) * (py - projY));
  }

  // ---------------------------------------------------------------------------
  // Pass 8: Dead Code & Unused Resource Elimination
  // ---------------------------------------------------------------------------
  void _runDeadCodeElimination(IrDocument doc) {
    final Set<(int, int)> animatedNodes = _findAnimatedNodes(doc);
    final Set<(int, int)> listenerNodes = _findListenerNodes(doc);

    for (int ci = 0; ci < doc.compositions.length; ci++) {
      final IrComposition comp = doc.compositions[ci];
      final Set<int> matteSources = <int>{};
      for (final IrNode n in comp.nodes) {
        if (n.matteSourceNodeId >= 0) matteSources.add(n.matteSourceNodeId);
      }

      // Protect matte sources, skinned nodes/bones, live constraints, listeners,
      // data-bound nodes, their ancestors, and solo nodes from pruning.
      final Set<int> protected = <int>{...matteSources};
      for (final IrNode n in comp.nodes) {
        if (n.kind == NodeKind.bone) {
          protected.add(n.id);
        }
        if (n.skinBinding != null) {
          for (final int bId in n.skinBinding!.boneNodeIndices) {
            if (bId != kNoResourceId && bId >= 0) protected.add(bId);
          }
        }
      }
      for (final IrGeometrySkin s in doc.skins) {
        if (s.compositionIndex != ci) continue;
        if (s.shapeNodeIndex >= 0) protected.add(s.shapeNodeIndex);
        for (final int bId in s.tendonBoneNodeIndices) {
          if (bId != kNoResourceId && bId >= 0) protected.add(bId);
        }
      }
      for (final IrStateMachine sm in doc.stateMachines) {
        if (sm.compositionIndex != ci) continue;
        for (final IrStateMachineListener l in sm.listeners) {
          if (l.targetNodeId != kNoResourceId && l.targetNodeId >= 0) {
            protected.add(l.targetNodeId);
          }
          if (l.nestedPrecompNodeId != null && l.nestedPrecompNodeId! >= 0) {
            protected.add(l.nestedPrecompNodeId!);
          }
          if (l.alignTargetNodeId != null && l.alignTargetNodeId! >= 0) {
            protected.add(l.alignTargetNodeId!);
          }
        }
      }
      for (final IrLiveConstraint lc in doc.liveConstraints) {
        if (lc.compositionIndex != ci) continue;
        if (lc.ownerNodeId >= 0) protected.add(lc.ownerNodeId);
        if (lc.kind != LiveConstraintKind.joystickHandle) {
          if (lc.targetNodeId >= 0) protected.add(lc.targetNodeId);
          if (lc.secondaryNodeId != kNoResourceId && lc.secondaryNodeId >= 0) {
            protected.add(lc.secondaryNodeId);
          }
        }
      }
      for (final IrArtboardList al in doc.artboardLists) {
        if (al.compositionIndex == ci && al.hostNodeId >= 0) {
          protected.add(al.hostNodeId);
        }
      }
      for (final IrNestedStateMachine nsm in doc.nestedStateMachines) {
        if (nsm.compositionIndex == ci && nsm.precompNodeId >= 0) {
          protected.add(nsm.precompNodeId);
        }
      }
      for (final IrFollowPath fp in doc.followPaths) {
        if (fp.compositionIndex == ci) {
          if (fp.ownerNodeId >= 0) protected.add(fp.ownerNodeId);
          if (fp.pathShapeNodeId >= 0) protected.add(fp.pathShapeNodeId);
        }
      }
      for (final IrLiveFlexNode lf in doc.liveFlexNodes) {
        if (lf.compositionIndex == ci) {
          if (lf.nodeId >= 0) protected.add(lf.nodeId);
          if (lf.textNodeIndex >= 0) protected.add(lf.textNodeIndex);
        }
      }
      for (final IrDataBind db in doc.dataBindings) {
        if (db.compositionIndex != ci) continue;
        if (db.targetKind == DataBindTargetKind.nodeScaleX ||
            db.targetKind == DataBindTargetKind.nodeScaleY ||
            db.targetKind == DataBindTargetKind.nodePosX ||
            db.targetKind == DataBindTargetKind.nodePosY ||
            db.targetKind == DataBindTargetKind.nodeOpacity ||
            db.targetKind == DataBindTargetKind.nodeRotation) {
          protected.add(db.targetId);
        } else if ((db.targetKind == DataBindTargetKind.vmNodePosX ||
                db.targetKind == DataBindTargetKind.vmNodePosY) &&
            db.targetSubId != kNoResourceId &&
            db.targetSubId >= 0) {
          protected.add(db.targetSubId);
        }
      }
      for (final IrVmListenerAction va in doc.vmListenerActions) {
        if (va.triggerKind == VmActionTriggerKind.pointer &&
            va.stateMachineIndex < doc.stateMachines.length &&
            doc.stateMachines[va.stateMachineIndex].compositionIndex == ci &&
            va.targetNodeId != kNoResourceId) {
          protected.add(va.targetNodeId);
        }
      }
      bool addedProtected = true;
      while (addedProtected) {
        addedProtected = false;
        for (final IrNode node in comp.nodes) {
          if (node.kind == NodeKind.solo && protected.add(node.id)) {
            addedProtected = true;
          }
          if (protected.contains(node.id) &&
              node.parentId >= 0 &&
              !protected.contains(node.parentId)) {
            protected.add(node.parentId);
            addedProtected = true;
          }
        }
      }

      // Mark statically invisible / zero-opacity nodes (and their descendants)
      final Set<int> dead = <int>{};
      for (final IrNode node in comp.nodes) {
        if (animatedNodes.contains((ci, node.id)) ||
            listenerNodes.contains((ci, node.id)) ||
            protected.contains(node.id) ||
            (node.parentId >= 0 &&
                node.parentId < comp.nodes.length &&
                comp.nodes[node.parentId].kind == NodeKind.solo)) {
          continue;
        }
        if ((!node.visible || node.opacity <= 1e-4) &&
            node.kind != NodeKind.bone) {
          dead.add(node.id);
        }
      }
      // Propagate deadness to descendants
      bool changed = true;
      while (changed) {
        changed = false;
        for (final IrNode node in comp.nodes) {
          if (!dead.contains(node.id) &&
              node.parentId >= 0 &&
              dead.contains(node.parentId) &&
              !protected.contains(node.id)) {
            dead.add(node.id);
            changed = true;
          }
        }
      }

      if (dead.isNotEmpty) {
        _compactCompositionNodes(doc, ci, dead);
      }
    }

    // Tree-shake unused geometries, paints, shaders, effects
    _pruneUnusedResources(doc);
  }

  void _pruneUnusedResources(IrDocument doc) {
    final Set<int> usedGeoms = <int>{};
    final Set<int> usedPaints = <int>{};
    final Set<int> usedShaders = <int>{};
    final Set<int> usedEffects = <int>{};
    final Set<int> usedImages = <int>{};
    final Set<int> usedTextConfigs = <int>{};

    for (final IrGeometrySkin s in doc.skins) {
      usedGeoms.add(s.geometryId);
    }
    for (final IrFollowPath fp in doc.followPaths) {
      usedGeoms.add(fp.pathGeometryId);
    }
    for (final IrLiveFlexNode lf in doc.liveFlexNodes) {
      if (lf.rectGeometryId != kNoResourceId) {
        usedGeoms.add(lf.rectGeometryId);
      }
    }
    for (final IrDataBind db in doc.dataBindings) {
      if (db.targetKind == DataBindTargetKind.vmPathLength &&
          db.targetSubId != kNoResourceId) {
        usedGeoms.add(db.targetSubId);
      }
    }
    for (final IrComposition comp in doc.compositions) {
      for (final IrNode n in comp.nodes) {
        usedGeoms.addAll(n.geometryIds);
        usedPaints.addAll(n.paintIds);
        usedEffects.addAll(n.effectIds);
        if (n.imageId != null) usedImages.add(n.imageId!);
        if (n.motionPathGeometryId != null) {
          usedGeoms.add(n.motionPathGeometryId!);
        }
        for (final IrMask m in n.masks) {
          usedGeoms.add(m.geometryId);
        }
        if (n.textConfigId != null &&
            n.textConfigId! < doc.textConfigs.length) {
          usedTextConfigs.add(n.textConfigId!);
          final IrTextConfig tc = doc.textConfigs[n.textConfigId!];
          if (tc.fillPaintId != null) usedPaints.add(tc.fillPaintId!);
          if (tc.strokePaintId != null) usedPaints.add(tc.strokePaintId!);
          for (final IrTextRun r in tc.runs) {
            if (r.fillPaintId != null) usedPaints.add(r.fillPaintId!);
            if (r.strokePaintId != null) usedPaints.add(r.strokePaintId!);
            usedPaints.addAll(r.extraFillPaintIds);
          }
        }
      }
    }
    for (final int pid in usedPaints) {
      if (pid < doc.paints.length && doc.paints[pid].shaderId != null) {
        usedShaders.add(doc.paints[pid].shaderId!);
      }
    }

    // Remap geometries
    if (usedGeoms.length < doc.geometries.length) {
      final Map<int, int> map = <int, int>{};
      final List<IrGeometry> kept = <IrGeometry>[];
      for (int i = 0; i < doc.geometries.length; i++) {
        if (usedGeoms.contains(i)) {
          map[i] = kept.length;
          kept.add(doc.geometries[i]);
        }
      }
      doc.geometries
        ..clear()
        ..addAll(kept);
      _remapGeometryIds(doc, map);
    }

    // Remap paints
    if (usedPaints.length < doc.paints.length) {
      final Map<int, int> map = <int, int>{};
      final List<IrPaint> kept = <IrPaint>[];
      for (int i = 0; i < doc.paints.length; i++) {
        if (usedPaints.contains(i)) {
          map[i] = kept.length;
          kept.add(doc.paints[i]);
        }
      }
      doc.paints
        ..clear()
        ..addAll(kept);
      _remapPaintIds(doc, map);
    }

    // Remap shaders
    if (usedShaders.length < doc.shaders.length) {
      final Map<int, int> map = <int, int>{};
      final List<IrShader> kept = <IrShader>[];
      for (int i = 0; i < doc.shaders.length; i++) {
        if (usedShaders.contains(i)) {
          map[i] = kept.length;
          kept.add(doc.shaders[i]);
        }
      }
      doc.shaders
        ..clear()
        ..addAll(kept);
      for (final IrPaint p in doc.paints) {
        if (p.shaderId != null) p.shaderId = map[p.shaderId!];
      }
      for (final IrAnimation a in doc.animations) {
        a.tracks.removeWhere((IrTrack t) {
          if (t.targetKind != TrackTargetKind.shader) return false;
          final int? mapped = map[t.targetId];
          if (mapped == null) return true;
          t.targetId = mapped;
          return false;
        });
      }
      doc.dataBindings.removeWhere((IrDataBind db) {
        if (db.targetKind != DataBindTargetKind.shaderGradStartX &&
            db.targetKind != DataBindTargetKind.shaderGradStartY &&
            db.targetKind != DataBindTargetKind.shaderGradEndX &&
            db.targetKind != DataBindTargetKind.shaderGradEndY &&
            db.targetKind != DataBindTargetKind.gradientStopColor &&
            db.targetKind != DataBindTargetKind.gradientStopPos) {
          return false;
        }
        final int? mapped = map[db.targetId];
        if (mapped == null) return true;
        db.targetId = mapped;
        return false;
      });
    }

    // Remap effects
    if (usedEffects.length < doc.effects.length) {
      final Map<int, int> map = <int, int>{};
      final List<IrEffect> kept = <IrEffect>[];
      for (int i = 0; i < doc.effects.length; i++) {
        if (usedEffects.contains(i)) {
          map[i] = kept.length;
          kept.add(doc.effects[i]);
        }
      }
      doc.effects
        ..clear()
        ..addAll(kept);
      for (final IrComposition c in doc.compositions) {
        for (final IrNode n in c.nodes) {
          n.effectIds.replaceRange(
            0,
            n.effectIds.length,
            n.effectIds.map((int id) => map[id]!).toList(),
          );
        }
      }
      for (final IrAnimation a in doc.animations) {
        a.tracks.removeWhere((IrTrack t) {
          if (t.targetKind != TrackTargetKind.effect) return false;
          final int? mapped = map[t.targetId];
          if (mapped == null) return true;
          t.targetId = mapped;
          return false;
        });
      }
    }

    // Remap embedded images (drops unreferenced images, e.g. from pruned artboards)
    if (usedImages.length < doc.images.length) {
      final Map<int, int> map = <int, int>{};
      final List<IrImageAsset> kept = <IrImageAsset>[];
      for (int i = 0; i < doc.images.length; i++) {
        if (usedImages.contains(i)) {
          map[i] = kept.length;
          kept.add(doc.images[i]);
        }
      }
      doc.images
        ..clear()
        ..addAll(kept);
      for (final IrComposition c in doc.compositions) {
        for (final IrNode n in c.nodes) {
          if (n.imageId != null) {
            n.imageId = map[n.imageId!];
          }
        }
      }
    }

    // Remap textConfigs (drops orphaned IrTextConfig entries from pruned text nodes)
    if (usedTextConfigs.length < doc.textConfigs.length) {
      final Map<int, int> map = <int, int>{};
      final List<IrTextConfig> kept = <IrTextConfig>[];
      for (int i = 0; i < doc.textConfigs.length; i++) {
        if (usedTextConfigs.contains(i)) {
          map[i] = kept.length;
          kept.add(doc.textConfigs[i]);
        }
      }
      doc.textConfigs
        ..clear()
        ..addAll(kept);
      for (final IrComposition c in doc.compositions) {
        for (final IrNode n in c.nodes) {
          if (n.textConfigId != null) {
            n.textConfigId = map[n.textConfigId!];
          }
        }
      }
      for (final IrAnimation a in doc.animations) {
        a.tracks.removeWhere((IrTrack t) {
          if (t.targetKind != TrackTargetKind.textRun) return false;
          final int oldTcId = t.targetId >> 6;
          final int runIdx = t.targetId & 0x3F;
          final int? newTcId = map[oldTcId];
          if (newTcId == null) return true;
          t.targetId = (newTcId << 6) | runIdx;
          return false;
        });
      }
      doc.dataBindings.removeWhere((IrDataBind db) {
        if (db.targetKind != DataBindTargetKind.textRun) return false;
        final int? newTcId = map[db.targetId];
        if (newTcId == null) return true;
        db.targetId = newTcId;
        return false;
      });
    }
  }

  // ---------------------------------------------------------------------------
  // Pass 9: Resource Deduplication (Content-Hash Interning)
  // ---------------------------------------------------------------------------
  void _runResourceDeduplication(IrDocument doc) {
    final Set<int> animatedGeoms = <int>{
      ..._findAnimatedTargetIds(doc, TrackTargetKind.geometry),
      for (final IrGeometrySkin s in doc.skins) s.geometryId,
      for (final IrFollowPath fp in doc.followPaths) fp.pathGeometryId,
      for (final IrLiveFlexNode lf in doc.liveFlexNodes)
        if (lf.rectGeometryId != kNoResourceId) lf.rectGeometryId,
      for (final IrDataBind db in doc.dataBindings)
        if (db.targetKind == DataBindTargetKind.layoutWidth)
          db.targetId
        else if (db.targetKind == DataBindTargetKind.vmPathLength &&
            db.targetSubId != kNoResourceId)
          db.targetSubId,
    };
    final Set<int> animatedPaints = <int>{
      ..._findAnimatedTargetIds(doc, TrackTargetKind.paint),
      for (final IrDataBind db in doc.dataBindings)
        if (db.targetKind == DataBindTargetKind.paintColor) db.targetId,
    };

    // Deduplicate static un-animated paints
    final Map<String, int> paintSigToId = <String, int>{};
    final Map<int, int> paintMap = <int, int>{};
    final List<IrPaint> uniquePaints = <IrPaint>[];
    for (int i = 0; i < doc.paints.length; i++) {
      final IrPaint p = doc.paints[i];
      if (animatedPaints.contains(i)) {
        paintMap[i] = uniquePaints.length;
        uniquePaints.add(p);
        continue;
      }
      final String sig =
          '${p.style.index}|${p.color}|${p.opacity.toStringAsFixed(4)}|'
          '${p.blendMode.index}|${p.shaderId}|${p.strokeWidth.toStringAsFixed(3)}|'
          '${p.strokeCap.index}|${p.strokeJoin.index}|${p.miterLimit.toStringAsFixed(2)}|'
          '${p.dashArray?.join(',')}|${p.dashOffset.toStringAsFixed(3)}';
      final int? existing = paintSigToId[sig];
      if (existing != null) {
        paintMap[i] = existing;
      } else {
        final int newId = uniquePaints.length;
        paintSigToId[sig] = newId;
        paintMap[i] = newId;
        uniquePaints.add(p);
      }
    }
    if (uniquePaints.length < doc.paints.length) {
      doc.paints
        ..clear()
        ..addAll(uniquePaints);
      _remapPaintIds(doc, paintMap);
    }

    // Deduplicate static un-animated geometries
    final Map<String, int> geomSigToId = <String, int>{};
    final Map<int, int> geomMap = <int, int>{};
    final List<IrGeometry> uniqueGeoms = <IrGeometry>[];
    for (int i = 0; i < doc.geometries.length; i++) {
      final IrGeometry g = doc.geometries[i];
      if (animatedGeoms.contains(i) ||
          g.kind == GeometryKind.morphPath ||
          g.kind == GeometryKind.uvMesh) {
        geomMap[i] = uniqueGeoms.length;
        uniqueGeoms.add(g);
        continue;
      }
      final String sig =
          '${g.kind.index}|${g.fillRule.index}|${g.verbs.join(',')}|'
          '${g.coordinates.map((double v) => v.toStringAsFixed(3)).join(',')}|'
          '${g.params.map((double v) => v.toStringAsFixed(3)).join(',')}';
      final int? existing = geomSigToId[sig];
      if (existing != null) {
        geomMap[i] = existing;
      } else {
        final int newId = uniqueGeoms.length;
        geomSigToId[sig] = newId;
        geomMap[i] = newId;
        uniqueGeoms.add(g);
      }
    }
    if (uniqueGeoms.length < doc.geometries.length) {
      doc.geometries
        ..clear()
        ..addAll(uniqueGeoms);
      _remapGeometryIds(doc, geomMap);
    }
  }

  // ---------------------------------------------------------------------------
  // Pass 9b: VANIM Static Same-Paint Sibling Path Coalescing
  // ---------------------------------------------------------------------------
  int _runStaticSiblingCoalescing(IrDocument doc) {
    int coalesced = 0;
    final Set<(int, int)> animatedNodes = _findAnimatedNodes(doc);
    final Set<int> animatedGeoms = <int>{
      ..._findAnimatedTargetIds(doc, TrackTargetKind.geometry),
      for (final IrGeometrySkin s in doc.skins) s.geometryId,
      for (final IrFollowPath fp in doc.followPaths) fp.pathGeometryId,
      for (final IrLiveFlexNode lf in doc.liveFlexNodes)
        if (lf.rectGeometryId != kNoResourceId) lf.rectGeometryId,
      for (final IrDataBind db in doc.dataBindings)
        if (db.targetKind == DataBindTargetKind.layoutWidth)
          db.targetId
        else if (db.targetKind == DataBindTargetKind.vmPathLength &&
            db.targetSubId != kNoResourceId)
          db.targetSubId,
    };
    final Set<int> animatedPaints = <int>{
      ..._findAnimatedTargetIds(doc, TrackTargetKind.paint),
      for (final IrDataBind db in doc.dataBindings)
        if (db.targetKind == DataBindTargetKind.paintColor) db.targetId,
    };
    final Set<(int, int)> listenerNodes = _findListenerNodes(doc);
    final Set<(int, int)> skinnedNodes = <(int, int)>{
      for (final IrGeometrySkin s in doc.skins) ...<(int, int)>[
        (s.compositionIndex, s.shapeNodeIndex),
        for (final int bId in s.tendonBoneNodeIndices)
          if (bId != kNoResourceId) (s.compositionIndex, bId),
      ],
    };

    for (int ci = 0; ci < doc.compositions.length; ci++) {
      final IrComposition comp = doc.compositions[ci];
      final Map<int, IrNode> byId = <int, IrNode>{
        for (final IrNode n in comp.nodes) n.id: n,
      };
      final Map<int, List<IrNode>> children = _buildChildMap(comp);

      for (final MapEntry<int, List<IrNode>> entry in children.entries) {
        final int parentId = entry.key;
        if (parentId >= 0 && byId[parentId]?.kind == NodeKind.solo) continue;
        final List<IrNode> siblings = entry.value;
        if (siblings.length < 2) continue;

        /// Resolves either a leaf static `NodeKind.shape` or a single-child
        /// static `NodeKind.group` wrapping a leaf `NodeKind.shape` (the common
        /// Lottie layer -> shape structure), returning `(leaf, composedMatrix, wrappers, effIn, effOut)`.
        (
          IrNode leaf,
          Affine2D mat,
          List<IrNode> wrappers,
          double effIn,
          double effOut
        )? resolveStaticLeaf(
          IrNode root,
        ) {
          IrNode cur = root;
          Affine2D acc = Affine2D.identity;
          double effIn = double.negativeInfinity;
          double effOut = double.infinity;
          final List<IrNode> wrappers = <IrNode>[];
          while (true) {
            if (!cur.visible) return null;
            if (animatedNodes.contains((ci, cur.id))) return null;
            if (listenerNodes.contains((ci, cur.id))) return null;
            if (skinnedNodes.contains((ci, cur.id))) return null;
            if (cur.masks.isNotEmpty ||
                cur.effectIds.isNotEmpty ||
                cur.matteMode != MatteMode.none ||
                cur.isMatteSource ||
                cur.blendMode != CodecBlendMode.srcOver ||
                cur.skinBinding != null ||
                cur.motionPathGeometryId != null) {
              return null;
            }
            if ((cur.opacity - 1.0).abs() > 1e-4) return null;
            if (cur.inFrame > effIn) effIn = cur.inFrame;
            if (cur.outFrame < effOut) effOut = cur.outFrame;
            if (!cur.transform.isIdentity) {
              acc = acc.multiply(Affine2D.fromTransform(cur.transform));
            }
            final List<IrNode> kids = children[cur.id] ?? const <IrNode>[];
            if (cur.kind == NodeKind.group && kids.length == 1) {
              wrappers.add(cur);
              cur = kids.first;
              continue;
            }
            if (cur.kind != NodeKind.shape || kids.isNotEmpty) return null;
            if (cur.paintIds.length != 1 || cur.geometryIds.length != 1) {
              return null;
            }
            final int pid = cur.paintIds.first;
            final int gid = cur.geometryIds.first;
            if (pid >= doc.paints.length || gid >= doc.geometries.length) {
              return null;
            }
            if (animatedPaints.contains(pid) || animatedGeoms.contains(gid)) {
              return null;
            }
            final IrPaint p = doc.paints[pid];
            if (p.shaderId != null) return null;
            if (p.style == CodecPaintStyle.stroke) {
              // Avoid non-uniform scale or skew on stroked paths.
              final double sx = math.sqrt(acc.a * acc.a + acc.b * acc.b);
              final double sy = math.sqrt(acc.c * acc.c + acc.d * acc.d);
              final double dot = acc.a * acc.c + acc.b * acc.d;
              if ((sx - 1.0).abs() > 1e-3 ||
                  (sy - 1.0).abs() > 1e-3 ||
                  dot.abs() > 1e-3) {
                return null;
              }
            }
            final IrGeometry geom = doc.geometries[gid];
            if (geom.kind == GeometryKind.morphPath ||
                geom.kind == GeometryKind.uvMesh) {
              return null;
            }
            if ((geom.kind == GeometryKind.rect ||
                    geom.kind == GeometryKind.ellipse) &&
                (geom.params.length < 4 ||
                    geom.params[2] <= 0.0 ||
                    geom.params[3] <= 0.0)) {
              return null;
            }
            return (cur, acc, wrappers, effIn, effOut);
          }
        }

        (List<int>, List<double>, (double, double, double, double))?
            bakeInParent(
          IrNode leaf,
          Affine2D mat,
        ) {
          final IrGeometry raw = doc.geometries[leaf.geometryIds.first];
          final IrGeometry pathG = raw.kind == GeometryKind.staticPath
              ? IrGeometry(
                  kind: GeometryKind.staticPath,
                  fillRule: raw.fillRule,
                  verbs: List<int>.of(raw.verbs),
                  coordinates: List<double>.of(raw.coordinates),
                )
              : bakeParametricToPath(raw);
          if (pathG.verbs.isEmpty) return null;
          mat.applyToCoordinates(pathG.coordinates);
          double minX = double.infinity, minY = double.infinity;
          double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
          for (int k = 0; k + 1 < pathG.coordinates.length; k += 2) {
            final double x = pathG.coordinates[k];
            final double y = pathG.coordinates[k + 1];
            if (x < minX) minX = x;
            if (y < minY) minY = y;
            if (x > maxX) maxX = x;
            if (y > maxY) maxY = y;
          }
          final IrPaint p = doc.paints[leaf.paintIds.first];
          final double pad = p.style == CodecPaintStyle.stroke
              ? p.strokeWidth * 0.6 + 1.0
              : 0.5;
          return (
            pathG.verbs,
            pathG.coordinates,
            (minX - pad, minY - pad, maxX + pad, maxY + pad),
          );
        }

        bool boxesOverlap(
          (double, double, double, double) a,
          (double, double, double, double) b,
        ) =>
            a.$1 < b.$3 && a.$3 > b.$1 && a.$2 < b.$4 && a.$4 > b.$2;

        bool framesMatch(double a, double b) =>
            (a.isInfinite && b.isInfinite && a.sign == b.sign) ||
            (a - b).abs() <= 1e-4;

        int i = 0;
        while (i < siblings.length) {
          final (IrNode, Affine2D, List<IrNode>, double, double)? firstRes =
              resolveStaticLeaf(siblings[i]);
          if (firstRes == null) {
            i++;
            continue;
          }
          final IrNode firstLeaf = firstRes.$1;
          final int pid = firstLeaf.paintIds.first;
          final PathFillRule rule =
              doc.geometries[firstLeaf.geometryIds.first].fillRule;
          final double firstIn = firstRes.$4;
          final double firstOut = firstRes.$5;
          final (
            List<int>,
            List<double>,
            (double, double, double, double)
          )? firstBaked = bakeInParent(firstLeaf, firstRes.$2);
          if (firstBaked == null) {
            i++;
            continue;
          }

          final List<(IrNode, List<IrNode>)> run = <(IrNode, List<IrNode>)>[
            (firstLeaf, firstRes.$3),
          ];
          final List<int> mergedVerbs = List<int>.of(firstBaked.$1);
          final List<double> mergedCoords = List<double>.of(firstBaked.$2);
          final List<(double, double, double, double)> boxes =
              <(double, double, double, double)>[firstBaked.$3];

          int j = i + 1;
          while (j < siblings.length) {
            final (IrNode, Affine2D, List<IrNode>, double, double)? candRes =
                resolveStaticLeaf(siblings[j]);
            if (candRes == null) break;
            final IrNode candLeaf = candRes.$1;
            if (candLeaf.paintIds.first != pid ||
                doc.geometries[candLeaf.geometryIds.first].fillRule != rule ||
                !framesMatch(candRes.$4, firstIn) ||
                !framesMatch(candRes.$5, firstOut)) {
              break;
            }
            final (
              List<int>,
              List<double>,
              (double, double, double, double)
            )? candBaked = bakeInParent(candLeaf, candRes.$2);
            if (candBaked == null) break;
            // Require disjoint bounding boxes so winding/alpha semantics are
            // 100% invariant to merging into a single compound Path.
            bool overlaps = false;
            for (final (double, double, double, double) b in boxes) {
              if (boxesOverlap(b, candBaked.$3)) {
                overlaps = true;
                break;
              }
            }
            if (overlaps) break;
            run.add((candLeaf, candRes.$3));
            mergedVerbs.addAll(candBaked.$1);
            mergedCoords.addAll(candBaked.$2);
            boxes.add(candBaked.$3);
            j++;
          }

          if (run.length >= 2) {
            final int newGid = doc.geometries.length;
            doc.geometries.add(
              IrGeometry(
                kind: GeometryKind.staticPath,
                fillRule: rule,
                verbs: mergedVerbs,
                coordinates: mergedCoords,
              ),
            );
            firstLeaf.geometryIds
              ..clear()
              ..add(newGid);
            firstLeaf.transform = IrTransform();
            firstLeaf.inFrame = firstIn;
            firstLeaf.outFrame = firstOut;
            for (final IrNode w in firstRes.$3) {
              w.transform = IrTransform();
              w.inFrame = 0.0;
              w.outFrame = double.infinity;
            }
            for (int r = 1; r < run.length; r++) {
              final (IrNode leaf, List<IrNode> wraps) = run[r];
              leaf.visible = false;
              leaf.geometryIds.clear();
              leaf.paintIds.clear();
              for (final IrNode w in wraps) {
                w.visible = false;
              }
              coalesced++;
            }
          }
          i = j;
        }
      }
    }
    return coalesced;
  }

  // ---------------------------------------------------------------------------
  // Pass 10: Static Subtree Analysis
  // ---------------------------------------------------------------------------
  int _runStaticSubtreeAnalysis(IrDocument doc) {
    final Set<(int, int)> animatedNodes = <(int, int)>{
      ..._findAnimatedNodes(doc),
      ..._findListenerNodes(doc),
    };
    final Set<int> animatedGeoms = <int>{
      ..._findAnimatedTargetIds(doc, TrackTargetKind.geometry),
      for (final IrGeometrySkin s in doc.skins) s.geometryId,
      for (final IrFollowPath fp in doc.followPaths) fp.pathGeometryId,
      for (final IrLiveFlexNode lf in doc.liveFlexNodes)
        if (lf.rectGeometryId != kNoResourceId) lf.rectGeometryId,
      for (final IrDataBind db in doc.dataBindings)
        if (db.targetKind == DataBindTargetKind.layoutWidth)
          db.targetId
        else if (db.targetKind == DataBindTargetKind.vmPathLength &&
            db.targetSubId != kNoResourceId)
          db.targetSubId,
    };
    final Set<int> animatedPaints = <int>{
      ..._findAnimatedTargetIds(doc, TrackTargetKind.paint),
      for (final IrDataBind db in doc.dataBindings)
        if (db.targetKind == DataBindTargetKind.paintColor) db.targetId,
    };
    final Set<int> animatedShaders = <int>{
      ..._findAnimatedTargetIds(doc, TrackTargetKind.shader),
      for (final IrDataBind db in doc.dataBindings)
        if (db.targetKind == DataBindTargetKind.shaderGradStartY) db.targetId,
    };
    final Set<int> animatedEffects =
        _findAnimatedTargetIds(doc, TrackTargetKind.effect);
    final Set<int> animatedTextConfigs = <int>{
      for (final IrDataBind db in doc.dataBindings)
        if (db.targetKind == DataBindTargetKind.textRun) db.targetId,
      for (final IrAnimation anim in doc.animations)
        for (final IrTrack t in anim.tracks)
          if (t.targetKind == TrackTargetKind.textRun) t.targetId >> 6,
    };

    double minIn = doc.inPoint;
    double maxOut = doc.outPoint;
    for (final IrAnimation anim in doc.animations) {
      if (anim.inPoint < minIn) minIn = anim.inPoint;
      if (anim.outPoint > maxOut) maxOut = anim.outPoint;
    }

    int taggedCount = 0;

    for (int ci = 0; ci < doc.compositions.length; ci++) {
      final IrComposition comp = doc.compositions[ci];
      final Map<int, List<IrNode>> childMap = _buildChildMap(comp);
      final Map<int, bool> memo = <int, bool>{};

      bool isNodeStatic(IrNode n) {
        final bool? cached = memo[n.id];
        if (cached != null) return cached;

        bool staticOk = !animatedNodes.contains((ci, n.id)) &&
            n.inFrame <= minIn &&
            n.outFrame >= maxOut &&
            n.kind != NodeKind.bone &&
            n.kind != NodeKind.precomp &&
            n.kind != NodeKind.solo &&
            n.skinBinding == null &&
            n.matteMode == MatteMode.none &&
            n.masks.isEmpty;

        if (staticOk && n.kind == NodeKind.text) {
          if (doc.fonts.isNotEmpty ||
              (n.textConfigId != null &&
                  animatedTextConfigs.contains(n.textConfigId))) {
            staticOk = false;
          }
        }

        if (staticOk) {
          for (final int gid in n.geometryIds) {
            if (animatedGeoms.contains(gid) ||
                doc.geometries[gid].kind == GeometryKind.morphPath) {
              staticOk = false;
              break;
            }
          }
        }
        if (staticOk) {
          for (final int pid in n.paintIds) {
            if (animatedPaints.contains(pid)) {
              staticOk = false;
              break;
            }
            final int? sid = doc.paints[pid].shaderId;
            if (sid != null && animatedShaders.contains(sid)) {
              staticOk = false;
              break;
            }
          }
        }
        if (staticOk) {
          for (final int fxId in n.effectIds) {
            if (animatedEffects.contains(fxId)) {
              staticOk = false;
              break;
            }
          }
        }
        if (staticOk) {
          for (final IrNode child in childMap[n.id] ?? const <IrNode>[]) {
            if (!isNodeStatic(child)) {
              staticOk = false;
              break;
            }
          }
        }

        memo[n.id] = staticOk;
        return staticOk;
      }

      (int shapes, int verbs) subtreeComplexity(IrNode n) {
        int s = n.kind == NodeKind.shape ? 1 : 0;
        int v = 0;
        for (final int gid in n.geometryIds) {
          if (gid < doc.geometries.length) {
            final IrGeometry g = doc.geometries[gid];
            v += switch (g.kind) {
              GeometryKind.staticPath => g.verbs.length,
              GeometryKind.polystar => g.params.length >= 2
                  ? ((g.params[0] > 0.5 ? 2 : 1) *
                          g.params[1].round().clamp(3, 128) +
                      1)
                  : 10,
              _ => 8,
            };
          }
        }
        for (final IrNode child in childMap[n.id] ?? const <IrNode>[]) {
          final (int cs, int cv) = subtreeComplexity(child);
          s += cs;
          v += cv;
        }
        return (s, v);
      }

      for (final IrNode n in comp.nodes) {
        final bool isStatic = isNodeStatic(n);
        // Only tag maximal static subtrees (avoid redundant nested picture caches)
        final bool parentAlsoStatic = n.parentId >= 0 &&
            n.parentId < comp.nodes.length &&
            isNodeStatic(comp.nodes[n.parentId]);
        bool worthCaching = false;
        if (isStatic && !parentAlsoStatic && n.kind == NodeKind.group) {
          // Cost-gate ui.Picture caching: single-leaf shapes already have their
          // ui.Path pre-cached in CompiledAnimation.staticPaths (and combined
          // multi-geometry paths cached in AnimationRenderer), so wrapping a
          // bare shape leaf in drawPicture adds Impeller DisplayList replay
          // overhead on mobile GPUs without saving draw calls. Only cache
          // static group subtrees with multiple shapes or complex geometry.
          final (int shapes, int verbs) = subtreeComplexity(n);
          worthCaching = shapes >= 2 || verbs >= 12;
        }
        n.isStaticSubtree = worthCaching;
        if (n.isStaticSubtree) taggedCount++;
      }
    }

    return taggedCount;
  }

  // ---------------------------------------------------------------------------
  // Pass 0 & Pass 11: Stable Keyframe & Track Timeline Sorting
  // ---------------------------------------------------------------------------
  void _runKeyframeSorting(IrDocument doc) {
    for (final IrAnimation anim in doc.animations) {
      for (final IrTrack track in anim.tracks) {
        if (track.keyframes.length > 1) {
          _stableSort<IrKeyframe>(
            track.keyframes,
            (IrKeyframe a, IrKeyframe b) => a.frame.compareTo(b.frame),
          );
        }
      }
    }
  }

  void _runTrackSorting(IrDocument doc) {
    for (final IrAnimation anim in doc.animations) {
      for (final IrTrack track in anim.tracks) {
        if (track.keyframes.length > 1) {
          _stableSort<IrKeyframe>(
            track.keyframes,
            (IrKeyframe a, IrKeyframe b) => a.frame.compareTo(b.frame),
          );
        }
      }
      if (anim.tracks.length > 1) {
        _stableSort<IrTrack>(anim.tracks, (IrTrack a, IrTrack b) {
          final int kCmp = a.targetKind.index.compareTo(b.targetKind.index);
          if (kCmp != 0) return kCmp;
          final int cCmp = a.compositionIndex.compareTo(b.compositionIndex);
          if (cCmp != 0) return cCmp;
          final int idCmp = a.targetId.compareTo(b.targetId);
          if (idCmp != 0) return idCmp;
          return a.property.index.compareTo(b.property.index);
        });
      }
    }
  }

  /// Explicit in-place stable merge sort so lists with > 32 items never reorder
  /// equal keys (Dart's `List.sort` switches to unstable Dual-Pivot Quicksort).
  static void _stableSort<T>(
    List<T> list,
    int Function(T a, T b) compare,
  ) {
    final int n = list.length;
    if (n <= 1) return;
    final List<T> aux = List<T>.of(list, growable: false);

    void mergeSort(int left, int right) {
      if (right - left <= 1) return;
      final int mid = left + ((right - left) >> 1);
      mergeSort(left, mid);
      mergeSort(mid, right);
      if (compare(list[mid - 1], list[mid]) <= 0) return;

      int i = left;
      int j = mid;
      int k = left;
      while (i < mid && j < right) {
        if (compare(list[i], list[j]) <= 0) {
          aux[k++] = list[i++];
        } else {
          aux[k++] = list[j++];
        }
      }
      while (i < mid) {
        aux[k++] = list[i++];
      }
      while (j < right) {
        aux[k++] = list[j++];
      }
      for (int p = left; p < right; p++) {
        list[p] = aux[p];
      }
    }

    mergeSort(0, n);
  }

  // ---------------------------------------------------------------------------
  // Helper Utilities
  // ---------------------------------------------------------------------------
  void _compactCompositionNodes(
    IrDocument doc,
    int compIdx,
    Set<int> removedIds,
  ) {
    final IrComposition comp = doc.compositions[compIdx];
    final Map<int, int> idMap = <int, int>{};
    final List<IrNode> kept = <IrNode>[];
    for (final IrNode n in comp.nodes) {
      if (!removedIds.contains(n.id)) {
        idMap[n.id] = kept.length;
        kept.add(n);
      }
    }
    for (int i = 0; i < kept.length; i++) {
      final IrNode n = kept[i];
      n.id = i;
      n.parentId = n.parentId >= 0 ? (idMap[n.parentId] ?? -1) : -1;
      n.matteSourceNodeId =
          n.matteSourceNodeId >= 0 ? (idMap[n.matteSourceNodeId] ?? -1) : -1;
      if (n.skinBinding != null) {
        final SkinBindingData skin = n.skinBinding!;
        for (int b = 0; b < skin.boneNodeIndices.length; b++) {
          final int orig = skin.boneNodeIndices[b];
          if (orig != kNoResourceId) {
            skin.boneNodeIndices[b] = idMap[orig] ?? kNoResourceId;
          }
        }
      }
    }
    comp.nodes
      ..clear()
      ..addAll(kept);

    // Remap node & nestedInput tracks
    for (final IrAnimation anim in doc.animations) {
      anim.tracks.removeWhere((IrTrack t) {
        if (t.compositionIndex != compIdx) return false;
        if (t.targetKind == TrackTargetKind.node) {
          final int? newId = idMap[t.targetId];
          if (newId == null) return true;
          t.targetId = newId;
          return false;
        }
        if (t.targetKind == TrackTargetKind.nestedInput) {
          final int oldPrecomp = t.targetId >> 6;
          final int inpIdx = t.targetId & 0x3F;
          final int? newPrecomp = idMap[oldPrecomp];
          if (newPrecomp == null) return true;
          t.targetId = (newPrecomp << 6) | inpIdx;
          return false;
        }
        return false;
      });
    }
    // Remap state machine listeners (preserving artboard-wide kNoResourceId targets)
    for (final IrStateMachine sm in doc.stateMachines) {
      if (sm.compositionIndex != compIdx) continue;
      sm.listeners.removeWhere((IrStateMachineListener l) {
        if (l.targetNodeId != kNoResourceId) {
          final int? newId = idMap[l.targetNodeId];
          if (newId == null) return true;
          l.targetNodeId = newId;
        }
        if (l.nestedPrecompNodeId != null) {
          final int? newNested = idMap[l.nestedPrecompNodeId!];
          if (newNested == null) return true;
          l.nestedPrecompNodeId = newNested;
        }
        if (l.alignTargetNodeId != null) {
          final int? newAlign = idMap[l.alignTargetNodeId!];
          if (newAlign == null) return true;
          l.alignTargetNodeId = newAlign;
        }
        return false;
      });
    }
    // Remap geometry skins
    doc.skins.removeWhere((IrGeometrySkin s) {
      if (s.compositionIndex != compIdx) return false;
      final int? newShape = idMap[s.shapeNodeIndex];
      if (newShape == null) return true;
      s.shapeNodeIndex = newShape;
      for (int i = 0; i < s.tendonBoneNodeIndices.length; i++) {
        final int orig = s.tendonBoneNodeIndices[i];
        if (orig != kNoResourceId) {
          s.tendonBoneNodeIndices[i] = idMap[orig] ?? kNoResourceId;
        }
      }
      return false;
    });
    // Remap ArtboardList host nodes
    doc.artboardLists.removeWhere((IrArtboardList al) {
      if (al.compositionIndex != compIdx) return false;
      final int? newHost = idMap[al.hostNodeId];
      if (newHost == null) return true;
      al.hostNodeId = newHost;
      return false;
    });
    // Remap NestedStateMachine precomp nodes
    doc.nestedStateMachines.removeWhere((IrNestedStateMachine nsm) {
      if (nsm.compositionIndex != compIdx) return false;
      final int? newNid = idMap[nsm.precompNodeId];
      if (newNid == null) return true;
      nsm.precompNodeId = newNid;
      return false;
    });
    // Remap live IK / Distance / JoystickHandle constraints and keep
    // TrackTargetKind.liveConstraint track indices synchronized.
    final Map<int, int> liveConstraintMap = <int, int>{};
    final List<IrLiveConstraint> keptConstraints = <IrLiveConstraint>[];
    for (int i = 0; i < doc.liveConstraints.length; i++) {
      final IrLiveConstraint lc = doc.liveConstraints[i];
      if (lc.compositionIndex != compIdx) {
        liveConstraintMap[i] = keptConstraints.length;
        keptConstraints.add(lc);
        continue;
      }
      final int? newOwner = idMap[lc.ownerNodeId];
      if (newOwner == null) continue;
      int newTarget = lc.targetNodeId;
      int newSec = lc.secondaryNodeId;
      if (lc.kind != LiveConstraintKind.joystickHandle) {
        final int? mappedTarget = idMap[lc.targetNodeId];
        if (mappedTarget == null) continue;
        newTarget = mappedTarget;
        if (lc.secondaryNodeId != kNoResourceId) {
          final int? mappedSec = idMap[lc.secondaryNodeId];
          if (mappedSec == null) continue;
          newSec = mappedSec;
        }
      }
      lc.ownerNodeId = newOwner;
      lc.targetNodeId = newTarget;
      lc.secondaryNodeId = newSec;
      liveConstraintMap[i] = keptConstraints.length;
      keptConstraints.add(lc);
    }
    if (keptConstraints.length < doc.liveConstraints.length) {
      doc.liveConstraints
        ..clear()
        ..addAll(keptConstraints);
      for (final IrAnimation anim in doc.animations) {
        anim.tracks.removeWhere((IrTrack t) {
          if (t.targetKind != TrackTargetKind.liveConstraint) return false;
          final int? newLcId = liveConstraintMap[t.targetId];
          if (newLcId == null) return true;
          t.targetId = newLcId;
          return false;
        });
      }
    }
    // Remap FollowPathConstraints
    doc.followPaths.removeWhere((IrFollowPath fp) {
      if (fp.compositionIndex != compIdx) return false;
      final int? newOwner = idMap[fp.ownerNodeId];
      final int? newShape = idMap[fp.pathShapeNodeId];
      if (newOwner == null || newShape == null) return true;
      fp.ownerNodeId = newOwner;
      fp.pathShapeNodeId = newShape;
      return false;
    });
    // Remap LiveFlexNodes (protected, so nodeId/textNodeIndex always map).
    for (final IrLiveFlexNode lf in doc.liveFlexNodes) {
      if (lf.compositionIndex != compIdx) continue;
      final int? newNid = idMap[lf.nodeId];
      if (newNid != null) lf.nodeId = newNid;
      if (lf.textNodeIndex >= 0) {
        final int? newTid = idMap[lf.textNodeIndex];
        if (newTid != null) lf.textNodeIndex = newTid;
      }
    }
    // Remap node-targeted DataBindings (including vmNodePosX/Y targetSubId)
    doc.dataBindings.removeWhere((IrDataBind db) {
      if (db.compositionIndex != compIdx) return false;
      if (db.targetKind == DataBindTargetKind.vmNodePosX ||
          db.targetKind == DataBindTargetKind.vmNodePosY) {
        if (db.targetSubId == kNoResourceId) return false;
        final int? newSub = idMap[db.targetSubId];
        if (newSub == null) return true;
        db.targetSubId = newSub;
        return false;
      }
      if (db.targetKind != DataBindTargetKind.nodeScaleX &&
          db.targetKind != DataBindTargetKind.nodeScaleY &&
          db.targetKind != DataBindTargetKind.nodePosX &&
          db.targetKind != DataBindTargetKind.nodePosY &&
          db.targetKind != DataBindTargetKind.nodeOpacity &&
          db.targetKind != DataBindTargetKind.nodeRotation) {
        return false;
      }
      final int? newNid = idMap[db.targetId];
      if (newNid == null) return true;
      db.targetId = newNid;
      return false;
    });
    // Remap pointer-triggered VmListenerActions
    doc.vmListenerActions.removeWhere((IrVmListenerAction va) {
      if (va.triggerKind != VmActionTriggerKind.pointer) return false;
      if (va.stateMachineIndex >= doc.stateMachines.length ||
          doc.stateMachines[va.stateMachineIndex].compositionIndex != compIdx) {
        return false;
      }
      if (va.targetNodeId == kNoResourceId) return false;
      final int? newNid = idMap[va.targetNodeId];
      if (newNid == null) return true;
      va.targetNodeId = newNid;
      return false;
    });
  }

  void _remapGeometryIds(IrDocument doc, Map<int, int> map) {
    doc.skins.removeWhere((IrGeometrySkin s) {
      final int? mapped = map[s.geometryId];
      if (mapped == null) return true;
      s.geometryId = mapped;
      return false;
    });
    doc.followPaths.removeWhere((IrFollowPath fp) {
      final int? mapped = map[fp.pathGeometryId];
      if (mapped == null) return true;
      fp.pathGeometryId = mapped;
      return false;
    });
    for (final IrLiveFlexNode lf in doc.liveFlexNodes) {
      if (lf.rectGeometryId != kNoResourceId) {
        final int? mapped = map[lf.rectGeometryId];
        lf.rectGeometryId = mapped ?? kNoResourceId;
      }
    }
    doc.dataBindings.removeWhere((IrDataBind db) {
      if (db.targetKind == DataBindTargetKind.layoutWidth) {
        final int? mapped = map[db.targetId];
        if (mapped == null) return true;
        db.targetId = mapped;
        return false;
      }
      if (db.targetKind == DataBindTargetKind.vmPathLength &&
          db.targetSubId != kNoResourceId) {
        final int? mapped = map[db.targetSubId];
        if (mapped == null) return true;
        db.targetSubId = mapped;
        return false;
      }
      return false;
    });
    for (final IrComposition c in doc.compositions) {
      for (final IrNode n in c.nodes) {
        for (int i = 0; i < n.geometryIds.length; i++) {
          n.geometryIds[i] = map[n.geometryIds[i]]!;
        }
        for (final IrMask m in n.masks) {
          m.geometryId = map[m.geometryId]!;
        }
        if (n.motionPathGeometryId != null) {
          n.motionPathGeometryId = map[n.motionPathGeometryId!];
        }
      }
    }
    for (final IrAnimation a in doc.animations) {
      a.tracks.removeWhere((IrTrack t) {
        if (t.targetKind != TrackTargetKind.geometry) return false;
        final int? mapped = map[t.targetId];
        if (mapped == null) return true;
        t.targetId = mapped;
        return false;
      });
    }
  }

  void _remapPaintIds(IrDocument doc, Map<int, int> map) {
    for (final IrComposition c in doc.compositions) {
      for (final IrNode n in c.nodes) {
        for (int i = 0; i < n.paintIds.length; i++) {
          n.paintIds[i] = map[n.paintIds[i]]!;
        }
      }
    }
    for (final IrTextConfig tc in doc.textConfigs) {
      if (tc.fillPaintId != null) tc.fillPaintId = map[tc.fillPaintId!];
      if (tc.strokePaintId != null) tc.strokePaintId = map[tc.strokePaintId!];
      for (final IrTextRun r in tc.runs) {
        if (r.fillPaintId != null) r.fillPaintId = map[r.fillPaintId!];
        if (r.strokePaintId != null) r.strokePaintId = map[r.strokePaintId!];
        for (int ei = 0; ei < r.extraFillPaintIds.length; ei++) {
          final int? mapped = map[r.extraFillPaintIds[ei]];
          if (mapped != null) {
            r.extraFillPaintIds[ei] = mapped;
          }
        }
      }
    }
    for (final IrAnimation a in doc.animations) {
      a.tracks.removeWhere((IrTrack t) {
        if (t.targetKind != TrackTargetKind.paint) return false;
        final int? mapped = map[t.targetId];
        if (mapped == null) return true;
        t.targetId = mapped;
        return false;
      });
    }
    doc.dataBindings.removeWhere((IrDataBind db) {
      if (db.targetKind != DataBindTargetKind.paintColor &&
          db.targetKind != DataBindTargetKind.paintOpacity &&
          db.targetKind != DataBindTargetKind.strokeThickness) {
        return false;
      }
      final int? mapped = map[db.targetId];
      if (mapped == null) return true;
      db.targetId = mapped;
      return false;
    });
  }

  Map<int, List<IrNode>> _buildChildMap(IrComposition comp) {
    final Map<int, List<IrNode>> map = <int, List<IrNode>>{};
    for (final IrNode n in comp.nodes) {
      if (n.parentId >= 0) {
        map.putIfAbsent(n.parentId, () => <IrNode>[]).add(n);
      }
    }
    return map;
  }

  Set<(int, int)> _findAnimatedNodes(
    IrDocument doc, {
    Set<AnimatedProperty>? propertyFilter,
  }) {
    final Set<(int, int)> result = <(int, int)>{};
    for (final IrAnimation anim in doc.animations) {
      for (final IrTrack t in anim.tracks) {
        if (t.targetKind == TrackTargetKind.node &&
            (propertyFilter == null || propertyFilter.contains(t.property))) {
          result.add((t.compositionIndex, t.targetId));
        }
      }
    }
    return result;
  }

  Set<int> _findAnimatedTargetIds(IrDocument doc, TrackTargetKind kind) {
    final Set<int> ids = <int>{};
    for (final IrAnimation anim in doc.animations) {
      for (final IrTrack t in anim.tracks) {
        if (t.targetKind == kind) ids.add(t.targetId);
      }
    }
    return ids;
  }

  Set<(int, int)> _findListenerNodes(IrDocument doc) {
    final Set<(int, int)> ids = <(int, int)>{};
    for (final IrStateMachine sm in doc.stateMachines) {
      for (final IrStateMachineListener l in sm.listeners) {
        ids.add((sm.compositionIndex, l.targetNodeId));
        if (l.nestedPrecompNodeId != null) {
          ids.add((sm.compositionIndex, l.nestedPrecompNodeId!));
        }
        if (l.alignTargetNodeId != null) {
          ids.add((sm.compositionIndex, l.alignTargetNodeId!));
        }
      }
    }
    for (final IrVmListenerAction va in doc.vmListenerActions) {
      if (va.triggerKind == VmActionTriggerKind.pointer &&
          va.stateMachineIndex < doc.stateMachines.length &&
          va.targetNodeId != kNoResourceId) {
        ids.add((
          doc.stateMachines[va.stateMachineIndex].compositionIndex,
          va.targetNodeId,
        ));
      }
    }
    for (final IrArtboardList al in doc.artboardLists) {
      ids.add((al.compositionIndex, al.hostNodeId));
    }
    for (final IrNestedStateMachine nsm in doc.nestedStateMachines) {
      ids.add((nsm.compositionIndex, nsm.precompNodeId));
    }
    for (final IrFollowPath fp in doc.followPaths) {
      ids.add((fp.compositionIndex, fp.ownerNodeId));
      ids.add((fp.compositionIndex, fp.pathShapeNodeId));
    }
    for (final IrLiveFlexNode lf in doc.liveFlexNodes) {
      ids.add((lf.compositionIndex, lf.nodeId));
      if (lf.textNodeIndex >= 0) {
        ids.add((lf.compositionIndex, lf.textNodeIndex));
      }
    }
    for (final IrLiveConstraint lc in doc.liveConstraints) {
      ids.add((lc.compositionIndex, lc.ownerNodeId));
      if (lc.kind != LiveConstraintKind.joystickHandle) {
        ids.add((lc.compositionIndex, lc.targetNodeId));
        if (lc.secondaryNodeId != kNoResourceId) {
          ids.add((lc.compositionIndex, lc.secondaryNodeId));
        }
      }
    }
    for (final IrDataBind db in doc.dataBindings) {
      if (db.targetKind == DataBindTargetKind.nodeScaleX ||
          db.targetKind == DataBindTargetKind.nodeScaleY ||
          db.targetKind == DataBindTargetKind.nodePosX ||
          db.targetKind == DataBindTargetKind.nodePosY ||
          db.targetKind == DataBindTargetKind.nodeOpacity ||
          db.targetKind == DataBindTargetKind.nodeRotation) {
        ids.add((db.compositionIndex, db.targetId));
      } else if ((db.targetKind == DataBindTargetKind.vmNodePosX ||
              db.targetKind == DataBindTargetKind.vmNodePosY) &&
          db.targetSubId != kNoResourceId &&
          db.targetSubId >= 0) {
        ids.add((db.compositionIndex, db.targetSubId));
      }
    }
    return ids;
  }

  int _countNodes(IrDocument doc) =>
      doc.compositions.fold(0, (int s, IrComposition c) => s + c.nodes.length);

  int _countTracks(IrDocument doc) =>
      doc.animations.fold(0, (int s, IrAnimation a) => s + a.tracks.length);

  int _countKeyframes(IrDocument doc) => doc.animations.fold(
        0,
        (int s, IrAnimation a) =>
            s +
            a.tracks.fold(0, (int ts, IrTrack t) => ts + t.keyframes.length),
      );

  int _countVerbs(IrDocument doc) =>
      doc.geometries.fold(0, (int s, IrGeometry g) => s + g.verbs.length);
}
