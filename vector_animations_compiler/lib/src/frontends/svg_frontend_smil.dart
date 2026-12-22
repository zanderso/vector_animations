// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'svg_frontend.dart';

const Set<String> _smilElementTags = <String>{
  'animate',
  'animateColor',
  'animateTransform',
  'animateMotion',
  'set',
};

final RegExp _smilSyncbaseRe = RegExp(
  r'^([A-Za-z_][\w-]*)\.(begin|end)\s*([+-]\s*[\d:.]+(?:ms|min|s|h)?)?$',
  caseSensitive: false,
);

typedef _SmilAnimEnv = ({
  XmlElement el,
  _SmilTiming timing,
  String calcMode,
  List<List<double>> keySplines,
  bool additiveSum,
  bool accumulateSum,
  _SvgContext ctx,
});

typedef _SmilTarget = ({
  IrNode node,
  int? geomId,
  int? fillPaintId,
  int? strokePaintId,
});

typedef _SmilSetEnv = ({
  double frame,
  double? endFrame,
  bool freeze,
  _SvgContext ctx,
});

typedef _SmilScalarTargetDesc = ({
  TrackTargetKind targetKind,
  int targetId,
  AnimatedProperty prop,
  double? baseVal,
});

void _collectSmilElements(XmlElement el, List<XmlElement> out) {
  if (_smilElementTags.contains(el.name.local)) {
    out.add(el);
  }
  for (final XmlElement c in el.childElements) {
    _collectSmilElements(c, out);
  }
}

bool _updateSmilElementTiming(XmlElement el, _SvgContext ctx) {
  final String? beginAttr = el.getAttribute('begin');
  final double? resolvedBegin = beginAttr == null || beginAttr.trim().isEmpty
      ? 0.0
      : _tryResolveTimeListSeconds(beginAttr, ctx);
  if (resolvedBegin == null) return false;
  final double dur = _parseTimeSeconds(el.getAttribute('dur')) ?? 1.0;
  final _SmilTiming? timing = _computeSmilTiming(el, resolvedBegin, dur, ctx);
  final double resolvedEnd = resolvedBegin + (timing?.activeDurSec ?? dur);
  final (double, double)? prev = ctx.resolvedSmilTimes[el];
  if (prev != null &&
      (prev.$1 - resolvedBegin).abs() <= 1e-6 &&
      (prev.$2 - resolvedEnd).abs() <= 1e-6) {
    return false;
  }
  ctx.resolvedSmilTimes[el] = (resolvedBegin, resolvedEnd);
  final String? id = el.getAttribute('id');
  if (id != null && id.isNotEmpty) {
    ctx.resolvedSmilTimesById[id] = (resolvedBegin, resolvedEnd);
  }
  return true;
}

/// Resolves SMIL syncbase timings (`begin="step1.end+0.2s"`,
/// `begin="id.begin+0.5s"`) across all SMIL elements in the document (`H-SVG-5`).
void _resolveSmilTimings(XmlElement root, _SvgContext ctx) {
  final List<XmlElement> smilEls = <XmlElement>[];
  _collectSmilElements(root, smilEls);
  if (smilEls.isEmpty) return;

  // Fixed-point resolution handles arbitrary acyclic syncbase chains.
  for (int iter = 0; iter < 16; iter++) {
    bool changed = false;
    for (final XmlElement el in smilEls) {
      if (_updateSmilElementTiming(el, ctx)) changed = true;
    }
    if (!changed) break;
  }
}

double? _tryResolveSyncbaseToken(String token, _SvgContext ctx) {
  // Syncbase syntax: `<id>.(begin|end)([+-]<clock-value>)?`
  final RegExpMatch? m = _smilSyncbaseRe.firstMatch(token);
  if (m == null) return null;
  final (double, double)? refTimes = ctx.resolvedSmilTimesById[m.group(1)!];
  if (refTimes == null) return null;
  final double base =
      m.group(2)!.toLowerCase() == 'begin' ? refTimes.$1 : refTimes.$2;
  final String? offsetRaw = m.group(3);
  final double delta = offsetRaw != null && offsetRaw.isNotEmpty
      ? (_parseTimeSeconds(offsetRaw.replaceAll(RegExp(r'\s+'), '')) ?? 0.0)
      : 0.0;
  return base + delta;
}

/// Resolves a SMIL begin/end time-value list (`;` separated) into the
/// earliest finite time in seconds, or `null` when only `indefinite` /
/// unresolved event tokens appear.
double? _tryResolveTimeListSeconds(String? raw, _SvgContext ctx) {
  if (raw == null || raw.trim().isEmpty) return null;
  double? best;
  for (final String part in raw.split(';')) {
    final String s = part.trim();
    if (s.isEmpty || s.toLowerCase() == 'indefinite') continue;
    final double? t = _parseTimeSeconds(s) ?? _tryResolveSyncbaseToken(s, ctx);
    if (t != null && (best == null || t < best)) {
      best = t;
    }
  }
  return best;
}

double? _resolveSmilBeginSeconds(XmlElement el, _SvgContext ctx) {
  final String? raw = el.getAttribute('begin');
  if (raw == null || raw.trim().isEmpty) return 0.0;
  final (double, double)? resolved = ctx.resolvedSmilTimes[el];
  if (resolved != null) return resolved.$1;
  return _tryResolveTimeListSeconds(raw, ctx);
}

/// Resolves full SMIL active timing (`begin`, `dur`, `repeatCount`,
/// `repeatDur`, `end`), returning `null` if the element should not play
/// (e.g. `begin="indefinite"`, `repeatCount="0"`, or `end <= begin`).
_SmilTiming? _resolveSmilTiming(XmlElement el, _SvgContext ctx) {
  final double? beginSec = _resolveSmilBeginSeconds(el, ctx);
  if (beginSec == null) return null;
  final double durSec = _parseTimeSeconds(el.getAttribute('dur')) ?? 1.0;
  if (durSec <= 1e-6) return null;
  return _computeSmilTiming(el, beginSec, durSec, ctx);
}

({bool invalid, double? value}) _parseSmilRepeatLimit(
  String? rawAttr,
  double? Function(String) parseFinite,
) {
  final String raw = (rawAttr ?? '').trim().toLowerCase();
  if (raw.isEmpty) return (invalid: false, value: null);
  if (raw == 'indefinite') return (invalid: false, value: double.infinity);
  final double? parsed = parseFinite(raw);
  if (parsed != null && parsed <= 0.0) return (invalid: true, value: null);
  return (invalid: false, value: parsed);
}

_SmilTiming? _computeSmilTiming(
  XmlElement el,
  double beginSec,
  double durSec,
  _SvgContext ctx,
) {
  final repCountRes = _parseSmilRepeatLimit(
    el.getAttribute('repeatCount'),
    double.tryParse,
  );
  final repDurRes = _parseSmilRepeatLimit(
    el.getAttribute('repeatDur'),
    _parseTimeSeconds,
  );
  if (repCountRes.invalid || repDurRes.invalid) return null;

  final double? repCount = repCountRes.value;
  final double? repDurSec = repDurRes.value;
  final double fromCount = repCount != null && repCount.isFinite
      ? durSec * repCount
      : double.infinity;
  final double combined = repCount == null && repDurSec == null
      ? durSec
      : math.min(fromCount, repDurSec ?? double.infinity);
  double? activeDurSec = combined.isFinite ? combined : null;

  final double? endSec =
      _tryResolveTimeListSeconds(el.getAttribute('end'), ctx);
  if (endSec != null) {
    final double maxFromEnd = endSec - beginSec;
    if (maxFromEnd <= 1e-6) return null;
    if (activeDurSec == null || maxFromEnd < activeDurSec) {
      activeDurSec = maxFromEnd;
    }
  }

  return _SmilTiming(
    beginSec: beginSec,
    durSec: durSec,
    activeDurSec: activeDurSec,
    finiteReps: activeDurSec == null ? null : activeDurSec / durSec,
    isIndefinite: activeDurSec == null,
  );
}

void _recordSmilTrackMeta(
  XmlElement smilEl,
  int beforeCount,
  _SvgContext ctx, {
  IrKeyframe? revertBase,
}) {
  if (beforeCount >= ctx.anim.tracks.length) return;
  final _SmilTiming? timing = _resolveSmilTiming(smilEl, ctx);
  final double beginF = (timing?.beginSec ?? 0.0) * ctx.fps;
  final double durF = (timing?.durSec ?? 1.0) * ctx.fps;
  final double? endF = timing != null && timing.activeDurSec != null
      ? (timing.beginSec + timing.activeDurSec!) * ctx.fps
      : null;
  final bool isSet = smilEl.name.local == 'set';
  final bool nonRep = isSet || !(timing?.isIndefinite ?? false);
  final bool freeze =
      (smilEl.getAttribute('fill') ?? '').trim().toLowerCase() == 'freeze';
  for (int i = beforeCount; i < ctx.anim.tracks.length; i++) {
    final IrTrack tr = ctx.anim.tracks[i];
    final _SmilTrackMeta? existing = ctx.trackMeta[tr];
    ctx.trackMeta[tr] = _SmilTrackMeta(
      beginF,
      durF,
      endFrame: existing?.endFrame ?? endF,
      freeze: isSet ? true : freeze,
      revertBase: isSet ? null : (revertBase ?? existing?.revertBase),
    );
    if (nonRep) {
      ctx.nonRepeatingTracks.add(tr);
    }
  }
}

({int? fillPaintId, int? strokePaintId}) _ensureSmilAnimatedPaints(
  XmlElement smilEl,
  IrNode node,
  _InheritedStyle style,
  ({int? fillPaintId, int? strokePaintId, _SvgContext ctx}) state,
) {
  final String attr = (smilEl.getAttribute('attributeName') ?? '').trim();
  int? fillId = state.fillPaintId;
  int? strokeId = state.strokePaintId;
  if (attr == 'fill' && fillId == null) {
    fillId = _ensureAnimatedPaint(node, style, isFill: true, ctx: state.ctx);
  } else if (attr == 'stroke' && strokeId == null) {
    strokeId = _ensureAnimatedPaint(node, style, isFill: false, ctx: state.ctx);
  }
  return (fillPaintId: fillId, strokePaintId: strokeId);
}

int _attachSmilAnimateTransforms(
  List<XmlElement> animTfs,
  IrNode node,
  _SvgContext ctx, {
  bool alwaysWrap = false,
}) {
  if (animTfs.isEmpty) return node.id;
  final bool hasStaticMatrix = node.transform.affineMatrix != null;
  final bool hasAdditive = animTfs.any(
    (XmlElement c) =>
        (c.getAttribute('additive') ?? '').toLowerCase() == 'sum' ||
        (c.getAttribute('by') != null &&
            c.getAttribute('from') == null &&
            c.getAttribute('values') == null),
  );
  int effectiveChildParent = node.id;
  final bool chainWrappers = alwaysWrap ||
      (node.kind == NodeKind.group &&
          (animTfs.length > 1 || (hasStaticMatrix && hasAdditive)));
  for (final XmlElement atf in animTfs) {
    IrNode targetNode = node;
    if (chainWrappers) {
      // Preserve static `transform` on `node` and chain each `<animateTransform>`
      // as a nested child group (`T_static * T_anim1 * T_anim2`).
      final int wId = ctx.comp.nodes.length;
      targetNode = IrNode(
        id: wId,
        kind: NodeKind.group,
        parentId: effectiveChildParent,
      );
      ctx.comp.nodes.add(targetNode);
      effectiveChildParent = wId;
    }
    final int before = ctx.anim.tracks.length;
    _compileAnimateTransform(atf, targetNode, ctx);
    _recordSmilTrackMeta(atf, before, ctx);
  }
  return effectiveChildParent;
}

int _attachSmilAnimations(
  XmlElement host,
  IrNode node,
  int? geomId,
  int? fillPaintId,
  int? strokePaintId,
  _SvgContext ctx, {
  bool skipAnimateTransform = false,
  _InheritedStyle style = const _InheritedStyle(),
}) {
  int? curFill = fillPaintId;
  int? curStroke = strokePaintId;
  final List<XmlElement> animTfs = <XmlElement>[];
  for (final XmlElement child in host.childElements) {
    final int before = ctx.anim.tracks.length;
    switch (child.name.local) {
      case 'animate' || 'animateColor' || 'set':
        final ensured = _ensureSmilAnimatedPaints(child, node, style, (
          fillPaintId: curFill,
          strokePaintId: curStroke,
          ctx: ctx,
        ));
        curFill = ensured.fillPaintId;
        curStroke = ensured.strokePaintId;
        final _SmilTarget target = (
          node: node,
          geomId: geomId,
          fillPaintId: curFill,
          strokePaintId: curStroke,
        );
        if (child.name.local == 'set') {
          _compileSet(child, target, ctx);
        } else {
          _compileAnimate(child, target, ctx);
        }
        _recordSmilTrackMeta(child, before, ctx);
      case 'animateTransform':
        if (!skipAnimateTransform &&
            _resolveSmilBeginSeconds(child, ctx) != null) {
          animTfs.add(child);
        }
      case 'animateMotion':
        _compileAnimateMotion(child, node, ctx);
        _recordSmilTrackMeta(child, before, ctx);
    }
  }
  return _attachSmilAnimateTransforms(animTfs, node, ctx);
}

int _addRgbColors(int a, int b) {
  final int alpha = (a >>> 24) & 0xFF;
  final int r = (((a >>> 16) & 0xFF) + ((b >>> 16) & 0xFF)).clamp(0, 255);
  final int g = (((a >>> 8) & 0xFF) + ((b >>> 8) & 0xFF)).clamp(0, 255);
  final int bl = ((a & 0xFF) + (b & 0xFF)).clamp(0, 255);
  return (alpha << 24) | (r << 16) | (g << 8) | bl;
}

void _registerSmilTrack(
  _SmilAnimEnv env,
  ({
    TrackTargetKind targetKind,
    int targetId,
    AnimatedProperty property,
    KeyframeValueType valueType,
    List<IrKeyframe> baseKfs,
    IrKeyframe? holdStartKf,
    IrKeyframe? revertBaseKf,
    bool accumulate,
  }) desc,
) {
  final _SmilTiming timing = env.timing;
  final List<IrKeyframe> unrolled = timing.finiteReps != null
      ? _unrollFiniteRepeats(
          baseKfs: desc.baseKfs,
          durFrame: timing.durSec * env.ctx.fps,
          repeatCount: timing.finiteReps!,
          accumulateSum: desc.accumulate,
        )
      : desc.baseKfs;
  final List<IrKeyframe> kfs = <IrKeyframe>[
    if (timing.beginSec > 1e-4 && desc.holdStartKf != null)
      SvgAnimationFrontend._cloneKeyframe(desc.holdStartKf!, 0.0)
        ..interpolation = InterpolationMode.hold,
    ...unrolled,
  ];
  final IrTrack tr = IrTrack(
    targetKind: desc.targetKind,
    targetId: desc.targetId,
    property: desc.property,
    valueType: desc.valueType,
    keyframes: kfs,
  );
  env.ctx.anim.tracks.add(tr);
  if (desc.revertBaseKf != null) {
    env.ctx.trackMeta[tr] = _SmilTrackMeta(
      timing.beginSec * env.ctx.fps,
      timing.durSec * env.ctx.fps,
      revertBase: SvgAnimationFrontend._cloneKeyframe(desc.revertBaseKf!, 0.0)
        ..interpolation = InterpolationMode.hold,
    );
  }
}

({List<double> keyTimes, String effCalc}) _resolveSmilKeyframeSchedule(
  _SmilAnimEnv env,
  int count,
  List<double> Function() computePaced,
) =>
    (
      keyTimes: env.calcMode == 'paced'
          ? computePaced()
          : _parseKeyTimes(env.el, count, discrete: env.calcMode == 'discrete'),
      effCalc: env.calcMode == 'paced' ? 'linear' : env.calcMode,
    );

List<IrKeyframe> _buildSmilScalarKeyframes(
  _SmilAnimEnv env,
  List<double> values,
) {
  final (:List<double> keyTimes, :String effCalc) =
      _resolveSmilKeyframeSchedule(
    env,
    values.length,
    () => values.length <= 1
        ? <double>[0.0]
        : _normalizeCumulativeDists(<double>[
            for (int i = 1; i < values.length; i++)
              (values[i] - values[i - 1]).abs(),
          ]),
  );
  return <IrKeyframe>[
    for (int i = 0; i < values.length; i++)
      _makeKeyframe(
        frame: (env.timing.beginSec + keyTimes[i] * env.timing.durSec) *
            env.ctx.fps,
        valueType: KeyframeValueType.scalar,
        calcMode: effCalc,
        spline: i < env.keySplines.length ? env.keySplines[i] : null,
        scalarValue: values[i],
      ),
  ];
}

List<IrKeyframe> _buildSmilFloatListKeyframes(
  _SmilAnimEnv env,
  List<List<double>> lists, {
  int? keyTimeCount,
}) {
  final (:List<double> keyTimes, :String effCalc) =
      _resolveSmilKeyframeSchedule(
    env,
    keyTimeCount ?? lists.length,
    () => _computePacedKeyTimesFloatList(lists),
  );
  return <IrKeyframe>[
    for (int i = 0; i < lists.length; i++)
      _makeKeyframe(
        frame: (env.timing.beginSec + keyTimes[i] * env.timing.durSec) *
            env.ctx.fps,
        valueType: KeyframeValueType.floatList,
        calcMode: effCalc,
        spline: i < env.keySplines.length ? env.keySplines[i] : null,
        floatListValue: lists[i],
      ),
  ];
}

List<IrKeyframe> _buildSmilVec2Keyframes(
  _SmilAnimEnv env,
  List<(double, double)> pts,
) {
  final (:List<double> keyTimes, :String effCalc) =
      _resolveSmilKeyframeSchedule(
    env,
    pts.length,
    () => _computePacedKeyTimesVec2(pts),
  );
  return <IrKeyframe>[
    for (int i = 0; i < pts.length; i++)
      _makeKeyframe(
        frame: (env.timing.beginSec + keyTimes[i] * env.timing.durSec) *
            env.ctx.fps,
        valueType: KeyframeValueType.vec2,
        calcMode: effCalc,
        spline: i < env.keySplines.length ? env.keySplines[i] : null,
        vec2X: pts[i].$1,
        vec2Y: pts[i].$2,
      ),
  ];
}

List<(double, double)> _resolveSmilVec2Values(
  _SmilValueSpec valSpec,
  (double, double) Function(String) parse, {
  required (double, double) toBase,
  (double, double)? byAddBase,
}) {
  switch (valSpec.mode) {
    case _SmilValueMode.valueList:
      return <(double, double)>[
        for (final String rv in valSpec.values) parse(rv),
      ];
    case _SmilValueMode.fromTo:
      return <(double, double)>[parse(valSpec.from!), parse(valSpec.to!)];
    case _SmilValueMode.fromBy:
      final (double fx, double fy) = parse(valSpec.from!);
      final (double bx, double by) = parse(valSpec.by!);
      return <(double, double)>[(fx, fy), (fx + bx, fy + by)];
    case _SmilValueMode.toOnly:
      return <(double, double)>[toBase, parse(valSpec.to!)];
    case _SmilValueMode.byOnly:
      final (double bx, double by) = parse(valSpec.by!);
      if (byAddBase != null) {
        return <(double, double)>[
          byAddBase,
          (byAddBase.$1 + bx, byAddBase.$2 + by),
        ];
      }
      return <(double, double)>[(0.0, 0.0), (bx, by)];
  }
}

void _compileSmilMorphPath(
  int geomId,
  _SmilValueSpec valSpec,
  _SmilAnimEnv env,
) {
  final IrGeometry geom = env.ctx.doc.geometries[geomId];
  geom.kind = GeometryKind.morphPath;
  final bool hasBasePath = geom.verbs.isNotEmpty && geom.coordinates.isNotEmpty;
  final List<String> dValues = switch (valSpec.mode) {
    _SmilValueMode.valueList => valSpec.values,
    _SmilValueMode.fromTo => <String>[valSpec.from!, valSpec.to!],
    _SmilValueMode.toOnly => <String>[valSpec.to!],
    _ => const <String>[],
  };
  if (dValues.isEmpty) return;

  final (List<int> unifiedVerbs, List<List<double>> unifiedCoords) =
      harmonizeMorphPaths(<(List<int>, List<double>)>[
    if (hasBasePath) (geom.verbs, geom.coordinates),
    for (final String rv in dValues) parseSvgPathData(rv),
  ]);
  if (unifiedVerbs.isEmpty || unifiedCoords.isEmpty) return;

  final List<double> baseCoords = List<double>.of(unifiedCoords.first);
  geom
    ..verbs = unifiedVerbs
    ..coordinates = List<double>.of(baseCoords);

  final List<List<double>> coordLists = switch ((
    valSpec.mode == _SmilValueMode.toOnly,
    hasBasePath,
  )) {
    (true, true) => <List<double>>[unifiedCoords[0], unifiedCoords[1]],
    (true, false) => <List<double>>[unifiedCoords[0], unifiedCoords[0]],
    (false, true) => unifiedCoords.sublist(1),
    (false, false) => unifiedCoords,
  };
  if (coordLists.isEmpty) return;

  final IrKeyframe baseKf = IrKeyframe(
    frame: 0.0,
    valueType: KeyframeValueType.floatList,
    floatListValue: List<double>.of(baseCoords),
  );
  _registerSmilTrack(env, (
    targetKind: TrackTargetKind.geometry,
    targetId: geomId,
    property: AnimatedProperty.pathVertices,
    valueType: KeyframeValueType.floatList,
    baseKfs: _buildSmilFloatListKeyframes(env, coordLists),
    holdStartKf: baseKf,
    revertBaseKf: baseKf,
    accumulate: env.accumulateSum,
  ));
}

String _dashArrayToString(List<double>? dash) =>
    dash != null && dash.isNotEmpty ? dash.join(' ') : 'none';

void _compileSmilDashArray(
  int strokePaintId,
  _SmilValueSpec valSpec,
  _SmilAnimEnv env,
) {
  final List<double>? baseDash = env.ctx.doc.paints[strokePaintId].dashArray;
  final bool hasBase = baseDash != null && baseDash.isNotEmpty;
  final String baseDashStr = _dashArrayToString(baseDash);
  final List<String> rawValues = switch (valSpec.mode) {
    _SmilValueMode.valueList => valSpec.values,
    _SmilValueMode.fromTo => <String>[valSpec.from!, valSpec.to!],
    _SmilValueMode.toOnly => <String>[baseDashStr, valSpec.to!],
    _ => const <String>[],
  };
  if (rawValues.isEmpty) return;

  final List<List<double>> dashLists = _harmonizeDashArrays(rawValues);
  final List<double> revertDash =
      hasBase ? List<double>.of(baseDash) : <double>[1e5, 0.0];
  _registerSmilTrack(env, (
    targetKind: TrackTargetKind.paint,
    targetId: strokePaintId,
    property: AnimatedProperty.dashArray,
    valueType: KeyframeValueType.floatList,
    baseKfs: _buildSmilFloatListKeyframes(
      env,
      dashLists,
      keyTimeCount: rawValues.length,
    ),
    holdStartKf: hasBase
        ? IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.floatList,
            floatListValue: List<double>.of(baseDash),
          )
        : null,
    revertBaseKf: IrKeyframe(
      frame: 0.0,
      valueType: KeyframeValueType.floatList,
      floatListValue: revertDash,
    ),
    accumulate: env.accumulateSum,
  ));
}

int _parseSmilAnimColor(String rv) => rv.trim().toLowerCase() == 'none'
    ? 0x00000000
    : (parseCssColor(rv) ?? 0xFF000000);

void _compileSmilColor(
  int targetPaint,
  _SmilValueSpec valSpec,
  _SmilAnimEnv env,
) {
  final int baseColor = env.ctx.doc.paints[targetPaint].color;
  final List<int> colors = switch (valSpec.mode) {
    _SmilValueMode.valueList => <int>[
        for (final String rv in valSpec.values) _parseSmilAnimColor(rv),
      ],
    _SmilValueMode.fromTo => <int>[
        _parseSmilAnimColor(valSpec.from!),
        _parseSmilAnimColor(valSpec.to!),
      ],
    _SmilValueMode.toOnly => <int>[baseColor, _parseSmilAnimColor(valSpec.to!)],
    _SmilValueMode.fromBy => () {
        final int fc = _parseSmilAnimColor(valSpec.from!);
        return <int>[fc, _addRgbColors(fc, _parseSmilAnimColor(valSpec.by!))];
      }(),
    _SmilValueMode.byOnly => <int>[
        baseColor,
        _addRgbColors(baseColor, _parseSmilAnimColor(valSpec.by!)),
      ],
  };
  final List<double> keyTimes = env.calcMode == 'paced'
      ? _computePacedKeyTimesColor(colors)
      : _parseKeyTimes(
          env.el,
          colors.length,
          discrete: env.calcMode == 'discrete',
        );
  final String effCalc = env.calcMode == 'paced' ? 'linear' : env.calcMode;
  final List<IrKeyframe> baseKfs = <IrKeyframe>[
    for (int i = 0; i < colors.length; i++)
      _makeKeyframe(
        frame: (env.timing.beginSec + keyTimes[i] * env.timing.durSec) *
            env.ctx.fps,
        valueType: KeyframeValueType.color,
        calcMode: effCalc,
        spline: i < env.keySplines.length ? env.keySplines[i] : null,
        colorValue: colors[i],
      ),
  ];
  final IrKeyframe baseKf = IrKeyframe(
    frame: 0.0,
    valueType: KeyframeValueType.color,
    colorValue: baseColor,
  );
  _registerSmilTrack(env, (
    targetKind: TrackTargetKind.paint,
    targetId: targetPaint,
    property: AnimatedProperty.color,
    valueType: KeyframeValueType.color,
    baseKfs: baseKfs,
    holdStartKf: baseKf,
    revertBaseKf: baseKf,
    accumulate: false,
  ));
}

double? _resolveSmilPositionBase(
  _SmilTarget target,
  _SvgContext ctx, {
  required bool isY,
}) {
  final int? geomId = target.geomId;
  final int paramIdx = isY ? 1 : 0;
  if (geomId == null || geomId >= ctx.doc.geometries.length) {
    return isY ? target.node.transform.posY : target.node.transform.posX;
  }
  final IrGeometry g = ctx.doc.geometries[geomId];
  final bool isBox =
      g.kind == GeometryKind.rect || g.kind == GeometryKind.ellipse;
  if (!isBox || g.params.length <= paramIdx) return null;
  // `_visitElement` pre-shifts `g.params[0/1]` -> `node.transform.posX/Y`
  // before baking OBB gradients; preserve fallback if called directly.
  final double curPos =
      isY ? target.node.transform.posY : target.node.transform.posX;
  if (g.params[paramIdx].abs() > 1e-6 && curPos.abs() < 1e-6) {
    if (isY) {
      target.node.transform.posY = g.params[1];
    } else {
      target.node.transform.posX = g.params[0];
    }
    g.params[paramIdx] = 0.0;
  }
  return isY ? target.node.transform.posY : target.node.transform.posX;
}

_SmilScalarTargetDesc? _resolveSmilGeometryScalarTarget(
  String attr,
  int geomId,
  IrGeometry g,
) {
  final (AnimatedProperty prop, int idx)? spec = switch ((
    attr,
    g.kind == GeometryKind.rect,
  )) {
    ('rx', true) => (AnimatedProperty.cornerRadius, 4),
    ('ry', true) => (AnimatedProperty.cornerRadius, 5),
    ('rx', false) => (AnimatedProperty.sizeX, 2),
    ('ry', false) => (AnimatedProperty.sizeY, 3),
    ('width', _) => (AnimatedProperty.sizeX, 2),
    ('height', _) => (AnimatedProperty.sizeY, 3),
    _ => null,
  };
  if (spec == null) return null;
  return (
    targetKind: TrackTargetKind.geometry,
    targetId: geomId,
    prop: spec.$1,
    baseVal: g.params.length > spec.$2 ? g.params[spec.$2] : null,
  );
}

_SmilScalarTargetDesc? _resolveSmilScalarTarget(
  String attr,
  _SmilTarget target,
  _SvgContext ctx,
) {
  final int? fillId = target.fillPaintId;
  final int? strokeId = target.strokePaintId;
  final int? geomId = target.geomId;
  return switch (attr) {
    'opacity' => (
        targetKind: TrackTargetKind.node,
        targetId: target.node.id,
        prop: AnimatedProperty.opacity,
        baseVal: target.node.opacity,
      ),
    'fill-opacity' when fillId != null => (
        targetKind: TrackTargetKind.paint,
        targetId: fillId,
        prop: AnimatedProperty.opacity,
        baseVal: ctx.doc.paints[fillId].opacity,
      ),
    'stroke-opacity' when strokeId != null => (
        targetKind: TrackTargetKind.paint,
        targetId: strokeId,
        prop: AnimatedProperty.opacity,
        baseVal: ctx.doc.paints[strokeId].opacity,
      ),
    'stroke-width' when strokeId != null => (
        targetKind: TrackTargetKind.paint,
        targetId: strokeId,
        prop: AnimatedProperty.strokeWidth,
        baseVal: ctx.doc.paints[strokeId].strokeWidth,
      ),
    'stroke-dashoffset' when strokeId != null => (
        targetKind: TrackTargetKind.paint,
        targetId: strokeId,
        prop: AnimatedProperty.dashOffset,
        baseVal: ctx.doc.paints[strokeId].dashOffset,
      ),
    'x' || 'cx' => (
        targetKind: TrackTargetKind.node,
        targetId: target.node.id,
        prop: AnimatedProperty.positionX,
        baseVal: _resolveSmilPositionBase(target, ctx, isY: false),
      ),
    'y' || 'cy' => (
        targetKind: TrackTargetKind.node,
        targetId: target.node.id,
        prop: AnimatedProperty.positionY,
        baseVal: _resolveSmilPositionBase(target, ctx, isY: true),
      ),
    'rx' ||
    'ry' ||
    'width' ||
    'height' when geomId != null =>
      _resolveSmilGeometryScalarTarget(
          attr, geomId, ctx.doc.geometries[geomId]),
    _ => null,
  };
}

({_SmilAnimEnv env, _SmilValueSpec valSpec})? _prepareSmilAnimEnv(
  XmlElement el,
  _SvgContext ctx, {
  bool readAdditive = false,
}) {
  final _SmilTiming? timing = _resolveSmilTiming(el, ctx);
  if (timing == null) return null;
  final _SmilValueSpec? valSpec = _extractSmilValueSpec(el);
  if (valSpec == null) return null;
  return (
    env: (
      el: el,
      timing: timing,
      calcMode: (el.getAttribute('calcMode') ?? 'linear').trim().toLowerCase(),
      keySplines: _parseKeySplines(el),
      additiveSum: readAdditive &&
          (el.getAttribute('additive') ?? '').trim().toLowerCase() == 'sum',
      accumulateSum:
          (el.getAttribute('accumulate') ?? '').trim().toLowerCase() == 'sum',
      ctx: ctx,
    ),
    valSpec: valSpec,
  );
}

void _compileAnimate(XmlElement el, _SmilTarget target, _SvgContext ctx) {
  final prepared = _prepareSmilAnimEnv(el, ctx, readAdditive: true);
  if (prepared == null) return;
  final (:_SmilAnimEnv env, :_SmilValueSpec valSpec) = prepared;
  final String attr = (el.getAttribute('attributeName') ?? '').trim();

  switch (attr) {
    case 'd' when target.geomId != null:
      _compileSmilMorphPath(target.geomId!, valSpec, env);
    case 'stroke-dasharray' when target.strokePaintId != null:
      _compileSmilDashArray(target.strokePaintId!, valSpec, env);
    case 'fill' when target.fillPaintId != null:
      _compileSmilColor(target.fillPaintId!, valSpec, env);
    case 'stroke' when target.strokePaintId != null:
      _compileSmilColor(target.strokePaintId!, valSpec, env);
    case 'r' when target.geomId != null:
      final IrGeometry g = ctx.doc.geometries[target.geomId!];
      final double? baseR = g.params.length > 2 ? g.params[2] : null;
      for (final AnimatedProperty p in const <AnimatedProperty>[
        AnimatedProperty.sizeX,
        AnimatedProperty.sizeY,
      ]) {
        _addScalarTrack(env, valSpec, (
          targetKind: TrackTargetKind.geometry,
          targetId: target.geomId!,
          prop: p,
          baseVal: baseR,
        ));
      }
    default:
      final _SmilScalarTargetDesc? desc = _resolveSmilScalarTarget(
        attr,
        target,
        ctx,
      );
      if (desc != null) _addScalarTrack(env, valSpec, desc);
  }
}

void _addScalarTrack(
  _SmilAnimEnv env,
  _SmilValueSpec valSpec,
  _SmilScalarTargetDesc desc,
) {
  final bool isOpacity = desc.prop == AnimatedProperty.opacity;
  double parseNum(String rv) =>
      isOpacity ? _parseOpacityValue(rv, 0.0) : (_parseLength(rv) ?? 0.0);

  // Resolve raw animation curve values WITHOUT baking `addBase` yet so
  // `accumulate="sum"` accumulates only the raw animation value `f(dur)` and
  // `additive="sum"` adds `baseVal` ONCE (no double-counting across cycles!).
  final double? baseVal = desc.baseVal;
  final List<double> rawVals;
  bool effectiveAdditiveSum = env.additiveSum;
  switch (valSpec.mode) {
    case _SmilValueMode.valueList:
      rawVals = <double>[for (final String rv in valSpec.values) parseNum(rv)];
    case _SmilValueMode.fromTo:
      rawVals = <double>[parseNum(valSpec.from!), parseNum(valSpec.to!)];
    case _SmilValueMode.fromBy:
      final double f = parseNum(valSpec.from!);
      rawVals = <double>[f, f + parseNum(valSpec.by!)];
    case _SmilValueMode.toOnly:
      // Per SMIL 3.0 §3.2.4, `to`-only animates from underlying value to `to`
      // (and is non-additive).
      rawVals = <double>[baseVal ?? 0.0, parseNum(valSpec.to!)];
      effectiveAdditiveSum = false;
    case _SmilValueMode.byOnly:
      // Per SMIL 3.0 §3.2.4, `by`-only is equivalent to `from="0" to="<by>"`
      // with `additive="sum"`.
      rawVals = <double>[0.0, parseNum(valSpec.by!)];
      effectiveAdditiveSum = true;
  }

  final List<IrKeyframe> baseKfs = _buildSmilScalarKeyframes(env, rawVals);
  final List<IrKeyframe> unrolled = env.timing.finiteReps != null
      ? _unrollFiniteRepeats(
          baseKfs: baseKfs,
          durFrame: env.timing.durSec * env.ctx.fps,
          repeatCount: env.timing.finiteReps!,
          accumulateSum: env.accumulateSum,
        )
      : baseKfs;

  // Apply `additive="sum"` base offset ONCE after repeat accumulation.
  final double addBase =
      effectiveAdditiveSum && baseVal != null ? baseVal : 0.0;
  if (addBase.abs() > 1e-9) {
    for (final IrKeyframe kf in unrolled) {
      kf.scalarValue += addBase;
    }
  }

  final IrKeyframe? baseKf = baseVal != null
      ? IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.scalar,
          interpolation: InterpolationMode.hold,
          scalarValue: baseVal,
        )
      : null;
  final List<IrKeyframe> kfs = <IrKeyframe>[
    if (env.timing.beginSec > 1e-4 && baseKf != null)
      SvgAnimationFrontend._cloneKeyframe(baseKf, 0.0),
    ...unrolled,
  ];
  final IrTrack tr = IrTrack(
    targetKind: desc.targetKind,
    targetId: desc.targetId,
    property: desc.prop,
    valueType: KeyframeValueType.scalar,
    keyframes: kfs,
  );
  env.ctx.anim.tracks.add(tr);
  if (baseKf != null) {
    env.ctx.trackMeta[tr] = _SmilTrackMeta(
      env.timing.beginSec * env.ctx.fps,
      env.timing.durSec * env.ctx.fps,
      revertBase: baseKf,
    );
  }
}

void _applySmilAccumulate(IrKeyframe kf, IrKeyframe lastBase, int rep) {
  switch (kf.valueType) {
    case KeyframeValueType.scalar:
      kf.scalarValue += rep * lastBase.scalarValue;
    case KeyframeValueType.vec2:
      kf.vec2X += rep * lastBase.vec2X;
      kf.vec2Y += rep * lastBase.vec2Y;
    case KeyframeValueType.floatList:
      final List<double>? cur = kf.floatListValue;
      final List<double>? last = lastBase.floatListValue;
      if (cur != null && last != null) {
        final int n = math.min(cur.length, last.length);
        for (int j = 0; j < n; j++) {
          cur[j] += rep * last[j];
        }
      }
    default:
      break;
  }
}

void _appendRepeatSeamKeyframe(List<IrKeyframe> out, IrKeyframe kf) {
  final IrKeyframe prev = out.last;
  if ((kf.frame - prev.frame).abs() >= 1e-3) {
    // `prev.frame < kf.frame` (e.g. `calcMode="discrete"`): `prev` holds until
    // `kf.frame` and the new iteration begins cleanly at exact `kf.frame`.
    out.add(kf);
    return;
  }
  if (SvgAnimationFrontend._keyframesDiffer(prev, kf)) {
    prev.interpolation = InterpolationMode.hold;
    kf.frame += 1e-4;
    out.add(kf);
    return;
  }
  // Preserve the new cycle's outgoing interpolation/easing on the shared seam
  // keyframe so cycles 2+ retain spline/cubic easing.
  prev
    ..interpolation = kf.interpolation
    ..easingX1 = kf.easingX1
    ..easingY1 = kf.easingY1
    ..easingX2 = kf.easingX2
    ..easingY2 = kf.easingY2;
}

bool _appendSmilRepeatCycle(
  List<IrKeyframe> baseKfs,
  List<IrKeyframe> out,
  ({int rep, double durFrame, double maxEndFrame, bool accumulateSum}) pass,
) {
  final double fOff = pass.rep * pass.durFrame;
  final IrKeyframe lastBase = baseKfs.last;
  for (int k = 0; k < baseKfs.length; k++) {
    final IrKeyframe b = baseKfs[k];
    final double f = b.frame + fOff;
    final IrKeyframe kf = SvgAnimationFrontend._cloneKeyframe(b, f);
    if (pass.accumulateSum && pass.rep > 0) {
      _applySmilAccumulate(kf, lastBase, pass.rep);
    }
    if (f > pass.maxEndFrame + 1e-3) {
      if (out.isNotEmpty && out.last.frame < pass.maxEndFrame - 1e-3) {
        out.add(
          SvgAnimationFrontend._interpolateKeyframe(
            out.last,
            kf,
            pass.maxEndFrame,
          ),
        );
      }
      return true;
    }
    if (pass.rep > 0 && k == 0 && out.isNotEmpty) {
      _appendRepeatSeamKeyframe(out, kf);
    } else {
      out.add(kf);
    }
  }
  return false;
}

/// Unrolls finite `repeatCount="N"` (including `< 1.0` and fractional counts
/// such as `1.5` via terminal interpolation) and applies SMIL
/// `accumulate="sum"` across iterations (`H-SVG-5`).
List<IrKeyframe> _unrollFiniteRepeats({
  required List<IrKeyframe> baseKfs,
  required double durFrame,
  required double repeatCount,
  required bool accumulateSum,
}) {
  if (baseKfs.length < 2 ||
      repeatCount <= 0.0 ||
      (repeatCount - 1.0).abs() < 1e-6) {
    return baseKfs;
  }

  final int fullReps = repeatCount.ceil().clamp(1, 64);
  final double maxEndFrame = baseKfs.first.frame + repeatCount * durFrame;
  final List<IrKeyframe> out = <IrKeyframe>[];
  for (int r = 0; r < fullReps; r++) {
    final bool truncated = _appendSmilRepeatCycle(baseKfs, out, (
      rep: r,
      durFrame: durFrame,
      maxEndFrame: maxEndFrame,
      accumulateSum: accumulateSum,
    ));
    if (truncated) break;
  }
  return out;
}

List<double> _computePacedKeyTimesVec2(List<(double, double)> vals) {
  if (vals.length <= 1) return <double>[0.0];
  return _normalizeCumulativeDists(<double>[
    for (int i = 1; i < vals.length; i++)
      math.sqrt(
        math.pow(vals[i].$1 - vals[i - 1].$1, 2) +
            math.pow(vals[i].$2 - vals[i - 1].$2, 2),
      ),
  ]);
}

List<double> _computePacedKeyTimesColor(List<int> colors) {
  if (colors.length <= 1) return <double>[0.0];
  final List<double> dists = <double>[];
  for (int i = 1; i < colors.length; i++) {
    final int a = colors[i - 1], b = colors[i];
    final double dr = (((b >>> 16) & 0xFF) - ((a >>> 16) & 0xFF)).toDouble();
    final double dg = (((b >>> 8) & 0xFF) - ((a >>> 8) & 0xFF)).toDouble();
    final double db = ((b & 0xFF) - (a & 0xFF)).toDouble();
    final double da = (((b >>> 24) & 0xFF) - ((a >>> 24) & 0xFF)).toDouble();
    dists.add(math.sqrt(dr * dr + dg * dg + db * db + da * da));
  }
  return _normalizeCumulativeDists(dists);
}

List<double> _computePacedKeyTimesFloatList(List<List<double>> lists) {
  if (lists.length <= 1) return <double>[0.0];
  final List<double> dists = <double>[];
  for (int i = 1; i < lists.length; i++) {
    final List<double> a = lists[i - 1], b = lists[i];
    final int n = math.min(a.length, b.length);
    double sumSq = 0.0;
    for (int j = 0; j < n; j++) {
      final double d = b[j] - a[j];
      sumSq += d * d;
    }
    dists.add(math.sqrt(sumSq));
  }
  return _normalizeCumulativeDists(dists);
}

List<double> _normalizeCumulativeDists(List<double> dists) {
  double total = 0.0;
  for (final double d in dists) {
    total += d;
  }
  final int count = dists.length + 1;
  if (total <= 1e-9) {
    return List<double>.generate(count, (int i) => i / (count - 1));
  }
  final List<double> kt = <double>[0.0];
  double acc = 0.0;
  for (int i = 0; i < dists.length; i++) {
    acc += dists[i];
    kt.add(i == dists.length - 1 ? 1.0 : acc / total);
  }
  return kt;
}

/// Parses & harmonizes SVG `stroke-dasharray` keyframe lists so every keyframe
/// has an identical even length (`H-SVG-6`).
List<List<double>> _harmonizeDashArrays(List<String> rawValues) {
  final List<List<double>> parsed = <List<double>>[];
  int maxLen = 2;
  for (final String rv in rawValues) {
    final String s = rv.trim().toLowerCase();
    List<double> nums = s == 'none' ? <double>[] : _parseNumberList(s);
    if (nums.isEmpty) {
      nums = <double>[1e5, 0.0];
    } else if (nums.length.isOdd) {
      nums = <double>[...nums, ...nums];
    }
    if (nums.length > maxLen) maxLen = nums.length;
    parsed.add(nums);
  }
  maxLen = maxLen.clamp(2, 16);
  if (maxLen.isOdd) maxLen++;
  return <List<double>>[
    for (final List<double> arr in parsed)
      if (arr.length == maxLen)
        arr
      else
        List<double>.generate(maxLen, (int i) => arr[i % arr.length]),
  ];
}

void _emitSmilSetTrack(
  _SmilSetEnv env,
  ({
    TrackTargetKind targetKind,
    int targetId,
    AnimatedProperty property,
    KeyframeValueType valueType,
    IrKeyframe baseKf,
    IrKeyframe setKf,
  }) desc,
) {
  final List<IrKeyframe> kfs = <IrKeyframe>[
    if (env.frame > 1e-4)
      SvgAnimationFrontend._cloneKeyframe(desc.baseKf, 0.0)
        ..interpolation = InterpolationMode.hold,
    SvgAnimationFrontend._cloneKeyframe(desc.setKf, env.frame)
      ..interpolation = InterpolationMode.hold,
    if (!env.freeze && env.endFrame != null && env.endFrame! > env.frame + 1e-4)
      SvgAnimationFrontend._cloneKeyframe(desc.baseKf, env.endFrame!)
        ..interpolation = InterpolationMode.hold,
  ];
  final IrTrack tr = IrTrack(
    targetKind: desc.targetKind,
    targetId: desc.targetId,
    property: desc.property,
    valueType: desc.valueType,
    keyframes: kfs,
  );
  env.ctx.anim.tracks.add(tr);
  if (env.endFrame != null) {
    env.ctx.trackMeta[tr] = _SmilTrackMeta(
      env.frame,
      math.max(0.0, env.endFrame! - env.frame),
      endFrame: env.endFrame,
      freeze: true,
    );
  }
}

void _emitSmilSetScalar(
  _SmilSetEnv env,
  ({
    TrackTargetKind targetKind,
    int targetId,
    AnimatedProperty property,
    double baseVal,
    double setVal,
  }) desc,
) {
  _emitSmilSetTrack(env, (
    targetKind: desc.targetKind,
    targetId: desc.targetId,
    property: desc.property,
    valueType: KeyframeValueType.scalar,
    baseKf: IrKeyframe(
      frame: 0.0,
      valueType: KeyframeValueType.scalar,
      scalarValue: desc.baseVal,
    ),
    setKf: IrKeyframe(
      frame: env.frame,
      valueType: KeyframeValueType.scalar,
      scalarValue: desc.setVal,
    ),
  ));
}

void _compileSmilSetPath(int geomId, String toVal, _SmilSetEnv env) {
  final IrGeometry g = env.ctx.doc.geometries[geomId];
  g.kind = GeometryKind.morphPath;
  final (List<int> toVerbs, List<double> toCoords) = parseSvgPathData(toVal);
  final bool hasBase = g.verbs.isNotEmpty && g.coordinates.isNotEmpty;
  final (List<int> uVerbs, List<List<double>> uCoords) = harmonizeMorphPaths(
    <(List<int>, List<double>)>[
      if (hasBase) (g.verbs, g.coordinates),
      (toVerbs, toCoords),
    ],
  );
  if (uVerbs.isEmpty || uCoords.isEmpty) return;
  final List<double> baseC = uCoords.first;
  final List<double> setC = uCoords.last;
  g
    ..verbs = uVerbs
    ..coordinates = List<double>.of(baseC);
  _emitSmilSetTrack(env, (
    targetKind: TrackTargetKind.geometry,
    targetId: geomId,
    property: AnimatedProperty.pathVertices,
    valueType: KeyframeValueType.floatList,
    baseKf: IrKeyframe(
      frame: 0.0,
      valueType: KeyframeValueType.floatList,
      floatListValue: List<double>.of(baseC),
    ),
    setKf: IrKeyframe(
      frame: env.frame,
      valueType: KeyframeValueType.floatList,
      floatListValue: List<double>.of(setC),
    ),
  ));
}

bool _tryCompileSmilSetScalar(
  String attr,
  String toVal,
  _SmilTarget target,
  _SmilSetEnv env,
) {
  if (attr == 'r' && target.geomId != null) {
    final double? v = _parseLength(toVal);
    if (v == null) return true;
    final IrGeometry g = env.ctx.doc.geometries[target.geomId!];
    final double baseR = g.params.length > 2 ? g.params[2] : 0.0;
    for (final AnimatedProperty p in const <AnimatedProperty>[
      AnimatedProperty.sizeX,
      AnimatedProperty.sizeY,
    ]) {
      _emitSmilSetScalar(env, (
        targetKind: TrackTargetKind.geometry,
        targetId: target.geomId!,
        property: p,
        baseVal: baseR,
        setVal: v,
      ));
    }
    return true;
  }

  final _SmilScalarTargetDesc? desc = _resolveSmilScalarTarget(
    attr,
    target,
    env.ctx,
  );
  if (desc == null) return false;
  final double? setVal = desc.prop == AnimatedProperty.opacity
      ? _parseOpacityValue(toVal, 1.0)
      : _parseLength(toVal);
  if (setVal == null) return true;
  _emitSmilSetScalar(env, (
    targetKind: desc.targetKind,
    targetId: desc.targetId,
    property: desc.prop,
    baseVal: desc.baseVal ?? 0.0,
    setVal: setVal,
  ));
  return true;
}

({bool invalid, double? endSec}) _resolveSmilSetActiveEnd(
  XmlElement el,
  double beginSec,
  _SvgContext ctx,
) {
  final double? durSec = _parseTimeSeconds(el.getAttribute('dur'));
  final double? endSecAttr = _tryResolveTimeListSeconds(
    el.getAttribute('end'),
    ctx,
  );
  double? activeEndSec = durSec != null && durSec.isFinite && durSec > 0.0
      ? beginSec + durSec
      : null;
  if (endSecAttr != null) {
    if (endSecAttr <= beginSec + 1e-6) return (invalid: true, endSec: null);
    if (activeEndSec == null || endSecAttr < activeEndSec) {
      activeEndSec = endSecAttr;
    }
  }
  return (invalid: false, endSec: activeEndSec);
}

void _compileSet(XmlElement el, _SmilTarget target, _SvgContext ctx) {
  final double? beginSec = _resolveSmilBeginSeconds(el, ctx);
  if (beginSec == null) return;
  final String attr = (el.getAttribute('attributeName') ?? '').trim();
  final String? toVal = el.getAttribute('to');
  if (toVal == null) return;

  final activeEnd = _resolveSmilSetActiveEnd(el, beginSec, ctx);
  if (activeEnd.invalid) return;

  final _SmilSetEnv env = (
    frame: beginSec * ctx.fps,
    endFrame: activeEnd.endSec != null ? activeEnd.endSec! * ctx.fps : null,
    freeze: (el.getAttribute('fill') ?? '').trim().toLowerCase() == 'freeze',
    ctx: ctx,
  );

  if (_tryCompileSmilSetScalar(attr, toVal, target, env)) return;

  switch (attr) {
    case 'visibility' || 'display':
      final String low = toVal.trim().toLowerCase();
      final bool vis =
          !const <String>{'hidden', 'none', 'collapse'}.contains(low);
      _emitSmilSetTrack(env, (
        targetKind: TrackTargetKind.node,
        targetId: target.node.id,
        property: AnimatedProperty.visible,
        valueType: KeyframeValueType.boolVal,
        baseKf: IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.boolVal,
          boolValue: target.node.visible,
        ),
        setKf: IrKeyframe(
          frame: env.frame,
          valueType: KeyframeValueType.boolVal,
          boolValue: vis,
        ),
      ));
    case 'fill' || 'stroke':
      final int? targetPaint =
          attr == 'fill' ? target.fillPaintId : target.strokePaintId;
      final int? color = toVal.trim().toLowerCase() == 'none'
          ? 0x00000000
          : parseCssColor(toVal);
      if (targetPaint == null || color == null) return;
      _emitSmilSetTrack(env, (
        targetKind: TrackTargetKind.paint,
        targetId: targetPaint,
        property: AnimatedProperty.color,
        valueType: KeyframeValueType.color,
        baseKf: IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.color,
          colorValue: ctx.doc.paints[targetPaint].color,
        ),
        setKf: IrKeyframe(
          frame: env.frame,
          valueType: KeyframeValueType.color,
          colorValue: color,
        ),
      ));
    case 'stroke-dasharray' when target.strokePaintId != null:
      final int strokeId = target.strokePaintId!;
      final List<List<double>> arrays = _harmonizeDashArrays(<String>[
        _dashArrayToString(ctx.doc.paints[strokeId].dashArray),
        toVal,
      ]);
      _emitSmilSetTrack(env, (
        targetKind: TrackTargetKind.paint,
        targetId: strokeId,
        property: AnimatedProperty.dashArray,
        valueType: KeyframeValueType.floatList,
        baseKf: IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.floatList,
          floatListValue: arrays[0],
        ),
        setKf: IrKeyframe(
          frame: env.frame,
          valueType: KeyframeValueType.floatList,
          floatListValue: arrays[1],
        ),
      ));
    case 'd' when target.geomId != null:
      _compileSmilSetPath(target.geomId!, toVal, env);
  }
}

void _compileSmilTransformVec2(
  IrNode node,
  _SmilValueSpec valSpec,
  _SmilAnimEnv env, {
  required bool isScale,
}) {
  (double, double) parsePair(String rv) {
    final List<double> nums = _parseNumberList(rv);
    if (isScale) {
      final double sx = _argAt(nums, 0, 1.0);
      return (sx, _argAt(nums, 1, sx));
    }
    return (_argAt(nums, 0, 0.0), _argAt(nums, 1, 0.0));
  }

  final (double, double) base = isScale
      ? (node.transform.scaleX, node.transform.scaleY)
      : (node.transform.posX, node.transform.posY);
  final List<(double, double)> pts = _resolveSmilVec2Values(
    valSpec,
    parsePair,
    toBase: base,
    byAddBase: isScale ? base : null,
  );
  final IrKeyframe baseKf = IrKeyframe(
    frame: 0.0,
    valueType: KeyframeValueType.vec2,
    vec2X: base.$1,
    vec2Y: base.$2,
  );
  _registerSmilTrack(env, (
    targetKind: TrackTargetKind.node,
    targetId: node.id,
    property: isScale ? AnimatedProperty.scale : AnimatedProperty.position,
    valueType: KeyframeValueType.vec2,
    baseKfs: _buildSmilVec2Keyframes(env, pts),
    holdStartKf: baseKf,
    revertBaseKf: baseKf,
    accumulate: env.accumulateSum,
  ));
}

void _compileSmilTransformRotate(
  IrNode node,
  _SmilValueSpec valSpec,
  _SmilAnimEnv env,
) {
  bool pivotSet = false;
  double parseRotDeg(String rv) {
    final List<double> nums = _parseNumberList(rv);
    if (!pivotSet && nums.length >= 3) {
      node.transform
        ..anchorX = nums[1]
        ..anchorY = nums[2]
        ..posX += nums[1]
        ..posY += nums[2];
      pivotSet = true;
    }
    return _argAt(nums, 0, 0.0);
  }

  final List<double> rads = switch (valSpec.mode) {
    _SmilValueMode.valueList => <double>[
        for (final String rv in valSpec.values)
          parseRotDeg(rv) * math.pi / 180.0,
      ],
    _SmilValueMode.fromTo => <double>[
        parseRotDeg(valSpec.from!) * math.pi / 180.0,
        parseRotDeg(valSpec.to!) * math.pi / 180.0,
      ],
    _SmilValueMode.fromBy => () {
        final double fd = parseRotDeg(valSpec.from!);
        final double bd = parseRotDeg(valSpec.by!);
        return <double>[fd * math.pi / 180.0, (fd + bd) * math.pi / 180.0];
      }(),
    _SmilValueMode.toOnly => <double>[
        node.transform.rotation,
        parseRotDeg(valSpec.to!) * math.pi / 180.0,
      ],
    _SmilValueMode.byOnly => <double>[
        0.0,
        parseRotDeg(valSpec.by!) * math.pi / 180.0,
      ],
  };
  final IrKeyframe baseKf = IrKeyframe(
    frame: 0.0,
    valueType: KeyframeValueType.scalar,
    scalarValue: node.transform.rotation,
  );
  _registerSmilTrack(env, (
    targetKind: TrackTargetKind.node,
    targetId: node.id,
    property: AnimatedProperty.rotation,
    valueType: KeyframeValueType.scalar,
    baseKfs: _buildSmilScalarKeyframes(env, rads),
    holdStartKf: baseKf,
    revertBaseKf: baseKf,
    accumulate: env.accumulateSum,
  ));
}

void _compileSmilTransformSkew(
  IrNode node,
  _SmilValueSpec valSpec,
  _SmilAnimEnv env, {
  required bool isY,
}) {
  if (isY) {
    // With skewAxis = pi/2, the runtime computes m10 = -tan(skew), so
    // negating the angle produces exact SVG skewY(angle) = [1, tan(a); 0, 1].
    node.transform.skewAxis = math.pi / 2.0;
  }
  final double sign = isY ? -1.0 : 1.0;
  double parseDeg(String rv) =>
      sign * _argAt(_parseNumberList(rv), 0, 0.0) * math.pi / 180.0;

  final List<double> rads = switch (valSpec.mode) {
    _SmilValueMode.valueList => <double>[
        for (final String rv in valSpec.values) parseDeg(rv),
      ],
    _SmilValueMode.fromTo => <double>[
        parseDeg(valSpec.from!),
        parseDeg(valSpec.to!),
      ],
    _SmilValueMode.fromBy => () {
        final double fr = parseDeg(valSpec.from!);
        return <double>[fr, fr + parseDeg(valSpec.by!)];
      }(),
    _SmilValueMode.toOnly => <double>[
        node.transform.skew,
        parseDeg(valSpec.to!),
      ],
    _SmilValueMode.byOnly => <double>[0.0, parseDeg(valSpec.by!)],
  };
  final IrKeyframe baseKf = IrKeyframe(
    frame: 0.0,
    valueType: KeyframeValueType.scalar,
    scalarValue: node.transform.skew,
  );
  _registerSmilTrack(env, (
    targetKind: TrackTargetKind.node,
    targetId: node.id,
    property: AnimatedProperty.skew,
    valueType: KeyframeValueType.scalar,
    baseKfs: _buildSmilScalarKeyframes(env, rads),
    holdStartKf: baseKf,
    revertBaseKf: baseKf,
    accumulate: env.accumulateSum,
  ));
}

void _compileAnimateTransform(XmlElement el, IrNode node, _SvgContext ctx) {
  final prepared = _prepareSmilAnimEnv(el, ctx);
  if (prepared == null) return;
  final (:_SmilAnimEnv env, :_SmilValueSpec valSpec) = prepared;
  final String type = (el.getAttribute('type') ?? 'translate').toLowerCase();

  // Clear raw affineMatrix if animated via TRS so runtime composes cleanly.
  node.transform.affineMatrix = null;

  switch (type) {
    case 'translate':
      _compileSmilTransformVec2(node, valSpec, env, isScale: false);
    case 'scale':
      _compileSmilTransformVec2(node, valSpec, env, isScale: true);
    case 'rotate':
      _compileSmilTransformRotate(node, valSpec, env);
    case 'skewx' || 'skewy':
      _compileSmilTransformSkew(node, valSpec, env, isY: type == 'skewy');
  }
}

String? _resolveMotionMpathD(XmlElement el, _SvgContext ctx) {
  for (final XmlElement child in el.childElements) {
    if (child.name.local != 'mpath') continue;
    final String? href =
        child.getAttribute('href') ?? child.getAttribute('xlink:href');
    if (href == null || !href.startsWith('#')) continue;
    final String? d = ctx.elementsById[href.substring(1)]?.getAttribute('d');
    if (d != null && d.isNotEmpty) return d;
  }
  return el.getAttribute('path');
}

({List<int> verbs, List<double> coords, List<double>? inlineProgressStops})?
    _resolveMotionPathData(XmlElement el, _SvgContext ctx) {
  final String? pathD = _resolveMotionMpathD(el, ctx);
  if (pathD != null && pathD.trim().isNotEmpty) {
    final (List<int> verbs, List<double> coords) = parseSvgPathData(pathD);
    return verbs.isEmpty || coords.isEmpty
        ? null
        : (verbs: verbs, coords: coords, inlineProgressStops: null);
  }
  final _SmilValueSpec? valSpec = _extractSmilValueSpec(el);
  if (valSpec == null) return null;
  final List<(double, double)> pts = _resolveSmilVec2Values(
    valSpec,
    (String rv) {
      final List<double> nums = _parseNumberList(rv);
      return (_argAt(nums, 0, 0.0), _argAt(nums, 1, 0.0));
    },
    toBase: (0.0, 0.0),
  );
  if (pts.isEmpty) return null;
  final List<int> verbs = <int>[PathVerb.moveTo];
  final List<double> coords = <double>[pts.first.$1, pts.first.$2];
  for (int i = 1; i < pts.length; i++) {
    verbs.add(PathVerb.lineTo);
    coords.addAll(<double>[pts[i].$1, pts[i].$2]);
  }
  if (pts.length == 1) {
    verbs.add(PathVerb.lineTo);
    coords.addAll(<double>[pts.first.$1, pts.first.$2]);
  }
  return (
    verbs: verbs,
    coords: coords,
    inlineProgressStops: pts.length > 2 ? _computePacedKeyTimesVec2(pts) : null,
  );
}

void _applyMotionRotation(
  XmlElement el,
  IrNode node,
  _SmilTiming timing,
  _SvgContext ctx,
) {
  final String rotateRaw = (el.getAttribute('rotate') ?? '').trim();
  final String rotateLow = rotateRaw.toLowerCase();
  double? extraRotateRad;
  switch (rotateLow) {
    case 'auto':
      node.motionAutoOrient = true;
    case 'auto-reverse':
      node.motionAutoOrient = true;
      extraRotateRad = math.pi;
    case '':
      node.motionAutoOrient = false;
    default:
      node.motionAutoOrient = false;
      final List<double> nums = _parseNumberList(rotateRaw);
      if (nums.isNotEmpty) {
        extraRotateRad = _parseAngleRad(rotateRaw, nums[0]);
      }
  }
  if (extraRotateRad == null || extraRotateRad.abs() <= 1e-6) return;

  final List<double>? mat = node.transform.affineMatrix;
  if (mat != null && mat.length >= 6) {
    final Affine2D cur = Affine2D(
      mat[0],
      mat[1],
      mat[2],
      mat[3],
      mat[4],
      mat[5],
    );
    node.transform.affineMatrix =
        Affine2D.rotate(extraRotateRad).multiply(cur).toList();
    return;
  }

  final double baseRot = node.transform.rotation;
  final double activeRot = baseRot + extraRotateRad;
  final bool freeze =
      (el.getAttribute('fill') ?? '').trim().toLowerCase() == 'freeze';
  if (timing.beginSec <= 1e-4) {
    node.transform.rotation = activeRot;
    if (timing.isIndefinite || freeze) return;
  }
  final IrKeyframe baseKf = IrKeyframe(
    frame: 0.0,
    valueType: KeyframeValueType.scalar,
    interpolation: InterpolationMode.hold,
    scalarValue: baseRot,
  );
  final IrTrack rotTr = IrTrack(
    targetKind: TrackTargetKind.node,
    targetId: node.id,
    property: AnimatedProperty.rotation,
    valueType: KeyframeValueType.scalar,
    keyframes: <IrKeyframe>[
      if (timing.beginSec > 1e-4) baseKf,
      IrKeyframe(
        frame: timing.beginSec * ctx.fps,
        valueType: KeyframeValueType.scalar,
        interpolation: InterpolationMode.hold,
        scalarValue: activeRot,
      ),
    ],
  );
  ctx.anim.tracks.add(rotTr);
  ctx.trackMeta[rotTr] = _SmilTrackMeta(
    timing.beginSec * ctx.fps,
    timing.durSec * ctx.fps,
    revertBase: baseKf,
  );
}

void _compileAnimateMotion(XmlElement el, IrNode node, _SvgContext ctx) {
  final _SmilTiming? timing = _resolveSmilTiming(el, ctx);
  if (timing == null) return;
  final pathData = _resolveMotionPathData(el, ctx);
  if (pathData == null) return;

  final int motionGeomId = ctx.doc.geometries.length;
  ctx.doc.geometries.add(
    IrGeometry(
      kind: GeometryKind.staticPath,
      verbs: pathData.verbs,
      coordinates: pathData.coords,
    ),
  );
  node.motionPathGeometryId = motionGeomId;

  _applyMotionRotation(el, node, timing, ctx);

  // Resolve `calcMode` (default `paced` for `<animateMotion>`), `keyPoints`, `keyTimes`.
  final String calcMode =
      (el.getAttribute('calcMode') ?? 'paced').trim().toLowerCase();
  final List<double> keyPoints =
      _parseSemicolonNumbers(el.getAttribute('keyPoints')) ??
          (calcMode != 'paced' && pathData.inlineProgressStops != null
              ? pathData.inlineProgressStops!
              : <double>[0.0, 1.0]);
  final _SmilAnimEnv env = (
    el: el,
    timing: timing,
    calcMode: calcMode,
    keySplines: _parseKeySplines(el),
    additiveSum: false,
    accumulateSum: false,
    ctx: ctx,
  );
  // `motionPathProgress = -1.0` disables motion path before `begin` and
  // after `end` when `fill="remove"`.
  final IrKeyframe inactiveMotionKf = IrKeyframe(
    frame: 0.0,
    valueType: KeyframeValueType.scalar,
    interpolation: InterpolationMode.hold,
    scalarValue: -1.0,
  );
  _registerSmilTrack(env, (
    targetKind: TrackTargetKind.node,
    targetId: node.id,
    property: AnimatedProperty.motionPathProgress,
    valueType: KeyframeValueType.scalar,
    baseKfs: _buildSmilScalarKeyframes(env, keyPoints),
    holdStartKf: inactiveMotionKf,
    revertBaseKf: inactiveMotionKf,
    accumulate: false,
  ));
}

IrKeyframe _makeKeyframe({
  required double frame,
  required KeyframeValueType valueType,
  required String calcMode,
  List<double>? spline,
  double scalarValue = 0.0,
  double vec2X = 0.0,
  double vec2Y = 0.0,
  int colorValue = 0,
  List<double>? floatListValue,
}) {
  InterpolationMode interp = InterpolationMode.linear;
  double x1 = 0.0, y1 = 0.0, x2 = 1.0, y2 = 1.0;
  if (calcMode == 'discrete') {
    interp = InterpolationMode.hold;
  } else if (calcMode == 'spline' && spline != null && spline.length >= 4) {
    interp = InterpolationMode.cubicBezier;
    x1 = spline[0];
    y1 = spline[1];
    x2 = spline[2];
    y2 = spline[3];
  }
  return IrKeyframe(
    frame: frame,
    valueType: valueType,
    interpolation: interp,
    easingX1: x1,
    easingY1: y1,
    easingX2: x2,
    easingY2: y2,
    scalarValue: scalarValue,
    vec2X: vec2X,
    vec2Y: vec2Y,
    colorValue: colorValue,
    floatListValue: floatListValue,
  );
}

_SmilValueSpec? _extractSmilValueSpec(XmlElement el) {
  final String? values = el.getAttribute('values');
  if (values != null && values.trim().isNotEmpty) {
    final List<String> list = values
        .split(';')
        .map((String s) => s.trim())
        .where((String s) => s.isNotEmpty)
        .toList();
    if (list.isNotEmpty) {
      return _SmilValueSpec(mode: _SmilValueMode.valueList, values: list);
    }
  }
  final String? from = el.getAttribute('from')?.trim();
  final String? to = el.getAttribute('to')?.trim();
  final String? by = el.getAttribute('by')?.trim();
  final bool hasFrom = from != null && from.isNotEmpty;
  final bool hasTo = to != null && to.isNotEmpty;
  final bool hasBy = by != null && by.isNotEmpty;
  if (hasFrom && hasTo) {
    return _SmilValueSpec(mode: _SmilValueMode.fromTo, from: from, to: to);
  }
  if (hasFrom && hasBy) {
    return _SmilValueSpec(mode: _SmilValueMode.fromBy, from: from, by: by);
  }
  if (hasTo) {
    return _SmilValueSpec(mode: _SmilValueMode.toOnly, to: to);
  }
  if (hasBy) {
    return _SmilValueSpec(mode: _SmilValueMode.byOnly, by: by);
  }
  return null;
}

List<double> _parseKeyTimes(
  XmlElement el,
  int count, {
  bool discrete = false,
}) {
  final List<double>? parsed = _parseSemicolonNumbers(
    el.getAttribute('keyTimes'),
  );
  if (parsed != null && parsed.length == count) return parsed;
  if (count <= 1) return <double>[0.0];
  if (discrete) {
    // Per SMIL 3.0 §3.9.2, discrete animations divide `dur` into `N` equal
    // intervals so the final value holds for its full `1/N` share.
    return List<double>.generate(count, (int i) => i / count);
  }
  return List<double>.generate(count, (int i) => i / (count - 1));
}

List<List<double>> _parseKeySplines(XmlElement el) {
  final String? raw = el.getAttribute('keySplines');
  if (raw == null || raw.trim().isEmpty) return const <List<double>>[];
  return raw
      .split(';')
      .map((String s) => _parseNumberList(s))
      .where((List<double> v) => v.length >= 4)
      .toList();
}

List<double>? _parseSemicolonNumbers(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final List<double> res = <double>[];
  for (final String part in raw.split(';')) {
    final double? v = double.tryParse(part.trim());
    if (v != null) res.add(v);
  }
  return res.isEmpty ? null : res;
}
