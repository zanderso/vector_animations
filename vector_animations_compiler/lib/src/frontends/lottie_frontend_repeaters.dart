// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'lottie_frontend.dart';

const int _kMaxUnrolledRepeaterCopies = 64;

typedef _RepeaterSpec = ({
  bool cAnim,
  double baseCopies,
  int copies,
  int composite,
  Map<String, Object?>? cProp,
  Map<String, Object?>? oProp,
  Map<String, Object?>? pProp,
  Map<String, Object?>? aProp,
  Map<String, Object?>? sProp,
  Map<String, Object?>? rProp,
  Map<String, Object?>? soProp,
  Map<String, Object?>? eoProp,
  double baseOff,
  double baseAx,
  double baseAy,
  double basePx,
  double basePy,
  double baseSx,
  double baseSy,
  double baseRotDeg,
  double baseSo,
  double baseEo,
});

typedef _RepeaterSubtreeTarget = ({
  IrComposition comp,
  int compIdx,
  int parentNodeId,
  _LottieContext ctx,
});

int _maxRepeaterCopies(Object? cProp) {
  final double base = _staticScalar(cProp, 1.0);
  if (cProp is Map<String, Object?> && _isAnimatedProp(cProp)) {
    return _maxScalarKeyframe(cProp, base).ceil();
  }
  return base.round();
}

bool _shouldUnrollRepeater(Map<String, Object?> raw) {
  final int maxCopies = _maxRepeaterCopies(raw['c']);
  if (maxCopies < 1 || maxCopies > _kMaxUnrolledRepeaterCopies) return false;
  final Map<String, Object?> tr =
      (raw['tr'] as Map<String, Object?>?) ?? const <String, Object?>{};
  for (final String k in const <String>['p', 'a', 's', 'r', 'rz', 'so', 'eo']) {
    final Object? v = tr[k];
    if (v is Map<String, Object?> && _isAnimatedProp(v)) return true;
  }
  return false;
}

void _applyAnimatedRepeaterToSubtree(
  Map<String, Object?> raw,
  _RepeaterSubtreeTarget target,
  int subtreeStartIdx,
) {
  final IrComposition comp = target.comp;
  final int subtreeEndIdx = comp.nodes.length;
  if (subtreeStartIdx >= subtreeEndIdx) return;

  final List<int> origDirectChildren = <int>[
    for (int ni = subtreeStartIdx; ni < subtreeEndIdx; ni++)
      if (comp.nodes[ni].parentId == target.parentNodeId) ni,
  ];
  if (origDirectChildren.isEmpty) return;

  final _RepeaterSpec spec = _extractRepeaterSpec(raw);
  final List<double> sampleFrames = _collectRepeaterSampleFrames(spec);
  final List<IrTrack> origNodeTracks = target.ctx.anim.tracks
      .where(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.node &&
            t.compositionIndex == target.compIdx &&
            t.targetId >= subtreeStartIdx &&
            t.targetId < subtreeEndIdx,
      )
      .toList();

  // Emit copy wrappers in painter's order (back-to-front):
  // `m == 1` (Below): copy `copies - 1` first (bottom) .. copy `0` last (top).
  // `m == 2` (Above): copy `0` first (bottom) .. copy `copies - 1` last (top).
  final bool drawAbove = spec.composite == 2;
  for (int step = 0; step < spec.copies; step++) {
    final int ci = drawAbove ? step : (spec.copies - 1 - step);
    final IrNode wrap =
        _buildRepeaterCopyWrapper(ci, spec, sampleFrames, target);
    _cloneSubtreeIntoRepeaterWrapper(
      wrap.id,
      subtreeStartIdx,
      subtreeEndIdx,
      origNodeTracks,
      target,
    );
  }
  for (final int origChild in origDirectChildren) {
    comp.nodes[origChild].visible = false;
  }
}

Map<String, Object?>? _asMapOrNull(Object? v) =>
    v is Map<String, Object?> ? v : null;

_RepeaterSpec _extractRepeaterSpec(Map<String, Object?> raw) {
  final Map<String, Object?>? cProp = _asMapOrNull(raw['c']);
  final Map<String, Object?>? oProp = _asMapOrNull(raw['o']);
  final Map<String, Object?> tr =
      (raw['tr'] as Map<String, Object?>?) ?? const <String, Object?>{};
  final Map<String, Object?>? pProp = _asMapOrNull(tr['p']);
  final Map<String, Object?>? aProp = _asMapOrNull(tr['a']);
  final Map<String, Object?>? sProp = _asMapOrNull(tr['s']);
  final Object? rRaw = tr['r'] ?? tr['rz'];
  final Map<String, Object?>? rProp = _asMapOrNull(rRaw);
  final Map<String, Object?>? soProp = _asMapOrNull(tr['so']);
  final Map<String, Object?>? eoProp = _asMapOrNull(tr['eo']);

  final (double baseAx, double baseAy) = _staticVec2(aProp, 0.0, 0.0);
  final (double basePx, double basePy) = _staticVec2(pProp, 0.0, 0.0);
  final (double baseSx, double baseSy) = _staticVec2(sProp, 100.0, 100.0);
  return (
    cAnim: cProp != null && _isAnimatedProp(cProp),
    baseCopies: _staticScalar(raw['c'], 1.0),
    copies: _maxRepeaterCopies(raw['c']).clamp(1, _kMaxUnrolledRepeaterCopies),
    composite: _int(raw['m'], 1),
    cProp: cProp,
    oProp: oProp,
    pProp: pProp,
    aProp: aProp,
    sProp: sProp,
    rProp: rProp,
    soProp: soProp,
    eoProp: eoProp,
    baseOff: _staticScalar(oProp, 0.0),
    baseAx: baseAx,
    baseAy: baseAy,
    basePx: basePx,
    basePy: basePy,
    baseSx: baseSx,
    baseSy: baseSy,
    baseRotDeg: _staticScalar(rRaw, 0.0),
    baseSo: _staticScalar(soProp, 100.0),
    baseEo: _staticScalar(eoProp, 100.0),
  );
}

List<double> _collectRepeaterSampleFrames(_RepeaterSpec spec) {
  final Set<double> knotSet = <double>{};
  for (final Map<String, Object?>? p in <Map<String, Object?>?>[
    spec.cProp,
    spec.oProp,
    spec.pProp,
    spec.aProp,
    spec.sProp,
    spec.rProp,
    spec.soProp,
    spec.eoProp,
  ]) {
    _collectPropKnots(p, knotSet);
  }
  return knotSet.length >= 2
      ? _buildSubdividedSampleFrames(knotSet, stepFrames: 4.0, maxSteps: 32)
      : knotSet.toList();
}

IrNode _buildRepeaterCopyWrapper(
  int ci,
  _RepeaterSpec spec,
  List<double> sampleFrames,
  _RepeaterSubtreeTarget target,
) {
  final double k0 = ci + spec.baseOff;
  final double frac0 = spec.baseCopies > 1e-4 ? ci / spec.baseCopies : 0.0;
  final double vis0 = spec.cAnim ? (spec.baseCopies - ci).clamp(0.0, 1.0) : 1.0;
  final double op0 =
      (((spec.baseSo + (spec.baseEo - spec.baseSo) * frac0) / 100.0) * vis0)
          .clamp(0.0, 1.0);
  final int wrapId = target.comp.nodes.length;
  final IrNode wrap = IrNode(
    id: wrapId,
    kind: NodeKind.group,
    parentId: target.parentNodeId,
    opacity: op0,
    transform: IrTransform(
      anchorX: spec.baseAx,
      anchorY: spec.baseAy,
      posX: spec.basePx * k0 + spec.baseAx,
      posY: spec.basePy * k0 + spec.baseAy,
      scaleX: math.pow(spec.baseSx / 100.0, k0).toDouble(),
      scaleY: math.pow(spec.baseSy / 100.0, k0).toDouble(),
      rotation: (spec.baseRotDeg * math.pi / 180.0) * k0,
    ),
  );
  target.comp.nodes.add(wrap);

  if (sampleFrames.length > 1) {
    _emitRepeaterWrapperTracks(ci, spec, sampleFrames, wrap, target);
  }
  return wrap;
}

void _emitRepeaterWrapperTracks(
  int ci,
  _RepeaterSpec spec,
  List<double> sampleFrames,
  IrNode wrap,
  _RepeaterSubtreeTarget target,
) {
  final List<IrKeyframe> posKfs = <IrKeyframe>[];
  final List<IrKeyframe> ancKfs = <IrKeyframe>[];
  final List<IrKeyframe> scKfs = <IrKeyframe>[];
  final List<IrKeyframe> rotKfs = <IrKeyframe>[];
  final List<IrKeyframe> opKfs = <IrKeyframe>[];
  bool posVaries = false;
  bool ancVaries = false;
  bool scVaries = false;
  bool rotVaries = false;
  bool opVaries = false;

  for (final double f in sampleFrames) {
    final double copiesF = spec.cAnim
        ? _sampleAnimatedScalar(spec.cProp, f, spec.baseCopies)
        : spec.baseCopies;
    final double offF = _sampleAnimatedScalar(spec.oProp, f, spec.baseOff);
    final (double axF, double ayF) =
        _sampleAnimatedVec2(spec.aProp, f, spec.baseAx, spec.baseAy);
    final (double pxF, double pyF) =
        _sampleAnimatedVec2(spec.pProp, f, spec.basePx, spec.basePy);
    final (double sxRaw, double syRaw) =
        _sampleAnimatedVec2(spec.sProp, f, spec.baseSx, spec.baseSy);
    final double rotDegF =
        _sampleAnimatedScalar(spec.rProp, f, spec.baseRotDeg);
    final double soF = _sampleAnimatedScalar(spec.soProp, f, spec.baseSo);
    final double eoF = _sampleAnimatedScalar(spec.eoProp, f, spec.baseEo);

    final double kF = ci + offF;
    final double fracF = copiesF > 1e-4 ? ci / copiesF : 0.0;
    final double visF = spec.cAnim ? (copiesF - ci).clamp(0.0, 1.0) : 1.0;
    final double posX = pxF * kF + axF;
    final double posY = pyF * kF + ayF;
    final double sxF = math.pow(sxRaw / 100.0, kF).toDouble();
    final double syF = math.pow(syRaw / 100.0, kF).toDouble();
    final double rotF = (rotDegF * math.pi / 180.0) * kF;
    final double opF =
        (((soF + (eoF - soF) * fracF) / 100.0) * visF).clamp(0.0, 1.0);

    posVaries = posVaries ||
        (posX - wrap.transform.posX).abs() > 1e-3 ||
        (posY - wrap.transform.posY).abs() > 1e-3;
    ancVaries = ancVaries ||
        (axF - wrap.transform.anchorX).abs() > 1e-3 ||
        (ayF - wrap.transform.anchorY).abs() > 1e-3;
    scVaries = scVaries ||
        (sxF - wrap.transform.scaleX).abs() > 1e-4 ||
        (syF - wrap.transform.scaleY).abs() > 1e-4;
    rotVaries = rotVaries || (rotF - wrap.transform.rotation).abs() > 1e-4;
    opVaries = opVaries || (opF - wrap.opacity).abs() > 1e-4;

    posKfs.add(
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.vec2,
        vec2X: posX,
        vec2Y: posY,
      ),
    );
    ancKfs.add(
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.vec2,
        vec2X: axF,
        vec2Y: ayF,
      ),
    );
    scKfs.add(
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.vec2,
        vec2X: sxF,
        vec2Y: syF,
      ),
    );
    rotKfs.add(
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.scalar,
        scalarValue: rotF,
      ),
    );
    opKfs.add(
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.scalar,
        scalarValue: opF,
      ),
    );
  }

  final _TrackTarget trTarget = (
    kind: TrackTargetKind.node,
    id: wrap.id,
    compIdx: target.compIdx,
  );
  final List<(bool, AnimatedProperty, KeyframeValueType, List<IrKeyframe>)>
      candidates =
      <(bool, AnimatedProperty, KeyframeValueType, List<IrKeyframe>)>[
    (posVaries, AnimatedProperty.position, KeyframeValueType.vec2, posKfs),
    (ancVaries, AnimatedProperty.anchor, KeyframeValueType.vec2, ancKfs),
    (scVaries, AnimatedProperty.scale, KeyframeValueType.vec2, scKfs),
    (rotVaries, AnimatedProperty.rotation, KeyframeValueType.scalar, rotKfs),
    (opVaries, AnimatedProperty.opacity, KeyframeValueType.scalar, opKfs),
  ];
  for (final (
        bool varies,
        AnimatedProperty prop,
        KeyframeValueType vt,
        List<IrKeyframe> kfs
      ) in candidates) {
    if (varies) _addIrTrack(target.ctx, trTarget, prop, vt, kfs);
  }
}

void _cloneSubtreeIntoRepeaterWrapper(
  int wrapId,
  int subtreeStartIdx,
  int subtreeEndIdx,
  List<IrTrack> origNodeTracks,
  _RepeaterSubtreeTarget target,
) {
  final IrComposition comp = target.comp;
  final Map<int, int> idMap = <int, int>{};
  for (int ni = subtreeStartIdx; ni < subtreeEndIdx; ni++) {
    final IrNode src = comp.nodes[ni];
    final int newId = comp.nodes.length;
    idMap[ni] = newId;
    final int mappedParent = src.parentId == target.parentNodeId
        ? wrapId
        : (idMap[src.parentId] ?? wrapId);
    comp.nodes.add(
      IrNode(
        id: newId,
        kind: src.kind,
        parentId: mappedParent,
        name: src.name,
        inFrame: src.inFrame,
        outFrame: src.outFrame,
        visible: src.visible,
        opacity: src.opacity,
        blendMode: src.blendMode,
        transform: IrTransform(
          anchorX: src.transform.anchorX,
          anchorY: src.transform.anchorY,
          posX: src.transform.posX,
          posY: src.transform.posY,
          scaleX: src.transform.scaleX,
          scaleY: src.transform.scaleY,
          rotation: src.transform.rotation,
          skew: src.transform.skew,
          skewAxis: src.transform.skewAxis,
          affineMatrix: src.transform.affineMatrix != null
              ? List<double>.of(src.transform.affineMatrix!)
              : null,
        ),
        matteMode: src.matteMode,
        matteSourceNodeId: src.matteSourceNodeId,
        isMatteSource: src.isMatteSource,
        masks: List<IrMask>.of(src.masks),
        effectIds: List<int>.of(src.effectIds),
        geometryIds: List<int>.of(src.geometryIds),
        paintIds: List<int>.of(src.paintIds),
        imageId: src.imageId,
        imageWidth: src.imageWidth,
        imageHeight: src.imageHeight,
        precompIndex: src.precompIndex,
        textConfigId: src.textConfigId,
      ),
    );
  }
  for (final IrTrack t in origNodeTracks) {
    final int? mappedTarget = idMap[t.targetId];
    if (mappedTarget == null) continue;
    target.ctx.anim.tracks.add(
      IrTrack(
        targetKind: t.targetKind,
        compositionIndex: t.compositionIndex,
        targetId: mappedTarget,
        property: t.property,
        valueType: t.valueType,
        keyframes: List<IrKeyframe>.of(t.keyframes),
      ),
    );
  }
}

int _compileRepeater(Map<String, Object?> raw, _LottieContext ctx) {
  final double copies = _staticScalar(raw['c'], 1.0);
  final double offset = _staticScalar(raw['o'], 0.0);
  final int composite = _int(raw['m'], 1); // 1 = Below, 2 = Above
  final bool cAnim = raw['c'] is Map<String, Object?> &&
      _isAnimatedProp(raw['c']! as Map<String, Object?>);
  final Map<String, Object?> tr =
      (raw['tr'] as Map<String, Object?>?) ?? const <String, Object?>{};
  final (double ax, double ay) = _staticVec2(tr['a'], 0, 0);
  final (double px, double py) = _staticVec2(tr['p'], 0, 0);
  final (double sx, double sy) = _staticVec2(tr['s'], 100, 100);
  final double rot = _staticScalar(tr['r'] ?? tr['rz'], 0.0) * math.pi / 180.0;
  final double so = _staticScalar(tr['so'], 100.0) / 100.0;
  final double eo = _staticScalar(tr['eo'], 100.0) / 100.0;

  final int copiesInt = copies.round();
  final bool reverseBelow =
      composite == 1 && !cAnim && copiesInt >= 2 && sx > 1e-4 && sy > 1e-4;
  final List<double> params = reverseBelow
      ? <double>[
          copies,
          -(copiesInt - 1 + offset),
          ax,
          ay,
          -px,
          -py,
          100.0 / sx,
          100.0 / sy,
          -rot,
          so + (eo - so) * (copiesInt - 1) / copiesInt,
          so - (eo - so) / copiesInt,
        ]
      : <double>[
          copies,
          offset,
          ax,
          ay,
          px,
          py,
          sx / 100.0,
          sy / 100.0,
          rot,
          so,
          eo,
        ];

  final int fxId = ctx.doc.effects.length;
  ctx.doc.effects.add(
    IrEffect(
      kind: EffectKind.repeater,
      params: params,
      intParams: <int>[composite],
    ),
  );
  _parseScalarProperty(
    raw['c'],
    TrackTargetKind.effect,
    fxId,
    AnimatedProperty.repeaterCopies,
    ctx: ctx,
  );
  _parseScalarProperty(
    raw['o'],
    TrackTargetKind.effect,
    fxId,
    AnimatedProperty.repeaterOffset,
    scale: reverseBelow ? -1.0 : 1.0,
    offset: reverseBelow ? -(copiesInt - 1).toDouble() : 0.0,
    ctx: ctx,
  );
  return fxId;
}
