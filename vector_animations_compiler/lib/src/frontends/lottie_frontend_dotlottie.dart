// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'lottie_frontend.dart';

typedef _DotLottieArchiveAssets = ({
  Map<String, Uint8List> images,
  Map<String, Uint8List> fonts,
  Map<String, Uint8List> audio,
});

typedef _DotLottieAnimIndexMaps = ({
  Map<String, int> animIndexById,
  Map<String, int> compIndexByAnimId,
  Map<(int, String), int> markerIndexByCompAndName,
  Map<String, int> markerIndexByName,
});

typedef _CompiledRootInfo = ({
  int compIndex,
  int animIndex,
  Map<String, int> markerAnimIndices,
});

typedef _DotLottiePrepContext = ({
  Archive archive,
  DotLottieManifest? manifest,
  String? explicitThemeId,
  Map<String, Map<String, Object?>?> themeCache,
  Map<String, Uint8List> archiveImages,
});

// ---------------------------------------------------------------------------
// ZIP Archive I/O helpers
// ---------------------------------------------------------------------------

Archive _decodeZipArchive(Uint8List zipBytes) {
  if (zipBytes.length < 4 ||
      zipBytes[0] != 0x50 ||
      zipBytes[1] != 0x4B ||
      (zipBytes[2] != 0x03 && zipBytes[2] != 0x05 && zipBytes[2] != 0x07)) {
    throw const FormatException(
      'Invalid .lottie archive: missing ZIP header.',
    );
  }
  try {
    final Archive archive = ZipDecoder().decodeBytes(zipBytes);
    if (archive.files.isEmpty) {
      throw const FormatException(
        'Invalid or empty .lottie ZIP archive.',
      );
    }
    return archive;
  } on FormatException {
    rethrow;
  } catch (e) {
    throw FormatException('Failed to decode .lottie ZIP archive: $e');
  }
}

Uint8List _readArchiveFileBytes(ArchiveFile file) {
  try {
    final Object content = file.content as Object;
    if (content is Uint8List) return content;
    if (content is List<int>) return Uint8List.fromList(content);
    throw FormatException(
      'Unexpected archive entry payload type for "${file.name}".',
    );
  } on FormatException {
    rethrow;
  } catch (e) {
    throw FormatException(
      'Failed to read .lottie archive entry "${file.name}": $e',
    );
  }
}

Object? _decodeArchiveJson(ArchiveFile file) {
  final Uint8List bytes = _readArchiveFileBytes(file);
  try {
    return jsonDecode(utf8.decode(bytes));
  } on FormatException {
    rethrow;
  } catch (e) {
    throw FormatException(
      'Failed to parse JSON in .lottie entry "${file.name}": $e',
    );
  }
}

String _normArchivePath(String p) {
  String s = p.replaceAll('\\', '/');
  while (s.startsWith('/')) {
    s = s.substring(1);
  }
  while (s.startsWith('./')) {
    s = s.substring(2);
  }
  return s;
}

ArchiveFile? _findArchiveFile(Archive archive, String path) {
  final String target = _normArchivePath(path);
  for (final ArchiveFile f in archive.files) {
    if (f.isFile && _normArchivePath(f.name) == target) {
      return f;
    }
  }
  return null;
}

ArchiveFile? _findArchiveFileByCandidates(
  Archive archive,
  String? explicitPath,
  List<String> fallbackPaths,
) {
  if (explicitPath != null && explicitPath.isNotEmpty) {
    final ArchiveFile? explicitHit = _findArchiveFile(archive, explicitPath);
    if (explicitHit != null) return explicitHit;
  }
  for (final String path in fallbackPaths) {
    final ArchiveFile? hit = _findArchiveFile(archive, path);
    if (hit != null) return hit;
  }
  return null;
}

ArchiveFile? _findAnimationArchiveFile(
  Archive archive,
  DotLottieManifest? manifest,
  String? targetId,
) {
  if (targetId == null || targetId.isEmpty) return null;
  return _findArchiveFileByCandidates(
    archive,
    manifest?.animationFileById[targetId],
    <String>[
      'a/$targetId.json', // dotLottie v2.0 standard directory
      'animations/$targetId.json', // dotLottie v1.0 standard directory
      '$targetId.json',
    ],
  );
}

Map<String, Object?>? _loadThemeJson(
  Archive archive,
  DotLottieManifest? manifest,
  String themeId,
  Map<String, Map<String, Object?>?> cache,
) {
  if (cache.containsKey(themeId)) return cache[themeId];
  final ArchiveFile? themeFile = _findArchiveFileByCandidates(
    archive,
    manifest?.themeFileById[themeId],
    <String>[
      't/$themeId.json',
      'themes/$themeId.json',
      '$themeId.json',
    ],
  );
  if (themeFile == null) {
    cache[themeId] = null;
    return null;
  }
  final Object? decoded = _decodeArchiveJson(themeFile);
  final Map<String, Object?>? map =
      decoded is Map<String, Object?> ? decoded : null;
  cache[themeId] = map;
  return map;
}

String? _resolveEffectiveThemeId({
  String? explicitThemeId,
  DotLottieManifest? manifest,
  String? animationId,
}) {
  if (explicitThemeId != null && explicitThemeId.isNotEmpty) {
    return explicitThemeId;
  }
  if (animationId != null) {
    final String? perAnimInit =
        manifest?.initialThemeByAnimationId[animationId];
    if (perAnimInit != null && perAnimInit.isNotEmpty) {
      return perAnimInit;
    }
  }
  final String? topInit = manifest?.initialThemeId;
  if (topInit != null && topInit.isNotEmpty) {
    return topInit;
  }
  if (animationId != null) {
    final DotLottieAnimationConfig? cfg =
        manifest?.animationConfigsById[animationId];
    if (cfg != null && cfg.themes.isNotEmpty) {
      return cfg.themes.first;
    }
  }
  return null;
}

// ---------------------------------------------------------------------------
// dotLottie archive compilation pipeline
// ---------------------------------------------------------------------------

IrDocument _compileDotLottieArchive(
  Uint8List zipBytes, {
  String? animationId,
  String? themeId,
  bool? bundleAllAnimations,
  bool includeAudio = true,
}) {
  final Archive archive = _decodeZipArchive(zipBytes);
  final DotLottieManifest? manifest = _tryParseArchiveManifest(archive);

  final String? targetId = animationId ??
      manifest?.initialAnimationId ??
      (manifest != null && manifest.animationIds.isNotEmpty
          ? manifest.animationIds.first
          : null);

  final ArchiveFile? primaryFile =
      _findAnimationArchiveFile(archive, manifest, targetId) ??
          _findFallbackAnimationJson(archive);
  if (primaryFile == null) {
    throw const FormatException(
      'No Lottie animation JSON found in .lottie archive.',
    );
  }

  final _DotLottieArchiveAssets assets = _indexDotLottieArchiveAssets(archive);
  final _DotLottiePrepContext prepCtx = (
    archive: archive,
    manifest: manifest,
    explicitThemeId: themeId,
    themeCache: <String, Map<String, Object?>?>{},
    archiveImages: assets.images,
  );

  final Map<String, Object?> primaryRoot =
      _loadPreparedDotLottieRoot(primaryFile, targetId, prepCtx);
  final IrDocument doc = IrDocument(
    width: _num(primaryRoot['w'], 512.0),
    height: _num(primaryRoot['h'], 512.0),
    fps: _num(primaryRoot['fr'], 60.0),
    inPoint: _num(primaryRoot['ip'], 0.0),
    outPoint: _num(primaryRoot['op'], 60.0),
    sourceFormat: 'dotlottie',
  );

  final _DotLottieAnimIndexMaps indexMaps = (
    animIndexById: <String, int>{},
    compIndexByAnimId: <String, int>{},
    markerIndexByCompAndName: <(int, String), int>{},
    markerIndexByName: <String, int>{},
  );

  _compileAndRegisterDotLottieAnim(
    doc,
    primaryRoot,
    animId: targetId,
    manifest: manifest,
    assets: assets,
    indexMaps: indexMaps,
    includeAudio: includeAudio,
  );

  // Bundle additional manifest animations when compiling a multi-animation
  // bundle (primary animation stays at index 0).
  final bool shouldBundleAll = bundleAllAnimations ?? (animationId == null);
  if (shouldBundleAll && manifest != null && manifest.animationIds.length > 1) {
    for (final String otherId in manifest.animationIds) {
      if (otherId == targetId) continue;
      final ArchiveFile? otherFile =
          _findAnimationArchiveFile(archive, manifest, otherId);
      if (otherFile == null) continue;
      final Map<String, Object?> otherRoot =
          _loadPreparedDotLottieRoot(otherFile, otherId, prepCtx);
      _compileAndRegisterDotLottieAnim(
        doc,
        otherRoot,
        animId: otherId,
        manifest: manifest,
        assets: assets,
        indexMaps: indexMaps,
        includeAudio: includeAudio,
      );
    }
  }

  _compileDotLottieStateMachines(doc, archive, manifest, indexMaps);
  return doc;
}

DotLottieManifest? _tryParseArchiveManifest(Archive archive) {
  final ArchiveFile? manifestFile = _findArchiveFile(archive, 'manifest.json');
  if (manifestFile == null) return null;
  final Object? rawManifest = _decodeArchiveJson(manifestFile);
  if (rawManifest is! Map<String, Object?>) return null;
  return _parseDotLottieManifest(rawManifest);
}

ArchiveFile? _findFallbackAnimationJson(Archive archive) {
  for (final ArchiveFile file in archive.files) {
    if (!file.isFile) continue;
    final String norm = _normArchivePath(file.name);
    if (!norm.endsWith('.json') || norm == 'manifest.json') continue;
    if (norm.startsWith('t/') ||
        norm.startsWith('themes/') ||
        norm.startsWith('s/') ||
        norm.startsWith('states/')) {
      continue;
    }
    return file;
  }
  return null;
}

_DotLottieArchiveAssets _indexDotLottieArchiveAssets(Archive archive) {
  final Map<String, Uint8List> archiveImages = <String, Uint8List>{};
  final Map<String, Uint8List> archiveFonts = <String, Uint8List>{};
  final Map<String, Uint8List> archiveAudio = <String, Uint8List>{};
  for (final ArchiveFile file in archive.files) {
    if (!file.isFile) continue;
    final String norm = _normArchivePath(file.name);
    final String lower = norm.toLowerCase();
    if (lower.endsWith('.ttf') || lower.endsWith('.otf')) {
      archiveFonts[norm] = _readArchiveFileBytes(file);
      continue;
    }
    if (_isArchiveAudioPath(lower)) {
      _indexArchiveNamedBlob(
        archiveAudio,
        norm,
        _readArchiveFileBytes(file),
        const <String>['u/', 'audio/'],
      );
      continue;
    }
    if (!_isArchiveImagePath(lower)) continue;
    _indexArchiveNamedBlob(
      archiveImages,
      norm,
      _readArchiveFileBytes(file),
      const <String>['i/', 'images/'],
    );
  }
  return (images: archiveImages, fonts: archiveFonts, audio: archiveAudio);
}

bool _isArchiveImagePath(String lower) =>
    lower.startsWith('i/') ||
    lower.startsWith('images/') ||
    lower.endsWith('.png') ||
    lower.endsWith('.jpg') ||
    lower.endsWith('.jpeg') ||
    lower.endsWith('.webp');

bool _isArchiveAudioPath(String lower) =>
    lower.startsWith('u/') ||
    lower.startsWith('audio/') ||
    lower.endsWith('.mp3') ||
    lower.endsWith('.wav') ||
    lower.endsWith('.ogg') ||
    lower.endsWith('.flac') ||
    lower.endsWith('.m4a');

void _indexArchiveNamedBlob(
  Map<String, Uint8List> table,
  String norm,
  Uint8List bytes,
  List<String> dirPrefixes,
) {
  table[norm] = bytes;
  final int slash = norm.lastIndexOf('/');
  final String base = slash >= 0 ? norm.substring(slash + 1) : norm;
  table.putIfAbsent(base, () => bytes);
  for (final String dir in dirPrefixes) {
    table.putIfAbsent('$dir$base', () => bytes);
  }
  final int dot = base.lastIndexOf('.');
  if (dot > 0) {
    final String stem = base.substring(0, dot);
    table.putIfAbsent(stem, () => bytes);
    for (final String dir in dirPrefixes) {
      table.putIfAbsent('$dir$stem', () => bytes);
    }
  }
}

Map<String, Object?> _loadPreparedDotLottieRoot(
  ArchiveFile file,
  String? animId,
  _DotLottiePrepContext prep,
) {
  final Object? decodedRoot = _decodeArchiveJson(file);
  if (decodedRoot is! Map<String, Object?>) {
    throw const FormatException(
      'Lottie animation JSON root in .lottie archive must be a JSON object.',
    );
  }
  // Resolve built-in Lottie `slots` first, then apply dotLottie v2 theme
  // rules (`t/<themeId>.json`) on top so theme overrides take precedence.
  final Map<String, Object?> root = Map<String, Object?>.of(
    _applyLottieSlots(decodedRoot),
  )..remove('slots');
  final String? effectiveThemeId = _resolveEffectiveThemeId(
    explicitThemeId: prep.explicitThemeId,
    manifest: prep.manifest,
    animationId: animId,
  );
  if (effectiveThemeId != null && effectiveThemeId.isNotEmpty) {
    final Map<String, Object?>? themeJson = _loadThemeJson(
      prep.archive,
      prep.manifest,
      effectiveThemeId,
      prep.themeCache,
    );
    if (themeJson != null) {
      _applyDotLottieTheme(
        root,
        themeJson,
        animationId: animId,
        archiveImages: prep.archiveImages,
      );
    }
  }
  return root;
}

void _compileAndRegisterDotLottieAnim(
  IrDocument doc,
  Map<String, Object?> root, {
  required String? animId,
  required DotLottieManifest? manifest,
  required _DotLottieArchiveAssets assets,
  required _DotLottieAnimIndexMaps indexMaps,
  required bool includeAudio,
}) {
  final DotLottieAnimationConfig? cfg =
      animId != null ? manifest?.animationConfigsById[animId] : null;
  final _CompiledRootInfo info = _compileRootIntoDocument(
    doc,
    root,
    animationNameOverride:
        (animId != null && animId.isNotEmpty) ? animId : null,
    speed: cfg?.effectiveSpeed ?? 1.0,
    loopMode: cfg?.effectiveLoopMode ?? AnimationLoopMode.loop,
    archiveImages: assets.images,
    archiveFonts: assets.fonts,
    archiveAudio: assets.audio,
    includeAudio: includeAudio,
  );
  if (animId != null && animId.isNotEmpty) {
    indexMaps.animIndexById[animId] = info.animIndex;
    indexMaps.compIndexByAnimId[animId] = info.compIndex;
  }
  info.markerAnimIndices.forEach((String mName, int idx) {
    indexMaps.markerIndexByCompAndName[(info.compIndex, mName)] = idx;
    indexMaps.markerIndexByName.putIfAbsent(mName, () => idx);
  });
}

void _compileDotLottieStateMachines(
  IrDocument doc,
  Archive archive,
  DotLottieManifest? manifest,
  _DotLottieAnimIndexMaps indexMaps,
) {
  final List<String> smOrder = _discoverDotLottieStateMachineIds(
    archive,
    manifest,
  );
  for (final String smId in smOrder) {
    final ArchiveFile? smFile = _findArchiveFileByCandidates(
      archive,
      manifest?.stateMachineFileById[smId],
      <String>[
        's/$smId.json',
        'states/$smId.json',
        '$smId.json',
      ],
    );
    if (smFile == null) continue;
    final Object? smDecoded = _decodeArchiveJson(smFile);
    if (smDecoded is! Map<String, Object?>) continue;
    final IrStateMachine? lowered = _compileDotLottieStateMachine(
      doc,
      smId,
      smDecoded,
      indexMaps,
    );
    if (lowered != null) {
      doc.stateMachines.add(lowered);
    }
  }
}

List<String> _discoverDotLottieStateMachineIds(
  Archive archive,
  DotLottieManifest? manifest,
) {
  final Set<String> seenSmIds = <String>{};
  final List<String> smOrder = <String>[];
  final List<String> candidates = <String>[
    if (manifest?.initialStateMachineId case final String initSm) initSm,
    ...?manifest?.stateMachineIds,
  ];
  for (final String id in candidates) {
    if (id.isNotEmpty && seenSmIds.add(id)) smOrder.add(id);
  }
  // Also discover any undeclared `s/*.json` or `states/*.json` entries.
  for (final ArchiveFile file in archive.files) {
    final String? stem = _stateMachineArchiveStem(file);
    if (stem != null && seenSmIds.add(stem)) smOrder.add(stem);
  }
  return smOrder;
}

String? _stateMachineArchiveStem(ArchiveFile file) {
  if (!file.isFile) return null;
  final String norm = _normArchivePath(file.name);
  if (!norm.endsWith('.json')) return null;
  if (!norm.startsWith('s/') && !norm.startsWith('states/')) return null;
  final int slash = norm.lastIndexOf('/');
  final String base = slash >= 0 ? norm.substring(slash + 1) : norm;
  final String stem = base.substring(0, base.length - 5);
  return stem.isEmpty ? null : stem;
}

// ---------------------------------------------------------------------------
// Manifest parsing
// ---------------------------------------------------------------------------

DotLottieManifest _parseDotLottieManifest(Map<String, Object?> m) {
  final (
    :String? initialAnim,
    :String? initialTheme,
    :String? initialStateMachine,
  ) = _parseManifestInitial(m['initial']);

  final List<String> animIds = <String>[];
  final Map<String, String> animFiles = <String, String>{};
  final Map<String, String> initThemes = <String, String>{};
  final Map<String, DotLottieAnimationConfig> animConfigs =
      <String, DotLottieAnimationConfig>{};
  for (final Object? raw in _list(m['animations'])) {
    if (raw is! Map<String, Object?>) continue;
    final DotLottieAnimationConfig? cfg = _parseManifestAnimationConfig(raw);
    if (cfg == null) continue;
    animIds.add(cfg.id);
    if (cfg.file != null) animFiles[cfg.id] = cfg.file!;
    if (cfg.initialTheme != null) initThemes[cfg.id] = cfg.initialTheme!;
    animConfigs[cfg.id] = cfg;
  }

  final ({List<String> ids, Map<String, String> files}) themes =
      _parseManifestIdFileList(m['themes']);
  final ({List<String> ids, Map<String, String> files}) stateMachines =
      _parseManifestIdFileList(m['stateMachines']);

  return DotLottieManifest(
    version: (m['version'] ?? '1').toString(),
    generator: m['generator'] as String?,
    initialAnimationId:
        initialAnim ?? (animIds.isNotEmpty ? animIds.first : null),
    initialThemeId: initialTheme,
    initialStateMachineId: initialStateMachine,
    animationIds: animIds,
    themeIds: themes.ids,
    stateMachineIds: stateMachines.ids,
    animationFileById: animFiles,
    initialThemeByAnimationId: initThemes,
    themeFileById: themes.files,
    stateMachineFileById: stateMachines.files,
    animationConfigsById: animConfigs,
  );
}

({String? initialAnim, String? initialTheme, String? initialStateMachine})
    _parseManifestInitial(Object? initialRaw) {
  if (initialRaw is String && initialRaw.isNotEmpty) {
    return (
      initialAnim: initialRaw,
      initialTheme: null,
      initialStateMachine: null,
    );
  }
  if (initialRaw is! Map<String, Object?>) {
    return (
      initialAnim: null,
      initialTheme: null,
      initialStateMachine: null,
    );
  }
  return (
    initialAnim: _nonEmptyString(
      initialRaw['animation'] ?? initialRaw['animationId'],
    ),
    initialTheme: _nonEmptyString(
      initialRaw['theme'] ?? initialRaw['themeId'],
    ),
    initialStateMachine: _nonEmptyString(
      initialRaw['stateMachine'] ?? initialRaw['stateMachineId'],
    ),
  );
}

String? _nonEmptyString(Object? raw) =>
    raw is String && raw.isNotEmpty ? raw : null;

DotLottieAnimationConfig? _parseManifestAnimationConfig(
  Map<String, Object?> raw,
) {
  final String id = (raw['id'] ?? '').toString();
  if (id.isEmpty) return null;
  final List<String> perAnimThemes = <String>[];
  for (final Object? t in _list(raw['themes'])) {
    final String? tid = t is String
        ? _nonEmptyString(t)
        : (t is Map<String, Object?> ? _nonEmptyString(t['id']) : null);
    if (tid != null) perAnimThemes.add(tid);
  }
  final Object? loopRaw = raw['loop'];
  final bool? loopFlag =
      loopRaw is bool ? loopRaw : (loopRaw is num ? loopRaw != 0 : null);
  return DotLottieAnimationConfig(
    id: id,
    file: _nonEmptyString(raw['file'] ?? raw['uri']),
    initialTheme: _nonEmptyString(raw['initialTheme']),
    themes: perAnimThemes,
    speed: _num(raw['speed'], 1.0),
    loop: loopFlag,
    direction: _int(raw['direction'], 1) < 0 ? -1 : 1,
    playMode: _nonEmptyString(raw['playMode'] ?? raw['mode']),
  );
}

({List<String> ids, Map<String, String> files}) _parseManifestIdFileList(
  Object? rawList,
) {
  final List<String> ids = <String>[];
  final Map<String, String> files = <String, String>{};
  for (final Object? raw in _list(rawList)) {
    if (raw is! Map<String, Object?>) continue;
    final String id = (raw['id'] ?? '').toString();
    if (id.isEmpty) continue;
    ids.add(id);
    final String? file = _nonEmptyString(raw['file'] ?? raw['uri']);
    if (file != null) files[id] = file;
  }
  return (ids: ids, files: files);
}

// ---------------------------------------------------------------------------
// Track cloning, marker slicing, JSON deep cloning & Lottie v2 slots
// ---------------------------------------------------------------------------

IrKeyframe _cloneKeyframe(IrKeyframe kf) => IrKeyframe(
      frame: kf.frame,
      valueType: kf.valueType,
      interpolation: kf.interpolation,
      easingX1: kf.easingX1,
      easingY1: kf.easingY1,
      easingX2: kf.easingX2,
      easingY2: kf.easingY2,
      scalarValue: kf.scalarValue,
      vec2X: kf.vec2X,
      vec2Y: kf.vec2Y,
      colorValue: kf.colorValue,
      boolValue: kf.boolValue,
      intValue: kf.intValue,
      stringValue: kf.stringValue,
      floatListValue: kf.floatListValue == null
          ? null
          : List<double>.of(kf.floatListValue!),
      spatialOutX: kf.spatialOutX,
      spatialOutY: kf.spatialOutY,
      spatialInX: kf.spatialInX,
      spatialInY: kf.spatialInY,
      hasSpatialTangents: kf.hasSpatialTangents,
    );

List<IrTrack> _cloneTracks(List<IrTrack> tracks) => <IrTrack>[
      for (final IrTrack t in tracks)
        IrTrack(
          targetKind: t.targetKind,
          compositionIndex: t.compositionIndex,
          targetId: t.targetId,
          property: t.property,
          valueType: t.valueType,
          keyframes: <IrKeyframe>[
            for (final IrKeyframe kf in t.keyframes) _cloneKeyframe(kf),
          ],
        ),
    ];

/// Slices [tracks] to the minimal bounding keyframes covering `[mIn, mOut]`
/// while preserving exact cubic Bézier easing and spatial tangents across the
/// marker interval.
List<IrTrack> _sliceTracksForMarkerRange(
  List<IrTrack> tracks,
  double mIn,
  double mOut,
) {
  final List<IrTrack> sliced = <IrTrack>[];
  for (final IrTrack tr in tracks) {
    if (tr.keyframes.isEmpty) continue;
    sliced.add(
      IrTrack(
        targetKind: tr.targetKind,
        compositionIndex: tr.compositionIndex,
        targetId: tr.targetId,
        property: tr.property,
        valueType: tr.valueType,
        keyframes: _selectMarkerKeyframes(tr.keyframes, mIn, mOut),
      ),
    );
  }
  return sliced;
}

List<IrKeyframe> _selectMarkerKeyframes(
  List<IrKeyframe> kfs,
  double mIn,
  double mOut,
) {
  bool isSorted = true;
  for (int i = 1; i < kfs.length; i++) {
    if (kfs[i].frame < kfs[i - 1].frame) {
      isSorted = false;
      break;
    }
  }
  if (!isSorted || kfs.length <= 1) {
    return <IrKeyframe>[for (final IrKeyframe kf in kfs) _cloneKeyframe(kf)];
  }
  int? lastBeforeOrAt;
  int? firstAtOrAfter;
  for (int i = 0; i < kfs.length; i++) {
    final double f = kfs[i].frame;
    if (f <= mIn) lastBeforeOrAt = i;
    if (firstAtOrAfter == null && f >= mOut) firstAtOrAfter = i;
  }
  final int startIdx = lastBeforeOrAt ?? 0;
  final int endIdx = firstAtOrAfter ?? (kfs.length - 1);
  final int lo = math.min(startIdx, endIdx);
  final int hi = math.max(startIdx, endIdx);
  return <IrKeyframe>[
    for (int i = lo; i <= hi; i++) _cloneKeyframe(kfs[i]),
  ];
}

Object? _deepCloneJson(Object? value) {
  if (value is Map<String, Object?>) {
    return <String, Object?>{
      for (final MapEntry<String, Object?> e in value.entries)
        e.key: _deepCloneJson(e.value),
    };
  }
  if (value is List<Object?>) {
    return <Object?>[for (final Object? item in value) _deepCloneJson(item)];
  }
  return value;
}

/// Resolves built-in Lottie v2 `slots` (`root['slots']`) onto matching
/// `sid` properties inside the JSON tree without mutating [lottieRoot] or any
/// of its nested maps/lists. Supports both standard (`a`/`k`) and split
/// dimension (`s`/`x`/`y`) slot properties.
Map<String, Object?> _applyLottieSlots(Map<String, Object?> lottieRoot) {
  final Object? rawSlots = lottieRoot['slots'];
  if (rawSlots is! Map<String, Object?> || rawSlots.isEmpty) {
    return lottieRoot;
  }
  final Map<String, Map<String, Object?>> slotProps =
      <String, Map<String, Object?>>{};
  for (final MapEntry<String, Object?> e in rawSlots.entries) {
    if (e.value case {'p': final Map<String, Object?> p}) {
      slotProps[e.key] = p;
    }
  }
  if (slotProps.isEmpty) return lottieRoot;
  return _applySlotsToNode(lottieRoot, slotProps, skipSlots: true)!
      as Map<String, Object?>;
}

Object? _applySlotsToNode(
  Object? node,
  Map<String, Map<String, Object?>> slotProps, {
  bool skipSlots = false,
}) {
  if (node is Map<String, Object?>) {
    return _applySlotsToMap(node, slotProps, skipSlots: skipSlots);
  }
  if (node is List<Object?>) {
    return _applySlotsToList(node, slotProps);
  }
  return node;
}

const Set<String> _kSlotPropertyKeys = <String>{'a', 'k', 's', 'x', 'y'};

Map<String, Object?> _applySlotsToMap(
  Map<String, Object?> node,
  Map<String, Map<String, Object?>> slotProps, {
  required bool skipSlots,
}) {
  final Object? sid = node['sid'];
  final Map<String, Object?>? sp = sid is String ? slotProps[sid] : null;
  Map<String, Object?>? copy =
      sp != null ? _applySlotOverrideToMap(node, sp) : null;
  for (final MapEntry<String, Object?> entry in node.entries) {
    final String key = entry.key;
    if (skipSlots && key == 'slots') continue;
    if (sp != null && _kSlotPropertyKeys.contains(key)) continue;
    final Object? updated = _applySlotsToNode(entry.value, slotProps);
    if (!identical(updated, entry.value)) {
      copy ??= Map<String, Object?>.of(node);
      copy[key] = updated;
    }
  }
  return copy ?? node;
}

Map<String, Object?> _applySlotOverrideToMap(
  Map<String, Object?> node,
  Map<String, Object?> sp,
) {
  final Map<String, Object?> copy = Map<String, Object?>.of(node);
  if (_isSplitVec2(sp)) {
    copy['s'] = true;
    if (sp.containsKey('x')) copy['x'] = _deepCloneJson(sp['x']);
    if (sp.containsKey('y')) copy['y'] = _deepCloneJson(sp['y']);
    copy
      ..remove('a')
      ..remove('k');
  } else {
    if (sp.containsKey('a')) copy['a'] = _deepCloneJson(sp['a']);
    if (sp.containsKey('k')) copy['k'] = _deepCloneJson(sp['k']);
    copy
      ..remove('s')
      ..remove('x')
      ..remove('y');
  }
  return copy;
}

List<Object?> _applySlotsToList(
  List<Object?> node,
  Map<String, Map<String, Object?>> slotProps,
) {
  List<Object?>? copy;
  for (int i = 0; i < node.length; i++) {
    final Object? item = node[i];
    final Object? updated = _applySlotsToNode(item, slotProps);
    if (!identical(updated, item)) {
      copy ??= List<Object?>.of(node);
      copy[i] = updated;
    }
  }
  return copy ?? node;
}
