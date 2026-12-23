// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'optimizer.dart';

typedef _TrackMatchSpec = ({KeyframeValueType type, bool isAffineMatrix});

// ---------------------------------------------------------------------------
// Pass 1: Constant Folding
// ---------------------------------------------------------------------------
void _runConstantFolding(IrDocument doc) {
  for (final IrAnimation anim in doc.animations) {
    anim.tracks.removeWhere((IrTrack track) {
      if (track.keyframes.isEmpty) return true;
      final double eps =
          _isSensitiveNormalizedProperty(track.property) ? 1e-4 / 200.0 : 1e-4;
      if (!_areAllKeyframesClose(track, eps)) return false;

      // Only fold into static IR property when there is a single animation
      // (multi-animation state machines may intentionally hold a constant
      // pose per clip) AND the target property is actually supported.
      if (doc.animations.length == 1 && doc.stateMachines.isEmpty) {
        return _applyConstantKeyframeToDocument(
          doc,
          track,
          track.keyframes.first,
        );
      }
      return false;
    });
  }
}

bool _isSensitiveNormalizedProperty(AnimatedProperty property) =>
    switch (property) {
      AnimatedProperty.scale ||
      AnimatedProperty.scaleX ||
      AnimatedProperty.scaleY ||
      AnimatedProperty.rotation ||
      AnimatedProperty.skew ||
      AnimatedProperty.skewAxis ||
      AnimatedProperty.constraintStrength ||
      AnimatedProperty.motionPathProgress ||
      AnimatedProperty.trimStart ||
      AnimatedProperty.trimEnd ||
      AnimatedProperty.trimOffset =>
        true,
      _ => false,
    };

bool _hasCubicOvershoot(IrKeyframe kf) =>
    kf.interpolation == InterpolationMode.cubicBezier &&
    (kf.easingY1 < 0.0 ||
        kf.easingY1 > 1.0 ||
        kf.easingY2 < 0.0 ||
        kf.easingY2 > 1.0);

bool _areAllKeyframesClose(IrTrack track, double effectiveEps) {
  if (track.keyframes.length <= 1) return true;
  final IrKeyframe first = track.keyframes.first;
  if (first.hasSpatialTangents) return false;
  final _TrackMatchSpec spec = (
    type: track.valueType,
    isAffineMatrix: track.property == AnimatedProperty.affineMatrix,
  );
  for (int i = 1; i < track.keyframes.length; i++) {
    final IrKeyframe k = track.keyframes[i];
    final IrKeyframe prev = track.keyframes[i - 1];
    if (k.hasSpatialTangents) return false;
    final double checkEps = _hasCubicOvershoot(prev) ? 0.0 : effectiveEps;
    if (!_kfValuesClose(spec, first, k, checkEps)) return false;
  }
  return true;
}

bool _applyConstantKeyframeToDocument(
  IrDocument doc,
  IrTrack track,
  IrKeyframe kf,
) =>
    switch (track.targetKind) {
      TrackTargetKind.node => _applyConstantNodeKeyframe(doc, track, kf),
      TrackTargetKind.paint => _applyConstantPaintKeyframe(doc, track, kf),
      TrackTargetKind.geometry =>
        _applyConstantGeometryKeyframe(doc, track, kf),
      TrackTargetKind.effect => _applyConstantEffectKeyframe(doc, track, kf),
      TrackTargetKind.shader => _applyConstantShaderKeyframe(doc, track, kf),
      TrackTargetKind.nestedInput ||
      TrackTargetKind.viewModelProperty ||
      TrackTargetKind.textRun ||
      TrackTargetKind.liveConstraint ||
      TrackTargetKind.liveFlex =>
        false,
    };

bool _applyConstantNodeKeyframe(
  IrDocument doc,
  IrTrack track,
  IrKeyframe kf,
) {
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
}

bool _applyConstantPaintKeyframe(
  IrDocument doc,
  IrTrack track,
  IrKeyframe kf,
) {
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
}

bool _applyConstantGeometryKeyframe(
  IrDocument doc,
  IrTrack track,
  IrKeyframe kf,
) {
  if (track.targetId >= doc.geometries.length) return false;
  final IrGeometry g = doc.geometries[track.targetId];
  if (track.property == AnimatedProperty.pathVertices &&
      kf.floatListValue != null) {
    g.coordinates = List<double>.of(kf.floatListValue!);
    if (g.kind != GeometryKind.uvMesh) g.kind = GeometryKind.staticPath;
    return true;
  }
  final bool isRect = g.kind == GeometryKind.rect && g.params.length >= 6;
  final bool isEllipse = g.kind == GeometryKind.ellipse && g.params.length >= 4;
  if (!isRect && !isEllipse) return false;
  switch (track.property) {
    case AnimatedProperty.sizeX:
      g.params[2] = kf.scalarValue;
      return true;
    case AnimatedProperty.sizeY:
      g.params[3] = kf.scalarValue;
      return true;
    case AnimatedProperty.cornerRadius when isRect:
      g.params[4] = kf.scalarValue;
      g.params[5] = kf.scalarValue;
      return true;
    default:
      return false;
  }
}

bool _applyConstantEffectKeyframe(
  IrDocument doc,
  IrTrack track,
  IrKeyframe kf,
) {
  if (track.targetId >= doc.effects.length) return false;
  final IrEffect fx = doc.effects[track.targetId];
  if (fx.kind == EffectKind.trimPath && fx.params.length >= 3) {
    return switch (track.property) {
      AnimatedProperty.trimStart => _setParam(fx.params, 0, kf.scalarValue),
      AnimatedProperty.trimEnd => _setParam(fx.params, 1, kf.scalarValue),
      AnimatedProperty.trimOffset => _setParam(fx.params, 2, kf.scalarValue),
      _ => false,
    };
  }
  if (fx.kind == EffectKind.roundCorners &&
      fx.params.isNotEmpty &&
      track.property == AnimatedProperty.roundRadius) {
    fx.params[0] = kf.scalarValue;
    return true;
  }
  return false;
}

bool _setParam(List<double> params, int index, double value) {
  params[index] = value;
  return true;
}

bool _applyConstantShaderKeyframe(
  IrDocument doc,
  IrTrack track,
  IrKeyframe kf,
) {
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
      if (vals == null || vals.length < 5) return false;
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
    default:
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
      _reduceTrackKeyframes(track, epsilon, vertexEpsilon);
    }
  }
}

double _effectiveTrackEpsilon(
  IrTrack track,
  double epsilon,
  double vertexEpsilon,
) {
  if (track.property == AnimatedProperty.pathVertices && vertexEpsilon > 0.0) {
    return vertexEpsilon;
  }
  if (_isSensitiveNormalizedProperty(track.property)) return epsilon / 200.0;
  if (track.property == AnimatedProperty.opacity ||
      track.property == AnimatedProperty.gradientStops) {
    return math.min(epsilon, 0.01);
  }
  return epsilon;
}

void _reduceTrackKeyframes(
  IrTrack track,
  double epsilon,
  double vertexEpsilon,
) {
  if (track.keyframes.length < 2) return;
  final double effectiveEps =
      _effectiveTrackEpsilon(track, epsilon, vertexEpsilon);

  // Collapse constant-within-epsilon tracks (e.g., multi-clip state
  // machine poses) to a single keyframe, preserving cubic overshoots
  // whenever endpoint values differ at all.
  if (_areAllKeyframesClose(track, effectiveEps)) {
    final IrKeyframe first = track.keyframes.first;
    track.keyframes
      ..clear()
      ..add(first);
    return;
  }
  if (track.keyframes.length <= 2) return;

  final _TrackMatchSpec spec = (
    type: track.valueType,
    isAffineMatrix: track.property == AnimatedProperty.affineMatrix,
  );
  final List<IrKeyframe> deduped =
      _dedupeConsecutiveKeyframes(track.keyframes, spec, effectiveEps);
  final List<IrKeyframe> simplified =
      _rdpSimplifyKeyframes(spec, deduped, effectiveEps);
  _trimFlatTailKeyframes(simplified, spec, effectiveEps);

  track.keyframes
    ..clear()
    ..addAll(simplified);
}

List<IrKeyframe> _dedupeConsecutiveKeyframes(
  List<IrKeyframe> keyframes,
  _TrackMatchSpec spec,
  double effectiveEps,
) {
  // Strip consecutive duplicate hold/value triples (A, A, A -> A, A)
  // while preserving interpolation mode transitions (e.g. linear <-> hold)
  // and cubic Bezier overshoots.
  final List<IrKeyframe> deduped = <IrKeyframe>[keyframes.first];
  for (int i = 1; i < keyframes.length - 1; i++) {
    final IrKeyframe prev = deduped.last;
    final IrKeyframe curr = keyframes[i];
    final IrKeyframe next = keyframes[i + 1];
    final double prevEps = _hasCubicOvershoot(prev) ? 0.0 : effectiveEps;
    final double currEps = _hasCubicOvershoot(curr) ? 0.0 : effectiveEps;
    final bool redundant = prev.interpolation == curr.interpolation &&
        !prev.hasSpatialTangents &&
        !curr.hasSpatialTangents &&
        _kfValuesClose(spec, prev, curr, prevEps) &&
        _kfValuesClose(spec, curr, next, currEps);
    if (!redundant) deduped.add(curr);
  }
  deduped.add(keyframes.last);
  return deduped;
}

void _trimFlatTailKeyframes(
  List<IrKeyframe> simplified,
  _TrackMatchSpec spec,
  double effectiveEps,
) {
  // Trim redundant flat tail keyframes (..., B@t1, B@t2 -> ..., B@t1)
  // comparing against the ORIGINAL final keyframe to prevent staircase
  // drift, and preserving cubic overshoot segments.
  final IrKeyframe originalLast = simplified.last;
  while (simplified.length >= 2) {
    final IrKeyframe prev = simplified[simplified.length - 2];
    final IrKeyframe last = simplified.last;
    final double tailEps = _hasCubicOvershoot(prev) ? 0.0 : effectiveEps;
    if (prev.hasSpatialTangents ||
        last.hasSpatialTangents ||
        !_kfValuesClose(spec, prev, originalLast, tailEps)) {
      break;
    }
    simplified.removeLast();
  }
}

List<IrKeyframe> _rdpSimplifyKeyframes(
  _TrackMatchSpec spec,
  List<IrKeyframe> kfs,
  double epsilon,
) {
  if (kfs.length <= 2) return kfs;
  if (spec.type != KeyframeValueType.scalar &&
      spec.type != KeyframeValueType.vec2 &&
      spec.type != KeyframeValueType.floatList) {
    return kfs;
  }

  final List<bool> keep = List<bool>.filled(kfs.length, false);
  keep[0] = true;
  keep[kfs.length - 1] = true;
  final ({_TrackMatchSpec spec, double epsilon}) cfg =
      (spec: spec, epsilon: epsilon);

  // Partition into contiguous linear-without-spatial-tangents spans so
  // hold/bezier keyframes act as pinned hard boundaries.
  int runStart = 0;
  for (int i = 0; i < kfs.length - 1; i++) {
    final bool isLinearSeg = kfs[i].interpolation == InterpolationMode.linear &&
        !kfs[i].hasSpatialTangents;
    if (!isLinearSeg) {
      if (i > runStart) {
        keep[runStart] = true;
        keep[i] = true;
        _rdpSubdivide(kfs, keep, (start: runStart, end: i), cfg);
      }
      keep[i] = true;
      keep[i + 1] = true;
      runStart = i + 1;
    }
  }
  if (kfs.length - 1 > runStart) {
    keep[runStart] = true;
    keep[kfs.length - 1] = true;
    _rdpSubdivide(kfs, keep, (start: runStart, end: kfs.length - 1), cfg);
  }

  return <IrKeyframe>[
    for (int i = 0; i < kfs.length; i++)
      if (keep[i]) kfs[i],
  ];
}

void _rdpSubdivide(
  List<IrKeyframe> kfs,
  List<bool> keep,
  ({int start, int end}) range,
  ({_TrackMatchSpec spec, double epsilon}) cfg,
) {
  if (range.end - range.start <= 1) return;
  final IrKeyframe a = kfs[range.start];
  final IrKeyframe b = kfs[range.end];
  final double span = b.frame - a.frame;
  double maxErr = -1.0;
  int maxIdx = -1;
  for (int i = range.start + 1; i < range.end; i++) {
    final double t = span > 1e-6 ? (kfs[i].frame - a.frame) / span : 0.0;
    final double err = _interpError(cfg.spec, (a: a, b: b), kfs[i], t);
    if (err > maxErr) {
      maxErr = err;
      maxIdx = i;
    }
  }
  if (maxErr > cfg.epsilon && maxIdx > range.start) {
    keep[maxIdx] = true;
    _rdpSubdivide(kfs, keep, (start: range.start, end: maxIdx), cfg);
    _rdpSubdivide(kfs, keep, (start: maxIdx, end: range.end), cfg);
  }
}

double _interpError(
  _TrackMatchSpec spec,
  ({IrKeyframe a, IrKeyframe b}) endpoints,
  IrKeyframe actual,
  double t,
) {
  final IrKeyframe a = endpoints.a;
  final IrKeyframe b = endpoints.b;
  switch (spec.type) {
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
        final double weight = (spec.isAffineMatrix && i < 4) ? 200.0 : 1.0;
        final double e = (cv[i] - pred).abs() * weight;
        if (e > maxE) maxE = e;
      }
      return maxE;
    default:
      return double.infinity;
  }
}

bool _kfValuesClose(
  _TrackMatchSpec spec,
  IrKeyframe a,
  IrKeyframe b,
  double eps,
) {
  switch (spec.type) {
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
        final double weight = (spec.isAffineMatrix && i < 4) ? 200.0 : 1.0;
        if ((av[i] - bv[i]).abs() * weight > eps) return false;
      }
      return true;
  }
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
  _runKeyframeSorting(doc);
  for (final IrAnimation anim in doc.animations) {
    if (anim.tracks.length > 1) {
      _stableSort<IrTrack>(anim.tracks, _compareTracks);
    }
  }
}

int _compareTracks(IrTrack a, IrTrack b) {
  final int kCmp = a.targetKind.index.compareTo(b.targetKind.index);
  if (kCmp != 0) return kCmp;
  final int cCmp = a.compositionIndex.compareTo(b.compositionIndex);
  if (cCmp != 0) return cCmp;
  final int idCmp = a.targetId.compareTo(b.targetId);
  if (idCmp != 0) return idCmp;
  return a.property.index.compareTo(b.property.index);
}

/// Explicit in-place stable merge sort so lists with > 32 items never reorder
/// equal keys (Dart's `List.sort` switches to unstable Dual-Pivot Quicksort).
void _stableSort<T>(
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
    if (i < mid) {
      aux.setRange(k, right, list, i);
      k = right;
    }
    list.setRange(left, k, aux, left);
  }

  mergeSort(0, n);
}
