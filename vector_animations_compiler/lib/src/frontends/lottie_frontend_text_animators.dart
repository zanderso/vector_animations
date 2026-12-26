// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'lottie_frontend.dart';

typedef _TextRangeSelector = ({
  Map<String, Object?>? startProp,
  Map<String, Object?>? endProp,
  Map<String, Object?>? offsetProp,
  Map<String, Object?>? amountProp,
  Map<String, Object?>? smoothProp,
  Map<String, Object?>? easeHighProp,
  Map<String, Object?>? easeLowProp,
  int units,
  int basedOn,
  int shape,
  bool randomize,
});

typedef _TextAnimator = ({
  _TextRangeSelector selector,
  Map<String, Object?>? posProp,
  Map<String, Object?>? anchorProp,
  Map<String, Object?>? scaleProp,
  Map<String, Object?>? rotProp,
  Map<String, Object?>? opacityProp,
  Map<String, Object?>? fillColorProp,
  Map<String, Object?>? fillHueProp,
  Map<String, Object?>? fillSatProp,
  Map<String, Object?>? fillBrightProp,
  Map<String, Object?>? fillOpacityProp,
  Map<String, Object?>? strokeColorProp,
  Map<String, Object?>? strokeWidthProp,
  Map<String, Object?>? trackingProp,
});

typedef _TextAnimEval = ({
  double dx,
  double dy,
  double anchorX,
  double anchorY,
  double scaleX,
  double scaleY,
  double rotationRad,
  double opacity,
  int fillColor,
  double fillOpacity,
  int strokeColor,
  double strokeWidth,
  bool hasStroke,
  double trackingDelta,
});

typedef _TextUnitMap = ({
  List<int> unitByChar,
  int totalUnits,
  List<int>? permutation,
});

typedef _TextBasePaintSpec = ({
  int fillColor,
  double fillOpacity,
  int strokeColor,
  double strokeWidth,
  bool hasStroke,
});

// ---------------------------------------------------------------------------
// Parsing Lottie Text Animators (`t.a`)
// ---------------------------------------------------------------------------

List<_TextAnimator> _parseTextAnimators(Map<String, Object?> layer) {
  final Map<String, Object?>? t = _asMapOrNull(layer['t']);
  final List<Object?> rawList = _list(t?['a']);
  if (rawList.isEmpty) return const <_TextAnimator>[];

  final List<_TextAnimator> out = <_TextAnimator>[];
  for (final Object? raw in rawList) {
    if (raw is! Map<String, Object?>) continue;
    final _TextAnimator? anim = _parseSingleTextAnimator(raw);
    if (anim != null) out.add(anim);
  }
  return out;
}

_TextAnimator? _parseSingleTextAnimator(Map<String, Object?> raw) {
  final Map<String, Object?>? a = _asMapOrNull(raw['a']);
  if (a == null || a.isEmpty) return null;
  final _TextAnimator anim = (
    selector: _parseTextRangeSelector(_asMapOrNull(raw['s'])),
    posProp: _asMapOrNull(a['p']),
    anchorProp: _asMapOrNull(a['a']),
    scaleProp: _asMapOrNull(a['s']),
    rotProp: _asMapOrNull(a['r'] ?? a['rz']),
    opacityProp: _asMapOrNull(a['o']),
    fillColorProp: _asMapOrNull(a['fc']),
    fillHueProp: _asMapOrNull(a['fh']),
    fillSatProp: _asMapOrNull(a['fs']),
    fillBrightProp: _asMapOrNull(a['fb']),
    fillOpacityProp: _asMapOrNull(a['fo']),
    strokeColorProp: _asMapOrNull(a['sc']),
    strokeWidthProp: _asMapOrNull(a['sw']),
    trackingProp: _asMapOrNull(a['t']),
  );
  return _textAnimatorHasAnyProp(anim) ? anim : null;
}

bool _textAnimatorHasAnyProp(_TextAnimator a) =>
    a.posProp != null ||
    a.anchorProp != null ||
    a.scaleProp != null ||
    a.rotProp != null ||
    a.opacityProp != null ||
    a.fillColorProp != null ||
    a.fillHueProp != null ||
    a.fillSatProp != null ||
    a.fillBrightProp != null ||
    a.fillOpacityProp != null ||
    a.strokeColorProp != null ||
    a.strokeWidthProp != null ||
    a.trackingProp != null;

bool _textAnimatorAffectsFill(_TextAnimator a) =>
    a.fillColorProp != null ||
    a.fillHueProp != null ||
    a.fillSatProp != null ||
    a.fillBrightProp != null ||
    a.fillOpacityProp != null;

bool _textAnimatorAffectsStroke(_TextAnimator a) =>
    a.strokeColorProp != null || a.strokeWidthProp != null;

_TextRangeSelector _parseTextRangeSelector(Map<String, Object?>? s) => (
      startProp: _asMapOrNull(s?['s']),
      endProp: _asMapOrNull(s?['e']),
      offsetProp: _asMapOrNull(s?['o']),
      amountProp: _asMapOrNull(s?['a']),
      smoothProp: _asMapOrNull(s?['sm']),
      easeHighProp: _asMapOrNull(s?['xe']),
      easeLowProp: _asMapOrNull(s?['ne']),
      units: _int(s?['r'], 1) == 2 ? 2 : 1,
      basedOn: _int(s?['b'], 1).clamp(1, 4),
      shape: _int(s?['sh'], 1).clamp(1, 6),
      randomize: _int(s?['rn'], 0) != 0,
    );

// ---------------------------------------------------------------------------
// Range selector & animator evaluation
// ---------------------------------------------------------------------------

_TextUnitMap _buildTextUnitMap(
  String text,
  int basedOn, {
  required bool randomize,
}) {
  final (List<int> unitByChar, int count) = switch (basedOn) {
    2 => _mapCharUnits(text, excludeSpaces: true),
    3 => _mapWordUnits(text),
    4 => _mapLineUnits(text),
    _ => _mapCharUnits(text, excludeSpaces: false),
  };
  return (
    unitByChar: unitByChar,
    totalUnits: count,
    permutation: randomize && count > 1 ? _deterministicShuffle(count) : null,
  );
}

(List<int>, int) _mapCharUnits(String text, {required bool excludeSpaces}) {
  final List<int> unitByChar = List<int>.filled(text.length, -1);
  int count = 0;
  for (int i = 0; i < text.length; i++) {
    final bool skip =
        excludeSpaces ? _isTextSpaceOrNewline(text[i]) : text[i] == '\n';
    if (!skip) unitByChar[i] = count++;
  }
  return (unitByChar, count);
}

(List<int>, int) _mapWordUnits(String text) {
  final List<int> unitByChar = List<int>.filled(text.length, -1);
  int count = 0;
  bool inWord = false;
  for (int i = 0; i < text.length; i++) {
    if (_isTextSpaceOrNewline(text[i])) {
      inWord = false;
      continue;
    }
    if (!inWord) {
      inWord = true;
      count++;
    }
    unitByChar[i] = count - 1;
  }
  return (unitByChar, count);
}

(List<int>, int) _mapLineUnits(String text) {
  final List<int> unitByChar = List<int>.filled(text.length, -1);
  int lineIdx = 0;
  for (int i = 0; i < text.length; i++) {
    if (text[i] == '\n') {
      lineIdx++;
    } else {
      unitByChar[i] = lineIdx;
    }
  }
  return (unitByChar, lineIdx + 1);
}

bool _isTextSpaceOrNewline(String ch) => ch == ' ' || ch == '\t' || ch == '\n';

List<int> _deterministicShuffle(int n) {
  final List<int> perm = List<int>.generate(n, (int i) => i);
  int state = (n * 2654435761) & 0x7FFFFFFF;
  for (int i = n - 1; i > 0; i--) {
    state = (state * 1103515245 + 12345) & 0x7FFFFFFF;
    final int j = state % (i + 1);
    final int tmp = perm[i];
    perm[i] = perm[j];
    perm[j] = tmp;
  }
  return perm;
}

double _evalRangeSelectorWeight(
  _TextRangeSelector sel,
  int unitIdx,
  int totalUnits,
  List<int>? permutation,
  double frame,
) {
  if (unitIdx < 0 || totalUnits <= 0) return 0.0;
  final double sVal = _sampleAnimatedScalar(sel.startProp, frame, 0.0);
  final double eDefault = sel.units == 1 ? 100.0 : totalUnits.toDouble();
  final double eVal = _sampleAnimatedScalar(sel.endProp, frame, eDefault);
  final double oVal = _sampleAnimatedScalar(sel.offsetProp, frame, 0.0);
  final double amt = _sampleAnimatedScalar(sel.amountProp, frame, 100.0) * 0.01;
  if (amt.abs() <= 1e-6) return 0.0;

  final double sIdx =
      sel.units == 1 ? ((sVal + oVal) * 0.01) * totalUnits : (sVal + oVal);
  final double eIdx =
      sel.units == 1 ? ((eVal + oVal) * 0.01) * totalUnits : (eVal + oVal);
  final double lo = math.min(sIdx, eIdx);
  final double hi = math.max(sIdx, eIdx);
  final int mappedIdx = permutation != null && unitIdx < permutation.length
      ? permutation[unitIdx]
      : unitIdx;
  final double sm = _sampleAnimatedScalar(sel.smoothProp, frame, 100.0);
  double rawW = _evalRangeShapeWeight(sel.shape, mappedIdx, lo, hi, sm);

  final double xe = _sampleAnimatedScalar(sel.easeHighProp, frame, 0.0);
  final double ne = _sampleAnimatedScalar(sel.easeLowProp, frame, 0.0);
  if (xe.abs() > 1e-3 || ne.abs() > 1e-3) {
    rawW = _applyRangeEase(rawW, xe, ne);
  }
  return rawW * amt;
}

double _evalRangeShapeWeight(
  int shape,
  int idx,
  double lo,
  double hi,
  double smoothness,
) {
  if (shape == 1) return _evalSquareRangeWeight(idx, lo, hi, smoothness);
  final double center = idx + 0.5;
  final double span = hi - lo;
  if (span <= 1e-6) return _evalDegenerateRampWeight(shape, center, lo);
  final double u = (center - lo) / span;
  return switch (shape) {
    2 => u.clamp(0.0, 1.0),
    3 => (1.0 - u).clamp(0.0, 1.0),
    _ => (u <= 0.0 || u >= 1.0) ? 0.0 : _evalArchRangeWeight(shape, u),
  };
}

double _evalDegenerateRampWeight(int shape, double center, double lo) =>
    switch (shape) {
      2 => center >= lo ? 1.0 : 0.0,
      3 => center <= lo ? 1.0 : 0.0,
      _ => 0.0,
    };

double _evalSquareRangeWeight(
  int idx,
  double lo,
  double hi,
  double smoothness,
) {
  if (smoothness <= 1e-3) {
    final double center = idx + 0.5;
    return (center >= lo && center <= hi && hi > lo) ? 1.0 : 0.0;
  }
  return (math.min(hi, idx + 1.0) - math.max(lo, idx.toDouble()))
      .clamp(0.0, 1.0);
}

double _evalArchRangeWeight(int shape, double u) {
  final double centered = 2.0 * u - 1.0;
  return switch (shape) {
    4 => 1.0 - centered.abs(),
    5 => math.sqrt((1.0 - centered * centered).clamp(0.0, 1.0)),
    6 => 0.5 * (1.0 - math.cos(2.0 * math.pi * u)),
    _ => 0.0,
  };
}

double _applyRangeEase(double w, double easeHigh, double easeLow) {
  final double t = w.clamp(0.0, 1.0);
  if (t <= 0.0 || t >= 1.0) return t;
  final double m0 = (1.0 - easeLow / 100.0).clamp(0.0, 2.0);
  final double m1 = (1.0 - easeHigh / 100.0).clamp(0.0, 2.0);
  final double t2 = t * t;
  final double t3 = t2 * t;
  return ((t3 - 2.0 * t2 + t) * m0 + (-2.0 * t3 + 3.0 * t2) + (t3 - t2) * m1)
      .clamp(0.0, 1.0);
}

_TextBasePaintSpec _extractBasePaintSpec(
  _TextLayerSpec spec,
  _LottieContext ctx,
) {
  final IrPaint? fp =
      spec.fillPaintId != null ? ctx.doc.paints[spec.fillPaintId!] : null;
  final IrPaint? sp =
      spec.strokePaintId != null ? ctx.doc.paints[spec.strokePaintId!] : null;
  return (
    fillColor: fp?.color ?? 0xFF000000,
    fillOpacity: fp?.opacity ?? 1.0,
    strokeColor: sp?.color ?? 0xFF000000,
    strokeWidth: sp?.strokeWidth ?? 0.0,
    hasStroke: sp != null,
  );
}

final class _TextAnimAccum {
  _TextAnimAccum(_TextBasePaintSpec base)
      : fillColor = base.fillColor,
        fillOpacity = base.fillOpacity,
        strokeColor = base.strokeColor,
        strokeWidth = base.strokeWidth,
        hasStroke = base.hasStroke;

  double dx = 0.0;
  double dy = 0.0;
  double anchorX = 0.0;
  double anchorY = 0.0;
  double scaleX = 1.0;
  double scaleY = 1.0;
  double rotationRad = 0.0;
  double opacity = 1.0;
  int fillColor;
  double fillOpacity;
  int strokeColor;
  double strokeWidth;
  bool hasStroke;
  double trackingDelta = 0.0;

  _TextAnimEval toEval() => (
        dx: dx,
        dy: dy,
        anchorX: anchorX,
        anchorY: anchorY,
        scaleX: scaleX,
        scaleY: scaleY,
        rotationRad: rotationRad,
        opacity: opacity,
        fillColor: fillColor,
        fillOpacity: fillOpacity,
        strokeColor: strokeColor,
        strokeWidth: strokeWidth,
        hasStroke: hasStroke,
        trackingDelta: trackingDelta,
      );
}

_TextAnimEval _evalTextAnimatorsAt(
  List<_TextAnimator> animators,
  List<_TextUnitMap> unitMaps,
  int charIdx,
  double frame,
  _TextBasePaintSpec base,
) {
  final _TextAnimAccum acc = _TextAnimAccum(base);
  for (int ai = 0; ai < animators.length; ai++) {
    final _TextAnimator anim = animators[ai];
    final _TextUnitMap uMap = unitMaps[ai];
    final int uIdx = charIdx >= 0 && charIdx < uMap.unitByChar.length
        ? uMap.unitByChar[charIdx]
        : 0;
    final double w = _evalRangeSelectorWeight(
      anim.selector,
      uIdx,
      uMap.totalUnits,
      uMap.permutation,
      frame,
    );
    if (w.abs() <= 1e-6) continue;
    _applyTextAnimatorTransform(anim, acc, w, frame);
    _applyTextAnimatorStyle(anim, acc, w, frame);
  }
  return acc.toEval();
}

void _applyTextAnimatorTransform(
  _TextAnimator anim,
  _TextAnimAccum acc,
  double w,
  double frame,
) {
  if (anim.posProp != null) {
    final (double px, double py) =
        _sampleAnimatedVec2(anim.posProp, frame, 0.0, 0.0);
    acc.dx += px * w;
    acc.dy += py * w;
  }
  if (anim.anchorProp != null) {
    final (double anx, double any) =
        _sampleAnimatedVec2(anim.anchorProp, frame, 0.0, 0.0);
    acc.anchorX += anx * w;
    acc.anchorY += any * w;
  }
  if (anim.scaleProp != null) {
    final (double scx, double scy) =
        _sampleAnimatedVec2(anim.scaleProp, frame, 100.0, 100.0);
    acc.scaleX *= 1.0 + (scx * 0.01 - 1.0) * w;
    acc.scaleY *= 1.0 + (scy * 0.01 - 1.0) * w;
  }
  if (anim.rotProp != null) {
    acc.rotationRad +=
        _sampleAnimatedScalar(anim.rotProp, frame, 0.0) * (math.pi / 180.0) * w;
  }
  if (anim.opacityProp != null) {
    final double wc = w.clamp(0.0, 1.0);
    final double targetOp =
        (_sampleAnimatedScalar(anim.opacityProp, frame, 100.0) * 0.01)
            .clamp(0.0, 1.0);
    acc.opacity = (acc.opacity * (1.0 + (targetOp - 1.0) * wc)).clamp(0.0, 1.0);
  }
}

void _applyTextAnimatorStyle(
  _TextAnimator anim,
  _TextAnimAccum acc,
  double w,
  double frame,
) {
  final double wc = w.clamp(0.0, 1.0);
  if (anim.fillColorProp != null) {
    final int fc =
        _sampleAnimatedColor(anim.fillColorProp, frame, acc.fillColor);
    acc.fillColor = _lerpArgbColor(acc.fillColor, fc, wc);
  }
  if (anim.fillHueProp != null ||
      anim.fillSatProp != null ||
      anim.fillBrightProp != null) {
    acc.fillColor = _applyTextHsbAnimator(anim, acc.fillColor, wc, frame);
  }
  if (anim.fillOpacityProp != null) {
    final double targetFo =
        (_sampleAnimatedScalar(anim.fillOpacityProp, frame, 100.0) * 0.01)
            .clamp(0.0, 1.0);
    acc.fillOpacity =
        (acc.fillOpacity + (targetFo - acc.fillOpacity) * wc).clamp(0.0, 1.0);
  }
  if (anim.strokeColorProp != null) {
    final int sc =
        _sampleAnimatedColor(anim.strokeColorProp, frame, acc.strokeColor);
    acc.strokeColor = _lerpArgbColor(acc.strokeColor, sc, wc);
    acc.hasStroke = true;
  }
  if (anim.strokeWidthProp != null) {
    final double sw =
        math.max(0.0, _sampleAnimatedScalar(anim.strokeWidthProp, frame, 0.0));
    acc.strokeWidth =
        math.max(0.0, acc.strokeWidth + (sw - acc.strokeWidth) * wc);
    if (sw > 1e-4) acc.hasStroke = true;
  }
  if (anim.trackingProp != null) {
    acc.trackingDelta +=
        _sampleAnimatedScalar(anim.trackingProp, frame, 0.0) * w;
  }
}

int _applyTextHsbAnimator(
  _TextAnimator anim,
  int argb,
  double w,
  double frame,
) {
  final int alpha = (argb >>> 24) & 0xFF;
  final double r = ((argb >>> 16) & 0xFF) / 255.0;
  final double g = ((argb >>> 8) & 0xFF) / 255.0;
  final double b = (argb & 0xFF) / 255.0;
  final double maxC = math.max(r, math.max(g, b));
  final double minC = math.min(r, math.min(g, b));
  final double delta = maxC - minC;
  double h = 0.0;
  if (delta > 1e-6) {
    if (maxC == r) {
      h = 60.0 * (((g - b) / delta) % 6.0);
    } else if (maxC == g) {
      h = 60.0 * (((b - r) / delta) + 2.0);
    } else {
      h = 60.0 * (((r - g) / delta) + 4.0);
    }
  }
  double s = maxC > 1e-6 ? delta / maxC : 0.0;
  double v = maxC;

  if (anim.fillHueProp != null) {
    h = (h + _sampleAnimatedScalar(anim.fillHueProp, frame, 0.0) * w) % 360.0;
    if (h < 0.0) h += 360.0;
  }
  if (anim.fillSatProp != null) {
    final double targetS =
        (_sampleAnimatedScalar(anim.fillSatProp, frame, s * 100.0) * 0.01)
            .clamp(0.0, 1.0);
    s = (s + (targetS - s) * w).clamp(0.0, 1.0);
  }
  if (anim.fillBrightProp != null) {
    final double targetV =
        (_sampleAnimatedScalar(anim.fillBrightProp, frame, v * 100.0) * 0.01)
            .clamp(0.0, 1.0);
    v = (v + (targetV - v) * w).clamp(0.0, 1.0);
  }

  final double c = v * s;
  final double x = c * (1.0 - (((h / 60.0) % 2.0) - 1.0).abs());
  final double m = v - c;
  final (double rp, double gp, double bp) = switch (h) {
    < 60.0 => (c, x, 0.0),
    < 120.0 => (x, c, 0.0),
    < 180.0 => (0.0, c, x),
    < 240.0 => (0.0, x, c),
    < 300.0 => (x, 0.0, c),
    _ => (c, 0.0, x),
  };
  return (alpha << 24) |
      (((rp + m) * 255.0).round().clamp(0, 255) << 16) |
      (((gp + m) * 255.0).round().clamp(0, 255) << 8) |
      ((bp + m) * 255.0).round().clamp(0, 255);
}

// ---------------------------------------------------------------------------
// Frame sampling & Douglas-Peucker keyframe pruning
// ---------------------------------------------------------------------------

List<double> _collectTextAnimatorSampleFrames(
  List<_TextAnimator> animators,
  _LottieContext ctx,
) {
  final Set<double> knots = <double>{};
  for (final _TextAnimator a in animators) {
    for (final Map<String, Object?>? p in <Map<String, Object?>?>[
      a.selector.startProp,
      a.selector.endProp,
      a.selector.offsetProp,
      a.selector.amountProp,
      a.selector.smoothProp,
      a.selector.easeHighProp,
      a.selector.easeLowProp,
      a.posProp,
      a.anchorProp,
      a.scaleProp,
      a.rotProp,
      a.opacityProp,
      a.fillColorProp,
      a.fillHueProp,
      a.fillSatProp,
      a.fillBrightProp,
      a.fillOpacityProp,
      a.strokeColorProp,
      a.strokeWidthProp,
      a.trackingProp,
    ]) {
      _collectPropKnots(p, knots);
    }
  }
  if (knots.length >= 2) {
    return _buildSubdividedSampleFrames(
      knots,
      stepFrames: 1.0,
      minSteps: 2,
      maxSteps: 64,
    );
  }
  return <double>[knots.isNotEmpty ? knots.first : ctx.doc.inPoint];
}

List<int> _rdpKeepIndices(
  List<double> frames,
  double Function(int i, int a, int b, double u) errorAt,
  double eps,
) {
  final int n = frames.length;
  if (n <= 2) return List<int>.generate(n, (int i) => i);
  final List<bool> keep = List<bool>.filled(n, false);
  keep[0] = true;
  keep[n - 1] = true;
  final List<(int, int)> stack = <(int, int)>[(0, n - 1)];
  while (stack.isNotEmpty) {
    final (int a, int b) = stack.removeLast();
    final int bestIdx = _findWorstRdpSplit(frames, a, b, errorAt, eps);
    if (bestIdx >= 0) {
      keep[bestIdx] = true;
      stack.add((a, bestIdx));
      stack.add((bestIdx, b));
    }
  }
  return <int>[
    for (int i = 0; i < n; i++)
      if (keep[i]) i
  ];
}

int _findWorstRdpSplit(
  List<double> frames,
  int a,
  int b,
  double Function(int i, int a, int b, double u) errorAt,
  double eps,
) {
  if (b <= a + 1) return -1;
  final double span = frames[b] - frames[a];
  int bestIdx = -1;
  double bestErr = eps;
  for (int i = a + 1; i < b; i++) {
    final double u = span > 1e-6 ? (frames[i] - frames[a]) / span : 0.0;
    final double err = errorAt(i, a, b, u);
    if (err > bestErr) {
      bestErr = err;
      bestIdx = i;
    }
  }
  return bestIdx;
}

void _emitPrunedScalarTrack(
  _LottieContext ctx,
  _TrackTarget target,
  AnimatedProperty property,
  List<double> frames,
  List<double> values, {
  double eps = 1e-3,
  bool allowConstantSingleKf = false,
  double identityValue = 0.0,
}) {
  if (frames.isEmpty || values.isEmpty) return;
  bool varies = false;
  final double first = values.first;
  for (int i = 1; i < values.length; i++) {
    if ((values[i] - first).abs() > eps) {
      varies = true;
      break;
    }
  }
  if (!varies) {
    if (allowConstantSingleKf && (first - identityValue).abs() > eps) {
      ctx.anim.tracks.add(
        IrTrack(
          targetKind: target.kind,
          compositionIndex: target.compIdx,
          targetId: target.id,
          property: property,
          valueType: KeyframeValueType.scalar,
          keyframes: <IrKeyframe>[
            IrKeyframe(
              frame: frames.first,
              valueType: KeyframeValueType.scalar,
              interpolation: InterpolationMode.hold,
              scalarValue: first,
            ),
          ],
        ),
      );
    }
    return;
  }
  final List<int> kept = _rdpKeepIndices(
    frames,
    (int i, int a, int b, double u) =>
        (values[i] - (values[a] + (values[b] - values[a]) * u)).abs(),
    eps,
  );
  _addIrTrack(
    ctx,
    target,
    property,
    KeyframeValueType.scalar,
    <IrKeyframe>[
      for (final int idx in kept)
        IrKeyframe(
          frame: frames[idx],
          valueType: KeyframeValueType.scalar,
          interpolation: InterpolationMode.linear,
          scalarValue: values[idx],
        ),
    ],
  );
}

void _emitPrunedVec2Track(
  _LottieContext ctx,
  _TrackTarget target,
  AnimatedProperty property,
  List<double> frames,
  List<(double, double)> values, {
  double eps = 0.05,
}) {
  if (frames.length <= 1) return;
  bool varies = false;
  final (double fx, double fy) = values.first;
  for (int i = 1; i < values.length; i++) {
    if ((values[i].$1 - fx).abs() > eps || (values[i].$2 - fy).abs() > eps) {
      varies = true;
      break;
    }
  }
  if (!varies) return;
  final List<int> kept = _rdpKeepIndices(
    frames,
    (int i, int a, int b, double u) {
      final double ix = values[a].$1 + (values[b].$1 - values[a].$1) * u;
      final double iy = values[a].$2 + (values[b].$2 - values[a].$2) * u;
      return math.max((values[i].$1 - ix).abs(), (values[i].$2 - iy).abs());
    },
    eps,
  );
  _addIrTrack(
    ctx,
    target,
    property,
    KeyframeValueType.vec2,
    <IrKeyframe>[
      for (final int idx in kept)
        IrKeyframe(
          frame: frames[idx],
          valueType: KeyframeValueType.vec2,
          interpolation: InterpolationMode.linear,
          vec2X: values[idx].$1,
          vec2Y: values[idx].$2,
        ),
    ],
  );
}

void _emitPrunedColorTrack(
  _LottieContext ctx,
  int paintId,
  List<double> frames,
  List<int> colors,
) {
  if (frames.length <= 1) return;
  final int first = colors.first;
  if (!colors.any((int c) => c != first)) return;
  final List<int> kept = _rdpKeepIndices(
    frames,
    (int i, int a, int b, double u) =>
        _maxArgbChannelDiff(colors[i], _lerpArgbColor(colors[a], colors[b], u))
            .toDouble(),
    1.5,
  );
  _addIrTrack(
    ctx,
    (kind: TrackTargetKind.paint, id: paintId, compIdx: 0),
    AnimatedProperty.color,
    KeyframeValueType.color,
    <IrKeyframe>[
      for (final int idx in kept)
        IrKeyframe(
          frame: frames[idx],
          valueType: KeyframeValueType.color,
          interpolation: InterpolationMode.linear,
          colorValue: colors[idx],
        ),
    ],
  );
}

int _maxArgbChannelDiff(int a, int b) {
  final int da = (((a >>> 24) & 0xFF) - ((b >>> 24) & 0xFF)).abs();
  final int dr = (((a >>> 16) & 0xFF) - ((b >>> 16) & 0xFF)).abs();
  final int dg = (((a >>> 8) & 0xFF) - ((b >>> 8) & 0xFF)).abs();
  final int db = ((a & 0xFF) - (b & 0xFF)).abs();
  return math.max(math.max(da, dr), math.max(dg, db));
}

// ---------------------------------------------------------------------------
// Whole-text vs per-character / per-run dispatcher
// ---------------------------------------------------------------------------

bool _areAnimatorsWholeTextUniform(
  List<_TextAnimator> animators,
  List<_TextUnitMap> unitMaps,
) {
  for (int i = 0; i < animators.length; i++) {
    if (!_isSingleAnimatorWholeTextUniform(
        animators[i], unitMaps[i].totalUnits)) {
      return false;
    }
  }
  return true;
}

bool _isSingleAnimatorWholeTextUniform(_TextAnimator a, int total) {
  final _TextRangeSelector s = a.selector;
  if (s.shape != 1 || s.randomize) return false;
  if (_isAnyPropAnimated(<Map<String, Object?>?>[
    s.startProp,
    s.endProp,
    s.offsetProp,
    a.trackingProp,
  ])) {
    return false;
  }
  final double sVal = _staticScalar(s.startProp, 0.0);
  final double eVal =
      _staticScalar(s.endProp, s.units == 1 ? 100.0 : total.toDouble());
  final double oVal = _staticScalar(s.offsetProp, 0.0);
  final double sIdx =
      s.units == 1 ? ((sVal + oVal) * 0.01) * total : (sVal + oVal);
  final double eIdx =
      s.units == 1 ? ((eVal + oVal) * 0.01) * total : (eVal + oVal);
  return math.min(sIdx, eIdx) <= 1e-3 && math.max(sIdx, eIdx) >= total - 1e-3;
}

bool _isAnyPropAnimated(List<Map<String, Object?>?> props) =>
    props.any((Map<String, Object?>? p) => p != null && _isAnimatedProp(p));

void _compileAnimatedTextLayer(
  _TextLayerSpec spec,
  List<(double frame, Map<String, Object?> docMap)> textKeyframes,
  List<_TextAnimator> animators,
  IrNode node,
  int compIdx,
  _LottieContext ctx,
) {
  final List<_TextUnitMap> unitMaps = <_TextUnitMap>[
    for (final _TextAnimator a in animators)
      _buildTextUnitMap(
        spec.text,
        a.selector.basedOn,
        randomize: a.selector.randomize,
      ),
  ];
  final List<double> sampleFrames =
      _collectTextAnimatorSampleFrames(animators, ctx);

  if (_areAnimatorsWholeTextUniform(animators, unitMaps)) {
    _compileWholeTextAnimated(
      spec,
      textKeyframes,
      animators,
      unitMaps,
      sampleFrames,
      node,
      compIdx,
      ctx,
    );
    return;
  }

  if (!spec.hasAnimatedKeyframes && _canCompileVectorGlyphs(spec, ctx)) {
    _compilePerCharGlyphText(
      spec,
      animators,
      unitMaps,
      sampleFrames,
      node,
      compIdx,
      ctx,
    );
    return;
  }

  _compilePerRunSystemFontText(
    spec,
    animators,
    unitMaps,
    sampleFrames,
    node,
    compIdx,
    ctx,
  );
}

// ---------------------------------------------------------------------------
// Path 1: Whole-text uniform animator lowering
// ---------------------------------------------------------------------------

void _compileWholeTextAnimated(
  _TextLayerSpec spec,
  List<(double frame, Map<String, Object?> docMap)> textKeyframes,
  List<_TextAnimator> animators,
  List<_TextUnitMap> unitMaps,
  List<double> sampleFrames,
  IrNode node,
  int compIdx,
  _LottieContext ctx,
) {
  final _TextBasePaintSpec base = _extractBasePaintSpec(spec, ctx);
  final List<_TextAnimEval> evals = <_TextAnimEval>[
    for (final double f in sampleFrames)
      _evalTextAnimatorsAt(animators, unitMaps, 0, f, base),
  ];
  final _TextAnimEval first = evals.first;

  // Apply fill / stroke paint updates & animated tracks.
  int? fillPaintId = spec.fillPaintId;
  int? strokePaintId = spec.strokePaintId;
  if (animators.any(_textAnimatorAffectsFill)) {
    fillPaintId ??= _addDefaultTextPaint(ctx, CodecPaintStyle.fill);
    _applyAnimEvalsToPaint(
      fillPaintId,
      sampleFrames,
      evals,
      isStroke: false,
      ctx: ctx,
    );
  }
  if (animators.any(_textAnimatorAffectsStroke) &&
      evals.any((_TextAnimEval e) => e.hasStroke)) {
    strokePaintId ??= _addDefaultTextPaint(ctx, CodecPaintStyle.stroke);
    _applyAnimEvalsToPaint(
      strokePaintId,
      sampleFrames,
      evals,
      isStroke: true,
      ctx: ctx,
    );
  }

  final _TextLayerSpec updatedSpec = (
    text: spec.text,
    hasAnimatedKeyframes: spec.hasAnimatedKeyframes,
    size: spec.size,
    fontName: spec.fontName,
    fontFamily: spec.fontFamily,
    fontStyle: spec.fontStyle,
    lottieJustify: spec.lottieJustify,
    irTextAlign: spec.irTextAlign,
    glyphTrackingPx: spec.glyphTrackingPx + first.trackingDelta,
    trackingPx: spec.trackingPx + first.trackingDelta * spec.size / 100.0,
    lineHeightPx: spec.lineHeightPx,
    baselineShift: spec.baselineShift,
    hasBox: spec.hasBox,
    boxX: spec.boxX,
    boxY: spec.boxY,
    boxW: spec.boxW,
    boxH: spec.boxH,
    strokeOverFill: spec.strokeOverFill,
    fillPaintId: fillPaintId,
    strokePaintId: strokePaintId,
  );

  // Wrap payload in a child transform/opacity node so layer `ks` tracks on
  // `node` remain untouched and compose cleanly with animator properties.
  final IrComposition comp = ctx.doc.compositions[compIdx];
  node.kind = NodeKind.group;
  final IrNode wrapper = IrNode(
    id: comp.nodes.length,
    kind: NodeKind.text,
    parentId: node.id,
    inFrame: -1e9,
    outFrame: 1e9,
    opacity: first.opacity,
    transform: IrTransform(
      posX: first.dx,
      posY: first.dy,
      anchorX: first.anchorX,
      anchorY: first.anchorY,
      scaleX: first.scaleX,
      scaleY: first.scaleY,
      rotation: first.rotationRad,
    ),
  );
  comp.nodes.add(wrapper);
  _emitNodeAnimatorTracks(
    wrapper.id,
    compIdx,
    sampleFrames,
    evals,
    basePos: (0.0, 0.0),
    baseScale: 1.0,
    ctx: ctx,
  );
  _compileTextPayload(updatedSpec, textKeyframes, wrapper, compIdx, ctx);
}

int _addDefaultTextPaint(_LottieContext ctx, CodecPaintStyle style) {
  final int pid = ctx.doc.paints.length;
  ctx.doc.paints.add(
    IrPaint(
      style: style,
      color: 0xFF000000,
      strokeWidth: style == CodecPaintStyle.stroke ? 0.0 : 1.0,
    ),
  );
  return pid;
}

void _applyAnimEvalsToPaint(
  int paintId,
  List<double> frames,
  List<_TextAnimEval> evals, {
  required bool isStroke,
  required _LottieContext ctx,
}) {
  final IrPaint p = ctx.doc.paints[paintId];
  final _TextAnimEval first = evals.first;
  if (isStroke) {
    p.color = first.strokeColor;
    p.strokeWidth = first.strokeWidth;
    _emitPrunedColorTrack(
      ctx,
      paintId,
      frames,
      <int>[for (final _TextAnimEval e in evals) e.strokeColor],
    );
    _emitPrunedScalarTrack(
      ctx,
      (kind: TrackTargetKind.paint, id: paintId, compIdx: 0),
      AnimatedProperty.strokeWidth,
      frames,
      <double>[for (final _TextAnimEval e in evals) e.strokeWidth],
      eps: 0.02,
    );
    return;
  }
  p.color = first.fillColor;
  p.opacity = first.fillOpacity;
  _emitPrunedColorTrack(
    ctx,
    paintId,
    frames,
    <int>[for (final _TextAnimEval e in evals) e.fillColor],
  );
  _emitPrunedScalarTrack(
    ctx,
    (kind: TrackTargetKind.paint, id: paintId, compIdx: 0),
    AnimatedProperty.opacity,
    frames,
    <double>[for (final _TextAnimEval e in evals) e.fillOpacity],
    eps: 1e-3,
  );
}

void _emitNodeAnimatorTracks(
  int nodeId,
  int compIdx,
  List<double> frames,
  List<_TextAnimEval> evals, {
  required (double, double) basePos,
  required double baseScale,
  List<double>? trackingDxByFrame,
  required _LottieContext ctx,
}) {
  final _TrackTarget target = (
    kind: TrackTargetKind.node,
    id: nodeId,
    compIdx: compIdx,
  );
  _emitPrunedVec2Track(
    ctx,
    target,
    AnimatedProperty.position,
    frames,
    <(double, double)>[
      for (int i = 0; i < evals.length; i++)
        (
          basePos.$1 + evals[i].dx + (trackingDxByFrame?[i] ?? 0.0),
          basePos.$2 + evals[i].dy,
        ),
    ],
  );
  _emitPrunedVec2Track(
    ctx,
    target,
    AnimatedProperty.anchor,
    frames,
    <(double, double)>[
      for (final _TextAnimEval e in evals) (e.anchorX, e.anchorY),
    ],
  );
  _emitPrunedVec2Track(
    ctx,
    target,
    AnimatedProperty.scale,
    frames,
    <(double, double)>[
      for (final _TextAnimEval e in evals)
        (baseScale * e.scaleX, baseScale * e.scaleY),
    ],
    eps: 1e-3,
  );
  _emitPrunedScalarTrack(
    ctx,
    target,
    AnimatedProperty.rotation,
    frames,
    <double>[for (final _TextAnimEval e in evals) e.rotationRad],
    eps: 1e-3,
  );
  _emitPrunedScalarTrack(
    ctx,
    target,
    AnimatedProperty.opacity,
    frames,
    <double>[for (final _TextAnimEval e in evals) e.opacity],
    eps: 1e-3,
  );
}

// ---------------------------------------------------------------------------
// Path 2: Per-character vector glyph animator lowering
// ---------------------------------------------------------------------------

void _compilePerCharGlyphText(
  _TextLayerSpec spec,
  List<_TextAnimator> animators,
  List<_TextUnitMap> unitMaps,
  List<double> sampleFrames,
  IrNode node,
  int compIdx,
  _LottieContext ctx,
) {
  node.kind = NodeKind.group;
  final _TextBasePaintSpec basePaint = _extractBasePaintSpec(spec, ctx);
  final bool affectsFill = animators.any(_textAnimatorAffectsFill);
  final bool affectsStroke = animators.any(_textAnimatorAffectsStroke);
  final List<String> lines = spec.text.split('\n');
  final double lineStartY = spec.hasBox ? (spec.boxY + spec.lineHeightPx) : 0.0;

  int charOffset = 0;
  for (int li = 0; li < lines.length; li++) {
    final String line = lines[li];
    _emitAnimatedGlyphLine(
      line,
      charOffset: charOffset,
      isLastLine: li == lines.length - 1,
      lineY: lineStartY + li * spec.lineHeightPx - spec.baselineShift,
      spec: spec,
      animators: animators,
      unitMaps: unitMaps,
      sampleFrames: sampleFrames,
      basePaint: basePaint,
      affectsFill: affectsFill,
      affectsStroke: affectsStroke,
      parentNodeId: node.id,
      compIdx: compIdx,
      ctx: ctx,
    );
    charOffset += line.length + 1;
  }
}

void _emitAnimatedGlyphLine(
  String line, {
  required int charOffset,
  required bool isLastLine,
  required double lineY,
  required _TextLayerSpec spec,
  required List<_TextAnimator> animators,
  required List<_TextUnitMap> unitMaps,
  required List<double> sampleFrames,
  required _TextBasePaintSpec basePaint,
  required bool affectsFill,
  required bool affectsStroke,
  required int parentNodeId,
  required int compIdx,
  required _LottieContext ctx,
}) {
  final IrComposition comp = ctx.doc.compositions[compIdx];
  final double fontScale = spec.size / 100.0;
  final (
    :double startX,
    :double extraSpaceGap,
    :double extraCharGap,
  ) = _layoutGlyphTextLineMetrics(line, spec, ctx, isLastLine: isLastLine);

  final List<List<_TextAnimEval>> evalsByChar = <List<_TextAnimEval>>[
    for (int ci = 0; ci < line.length; ci++)
      <_TextAnimEval>[
        for (final double f in sampleFrames)
          _evalTextAnimatorsAt(
            animators,
            unitMaps,
            charOffset + ci,
            f,
            basePaint,
          ),
      ],
  ];
  final List<List<double>> trackingDxByChar = _computeLineTrackingOffsets(
    evalsByChar,
    sampleFrames.length,
    trackingScale: 1.0,
    irTextAlign: spec.irTextAlign,
  );

  double cursorX = startX;
  for (int ci = 0; ci < line.length; ci++) {
    final String ch = line[ci];
    final _LottieGlyph? g = _lookupTextGlyph(spec, ch, ctx);
    if (g != null && g.shapes.isNotEmpty) {
      final List<_TextAnimEval> charEvals = evalsByChar[ci];
      final List<double> charTrackDx = trackingDxByChar[ci];
      final _TextAnimEval first = charEvals.first;
      final List<int> charPaints = _resolveCharPaints(
        spec,
        basePaint,
        charEvals,
        sampleFrames,
        affectsFill: affectsFill,
        affectsStroke: affectsStroke,
        ctx: ctx,
      );
      final int gNodeId = comp.nodes.length;
      comp.nodes.add(
        IrNode(
          id: gNodeId,
          kind: NodeKind.group,
          parentId: parentNodeId,
          opacity: first.opacity,
          transform: IrTransform(
            posX: cursorX + first.dx + charTrackDx.first,
            posY: lineY + first.dy,
            anchorX: first.anchorX,
            anchorY: first.anchorY,
            scaleX: fontScale * first.scaleX,
            scaleY: fontScale * first.scaleY,
            rotation: first.rotationRad,
          ),
        ),
      );
      _emitNodeAnimatorTracks(
        gNodeId,
        compIdx,
        sampleFrames,
        charEvals,
        basePos: (cursorX, lineY),
        baseScale: fontScale,
        trackingDxByFrame: charTrackDx,
        ctx: ctx,
      );
      _compileShapeItems(
        g.shapes,
        gNodeId,
        compIdx,
        ctx,
        frontPaints: charPaints,
      );
    }
    cursorX += _glyphAdvancePx(
      g,
      ch,
      fontScale,
      spec,
      extraSpaceGap: extraSpaceGap,
      extraCharGap: extraCharGap,
    );
  }
}

List<List<double>> _computeLineTrackingOffsets(
  List<List<_TextAnimEval>> evalsByUnit,
  int frameCount, {
  required double trackingScale,
  required int irTextAlign,
}) {
  final int n = evalsByUnit.length;
  final List<List<double>> out = List<List<double>>.generate(
    n,
    (_) => List<double>.filled(frameCount, 0.0),
  );
  if (n <= 1) return out;
  for (int fi = 0; fi < frameCount; fi++) {
    double cum = 0.0;
    for (int ui = 0; ui < n; ui++) {
      out[ui][fi] = cum;
      if (ui + 1 < n) {
        cum += evalsByUnit[ui][fi].trackingDelta * trackingScale;
      }
    }
    if (cum.abs() <= 1e-6 || irTextAlign == 0) continue;
    final double shift = irTextAlign == 1 ? -cum * 0.5 : -cum;
    for (int ui = 0; ui < n; ui++) {
      out[ui][fi] += shift;
    }
  }
  return out;
}

List<int> _resolveCharPaints(
  _TextLayerSpec spec,
  _TextBasePaintSpec base,
  List<_TextAnimEval> evals,
  List<double> frames, {
  required bool affectsFill,
  required bool affectsStroke,
  required _LottieContext ctx,
}) {
  final (int? fillId, int? strokeId) = _resolveRunPaintIds(
    spec,
    base,
    evals,
    frames,
    affectsFill: affectsFill,
    affectsStroke: affectsStroke,
    ctx: ctx,
  );
  return <int>[
    if (!spec.strokeOverFill && strokeId != null) strokeId,
    if (fillId != null) fillId,
    if (spec.strokeOverFill && strokeId != null) strokeId,
  ];
}

(int?, int?) _resolveRunPaintIds(
  _TextLayerSpec spec,
  _TextBasePaintSpec base,
  List<_TextAnimEval> evals,
  List<double> frames, {
  required bool affectsFill,
  required bool affectsStroke,
  required _LottieContext ctx,
}) {
  int? fillId = spec.fillPaintId;
  if (affectsFill &&
      evals.any(
        (_TextAnimEval e) =>
            e.fillColor != base.fillColor ||
            (e.fillOpacity - base.fillOpacity).abs() > 1e-3,
      )) {
    fillId = _addDefaultTextPaint(ctx, CodecPaintStyle.fill);
    _applyAnimEvalsToPaint(fillId, frames, evals, isStroke: false, ctx: ctx);
  }
  int? strokeId = spec.strokePaintId;
  if (affectsStroke &&
      evals.any(
        (_TextAnimEval e) =>
            e.hasStroke &&
            (!base.hasStroke ||
                e.strokeColor != base.strokeColor ||
                (e.strokeWidth - base.strokeWidth).abs() > 1e-3),
      )) {
    strokeId = _addDefaultTextPaint(ctx, CodecPaintStyle.stroke);
    _applyAnimEvalsToPaint(strokeId, frames, evals, isStroke: true, ctx: ctx);
  }
  return (fillId, strokeId);
}

// ---------------------------------------------------------------------------
// Path 3: Per-run system-font animator lowering (`IrTextRun` + `textRun` tracks)
// ---------------------------------------------------------------------------

void _compilePerRunSystemFontText(
  _TextLayerSpec spec,
  List<_TextAnimator> animators,
  List<_TextUnitMap> unitMaps,
  List<double> sampleFrames,
  IrNode node,
  int compIdx,
  _LottieContext ctx,
) {
  final (double offsetX, double offsetY) = _systemFontTextOffset(spec);
  final _TextBasePaintSpec basePaint = _extractBasePaintSpec(spec, ctx);
  final bool affectsFill = animators.any(_textAnimatorAffectsFill);
  final bool affectsStroke = animators.any(_textAnimatorAffectsStroke);
  final bool allLinesOnly =
      animators.every((_TextAnimator a) => a.selector.basedOn == 4);
  final bool allWordsOnly = animators.every(
        (_TextAnimator a) => a.selector.basedOn == 3,
      ) &&
      !animators.any((_TextAnimator a) => a.trackingProp != null);

  final List<String> lines = spec.text.split('\n');
  final IrComposition comp = ctx.doc.compositions[compIdx];
  final bool multiLineOrOffset =
      lines.length > 1 || offsetX.abs() > 1e-4 || offsetY.abs() > 1e-4;
  if (multiLineOrOffset) node.kind = NodeKind.group;

  int charOffset = 0;
  for (int li = 0; li < lines.length; li++) {
    final String line = lines[li];
    if (line.isNotEmpty) {
      final int tcId = _buildAnimatedSystemFontLineConfig(
        line,
        charOffset: charOffset,
        spec: spec,
        animators: animators,
        unitMaps: unitMaps,
        sampleFrames: sampleFrames,
        basePaint: basePaint,
        affectsFill: affectsFill,
        affectsStroke: affectsStroke,
        allLinesOnly: allLinesOnly,
        allWordsOnly: allWordsOnly,
        compIdx: compIdx,
        ctx: ctx,
      );
      if (multiLineOrOffset) {
        _addOffsetTextChildNode(
          comp,
          node.id,
          tcId,
          (offsetX, offsetY + li * spec.lineHeightPx),
        );
      } else {
        node.textConfigId = tcId;
      }
    }
    charOffset += line.length + 1;
  }
}

List<(String text, int repCharOffset)> _partitionLineIntoRuns(
  String line,
  int charOffset, {
  required bool allLinesOnly,
  required bool allWordsOnly,
}) {
  if (allLinesOnly) return <(String, int)>[(line, charOffset)];
  if (allWordsOnly) {
    final List<(String, int)> wordRuns = <(String, int)>[];
    int i = 0;
    while (i < line.length) {
      final int start = i;
      final bool isWs = _isTextSpaceOrNewline(line[i]);
      while (i < line.length && _isTextSpaceOrNewline(line[i]) == isWs) {
        i++;
      }
      wordRuns.add((line.substring(start, i), charOffset + start));
    }
    if (wordRuns.length <= 64) return wordRuns;
  }
  final int stride = line.length > 64 ? ((line.length + 63) ~/ 64) : 1;
  return <(String, int)>[
    for (int i = 0; i < line.length; i += stride)
      (
        line.substring(i, math.min(i + stride, line.length)),
        charOffset + i,
      ),
  ];
}

int _buildAnimatedSystemFontLineConfig(
  String line, {
  required int charOffset,
  required _TextLayerSpec spec,
  required List<_TextAnimator> animators,
  required List<_TextUnitMap> unitMaps,
  required List<double> sampleFrames,
  required _TextBasePaintSpec basePaint,
  required bool affectsFill,
  required bool affectsStroke,
  required bool allLinesOnly,
  required bool allWordsOnly,
  required int compIdx,
  required _LottieContext ctx,
}) {
  final List<(String text, int repCharIdx)> runSpecs = _partitionLineIntoRuns(
    line,
    charOffset,
    allLinesOnly: allLinesOnly,
    allWordsOnly: allWordsOnly,
  );
  final List<List<_TextAnimEval>> evalsByRun = <List<_TextAnimEval>>[
    for (final (_, int repCharIdx) in runSpecs)
      <_TextAnimEval>[
        for (final double f in sampleFrames)
          _evalTextAnimatorsAt(animators, unitMaps, repCharIdx, f, basePaint),
      ],
  ];
  final List<List<double>> trackDxByRun = _computeLineTrackingOffsets(
    evalsByRun,
    sampleFrames.length,
    trackingScale: spec.size / 100.0,
    irTextAlign: spec.irTextAlign,
  );

  final String lowerStyle =
      '${spec.fontName ?? ''} ${spec.fontStyle}'.toLowerCase();
  final int fontWeight = _inferFontWeight(lowerStyle);
  final bool italic =
      lowerStyle.contains('italic') || lowerStyle.contains('oblique');
  final String? fontFamily =
      spec.fontFamily.isNotEmpty ? spec.fontFamily : spec.fontName;
  final int tcId = ctx.doc.textConfigs.length;

  final List<IrTextRun> runs = <IrTextRun>[];
  for (int ri = 0; ri < runSpecs.length; ri++) {
    final (int? fillId, int? strokeId) = _resolveRunPaintIds(
      spec,
      basePaint,
      evalsByRun[ri],
      sampleFrames,
      affectsFill: affectsFill,
      affectsStroke: affectsStroke,
      ctx: ctx,
    );
    runs.add(
      IrTextRun(
        text: runSpecs[ri].$1,
        fontFamily: fontFamily,
        fontSize: spec.size,
        fontWeight: fontWeight,
        italic: italic,
        letterSpacing: spec.trackingPx,
        fillPaintId: fillId,
        strokePaintId: strokeId,
        strokeFirst: !spec.strokeOverFill,
      ),
    );
    _emitTextRunModifierTracks(
      tcId,
      ri,
      compIdx,
      sampleFrames,
      evalsByRun[ri],
      trackDxByRun[ri],
      ctx,
    );
  }

  ctx.doc.textConfigs.add(
    IrTextConfig(
      text: line,
      fontFamily: fontFamily,
      fontSize: spec.size,
      fontWeight: fontWeight,
      italic: italic,
      letterSpacing: spec.trackingPx,
      lineHeight: spec.size > 1e-4 ? spec.lineHeightPx / spec.size : 1.2,
      textAlign: spec.irTextAlign,
      fillPaintId: spec.fillPaintId,
      strokePaintId: spec.strokePaintId,
      boxWidth: spec.boxW,
      boxHeight: spec.boxH,
      strokeFirst: !spec.strokeOverFill,
      runs: runs,
    ),
  );
  return tcId;
}

void _emitTextRunModifierTracks(
  int tcId,
  int runIdx,
  int compIdx,
  List<double> frames,
  List<_TextAnimEval> evals,
  List<double> trackDx,
  _LottieContext ctx,
) {
  final _TrackTarget target = (
    kind: TrackTargetKind.textRun,
    id: (tcId << 6) | (runIdx & 0x3F),
    compIdx: compIdx,
  );
  _emitPrunedScalarTrack(
    ctx,
    target,
    AnimatedProperty.positionX,
    frames,
    <double>[for (int i = 0; i < evals.length; i++) evals[i].dx + trackDx[i]],
    eps: 0.05,
    allowConstantSingleKf: true,
    identityValue: 0.0,
  );
  _emitPrunedScalarTrack(
    ctx,
    target,
    AnimatedProperty.positionY,
    frames,
    <double>[for (final _TextAnimEval e in evals) e.dy],
    eps: 0.05,
    allowConstantSingleKf: true,
    identityValue: 0.0,
  );
  _emitPrunedScalarTrack(
    ctx,
    target,
    AnimatedProperty.scaleX,
    frames,
    <double>[for (final _TextAnimEval e in evals) e.scaleX],
    eps: 1e-3,
    allowConstantSingleKf: true,
    identityValue: 1.0,
  );
  _emitPrunedScalarTrack(
    ctx,
    target,
    AnimatedProperty.scaleY,
    frames,
    <double>[for (final _TextAnimEval e in evals) e.scaleY],
    eps: 1e-3,
    allowConstantSingleKf: true,
    identityValue: 1.0,
  );
  _emitPrunedScalarTrack(
    ctx,
    target,
    AnimatedProperty.rotation,
    frames,
    <double>[for (final _TextAnimEval e in evals) e.rotationRad],
    eps: 1e-3,
    allowConstantSingleKf: true,
    identityValue: 0.0,
  );
  _emitPrunedScalarTrack(
    ctx,
    target,
    AnimatedProperty.opacity,
    frames,
    <double>[for (final _TextAnimEval e in evals) e.opacity],
    eps: 1e-3,
    allowConstantSingleKf: true,
    identityValue: 1.0,
  );
}
