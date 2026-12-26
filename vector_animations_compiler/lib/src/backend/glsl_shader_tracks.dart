// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'glsl_shader_backend.dart';

// ---------------------------------------------------------------------------
// Track expression lowering -> inline 2-kf fast-path & lazy `const` tables
// ---------------------------------------------------------------------------

int _internKfEase(IrKeyframe k, _EmitState st) =>
    k.interpolation == InterpolationMode.cubicBezier
        ? st.internEase(k.easingX1, k.easingY1, k.easingX2, k.easingY2)
        : -1;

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

double _scalarKfValue(KeyframeValueType type, IrKeyframe k) => switch (type) {
      KeyframeValueType.boolVal => k.boolValue ? 1.0 : 0.0,
      KeyframeValueType.intVal => k.intValue.toDouble(),
      _ => k.scalarValue,
    };

int _packScalarTrackSlot(int trackIdx, _EmitState st) {
  final int? cached = st.scalarSlotByTrack[trackIdx];
  if (cached != null) return cached;
  st.usedTrackIds.add(trackIdx);
  final IrTrack track = st.tracks[trackIdx];
  final List<IrKeyframe> kfs = track.keyframes;
  final int start = st.kfScalar.length;
  for (final IrKeyframe k in kfs) {
    st.kfScalar.add((
      k.frame,
      _scalarKfValue(track.valueType, k),
      _interpCode(k.interpolation).toDouble(),
      _internKfEase(k, st).toDouble(),
    ));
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
    final List<double> m = k.floatListValue ?? const <double>[1, 0, 0, 1, 0, 0];
    final bool valid = m.length >= 6;
    final double packedMeta =
        _interpCode(k.interpolation) + 4.0 * (_internKfEase(k, st) + 1);
    st.kfMatA.add((
      k.frame,
      valid ? m[0] : 1.0,
      valid ? m[1] : 0.0,
      valid ? m[2] : 0.0,
    ));
    st.kfMatB.add((
      valid ? m[3] : 1.0,
      valid ? m[4] : 0.0,
      valid ? m[5] : 0.0,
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

  final IrTrack track = st.tracks[trackIdx];
  final String expr = _buildTrackExpr(trackIdx, track, st);
  return st.trackExprCache[cacheKey] = expr;
}

String _buildTrackExpr(int trackIdx, IrTrack track, _EmitState st) {
  final List<IrKeyframe> kfs = track.keyframes;
  if (kfs.isEmpty) return _emptyTrackLiteral(track.valueType);
  if (kfs.length == 1) return _singleKfLiteral(track.valueType, kfs.first);

  if (kfs.length == 2 &&
      kfs[0].interpolation != InterpolationMode.cubicBezier &&
      !kfs[0].hasSpatialTangents &&
      track.valueType != KeyframeValueType.floatList) {
    return _twoKfInlineExpr(track.valueType, kfs[0], kfs[1], st.frameExpr);
  }
  return _tableTrackExpr(trackIdx, track, st);
}

String _emptyTrackLiteral(KeyframeValueType type) => switch (type) {
      KeyframeValueType.scalar ||
      KeyframeValueType.boolVal ||
      KeyframeValueType.intVal =>
        '0.0',
      KeyframeValueType.vec2 => 'vec2(0.0)',
      KeyframeValueType.color => 'vec4(0.0)',
      KeyframeValueType.floatList => 'mat3(1.0)',
    };

String _singleKfLiteral(KeyframeValueType type, IrKeyframe k) => switch (type) {
      KeyframeValueType.scalar => _f(k.scalarValue),
      KeyframeValueType.boolVal => k.boolValue ? '1.0' : '0.0',
      KeyframeValueType.intVal => _f(k.intValue.toDouble()),
      KeyframeValueType.vec2 => 'vec2(${_f(k.vec2X)}, ${_f(k.vec2Y)})',
      KeyframeValueType.color => _argbVec4(k.colorValue),
      KeyframeValueType.floatList => _floatListToMat3(k.floatListValue),
    };

String _twoKfInlineExpr(
  KeyframeValueType type,
  IrKeyframe a,
  IrKeyframe b,
  String fr,
) {
  final bool isHold = a.interpolation == InterpolationMode.hold;
  final double span = math.max(1e-5, b.frame - a.frame);
  final String tExpr = 'clamp(($fr - ${_f(a.frame)}) / ${_f(span)}, 0.0, 1.0)';
  final (String v0, String v1) = switch (type) {
    KeyframeValueType.scalar ||
    KeyframeValueType.boolVal ||
    KeyframeValueType.intVal =>
      (_f(_scalarKfValue(type, a)), _f(_scalarKfValue(type, b))),
    KeyframeValueType.vec2 => (
        'vec2(${_f(a.vec2X)}, ${_f(a.vec2Y)})',
        'vec2(${_f(b.vec2X)}, ${_f(b.vec2Y)})',
      ),
    KeyframeValueType.color => (
        _argbVec4(a.colorValue),
        _argbVec4(b.colorValue)
      ),
    KeyframeValueType.floatList => ('mat3(1.0)', 'mat3(1.0)'),
  };
  return isHold
      ? '($fr >= ${_f(b.frame)} ? $v1 : $v0)'
      : 'mix($v0, $v1, $tExpr)';
}

String _tableTrackExpr(int trackIdx, IrTrack track, _EmitState st) {
  final String fr = st.frameExpr;
  switch (track.valueType) {
    case KeyframeValueType.scalar:
    case KeyframeValueType.boolVal:
    case KeyframeValueType.intVal:
      final int slot = _packScalarTrackSlot(trackIdx, st);
      final (int start, int count) = st.scalarTrackRanges[slot];
      if (st.useScalarPreamble && fr == 'uFrame') {
        final int pSlot = st.preambleScalarRanges.length;
        st.preambleScalarRanges.add((start, count));
        return 'trS[$pSlot]';
      }
      return 'evalScalar($fr, $start, $count)';

    case KeyframeValueType.vec2:
      return _packVec2TableExpr(track.keyframes, fr, st);

    case KeyframeValueType.color:
      return _packColorTableExpr(track.keyframes, fr, st);

    case KeyframeValueType.floatList:
      final int slot = _packMatTrackSlot(trackIdx, st);
      final (int start, int count) = st.matTrackRanges[slot];
      return 'evalMat($fr, $start, $count)';
  }
}

String _packVec2TableExpr(List<IrKeyframe> kfs, String fr, _EmitState st) {
  final int start = st.kfVec2.length;
  for (final IrKeyframe k in kfs) {
    final int easeIdx = _internKfEase(k, st);
    final int spIdx = k.hasSpatialTangents
        ? st.addSpatial(
            k.spatialOutX, k.spatialOutY, k.spatialInX, k.spatialInY)
        : -1;
    st.kfVec2.add(
      (k.frame, k.vec2X, k.vec2Y, _interpCode(k.interpolation).toDouble()),
    );
    st.kfVec2Meta.add((easeIdx.toDouble(), spIdx.toDouble()));
  }
  st.needsEvalVec2 = true;
  if (st.useVec2Preamble && fr == 'uFrame') {
    final int pSlot = st.preambleVec2Ranges.length;
    st.preambleVec2Ranges.add((start, kfs.length));
    return 'trV[$pSlot]';
  }
  return 'evalVec2($fr, $start, ${kfs.length})';
}

int _appendColorKeyframes(
  List<IrKeyframe> kfs,
  int Function(IrKeyframe k) colorAt,
  _EmitState st,
) {
  final int start = st.kfColMeta.length;
  for (final IrKeyframe k in kfs) {
    st.kfColMeta.add((
      k.frame,
      _interpCode(k.interpolation).toDouble(),
      _internKfEase(k, st).toDouble(),
      0.0,
    ));
    st.kfColVal.add(colorAt(k));
  }
  st.needsEvalColor = true;
  return start;
}

String _packColorTableExpr(List<IrKeyframe> kfs, String fr, _EmitState st) {
  final int start = _appendColorKeyframes(
    kfs,
    (IrKeyframe k) => k.colorValue,
    st,
  );
  if (st.useColorPreamble && fr == 'uFrame') {
    final int pSlot = st.preambleColorRanges.length;
    st.preambleColorRanges.add((start, kfs.length));
    return 'trC[$pSlot]';
  }
  return 'evalColor($fr, $start, ${kfs.length})';
}

// ---------------------------------------------------------------------------
// Node / Paint / Motion-path expressions
// ---------------------------------------------------------------------------

String _nodeOpacityExpr(int compIdx, int nodeIdx, IrNode node, _EmitState st) {
  final int? tr = st.lookup(
    TrackTargetKind.node,
    compIdx,
    nodeIdx,
    AnimatedProperty.opacity,
  );
  if (tr != null) return 'clamp(${_trackExpr(tr, st)}, 0.0, 1.0)';
  return _f(node.opacity.clamp(0.0, 1.0));
}

String _wrapMotionExpr(String? motionExpr, String baseMat) {
  if (motionExpr == null) return baseMat;
  if (baseMat == 'mat3(1.0)') return motionExpr;
  return '($motionExpr * $baseMat)';
}

String _nodeMatrixExpr(int compIdx, int nodeIdx, IrNode node, _EmitState st) {
  final String? motionExpr = _nodeMotionExpr(compIdx, nodeIdx, node, st);

  final int? matTr = st.lookup(
    TrackTargetKind.node,
    compIdx,
    nodeIdx,
    AnimatedProperty.affineMatrix,
  );
  if (matTr != null) return _wrapMotionExpr(motionExpr, _trackExpr(matTr, st));

  final IrTransform tf = node.transform;
  if (tf.affineMatrix != null && tf.affineMatrix!.length == 6) {
    final List<double> m = tf.affineMatrix!;
    final bool isId = (m[0] - 1).abs() < 1e-5 &&
        m[1].abs() < 1e-5 &&
        m[2].abs() < 1e-5 &&
        (m[3] - 1).abs() < 1e-5 &&
        m[4].abs() < 1e-5 &&
        m[5].abs() < 1e-5;
    return _wrapMotionExpr(
        motionExpr, isId ? 'mat3(1.0)' : _floatListToMat3(m));
  }

  return _wrapMotionExpr(
    motionExpr,
    _nodeTrsMatrixExpr((compIdx: compIdx, nodeIdx: nodeIdx), tf, st),
  );
}

String? _nodeMotionExpr(int compIdx, int nodeIdx, IrNode node, _EmitState st) {
  final int? mpGid = node.motionPathGeometryId;
  if (mpGid == null || mpGid < 0 || mpGid >= st.doc.geometries.length) {
    return null;
  }
  final int? mpTr = st.lookup(
    TrackTargetKind.node,
    compIdx,
    nodeIdx,
    AnimatedProperty.motionPathProgress,
  );
  if (mpTr == null) return null;
  return _motionPathCallExpr(
    mpGid,
    progressExpr: _trackExpr(mpTr, st),
    autoOrient: node.motionAutoOrient,
    st: st,
  );
}

String _nodeTrsMatrixExpr(
  ({int compIdx, int nodeIdx}) target,
  IrTransform tf,
  _EmitState st,
) {
  int? tr(AnimatedProperty p) =>
      st.lookup(TrackTargetKind.node, target.compIdx, target.nodeIdx, p);
  final int? posTr = tr(AnimatedProperty.position);
  final int? pxTr = tr(AnimatedProperty.positionX);
  final int? pyTr = tr(AnimatedProperty.positionY);
  final int? ancTr = tr(AnimatedProperty.anchor);
  final int? sclTr = tr(AnimatedProperty.scale);
  final int? sxTr = tr(AnimatedProperty.scaleX);
  final int? syTr = tr(AnimatedProperty.scaleY);
  final int? rotTr = tr(AnimatedProperty.rotation);
  final int? skTr = tr(AnimatedProperty.skew);
  final int? skaTr = tr(AnimatedProperty.skewAxis);

  final bool anyAnim = <int?>[
    posTr,
    pxTr,
    pyTr,
    ancTr,
    sclTr,
    sxTr,
    syTr,
    rotTr,
    skTr,
    skaTr,
  ].any((int? t) => t != null);
  if (!anyAnim && tf.isIdentity) return 'mat3(1.0)';

  String sExpr(int? t, double fallback) =>
      t != null ? _trackExpr(t, st) : _f(fallback);
  final String posExpr = posTr != null
      ? _trackExpr(posTr, st)
      : 'vec2(${sExpr(pxTr, tf.posX)}, ${sExpr(pyTr, tf.posY)})';
  final String ancExpr = ancTr != null
      ? _trackExpr(ancTr, st)
      : 'vec2(${_f(tf.anchorX)}, ${_f(tf.anchorY)})';
  final String sclExpr = sclTr != null
      ? _trackExpr(sclTr, st)
      : 'vec2(${sExpr(sxTr, tf.scaleX)}, ${sExpr(syTr, tf.scaleY)})';
  final String rotExpr = sExpr(rotTr, tf.rotation);

  if (skTr != null || skaTr != null || tf.skew.abs() > 1e-5) {
    return 'trsSkewMat($posExpr, $ancExpr, $sclExpr, $rotExpr, '
        '${sExpr(skTr, tf.skew)}, ${sExpr(skaTr, tf.skewAxis)})';
  }
  return 'trsMat($posExpr, $ancExpr, $sclExpr, $rotExpr)';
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

  final ({
    List<((double, double), (double, double), double)> segs,
    double totalLen,
  }) path = _collectMotionPathSegs(
    st.doc.geometries[gid],
    math.min(st.effectiveTolerance, 0.35),
    st.options.maxSubdivisionsPerCurve,
  );
  if (path.segs.isEmpty || path.totalLen <= 1e-5) {
    st.motionRangeByGid[gid] = (0, 0);
    return 'mat3(1.0)';
  }

  const int kSamples = 48;
  final int start = st.motionSamples.length;
  for (int i = 0; i <= kSamples; i++) {
    st.motionSamples.add(
      _sampleMotionSegsAt(path.segs, (i / kSamples) * path.totalLen),
    );
  }
  st.motionRangeByGid[gid] = (start, kSamples);
  st.needsEvalMotion = true;
  return 'evalMotionMat($progressExpr, $start, $kSamples, $autoOrient)';
}

String _paintColorExpr(int pid, IrPaint paint, String pVar, _EmitState st) {
  final int? sid = paint.shaderId;
  if (sid != null && sid >= 0 && sid < st.doc.shaders.length) {
    return _shaderColorExpr(sid, st.doc.shaders[sid], pVar, st);
  }
  final int? colTr = st.lookup(
    TrackTargetKind.paint,
    0,
    pid,
    AnimatedProperty.color,
  );
  return colTr != null ? _trackExpr(colTr, st) : _argbVec4(paint.color);
}

String _shaderColorExpr(int sid, IrShader sh, String pVar, _EmitState st) {
  final String name = 'grad_$sid';
  final int? startTr =
      st.lookup(TrackTargetKind.shader, 0, sid, AnimatedProperty.gradientStart);
  final int? endTr =
      st.lookup(TrackTargetKind.shader, 0, sid, AnimatedProperty.gradientEnd);
  final int? stopsTr =
      st.lookup(TrackTargetKind.shader, 0, sid, AnimatedProperty.gradientStops);
  final bool animPts = startTr != null || endTr != null;
  final String aExpr = startTr != null
      ? _trackExpr(startTr, st)
      : 'vec2(${_f(sh.startX)}, ${_f(sh.startY)})';
  final String bExpr = endTr != null
      ? _trackExpr(endTr, st)
      : 'vec2(${_f(sh.endX)}, ${_f(sh.endY)})';

  if (st.emittedFns.add(name)) {
    final StringBuffer fn = st.geomHelpers;
    fn.writeln(
      animPts ? 'vec4 $name(vec2 p, vec2 a, vec2 b) {' : 'vec4 $name(vec2 p) {',
    );
    _emitGradientCoordT(fn, sh, (animPts: animPts, aExpr: aExpr, bExpr: bExpr));
    if (stopsTr != null &&
        st.tracks[stopsTr].keyframes.isNotEmpty &&
        (st.tracks[stopsTr].keyframes.first.floatListValue?.length ?? 0) >= 5) {
      _emitAnimatedGradientStops(fn, stopsTr, st);
    } else {
      _emitStaticGradientStops(fn, sh);
    }
    fn.writeln('}');
  }
  return animPts ? '$name($pVar, $aExpr, $bExpr)' : '$name($pVar)';
}

void _emitGradientCoordT(
  StringBuffer fn,
  IrShader sh,
  ({bool animPts, String aExpr, String bExpr}) pts,
) {
  switch (sh.kind) {
    case ShaderKind.linearGradient:
      _emitLinearGradientRawT(fn, pts);
    case ShaderKind.sweepGradient:
      _emitSweepGradientRawT(fn, sh, pts);
    case ShaderKind.radialGradient || ShaderKind.customGlsl:
      _emitRadialGradientRawT(fn, sh, pts);
  }
  _emitGradientTileMode(fn, sh.tileMode);
}

void _emitLinearGradientRawT(
  StringBuffer fn,
  ({bool animPts, String aExpr, String bExpr}) pts,
) {
  if (!pts.animPts) {
    fn
      ..writeln('  vec2 a = ${pts.aExpr};')
      ..writeln('  vec2 b = ${pts.bExpr};');
  }
  fn
    ..writeln('  vec2 ab = b - a;')
    ..writeln('  float denom = max(dot(ab, ab), 1e-5);')
    ..writeln('  float t = dot(p - a, ab) / denom;');
}

void _emitSweepGradientRawT(
  StringBuffer fn,
  IrShader sh,
  ({bool animPts, String aExpr, String bExpr}) pts,
) {
  const double kTwoPi = 6.2831853;
  final String ctrExpr = pts.animPts ? 'a' : pts.aExpr;
  final double startAngle = sh.endX;
  final double rawSpan = sh.endY - sh.endX;
  final double span = rawSpan > 1e-5 ? rawSpan : kTwoPi;
  fn
    ..writeln('  vec2 d = p - $ctrExpr;')
    ..writeln('  float ang = atan(d.y, d.x);')
    ..writeln('  if (ang < 0.0) ang += 6.2831853;')
    ..writeln(
      '  float t = (ang - ${_f(startAngle)}) / ${_f(span)};',
    );
}

void _emitRadialGradientRawT(
  StringBuffer fn,
  IrShader sh,
  ({bool animPts, String aExpr, String bExpr}) pts,
) {
  final String ctrVar;
  if (pts.animPts) {
    fn.writeln('  float rad = max(length(b - a), 1e-4);');
    ctrVar = 'a';
  } else {
    final double rad = sh.radius > 1e-4
        ? sh.radius
        : math.sqrt(
            (sh.endX - sh.startX) * (sh.endX - sh.startX) +
                (sh.endY - sh.startY) * (sh.endY - sh.startY),
          );
    fn
      ..writeln('  vec2 c = ${pts.aExpr};')
      ..writeln('  float rad = max(${_f(rad)}, 1e-4);');
    ctrVar = 'c';
  }
  final double fOffX = sh.focalX != null ? sh.focalX! - sh.startX : 0.0;
  final double fOffY = sh.focalY != null ? sh.focalY! - sh.startY : 0.0;
  final bool hasFocalOffset = sh.kind == ShaderKind.radialGradient &&
      (fOffX.abs() > 1e-4 || fOffY.abs() > 1e-4);
  if (hasFocalOffset) {
    fn
      ..writeln('  vec2 fOff = vec2(${_f(fOffX)}, ${_f(fOffY)});')
      ..writeln('  vec2 d = p - ($ctrVar + fOff);')
      ..writeln('  float fa = max(rad * rad - dot(fOff, fOff), 1e-6);')
      ..writeln('  float fb = dot(d, fOff);')
      ..writeln('  float fq = dot(d, d);')
      ..writeln('  float t = (fb + sqrt(max(fb * fb + fa * fq, 0.0))) / fa;');
  } else {
    fn.writeln('  float t = length(p - $ctrVar) / rad;');
  }
}

void _emitGradientTileMode(StringBuffer fn, CodecTileMode tileMode) {
  switch (tileMode) {
    case CodecTileMode.clamp:
      fn.writeln('  t = clamp(t, 0.0, 1.0);');
    case CodecTileMode.repeated:
      fn.writeln('  t = fract(t);');
    case CodecTileMode.mirror:
      fn
        ..writeln('  float tm = mod(t, 2.0);')
        ..writeln('  t = (tm > 1.0) ? (2.0 - tm) : tm;');
    case CodecTileMode.decal:
      fn.writeln('  if (t < 0.0 || t > 1.0) return vec4(0.0);');
  }
}

void _emitAnimatedGradientStops(StringBuffer fn, int stopsTr, _EmitState st) {
  st.usedTrackIds.add(stopsTr);
  final List<IrKeyframe> kfs = st.tracks[stopsTr].keyframes;
  int stopCount = kfs.first.floatListValue!.length ~/ 5;
  for (final IrKeyframe k in kfs) {
    final int c = (k.floatListValue?.length ?? 0) ~/ 5;
    if (c < stopCount) stopCount = c;
  }
  if (stopCount <= 0) {
    fn.writeln('  return vec4(1.0);');
    return;
  }
  for (int si = 0; si < stopCount; si++) {
    final int o = si * 5;
    fn
      ..writeln('  float gs$si = ${_packStopOffsetExpr(kfs, o, st)};')
      ..writeln('  vec4 gc$si = ${_packStopColorExpr(kfs, o, st)};');
  }
  fn.writeln('  vec4 col = gc0;');
  for (int si = 0; si + 1 < stopCount; si++) {
    fn.writeln(
      '  if (t >= gs$si) col = mix(gc$si, gc${si + 1}, clamp((t - gs$si) / max(1e-4, gs${si + 1} - gs$si), 0.0, 1.0));',
    );
  }
  fn.writeln('  return col;');
}

String _packStopOffsetExpr(List<IrKeyframe> kfs, int o, _EmitState st) {
  final double sFirst = kfs.first.floatListValue![o];
  final bool sConst = kfs.every(
    (IrKeyframe k) => (k.floatListValue![o] - sFirst).abs() <= 1e-4,
  );
  if (sConst) return _f(sFirst);
  final int sStart = st.kfScalar.length;
  for (final IrKeyframe k in kfs) {
    st.kfScalar.add((
      k.frame,
      k.floatListValue![o],
      _interpCode(k.interpolation).toDouble(),
      _internKfEase(k, st).toDouble(),
    ));
  }
  st.needsEvalScalar = true;
  return 'evalScalar(uFrame, $sStart, ${kfs.length})';
}

int _gradStopArgbAt(IrKeyframe k, int o) {
  final List<double> v = k.floatListValue!;
  final int ri = (v[o + 1] * 255.0).round().clamp(0, 255);
  final int gi = (v[o + 2] * 255.0).round().clamp(0, 255);
  final int bi = (v[o + 3] * 255.0).round().clamp(0, 255);
  final int ai = (v[o + 4] * 255.0).round().clamp(0, 255);
  return (ai << 24) | (ri << 16) | (gi << 8) | bi;
}

String _packStopColorExpr(List<IrKeyframe> kfs, int o, _EmitState st) {
  final int cFirst = _gradStopArgbAt(kfs.first, o);
  final bool cConst =
      kfs.every((IrKeyframe k) => _gradStopArgbAt(k, o) == cFirst);
  if (cConst) return _argbVec4(cFirst);
  final int cStart = _appendColorKeyframes(
    kfs,
    (IrKeyframe k) => _gradStopArgbAt(k, o),
    st,
  );
  return 'evalColor(uFrame, $cStart, ${kfs.length})';
}

void _emitStaticGradientStops(StringBuffer fn, IrShader sh) {
  if (sh.colors.isEmpty) {
    fn.writeln('  return vec4(1.0);');
    return;
  }
  if (sh.colors.length == 1) {
    fn.writeln('  return ${_argbVec4(sh.colors.first)};');
    return;
  }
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

enum _DashMode { none, singlePair, staticMulti, animMulti }

typedef _DashPlan = ({
  _DashMode mode,
  String lenExpr,
  String periodExpr,
  String offExpr,
  int spanStart,
  int spanCount,
  String s01Expr,
  String s23Expr,
});

const _DashPlan _kNoDashPlan = (
  mode: _DashMode.none,
  lenExpr: '0.0',
  periodExpr: '0.0',
  offExpr: '0.0',
  spanStart: 0,
  spanCount: 0,
  s01Expr: 'vec4(0.0)',
  s23Expr: 'vec4(0.0)',
);

List<double> _normalizeDashArray(List<double> raw) {
  if (raw.isEmpty) return const <double>[];
  final List<double> cleaned = <double>[
    for (final double v in raw) v.isFinite && v > 0.0 ? v : 0.0,
  ];
  final double sum = cleaned.fold<double>(0.0, (double a, double b) => a + b);
  if (sum <= 1e-4) return const <double>[];
  return cleaned.length.isOdd ? <double>[...cleaned, ...cleaned] : cleaned;
}

({List<(double, double)> spans, double period}) _dashArrayToSpans(
  List<double> normalized, {
  int? maxPairs,
}) {
  final int rawPairs = normalized.length ~/ 2;
  final int pairs = maxPairs != null ? math.min(rawPairs, maxPairs) : rawPairs;
  final List<(double, double)> spans = <(double, double)>[];
  double acc = 0.0;
  for (int i = 0; i < pairs; i++) {
    final double on = normalized[i * 2];
    final double off = normalized[i * 2 + 1];
    spans.add((acc, acc + on));
    acc += on + off;
  }
  return (spans: spans, period: math.max(acc, 1e-4));
}

(double, double) _dashPairForKeyframe(IrKeyframe k) {
  final List<double> norm =
      _normalizeDashArray(k.floatListValue ?? const <double>[]);
  if (norm.length < 2) return (0.5, 1.0);
  final double d = math.max(0.5, norm[0]);
  final double g = math.max(0.5, norm[1]);
  return (d, d + g);
}

String _dashTrackVecExpr(int dashTr, _EmitState st) {
  final (int, String) dashCacheKey = (dashTr, st.frameExpr);
  final String? cached = st.trackExprCache[dashCacheKey];
  if (cached != null) return cached;
  st.usedTrackIds.add(dashTr);
  final List<IrKeyframe> kfs = st.tracks[dashTr].keyframes;
  final String vecExpr;
  if (kfs.isEmpty) {
    vecExpr = 'vec2(1.0, 2.0)';
  } else if (kfs.length == 1) {
    final (double d, double p) = _dashPairForKeyframe(kfs.first);
    vecExpr = 'vec2(${_f(d)}, ${_f(p)})';
  } else {
    final int start = st.kfVec2.length;
    for (final IrKeyframe k in kfs) {
      final (double d, double p) = _dashPairForKeyframe(k);
      st.kfVec2.add((k.frame, d, p, _interpCode(k.interpolation).toDouble()));
      st.kfVec2Meta.add((_internKfEase(k, st).toDouble(), -1.0));
    }
    st.needsEvalVec2 = true;
    vecExpr = 'evalVec2(${st.frameExpr}, $start, ${kfs.length})';
  }
  return st.trackExprCache[dashCacheKey] = vecExpr;
}

String _packAnimDashSpanExpr(
  int spanIndex,
  List<IrKeyframe> kfs,
  List<({List<(double, double)> spans, double period})> kfData,
  _EmitState st,
) {
  (double, double) spanAt(int ki) {
    final ({List<(double, double)> spans, double period}) d = kfData[ki];
    return spanIndex < d.spans.length
        ? d.spans[spanIndex]
        : (d.period, d.period);
  }

  if (kfs.length == 1) {
    final (double s0, double s1) = spanAt(0);
    return 'vec2(${_f(s0)}, ${_f(s1)})';
  }
  final int start = st.kfVec2.length;
  for (int ki = 0; ki < kfs.length; ki++) {
    final IrKeyframe k = kfs[ki];
    final (double s0, double s1) = spanAt(ki);
    st.kfVec2.add((k.frame, s0, s1, _interpCode(k.interpolation).toDouble()));
    st.kfVec2Meta.add((_internKfEase(k, st).toDouble(), -1.0));
  }
  st.needsEvalVec2 = true;
  return 'evalVec2(${st.frameExpr}, $start, ${kfs.length})';
}

String _packAnimDashPeriodExpr(
  List<IrKeyframe> kfs,
  List<({List<(double, double)> spans, double period})> kfData,
  _EmitState st,
) {
  if (kfs.length == 1) return _f(math.max(kfData.first.period, 1e-4));
  final int pStart = st.kfScalar.length;
  for (int ki = 0; ki < kfs.length; ki++) {
    final IrKeyframe k = kfs[ki];
    st.kfScalar.add((
      k.frame,
      math.max(kfData[ki].period, 1e-4),
      _interpCode(k.interpolation).toDouble(),
      _internKfEase(k, st).toDouble(),
    ));
  }
  st.needsEvalScalar = true;
  return 'max(evalScalar(${st.frameExpr}, $pStart, ${kfs.length}), 1e-4)';
}

_DashPlan _resolveAnimMultiDash(
  int dashTr,
  String offExpr,
  int pairCount,
  _EmitState st,
) {
  st.usedTrackIds.add(dashTr);
  final List<IrKeyframe> kfs = st.tracks[dashTr].keyframes;
  final List<({List<(double, double)> spans, double period})> kfData =
      <({List<(double, double)> spans, double period})>[
    for (final IrKeyframe k in kfs)
      _dashArrayToSpans(
        _normalizeDashArray(k.floatListValue ?? const <double>[]),
        maxPairs: pairCount,
      ),
  ];

  final List<String> spanExprs = List<String>.generate(
    4,
    (int si) => si < pairCount
        ? _packAnimDashSpanExpr(si, kfs, kfData, st)
        : 'vec2(0.0)',
  );

  return (
    mode: _DashMode.animMulti,
    lenExpr: '0.0',
    periodExpr: _packAnimDashPeriodExpr(kfs, kfData, st),
    offExpr: offExpr,
    spanStart: 0,
    spanCount: pairCount,
    s01Expr: 'vec4(${spanExprs[0]}, ${spanExprs[1]})',
    s23Expr: 'vec4(${spanExprs[2]}, ${spanExprs[3]})',
  );
}

_DashPlan _resolvePaintDash(int pid, IrPaint paint, _EmitState st) {
  if (paint.style != CodecPaintStyle.stroke) return _kNoDashPlan;
  final int? dashArrTr =
      st.lookup(TrackTargetKind.paint, 0, pid, AnimatedProperty.dashArray);
  final String offExpr = _paintScalarExpr(
    pid,
    AnimatedProperty.dashOffset,
    paint.dashOffset,
    st,
  );
  if (dashArrTr != null) {
    final List<IrKeyframe> kfs = st.tracks[dashArrTr].keyframes;
    int maxPairs = 1;
    for (final IrKeyframe k in kfs) {
      final int n =
          _normalizeDashArray(k.floatListValue ?? const <double>[]).length ~/ 2;
      if (n > maxPairs) maxPairs = n;
    }
    final int clampedPairs = maxPairs.clamp(1, 4);
    if (clampedPairs >= 2 && kfs.isNotEmpty) {
      return _resolveAnimMultiDash(dashArrTr, offExpr, clampedPairs, st);
    }
    final String vecExpr = _dashTrackVecExpr(dashArrTr, st);
    return (
      mode: _DashMode.singlePair,
      lenExpr: 'max(($vecExpr).x, 0.5)',
      periodExpr: 'max(($vecExpr).y, 1.0)',
      offExpr: offExpr,
      spanStart: 0,
      spanCount: 1,
      s01Expr: 'vec4(0.0)',
      s23Expr: 'vec4(0.0)',
    );
  }

  final List<double> norm =
      _normalizeDashArray(paint.dashArray ?? const <double>[]);
  if (norm.isEmpty) return _kNoDashPlan;
  if (norm.length == 2) {
    return (
      mode: _DashMode.singlePair,
      lenExpr: _f(norm[0]),
      periodExpr: _f(math.max(norm[0] + norm[1], 1e-4)),
      offExpr: offExpr,
      spanStart: 0,
      spanCount: 1,
      s01Expr: 'vec4(0.0)',
      s23Expr: 'vec4(0.0)',
    );
  }
  final ({List<(double, double)> spans, double period}) data =
      _dashArrayToSpans(norm);
  final (int spanStart, int spanCount) = st.internDashSpans(data.spans);
  return (
    mode: _DashMode.staticMulti,
    lenExpr: '0.0',
    periodExpr: _f(data.period),
    offExpr: offExpr,
    spanStart: spanStart,
    spanCount: spanCount,
    s01Expr: 'vec4(0.0)',
    s23Expr: 'vec4(0.0)',
  );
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

(String ctr, String hs, String rad) _rectParamExprs(
  int gid,
  IrGeometry g,
  _EmitState st, {
  double extraRound = 0.0,
}) {
  final double x = g.params.isNotEmpty ? g.params[0] : 0.0;
  final double y = g.params.length > 1 ? g.params[1] : 0.0;
  final double w = g.params.length > 2 ? g.params[2] : 0.0;
  final double h = g.params.length > 3 ? g.params[3] : 0.0;
  final double rx = g.params.length > 4 ? g.params[4] : 0.0;
  final String posExpr = _geomPosExpr(gid, x, y, st);
  final String wExpr = _geomScalarExpr(gid, AnimatedProperty.sizeX, w, st);
  final String hExpr = _geomScalarExpr(gid, AnimatedProperty.sizeY, h, st);
  final String baseRExpr =
      _geomScalarExpr(gid, AnimatedProperty.cornerRadius, rx, st);
  final String rExpr =
      extraRound > 0.05 ? 'max($baseRExpr, ${_f(extraRound)})' : baseRExpr;
  final String hs = 'vec2(0.5 * ($wExpr), 0.5 * ($hExpr))';
  final String ctr = '($posExpr) + $hs';
  final String rad = 'clamp($rExpr, 0.0, min(0.5 * ($wExpr), 0.5 * ($hExpr)))';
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

(
  String ctr,
  String pts,
  String outerR,
  String innerR,
  String rotRad,
  bool isStar,
) _polystarParamExprs(int gid, IrGeometry g, _EmitState st) {
  final bool isStar = g.params.isNotEmpty && g.params[0] >= 0.5;
  final String pts = _geomScalarExpr(
    gid,
    AnimatedProperty.starPoints,
    g.params.length > 1 ? g.params[1] : 5.0,
    st,
  );
  final int? posTr =
      st.lookup(TrackTargetKind.geometry, 0, gid, AnimatedProperty.position);
  final String ctr = posTr != null
      ? _trackExpr(posTr, st)
      : 'vec2(${_f(g.params.length > 2 ? g.params[2] : 0.0)}, '
          '${_f(g.params.length > 3 ? g.params[3] : 0.0)})';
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

// ---------------------------------------------------------------------------
// Formatting & shared utility helpers
// ---------------------------------------------------------------------------

IrGeometry _asPathGeometry(IrGeometry g) =>
    (g.kind == GeometryKind.staticPath || g.kind == GeometryKind.morphPath)
        ? g
        : bakeParametricToPath(g);

bool _isCompoundEvenOddGeoms(List<int> geomIds, _EmitState st) =>
    geomIds.length > 1 &&
    geomIds.any(
      (int id) =>
          id < st.doc.geometries.length &&
          st.doc.geometries[id].fillRule == PathFillRule.evenOdd,
    );

double _affineAaScale(Affine2D inv) => math.sqrt(
      0.5 * (inv.a * inv.a + inv.b * inv.b + inv.c * inv.c + inv.d * inv.d),
    );

({List<List<int>> children, List<int> roots}) _buildCompTree(
  IrComposition comp,
) {
  final int nNodes = comp.nodes.length;
  final List<List<int>> children =
      List<List<int>>.generate(nNodes, (_) => <int>[]);
  final List<int> roots = <int>[];
  for (int i = 0; i < nNodes; i++) {
    final int p = comp.nodes[i].parentId;
    if (p < 0 || p >= nNodes) {
      roots.add(i);
    } else {
      children[p].add(i);
    }
  }
  return (children: children, roots: roots);
}

double _staticRoundRadiusForEffect(int fxId, IrEffect fx, _EmitState st) {
  if (_isEffectRoundAnimated(fxId, st.tracks)) return 0.0;
  final int? rTr = st.lookup(
    TrackTargetKind.effect,
    0,
    fxId,
    AnimatedProperty.roundRadius,
  );
  final double r = (rTr != null && st.tracks[rTr].keyframes.isNotEmpty)
      ? st.tracks[rTr].keyframes.first.scalarValue
      : (fx.params.isNotEmpty ? fx.params[0] : 0.0);
  return r > 0.05 ? r : 0.0;
}

({int? trimFxId, int? repeaterFxId, bool hasRepeater, double roundRadius})
    _findLeafEffects(
  IrNode node,
  _EmitState st,
) {
  int? trimFxId;
  int? repeaterFxId;
  double roundRadius = 0.0;
  for (final int fxId in node.effectIds) {
    if (fxId < 0 || fxId >= st.doc.effects.length) continue;
    final IrEffect fx = st.doc.effects[fxId];
    switch (fx.kind) {
      case EffectKind.trimPath:
        trimFxId = fxId;
      case EffectKind.repeater:
        repeaterFxId = fxId;
      case EffectKind.roundCorners:
        final double r = _staticRoundRadiusForEffect(fxId, fx, st);
        if (r > 0.0) roundRadius = r;
      default:
        break;
    }
  }
  final bool hasRepeater = repeaterFxId != null &&
      st.doc.effects[repeaterFxId].params.length >= 11 &&
      st.doc.effects[repeaterFxId].params[0].round().clamp(1, 32) > 1;
  return (
    trimFxId: trimFxId,
    repeaterFxId: repeaterFxId,
    hasRepeater: hasRepeater,
    roundRadius: roundRadius,
  );
}

({String start, String end, String off}) _trimEffectExprs(
  int? trimFxId,
  _EmitState st,
) {
  if (trimFxId == null) return (start: '0.0', end: '1.0', off: '0.0');
  final IrEffect fx = st.doc.effects[trimFxId];
  return (
    start: _effectScalarExpr(
      trimFxId,
      AnimatedProperty.trimStart,
      fx.params.isNotEmpty ? fx.params[0] : 0.0,
      st,
    ),
    end: _effectScalarExpr(
      trimFxId,
      AnimatedProperty.trimEnd,
      fx.params.length > 1 ? fx.params[1] : 1.0,
      st,
    ),
    off: _effectScalarExpr(
      trimFxId,
      AnimatedProperty.trimOffset,
      fx.params.length > 2 ? fx.params[2] : 0.0,
      st,
    ),
  );
}

({bool hasIn, bool hasOut}) _nodeFrameRangeFlags(IrNode n, _EmitState st) => (
      hasIn: n.inFrame.isFinite &&
          n.inFrame > st.inPoint + 1e-4 &&
          n.inFrame > -1e6,
      hasOut: n.outFrame.isFinite &&
          n.outFrame < st.outPoint - 1e-4 &&
          n.outFrame < 1e6,
    );

int _interpCode(InterpolationMode m) => switch (m) {
      InterpolationMode.hold => 1,
      InterpolationMode.cubicBezier => 2,
      InterpolationMode.linear => 0,
    };

int _strokeCapCode(CodecStrokeCap cap) => switch (cap) {
      CodecStrokeCap.butt => 0,
      CodecStrokeCap.round => 1,
      CodecStrokeCap.square => 2,
    };

int _blendModeCode(CodecBlendMode m) => switch (m) {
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

String _blendFuncName(CodecBlendMode m) => switch (m) {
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

String _floatListToMat3(List<double>? m) {
  if (m == null || m.length < 6) return 'mat3(1.0)';
  return 'mat3(${_f(m[0])}, ${_f(m[1])}, 0.0, '
      '${_f(m[2])}, ${_f(m[3])}, 0.0, '
      '${_f(m[4])}, ${_f(m[5])}, 1.0)';
}

String _argbVec4(int argb) {
  final double a = ((argb >>> 24) & 0xFF) / 255.0;
  final double r = ((argb >>> 16) & 0xFF) / 255.0;
  final double g = ((argb >>> 8) & 0xFF) / 255.0;
  final double b = (argb & 0xFF) / 255.0;
  return 'vec4(${_f(r)},${_f(g)},${_f(b)},${_f(a)})';
}

String _f(double v) {
  if (!v.isFinite || v.abs() < 1e-6) return '0.0';
  final double av = v.abs();
  final int decimals = av >= 100.0 ? 2 : (av >= 10.0 ? 3 : 4);
  final String s = v.toStringAsFixed(decimals);
  if (!s.contains('.')) return '$s.0';
  int end = s.length;
  while (end > 2 && s[end - 1] == '0' && s[end - 2] != '.') {
    end--;
  }
  return s.substring(0, end);
}
