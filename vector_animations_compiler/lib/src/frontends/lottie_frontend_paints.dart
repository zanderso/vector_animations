// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'lottie_frontend.dart';

typedef _RgbStop = (double t, double r, double g, double b);
typedef _AlphaStop = (double t, double a);

typedef _StrokeDashes = ({
  List<double> dashes,
  List<Map<String, Object?>?> dashProps,
  double dashOffset,
  Map<String, Object?>? dashOffsetProp,
});

typedef _GradientEndpoints = ({
  Map<String, Object?>? sProp,
  Map<String, Object?>? eProp,
  Map<String, Object?>? hProp,
  Map<String, Object?>? aProp,
  double sx,
  double sy,
  double ex,
  double ey,
  double staticHLen,
  double staticHAngDeg,
});

int _compileFill(Map<String, Object?> raw, _LottieContext ctx) =>
    _compileFillPaint(
      raw,
      ctx,
      color: _staticColor(raw['c'], 0xFFFFFFFF),
      animateColor: true,
    );

int _compileGradientFill(Map<String, Object?> raw, _LottieContext ctx) =>
    _compileFillPaint(
      raw,
      ctx,
      color: 0xFFFFFFFF,
      shaderId: _compileGradientShader(raw, ctx),
      animateColor: false,
    );

int _compileFillPaint(
  Map<String, Object?> raw,
  _LottieContext ctx, {
  required int color,
  int? shaderId,
  required bool animateColor,
}) {
  final int pid = ctx.doc.paints.length;
  ctx.fillRuleByPaintId[pid] =
      _int(raw['r'], 1) == 2 ? PathFillRule.evenOdd : PathFillRule.nonZero;
  ctx.doc.paints.add(
    IrPaint(
      style: CodecPaintStyle.fill,
      color: color,
      opacity: _staticScalar(raw['o'], 100.0) / 100.0,
      blendMode: _mapBlendMode(_int(raw['bm'], 0)),
      shaderId: shaderId,
    ),
  );
  _attachPaintColorAndOpacityTracks(raw, pid, ctx, animateColor: animateColor);
  return pid;
}

void _attachPaintColorAndOpacityTracks(
  Map<String, Object?> raw,
  int pid,
  _LottieContext ctx, {
  required bool animateColor,
}) {
  if (animateColor) {
    _parseColorProperty(raw['c'], TrackTargetKind.paint, pid, ctx);
  }
  _parseScalarProperty(
    raw['o'],
    TrackTargetKind.paint,
    pid,
    AnimatedProperty.opacity,
    scale: 0.01,
    ctx: ctx,
  );
}

int _compileStroke(Map<String, Object?> raw, _LottieContext ctx) =>
    _compileStrokePaint(
      raw,
      ctx,
      color: _staticColor(raw['c'], 0xFFFFFFFF),
      animateColor: true,
    );

int _compileGradientStroke(Map<String, Object?> raw, _LottieContext ctx) =>
    _compileStrokePaint(
      raw,
      ctx,
      color: 0xFFFFFFFF,
      shaderId: _compileGradientShader(raw, ctx),
      animateColor: false,
    );

int _compileStrokePaint(
  Map<String, Object?> raw,
  _LottieContext ctx, {
  required int color,
  int? shaderId,
  required bool animateColor,
}) {
  final _StrokeDashes dashInfo = _parseStrokeDashes(raw['d']);
  final int pid = ctx.doc.paints.length;
  ctx.doc.paints.add(
    IrPaint(
      style: CodecPaintStyle.stroke,
      color: color,
      opacity: _staticScalar(raw['o'], 100.0) / 100.0,
      blendMode: _mapBlendMode(_int(raw['bm'], 0)),
      shaderId: shaderId,
      strokeWidth: _staticScalar(raw['w'], 1.0),
      strokeCap: switch (_int(raw['lc'], 1)) {
        2 => CodecStrokeCap.round,
        3 => CodecStrokeCap.square,
        _ => CodecStrokeCap.butt,
      },
      strokeJoin: switch (_int(raw['lj'], 1)) {
        2 => CodecStrokeJoin.round,
        3 => CodecStrokeJoin.bevel,
        _ => CodecStrokeJoin.miter,
      },
      miterLimit: _num(raw['ml'], 4.0),
      dashArray: dashInfo.dashes.isEmpty ? null : dashInfo.dashes,
      dashOffset: dashInfo.dashOffset,
    ),
  );
  _attachPaintColorAndOpacityTracks(raw, pid, ctx, animateColor: animateColor);
  _parseScalarProperty(
    raw['w'],
    TrackTargetKind.paint,
    pid,
    AnimatedProperty.strokeWidth,
    ctx: ctx,
  );
  _parseScalarProperty(
    dashInfo.dashOffsetProp,
    TrackTargetKind.paint,
    pid,
    AnimatedProperty.dashOffset,
    ctx: ctx,
  );
  _emitAnimatedDashArrayTrack(dashInfo.dashProps, dashInfo.dashes, pid, ctx);
  return pid;
}

_StrokeDashes _parseStrokeDashes(Object? rawDashes) {
  final List<double> dashes = <double>[];
  final List<Map<String, Object?>?> dashProps = <Map<String, Object?>?>[];
  double dashOffset = 0.0;
  Map<String, Object?>? dashOffsetProp;
  for (final Object? dItem in _list(rawDashes)) {
    if (dItem is! Map<String, Object?>) continue;
    final String n = (dItem['n'] as String?) ?? '';
    final Object? v = dItem['v'];
    if (n == 'o') {
      dashOffset = _staticScalar(v, 0.0);
      if (v is Map<String, Object?>) dashOffsetProp = v;
    } else {
      dashes.add(_staticScalar(v, 4.0));
      dashProps.add(v as Map<String, Object?>?);
    }
  }
  return (
    dashes: dashes,
    dashProps: dashProps,
    dashOffset: dashOffset,
    dashOffsetProp: dashOffsetProp,
  );
}

void _emitAnimatedDashArrayTrack(
  List<Map<String, Object?>?> dashProps,
  List<double> staticDashes,
  int paintId,
  _LottieContext ctx,
) {
  if (dashProps.isEmpty) return;
  final Set<double> knotSet = <double>{};
  for (final Map<String, Object?>? p in dashProps) {
    _collectPropKnots(p, knotSet);
  }
  if (knotSet.length < 2) return;

  final List<double> knots = _buildSubdividedSampleFrames(
    knotSet,
    stepFrames: 6.0,
    minSteps: 1,
    maxSteps: 24,
  );
  final List<IrKeyframe> outKfs = <IrKeyframe>[
    for (final double f in knots)
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.floatList,
        interpolation: InterpolationMode.linear,
        floatListValue: <double>[
          for (int di = 0; di < dashProps.length; di++)
            math.max(
              0.0,
              _sampleAnimatedScalar(
                dashProps[di],
                f,
                di < staticDashes.length ? staticDashes[di] : 4.0,
              ),
            ),
        ],
      ),
  ];
  ctx.anim.tracks.add(
    IrTrack(
      targetKind: TrackTargetKind.paint,
      targetId: paintId,
      property: AnimatedProperty.dashArray,
      valueType: KeyframeValueType.floatList,
      keyframes: outKfs,
    ),
  );
}

// ---------------------------------------------------------------------------
// Gradient shader compilation & stop expansion
// ---------------------------------------------------------------------------

int _compileGradientShader(Map<String, Object?> raw, _LottieContext ctx) {
  final bool isRadial = _int(raw['t'], 1) == 2;
  final Map<String, Object?> gMap =
      (raw['g'] as Map<String, Object?>?) ?? const <String, Object?>{};
  final int stopCount = _int(gMap['p'], 2);
  final Object? gkRaw = gMap['k'];
  final (List<int> colors, List<double> offsets) =
      _parseLottieGradientStops(_staticFloatList(gkRaw), stopCount);

  final _GradientEndpoints ep = _readGradientEndpoints(raw);
  final bool animateHighlight = isRadial && _shouldAnimateRadialHighlight(ep);

  final double radius = math.sqrt(
    (ep.ex - ep.sx) * (ep.ex - ep.sx) + (ep.ey - ep.sy) * (ep.ey - ep.sy),
  );
  double baseStartX = ep.sx;
  double baseStartY = ep.sy;
  double baseEndX = ep.ex;
  double baseEndY = ep.ey;
  double? focalX;
  double? focalY;
  if (animateHighlight) {
    final (double fx0, double fy0) = _computeRadialFocal(
      (ep.sx, ep.sy),
      (ep.ex, ep.ey),
      ep.staticHLen,
      ep.staticHAngDeg,
    );
    baseStartX = fx0;
    baseStartY = fy0;
    baseEndX = fx0 + (ep.ex - ep.sx);
    baseEndY = fy0 + (ep.ey - ep.sy);
  } else if (isRadial && ep.staticHLen.abs() > 1e-4 && radius > 1e-5) {
    final (double fx, double fy) = _computeRadialFocal(
      (ep.sx, ep.sy),
      (ep.ex, ep.ey),
      ep.staticHLen,
      ep.staticHAngDeg,
    );
    focalX = fx;
    focalY = fy;
  }

  final int sid = ctx.doc.shaders.length;
  ctx.doc.shaders.add(
    IrShader(
      kind: isRadial ? ShaderKind.radialGradient : ShaderKind.linearGradient,
      startX: baseStartX,
      startY: baseStartY,
      endX: baseEndX,
      endY: baseEndY,
      radius: radius,
      focalX: focalX,
      focalY: focalY,
      focalRadius: 0.0,
      colors: colors,
      stops: offsets,
    ),
  );

  // H-LOT-2: Parse animated gradient color & opacity stops (`g.k.a == 1`)
  _emitAnimatedGradientStopsTrack(gkRaw, stopCount, sid, ctx);

  if (animateHighlight) {
    _emitAnimatedGradientHighlightTracks(ep, sid, ctx);
  } else {
    _parseVec2Property(
      ep.sProp,
      TrackTargetKind.shader,
      sid,
      AnimatedProperty.gradientStart,
      ctx: ctx,
    );
    _parseVec2Property(
      ep.eProp,
      TrackTargetKind.shader,
      sid,
      AnimatedProperty.gradientEnd,
      ctx: ctx,
    );
  }
  return sid;
}

_GradientEndpoints _readGradientEndpoints(Map<String, Object?> raw) {
  final (double sx, double sy) = _staticVec2(raw['s'], 0, 0);
  final (double ex, double ey) = _staticVec2(raw['e'], 100, 0);
  return (
    sProp: raw['s'] is Map<String, Object?>
        ? raw['s']! as Map<String, Object?>
        : null,
    eProp: raw['e'] is Map<String, Object?>
        ? raw['e']! as Map<String, Object?>
        : null,
    hProp: raw['h'] is Map<String, Object?>
        ? raw['h']! as Map<String, Object?>
        : null,
    aProp: raw['a'] is Map<String, Object?>
        ? raw['a']! as Map<String, Object?>
        : null,
    sx: sx,
    sy: sy,
    ex: ex,
    ey: ey,
    staticHLen: _staticScalar(raw['h'], 0.0).clamp(-99.0, 99.0),
    staticHAngDeg: _staticScalar(raw['a'], 0.0),
  );
}

(double, double) _computeRadialFocal(
  (double, double) start,
  (double, double) end,
  double hLen,
  double hAngDeg,
) {
  final (double fx, double fy) = start;
  final (double gx, double gy) = end;
  final double r = math.sqrt((gx - fx) * (gx - fx) + (gy - fy) * (gy - fy));
  final double clampedH = hLen.clamp(-99.0, 99.0);
  if (clampedH.abs() <= 1e-4 || r <= 1e-5) return (fx, fy);
  final double focalAngle =
      math.atan2(gy - fy, gx - fx) + hAngDeg * math.pi / 180.0;
  final double dist = r * (clampedH / 100.0);
  return (fx + math.cos(focalAngle) * dist, fy + math.sin(focalAngle) * dist);
}

void _emitAnimatedGradientStopsTrack(
  Object? gkRaw,
  int stopCount,
  int sid,
  _LottieContext ctx,
) {
  final List<Object?>? rawKfs = _animatedRawKeyframes(gkRaw);
  if (rawKfs == null) return;
  final List<({double frame, List<double> vals, _EasingSpec easing})> parsed =
      <({double frame, List<double> vals, _EasingSpec easing})>[];
  int maxAlphaCount = 0;
  for (final _RawKeyframeEntry kf in _iterRawKeyframes(rawKfs)) {
    final Object? src = kf.src;
    if (src is! List<Object?> || src.isEmpty) continue;
    final List<double> vals =
        src.map((Object? e) => _num(e, 0.0)).toList(growable: false);
    final int alphaPairs =
        vals.length > stopCount * 4 ? (vals.length - stopCount * 4) ~/ 2 : 0;
    if (alphaPairs > maxAlphaCount) maxAlphaCount = alphaPairs;
    parsed.add((
      frame: kf.frame,
      vals: vals,
      easing: _parseEasingSpec(kf.item),
    ));
  }
  if (parsed.length <= 1) return;

  // Check whether any keyframe contains non-50% Bodymovin midpoint stops
  // so all keyframes expand with identical stop-list topology.
  final bool expandMidpoints = parsed.any(
    (entry) => _hasNonCenterMidpoint(entry.vals, stopCount),
  );
  final List<IrKeyframe> stopKfs = <IrKeyframe>[];
  for (final entry in parsed) {
    final List<double> packed = _packLottieGradientStops(
      entry.vals,
      stopCount,
      maxAlphaCount,
      expandMidpoints: expandMidpoints,
    );
    if (packed.length < 5) continue;
    final _EasingSpec e = entry.easing;
    stopKfs.add(
      IrKeyframe(
        frame: entry.frame,
        valueType: KeyframeValueType.floatList,
        interpolation: e.mode,
        easingX1: e.x1,
        easingY1: e.y1,
        easingX2: e.x2,
        easingY2: e.y2,
        floatListValue: packed,
      ),
    );
  }
  _addIrTrack(
    ctx,
    (kind: TrackTargetKind.shader, id: sid, compIdx: 0),
    AnimatedProperty.gradientStops,
    KeyframeValueType.floatList,
    stopKfs,
  );
}

void _emitAnimatedGradientHighlightTracks(
  _GradientEndpoints ep,
  int sid,
  _LottieContext ctx,
) {
  // Lower animated radial gradient highlight length `h` / angle `a` into
  // sampled `gradientStart` (moving highlight center) and `gradientEnd`
  // (preserving radial span `R(t)`) tracks so all 3 backends animate cleanly.
  final Set<double> knots = <double>{};
  _collectPropKnots(ep.sProp, knots);
  _collectPropKnots(ep.eProp, knots);
  _collectPropKnots(ep.hProp, knots);
  _collectPropKnots(ep.aProp, knots);
  final List<double> sampleFrames = knots.length >= 2
      ? _buildSubdividedSampleFrames(knots, stepFrames: 2.0, maxSteps: 32)
      : <double>[ctx.doc.inPoint, ctx.doc.outPoint];
  final List<IrKeyframe> startKfs = <IrKeyframe>[];
  final List<IrKeyframe> endKfs = <IrKeyframe>[];
  for (final double f in sampleFrames) {
    final (double fx, double fy) =
        _sampleAnimatedVec2(ep.sProp, f, ep.sx, ep.sy);
    final (double gx, double gy) =
        _sampleAnimatedVec2(ep.eProp, f, ep.ex, ep.ey);
    final double hF = _sampleAnimatedScalar(ep.hProp, f, ep.staticHLen);
    final double aF = _sampleAnimatedScalar(ep.aProp, f, ep.staticHAngDeg);
    final (double focX, double focY) =
        _computeRadialFocal((fx, fy), (gx, gy), hF, aF);
    startKfs.add(
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.vec2,
        interpolation: InterpolationMode.linear,
        vec2X: focX,
        vec2Y: focY,
      ),
    );
    endKfs.add(
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.vec2,
        interpolation: InterpolationMode.linear,
        vec2X: focX + (gx - fx),
        vec2Y: focY + (gy - fy),
      ),
    );
  }
  final _TrackTarget target = (
    kind: TrackTargetKind.shader,
    id: sid,
    compIdx: 0,
  );
  _addIrTrack(ctx, target, AnimatedProperty.gradientStart,
      KeyframeValueType.vec2, startKfs);
  _addIrTrack(ctx, target, AnimatedProperty.gradientEnd, KeyframeValueType.vec2,
      endKfs);
}

({List<_RgbStop> rgb, List<_AlphaStop> alpha}) _extractGradientStopLists(
  List<double> stopValues,
  int stopCount,
) {
  final List<_RgbStop> rgbStops = <_RgbStop>[
    for (int i = 0; i < stopCount && i * 4 + 3 < stopValues.length; i++)
      (
        stopValues[i * 4].clamp(0.0, 1.0),
        stopValues[i * 4 + 1].clamp(0.0, 1.0),
        stopValues[i * 4 + 2].clamp(0.0, 1.0),
        stopValues[i * 4 + 3].clamp(0.0, 1.0),
      ),
  ];
  final int alphaStart = stopCount * 4;
  final List<_AlphaStop> alphaStops = <_AlphaStop>[
    for (int i = alphaStart; i + 1 < stopValues.length; i += 2)
      (
        stopValues[i].clamp(0.0, 1.0),
        stopValues[i + 1].clamp(0.0, 1.0),
      ),
  ];
  return (rgb: rgbStops, alpha: alphaStops);
}

/// Checks whether a `2N-1` RGB stop list consists of Bodymovin 50/50 midpoint
/// stops and whether any odd midpoint deviates from `0.5`.
({bool isMidpointList, bool anySkewed}) _classifyMidpointRgbStops(
  List<_RgbStop> rgbStops,
) {
  final int n = rgbStops.length;
  if (n < 3 || n.isEven) return (isMidpointList: false, anySkewed: false);
  bool anySkewed = false;
  for (int i = 1; i + 1 < n; i += 2) {
    final (double t0, double r0, double g0, double b0) = rgbStops[i - 1];
    final (double tm, double rm, double gm, double bm) = rgbStops[i];
    final (double t1, double r1, double g1, double b1) = rgbStops[i + 1];
    if ((rm - (r0 + r1) * 0.5).abs() > 0.015 ||
        (gm - (g0 + g1) * 0.5).abs() > 0.015 ||
        (bm - (b0 + b1) * 0.5).abs() > 0.015) {
      return (isMidpointList: false, anySkewed: false);
    }
    final double span = t1 - t0;
    if (span > 1e-4) {
      final double m = (tm - t0) / span;
      if ((m - 0.5).abs() > 0.015 && m > 0.01 && m < 0.99) {
        anySkewed = true;
      }
    }
  }
  return (isMidpointList: true, anySkewed: anySkewed);
}

/// Detects whether a Bodymovin-exported `2N-1` RGB stop list contains any
/// odd-indexed AE midpoint stop whose color is `(c[i-1] + c[i+1]) / 2` and
/// whose relative offset deviates from `0.5`.
bool _hasNonCenterMidpoint(List<double> stopValues, int stopCount) {
  if (stopCount < 3 || stopCount.isEven || stopValues.length < stopCount * 4) {
    return false;
  }
  final List<_RgbStop> stops = <_RgbStop>[
    for (int i = 0; i < stopCount; i++)
      (
        stopValues[i * 4].clamp(0.0, 1.0),
        stopValues[i * 4 + 1],
        stopValues[i * 4 + 2],
        stopValues[i * 4 + 3],
      ),
  ];
  final (:bool isMidpointList, :bool anySkewed) =
      _classifyMidpointRgbStops(stops);
  return isMidpointList && anySkewed;
}

/// Expands Bodymovin-exported AE gradient midpoint stops (`2N-1` stops where
/// odd entries are 50%-color midpoint diamonds) along Adobe's exact midpoint
/// power curve so linear GPU/Skia gradients match After Effects.
List<_RgbStop> _expandMidpointRgbStops(
  List<_RgbStop> rgbStops, {
  required bool forceUniformSubdiv,
}) {
  final (:bool isMidpointList, :bool anySkewed) =
      _classifyMidpointRgbStops(rgbStops);
  if (!isMidpointList || (!anySkewed && !forceUniformSubdiv)) return rgbStops;

  const int kSub = 16;
  final List<_RgbStop> out = <_RgbStop>[];
  for (int i = 0; i + 2 < rgbStops.length; i += 2) {
    final (double t0, double r0, double g0, double b0) = rgbStops[i];
    final (double tm, _, _, _) = rgbStops[i + 1];
    final (double t1, double r1, double g1, double b1) = rgbStops[i + 2];
    final double span = t1 - t0;
    final double m = span > 1e-4 ? ((tm - t0) / span).clamp(0.01, 0.99) : 0.5;
    final bool isSkewed = (m - 0.5).abs() > 0.015;
    final int steps = (forceUniformSubdiv || isSkewed) ? kSub : 2;
    final int startS = i == 0 ? 0 : 1;
    for (int s = startS; s <= steps; s++) {
      final double u = s / steps;
      final double w1 = _midpointBlendWeight(u, m, isSkewed);
      out.add((
        t0 + span * u,
        r0 + (r1 - r0) * w1,
        g0 + (g1 - g0) * w1,
        b0 + (b1 - b0) * w1,
      ));
    }
  }
  return out;
}

double _midpointBlendWeight(double u, double m, bool isSkewed) {
  if (!isSkewed) return u;
  if (m <= 0.5) {
    final double p = math.log(0.5) / math.log(1.0 - m);
    return 1.0 - math.pow(1.0 - u, p).toDouble();
  }
  final double p = math.log(0.5) / math.log(m);
  return math.pow(u, p).toDouble();
}

(List<int>, List<double>) _parseLottieGradientStops(
  List<double> stopValues,
  int stopCount,
) {
  final (:List<_RgbStop> rgb, :List<_AlphaStop> alpha) =
      _extractGradientStopLists(stopValues, stopCount);
  final List<_RgbStop> rgbStops =
      _expandMidpointRgbStops(rgb, forceUniformSubdiv: false);

  final List<int> colors = <int>[];
  final List<double> offsets = <double>[];
  if (rgbStops.isNotEmpty) {
    if (alpha.isEmpty) {
      for (final (double t, double r, double g, double b) in rgbStops) {
        offsets.add(t);
        colors.add(_packRgbaInt(r, g, b, 1.0));
      }
    } else {
      for (final double t in _mergeUniqueStopOffsets(rgbStops, alpha)) {
        final (double r, double g, double b) = _sampleLottieRgb(rgbStops, t);
        offsets.add(t);
        colors.add(_packRgbaInt(r, g, b, _sampleLottieAlpha(alpha, t)));
      }
    }
  }
  if (colors.isEmpty) {
    colors.addAll(<int>[0xFFFFFFFF, 0xFF000000]);
    offsets.addAll(<double>[0.0, 1.0]);
  }
  return (colors, offsets);
}

int _packRgbaInt(double r, double g, double b, double a) =>
    ((a * 255).round().clamp(0, 255) << 24) |
    ((r * 255).round().clamp(0, 255) << 16) |
    ((g * 255).round().clamp(0, 255) << 8) |
    (b * 255).round().clamp(0, 255);

List<double> _mergeUniqueStopOffsets(
  List<_RgbStop> rgbStops,
  List<_AlphaStop> alphaStops,
) {
  final List<double> merged = <double>[
    for (final (double t, _, _, _) in rgbStops) t,
    for (final (double t, _) in alphaStops) t,
  ]..sort();
  final List<double> uniqueOffsets = <double>[];
  for (final double t in merged) {
    if (uniqueOffsets.isEmpty || (t - uniqueOffsets.last).abs() > 1e-5) {
      uniqueOffsets.add(t);
    }
  }
  return uniqueOffsets;
}

/// Packs Lottie gradient color & alpha stops into a fixed-length
/// `[offset, r, g, b, a, ...]` list so every keyframe in an
/// `AnimatedProperty.gradientStops` track has identical topology.
List<double> _packLottieGradientStops(
  List<double> stopValues,
  int stopCount,
  int targetAlphaCount, {
  bool expandMidpoints = false,
}) {
  final (:List<_RgbStop> rgb, :List<_AlphaStop> alpha) =
      _extractGradientStopLists(stopValues, stopCount);
  if (rgb.isEmpty) return const <double>[];
  while (rgb.length < stopCount) {
    rgb.add(rgb.last);
  }
  final List<_RgbStop> rgbStops = expandMidpoints
      ? _expandMidpointRgbStops(rgb, forceUniformSubdiv: true)
      : rgb;

  if (targetAlphaCount <= 0) {
    return <double>[
      for (final (double t, double r, double g, double b)
          in rgbStops) ...<double>[
        t,
        r,
        g,
        b,
        alpha.isEmpty ? 1.0 : _sampleLottieAlpha(alpha, t),
      ],
    ];
  }

  final double lastAlphaT = alpha.isNotEmpty ? alpha.last.$1 : 1.0;
  final List<double> allOffsets = <double>[
    for (final (double t, _, _, _) in rgbStops) t,
    for (int i = 0; i < targetAlphaCount; i++)
      i < alpha.length ? alpha[i].$1 : lastAlphaT,
  ]..sort();

  return <double>[
    for (final double t in allOffsets) ..._samplePackedStop(rgbStops, alpha, t),
  ];
}

List<double> _samplePackedStop(
  List<_RgbStop> rgbStops,
  List<_AlphaStop> alpha,
  double t,
) {
  final (double r, double g, double b) = _sampleLottieRgb(rgbStops, t);
  final double a = alpha.isEmpty ? 1.0 : _sampleLottieAlpha(alpha, t);
  return <double>[t, r, g, b, a];
}

bool _shouldAnimateRadialHighlight(_GradientEndpoints ep) {
  final bool hAnim = ep.hProp != null && _isAnimatedProp(ep.hProp!);
  final bool aAnim = ep.aProp != null && _isAnimatedProp(ep.aProp!);
  if (hAnim || aAnim) return true;
  if (ep.staticHLen.abs() <= 1e-4) return false;
  return (ep.sProp != null && _isAnimatedProp(ep.sProp!)) ||
      (ep.eProp != null && _isAnimatedProp(ep.eProp!));
}

(double, double, double) _sampleLottieRgb(List<_RgbStop> rgbStops, double t) {
  if (t <= rgbStops.first.$1) {
    return (rgbStops.first.$2, rgbStops.first.$3, rgbStops.first.$4);
  }
  if (t >= rgbStops.last.$1) {
    return (rgbStops.last.$2, rgbStops.last.$3, rgbStops.last.$4);
  }
  for (int i = 0; i + 1 < rgbStops.length; i++) {
    final (double t0, double r0, double g0, double b0) = rgbStops[i];
    final (double t1, double r1, double g1, double b1) = rgbStops[i + 1];
    if (t <= t1) {
      final double span = t1 - t0;
      final double f = span > 1e-6 ? ((t - t0) / span).clamp(0.0, 1.0) : 0.0;
      return (r0 + (r1 - r0) * f, g0 + (g1 - g0) * f, b0 + (b1 - b0) * f);
    }
  }
  return (rgbStops.last.$2, rgbStops.last.$3, rgbStops.last.$4);
}

double _sampleLottieAlpha(List<_AlphaStop> alphaStops, double t) {
  if (t <= alphaStops.first.$1) return alphaStops.first.$2;
  if (t >= alphaStops.last.$1) return alphaStops.last.$2;
  for (int i = 0; i + 1 < alphaStops.length; i++) {
    final (double t0, double a0) = alphaStops[i];
    final (double t1, double a1) = alphaStops[i + 1];
    if (t <= t1) {
      final double span = t1 - t0;
      final double f = span > 1e-6 ? ((t - t0) / span).clamp(0.0, 1.0) : 0.0;
      return a0 + (a1 - a0) * f;
    }
  }
  return alphaStops.last.$2;
}
