// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'lottie_frontend.dart';

typedef _DropShadowSpec = ({
  double dx,
  double dy,
  double staticSigma,
  int color,
  int rawColor,
  double rawOpacity,
  double opacityMax,
  double dirDeg,
  double dist,
  Map<String, Object?>? colorProp,
  Map<String, Object?>? opProp,
  Map<String, Object?>? dirProp,
  Map<String, Object?>? distProp,
  Map<String, Object?>? softProp,
  bool isLayerStyleAngle,
});

Map<String, Object?>? _effectPropAt(List<Object?> values, int i) {
  if (i >= values.length || values[i] is! Map<String, Object?>) return null;
  final Object? v = (values[i]! as Map<String, Object?>)['v'];
  return v is Map<String, Object?> ? v : null;
}

double _radiusToSkiaSigma(double radius) =>
    radius > 1e-4 ? radius * 0.57735 + 0.5 : 0.0;

void _emitAnimatedBlurSigmaTracks(
  Map<String, Object?>? prop,
  int fxId,
  _LottieContext ctx, {
  bool emitX = true,
  bool emitY = true,
}) {
  if (prop == null || !_isAnimatedProp(prop)) return;
  final int tracksBefore = ctx.anim.tracks.length;
  if (emitX) {
    _parseScalarProperty(
      prop,
      TrackTargetKind.effect,
      fxId,
      AnimatedProperty.blurSigmaX,
      scale: 0.57735,
      ctx: ctx,
    );
  }
  if (emitY) {
    _parseScalarProperty(
      prop,
      TrackTargetKind.effect,
      fxId,
      AnimatedProperty.blurSigmaY,
      scale: 0.57735,
      ctx: ctx,
    );
  }
  // Apply the +0.5 Skia sigma offset to non-zero blur keyframes.
  for (int ti = tracksBefore; ti < ctx.anim.tracks.length; ti++) {
    final IrTrack tr = ctx.anim.tracks[ti];
    if (tr.targetKind != TrackTargetKind.effect || tr.targetId != fxId) {
      continue;
    }
    for (final IrKeyframe kf in tr.keyframes) {
      if (kf.scalarValue > 1e-4) kf.scalarValue += 0.5;
    }
  }
}

void _emitFillOverlayEffect(
  IrNode node,
  _LottieContext ctx, {
  required Map<String, Object?>? colorProp,
  required Map<String, Object?>? opProp,
  required int fallbackColor,
  required double fallbackOp,
  bool animate = true,
}) {
  final int color = _staticColor(colorProp, fallbackColor);
  final double rawOp = _staticScalar(opProp, fallbackOp);
  final double normOp =
      rawOp > 1.0 ? (rawOp / 100.0).clamp(0.0, 1.0) : rawOp.clamp(0.0, 1.0);
  final int fxId = ctx.doc.effects.length;
  node.effectIds.add(fxId);
  ctx.doc.effects.add(
    IrEffect(
      kind: EffectKind.fillOverlay,
      params: <double>[normOp],
      intParams: <int>[color],
    ),
  );
  if (!animate) return;
  if (colorProp != null && _isAnimatedProp(colorProp)) {
    _parseColorProperty(colorProp, TrackTargetKind.effect, fxId, ctx);
  }
  if (opProp != null && _isAnimatedProp(opProp)) {
    final double maxOp = _maxScalarKeyframe(opProp, rawOp);
    _parseScalarProperty(
      opProp,
      TrackTargetKind.effect,
      fxId,
      AnimatedProperty.opacity,
      scale: maxOp > 1.0 ? 0.01 : 1.0,
      ctx: ctx,
    );
  }
}

void _parseLayerEffects(
  List<Object?> effects,
  IrNode node,
  _LottieContext ctx, {
  int compIdx = 0,
}) {
  for (final Object? raw in effects) {
    if (raw is! Map<String, Object?> || _int(raw['en'], 1) == 0) continue;
    final int ty = _int(raw['ty'], -1);
    final List<Object?> values = _list(raw['ef']);
    switch (ty) {
      case 29: // Gaussian Blur (H-LOT-8 + Blur Dimensions H/V)
        _lowerGaussianBlurEffect(values, node, ctx);
      case 20: // Tint (static & animated Amount `ef[2]`)
        _lowerTintEffect(values, node, ctx);
      case 21: // Fill overlay (H-LOT-8: static & animated Color + Opacity)
        _emitFillOverlayEffect(
          node,
          ctx,
          colorProp: _effectPropAt(values, 2),
          opProp: _effectPropAt(values, 6),
          fallbackColor: 0xFFFF0000,
          fallbackOp: 1.0,
        );
      case 22: // Stroke layer effect (H-LOT-8: color tint fallback when present)
        _emitFillOverlayEffect(
          node,
          ctx,
          colorProp: _effectPropAt(values, 3),
          opProp: _effectPropAt(values, 5),
          fallbackColor: 0xFFFFFFFF,
          fallbackOp: 100.0,
          animate: false,
        );
      case 24: // Tritone -> 4x5 linear luminance ColorMatrix
        _lowerTritoneEffect(values, node, ctx);
      case 26: // Pro Levels / Levels -> 4x5 linear ColorMatrix
        _lowerProLevelsEffect(values, node, ctx);
      case 25: // Drop shadow (H-LOT-8: opacity, direction, distance, softness, shadowOnly)
        _lowerDropShadowEffect(values, node, compIdx, ctx);
    }
  }
}

void _lowerGaussianBlurEffect(
  List<Object?> values,
  IrNode node,
  _LottieContext ctx,
) {
  final Map<String, Object?>? blurProp = _effectPropAt(values, 0);
  final double staticSigma = _radiusToSkiaSigma(_staticScalar(blurProp, 4.0));
  // Blur Dimensions (`ef[1]`): 1 = H & V, 2 = Horizontal, 3 = Vertical.
  final int dims = _staticScalar(_effectPropAt(values, 1), 1.0).round();
  final int fxId = ctx.doc.effects.length;
  node.effectIds.add(fxId);
  ctx.doc.effects.add(
    IrEffect(
      kind: EffectKind.gaussianBlur,
      params: <double>[
        dims == 3 ? 0.0 : staticSigma,
        dims == 2 ? 0.0 : staticSigma
      ],
    ),
  );
  _emitAnimatedBlurSigmaTracks(
    blurProp,
    fxId,
    ctx,
    emitX: dims != 3,
    emitY: dims != 2,
  );
}

void _lowerTintEffect(
  List<Object?> values,
  IrNode node,
  _LottieContext ctx,
) {
  final int black = _staticColor(_effectPropAt(values, 0), 0xFF000000);
  final int white = _staticColor(_effectPropAt(values, 1), 0xFFFFFFFF);
  final Map<String, Object?>? amtProp = _effectPropAt(values, 2);
  final double amt = _staticScalar(amtProp, 100.0) / 100.0;
  final int fxId = ctx.doc.effects.length;
  node.effectIds.add(fxId);
  ctx.doc.effects.add(
    IrEffect(
      kind: EffectKind.tint,
      params: <double>[amt],
      intParams: <int>[black, white],
    ),
  );
  _parseScalarProperty(
    amtProp,
    TrackTargetKind.effect,
    fxId,
    AnimatedProperty.opacity,
    scale: 0.01,
    ctx: ctx,
  );
}

void _lowerTritoneEffect(
  List<Object?> values,
  IrNode node,
  _LottieContext ctx,
) {
  final int hi = _staticColor(_effectPropAt(values, 0), 0xFFFFFFFF);
  final int mid = _staticColor(_effectPropAt(values, 1), 0xFF808080);
  final int shd = _staticColor(_effectPropAt(values, 2), 0xFF000000);
  final double rawBlend = _staticScalar(_effectPropAt(values, 3), 0.0);
  final double blendFrac = rawBlend > 1.0
      ? (rawBlend / 100.0).clamp(0.0, 1.0)
      : rawBlend.clamp(0.0, 1.0);
  final double amt = 1.0 - blendFrac;
  if (amt <= 1e-4) return;

  final double inv = 1.0 - amt;
  final double hr = ((hi >>> 16) & 0xFF) / 255.0;
  final double hg = ((hi >>> 8) & 0xFF) / 255.0;
  final double hb = (hi & 0xFF) / 255.0;
  final double mr = ((mid >>> 16) & 0xFF) / 255.0;
  final double mg = ((mid >>> 8) & 0xFF) / 255.0;
  final double mb = (mid & 0xFF) / 255.0;
  final double sr = ((shd >>> 16) & 0xFF) / 255.0;
  final double sg = ((shd >>> 8) & 0xFF) / 255.0;
  final double sb = (shd & 0xFF) / 255.0;
  // Least-squares linear fit over luminance L in [0, 1] matching
  // (0->shd, 0.5->mid, 1->hi): slope = hi - shd,
  // bias = (3*shd + 2*mid - hi) / 4.
  final double dr = hr - sr, dg = hg - sg, db = hb - sb;
  final double br = (3.0 * sr + 2.0 * mr - hr) * 0.25;
  final double bg = (3.0 * sg + 2.0 * mg - hg) * 0.25;
  final double bb = (3.0 * sb + 2.0 * mb - hb) * 0.25;
  node.effectIds.add(ctx.doc.effects.length);
  ctx.doc.effects.add(
    IrEffect(
      kind: EffectKind.colorMatrix,
      params: <double>[
        inv + amt * 0.2126 * dr,
        amt * 0.7152 * dr,
        amt * 0.0722 * dr,
        0.0,
        amt * br * 255.0,
        amt * 0.2126 * dg,
        inv + amt * 0.7152 * dg,
        amt * 0.0722 * dg,
        0.0,
        amt * bg * 255.0,
        amt * 0.2126 * db,
        amt * 0.7152 * db,
        inv + amt * 0.0722 * db,
        0.0,
        amt * bb * 255.0,
        0.0,
        0.0,
        0.0,
        1.0,
        0.0,
      ],
    ),
  );
}

void _lowerProLevelsEffect(
  List<Object?> values,
  IrNode node,
  _LottieContext ctx,
) {
  final int channel = _resolveProLevelsChannel(values);
  // AE Pro Levels2 uses either 0-based compact layout (2:inB, 3:inW, 5:outB, 6:outW)
  // or full layout with histogram placeholder at index 2 (3:inB, 4:inW, 6:outB, 7:outW).
  final bool shifted = values.length >= 8 &&
      _effectPropAt(values, 2) == null &&
      _effectPropAt(values, 3) != null;
  final double inB = _normLevelValue(
    _findEffectPropByMnOrName(values, '-0004', 'input black') ??
        _effectPropAt(values, shifted ? 3 : 2),
    0.0,
  );
  final double inW = _normLevelValue(
    _findEffectPropByMnOrName(values, '-0005', 'input white') ??
        _effectPropAt(values, shifted ? 4 : 3),
    1.0,
  );
  final double outB = _normLevelValue(
    _findEffectPropByMnOrName(values, '-0007', 'output black') ??
        _effectPropAt(values, shifted ? 6 : 5),
    0.0,
  );
  final double outW = _normLevelValue(
    _findEffectPropByMnOrName(values, '-0008', 'output white') ??
        _effectPropAt(values, shifted ? 7 : 6),
    1.0,
  );
  final double span = (inW - inB).abs() > 1e-4 ? (inW - inB) : 1.0;
  final double scale = (outW - outB) / span;
  final double bias = (outB - inB * scale) * 255.0;
  final List<double> m = List<double>.filled(20, 0.0);
  for (int ch = 0; ch < 4; ch++) {
    final bool active =
        ch < 3 ? (channel == 1 || channel == ch + 2) : channel == 5;
    m[ch * 5 + ch] = active ? scale : 1.0;
    m[ch * 5 + 4] = active ? bias : 0.0;
  }
  node.effectIds.add(ctx.doc.effects.length);
  ctx.doc.effects.add(IrEffect(kind: EffectKind.colorMatrix, params: m));
}

int _resolveProLevelsChannel(List<Object?> values) {
  final Map<String, Object?>? channelByMn =
      _findEffectPropByMnOrName(values, '-0001', 'channel');
  final Map<String, Object?>? firstItem =
      values.isNotEmpty && values[0] is Map<String, Object?>
          ? values[0]! as Map<String, Object?>
          : null;
  final bool firstLooksLikeChannel =
      firstItem != null && ((firstItem['mn'] as String?) ?? '').isEmpty;
  final int rawChannel = _staticScalar(
    channelByMn ?? (firstLooksLikeChannel ? _effectPropAt(values, 0) : null),
    1.0,
  ).round();
  return (rawChannel >= 1 && rawChannel <= 5) ? rawChannel : 1;
}

double _normLevelValue(Map<String, Object?>? p, double fallback) {
  final double v = _staticScalar(p, fallback);
  return v > 1.0 ? (v / 255.0).clamp(0.0, 1.0) : v.clamp(0.0, 1.0);
}

Map<String, Object?>? _findEffectPropByMnOrName(
  List<Object?> values,
  String mnSuffix,
  String nameHint,
) {
  for (final Object? item in values) {
    if (item is! Map<String, Object?>) continue;
    final String mn = (item['mn'] as String?) ?? '';
    final String nm = ((item['nm'] as String?) ?? '').toLowerCase();
    if (mn.endsWith(mnSuffix) || nm.contains(nameHint)) {
      if (item['v'] case final Map<String, Object?> v) return v;
    }
  }
  return null;
}

void _lowerDropShadowEffect(
  List<Object?> values,
  IrNode node,
  int compIdx,
  _LottieContext ctx,
) {
  final _DropShadowSpec spec = _buildDropShadowSpec(
    colorProp: _effectPropAt(values, 0),
    opProp: _effectPropAt(values, 1),
    dirProp: _effectPropAt(values, 2),
    distProp: _effectPropAt(values, 3),
    softProp: _effectPropAt(values, 4),
    defaultOpacity: 127.5,
    opacityMax: 255.0,
    defaultDirDeg: 135.0,
    defaultDist: 4.0,
    defaultSoft: 4.0,
    isLayerStyleAngle: false,
  );
  final bool shadowOnly =
      _staticScalar(_effectPropAt(values, 5), 0.0).round() != 0;
  if (shadowOnly) {
    _emitShadowOnlyDropShadow(spec, node, compIdx, ctx);
    return;
  }
  _emitDropShadowEffect(node, ctx, spec);
}

_DropShadowSpec _buildDropShadowSpec({
  required Map<String, Object?>? colorProp,
  required Map<String, Object?>? opProp,
  required Map<String, Object?>? dirProp,
  required Map<String, Object?>? distProp,
  required Map<String, Object?>? softProp,
  required double defaultOpacity,
  required double opacityMax,
  required double defaultDirDeg,
  required double defaultDist,
  required double defaultSoft,
  required bool isLayerStyleAngle,
}) {
  final int rawColor = _staticColor(colorProp, 0xFF000000);
  final double rawOpacity = _staticScalar(opProp, defaultOpacity);
  final double opFrac = rawOpacity > 1.0
      ? (rawOpacity / opacityMax).clamp(0.0, 1.0)
      : rawOpacity.clamp(0.0, 1.0);
  final double dirDeg = _staticScalar(dirProp, defaultDirDeg);
  final double dist = _staticScalar(distProp, defaultDist);
  final double soft = _staticScalar(softProp, defaultSoft);
  final (double dx, double dy) = _shadowOffsetFromPolar(
    dirDeg,
    dist,
    isLayerStyleAngle: isLayerStyleAngle,
  );
  final int a = (((rawColor >>> 24) & 0xFF) * opFrac).round().clamp(0, 255);
  return (
    dx: dx,
    dy: dy,
    staticSigma: _radiusToSkiaSigma(soft),
    color: (a << 24) | (rawColor & 0x00FFFFFF),
    rawColor: rawColor,
    rawOpacity: rawOpacity,
    opacityMax: opacityMax,
    dirDeg: dirDeg,
    dist: dist,
    colorProp: colorProp,
    opProp: opProp,
    dirProp: dirProp,
    distProp: distProp,
    softProp: softProp,
    isLayerStyleAngle: isLayerStyleAngle,
  );
}

(double, double) _shadowOffsetFromPolar(
  double deg,
  double dist, {
  required bool isLayerStyleAngle,
}) {
  final double rad = deg * math.pi / 180.0;
  // Layer Style Drop Shadow angle indicates light source direction:
  // shadow casts away from the light `(-cos(a) * d, sin(a) * d)`.
  return isLayerStyleAngle
      ? (-math.cos(rad) * dist, math.sin(rad) * dist)
      : (math.sin(rad) * dist, -math.cos(rad) * dist);
}

void _emitShadowOnlyDropShadow(
  _DropShadowSpec spec,
  IrNode node,
  int compIdx,
  _LottieContext ctx,
) {
  // Lower `shadowOnly: 1` without drawing the original layer: turn layer pixels
  // into shadow color/alpha via ColorMatrix, add Gaussian blur for softness,
  // and shift parent-space position by `(dx, dy)`.
  final double sr = ((spec.rawColor >>> 16) & 0xFF).toDouble();
  final double sg = ((spec.rawColor >>> 8) & 0xFF).toDouble();
  final double sb = (spec.rawColor & 0xFF).toDouble();
  final double effAlpha = ((spec.color >>> 24) & 0xFF) / 255.0;
  node.effectIds.add(ctx.doc.effects.length);
  ctx.doc.effects.add(
    IrEffect(
      kind: EffectKind.colorMatrix,
      params: <double>[
        0.0,
        0.0,
        0.0,
        0.0,
        sr,
        0.0,
        0.0,
        0.0,
        0.0,
        sg,
        0.0,
        0.0,
        0.0,
        0.0,
        sb,
        0.0,
        0.0,
        0.0,
        effAlpha,
        0.0,
      ],
    ),
  );
  final bool softAnim =
      spec.softProp != null && _isAnimatedProp(spec.softProp!);
  if (spec.staticSigma > 1e-4 || softAnim) {
    final int blurFxId = ctx.doc.effects.length;
    node.effectIds.add(blurFxId);
    ctx.doc.effects.add(
      IrEffect(
        kind: EffectKind.gaussianBlur,
        params: <double>[spec.staticSigma, spec.staticSigma],
      ),
    );
    _emitAnimatedBlurSigmaTracks(spec.softProp, blurFxId, ctx);
  }
  _applyShadowOnlyOffset(node, compIdx, ctx, spec);
}

/// Lowers Lottie Layer Styles (`layer['sy']`): `ty: 1` (Drop Shadow) and
/// `ty: 7` (Color Overlay) into [IrEffect] entries and tracks.
void _parseLayerStyles(
  List<Object?> styles,
  IrNode node,
  _LottieContext ctx,
) {
  for (final Object? raw in styles) {
    if (raw is! Map<String, Object?>) continue;
    if (_int(raw['en'], 1) == 0 || raw['hd'] == true) continue;
    switch (_int(raw['ty'], -1)) {
      case 1: // Layer Style: Drop Shadow
        final _DropShadowSpec spec = _buildDropShadowSpec(
          colorProp: _asMapOrNull(raw['c']),
          opProp: _asMapOrNull(raw['o']),
          dirProp: _asMapOrNull(raw['a']),
          distProp: _asMapOrNull(raw['d']),
          softProp: _asMapOrNull(raw['s']),
          defaultOpacity: 75.0,
          opacityMax: 100.0,
          defaultDirDeg: 120.0,
          defaultDist: 5.0,
          defaultSoft: 5.0,
          isLayerStyleAngle: true,
        );
        _emitDropShadowEffect(node, ctx, spec);
      case 7: // Layer Style: Color Overlay
        _emitFillOverlayEffect(
          node,
          ctx,
          colorProp: _asMapOrNull(raw['c']),
          opProp: _asMapOrNull(raw['o']),
          fallbackColor: 0xFFFF0000,
          fallbackOp: 100.0,
        );
    }
  }
}

void _emitDropShadowEffect(
  IrNode node,
  _LottieContext ctx,
  _DropShadowSpec spec,
) {
  final int fxId = ctx.doc.effects.length;
  node.effectIds.add(fxId);
  ctx.doc.effects.add(
    IrEffect(
      kind: EffectKind.dropShadow,
      params: <double>[spec.dx, spec.dy, spec.staticSigma],
      intParams: <int>[spec.color],
    ),
  );
  _emitAnimatedBlurSigmaTracks(spec.softProp, fxId, ctx, emitY: false);
  _emitDropShadowColorTrack(fxId, spec, ctx);
  _emitDropShadowOffsetTrack(fxId, spec, ctx);
}

void _emitDropShadowColorTrack(
  int fxId,
  _DropShadowSpec spec,
  _LottieContext ctx,
) {
  final bool colorAnim =
      spec.colorProp != null && _isAnimatedProp(spec.colorProp!);
  final bool opAnim = spec.opProp != null && _isAnimatedProp(spec.opProp!);
  if (!colorAnim && !opAnim) return;

  final Set<double> knotSet = <double>{};
  _collectPropKnots(spec.colorProp, knotSet);
  _collectPropKnots(spec.opProp, knotSet);
  final List<double> sampleFrames = knotSet.length >= 2
      ? _buildSubdividedSampleFrames(knotSet, stepFrames: 8.0, maxSteps: 24)
      : knotSet.toList();
  if (sampleFrames.length <= 1) return;

  final List<IrKeyframe> cKfs = <IrKeyframe>[];
  for (final double f in sampleFrames) {
    final int c = colorAnim
        ? _sampleAnimatedColor(spec.colorProp, f, spec.rawColor)
        : spec.rawColor;
    final double opV = opAnim
        ? _sampleAnimatedScalar(spec.opProp, f, spec.rawOpacity)
        : spec.rawOpacity;
    final double fOp = opV > 1.0
        ? (opV / spec.opacityMax).clamp(0.0, 1.0)
        : opV.clamp(0.0, 1.0);
    final int alpha = (((c >>> 24) & 0xFF) * fOp).round().clamp(0, 255);
    cKfs.add(
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.color,
        interpolation: InterpolationMode.linear,
        colorValue: (alpha << 24) | (c & 0x00FFFFFF),
      ),
    );
  }
  _addIrTrack(
    ctx,
    (kind: TrackTargetKind.effect, id: fxId, compIdx: 0),
    AnimatedProperty.color,
    KeyframeValueType.color,
    cKfs,
  );
}

(double, double) _sampleShadowOffsetAt(
  _DropShadowSpec spec,
  double frame, {
  required bool isLayerStyleAngle,
}) {
  final double deg = _sampleAnimatedScalar(spec.dirProp, frame, spec.dirDeg);
  final double dst = _sampleAnimatedScalar(spec.distProp, frame, spec.dist);
  return _shadowOffsetFromPolar(
    deg,
    dst,
    isLayerStyleAngle: isLayerStyleAngle,
  );
}

void _emitDropShadowOffsetTrack(
  int fxId,
  _DropShadowSpec spec,
  _LottieContext ctx,
) {
  final bool dirAnim = spec.dirProp != null && _isAnimatedProp(spec.dirProp!);
  final bool distAnim =
      spec.distProp != null && _isAnimatedProp(spec.distProp!);
  if (!dirAnim && !distAnim) return;

  final Set<double> knotSet = <double>{};
  _collectPropKnots(spec.dirProp, knotSet);
  _collectPropKnots(spec.distProp, knotSet);
  final List<double> sampleFrames = knotSet.length >= 2
      ? _buildSubdividedSampleFrames(knotSet, stepFrames: 4.0, maxSteps: 48)
      : knotSet.toList();
  if (sampleFrames.length <= 1) return;

  final List<IrKeyframe> pKfs = <IrKeyframe>[];
  for (final double f in sampleFrames) {
    final (double ox, double oy) = _sampleShadowOffsetAt(
      spec,
      f,
      isLayerStyleAngle: spec.isLayerStyleAngle,
    );
    pKfs.add(
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.vec2,
        interpolation: InterpolationMode.linear,
        vec2X: ox,
        vec2Y: oy,
      ),
    );
  }
  _addIrTrack(
    ctx,
    (kind: TrackTargetKind.effect, id: fxId, compIdx: 0),
    AnimatedProperty.position,
    KeyframeValueType.vec2,
    pKfs,
  );
}

void _applyShadowOnlyOffset(
  IrNode node,
  int compIdx,
  _LottieContext ctx,
  _DropShadowSpec spec,
) {
  final bool dirAnim = spec.dirProp != null && _isAnimatedProp(spec.dirProp!);
  final bool distAnim =
      spec.distProp != null && _isAnimatedProp(spec.distProp!);
  node.transform.posX += spec.dx;
  node.transform.posY += spec.dy;

  final _AutoOrientTracks nodeTracks =
      _findAutoOrientTracks(ctx.anim.tracks, compIdx, node.id);

  if (!dirAnim && !distAnim) {
    _shiftStaticPositionTracks(nodeTracks, spec.dx, spec.dy);
    return;
  }

  // Animated direction/distance: combine existing node position with animated
  // shadow offset `(sin(dir)*dist, -cos(dir)*dist)`.
  final Set<double> knots = <double>{};
  _collectPropKnots(spec.dirProp, knots);
  _collectPropKnots(spec.distProp, knots);
  for (final IrTrack? tr in <IrTrack?>[
    nodeTracks.posTrack,
    nodeTracks.posXTrack,
    nodeTracks.posYTrack,
  ]) {
    if (tr == null) continue;
    for (final IrKeyframe k in tr.keyframes) {
      knots.add(k.frame);
    }
  }
  final List<double> frames = knots.length >= 2
      ? _buildSubdividedSampleFrames(knots, stepFrames: 4.0, maxSteps: 48)
      : knots.toList();
  if (frames.length <= 1) return;

  final double basePx = node.transform.posX - spec.dx;
  final double basePy = node.transform.posY - spec.dy;
  final List<IrKeyframe> outKfs = <IrKeyframe>[];
  for (final double f in frames) {
    final (double px, double py) = _evalNodeBasePos(
      nodeTracks,
      f,
      basePx,
      basePy,
    );
    final (double ox, double oy) = _sampleShadowOffsetAt(
      spec,
      f,
      isLayerStyleAngle: false,
    );
    outKfs.add(
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.vec2,
        interpolation: InterpolationMode.linear,
        vec2X: px + ox,
        vec2Y: py + oy,
      ),
    );
  }
  ctx.anim.tracks.removeWhere(
    (IrTrack tr) =>
        tr.targetKind == TrackTargetKind.node &&
        tr.compositionIndex == compIdx &&
        tr.targetId == node.id &&
        (tr.property == AnimatedProperty.position ||
            tr.property == AnimatedProperty.positionX ||
            tr.property == AnimatedProperty.positionY),
  );
  _addIrTrack(
    ctx,
    (kind: TrackTargetKind.node, id: node.id, compIdx: compIdx),
    AnimatedProperty.position,
    KeyframeValueType.vec2,
    outKfs,
  );
}

void _shiftStaticPositionTracks(
  _AutoOrientTracks tracks,
  double dx,
  double dy,
) {
  if (tracks.posTrack case final IrTrack posTr) {
    for (final IrKeyframe kf in posTr.keyframes) {
      kf.vec2X += dx;
      kf.vec2Y += dy;
    }
  }
  if (tracks.posXTrack case final IrTrack xTr) {
    for (final IrKeyframe kf in xTr.keyframes) {
      kf.scalarValue += dx;
    }
  }
  if (tracks.posYTrack case final IrTrack yTr) {
    for (final IrKeyframe kf in yTr.keyframes) {
      kf.scalarValue += dy;
    }
  }
}

(double, double) _evalNodeBasePos(
  _AutoOrientTracks tracks,
  double f,
  double basePx,
  double basePy,
) {
  if (tracks.posTrack != null) {
    return _evalVec2TrackAt(tracks.posTrack!, f, basePx, basePy);
  }
  return (
    tracks.posXTrack != null
        ? _evalScalarTrackAt(tracks.posXTrack!, f, basePx)
        : basePx,
    tracks.posYTrack != null
        ? _evalScalarTrackAt(tracks.posYTrack!, f, basePy)
        : basePy,
  );
}
