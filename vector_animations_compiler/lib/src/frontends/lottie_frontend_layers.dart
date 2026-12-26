// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'lottie_frontend.dart';

typedef _LayerCompileTables = ({
  List<Map<String, Object?>> layers,
  Map<int, Map<String, Object?>> layerByInd,
  Set<int> matteSourceRawIndices,
  Map<int, int> rootNodeIdByRawIndex,
});

typedef _Matte3Spec = ({
  int matteLayerInd,
  int channel,
  bool invert,
});

// ---------------------------------------------------------------------------
// Root compilation (fonts, glyphs, assets, precomps, layers, markers)
// ---------------------------------------------------------------------------

_CompiledRootInfo _compileRootIntoDocument(
  IrDocument doc,
  Map<String, Object?> effectiveRoot, {
  String? animationNameOverride,
  double speed = 1.0,
  AnimationLoopMode loopMode = AnimationLoopMode.loop,
  Map<String, Uint8List>? archiveImages,
  Map<String, Uint8List>? archiveFonts,
  Map<String, Uint8List>? archiveAudio,
  bool includeAudio = true,
}) {
  final double w = _num(effectiveRoot['w'], 512.0);
  final double h = _num(effectiveRoot['h'], 512.0);
  final double fps = _num(effectiveRoot['fr'], 60.0);
  final double ip = _num(effectiveRoot['ip'], 0.0);
  final double op = _num(effectiveRoot['op'], 60.0);

  final int rootCompIdx = doc.compositions.length;
  doc.compositions.add(
    IrComposition(
      name: animationNameOverride ?? (effectiveRoot['nm'] as String?) ?? 'root',
      width: w,
      height: h,
    ),
  );

  final int mainAnimIdx = doc.animations.length;
  final IrAnimation mainAnim = IrAnimation(
    name: animationNameOverride ?? (effectiveRoot['nm'] as String?) ?? 'main',
    compositionIndex: rootCompIdx,
    fps: fps,
    inPoint: ip,
    outPoint: op,
    loopMode: loopMode,
    speed: speed,
  );
  doc.animations.add(mainAnim);

  final _LottieContext ctx = _LottieContext(
    doc: doc,
    anim: mainAnim,
    rootCompIdx: rootCompIdx,
    mainAnimIdx: mainAnimIdx,
    includeAudio: includeAudio,
  );
  _indexRootFonts(doc, effectiveRoot, archiveFonts, ctx);
  _indexRootGlyphs(effectiveRoot, ctx);
  final List<(int, Map<String, Object?>)> precompDefs = _indexRootAssets(
    doc,
    effectiveRoot,
    archiveImages,
    archiveAudio,
    ctx,
  );

  for (final (int compIdx, Map<String, Object?> def) in precompDefs) {
    _compileLayers(_list(def['layers']), compIdx, ctx);
  }
  _compileLayers(_list(effectiveRoot['layers']), rootCompIdx, ctx);

  final Map<String, int> markerAnimIndices = _compileRootMarkers(
    doc,
    effectiveRoot,
    mainAnim,
  );
  return (
    compIndex: rootCompIdx,
    animIndex: mainAnimIdx,
    markerAnimIndices: markerAnimIndices,
  );
}

void _indexRootFonts(
  IrDocument doc,
  Map<String, Object?> effectiveRoot,
  Map<String, Uint8List>? archiveFonts,
  _LottieContext ctx,
) {
  final Map<String, (String normPath, Uint8List bytes)> fontLookup =
      _buildArchiveFontLookup(archiveFonts);
  final Set<String> registeredFontNames = <String>{
    for (final IrFontAsset existing in doc.fonts) existing.name,
  };
  final Set<String> consumedArchiveFonts = <String>{};

  final Map<String, Object?>? fontsMap = _asMapOrNull(effectiveRoot['fonts']);
  for (final Object? rawFont in _list(fontsMap?['list'])) {
    if (rawFont is! Map<String, Object?>) continue;
    _registerFontListEntry(
      doc,
      rawFont,
      fontLookup,
      registeredFontNames,
      consumedArchiveFonts,
      ctx,
    );
  }
  // Register any remaining embedded archive font files (`f/*.ttf`, `f/*.otf`)
  // not explicitly referenced in `fonts.list`.
  if (archiveFonts == null || archiveFonts.isEmpty) return;
  for (final MapEntry<String, Uint8List> e in archiveFonts.entries) {
    final String norm = _normArchivePath(e.key);
    if (consumedArchiveFonts.contains(norm)) continue;
    final String stem = _archiveFileStem(norm);
    if (stem.isNotEmpty && registeredFontNames.add(stem)) {
      doc.fonts.add(IrFontAsset(name: stem, bytes: e.value));
    }
  }
}

String _archiveFileStem(String normPath) {
  final int slash = normPath.lastIndexOf('/');
  final String base = slash >= 0 ? normPath.substring(slash + 1) : normPath;
  final int dot = base.lastIndexOf('.');
  return dot > 0 ? base.substring(0, dot) : base;
}

Map<String, (String normPath, Uint8List bytes)> _buildArchiveFontLookup(
  Map<String, Uint8List>? archiveFonts,
) {
  final Map<String, (String, Uint8List)> fontLookup =
      <String, (String, Uint8List)>{};
  if (archiveFonts == null || archiveFonts.isEmpty) return fontLookup;
  for (final MapEntry<String, Uint8List> e in archiveFonts.entries) {
    final String norm = _normArchivePath(e.key);
    final int slash = norm.lastIndexOf('/');
    final String base = slash >= 0 ? norm.substring(slash + 1) : norm;
    final String stem = _archiveFileStem(norm);
    final (String, Uint8List) rec = (norm, e.value);
    fontLookup[norm.toLowerCase()] = rec;
    fontLookup.putIfAbsent(base.toLowerCase(), () => rec);
    fontLookup.putIfAbsent(stem.toLowerCase(), () => rec);
  }
  return fontLookup;
}

void _registerFontListEntry(
  IrDocument doc,
  Map<String, Object?> rawFont,
  Map<String, (String normPath, Uint8List bytes)> fontLookup,
  Set<String> registeredFontNames,
  Set<String> consumedArchiveFonts,
  _LottieContext ctx,
) {
  final String fName = (rawFont['fName'] as String?) ?? '';
  final String fFamily = (rawFont['fFamily'] as String?) ?? fName;
  final String fStyle = (rawFont['fStyle'] as String?) ?? 'Regular';
  final String fPath = (rawFont['fPath'] as String?) ?? '';
  if (fName.isNotEmpty) ctx.fontInfoByName[fName] = (fFamily, fStyle);

  final String regName = fFamily.isNotEmpty ? fFamily : fName;
  if (regName.isEmpty) return;

  Uint8List? fontBytes = fPath.isNotEmpty ? _decodeDataUri(fPath) : null;
  if (fontBytes == null && fontLookup.isNotEmpty) {
    final (String, Uint8List)? hit =
        _lookupArchiveFont(fontLookup, fPath, fName, fFamily);
    if (hit != null) {
      fontBytes = hit.$2;
      consumedArchiveFonts.add(hit.$1);
    }
  }
  if (fontBytes != null && registeredFontNames.add(regName)) {
    doc.fonts.add(IrFontAsset(name: regName, bytes: fontBytes));
  }
}

(String, Uint8List)? _lookupArchiveFont(
  Map<String, (String, Uint8List)> fontLookup,
  String fPath,
  String fName,
  String fFamily,
) {
  final List<String> candidates = <String>[
    if (fPath.isNotEmpty) ...<String>[
      _normArchivePath(fPath).toLowerCase(),
      _normArchivePath(fPath).split('/').last.toLowerCase(),
    ],
    for (final String token in <String>[fName, fFamily])
      if (token.isNotEmpty) ...<String>[
        token.toLowerCase(),
        '${token.toLowerCase()}.ttf',
        '${token.toLowerCase()}.otf',
      ],
  ];
  for (final String key in candidates) {
    final (String, Uint8List)? hit = fontLookup[key];
    if (hit != null) return hit;
  }
  return null;
}

void _indexRootGlyphs(Map<String, Object?> effectiveRoot, _LottieContext ctx) {
  for (final Object? rawChar in _list(effectiveRoot['chars'])) {
    if (rawChar is! Map<String, Object?>) continue;
    final String ch = (rawChar['ch'] as String?) ?? '';
    if (ch.isEmpty) continue;
    final String fFamily = (rawChar['fFamily'] as String?) ?? '';
    final String style = (rawChar['style'] as String?) ?? '';
    final Map<String, Object?>? dataMap = _asMapOrNull(rawChar['data']);
    final _LottieGlyph glyph = _LottieGlyph(
      width: _num(rawChar['w'], 50.0),
      shapes: _list(dataMap?['shapes']),
    );
    ctx.glyphs[(fFamily, style, ch)] = glyph;
    ctx.glyphsByChar.putIfAbsent(ch, () => glyph);
  }
}

List<(int, Map<String, Object?>)> _indexRootAssets(
  IrDocument doc,
  Map<String, Object?> effectiveRoot,
  Map<String, Uint8List>? archiveImages,
  Map<String, Uint8List>? archiveAudio,
  _LottieContext ctx,
) {
  final double w = _num(effectiveRoot['w'], 512.0);
  final double h = _num(effectiveRoot['h'], 512.0);
  final Set<String> audioRefIds = _collectLottieAudioRefIds(effectiveRoot);
  final List<(int, Map<String, Object?>)> precompDefs =
      <(int, Map<String, Object?>)>[];
  for (final Object? raw in _list(effectiveRoot['assets'])) {
    if (raw is! Map<String, Object?>) continue;
    final String id = (raw['id'] ?? '').toString();
    if (raw['layers'] is List<Object?>) {
      final int compIdx = doc.compositions.length;
      doc.compositions.add(
        IrComposition(
          name: (raw['nm'] as String?) ?? id,
          width: _num(raw['w'], w),
          height: _num(raw['h'], h),
        ),
      );
      ctx.precompIndexById[id] = compIdx;
      ctx.precompDefById[id] = raw;
      precompDefs.add((compIdx, raw));
    } else if (raw['p'] is String) {
      if (_isLottieAudioAsset(id, raw, audioRefIds)) {
        if (ctx.includeAudio) {
          _registerLottieAudioAsset(doc, id, raw, archiveAudio, ctx);
        }
      } else {
        _registerImageAsset(doc, id, raw, archiveImages, ctx);
      }
    }
  }
  return precompDefs;
}

Set<String> _collectLottieAudioRefIds(Map<String, Object?> root) {
  final Set<String> refs = <String>{};
  _collectAudioRefIdsFromLayers(_list(root['layers']), refs);
  for (final Object? rawAsset in _list(root['assets'])) {
    if (rawAsset is Map<String, Object?> &&
        rawAsset['layers'] is List<Object?>) {
      _collectAudioRefIdsFromLayers(_list(rawAsset['layers']), refs);
    }
  }
  return refs;
}

void _collectAudioRefIdsFromLayers(
  List<Object?> rawLayers,
  Set<String> refs,
) {
  for (final Object? raw in rawLayers) {
    if (raw is! Map<String, Object?> || _int(raw['ty'], -1) != 6) continue;
    final String refId = (raw['refId'] ?? '').toString();
    if (refId.isNotEmpty) refs.add(refId);
  }
}

bool _isLottieAudioAsset(
  String id,
  Map<String, Object?> raw,
  Set<String> audioRefIds,
) {
  if (audioRefIds.contains(id)) return true;
  final String p = (raw['p'] as String? ?? '').toLowerCase();
  if (p.startsWith('data:audio/')) return true;
  final String u = _normArchivePath((raw['u'] as String?) ?? '').toLowerCase();
  if (u == 'u/' || u == 'u' || u.startsWith('audio/')) return true;
  return _isArchiveAudioPath(p);
}

void _registerLottieAudioAsset(
  IrDocument doc,
  String id,
  Map<String, Object?> raw,
  Map<String, Uint8List>? archiveAudio,
  _LottieContext ctx,
) {
  final String p = raw['p']! as String;
  final String u = (raw['u'] as String?) ?? '';
  Uint8List? bytes = _decodeDataUri(p);
  if (bytes == null && archiveAudio != null && archiveAudio.isNotEmpty) {
    final String normP = _normArchivePath(p);
    final String joined = _normArchivePath('$u$p');
    final int slash = normP.lastIndexOf('/');
    final String baseP = slash >= 0 ? normP.substring(slash + 1) : normP;
    bytes = archiveAudio[joined] ??
        archiveAudio[normP] ??
        archiveAudio['u/$baseP'] ??
        archiveAudio['audio/$baseP'] ??
        archiveAudio[baseP];
  }
  final Uint8List? payload = (bytes != null && bytes.isNotEmpty) ? bytes : null;
  final CodecAudioFormat fmt = probeAudioFormat(
    payload ?? Uint8List(0),
    nameHint: p,
  );
  ctx.audioIdByAssetId[id] = doc.audioAssets.length;
  doc.audioAssets.add(
    IrAudioAsset(
      format: fmt,
      bytes: payload,
      name: id.isNotEmpty ? id : p,
    ),
  );
}

void _registerImageAsset(
  IrDocument doc,
  String id,
  Map<String, Object?> raw,
  Map<String, Uint8List>? archiveImages,
  _LottieContext ctx,
) {
  final String p = raw['p']! as String;
  final String u = (raw['u'] as String?) ?? '';
  Uint8List? bytes = _decodeDataUri(p);
  if (bytes == null && archiveImages != null && archiveImages.isNotEmpty) {
    final String normP = _normArchivePath(p);
    final String joined = _normArchivePath('$u$p');
    final int slash = normP.lastIndexOf('/');
    final String baseP = slash >= 0 ? normP.substring(slash + 1) : normP;
    bytes = archiveImages[joined] ??
        archiveImages[normP] ??
        archiveImages['i/$baseP'] ??
        archiveImages['images/$baseP'] ??
        archiveImages[baseP];
  }
  if (bytes == null) return;

  final String lowerP = p.toLowerCase();
  final CodecImageFormat hintFallback =
      (lowerP.endsWith('.jpg') || lowerP.endsWith('.jpeg'))
          ? CodecImageFormat.jpeg
          : (lowerP.endsWith('.webp')
              ? CodecImageFormat.webp
              : CodecImageFormat.png);
  final (CodecImageFormat fmt, int probedW, int probedH) = inspectEncodedImage(
    bytes,
    fallbackFormat: hintFallback,
    fallbackWidth: 64,
    fallbackHeight: 64,
  );
  final double rawW = _num(raw['w'], 0.0);
  final double rawH = _num(raw['h'], 0.0);
  ctx.imageIdByAssetId[id] = doc.images.length;
  doc.images.add(
    IrImageAsset(
      format: fmt,
      width: rawW > 0.0 ? rawW.round() : probedW,
      height: rawH > 0.0 ? rawH.round() : probedH,
      bytes: bytes,
      name: id,
    ),
  );
}

Map<String, int> _compileRootMarkers(
  IrDocument doc,
  Map<String, Object?> effectiveRoot,
  IrAnimation mainAnim,
) {
  // Lower Lottie `root['markers']` (`[{cm: "intro", tm: 0, dr: 30}, ...]`)
  // into named `IrAnimation` sub-clips clamped to `[ip, op]`.
  final Map<String, int> markerAnimIndices = <String, int>{};
  final double rangeLo = math.min(mainAnim.inPoint, mainAnim.outPoint);
  final double rangeHi = math.max(mainAnim.inPoint, mainAnim.outPoint);
  for (final Object? rawMarker in _list(effectiveRoot['markers'])) {
    if (rawMarker is! Map<String, Object?>) continue;
    final String cm =
        ((rawMarker['cm'] ?? rawMarker['name']) ?? '').toString().trim();
    if (cm.isEmpty) continue;
    final double tm = _num(rawMarker['tm'], rangeLo);
    final double dr = math.max(0.0, _num(rawMarker['dr'], 0.0));
    final double mIn = tm.clamp(rangeLo, rangeHi);
    final double mOut = (tm + dr).clamp(mIn, rangeHi);
    final int markerIdx = doc.animations.length;
    doc.animations.add(
      IrAnimation(
        name: cm,
        compositionIndex: mainAnim.compositionIndex,
        fps: mainAnim.fps,
        inPoint: mIn,
        outPoint: mOut,
        loopMode: mainAnim.loopMode,
        speed: mainAnim.speed,
        tracks: _sliceTracksForMarkerRange(mainAnim.tracks, mIn, mOut),
      ),
    );
    markerAnimIndices[cm] = markerIdx;
  }
  return markerAnimIndices;
}

// ---------------------------------------------------------------------------
// Layer compilation, parenting, masks & track mattes
// ---------------------------------------------------------------------------

_Matte3Spec? _findMatte3Effect(Map<String, Object?> layer) {
  for (final Object? rawEf in _list(layer['ef'])) {
    if (rawEf is! Map<String, Object?> ||
        _int(rawEf['ty'], -1) != 23 ||
        _int(rawEf['en'], 1) == 0) {
      continue;
    }
    final List<Object?> vals = _list(rawEf['ef']);
    if (vals.isEmpty || vals[0] is! Map<String, Object?>) continue;
    final int matteLayerInd =
        _staticScalar((vals[0]! as Map<String, Object?>)['v'], -1).round();
    final int channel = vals.length > 1 && vals[1] is Map<String, Object?>
        ? _staticScalar((vals[1]! as Map<String, Object?>)['v'], 4).round()
        : 4; // 4 = alpha, 5 = luminance
    final bool invert = vals.length > 2 && vals[2] is Map<String, Object?>
        ? _staticScalar((vals[2]! as Map<String, Object?>)['v'], 0).round() != 0
        : false;
    return (matteLayerInd: matteLayerInd, channel: channel, invert: invert);
  }
  return null;
}

// Note: Per After Effects / Bodymovin / `package:lottie` (`base_layer.dart`),
// layer-level `sr` (time stretch) is ALREADY baked into keyframe timestamps
// on non-precomp layers (`ty != 0`) at export time and MUST ONLY be applied
// to precomp (`ty == 0`) child timelines via `(frame - st) / sr`.

void _compileLayers(
  List<Object?> rawLayers,
  int compIdx,
  _LottieContext ctx,
) {
  final IrComposition comp = ctx.doc.compositions[compIdx];
  final List<Map<String, Object?>> layers =
      rawLayers.whereType<Map<String, Object?>>().toList();

  final Map<int, Map<String, Object?>> layerByInd =
      <int, Map<String, Object?>>{};
  final Map<int, int> rawIndexByInd = <int, int>{};
  for (int ri = 0; ri < layers.length; ri++) {
    final int ind = _int(layers[ri]['ind'], ri);
    layerByInd[ind] = layers[ri];
    rawIndexByInd[ind] = ri;
  }

  final _LayerCompileTables tables = (
    layers: layers,
    layerByInd: layerByInd,
    matteSourceRawIndices: _scanMatteSourceRawIndices(layers, rawIndexByInd),
    rootNodeIdByRawIndex: <int, int>{},
  );

  // Traverse in reverse (back-to-front draw order).
  for (int ri = layers.length - 1; ri >= 0; ri--) {
    final Map<String, Object?> layer = layers[ri];
    // Skip non-rendering After Effects guide layers (`guide: true` or `1`).
    // Guide layers remain in `layerByInd` so child layers still inherit their
    // parent transform chain.
    if (layer['guide'] == true || layer['guide'] == 1) continue;
    _compileSingleLayer(layer, ri, compIdx, tables, ctx);
  }

  for (int ri = 0; ri < layers.length; ri++) {
    final int? targetNodeId = tables.rootNodeIdByRawIndex[ri];
    if (targetNodeId == null) continue;
    _wireSingleLayerMatte(
      layers,
      ri,
      targetNodeId,
      comp,
      tables.rootNodeIdByRawIndex,
    );
  }
}

Set<int> _scanMatteSourceRawIndices(
  List<Map<String, Object?>> layers,
  Map<int, int> rawIndexByInd,
) {
  final Set<int> matteSourceRawIndices = <int>{};
  for (int ri = 0; ri < layers.length; ri++) {
    final Map<String, Object?> layer = layers[ri];
    if (_int(layer['td'], 0) != 0) matteSourceRawIndices.add(ri);
    final int? srcIdx = _resolveMatteSourceRawIndex(layer, ri, rawIndexByInd);
    if (srcIdx != null) matteSourceRawIndices.add(srcIdx);
  }
  return matteSourceRawIndices;
}

int? _resolveMatteSourceRawIndex(
  Map<String, Object?> layer,
  int ri,
  Map<int, int> rawIndexByInd,
) {
  if (_int(layer['tt'], 0) > 0) {
    if (layer['tp'] != null) return rawIndexByInd[_int(layer['tp'], -1)];
    return ri > 0 ? ri - 1 : null;
  }
  final _Matte3Spec? matte3 = _findMatte3Effect(layer);
  if (matte3 == null) return null;
  final int? mi = rawIndexByInd[matte3.matteLayerInd];
  return (mi != null && mi != ri) ? mi : null;
}

void _withLayerExprContext(
  _LottieContext ctx, {
  required int compIdx,
  required int layerIndex,
  required double inFrame,
  required double outFrame,
  required void Function() body,
}) {
  final int prevComp = ctx.currentCompIdx;
  final int prevIndex = ctx.currentLayerIndex;
  final double prevIn = ctx.currentLayerInFrame;
  final double prevOut = ctx.currentLayerOutFrame;
  ctx.currentCompIdx = compIdx;
  ctx.currentLayerIndex = layerIndex;
  ctx.currentLayerInFrame = inFrame;
  ctx.currentLayerOutFrame = outFrame;
  try {
    body();
  } finally {
    ctx.currentCompIdx = prevComp;
    ctx.currentLayerIndex = prevIndex;
    ctx.currentLayerInFrame = prevIn;
    ctx.currentLayerOutFrame = prevOut;
  }
}

int _emitParentTransformChain(
  Map<String, Object?> layer,
  int selfInd,
  Map<int, Map<String, Object?>> layerByInd,
  int compIdx,
  _LottieContext ctx, {
  int baseParentId = -1,
}) {
  if (layer['parent'] == null) return baseParentId;
  final List<Map<String, Object?>> chain = <Map<String, Object?>>[];
  final Set<int> visited = <int>{selfInd};
  Object? curParent = layer['parent'];
  while (curParent != null) {
    final int pInd = _int(curParent, -1);
    if (!visited.add(pInd)) {
      throw FormatException(
        'Cyclic Lottie layer parent chain detected at layer ind $pInd.',
      );
    }
    final Map<String, Object?>? pLayer = layerByInd[pInd];
    if (pLayer == null) break;
    chain.add(pLayer);
    curParent = pLayer['parent'];
  }
  final IrComposition comp = ctx.doc.compositions[compIdx];
  int parentId = baseParentId;
  for (int i = chain.length - 1; i >= 0; i--) {
    final Map<String, Object?> pLayer = chain[i];
    final int wId = comp.nodes.length;
    final IrNode wrapper = IrNode(
      id: wId,
      kind: NodeKind.group,
      parentId: parentId,
      inFrame: -1e9,
      outFrame: 1e9,
    );
    if (pLayer['ks'] case final Map<String, Object?> ks) {
      _withLayerExprContext(
        ctx,
        compIdx: compIdx,
        layerIndex: _int(pLayer['ind'], 1),
        inFrame: _snapFrame(_num(pLayer['ip'], ctx.anim.inPoint)),
        outFrame: _snapFrame(_num(pLayer['op'], ctx.doc.outPoint)),
        body: () =>
            _parseTransform(ks, wrapper, compIdx, ctx, includeOpacity: false),
      );
    }
    comp.nodes.add(wrapper);
    parentId = wId;
  }
  return parentId;
}

void _applyLayerTransform(
  Map<String, Object?> layer,
  IrNode targetNode,
  int compIdx,
  _LottieContext ctx, {
  bool includeOpacity = true,
}) {
  if (layer['ks'] case final Map<String, Object?> ksMap) {
    _parseTransform(
      ksMap,
      targetNode,
      compIdx,
      ctx,
      includeOpacity: includeOpacity,
    );
    if (_int(layer['ao'], 0) == 1) {
      _applyAutoOrient(targetNode, compIdx, ctx);
    }
  }
}

void _compileSingleLayer(
  Map<String, Object?> layer,
  int ri,
  int compIdx,
  _LayerCompileTables tables,
  _LottieContext ctx,
) {
  final IrComposition comp = ctx.doc.compositions[compIdx];
  final int ty = _int(layer['ty'], -1);
  if (ty == 6) {
    _compileLottieAudioLayer(layer, compIdx, ctx);
    return;
  }
  final int ind = _int(layer['ind'], ri);
  final bool hidden = layer['hd'] == true;
  final double ip = _snapFrame(_num(layer['ip'], 0.0));
  final double op = _snapFrame(_num(layer['op'], ctx.doc.outPoint));
  final bool isMatteSource = _int(layer['td'], 0) != 0;

  final List<Map<String, Object?>> rawMasks = _list(layer['masksProperties'])
      .whereType<Map<String, Object?>>()
      .where((Map<String, Object?> m) => ((m['mode'] as String?) ?? 'a') != 'n')
      .toList();
  final bool hasTranslucentMask = rawMasks.any(_isTranslucentMask);
  final bool hasParent = layer['parent'] != null;
  final bool hasExplicitMatte =
      _int(layer['tt'], 0) > 0 || _findMatte3Effect(layer) != null;
  final bool needMatteHost =
      (hasExplicitMatte && (hasParent || hasTranslucentMask)) ||
          ((isMatteSource || tables.matteSourceRawIndices.contains(ri)) &&
              hasParent);

  final int firstNodeBefore = comp.nodes.length;
  int baseParentId = -1;
  if (needMatteHost) {
    baseParentId = comp.nodes.length;
    comp.nodes.add(
      IrNode(
        id: baseParentId,
        kind: NodeKind.group,
        parentId: -1,
        inFrame: ip,
        outFrame: op,
        visible: !hidden,
        isMatteSource: isMatteSource,
      ),
    );
  }

  final int parentWrapperId = _emitParentTransformChain(
    layer,
    ind,
    tables.layerByInd,
    compIdx,
    ctx,
    baseParentId: baseParentId,
  );
  final int nodeId = comp.nodes.length;
  tables.rootNodeIdByRawIndex[ri] =
      (needMatteHost || parentWrapperId >= 0) ? firstNodeBefore : nodeId;

  final IrNode node = IrNode(
    id: nodeId,
    kind: switch (ty) {
      0 => NodeKind.precomp,
      1 => NodeKind.shape,
      2 => NodeKind.image,
      3 => NodeKind.nullNode,
      5 => NodeKind.text,
      _ => NodeKind.group,
    },
    parentId: parentWrapperId,
    name: layer['nm'] as String?,
    inFrame: ip,
    outFrame: op,
    visible: !hidden,
    blendMode: _mapBlendMode(_int(layer['bm'], 0)),
    isMatteSource: (!needMatteHost && parentWrapperId < 0) && isMatteSource,
  );
  if (isMatteSource && !needMatteHost && parentWrapperId >= 0) {
    comp.nodes[firstNodeBefore].isMatteSource = true;
  }
  comp.nodes.add(node);

  final int exprLayerIndex =
      layer['ind'] is num ? (layer['ind']! as num).round() : (ri + 1);
  _withLayerExprContext(
    ctx,
    compIdx: compIdx,
    layerIndex: exprLayerIndex,
    inFrame: ip,
    outFrame: op,
    body: () => _compileLayerBody(
      ty,
      layer,
      node,
      rawMasks,
      hasTranslucentMask: hasTranslucentMask,
      compIdx: compIdx,
      ctx: ctx,
    ),
  );
}

void _compileLayerBody(
  int ty,
  Map<String, Object?> layer,
  IrNode node,
  List<Map<String, Object?>> rawMasks, {
  required bool hasTranslucentMask,
  required int compIdx,
  required _LottieContext ctx,
}) {
  _applyLayerTransform(layer, node, compIdx, ctx);
  final List<Object?> layerEf = _list(layer['ef']);
  final List<_StrokeEffectSpec> strokeEffects =
      _extractStrokeEffects(layerEf, layer, ctx);
  _parseLayerEffects(layerEf, node, ctx, compIdx: compIdx);
  _parseLayerStyles(_list(layer['sy']), node, ctx);
  if (strokeEffects.isNotEmpty) {
    _compileLayerWithStrokeEffects(
      ty,
      layer,
      node,
      rawMasks,
      strokeEffects,
      hasTranslucentMask: hasTranslucentMask,
      compIdx: compIdx,
      ctx: ctx,
    );
    return;
  }
  _compileLayerMasks(
    layer,
    node,
    rawMasks,
    hasTranslucentMask: hasTranslucentMask,
    compIdx: compIdx,
    ctx: ctx,
  );
  _compileLayerPayload(ty, layer, node, compIdx, ctx);
}

void _compileLottieAudioLayer(
  Map<String, Object?> layer,
  int compIdx,
  _LottieContext ctx,
) {
  if (!ctx.includeAudio || layer['hd'] == true) return;
  final String refId = (layer['refId'] ?? '').toString();
  final int? assetId = ctx.audioIdByAssetId[refId];
  if (assetId == null) return;
  final double ip = _snapFrame(_num(layer['ip'], ctx.anim.inPoint));
  final double op = _snapFrame(_num(layer['op'], ctx.anim.outPoint));
  final double st = _snapFrame(_num(layer['st'], 0.0));
  final double volume = _extractLottieAudioVolume(layer['au']);
  if (compIdx != ctx.rootCompIdx) {
    ctx.precompAudioByCompIdx
        .putIfAbsent(compIdx, () => <_LottieAudioLayerSpec>[])
        .add(
          _LottieAudioLayerSpec(
            assetId: assetId,
            inPoint: ip,
            outPoint: op,
            startTime: st,
            volume: volume,
          ),
        );
    return;
  }
  _emitLottieRangedAudioCue(
    ctx,
    assetId: assetId,
    startFrame: ip,
    endFrame: op,
    clipStartFrame: st,
    volume: volume,
  );
}

void _liftPrecompAudioCues(
  int precompIdx,
  Map<String, Object?> precompLayer,
  double precompSt,
  double precompSr,
  int parentCompIdx,
  _LottieContext ctx,
) {
  if (!ctx.includeAudio || precompLayer['hd'] == true) return;
  final List<_LottieAudioLayerSpec>? childCues =
      ctx.precompAudioByCompIdx[precompIdx];
  if (childCues == null || childCues.isEmpty) return;
  final double layerIp = _snapFrame(_num(precompLayer['ip'], ctx.anim.inPoint));
  final double layerOp =
      _snapFrame(_num(precompLayer['op'], ctx.anim.outPoint));
  for (final _LottieAudioLayerSpec c in childCues) {
    final double mappedIn = precompSt + c.inPoint * precompSr;
    final double mappedOut = precompSt + c.outPoint * precompSr;
    final double mappedSt = precompSt + c.startTime * precompSr;
    final double effIn = math.max(layerIp, mappedIn);
    final double effOut = math.min(layerOp, mappedOut);
    if (effOut <= effIn) continue;
    if (parentCompIdx != ctx.rootCompIdx) {
      ctx.precompAudioByCompIdx
          .putIfAbsent(parentCompIdx, () => <_LottieAudioLayerSpec>[])
          .add(
            _LottieAudioLayerSpec(
              assetId: c.assetId,
              inPoint: effIn,
              outPoint: effOut,
              startTime: mappedSt,
              volume: c.volume,
            ),
          );
    } else {
      _emitLottieRangedAudioCue(
        ctx,
        assetId: c.assetId,
        startFrame: effIn,
        endFrame: effOut,
        clipStartFrame: mappedSt,
        volume: c.volume,
      );
    }
  }
}

void _emitLottieRangedAudioCue(
  _LottieContext ctx, {
  required int assetId,
  required double startFrame,
  required double endFrame,
  required double clipStartFrame,
  required double volume,
}) {
  final double fps = ctx.anim.fps > 0.0 ? ctx.anim.fps : 60.0;
  final int offsetMs = startFrame > clipStartFrame
      ? (((startFrame - clipStartFrame) / fps) * 1000.0).round()
      : 0;
  final double effEnd = endFrame > startFrame
      ? endFrame
      : math.max(startFrame, ctx.anim.outPoint);
  ctx.doc.audioCues.add(
    IrAudioCue(
      assetId: assetId,
      kind: AudioCueKind.ranged,
      compositionIndex: ctx.rootCompIdx,
      animationIndex: ctx.mainAnimIdx,
      startFrame: startFrame,
      endFrame: effEnd,
      clipOffsetMs: offsetMs > 0 ? offsetMs : 0,
      volume: volume,
    ),
  );
}

double _extractLottieAudioVolume(Object? rawAu) {
  final Map<String, Object?>? lv = _asMapOrNull(_asMapOrNull(rawAu)?['lv']);
  final double? level = _firstNumericAudioLevel(lv?['k']);
  return level == null ? 1.0 : (level / 100.0).clamp(0.0, 1.0);
}

double? _firstNumericAudioLevel(Object? raw) {
  if (raw is num) return raw.toDouble();
  if (raw is! List<Object?> || raw.isEmpty) return null;
  final Object? first = raw.first;
  if (first is num) return first.toDouble();
  if (first is! Map<String, Object?>) return null;
  final Object? s = first['s'];
  if (s is num) return s.toDouble();
  if (s is List<Object?> && s.isNotEmpty && s.first is num) {
    return (s.first! as num).toDouble();
  }
  return null;
}

/// After Effects / Lottie mask feather `f` specifies full feather radius in
/// pixels `[fx, fy]`; converting to Gaussian blur sigma via `sigma = f * 0.5`
/// matches AE/Rive feather conventions and stays linear across animated tracks.
const double _lottieMaskFeatherToSigma = 0.5;

(double, double) _staticMaskFeather(Object? fProp) {
  if (fProp == null) return (0.0, 0.0);
  if (fProp is num) {
    final double v = fProp.toDouble().abs();
    return (v, v);
  }
  if (fProp is! Map<String, Object?>) return (0.0, 0.0);
  if (_isSplitVec2(fProp)) {
    return (
      _staticScalar(fProp['x'], 0.0).abs(),
      _staticScalar(fProp['y'], 0.0).abs(),
    );
  }
  final Object? raw = _staticPropValue(fProp);
  if (raw is num) {
    final double v = raw.toDouble().abs();
    return (v, v);
  }
  if (raw is List<Object?> && raw.length == 1) {
    final double v = _num(raw.first, 0.0).abs();
    return (v, v);
  }
  final (double fx, double fy) = _extractVec2(raw, 0.0, 0.0);
  return (fx.abs(), fy.abs());
}

bool _hasMaskFeather(Map<String, Object?> m) {
  final Object? fProp = m['f'];
  if (fProp == null) return false;
  if (fProp is Map<String, Object?> &&
      (_isAnimatedProp(fProp) || _propExpression(fProp) != null)) {
    return true;
  }
  final (double fx, double fy) = _staticMaskFeather(fProp);
  return fx > 1e-3 || fy > 1e-3;
}

bool _isTranslucentMask(Map<String, Object?> m) {
  if (_hasMaskFeather(m)) return true;
  final Object? oProp = m['o'];
  final double staticOp = _staticScalar(oProp, 100.0) / 100.0;
  final bool animOp = oProp is Map<String, Object?> &&
      (_isAnimatedProp(oProp) || _propExpression(oProp) != null);
  return animOp || staticOp < 0.999;
}

void _attachMaskFeatherEffect(
  Object? fProp,
  IrNode maskNode,
  _LottieContext ctx,
) {
  if (fProp == null) return;
  final (double fx, double fy) = _staticMaskFeather(fProp);
  final bool hasAnim = fProp is Map<String, Object?> &&
      (_isAnimatedProp(fProp) || _propExpression(fProp) != null);
  if (!hasAnim && fx <= 1e-3 && fy <= 1e-3) return;

  final int fxId = ctx.doc.effects.length;
  final int tracksBefore = ctx.anim.tracks.length;
  if (hasAnim) {
    _parseVec2AsScalarTracks(
      fProp,
      TrackTargetKind.effect,
      fxId,
      AnimatedProperty.blurSigmaX,
      AnimatedProperty.blurSigmaY,
      scale: _lottieMaskFeatherToSigma,
      ctx: ctx,
    );
    _clampBlurSigmaTracksNonNegative(ctx, tracksBefore, fxId);
  }
  final bool addedTracks = ctx.anim.tracks.length > tracksBefore;
  if (!addedTracks && fx <= 1e-3 && fy <= 1e-3) return;

  maskNode.effectIds.add(fxId);
  ctx.doc.effects.add(
    IrEffect(
      kind: EffectKind.gaussianBlur,
      params: <double>[
        fx * _lottieMaskFeatherToSigma,
        fy * _lottieMaskFeatherToSigma,
      ],
    ),
  );
}

void _clampBlurSigmaTracksNonNegative(
  _LottieContext ctx,
  int startIdx,
  int fxId,
) {
  for (int ti = startIdx; ti < ctx.anim.tracks.length; ti++) {
    final IrTrack tr = ctx.anim.tracks[ti];
    if (tr.targetKind != TrackTargetKind.effect || tr.targetId != fxId) {
      continue;
    }
    for (final IrKeyframe kf in tr.keyframes) {
      if (kf.scalarValue < 0.0) kf.scalarValue = kf.scalarValue.abs();
    }
  }
}

int? _compileMaskPathWithExpansion(
  Map<String, Object?> rawMask,
  _LottieContext ctx,
) {
  final int? maskGeomId = _compileShapePathProperty(
    _asMapOrNull(rawMask['pt']),
    PathFillRule.nonZero,
    ctx,
  );
  if (maskGeomId == null) return null;
  final Object? xProp = rawMask['x'];
  if (xProp == null) return maskGeomId;
  final bool xAnim = xProp is Map<String, Object?> && _isAnimatedProp(xProp);
  if (!xAnim && _staticScalar(xProp, 0.0).abs() <= 1e-4) return maskGeomId;
  final List<int> ids = <int>[maskGeomId];
  _applyGeometricShapeModifier(
    ids,
    <String, Object?>{
      'a': xProp,
      'lj': 2, // After Effects mask expansion uses smooth rounded corners
      'ml': 4.0,
    },
    ctx,
    kind: 'op',
  );
  return ids.first;
}

int _createMaskOpacityPaint(Object? oProp, _LottieContext ctx) {
  final double staticOp = (_staticScalar(oProp, 100.0) / 100.0).clamp(0.0, 1.0);
  final int mPaintId = ctx.doc.paints.length;
  ctx.doc.paints.add(
    IrPaint(
      style: CodecPaintStyle.fill,
      color: 0xFFFFFFFF,
      opacity: staticOp,
    ),
  );
  _parseScalarProperty(
    oProp,
    TrackTargetKind.paint,
    mPaintId,
    AnimatedProperty.opacity,
    scale: 0.01,
    ctx: ctx,
  );
  return mPaintId;
}

void _compileLayerMasks(
  Map<String, Object?> layer,
  IrNode node,
  List<Map<String, Object?>> rawMasks, {
  required bool hasTranslucentMask,
  required int compIdx,
  required _LottieContext ctx,
  bool applyLayerTransform = true,
}) {
  if (rawMasks.isEmpty) return;
  if (hasTranslucentMask && rawMasks.length == 1) {
    _compileSingleTranslucentMask(
      layer,
      node,
      rawMasks.first,
      compIdx,
      ctx,
      applyLayerTransform: applyLayerTransform,
    );
    return;
  }
  if (hasTranslucentMask) {
    _compileMultiTranslucentMasks(
      layer,
      node,
      rawMasks,
      compIdx,
      ctx,
      applyLayerTransform: applyLayerTransform,
    );
    return;
  }
  for (final Map<String, Object?> rawMask in rawMasks) {
    final int? maskGeomId = _compileMaskPathWithExpansion(rawMask, ctx);
    if (maskGeomId == null) continue;
    final MaskMode mode = switch ((rawMask['mode'] as String?) ?? 'a') {
      's' => MaskMode.subtract,
      'i' => MaskMode.intersect,
      'f' => MaskMode.difference,
      _ => MaskMode.add,
    };
    node.masks.add(
      IrMask(
        geometryId: maskGeomId,
        mode: mode,
        inverted: rawMask['inv'] == true,
        opacity: _staticScalar(rawMask['o'], 100.0) / 100.0,
      ),
    );
  }
}

void _compileSingleTranslucentMask(
  Map<String, Object?> layer,
  IrNode node,
  Map<String, Object?> rawMask,
  int compIdx,
  _LottieContext ctx, {
  bool applyLayerTransform = true,
}) {
  final int? maskGeomId = _compileMaskPathWithExpansion(rawMask, ctx);
  if (maskGeomId == null) return;
  final IrComposition comp = ctx.doc.compositions[compIdx];
  final int mPaintId = _createMaskOpacityPaint(rawMask['o'], ctx);
  final int mNodeId = comp.nodes.length;
  final IrNode mNode = IrNode(
    id: mNodeId,
    kind: NodeKind.shape,
    parentId: node.parentId,
    inFrame: node.inFrame,
    outFrame: node.outFrame,
    isMatteSource: true,
    transform: node.transform.clone(),
    geometryIds: <int>[maskGeomId],
    paintIds: <int>[mPaintId],
  );
  _attachMaskFeatherEffect(rawMask['f'], mNode, ctx);
  comp.nodes.add(mNode);
  if (applyLayerTransform) {
    _applyLayerTransform(layer, mNode, compIdx, ctx, includeOpacity: false);
  }
  final String modeStr = (rawMask['mode'] as String?) ?? 'a';
  final bool inv = (rawMask['inv'] == true) ^ (modeStr == 's');
  node.matteMode = inv ? MatteMode.alphaInverted : MatteMode.alpha;
  node.matteSourceNodeId = mNodeId;
}

void _compileMultiTranslucentMasks(
  Map<String, Object?> layer,
  IrNode node,
  List<Map<String, Object?>> rawMasks,
  int compIdx,
  _LottieContext ctx, {
  bool applyLayerTransform = true,
}) {
  final IrComposition comp = ctx.doc.compositions[compIdx];
  final int matteGroupId = comp.nodes.length;
  final IrNode matteGroup = IrNode(
    id: matteGroupId,
    kind: NodeKind.group,
    parentId: node.parentId,
    inFrame: node.inFrame,
    outFrame: node.outFrame,
    isMatteSource: true,
    transform: node.transform.clone(),
  );
  comp.nodes.add(matteGroup);
  if (applyLayerTransform) {
    _applyLayerTransform(layer, matteGroup, compIdx, ctx,
        includeOpacity: false);
  }

  bool hasAnyChild = false;
  final String firstMode = (rawMasks.first['mode'] as String?) ?? 'a';
  if (firstMode == 's' || (firstMode == 'a' && rawMasks.first['inv'] == true)) {
    _addFullCanvasMaskBackdrop(comp, matteGroupId, node, ctx);
    hasAnyChild = true;
  }
  for (final Map<String, Object?> rawMask in rawMasks) {
    final int? maskGeomId = _compileMaskPathWithExpansion(rawMask, ctx);
    if (maskGeomId == null) continue;
    final CodecBlendMode maskBlend = _resolveMultiMaskBlendMode(
      (rawMask['mode'] as String?) ?? 'a',
      rawMask['inv'] == true,
      hasAnyChild: hasAnyChild,
    );
    final int mPaintId = _createMaskOpacityPaint(rawMask['o'], ctx);
    final IrNode maskChild = IrNode(
      id: comp.nodes.length,
      kind: NodeKind.shape,
      parentId: matteGroupId,
      inFrame: node.inFrame,
      outFrame: node.outFrame,
      blendMode: maskBlend,
      geometryIds: <int>[maskGeomId],
      paintIds: <int>[mPaintId],
    );
    _attachMaskFeatherEffect(rawMask['f'], maskChild, ctx);
    comp.nodes.add(maskChild);
    hasAnyChild = true;
  }
  if (hasAnyChild) {
    node.matteMode = MatteMode.alpha;
    node.matteSourceNodeId = matteGroupId;
  }
}

void _addFullCanvasMaskBackdrop(
  IrComposition comp,
  int matteGroupId,
  IrNode node,
  _LottieContext ctx,
) {
  final int bgGid = ctx.doc.geometries.length;
  ctx.doc.geometries.add(
    IrGeometry(
      kind: GeometryKind.rect,
      params: <double>[
        -comp.width,
        -comp.height,
        comp.width * 3.0,
        comp.height * 3.0,
        0.0,
        0.0,
      ],
    ),
  );
  final int bgPid = ctx.doc.paints.length;
  ctx.doc.paints.add(IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF));
  comp.nodes.add(
    IrNode(
      id: comp.nodes.length,
      kind: NodeKind.shape,
      parentId: matteGroupId,
      inFrame: node.inFrame,
      outFrame: node.outFrame,
      geometryIds: <int>[bgGid],
      paintIds: <int>[bgPid],
    ),
  );
}

CodecBlendMode _resolveMultiMaskBlendMode(
  String modeStr,
  bool inv, {
  required bool hasAnyChild,
}) =>
    switch ((modeStr, inv)) {
      ('s', false) || ('a', true) => CodecBlendMode.dstOut,
      ('i', true) => CodecBlendMode.dstOut,
      ('i', false) => CodecBlendMode.dstIn,
      ('f', _) => CodecBlendMode.difference,
      _ => hasAnyChild ? CodecBlendMode.plus : CodecBlendMode.srcOver,
    };

void _compileLayerPayload(
  int ty,
  Map<String, Object?> layer,
  IrNode node,
  int compIdx,
  _LottieContext ctx,
) {
  switch (ty) {
    case 0: // Precomp
      _compilePrecompLayer(layer, node, compIdx, ctx);
    case 1: // Solid color layer
      final IrComposition comp = ctx.doc.compositions[compIdx];
      final double sw = _num(layer['sw'], comp.width);
      final double sh = _num(layer['sh'], comp.height);
      final int color = parseCssColor(layer['sc'] as String?) ?? 0xFFFFFFFF;
      final int gid = ctx.doc.geometries.length;
      ctx.doc.geometries.add(
        IrGeometry(
            kind: GeometryKind.rect, params: <double>[0, 0, sw, sh, 0, 0]),
      );
      final int pid = ctx.doc.paints.length;
      ctx.doc.paints.add(IrPaint(style: CodecPaintStyle.fill, color: color));
      node.geometryIds.add(gid);
      node.paintIds.add(pid);
    case 2: // Image layer
      final String refId = (layer['refId'] ?? '').toString();
      node.imageId = ctx.imageIdByAssetId[refId];
      if (node.imageId != null) {
        final IrImageAsset img = ctx.doc.images[node.imageId!];
        node.imageWidth = img.width.toDouble();
        node.imageHeight = img.height.toDouble();
      }
    case 4: // Shape layer children
      if (layer['shapes'] is List<Object?>) {
        _compileShapeItems(_list(layer['shapes']), node.id, compIdx, ctx);
      }
    case 5: // Text layer
      _compileTextLayer(layer, node, compIdx, ctx);
  }
}

void _compilePrecompLayer(
  Map<String, Object?> layer,
  IrNode node,
  int compIdx,
  _LottieContext ctx,
) {
  final String refId = (layer['refId'] ?? '').toString();
  final double rawSr = _num(layer['sr'], 1.0);
  final double sr = rawSr.abs() > 1e-5 ? rawSr : 1.0;
  final double st = _snapFrame(_num(layer['st'], 0.0));
  node.precompIndex = ctx.precompIndexById[refId];
  node.precompStartTime = st;

  if (node.precompIndex != null) {
    final int primaryIdx = node.precompIndex!;
    _liftPrecompAudioCues(primaryIdx, layer, st, sr, compIdx, ctx);
    node.precompIndex = _resolveSizedPrecompIndex(
      refId,
      primaryIdx,
      layer,
      ctx,
    );
  }

  if (layer['tm'] is Map<String, Object?>) {
    _parseScalarProperty(
      layer['tm'],
      TrackTargetKind.node,
      node.id,
      AnimatedProperty.timeRemap,
      compIdx: compIdx,
      ctx: ctx,
    );
  } else if ((sr - 1.0).abs() > 1e-4 && ctx.doc.fps > 1e-4) {
    // H-LOT-1: Lower precomp time stretch (`subFrame = (frame - st) / sr`)
    // into a linear timeRemap track so VANIM & Flutter GPU both match AE/Lottie.
    final double f0 = ctx.doc.inPoint;
    final double f1 = ctx.doc.outPoint > f0 ? ctx.doc.outPoint : f0 + 1.0;
    ctx.anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: compIdx,
        targetId: node.id,
        property: AnimatedProperty.timeRemap,
        valueType: KeyframeValueType.scalar,
        keyframes: <IrKeyframe>[
          IrKeyframe(
            frame: f0,
            valueType: KeyframeValueType.scalar,
            interpolation: InterpolationMode.linear,
            scalarValue: ((f0 - st) / sr) / ctx.doc.fps,
          ),
          IrKeyframe(
            frame: f1,
            valueType: KeyframeValueType.scalar,
            interpolation: InterpolationMode.linear,
            scalarValue: ((f1 - st) / sr) / ctx.doc.fps,
          ),
        ],
      ),
    );
  }
}

int _resolveSizedPrecompIndex(
  String refId,
  int primaryIdx,
  Map<String, Object?> layer,
  _LottieContext ctx,
) {
  final IrComposition primaryPc = ctx.doc.compositions[primaryIdx];
  final Map<String, Object?>? def = ctx.precompDefById[refId];
  final bool hasLayerSize = layer['w'] is num &&
      layer['h'] is num &&
      (layer['w']! as num).toDouble() > 0 &&
      (layer['h']! as num).toDouble() > 0;
  if (hasLayerSize) {
    final double lw = (layer['w']! as num).toDouble();
    final double lh = (layer['h']! as num).toDouble();
    if (!ctx.precompSizedFromLayer.contains(primaryIdx) &&
        !ctx.precompDefaultUsed.contains(primaryIdx)) {
      primaryPc.width = lw;
      primaryPc.height = lh;
      ctx.precompSizedFromLayer.add(primaryIdx);
      ctx.precompIndexByIdAndSize[(refId, lw, lh)] = primaryIdx;
      return primaryIdx;
    }
    if ((lw - primaryPc.width).abs() <= 1e-3 &&
        (lh - primaryPc.height).abs() <= 1e-3) {
      ctx.precompIndexByIdAndSize[(refId, lw, lh)] = primaryIdx;
      return primaryIdx;
    }
    return _getOrClonePrecompForSize(refId, def, (lw, lh), ctx) ?? primaryIdx;
  }

  final double defW = _num(def?['w'], ctx.doc.width);
  final double defH = _num(def?['h'], ctx.doc.height);
  if (ctx.precompSizedFromLayer.contains(primaryIdx) &&
      ((defW - primaryPc.width).abs() > 1e-3 ||
          (defH - primaryPc.height).abs() > 1e-3)) {
    return _getOrClonePrecompForSize(refId, def, (defW, defH), ctx) ??
        primaryIdx;
  }
  ctx.precompDefaultUsed.add(primaryIdx);
  return primaryIdx;
}

int? _getOrClonePrecompForSize(
  String refId,
  Map<String, Object?>? def,
  (double w, double h) size,
  _LottieContext ctx,
) {
  if (def == null || ctx.activePrecompCloneIds.contains(refId)) return null;
  final (double w, double h) = size;
  final (String, double, double) sizeKey = (refId, w, h);
  final int? existingIdx = ctx.precompIndexByIdAndSize[sizeKey];
  if (existingIdx != null) return existingIdx;

  final int cloneIdx = ctx.doc.compositions.length;
  ctx.doc.compositions.add(
    IrComposition(name: (def['nm'] as String?) ?? refId, width: w, height: h),
  );
  ctx.precompIndexByIdAndSize[sizeKey] = cloneIdx;
  ctx.activePrecompCloneIds.add(refId);
  try {
    _compileLayers(_list(def['layers']), cloneIdx, ctx);
  } finally {
    ctx.activePrecompCloneIds.remove(refId);
  }
  return cloneIdx;
}

void _wireSingleLayerMatte(
  List<Map<String, Object?>> layers,
  int ri,
  int targetNodeId,
  IrComposition comp,
  Map<int, int> rootNodeIdByRawIndex,
) {
  final Map<String, Object?> layer = layers[ri];
  final int tt = _int(layer['tt'], 0);
  if (tt > 0) {
    final int? matteNodeId = layer['tp'] != null
        ? _findRootNodeByLayerInd(
            layers,
            _int(layer['tp'], -1),
            rootNodeIdByRawIndex,
          )
        : (ri > 0 ? rootNodeIdByRawIndex[ri - 1] : null);
    if (matteNodeId == null) return;
    comp.nodes[targetNodeId].matteMode = switch (tt) {
      1 => MatteMode.alpha,
      2 => MatteMode.alphaInverted,
      3 => MatteMode.luma,
      4 => MatteMode.lumaInverted,
      _ => MatteMode.none,
    };
    comp.nodes[targetNodeId].matteSourceNodeId = matteNodeId;
    comp.nodes[matteNodeId].isMatteSource = true;
    return;
  }
  final _Matte3Spec? matte3 = _findMatte3Effect(layer);
  if (matte3 == null) return;
  final int? matteNodeId = _findRootNodeByLayerInd(
    layers,
    matte3.matteLayerInd,
    rootNodeIdByRawIndex,
  );
  if (matteNodeId == null || matteNodeId == targetNodeId) return;
  comp.nodes[targetNodeId].matteMode = switch ((
    matte3.channel == 5,
    matte3.invert,
  )) {
    (true, true) => MatteMode.lumaInverted,
    (true, false) => MatteMode.luma,
    (false, true) => MatteMode.alphaInverted,
    (false, false) => MatteMode.alpha,
  };
  comp.nodes[targetNodeId].matteSourceNodeId = matteNodeId;
}

int? _findRootNodeByLayerInd(
  List<Map<String, Object?>> layers,
  int targetInd,
  Map<int, int> rootNodeIdByRawIndex,
) {
  for (int mi = 0; mi < layers.length; mi++) {
    if (_int(layers[mi]['ind'], mi) == targetInd) {
      return rootNodeIdByRawIndex[mi];
    }
  }
  return null;
}
