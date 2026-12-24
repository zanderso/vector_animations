// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'animation_evaluator.dart';

typedef _KeyframeSample = ({
  KeyframeData a,
  KeyframeData b,
  double t,
  double mix,
  bool additive,
});

extension _AnimationEvaluatorTracks on AnimationEvaluator {
  void _applyClip(
    int animIndex,
    double frame,
    double mixWeight, {
    bool additive = false,
  }) {
    if (animIndex < 0 || animIndex >= animation.data.animations.length) return;
    final AnimationClipData clip = animation.data.animations[animIndex];
    final Int32List cursors = _trackCursors[animIndex];

    for (int ti = 0; ti < clip.tracks.length; ti++) {
      _evaluateSingleTrack(
        clip.tracks[ti],
        ti,
        cursors,
        frame,
        mixWeight,
        additive: additive,
      );
    }
  }

  void _evaluateSingleTrack(
    TrackData track,
    int ti,
    Int32List cursors,
    double frame,
    double mixWeight, {
    bool additive = false,
  }) {
    final List<KeyframeData> kfs = track.keyframes;
    if (kfs.isEmpty) return;

    int idx = cursors[ti];
    if (idx >= kfs.length) idx = 0;

    if (frame <= kfs.first.frame) {
      cursors[ti] = 0;
      _applyKeyframeValue(
        track,
        (
          a: kfs.first,
          b: kfs.first,
          t: 0.0,
          mix: mixWeight,
          additive: additive
        ),
      );
      return;
    }
    if (frame >= kfs.last.frame) {
      cursors[ti] = kfs.length - 1;
      _applyKeyframeValue(
        track,
        (a: kfs.last, b: kfs.last, t: 0.0, mix: mixWeight, additive: additive),
      );
      return;
    }

    while (idx + 1 < kfs.length && kfs[idx + 1].frame <= frame) {
      idx++;
    }
    while (idx > 0 && kfs[idx].frame > frame) {
      idx--;
    }
    cursors[ti] = idx;

    final KeyframeData a = kfs[idx];
    final KeyframeData b = kfs[idx + 1];
    double t = 0.0;
    if (a.interpolation != InterpolationMode.hold) {
      final double span = b.frame - a.frame;
      final double rawT =
          span > 1e-6 ? ((frame - a.frame) / span).clamp(0.0, 1.0) : 0.0;
      t = a.interpolation == InterpolationMode.cubicBezier
          ? _sampleCubicEasing(rawT, a)
          : rawT;
    }
    _applyKeyframeValue(
      track,
      (a: a, b: b, t: t, mix: mixWeight, additive: additive),
    );
  }

  double _sampleCubicEasing(double x, KeyframeData a) {
    final double x1 = a.easingX1;
    final double y1 = a.easingY1;
    final double x2 = a.easingX2;
    final double y2 = a.easingY2;
    if (!_useEasingLut ||
        !x1.isFinite ||
        !y1.isFinite ||
        !x2.isFinite ||
        !y2.isFinite) {
      return AnimationEvaluator.solveCubicBezierY(x, x1, y1, x2, y2);
    }
    final int key = _packEasingLutKey(x1, y1, x2, y2);
    if (key < 0) {
      return AnimationEvaluator.solveCubicBezierY(x, x1, y1, x2, y2);
    }
    Float32List? lut = _easingLutCache[key];
    if (lut == null) {
      if (_easingLutCache.length >= AnimationEvaluator.maxEasingLutEntries) {
        _easingLutCache.remove(_easingLutCache.keys.first);
      }
      const int n = 64;
      lut = Float32List(n + 1);
      for (int i = 0; i <= n; i++) {
        lut[i] = AnimationEvaluator.solveCubicBezierY(i / n, x1, y1, x2, y2);
      }
      _easingLutCache[key] = lut;
    }
    final double pos = x.clamp(0.0, 1.0) * 64.0;
    final int i0 = pos.floor().clamp(0, 64);
    final int i1 = (i0 + 1).clamp(0, 64);
    return lut[i0] + (lut[i1] - lut[i0]) * (pos - i0);
  }

  void _applyKeyframeValue(TrackData track, _KeyframeSample sample) {
    switch (track.targetKind) {
      case TrackTargetKind.node:
        _applyNodeKeyframe(track, sample);
      case TrackTargetKind.paint:
        _applyPaintKeyframe(track, sample);
      case TrackTargetKind.geometry:
        _applyGeometryKeyframe(track, sample);
      case TrackTargetKind.effect:
        _applyEffectKeyframe(track, sample);
      case TrackTargetKind.shader:
        _applyShaderKeyframe(track, sample);
      case TrackTargetKind.nestedInput:
        _applyNestedInputKeyframe(track, sample);
      case TrackTargetKind.viewModelProperty:
        _applyViewModelKeyframe(track, sample);
      case TrackTargetKind.textRun:
        _applyTextRunKeyframe(track, sample);
      case TrackTargetKind.liveConstraint:
        _applyLiveConstraintKeyframe(track, sample);
      case TrackTargetKind.liveFlex:
        _applyLiveFlexKeyframe(track, sample);
    }
  }

  void _applyNodeKeyframe(TrackData track, _KeyframeSample s) {
    if (track.compositionIndex >= nodeStatesByComp.length) return;
    final List<EvaluatedNodeState> nodes =
        nodeStatesByComp[track.compositionIndex];
    if (track.targetId >= nodes.length) return;
    final EvaluatedNodeState st = nodes[track.targetId];
    final NodeData restNode = animation
        .data.compositions[track.compositionIndex].nodes[track.targetId];
    final KeyframeData a = s.a;
    final KeyframeData b = s.b;
    final double t = s.t;
    final double mix = s.mix;
    final bool additive = s.additive;
    final double scalar = a.scalarValue + (b.scalarValue - a.scalarValue) * t;

    switch (track.property) {
      case AnimatedProperty.positionX:
        st.posX = _blendNodeProp(
          st.posX,
          scalar,
          restNode.transform.posX,
          mix,
          additive,
        );
      case AnimatedProperty.positionY:
        st.posY = _blendNodeProp(
          st.posY,
          scalar,
          restNode.transform.posY,
          mix,
          additive,
        );
      case AnimatedProperty.position:
        final (double x, double y) =
            (a.hasSpatialTangents && t > 0.0 && t < 1.0)
                ? _evalSpatialCubic(a, b, t)
                : (
                    a.vec2X + (b.vec2X - a.vec2X) * t,
                    a.vec2Y + (b.vec2Y - a.vec2Y) * t
                  );
        st.posX = _blendNodeProp(
          st.posX,
          x,
          restNode.transform.posX,
          mix,
          additive,
        );
        st.posY = _blendNodeProp(
          st.posY,
          y,
          restNode.transform.posY,
          mix,
          additive,
        );
      case AnimatedProperty.anchor:
        st.anchorX = _blendNodeProp(
          st.anchorX,
          a.vec2X + (b.vec2X - a.vec2X) * t,
          restNode.transform.anchorX,
          mix,
          additive,
        );
        st.anchorY = _blendNodeProp(
          st.anchorY,
          a.vec2Y + (b.vec2Y - a.vec2Y) * t,
          restNode.transform.anchorY,
          mix,
          additive,
        );
      case AnimatedProperty.scale:
        st.scaleX = _blendNodeProp(
          st.scaleX,
          a.vec2X + (b.vec2X - a.vec2X) * t,
          restNode.transform.scaleX,
          mix,
          additive,
        );
        st.scaleY = _blendNodeProp(
          st.scaleY,
          a.vec2Y + (b.vec2Y - a.vec2Y) * t,
          restNode.transform.scaleY,
          mix,
          additive,
        );
      case AnimatedProperty.scaleX:
        st.scaleX = _blendNodeProp(
          st.scaleX,
          scalar,
          restNode.transform.scaleX,
          mix,
          additive,
        );
      case AnimatedProperty.scaleY:
        st.scaleY = _blendNodeProp(
          st.scaleY,
          scalar,
          restNode.transform.scaleY,
          mix,
          additive,
        );
      case AnimatedProperty.rotation:
        st.rotation = _blendNodeProp(
          st.rotation,
          scalar,
          restNode.transform.rotation,
          mix,
          additive,
        );
      case AnimatedProperty.skew:
        st.skew = _blendNodeProp(
          st.skew,
          scalar,
          restNode.transform.skew,
          mix,
          additive,
        );
      case AnimatedProperty.skewAxis:
        st.skewAxis = _blendNodeProp(
          st.skewAxis,
          scalar,
          restNode.transform.skewAxis,
          mix,
          additive,
        );
      case AnimatedProperty.opacity:
        st.opacity = _blendNodeProp(
          st.opacity,
          scalar.clamp(0.0, 1.0),
          restNode.opacity,
          mix,
          additive,
        ).clamp(0.0, 1.0);
      case AnimatedProperty.visible:
        st.visible = t < 1.0 ? a.boolValue : b.boolValue;
      case AnimatedProperty.motionPathProgress:
        final double base =
            st.motionPathProgress >= 0.0 ? st.motionPathProgress : scalar;
        st.motionPathProgress = _blendScalar(base, scalar, mix);
      case AnimatedProperty.timeRemap:
        st.timeRemapSeconds = scalar;
      case AnimatedProperty.soloActiveChild:
        st.soloActiveChild = t < 1.0 ? a.intValue : b.intValue;
      case AnimatedProperty.boneLength:
        st.boneLength = _blendScalar(st.boneLength, scalar, mix);
      case AnimatedProperty.flexOffsetX:
        _applyFlexOffsetKeyframe(track, st, s, false);
      case AnimatedProperty.flexOffsetY:
        _applyFlexOffsetKeyframe(track, st, s, true);
      case AnimatedProperty.affineMatrix:
        _applyNodeAffineMatrixKeyframe(st, s);
      default:
        break;
    }
  }

  void _applyFlexOffsetKeyframe(
    TrackData track,
    EvaluatedNodeState st,
    _KeyframeSample s,
    bool isY,
  ) {
    final double v =
        s.a.scalarValue + (s.b.scalarValue - s.a.scalarValue) * s.t;
    final bool snap = track.keyframes.length == 1 &&
        s.a.interpolation == InterpolationMode.hold;
    if (_deferFlexOffsets && _layerFlexAccum != null) {
      _layerFlexAccum![(track.compositionIndex, track.targetId, isY)] =
          (v, snap);
      return;
    }
    final double delta = v * (snap ? 1.0 : s.mix);
    if (isY) {
      st.posY += delta;
    } else {
      st.posX += delta;
    }
  }

  void _applyNodeAffineMatrixKeyframe(
    EvaluatedNodeState st,
    _KeyframeSample s,
  ) {
    if (s.mix.abs() <= 1e-6) return;
    final Float32List? av = s.a.floatListValue;
    final Float32List? bv = s.b.floatListValue;
    if (av == null || bv == null || av.length != 6 || bv.length != 6) return;
    final _Mat2D target = _blendAffine2D(
      (av[0], av[1], av[2], av[3], av[4], av[5]),
      (bv[0], bv[1], bv[2], bv[3], bv[4], bv[5]),
      s.t,
    );
    final _Mat2D result = (s.mix - 1.0).abs() < 1e-4
        ? target
        : _blendAffine2D(
            _nodeStateEffectiveLocalAffine(st),
            target,
            s.mix.clamp(0.0, 1.0),
          );
    final Float32List out = st.affineScratch;
    out[0] = result.$1;
    out[1] = result.$2;
    out[2] = result.$3;
    out[3] = result.$4;
    out[4] = result.$5;
    out[5] = result.$6;
    st.affineMatrix = out;
  }

  void _applyPaintKeyframe(TrackData track, _KeyframeSample s) {
    if (s.mix.abs() <= 1e-6 || track.targetId >= paintStates.length) return;
    final EvaluatedPaintState p = paintStates[track.targetId];
    final double scalar =
        s.a.scalarValue + (s.b.scalarValue - s.a.scalarValue) * s.t;
    final bool fullMix = (s.mix - 1.0).abs() < 1e-4;
    switch (track.property) {
      case AnimatedProperty.color:
        final int interp = _lerpArgb(s.a.colorValue, s.b.colorValue, s.t);
        p.color = fullMix
            ? interp
            : _lerpArgb(p.color, interp, s.mix.clamp(0.0, 1.0));
      case AnimatedProperty.opacity:
        p.opacity = _blendScalar(p.opacity, scalar.clamp(0.0, 1.0), s.mix)
            .clamp(0.0, 1.0);
      case AnimatedProperty.strokeWidth:
        p.strokeWidth = math.max(
          0.0,
          _blendScalar(p.strokeWidth, math.max(0.0, scalar), s.mix),
        );
      case AnimatedProperty.dashOffset:
        p.dashOffset = _blendScalar(p.dashOffset, scalar, s.mix);
      case AnimatedProperty.dashArray:
        _applyPaintDashArrayKeyframe(p, s, fullMix);
      default:
        break;
    }
  }

  void _applyPaintDashArrayKeyframe(
    EvaluatedPaintState p,
    _KeyframeSample s,
    bool fullMix,
  ) {
    final Float32List? av = s.a.floatListValue;
    if (av == null || av.isEmpty) return;
    final Float32List? bv = s.b.floatListValue;
    final bool hasB = bv != null && bv.isNotEmpty;
    final int n = hasB ? math.min(av.length, bv.length) : av.length;
    final Float32List? prev = p.dashArray;
    final int prevLen = prev?.length ?? 0;
    Float32List? out = p._dashScratch;
    if (out == null || out.length != n) {
      out = Float32List(n);
      p._dashScratch = out;
    }
    for (int i = 0; i < n; i++) {
      final double bVal = hasB ? bv[i] : av[i];
      final double v = math.max(0.0, av[i] + (bVal - av[i]) * s.t);
      if (fullMix) {
        out[i] = v;
        continue;
      }
      final double baseVal = prevLen > 0 ? prev![i % prevLen] : 0.0;
      out[i] = math.max(0.0, baseVal + (v - baseVal) * s.mix);
    }
    p.dashArray = out;
  }

  void _applyGeometryKeyframe(TrackData track, _KeyframeSample s) {
    final bool geomSnapHold = track.keyframes.length == 1 &&
        s.a.interpolation == InterpolationMode.hold &&
        (track.property == AnimatedProperty.sizeX ||
            track.property == AnimatedProperty.sizeY);
    if ((!geomSnapHold && s.mix.abs() <= 1e-6) ||
        track.targetId >= animation.data.geometries.length) {
      return;
    }
    final double effMix = geomSnapHold ? 1.0 : s.mix;
    if (track.property == AnimatedProperty.pathVertices) {
      _applyPathVerticesKeyframe(
          track.targetId, s, (effMix - 1.0).abs() < 1e-4);
      return;
    }
    final Float32List? params = geometryParamOverrides[track.targetId];
    if (params == null) return;
    _applyParametricGeometryKeyframe(track, params, s, effMix);
  }

  void _applyPathVerticesKeyframe(
    int targetId,
    _KeyframeSample s,
    bool fullMix,
  ) {
    final Float32List? av = s.a.floatListValue;
    final Float32List? bv = s.b.floatListValue;
    if (av == null || bv == null || av.length != bv.length) return;
    final Float32List dst = _ensureCoordOverride(targetId, av, fullMix);
    if (fullMix) {
      for (int i = 0; i < av.length; i++) {
        dst[i] = av[i] + (bv[i] - av[i]) * s.t;
      }
      return;
    }
    for (int i = 0; i < av.length; i++) {
      final double v = av[i] + (bv[i] - av[i]) * s.t;
      dst[i] = dst[i] + (v - dst[i]) * s.mix;
    }
  }

  Float32List _ensureCoordOverride(
    int targetId,
    Float32List fallback,
    bool fullMix,
  ) {
    Float32List? dst = geometryCoordOverrides[targetId];
    if (dst != null && dst.length == fallback.length) return dst;
    dst = Float32List(fallback.length);
    if (!fullMix) {
      final Float32List? baseCoords =
          animation.data.geometries[targetId].coordinates;
      dst.setAll(
        0,
        (baseCoords != null && baseCoords.length == fallback.length)
            ? baseCoords
            : fallback,
      );
    }
    geometryCoordOverrides[targetId] = dst;
    return dst;
  }

  void _applyEffectKeyframe(TrackData track, _KeyframeSample s) {
    if (s.mix.abs() <= 1e-6 || track.targetId >= effectStates.length) return;
    final EffectData fx = animation.data.effects[track.targetId];
    final EvaluatedEffectState fxState = effectStates[track.targetId];
    final Float32List params = fxState.params;
    final double v =
        s.a.scalarValue + (s.b.scalarValue - s.a.scalarValue) * s.t;
    switch (track.property) {
      case AnimatedProperty.trimStart ||
            AnimatedProperty.repeaterCopies ||
            AnimatedProperty.roundRadius:
        if (params.isNotEmpty) params[0] = _blendScalar(params[0], v, s.mix);
      case AnimatedProperty.trimEnd ||
            AnimatedProperty.blurSigmaY ||
            AnimatedProperty.repeaterOffset:
        if (params.length > 1) params[1] = _blendScalar(params[1], v, s.mix);
      case AnimatedProperty.trimOffset:
        if (params.length > 2) params[2] = _blendScalar(params[2], v, s.mix);
      case AnimatedProperty.blurSigmaX:
        final int idx = fx.kind == EffectKind.dropShadow ? 2 : 0;
        if (params.length > idx) {
          params[idx] = _blendScalar(params[idx], v, s.mix);
        }
      case AnimatedProperty.position:
        if (params.length > 1) {
          params[0] = _blendScalar(
            params[0],
            s.a.vec2X + (s.b.vec2X - s.a.vec2X) * s.t,
            s.mix,
          );
          params[1] = _blendScalar(
            params[1],
            s.a.vec2Y + (s.b.vec2Y - s.a.vec2Y) * s.t,
            s.mix,
          );
        }
      case AnimatedProperty.color:
        _applyEffectColorKeyframe(fx, fxState, s);
      case AnimatedProperty.opacity:
        _applyEffectOpacityKeyframe(fx, fxState, v, s.mix);
      default:
        break;
    }
  }

  void _applyShaderKeyframe(TrackData track, _KeyframeSample s) {
    if (s.mix.abs() <= 1e-6 || track.targetId >= shaderStates.length) return;
    final EvaluatedShaderState sh = shaderStates[track.targetId];
    if (track.property == AnimatedProperty.gradientStops) {
      _applyGradientStopsKeyframe(
        sh,
        animation.data.shaders[track.targetId],
        s,
      );
      return;
    }
    final double x = s.a.vec2X + (s.b.vec2X - s.a.vec2X) * s.t;
    final double y = s.a.vec2Y + (s.b.vec2Y - s.a.vec2Y) * s.t;
    if (track.property == AnimatedProperty.gradientStart) {
      sh.startX = _blendScalar(sh.startX, x, s.mix);
      sh.startY = _blendScalar(sh.startY, y, s.mix);
      sh.dirty = true;
    } else if (track.property == AnimatedProperty.gradientEnd) {
      sh.endX = _blendScalar(sh.endX, x, s.mix);
      sh.endY = _blendScalar(sh.endY, y, s.mix);
      sh.dirty = true;
    }
  }

  void _applyNestedInputKeyframe(TrackData track, _KeyframeSample s) {
    final int precompNodeIdx = track.targetId >> 6;
    final int inputIdx = track.targetId & 0x3F;
    final (int, int, int) nKey =
        (track.compositionIndex, precompNodeIdx, inputIdx);
    if (track.valueType == KeyframeValueType.boolVal) {
      final bool v = s.t >= 0.5 ? s.b.boolValue : s.a.boolValue;
      _nestedInputOverrides[nKey] = (numVal: null, boolVal: v);
      return;
    }
    if (s.mix.abs() <= 1e-6) return;
    final double raw =
        s.a.scalarValue + (s.b.scalarValue - s.a.scalarValue) * s.t;
    final double prev = _nestedInputOverrides[nKey]?.numVal ??
        _defaultNestedInputNumber(
          track.compositionIndex,
          precompNodeIdx,
          inputIdx,
        ) ??
        raw;
    _nestedInputOverrides[nKey] = (
      numVal: _blendScalar(prev, raw, s.mix),
      boolVal: null,
    );
  }

  void _applyViewModelKeyframe(TrackData track, _KeyframeSample s) {
    if (s.mix.abs() <= 1e-6) return;
    final ViewModelRuntime? vm = viewModelRuntime;
    if (vm == null) return;
    final double raw =
        s.a.scalarValue + (s.b.scalarValue - s.a.scalarValue) * s.t;
    final List<int> path = <int>[track.targetId >> 8, track.targetId & 0xFF];
    final double prev = vm.getNumber(path, context: vmContext);
    vm.setNumber(path, _blendScalar(prev, raw, s.mix), context: vmContext);
  }

  void _applyTextRunKeyframe(TrackData track, _KeyframeSample s) {
    final int cfgId = track.targetId >> 6;
    final int runIdx = track.targetId & 0x3F;
    if (track.property == AnimatedProperty.textValue) {
      final String? str = animation.data.stringAt(s.a.intValue);
      if (str != null) {
        textRunOverrides[(cfgId, runIdx)] = str;
        _keyedTextRunsThisTick.add((cfgId, runIdx));
      }
      return;
    }
    if (s.mix.abs() <= 1e-6) return;
    final EvaluatedTextRunModifier mod = textRunModifiers.putIfAbsent(
      (cfgId, runIdx),
      EvaluatedTextRunModifier.new,
    );
    final double v =
        s.a.scalarValue + (s.b.scalarValue - s.a.scalarValue) * s.t;
    switch (track.property) {
      case AnimatedProperty.positionX:
        mod.dx = _blendScalar(mod.dx, v, s.mix);
      case AnimatedProperty.positionY:
        mod.dy = _blendScalar(mod.dy, v, s.mix);
      case AnimatedProperty.scaleX:
        mod.scaleX = _blendScalar(mod.scaleX, v, s.mix);
      case AnimatedProperty.scaleY:
        mod.scaleY = _blendScalar(mod.scaleY, v, s.mix);
      case AnimatedProperty.rotation:
        mod.rotation = _blendScalar(mod.rotation, v, s.mix);
      case AnimatedProperty.opacity:
        mod.opacity =
            _blendScalar(mod.opacity, v.clamp(0.0, 1.0), s.mix).clamp(0.0, 1.0);
      default:
        break;
    }
  }

  void _applyLiveConstraintKeyframe(TrackData track, _KeyframeSample s) {
    if (s.mix.abs() <= 1e-6) return;
    final Float32List? strengths = _liveConstraintStrengths;
    if (strengths == null || track.targetId >= strengths.length) return;
    final double v =
        s.a.scalarValue + (s.b.scalarValue - s.a.scalarValue) * s.t;
    strengths[track.targetId] =
        _blendScalar(strengths[track.targetId], v, s.mix).clamp(0.0, 1.0);
  }

  void _applyLiveFlexKeyframe(TrackData track, _KeyframeSample s) {
    if (s.mix.abs() <= 1e-6) return;
    final Float64List? widths = _lfWidth;
    if (widths == null || track.targetId >= widths.length) return;
    final double v =
        s.a.scalarValue + (s.b.scalarValue - s.a.scalarValue) * s.t;
    switch (track.property) {
      case AnimatedProperty.flexGapX:
        _lfGapH![track.targetId] =
            _blendScalar(_lfGapH![track.targetId], v, s.mix);
      case AnimatedProperty.flexGapY:
        _lfGapV![track.targetId] =
            _blendScalar(_lfGapV![track.targetId], v, s.mix);
      case AnimatedProperty.sizeX:
        widths[track.targetId] = _blendScalar(widths[track.targetId], v, s.mix);
      case AnimatedProperty.sizeY:
        _lfHeight![track.targetId] =
            _blendScalar(_lfHeight![track.targetId], v, s.mix);
      default:
        break;
    }
  }

  void _applyParametricGeometryKeyframe(
    TrackData track,
    Float32List params,
    _KeyframeSample s,
    double effGeomMix,
  ) {
    final GeometryKind kind = animation.data.geometries[track.targetId].kind;
    if (track.property == AnimatedProperty.position) {
      final int offset = kind == GeometryKind.polystar ? 2 : 0;
      if (params.length >= offset + 2) {
        final double x = s.a.vec2X + (s.b.vec2X - s.a.vec2X) * s.t;
        final double y = s.a.vec2Y + (s.b.vec2Y - s.a.vec2Y) * s.t;
        params[offset] = _blendScalar(params[offset], x, s.mix);
        params[offset + 1] = _blendScalar(params[offset + 1], y, s.mix);
      }
      return;
    }
    final double v =
        s.a.scalarValue + (s.b.scalarValue - s.a.scalarValue) * s.t;
    switch (kind) {
      case GeometryKind.rect:
        if (params.length < 6) return;
        _applyRectOrEllipseParam(
          track.property,
          params,
          v,
          (mix: s.mix, sizeMix: effGeomMix, allowCornerRadius: true),
        );
      case GeometryKind.ellipse:
        if (params.length < 4) return;
        _applyRectOrEllipseParam(
          track.property,
          params,
          v,
          (mix: s.mix, sizeMix: s.mix, allowCornerRadius: false),
        );
      case GeometryKind.polystar:
        if (params.length < 6) return;
        _applyPolystarParam(track.property, params, v, s.mix);
      case GeometryKind.staticPath ||
            GeometryKind.morphPath ||
            GeometryKind.uvMesh:
        break;
    }
  }
}

double _blendNodeProp(
  double cur,
  double target,
  double rest,
  double mix,
  bool additive,
) =>
    additive ? cur + (target - rest) * mix : _blendScalar(cur, target, mix);

/// Packs 4 quantized cubic Bézier easing handle coordinates into a single
/// web-safe 52-bit non-negative integer key (11-bit biased `x1`/`x2` covering
/// `[-0.512, 1.535]` and 15-bit biased `y1`/`y2` covering `[-16.384, 16.383]`),
/// returning `-1` for extreme out-of-range handles so callers fall back to
/// exact [AnimationEvaluator.solveCubicBezierY] evaluation.
int _packEasingLutKey(double x1, double y1, double x2, double y2) {
  final int ux1 = (x1 * 1000.0).round() + 512;
  final int ux2 = (x2 * 1000.0).round() + 512;
  if (ux1 < 0 || ux1 >= 2048 || ux2 < 0 || ux2 >= 2048) return -1;
  final int uy1 = (y1 * 1000.0).round() + 16384;
  final int uy2 = (y2 * 1000.0).round() + 16384;
  if (uy1 < 0 || uy1 >= 32768 || uy2 < 0 || uy2 >= 32768) return -1;
  final int lo = (ux1 << 15) | uy1;
  final int hi = (ux2 << 15) | uy2;
  return hi * 0x4000000 + lo;
}

(double, double) _evalSpatialCubic(KeyframeData a, KeyframeData b, double t) {
  final double ct = t.clamp(0.0, 1.0);
  final double p0x = a.vec2X;
  final double p0y = a.vec2Y;
  final double p1x = p0x + a.spatialOutX;
  final double p1y = p0y + a.spatialOutY;
  final double p3x = b.vec2X;
  final double p3y = b.vec2Y;
  final double p2x = p3x + a.spatialInX;
  final double p2y = p3y + a.spatialInY;
  final double u = 1.0 - ct;
  final double u2 = u * u;
  final double t2 = ct * ct;
  final double x =
      u2 * u * p0x + 3 * u2 * ct * p1x + 3 * u * t2 * p2x + t2 * ct * p3x;
  final double y =
      u2 * u * p0y + 3 * u2 * ct * p1y + 3 * u * t2 * p2y + t2 * ct * p3y;
  return (x, y);
}

void _applyRectOrEllipseParam(
  AnimatedProperty property,
  Float32List params,
  double v,
  ({double mix, double sizeMix, bool allowCornerRadius}) cfg,
) {
  switch (property) {
    case AnimatedProperty.positionX:
      params[0] = _blendScalar(params[0], v, cfg.mix);
    case AnimatedProperty.positionY:
      params[1] = _blendScalar(params[1], v, cfg.mix);
    case AnimatedProperty.sizeX:
      params[2] = _blendScalar(params[2], v, cfg.sizeMix);
    case AnimatedProperty.sizeY:
      params[3] = _blendScalar(params[3], v, cfg.sizeMix);
    case AnimatedProperty.cornerRadius:
      if (cfg.allowCornerRadius) {
        params[4] = _blendScalar(params[4], v, cfg.mix);
        params[5] = _blendScalar(params[5], v, cfg.mix);
      }
    default:
      break;
  }
}

void _applyPolystarParam(
  AnimatedProperty property,
  Float32List params,
  double v,
  double mix,
) {
  final int? idx = switch (property) {
    AnimatedProperty.starPoints => 1,
    AnimatedProperty.positionX => 2,
    AnimatedProperty.positionY => 3,
    AnimatedProperty.outerRadius => 4,
    AnimatedProperty.innerRadius => 5,
    AnimatedProperty.starRotation => params.length > 8 ? 8 : null,
    _ => null,
  };
  if (idx != null) {
    params[idx] = _blendScalar(params[idx], v, mix);
  }
}

void _applyEffectColorKeyframe(
  EffectData fx,
  EvaluatedEffectState fxState,
  _KeyframeSample s,
) {
  final int interp = _lerpArgb(s.a.colorValue, s.b.colorValue, s.t);
  final int? baseColor = fxState.colorOverride ??
      ((fx.intParams != null && fx.intParams!.isNotEmpty)
          ? fx.intParams!.first
          : null);
  final bool fullMix = (s.mix - 1.0).abs() < 1e-4;
  fxState.colorOverride = (fullMix || baseColor == null)
      ? interp
      : _lerpArgb(baseColor, interp, s.mix.clamp(0.0, 1.0));
}

void _applyEffectOpacityKeyframe(
  EffectData fx,
  EvaluatedEffectState fxState,
  double v,
  double mix,
) {
  final double targetOp = v.clamp(0.0, 1.0);
  if (fx.kind == EffectKind.dropShadow) {
    final int baseColor = fxState.colorOverride ??
        ((fx.intParams != null && fx.intParams!.isNotEmpty)
            ? fx.intParams!.first
            : 0xFF000000);
    final double curOp = ((baseColor >>> 24) & 0xFF) / 255.0;
    final double nextOp = _blendScalar(curOp, targetOp, mix).clamp(0.0, 1.0);
    final int aByte = (nextOp * 255.0).round().clamp(0, 255);
    fxState.colorOverride = (aByte << 24) | (baseColor & 0x00FFFFFF);
  } else if (fxState.params.isNotEmpty) {
    fxState.params[0] =
        _blendScalar(fxState.params[0], targetOp, mix).clamp(0.0, 1.0);
  }
}

typedef _StopLerpInput = ({
  Float32List av,
  Float32List? bv,
  bool hasB,
  double t,
});

typedef _GradientBlendPrev = ({
  Uint32List? colors,
  Float32List? stops,
  bool hasPrev,
  bool canBlendDirect,
  double mix,
  double clampedMix,
});

void _applyGradientStopsKeyframe(
  EvaluatedShaderState sh,
  ShaderData baseShader,
  _KeyframeSample s,
) {
  final Float32List? av = s.a.floatListValue;
  final Float32List? bv = s.b.floatListValue;
  if (av == null || av.length < 5) return;
  final int n = (bv != null && bv.length >= 5)
      ? math.min(av.length, bv.length) ~/ 5
      : av.length ~/ 5;
  if (n <= 0) return;

  final bool fullMix = (s.mix - 1.0).abs() < 1e-4;
  final Uint32List? prevColors = sh.colors ?? baseShader.colors;
  final Float32List? prevStops = sh.stops ?? baseShader.stops;
  final bool hasPrev = !fullMix && prevColors != null && prevColors.isNotEmpty;
  final _GradientBlendPrev prev = (
    colors: prevColors,
    stops: prevStops,
    hasPrev: hasPrev,
    canBlendDirect: hasPrev &&
        prevColors.length == n &&
        (prevStops == null || prevStops.length == n),
    mix: s.mix,
    clampedMix: s.mix.clamp(0.0, 1.0),
  );
  final (Uint32List cOut, Float32List sOut) = _ensureGradientScratch(sh, n);
  for (int i = 0; i < n; i++) {
    final int o = i * 5;
    final _StopLerpInput lerp = (
      av: av,
      bv: bv,
      hasB: bv != null && o + 4 < bv.length,
      t: s.t,
    );
    final (int col, double stop) = _blendGradientStop(
      i,
      n,
      (off: _lerpStopChannel(lerp, o), argb: _packStopArgb(lerp, o)),
      prev,
    );
    cOut[i] = col;
    sOut[i] = stop;
  }
  sh.colors = cOut;
  sh.stops = sOut;
  sh.dirty = true;
}

(int, double) _blendGradientStop(
  int i,
  int n,
  ({double off, int argb}) next,
  _GradientBlendPrev prev,
) {
  if (prev.canBlendDirect) {
    final double pStop =
        prev.stops != null ? prev.stops![i] : (n > 1 ? i / (n - 1) : 0.0);
    return (
      _lerpArgb(prev.colors![i], next.argb, prev.clampedMix),
      (pStop + (next.off - pStop) * prev.mix).clamp(0.0, 1.0),
    );
  }
  if (prev.hasPrev) {
    final int pCol = _sampleGradientColorAt(prev.colors!, prev.stops, next.off);
    return (_lerpArgb(pCol, next.argb, prev.clampedMix), next.off);
  }
  return (next.argb, next.off);
}

(Uint32List, Float32List) _ensureGradientScratch(
  EvaluatedShaderState sh,
  int n,
) {
  Uint32List? cOut = sh._colorScratch;
  Float32List? sOut = sh._stopScratch;
  if (cOut == null || cOut.length != n) {
    cOut = Uint32List(n);
    sOut = Float32List(n);
    sh._colorScratch = cOut;
    sh._stopScratch = sOut;
  }
  return (cOut, sOut!);
}

double _lerpStopChannel(_StopLerpInput d, int idx) {
  final double aVal = d.av[idx];
  final double bVal = d.hasB ? d.bv![idx] : aVal;
  return (aVal + (bVal - aVal) * d.t).clamp(0.0, 1.0);
}

int _packStopArgb(_StopLerpInput d, int o) {
  final int ri = (_lerpStopChannel(d, o + 1) * 255.0).round().clamp(0, 255);
  final int gi = (_lerpStopChannel(d, o + 2) * 255.0).round().clamp(0, 255);
  final int bi = (_lerpStopChannel(d, o + 3) * 255.0).round().clamp(0, 255);
  final int ai = (_lerpStopChannel(d, o + 4) * 255.0).round().clamp(0, 255);
  return (ai << 24) | (ri << 16) | (gi << 8) | bi;
}
