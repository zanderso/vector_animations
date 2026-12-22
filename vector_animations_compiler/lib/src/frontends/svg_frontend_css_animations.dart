// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'svg_frontend.dart';

typedef _CssCycleStop = ({double offset, String value, _CssTiming timing});

typedef _CssPropCycle = ({
  List<_CssCycleStop> stops,
  double cycleDurF,
  double activeDurF,
  bool isAlternating,
});

typedef _CssTrackEnv = ({
  _CssAnimationSpec spec,
  double beginF,
  double durF,
  _SvgContext ctx,
});

typedef _ParsedTransformStop = ({
  double offset,
  _CssTiming timing,
  double? rot,
  double? tx,
  double? ty,
  double? sx,
  double? sy,
  double? skewX,
  double? skewY,
});

typedef _CssNodeAnimTarget = ({
  XmlElement el,
  _InheritedStyle style,
  IrNode node,
  int? geomId,
});

typedef _CssScalarTrackSpec = ({
  String prop,
  TrackTargetKind targetKind,
  int targetId,
  AnimatedProperty property,
  double baseVal,
  double Function(String) parseValue,
});

final RegExp _cssTransformFnRe = RegExp(r'([a-zA-Z0-9]+)\s*\(([^)]*)\)');

double _argAt(List<double> nums, int index, double fallback) =>
    index < nums.length ? nums[index] : fallback;

double _parseTransformOriginCoord(
  String tok,
  ({double origin, double size, double fontSize, double rootFontSize}) box,
) {
  final String t = tok.toLowerCase();
  switch (t) {
    case 'center':
      return box.origin + box.size * 0.5;
    case 'left' || 'top':
      return box.origin;
    case 'right' || 'bottom':
      return box.origin + box.size;
  }
  if (t.endsWith('%')) {
    final double? pct = double.tryParse(t.substring(0, t.length - 1));
    if (pct != null) return box.origin + box.size * (pct / 100.0);
  }
  final double len = _parseCssLength(
        t,
        fontSize: box.fontSize,
        rootFontSize: box.rootFontSize,
        percentBase: box.size,
      ) ??
      0.0;
  return box.origin + len;
}

(double, double)? _resolveTransformOrigin(
  _InheritedStyle style,
  IrGeometry? geom,
  _SvgContext ctx,
) {
  final String? raw = style.transformOrigin;
  if (raw == null || raw.trim().isEmpty) return null;
  final List<String> parts = raw
      .trim()
      .split(RegExp(r'\s+'))
      .where((String p) => p.isNotEmpty)
      .toList();
  if (parts.isEmpty) return null;

  final bool fillBox =
      (style.transformBox ?? '').trim().toLowerCase() == 'fill-box';
  final (double, double, double, double)? refBox = fillBox && geom != null
      ? _geometryBoundingBox(geom)
      : (0.0, 0.0, ctx.doc.width, ctx.doc.height);
  final double bx = refBox?.$1 ?? 0.0;
  final double by = refBox?.$2 ?? 0.0;
  final double bw = refBox?.$3 ?? 0.0;
  final double bh = refBox?.$4 ?? 0.0;
  final xBox = (
    origin: bx,
    size: bw,
    fontSize: style.fontSize,
    rootFontSize: ctx.rootFontSize,
  );
  final yBox = (
    origin: by,
    size: bh,
    fontSize: style.fontSize,
    rootFontSize: ctx.rootFontSize,
  );

  final String p0 = parts[0].toLowerCase();
  // Single-keyword vertical `transform-origin: top` / `bottom` sets Y and
  // defaults X to `center` (50%), per CSS Transforms Level 1 §5.
  if (parts.length == 1) {
    return switch (p0) {
      'top' => (bx + bw * 0.5, by),
      'bottom' => (bx + bw * 0.5, by + bh),
      _ => (_parseTransformOriginCoord(parts[0], xBox), by + bh * 0.5),
    };
  }
  // Two-keyword pair with vertical keyword first (e.g. `top left`, `bottom center`).
  final String p1 = parts[1].toLowerCase();
  final bool swapAxes = const <String>{'top', 'bottom'}.contains(p0) &&
      const <String>{'left', 'right', 'center'}.contains(p1);
  return (
    _parseTransformOriginCoord(swapAxes ? parts[1] : parts[0], xBox),
    _parseTransformOriginCoord(swapAxes ? parts[0] : parts[1], yBox),
  );
}

(double? ax, double? ay) _parseCssSkewArgs(String body) {
  final List<String> parts = body.split(',');
  double? ax;
  double? ay;
  if (parts.isNotEmpty) {
    final List<double> n0 = _parseNumberList(parts[0]);
    if (n0.isNotEmpty) ax = _parseAngleRad(parts[0], n0[0]);
  }
  if (parts.length > 1) {
    final List<double> n1 = _parseNumberList(parts[1]);
    if (n1.isNotEmpty) ay = _parseAngleRad(parts[1], n1[0]);
  }
  return (ax, ay);
}

Affine2D? _parseCssTransformFn(String fn, String body) {
  final List<double> args = _parseNumberList(body);
  switch (fn) {
    case 'translate' || 'translate3d' when args.isNotEmpty:
      return Affine2D.translate(args[0], _argAt(args, 1, 0.0));
    case 'translatex' when args.isNotEmpty:
      return Affine2D.translate(args[0], 0.0);
    case 'translatey' when args.isNotEmpty:
      return Affine2D.translate(0.0, args[0]);
    case 'scale' when args.isNotEmpty:
      return Affine2D.scale(args[0], _argAt(args, 1, args[0]));
    case 'scale3d' when args.isNotEmpty:
      return Affine2D.scale(args[0], _argAt(args, 1, 1.0));
    case 'scalex' when args.isNotEmpty:
      return Affine2D.scale(args[0], 1.0);
    case 'scaley' when args.isNotEmpty:
      return Affine2D.scale(1.0, args[0]);
    case 'rotate' || 'rotatez' when args.isNotEmpty:
      final double rad = _parseAngleRad(body, args[0]);
      if (fn == 'rotate' && args.length >= 3) {
        return Affine2D.translate(args[1], args[2])
            .multiply(Affine2D.rotate(rad))
            .multiply(Affine2D.translate(-args[1], -args[2]));
      }
      return Affine2D.rotate(rad);
    case 'skewx' when args.isNotEmpty:
      return Affine2D(1, 0, math.tan(_parseAngleRad(body, args[0])), 1, 0, 0);
    case 'skewy' when args.isNotEmpty:
      return Affine2D(1, math.tan(_parseAngleRad(body, args[0])), 0, 1, 0, 0);
    case 'skew':
      final (double? ax, double? ay) = _parseCssSkewArgs(body);
      return Affine2D(
        1,
        math.tan(ay ?? 0.0),
        math.tan(ax ?? 0.0),
        1,
        0,
        0,
      );
    case 'matrix' when args.length >= 6:
      return Affine2D(args[0], args[1], args[2], args[3], args[4], args[5]);
    default:
      return null;
  }
}

/// Parses a CSS/SVG `transform` list into an [Affine2D], supporting 2D
/// transforms plus `rotateZ`, `translate3d`, `scale3d`, `skew(x, y)`, and
/// space-tolerant function calls.
Affine2D _parseCssTransformMatrix(String? raw) {
  if (raw == null || raw.trim().isEmpty || raw.trim().toLowerCase() == 'none') {
    return Affine2D.identity;
  }
  Affine2D m = Affine2D.identity;
  for (final RegExpMatch match in _cssTransformFnRe.allMatches(raw)) {
    final Affine2D? step = _parseCssTransformFn(
      match.group(1)!.toLowerCase(),
      match.group(2)!,
    );
    if (step != null) m = m.multiply(step);
  }
  return m;
}

/// Composes XML `transform` attribute with static CSS `transform` (pivoted
/// around CSS `transform-origin` when present).
Affine2D _composeStaticCssTransform(
  Affine2D attrTf,
  _InheritedStyle style,
  IrGeometry? geom,
  _SvgContext ctx,
) {
  final String? cssTfRaw = style.transform;
  if (cssTfRaw == null ||
      cssTfRaw.trim().isEmpty ||
      cssTfRaw.trim().toLowerCase() == 'none') {
    return attrTf;
  }
  final Affine2D cssM = _parseCssTransformMatrix(cssTfRaw);
  if (cssM.isIdentity) return attrTf;
  final (double, double)? origin = _resolveTransformOrigin(style, geom, ctx);
  if (origin != null && (origin.$1.abs() > 1e-6 || origin.$2.abs() > 1e-6)) {
    return attrTf
        .multiply(Affine2D.translate(origin.$1, origin.$2))
        .multiply(cssM)
        .multiply(Affine2D.translate(-origin.$1, -origin.$2));
  }
  return attrTf.multiply(cssM);
}

bool _hasAnimatedCssTransform(_InheritedStyle style, _SvgContext ctx) {
  for (final _CssAnimationSpec spec in _parseCssAnimations(style)) {
    if (!spec.infinite &&
        spec.iterationCount <= 0.0 &&
        !spec.fillForwards &&
        !spec.fillBackwards) {
      continue;
    }
    final List<_CssKeyframeStop>? stops = ctx.cssKeyframes[spec.name];
    if (stops == null) continue;
    if (stops.any(
      (_CssKeyframeStop s) => s.declarations.containsKey('transform'),
    )) {
      return true;
    }
  }
  return false;
}

/// Creates an initial transparent fill or stroke paint on [node] so animating
/// `fill` or `stroke` starting from `none` transitions smoothly.
int? _ensureAnimatedPaint(
  IrNode node,
  _InheritedStyle style, {
  required bool isFill,
  required _SvgContext ctx,
}) {
  final bool isShape = node.kind == NodeKind.shape;
  final bool isText = node.kind == NodeKind.text && node.textConfigId != null;
  if (!isShape && !isText) return null;

  final int paintId = ctx.doc.paints.length;
  ctx.doc.paints.add(
    isFill
        ? IrPaint(
            style: CodecPaintStyle.fill,
            color: 0x00000000,
            opacity: style.fillOpacity,
          )
        : IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0x00000000,
            opacity: style.strokeOpacity,
            strokeWidth: style.strokeWidth,
            strokeCap: style.strokeCap,
            strokeJoin: style.strokeJoin,
            miterLimit: style.strokeMiterLimit,
            dashArray: style.dashArray,
            dashOffset: style.dashOffset,
          ),
  );
  if (isShape) {
    final List<String> order = _parsePaintOrder(style.paintOrder);
    final bool fillFirst = order.indexOf('fill') <= order.indexOf('stroke');
    if (isFill == fillFirst) {
      node.paintIds.insert(0, paintId);
    } else {
      node.paintIds.add(paintId);
    }
  } else {
    final IrTextConfig cfg = ctx.doc.textConfigs[node.textConfigId!];
    if (isFill) {
      cfg.fillPaintId = paintId;
    } else {
      cfg.strokePaintId = paintId;
    }
  }
  return paintId;
}

List<_CssCycleStop> _reverseCssStops(List<_CssCycleStop> src) {
  final List<_CssCycleStop> rev = <_CssCycleStop>[];
  for (int i = src.length - 1; i >= 0; i--) {
    // Outgoing segment from rev[k] (= src[i]) to rev[k+1] (= src[i-1])
    // traverses original segment src[i-1] -> src[i] backwards.
    final _CssTiming segTiming =
        i > 0 ? src[i - 1].timing.reversed() : const _CssTiming.linear();
    rev.add((
      offset: 1.0 - src[i].offset,
      value: src[i].value,
      timing: segTiming,
    ));
  }
  return rev;
}

_CssPropCycle _buildInfiniteCssCycle(
  List<_CssCycleStop> base,
  _CssAnimationSpec spec,
  double durF,
) {
  switch (spec.direction) {
    case _CssAnimDirection.normal:
      return (
        stops: base,
        cycleDurF: durF,
        activeDurF: durF,
        isAlternating: false,
      );
    case _CssAnimDirection.reverse:
      return (
        stops: _reverseCssStops(base),
        cycleDurF: durF,
        activeDurF: durF,
        isAlternating: false,
      );
    case _CssAnimDirection.alternate:
    case _CssAnimDirection.alternateReverse:
      final bool alt = spec.direction == _CssAnimDirection.alternate;
      final List<_CssCycleStop> firstHalf = alt ? base : _reverseCssStops(base);
      final List<_CssCycleStop> secondHalf =
          alt ? _reverseCssStops(base) : base;
      final List<_CssCycleStop> pingPong = <_CssCycleStop>[
        for (int i = 0; i < firstHalf.length; i++)
          (
            offset: firstHalf[i].offset * 0.5,
            value: firstHalf[i].value,
            timing: i == firstHalf.length - 1
                ? secondHalf.first.timing
                : firstHalf[i].timing,
          ),
        for (int i = 1; i < secondHalf.length; i++)
          (
            offset: 0.5 + secondHalf[i].offset * 0.5,
            value: secondHalf[i].value,
            timing: secondHalf[i].timing,
          ),
      ];
      return (
        stops: pingPong,
        cycleDurF: durF * 2.0,
        activeDurF: durF * 2.0,
        isAlternating: true,
      );
  }
}

_CssPropCycle _buildFiniteCssCycle(
  List<_CssCycleStop> base,
  _CssAnimationSpec spec,
  double durF,
) {
  // Finite iteration count (including fractional counts like 0.5 or 1.5):
  // unroll ceil(iterationCount) full iterations and record exact `activeDurF`
  // so keyframe expansion truncates and interpolates the terminal stop cleanly.
  final int reps = math.max(1, spec.iterationCount.ceil());
  final List<_CssCycleStop> unrolled = <_CssCycleStop>[];
  for (int iter = 0; iter < reps; iter++) {
    final bool isRev = switch (spec.direction) {
      _CssAnimDirection.normal => false,
      _CssAnimDirection.reverse => true,
      _CssAnimDirection.alternate => iter.isOdd,
      _CssAnimDirection.alternateReverse => iter.isEven,
    };
    final List<_CssCycleStop> seq = isRev ? _reverseCssStops(base) : base;
    for (int i = 0; i < seq.length; i++) {
      final _CssCycleStop stop = seq[i];
      if (iter == 0 || i > 0 || unrolled.isEmpty) {
        unrolled.add((
          offset: (iter + stop.offset) / reps,
          value: stop.value,
          timing: stop.timing,
        ));
        continue;
      }
      if (unrolled.last.value == stop.value) {
        unrolled[unrolled.length - 1] = (
          offset: unrolled.last.offset,
          value: unrolled.last.value,
          timing: stop.timing,
        );
      } else {
        // Instant jump between non-matching endpoints across iterations
        unrolled.add((
          offset: (iter + 1e-5) / reps,
          value: stop.value,
          timing: stop.timing,
        ));
      }
    }
  }
  return (
    stops: unrolled,
    cycleDurF: durF * reps,
    activeDurF: durF * spec.iterationCount,
    isAlternating: false,
  );
}

/// Builds timed stops `(offsetInCycle, rawValue, timingForOutgoingSegment)`
/// for one CSS animation cycle (handling `normal`, `reverse`, `alternate`,
/// `alternate-reverse`, per-keyframe `animation-timing-function`, fractional
/// and zero `animation-iteration-count`, and implicit `0%`/`100%` endpoint
/// synthesis from [baseRawValue]).
_CssPropCycle _buildCssPropCycle(
  List<_CssKeyframeStop> rawStops,
  String prop,
  String? baseRawValue,
  _CssTrackEnv env,
) {
  final _CssAnimationSpec spec = env.spec;
  final double durF = env.durF;
  final List<_CssCycleStop> base = <_CssCycleStop>[];
  for (final _CssKeyframeStop s in rawStops) {
    final String? v = s.declarations[prop];
    if (v == null) continue;
    final String? tfRaw = s.declarations['animation-timing-function'];
    final _CssTiming t =
        tfRaw != null ? _parseCssTimingFunction(tfRaw) : spec.timing;
    base.add((offset: s.offset, value: v, timing: t));
  }
  if (base.isEmpty) {
    return (
      stops: const <_CssCycleStop>[],
      cycleDurF: durF,
      activeDurF: durF,
      isAlternating: false,
    );
  }

  // Synthesize missing 0% / 100% endpoints from underlying computed style
  // (CSS Animations Level 1 §4.2).
  if (base.first.offset > 1e-4 && baseRawValue != null) {
    base.insert(0, (offset: 0.0, value: baseRawValue, timing: spec.timing));
  }
  if (base.last.offset < 1.0 - 1e-4 && baseRawValue != null) {
    base.add((offset: 1.0, value: baseRawValue, timing: spec.timing));
  }
  if (base.length < 2) {
    return (
      stops: const <_CssCycleStop>[],
      cycleDurF: durF,
      activeDurF: durF,
      isAlternating: false,
    );
  }

  if (spec.infinite) return _buildInfiniteCssCycle(base, spec, durF);

  // Zero iteration count: single initial stop (0% or 100% when reversed).
  if (spec.iterationCount <= 0.0) {
    final bool isRev = const <_CssAnimDirection>{
      _CssAnimDirection.reverse,
      _CssAnimDirection.alternateReverse,
    }.contains(spec.direction);
    final _CssCycleStop initStop =
        isRev ? _reverseCssStops(base).first : base.first;
    return (
      stops: <_CssCycleStop>[
        (offset: 0.0, value: initStop.value, timing: const _CssTiming.linear()),
      ],
      cycleDurF: 0.0,
      activeDurF: 0.0,
      isAlternating: false,
    );
  }
  return _buildFiniteCssCycle(base, spec, durF);
}

void _appendCssStepSegment(
  IrKeyframe cur,
  IrKeyframe next,
  _CssTiming timing,
  List<IrKeyframe> expanded,
) {
  final int n = math.max(1, timing.steps!);
  final _CssStepPosition pos = timing.stepPos!;
  final double t0 = cur.frame;
  final double dt = next.frame - t0;
  for (int k = 0; k < n; k++) {
    final double stepFrame = t0 + (k / n) * dt;
    final double p = switch (pos) {
      _CssStepPosition.jumpEnd => k / n,
      _CssStepPosition.jumpStart => (k + 1) / n,
      _CssStepPosition.jumpBoth => (k + 1) / (n + 1),
      _CssStepPosition.jumpNone => n > 1 ? k / (n - 1) : 0.0,
    };
    final IrKeyframe stepKf = SvgAnimationFrontend._lerpKeyframeValue(
      cur,
      next,
      p,
      stepFrame,
      interpolation: InterpolationMode.hold,
    );
    if (k == 0 &&
        expanded.isNotEmpty &&
        (expanded.last.frame - stepFrame).abs() < 1e-4) {
      expanded[expanded.length - 1] = stepKf;
    } else {
      expanded.add(stepKf);
    }
  }
}

List<IrKeyframe> _truncateCssKeyframes(
  List<IrKeyframe> expanded,
  double truncateEndFrame,
) {
  if (expanded.length < 2 || expanded.last.frame <= truncateEndFrame + 1e-3) {
    return expanded;
  }
  final List<IrKeyframe> cut = <IrKeyframe>[];
  for (final IrKeyframe kf in expanded) {
    if (kf.frame <= truncateEndFrame + 1e-3) {
      cut.add(kf);
      continue;
    }
    if (cut.isNotEmpty && cut.last.frame < truncateEndFrame - 1e-3) {
      cut.add(
        SvgAnimationFrontend._interpolateKeyframe(
          cut.last,
          kf,
          truncateEndFrame,
        ),
      );
    }
    break;
  }
  return cut;
}

bool _matchesPreviousCssKeyframe(List<IrKeyframe> expanded, IrKeyframe cur) =>
    expanded.isNotEmpty &&
    (expanded.last.frame - cur.frame).abs() < 1e-4 &&
    !SvgAnimationFrontend._keyframesDiffer(expanded.last, cur);

/// Expands any CSS `steps(...)` / `step-start` / `step-end` segments into
/// discrete `InterpolationMode.hold` keyframes and truncates finite tracks
/// to [truncateEndFrame] (for fractional `animation-iteration-count`).
List<IrKeyframe> _finalizeCssKeyframes(
  List<IrKeyframe> rawKfs,
  List<_CssTiming> timings, {
  double? truncateEndFrame,
}) {
  if (rawKfs.isEmpty) return rawKfs;
  final List<IrKeyframe> expanded = <IrKeyframe>[];
  for (int i = 0; i < rawKfs.length; i++) {
    final IrKeyframe cur = rawKfs[i];
    if (i == rawKfs.length - 1) {
      if (!_matchesPreviousCssKeyframe(expanded, cur)) {
        expanded.add(SvgAnimationFrontend._cloneKeyframe(cur, cur.frame));
      }
      break;
    }
    final _CssTiming timing =
        i < timings.length ? timings[i] : const _CssTiming.linear();
    if (timing.isSteps) {
      _appendCssStepSegment(cur, rawKfs[i + 1], timing, expanded);
      continue;
    }
    if (_matchesPreviousCssKeyframe(expanded, cur)) {
      expanded.last
        ..interpolation = cur.interpolation
        ..easingX1 = cur.easingX1
        ..easingY1 = cur.easingY1
        ..easingX2 = cur.easingX2
        ..easingY2 = cur.easingY2;
    } else {
      expanded.add(SvgAnimationFrontend._cloneKeyframe(cur, cur.frame));
    }
  }
  return truncateEndFrame == null
      ? expanded
      : _truncateCssKeyframes(expanded, truncateEndFrame);
}

/// Extracts an SVG path data string from a CSS `d` value such as
/// `path('M...')`, `path("M...")`, `path(evenodd, 'M...')`, or bare SVG
/// `d` attribute commands using `package:csslib`'s AST parser. Returns `null`
/// for `none`, empty, or unrecognized values.
String? _extractCssPathData(String raw) {
  final String s = raw.trim();
  if (s.isEmpty || s.toLowerCase() == 'none') return null;
  if (s.startsWith('M') || s.startsWith('m')) return s;
  try {
    final css.StyleSheet sheet = css_parser.parse(
      '* { d: $s; }',
      errors: <css_parser.Message>[],
      options: _cssOptions,
    );
    final _CssPathFunctionVisitor visitor = _CssPathFunctionVisitor();
    for (final css.RuleSet rule in sheet.topLevels.whereType<css.RuleSet>()) {
      for (final css.Declaration d
          in rule.declarationGroup.declarations.whereType<css.Declaration>()) {
        d.expression?.visit(visitor);
        if (visitor.pathData != null) return visitor.pathData;
      }
    }
  } on Object {
    // Guard against unhandled csslib 1.0.2 parser errors on malformed values.
    return null;
  }
  return null;
}

String _colorToCssHex(int argb) {
  final int a = (argb >>> 24) & 0xFF;
  final int r = (argb >>> 16) & 0xFF;
  final int g = (argb >>> 8) & 0xFF;
  final int b = argb & 0xFF;
  return '#${r.toRadixString(16).padLeft(2, '0')}'
      '${g.toRadixString(16).padLeft(2, '0')}'
      '${b.toRadixString(16).padLeft(2, '0')}'
      '${a.toRadixString(16).padLeft(2, '0')}';
}

bool _isCssCycleUsable(_CssPropCycle cycle, _CssAnimationSpec spec) {
  final bool isZeroIter = !spec.infinite && spec.iterationCount <= 0.0;
  return cycle.stops.isNotEmpty && (isZeroIter || cycle.stops.length >= 2);
}

double? _cssTruncateEndFrame(_CssTrackEnv env, _CssPropCycle cycle) {
  final bool isZeroIter = !env.spec.infinite && env.spec.iterationCount <= 0.0;
  return !env.spec.infinite && !isZeroIter
      ? env.beginF + cycle.activeDurF
      : null;
}

void _registerZeroIterCssTrack(
  IrTrack track,
  _CssTrackEnv env,
  IrKeyframe baseKf,
) {
  final _CssAnimationSpec spec = env.spec;
  final double beginF = env.beginF;
  final IrKeyframe initKf =
      SvgAnimationFrontend._cloneKeyframe(track.keyframes.first, 0.0)
        ..interpolation = InterpolationMode.hold;
  final List<IrKeyframe> zKfs = switch ((
    beginF > 1e-3,
    spec.fillBackwards,
    spec.fillForwards,
  )) {
    (true, true, true) => <IrKeyframe>[initKf],
    (true, true, false) => <IrKeyframe>[
        initKf,
        SvgAnimationFrontend._cloneKeyframe(baseKf, beginF)
          ..interpolation = InterpolationMode.hold,
      ],
    (true, false, true) => <IrKeyframe>[
        SvgAnimationFrontend._cloneKeyframe(baseKf, 0.0)
          ..interpolation = InterpolationMode.hold,
        SvgAnimationFrontend._cloneKeyframe(initKf, beginF)
          ..interpolation = InterpolationMode.hold,
      ],
    (false, _, true) => <IrKeyframe>[initKf],
    _ => const <IrKeyframe>[],
  };
  if (zKfs.isEmpty) return;
  track.keyframes
    ..clear()
    ..addAll(zKfs);
  env.ctx.anim.tracks.add(track);
  env.ctx.trackMeta[track] = _SmilTrackMeta(
    beginF,
    0.0,
    endFrame: beginF > 1e-3 ? beginF : 0.0,
    freeze: true,
  );
  env.ctx.nonRepeatingTracks.add(track);
}

void _finalizeAndRegisterCssTrack(
  IrTrack track,
  _CssPropCycle cycle,
  _CssTrackEnv env,
  IrKeyframe baseKf,
) {
  final List<IrKeyframe> finalized = _finalizeCssKeyframes(
    track.keyframes,
    <_CssTiming>[for (final _CssCycleStop s in cycle.stops) s.timing],
    truncateEndFrame: _cssTruncateEndFrame(env, cycle),
  );
  track.keyframes
    ..clear()
    ..addAll(finalized);
  if (track.keyframes.isEmpty) return;

  final _CssAnimationSpec spec = env.spec;
  final double beginF = env.beginF;
  final bool isInfinite = spec.infinite;

  if (!isInfinite && spec.iterationCount <= 0.0) {
    _registerZeroIterCssTrack(track, env, baseKf);
    return;
  }

  // `animation-play-state: paused` -> sample static frame at t = 0
  if (spec.paused) {
    final double sampleAt =
        beginF < -1e-3 && isInfinite && cycle.cycleDurF > 1e-3
            ? ((-beginF) % cycle.cycleDurF) + beginF
            : 0.0;
    final IrKeyframe pausedKf =
        SvgAnimationFrontend._sampleKeyframesAt(track.keyframes, sampleAt)
          ..frame = 0.0
          ..interpolation = InterpolationMode.hold;
    track.keyframes
      ..clear()
      ..add(pausedKf);
    env.ctx.anim.tracks.add(track);
    env.ctx.trackMeta[track] = const _SmilTrackMeta(
      0.0,
      0.0,
      endFrame: 0.0,
      freeze: true,
    );
    env.ctx.nonRepeatingTracks.add(track);
    return;
  }

  // Positive delay + fill-mode: none|forwards -> hold base value during [0, beginF)
  if (beginF > 1e-3 && !spec.fillBackwards) {
    final IrKeyframe holdStart =
        SvgAnimationFrontend._cloneKeyframe(baseKf, 0.0)
          ..interpolation = InterpolationMode.hold;
    track.keyframes.insert(0, holdStart);
  }
  env.ctx.anim.tracks.add(track);
  env.ctx.trackMeta[track] = _SmilTrackMeta(
    beginF,
    cycle.cycleDurF,
    endFrame: !isInfinite ? beginF + cycle.activeDurF : null,
    freeze: spec.fillForwards,
    revertBase: !isInfinite && !spec.fillForwards ? baseKf : null,
  );
  if (!isInfinite) {
    env.ctx.nonRepeatingTracks.add(track);
  }
}

List<IrKeyframe> _buildCssFloatListKeyframes(
  _CssPropCycle cycle,
  _CssTrackEnv env,
  List<List<double>> values,
) =>
    <IrKeyframe>[
      for (int i = 0; i < cycle.stops.length; i++)
        _makeCssKeyframe(
          frame: env.beginF + cycle.stops[i].offset * cycle.cycleDurF,
          valueType: KeyframeValueType.floatList,
          timing: cycle.stops[i].timing,
          floatListValue: values[i],
        ),
    ];

void _emitCssScalarPropTrack(
  List<_CssKeyframeStop> stops,
  _CssTrackEnv env,
  _CssScalarTrackSpec desc,
) {
  final _CssPropCycle cycle = _buildCssPropCycle(
    stops,
    desc.prop,
    desc.baseVal.toString(),
    env,
  );
  if (!_isCssCycleUsable(cycle, env.spec)) return;
  _finalizeAndRegisterCssTrack(
    IrTrack(
      targetKind: desc.targetKind,
      targetId: desc.targetId,
      property: desc.property,
      valueType: KeyframeValueType.scalar,
      keyframes: <IrKeyframe>[
        for (final _CssCycleStop s in cycle.stops)
          _makeCssKeyframe(
            frame: env.beginF + s.offset * cycle.cycleDurF,
            valueType: KeyframeValueType.scalar,
            timing: s.timing,
            scalarValue: desc.parseValue(s.value),
          ),
      ],
    ),
    cycle,
    env,
    IrKeyframe(
      frame: 0.0,
      valueType: KeyframeValueType.scalar,
      scalarValue: desc.baseVal,
    ),
  );
}

void _emitCssColorPropTrack(
  List<_CssKeyframeStop> stops,
  _CssTrackEnv env,
  ({String prop, int targetPaint, int currentColor}) desc,
) {
  final int baseColor = env.ctx.doc.paints[desc.targetPaint].color;
  final _CssPropCycle cycle = _buildCssPropCycle(
    stops,
    desc.prop,
    _colorToCssHex(baseColor),
    env,
  );
  if (!_isCssCycleUsable(cycle, env.spec)) return;
  _finalizeAndRegisterCssTrack(
    IrTrack(
      targetKind: TrackTargetKind.paint,
      targetId: desc.targetPaint,
      property: AnimatedProperty.color,
      valueType: KeyframeValueType.color,
      keyframes: <IrKeyframe>[
        for (final _CssCycleStop s in cycle.stops)
          _makeCssKeyframe(
            frame: env.beginF + s.offset * cycle.cycleDurF,
            valueType: KeyframeValueType.color,
            timing: s.timing,
            colorValue: s.value.trim().toLowerCase() == 'none'
                ? 0x00000000
                : (_resolveCssColorValue(s.value, desc.currentColor) ??
                    0xFF000000),
          ),
      ],
    ),
    cycle,
    env,
    IrKeyframe(
      frame: 0.0,
      valueType: KeyframeValueType.color,
      colorValue: baseColor,
    ),
  );
}

void _emitCssDashArrayPropTrack(
  List<_CssKeyframeStop> stops,
  _CssTrackEnv env,
  int strokePaintId,
) {
  final List<double>? baseDash = env.ctx.doc.paints[strokePaintId].dashArray;
  final String? baseDashRaw =
      baseDash != null && baseDash.isNotEmpty ? baseDash.join(' ') : null;
  final _CssPropCycle cycle = _buildCssPropCycle(
    stops,
    'stroke-dasharray',
    baseDashRaw,
    env,
  );
  if (!_isCssCycleUsable(cycle, env.spec)) return;
  final List<List<double>> arrays = _harmonizeDashArrays(
    <String>[for (final _CssCycleStop s in cycle.stops) s.value],
  );
  _finalizeAndRegisterCssTrack(
    IrTrack(
      targetKind: TrackTargetKind.paint,
      targetId: strokePaintId,
      property: AnimatedProperty.dashArray,
      valueType: KeyframeValueType.floatList,
      keyframes: _buildCssFloatListKeyframes(cycle, env, arrays),
    ),
    cycle,
    env,
    IrKeyframe(
      frame: 0.0,
      valueType: KeyframeValueType.floatList,
      floatListValue: baseDash ?? arrays.first,
    ),
  );
}

List<(List<int>, List<double>)>? _parseCssMorphStopPaths(
  List<_CssCycleStop> stops,
) {
  final List<(List<int>, List<double>)> parsed = <(List<int>, List<double>)>[];
  for (final _CssCycleStop s in stops) {
    final String? pathStr = _extractCssPathData(s.value);
    if (pathStr == null) return null;
    final (List<int> v, List<double> c) = parseSvgPathData(pathStr);
    if (v.isEmpty || c.isEmpty) return null;
    parsed.add((v, c));
  }
  return parsed.isEmpty ? null : parsed;
}

void _emitCssPathMorphTrack(
  List<_CssKeyframeStop> stops,
  _CssTrackEnv env,
  _CssNodeAnimTarget target,
) {
  final int? geomId = target.geomId;
  if (geomId == null) return;
  final String? cssPathRaw = target.style.pathData;
  final String basePathStr = switch (cssPathRaw?.trim().toLowerCase()) {
    null => target.el.getAttribute('d') ?? '',
    'none' => '',
    _ => _extractCssPathData(cssPathRaw!) ?? target.el.getAttribute('d') ?? '',
  };
  final _CssPropCycle cycle = _buildCssPropCycle(
    stops,
    'd',
    basePathStr.isNotEmpty ? basePathStr : null,
    env,
  );
  if (!_isCssCycleUsable(cycle, env.spec)) return;

  final List<(List<int>, List<double>)>? parsedStops = _parseCssMorphStopPaths(
    cycle.stops,
  );
  if (parsedStops == null) return;

  final IrGeometry g = env.ctx.doc.geometries[geomId];
  final bool hasBaseGeom = g.verbs.isNotEmpty && g.coordinates.isNotEmpty;
  final (List<int> uVerbs, List<List<double>> uCoords) = harmonizeMorphPaths(
    <(List<int>, List<double>)>[
      if (hasBaseGeom) (g.verbs, g.coordinates),
      ...parsedStops,
    ],
  );
  if (uVerbs.isEmpty || uCoords.isEmpty) return;

  final List<double> baseCoords = List<double>.of(uCoords.first);
  final List<List<double>> stopCoords =
      hasBaseGeom ? uCoords.sublist(1) : uCoords;
  if (stopCoords.length != cycle.stops.length) return;

  g
    ..kind = GeometryKind.morphPath
    ..verbs = uVerbs
    ..coordinates = List<double>.of(baseCoords);

  _finalizeAndRegisterCssTrack(
    IrTrack(
      targetKind: TrackTargetKind.geometry,
      targetId: geomId,
      property: AnimatedProperty.pathVertices,
      valueType: KeyframeValueType.floatList,
      keyframes: _buildCssFloatListKeyframes(cycle, env, stopCoords),
    ),
    cycle,
    env,
    IrKeyframe(
      frame: 0.0,
      valueType: KeyframeValueType.floatList,
      floatListValue: List<double>.of(baseCoords),
    ),
  );
}

_CssScalarTrackSpec? _resolveCssScalarPropSpec(
  String prop,
  _CssNodeAnimTarget target,
  ({int? fillPaintId, int? strokePaintId, _SvgContext ctx}) state,
) {
  final int? fillId = state.fillPaintId;
  final int? strokeId = state.strokePaintId;
  final List<IrPaint> paints = state.ctx.doc.paints;
  return switch (prop) {
    'opacity' => (
        prop: prop,
        targetKind: TrackTargetKind.node,
        targetId: target.node.id,
        property: AnimatedProperty.opacity,
        baseVal: target.style.opacity,
        parseValue: (String v) => _parseOpacityValue(v, 1.0),
      ),
    'fill-opacity' when fillId != null => (
        prop: prop,
        targetKind: TrackTargetKind.paint,
        targetId: fillId,
        property: AnimatedProperty.opacity,
        baseVal: paints[fillId].opacity,
        parseValue: (String v) => _parseOpacityValue(v, 1.0),
      ),
    'stroke-opacity' when strokeId != null => (
        prop: prop,
        targetKind: TrackTargetKind.paint,
        targetId: strokeId,
        property: AnimatedProperty.opacity,
        baseVal: paints[strokeId].opacity,
        parseValue: (String v) => _parseOpacityValue(v, 1.0),
      ),
    'stroke-width' when strokeId != null => (
        prop: prop,
        targetKind: TrackTargetKind.paint,
        targetId: strokeId,
        property: AnimatedProperty.strokeWidth,
        baseVal: paints[strokeId].strokeWidth,
        parseValue: (String v) => _parseLength(v) ?? 1.0,
      ),
    'stroke-dashoffset' when strokeId != null => (
        prop: prop,
        targetKind: TrackTargetKind.paint,
        targetId: strokeId,
        property: AnimatedProperty.dashOffset,
        baseVal: paints[strokeId].dashOffset,
        parseValue: (String v) => _parseLength(v) ?? 0.0,
      ),
    _ => null,
  };
}

({int? fillPaintId, int? strokePaintId}) _dispatchCssAnimatedProp(
  String prop,
  List<_CssKeyframeStop> stops,
  _CssTrackEnv env,
  ({
    _CssNodeAnimTarget target,
    int? fillPaintId,
    int? strokePaintId,
  }) state,
) {
  int? curFill = state.fillPaintId;
  int? curStroke = state.strokePaintId;
  final _CssNodeAnimTarget target = state.target;
  final _CssScalarTrackSpec? scalarSpec = _resolveCssScalarPropSpec(
    prop,
    target,
    (fillPaintId: curFill, strokePaintId: curStroke, ctx: env.ctx),
  );
  if (scalarSpec != null) {
    _emitCssScalarPropTrack(stops, env, scalarSpec);
    return (fillPaintId: curFill, strokePaintId: curStroke);
  }
  switch (prop) {
    case 'transform':
      final _CssPropCycle cycle = _buildCssPropCycle(
        stops,
        prop,
        target.style.transform ?? 'none',
        env,
      );
      if (_isCssCycleUsable(cycle, env.spec)) {
        target.node.transform.affineMatrix = null;
        _emitCssTransformTracks(cycle, target.node, env);
      }
    case 'fill' || 'stroke':
      final bool isFill = prop == 'fill';
      int? targetPaint = isFill ? curFill : curStroke;
      targetPaint ??= _ensureAnimatedPaint(
        target.node,
        target.style,
        isFill: isFill,
        ctx: env.ctx,
      );
      if (isFill) {
        curFill = targetPaint;
      } else {
        curStroke = targetPaint;
      }
      if (targetPaint != null) {
        _emitCssColorPropTrack(stops, env, (
          prop: prop,
          targetPaint: targetPaint,
          currentColor: target.style.color,
        ));
      }
    case 'stroke-dasharray' when curStroke != null:
      _emitCssDashArrayPropTrack(stops, env, curStroke);
    case 'd' when target.geomId != null:
      _emitCssPathMorphTrack(stops, env, target);
  }
  return (fillPaintId: curFill, strokePaintId: curStroke);
}

List<_CssKeyframeStop> _resolveCssKeyframeVars(
  List<_CssKeyframeStop> rawStops,
  Map<String, String> customProps,
) =>
    <_CssKeyframeStop>[
      for (final _CssKeyframeStop s in rawStops)
        _CssKeyframeStop(s.offset, <String, String>{
          for (final MapEntry<String, String> e in s.declarations.entries)
            e.key: e.value.contains('var(')
                ? _resolveCssVars(e.value, customProps)
                : e.value,
        }),
    ];

void _applyCssTransformOriginPivot(
  _CssNodeAnimTarget target,
  _SvgContext ctx,
) {
  if (!_hasAnimatedCssTransform(target.style, ctx) ||
      target.style.transformOrigin == null) {
    return;
  }
  final IrGeometry? geom =
      target.geomId != null ? ctx.doc.geometries[target.geomId!] : null;
  final (double, double)? origin = _resolveTransformOrigin(
    target.style,
    geom,
    ctx,
  );
  if (origin == null) return;
  target.node.transform
    ..anchorX = origin.$1
    ..anchorY = origin.$2
    ..posX += origin.$1
    ..posY += origin.$2;
}

/// Lowers CSS `animation` / `@keyframes` declarations on [el] into IR tracks
/// (`H-SVG-4`).
void _attachCssAnimations(
  XmlElement el,
  _InheritedStyle style,
  IrNode node,
  int? geomId,
  int? fillPaintId,
  int? strokePaintId,
  _SvgContext ctx,
) {
  final List<_CssAnimationSpec> specs = _parseCssAnimations(style);
  if (specs.isEmpty) return;

  final _CssNodeAnimTarget target = (
    el: el,
    style: style,
    node: node,
    geomId: geomId,
  );
  _applyCssTransformOriginPivot(target, ctx);

  int? curFillPaintId = fillPaintId;
  int? curStrokePaintId = strokePaintId;

  for (final _CssAnimationSpec spec in specs) {
    final List<_CssKeyframeStop> rawStops =
        ctx.cssKeyframes[spec.name] ?? const <_CssKeyframeStop>[];
    if (rawStops.isEmpty) continue;
    final double beginF = spec.delaySec * ctx.fps;
    if (!spec.infinite &&
        spec.iterationCount <= 0.0 &&
        !spec.fillForwards &&
        !spec.fillBackwards) {
      continue;
    }
    if (spec.paused && beginF > 1e-3 && !spec.fillBackwards) continue;

    final List<_CssKeyframeStop> stops = _resolveCssKeyframeVars(
      rawStops,
      style.customProps,
    );
    final Set<String> props = <String>{
      for (final _CssKeyframeStop s in stops) ...s.declarations.keys,
    };
    final _CssTrackEnv env = (
      spec: spec,
      beginF: beginF,
      durF: spec.durSec * ctx.fps,
      ctx: ctx,
    );
    for (final String prop in props) {
      final (:int? fillPaintId, :int? strokePaintId) = _dispatchCssAnimatedProp(
        prop,
        stops,
        env,
        (
          target: target,
          fillPaintId: curFillPaintId,
          strokePaintId: curStrokePaintId,
        ),
      );
      curFillPaintId = fillPaintId;
      curStrokePaintId = strokePaintId;
    }
  }
}

_ParsedTransformStop _parseCssTransformStop(_CssCycleStop s) {
  double? rot, tx, ty, sx, sy, skewX, skewY;
  for (final RegExpMatch m in _cssTransformFnRe.allMatches(s.value)) {
    final String fn = m.group(1)!.toLowerCase();
    final String body = m.group(2)!;
    final List<double> nums = _parseNumberList(body);
    switch (fn) {
      case 'rotate' || 'rotatez' when nums.isNotEmpty:
        rot = _parseAngleRad(body, nums[0]);
      case 'translate' || 'translate3d':
        tx = _argAt(nums, 0, 0.0);
        ty = _argAt(nums, 1, 0.0);
      case 'translatex':
        tx = _argAt(nums, 0, 0.0);
        ty ??= 0.0;
      case 'translatey':
        tx ??= 0.0;
        ty = _argAt(nums, 0, 0.0);
      case 'scale':
        sx = _argAt(nums, 0, 1.0);
        sy = _argAt(nums, 1, sx);
      case 'scale3d':
        sx = _argAt(nums, 0, 1.0);
        sy = _argAt(nums, 1, 1.0);
      case 'scalex':
        sx = _argAt(nums, 0, 1.0);
        sy ??= 1.0;
      case 'scaley':
        sx ??= 1.0;
        sy = _argAt(nums, 0, 1.0);
      case 'skewx' when nums.isNotEmpty:
        skewX = _parseAngleRad(body, nums[0]);
      case 'skewy' when nums.isNotEmpty:
        skewY = _parseAngleRad(body, nums[0]);
      case 'skew':
        final (double? ax, double? ay) = _parseCssSkewArgs(body);
        skewX = ax ?? skewX;
        skewY = ay ?? skewY;
    }
  }
  return (
    offset: s.offset,
    timing: s.timing,
    rot: rot,
    tx: tx,
    ty: ty,
    sx: sx,
    sy: sy,
    skewX: skewX,
    skewY: skewY,
  );
}

void _emitTransformScalarChannel(
  IrNode node,
  _CssPropCycle cycle,
  _CssTrackEnv env,
  ({
    AnimatedProperty property,
    List<_ParsedTransformStop> parsed,
    double Function(_ParsedTransformStop) select,
    double baseVal,
  }) ch,
) {
  _finalizeAndRegisterCssTrack(
    IrTrack(
      targetKind: TrackTargetKind.node,
      targetId: node.id,
      property: ch.property,
      valueType: KeyframeValueType.scalar,
      keyframes: <IrKeyframe>[
        for (final _ParsedTransformStop p in ch.parsed)
          _makeCssKeyframe(
            frame: env.beginF + p.offset * cycle.cycleDurF,
            valueType: KeyframeValueType.scalar,
            timing: p.timing,
            scalarValue: ch.select(p),
          ),
      ],
    ),
    cycle,
    env,
    IrKeyframe(
      frame: 0.0,
      valueType: KeyframeValueType.scalar,
      scalarValue: ch.baseVal,
    ),
  );
}

void _emitTransformVec2Channel(
  IrNode node,
  _CssPropCycle cycle,
  _CssTrackEnv env,
  ({
    AnimatedProperty property,
    List<_ParsedTransformStop> parsed,
    (double, double) Function(_ParsedTransformStop) select,
    double baseX,
    double baseY,
  }) ch,
) {
  _finalizeAndRegisterCssTrack(
    IrTrack(
      targetKind: TrackTargetKind.node,
      targetId: node.id,
      property: ch.property,
      valueType: KeyframeValueType.vec2,
      keyframes: <IrKeyframe>[
        for (final _ParsedTransformStop p in ch.parsed)
          _makeCssKeyframe(
            frame: env.beginF + p.offset * cycle.cycleDurF,
            valueType: KeyframeValueType.vec2,
            timing: p.timing,
            vec2X: ch.select(p).$1,
            vec2Y: ch.select(p).$2,
          ),
      ],
    ),
    cycle,
    env,
    IrKeyframe(
      frame: 0.0,
      valueType: KeyframeValueType.vec2,
      vec2X: ch.baseX,
      vec2Y: ch.baseY,
    ),
  );
}

void _emitQrSkewTracks(
  List<_ParsedTransformStop> parsed,
  IrNode node,
  _CssPropCycle cycle,
  _CssTrackEnv env,
) {
  final List<IrKeyframe> rotKfs = <IrKeyframe>[];
  final List<IrKeyframe> skewKfs = <IrKeyframe>[];
  final List<IrKeyframe> scaleKfs = <IrKeyframe>[];
  for (final _ParsedTransformStop p in parsed) {
    final double ax = p.skewX ?? 0.0;
    final double ay = p.skewY ?? 0.0;
    final double tanX = math.tan(ax);
    final double tanY = math.tan(ay);
    final double cosY = math.cos(ay);
    final double sinY = math.sin(ay);
    final double sxVal = math.sqrt(1.0 + tanY * tanY);
    final double cPrime = tanX * cosY + sinY;
    final double dPrime = cosY - tanX * sinY;
    final double skewVal =
        dPrime.abs() > 1e-6 ? math.atan(cPrime / dPrime) : 0.0;
    final double f = env.beginF + p.offset * cycle.cycleDurF;
    rotKfs.add(
      _makeCssKeyframe(
        frame: f,
        valueType: KeyframeValueType.scalar,
        timing: p.timing,
        scalarValue: ay,
      ),
    );
    skewKfs.add(
      _makeCssKeyframe(
        frame: f,
        valueType: KeyframeValueType.scalar,
        timing: p.timing,
        scalarValue: skewVal,
      ),
    );
    scaleKfs.add(
      _makeCssKeyframe(
        frame: f,
        valueType: KeyframeValueType.vec2,
        timing: p.timing,
        vec2X: sxVal,
        vec2Y: dPrime,
      ),
    );
  }
  _finalizeAndRegisterCssTrack(
    IrTrack(
      targetKind: TrackTargetKind.node,
      targetId: node.id,
      property: AnimatedProperty.rotation,
      valueType: KeyframeValueType.scalar,
      keyframes: rotKfs,
    ),
    cycle,
    env,
    IrKeyframe(
      frame: 0.0,
      valueType: KeyframeValueType.scalar,
      scalarValue: node.transform.rotation,
    ),
  );
  _finalizeAndRegisterCssTrack(
    IrTrack(
      targetKind: TrackTargetKind.node,
      targetId: node.id,
      property: AnimatedProperty.skew,
      valueType: KeyframeValueType.scalar,
      keyframes: skewKfs,
    ),
    cycle,
    env,
    IrKeyframe(
      frame: 0.0,
      valueType: KeyframeValueType.scalar,
      scalarValue: node.transform.skew,
    ),
  );
  _finalizeAndRegisterCssTrack(
    IrTrack(
      targetKind: TrackTargetKind.node,
      targetId: node.id,
      property: AnimatedProperty.scale,
      valueType: KeyframeValueType.vec2,
      keyframes: scaleKfs,
    ),
    cycle,
    env,
    IrKeyframe(
      frame: 0.0,
      valueType: KeyframeValueType.vec2,
      vec2X: node.transform.scaleX,
      vec2Y: node.transform.scaleY,
    ),
  );
}

void _emitCssTransformTracks(
  _CssPropCycle cycle,
  IrNode node,
  _CssTrackEnv env,
) {
  final List<_ParsedTransformStop> parsed = <_ParsedTransformStop>[
    for (final _CssCycleStop s in cycle.stops) _parseCssTransformStop(s),
  ];
  final bool hasRot = parsed.any((_ParsedTransformStop p) => p.rot != null);
  final bool hasTrans = parsed.any(
    (_ParsedTransformStop p) => p.tx != null || p.ty != null,
  );
  final bool hasScale = parsed.any(
    (_ParsedTransformStop p) => p.sx != null || p.sy != null,
  );
  bool hasSkewX = parsed.any((_ParsedTransformStop p) => p.skewX != null);
  bool hasSkewY = parsed.any(
    (_ParsedTransformStop p) => (p.skewY ?? 0.0).abs() > 1e-6,
  );

  // Exact QR decomposition when both `skewX` and `skewY` are animated
  // together (e.g. `skew(ax, ay)`) without conflicting explicit rotate/scale:
  // [[1, tan(ax)], [tan(ay), 1]] == R(ay) * SkewX(atan(c'/d')) * Scale(sx, d').
  if (hasSkewX && hasSkewY && !hasRot && !hasScale) {
    _emitQrSkewTracks(parsed, node, cycle, env);
    hasSkewX = false;
    hasSkewY = false;
  }

  if (hasRot) {
    _emitTransformScalarChannel(node, cycle, env, (
      property: AnimatedProperty.rotation,
      parsed: parsed,
      select: (_ParsedTransformStop p) => p.rot ?? 0.0,
      baseVal: node.transform.rotation,
    ));
  }
  if (hasTrans) {
    _emitTransformVec2Channel(node, cycle, env, (
      property: AnimatedProperty.position,
      parsed: parsed,
      select: (_ParsedTransformStop p) => (
            node.transform.posX + (p.tx ?? 0.0),
            node.transform.posY + (p.ty ?? 0.0)
          ),
      baseX: node.transform.posX,
      baseY: node.transform.posY,
    ));
  }
  if (hasScale) {
    _emitTransformVec2Channel(node, cycle, env, (
      property: AnimatedProperty.scale,
      parsed: parsed,
      select: (_ParsedTransformStop p) => (p.sx ?? 1.0, p.sy ?? 1.0),
      baseX: node.transform.scaleX,
      baseY: node.transform.scaleY,
    ));
  }
  if (hasSkewX || hasSkewY) {
    // With skewAxis = pi/2, the evaluator computes m10 = -tan(skew),
    // so negating the angle yields exact CSS skewY(angle) = [1, tan(angle); 0, 1].
    if (!hasSkewX) node.transform.skewAxis = math.pi / 2.0;
    _emitTransformScalarChannel(node, cycle, env, (
      property: AnimatedProperty.skew,
      parsed: parsed,
      select: (_ParsedTransformStop p) =>
          hasSkewX ? (p.skewX ?? 0.0) : -(p.skewY ?? 0.0),
      baseVal: node.transform.skew,
    ));
  }
}

final RegExp _cssAnimTimeTokRe = RegExp(r'^[-+]?[\d.]+(?:ms|s)$');

({
  String name,
  String dur,
  String timing,
  String delay,
  String iter,
  String dir,
  String fill,
  String playState,
}) _parseAnimationShorthandTokens(List<String> tokens) {
  String name = 'none';
  String? dur;
  String delay = '0s';
  String timing = 'ease';
  String iter = '1';
  String dir = 'normal';
  String fill = 'none';
  String playState = 'running';

  for (final String tok in tokens) {
    final String low = tok.toLowerCase();
    switch (low) {
      case 'infinite':
        iter = 'infinite';
      case 'linear' ||
            'ease' ||
            'ease-in' ||
            'ease-out' ||
            'ease-in-out' ||
            'step-start' ||
            'step-end':
        timing = low;
      case 'normal' || 'reverse' || 'alternate' || 'alternate-reverse':
        dir = low;
      case 'forwards' || 'backwards' || 'both':
        fill = low;
      case 'none':
        // Could be fill-mode or animation-name; keep fill='none'
        break;
      case 'running' || 'paused':
        playState = low;
      default:
        if (low.startsWith('cubic-bezier(') || low.startsWith('steps(')) {
          timing = low;
        } else if (_cssAnimTimeTokRe.hasMatch(low)) {
          if (dur == null) {
            dur = low;
          } else {
            delay = low;
          }
        } else if (double.tryParse(low) != null) {
          iter = low;
        } else if (name == 'none') {
          name = tok;
        }
    }
  }
  return (
    name: name,
    dur: dur ?? '0s',
    timing: timing,
    delay: delay,
    iter: iter,
    dir: dir,
    fill: fill,
    playState: playState,
  );
}

/// Expands a CSS `animation` shorthand into its comma-separated longhand
/// declarations, matching CSS Cascade rules so later/more-specific
/// `animation-delay`, `animation-duration`, etc. override only their own slot.
void _applyCssDeclaration(
  Map<String, String> target,
  String key,
  String val,
) {
  if (key != 'animation') {
    target[key] = val;
    return;
  }
  final String trimmed = val.trim();
  if (trimmed.isEmpty || trimmed.toLowerCase() == 'none') {
    target['animation-name'] = 'none';
    target['animation-duration'] = '0s';
    target['animation-timing-function'] = 'ease';
    target['animation-delay'] = '0s';
    target['animation-iteration-count'] = '1';
    target['animation-direction'] = 'normal';
    target['animation-fill-mode'] = 'none';
    target['animation-play-state'] = 'running';
    return;
  }
  final List<String> names = <String>[];
  final List<String> durs = <String>[];
  final List<String> timings = <String>[];
  final List<String> delays = <String>[];
  final List<String> iters = <String>[];
  final List<String> dirs = <String>[];
  final List<String> fills = <String>[];
  final List<String> playStates = <String>[];

  for (final String item in _splitTopLevelComma(trimmed)) {
    final List<String> tokens = _tokenizeCssValue(item);
    if (tokens.isEmpty) continue;
    final parsed = _parseAnimationShorthandTokens(tokens);
    names.add(parsed.name);
    durs.add(parsed.dur);
    timings.add(parsed.timing);
    delays.add(parsed.delay);
    iters.add(parsed.iter);
    dirs.add(parsed.dir);
    fills.add(parsed.fill);
    playStates.add(parsed.playState);
  }
  if (names.isEmpty) return;
  target['animation-name'] = names.join(', ');
  target['animation-duration'] = durs.join(', ');
  target['animation-timing-function'] = timings.join(', ');
  target['animation-delay'] = delays.join(', ');
  target['animation-iteration-count'] = iters.join(', ');
  target['animation-direction'] = dirs.join(', ');
  target['animation-fill-mode'] = fills.join(', ');
  target['animation-play-state'] = playStates.join(', ');
}

List<String> _splitCssPropSlots(String? raw, String fallback) {
  final List<String> parts = _splitTopLevelComma(raw ?? '');
  return parts.isEmpty ? <String>[fallback] : parts;
}

List<_CssAnimationSpec> _parseCssAnimations(_InheritedStyle style) {
  final List<_CssAnimationSpec> out = <_CssAnimationSpec>[];
  final String? nameRaw = style.animationName;
  if (nameRaw == null || nameRaw.isEmpty) return out;

  final List<String> names = _splitTopLevelComma(nameRaw);
  final List<String> durs = _splitCssPropSlots(style.animationDuration, '0s');
  final List<String> timings = _splitCssPropSlots(
    style.animationTimingFunction,
    'ease',
  );
  final List<String> delays = _splitCssPropSlots(style.animationDelay, '0s');
  final List<String> iters = _splitCssPropSlots(
    style.animationIterationCount,
    '1',
  );
  final List<String> dirs = _splitCssPropSlots(
    style.animationDirection,
    'normal',
  );
  final List<String> fills = _splitCssPropSlots(
    style.animationFillMode,
    'none',
  );
  final List<String> playStates = _splitCssPropSlots(
    style.animationPlayState,
    'running',
  );

  for (int i = 0; i < names.length; i++) {
    final String name = names[i].trim();
    if (name.isEmpty || name.toLowerCase() == 'none') continue;
    final double dur = _parseTimeSeconds(durs[i % durs.length]) ?? 0.0;
    if (dur <= 1e-6) continue;
    final double delay = _parseTimeSeconds(delays[i % delays.length]) ?? 0.0;
    final String iterRaw = iters[i % iters.length].trim().toLowerCase();
    final bool inf = iterRaw == 'infinite';
    final double count = inf ? 1.0 : (double.tryParse(iterRaw) ?? 1.0);
    if (count < 0.0) continue;
    final _CssAnimDirection direction =
        switch (dirs[i % dirs.length].trim().toLowerCase()) {
      'reverse' => _CssAnimDirection.reverse,
      'alternate' => _CssAnimDirection.alternate,
      'alternate-reverse' => _CssAnimDirection.alternateReverse,
      _ => _CssAnimDirection.normal,
    };
    final String fill = fills[i % fills.length].trim().toLowerCase();
    final bool paused =
        playStates[i % playStates.length].trim().toLowerCase() == 'paused';
    out.add(
      _CssAnimationSpec(
        name: name,
        durSec: dur,
        delaySec: delay,
        timing: _parseCssTimingFunction(timings[i % timings.length]),
        infinite: inf,
        iterationCount: count,
        direction: direction,
        fillForwards: const <String>{'forwards', 'both'}.contains(fill),
        fillBackwards: const <String>{'backwards', 'both'}.contains(fill),
        paused: paused,
      ),
    );
  }
  return out;
}

_CssTiming _parseCssTimingFunction(String? raw) {
  if (raw == null) {
    return const _CssTiming.bezier(<double>[0.25, 0.1, 0.25, 1.0]);
  }
  final String s = raw.trim().toLowerCase();
  switch (s) {
    case 'linear':
      return const _CssTiming.linear();
    case 'ease':
      return const _CssTiming.bezier(<double>[0.25, 0.1, 0.25, 1.0]);
    case 'ease-in':
      return const _CssTiming.bezier(<double>[0.42, 0.0, 1.0, 1.0]);
    case 'ease-out':
      return const _CssTiming.bezier(<double>[0.0, 0.0, 0.58, 1.0]);
    case 'ease-in-out':
      return const _CssTiming.bezier(<double>[0.42, 0.0, 0.58, 1.0]);
    case 'step-start':
      return const _CssTiming.steps(1, _CssStepPosition.jumpStart);
    case 'step-end':
      return const _CssTiming.steps(1, _CssStepPosition.jumpEnd);
  }
  if (s.startsWith('cubic-bezier(')) {
    final List<double> nums = _parseNumberList(s);
    if (nums.length >= 4) return _CssTiming.bezier(nums.sublist(0, 4));
  }
  if (s.startsWith('steps(')) {
    final RegExpMatch? m = RegExp(
      r'^steps\(\s*(\d+)\s*(?:,\s*([a-z-]+)\s*)?\)$',
    ).firstMatch(s);
    if (m != null) {
      final int n = int.tryParse(m.group(1)!) ?? 1;
      if (n >= 1) {
        final String posStr = (m.group(2) ?? 'end').trim();
        final _CssStepPosition pos = switch (posStr) {
          'start' || 'jump-start' => _CssStepPosition.jumpStart,
          'end' || 'jump-end' => _CssStepPosition.jumpEnd,
          'jump-both' => _CssStepPosition.jumpBoth,
          'jump-none' => _CssStepPosition.jumpNone,
          _ => _CssStepPosition.jumpEnd,
        };
        return _CssTiming.steps(n, pos);
      }
    }
  }
  return const _CssTiming.bezier(<double>[0.25, 0.1, 0.25, 1.0]);
}

IrKeyframe _makeCssKeyframe({
  required double frame,
  required KeyframeValueType valueType,
  _CssTiming? timing,
  double scalarValue = 0.0,
  double vec2X = 0.0,
  double vec2Y = 0.0,
  int colorValue = 0,
  List<double>? floatListValue,
}) {
  final List<double>? bezier = timing?.bezier;
  final bool hasBezier = bezier != null && bezier.length >= 4;
  return IrKeyframe(
    frame: frame,
    valueType: valueType,
    interpolation:
        hasBezier ? InterpolationMode.cubicBezier : InterpolationMode.linear,
    easingX1: hasBezier ? bezier[0] : 0.0,
    easingY1: hasBezier ? bezier[1] : 0.0,
    easingX2: hasBezier ? bezier[2] : 1.0,
    easingY2: hasBezier ? bezier[3] : 1.0,
    scalarValue: scalarValue,
    vec2X: vec2X,
    vec2Y: vec2Y,
    colorValue: colorValue,
    floatListValue: floatListValue,
  );
}

List<String> _splitTopLevelComma(String s) {
  final List<String> out = <String>[];
  int depth = 0;
  int start = 0;
  for (int i = 0; i < s.length; i++) {
    final int c = s.codeUnitAt(i);
    if (c == 0x28) {
      depth++;
    } else if (c == 0x29) {
      depth = math.max(0, depth - 1);
    } else if (c == 0x2C && depth == 0) {
      out.add(s.substring(start, i).trim());
      start = i + 1;
    }
  }
  final String tail = s.substring(start).trim();
  if (tail.isNotEmpty) out.add(tail);
  return out;
}

List<String> _tokenizeCssValue(String s) {
  final List<String> out = <String>[];
  final StringBuffer cur = StringBuffer();
  int depth = 0;
  for (int i = 0; i < s.length; i++) {
    final int c = s.codeUnitAt(i);
    if (c == 0x28) {
      depth++;
      cur.writeCharCode(c);
    } else if (c == 0x29) {
      depth = math.max(0, depth - 1);
      cur.writeCharCode(c);
    } else if (c <= 32 && depth == 0) {
      if (cur.isNotEmpty) {
        out.add(cur.toString());
        cur.clear();
      }
    } else {
      cur.writeCharCode(c);
    }
  }
  if (cur.isNotEmpty) out.add(cur.toString());
  return out;
}
