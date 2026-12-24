// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'optimizer.dart';

typedef _CoalesceEnv = ({
  IrDocument doc,
  int compIdx,
  Map<int, List<IrNode>> children,
  Set<(int, int)> blockedNodes,
  Set<int> animatedGeoms,
  Set<int> animatedPaints,
});

typedef _StaticLeafMatch = ({
  IrNode leaf,
  Affine2D mat,
  List<IrNode> wrappers,
  double effIn,
  double effOut,
});

typedef _BakedLeaf = ({
  List<int> verbs,
  List<double> coords,
  (double, double, double, double) bounds,
});

typedef _StaticSubtreeEnv = ({
  IrDocument doc,
  int compIdx,
  Map<int, List<IrNode>> childMap,
  double minIn,
  double maxOut,
  Set<(int, int)> animatedNodes,
  Set<int> animatedGeoms,
  Set<int> animatedPaints,
  Set<int> animatedShaders,
  Set<int> animatedEffects,
  Set<int> animatedTextConfigs,
});

// ---------------------------------------------------------------------------
// Pass 9: Resource Deduplication (Content-Hash Interning)
// ---------------------------------------------------------------------------
const Set<DataBindTargetKind> _kShaderDataBindKinds = <DataBindTargetKind>{
  DataBindTargetKind.shaderGradStartX,
  DataBindTargetKind.shaderGradStartY,
  DataBindTargetKind.shaderGradEndX,
  DataBindTargetKind.shaderGradEndY,
  DataBindTargetKind.gradientStopColor,
  DataBindTargetKind.gradientStopPos,
};

const Set<DataBindTargetKind> _kEffectDataBindKinds = <DataBindTargetKind>{
  DataBindTargetKind.trimStart,
  DataBindTargetKind.trimEnd,
  DataBindTargetKind.trimOffset,
};

void _runResourceDeduplication(IrDocument doc) {
  // Deduplicate shaders BEFORE paints so identical paints referencing
  // deduplicated shaders collapse in the paint pass.
  _dedupeStaticShaders(doc);
  _dedupeStaticPaintsAndGeometries(doc);
  _dedupeStaticEffects(doc);
  _dedupeImages(doc);
  _dedupeFonts(doc);
  _dedupeAudioAssets(doc);
}

void _dedupeStaticShaders(IrDocument doc) {
  final Set<int> protected = _collectProtectedTargetIds(
    doc,
    TrackTargetKind.shader,
    _kShaderDataBindKinds,
  );
  final Map<int, int>? shaderMap = _dedupeResources<IrShader>(
    doc.shaders,
    (int i, IrShader _) => protected.contains(i),
    _shaderContentSignature,
  );
  if (shaderMap != null) _remapShaderIds(doc, shaderMap);
}

void _dedupeStaticPaintsAndGeometries(IrDocument doc) {
  final Set<int> animatedGeoms =
      _collectProtectedGeometries(doc, includeLayoutWidth: true);
  final Set<int> animatedPaints = _collectAnimatedPaints(doc);

  final Map<int, int>? paintMap = _dedupeResources<IrPaint>(
    doc.paints,
    (int i, IrPaint _) => animatedPaints.contains(i),
    _paintContentSignature,
  );
  if (paintMap != null) _remapPaintIds(doc, paintMap);

  final Map<int, int>? geomMap = _dedupeResources<IrGeometry>(
    doc.geometries,
    (int i, IrGeometry g) =>
        animatedGeoms.contains(i) ||
        g.kind == GeometryKind.morphPath ||
        g.kind == GeometryKind.uvMesh,
    _geometryContentSignature,
  );
  if (geomMap != null) _remapGeometryIds(doc, geomMap);
}

void _dedupeStaticEffects(IrDocument doc) {
  final Set<int> protected = _collectProtectedTargetIds(
    doc,
    TrackTargetKind.effect,
    _kEffectDataBindKinds,
  );
  final Map<int, int>? effectMap = _dedupeResources<IrEffect>(
    doc.effects,
    (int i, IrEffect _) => protected.contains(i),
    _effectContentSignature,
  );
  if (effectMap != null) {
    _remapEffectIds(doc, effectMap);
    _remapDataBindingsByKind(doc, _kEffectDataBindKinds, effectMap);
  }
}

void _dedupeImages(IrDocument doc) {
  final Map<int, int>? imageMap = _dedupeByBucket<IrImageAsset>(
    doc.images,
    _imageBucketKey,
    _imagesEqual,
  );
  if (imageMap != null) _remapImageIds(doc, imageMap);
}

void _dedupeFonts(IrDocument doc) {
  if (doc.fonts.length < 2) return;
  final Set<String> multiFaceNames = _findMultiFaceFontNames(doc.fonts);
  final List<String> origNames = <String>[
    for (final IrFontAsset f in doc.fonts) f.name,
  ];
  final Map<int, int>? fontMap = _dedupeByBucket<IrFontAsset>(
    doc.fonts,
    (IrFontAsset f) => '${f.bytes.length}|${_fnv1aBytes(f.bytes)}',
    (IrFontAsset canon, IrFontAsset cand) =>
        _bytesEqual(canon.bytes, cand.bytes) &&
        (canon.name == cand.name || !multiFaceNames.contains(cand.name)),
  );
  if (fontMap == null) return;
  final Map<String, String> familyRemap = <String, String>{};
  for (final MapEntry<int, int> entry in fontMap.entries) {
    final String oldName = origNames[entry.key];
    final String newName = doc.fonts[entry.value].name;
    if (oldName != newName) familyRemap[oldName] = newName;
  }
  if (familyRemap.isNotEmpty) _remapFontFamilies(doc, familyRemap);
}

void _dedupeAudioAssets(IrDocument doc) {
  final Map<int, int>? audioMap = _dedupeByBucket<IrAudioAsset>(
    doc.audioAssets,
    _audioBucketKey,
    _audioAssetsEqual,
  );
  if (audioMap != null) _remapAudioAssetIds(doc, audioMap);
}

Set<int> _collectProtectedTargetIds(
  IrDocument doc,
  TrackTargetKind trackKind,
  Set<DataBindTargetKind> dataBindKinds,
) =>
    <int>{
      ..._findAnimatedTargetIds(doc, trackKind),
      for (final IrDataBind db in doc.dataBindings)
        if (dataBindKinds.contains(db.targetKind)) db.targetId,
    };

Map<int, int>? _dedupeResources<T>(
  List<T> items,
  bool Function(int index, T item) isProtected,
  String Function(T item) signature,
) {
  final Map<String, int> sigToId = <String, int>{};
  final Map<int, int> idMap = <int, int>{};
  final List<T> unique = <T>[];
  for (int i = 0; i < items.length; i++) {
    final T item = items[i];
    if (isProtected(i, item)) {
      idMap[i] = unique.length;
      unique.add(item);
      continue;
    }
    final String sig = signature(item);
    final int? existing = sigToId[sig];
    if (existing != null) {
      idMap[i] = existing;
    } else {
      final int newId = unique.length;
      sigToId[sig] = newId;
      idMap[i] = newId;
      unique.add(item);
    }
  }
  if (unique.length >= items.length) return null;
  items
    ..clear()
    ..addAll(unique);
  return idMap;
}

Map<int, int>? _dedupeByBucket<T>(
  List<T> items,
  String Function(T item) bucketKey,
  bool Function(T a, T b) equals,
) {
  if (items.length < 2) return null;
  final Map<String, List<int>> buckets = <String, List<int>>{};
  final Map<int, int> idMap = <int, int>{};
  final List<T> unique = <T>[];
  for (int i = 0; i < items.length; i++) {
    final T item = items[i];
    final List<int> bucket =
        buckets.putIfAbsent(bucketKey(item), () => <int>[]);
    final int? matchId = _findMatchingBucketId(unique, bucket, item, equals);
    if (matchId != null) {
      idMap[i] = matchId;
    } else {
      final int newId = unique.length;
      bucket.add(newId);
      idMap[i] = newId;
      unique.add(item);
    }
  }
  if (unique.length >= items.length) return null;
  items
    ..clear()
    ..addAll(unique);
  return idMap;
}

int? _findMatchingBucketId<T>(
  List<T> unique,
  List<int> bucket,
  T item,
  bool Function(T a, T b) equals,
) {
  for (final int candidateId in bucket) {
    if (equals(unique[candidateId], item)) return candidateId;
  }
  return null;
}

Set<String> _findMultiFaceFontNames(List<IrFontAsset> fonts) {
  final Map<String, IrFontAsset> firstByName = <String, IrFontAsset>{};
  final Set<String> multiFace = <String>{};
  for (final IrFontAsset f in fonts) {
    final IrFontAsset? prev = firstByName[f.name];
    if (prev == null) {
      firstByName[f.name] = f;
    } else if (!_bytesEqual(prev.bytes, f.bytes)) {
      multiFace.add(f.name);
    }
  }
  return multiFace;
}

void _remapFontFamilies(IrDocument doc, Map<String, String> remap) {
  for (final IrTextConfig tc in doc.textConfigs) {
    if (tc.fontFamily != null) {
      tc.fontFamily = remap[tc.fontFamily!] ?? tc.fontFamily;
    }
    for (final IrTextRun run in tc.runs) {
      if (run.fontFamily != null) {
        run.fontFamily = remap[run.fontFamily!] ?? run.fontFamily;
      }
    }
  }
}

void _remapAudioAssetIds(IrDocument doc, Map<int, int> map) {
  for (final IrAudioCue cue in doc.audioCues) {
    final int? mapped = map[cue.assetId];
    if (mapped != null) cue.assetId = mapped;
  }
}

String _imageBucketKey(IrImageAsset img) =>
    '${img.format.index}|${img.width}|${img.height}|'
    '${img.name ?? ''}|${img.bytes.length}|${_fnv1aBytes(img.bytes)}';

bool _imagesEqual(IrImageAsset a, IrImageAsset b) =>
    a.format == b.format &&
    a.width == b.width &&
    a.height == b.height &&
    (a.name ?? '') == (b.name ?? '') &&
    _bytesEqual(a.bytes, b.bytes);

String _audioBucketKey(IrAudioAsset a) {
  final List<int>? bytes = a.bytes;
  final String payload =
      bytes == null ? 'ext' : '${bytes.length}|${_fnv1aBytes(bytes)}';
  return '${a.format.index}|${a.durationMs}|${a.name ?? ''}|$payload';
}

bool _audioAssetsEqual(IrAudioAsset a, IrAudioAsset b) =>
    a.format == b.format &&
    a.durationMs == b.durationMs &&
    (a.name ?? '') == (b.name ?? '') &&
    _nullableBytesEqual(a.bytes, b.bytes);

int _fnv1aBytes(List<int> bytes) {
  int hash = 0x811c9dc5;
  for (int i = 0; i < bytes.length; i++) {
    hash ^= bytes[i];
    hash = (hash +
            (hash << 1) +
            (hash << 4) +
            (hash << 7) +
            (hash << 8) +
            (hash << 24)) &
        0xFFFFFFFF;
  }
  return hash;
}

bool _bytesEqual(List<int> a, List<int> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _nullableBytesEqual(List<int>? a, List<int>? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return false;
  return _bytesEqual(a, b);
}

String _fmtDouble(double v, [int digits = 4]) =>
    v.isFinite ? (v == 0.0 ? 0.0 : v).toStringAsFixed(digits) : '$v';

String _fmtNullableDouble(double? v, [int digits = 4]) =>
    v == null ? 'n' : _fmtDouble(v, digits);

String _fmtDoubleList(List<double> values, [int digits = 4]) =>
    values.map((double v) => _fmtDouble(v, digits)).join(',');

String _shaderContentSignature(IrShader s) =>
    '${s.kind.index}|${s.tileMode.index}|'
    '${_fmtDouble(s.startX)}|${_fmtDouble(s.startY)}|'
    '${_fmtDouble(s.endX)}|${_fmtDouble(s.endY)}|'
    '${_fmtDouble(s.radius)}|${_fmtNullableDouble(s.focalX)}|'
    '${_fmtNullableDouble(s.focalY)}|${_fmtDouble(s.focalRadius)}|'
    '${s.colors.join(',')}|${_fmtDoubleList(s.stops)}|'
    '${s.transform == null ? 'n' : _fmtDoubleList(s.transform!, 6)}|'
    '${s.customShaderName == null ? 'n' : '${s.customShaderName!.length}:${s.customShaderName}'}|'
    '${_fmtDoubleList(s.customUniforms)}';

String _effectContentSignature(IrEffect e) =>
    '${e.kind.index}|${_fmtDoubleList(e.params, 5)}|${e.intParams.join(',')}';

String _paintContentSignature(IrPaint p) =>
    '${p.style.index}|${p.color}|${p.opacity.toStringAsFixed(4)}|'
    '${p.blendMode.index}|${p.shaderId}|${p.strokeWidth.toStringAsFixed(3)}|'
    '${p.strokeCap.index}|${p.strokeJoin.index}|${p.miterLimit.toStringAsFixed(2)}|'
    '${p.dashArray?.join(',')}|${p.dashOffset.toStringAsFixed(3)}';

String _geometryContentSignature(IrGeometry g) =>
    '${g.kind.index}|${g.fillRule.index}|${g.verbs.join(',')}|'
    '${g.coordinates.map((double v) => v.toStringAsFixed(3)).join(',')}|'
    '${g.params.map((double v) => v.toStringAsFixed(3)).join(',')}';

// ---------------------------------------------------------------------------
// Pass 9b: VANIM Static Same-Paint Sibling Path Coalescing
// ---------------------------------------------------------------------------
int _runStaticSiblingCoalescing(IrDocument doc) {
  int coalesced = 0;
  final Set<(int, int)> blockedNodes = <(int, int)>{
    ..._findAnimatedNodes(doc),
    ..._findListenerNodes(doc),
    ..._collectSkinnedNodes(
      doc,
      includeTendons: true,
      includeFollowAndFlex: false,
    ),
  };
  final Set<int> animatedGeoms =
      _collectProtectedGeometries(doc, includeLayoutWidth: true);
  final Set<int> animatedPaints = _collectAnimatedPaints(doc);

  for (int ci = 0; ci < doc.compositions.length; ci++) {
    final IrComposition comp = doc.compositions[ci];
    final Map<int, IrNode> byId = <int, IrNode>{
      for (final IrNode n in comp.nodes) n.id: n,
    };
    final Map<int, List<IrNode>> children = _buildChildMap(comp);
    final _CoalesceEnv env = (
      doc: doc,
      compIdx: ci,
      children: children,
      blockedNodes: blockedNodes,
      animatedGeoms: animatedGeoms,
      animatedPaints: animatedPaints,
    );
    for (final MapEntry<int, List<IrNode>> entry in children.entries) {
      if (entry.key >= 0 && byId[entry.key]?.kind == NodeKind.solo) continue;
      if (entry.value.length < 2) continue;
      coalesced += _coalesceSiblingList(entry.value, env);
    }
  }
  return coalesced;
}

int _coalesceSiblingList(List<IrNode> siblings, _CoalesceEnv env) {
  int coalesced = 0;
  int i = 0;
  while (i < siblings.length) {
    final _StaticLeafMatch? first = _resolveStaticLeaf(siblings[i], env);
    final _BakedLeaf? firstBaked = first == null
        ? null
        : _bakeLeafInParent(env.doc, first.leaf, first.mat);
    if (first == null || firstBaked == null) {
      i++;
      continue;
    }
    final ({int nextIndex, int mergedCount}) res =
        _mergeCoalesceRun(siblings, i, (match: first, baked: firstBaked), env);
    coalesced += res.mergedCount;
    i = res.nextIndex;
  }
  return coalesced;
}

({int nextIndex, int mergedCount}) _mergeCoalesceRun(
  List<IrNode> siblings,
  int startIdx,
  ({_StaticLeafMatch match, _BakedLeaf baked}) first,
  _CoalesceEnv env,
) {
  final int pid = first.match.leaf.paintIds.first;
  final PathFillRule rule =
      env.doc.geometries[first.match.leaf.geometryIds.first].fillRule;
  final List<(IrNode, List<IrNode>)> run = <(IrNode, List<IrNode>)>[
    (first.match.leaf, first.match.wrappers),
  ];
  final List<int> mergedVerbs = List<int>.of(first.baked.verbs);
  final List<double> mergedCoords = List<double>.of(first.baked.coords);
  final List<(double, double, double, double)> boxes =
      <(double, double, double, double)>[first.baked.bounds];

  int j = startIdx + 1;
  while (j < siblings.length) {
    final _StaticLeafMatch? cand = _resolveStaticLeaf(siblings[j], env);
    if (cand == null ||
        cand.leaf.paintIds.first != pid ||
        env.doc.geometries[cand.leaf.geometryIds.first].fillRule != rule ||
        !_framesMatch(cand.effIn, first.match.effIn) ||
        !_framesMatch(cand.effOut, first.match.effOut)) {
      break;
    }
    final _BakedLeaf? candBaked =
        _bakeLeafInParent(env.doc, cand.leaf, cand.mat);
    if (candBaked == null) break;
    final (double, double, double, double) cb = candBaked.bounds;
    final bool overlaps = boxes.any(
      ((double, double, double, double) a) =>
          a.$1 < cb.$3 && a.$3 > cb.$1 && a.$2 < cb.$4 && a.$4 > cb.$2,
    );
    if (overlaps) break;
    run.add((cand.leaf, cand.wrappers));
    mergedVerbs.addAll(candBaked.verbs);
    mergedCoords.addAll(candBaked.coords);
    boxes.add(candBaked.bounds);
    j++;
  }
  if (run.length < 2) return (nextIndex: j, mergedCount: 0);

  _commitCoalescedRun(
    env.doc,
    first.match,
    run,
    IrGeometry(
      kind: GeometryKind.staticPath,
      fillRule: rule,
      verbs: mergedVerbs,
      coordinates: mergedCoords,
    ),
  );
  return (nextIndex: j, mergedCount: run.length - 1);
}

void _commitCoalescedRun(
  IrDocument doc,
  _StaticLeafMatch first,
  List<(IrNode, List<IrNode>)> run,
  IrGeometry mergedGeom,
) {
  final int newGid = doc.geometries.length;
  doc.geometries.add(mergedGeom);
  first.leaf.geometryIds
    ..clear()
    ..add(newGid);
  first.leaf.transform = IrTransform();
  first.leaf.inFrame = first.effIn;
  first.leaf.outFrame = first.effOut;
  for (final IrNode w in first.wrappers) {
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
  }
}

_StaticLeafMatch? _resolveStaticLeaf(IrNode root, _CoalesceEnv env) {
  IrNode cur = root;
  Affine2D acc = Affine2D.identity;
  double effIn = double.negativeInfinity;
  double effOut = double.infinity;
  final List<IrNode> wrappers = <IrNode>[];
  while (true) {
    if (!_isStaticCoalesceNodeStep(cur, env)) return null;
    if (cur.inFrame > effIn) effIn = cur.inFrame;
    if (cur.outFrame < effOut) effOut = cur.outFrame;
    if (!cur.transform.isIdentity) {
      acc = acc.multiply(Affine2D.fromTransform(cur.transform));
    }
    final List<IrNode> kids = env.children[cur.id] ?? const <IrNode>[];
    if (cur.kind == NodeKind.group && kids.length == 1) {
      wrappers.add(cur);
      cur = kids.first;
      continue;
    }
    if (cur.kind != NodeKind.shape ||
        kids.isNotEmpty ||
        !_isCoalesceLeafResourcesValid(cur, acc, env)) {
      return null;
    }
    return (
      leaf: cur,
      mat: acc,
      wrappers: wrappers,
      effIn: effIn,
      effOut: effOut,
    );
  }
}

bool _isStaticCoalesceNodeStep(IrNode cur, _CoalesceEnv env) =>
    cur.visible &&
    !env.blockedNodes.contains((env.compIdx, cur.id)) &&
    cur.masks.isEmpty &&
    cur.effectIds.isEmpty &&
    cur.matteMode == MatteMode.none &&
    !cur.isMatteSource &&
    cur.blendMode == CodecBlendMode.srcOver &&
    cur.skinBinding == null &&
    cur.motionPathGeometryId == null &&
    (cur.opacity - 1.0).abs() <= 1e-4;

bool _isCoalesceLeafResourcesValid(IrNode cur, Affine2D acc, _CoalesceEnv env) {
  if (cur.paintIds.length != 1 || cur.geometryIds.length != 1) return false;
  final int pid = cur.paintIds.first;
  final int gid = cur.geometryIds.first;
  if (pid >= env.doc.paints.length ||
      gid >= env.doc.geometries.length ||
      env.animatedPaints.contains(pid) ||
      env.animatedGeoms.contains(gid)) {
    return false;
  }
  final IrPaint p = env.doc.paints[pid];
  if (p.shaderId != null) return false;
  if (p.style == CodecPaintStyle.stroke && !_isUnitOrthonormal(acc)) {
    return false;
  }
  final IrGeometry geom = env.doc.geometries[gid];
  if (geom.kind == GeometryKind.morphPath || geom.kind == GeometryKind.uvMesh) {
    return false;
  }
  if ((geom.kind == GeometryKind.rect || geom.kind == GeometryKind.ellipse) &&
      (geom.params.length < 4 ||
          geom.params[2] <= 0.0 ||
          geom.params[3] <= 0.0)) {
    return false;
  }
  return true;
}

bool _isUnitOrthonormal(Affine2D acc) {
  final double sx = math.sqrt(acc.a * acc.a + acc.b * acc.b);
  final double sy = math.sqrt(acc.c * acc.c + acc.d * acc.d);
  final double dot = acc.a * acc.c + acc.b * acc.d;
  return (sx - 1.0).abs() <= 1e-3 &&
      (sy - 1.0).abs() <= 1e-3 &&
      dot.abs() <= 1e-3;
}

_BakedLeaf? _bakeLeafInParent(IrDocument doc, IrNode leaf, Affine2D mat) {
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
  final double pad =
      p.style == CodecPaintStyle.stroke ? p.strokeWidth * 0.6 + 1.0 : 0.5;
  return (
    verbs: pathG.verbs,
    coords: pathG.coordinates,
    bounds: (minX - pad, minY - pad, maxX + pad, maxY + pad),
  );
}

bool _framesMatch(double a, double b) =>
    (a.isInfinite && b.isInfinite && a.sign == b.sign) || (a - b).abs() <= 1e-4;

// ---------------------------------------------------------------------------
// Pass 10: Static Subtree Analysis
// ---------------------------------------------------------------------------
int _runStaticSubtreeAnalysis(IrDocument doc) {
  final Set<(int, int)> animatedNodes = <(int, int)>{
    ..._findAnimatedNodes(doc),
    ..._findListenerNodes(doc),
  };
  final Set<int> animatedGeoms =
      _collectProtectedGeometries(doc, includeLayoutWidth: true);
  final Set<int> animatedPaints = _collectAnimatedPaints(doc);
  final Set<int> animatedShaders = <int>{
    ..._findAnimatedTargetIds(doc, TrackTargetKind.shader),
    for (final IrDataBind db in doc.dataBindings)
      if (db.targetKind == DataBindTargetKind.shaderGradStartY) db.targetId,
  };
  final Set<int> animatedEffects =
      _findAnimatedTargetIds(doc, TrackTargetKind.effect);
  final Set<int> animatedTextConfigs = _collectAnimatedTextConfigs(doc);
  final ({double minIn, double maxOut}) frameSpan = _docFrameSpan(doc);

  int taggedCount = 0;
  for (int ci = 0; ci < doc.compositions.length; ci++) {
    final IrComposition comp = doc.compositions[ci];
    final _StaticSubtreeEnv env = (
      doc: doc,
      compIdx: ci,
      childMap: _buildChildMap(comp),
      minIn: frameSpan.minIn,
      maxOut: frameSpan.maxOut,
      animatedNodes: animatedNodes,
      animatedGeoms: animatedGeoms,
      animatedPaints: animatedPaints,
      animatedShaders: animatedShaders,
      animatedEffects: animatedEffects,
      animatedTextConfigs: animatedTextConfigs,
    );
    taggedCount += _tagCompStaticSubtrees(comp, env);
  }
  return taggedCount;
}

Set<int> _collectAnimatedTextConfigs(IrDocument doc) => <int>{
      for (final IrDataBind db in doc.dataBindings)
        if (db.targetKind == DataBindTargetKind.textRun) db.targetId,
      for (final IrAnimation anim in doc.animations)
        for (final IrTrack t in anim.tracks)
          if (t.targetKind == TrackTargetKind.textRun) t.targetId >> 6,
    };

int _tagCompStaticSubtrees(IrComposition comp, _StaticSubtreeEnv env) {
  final Map<int, bool> memo = <int, bool>{};
  int taggedCount = 0;
  for (final IrNode n in comp.nodes) {
    final bool isStatic = _isNodeSubtreeStatic(n, env, memo);
    final bool parentAlsoStatic = n.parentId >= 0 &&
        n.parentId < comp.nodes.length &&
        _isNodeSubtreeStatic(comp.nodes[n.parentId], env, memo);
    bool worthCaching = false;
    if (isStatic && !parentAlsoStatic && n.kind == NodeKind.group) {
      // Cost-gate ui.Picture caching: only cache static group subtrees with
      // multiple shapes or complex geometry.
      final (int shapes, int verbs) =
          _computeSubtreeComplexity(env.doc, env.childMap, n);
      worthCaching = shapes >= 2 || verbs >= 12;
    }
    n.isStaticSubtree = worthCaching;
    if (n.isStaticSubtree) taggedCount++;
  }
  return taggedCount;
}

bool _isNodeSubtreeStatic(
  IrNode n,
  _StaticSubtreeEnv env,
  Map<int, bool> memo,
) {
  final bool? cached = memo[n.id];
  if (cached != null) return cached;

  bool staticOk =
      _isNodeOwnPropertiesStatic(n, env) && _areNodeResourcesStatic(n, env);
  if (staticOk) {
    for (final IrNode child in env.childMap[n.id] ?? const <IrNode>[]) {
      if (!_isNodeSubtreeStatic(child, env, memo)) {
        staticOk = false;
        break;
      }
    }
  }
  memo[n.id] = staticOk;
  return staticOk;
}

bool _isNodeOwnPropertiesStatic(IrNode n, _StaticSubtreeEnv env) {
  if (env.animatedNodes.contains((env.compIdx, n.id)) ||
      n.inFrame > env.minIn ||
      n.outFrame < env.maxOut ||
      n.kind == NodeKind.bone ||
      n.kind == NodeKind.precomp ||
      n.kind == NodeKind.solo ||
      n.skinBinding != null ||
      n.matteMode != MatteMode.none ||
      n.masks.isNotEmpty) {
    return false;
  }
  if (n.kind == NodeKind.text &&
      (env.doc.fonts.isNotEmpty ||
          (n.textConfigId != null &&
              env.animatedTextConfigs.contains(n.textConfigId)))) {
    return false;
  }
  return true;
}

bool _areNodeResourcesStatic(IrNode n, _StaticSubtreeEnv env) {
  for (final int gid in n.geometryIds) {
    if (env.animatedGeoms.contains(gid) ||
        env.doc.geometries[gid].kind == GeometryKind.morphPath) {
      return false;
    }
  }
  for (final int pid in n.paintIds) {
    if (env.animatedPaints.contains(pid)) return false;
    final int? sid = env.doc.paints[pid].shaderId;
    if (sid != null && env.animatedShaders.contains(sid)) return false;
  }
  for (final int fxId in n.effectIds) {
    if (env.animatedEffects.contains(fxId)) return false;
  }
  return true;
}

(int shapes, int verbs) _computeSubtreeComplexity(
  IrDocument doc,
  Map<int, List<IrNode>> childMap,
  IrNode n,
) {
  int s = n.kind == NodeKind.shape ? 1 : 0;
  int v = 0;
  for (final int gid in n.geometryIds) {
    if (gid < doc.geometries.length) {
      v += _geometryVerbEstimate(doc.geometries[gid]);
    }
  }
  for (final IrNode child in childMap[n.id] ?? const <IrNode>[]) {
    final (int cs, int cv) = _computeSubtreeComplexity(doc, childMap, child);
    s += cs;
    v += cv;
  }
  return (s, v);
}

int _geometryVerbEstimate(IrGeometry g) => switch (g.kind) {
      GeometryKind.staticPath => g.verbs.length,
      GeometryKind.polystar => g.params.length >= 2
          ? ((g.params[0] > 0.5 ? 2 : 1) * g.params[1].round().clamp(3, 128) +
              1)
          : 10,
      _ => 8,
    };
