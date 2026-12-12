// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Lottie JSON and dotLottie (`.lottie` ZIP) compiler frontend.
///
/// Supports compositions, precomps, solid/image/null/shape/text layers,
/// parenting, 2D transforms (including split x/y and spatial Bezier tangents),
/// shape groups, parametric primitives (`rc`, `el`, `sr`), Bezier paths (`sh`)
/// with path morphing, fills/strokes/gradients (`fl`, `st`, `gf`, `gs`),
/// dashed strokes, trim paths (`tm`), repeaters (`rp`), round corners (`rd`),
/// track mattes (`tt`/`td`/`tp`), masks (`masksProperties`), and layer effects
/// (`ef`).
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';

import '../ir/ir.dart';
import '../ir/path_math.dart';

/// Per-animation metadata parsed from a dotLottie `manifest.json` `animations[]`
/// entry (v1 playback flags and v2 file/theme bindings).
final class DotLottieAnimationConfig {
  /// Creates a [DotLottieAnimationConfig].
  const DotLottieAnimationConfig({
    required this.id,
    this.file,
    this.initialTheme,
    this.themes = const <String>[],
    this.speed = 1.0,
    this.loop,
    this.direction = 1,
    this.playMode,
  });

  /// Animation identifier.
  final String id;

  /// Optional explicit archive file path (`file` / `uri`).
  final String? file;

  /// Optional per-animation default theme ID (`initialTheme`).
  final String? initialTheme;

  /// Optional per-animation attached theme IDs (`themes`).
  final List<String> themes;

  /// Playback speed magnitude (default `1.0`).
  final double speed;

  /// Explicit loop flag (`true` -> loop, `false` -> one-shot, `null` -> default).
  final bool? loop;

  /// Playback direction (`1` forward, `-1` reverse).
  final int direction;

  /// Play mode (`"normal"`, `"bounce"`, etc.).
  final String? playMode;

  /// Effective playback speed with [direction] applied.
  double get effectiveSpeed {
    if (speed == 0.0) return 0.0;
    return direction < 0 ? -speed.abs() : speed;
  }

  /// Effective [AnimationLoopMode] derived from [playMode] and [loop].
  AnimationLoopMode get effectiveLoopMode {
    final String? pm = playMode?.toLowerCase();
    if (pm == 'bounce') return AnimationLoopMode.pingPong;
    if (loop == false) return AnimationLoopMode.oneShot;
    return AnimationLoopMode.loop;
  }
}

/// Parsed metadata from a dotLottie v1.0 or v2.0 `manifest.json`.
final class DotLottieManifest {
  /// Creates a [DotLottieManifest].
  const DotLottieManifest({
    required this.version,
    this.generator,
    this.initialAnimationId,
    this.initialThemeId,
    this.initialStateMachineId,
    required this.animationIds,
    required this.themeIds,
    required this.stateMachineIds,
    this.animationFileById = const <String, String>{},
    this.initialThemeByAnimationId = const <String, String>{},
    this.themeFileById = const <String, String>{},
    this.stateMachineFileById = const <String, String>{},
    this.animationConfigsById = const <String, DotLottieAnimationConfig>{},
  });

  /// Manifest specification version (`"1"`, `"1.0"`, `"2"`, `"2.0"`).
  final String version;

  /// Generator metadata string, if present.
  final String? generator;

  /// Default initial animation ID (`initial` / `initial.animation` / first item).
  final String? initialAnimationId;

  /// Top-level dotLottie v2 initial theme ID (`initial.theme`), if present.
  final String? initialThemeId;

  /// Top-level dotLottie v2 initial state machine ID (`initial.stateMachine`), if present.
  final String? initialStateMachineId;

  /// All declared animation IDs in manifest order.
  final List<String> animationIds;

  /// All declared theme IDs (dotLottie v2.0).
  final List<String> themeIds;

  /// All declared state machine IDs (dotLottie v2.0).
  final List<String> stateMachineIds;

  /// Optional explicit archive file path per animation ID.
  final Map<String, String> animationFileById;

  /// Optional default theme ID per animation ID.
  final Map<String, String> initialThemeByAnimationId;

  /// Optional explicit archive file path per theme ID.
  final Map<String, String> themeFileById;

  /// Optional explicit archive file path per state machine ID.
  final Map<String, String> stateMachineFileById;

  /// Per-animation playback & theme configuration keyed by animation ID.
  final Map<String, DotLottieAnimationConfig> animationConfigsById;
}

/// Compiles Lottie JSON strings, dotLottie (v1/v2) ZIP archives, and Telegram
/// Animated Sticker (`.tgs` gzip-Lottie) payloads into [IrDocument].
final class LottieFrontend {
  /// Creates a [LottieFrontend].
  const LottieFrontend();

  /// Compiles a Lottie JSON string into an [IrDocument].
  IrDocument compileJson(
    String jsonSource, {
    String sourceFormat = 'lottie',
  }) {
    final Object? decoded = jsonDecode(jsonSource);
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('Lottie JSON root must be a JSON object.');
    }
    return compileMap(decoded, sourceFormat: sourceFormat);
  }

  /// Compiles a Telegram Animated Sticker (`.tgs` — gzip-compressed Lottie JSON
  /// per the official Telegram TGS specification) into an [IrDocument].
  IrDocument compileTgs(Uint8List tgsBytes) {
    if (tgsBytes.length < 2 || tgsBytes[0] != 0x1F || tgsBytes[1] != 0x8B) {
      throw const FormatException(
        'Invalid .tgs payload: missing gzip header.',
      );
    }
    final List<int> inflated;
    try {
      inflated = GZipDecoder().decodeBytes(tgsBytes);
    } on FormatException {
      rethrow;
    } catch (e) {
      throw FormatException('Failed to decompress .tgs gzip payload: $e');
    }
    if (inflated.isEmpty) {
      throw const FormatException(
        'Invalid .tgs payload: decompressed body is empty.',
      );
    }
    final String text = utf8.decode(inflated);
    return compileJson(text, sourceFormat: 'tgs');
  }

  static Archive _decodeZipArchive(Uint8List zipBytes) {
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

  static Uint8List _readArchiveFileBytes(ArchiveFile file) {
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

  static Object? _decodeArchiveJson(ArchiveFile file) {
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

  /// Inspects a `.lottie` ZIP archive's `manifest.json` (v1 or v2) without
  /// compiling geometry. Returns `null` if the archive has no `manifest.json`.
  DotLottieManifest? inspectDotLottie(Uint8List zipBytes) {
    final Archive archive = _decodeZipArchive(zipBytes);
    final ArchiveFile? manifestFile =
        _findArchiveFile(archive, 'manifest.json');
    if (manifestFile == null) return null;
    final Object? decoded = _decodeArchiveJson(manifestFile);
    if (decoded is! Map<String, Object?>) return null;
    return _parseDotLottieManifest(decoded);
  }

  static ArchiveFile? _findAnimationArchiveFile(
    Archive archive,
    DotLottieManifest? manifest,
    String? targetId,
  ) {
    if (targetId != null && targetId.isNotEmpty) {
      final String? explicitPath = manifest?.animationFileById[targetId];
      final List<String> candidates = <String>[
        if (explicitPath != null && explicitPath.isNotEmpty) explicitPath,
        'a/$targetId.json', // dotLottie v2.0 standard directory
        'animations/$targetId.json', // dotLottie v1.0 standard directory
        '$targetId.json',
      ];
      for (final String path in candidates) {
        final ArchiveFile? hit = _findArchiveFile(archive, path);
        if (hit != null) return hit;
      }
    }
    return null;
  }

  static Map<String, Object?>? _loadThemeJson(
    Archive archive,
    DotLottieManifest? manifest,
    String themeId,
    Map<String, Map<String, Object?>?> cache,
  ) {
    if (cache.containsKey(themeId)) return cache[themeId];
    final String? explicitThemePath = manifest?.themeFileById[themeId];
    ArchiveFile? themeFile;
    for (final String path in <String>[
      if (explicitThemePath != null && explicitThemePath.isNotEmpty)
        explicitThemePath,
      't/$themeId.json',
      'themes/$themeId.json',
      '$themeId.json',
    ]) {
      themeFile = _findArchiveFile(archive, path);
      if (themeFile != null) break;
    }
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

  static String? _resolveEffectiveThemeId({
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

  /// Compiles a dotLottie v1.0 / v2.0 (`.lottie`) or Lottie `.zip` archive into
  /// an [IrDocument], resolving `manifest.json`, v1 playback flags, external
  /// archive images (`i/*`, `images/*`), embedded fonts (`f/*.ttf`, `f/*.otf`),
  /// v2 themes (`t/<themeId>.json`), multi-animation bundles, `markers`, and v2
  /// state machines (`s/<id>.json`, `states/<id>.json`).
  ///
  /// When [bundleAllAnimations] is `null`, all manifest animations are bundled
  /// (with the initial animation at index 0) unless a specific [animationId]
  /// restricts compilation to a single animation. Passing
  /// `bundleAllAnimations: true` bundles all manifest animations while keeping
  /// [animationId] (if provided) as index 0; passing `false` compiles only the
  /// primary animation.
  IrDocument compileDotLottie(
    Uint8List zipBytes, {
    String? animationId,
    String? themeId,
    bool? bundleAllAnimations,
  }) {
    final Archive archive = _decodeZipArchive(zipBytes);

    // 1. Parse manifest.json if present (dotLottie v1 / v2 spec).
    DotLottieManifest? manifest;
    final ArchiveFile? manifestFile =
        _findArchiveFile(archive, 'manifest.json');
    if (manifestFile != null) {
      final Object? rawManifest = _decodeArchiveJson(manifestFile);
      if (rawManifest is Map<String, Object?>) {
        manifest = _parseDotLottieManifest(rawManifest);
      }
    }

    // 2. Resolve primary animation ID and JSON archive entry.
    final String? targetId = animationId ??
        manifest?.initialAnimationId ??
        (manifest != null && manifest.animationIds.isNotEmpty
            ? manifest.animationIds.first
            : null);

    ArchiveFile? primaryFile =
        _findAnimationArchiveFile(archive, manifest, targetId);

    // Fallback for plain Lottie .zip archives without manifest.json (or missing ID)
    if (primaryFile == null) {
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
        primaryFile = file;
        break;
      }
    }

    if (primaryFile == null) {
      throw const FormatException(
        'No Lottie animation JSON found in .lottie archive.',
      );
    }

    // 3. Index external raster image assets (i/*, images/*) and embedded font
    // files (f/*.ttf, f/*.otf, fonts/*.ttf, fonts/*.otf) stored in the archive.
    final Map<String, Uint8List> archiveImages = <String, Uint8List>{};
    final Map<String, Uint8List> archiveFonts = <String, Uint8List>{};
    for (final ArchiveFile file in archive.files) {
      if (!file.isFile) continue;
      final String norm = _normArchivePath(file.name);
      final String lower = norm.toLowerCase();
      if (lower.endsWith('.ttf') || lower.endsWith('.otf')) {
        archiveFonts[norm] = _readArchiveFileBytes(file);
        continue;
      }
      if (lower.startsWith('i/') ||
          lower.startsWith('images/') ||
          lower.endsWith('.png') ||
          lower.endsWith('.jpg') ||
          lower.endsWith('.jpeg') ||
          lower.endsWith('.webp')) {
        final Uint8List bytes = _readArchiveFileBytes(file);
        archiveImages[norm] = bytes;
        final int slash = norm.lastIndexOf('/');
        final String base = slash >= 0 ? norm.substring(slash + 1) : norm;
        archiveImages.putIfAbsent(base, () => bytes);
        final int dot = base.lastIndexOf('.');
        if (dot > 0) {
          final String stem = base.substring(0, dot);
          archiveImages.putIfAbsent(stem, () => bytes);
          archiveImages.putIfAbsent('i/$stem', () => bytes);
          archiveImages.putIfAbsent('images/$stem', () => bytes);
        }
      }
    }

    final Map<String, Map<String, Object?>?> themeCache =
        <String, Map<String, Object?>?>{};

    Map<String, Object?> loadPreparedRoot(
      ArchiveFile file,
      String? animId,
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
        explicitThemeId: themeId,
        manifest: manifest,
        animationId: animId,
      );
      if (effectiveThemeId != null && effectiveThemeId.isNotEmpty) {
        final Map<String, Object?>? themeJson =
            _loadThemeJson(archive, manifest, effectiveThemeId, themeCache);
        if (themeJson != null) {
          _applyDotLottieTheme(
            root,
            themeJson,
            animationId: animId,
            archiveImages: archiveImages,
          );
        }
      }
      return root;
    }

    final Map<String, Object?> primaryRoot =
        loadPreparedRoot(primaryFile, targetId);
    final double w = _num(primaryRoot['w'], 512.0);
    final double h = _num(primaryRoot['h'], 512.0);
    final double fps = _num(primaryRoot['fr'], 60.0);
    final double ip = _num(primaryRoot['ip'], 0.0);
    final double op = _num(primaryRoot['op'], 60.0);

    final IrDocument doc = IrDocument(
      width: w,
      height: h,
      fps: fps,
      inPoint: ip,
      outPoint: op,
      sourceFormat: 'dotlottie',
    );

    final Map<String, int> animIndexById = <String, int>{};
    final Map<String, int> compIndexByAnimId = <String, int>{};
    final Map<(int, String), int> markerIndexByCompAndName =
        <(int, String), int>{};
    final Map<String, int> markerIndexByName = <String, int>{};

    final DotLottieAnimationConfig? primaryCfg =
        targetId != null ? manifest?.animationConfigsById[targetId] : null;
    final ({
      int compIndex,
      int animIndex,
      Map<String, int> markerAnimIndices
    }) primaryInfo = _compileRootIntoDocument(
      doc,
      primaryRoot,
      animationNameOverride:
          (targetId != null && targetId.isNotEmpty) ? targetId : null,
      speed: primaryCfg?.effectiveSpeed ?? 1.0,
      loopMode: primaryCfg?.effectiveLoopMode ?? AnimationLoopMode.loop,
      archiveImages: archiveImages,
      archiveFonts: archiveFonts,
    );
    if (targetId != null && targetId.isNotEmpty) {
      animIndexById[targetId] = primaryInfo.animIndex;
      compIndexByAnimId[targetId] = primaryInfo.compIndex;
    }
    primaryInfo.markerAnimIndices.forEach((String mName, int idx) {
      markerIndexByCompAndName[(primaryInfo.compIndex, mName)] = idx;
      markerIndexByName.putIfAbsent(mName, () => idx);
    });

    // 4. Bundle additional manifest animations when compiling a multi-animation
    // bundle (primary animation stays at index 0).
    final bool shouldBundleAll = bundleAllAnimations ?? (animationId == null);
    if (shouldBundleAll &&
        manifest != null &&
        manifest.animationIds.length > 1) {
      for (final String otherId in manifest.animationIds) {
        if (otherId == targetId) continue;
        final ArchiveFile? otherFile =
            _findAnimationArchiveFile(archive, manifest, otherId);
        if (otherFile == null) continue;
        final Map<String, Object?> otherRoot =
            loadPreparedRoot(otherFile, otherId);
        final DotLottieAnimationConfig? otherCfg =
            manifest.animationConfigsById[otherId];
        final ({
          int compIndex,
          int animIndex,
          Map<String, int> markerAnimIndices,
        }) otherInfo = _compileRootIntoDocument(
          doc,
          otherRoot,
          animationNameOverride: otherId,
          speed: otherCfg?.effectiveSpeed ?? 1.0,
          loopMode: otherCfg?.effectiveLoopMode ?? AnimationLoopMode.loop,
          archiveImages: archiveImages,
          archiveFonts: archiveFonts,
        );
        animIndexById[otherId] = otherInfo.animIndex;
        compIndexByAnimId[otherId] = otherInfo.compIndex;
        otherInfo.markerAnimIndices.forEach((String mName, int idx) {
          markerIndexByCompAndName[(otherInfo.compIndex, mName)] = idx;
          markerIndexByName.putIfAbsent(mName, () => idx);
        });
      }
    }

    // 5. Parse and lower dotLottie v2 state machines (`s/<id>.json` / `states/<id>.json`).
    final List<String> smOrder = <String>[];
    final Set<String> seenSmIds = <String>{};
    if (manifest != null) {
      final String? initSm = manifest.initialStateMachineId;
      if (initSm != null && initSm.isNotEmpty && seenSmIds.add(initSm)) {
        smOrder.add(initSm);
      }
      for (final String id in manifest.stateMachineIds) {
        if (id.isNotEmpty && seenSmIds.add(id)) {
          smOrder.add(id);
        }
      }
    }
    // Also discover any undeclared `s/*.json` or `states/*.json` entries.
    for (final ArchiveFile file in archive.files) {
      if (!file.isFile) continue;
      final String norm = _normArchivePath(file.name);
      if (!norm.endsWith('.json')) continue;
      if (!norm.startsWith('s/') && !norm.startsWith('states/')) continue;
      final int slash = norm.lastIndexOf('/');
      final String base = slash >= 0 ? norm.substring(slash + 1) : norm;
      final String stem = base.substring(0, base.length - 5);
      if (stem.isNotEmpty && seenSmIds.add(stem)) {
        smOrder.add(stem);
      }
    }

    for (final String smId in smOrder) {
      final String? explicitSmPath = manifest?.stateMachineFileById[smId];
      ArchiveFile? smFile;
      for (final String path in <String>[
        if (explicitSmPath != null && explicitSmPath.isNotEmpty) explicitSmPath,
        's/$smId.json',
        'states/$smId.json',
        '$smId.json',
      ]) {
        smFile = _findArchiveFile(archive, path);
        if (smFile != null) break;
      }
      if (smFile == null) continue;
      final Object? smDecoded = _decodeArchiveJson(smFile);
      if (smDecoded is! Map<String, Object?>) continue;
      final IrStateMachine? lowered = _compileDotLottieStateMachine(
        doc,
        smId,
        smDecoded,
        animIndexById: animIndexById,
        compIndexByAnimId: compIndexByAnimId,
        markerIndexByCompAndName: markerIndexByCompAndName,
        markerIndexByName: markerIndexByName,
      );
      if (lowered != null) {
        doc.stateMachines.add(lowered);
      }
    }

    return doc;
  }

  static String _normArchivePath(String p) {
    String s = p.replaceAll('\\', '/');
    while (s.startsWith('/')) {
      s = s.substring(1);
    }
    while (s.startsWith('./')) {
      s = s.substring(2);
    }
    return s;
  }

  static ArchiveFile? _findArchiveFile(Archive archive, String path) {
    final String target = _normArchivePath(path);
    for (final ArchiveFile f in archive.files) {
      if (f.isFile && _normArchivePath(f.name) == target) {
        return f;
      }
    }
    return null;
  }

  static DotLottieManifest _parseDotLottieManifest(Map<String, Object?> m) {
    final String version = (m['version'] ?? '1').toString();
    final String? generator = m['generator'] as String?;

    String? initialAnim;
    String? initialTheme;
    String? initialStateMachine;
    final Object? initialRaw = m['initial'];
    if (initialRaw is String && initialRaw.isNotEmpty) {
      initialAnim = initialRaw;
    } else if (initialRaw is Map<String, Object?>) {
      final Object? a = initialRaw['animation'] ?? initialRaw['animationId'];
      if (a is String && a.isNotEmpty) initialAnim = a;
      final Object? th = initialRaw['theme'] ?? initialRaw['themeId'];
      if (th is String && th.isNotEmpty) initialTheme = th;
      final Object? sm =
          initialRaw['stateMachine'] ?? initialRaw['stateMachineId'];
      if (sm is String && sm.isNotEmpty) initialStateMachine = sm;
    }

    final List<String> animIds = <String>[];
    final Map<String, String> animFiles = <String, String>{};
    final Map<String, String> initThemes = <String, String>{};
    final Map<String, DotLottieAnimationConfig> animConfigs =
        <String, DotLottieAnimationConfig>{};
    for (final Object? raw in _list(m['animations'])) {
      if (raw is! Map<String, Object?>) continue;
      final String id = (raw['id'] ?? '').toString();
      if (id.isEmpty) continue;
      animIds.add(id);
      final Object? file = raw['file'] ?? raw['uri'];
      final String? filePath =
          (file is String && file.isNotEmpty) ? file : null;
      if (filePath != null) {
        animFiles[id] = filePath;
      }
      final Object? initThemeRaw = raw['initialTheme'];
      final String? initTheme =
          (initThemeRaw is String && initThemeRaw.isNotEmpty)
              ? initThemeRaw
              : null;
      if (initTheme != null) {
        initThemes[id] = initTheme;
      }
      final List<String> perAnimThemes = <String>[];
      for (final Object? t in _list(raw['themes'])) {
        if (t is String && t.isNotEmpty) {
          perAnimThemes.add(t);
        } else if (t is Map<String, Object?>) {
          final String tid = (t['id'] ?? '').toString();
          if (tid.isNotEmpty) perAnimThemes.add(tid);
        }
      }
      final double speed = _num(raw['speed'], 1.0);
      final Object? loopRaw = raw['loop'];
      final bool? loopFlag =
          loopRaw is bool ? loopRaw : (loopRaw is num ? loopRaw != 0 : null);
      final int direction = _int(raw['direction'], 1) < 0 ? -1 : 1;
      final Object? pmRaw = raw['playMode'] ?? raw['mode'];
      final String? playMode =
          (pmRaw is String && pmRaw.isNotEmpty) ? pmRaw : null;

      animConfigs[id] = DotLottieAnimationConfig(
        id: id,
        file: filePath,
        initialTheme: initTheme,
        themes: perAnimThemes,
        speed: speed,
        loop: loopFlag,
        direction: direction,
        playMode: playMode,
      );
    }

    final List<String> themeIds = <String>[];
    final Map<String, String> themeFiles = <String, String>{};
    for (final Object? raw in _list(m['themes'])) {
      if (raw is! Map<String, Object?>) continue;
      final String id = (raw['id'] ?? '').toString();
      if (id.isEmpty) continue;
      themeIds.add(id);
      final Object? file = raw['file'] ?? raw['uri'];
      if (file is String && file.isNotEmpty) {
        themeFiles[id] = file;
      }
    }

    final List<String> smIds = <String>[];
    final Map<String, String> smFiles = <String, String>{};
    for (final Object? raw in _list(m['stateMachines'])) {
      if (raw is! Map<String, Object?>) continue;
      final String id = (raw['id'] ?? '').toString();
      if (id.isEmpty) continue;
      smIds.add(id);
      final Object? file = raw['file'] ?? raw['uri'];
      if (file is String && file.isNotEmpty) {
        smFiles[id] = file;
      }
    }

    return DotLottieManifest(
      version: version,
      generator: generator,
      initialAnimationId:
          initialAnim ?? (animIds.isNotEmpty ? animIds.first : null),
      initialThemeId: initialTheme,
      initialStateMachineId: initialStateMachine,
      animationIds: animIds,
      themeIds: themeIds,
      stateMachineIds: smIds,
      animationFileById: animFiles,
      initialThemeByAnimationId: initThemes,
      themeFileById: themeFiles,
      stateMachineFileById: smFiles,
      animationConfigsById: animConfigs,
    );
  }

  /// Parses a dotLottie theme color (`[r, g, b]`, `[r, g, b, a]`, or hex string
  /// `"#RGB"`/`"#RRGGBB"`/`"#RRGGBBAA"`) into normalized `[r, g, b, a]` doubles.
  static List<double>? _parseThemeColor(Object? raw) {
    if (raw is List<Object?> && raw.length >= 3) {
      double r = _num(raw[0], 0.0);
      double g = _num(raw[1], 0.0);
      double b = _num(raw[2], 0.0);
      double a = raw.length >= 4 ? _num(raw[3], 1.0) : 1.0;
      if (r > 1.0 || g > 1.0 || b > 1.0) {
        r /= 255.0;
        g /= 255.0;
        b /= 255.0;
        if (raw.length >= 4 && a > 1.0) a /= 255.0;
      }
      return <double>[
        r.clamp(0.0, 1.0),
        g.clamp(0.0, 1.0),
        b.clamp(0.0, 1.0),
        a.clamp(0.0, 1.0),
      ];
    }
    if (raw is String) {
      String hex = raw.trim();
      if (hex.startsWith('#')) hex = hex.substring(1);
      if (hex.length == 3 || hex.length == 4) {
        hex = hex.split('').map((String c) => '$c$c').join();
      }
      if (hex.length == 6 || hex.length == 8) {
        final int? parsed = int.tryParse(hex, radix: 16);
        if (parsed != null) {
          if (hex.length == 6) {
            return <double>[
              ((parsed >> 16) & 0xFF) / 255.0,
              ((parsed >> 8) & 0xFF) / 255.0,
              (parsed & 0xFF) / 255.0,
              1.0,
            ];
          }
          return <double>[
            ((parsed >> 24) & 0xFF) / 255.0,
            ((parsed >> 16) & 0xFF) / 255.0,
            ((parsed >> 8) & 0xFF) / 255.0,
            (parsed & 0xFF) / 255.0,
          ];
        }
      }
    }
    return null;
  }

  static ({List<double> packed, int stopCount, bool hasAlpha})?
      _encodeGradientThemeValue(
    Object? rawVal, {
    bool forceAlpha = false,
  }) {
    Object? stopsObj = rawVal;
    if (rawVal is Map<String, Object?>) {
      stopsObj = rawVal['stops'] ?? rawVal['colors'] ?? rawVal['value'];
    }
    if (stopsObj is! List<Object?> || stopsObj.isEmpty) return null;

    // Flat Lottie numeric stop array `[t0, r0, g0, b0, ...]`
    if (stopsObj.first is num) {
      final List<double> flat =
          stopsObj.map((Object? e) => _num(e, 0.0)).toList();
      final int p = flat.length >= 4 ? flat.length ~/ 4 : 0;
      if (p <= 0) return null;
      return (packed: flat, stopCount: p, hasAlpha: false);
    }

    // dotLottie v2 stop list: `[{"color": [r,g,b(,a)], "offset": 0.0}, ...]`
    final List<double> rgbPart = <double>[];
    final List<double> alphaPart = <double>[];
    bool hasAlpha = forceAlpha;
    int count = 0;
    for (int i = 0; i < stopsObj.length; i++) {
      final Object? item = stopsObj[i];
      if (item is! Map<String, Object?>) continue;
      final List<double>? rgba = _parseThemeColor(item['color']);
      if (rgba == null) continue;
      final double fallbackOffset =
          stopsObj.length > 1 ? i / (stopsObj.length - 1) : 0.0;
      final double offset =
          _num(item['offset'] ?? item['stop'], fallbackOffset).clamp(0.0, 1.0);
      final Object? colorRaw = item['color'];
      final bool explicitAlpha = (colorRaw is List<Object?> &&
              colorRaw.length >= 4) ||
          (colorRaw is String &&
              (colorRaw.trim().length == 5 || colorRaw.trim().length == 9)) ||
          rgba[3] < 1.0 - 1e-4;
      if (explicitAlpha && rgba[3] < 1.0 - 1e-4) {
        hasAlpha = true;
      }
      rgbPart
        ..add(offset)
        ..add(rgba[0])
        ..add(rgba[1])
        ..add(rgba[2]);
      alphaPart
        ..add(offset)
        ..add(rgba[3]);
      count++;
    }
    if (count == 0) return null;
    final List<double> packed =
        hasAlpha ? <double>[...rgbPart, ...alphaPart] : rgbPart;
    return (packed: packed, stopCount: count, hasAlpha: hasAlpha);
  }

  static Map<String, Object?>? _gradientRuleToOverride(
    Map<String, Object?> rule,
  ) {
    final Map<String, Object?> out = <String, Object?>{};
    // Optional gradient type (`linear`/`1` vs `radial`/`2`) and endpoints
    final Object? gTypeRaw = rule['gradientType'] ??
        rule['t'] ??
        (rule['value'] is Map<String, Object?>
            ? ((rule['value'] as Map<String, Object?>)['type'] ??
                (rule['value'] as Map<String, Object?>)['t'])
            : null);
    if (gTypeRaw is num) {
      out['t'] = gTypeRaw.round();
    } else if (gTypeRaw is String) {
      final String lower = gTypeRaw.toLowerCase();
      if (lower == 'radial') out['t'] = 2;
      if (lower == 'linear') out['t'] = 1;
    }
    if (rule['value'] is Map<String, Object?>) {
      final Map<String, Object?> vMap = rule['value'] as Map<String, Object?>;
      final Object? startPt = vMap['start'] ?? vMap['s'];
      final Object? endPt = vMap['end'] ?? vMap['e'];
      if (startPt is List<Object?>) {
        out['s'] = <String, Object?>{'a': 0, 'k': _deepCloneJson(startPt)};
      }
      if (endPt is List<Object?>) {
        out['e'] = <String, Object?>{'a': 0, 'k': _deepCloneJson(endPt)};
      }
    }

    final Object? kfsRaw = rule['keyframes'];
    if (kfsRaw is List<Object?> && kfsRaw.isNotEmpty) {
      bool anyAlpha = false;
      for (final Object? rawKf in kfsRaw) {
        if (rawKf is! Map<String, Object?>) continue;
        final ({List<double> packed, int stopCount, bool hasAlpha})? probe =
            _encodeGradientThemeValue(rawKf['value']);
        if (probe != null && probe.hasAlpha) {
          anyAlpha = true;
          break;
        }
      }
      final List<Object?> lottieKfs = <Object?>[];
      int? stopCount;
      for (final Object? rawKf in kfsRaw) {
        if (rawKf is! Map<String, Object?>) continue;
        final ({List<double> packed, int stopCount, bool hasAlpha})? enc =
            _encodeGradientThemeValue(rawKf['value'], forceAlpha: anyAlpha);
        if (enc == null) continue;
        stopCount ??= enc.stopCount;
        final Map<String, Object?> kf = <String, Object?>{
          't': _num(rawKf['frame'], 0.0),
          's': enc.packed,
        };
        if (rawKf['hold'] == true || rawKf['hold'] == 1) kf['h'] = 1;
        final Object? outT = rawKf['outTangent'];
        if (outT is Map<String, Object?>) {
          kf['o'] = <String, Object?>{
            'x': outT['x'] ?? 0.0,
            'y': outT['y'] ?? 0.0,
          };
        }
        final Object? inT = rawKf['inTangent'];
        if (inT is Map<String, Object?>) {
          kf['i'] = <String, Object?>{
            'x': inT['x'] ?? 1.0,
            'y': inT['y'] ?? 1.0,
          };
        }
        lottieKfs.add(kf);
      }
      if (lottieKfs.isNotEmpty && stopCount != null) {
        out['a'] = 1;
        out['k'] = lottieKfs;
        out['p'] = rule['p'] is num ? (rule['p'] as num).round() : stopCount;
        return out;
      }
    }

    if (rule.containsKey('value')) {
      final ({List<double> packed, int stopCount, bool hasAlpha})? enc =
          _encodeGradientThemeValue(rule['value']);
      if (enc != null) {
        out['a'] = 0;
        out['k'] = enc.packed;
        out['p'] =
            rule['p'] is num ? (rule['p'] as num).round() : enc.stopCount;
        return out;
      }
    }
    return null;
  }

  static int? _parseTextJustify(Object? raw) {
    if (raw is num) return raw.round();
    if (raw is String) {
      return switch (raw.toLowerCase()) {
        'left' => 0,
        'right' => 1,
        'center' => 2,
        'justifylastleft' => 3,
        'justifylastright' => 4,
        'justifylastcenter' => 5,
        'justifylastfull' || 'justify' => 6,
        _ => null,
      };
    }
    return null;
  }

  static Map<String, Object?> _mergeTextDocOverride(
    Map<String, Object?> baseDoc,
    Object? overrideVal,
  ) {
    final Map<String, Object?> out = Map<String, Object?>.of(
      _deepCloneJson(baseDoc) as Map<String, Object?>,
    );
    if (overrideVal is String) {
      out['t'] = overrideVal;
      return out;
    }
    if (overrideVal is! Map<String, Object?>) return out;

    final Object? textRaw = overrideVal['text'] ?? overrideVal['t'];
    if (textRaw is String) out['t'] = textRaw;

    final Object? fontRaw = overrideVal['fontName'] ??
        overrideVal['font'] ??
        overrideVal['fontFamily'] ??
        overrideVal['f'];
    if (fontRaw is String && fontRaw.isNotEmpty) out['f'] = fontRaw;

    final Object? sizeRaw =
        overrideVal['fontSize'] ?? overrideVal['size'] ?? overrideVal['s'];
    if (sizeRaw is num) out['s'] = sizeRaw.toDouble();

    final Object? fillRaw = overrideVal['fillColor'] ?? overrideVal['fc'];
    if (fillRaw != null) {
      final List<double>? fc = _parseThemeColor(fillRaw);
      if (fc != null) out['fc'] = fc;
    }

    final Object? strokeRaw = overrideVal['strokeColor'] ?? overrideVal['sc'];
    if (strokeRaw != null) {
      final List<double>? sc = _parseThemeColor(strokeRaw);
      if (sc != null) out['sc'] = sc;
    }

    final Object? swRaw = overrideVal['strokeWidth'] ?? overrideVal['sw'];
    if (swRaw is num) out['sw'] = swRaw.toDouble();

    final Object? justRaw =
        overrideVal['justify'] ?? overrideVal['textAlign'] ?? overrideVal['j'];
    final int? j = _parseTextJustify(justRaw);
    if (j != null) out['j'] = j;

    final Object? lhRaw = overrideVal['lineHeight'] ?? overrideVal['lh'];
    if (lhRaw is num) out['lh'] = lhRaw.toDouble();

    final Object? trRaw = overrideVal['tracking'] ?? overrideVal['tr'];
    if (trRaw is num) out['tr'] = trRaw.toDouble();

    final Object? lsRaw = overrideVal['baselineShift'] ?? overrideVal['ls'];
    if (lsRaw is num) out['ls'] = lsRaw.toDouble();

    final Object? ofRaw = overrideVal['strokeOverFill'] ?? overrideVal['of'];
    if (ofRaw is bool) {
      out['of'] = ofRaw;
    } else if (ofRaw is num) {
      out['of'] = ofRaw != 0;
    }

    final Object? psRaw = overrideVal['textWrapPosition'] ?? overrideVal['ps'];
    if (psRaw is List<Object?> && psRaw.length >= 2) {
      out['ps'] = <double>[_num(psRaw[0], 0.0), _num(psRaw[1], 0.0)];
    }
    final Object? szRaw = overrideVal['textWrapSize'] ?? overrideVal['sz'];
    if (szRaw is List<Object?> && szRaw.length >= 2) {
      out['sz'] = <double>[_num(szRaw[0], 0.0), _num(szRaw[1], 0.0)];
    }
    return out;
  }

  static void _applyTextRuleToDocProp(
    Map<String, Object?> dMap,
    Map<String, Object?> rule,
  ) {
    final List<Object?> existingK = _list(dMap['k']);
    Map<String, Object?> baseDoc = const <String, Object?>{};
    if (existingK.isNotEmpty && existingK.first is Map<String, Object?>) {
      final Object? firstS = (existingK.first as Map<String, Object?>)['s'];
      if (firstS is Map<String, Object?>) {
        baseDoc = firstS;
      }
    }

    final Object? kfsRaw = rule['keyframes'];
    if (kfsRaw is List<Object?> && kfsRaw.isNotEmpty) {
      final List<Object?> newK = <Object?>[];
      for (final Object? rawKf in kfsRaw) {
        if (rawKf is! Map<String, Object?>) continue;
        newK.add(<String, Object?>{
          't': _num(rawKf['frame'], 0.0),
          's': _mergeTextDocOverride(baseDoc, rawKf['value']),
        });
      }
      if (newK.isNotEmpty) {
        dMap['k'] = newK;
      }
      return;
    }

    if (rule.containsKey('value')) {
      if (existingK.isNotEmpty) {
        final List<Object?> updatedK = <Object?>[];
        for (final Object? rawKf in existingK) {
          if (rawKf is! Map<String, Object?>) continue;
          final Map<String, Object?> copyKf = Map<String, Object?>.of(rawKf);
          final Map<String, Object?> curS = copyKf['s'] is Map<String, Object?>
              ? copyKf['s'] as Map<String, Object?>
              : baseDoc;
          copyKf['s'] = _mergeTextDocOverride(curS, rule['value']);
          updatedK.add(copyKf);
        }
        dMap['k'] = updatedK;
      } else {
        dMap['k'] = <Object?>[
          <String, Object?>{
            't': 0.0,
            's': _mergeTextDocOverride(baseDoc, rule['value']),
          },
        ];
      }
    }
  }

  static void _applyImageRuleToAsset(
    Map<String, Object?> asset,
    Map<String, Object?> rule,
  ) {
    final Object? val = rule['value'];
    if (val is String && val.isNotEmpty) {
      asset['p'] = val;
      asset['u'] = '';
      asset['e'] = val.startsWith('data:') ? 1 : 0;
      asset.remove('w');
      asset.remove('h');
      return;
    }
    if (val is! Map<String, Object?>) return;

    final Object? urlRaw =
        val['url'] ?? val['uri'] ?? val['dataUri'] ?? val['src'];
    final Object? pathRaw = val['p'] ?? val['path'] ?? val['file'];
    final Object? idRaw = val['id'];
    final String uStr = (val['u'] as String?) ?? '';

    if (urlRaw is String && urlRaw.isNotEmpty) {
      asset['p'] = urlRaw;
      asset['u'] = uStr;
      asset['e'] = urlRaw.startsWith('data:') ? 1 : 0;
    } else if (pathRaw is String && pathRaw.isNotEmpty) {
      asset['p'] = pathRaw;
      asset['u'] = uStr;
      asset['e'] = pathRaw.startsWith('data:') ? 1 : 0;
    } else if (idRaw is String && idRaw.isNotEmpty) {
      asset['p'] = idRaw;
      asset['u'] = uStr;
      asset['e'] = 0;
    }

    final Object? wRaw = val['width'] ?? val['w'];
    final Object? hRaw = val['height'] ?? val['h'];
    if (wRaw is num && wRaw > 0) {
      asset['w'] = wRaw.toDouble();
    } else {
      asset.remove('w');
    }
    if (hRaw is num && hRaw > 0) {
      asset['h'] = hRaw.toDouble();
    } else {
      asset.remove('h');
    }
  }

  /// Applies dotLottie v2 theme `rules` onto matching `sid` properties inside
  /// the parsed Lottie JSON tree before IR lowering.
  ///
  /// Supports `Color`, `Scalar`, `Vector`, `Position`, `Gradient`, `Image`,
  /// and `Text` rule types (both static `value` and animated `keyframes`).
  static void _applyDotLottieTheme(
    Map<String, Object?> lottieRoot,
    Map<String, Object?> themeJson, {
    String? animationId,
    Map<String, Uint8List>? archiveImages,
  }) {
    final List<Object?> rules = _list(themeJson['rules']);
    if (rules.isEmpty) return;

    final Map<String, Map<String, Object?>> propOverrideBySid =
        <String, Map<String, Object?>>{};
    final Map<String, Map<String, Object?>> gradientOverrideBySid =
        <String, Map<String, Object?>>{};
    final Map<String, Map<String, Object?>> imageRuleBySid =
        <String, Map<String, Object?>>{};
    final Map<String, Map<String, Object?>> textRuleBySid =
        <String, Map<String, Object?>>{};

    for (final Object? rawRule in rules) {
      if (rawRule is! Map<String, Object?>) continue;
      final String sid = (rawRule['id'] ?? '').toString();
      if (sid.isEmpty) continue;
      // Optional animation scoping (`animations: ["circle"]`)
      final List<Object?> scopedAnims = _list(rawRule['animations']);
      if (scopedAnims.isNotEmpty &&
          animationId != null &&
          !scopedAnims.any((Object? a) => a.toString() == animationId)) {
        continue;
      }
      final String type = (rawRule['type'] ?? '').toString();
      final String lowerType = type.toLowerCase();
      if (lowerType == 'gradient') {
        final Map<String, Object?>? gradOv = _gradientRuleToOverride(rawRule);
        if (gradOv != null) {
          gradientOverrideBySid[sid] = gradOv;
        }
      } else if (lowerType == 'image') {
        imageRuleBySid[sid] = rawRule;
      } else if (lowerType == 'text') {
        textRuleBySid[sid] = rawRule;
      } else {
        final Map<String, Object?>? propOverride =
            _themeRuleToLottieProperty(type, rawRule);
        if (propOverride != null) {
          propOverrideBySid[sid] = propOverride;
        }
      }
    }
    if (propOverrideBySid.isEmpty &&
        gradientOverrideBySid.isEmpty &&
        imageRuleBySid.isEmpty &&
        textRuleBySid.isEmpty) {
      return;
    }

    // Apply `Image` rules to matching `root['assets']` entries (by `sid` or `id`),
    // and collect asset lookup by `id` for any image layer (`ty == 2`) tagged with `sid`.
    final Map<String, Map<String, Object?>> imageAssetsById =
        <String, Map<String, Object?>>{};
    if (imageRuleBySid.isNotEmpty) {
      final List<Object?> assets = _list(lottieRoot['assets']);
      for (final Object? rawAsset in assets) {
        if (rawAsset is! Map<String, Object?>) continue;
        if (rawAsset['layers'] is List<Object?>) continue; // precomp, not image
        final String assetId = (rawAsset['id'] ?? '').toString();
        if (assetId.isNotEmpty) {
          imageAssetsById[assetId] = rawAsset;
        }
        final Object? assetSid = rawAsset['sid'];
        final Map<String, Object?>? rule =
            (assetSid is String ? imageRuleBySid[assetSid] : null) ??
                (assetId.isNotEmpty ? imageRuleBySid[assetId] : null);
        if (rule != null) {
          _applyImageRuleToAsset(rawAsset, rule);
        }
      }
    }

    void applyGradientToG(
      Map<String, Object?> gMap,
      Map<String, Object?> ov, {
      Map<String, Object?>? parentShape,
    }) {
      if (ov.containsKey('p')) {
        gMap['p'] = ov['p'];
      }
      final Map<String, Object?> kProp = gMap['k'] is Map<String, Object?>
          ? (gMap['k'] as Map<String, Object?>)
          : (gMap['k'] = <String, Object?>{});
      kProp['a'] = ov['a'];
      kProp['k'] = _deepCloneJson(ov['k']);
      if (parentShape != null) {
        if (ov.containsKey('t')) parentShape['t'] = ov['t'];
        if (ov.containsKey('s')) parentShape['s'] = _deepCloneJson(ov['s']);
        if (ov.containsKey('e')) parentShape['e'] = _deepCloneJson(ov['e']);
      }
    }

    void walk(Object? node) {
      if (node is Map<String, Object?>) {
        final Object? sid = node['sid'];
        // 1. Gradient rules targeting `gf`/`gs`, `g`, or `g.k`
        if (gradientOverrideBySid.isNotEmpty) {
          final Object? gChild = node['g'];
          if (gChild is Map<String, Object?>) {
            final Object? shapeSid = node['sid'];
            final Object? gSid = gChild['sid'];
            final Object? gkChild = gChild['k'];
            final Object? gkSid =
                gkChild is Map<String, Object?> ? gkChild['sid'] : null;
            final Map<String, Object?>? gradOv =
                (shapeSid is String ? gradientOverrideBySid[shapeSid] : null) ??
                    (gSid is String ? gradientOverrideBySid[gSid] : null) ??
                    (gkSid is String ? gradientOverrideBySid[gkSid] : null);
            if (gradOv != null) {
              applyGradientToG(gChild, gradOv, parentShape: node);
            }
          }
        }

        // 2. Text rules targeting text layer (`ty == 5`), `t`, or `t.d`
        if (textRuleBySid.isNotEmpty && sid is String) {
          final Map<String, Object?>? textRule = textRuleBySid[sid];
          if (textRule != null) {
            if (_int(node['ty'], -1) == 5 &&
                node['t'] is Map<String, Object?> &&
                (node['t'] as Map<String, Object?>)['d']
                    is Map<String, Object?>) {
              _applyTextRuleToDocProp(
                (node['t'] as Map<String, Object?>)['d']
                    as Map<String, Object?>,
                textRule,
              );
            } else if (node['d'] is Map<String, Object?>) {
              _applyTextRuleToDocProp(
                node['d'] as Map<String, Object?>,
                textRule,
              );
            } else {
              _applyTextRuleToDocProp(node, textRule);
            }
          }
        }

        // 3. Image rules targeting an image layer (`ty == 2`) directly by `sid`
        if (imageRuleBySid.isNotEmpty &&
            sid is String &&
            _int(node['ty'], -1) == 2 &&
            imageRuleBySid.containsKey(sid)) {
          final String refId = (node['refId'] ?? '').toString();
          final Map<String, Object?>? targetAsset = imageAssetsById[refId];
          if (targetAsset != null) {
            _applyImageRuleToAsset(targetAsset, imageRuleBySid[sid]!);
          }
        }

        // 4. Standard property rules (`Color`, `Scalar`, `Vector`, `Position`)
        if (sid is String && propOverrideBySid.containsKey(sid)) {
          final Map<String, Object?> ov = propOverrideBySid[sid]!;
          node['a'] = ov['a'];
          node['k'] = _deepCloneJson(ov['k']);
          node.remove('s');
          node.remove('x');
          node.remove('y');
        }
        for (final Object? v in node.values) {
          walk(v);
        }
      } else if (node is List<Object?>) {
        for (final Object? item in node) {
          walk(item);
        }
      }
    }

    walk(lottieRoot);
  }

  static Map<String, Object?>? _themeRuleToLottieProperty(
    String type,
    Map<String, Object?> rule,
  ) {
    final String lowerType = type.toLowerCase();

    Object? normalizeVal(Object? v) {
      if (lowerType == 'color') {
        final List<double>? parsed = _parseThemeColor(v);
        if (parsed != null) return parsed;
        if (v is List<Object?> && v.length == 3) {
          return <Object?>[v[0], v[1], v[2], 1.0];
        }
        return v;
      }
      if (lowerType == 'scalar' && v is num) {
        return v.toDouble();
      }
      return v;
    }

    final Object? kfsRaw = rule['keyframes'];
    if (kfsRaw is List<Object?> && kfsRaw.isNotEmpty) {
      final List<Object?> lottieKfs = <Object?>[];
      for (final Object? rawKf in kfsRaw) {
        if (rawKf is! Map<String, Object?>) continue;
        final double t = _num(rawKf['frame'], 0.0);
        final Object? nv = normalizeVal(rawKf['value']);
        final List<Object?> sVal = nv is List<Object?>
            ? nv
            : <Object?>[nv is num ? nv.toDouble() : 0.0];
        final Map<String, Object?> kf = <String, Object?>{
          't': t,
          's': sVal,
        };
        if (rawKf['hold'] == true || rawKf['hold'] == 1) {
          kf['h'] = 1;
        }
        final Object? outT = rawKf['outTangent'];
        if (outT is Map<String, Object?>) {
          kf['o'] = <String, Object?>{
            'x': outT['x'] ?? 0.0,
            'y': outT['y'] ?? 0.0,
          };
        }
        final Object? inT = rawKf['inTangent'];
        if (inT is Map<String, Object?>) {
          kf['i'] = <String, Object?>{
            'x': inT['x'] ?? 1.0,
            'y': inT['y'] ?? 1.0,
          };
        }
        final Object? valOutT = rawKf['valueOutTangent'];
        if (valOutT is List<Object?>) {
          kf['to'] = valOutT;
        }
        final Object? valInT = rawKf['valueInTangent'];
        if (valInT is List<Object?>) {
          kf['ti'] = valInT;
        }
        lottieKfs.add(kf);
      }
      if (lottieKfs.isNotEmpty) {
        return <String, Object?>{'a': 1, 'k': lottieKfs};
      }
    }

    if (rule.containsKey('value')) {
      return <String, Object?>{'a': 0, 'k': normalizeVal(rule['value'])};
    }
    return null;
  }

  static PointerListenerEvent? _parseDotLottiePointerEvent(String? rawType) {
    if (rawType == null || rawType.isEmpty) return null;
    return switch (rawType.toLowerCase()) {
      'pointerdown' || 'onpointerdown' => PointerListenerEvent.pointerDown,
      'pointerup' || 'onpointerup' => PointerListenerEvent.pointerUp,
      'pointerenter' || 'onpointerenter' => PointerListenerEvent.pointerEnter,
      'pointerexit' || 'onpointerexit' => PointerListenerEvent.pointerExit,
      'pointermove' || 'onpointermove' => PointerListenerEvent.pointerMove,
      'click' || 'onclick' => PointerListenerEvent.click,
      _ => null,
    };
  }

  static ConditionOp _parseDotLottieConditionOp(String? rawOp) {
    return switch ((rawOp ?? 'equal').toLowerCase()) {
      'notequal' || '!=' || 'neq' => ConditionOp.notEqual,
      'lessthan' || '<' || 'lt' => ConditionOp.lessThan,
      'lessthanorequal' || '<=' || 'lte' => ConditionOp.lessThanOrEqual,
      'greaterthan' || '>' || 'gt' => ConditionOp.greaterThan,
      'greaterthanorequal' || '>=' || 'gte' => ConditionOp.greaterThanOrEqual,
      _ => ConditionOp.equal,
    };
  }

  /// Lowers a dotLottie v2 state machine JSON (`s/<id>.json` / `states/<id>.json`)
  /// into an [IrStateMachine].
  static IrStateMachine? _compileDotLottieStateMachine(
    IrDocument doc,
    String smId,
    Map<String, Object?> smJson, {
    required Map<String, int> animIndexById,
    required Map<String, int> compIndexByAnimId,
    required Map<(int, String), int> markerIndexByCompAndName,
    required Map<String, int> markerIndexByName,
  }) {
    final List<Object?> rawStates = _list(smJson['states']);
    if (rawStates.isEmpty) return null;

    final List<IrStateMachineInput> inputs = <IrStateMachineInput>[];
    final Map<String, int> inputIndexByName = <String, int>{};
    // Maps each dotLottie String input name -> deterministic numeric code per string value.
    final Map<String, Map<String, double>> stringCodesByInput =
        <String, Map<String, double>>{};

    double codeForStringInput(String inputName, String value) {
      final Map<String, double> table =
          stringCodesByInput.putIfAbsent(inputName, () => <String, double>{});
      return table.putIfAbsent(value, () => table.length.toDouble());
    }

    int ensureInput(
      String name,
      StateMachineInputKind kind, {
      bool defaultBool = false,
      double defaultNumber = 0.0,
    }) {
      final int? existing = inputIndexByName[name];
      if (existing != null) return existing;
      final int idx = inputs.length;
      inputs.add(
        IrStateMachineInput(
          name: name,
          kind: kind,
          defaultBool: defaultBool,
          defaultNumber: defaultNumber,
        ),
      );
      inputIndexByName[name] = idx;
      return idx;
    }

    // 1. Parse declared inputs (`Boolean`, `Numeric`, `String`, `Event`/`Trigger`).
    final Object? rawInputs = smJson['inputs'];
    final List<Map<String, Object?>> inputEntries = <Map<String, Object?>>[];
    if (rawInputs is List<Object?>) {
      for (final Object? item in rawInputs) {
        if (item is Map<String, Object?>) inputEntries.add(item);
      }
    } else if (rawInputs is Map<String, Object?>) {
      rawInputs.forEach((String key, Object? val) {
        if (val is Map<String, Object?>) {
          final Map<String, Object?> copy = Map<String, Object?>.of(val);
          copy.putIfAbsent('name', () => key);
          inputEntries.add(copy);
        }
      });
    }
    for (final Map<String, Object?> inp in inputEntries) {
      final String name = (inp['name'] ?? inp['id'] ?? '').toString();
      if (name.isEmpty) continue;
      final String type = (inp['type'] ?? '').toString().toLowerCase();
      switch (type) {
        case 'boolean' || 'bool':
          final Object? v = inp['value'];
          ensureInput(
            name,
            StateMachineInputKind.boolean,
            defaultBool: v == true || v == 1,
          );
        case 'numeric' || 'number':
          ensureInput(
            name,
            StateMachineInputKind.number,
            defaultNumber: _num(inp['value'], 0.0),
          );
        case 'string':
          final String defStr = (inp['value'] ?? '').toString();
          final double code = codeForStringInput(name, defStr);
          ensureInput(
            name,
            StateMachineInputKind.number,
            defaultNumber: code,
          );
        case 'event' || 'trigger':
          ensureInput(name, StateMachineInputKind.trigger);
        default:
          // Infer type from value if omitted
          final Object? v = inp['value'];
          if (v is bool) {
            ensureInput(name, StateMachineInputKind.boolean, defaultBool: v);
          } else if (v is num) {
            ensureInput(
              name,
              StateMachineInputKind.number,
              defaultNumber: v.toDouble(),
            );
          } else if (v is String) {
            final double code = codeForStringInput(name, v);
            ensureInput(
              name,
              StateMachineInputKind.number,
              defaultNumber: code,
            );
          } else {
            ensureInput(name, StateMachineInputKind.trigger);
          }
      }
    }

    int resolveAnimationForState(Map<String, Object?> st) {
      final String? animId = (st['animation'] ?? st['animationId'])?.toString();
      final String? markerName = (st['marker'] ?? st['segment'])?.toString();
      int? resolvedComp;
      int? resolvedAnim;
      if (animId != null && animId.isNotEmpty) {
        resolvedAnim = animIndexById[animId];
        resolvedComp = compIndexByAnimId[animId];
        if (resolvedAnim == null) {
          for (int i = 0; i < doc.animations.length; i++) {
            if (doc.animations[i].name == animId) {
              resolvedAnim = i;
              resolvedComp = doc.animations[i].compositionIndex;
              break;
            }
          }
        }
      }
      if (markerName != null && markerName.isNotEmpty) {
        final int? mIdx = (resolvedComp != null
                ? markerIndexByCompAndName[(resolvedComp, markerName)]
                : null) ??
            markerIndexByName[markerName];
        if (mIdx != null) {
          resolvedAnim = mIdx;
        }
      }
      resolvedAnim ??= doc.animations.isNotEmpty ? 0 : null;
      if (resolvedAnim == null || resolvedAnim >= doc.animations.length) {
        return 0;
      }

      // If the PlaybackState requests a different loopMode than the base clip,
      // clone a lightweight clip variant so the primary clip is not mutated.
      final Object? loopRaw = st['loop'];
      final bool? loopFlag =
          loopRaw is bool ? loopRaw : (loopRaw is num ? loopRaw != 0 : null);
      final String modeStr = (st['mode'] ?? '').toString().toLowerCase();
      AnimationLoopMode? desiredLoop;
      if (modeStr == 'bounce' || modeStr == 'reversebounce') {
        desiredLoop = AnimationLoopMode.pingPong;
      } else if (loopFlag == false) {
        desiredLoop = AnimationLoopMode.oneShot;
      } else if (loopFlag == true) {
        desiredLoop = AnimationLoopMode.loop;
      }
      final IrAnimation baseClip = doc.animations[resolvedAnim];
      if (desiredLoop != null && baseClip.loopMode != desiredLoop) {
        final String stName = (st['name'] ?? 'state').toString();
        final int cloneIdx = doc.animations.length;
        doc.animations.add(
          IrAnimation(
            name: '${baseClip.name ?? 'clip'}_$stName',
            compositionIndex: baseClip.compositionIndex,
            fps: baseClip.fps,
            inPoint: baseClip.inPoint,
            outPoint: baseClip.outPoint,
            loopMode: desiredLoop,
            speed: baseClip.speed,
            tracks: _cloneTracks(baseClip.tracks),
          ),
        );
        return cloneIdx;
      }
      return resolvedAnim;
    }

    // 2. Build states (index 0 is always Entry).
    final List<IrState> states = <IrState>[
      IrState(kind: StateKind.entry, name: 'Entry'),
    ];
    final Map<String, int> stateIndexByName = <String, int>{};
    final Map<int, int> loopCountByStateIdx = <int, int>{};
    int? firstPlaybackIdx;
    int primaryCompIndex = 0;

    List<String> extractActionEvents(Object? rawActions) {
      final List<String> evs = <String>[];
      for (final Object? act in _list(rawActions)) {
        if (act is! Map<String, Object?>) continue;
        final String aType = (act['type'] ?? '').toString().toLowerCase();
        if (aType == 'firecustomevent' || aType == 'fireevent') {
          final String ev = (act['value'] ?? act['name'] ?? '').toString();
          if (ev.isNotEmpty) evs.add(ev);
        }
      }
      return evs;
    }

    for (final Object? rawSt in rawStates) {
      if (rawSt is! Map<String, Object?>) continue;
      final String name = (rawSt['name'] ?? '').toString();
      final String type =
          (rawSt['type'] ?? 'PlaybackState').toString().toLowerCase();
      final int stateIdx = states.length;
      if (name.isNotEmpty) {
        stateIndexByName[name] = stateIdx;
      }
      final List<String> enterEvs = extractActionEvents(rawSt['entryActions']);
      final List<String> exitEvs = extractActionEvents(rawSt['exitActions']);

      if (type == 'globalstate' || type == 'any') {
        states.add(
          IrState(
            kind: StateKind.any,
            name: name.isNotEmpty ? name : 'GlobalState',
            enterEvents: enterEvs,
            exitEvents: exitEvs,
          ),
        );
      } else if (type == 'finalstate' ||
          type == 'exitstate' ||
          type == 'exit') {
        states.add(
          IrState(
            kind: StateKind.exit,
            name: name.isNotEmpty ? name : 'Exit',
            enterEvents: enterEvs,
            exitEvents: exitEvs,
          ),
        );
      } else {
        final int animIdx = resolveAnimationForState(rawSt);
        double spd = _num(rawSt['speed'], 1.0);
        final String modeStr = (rawSt['mode'] ?? '').toString().toLowerCase();
        if (modeStr == 'reverse' || modeStr == 'reversebounce') {
          spd = spd == 0.0 ? 0.0 : -spd.abs();
        }
        final int loopCount = _int(rawSt['loopCount'], 0);
        if (loopCount > 0) {
          loopCountByStateIdx[stateIdx] = loopCount;
        }
        if (firstPlaybackIdx == null) {
          firstPlaybackIdx = stateIdx;
          if (animIdx < doc.animations.length) {
            primaryCompIndex = doc.animations[animIdx].compositionIndex;
          }
        }
        states.add(
          IrState(
            kind: StateKind.animation,
            name: name.isNotEmpty ? name : 'State_$stateIdx',
            animationIndex: animIdx,
            speed: spd,
            enterEvents: enterEvs,
            exitEvents: exitEvs,
          ),
        );
      }
    }

    int resolveTargetNodeId(String? targetName) {
      if (primaryCompIndex < doc.compositions.length) {
        final List<IrNode> nodes = doc.compositions[primaryCompIndex].nodes;
        if (targetName != null && targetName.isNotEmpty) {
          for (final IrNode n in nodes) {
            if (n.name == targetName) return n.id;
          }
          final String lower = targetName.toLowerCase();
          for (final IrNode n in nodes) {
            if (n.name?.toLowerCase() == lower) return n.id;
          }
        }
      }
      return 0;
    }

    final List<IrStateMachineListener> listeners = <IrStateMachineListener>[];
    final Set<(int, PointerListenerEvent, int)> registeredPointerTriggers =
        <(int, PointerListenerEvent, int)>{};

    int registerPointerEventTrigger(
      PointerListenerEvent ptrEv, {
      String? targetLayerName,
      String? triggerName,
    }) {
      final String name = (triggerName != null && triggerName.isNotEmpty)
          ? triggerName
          : '__dotlottie_${ptrEv.name}';
      final int trigIdx = ensureInput(name, StateMachineInputKind.trigger);
      final int nodeId = resolveTargetNodeId(targetLayerName);
      if (registeredPointerTriggers.add((nodeId, ptrEv, trigIdx))) {
        listeners.add(
          IrStateMachineListener(
            targetNodeId: nodeId,
            event: ptrEv,
            inputIndex: trigIdx,
          ),
        );
      }
      return trigIdx;
    }

    // 3. Entry transition -> initial state.
    final List<IrStateTransition> transitions = <IrStateTransition>[];
    final String? initialName = smJson['initial']?.toString();
    final int? initialIdx =
        (initialName != null ? stateIndexByName[initialName] : null) ??
            firstPlaybackIdx;
    if (initialIdx != null) {
      final IrState initSt = states[initialIdx];
      if (initSt.animationIndex != null &&
          initSt.animationIndex! < doc.animations.length) {
        primaryCompIndex =
            doc.animations[initSt.animationIndex!].compositionIndex;
      }
      transitions.add(
        IrStateTransition(fromStateIndex: 0, toStateIndex: initialIdx),
      );
    }

    // 4. Lower transitions & guards (per-state `transitions[]` + optional top-level `transitions[]`).
    void lowerTransition(int fromIdx, Map<String, Object?> tr) {
      final String toName =
          (tr['toState'] ?? tr['target'] ?? tr['to'] ?? '').toString();
      final int? toIdx = stateIndexByName[toName];
      if (toIdx == null) return;

      final List<IrTransitionCondition> conds = <IrTransitionCondition>[];
      bool hasExitTime = false;
      double exitTimeNorm = 1.0;
      final int stateLoopCount = loopCountByStateIdx[fromIdx] ?? 0;

      // Direct transition-level `onComplete` / `type: OnComplete` / `event`
      final String trType = (tr['type'] ?? '').toString();
      final String? trEvent = tr['event']?.toString();
      final String? trTarget = (tr['target'] ?? tr['layerName'])?.toString();
      if (tr['onComplete'] == true ||
          trType.toLowerCase() == 'oncomplete' ||
          trEvent?.toLowerCase() == 'oncomplete') {
        hasExitTime = true;
        exitTimeNorm = stateLoopCount > 0 ? stateLoopCount.toDouble() : 1.0;
      } else if (trEvent != null && trEvent.isNotEmpty) {
        final PointerListenerEvent? ptrEv =
            _parseDotLottiePointerEvent(trEvent);
        if (ptrEv != null) {
          final int trigIdx = registerPointerEventTrigger(
            ptrEv,
            targetLayerName: trTarget,
            triggerName: trEvent,
          );
          conds.add(
            IrTransitionCondition(
              inputIndex: trigIdx,
              op: ConditionOp.equal,
              boolValue: true,
            ),
          );
        } else {
          final int trigIdx =
              ensureInput(trEvent, StateMachineInputKind.trigger);
          conds.add(
            IrTransitionCondition(
              inputIndex: trigIdx,
              op: ConditionOp.equal,
              boolValue: true,
            ),
          );
        }
      } else {
        final PointerListenerEvent? typePtrEv =
            _parseDotLottiePointerEvent(trType);
        if (typePtrEv != null) {
          final int trigIdx = registerPointerEventTrigger(
            typePtrEv,
            targetLayerName: trTarget,
            triggerName: trType,
          );
          conds.add(
            IrTransitionCondition(
              inputIndex: trigIdx,
              op: ConditionOp.equal,
              boolValue: true,
            ),
          );
        }
      }

      for (final Object? rawGuard in _list(tr['guards'])) {
        if (rawGuard is! Map<String, Object?>) continue;
        final String gType = (rawGuard['type'] ?? '').toString().toLowerCase();
        final String inputName = (rawGuard['inputName'] ??
                rawGuard['input'] ??
                rawGuard['event'] ??
                '')
            .toString();
        final ConditionOp op = _parseDotLottieConditionOp(
          (rawGuard['conditionType'] ?? rawGuard['op'])?.toString(),
        );
        final Object? cmp = rawGuard['compareTo'] ?? rawGuard['value'];

        if (gType == 'boolean' || gType == 'bool') {
          if (inputName.isEmpty) continue;
          final int inpIdx =
              ensureInput(inputName, StateMachineInputKind.boolean);
          conds.add(
            IrTransitionCondition(
              inputIndex: inpIdx,
              op: op == ConditionOp.notEqual
                  ? ConditionOp.notEqual
                  : ConditionOp.equal,
              boolValue: cmp == true || cmp == 1,
            ),
          );
        } else if (gType == 'numeric' || gType == 'number') {
          if (inputName.isEmpty) continue;
          final int inpIdx =
              ensureInput(inputName, StateMachineInputKind.number);
          conds.add(
            IrTransitionCondition(
              inputIndex: inpIdx,
              op: op,
              numberValue: _num(cmp, 0.0),
            ),
          );
        } else if (gType == 'string') {
          if (inputName.isEmpty) continue;
          final int inpIdx =
              ensureInput(inputName, StateMachineInputKind.number);
          final double code =
              codeForStringInput(inputName, (cmp ?? '').toString());
          conds.add(
            IrTransitionCondition(
              inputIndex: inpIdx,
              op: op == ConditionOp.notEqual
                  ? ConditionOp.notEqual
                  : ConditionOp.equal,
              numberValue: code,
            ),
          );
        } else if (gType == 'event' || gType == 'trigger') {
          final String evName =
              inputName.isNotEmpty ? inputName : (cmp?.toString() ?? '');
          if (evName.toLowerCase() == 'oncomplete') {
            hasExitTime = true;
            exitTimeNorm = stateLoopCount > 0 ? stateLoopCount.toDouble() : 1.0;
          } else if (evName.isNotEmpty) {
            final PointerListenerEvent? ptrEv =
                _parseDotLottiePointerEvent(evName);
            if (ptrEv != null) {
              final int trigIdx = registerPointerEventTrigger(
                ptrEv,
                targetLayerName: (rawGuard['target'] ?? trTarget)?.toString(),
                triggerName: evName,
              );
              conds.add(
                IrTransitionCondition(
                  inputIndex: trigIdx,
                  op: ConditionOp.equal,
                  boolValue: true,
                ),
              );
            } else {
              final int trigIdx =
                  ensureInput(evName, StateMachineInputKind.trigger);
              conds.add(
                IrTransitionCondition(
                  inputIndex: trigIdx,
                  op: ConditionOp.equal,
                  boolValue: true,
                ),
              );
            }
          }
        }
      }

      final double durSec = _num(tr['duration'], 0.0);
      bool hasCubic = false;
      double ex1 = 0.0, ey1 = 0.0, ex2 = 1.0, ey2 = 1.0;
      final List<Object?> easing = _list(tr['easing']);
      if (easing.length >= 4) {
        hasCubic = true;
        ex1 = _num(easing[0], 0.0);
        ey1 = _num(easing[1], 0.0);
        ex2 = _num(easing[2], 1.0);
        ey2 = _num(easing[3], 1.0);
      }

      transitions.add(
        IrStateTransition(
          fromStateIndex: fromIdx,
          toStateIndex: toIdx,
          durationSeconds: durSec,
          hasExitTime: hasExitTime,
          exitTimeNormalized: exitTimeNorm,
          hasCubicEasing: hasCubic,
          easingX1: ex1,
          easingY1: ey1,
          easingX2: ex2,
          easingY2: ey2,
          conditions: conds,
        ),
      );
    }

    for (final Object? rawSt in rawStates) {
      if (rawSt is! Map<String, Object?>) continue;
      final String name = (rawSt['name'] ?? '').toString();
      final int? fromIdx = stateIndexByName[name];
      if (fromIdx == null) continue;
      for (final Object? rawTr in _list(rawSt['transitions'])) {
        if (rawTr is Map<String, Object?>) {
          lowerTransition(fromIdx, rawTr);
        }
      }
    }
    for (final Object? rawTr in _list(smJson['transitions'])) {
      if (rawTr is! Map<String, Object?>) continue;
      final String fromName =
          (rawTr['fromState'] ?? rawTr['from'] ?? '').toString();
      final int? fromIdx = stateIndexByName[fromName];
      if (fromIdx != null) {
        lowerTransition(fromIdx, rawTr);
      }
    }

    // 5. Lower pointer listeners (`listeners[]` and `interactions[]`).
    final List<Object?> rawListeners = <Object?>[
      ..._list(smJson['listeners']),
      ..._list(smJson['interactions']),
    ];
    for (final Object? rawLst in rawListeners) {
      if (rawLst is! Map<String, Object?>) continue;
      final String lType = (rawLst['type'] ?? '').toString();
      final PointerListenerEvent? ptrEv = _parseDotLottiePointerEvent(lType);
      if (ptrEv == null) continue;
      final String? targetName =
          (rawLst['target'] ?? rawLst['layerName'])?.toString();
      final int nodeId = resolveTargetNodeId(targetName);

      final List<Object?> actions = _list(rawLst['actions']);
      if (actions.isEmpty) {
        // Inline listener without `actions` array: e.g., `inputName` directly on listener
        final String inpName = (rawLst['inputName'] ?? '').toString();
        if (inpName.isNotEmpty) {
          final int inpIdx =
              ensureInput(inpName, StateMachineInputKind.trigger);
          listeners.add(
            IrStateMachineListener(
              targetNodeId: nodeId,
              event: ptrEv,
              inputIndex: inpIdx,
            ),
          );
        }
        continue;
      }

      for (final Object? rawAct in actions) {
        if (rawAct is! Map<String, Object?>) continue;
        final String aType = (rawAct['type'] ?? '').toString().toLowerCase();
        final String inpName =
            (rawAct['inputName'] ?? rawAct['input'] ?? '').toString();
        switch (aType) {
          case 'toggle':
            if (inpName.isEmpty) break;
            final int idx = ensureInput(inpName, StateMachineInputKind.boolean);
            listeners.add(
              IrStateMachineListener(
                targetNodeId: nodeId,
                event: ptrEv,
                inputIndex: idx,
                toggleBool: true,
              ),
            );
          case 'setboolean' || 'setbool':
            if (inpName.isEmpty) break;
            final int idx = ensureInput(inpName, StateMachineInputKind.boolean);
            final Object? v = rawAct['value'];
            listeners.add(
              IrStateMachineListener(
                targetNodeId: nodeId,
                event: ptrEv,
                inputIndex: idx,
                boolValue: v == true || v == 1,
              ),
            );
          case 'setnumeric' || 'setnumber':
            if (inpName.isEmpty) break;
            final int idx = ensureInput(inpName, StateMachineInputKind.number);
            listeners.add(
              IrStateMachineListener(
                targetNodeId: nodeId,
                event: ptrEv,
                inputIndex: idx,
                numberValue: _num(rawAct['value'], 0.0),
              ),
            );
          case 'setstring':
            if (inpName.isEmpty) break;
            final int idx = ensureInput(inpName, StateMachineInputKind.number);
            final double code = codeForStringInput(
              inpName,
              (rawAct['value'] ?? '').toString(),
            );
            listeners.add(
              IrStateMachineListener(
                targetNodeId: nodeId,
                event: ptrEv,
                inputIndex: idx,
                numberValue: code,
              ),
            );
          case 'fire' || 'trigger':
            if (inpName.isEmpty) break;
            final int idx = ensureInput(inpName, StateMachineInputKind.trigger);
            listeners.add(
              IrStateMachineListener(
                targetNodeId: nodeId,
                event: ptrEv,
                inputIndex: idx,
              ),
            );
          case 'firecustomevent' || 'fireevent':
            final String evName =
                (rawAct['value'] ?? rawAct['name'] ?? '').toString();
            if (evName.isNotEmpty) {
              listeners.add(
                IrStateMachineListener(
                  targetNodeId: nodeId,
                  event: ptrEv,
                  inputIndex: kNoResourceId,
                  fireEventName: evName,
                ),
              );
            }
          default:
            if (inpName.isNotEmpty) {
              final int idx =
                  ensureInput(inpName, StateMachineInputKind.trigger);
              listeners.add(
                IrStateMachineListener(
                  targetNodeId: nodeId,
                  event: ptrEv,
                  inputIndex: idx,
                ),
              );
            }
        }
      }
    }

    return IrStateMachine(
      name: (smJson['id'] as String?) ?? (smJson['name'] as String?) ?? smId,
      compositionIndex: primaryCompIndex,
      inputs: inputs,
      layers: <IrStateMachineLayer>[
        IrStateMachineLayer(
          name: 'default',
          states: states,
          transitions: transitions,
        ),
      ],
      listeners: listeners,
    );
  }

  static IrKeyframe _cloneKeyframe(IrKeyframe kf) => IrKeyframe(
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

  static List<IrTrack> _cloneTracks(List<IrTrack> tracks) => <IrTrack>[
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
  static List<IrTrack> _sliceTracksForMarkerRange(
    List<IrTrack> tracks,
    double mIn,
    double mOut,
  ) {
    final List<IrTrack> sliced = <IrTrack>[];
    for (final IrTrack tr in tracks) {
      final List<IrKeyframe> kfs = tr.keyframes;
      if (kfs.isEmpty) continue;
      bool isSorted = true;
      for (int i = 1; i < kfs.length; i++) {
        if (kfs[i].frame < kfs[i - 1].frame) {
          isSorted = false;
          break;
        }
      }
      final List<IrKeyframe> selected = <IrKeyframe>[];
      if (!isSorted || kfs.length <= 1) {
        for (final IrKeyframe kf in kfs) {
          selected.add(_cloneKeyframe(kf));
        }
      } else {
        int? lastBeforeOrAt;
        int? firstAtOrAfter;
        for (int i = 0; i < kfs.length; i++) {
          final double f = kfs[i].frame;
          if (f <= mIn) {
            lastBeforeOrAt = i;
          }
          if (firstAtOrAfter == null && f >= mOut) {
            firstAtOrAfter = i;
          }
        }
        final int startIdx = lastBeforeOrAt ?? 0;
        final int endIdx = firstAtOrAfter ?? (kfs.length - 1);
        final int lo = math.min(startIdx, endIdx);
        final int hi = math.max(startIdx, endIdx);
        for (int i = lo; i <= hi; i++) {
          selected.add(_cloneKeyframe(kfs[i]));
        }
      }
      sliced.add(
        IrTrack(
          targetKind: tr.targetKind,
          compositionIndex: tr.compositionIndex,
          targetId: tr.targetId,
          property: tr.property,
          valueType: tr.valueType,
          keyframes: selected,
        ),
      );
    }
    return sliced;
  }

  static Object? _deepCloneJson(Object? value) {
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
  static Map<String, Object?> _applyLottieSlots(
    Map<String, Object?> lottieRoot,
  ) {
    final Object? rawSlots = lottieRoot['slots'];
    if (rawSlots is! Map<String, Object?> || rawSlots.isEmpty) {
      return lottieRoot;
    }
    final Map<String, Map<String, Object?>> slotProps =
        <String, Map<String, Object?>>{};
    rawSlots.forEach((String sid, Object? val) {
      if (val is Map<String, Object?> && val['p'] is Map<String, Object?>) {
        slotProps[sid] = val['p'] as Map<String, Object?>;
      }
    });
    if (slotProps.isEmpty) return lottieRoot;

    Object? walk(Object? node, {bool skipSlots = false}) {
      if (node is Map<String, Object?>) {
        final Object? sid = node['sid'];
        final Map<String, Object?>? sp = sid is String ? slotProps[sid] : null;
        Map<String, Object?>? copy;
        if (sp != null) {
          copy = Map<String, Object?>.of(node);
          if (_isSplitVec2(sp)) {
            copy['s'] = true;
            if (sp.containsKey('x')) copy['x'] = _deepCloneJson(sp['x']);
            if (sp.containsKey('y')) copy['y'] = _deepCloneJson(sp['y']);
            copy.remove('a');
            copy.remove('k');
          } else {
            if (sp.containsKey('a')) copy['a'] = _deepCloneJson(sp['a']);
            if (sp.containsKey('k')) copy['k'] = _deepCloneJson(sp['k']);
            copy.remove('s');
            copy.remove('x');
            copy.remove('y');
          }
        }
        node.forEach((String key, Object? v) {
          if (skipSlots && key == 'slots') return;
          if (sp != null &&
              (key == 'a' ||
                  key == 'k' ||
                  key == 's' ||
                  key == 'x' ||
                  key == 'y')) {
            return;
          }
          final Object? updated = walk(v);
          if (!identical(updated, v)) {
            copy ??= Map<String, Object?>.of(node);
            copy![key] = updated;
          }
        });
        return copy ?? node;
      } else if (node is List<Object?>) {
        List<Object?>? copy;
        for (int i = 0; i < node.length; i++) {
          final Object? item = node[i];
          final Object? updated = walk(item);
          if (!identical(updated, item)) {
            copy ??= List<Object?>.of(node);
            copy[i] = updated;
          }
        }
        return copy ?? node;
      }
      return node;
    }

    return walk(lottieRoot, skipSlots: true)! as Map<String, Object?>;
  }

  /// Compiles a decoded Lottie JSON map into an [IrDocument].
  IrDocument compileMap(
    Map<String, Object?> root, {
    Map<String, Uint8List>? archiveImages,
    Map<String, Uint8List>? archiveFonts,
    String sourceFormat = 'lottie',
  }) {
    final Map<String, Object?> effectiveRoot = _applyLottieSlots(root);
    final double w = _num(effectiveRoot['w'], 512.0);
    final double h = _num(effectiveRoot['h'], 512.0);
    final double fps = _num(effectiveRoot['fr'], 60.0);
    final double ip = _num(effectiveRoot['ip'], 0.0);
    final double op = _num(effectiveRoot['op'], 60.0);

    final IrDocument doc = IrDocument(
      width: w,
      height: h,
      fps: fps,
      inPoint: ip,
      outPoint: op,
      sourceFormat: sourceFormat,
    );

    _compileRootIntoDocument(
      doc,
      effectiveRoot,
      archiveImages: archiveImages,
      archiveFonts: archiveFonts,
    );

    return doc;
  }

  ({int compIndex, int animIndex, Map<String, int> markerAnimIndices})
      _compileRootIntoDocument(
    IrDocument doc,
    Map<String, Object?> effectiveRoot, {
    String? animationNameOverride,
    double speed = 1.0,
    AnimationLoopMode loopMode = AnimationLoopMode.loop,
    Map<String, Uint8List>? archiveImages,
    Map<String, Uint8List>? archiveFonts,
  }) {
    final double w = _num(effectiveRoot['w'], 512.0);
    final double h = _num(effectiveRoot['h'], 512.0);
    final double fps = _num(effectiveRoot['fr'], 60.0);
    final double ip = _num(effectiveRoot['ip'], 0.0);
    final double op = _num(effectiveRoot['op'], 60.0);

    final int rootCompIdx = doc.compositions.length;
    final IrComposition rootComp = IrComposition(
      name: animationNameOverride ?? (effectiveRoot['nm'] as String?) ?? 'root',
      width: w,
      height: h,
    );
    doc.compositions.add(rootComp);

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

    final _LottieContext ctx = _LottieContext(doc: doc, anim: mainAnim);

    // Prepare lookup helpers for dotLottie embedded fonts (`f/*.ttf`, `f/*.otf`)
    final Map<String, (String normPath, Uint8List bytes)> fontLookup =
        <String, (String, Uint8List)>{};
    if (archiveFonts != null && archiveFonts.isNotEmpty) {
      for (final MapEntry<String, Uint8List> e in archiveFonts.entries) {
        final String norm = _normArchivePath(e.key);
        final int slash = norm.lastIndexOf('/');
        final String base = slash >= 0 ? norm.substring(slash + 1) : norm;
        final int dot = base.lastIndexOf('.');
        final String stem = dot > 0 ? base.substring(0, dot) : base;
        final (String, Uint8List) rec = (norm, e.value);
        fontLookup[norm.toLowerCase()] = rec;
        fontLookup.putIfAbsent(base.toLowerCase(), () => rec);
        fontLookup.putIfAbsent(stem.toLowerCase(), () => rec);
      }
    }
    final Set<String> registeredFontNames = <String>{
      for (final IrFontAsset existing in doc.fonts) existing.name,
    };
    final Set<String> consumedArchiveFonts = <String>{};

    // Index embedded fonts (`fonts.list`) and vector glyphs (`chars`) for H-LOT-3/4
    final Map<String, Object?>? fontsMap =
        effectiveRoot['fonts'] as Map<String, Object?>?;
    for (final Object? rawFont in _list(fontsMap?['list'])) {
      if (rawFont is! Map<String, Object?>) continue;
      final String fName = (rawFont['fName'] as String?) ?? '';
      final String fFamily = (rawFont['fFamily'] as String?) ?? fName;
      final String fStyle = (rawFont['fStyle'] as String?) ?? 'Regular';
      final String fPath = (rawFont['fPath'] as String?) ?? '';
      if (fName.isNotEmpty) {
        ctx.fontInfoByName[fName] = (fFamily, fStyle);
      }
      final String regName = fFamily.isNotEmpty ? fFamily : fName;
      if (regName.isNotEmpty) {
        Uint8List? fontBytes = fPath.isNotEmpty ? _decodeDataUri(fPath) : null;
        if (fontBytes == null && fontLookup.isNotEmpty) {
          final List<String> candidates = <String>[
            if (fPath.isNotEmpty) _normArchivePath(fPath).toLowerCase(),
            if (fPath.isNotEmpty)
              _normArchivePath(fPath).split('/').last.toLowerCase(),
            if (fName.isNotEmpty) fName.toLowerCase(),
            if (fName.isNotEmpty) '${fName.toLowerCase()}.ttf',
            if (fName.isNotEmpty) '${fName.toLowerCase()}.otf',
            if (fFamily.isNotEmpty) fFamily.toLowerCase(),
            if (fFamily.isNotEmpty) '${fFamily.toLowerCase()}.ttf',
            if (fFamily.isNotEmpty) '${fFamily.toLowerCase()}.otf',
          ];
          for (final String key in candidates) {
            final (String, Uint8List)? hit = fontLookup[key];
            if (hit != null) {
              fontBytes = hit.$2;
              consumedArchiveFonts.add(hit.$1);
              break;
            }
          }
        }
        if (fontBytes != null && registeredFontNames.add(regName)) {
          doc.fonts.add(IrFontAsset(name: regName, bytes: fontBytes));
        }
      }
    }
    // Register any remaining embedded archive font files (`f/*.ttf`, `f/*.otf`)
    // not explicitly referenced in `fonts.list`.
    if (archiveFonts != null && archiveFonts.isNotEmpty) {
      for (final MapEntry<String, Uint8List> e in archiveFonts.entries) {
        final String norm = _normArchivePath(e.key);
        if (consumedArchiveFonts.contains(norm)) continue;
        final int slash = norm.lastIndexOf('/');
        final String base = slash >= 0 ? norm.substring(slash + 1) : norm;
        final int dot = base.lastIndexOf('.');
        final String stem = dot > 0 ? base.substring(0, dot) : base;
        if (stem.isNotEmpty && registeredFontNames.add(stem)) {
          doc.fonts.add(IrFontAsset(name: stem, bytes: e.value));
        }
      }
    }
    for (final Object? rawChar in _list(effectiveRoot['chars'])) {
      if (rawChar is! Map<String, Object?>) continue;
      final String ch = (rawChar['ch'] as String?) ?? '';
      if (ch.isEmpty) continue;
      final String fFamily = (rawChar['fFamily'] as String?) ?? '';
      final String style = (rawChar['style'] as String?) ?? '';
      final double width = _num(rawChar['w'], 50.0);
      final Map<String, Object?>? dataMap =
          rawChar['data'] as Map<String, Object?>?;
      final List<Object?> shapes = _list(dataMap?['shapes']);
      final _LottieGlyph glyph = _LottieGlyph(width: width, shapes: shapes);
      ctx.glyphs[(fFamily, style, ch)] = glyph;
      ctx.glyphsByChar.putIfAbsent(ch, () => glyph);
    }

    // Index assets (images + precomps)
    final List<Object?> assets = _list(effectiveRoot['assets']);
    final List<(int, Map<String, Object?>)> precompDefs =
        <(int, Map<String, Object?>)>[];
    for (final Object? raw in assets) {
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
        final String p = raw['p'] as String;
        final String u = (raw['u'] as String?) ?? '';
        Uint8List? bytes = _decodeDataUri(p);
        if (bytes == null &&
            archiveImages != null &&
            archiveImages.isNotEmpty) {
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
        if (bytes != null) {
          final String lowerP = p.toLowerCase();
          final CodecImageFormat hintFallback =
              (lowerP.endsWith('.jpg') || lowerP.endsWith('.jpeg'))
                  ? CodecImageFormat.jpeg
                  : (lowerP.endsWith('.webp')
                      ? CodecImageFormat.webp
                      : CodecImageFormat.png);
          final (CodecImageFormat fmt, int probedW, int probedH) =
              inspectEncodedImage(
            bytes,
            fallbackFormat: hintFallback,
            fallbackWidth: 64,
            fallbackHeight: 64,
          );
          final double rawW = _num(raw['w'], 0.0);
          final double rawH = _num(raw['h'], 0.0);
          final int imgW = rawW > 0.0 ? rawW.round() : probedW;
          final int imgH = rawH > 0.0 ? rawH.round() : probedH;
          ctx.imageIdByAssetId[id] = doc.images.length;
          doc.images.add(
            IrImageAsset(
              format: fmt,
              width: imgW,
              height: imgH,
              bytes: bytes,
              name: id,
            ),
          );
        }
      }
    }

    // Compile precomps
    for (final (int compIdx, Map<String, Object?> def) in precompDefs) {
      _compileLayers(
        _list(def['layers']),
        compIdx,
        ctx,
      );
    }

    // Compile root layers
    _compileLayers(_list(effectiveRoot['layers']), rootCompIdx, ctx);

    // Lower Lottie `root['markers']` (`[{cm: "intro", tm: 0, dr: 30}, ...]`)
    // into named `IrAnimation` sub-clips clamped to `[ip, op]`.
    final Map<String, int> markerAnimIndices = <String, int>{};
    final double rangeLo = math.min(ip, op);
    final double rangeHi = math.max(ip, op);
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
          compositionIndex: rootCompIdx,
          fps: fps,
          inPoint: mIn,
          outPoint: mOut,
          loopMode: loopMode,
          speed: speed,
          tracks: _sliceTracksForMarkerRange(mainAnim.tracks, mIn, mOut),
        ),
      );
      markerAnimIndices[cm] = markerIdx;
    }

    return (
      compIndex: rootCompIdx,
      animIndex: mainAnimIdx,
      markerAnimIndices: markerAnimIndices,
    );
  }

  static bool _hasMatte3Effect(Map<String, Object?> layer) {
    for (final Object? rawEf in _list(layer['ef'])) {
      if (rawEf is Map<String, Object?> &&
          _int(rawEf['ty'], -1) == 23 &&
          _int(rawEf['en'], 1) != 0) {
        return true;
      }
    }
    return false;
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
    // Lottie layers are listed top-to-bottom (last drawn first); reverse for
    // painter's order while preserving `ind` mapping for parenting & mattes.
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

    // Pre-scan which raw layer indices act as matte sources (`td != 0`, `tp`,
    // implicit `ri - 1`, or Matte3 `ef ty == 23`) so we can isolate them from
    // infinite-range ancestor transform wrappers.
    final Set<int> matteSourceRawIndices = <int>{};
    for (int ri = 0; ri < layers.length; ri++) {
      final Map<String, Object?> layer = layers[ri];
      if (_int(layer['td'], 0) != 0) {
        matteSourceRawIndices.add(ri);
      }
      final int tt = _int(layer['tt'], 0);
      if (tt > 0) {
        if (layer['tp'] != null) {
          final int? mi = rawIndexByInd[_int(layer['tp'], -1)];
          if (mi != null) matteSourceRawIndices.add(mi);
        } else if (ri > 0) {
          matteSourceRawIndices.add(ri - 1);
        }
      } else {
        for (final Object? rawEf in _list(layer['ef'])) {
          if (rawEf is! Map<String, Object?> || _int(rawEf['ty'], -1) != 23) {
            continue;
          }
          if (_int(rawEf['en'], 1) == 0) continue;
          final List<Object?> vals = _list(rawEf['ef']);
          if (vals.isEmpty || vals[0] is! Map<String, Object?>) continue;
          final int matteLayerInd =
              _staticScalar((vals[0] as Map<String, Object?>)['v'], -1).round();
          final int? mi = rawIndexByInd[matteLayerInd];
          if (mi != null && mi != ri) matteSourceRawIndices.add(mi);
        }
      }
    }

    final Map<int, int> nodeIdByLayerInd = <int, int>{};
    final Map<int, int> nodeIdByRawIndex = <int, int>{};
    final Map<int, int> rootNodeIdByRawIndex = <int, int>{};

    // Helper: emits transform-only ancestor wrapper chain for a Lottie layer
    // preserving exact z-order and ensuring parent opacity/ip/op/hd/masks do
    // NOT leak onto child layers (standard After Effects / Lottie semantics).
    // Throws [FormatException] on cyclic `parent` chains.
    int emitParentTransformChain(
      Map<String, Object?> layer,
      int selfInd, {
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
        if (pLayer['ks'] is Map<String, Object?>) {
          _parseTransform(
            pLayer['ks'] as Map<String, Object?>,
            wrapper,
            compIdx,
            ctx,
            includeOpacity: false,
          );
        }
        comp.nodes.add(wrapper);
        parentId = wId;
      }
      return parentId;
    }

    // Traverse in reverse (back-to-front draw order)
    for (int ri = layers.length - 1; ri >= 0; ri--) {
      final Map<String, Object?> layer = layers[ri];
      // Skip non-rendering After Effects guide layers (`guide: true` or `1`).
      // Guide layers remain in `layerByInd` so child layers still inherit their
      // parent transform chain.
      if (layer['guide'] == true || layer['guide'] == 1) {
        continue;
      }
      final int ty = _int(layer['ty'], -1);
      final int ind = _int(layer['ind'], ri);
      final bool hidden = layer['hd'] == true;
      final double ip = _snapFrame(_num(layer['ip'], 0.0));
      final double op = _snapFrame(_num(layer['op'], ctx.doc.outPoint));
      final CodecBlendMode bm = _mapBlendMode(_int(layer['bm'], 0));
      final bool isMatteSource = _int(layer['td'], 0) != 0;
      final double rawLayerSr = _num(layer['sr'], 1.0);
      final double layerSr = rawLayerSr.abs() > 1e-5 ? rawLayerSr : 1.0;

      final List<Map<String, Object?>> rawMasks =
          _list(layer['masksProperties'])
              .whereType<Map<String, Object?>>()
              .where((Map<String, Object?> m) =>
                  ((m['mode'] as String?) ?? 'a') != 'n')
              .toList();
      final bool hasExplicitMatte =
          _int(layer['tt'], 0) > 0 || _hasMatte3Effect(layer);
      final bool hasTranslucentMask = rawMasks.any((Map<String, Object?> m) {
        final Object? oProp = m['o'];
        final double staticOp = _staticScalar(oProp, 100.0) / 100.0;
        final bool animOp =
            oProp is Map<String, Object?> && _isAnimatedProp(oProp);
        return animOp || staticOp < 0.999;
      });
      final bool hasParent = layer['parent'] != null;
      final bool isAnyMatteSource =
          isMatteSource || matteSourceRawIndices.contains(ri);
      // Isolate `matteMode` / `isMatteSource` onto a dedicated root-level group
      // bounded to `[ip, op]` whenever the layer has an ancestor transform
      // wrapper (which uses infinite `[-1e9, 1e9]` bounds) or combines an
      // explicit track matte with translucent/animated masks.
      final bool needMatteHost =
          (hasExplicitMatte && (hasParent || hasTranslucentMask)) ||
              (isAnyMatteSource && hasParent);

      final int firstNodeBefore = comp.nodes.length;
      int baseParentId = -1;
      if (needMatteHost) {
        final int hostId = comp.nodes.length;
        comp.nodes.add(
          IrNode(
            id: hostId,
            kind: NodeKind.group,
            parentId: -1,
            inFrame: ip,
            outFrame: op,
            visible: !hidden,
            isMatteSource: isMatteSource,
          ),
        );
        baseParentId = hostId;
      }

      final int parentWrapperId = emitParentTransformChain(
        layer,
        ind,
        baseParentId: baseParentId,
      );

      final int nodeId = comp.nodes.length;
      nodeIdByLayerInd[ind] = nodeId;
      nodeIdByRawIndex[ri] = nodeId;
      rootNodeIdByRawIndex[ri] = needMatteHost
          ? firstNodeBefore
          : (parentWrapperId >= 0 ? firstNodeBefore : nodeId);

      final NodeKind kind = switch (ty) {
        0 => NodeKind.precomp,
        1 => NodeKind.shape, // solid layer represented as filled rect shape
        2 => NodeKind.image,
        3 => NodeKind.nullNode,
        4 => NodeKind.group, // shape container with child shape nodes
        5 => NodeKind.text,
        _ => NodeKind.group,
      };

      final IrNode node = IrNode(
        id: nodeId,
        kind: kind,
        parentId: parentWrapperId,
        name: layer['nm'] as String?,
        inFrame: ip,
        outFrame: op,
        visible: !hidden,
        blendMode: bm,
        isMatteSource:
            (!needMatteHost && parentWrapperId < 0) ? isMatteSource : false,
      );
      if (isMatteSource && !needMatteHost && parentWrapperId >= 0) {
        comp.nodes[firstNodeBefore].isMatteSource = true;
      }
      // Register `node` in `comp.nodes` immediately so any auxiliary nodes
      // allocated while parsing masks (e.g. translucent mask matte sources)
      // receive distinct sequential node IDs instead of colliding with `nodeId`.
      comp.nodes.add(node);

      // Parse layer transform `ks`
      if (layer['ks'] is Map<String, Object?>) {
        final Map<String, Object?> ksMap = layer['ks'] as Map<String, Object?>;
        _parseTransform(
          ksMap,
          node,
          compIdx,
          ctx,
        );
        if (_int(layer['ao'], 0) == 1) {
          _applyAutoOrient(ksMap, node, compIdx, ctx);
        }
      }

      // Parse masks (`masksProperties`) — H-LOT-7: supports animated mask paths
      // (`pt.a == 1`), mask expansion (`x`) on both static & animated masks,
      // and translucent/animated mask opacity (`o < 100` or `o.a == 1`) on
      // single-mask, multi-mask, and explicit-matte (`tt > 0` / Matte3) layers.
      int? compileMaskPathWithExpansion(Map<String, Object?> rawMask) {
        final int? maskGeomId = _compileShapePathProperty(
          rawMask['pt'] as Map<String, Object?>?,
          PathFillRule.nonZero,
          ctx,
        );
        if (maskGeomId == null) return null;
        final Object? xProp = rawMask['x'];
        if (xProp == null) return maskGeomId;
        final bool xAnim =
            xProp is Map<String, Object?> && _isAnimatedProp(xProp);
        final double staticExp = _staticScalar(xProp, 0.0);
        if (!xAnim && staticExp.abs() <= 1e-4) return maskGeomId;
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

      if (hasTranslucentMask && rawMasks.length == 1) {
        final Map<String, Object?> rawMask = rawMasks.first;
        final Object? oProp = rawMask['o'];
        final double staticOp = _staticScalar(oProp, 100.0) / 100.0;
        final bool animOp =
            oProp is Map<String, Object?> && _isAnimatedProp(oProp);
        final int? maskGeomId = compileMaskPathWithExpansion(rawMask);
        if (maskGeomId != null) {
          // Lower translucent / opacity-animated mask into an alpha-matte source
          // shape node so both VANIM and Flutter GPU composite exact mask opacity!
          final int mPaintId = ctx.doc.paints.length;
          ctx.doc.paints.add(
            IrPaint(
              style: CodecPaintStyle.fill,
              color: 0xFFFFFFFF,
              opacity: staticOp.clamp(0.0, 1.0),
            ),
          );
          if (animOp) {
            _parseScalarProperty(
              oProp,
              TrackTargetKind.paint,
              mPaintId,
              AnimatedProperty.opacity,
              scale: 0.01,
              ctx: ctx,
            );
          }
          final int mNodeId = comp.nodes.length;
          comp.nodes.add(
            IrNode(
              id: mNodeId,
              kind: NodeKind.shape,
              parentId: parentWrapperId,
              inFrame: ip,
              outFrame: op,
              isMatteSource: true,
              transform: node.transform.clone(),
              geometryIds: <int>[maskGeomId],
              paintIds: <int>[mPaintId],
            ),
          );
          // Mirror layer transform tracks (and auto-orient) onto mNodeId since
          // Lottie mask points are authored in layer local space.
          if (layer['ks'] is Map<String, Object?>) {
            final Map<String, Object?> ksMap =
                layer['ks'] as Map<String, Object?>;
            _parseTransform(
              ksMap,
              comp.nodes[mNodeId],
              compIdx,
              ctx,
              includeOpacity: false,
            );
            if (_int(layer['ao'], 0) == 1) {
              _applyAutoOrient(ksMap, comp.nodes[mNodeId], compIdx, ctx);
            }
          }
          final String modeStr = (rawMask['mode'] as String?) ?? 'a';
          final bool inv = (rawMask['inv'] == true) ^ (modeStr == 's');
          node.matteMode = inv ? MatteMode.alphaInverted : MatteMode.alpha;
          node.matteSourceNodeId = mNodeId;
        }
      } else if (hasTranslucentMask && rawMasks.length > 1) {
        // Composite multi-mask matte group supporting translucent & animated
        // per-mask opacity across add (`a`), subtract (`s`), intersect (`i`),
        // and difference (`f`) modes (compatible with `tt > 0` via `matteHost`).
        final int matteGroupId = comp.nodes.length;
        final IrNode matteGroup = IrNode(
          id: matteGroupId,
          kind: NodeKind.group,
          parentId: parentWrapperId,
          inFrame: ip,
          outFrame: op,
          isMatteSource: true,
          transform: node.transform.clone(),
        );
        comp.nodes.add(matteGroup);
        if (layer['ks'] is Map<String, Object?>) {
          final Map<String, Object?> ksMap =
              layer['ks'] as Map<String, Object?>;
          _parseTransform(
            ksMap,
            matteGroup,
            compIdx,
            ctx,
            includeOpacity: false,
          );
          if (_int(layer['ao'], 0) == 1) {
            _applyAutoOrient(ksMap, matteGroup, compIdx, ctx);
          }
        }
        bool hasAnyChild = false;
        final String firstMode = (rawMasks.first['mode'] as String?) ?? 'a';
        final bool firstInv = rawMasks.first['inv'] == true;
        if (firstMode == 's' || (firstMode == 'a' && firstInv)) {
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
          ctx.doc.paints.add(
            IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF),
          );
          comp.nodes.add(
            IrNode(
              id: comp.nodes.length,
              kind: NodeKind.shape,
              parentId: matteGroupId,
              inFrame: ip,
              outFrame: op,
              geometryIds: <int>[bgGid],
              paintIds: <int>[bgPid],
            ),
          );
          hasAnyChild = true;
        }
        for (final Map<String, Object?> rawMask in rawMasks) {
          final int? maskGeomId = compileMaskPathWithExpansion(rawMask);
          if (maskGeomId == null) continue;
          final Object? oProp = rawMask['o'];
          final double staticOp =
              (_staticScalar(oProp, 100.0) / 100.0).clamp(0.0, 1.0);
          final bool animOp =
              oProp is Map<String, Object?> && _isAnimatedProp(oProp);
          final String modeStr = (rawMask['mode'] as String?) ?? 'a';
          final bool inv = rawMask['inv'] == true;
          final CodecBlendMode maskBlend;
          if ((modeStr == 's' && !inv) || (modeStr == 'a' && inv)) {
            maskBlend = CodecBlendMode.dstOut;
          } else if (modeStr == 'i') {
            maskBlend = inv ? CodecBlendMode.dstOut : CodecBlendMode.dstIn;
          } else if (modeStr == 'f') {
            maskBlend = CodecBlendMode.difference;
          } else {
            maskBlend =
                hasAnyChild ? CodecBlendMode.plus : CodecBlendMode.srcOver;
          }
          final int mPaintId = ctx.doc.paints.length;
          ctx.doc.paints.add(
            IrPaint(
              style: CodecPaintStyle.fill,
              color: 0xFFFFFFFF,
              opacity: staticOp,
            ),
          );
          if (animOp) {
            _parseScalarProperty(
              oProp,
              TrackTargetKind.paint,
              mPaintId,
              AnimatedProperty.opacity,
              scale: 0.01,
              ctx: ctx,
            );
          }
          comp.nodes.add(
            IrNode(
              id: comp.nodes.length,
              kind: NodeKind.shape,
              parentId: matteGroupId,
              inFrame: ip,
              outFrame: op,
              blendMode: maskBlend,
              geometryIds: <int>[maskGeomId],
              paintIds: <int>[mPaintId],
            ),
          );
          hasAnyChild = true;
        }
        if (hasAnyChild) {
          node.matteMode = MatteMode.alpha;
          node.matteSourceNodeId = matteGroupId;
        }
      } else {
        for (final Map<String, Object?> rawMask in rawMasks) {
          final String modeStr = (rawMask['mode'] as String?) ?? 'a';
          final MaskMode mode = switch (modeStr) {
            's' => MaskMode.subtract,
            'i' => MaskMode.intersect,
            'f' => MaskMode.difference,
            _ => MaskMode.add,
          };
          final int? maskGeomId = compileMaskPathWithExpansion(rawMask);
          if (maskGeomId != null) {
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
      }

      // Parse layer effects (`ef`) and layer styles (`sy`)
      _parseLayerEffects(_list(layer['ef']), node, ctx, compIdx: compIdx);
      _parseLayerStyles(_list(layer['sy']), node, ctx);

      // Type-specific setup
      switch (ty) {
        case 0: // Precomp
          final String refId = (layer['refId'] ?? '').toString();
          node.precompIndex = ctx.precompIndexById[refId];
          final double st = _snapFrame(_num(layer['st'], 0.0));
          final double sr = layerSr;
          node.precompStartTime = st;
          if (node.precompIndex != null) {
            final int primaryIdx = node.precompIndex!;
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
              } else if ((lw - primaryPc.width).abs() <= 1e-3 &&
                  (lh - primaryPc.height).abs() <= 1e-3) {
                // Matches existing primary composition size
                ctx.precompIndexByIdAndSize[(refId, lw, lh)] = primaryIdx;
              } else if (def != null &&
                  !ctx.activePrecompCloneIds.contains(refId)) {
                // Shared precomp referenced with a different (w, h): isolate in
                // a dedicated IrComposition so sibling references keep their own
                // clipping viewport and shared asset map is never mutated.
                final (String, double, double) sizeKey = (refId, lw, lh);
                final int? existingIdx = ctx.precompIndexByIdAndSize[sizeKey];
                if (existingIdx != null) {
                  node.precompIndex = existingIdx;
                } else {
                  final int cloneIdx = ctx.doc.compositions.length;
                  ctx.doc.compositions.add(
                    IrComposition(
                      name: (def['nm'] as String?) ?? refId,
                      width: lw,
                      height: lh,
                    ),
                  );
                  ctx.precompIndexByIdAndSize[sizeKey] = cloneIdx;
                  ctx.activePrecompCloneIds.add(refId);
                  try {
                    _compileLayers(_list(def['layers']), cloneIdx, ctx);
                  } finally {
                    ctx.activePrecompCloneIds.remove(refId);
                  }
                  node.precompIndex = cloneIdx;
                }
              }
            } else {
              // Layer omits w/h: use the precomp asset's default size, cloning
              // if another layer already resized the primary composition.
              final double defW = _num(def?['w'], ctx.doc.width);
              final double defH = _num(def?['h'], ctx.doc.height);
              if (ctx.precompSizedFromLayer.contains(primaryIdx) &&
                  ((defW - primaryPc.width).abs() > 1e-3 ||
                      (defH - primaryPc.height).abs() > 1e-3) &&
                  def != null &&
                  !ctx.activePrecompCloneIds.contains(refId)) {
                final (String, double, double) sizeKey = (refId, defW, defH);
                final int? existingIdx = ctx.precompIndexByIdAndSize[sizeKey];
                if (existingIdx != null) {
                  node.precompIndex = existingIdx;
                } else {
                  final int cloneIdx = ctx.doc.compositions.length;
                  ctx.doc.compositions.add(
                    IrComposition(
                      name: (def['nm'] as String?) ?? refId,
                      width: defW,
                      height: defH,
                    ),
                  );
                  ctx.precompIndexByIdAndSize[sizeKey] = cloneIdx;
                  ctx.activePrecompCloneIds.add(refId);
                  try {
                    _compileLayers(_list(def['layers']), cloneIdx, ctx);
                  } finally {
                    ctx.activePrecompCloneIds.remove(refId);
                  }
                  node.precompIndex = cloneIdx;
                }
              } else {
                ctx.precompDefaultUsed.add(primaryIdx);
              }
            }
          }
          if (layer['tm'] is Map<String, Object?>) {
            _parseScalarProperty(
              layer['tm'] as Map<String, Object?>,
              TrackTargetKind.node,
              nodeId,
              AnimatedProperty.timeRemap,
              compIdx: compIdx,
              ctx: ctx,
            );
          } else if ((sr - 1.0).abs() > 1e-4 && ctx.doc.fps > 1e-4) {
            // H-LOT-1: Lower precomp time stretch (`subFrame = (frame - st) / sr`)
            // into a linear timeRemap track so VANIM & Flutter GPU both match AE/Lottie.
            final double f0 = ctx.doc.inPoint;
            final double f1 =
                ctx.doc.outPoint > f0 ? ctx.doc.outPoint : f0 + 1.0;
            ctx.anim.tracks.add(
              IrTrack(
                targetKind: TrackTargetKind.node,
                compositionIndex: compIdx,
                targetId: nodeId,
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
        case 1: // Solid color layer
          final double sw = _num(layer['sw'], comp.width);
          final double sh = _num(layer['sh'], comp.height);
          final int color = parseCssColor(layer['sc'] as String?) ?? 0xFFFFFFFF;
          final int gid = ctx.doc.geometries.length;
          ctx.doc.geometries.add(
            IrGeometry(
                kind: GeometryKind.rect, params: <double>[0, 0, sw, sh, 0, 0]),
          );
          final int pid = ctx.doc.paints.length;
          ctx.doc.paints
              .add(IrPaint(style: CodecPaintStyle.fill, color: color));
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
        case 5: // Text layer (compiled after adding `node` so children stay in pre-order)
          break;
      }

      if (ty == 5) {
        _compileTextLayer(layer, node, compIdx, ctx);
      }

      // Shape layer children (`shapes`)
      if (ty == 4 && layer['shapes'] is List<Object?>) {
        _compileShapeItems(
          _list(layer['shapes']),
          nodeId,
          compIdx,
          ctx,
        );
      }
    }

    // Wire track mattes (`tt`: 1=alpha, 2=alphaInv, 3=luma, 4=lumaInv) and
    // Set Matte / Matte3 layer effects (`ef` with `ty == 23`).
    for (int ri = 0; ri < layers.length; ri++) {
      final Map<String, Object?> layer = layers[ri];
      final int? targetNodeId = rootNodeIdByRawIndex[ri];
      if (targetNodeId == null) continue;
      final int tt = _int(layer['tt'], 0);
      if (tt > 0) {
        int? matteNodeId;
        if (layer['tp'] != null) {
          final int tpInd = _int(layer['tp'], -1);
          for (int mi = 0; mi < layers.length; mi++) {
            if (_int(layers[mi]['ind'], mi) == tpInd) {
              matteNodeId = rootNodeIdByRawIndex[mi];
              break;
            }
          }
        } else if (ri > 0) {
          matteNodeId = rootNodeIdByRawIndex[ri - 1];
        }
        if (matteNodeId != null) {
          comp.nodes[targetNodeId].matteMode = switch (tt) {
            1 => MatteMode.alpha,
            2 => MatteMode.alphaInverted,
            3 => MatteMode.luma,
            4 => MatteMode.lumaInverted,
            _ => MatteMode.none,
          };
          comp.nodes[targetNodeId].matteSourceNodeId = matteNodeId;
          comp.nodes[matteNodeId].isMatteSource = true;
        }
        continue;
      }
      // Check for Matte3 (`ty == 23`) layer effect when no track matte is set
      for (final Object? rawEf in _list(layer['ef'])) {
        if (rawEf is! Map<String, Object?> || _int(rawEf['ty'], -1) != 23) {
          continue;
        }
        if (_int(rawEf['en'], 1) == 0) continue;
        final List<Object?> vals = _list(rawEf['ef']);
        if (vals.isEmpty || vals[0] is! Map<String, Object?>) continue;
        final int matteLayerInd =
            _staticScalar((vals[0] as Map<String, Object?>)['v'], -1).round();
        final int channel = vals.length > 1 && vals[1] is Map<String, Object?>
            ? _staticScalar((vals[1] as Map<String, Object?>)['v'], 4).round()
            : 4; // 4 = alpha, 5 = luminance
        final bool invert = vals.length > 2 && vals[2] is Map<String, Object?>
            ? _staticScalar((vals[2] as Map<String, Object?>)['v'], 0)
                    .round() !=
                0
            : false;
        int? matteNodeId;
        for (int mi = 0; mi < layers.length; mi++) {
          if (_int(layers[mi]['ind'], mi) == matteLayerInd) {
            matteNodeId = rootNodeIdByRawIndex[mi];
            break;
          }
        }
        if (matteNodeId != null && matteNodeId != targetNodeId) {
          final bool isLuma = channel == 5;
          comp.nodes[targetNodeId].matteMode = isLuma
              ? (invert ? MatteMode.lumaInverted : MatteMode.luma)
              : (invert ? MatteMode.alphaInverted : MatteMode.alpha);
          comp.nodes[targetNodeId].matteSourceNodeId = matteNodeId;
          break;
        }
      }
    }
  }

  /// When an outer Lottie shape group applies a stroke or gradient paint to a
  /// transformed child subgroup that contains only static `sh` paths and a `tr`,
  /// Lottie evaluates the stroke width and gradient coordinates in the *outer*
  /// group's coordinate space (after transforming the child's path vertices).
  /// Pushing the outer paint down into the child node would wrongly squash the
  /// stroke width and gradient by the child's animated/non-uniform scale.
  /// Instead, bake the child's transform into a `morphPath` in outer space.
  bool _tryBakeSubgroupWithOuterPaints({
    required Map<String, Object?> sub,
    required int parentNodeId,
    required int compIdx,
    required _LottieContext ctx,
    required List<int> paintIds,
    required PathFillRule fillRule,
  }) {
    if (paintIds.isEmpty) return false;
    final bool hasSpaceSensitivePaint = paintIds.any((int pid) {
      if (pid < 0 || pid >= ctx.doc.paints.length) return false;
      final IrPaint p = ctx.doc.paints[pid];
      return p.style == CodecPaintStyle.stroke || p.shaderId != null;
    });
    if (!hasSpaceSensitivePaint) return false;
    if (_int(sub['bm'], 0) != 0) return false;

    final List<Object?> items = _list(sub['it']);
    final List<Map<String, Object?>> staticShapes = <Map<String, Object?>>[];
    Map<String, Object?>? subTr;
    for (final Object? raw in items) {
      if (raw is! Map<String, Object?>) continue;
      if (raw['hd'] == true) continue;
      final String ty = (raw['ty'] as String?) ?? '';
      if (ty == 'sh') {
        final Map<String, Object?>? ks = raw['ks'] as Map<String, Object?>?;
        if (ks == null ||
            _isAnimatedProp(ks) ||
            ks['k'] is! Map<String, Object?>) {
          return false;
        }
        staticShapes.add(ks['k'] as Map<String, Object?>);
      } else if (ty == 'tr') {
        subTr = raw;
      } else {
        return false;
      }
    }
    if (staticShapes.isEmpty || subTr == null) return false;
    // Skip if subgroup animates opacity or has non-100 static opacity
    final Map<String, Object?>? oProp = subTr['o'] as Map<String, Object?>?;
    if (oProp != null &&
        (_isAnimatedProp(oProp) ||
            (_staticScalar(oProp, 100.0) - 100.0).abs() > 0.1)) {
      return false;
    }

    final Map<String, Object?>? pProp = subTr['p'] as Map<String, Object?>?;
    final Map<String, Object?>? aProp = subTr['a'] as Map<String, Object?>?;
    final Map<String, Object?>? sProp = subTr['s'] as Map<String, Object?>?;
    final Object? rRaw = subTr['r'] ?? subTr['rz'];
    final Map<String, Object?>? rProp =
        rRaw is Map<String, Object?> ? rRaw : null;
    final Map<String, Object?>? skProp = subTr['sk'] as Map<String, Object?>?;
    final Map<String, Object?>? saProp = subTr['sa'] as Map<String, Object?>?;

    final bool animTr = (pProp != null && _isAnimatedProp(pProp)) ||
        (aProp != null && _isAnimatedProp(aProp)) ||
        (sProp != null && _isAnimatedProp(sProp)) ||
        (rProp != null && _isAnimatedProp(rProp)) ||
        (skProp != null && _isAnimatedProp(skProp)) ||
        (saProp != null && _isAnimatedProp(saProp));
    final (double ssx, double ssy) = _staticVec2(sProp, 100.0, 100.0);
    final bool nonUniformScale = (ssx - ssy).abs() > 0.1;
    if (!animTr && !nonUniformScale) return false;

    final Set<double> kfFrames = <double>{};
    _collectPropKnots(pProp, kfFrames);
    _collectPropKnots(aProp, kfFrames);
    _collectPropKnots(sProp, kfFrames);
    _collectPropKnots(rProp, kfFrames);
    _collectPropKnots(skProp, kfFrames);
    _collectPropKnots(saProp, kfFrames);

    final List<double> sampleFrames = kfFrames.length >= 2
        ? _buildSubdividedSampleFrames(kfFrames, stepFrames: 2.0, maxSteps: 24)
        : <double>[kfFrames.isNotEmpty ? kfFrames.first : 0.0];

    Affine2D evalTrAt(double f) {
      final (double px, double py) = _sampleAnimatedVec2(pProp, f, 0.0, 0.0);
      final (double ax, double ay) = _sampleAnimatedVec2(aProp, f, 0.0, 0.0);
      final (double sx, double sy) =
          _sampleAnimatedVec2(sProp, f, 100.0, 100.0);
      final double rot = _sampleAnimatedScalar(rProp, f, 0.0) * math.pi / 180.0;
      final double sk =
          -_sampleAnimatedScalar(skProp, f, 0.0) * math.pi / 180.0;
      final double sa =
          -_sampleAnimatedScalar(saProp, f, 0.0) * math.pi / 180.0;
      return Affine2D.fromTransform(
        IrTransform(
          posX: px,
          posY: py,
          anchorX: ax,
          anchorY: ay,
          scaleX: sx * 0.01,
          scaleY: sy * 0.01,
          rotation: rot,
          skew: sk,
          skewAxis: sa,
        ),
      );
    }

    final List<int> bakedGids = <int>[];
    for (final Map<String, Object?> bezMap in staticShapes) {
      final (List<int> verbs, List<double> baseCoords) =
          _lottieBezierToPath(bezMap, preserveCubicTopology: true);
      if (verbs.isEmpty) continue;
      if (sampleFrames.length <= 1) {
        final List<double> c = List<double>.of(baseCoords);
        evalTrAt(sampleFrames.first).applyToCoordinates(c);
        final int gid = ctx.doc.geometries.length;
        ctx.doc.geometries.add(
          IrGeometry(
            kind: GeometryKind.staticPath,
            fillRule: fillRule,
            verbs: verbs,
            coordinates: c,
          ),
        );
        bakedGids.add(gid);
      } else {
        final List<IrKeyframe> kfs = <IrKeyframe>[];
        for (final double f in sampleFrames) {
          final List<double> c = List<double>.of(baseCoords);
          evalTrAt(f).applyToCoordinates(c);
          kfs.add(
            IrKeyframe(
              frame: f,
              valueType: KeyframeValueType.floatList,
              interpolation: InterpolationMode.linear,
              floatListValue: c,
            ),
          );
        }
        final int gid = ctx.doc.geometries.length;
        ctx.doc.geometries.add(
          IrGeometry(
            kind: GeometryKind.morphPath,
            fillRule: fillRule,
            verbs: verbs,
            coordinates: kfs.first.floatListValue!,
          ),
        );
        ctx.anim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.geometry,
            compositionIndex: compIdx,
            targetId: gid,
            property: AnimatedProperty.pathVertices,
            valueType: KeyframeValueType.floatList,
            keyframes: kfs,
          ),
        );
        bakedGids.add(gid);
      }
    }
    if (bakedGids.isEmpty) return false;

    final IrComposition comp = ctx.doc.compositions[compIdx];
    final int shapeNodeId = comp.nodes.length;
    comp.nodes.add(
      IrNode(
        id: shapeNodeId,
        kind: NodeKind.shape,
        parentId: parentNodeId,
        name: sub['nm'] as String?,
        geometryIds: bakedGids,
        paintIds: paintIds,
      ),
    );
    return true;
  }

  /// Checks whether a child `gr` subgroup contains only geometry items
  /// (`sh`/`rc`/`el`/`sr`/`gr`/`mm`/`op`/`zz`/`pb`/`tw`/`tr`) with no local
  /// paints, repeaters, non-default blend mode, or non-100% opacity, so it can
  /// be absorbed into an outer `mm` (Merge Paths) boolean operation.
  bool _canAbsorbSubgroupForMerge(Map<String, Object?> sub) {
    if (_int(sub['bm'], 0) != 0) return false;
    for (final Object? raw in _list(sub['it'])) {
      if (raw is! Map<String, Object?> || raw['hd'] == true) continue;
      final String ty = (raw['ty'] as String?) ?? '';
      switch (ty) {
        case 'sh':
        case 'rc':
        case 'el':
        case 'sr':
        case 'mm':
        case 'op':
        case 'zz':
        case 'pb':
        case 'tw':
          break;
        case 'tr':
          final Map<String, Object?>? oProp = raw['o'] as Map<String, Object?>?;
          if (oProp != null &&
              (_isAnimatedProp(oProp) ||
                  (_staticScalar(oProp, 100.0) - 100.0).abs() > 0.1)) {
            return false;
          }
        case 'gr':
          if (!_canAbsorbSubgroupForMerge(raw)) return false;
        default:
          return false;
      }
    }
    return true;
  }

  /// Compiles a paint-free `gr` subgroup into geometry IDs transformed into the
  /// parent group's coordinate space so an outer `mm` (Merge Paths) can boolean-
  /// merge shapes across child `gr` subgroups.
  List<int> _extractGeometriesFromSubgroupForMerge(
    Map<String, Object?> sub,
    PathFillRule fillRule,
    _LottieContext ctx,
  ) {
    final List<Object?> items = _list(sub['it']);
    final List<int> localGids = <int>[];
    Map<String, Object?>? tr;
    for (final Object? raw in items) {
      if (raw is! Map<String, Object?> || raw['hd'] == true) continue;
      final String ty = (raw['ty'] as String?) ?? '';
      switch (ty) {
        case 'gr':
          localGids.addAll(
            _extractGeometriesFromSubgroupForMerge(raw, fillRule, ctx),
          );
        case 'tr':
          tr = raw;
        case 'sh':
          final int? gid = _compileShapePathProperty(
            raw['ks'] as Map<String, Object?>?,
            fillRule,
            ctx,
          );
          if (gid != null) localGids.add(gid);
        case 'rc':
          localGids.add(_compileRectShape(raw, fillRule, ctx));
        case 'el':
          localGids.add(_compileEllipseShape(raw, fillRule, ctx));
        case 'sr':
          localGids.add(_compilePolystarShape(raw, fillRule, ctx));
        case 'mm':
          final int mmMode = _int(raw['mm'], 1);
          if (mmMode >= 2 && mmMode <= 5 && localGids.length >= 2) {
            _applyMergePathsModifier(localGids, mmMode, fillRule, ctx);
          }
        case 'op':
        case 'zz':
        case 'pb':
        case 'tw':
          _applyGeometricShapeModifier(localGids, raw, ctx, kind: ty);
      }
    }
    if (localGids.isEmpty || tr == null) return localGids;

    final Map<String, Object?>? pProp = tr['p'] as Map<String, Object?>?;
    final Map<String, Object?>? aProp = tr['a'] as Map<String, Object?>?;
    final Map<String, Object?>? sProp = tr['s'] as Map<String, Object?>?;
    final Object? rRaw = tr['r'] ?? tr['rz'];
    final Map<String, Object?>? rProp =
        rRaw is Map<String, Object?> ? rRaw : null;
    final Map<String, Object?>? skProp = tr['sk'] as Map<String, Object?>?;
    final Map<String, Object?>? saProp = tr['sa'] as Map<String, Object?>?;

    Affine2D evalTr(double f) {
      final (double px, double py) = _sampleAnimatedVec2(pProp, f, 0.0, 0.0);
      final (double ax, double ay) = _sampleAnimatedVec2(aProp, f, 0.0, 0.0);
      final (double sx, double sy) =
          _sampleAnimatedVec2(sProp, f, 100.0, 100.0);
      final double rot = _sampleAnimatedScalar(rProp, f, 0.0) * math.pi / 180.0;
      final double sk =
          -_sampleAnimatedScalar(skProp, f, 0.0) * math.pi / 180.0;
      final double sa =
          -_sampleAnimatedScalar(saProp, f, 0.0) * math.pi / 180.0;
      return Affine2D.fromTransform(
        IrTransform(
          posX: px,
          posY: py,
          anchorX: ax,
          anchorY: ay,
          scaleX: sx * 0.01,
          scaleY: sy * 0.01,
          rotation: rot,
          skew: sk,
          skewAxis: sa,
        ),
      );
    }

    final bool trAnim = (pProp != null && _isAnimatedProp(pProp)) ||
        (aProp != null && _isAnimatedProp(aProp)) ||
        (sProp != null && _isAnimatedProp(sProp)) ||
        (rProp != null && _isAnimatedProp(rProp)) ||
        (skProp != null && _isAnimatedProp(skProp)) ||
        (saProp != null && _isAnimatedProp(saProp));
    final Affine2D staticM = evalTr(ctx.doc.inPoint);
    if (!trAnim && staticM.isIdentity) return localGids;

    for (final int gid in localGids) {
      if (gid < 0 || gid >= ctx.doc.geometries.length) continue;
      final bool gAnim = _isGeometryAnimated(gid, ctx);
      if (!trAnim && !gAnim) {
        final IrGeometry baked = bakeParametricToPath(ctx.doc.geometries[gid]);
        final List<double> c = List<double>.of(baked.coordinates);
        staticM.applyToCoordinates(c);
        ctx.doc.geometries[gid] = IrGeometry(
          kind: GeometryKind.staticPath,
          fillRule: baked.fillRule,
          verbs: List<int>.of(baked.verbs),
          coordinates: c,
        );
      } else {
        final Set<double> knots = <double>{};
        _collectPropKnots(pProp, knots);
        _collectPropKnots(aProp, knots);
        _collectPropKnots(sProp, knots);
        _collectPropKnots(rProp, knots);
        _collectPropKnots(skProp, knots);
        _collectPropKnots(saProp, knots);
        _collectGeometryTrackKnots(gid, ctx, knots);
        final List<double> frames = knots.length >= 2
            ? _buildSubdividedSampleFrames(knots, stepFrames: 3.0, maxSteps: 24)
            : <double>[
                for (int s = 0; s <= 16; s++)
                  ctx.doc.inPoint +
                      math.max(1.0, ctx.doc.outPoint - ctx.doc.inPoint) *
                          (s / 16.0),
              ];
        final List<(List<int>, List<double>)> poses =
            <(List<int>, List<double>)>[];
        final List<double> validFrames = <double>[];
        for (final double fr in frames) {
          final IrGeometry baked =
              bakeParametricToPath(_sampleGeometryAtFrame(gid, fr, ctx));
          if (baked.verbs.isEmpty) continue;
          final List<double> c = List<double>.of(baked.coordinates);
          evalTr(fr).applyToCoordinates(c);
          poses.add((baked.verbs, c));
          validFrames.add(fr);
        }
        if (poses.length >= 2) {
          final (List<int> verbs, List<List<double>> coords) =
              harmonizeMorphPaths(poses);
          final PathFillRule frRule = ctx.doc.geometries[gid].fillRule;
          ctx.doc.geometries[gid] = IrGeometry(
            kind: GeometryKind.morphPath,
            fillRule: frRule,
            verbs: verbs,
            coordinates: coords.first,
          );
          _removeGeometryTracks(gid, ctx);
          ctx.anim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.geometry,
              targetId: gid,
              property: AnimatedProperty.pathVertices,
              valueType: KeyframeValueType.floatList,
              keyframes: <IrKeyframe>[
                for (int k = 0; k < validFrames.length; k++)
                  IrKeyframe(
                    frame: validFrames[k],
                    valueType: KeyframeValueType.floatList,
                    interpolation: InterpolationMode.linear,
                    floatListValue: coords[k],
                  ),
              ],
            ),
          );
        }
      }
    }
    return localGids;
  }

  /// Applies Lottie Merge Paths (`ty: "mm"`) boolean CSG (`mm`: 2=add, 3=sub,
  /// 4=intersect, 5=xor) on both static and animated (`morphPath` / animated
  /// parametric) geometries.
  void _applyMergePathsModifier(
    List<int> geomIds,
    int mmMode,
    PathFillRule fillRule,
    _LottieContext ctx,
  ) {
    if (mmMode < 2 || mmMode > 5 || geomIds.length < 2) return;
    final bool anyAnimated =
        geomIds.any((int id) => _isGeometryAnimated(id, ctx));
    if (!anyAnimated) {
      final IrGeometry? merged = booleanMergeGeometries(
        <IrGeometry>[
          for (final int id in geomIds)
            if (id >= 0 && id < ctx.doc.geometries.length)
              ctx.doc.geometries[id],
        ],
        mmMode,
        fillRule: fillRule,
      );
      if (merged != null && merged.verbs.isNotEmpty) {
        final int newGid = ctx.doc.geometries.length;
        ctx.doc.geometries.add(merged);
        geomIds
          ..clear()
          ..add(newGid);
      }
      return;
    }

    // Animated Merge Paths: sample all input geometries at keyframe-aligned
    // frames, run boolean CSG per frame, and harmonize into a morphPath.
    final Set<double> knots = <double>{};
    for (final int id in geomIds) {
      _collectGeometryTrackKnots(id, ctx, knots);
    }
    final List<double> sampleFrames = knots.length >= 2
        ? _buildSubdividedSampleFrames(knots, stepFrames: 3.0, maxSteps: 24)
        : <double>[
            for (int s = 0; s <= 16; s++)
              ctx.doc.inPoint +
                  math.max(1.0, ctx.doc.outPoint - ctx.doc.inPoint) *
                      (s / 16.0),
          ];
    final List<(List<int>, List<double>)> poses = <(List<int>, List<double>)>[];
    final List<double> validFrames = <double>[];
    for (final double fr in sampleFrames) {
      final List<IrGeometry> frameGeoms = <IrGeometry>[
        for (final int id in geomIds)
          if (id >= 0 && id < ctx.doc.geometries.length)
            _sampleGeometryAtFrame(id, fr, ctx),
      ];
      final IrGeometry? merged = booleanMergeGeometries(
        frameGeoms,
        mmMode,
        fillRule: fillRule,
      );
      if (merged != null && merged.verbs.isNotEmpty) {
        poses.add((merged.verbs, merged.coordinates));
        validFrames.add(fr);
      }
    }
    if (poses.length >= 2) {
      final (List<int> verbs, List<List<double>> coords) =
          harmonizeMorphPaths(poses);
      final int newGid = ctx.doc.geometries.length;
      ctx.doc.geometries.add(
        IrGeometry(
          kind: GeometryKind.morphPath,
          fillRule: fillRule,
          verbs: verbs,
          coordinates: coords.first,
        ),
      );
      ctx.anim.tracks.add(
        IrTrack(
          targetKind: TrackTargetKind.geometry,
          targetId: newGid,
          property: AnimatedProperty.pathVertices,
          valueType: KeyframeValueType.floatList,
          keyframes: <IrKeyframe>[
            for (int k = 0; k < validFrames.length; k++)
              IrKeyframe(
                frame: validFrames[k],
                valueType: KeyframeValueType.floatList,
                interpolation: InterpolationMode.linear,
                floatListValue: coords[k],
              ),
          ],
        ),
      );
      geomIds
        ..clear()
        ..add(newGid);
    } else if (poses.length == 1) {
      final int newGid = ctx.doc.geometries.length;
      ctx.doc.geometries.add(
        IrGeometry(
          kind: GeometryKind.staticPath,
          fillRule: fillRule,
          verbs: poses.first.$1,
          coordinates: poses.first.$2,
        ),
      );
      geomIds
        ..clear()
        ..add(newGid);
    }
  }

  /// Clones [geomIds] with [newFillRule], duplicating any geometry tracks so
  /// sibling fills with distinct winding rules (`r: 1` vs `r: 2`) do not
  /// clobber each other.
  List<int> _cloneGeometriesWithFillRule(
    List<int> geomIds,
    PathFillRule newFillRule,
    _LottieContext ctx,
  ) {
    final List<int> cloned = <int>[];
    for (final int gid in geomIds) {
      if (gid < 0 || gid >= ctx.doc.geometries.length) continue;
      final IrGeometry src = ctx.doc.geometries[gid];
      final int newGid = ctx.doc.geometries.length;
      ctx.doc.geometries.add(
        IrGeometry(
          kind: src.kind,
          fillRule: newFillRule,
          verbs: List<int>.of(src.verbs),
          coordinates: List<double>.of(src.coordinates),
          params: List<double>.of(src.params),
          indices: List<int>.of(src.indices),
        ),
      );
      final List<IrTrack> srcTracks = ctx.anim.tracks
          .where(
            (IrTrack t) =>
                t.targetKind == TrackTargetKind.geometry && t.targetId == gid,
          )
          .toList();
      for (final IrTrack t in srcTracks) {
        ctx.anim.tracks.add(
          IrTrack(
            targetKind: t.targetKind,
            compositionIndex: t.compositionIndex,
            targetId: newGid,
            property: t.property,
            valueType: t.valueType,
            keyframes: List<IrKeyframe>.of(t.keyframes),
          ),
        );
      }
      cloned.add(newGid);
    }
    return cloned;
  }

  void _compileShapeItems(
    List<Object?> items,
    int parentNodeId,
    int compIdx,
    _LottieContext ctx, {
    List<int> behindPaints = const <int>[],
    List<int> frontPaints = const <int>[],
    PathFillRule inheritedFillRule = PathFillRule.nonZero,
  }) {
    final IrComposition comp = ctx.doc.compositions[compIdx];
    final List<int> geomIds = <int>[];
    final List<(int itemIdx, int paintId)> indexedPaints = <(int, int)>[];
    final List<int> effectIds = <int>[];
    final List<Map<String, Object?>> animRepeaters = <Map<String, Object?>>[];
    final List<(int itemIdx, Map<String, Object?> raw)> subGroups =
        <(int, Map<String, Object?>)>[];
    final Set<int> absorbedSubGroups = <int>{};
    final List<(int itemIdx, String kind, Map<String, Object?> raw)>
        geoModifiers = <(int, String, Map<String, Object?>)>[];
    Map<String, Object?>? groupTransform;

    // Determine default fill rule for initial geometry construction (multi-fill
    // winding rules per fill are preserved separately when emitting shape nodes).
    PathFillRule groupFillRule = inheritedFillRule;
    for (final Object? raw in items) {
      if (raw is! Map<String, Object?> || raw['hd'] == true) continue;
      final String ty = (raw['ty'] as String?) ?? '';
      if (ty == 'fl' || ty == 'gf') {
        groupFillRule = _int(raw['r'], 1) == 2
            ? PathFillRule.evenOdd
            : PathFillRule.nonZero;
        break;
      }
    }

    for (int idx = 0; idx < items.length; idx++) {
      final Object? raw = items[idx];
      if (raw is! Map<String, Object?>) continue;
      if (raw['hd'] == true) continue;
      final String ty = (raw['ty'] as String?) ?? '';
      switch (ty) {
        case 'gr':
          subGroups.add((idx, raw));
        case 'tr':
          groupTransform = raw;
        case 'sh':
          final int? gid = _compileShapePathProperty(
            raw['ks'] as Map<String, Object?>?,
            groupFillRule,
            ctx,
          );
          if (gid != null) geomIds.add(gid);
        case 'rc':
          geomIds.add(_compileRectShape(raw, groupFillRule, ctx));
        case 'el':
          geomIds.add(_compileEllipseShape(raw, groupFillRule, ctx));
        case 'sr':
          geomIds.add(_compilePolystarShape(raw, groupFillRule, ctx));
        case 'fl':
          indexedPaints.add((idx, _compileFill(raw, ctx)));
        case 'st':
          indexedPaints.add((idx, _compileStroke(raw, ctx)));
        case 'gf':
          indexedPaints.add((idx, _compileGradientFill(raw, ctx)));
        case 'gs':
          indexedPaints.add((idx, _compileGradientStroke(raw, ctx)));
        case 'tm':
          effectIds.add(_compileTrimPath(raw, ctx));
        case 'rd':
          effectIds.add(_compileRoundCorners(raw, ctx));
        case 'rp':
          if (_shouldUnrollRepeater(raw)) {
            animRepeaters.add(raw);
          } else {
            effectIds.add(_compileRepeater(raw, ctx));
          }
        case 'mm':
          // H-LOT-5: Compile-time Merge Paths boolean CSG (`mm`: 2=add, 3=sub,
          // 4=int, 5=xor), absorbing preceding paint-free child `gr` subgroups
          // and supporting animated inputs.
          final int mmMode = _int(raw['mm'], 1);
          if (mmMode >= 2 && mmMode <= 5) {
            for (final (int subIdx, Map<String, Object?> sub) in subGroups) {
              if (subIdx < idx &&
                  !absorbedSubGroups.contains(subIdx) &&
                  _canAbsorbSubgroupForMerge(sub)) {
                final List<int> subGids =
                    _extractGeometriesFromSubgroupForMerge(
                  sub,
                  groupFillRule,
                  ctx,
                );
                if (subGids.isNotEmpty) {
                  geomIds.addAll(subGids);
                  absorbedSubGroups.add(subIdx);
                }
              }
            }
            if (geomIds.length >= 2) {
              _applyMergePathsModifier(geomIds, mmMode, groupFillRule, ctx);
            }
          }
        case 'op':
          // H-LOT-6: Offset Path modifier
          geoModifiers.add((idx, 'op', raw));
          _applyGeometricShapeModifier(
            geomIds,
            raw,
            ctx,
            kind: 'op',
          );
        case 'zz':
          // H-LOT-6: Zig Zag modifier
          geoModifiers.add((idx, 'zz', raw));
          _applyGeometricShapeModifier(
            geomIds,
            raw,
            ctx,
            kind: 'zz',
          );
        case 'pb':
          // H-LOT-6: Pucker & Bloat modifier
          geoModifiers.add((idx, 'pb', raw));
          _applyGeometricShapeModifier(
            geomIds,
            raw,
            ctx,
            kind: 'pb',
          );
        case 'tw':
          // H-LOT-6: Twist modifier
          geoModifiers.add((idx, 'tw', raw));
          _applyGeometricShapeModifier(
            geomIds,
            raw,
            ctx,
            kind: 'tw',
          );
      }
    }

    int effectiveParent = parentNodeId;
    if (groupTransform != null) {
      final int gId = comp.nodes.length;
      final IrNode grp = IrNode(
        id: gId,
        kind: NodeKind.group,
        parentId: parentNodeId,
      );
      _parseTransform(groupTransform, grp, compIdx, ctx);
      comp.nodes.add(grp);
      effectiveParent = gId;
    }

    // Emit nested groups in reverse (Lottie painter order within groups),
    // propagating parent-level paints in exact painter order (paints after the
    // subgroup draw behind it; paints before the subgroup draw in front of it).
    final int childStartIdx = comp.nodes.length;
    for (int i = subGroups.length - 1; i >= 0; i--) {
      final (int subOrigIdx, Map<String, Object?> sub) = subGroups[i];
      if (absorbedSubGroups.contains(subOrigIdx)) continue;
      final List<int> subBehind = <int>[
        ...behindPaints,
        for (int pi = indexedPaints.length - 1; pi >= 0; pi--)
          if (indexedPaints[pi].$1 > subOrigIdx) indexedPaints[pi].$2,
      ];
      final List<int> subFront = <int>[
        for (int pi = indexedPaints.length - 1; pi >= 0; pi--)
          if (indexedPaints[pi].$1 < subOrigIdx) indexedPaints[pi].$2,
        ...frontPaints,
      ];
      final List<int> subInheritedPaints = <int>[...subBehind, ...subFront];
      final int subNodeStart = comp.nodes.length;
      if (!_tryBakeSubgroupWithOuterPaints(
        sub: sub,
        parentNodeId: effectiveParent,
        compIdx: compIdx,
        ctx: ctx,
        paintIds: subInheritedPaints,
        fillRule: groupFillRule,
      )) {
        final int subId = comp.nodes.length;
        comp.nodes.add(
          IrNode(
            id: subId,
            kind: NodeKind.group,
            parentId: effectiveParent,
            name: sub['nm'] as String?,
            blendMode: _mapBlendMode(_int(sub['bm'], 0)),
          ),
        );
        _compileShapeItems(
          _list(sub['it']),
          subId,
          compIdx,
          ctx,
          behindPaints: subBehind,
          frontPaints: subFront,
          inheritedFillRule: groupFillRule,
        );
      }
      // Propagate outer geometric shape modifiers (`op`/`zz`/`pb`/`tw`) that
      // follow this subgroup onto all descendant shape geometries inside it.
      if (geoModifiers.isNotEmpty) {
        final List<int> subDescGeomIds = <int>[];
        final Set<int> seenSubGids = <int>{};
        for (int ni = subNodeStart; ni < comp.nodes.length; ni++) {
          if (comp.nodes[ni].kind == NodeKind.shape) {
            for (final int gid in comp.nodes[ni].geometryIds) {
              if (seenSubGids.add(gid)) subDescGeomIds.add(gid);
            }
          }
        }
        if (subDescGeomIds.isNotEmpty) {
          for (final (int modIdx, String modKind, Map<String, Object?> modRaw)
              in geoModifiers) {
            if (modIdx > subOrigIdx) {
              _applyGeometricShapeModifier(
                subDescGeomIds,
                modRaw,
                ctx,
                kind: modKind,
              );
            }
          }
        }
      }
    }

    final List<int> allPaints = <int>[
      ...behindPaints,
      for (int pi = indexedPaints.length - 1; pi >= 0; pi--)
        indexedPaints[pi].$2,
      ...frontPaints,
    ];

    final int directLeafStart = comp.nodes.length;
    // Emit leaf shape node(s) if geometries & any (local or inherited) paints exist.
    // Preserve per-fill winding rules (`r: 1` nonZero vs `r: 2` evenOdd) when
    // multiple fills with different rules share the same geometry list.
    if (geomIds.isNotEmpty && allPaints.isNotEmpty) {
      final Set<PathFillRule> distinctRules = <PathFillRule>{};
      for (final int pid in allPaints) {
        final PathFillRule? r = ctx.fillRuleByPaintId[pid];
        if (r != null) distinctRules.add(r);
      }
      if (distinctRules.length <= 1) {
        if (distinctRules.length == 1) {
          final PathFillRule targetRule = distinctRules.first;
          for (final int gid in geomIds) {
            if (gid >= 0 && gid < ctx.doc.geometries.length) {
              ctx.doc.geometries[gid].fillRule = targetRule;
            }
          }
        }
        comp.nodes.add(
          IrNode(
            id: comp.nodes.length,
            kind: NodeKind.shape,
            parentId: effectiveParent,
            geometryIds: geomIds,
            paintIds: allPaints,
            effectIds: List<int>.of(effectIds),
          ),
        );
      } else {
        // Partition `allPaints` into contiguous painter-order runs by fill rule.
        final List<(PathFillRule rule, List<int> paints)> runs =
            <(PathFillRule, List<int>)>[];
        PathFillRule? curRule;
        List<int> curPaints = <int>[];
        for (int pi = 0; pi < allPaints.length; pi++) {
          final int pid = allPaints[pi];
          final PathFillRule? pr = ctx.fillRuleByPaintId[pid];
          if (pr != null && curRule != null && pr != curRule) {
            runs.add((curRule, curPaints));
            curPaints = <int>[pid];
            curRule = pr;
          } else {
            if (pr != null) curRule = pr;
            curPaints.add(pid);
          }
        }
        if (curPaints.isNotEmpty) {
          runs.add((curRule ?? groupFillRule, curPaints));
        }
        bool reusedPrimaryGeoms = false;
        for (final (PathFillRule runRule, List<int> runPaints) in runs) {
          final List<int> runGeoms;
          if (!reusedPrimaryGeoms) {
            for (final int gid in geomIds) {
              if (gid >= 0 && gid < ctx.doc.geometries.length) {
                ctx.doc.geometries[gid].fillRule = runRule;
              }
            }
            runGeoms = geomIds;
            reusedPrimaryGeoms = true;
          } else {
            runGeoms = _cloneGeometriesWithFillRule(geomIds, runRule, ctx);
          }
          comp.nodes.add(
            IrNode(
              id: comp.nodes.length,
              kind: NodeKind.shape,
              parentId: effectiveParent,
              geometryIds: runGeoms,
              paintIds: runPaints,
              effectIds: List<int>.of(effectIds),
            ),
          );
        }
      }
    }
    if (effectIds.isNotEmpty) {
      // Propagate group-level trim/round/repeater modifiers down to every
      // descendant shape node created within child subgroups of this group.
      for (int ni = childStartIdx; ni < directLeafStart; ni++) {
        if (comp.nodes[ni].kind == NodeKind.shape) {
          comp.nodes[ni].effectIds.addAll(effectIds);
        }
      }
    }

    // Apply repeaters with animated transforms (`tr.p`, `tr.a`, `tr.s`, `tr.r`,
    // `tr.so`, `tr.eo`) by wrapping/cloning the emitted subtree so all 3
    // backends render exact per-copy animated transforms & opacity ramps.
    for (final Map<String, Object?> rpRaw in animRepeaters) {
      _applyAnimatedRepeaterToSubtree(
        rpRaw,
        comp: comp,
        compIdx: compIdx,
        parentNodeId: effectiveParent,
        subtreeStartIdx: childStartIdx,
        ctx: ctx,
      );
    }
  }

  static (List<int>, List<double>) _buildCcwRectPath(
    double px,
    double py,
    double sx,
    double sy,
    double r, {
    bool forceRoundedTopology = false,
  }) {
    final double hw = sx * 0.5;
    final double hh = sy * 0.5;
    final double cr = r.clamp(0.0, math.min(hw.abs(), hh.abs()));
    const double k = 0.5522847498307936;
    final double x0 = px - hw, y0 = py - hh, x1 = px + hw, y1 = py + hh;
    if (!forceRoundedTopology && cr <= 1e-4) {
      return (
        <int>[
          PathVerb.moveTo,
          PathVerb.lineTo,
          PathVerb.lineTo,
          PathVerb.lineTo,
          PathVerb.close,
        ],
        <double>[x1, y0, x0, y0, x0, y1, x1, y1],
      );
    }
    final double o = cr * (1.0 - k);
    return (
      <int>[
        PathVerb.moveTo,
        PathVerb.lineTo,
        PathVerb.cubicTo,
        PathVerb.lineTo,
        PathVerb.cubicTo,
        PathVerb.lineTo,
        PathVerb.cubicTo,
        PathVerb.lineTo,
        PathVerb.cubicTo,
        PathVerb.close,
      ],
      <double>[
        x1 - cr,
        y0,
        x0 + cr,
        y0,
        x0 + o,
        y0,
        x0,
        y0 + o,
        x0,
        y0 + cr,
        x0,
        y1 - cr,
        x0,
        y1 - o,
        x0 + o,
        y1,
        x0 + cr,
        y1,
        x1 - cr,
        y1,
        x1 - o,
        y1,
        x1,
        y1 - o,
        x1,
        y1 - cr,
        x1,
        y0 + cr,
        x1,
        y0 + o,
        x1 - o,
        y0,
        x1 - cr,
        y0,
      ],
    );
  }

  static (List<int>, List<double>) _buildCcwEllipsePath(
    double px,
    double py,
    double sx,
    double sy,
  ) {
    const double k = 0.5522847498307936;
    final double rx = sx * 0.5;
    final double ry = sy * 0.5;
    final double ox = rx * k;
    final double oy = ry * k;
    return (
      <int>[
        PathVerb.moveTo,
        PathVerb.cubicTo,
        PathVerb.cubicTo,
        PathVerb.cubicTo,
        PathVerb.cubicTo,
        PathVerb.close,
      ],
      <double>[
        px,
        py - ry,
        px - ox,
        py - ry,
        px - rx,
        py - oy,
        px - rx,
        py,
        px - rx,
        py + oy,
        px - ox,
        py + ry,
        px,
        py + ry,
        px + ox,
        py + ry,
        px + rx,
        py + oy,
        px + rx,
        py,
        px + rx,
        py - oy,
        px + ox,
        py - ry,
        px,
        py - ry,
      ],
    );
  }

  static (List<int>, List<double>) _buildPolystarPath({
    required bool isStar,
    required double points,
    required double cx,
    required double cy,
    required double outerR,
    required double innerR,
    required double outerRound,
    required double innerRound,
    required double rotation,
    required bool ccw,
    bool forceCubic = false,
  }) {
    final int pts = math.max(3, points.round());
    final bool hasRound = forceCubic ||
        outerRound.abs() > 1e-4 ||
        (isStar && innerRound.abs() > 1e-4);
    final int totalVerts = isStar ? pts * 2 : pts;
    final double dirSign = ccw ? -1.0 : 1.0;
    final double step = dirSign * (2.0 * math.pi) / totalVerts;
    final List<int> verbs = <int>[];
    final List<double> coords = <double>[];
    if (!hasRound) {
      for (int i = 0; i < totalVerts; i++) {
        final double angle = rotation - math.pi / 2.0 + i * step;
        final double r = (isStar && i.isOdd) ? innerR : outerR;
        final double vx = cx + math.cos(angle) * r;
        final double vy = cy + math.sin(angle) * r;
        verbs.add(i == 0 ? PathVerb.moveTo : PathVerb.lineTo);
        coords.addAll(<double>[vx, vy]);
      }
    } else {
      final List<(double x, double y, double tx, double ty)> verts =
          <(double, double, double, double)>[];
      for (int i = 0; i < totalVerts; i++) {
        final double angle = rotation - math.pi / 2.0 + i * step;
        final bool isInner = isStar && i.isOdd;
        final double r = isInner ? innerR : outerR;
        final double round = isInner ? innerRound : outerRound;
        final double vx = cx + math.cos(angle) * r;
        final double vy = cy + math.sin(angle) * r;
        final double tLen = (math.pi * r / pts) * (round / 100.0) * 0.5;
        final double tx = -math.sin(angle) * tLen * dirSign;
        final double ty = math.cos(angle) * tLen * dirSign;
        verts.add((vx, vy, tx, ty));
      }
      verbs.add(PathVerb.moveTo);
      coords.addAll(<double>[verts.first.$1, verts.first.$2]);
      for (int i = 0; i < totalVerts; i++) {
        final (double x0, double y0, double tx0, double ty0) = verts[i];
        final (double x1, double y1, double tx1, double ty1) =
            verts[(i + 1) % totalVerts];
        verbs.add(PathVerb.cubicTo);
        coords.addAll(<double>[
          x0 + tx0,
          y0 + ty0,
          x1 - tx1,
          y1 - ty1,
          x1,
          y1,
        ]);
      }
    }
    verbs.add(PathVerb.close);
    return (verbs, coords);
  }

  int _compileRectShape(
    Map<String, Object?> raw,
    PathFillRule fillRule,
    _LottieContext ctx,
  ) {
    final (double px, double py) = _staticVec2(raw['p'], 0, 0);
    final (double sx, double sy) = _staticVec2(raw['s'], 100, 100);
    final double r = _staticScalar(raw['r'], 0);
    final Map<String, Object?>? pProp = raw['p'] is Map<String, Object?>
        ? raw['p'] as Map<String, Object?>
        : null;
    final Map<String, Object?>? sProp = raw['s'] is Map<String, Object?>
        ? raw['s'] as Map<String, Object?>
        : null;
    final Map<String, Object?>? rProp = raw['r'] is Map<String, Object?>
        ? raw['r'] as Map<String, Object?>
        : null;
    final bool pAnim = pProp != null && _isAnimatedProp(pProp);
    final bool sAnim = sProp != null && _isAnimatedProp(sProp);
    final bool rAnim = rProp != null && _isAnimatedProp(rProp);
    final int gid = ctx.doc.geometries.length;

    if (_int(raw['d'], 1) == 3) {
      if (!pAnim && !sAnim && !rAnim) {
        final (List<int> verbs, List<double> coords) =
            _buildCcwRectPath(px, py, sx, sy, r);
        ctx.doc.geometries.add(
          IrGeometry(
            kind: GeometryKind.staticPath,
            fillRule: fillRule,
            verbs: verbs,
            coordinates: coords,
          ),
        );
        return gid;
      }
      // Animated CCW rectangle: sample into a fixed-topology CCW morphPath so
      // Trim Path and winding honor `d == 3` across every frame.
      final Set<double> knots = <double>{};
      _collectPropKnots(pProp, knots);
      _collectPropKnots(sProp, knots);
      _collectPropKnots(rProp, knots);
      final List<double> sampleFrames = knots.length >= 2
          ? _buildSubdividedSampleFrames(knots, stepFrames: 2.0, maxSteps: 24)
          : <double>[ctx.doc.inPoint, ctx.doc.outPoint];
      final bool anyRounded = r > 1e-4 ||
          sampleFrames
              .any((double f) => _sampleAnimatedScalar(rProp, f, r) > 1e-4);
      List<int> baseVerbs = const <int>[];
      final List<IrKeyframe> kfs = <IrKeyframe>[];
      for (final double f in sampleFrames) {
        final (double fx, double fy) = _sampleAnimatedVec2(pProp, f, px, py);
        final (double fsx, double fsy) = _sampleAnimatedVec2(sProp, f, sx, sy);
        final double fr = _sampleAnimatedScalar(rProp, f, r);
        final (List<int> v, List<double> c) = _buildCcwRectPath(
          fx,
          fy,
          fsx,
          fsy,
          fr,
          forceRoundedTopology: anyRounded,
        );
        if (baseVerbs.isEmpty) baseVerbs = v;
        kfs.add(
          IrKeyframe(
            frame: f,
            valueType: KeyframeValueType.floatList,
            interpolation: InterpolationMode.linear,
            floatListValue: c,
          ),
        );
      }
      ctx.doc.geometries.add(
        IrGeometry(
          kind: GeometryKind.morphPath,
          fillRule: fillRule,
          verbs: baseVerbs,
          coordinates: kfs.first.floatListValue!,
        ),
      );
      if (kfs.length > 1) {
        ctx.anim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.geometry,
            targetId: gid,
            property: AnimatedProperty.pathVertices,
            valueType: KeyframeValueType.floatList,
            keyframes: kfs,
          ),
        );
      }
      return gid;
    }

    ctx.doc.geometries.add(
      IrGeometry(
        kind: GeometryKind.rect,
        fillRule: fillRule,
        params: <double>[px - sx / 2, py - sy / 2, sx, sy, r, r],
      ),
    );

    if (sAnim) {
      _parseVec2AsScalarTracks(
        sProp,
        TrackTargetKind.geometry,
        gid,
        AnimatedProperty.sizeX,
        AnimatedProperty.sizeY,
        ctx: ctx,
      );
    }
    if (pAnim || sAnim) {
      // Lottie rects are anchored at center `p` with size `s`, while IR rect
      // params store top-left `(x, y) = (px - sx / 2, py - sy / 2)`.
      _emitRectTopLeftTrack(
        gid: gid,
        staticPx: px,
        staticPy: py,
        staticSx: sx,
        staticSy: sy,
        pProp: pAnim ? pProp : null,
        sProp: sAnim ? sProp : null,
        ctx: ctx,
      );
    }
    if (raw['r'] is Map<String, Object?>) {
      _parseScalarProperty(
        raw['r'] as Map<String, Object?>,
        TrackTargetKind.geometry,
        gid,
        AnimatedProperty.cornerRadius,
        ctx: ctx,
      );
    }
    return gid;
  }

  void _emitRectTopLeftTrack({
    required int gid,
    required double staticPx,
    required double staticPy,
    required double staticSx,
    required double staticSy,
    required Map<String, Object?>? pProp,
    required Map<String, Object?>? sProp,
    required _LottieContext ctx,
  }) {
    if (pProp == null && sProp != null) {
      // Only `s` is animated: preserve exact keyframes & Bezier easing of `s`!
      _parseVec2AsScalarTracks(
        sProp,
        TrackTargetKind.geometry,
        gid,
        AnimatedProperty.positionX,
        AnimatedProperty.positionY,
        scale: -0.5,
        offsetX: staticPx,
        offsetY: staticPy,
        ctx: ctx,
      );
      return;
    }
    if (pProp != null && sProp == null) {
      // Only `p` is animated: preserve exact keyframes & Bezier easing of `p`!
      _parseVec2AsScalarTracks(
        pProp,
        TrackTargetKind.geometry,
        gid,
        AnimatedProperty.positionX,
        AnimatedProperty.positionY,
        offsetX: -staticSx * 0.5,
        offsetY: -staticSy * 0.5,
        ctx: ctx,
      );
      return;
    }

    // Both `p` and `s` are animated: sample `(px(t) - sx(t)/2, py(t) - sy(t)/2)`
    // over the union of keyframe times (subdividing spans with non-linear easing).
    final List<IrKeyframe> pKfs = _extractVec2Keyframes(pProp!);
    final List<IrKeyframe> sKfs = _extractVec2Keyframes(sProp!);
    if (pKfs.isEmpty && sKfs.isEmpty) return;

    final Set<double> timeSet = <double>{
      for (final IrKeyframe k in pKfs) k.frame,
      for (final IrKeyframe k in sKfs) k.frame,
    };
    final List<double> times = timeSet.toList()..sort();
    final bool anyCubic = pKfs.any(
          (IrKeyframe k) => k.interpolation == InterpolationMode.cubicBezier,
        ) ||
        sKfs.any(
          (IrKeyframe k) => k.interpolation == InterpolationMode.cubicBezier,
        );
    final List<double> sampleTimes = <double>[];
    for (int i = 0; i < times.length; i++) {
      sampleTimes.add(times[i]);
      if (anyCubic && i + 1 < times.length) {
        final double span = times[i + 1] - times[i];
        if (span > 2.0) {
          final int steps = (span / 2.0).ceil();
          for (int step = 1; step < steps; step++) {
            sampleTimes.add(times[i] + span * (step / steps));
          }
        }
      }
    }

    (double, double) evalVec2Kfs(
      List<IrKeyframe> kfs,
      double f,
      double fx,
      double fy,
    ) {
      if (kfs.isEmpty) return (fx, fy);
      if (f <= kfs.first.frame) return (kfs.first.vec2X, kfs.first.vec2Y);
      if (f >= kfs.last.frame) return (kfs.last.vec2X, kfs.last.vec2Y);
      for (int i = 0; i + 1 < kfs.length; i++) {
        final IrKeyframe a = kfs[i];
        final IrKeyframe b = kfs[i + 1];
        if (f <= b.frame) {
          if (a.interpolation == InterpolationMode.hold) {
            return (a.vec2X, a.vec2Y);
          }
          final double span = b.frame - a.frame;
          double t = span > 1e-6 ? ((f - a.frame) / span).clamp(0.0, 1.0) : 0.0;
          if (a.interpolation == InterpolationMode.cubicBezier) {
            t = _sampleCubicBezier(
                t, a.easingX1, a.easingY1, a.easingX2, a.easingY2);
          }
          return (
            a.vec2X + (b.vec2X - a.vec2X) * t,
            a.vec2Y + (b.vec2Y - a.vec2Y) * t
          );
        }
      }
      return (kfs.last.vec2X, kfs.last.vec2Y);
    }

    final List<IrKeyframe> posKfs = <IrKeyframe>[];
    for (final double t in sampleTimes) {
      final (double px, double py) = evalVec2Kfs(pKfs, t, staticPx, staticPy);
      final (double sx, double sy) = evalVec2Kfs(sKfs, t, staticSx, staticSy);
      posKfs.add(
        IrKeyframe(
          frame: t,
          valueType: KeyframeValueType.vec2,
          vec2X: px - sx * 0.5,
          vec2Y: py - sy * 0.5,
        ),
      );
    }
    if (posKfs.length > 1) {
      ctx.anim.tracks.add(
        IrTrack(
          targetKind: TrackTargetKind.geometry,
          targetId: gid,
          property: AnimatedProperty.position,
          valueType: KeyframeValueType.vec2,
          keyframes: posKfs,
        ),
      );
    }
  }

  static double _sampleCubicBezier(
    double x,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {
    if (x <= 0.0) return 0.0;
    if (x >= 1.0) return 1.0;
    double lo = 0.0, hi = 1.0, t = x;
    for (int i = 0; i < 12; i++) {
      final double mt = 1.0 - t;
      final double bx = 3 * mt * mt * t * x1 + 3 * mt * t * t * x2 + t * t * t;
      if ((bx - x).abs() < 1e-6) break;
      if (bx < x) {
        lo = t;
      } else {
        hi = t;
      }
      t = (lo + hi) * 0.5;
    }
    final double mt = 1.0 - t;
    return 3 * mt * mt * t * y1 + 3 * mt * t * t * y2 + t * t * t;
  }

  List<IrKeyframe> _extractVec2Keyframes(Map<String, Object?> prop) {
    final List<IrKeyframe> kfs = <IrKeyframe>[];
    if (_isSplitVec2(prop)) {
      final Map<String, Object?>? xProp = prop['x'] is Map<String, Object?>
          ? prop['x'] as Map<String, Object?>
          : null;
      final Map<String, Object?>? yProp = prop['y'] is Map<String, Object?>
          ? prop['y'] as Map<String, Object?>
          : null;
      final bool xAnim = xProp != null && _isAnimatedProp(xProp);
      final bool yAnim = yProp != null && _isAnimatedProp(yProp);
      if (!xAnim && !yAnim) return kfs;
      final double staticX = _staticScalar(prop['x'], 0.0);
      final double staticY = _staticScalar(prop['y'], 0.0);
      // Fast path when only one axis is animated: preserve exact easing/hold!
      if (xAnim && !yAnim && xProp['k'] is List<Object?>) {
        final List<Object?> rawKfs = xProp['k'] as List<Object?>;
        for (int i = 0; i < rawKfs.length; i++) {
          final Object? item = rawKfs[i];
          if (item is! Map<String, Object?>) continue;
          final double t = _num(item['t'], 0.0);
          final Object? src = item['s'] ??
              (i > 0 && rawKfs[i - 1] is Map<String, Object?>
                  ? (rawKfs[i - 1] as Map<String, Object?>)['e']
                  : null);
          if (src == null) continue;
          final (
            InterpolationMode interp,
            double x1,
            double y1,
            double x2,
            double y2
          ) = _parseEasing(item);
          kfs.add(
            IrKeyframe(
              frame: t,
              valueType: KeyframeValueType.vec2,
              interpolation: interp,
              easingX1: x1,
              easingY1: y1,
              easingX2: x2,
              easingY2: y2,
              vec2X: _extractFirstNum(src, staticX),
              vec2Y: staticY,
            ),
          );
        }
        return kfs;
      }
      if (yAnim && !xAnim && yProp['k'] is List<Object?>) {
        final List<Object?> rawKfs = yProp['k'] as List<Object?>;
        for (int i = 0; i < rawKfs.length; i++) {
          final Object? item = rawKfs[i];
          if (item is! Map<String, Object?>) continue;
          final double t = _num(item['t'], 0.0);
          final Object? src = item['s'] ??
              (i > 0 && rawKfs[i - 1] is Map<String, Object?>
                  ? (rawKfs[i - 1] as Map<String, Object?>)['e']
                  : null);
          if (src == null) continue;
          final (
            InterpolationMode interp,
            double x1,
            double y1,
            double x2,
            double y2
          ) = _parseEasing(item);
          kfs.add(
            IrKeyframe(
              frame: t,
              valueType: KeyframeValueType.vec2,
              interpolation: interp,
              easingX1: x1,
              easingY1: y1,
              easingX2: x2,
              easingY2: y2,
              vec2X: staticX,
              vec2Y: _extractFirstNum(src, staticY),
            ),
          );
        }
        return kfs;
      }
      // Both X and Y animated: sample across the union of knot times.
      final Set<double> knots = <double>{};
      _collectPropKnots(xProp, knots);
      _collectPropKnots(yProp, knots);
      final List<double> sampleTimes = knots.length >= 2
          ? _buildSubdividedSampleFrames(knots, stepFrames: 2.0, maxSteps: 24)
          : knots.toList();
      for (final double t in sampleTimes) {
        kfs.add(
          IrKeyframe(
            frame: t,
            valueType: KeyframeValueType.vec2,
            interpolation: InterpolationMode.linear,
            vec2X: _sampleAnimatedScalar(xProp, t, staticX),
            vec2Y: _sampleAnimatedScalar(yProp, t, staticY),
          ),
        );
      }
      return kfs;
    }
    if (!_isAnimatedProp(prop) || prop['k'] is! List<Object?>) return kfs;
    final List<Object?> rawKfs = prop['k'] as List<Object?>;
    for (int i = 0; i < rawKfs.length; i++) {
      final Object? item = rawKfs[i];
      if (item is! Map<String, Object?>) continue;
      final double t = _num(item['t'], 0.0);
      final Object? src = item['s'] ??
          (i > 0 && rawKfs[i - 1] is Map<String, Object?>
              ? (rawKfs[i - 1] as Map<String, Object?>)['e']
              : null);
      if (src == null) continue;
      final (double vx, double vy) = _extractVec2(src, 0, 0);
      final (
        InterpolationMode interp,
        double x1,
        double y1,
        double x2,
        double y2
      ) = _parseEasing(item);
      kfs.add(
        IrKeyframe(
          frame: t,
          valueType: KeyframeValueType.vec2,
          interpolation: interp,
          easingX1: x1,
          easingY1: y1,
          easingX2: x2,
          easingY2: y2,
          vec2X: vx,
          vec2Y: vy,
        ),
      );
    }
    return kfs;
  }

  int _compileEllipseShape(
    Map<String, Object?> raw,
    PathFillRule fillRule,
    _LottieContext ctx,
  ) {
    final (double px, double py) = _staticVec2(raw['p'], 0, 0);
    final (double sx, double sy) = _staticVec2(raw['s'], 100, 100);
    final Map<String, Object?>? pProp = raw['p'] is Map<String, Object?>
        ? raw['p'] as Map<String, Object?>
        : null;
    final Map<String, Object?>? sProp = raw['s'] is Map<String, Object?>
        ? raw['s'] as Map<String, Object?>
        : null;
    final bool pAnim = pProp != null && _isAnimatedProp(pProp);
    final bool sAnim = sProp != null && _isAnimatedProp(sProp);
    final int gid = ctx.doc.geometries.length;

    if (_int(raw['d'], 1) == 3) {
      if (!pAnim && !sAnim) {
        final (List<int> verbs, List<double> coords) =
            _buildCcwEllipsePath(px, py, sx, sy);
        ctx.doc.geometries.add(
          IrGeometry(
            kind: GeometryKind.staticPath,
            fillRule: fillRule,
            verbs: verbs,
            coordinates: coords,
          ),
        );
        return gid;
      }
      // Animated CCW ellipse: fixed 4-cubic topology morphPath honoring `d == 3`.
      final Set<double> knots = <double>{};
      _collectPropKnots(pProp, knots);
      _collectPropKnots(sProp, knots);
      final List<double> sampleFrames = knots.length >= 2
          ? _buildSubdividedSampleFrames(knots, stepFrames: 2.0, maxSteps: 24)
          : <double>[ctx.doc.inPoint, ctx.doc.outPoint];
      List<int> baseVerbs = const <int>[];
      final List<IrKeyframe> kfs = <IrKeyframe>[];
      for (final double f in sampleFrames) {
        final (double fx, double fy) = _sampleAnimatedVec2(pProp, f, px, py);
        final (double fsx, double fsy) = _sampleAnimatedVec2(sProp, f, sx, sy);
        final (List<int> v, List<double> c) =
            _buildCcwEllipsePath(fx, fy, fsx, fsy);
        if (baseVerbs.isEmpty) baseVerbs = v;
        kfs.add(
          IrKeyframe(
            frame: f,
            valueType: KeyframeValueType.floatList,
            interpolation: InterpolationMode.linear,
            floatListValue: c,
          ),
        );
      }
      ctx.doc.geometries.add(
        IrGeometry(
          kind: GeometryKind.morphPath,
          fillRule: fillRule,
          verbs: baseVerbs,
          coordinates: kfs.first.floatListValue!,
        ),
      );
      if (kfs.length > 1) {
        ctx.anim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.geometry,
            targetId: gid,
            property: AnimatedProperty.pathVertices,
            valueType: KeyframeValueType.floatList,
            keyframes: kfs,
          ),
        );
      }
      return gid;
    }

    ctx.doc.geometries.add(
      IrGeometry(
        kind: GeometryKind.ellipse,
        fillRule: fillRule,
        params: <double>[px, py, sx / 2, sy / 2],
      ),
    );
    if (pProp != null) {
      _parseVec2Property(
        pProp,
        TrackTargetKind.geometry,
        gid,
        AnimatedProperty.position,
        ctx: ctx,
      );
    }
    if (sProp != null) {
      _parseVec2AsScalarTracks(
        sProp,
        TrackTargetKind.geometry,
        gid,
        AnimatedProperty.sizeX,
        AnimatedProperty.sizeY,
        scale: 0.5,
        ctx: ctx,
      );
    }
    return gid;
  }

  int _compilePolystarShape(
    Map<String, Object?> raw,
    PathFillRule fillRule,
    _LottieContext ctx,
  ) {
    final bool isStar = _int(raw['sy'], 1) == 1;
    final bool isCcw = _int(raw['d'], 1) == 3;
    final double pts = _staticScalar(raw['pt'], 5.0);
    final (double cx, double cy) = _staticVec2(raw['p'], 0, 0);
    final double or = _staticScalar(raw['or'], 50.0);
    final double ir = _staticScalar(raw['ir'], or * 0.5);
    final double os = _staticScalar(raw['os'], 0.0);
    final double isRound = _staticScalar(raw['is'], 0.0);
    final double rotDeg = _staticScalar(raw['r'], 0.0);
    final double rot = rotDeg * math.pi / 180.0;

    final Map<String, Object?>? ptProp = raw['pt'] is Map<String, Object?>
        ? raw['pt'] as Map<String, Object?>
        : null;
    final Map<String, Object?>? pProp = raw['p'] is Map<String, Object?>
        ? raw['p'] as Map<String, Object?>
        : null;
    final Map<String, Object?>? orProp = raw['or'] is Map<String, Object?>
        ? raw['or'] as Map<String, Object?>
        : null;
    final Map<String, Object?>? irProp = raw['ir'] is Map<String, Object?>
        ? raw['ir'] as Map<String, Object?>
        : null;
    final Map<String, Object?>? osProp = raw['os'] is Map<String, Object?>
        ? raw['os'] as Map<String, Object?>
        : null;
    final Map<String, Object?>? isProp = raw['is'] is Map<String, Object?>
        ? raw['is'] as Map<String, Object?>
        : null;
    final Map<String, Object?>? rProp = raw['r'] is Map<String, Object?>
        ? raw['r'] as Map<String, Object?>
        : null;

    final bool ptAnim = ptProp != null && _isAnimatedProp(ptProp);
    final bool pAnim = pProp != null && _isAnimatedProp(pProp);
    final bool orAnim = orProp != null && _isAnimatedProp(orProp);
    final bool irAnim = isStar && irProp != null && _isAnimatedProp(irProp);
    final bool osAnim = osProp != null && _isAnimatedProp(osProp);
    final bool isAnim = isStar && isProp != null && _isAnimatedProp(isProp);
    final bool rAnim = rProp != null && _isAnimatedProp(rProp);

    final int gid = ctx.doc.geometries.length;

    // Bake CCW polystars (`d == 3`) and animated roundness (`os`/`is`) into
    // staticPath / harmonized morphPath so winding and roundness animate cleanly.
    if (isCcw || osAnim || isAnim) {
      final bool anyAnim =
          ptAnim || pAnim || orAnim || irAnim || osAnim || isAnim || rAnim;
      if (!anyAnim) {
        final (List<int> verbs, List<double> coords) = _buildPolystarPath(
          isStar: isStar,
          points: pts,
          cx: cx,
          cy: cy,
          outerR: or,
          innerR: ir,
          outerRound: os,
          innerRound: isRound,
          rotation: rot,
          ccw: isCcw,
        );
        ctx.doc.geometries.add(
          IrGeometry(
            kind: GeometryKind.staticPath,
            fillRule: fillRule,
            verbs: verbs,
            coordinates: coords,
          ),
        );
        return gid;
      }
      final Set<double> knots = <double>{};
      _collectPropKnots(ptProp, knots);
      _collectPropKnots(pProp, knots);
      _collectPropKnots(orProp, knots);
      if (isStar) _collectPropKnots(irProp, knots);
      _collectPropKnots(osProp, knots);
      if (isStar) _collectPropKnots(isProp, knots);
      _collectPropKnots(rProp, knots);
      final List<double> sampleFrames = knots.length >= 2
          ? _buildSubdividedSampleFrames(knots, stepFrames: 2.0, maxSteps: 24)
          : <double>[ctx.doc.inPoint, ctx.doc.outPoint];
      final bool forceCubic = osAnim ||
          isAnim ||
          os.abs() > 1e-4 ||
          (isStar && isRound.abs() > 1e-4);
      final List<(List<int>, List<double>)> poses =
          <(List<int>, List<double>)>[];
      for (final double f in sampleFrames) {
        final double fPts = _sampleAnimatedScalar(ptProp, f, pts);
        final (double fCx, double fCy) = _sampleAnimatedVec2(pProp, f, cx, cy);
        final double fOr = _sampleAnimatedScalar(orProp, f, or);
        final double fIr = isStar ? _sampleAnimatedScalar(irProp, f, ir) : ir;
        final double fOs = _sampleAnimatedScalar(osProp, f, os);
        final double fIs =
            isStar ? _sampleAnimatedScalar(isProp, f, isRound) : isRound;
        final double fRot =
            _sampleAnimatedScalar(rProp, f, rotDeg) * math.pi / 180.0;
        poses.add(
          _buildPolystarPath(
            isStar: isStar,
            points: fPts,
            cx: fCx,
            cy: fCy,
            outerR: fOr,
            innerR: fIr,
            outerRound: fOs,
            innerRound: fIs,
            rotation: fRot,
            ccw: isCcw,
            forceCubic: forceCubic,
          ),
        );
      }
      final (List<int> verbs, List<List<double>> coords) =
          harmonizeMorphPaths(poses);
      ctx.doc.geometries.add(
        IrGeometry(
          kind: GeometryKind.morphPath,
          fillRule: fillRule,
          verbs: verbs,
          coordinates: coords.first,
        ),
      );
      if (coords.length > 1) {
        ctx.anim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.geometry,
            targetId: gid,
            property: AnimatedProperty.pathVertices,
            valueType: KeyframeValueType.floatList,
            keyframes: <IrKeyframe>[
              for (int k = 0; k < sampleFrames.length && k < coords.length; k++)
                IrKeyframe(
                  frame: sampleFrames[k],
                  valueType: KeyframeValueType.floatList,
                  interpolation: InterpolationMode.linear,
                  floatListValue: coords[k],
                ),
            ],
          ),
        );
      }
      return gid;
    }

    ctx.doc.geometries.add(
      IrGeometry(
        kind: GeometryKind.polystar,
        fillRule: fillRule,
        params: <double>[
          isStar ? 1.0 : 0.0,
          pts,
          cx,
          cy,
          or,
          ir,
          os,
          isRound,
          rot
        ],
      ),
    );

    if (ptProp != null) {
      _parseScalarProperty(
        ptProp,
        TrackTargetKind.geometry,
        gid,
        AnimatedProperty.starPoints,
        ctx: ctx,
      );
    }
    if (pProp != null) {
      _parseVec2Property(
        pProp,
        TrackTargetKind.geometry,
        gid,
        AnimatedProperty.position,
        ctx: ctx,
      );
    }
    if (orProp != null) {
      _parseScalarProperty(
        orProp,
        TrackTargetKind.geometry,
        gid,
        AnimatedProperty.outerRadius,
        ctx: ctx,
      );
    }
    if (irProp != null) {
      _parseScalarProperty(
        irProp,
        TrackTargetKind.geometry,
        gid,
        AnimatedProperty.innerRadius,
        ctx: ctx,
      );
    }
    if (rProp != null) {
      _parseScalarProperty(
        rProp,
        TrackTargetKind.geometry,
        gid,
        AnimatedProperty.starRotation,
        scale: math.pi / 180.0,
        ctx: ctx,
      );
    }
    return gid;
  }

  int? _compileShapePathProperty(
    Map<String, Object?>? prop,
    PathFillRule fillRule,
    _LottieContext ctx,
  ) {
    if (prop == null) return null;
    final bool animated = _isAnimatedProp(prop);
    final Object? k = prop['k'];

    if (!animated && k is Map<String, Object?>) {
      final (List<int> verbs, List<double> coords) = _lottieBezierToPath(k);
      final int gid = ctx.doc.geometries.length;
      ctx.doc.geometries.add(
        IrGeometry(
          kind: GeometryKind.staticPath,
          fillRule: fillRule,
          verbs: verbs,
          coordinates: coords,
        ),
      );
      return gid;
    }

    if (k is List<Object?> && k.isNotEmpty) {
      final List<(List<int>, List<double>)> rawShapes =
          <(List<int>, List<double>)>[];
      final List<IrKeyframe> kfs = <IrKeyframe>[];
      for (int ki = 0; ki < k.length; ki++) {
        final Object? rawKf = k[ki];
        if (rawKf is! Map<String, Object?>) continue;
        final double t = _num(rawKf['t'], 0.0);
        final Object? s = rawKf['s'] ??
            (ki > 0 && k[ki - 1] is Map<String, Object?>
                ? (k[ki - 1] as Map<String, Object?>)['e']
                : null);
        Map<String, Object?>? bezMap;
        if (s is List<Object?> &&
            s.isNotEmpty &&
            s.first is Map<String, Object?>) {
          bezMap = s.first as Map<String, Object?>;
        } else if (s is Map<String, Object?>) {
          bezMap = s;
        }
        if (bezMap == null) continue;
        final (List<int> v, List<double> c) =
            _lottieBezierToPath(bezMap, preserveCubicTopology: true);
        if (v.isEmpty) continue;
        rawShapes.add((v, c));
        final (
          InterpolationMode interp,
          double x1,
          double y1,
          double x2,
          double y2
        ) = _parseEasing(rawKf);
        kfs.add(
          IrKeyframe(
            frame: t,
            valueType: KeyframeValueType.floatList,
            interpolation: interp,
            easingX1: x1,
            easingY1: y1,
            easingX2: x2,
            easingY2: y2,
            floatListValue: c,
          ),
        );
      }
      if (rawShapes.isEmpty) return null;
      // H-IR-5: Harmonize mismatched vertex/segment counts across morph keyframes
      // via De Casteljau cubic subdivision so all 3 backends morph cleanly.
      final (List<int> baseVerbs, List<List<double>> harmonizedCoords) =
          harmonizeMorphPaths(rawShapes);
      for (int i = 0; i < kfs.length && i < harmonizedCoords.length; i++) {
        kfs[i].floatListValue = harmonizedCoords[i];
      }
      final List<double> baseCoords = harmonizedCoords.first;
      final int gid = ctx.doc.geometries.length;
      ctx.doc.geometries.add(
        IrGeometry(
          kind:
              kfs.length > 1 ? GeometryKind.morphPath : GeometryKind.staticPath,
          fillRule: fillRule,
          verbs: baseVerbs,
          coordinates: baseCoords,
        ),
      );
      if (kfs.length > 1) {
        ctx.anim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.geometry,
            targetId: gid,
            property: AnimatedProperty.pathVertices,
            valueType: KeyframeValueType.floatList,
            keyframes: kfs,
          ),
        );
      }
      return gid;
    }
    return null;
  }

  (List<int>, List<double>) _lottieBezierToPath(
    Map<String, Object?> bez, {
    bool preserveCubicTopology = false,
  }) {
    final List<Object?> verts = _list(bez['v']);
    final List<Object?> inTangents = _list(bez['i']);
    final List<Object?> outTangents = _list(bez['o']);
    final bool closed = bez['c'] == true;
    final List<int> verbs = <int>[];
    final List<double> coords = <double>[];
    if (verts.isEmpty) return (verbs, coords);

    (double, double) pt(List<Object?> list, int i) {
      if (i >= list.length) return (0.0, 0.0);
      final Object? item = list[i];
      if (item is List<Object?> && item.length >= 2) {
        return (_num(item[0], 0.0), _num(item[1], 0.0));
      }
      return (0.0, 0.0);
    }

    bool isZero(double x, double y) => x.abs() < 1e-6 && y.abs() < 1e-6;

    final (double x0, double y0) = pt(verts, 0);
    verbs.add(PathVerb.moveTo);
    coords.addAll(<double>[x0, y0]);

    for (int i = 1; i < verts.length; i++) {
      final (double px, double py) = pt(verts, i - 1);
      final (double ox, double oy) = pt(outTangents, i - 1);
      final (double nx, double ny) = pt(verts, i);
      final (double ix, double iy) = pt(inTangents, i);
      if (!preserveCubicTopology && isZero(ox, oy) && isZero(ix, iy)) {
        verbs.add(PathVerb.lineTo);
        coords.addAll(<double>[nx, ny]);
      } else {
        verbs.add(PathVerb.cubicTo);
        coords.addAll(<double>[px + ox, py + oy, nx + ix, ny + iy, nx, ny]);
      }
    }

    if (closed && verts.length > 1) {
      final int last = verts.length - 1;
      final (double px, double py) = pt(verts, last);
      final (double ox, double oy) = pt(outTangents, last);
      final (double ix, double iy) = pt(inTangents, 0);
      if (!preserveCubicTopology && isZero(ox, oy) && isZero(ix, iy)) {
        // Straight closing edge: `PathVerb.close` closes directly to (x0, y0)
        // with an intact miter join at vertex 0 (whereas a degenerate cubicTo
        // or redundant closing lineTo before close breaks Skia's miter join).
        verbs.add(PathVerb.close);
      } else {
        verbs.add(PathVerb.cubicTo);
        coords.addAll(<double>[px + ox, py + oy, x0 + ix, y0 + iy, x0, y0]);
        verbs.add(PathVerb.close);
      }
    }
    return (verbs, coords);
  }

  int _compileFill(Map<String, Object?> raw, _LottieContext ctx) {
    final int color = _staticColor(raw['c'], 0xFFFFFFFF);
    final double opacity = _staticScalar(raw['o'], 100.0) / 100.0;
    final int pid = ctx.doc.paints.length;
    ctx.fillRuleByPaintId[pid] =
        _int(raw['r'], 1) == 2 ? PathFillRule.evenOdd : PathFillRule.nonZero;
    ctx.doc.paints.add(
      IrPaint(
        style: CodecPaintStyle.fill,
        color: color,
        opacity: opacity,
        blendMode: _mapBlendMode(_int(raw['bm'], 0)),
      ),
    );
    if (raw['c'] is Map<String, Object?>) {
      _parseColorProperty(
        raw['c'] as Map<String, Object?>,
        TrackTargetKind.paint,
        pid,
        ctx,
      );
    }
    if (raw['o'] is Map<String, Object?>) {
      _parseScalarProperty(
        raw['o'] as Map<String, Object?>,
        TrackTargetKind.paint,
        pid,
        AnimatedProperty.opacity,
        scale: 0.01,
        ctx: ctx,
      );
    }
    return pid;
  }

  int _compileStroke(Map<String, Object?> raw, _LottieContext ctx) {
    final int color = _staticColor(raw['c'], 0xFFFFFFFF);
    final double opacity = _staticScalar(raw['o'], 100.0) / 100.0;
    final double width = _staticScalar(raw['w'], 1.0);
    final CodecStrokeCap cap = switch (_int(raw['lc'], 1)) {
      2 => CodecStrokeCap.round,
      3 => CodecStrokeCap.square,
      _ => CodecStrokeCap.butt,
    };
    final CodecStrokeJoin join = switch (_int(raw['lj'], 1)) {
      2 => CodecStrokeJoin.round,
      3 => CodecStrokeJoin.bevel,
      _ => CodecStrokeJoin.miter,
    };
    final double miter = _num(raw['ml'], 4.0);

    // Dashes (`d`) — H-LOT-9: supports both static and animated dash/gap entries
    final List<double> dashes = <double>[];
    final List<Map<String, Object?>?> dashProps = <Map<String, Object?>?>[];
    double dashOffset = 0.0;
    Map<String, Object?>? dashOffsetProp;
    for (final Object? dItem in _list(raw['d'])) {
      if (dItem is! Map<String, Object?>) continue;
      final String n = (dItem['n'] as String?) ?? '';
      if (n == 'o') {
        dashOffset = _staticScalar(dItem['v'], 0.0);
        if (dItem['v'] is Map<String, Object?>) {
          dashOffsetProp = dItem['v'] as Map<String, Object?>;
        }
      } else {
        dashes.add(_staticScalar(dItem['v'], 4.0));
        dashProps.add(dItem['v'] as Map<String, Object?>?);
      }
    }

    final int pid = ctx.doc.paints.length;
    ctx.doc.paints.add(
      IrPaint(
        style: CodecPaintStyle.stroke,
        color: color,
        opacity: opacity,
        blendMode: _mapBlendMode(_int(raw['bm'], 0)),
        strokeWidth: width,
        strokeCap: cap,
        strokeJoin: join,
        miterLimit: miter,
        dashArray: dashes.isEmpty ? null : dashes,
        dashOffset: dashOffset,
      ),
    );
    if (raw['c'] is Map<String, Object?>) {
      _parseColorProperty(
        raw['c'] as Map<String, Object?>,
        TrackTargetKind.paint,
        pid,
        ctx,
      );
    }
    if (raw['o'] is Map<String, Object?>) {
      _parseScalarProperty(
        raw['o'] as Map<String, Object?>,
        TrackTargetKind.paint,
        pid,
        AnimatedProperty.opacity,
        scale: 0.01,
        ctx: ctx,
      );
    }
    if (raw['w'] is Map<String, Object?>) {
      _parseScalarProperty(
        raw['w'] as Map<String, Object?>,
        TrackTargetKind.paint,
        pid,
        AnimatedProperty.strokeWidth,
        ctx: ctx,
      );
    }
    if (dashOffsetProp != null) {
      _parseScalarProperty(
        dashOffsetProp,
        TrackTargetKind.paint,
        pid,
        AnimatedProperty.dashOffset,
        ctx: ctx,
      );
    }
    _emitAnimatedDashArrayTrack(dashProps, dashes, pid, ctx);
    return pid;
  }

  int _compileGradientFill(Map<String, Object?> raw, _LottieContext ctx) {
    final int shaderId = _compileGradientShader(raw, ctx);
    final int pid = ctx.doc.paints.length;
    ctx.fillRuleByPaintId[pid] =
        _int(raw['r'], 1) == 2 ? PathFillRule.evenOdd : PathFillRule.nonZero;
    ctx.doc.paints.add(
      IrPaint(
        style: CodecPaintStyle.fill,
        color: 0xFFFFFFFF,
        opacity: _staticScalar(raw['o'], 100.0) / 100.0,
        blendMode: _mapBlendMode(_int(raw['bm'], 0)),
        shaderId: shaderId,
      ),
    );
    if (raw['o'] is Map<String, Object?>) {
      _parseScalarProperty(
        raw['o'] as Map<String, Object?>,
        TrackTargetKind.paint,
        pid,
        AnimatedProperty.opacity,
        scale: 0.01,
        ctx: ctx,
      );
    }
    return pid;
  }

  int _compileGradientStroke(Map<String, Object?> raw, _LottieContext ctx) {
    final int shaderId = _compileGradientShader(raw, ctx);
    final List<double> dashes = <double>[];
    final List<Map<String, Object?>?> dashProps = <Map<String, Object?>?>[];
    double dashOffset = 0.0;
    Map<String, Object?>? dashOffsetProp;
    for (final Object? dItem in _list(raw['d'])) {
      if (dItem is! Map<String, Object?>) continue;
      final String n = (dItem['n'] as String?) ?? '';
      if (n == 'o') {
        dashOffset = _staticScalar(dItem['v'], 0.0);
        if (dItem['v'] is Map<String, Object?>) {
          dashOffsetProp = dItem['v'] as Map<String, Object?>;
        }
      } else {
        dashes.add(_staticScalar(dItem['v'], 4.0));
        dashProps.add(dItem['v'] as Map<String, Object?>?);
      }
    }

    final int pid = ctx.doc.paints.length;
    ctx.doc.paints.add(
      IrPaint(
        style: CodecPaintStyle.stroke,
        color: 0xFFFFFFFF,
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
        dashArray: dashes.isEmpty ? null : dashes,
        dashOffset: dashOffset,
      ),
    );
    if (raw['o'] is Map<String, Object?>) {
      _parseScalarProperty(
        raw['o'] as Map<String, Object?>,
        TrackTargetKind.paint,
        pid,
        AnimatedProperty.opacity,
        scale: 0.01,
        ctx: ctx,
      );
    }
    if (raw['w'] is Map<String, Object?>) {
      _parseScalarProperty(
        raw['w'] as Map<String, Object?>,
        TrackTargetKind.paint,
        pid,
        AnimatedProperty.strokeWidth,
        ctx: ctx,
      );
    }
    if (dashOffsetProp != null) {
      _parseScalarProperty(
        dashOffsetProp,
        TrackTargetKind.paint,
        pid,
        AnimatedProperty.dashOffset,
        ctx: ctx,
      );
    }
    _emitAnimatedDashArrayTrack(dashProps, dashes, pid, ctx);
    return pid;
  }

  int _compileGradientShader(Map<String, Object?> raw, _LottieContext ctx) {
    final bool isRadial = _int(raw['t'], 1) == 2;
    final (double sx, double sy) = _staticVec2(raw['s'], 0, 0);
    final (double ex, double ey) = _staticVec2(raw['e'], 100, 0);
    final Map<String, Object?> gMap =
        (raw['g'] as Map<String, Object?>?) ?? const <String, Object?>{};
    final int stopCount = _int(gMap['p'], 2);
    final Object? gkRaw = gMap['k'];
    final List<double> stopValues = _staticFloatList(gkRaw);
    final (List<int> colors, List<double> offsets) =
        _parseLottieGradientStops(stopValues, stopCount);

    final Map<String, Object?>? sProp = raw['s'] is Map<String, Object?>
        ? raw['s'] as Map<String, Object?>
        : null;
    final Map<String, Object?>? eProp = raw['e'] is Map<String, Object?>
        ? raw['e'] as Map<String, Object?>
        : null;
    final Map<String, Object?>? hProp = raw['h'] is Map<String, Object?>
        ? raw['h'] as Map<String, Object?>
        : null;
    final Map<String, Object?>? aProp = raw['a'] is Map<String, Object?>
        ? raw['a'] as Map<String, Object?>
        : null;
    final bool sAnim = sProp != null && _isAnimatedProp(sProp);
    final bool eAnim = eProp != null && _isAnimatedProp(eProp);
    final bool hAnim = isRadial && hProp != null && _isAnimatedProp(hProp);
    final bool aAnim = isRadial && aProp != null && _isAnimatedProp(aProp);

    final double radius =
        math.sqrt((ex - sx) * (ex - sx) + (ey - sy) * (ey - sy));
    final double staticHLen = _staticScalar(raw['h'], 0.0).clamp(-99.0, 99.0);
    final double staticHAngDeg = _staticScalar(raw['a'], 0.0);
    final bool animateHighlight = isRadial &&
        (hAnim || aAnim || ((sAnim || eAnim) && staticHLen.abs() > 1e-4));

    (double, double) computeFocal(
      double fx,
      double fy,
      double gx,
      double gy,
      double hLen,
      double hAngDeg,
    ) {
      final double r = math.sqrt((gx - fx) * (gx - fx) + (gy - fy) * (gy - fy));
      final double clampedH = hLen.clamp(-99.0, 99.0);
      if (clampedH.abs() <= 1e-4 || r <= 1e-5) return (fx, fy);
      final double baseAngle = math.atan2(gy - fy, gx - fx);
      final double focalAngle = baseAngle + hAngDeg * math.pi / 180.0;
      final double dist = r * (clampedH / 100.0);
      return (
        fx + math.cos(focalAngle) * dist,
        fy + math.sin(focalAngle) * dist
      );
    }

    double baseStartX = sx;
    double baseStartY = sy;
    double baseEndX = ex;
    double baseEndY = ey;
    double? focalX;
    double? focalY;
    if (isRadial && !animateHighlight) {
      if (staticHLen.abs() > 1e-4 && radius > 1e-5) {
        final (double fx, double fy) =
            computeFocal(sx, sy, ex, ey, staticHLen, staticHAngDeg);
        focalX = fx;
        focalY = fy;
      }
    } else if (animateHighlight) {
      final (double fx0, double fy0) =
          computeFocal(sx, sy, ex, ey, staticHLen, staticHAngDeg);
      baseStartX = fx0;
      baseStartY = fy0;
      baseEndX = fx0 + (ex - sx);
      baseEndY = fy0 + (ey - sy);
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
    if (gkRaw is Map<String, Object?> &&
        _isAnimatedProp(gkRaw) &&
        gkRaw['k'] is List<Object?>) {
      final List<Object?> rawKfs = gkRaw['k'] as List<Object?>;
      final List<
          (
            double frame,
            List<double> vals,
            InterpolationMode interp,
            double x1,
            double y1,
            double x2,
            double y2
          )> parsed = <(
        double,
        List<double>,
        InterpolationMode,
        double,
        double,
        double,
        double
      )>[];
      int maxAlphaCount = 0;
      for (int i = 0; i < rawKfs.length; i++) {
        final Object? item = rawKfs[i];
        if (item is! Map<String, Object?>) continue;
        final double t = _num(item['t'], 0.0);
        final Object? src = item['s'] ??
            (i > 0 && rawKfs[i - 1] is Map<String, Object?>
                ? (rawKfs[i - 1] as Map<String, Object?>)['e']
                : null);
        if (src is! List<Object?> || src.isEmpty) continue;
        final List<double> vals =
            src.map((Object? e) => _num(e, 0.0)).toList(growable: false);
        final int alphaPairs = vals.length > stopCount * 4
            ? (vals.length - stopCount * 4) ~/ 2
            : 0;
        if (alphaPairs > maxAlphaCount) maxAlphaCount = alphaPairs;
        final (
          InterpolationMode interp,
          double x1,
          double y1,
          double x2,
          double y2
        ) = _parseEasing(item);
        parsed.add((t, vals, interp, x1, y1, x2, y2));
      }
      if (parsed.length > 1) {
        // Check whether any keyframe contains non-50% Bodymovin midpoint stops
        // so all keyframes expand with identical stop-list topology.
        final bool expandMidpoints = parsed.any(
          (e) => _hasNonCenterMidpoint(e.$2, stopCount),
        );
        final List<IrKeyframe> stopKfs = <IrKeyframe>[];
        for (final (
              double t,
              List<double> vals,
              InterpolationMode interp,
              double x1,
              double y1,
              double x2,
              double y2
            ) in parsed) {
          final List<double> packed = _packLottieGradientStops(
            vals,
            stopCount,
            maxAlphaCount,
            expandMidpoints: expandMidpoints,
          );
          if (packed.length >= 5) {
            stopKfs.add(
              IrKeyframe(
                frame: t,
                valueType: KeyframeValueType.floatList,
                interpolation: interp,
                easingX1: x1,
                easingY1: y1,
                easingX2: x2,
                easingY2: y2,
                floatListValue: packed,
              ),
            );
          }
        }
        if (stopKfs.length > 1) {
          ctx.anim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.shader,
              targetId: sid,
              property: AnimatedProperty.gradientStops,
              valueType: KeyframeValueType.floatList,
              keyframes: stopKfs,
            ),
          );
        }
      }
    }
    if (animateHighlight) {
      // Lower animated radial gradient highlight length `h` / angle `a` into
      // sampled `gradientStart` (moving highlight center) and `gradientEnd`
      // (preserving radial span `R(t)`) tracks so all 3 backends animate cleanly.
      final Set<double> knots = <double>{};
      _collectPropKnots(sProp, knots);
      _collectPropKnots(eProp, knots);
      _collectPropKnots(hProp, knots);
      _collectPropKnots(aProp, knots);
      final List<double> sampleFrames = knots.length >= 2
          ? _buildSubdividedSampleFrames(knots, stepFrames: 2.0, maxSteps: 32)
          : <double>[ctx.doc.inPoint, ctx.doc.outPoint];
      final List<IrKeyframe> startKfs = <IrKeyframe>[];
      final List<IrKeyframe> endKfs = <IrKeyframe>[];
      for (final double f in sampleFrames) {
        final (double fx, double fy) = _sampleAnimatedVec2(sProp, f, sx, sy);
        final (double gx, double gy) = _sampleAnimatedVec2(eProp, f, ex, ey);
        final double hF = _sampleAnimatedScalar(hProp, f, staticHLen);
        final double aF = _sampleAnimatedScalar(aProp, f, staticHAngDeg);
        final (double focX, double focY) = computeFocal(fx, fy, gx, gy, hF, aF);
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
      if (startKfs.length > 1) {
        ctx.anim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.shader,
            targetId: sid,
            property: AnimatedProperty.gradientStart,
            valueType: KeyframeValueType.vec2,
            keyframes: startKfs,
          ),
        );
        ctx.anim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.shader,
            targetId: sid,
            property: AnimatedProperty.gradientEnd,
            valueType: KeyframeValueType.vec2,
            keyframes: endKfs,
          ),
        );
      }
    } else {
      if (sProp != null) {
        _parseVec2Property(
          sProp,
          TrackTargetKind.shader,
          sid,
          AnimatedProperty.gradientStart,
          ctx: ctx,
        );
      }
      if (eProp != null) {
        _parseVec2Property(
          eProp,
          TrackTargetKind.shader,
          sid,
          AnimatedProperty.gradientEnd,
          ctx: ctx,
        );
      }
    }
    return sid;
  }

  /// Detects whether a Bodymovin-exported `2N-1` RGB stop list contains any
  /// odd-indexed AE midpoint stop whose color is `(c[i-1] + c[i+1]) / 2` and
  /// whose relative offset deviates from `0.5`.
  static bool _hasNonCenterMidpoint(List<double> stopValues, int stopCount) {
    if (stopCount < 3 ||
        stopCount.isEven ||
        stopValues.length < stopCount * 4) {
      return false;
    }
    bool allOddAreAvg = true;
    bool anySkewed = false;
    for (int i = 1; i + 1 < stopCount; i += 2) {
      final double t0 = stopValues[(i - 1) * 4].clamp(0.0, 1.0);
      final double tm = stopValues[i * 4].clamp(0.0, 1.0);
      final double t1 = stopValues[(i + 1) * 4].clamp(0.0, 1.0);
      final double r0 = stopValues[(i - 1) * 4 + 1];
      final double g0 = stopValues[(i - 1) * 4 + 2];
      final double b0 = stopValues[(i - 1) * 4 + 3];
      final double rm = stopValues[i * 4 + 1];
      final double gm = stopValues[i * 4 + 2];
      final double bm = stopValues[i * 4 + 3];
      final double r1 = stopValues[(i + 1) * 4 + 1];
      final double g1 = stopValues[(i + 1) * 4 + 2];
      final double b1 = stopValues[(i + 1) * 4 + 3];
      if ((rm - (r0 + r1) * 0.5).abs() > 0.015 ||
          (gm - (g0 + g1) * 0.5).abs() > 0.015 ||
          (bm - (b0 + b1) * 0.5).abs() > 0.015) {
        allOddAreAvg = false;
        break;
      }
      final double span = t1 - t0;
      if (span > 1e-4) {
        final double m = (tm - t0) / span;
        if ((m - 0.5).abs() > 0.015 && m > 0.01 && m < 0.99) {
          anySkewed = true;
        }
      }
    }
    return allOddAreAvg && anySkewed;
  }

  /// Expands Bodymovin-exported AE gradient midpoint stops (`2N-1` stops where
  /// odd entries are 50%-color midpoint diamonds) along Adobe's exact midpoint
  /// power curve so linear GPU/Skia gradients match After Effects.
  static List<(double t, double r, double g, double b)> _expandMidpointRgbStops(
    List<(double t, double r, double g, double b)> rgbStops, {
    required bool forceUniformSubdiv,
  }) {
    final int n = rgbStops.length;
    if (n < 3 || n.isEven) return rgbStops;
    // Verify all odd stops are 50/50 color averages of their neighbors
    bool anySkewed = false;
    for (int i = 1; i + 1 < n; i += 2) {
      final (double t0, double r0, double g0, double b0) = rgbStops[i - 1];
      final (double tm, double rm, double gm, double bm) = rgbStops[i];
      final (double t1, double r1, double g1, double b1) = rgbStops[i + 1];
      if ((rm - (r0 + r1) * 0.5).abs() > 0.015 ||
          (gm - (g0 + g1) * 0.5).abs() > 0.015 ||
          (bm - (b0 + b1) * 0.5).abs() > 0.015) {
        return rgbStops;
      }
      final double span = t1 - t0;
      if (span > 1e-4) {
        final double m = (tm - t0) / span;
        if ((m - 0.5).abs() > 0.015 && m > 0.01 && m < 0.99) {
          anySkewed = true;
        }
      }
    }
    if (!anySkewed && !forceUniformSubdiv) return rgbStops;

    const int kSub = 16;
    final List<(double t, double r, double g, double b)> out =
        <(double, double, double, double)>[];
    for (int i = 0; i + 2 < n; i += 2) {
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
        final double w1;
        if (!isSkewed) {
          w1 = u;
        } else if (m <= 0.5) {
          final double p = math.log(0.5) / math.log(1.0 - m);
          w1 = 1.0 - math.pow(1.0 - u, p).toDouble();
        } else {
          final double p = math.log(0.5) / math.log(m);
          w1 = math.pow(u, p).toDouble();
        }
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

  static (List<int>, List<double>) _parseLottieGradientStops(
    List<double> stopValues,
    int stopCount,
  ) {
    List<(double t, double r, double g, double b)> rgbStops =
        <(double, double, double, double)>[];
    for (int i = 0; i < stopCount && i * 4 + 3 < stopValues.length; i++) {
      rgbStops.add((
        stopValues[i * 4].clamp(0.0, 1.0),
        stopValues[i * 4 + 1].clamp(0.0, 1.0),
        stopValues[i * 4 + 2].clamp(0.0, 1.0),
        stopValues[i * 4 + 3].clamp(0.0, 1.0),
      ));
    }
    rgbStops = _expandMidpointRgbStops(rgbStops, forceUniformSubdiv: false);
    final List<(double t, double a)> alphaStops = <(double, double)>[];
    final int alphaStart = stopCount * 4;
    for (int i = alphaStart; i + 1 < stopValues.length; i += 2) {
      alphaStops.add((
        stopValues[i].clamp(0.0, 1.0),
        stopValues[i + 1].clamp(0.0, 1.0),
      ));
    }

    final List<int> colors = <int>[];
    final List<double> offsets = <double>[];
    if (rgbStops.isNotEmpty) {
      if (alphaStops.isEmpty) {
        for (final (double t, double r, double g, double b) in rgbStops) {
          offsets.add(t);
          colors.add(
            0xFF000000 |
                ((r * 255).round().clamp(0, 255) << 16) |
                ((g * 255).round().clamp(0, 255) << 8) |
                (b * 255).round().clamp(0, 255),
          );
        }
      } else {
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
        for (final double t in uniqueOffsets) {
          final (double r, double g, double b) = _sampleLottieRgb(rgbStops, t);
          final double a = _sampleLottieAlpha(alphaStops, t);
          offsets.add(t);
          colors.add(
            ((a * 255).round().clamp(0, 255) << 24) |
                ((r * 255).round().clamp(0, 255) << 16) |
                ((g * 255).round().clamp(0, 255) << 8) |
                (b * 255).round().clamp(0, 255),
          );
        }
      }
    }
    if (colors.isEmpty) {
      colors.addAll(<int>[0xFFFFFFFF, 0xFF000000]);
      offsets.addAll(<double>[0.0, 1.0]);
    }
    return (colors, offsets);
  }

  /// Packs Lottie gradient color & alpha stops into a fixed-length
  /// `[offset, r, g, b, a, ...]` list so every keyframe in an
  /// `AnimatedProperty.gradientStops` track has identical topology.
  static List<double> _packLottieGradientStops(
    List<double> stopValues,
    int stopCount,
    int targetAlphaCount, {
    bool expandMidpoints = false,
  }) {
    List<(double t, double r, double g, double b)> rgbStops =
        <(double, double, double, double)>[];
    for (int i = 0; i < stopCount && i * 4 + 3 < stopValues.length; i++) {
      rgbStops.add((
        stopValues[i * 4].clamp(0.0, 1.0),
        stopValues[i * 4 + 1].clamp(0.0, 1.0),
        stopValues[i * 4 + 2].clamp(0.0, 1.0),
        stopValues[i * 4 + 3].clamp(0.0, 1.0),
      ));
    }
    if (rgbStops.isEmpty) return const <double>[];
    while (rgbStops.length < stopCount) {
      rgbStops.add(rgbStops.last);
    }
    if (expandMidpoints) {
      rgbStops = _expandMidpointRgbStops(rgbStops, forceUniformSubdiv: true);
    }

    final List<(double t, double a)> alphaStops = <(double, double)>[];
    final int alphaStart = stopCount * 4;
    for (int i = alphaStart; i + 1 < stopValues.length; i += 2) {
      alphaStops.add((
        stopValues[i].clamp(0.0, 1.0),
        stopValues[i + 1].clamp(0.0, 1.0),
      ));
    }

    if (targetAlphaCount <= 0) {
      final List<double> out = <double>[];
      for (final (double t, double r, double g, double b) in rgbStops) {
        final double a =
            alphaStops.isEmpty ? 1.0 : _sampleLottieAlpha(alphaStops, t);
        out
          ..add(t)
          ..add(r)
          ..add(g)
          ..add(b)
          ..add(a);
      }
      return out;
    }

    final List<double> allOffsets = <double>[
      for (final (double t, _, _, _) in rgbStops) t,
      for (int i = 0; i < targetAlphaCount; i++)
        i < alphaStops.length
            ? alphaStops[i].$1
            : (alphaStops.isNotEmpty ? alphaStops.last.$1 : 1.0),
    ]..sort();

    final List<double> out = <double>[];
    for (final double t in allOffsets) {
      final (double r, double g, double b) = _sampleLottieRgb(rgbStops, t);
      final double a =
          alphaStops.isEmpty ? 1.0 : _sampleLottieAlpha(alphaStops, t);
      out
        ..add(t)
        ..add(r)
        ..add(g)
        ..add(b)
        ..add(a);
    }
    return out;
  }

  static (double, double, double) _sampleLottieRgb(
    List<(double, double, double, double)> rgbStops,
    double t,
  ) {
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

  static double _sampleLottieAlpha(
      List<(double, double)> alphaStops, double t) {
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

  int _compileTrimPath(Map<String, Object?> raw, _LottieContext ctx) {
    final double s = _staticScalar(raw['s'], 0.0) / 100.0;
    final double e = _staticScalar(raw['e'], 100.0) / 100.0;
    final double o = _staticScalar(raw['o'], 0.0) / 360.0;
    final int mode = _int(raw['m'], 1) == 2
        ? TrimPathMode.individually.index
        : TrimPathMode.simultaneously.index;
    final int fxId = ctx.doc.effects.length;
    ctx.doc.effects.add(
      IrEffect(
        kind: EffectKind.trimPath,
        params: <double>[s, e, o],
        intParams: <int>[mode],
      ),
    );
    if (raw['s'] is Map<String, Object?>) {
      _parseScalarProperty(
        raw['s'] as Map<String, Object?>,
        TrackTargetKind.effect,
        fxId,
        AnimatedProperty.trimStart,
        scale: 0.01,
        ctx: ctx,
      );
    }
    if (raw['e'] is Map<String, Object?>) {
      _parseScalarProperty(
        raw['e'] as Map<String, Object?>,
        TrackTargetKind.effect,
        fxId,
        AnimatedProperty.trimEnd,
        scale: 0.01,
        ctx: ctx,
      );
    }
    if (raw['o'] is Map<String, Object?>) {
      _parseScalarProperty(
        raw['o'] as Map<String, Object?>,
        TrackTargetKind.effect,
        fxId,
        AnimatedProperty.trimOffset,
        scale: 1.0 / 360.0,
        ctx: ctx,
      );
    }
    return fxId;
  }

  int _compileRoundCorners(Map<String, Object?> raw, _LottieContext ctx) {
    final double r = _staticScalar(raw['r'], 0.0);
    final int fxId = ctx.doc.effects.length;
    ctx.doc.effects
        .add(IrEffect(kind: EffectKind.roundCorners, params: <double>[r]));
    if (raw['r'] is Map<String, Object?>) {
      _parseScalarProperty(
        raw['r'] as Map<String, Object?>,
        TrackTargetKind.effect,
        fxId,
        AnimatedProperty.roundRadius,
        ctx: ctx,
      );
    }
    return fxId;
  }

  static const int _kMaxUnrolledRepeaterCopies = 64;

  int _maxRepeaterCopies(Object? cProp) {
    if (cProp is Map<String, Object?> &&
        _isAnimatedProp(cProp) &&
        cProp['k'] is List<Object?>) {
      double maxC = _staticScalar(cProp, 1.0);
      final List<Object?> kfs = cProp['k'] as List<Object?>;
      for (int i = 0; i < kfs.length; i++) {
        final Object? item = kfs[i];
        if (item is! Map<String, Object?>) continue;
        final Object? src = item['s'] ??
            (i > 0 && kfs[i - 1] is Map<String, Object?>
                ? (kfs[i - 1] as Map<String, Object?>)['e']
                : null);
        if (src != null) {
          final double v = _extractFirstNum(src, 0.0);
          if (v > maxC) maxC = v;
        }
      }
      return maxC.ceil();
    }
    return _staticScalar(cProp, 1.0).round();
  }

  bool _shouldUnrollRepeater(Map<String, Object?> raw) {
    final int maxCopies = _maxRepeaterCopies(raw['c']);
    if (maxCopies < 1 || maxCopies > _kMaxUnrolledRepeaterCopies) return false;
    final Map<String, Object?> tr =
        (raw['tr'] as Map<String, Object?>?) ?? const <String, Object?>{};
    for (final String k in const <String>[
      'p',
      'a',
      's',
      'r',
      'rz',
      'so',
      'eo'
    ]) {
      final Object? v = tr[k];
      if (v is Map<String, Object?> && _isAnimatedProp(v)) return true;
    }
    return false;
  }

  void _applyAnimatedRepeaterToSubtree(
    Map<String, Object?> raw, {
    required IrComposition comp,
    required int compIdx,
    required int parentNodeId,
    required int subtreeStartIdx,
    required _LottieContext ctx,
  }) {
    final int subtreeEndIdx = comp.nodes.length;
    if (subtreeStartIdx >= subtreeEndIdx) return;

    final Map<String, Object?>? cProp = raw['c'] is Map<String, Object?>
        ? raw['c'] as Map<String, Object?>
        : null;
    final bool cAnim = cProp != null && _isAnimatedProp(cProp);
    final double baseCopies = _staticScalar(raw['c'], 1.0);
    final int copies =
        _maxRepeaterCopies(raw['c']).clamp(1, _kMaxUnrolledRepeaterCopies);
    // Composite order `m`: `1` = Below (copy 0 drawn on top -> emit copies-1..0),
    // `2` = Above (copy 0 drawn at bottom -> emit 0..copies-1).
    final int composite = _int(raw['m'], 1);
    final Map<String, Object?>? oProp = raw['o'] is Map<String, Object?>
        ? raw['o'] as Map<String, Object?>
        : null;
    final Map<String, Object?> tr =
        (raw['tr'] as Map<String, Object?>?) ?? const <String, Object?>{};
    final Map<String, Object?>? pProp = tr['p'] is Map<String, Object?>
        ? tr['p'] as Map<String, Object?>
        : null;
    final Map<String, Object?>? aProp = tr['a'] is Map<String, Object?>
        ? tr['a'] as Map<String, Object?>
        : null;
    final Map<String, Object?>? sProp = tr['s'] is Map<String, Object?>
        ? tr['s'] as Map<String, Object?>
        : null;
    final Object? rRaw = tr['r'] ?? tr['rz'];
    final Map<String, Object?>? rProp =
        rRaw is Map<String, Object?> ? rRaw : null;
    final Map<String, Object?>? soProp = tr['so'] is Map<String, Object?>
        ? tr['so'] as Map<String, Object?>
        : null;
    final Map<String, Object?>? eoProp = tr['eo'] is Map<String, Object?>
        ? tr['eo'] as Map<String, Object?>
        : null;

    final double baseOff = _staticScalar(oProp, 0.0);
    final (double baseAx, double baseAy) = _staticVec2(aProp, 0.0, 0.0);
    final (double basePx, double basePy) = _staticVec2(pProp, 0.0, 0.0);
    final (double baseSx, double baseSy) = _staticVec2(sProp, 100.0, 100.0);
    final double baseRotDeg = _staticScalar(rRaw, 0.0);
    final double baseSo = _staticScalar(soProp, 100.0);
    final double baseEo = _staticScalar(eoProp, 100.0);

    // Collect keyframe sample times across all animated repeater properties.
    final Set<double> knotSet = <double>{};
    _collectPropKnots(cProp, knotSet);
    _collectPropKnots(oProp, knotSet);
    _collectPropKnots(pProp, knotSet);
    _collectPropKnots(aProp, knotSet);
    _collectPropKnots(sProp, knotSet);
    _collectPropKnots(rProp, knotSet);
    _collectPropKnots(soProp, knotSet);
    _collectPropKnots(eoProp, knotSet);

    final List<double> sampleFrames = knotSet.length >= 2
        ? _buildSubdividedSampleFrames(knotSet, stepFrames: 4.0, maxSteps: 32)
        : knotSet.toList();

    // Snapshot original subtree nodes & tracks referencing them so EVERY copy
    // (including `copies == 1`) preserves all node animation tracks!
    final List<int> origDirectChildren = <int>[];
    for (int ni = subtreeStartIdx; ni < subtreeEndIdx; ni++) {
      if (comp.nodes[ni].parentId == parentNodeId) {
        origDirectChildren.add(ni);
      }
    }
    if (origDirectChildren.isEmpty) return;

    final List<IrTrack> origNodeTracks = ctx.anim.tracks
        .where(
          (IrTrack t) =>
              t.targetKind == TrackTargetKind.node &&
              t.compositionIndex == compIdx &&
              t.targetId >= subtreeStartIdx &&
              t.targetId < subtreeEndIdx,
        )
        .toList();

    IrNode buildCopyWrapper(int ci) {
      final double k0 = ci + baseOff;
      final double frac0 = baseCopies > 1e-4 ? ci / baseCopies : 0.0;
      final double vis0 = cAnim ? (baseCopies - ci).clamp(0.0, 1.0) : 1.0;
      final double op0 = (((baseSo + (baseEo - baseSo) * frac0) / 100.0) * vis0)
          .clamp(0.0, 1.0);
      final double sx0 = math.pow(baseSx / 100.0, k0).toDouble();
      final double sy0 = math.pow(baseSy / 100.0, k0).toDouble();
      final int wrapId = comp.nodes.length;
      final IrNode wrap = IrNode(
        id: wrapId,
        kind: NodeKind.group,
        parentId: parentNodeId,
        opacity: op0,
        transform: IrTransform(
          anchorX: baseAx,
          anchorY: baseAy,
          posX: basePx * k0 + baseAx,
          posY: basePy * k0 + baseAy,
          scaleX: sx0,
          scaleY: sy0,
          rotation: (baseRotDeg * math.pi / 180.0) * k0,
        ),
      );
      comp.nodes.add(wrap);

      if (sampleFrames.length > 1) {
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
          final double copiesF =
              cAnim ? _sampleAnimatedScalar(cProp, f, baseCopies) : baseCopies;
          final double offF = _sampleAnimatedScalar(oProp, f, baseOff);
          final (double axF, double ayF) =
              _sampleAnimatedVec2(aProp, f, baseAx, baseAy);
          final (double pxF, double pyF) =
              _sampleAnimatedVec2(pProp, f, basePx, basePy);
          final (double sxRaw, double syRaw) =
              _sampleAnimatedVec2(sProp, f, baseSx, baseSy);
          final double rotDegF = _sampleAnimatedScalar(rProp, f, baseRotDeg);
          final double soF = _sampleAnimatedScalar(soProp, f, baseSo);
          final double eoF = _sampleAnimatedScalar(eoProp, f, baseEo);

          final double kF = ci + offF;
          final double fracF = copiesF > 1e-4 ? ci / copiesF : 0.0;
          final double visF = cAnim ? (copiesF - ci).clamp(0.0, 1.0) : 1.0;
          final double posX = pxF * kF + axF;
          final double posY = pyF * kF + ayF;
          final double sxF = math.pow(sxRaw / 100.0, kF).toDouble();
          final double syF = math.pow(syRaw / 100.0, kF).toDouble();
          final double rotF = (rotDegF * math.pi / 180.0) * kF;
          final double opF =
              (((soF + (eoF - soF) * fracF) / 100.0) * visF).clamp(0.0, 1.0);

          if ((posX - wrap.transform.posX).abs() > 1e-3 ||
              (posY - wrap.transform.posY).abs() > 1e-3) {
            posVaries = true;
          }
          if ((axF - wrap.transform.anchorX).abs() > 1e-3 ||
              (ayF - wrap.transform.anchorY).abs() > 1e-3) {
            ancVaries = true;
          }
          if ((sxF - wrap.transform.scaleX).abs() > 1e-4 ||
              (syF - wrap.transform.scaleY).abs() > 1e-4) {
            scVaries = true;
          }
          if ((rotF - wrap.transform.rotation).abs() > 1e-4) {
            rotVaries = true;
          }
          if ((opF - wrap.opacity).abs() > 1e-4) {
            opVaries = true;
          }

          posKfs.add(IrKeyframe(
              frame: f,
              valueType: KeyframeValueType.vec2,
              vec2X: posX,
              vec2Y: posY));
          ancKfs.add(IrKeyframe(
              frame: f,
              valueType: KeyframeValueType.vec2,
              vec2X: axF,
              vec2Y: ayF));
          scKfs.add(IrKeyframe(
              frame: f,
              valueType: KeyframeValueType.vec2,
              vec2X: sxF,
              vec2Y: syF));
          rotKfs.add(IrKeyframe(
              frame: f,
              valueType: KeyframeValueType.scalar,
              scalarValue: rotF));
          opKfs.add(IrKeyframe(
              frame: f, valueType: KeyframeValueType.scalar, scalarValue: opF));
        }

        if (posVaries) {
          ctx.anim.tracks.add(IrTrack(
              targetKind: TrackTargetKind.node,
              compositionIndex: compIdx,
              targetId: wrapId,
              property: AnimatedProperty.position,
              valueType: KeyframeValueType.vec2,
              keyframes: posKfs));
        }
        if (ancVaries) {
          ctx.anim.tracks.add(IrTrack(
              targetKind: TrackTargetKind.node,
              compositionIndex: compIdx,
              targetId: wrapId,
              property: AnimatedProperty.anchor,
              valueType: KeyframeValueType.vec2,
              keyframes: ancKfs));
        }
        if (scVaries) {
          ctx.anim.tracks.add(IrTrack(
              targetKind: TrackTargetKind.node,
              compositionIndex: compIdx,
              targetId: wrapId,
              property: AnimatedProperty.scale,
              valueType: KeyframeValueType.vec2,
              keyframes: scKfs));
        }
        if (rotVaries) {
          ctx.anim.tracks.add(IrTrack(
              targetKind: TrackTargetKind.node,
              compositionIndex: compIdx,
              targetId: wrapId,
              property: AnimatedProperty.rotation,
              valueType: KeyframeValueType.scalar,
              keyframes: rotKfs));
        }
        if (opVaries) {
          ctx.anim.tracks.add(IrTrack(
              targetKind: TrackTargetKind.node,
              compositionIndex: compIdx,
              targetId: wrapId,
              property: AnimatedProperty.opacity,
              valueType: KeyframeValueType.scalar,
              keyframes: opKfs));
        }
      }
      return wrap;
    }

    // Emit copy wrappers in painter's order (back-to-front):
    // `m == 1` (Below): copy `copies - 1` first (bottom) .. copy `0` last (top).
    // `m == 2` (Above): copy `0` first (bottom) .. copy `copies - 1` last (top).
    final bool drawAbove = composite == 2;
    for (int step = 0; step < copies; step++) {
      final int ci = drawAbove ? step : (copies - 1 - step);
      final IrNode wrap = buildCopyWrapper(ci);
      final Map<int, int> idMap = <int, int>{};
      for (int ni = subtreeStartIdx; ni < subtreeEndIdx; ni++) {
        final IrNode src = comp.nodes[ni];
        final int newId = comp.nodes.length;
        idMap[ni] = newId;
        final int mappedParent = src.parentId == parentNodeId
            ? wrap.id
            : (idMap[src.parentId] ?? wrap.id);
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
        if (mappedTarget != null) {
          ctx.anim.tracks.add(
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
    }
    for (final int origChild in origDirectChildren) {
      comp.nodes[origChild].visible = false;
    }
  }

  double _sampleAnimatedScalar(
    Map<String, Object?>? prop,
    double frame,
    double fallback,
  ) {
    if (prop == null) return fallback;
    if (!_isAnimatedProp(prop) || prop['k'] is! List<Object?>) {
      return _staticScalar(prop, fallback);
    }
    final List<Object?> kfs = prop['k'] as List<Object?>;
    double? prevT;
    double prevV = fallback;
    InterpolationMode prevInterp = InterpolationMode.linear;
    double px1 = 0.0, py1 = 0.0, px2 = 1.0, py2 = 1.0;
    for (int i = 0; i < kfs.length; i++) {
      final Object? item = kfs[i];
      if (item is! Map<String, Object?>) continue;
      final double t = _num(item['t'], 0.0);
      final Object? src = item['s'] ??
          (i > 0 && kfs[i - 1] is Map<String, Object?>
              ? (kfs[i - 1] as Map<String, Object?>)['e']
              : null);
      final double v = src is List<Object?> && src.isNotEmpty
          ? _num(src.first, fallback)
          : _num(src, fallback);
      if (prevT == null) {
        if (frame <= t) return v;
      } else if (frame <= t) {
        if (prevInterp == InterpolationMode.hold) return prevV;
        final double span = t - prevT;
        double u = span > 1e-6 ? ((frame - prevT) / span).clamp(0.0, 1.0) : 0.0;
        if (prevInterp == InterpolationMode.cubicBezier) {
          u = sampleCubicEasingCurve(u, px1, py1, px2, py2);
        }
        return prevV + (v - prevV) * u;
      }
      prevT = t;
      prevV = v;
      (prevInterp, px1, py1, px2, py2) = _parseEasing(item);
    }
    return prevV;
  }

  (double, double) _sampleAnimatedVec2(
    Map<String, Object?>? prop,
    double frame,
    double fallbackX,
    double fallbackY,
  ) {
    if (prop == null) return (fallbackX, fallbackY);
    if (_isSplitVec2(prop)) {
      final Object? rawX = prop['x'];
      final Object? rawY = prop['y'];
      final double vx = rawX is Map<String, Object?>
          ? _sampleAnimatedScalar(rawX, frame, fallbackX)
          : _staticScalar(rawX, fallbackX);
      final double vy = rawY is Map<String, Object?>
          ? _sampleAnimatedScalar(rawY, frame, fallbackY)
          : _staticScalar(rawY, fallbackY);
      return (vx, vy);
    }
    if (!_isAnimatedProp(prop) || prop['k'] is! List<Object?>) {
      return _staticVec2(prop, fallbackX, fallbackY);
    }
    final List<Object?> kfs = prop['k'] as List<Object?>;
    double? prevT;
    double prevX = fallbackX, prevY = fallbackY;
    InterpolationMode prevInterpX = InterpolationMode.linear;
    double px1X = 0.0, py1X = 0.0, px2X = 1.0, py2X = 1.0;
    InterpolationMode prevInterpY = InterpolationMode.linear;
    double px1Y = 0.0, py1Y = 0.0, px2Y = 1.0, py2Y = 1.0;
    for (int i = 0; i < kfs.length; i++) {
      final Object? item = kfs[i];
      if (item is! Map<String, Object?>) continue;
      final double t = _num(item['t'], 0.0);
      final Object? src = item['s'] ??
          (i > 0 && kfs[i - 1] is Map<String, Object?>
              ? (kfs[i - 1] as Map<String, Object?>)['e']
              : null);
      final (double vx, double vy) = _extractVec2(src, fallbackX, fallbackY);
      if (prevT == null) {
        if (frame <= t) return (vx, vy);
      } else if (frame <= t) {
        if (prevInterpX == InterpolationMode.hold &&
            prevInterpY == InterpolationMode.hold) {
          return (prevX, prevY);
        }
        final double span = t - prevT;
        final double rawU =
            span > 1e-6 ? ((frame - prevT) / span).clamp(0.0, 1.0) : 0.0;
        final double rx = prevInterpX == InterpolationMode.hold
            ? prevX
            : prevX +
                (vx - prevX) *
                    (prevInterpX == InterpolationMode.cubicBezier
                        ? sampleCubicEasingCurve(rawU, px1X, py1X, px2X, py2X)
                        : rawU);
        final double ry = prevInterpY == InterpolationMode.hold
            ? prevY
            : prevY +
                (vy - prevY) *
                    (prevInterpY == InterpolationMode.cubicBezier
                        ? sampleCubicEasingCurve(rawU, px1Y, py1Y, px2Y, py2Y)
                        : rawU);
        return (rx, ry);
      }
      prevT = t;
      prevX = vx;
      prevY = vy;
      (prevInterpX, px1X, py1X, px2X, py2X) = _parseEasing(item, axis: 0);
      (prevInterpY, px1Y, py1Y, px2Y, py2Y) = _parseEasing(item, axis: 1);
    }
    return (prevX, prevY);
  }

  int _sampleAnimatedColor(
    Map<String, Object?>? prop,
    double frame,
    int fallback,
  ) {
    if (prop == null) return fallback;
    if (!_isAnimatedProp(prop) || prop['k'] is! List<Object?>) {
      return _staticColor(prop, fallback);
    }
    final List<Object?> kfs = prop['k'] as List<Object?>;
    double? prevT;
    int prevC = fallback;
    InterpolationMode prevInterp = InterpolationMode.linear;
    double px1 = 0.0, py1 = 0.0, px2 = 1.0, py2 = 1.0;
    for (int i = 0; i < kfs.length; i++) {
      final Object? item = kfs[i];
      if (item is! Map<String, Object?>) continue;
      final double t = _num(item['t'], 0.0);
      final Object? src = item['s'] ??
          (i > 0 && kfs[i - 1] is Map<String, Object?>
              ? (kfs[i - 1] as Map<String, Object?>)['e']
              : null);
      final int c = _colorFromArray(src, fallback);
      if (prevT == null) {
        if (frame <= t) return c;
      } else if (frame <= t) {
        if (prevInterp == InterpolationMode.hold) return prevC;
        final double span = t - prevT;
        double u = span > 1e-6 ? ((frame - prevT) / span).clamp(0.0, 1.0) : 0.0;
        if (prevInterp == InterpolationMode.cubicBezier) {
          u = sampleCubicEasingCurve(u, px1, py1, px2, py2);
        }
        int ch(int sh) {
          final int a = (prevC >>> sh) & 0xFF;
          final int b = (c >>> sh) & 0xFF;
          return (a + (b - a) * u).round().clamp(0, 255);
        }

        return (ch(24) << 24) | (ch(16) << 16) | (ch(8) << 8) | ch(0);
      }
      prevT = t;
      prevC = c;
      (prevInterp, px1, py1, px2, py2) = _parseEasing(item);
    }
    return prevC;
  }

  int _compileRepeater(Map<String, Object?> raw, _LottieContext ctx) {
    final double copies = _staticScalar(raw['c'], 1.0);
    final double offset = _staticScalar(raw['o'], 0.0);
    final int composite = _int(raw['m'], 1); // 1 = Below, 2 = Above
    final bool cAnim = raw['c'] is Map<String, Object?> &&
        _isAnimatedProp(raw['c'] as Map<String, Object?>);
    final Map<String, Object?> tr =
        (raw['tr'] as Map<String, Object?>?) ?? const <String, Object?>{};
    final (double ax, double ay) = _staticVec2(tr['a'], 0, 0);
    final (double px, double py) = _staticVec2(tr['p'], 0, 0);
    final (double sx, double sy) = _staticVec2(tr['s'], 100, 100);
    final double rot =
        _staticScalar(tr['r'] ?? tr['rz'], 0.0) * math.pi / 180.0;
    final double so = _staticScalar(tr['so'], 100.0) / 100.0;
    final double eo = _staticScalar(tr['eo'], 100.0) / 100.0;

    final int copiesInt = copies.round();
    final bool reverseBelow =
        composite == 1 && !cAnim && copiesInt >= 2 && sx > 1e-4 && sy > 1e-4;
    final double effOffset = reverseBelow ? -(copiesInt - 1 + offset) : offset;
    final double effPx = reverseBelow ? -px : px;
    final double effPy = reverseBelow ? -py : py;
    final double effSx = reverseBelow ? (100.0 / sx) : (sx / 100.0);
    final double effSy = reverseBelow ? (100.0 / sy) : (sy / 100.0);
    final double effRot = reverseBelow ? -rot : rot;
    final double effSo =
        reverseBelow ? (so + (eo - so) * (copiesInt - 1) / copiesInt) : so;
    final double effEo = reverseBelow ? (so - (eo - so) / copiesInt) : eo;

    final int fxId = ctx.doc.effects.length;
    ctx.doc.effects.add(
      IrEffect(
        kind: EffectKind.repeater,
        params: <double>[
          copies,
          effOffset,
          ax,
          ay,
          effPx,
          effPy,
          effSx,
          effSy,
          effRot,
          effSo,
          effEo,
        ],
        intParams: <int>[composite],
      ),
    );
    if (raw['c'] is Map<String, Object?>) {
      _parseScalarProperty(
        raw['c'] as Map<String, Object?>,
        TrackTargetKind.effect,
        fxId,
        AnimatedProperty.repeaterCopies,
        ctx: ctx,
      );
    }
    if (raw['o'] is Map<String, Object?>) {
      _parseScalarProperty(
        raw['o'] as Map<String, Object?>,
        TrackTargetKind.effect,
        fxId,
        AnimatedProperty.repeaterOffset,
        scale: reverseBelow ? -1.0 : 1.0,
        offset: reverseBelow ? -(copiesInt - 1).toDouble() : 0.0,
        ctx: ctx,
      );
    }
    return fxId;
  }

  void _parseLayerEffects(
    List<Object?> effects,
    IrNode node,
    _LottieContext ctx, {
    int compIdx = 0,
  }) {
    for (final Object? raw in effects) {
      if (raw is! Map<String, Object?>) continue;
      if (_int(raw['en'], 1) == 0) continue;
      final int ty = _int(raw['ty'], -1);
      final List<Object?> values = _list(raw['ef']);
      Map<String, Object?>? propAt(int i) {
        if (i >= values.length || values[i] is! Map<String, Object?>) {
          return null;
        }
        final Object? v = (values[i] as Map<String, Object?>)['v'];
        return v is Map<String, Object?> ? v : null;
      }

      switch (ty) {
        case 29: // Gaussian Blur (H-LOT-8 + Blur Dimensions H/V)
          final Map<String, Object?>? blurProp = propAt(0);
          final double blur = _staticScalar(blurProp, 4.0);
          // Blur Dimensions (`ef[1]`): 1 = H & V, 2 = Horizontal, 3 = Vertical.
          final int dims = _staticScalar(propAt(1), 1.0).round();
          // Match Skia / package:lottie `convertRadiusToSigma`:
          // `sigma = radius * 0.57735 + 0.5` when radius > 0, else 0.
          final double staticSigma = blur > 1e-4 ? blur * 0.57735 + 0.5 : 0.0;
          final double sigmaX = dims == 3 ? 0.0 : staticSigma;
          final double sigmaY = dims == 2 ? 0.0 : staticSigma;
          final int fxId = ctx.doc.effects.length;
          node.effectIds.add(fxId);
          ctx.doc.effects.add(
            IrEffect(
              kind: EffectKind.gaussianBlur,
              params: <double>[sigmaX, sigmaY],
            ),
          );
          if (blurProp != null && _isAnimatedProp(blurProp)) {
            final int tracksBefore = ctx.anim.tracks.length;
            if (dims != 3) {
              _parseScalarProperty(
                blurProp,
                TrackTargetKind.effect,
                fxId,
                AnimatedProperty.blurSigmaX,
                scale: 0.57735,
                ctx: ctx,
              );
            }
            if (dims != 2) {
              _parseScalarProperty(
                blurProp,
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
              if (tr.targetKind == TrackTargetKind.effect &&
                  tr.targetId == fxId) {
                for (final IrKeyframe kf in tr.keyframes) {
                  if (kf.scalarValue > 1e-4) {
                    kf.scalarValue += 0.5;
                  }
                }
              }
            }
          }
        case 20: // Tint (static & animated Amount `ef[2]`)
          final int black = _staticColor(propAt(0), 0xFF000000);
          final int white = _staticColor(propAt(1), 0xFFFFFFFF);
          final Map<String, Object?>? amtProp = propAt(2);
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
          if (amtProp != null && _isAnimatedProp(amtProp)) {
            _parseScalarProperty(
              amtProp,
              TrackTargetKind.effect,
              fxId,
              AnimatedProperty.opacity,
              scale: 0.01,
              ctx: ctx,
            );
          }
        case 21: // Fill overlay (H-LOT-8: static & animated Color + Opacity)
          final Map<String, Object?>? colorProp = propAt(2);
          final Map<String, Object?>? opProp = propAt(6);
          final int color = _staticColor(colorProp, 0xFFFF0000);
          final double op = _staticScalar(opProp, 1.0);
          final double normOp =
              op > 1.0 ? (op / 100.0).clamp(0.0, 1.0) : op.clamp(0.0, 1.0);
          final int fxId = ctx.doc.effects.length;
          node.effectIds.add(fxId);
          ctx.doc.effects.add(
            IrEffect(
              kind: EffectKind.fillOverlay,
              params: <double>[normOp],
              intParams: <int>[color],
            ),
          );
          if (colorProp != null && _isAnimatedProp(colorProp)) {
            _parseColorProperty(
              colorProp,
              TrackTargetKind.effect,
              fxId,
              ctx,
            );
          }
          if (opProp != null && _isAnimatedProp(opProp)) {
            final double maxOp = _maxScalarKeyframe(opProp, op);
            _parseScalarProperty(
              opProp,
              TrackTargetKind.effect,
              fxId,
              AnimatedProperty.opacity,
              scale: maxOp > 1.0 ? 0.01 : 1.0,
              ctx: ctx,
            );
          }
        case 22: // Stroke layer effect (H-LOT-8: color tint fallback when present)
          final int color = _staticColor(propAt(3), 0xFFFFFFFF);
          final double op = _staticScalar(propAt(5), 100.0);
          final double normOp =
              op > 1.0 ? (op / 100.0).clamp(0.0, 1.0) : op.clamp(0.0, 1.0);
          node.effectIds.add(ctx.doc.effects.length);
          ctx.doc.effects.add(
            IrEffect(
              kind: EffectKind.fillOverlay,
              params: <double>[normOp],
              intParams: <int>[color],
            ),
          );
        case 24: // Tritone -> 4x5 linear luminance ColorMatrix
          final int hi = _staticColor(propAt(0), 0xFFFFFFFF);
          final int mid = _staticColor(propAt(1), 0xFF808080);
          final int shd = _staticColor(propAt(2), 0xFF000000);
          final double rawBlend = _staticScalar(propAt(3), 0.0);
          final double blendFrac = rawBlend > 1.0
              ? (rawBlend / 100.0).clamp(0.0, 1.0)
              : rawBlend.clamp(0.0, 1.0);
          final double amt = 1.0 - blendFrac;
          if (amt > 1e-4) {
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
        case 26: // Pro Levels / Levels -> 4x5 linear ColorMatrix
          double normLevel(Map<String, Object?>? p, double fallback) {
            final double v = _staticScalar(p, fallback);
            return v > 1.0 ? (v / 255.0).clamp(0.0, 1.0) : v.clamp(0.0, 1.0);
          }
          Map<String, Object?>? findByMnOrName(
              String mnSuffix, String nameHint) {
            for (final Object? item in values) {
              if (item is! Map<String, Object?>) continue;
              final String mn = (item['mn'] as String?) ?? '';
              final String nm = ((item['nm'] as String?) ?? '').toLowerCase();
              if (mn.endsWith(mnSuffix) || nm.contains(nameHint)) {
                final Object? v = item['v'];
                if (v is Map<String, Object?>) return v;
              }
            }
            return null;
          }
          final Map<String, Object?>? channelByMn =
              findByMnOrName('-0001', 'channel');
          final Map<String, Object?>? firstItem =
              values.isNotEmpty && values[0] is Map<String, Object?>
                  ? values[0] as Map<String, Object?>
                  : null;
          final bool firstLooksLikeChannel =
              firstItem != null && ((firstItem['mn'] as String?) ?? '').isEmpty;
          final int rawChannel = _staticScalar(
            channelByMn ?? (firstLooksLikeChannel ? propAt(0) : null),
            1.0,
          ).round();
          final int channel =
              (rawChannel >= 1 && rawChannel <= 5) ? rawChannel : 1;
          // AE Pro Levels2 uses either 0-based compact layout (2:inB, 3:inW, 5:outB, 6:outW)
          // or full layout with histogram placeholder at index 2 (3:inB, 4:inW, 6:outB, 7:outW).
          final bool shiftedLayout =
              values.length >= 8 && propAt(2) == null && propAt(3) != null;
          final double inB = normLevel(
            findByMnOrName('-0004', 'input black') ??
                propAt(shiftedLayout ? 3 : 2),
            0.0,
          );
          final double inW = normLevel(
            findByMnOrName('-0005', 'input white') ??
                propAt(shiftedLayout ? 4 : 3),
            1.0,
          );
          final double outB = normLevel(
            findByMnOrName('-0007', 'output black') ??
                propAt(shiftedLayout ? 6 : 5),
            0.0,
          );
          final double outW = normLevel(
            findByMnOrName('-0008', 'output white') ??
                propAt(shiftedLayout ? 7 : 6),
            1.0,
          );
          final double span = (inW - inB).abs() > 1e-4 ? (inW - inB) : 1.0;
          final double scale = (outW - outB) / span;
          final double bias = (outB - inB * scale) * 255.0;
          final double rS = (channel == 1 || channel == 2) ? scale : 1.0;
          final double gS = (channel == 1 || channel == 3) ? scale : 1.0;
          final double bS = (channel == 1 || channel == 4) ? scale : 1.0;
          final double aS = (channel == 5) ? scale : 1.0;
          final double rB = (channel == 1 || channel == 2) ? bias : 0.0;
          final double gB = (channel == 1 || channel == 3) ? bias : 0.0;
          final double bB = (channel == 1 || channel == 4) ? bias : 0.0;
          final double aB = (channel == 5) ? bias : 0.0;
          node.effectIds.add(ctx.doc.effects.length);
          ctx.doc.effects.add(
            IrEffect(
              kind: EffectKind.colorMatrix,
              params: <double>[
                rS,
                0.0,
                0.0,
                0.0,
                rB,
                0.0,
                gS,
                0.0,
                0.0,
                gB,
                0.0,
                0.0,
                bS,
                0.0,
                bB,
                0.0,
                0.0,
                0.0,
                aS,
                aB,
              ],
            ),
          );
        case 25: // Drop shadow (H-LOT-8: exact opacity, direction angle, distance, softness, shadowOnly)
          final Map<String, Object?>? colorProp = propAt(0);
          final Map<String, Object?>? opProp = propAt(1);
          final Map<String, Object?>? dirProp = propAt(2);
          final Map<String, Object?>? distProp = propAt(3);
          final Map<String, Object?>? softProp = propAt(4);
          final bool shadowOnly = _staticScalar(propAt(5), 0.0).round() != 0;
          final int rawColor = _staticColor(colorProp, 0xFF000000);
          final double rawOpacity = _staticScalar(opProp, 127.5);
          // AE Drop Shadow opacity is in [0..255]
          final double opFrac = rawOpacity > 1.0
              ? (rawOpacity / 255.0).clamp(0.0, 1.0)
              : rawOpacity.clamp(0.0, 1.0);
          final double dirDeg = _staticScalar(dirProp, 135.0);
          final double dist = _staticScalar(distProp, 4.0);
          final double soft = _staticScalar(softProp, 4.0);
          final double dirRad = dirDeg * math.pi / 180.0;
          final double dx = math.sin(dirRad) * dist;
          final double dy = -math.cos(dirRad) * dist;
          final double staticSigma = soft > 1e-4 ? soft * 0.57735 + 0.5 : 0.0;
          final int a =
              ((((rawColor >>> 24) & 0xFF) * opFrac)).round().clamp(0, 255);
          final int color = (a << 24) | (rawColor & 0x00FFFFFF);

          if (shadowOnly) {
            // Lower `shadowOnly: 1` without drawing the original layer: turn
            // layer pixels into shadow color/alpha via ColorMatrix, add
            // Gaussian blur for softness, and shift parent-space position by
            // `(dx, dy)` (supporting animated direction/distance/softness).
            final double sr = ((rawColor >>> 16) & 0xFF).toDouble();
            final double sg = ((rawColor >>> 8) & 0xFF).toDouble();
            final double sb = (rawColor & 0xFF).toDouble();
            final double effAlpha = a / 255.0;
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
            final bool softAnim = softProp != null && _isAnimatedProp(softProp);
            if (staticSigma > 1e-4 || softAnim) {
              final int blurFxId = ctx.doc.effects.length;
              node.effectIds.add(blurFxId);
              ctx.doc.effects.add(
                IrEffect(
                  kind: EffectKind.gaussianBlur,
                  params: <double>[staticSigma, staticSigma],
                ),
              );
              if (softAnim) {
                final int tb = ctx.anim.tracks.length;
                _parseScalarProperty(
                  softProp,
                  TrackTargetKind.effect,
                  blurFxId,
                  AnimatedProperty.blurSigmaX,
                  scale: 0.57735,
                  ctx: ctx,
                );
                _parseScalarProperty(
                  softProp,
                  TrackTargetKind.effect,
                  blurFxId,
                  AnimatedProperty.blurSigmaY,
                  scale: 0.57735,
                  ctx: ctx,
                );
                for (int ti = tb; ti < ctx.anim.tracks.length; ti++) {
                  for (final IrKeyframe kf in ctx.anim.tracks[ti].keyframes) {
                    if (kf.scalarValue > 1e-4) kf.scalarValue += 0.5;
                  }
                }
              }
            }
            _applyShadowOnlyOffset(
              node: node,
              compIdx: compIdx,
              ctx: ctx,
              staticDx: dx,
              staticDy: dy,
              dirProp: dirProp,
              distProp: distProp,
              staticDirDeg: dirDeg,
              staticDist: dist,
            );
            continue;
          }

          _emitDropShadowEffect(
            node: node,
            ctx: ctx,
            dx: dx,
            dy: dy,
            staticSigma: staticSigma,
            color: color,
            rawColor: rawColor,
            rawOpacity: rawOpacity,
            opacityMax: 255.0,
            dirDeg: dirDeg,
            dist: dist,
            colorProp: colorProp,
            opProp: opProp,
            dirProp: dirProp,
            distProp: distProp,
            softProp: softProp,
            isLayerStyleAngle: false,
          );
      }
    }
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
      final int ty = _int(raw['ty'], -1);
      switch (ty) {
        case 1: // Layer Style: Drop Shadow
          final Map<String, Object?>? colorProp =
              raw['c'] is Map<String, Object?>
                  ? raw['c'] as Map<String, Object?>
                  : null;
          final Map<String, Object?>? opProp = raw['o'] is Map<String, Object?>
              ? raw['o'] as Map<String, Object?>
              : null;
          final Map<String, Object?>? angProp = raw['a'] is Map<String, Object?>
              ? raw['a'] as Map<String, Object?>
              : null;
          final Map<String, Object?>? distProp =
              raw['d'] is Map<String, Object?>
                  ? raw['d'] as Map<String, Object?>
                  : null;
          final Map<String, Object?>? sizeProp =
              raw['s'] is Map<String, Object?>
                  ? raw['s'] as Map<String, Object?>
                  : null;
          final int rawColor = _staticColor(colorProp, 0xFF000000);
          final double rawOpacity = _staticScalar(opProp, 75.0);
          final double opFrac = rawOpacity > 1.0
              ? (rawOpacity / 100.0).clamp(0.0, 1.0)
              : rawOpacity.clamp(0.0, 1.0);
          final double angDeg = _staticScalar(angProp, 120.0);
          final double dist = _staticScalar(distProp, 5.0);
          final double size = _staticScalar(sizeProp, 5.0);
          final double angRad = angDeg * math.pi / 180.0;
          // Layer Style Drop Shadow angle indicates light source direction:
          // shadow casts away from the light `(-cos(a) * d, sin(a) * d)`.
          final double dx = -math.cos(angRad) * dist;
          final double dy = math.sin(angRad) * dist;
          final double staticSigma = size > 1e-4 ? size * 0.57735 + 0.5 : 0.0;
          final int a =
              ((((rawColor >>> 24) & 0xFF) * opFrac)).round().clamp(0, 255);
          final int color = (a << 24) | (rawColor & 0x00FFFFFF);
          _emitDropShadowEffect(
            node: node,
            ctx: ctx,
            dx: dx,
            dy: dy,
            staticSigma: staticSigma,
            color: color,
            rawColor: rawColor,
            rawOpacity: rawOpacity,
            opacityMax: 100.0,
            dirDeg: angDeg,
            dist: dist,
            colorProp: colorProp,
            opProp: opProp,
            dirProp: angProp,
            distProp: distProp,
            softProp: sizeProp,
            isLayerStyleAngle: true,
          );
        case 7: // Layer Style: Color Overlay
          final Map<String, Object?>? colorProp =
              raw['c'] is Map<String, Object?>
                  ? raw['c'] as Map<String, Object?>
                  : null;
          final Map<String, Object?>? opProp = raw['o'] is Map<String, Object?>
              ? raw['o'] as Map<String, Object?>
              : null;
          final int color = _staticColor(colorProp, 0xFFFF0000);
          final double rawOp = _staticScalar(opProp, 100.0);
          final double normOp = rawOp > 1.0
              ? (rawOp / 100.0).clamp(0.0, 1.0)
              : rawOp.clamp(0.0, 1.0);
          final int fxId = ctx.doc.effects.length;
          node.effectIds.add(fxId);
          ctx.doc.effects.add(
            IrEffect(
              kind: EffectKind.fillOverlay,
              params: <double>[normOp],
              intParams: <int>[color],
            ),
          );
          if (colorProp != null && _isAnimatedProp(colorProp)) {
            _parseColorProperty(
              colorProp,
              TrackTargetKind.effect,
              fxId,
              ctx,
            );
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
    }
  }

  void _emitDropShadowEffect({
    required IrNode node,
    required _LottieContext ctx,
    required double dx,
    required double dy,
    required double staticSigma,
    required int color,
    required int rawColor,
    required double rawOpacity,
    required double opacityMax,
    required double dirDeg,
    required double dist,
    required Map<String, Object?>? colorProp,
    required Map<String, Object?>? opProp,
    required Map<String, Object?>? dirProp,
    required Map<String, Object?>? distProp,
    required Map<String, Object?>? softProp,
    required bool isLayerStyleAngle,
  }) {
    final int fxId = ctx.doc.effects.length;
    node.effectIds.add(fxId);
    ctx.doc.effects.add(
      IrEffect(
        kind: EffectKind.dropShadow,
        params: <double>[dx, dy, staticSigma],
        intParams: <int>[color],
      ),
    );
    if (softProp != null && _isAnimatedProp(softProp)) {
      _parseScalarProperty(
        softProp,
        TrackTargetKind.effect,
        fxId,
        AnimatedProperty.blurSigmaX,
        scale: 0.57735,
        ctx: ctx,
      );
      if (ctx.anim.tracks.isNotEmpty) {
        final IrTrack tr = ctx.anim.tracks.last;
        if (tr.targetKind == TrackTargetKind.effect &&
            tr.targetId == fxId &&
            tr.property == AnimatedProperty.blurSigmaX) {
          for (final IrKeyframe kf in tr.keyframes) {
            if (kf.scalarValue > 1e-4) {
              kf.scalarValue += 0.5;
            }
          }
        }
      }
    }
    final bool colorAnim = colorProp != null && _isAnimatedProp(colorProp);
    final bool opAnim = opProp != null && _isAnimatedProp(opProp);
    if (colorAnim || opAnim) {
      final Set<double> knotSet = <double>{};
      _collectPropKnots(colorProp, knotSet);
      _collectPropKnots(opProp, knotSet);
      final List<double> sampleFrames = knotSet.length >= 2
          ? _buildSubdividedSampleFrames(knotSet, stepFrames: 8.0, maxSteps: 24)
          : knotSet.toList();
      if (sampleFrames.length > 1) {
        final List<IrKeyframe> cKfs = <IrKeyframe>[];
        for (final double f in sampleFrames) {
          final int c = colorAnim
              ? _sampleAnimatedColor(colorProp, f, rawColor)
              : rawColor;
          final double opV = opAnim
              ? _sampleAnimatedScalar(opProp, f, rawOpacity)
              : rawOpacity;
          final double fOp = opV > 1.0
              ? (opV / opacityMax).clamp(0.0, 1.0)
              : opV.clamp(0.0, 1.0);
          final int alpha = ((((c >>> 24) & 0xFF) * fOp)).round().clamp(0, 255);
          cKfs.add(
            IrKeyframe(
              frame: f,
              valueType: KeyframeValueType.color,
              interpolation: InterpolationMode.linear,
              colorValue: (alpha << 24) | (c & 0x00FFFFFF),
            ),
          );
        }
        ctx.anim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.effect,
            targetId: fxId,
            property: AnimatedProperty.color,
            valueType: KeyframeValueType.color,
            keyframes: cKfs,
          ),
        );
      }
    }
    final bool dirAnim = dirProp != null && _isAnimatedProp(dirProp);
    final bool distAnim = distProp != null && _isAnimatedProp(distProp);
    if (dirAnim || distAnim) {
      final Set<double> knotSet = <double>{};
      _collectPropKnots(dirProp, knotSet);
      _collectPropKnots(distProp, knotSet);
      final List<double> sampleFrames = knotSet.length >= 2
          ? _buildSubdividedSampleFrames(knotSet, stepFrames: 4.0, maxSteps: 48)
          : knotSet.toList();
      if (sampleFrames.length > 1) {
        final List<IrKeyframe> pKfs = <IrKeyframe>[];
        for (final double f in sampleFrames) {
          final double deg =
              dirAnim ? _sampleAnimatedScalar(dirProp, f, dirDeg) : dirDeg;
          final double dst =
              distAnim ? _sampleAnimatedScalar(distProp, f, dist) : dist;
          final double rad = deg * math.pi / 180.0;
          pKfs.add(
            IrKeyframe(
              frame: f,
              valueType: KeyframeValueType.vec2,
              interpolation: InterpolationMode.linear,
              vec2X: isLayerStyleAngle
                  ? -math.cos(rad) * dst
                  : math.sin(rad) * dst,
              vec2Y: isLayerStyleAngle
                  ? math.sin(rad) * dst
                  : -math.cos(rad) * dst,
            ),
          );
        }
        ctx.anim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.effect,
            targetId: fxId,
            property: AnimatedProperty.position,
            valueType: KeyframeValueType.vec2,
            keyframes: pKfs,
          ),
        );
      }
    }
  }

  void _applyShadowOnlyOffset({
    required IrNode node,
    required int compIdx,
    required _LottieContext ctx,
    required double staticDx,
    required double staticDy,
    required Map<String, Object?>? dirProp,
    required Map<String, Object?>? distProp,
    required double staticDirDeg,
    required double staticDist,
  }) {
    final bool dirAnim = dirProp != null && _isAnimatedProp(dirProp);
    final bool distAnim = distProp != null && _isAnimatedProp(distProp);
    node.transform.posX += staticDx;
    node.transform.posY += staticDy;

    if (!dirAnim && !distAnim) {
      for (final IrTrack tr in ctx.anim.tracks) {
        if (tr.targetKind != TrackTargetKind.node ||
            tr.compositionIndex != compIdx ||
            tr.targetId != node.id) {
          continue;
        }
        if (tr.property == AnimatedProperty.position) {
          for (final IrKeyframe kf in tr.keyframes) {
            kf.vec2X += staticDx;
            kf.vec2Y += staticDy;
          }
        } else if (tr.property == AnimatedProperty.positionX) {
          for (final IrKeyframe kf in tr.keyframes) {
            kf.scalarValue += staticDx;
          }
        } else if (tr.property == AnimatedProperty.positionY) {
          for (final IrKeyframe kf in tr.keyframes) {
            kf.scalarValue += staticDy;
          }
        }
      }
      return;
    }

    // Animated direction/distance: combine existing node position with animated
    // shadow offset `(sin(dir)*dist, -cos(dir)*dist)`.
    IrTrack? posTr;
    IrTrack? posXTr;
    IrTrack? posYTr;
    for (final IrTrack tr in ctx.anim.tracks) {
      if (tr.targetKind != TrackTargetKind.node ||
          tr.compositionIndex != compIdx ||
          tr.targetId != node.id) {
        continue;
      }
      if (tr.property == AnimatedProperty.position) posTr = tr;
      if (tr.property == AnimatedProperty.positionX) posXTr = tr;
      if (tr.property == AnimatedProperty.positionY) posYTr = tr;
    }
    final Set<double> knots = <double>{};
    _collectPropKnots(dirProp, knots);
    _collectPropKnots(distProp, knots);
    for (final IrTrack? tr in <IrTrack?>[posTr, posXTr, posYTr]) {
      if (tr == null) continue;
      for (final IrKeyframe k in tr.keyframes) {
        knots.add(k.frame);
      }
    }
    final List<double> frames = knots.length >= 2
        ? _buildSubdividedSampleFrames(knots, stepFrames: 4.0, maxSteps: 48)
        : knots.toList();
    if (frames.length <= 1) return;
    final double basePx = node.transform.posX - staticDx;
    final double basePy = node.transform.posY - staticDy;
    final List<IrKeyframe> outKfs = <IrKeyframe>[];
    for (final double f in frames) {
      double px = basePx;
      double py = basePy;
      if (posTr != null) {
        (px, py) = _evalVec2TrackAt(posTr, f, basePx, basePy);
      } else {
        if (posXTr != null) px = _evalScalarTrackAt(posXTr, f, basePx);
        if (posYTr != null) py = _evalScalarTrackAt(posYTr, f, basePy);
      }
      final double deg = dirAnim
          ? _sampleAnimatedScalar(dirProp, f, staticDirDeg)
          : staticDirDeg;
      final double dst = distAnim
          ? _sampleAnimatedScalar(distProp, f, staticDist)
          : staticDist;
      final double rad = deg * math.pi / 180.0;
      outKfs.add(
        IrKeyframe(
          frame: f,
          valueType: KeyframeValueType.vec2,
          interpolation: InterpolationMode.linear,
          vec2X: px + math.sin(rad) * dst,
          vec2Y: py - math.cos(rad) * dst,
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
    ctx.anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.node,
        compositionIndex: compIdx,
        targetId: node.id,
        property: AnimatedProperty.position,
        valueType: KeyframeValueType.vec2,
        keyframes: outKfs,
      ),
    );
  }

  double _maxScalarKeyframe(Map<String, Object?> prop, double fallback) {
    double maxV = fallback;
    if (prop['k'] is List<Object?>) {
      final List<Object?> kfs = prop['k'] as List<Object?>;
      for (int i = 0; i < kfs.length; i++) {
        final Object? item = kfs[i];
        if (item is! Map<String, Object?>) continue;
        final Object? src = item['s'] ??
            (i > 0 && kfs[i - 1] is Map<String, Object?>
                ? (kfs[i - 1] as Map<String, Object?>)['e']
                : null);
        if (src != null) {
          final double v = _extractFirstNum(src, fallback);
          if (v > maxV) maxV = v;
        }
      }
    }
    return maxV;
  }

  bool _isGeometryAnimated(int gid, _LottieContext ctx) {
    if (gid < 0 || gid >= ctx.doc.geometries.length) return false;
    if (ctx.doc.geometries[gid].kind == GeometryKind.morphPath) return true;
    return ctx.anim.tracks.any(
      (IrTrack t) =>
          t.targetKind == TrackTargetKind.geometry && t.targetId == gid,
    );
  }

  void _collectGeometryTrackKnots(
    int gid,
    _LottieContext ctx,
    Set<double> knots,
  ) {
    for (final IrTrack t in ctx.anim.tracks) {
      if (t.targetKind == TrackTargetKind.geometry && t.targetId == gid) {
        for (final IrKeyframe kf in t.keyframes) {
          knots.add(kf.frame);
        }
      }
    }
  }

  void _removeGeometryTracks(int gid, _LottieContext ctx) {
    ctx.anim.tracks.removeWhere(
      (IrTrack t) =>
          t.targetKind == TrackTargetKind.geometry && t.targetId == gid,
    );
  }

  static double _evalScalarTrackAt(IrTrack tr, double frame, double fallback) {
    final List<IrKeyframe> kfs = tr.keyframes;
    if (kfs.isEmpty) return fallback;
    if (frame <= kfs.first.frame) return kfs.first.scalarValue;
    if (frame >= kfs.last.frame) return kfs.last.scalarValue;
    for (int i = 0; i + 1 < kfs.length; i++) {
      final IrKeyframe a = kfs[i];
      final IrKeyframe b = kfs[i + 1];
      if (frame <= b.frame) {
        if (a.interpolation == InterpolationMode.hold) return a.scalarValue;
        final double span = b.frame - a.frame;
        double u =
            span > 1e-6 ? ((frame - a.frame) / span).clamp(0.0, 1.0) : 0.0;
        if (a.interpolation == InterpolationMode.cubicBezier) {
          u = sampleCubicEasingCurve(
            u,
            a.easingX1,
            a.easingY1,
            a.easingX2,
            a.easingY2,
          );
        }
        return a.scalarValue + (b.scalarValue - a.scalarValue) * u;
      }
    }
    return kfs.last.scalarValue;
  }

  static (double, double) _evalVec2TrackAt(
    IrTrack tr,
    double frame,
    double fx,
    double fy,
  ) {
    final List<IrKeyframe> kfs = tr.keyframes;
    if (kfs.isEmpty) return (fx, fy);
    if (frame <= kfs.first.frame) return (kfs.first.vec2X, kfs.first.vec2Y);
    if (frame >= kfs.last.frame) return (kfs.last.vec2X, kfs.last.vec2Y);
    for (int i = 0; i + 1 < kfs.length; i++) {
      final IrKeyframe a = kfs[i];
      final IrKeyframe b = kfs[i + 1];
      if (frame <= b.frame) {
        if (a.interpolation == InterpolationMode.hold) {
          return (a.vec2X, a.vec2Y);
        }
        final double span = b.frame - a.frame;
        double u =
            span > 1e-6 ? ((frame - a.frame) / span).clamp(0.0, 1.0) : 0.0;
        if (a.interpolation == InterpolationMode.cubicBezier) {
          u = sampleCubicEasingCurve(
            u,
            a.easingX1,
            a.easingY1,
            a.easingX2,
            a.easingY2,
          );
        }
        return (
          a.vec2X + (b.vec2X - a.vec2X) * u,
          a.vec2Y + (b.vec2Y - a.vec2Y) * u,
        );
      }
    }
    return (kfs.last.vec2X, kfs.last.vec2Y);
  }

  static List<double>? _evalFloatListTrackAt(IrTrack tr, double frame) {
    final List<IrKeyframe> kfs = tr.keyframes;
    if (kfs.isEmpty) return null;
    if (frame <= kfs.first.frame) return kfs.first.floatListValue;
    if (frame >= kfs.last.frame) return kfs.last.floatListValue;
    for (int i = 0; i + 1 < kfs.length; i++) {
      final IrKeyframe a = kfs[i];
      final IrKeyframe b = kfs[i + 1];
      if (frame <= b.frame) {
        final List<double>? av = a.floatListValue;
        final List<double>? bv = b.floatListValue;
        if (av == null) return bv;
        if (bv == null || a.interpolation == InterpolationMode.hold) return av;
        final double span = b.frame - a.frame;
        double u =
            span > 1e-6 ? ((frame - a.frame) / span).clamp(0.0, 1.0) : 0.0;
        if (a.interpolation == InterpolationMode.cubicBezier) {
          u = sampleCubicEasingCurve(
            u,
            a.easingX1,
            a.easingY1,
            a.easingX2,
            a.easingY2,
          );
        }
        final int n = math.min(av.length, bv.length);
        return List<double>.generate(
          n,
          (int idx) => av[idx] + (bv[idx] - av[idx]) * u,
        );
      }
    }
    return kfs.last.floatListValue;
  }

  /// Evaluates geometry [gid] (static path, morphPath, or animated parametric
  /// primitive) at composition [frame].
  IrGeometry _sampleGeometryAtFrame(int gid, double frame, _LottieContext ctx) {
    final IrGeometry base = ctx.doc.geometries[gid];
    final List<IrTrack> tracks = ctx.anim.tracks
        .where(
          (IrTrack t) =>
              t.targetKind == TrackTargetKind.geometry && t.targetId == gid,
        )
        .toList();
    if (tracks.isEmpty) return base;

    if (base.kind == GeometryKind.morphPath ||
        base.kind == GeometryKind.staticPath) {
      for (final IrTrack tr in tracks) {
        if (tr.property == AnimatedProperty.pathVertices) {
          final List<double>? coords = _evalFloatListTrackAt(tr, frame);
          if (coords != null && coords.isNotEmpty) {
            return IrGeometry(
              kind: GeometryKind.staticPath,
              fillRule: base.fillRule,
              verbs: List<int>.of(base.verbs),
              coordinates: List<double>.of(coords),
            );
          }
        }
      }
      return base;
    }

    final List<double> p = List<double>.of(base.params);
    for (final IrTrack tr in tracks) {
      if (base.kind == GeometryKind.rect && p.length >= 6) {
        switch (tr.property) {
          case AnimatedProperty.position:
            final (double x, double y) =
                _evalVec2TrackAt(tr, frame, p[0], p[1]);
            p[0] = x;
            p[1] = y;
          case AnimatedProperty.positionX:
            p[0] = _evalScalarTrackAt(tr, frame, p[0]);
          case AnimatedProperty.positionY:
            p[1] = _evalScalarTrackAt(tr, frame, p[1]);
          case AnimatedProperty.sizeX:
            p[2] = _evalScalarTrackAt(tr, frame, p[2]);
          case AnimatedProperty.sizeY:
            p[3] = _evalScalarTrackAt(tr, frame, p[3]);
          case AnimatedProperty.cornerRadius:
            final double cr = _evalScalarTrackAt(tr, frame, p[4]);
            p[4] = cr;
            p[5] = cr;
          default:
            break;
        }
      } else if (base.kind == GeometryKind.ellipse && p.length >= 4) {
        switch (tr.property) {
          case AnimatedProperty.position:
            final (double x, double y) =
                _evalVec2TrackAt(tr, frame, p[0], p[1]);
            p[0] = x;
            p[1] = y;
          case AnimatedProperty.positionX:
            p[0] = _evalScalarTrackAt(tr, frame, p[0]);
          case AnimatedProperty.positionY:
            p[1] = _evalScalarTrackAt(tr, frame, p[1]);
          case AnimatedProperty.sizeX:
            p[2] = _evalScalarTrackAt(tr, frame, p[2]);
          case AnimatedProperty.sizeY:
            p[3] = _evalScalarTrackAt(tr, frame, p[3]);
          default:
            break;
        }
      } else if (base.kind == GeometryKind.polystar && p.length >= 9) {
        switch (tr.property) {
          case AnimatedProperty.starPoints:
            p[1] = _evalScalarTrackAt(tr, frame, p[1]);
          case AnimatedProperty.position:
            final (double x, double y) =
                _evalVec2TrackAt(tr, frame, p[2], p[3]);
            p[2] = x;
            p[3] = y;
          case AnimatedProperty.positionX:
            p[2] = _evalScalarTrackAt(tr, frame, p[2]);
          case AnimatedProperty.positionY:
            p[3] = _evalScalarTrackAt(tr, frame, p[3]);
          case AnimatedProperty.outerRadius:
            p[4] = _evalScalarTrackAt(tr, frame, p[4]);
          case AnimatedProperty.innerRadius:
            p[5] = _evalScalarTrackAt(tr, frame, p[5]);
          case AnimatedProperty.starRotation:
            p[8] = _evalScalarTrackAt(tr, frame, p[8]);
          default:
            break;
        }
      }
    }
    return IrGeometry(
      kind: base.kind,
      fillRule: base.fillRule,
      params: p,
    );
  }

  void _applyGeometricShapeModifier(
    List<int> geomIds,
    Map<String, Object?> raw,
    _LottieContext ctx, {
    required String kind,
  }) {
    if (geomIds.isEmpty) return;

    Map<String, Object?>? asProp(Object? v) =>
        v is Map<String, Object?> ? v : null;
    final Map<String, Object?>? aProp = asProp(raw['a']);
    final Map<String, Object?>? mlProp = asProp(raw['ml']);
    final Map<String, Object?>? sProp = asProp(raw['s']);
    final Map<String, Object?>? rProp = asProp(raw['r']);
    final Map<String, Object?>? ptProp = asProp(raw['pt']);
    final Map<String, Object?>? cProp = asProp(raw['c']);

    double evalPropAt(Object? prop, double frame, double fallback) {
      if (prop is num) return prop.toDouble();
      if (prop is! Map<String, Object?>) return fallback;
      return _sampleAnimatedScalar(prop, frame, fallback);
    }

    IrGeometry applyOnce(IrGeometry g, double frame) {
      return switch (kind) {
        'op' => applyOffsetPathModifier(
            g,
            amount: evalPropAt(raw['a'], frame, 0.0),
            lineJoin: _int(raw['lj'], 1),
            miterLimit: evalPropAt(raw['ml'], frame, 4.0),
          ),
        'zz' => applyZigZagModifier(
            g,
            size: evalPropAt(raw['s'], frame, 0.0),
            ridges: evalPropAt(raw['r'], frame, 1.0),
            pointType: evalPropAt(raw['pt'], frame, 1.0).round(),
          ),
        'pb' => applyPuckerBloatModifier(
            g,
            amountPercent: evalPropAt(raw['a'], frame, 0.0),
          ),
        'tw' => () {
            final (double cx, double cy) =
                _sampleAnimatedVec2(cProp, frame, 0.0, 0.0);
            return applyTwistModifier(
              g,
              angleDegrees: evalPropAt(raw['a'], frame, 0.0),
              centerX: cx,
              centerY: cy,
            );
          }(),
        _ => g,
      };
    }

    final bool modIsAnim = switch (kind) {
      'op' => (aProp != null && _isAnimatedProp(aProp)) ||
          (mlProp != null && _isAnimatedProp(mlProp)),
      'zz' => (sProp != null && _isAnimatedProp(sProp)) ||
          (rProp != null && _isAnimatedProp(rProp)) ||
          (ptProp != null && _isAnimatedProp(ptProp)),
      'pb' => aProp != null && _isAnimatedProp(aProp),
      'tw' => (aProp != null && _isAnimatedProp(aProp)) ||
          (cProp != null && _isAnimatedProp(cProp)),
      _ => false,
    };

    final Set<double> modKnots = <double>{};
    if (modIsAnim) {
      switch (kind) {
        case 'op':
          _collectPropKnots(aProp, modKnots);
          _collectPropKnots(mlProp, modKnots);
        case 'zz':
          _collectPropKnots(sProp, modKnots);
          _collectPropKnots(rProp, modKnots);
          _collectPropKnots(ptProp, modKnots);
        case 'pb':
          _collectPropKnots(aProp, modKnots);
        case 'tw':
          _collectPropKnots(aProp, modKnots);
          _collectPropKnots(cProp, modKnots);
      }
    }

    for (int i = 0; i < geomIds.length; i++) {
      final int gid = geomIds[i];
      if (gid < 0 || gid >= ctx.doc.geometries.length) continue;
      final IrGeometry base = ctx.doc.geometries[gid];
      final bool geomIsAnim = _isGeometryAnimated(gid, ctx);

      if (!modIsAnim && !geomIsAnim) {
        final IrGeometry transformed = applyOnce(base, ctx.doc.inPoint);
        if (transformed.verbs.isNotEmpty) {
          ctx.doc.geometries[gid] = transformed;
        }
      } else {
        // Keyframe-aligned sampling across union of modifier & geometry knots,
        // preserving cubic easing and hold curves via `_sampleAnimatedScalar`
        // / `_sampleAnimatedVec2`.
        final Set<double> allKnots = Set<double>.of(modKnots);
        if (geomIsAnim) {
          _collectGeometryTrackKnots(gid, ctx, allKnots);
        }
        final List<double> sampleFrames;
        if (allKnots.length >= 2) {
          sampleFrames = _buildSubdividedSampleFrames(
            allKnots,
            stepFrames: 3.0,
            maxSteps: 24,
          );
        } else {
          final double f0 = ctx.doc.inPoint;
          final double f1 = ctx.doc.outPoint > f0 ? ctx.doc.outPoint : f0 + 1.0;
          sampleFrames = <double>[
            for (int s = 0; s <= 16; s++) f0 + (f1 - f0) * (s / 16.0),
          ];
        }
        final List<(List<int>, List<double>)> poses =
            <(List<int>, List<double>)>[];
        final List<double> frames = <double>[];
        for (final double fr in sampleFrames) {
          final IrGeometry inputAtFrame =
              geomIsAnim ? _sampleGeometryAtFrame(gid, fr, ctx) : base;
          final IrGeometry tg = applyOnce(inputAtFrame, fr);
          if (tg.verbs.isNotEmpty) {
            poses.add((tg.verbs, tg.coordinates));
            frames.add(fr);
          } else {
            // Zero-effect frame on a parametric geometry (e.g. `op.a == 0` or
            // `tw.a == 0`): flatten the unmodified parametric shape to path
            // verbs so the frame is preserved instead of dropped.
            final List<List<(double, double)>> polys =
                flattenGeometryToPolygons(tg, tolerance: 0.25);
            if (polys.isNotEmpty) {
              final List<int> v = <int>[];
              final List<double> c = <double>[];
              for (final List<(double, double)> poly in polys) {
                if (poly.length < 2) continue;
                v.add(PathVerb.moveTo);
                c.add(poly.first.$1);
                c.add(poly.first.$2);
                for (int pi = 1; pi < poly.length; pi++) {
                  v.add(PathVerb.lineTo);
                  c.add(poly[pi].$1);
                  c.add(poly[pi].$2);
                }
                v.add(PathVerb.close);
              }
              if (v.isNotEmpty) {
                poses.add((v, c));
                frames.add(fr);
              }
            }
          }
        }
        if (poses.length >= 2) {
          final (List<int> verbs, List<List<double>> coords) =
              harmonizeMorphPaths(poses);
          ctx.doc.geometries[gid] = IrGeometry(
            kind: GeometryKind.morphPath,
            fillRule: base.fillRule,
            verbs: verbs,
            coordinates: coords.first,
          );
          // Replace any previous geometry tracks (e.g. input morphPath or
          // animated rect/ellipse tracks) with the baked modifier morph track.
          _removeGeometryTracks(gid, ctx);
          ctx.anim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.geometry,
              targetId: gid,
              property: AnimatedProperty.pathVertices,
              valueType: KeyframeValueType.floatList,
              keyframes: <IrKeyframe>[
                for (int k = 0; k < frames.length; k++)
                  IrKeyframe(
                    frame: frames[k],
                    valueType: KeyframeValueType.floatList,
                    interpolation: InterpolationMode.linear,
                    floatListValue: coords[k],
                  ),
              ],
            ),
          );
        }
      }
    }
  }

  void _emitAnimatedDashArrayTrack(
    List<Map<String, Object?>?> dashProps,
    List<double> staticDashes,
    int paintId,
    _LottieContext ctx,
  ) {
    if (dashProps.isEmpty) return;
    bool anyAnim = false;
    final Set<double> knotSet = <double>{};
    for (final Map<String, Object?>? p in dashProps) {
      if (p != null && _isAnimatedProp(p) && p['k'] is List<Object?>) {
        anyAnim = true;
        for (final Object? rawKf in p['k'] as List<Object?>) {
          if (rawKf is Map<String, Object?>) {
            knotSet.add(_num(rawKf['t'], 0.0));
          }
        }
      }
    }
    if (!anyAnim || knotSet.length < 2) return;

    final List<double> baseKnots = knotSet.toList()..sort();
    // Subdivide spans between keyframes so cubic-eased animated dash/gap
    // patterns track exact Bezier curves rather than straight linear chords.
    final List<double> knots = <double>[];
    for (int ki = 0; ki < baseKnots.length; ki++) {
      knots.add(baseKnots[ki]);
      if (ki + 1 < baseKnots.length) {
        final double t0 = baseKnots[ki];
        final double t1 = baseKnots[ki + 1];
        final int steps = ((t1 - t0) / 6.0).ceil().clamp(1, 24);
        for (int s = 1; s < steps; s++) {
          knots.add(t0 + (t1 - t0) * (s / steps));
        }
      }
    }
    double sampleDashProp(int idx, double frame) {
      final Map<String, Object?>? p = dashProps[idx];
      final double fb = idx < staticDashes.length ? staticDashes[idx] : 4.0;
      if (p == null || !_isAnimatedProp(p) || p['k'] is! List<Object?>) {
        return fb;
      }
      final List<Object?> kfs = p['k'] as List<Object?>;
      double? prevT;
      double prevV = fb;
      InterpolationMode prevMode = InterpolationMode.linear;
      double ex1 = 0, ey1 = 0, ex2 = 1, ey2 = 1;
      for (int i = 0; i < kfs.length; i++) {
        final Object? item = kfs[i];
        if (item is! Map<String, Object?>) continue;
        final double t = _num(item['t'], 0.0);
        final Object? src = item['s'] ??
            (i > 0 && kfs[i - 1] is Map<String, Object?>
                ? (kfs[i - 1] as Map<String, Object?>)['e']
                : null);
        final double v = src is List<Object?> && src.isNotEmpty
            ? _num(src.first, fb)
            : _num(src, fb);
        if (prevT == null) {
          if (frame <= t) return v;
        } else if (frame <= t) {
          if (prevMode == InterpolationMode.hold) return prevV;
          final double span = t - prevT;
          double u =
              span > 1e-5 ? ((frame - prevT) / span).clamp(0.0, 1.0) : 0.0;
          if (prevMode == InterpolationMode.cubicBezier) {
            u = sampleCubicEasingCurve(u, ex1, ey1, ex2, ey2);
          }
          return prevV + (v - prevV) * u;
        }
        prevT = t;
        prevV = v;
        (prevMode, ex1, ey1, ex2, ey2) = _parseEasing(item);
      }
      return prevV;
    }

    final List<IrKeyframe> outKfs = <IrKeyframe>[];
    for (int ki = 0; ki < knots.length; ki++) {
      final double f = knots[ki];
      outKfs.add(
        IrKeyframe(
          frame: f,
          valueType: KeyframeValueType.floatList,
          interpolation: InterpolationMode.linear,
          floatListValue: <double>[
            for (int di = 0; di < dashProps.length; di++)
              math.max(0.0, sampleDashProp(di, f)),
          ],
        ),
      );
    }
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

  void _compileTextLayer(
    Map<String, Object?> layer,
    IrNode node,
    int compIdx,
    _LottieContext ctx,
  ) {
    final Map<String, Object?>? t = layer['t'] as Map<String, Object?>?;
    final Map<String, Object?>? d = t?['d'] as Map<String, Object?>?;
    final List<Object?> kList = _list(d?['k']);
    if (kList.isEmpty || kList.first is! Map<String, Object?>) return;

    final List<(double frame, Map<String, Object?> docMap)> textKeyframes =
        <(double, Map<String, Object?>)>[];
    for (final Object? rawKf in kList) {
      if (rawKf is! Map<String, Object?>) continue;
      final Object? s = rawKf['s'];
      if (s is Map<String, Object?>) {
        textKeyframes.add((_num(rawKf['t'], 0.0), s));
      }
    }
    if (textKeyframes.isEmpty) return;

    String normalizeText(String raw) => raw
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll('\u0003', '\n');

    final Map<String, Object?> docMap = textKeyframes.first.$2;
    final String text = normalizeText((docMap['t'] as String?) ?? '');
    final bool hasAnimatedTextKeyframes = textKeyframes.length > 1;
    final double size = _num(docMap['s'], 16.0);
    final String? fontName = docMap['f'] as String?;
    final (String fontFamily, String fontStyle) =
        (fontName != null ? ctx.fontInfoByName[fontName] : null) ??
            (fontName ?? '', 'Regular');
    // Lottie justification (`j`):
    // 0 = left, 1 = right, 2 = center,
    // 3 = justify last left, 4 = justify last right,
    // 5 = justify last center, 6 = justify last full.
    // IrTextConfig.textAlign: 0 = left, 1 = center, 2 = right.
    final int lottieJustify = _int(docMap['j'], 0);
    final int irTextAlign = switch (lottieJustify) {
      1 || 4 => 2,
      2 || 5 => 1,
      _ => 0,
    };
    // Lottie tracking (`tr`): for vector glyphs (`chars[]`), `package:lottie`
    // advances by `character.width * fontScale + tr / 10.0`; for system-font
    // text, `tr / 10.0 * size / 100.0 == tr * size / 1000.0`.
    final double rawTracking = _num(docMap['tr'], 0.0);
    final double glyphTrackingPx = rawTracking / 10.0;
    final double trackingPx = rawTracking * size / 1000.0;
    final double lineHeightPx = _num(docMap['lh'], size * 1.2);
    final double baselineShift = _num(docMap['ls'], 0.0);
    final List<Object?> psList = _list(docMap['ps']);
    final List<Object?> szList = _list(docMap['sz']);
    final bool hasBox = psList.length >= 2 && szList.length >= 2;
    final double boxX = hasBox ? _num(psList[0], 0.0) : 0.0;
    final double boxY = hasBox ? _num(psList[1], 0.0) : 0.0;
    final double boxW = hasBox ? _num(szList[0], 0.0) : 0.0;
    final double boxH = hasBox ? _num(szList[1], 0.0) : 0.0;
    final bool strokeOverFill = docMap['of'] != false;

    final bool anyFillInKfs = textKeyframes.any((kf) => kf.$2['fc'] != null);
    final int? fillPaintId;
    if (docMap['fc'] != null || anyFillInKfs) {
      final int fillColor = _colorFromArray(docMap['fc'], 0xFF000000);
      fillPaintId = ctx.doc.paints.length;
      ctx.doc.paints
          .add(IrPaint(style: CodecPaintStyle.fill, color: fillColor));
    } else {
      fillPaintId = null;
    }

    final bool anyStrokeInKfs = textKeyframes.any(
      (kf) => kf.$2['sc'] != null && _num(kf.$2['sw'], 0.0) > 1e-4,
    );
    int? strokePaintId;
    final double sw = _num(docMap['sw'], 0.0);
    if ((docMap['sc'] != null && sw > 1e-4) || anyStrokeInKfs) {
      final int strokeColor = _colorFromArray(docMap['sc'], 0xFF000000);
      strokePaintId = ctx.doc.paints.length;
      ctx.doc.paints.add(
        IrPaint(
          style: CodecPaintStyle.stroke,
          color: strokeColor,
          strokeWidth: sw,
        ),
      );
    }

    // H-LOT-3: Expand embedded Lottie vector glyphs (`chars`) into compile-time
    // vector shapes for static text layers so all 3 backends render text!
    // Animated `t.d.k` text keyframes use `IrTextConfig` + `textValue` tracks.
    if (!hasAnimatedTextKeyframes && ctx.glyphs.isNotEmpty && text.isNotEmpty) {
      _LottieGlyph? findGlyph(String ch) =>
          ctx.glyphs[(fontFamily, fontStyle, ch)] ??
          ctx.glyphs[(fontName ?? '', fontStyle, ch)] ??
          ctx.glyphsByChar[ch];

      bool allCharsFound = true;
      bool hasNonSpace = false;
      for (int i = 0; i < text.length; i++) {
        final String ch = text[i];
        if (ch == '\n' || ch == ' ' || ch == '\t') continue;
        hasNonSpace = true;
        if (findGlyph(ch) == null) {
          allCharsFound = false;
          break;
        }
      }
      if (allCharsFound && hasNonSpace) {
        node.kind = NodeKind.group;
        final IrComposition comp = ctx.doc.compositions[compIdx];
        final double fontScale = size / 100.0;
        final List<int> textPaints = <int>[
          if (!strokeOverFill && strokePaintId != null) strokePaintId,
          if (fillPaintId != null) fillPaintId,
          if (strokeOverFill && strokePaintId != null) strokePaintId,
        ];
        final List<String> lines = text.split('\n');
        final double lineStartY = hasBox ? (boxY + lineHeightPx) : 0.0;
        for (int li = 0; li < lines.length; li++) {
          final String line = lines[li];
          final bool isLastLine = li == lines.length - 1;
          double lineWidth = 0.0;
          int spaceCount = 0;
          for (int ci = 0; ci < line.length; ci++) {
            final String ch = line[ci];
            if (ch == ' ') spaceCount++;
            final _LottieGlyph? g = findGlyph(ch);
            final double adv =
                (g != null ? g.width : (ch == ' ' ? 25.0 : 50.0)) * fontScale;
            lineWidth += adv + glyphTrackingPx;
          }
          final bool justifyThisLine = hasBox &&
              boxW > lineWidth + 1e-3 &&
              (lottieJustify == 6 ||
                  ((lottieJustify == 3 ||
                          lottieJustify == 4 ||
                          lottieJustify == 5) &&
                      !isLastLine));
          final double extraSpaceGap = justifyThisLine && spaceCount > 0
              ? (boxW - lineWidth) / spaceCount
              : 0.0;
          final double extraCharGap =
              justifyThisLine && spaceCount == 0 && line.length > 1
                  ? (boxW - lineWidth) / (line.length - 1)
                  : 0.0;
          final double startX = justifyThisLine
              ? boxX
              : switch (lottieJustify) {
                  1 || 4 => boxX + boxW - lineWidth,
                  2 || 5 => boxX + boxW / 2.0 - lineWidth / 2.0,
                  _ => boxX,
                };
          final double lineY = lineStartY + li * lineHeightPx - baselineShift;
          double cursorX = startX;
          for (int ci = 0; ci < line.length; ci++) {
            final String ch = line[ci];
            final _LottieGlyph? g = findGlyph(ch);
            if (g != null && g.shapes.isNotEmpty) {
              final int gNodeId = comp.nodes.length;
              comp.nodes.add(
                IrNode(
                  id: gNodeId,
                  kind: NodeKind.group,
                  parentId: node.id,
                  transform: IrTransform(
                    posX: cursorX,
                    posY: lineY,
                    scaleX: fontScale,
                    scaleY: fontScale,
                  ),
                ),
              );
              _compileShapeItems(
                g.shapes,
                gNodeId,
                compIdx,
                ctx,
                frontPaints: textPaints,
              );
            }
            final double adv =
                (g != null ? g.width : (ch == ' ' ? 25.0 : 50.0)) * fontScale;
            cursorX += adv +
                glyphTrackingPx +
                (ch == ' ' ? extraSpaceGap : 0.0) +
                extraCharGap;
          }
        }
        return;
      }
    }

    // H-LOT-4: System-font text layout with accurate font weight/italic,
    // alignment, line height, tracking, stroke (`of` ordering), box width &
    // box height (`sz[1]`), box/baseline offset, and animated `t.d.k` keyframes.
    final String lowerStyle = '${fontName ?? ''} $fontStyle'.toLowerCase();
    int fontWeight = 400;
    if (lowerStyle.contains('black') || lowerStyle.contains('heavy')) {
      fontWeight = 900;
    } else if (lowerStyle.contains('extrabold') ||
        lowerStyle.contains('ultrabold')) {
      fontWeight = 800;
    } else if (lowerStyle.contains('semibold') ||
        lowerStyle.contains('demibold')) {
      fontWeight = 600;
    } else if (lowerStyle.contains('bold')) {
      fontWeight = 700;
    } else if (lowerStyle.contains('medium')) {
      fontWeight = 500;
    } else if (lowerStyle.contains('extralight') ||
        lowerStyle.contains('ultralight')) {
      fontWeight = 200;
    } else if (lowerStyle.contains('light')) {
      fontWeight = 300;
    } else if (lowerStyle.contains('thin')) {
      fontWeight = 100;
    }
    final bool italic =
        lowerStyle.contains('italic') || lowerStyle.contains('oblique');
    final String? resolvedFamily =
        fontFamily.isNotEmpty ? fontFamily : fontName;
    final double lineHeightMult = size > 1e-4 ? lineHeightPx / size : 1.2;

    final double offsetX = boxX;
    final double offsetY =
        (hasBox ? (boxY + lineHeightPx) : 0.0) - baselineShift;
    final List<int> emittedTextConfigIds = <int>[];

    if (!strokeOverFill && fillPaintId != null && strokePaintId != null) {
      // Fill-over-stroke (`of: false`) on system fonts: emit stroke-only text
      // child behind fill-only text child so fill renders on top of stroke.
      final int strokeTcId = ctx.doc.textConfigs.length;
      ctx.doc.textConfigs.add(
        IrTextConfig(
          text: text,
          fontFamily: resolvedFamily,
          fontSize: size,
          fontWeight: fontWeight,
          italic: italic,
          letterSpacing: trackingPx,
          lineHeight: lineHeightMult,
          textAlign: irTextAlign,
          fillPaintId: null,
          strokePaintId: strokePaintId,
          boxWidth: boxW,
          boxHeight: boxH,
        ),
      );
      final int fillTcId = ctx.doc.textConfigs.length;
      ctx.doc.textConfigs.add(
        IrTextConfig(
          text: text,
          fontFamily: resolvedFamily,
          fontSize: size,
          fontWeight: fontWeight,
          italic: italic,
          letterSpacing: trackingPx,
          lineHeight: lineHeightMult,
          textAlign: irTextAlign,
          fillPaintId: fillPaintId,
          strokePaintId: null,
          boxWidth: boxW,
          boxHeight: boxH,
        ),
      );
      emittedTextConfigIds
        ..add(strokeTcId)
        ..add(fillTcId);
      node.kind = NodeKind.group;
      final IrComposition comp = ctx.doc.compositions[compIdx];
      comp.nodes.add(
        IrNode(
          id: comp.nodes.length,
          kind: NodeKind.text,
          parentId: node.id,
          textConfigId: strokeTcId,
          transform: IrTransform(posX: offsetX, posY: offsetY),
        ),
      );
      comp.nodes.add(
        IrNode(
          id: comp.nodes.length,
          kind: NodeKind.text,
          parentId: node.id,
          textConfigId: fillTcId,
          transform: IrTransform(posX: offsetX, posY: offsetY),
        ),
      );
    } else {
      final int tcId = ctx.doc.textConfigs.length;
      ctx.doc.textConfigs.add(
        IrTextConfig(
          text: text,
          fontFamily: resolvedFamily,
          fontSize: size,
          fontWeight: fontWeight,
          italic: italic,
          letterSpacing: trackingPx,
          lineHeight: lineHeightMult,
          textAlign: irTextAlign,
          fillPaintId: fillPaintId,
          strokePaintId: strokePaintId,
          boxWidth: boxW,
          boxHeight: boxH,
        ),
      );
      emittedTextConfigIds.add(tcId);
      if (offsetX.abs() > 1e-4 || offsetY.abs() > 1e-4) {
        node.kind = NodeKind.group;
        final IrComposition comp = ctx.doc.compositions[compIdx];
        comp.nodes.add(
          IrNode(
            id: comp.nodes.length,
            kind: NodeKind.text,
            parentId: node.id,
            textConfigId: tcId,
            transform: IrTransform(posX: offsetX, posY: offsetY),
          ),
        );
      } else {
        node.textConfigId = tcId;
      }
    }

    if (hasAnimatedTextKeyframes) {
      for (final int tcId in emittedTextConfigIds) {
        ctx.anim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.textRun,
            compositionIndex: compIdx,
            targetId: (tcId << 6) | 0,
            property: AnimatedProperty.textValue,
            valueType: KeyframeValueType.intVal,
            keyframes: <IrKeyframe>[
              for (final (double frame, Map<String, Object?> dm)
                  in textKeyframes)
                IrKeyframe(
                  frame: frame,
                  valueType: KeyframeValueType.intVal,
                  interpolation: InterpolationMode.hold,
                  stringValue: normalizeText((dm['t'] as String?) ?? ''),
                ),
            ],
          ),
        );
      }
      // Also emit hold tracks for fill/stroke color & stroke width if they
      // change across `t.d.k` document keyframes.
      if (fillPaintId != null) {
        final List<IrKeyframe> fcKfs = <IrKeyframe>[];
        int? firstC;
        bool varies = false;
        for (final (double frame, Map<String, Object?> dm) in textKeyframes) {
          final int c = _colorFromArray(dm['fc'], 0xFF000000);
          firstC ??= c;
          if (c != firstC) varies = true;
          fcKfs.add(
            IrKeyframe(
              frame: frame,
              valueType: KeyframeValueType.color,
              interpolation: InterpolationMode.hold,
              colorValue: c,
            ),
          );
        }
        if (varies) {
          ctx.anim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.paint,
              targetId: fillPaintId,
              property: AnimatedProperty.color,
              valueType: KeyframeValueType.color,
              keyframes: fcKfs,
            ),
          );
        }
      }
      if (strokePaintId != null) {
        final List<IrKeyframe> scKfs = <IrKeyframe>[];
        final List<IrKeyframe> swKfs = <IrKeyframe>[];
        int? firstSc;
        double? firstSw;
        bool scVaries = false;
        bool swVaries = false;
        for (final (double frame, Map<String, Object?> dm) in textKeyframes) {
          final int sc = _colorFromArray(dm['sc'], 0xFF000000);
          final double kSw = _num(dm['sw'], 0.0);
          firstSc ??= sc;
          firstSw ??= kSw;
          if (sc != firstSc) scVaries = true;
          if ((kSw - firstSw).abs() > 1e-4) swVaries = true;
          scKfs.add(
            IrKeyframe(
              frame: frame,
              valueType: KeyframeValueType.color,
              interpolation: InterpolationMode.hold,
              colorValue: sc,
            ),
          );
          swKfs.add(
            IrKeyframe(
              frame: frame,
              valueType: KeyframeValueType.scalar,
              interpolation: InterpolationMode.hold,
              scalarValue: kSw,
            ),
          );
        }
        if (scVaries) {
          ctx.anim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.paint,
              targetId: strokePaintId,
              property: AnimatedProperty.color,
              valueType: KeyframeValueType.color,
              keyframes: scKfs,
            ),
          );
        }
        if (swVaries) {
          ctx.anim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.paint,
              targetId: strokePaintId,
              property: AnimatedProperty.strokeWidth,
              valueType: KeyframeValueType.scalar,
              keyframes: swKfs,
            ),
          );
        }
      }
    }
  }

  void _parseTransform(
    Map<String, Object?> ks,
    IrNode node,
    int compIdx,
    _LottieContext ctx, {
    bool includeOpacity = true,
  }) {
    final (double ax, double ay) = _staticVec2(ks['a'], 0, 0);
    node.transform.anchorX = ax;
    node.transform.anchorY = ay;

    // Position: may be split (`s: true` with `x` and `y`) or combined `vec2`
    if (ks['p'] is Map<String, Object?>) {
      final Map<String, Object?> pMap = ks['p'] as Map<String, Object?>;
      if (_isSplitVec2(pMap)) {
        node.transform.posX = _staticScalar(pMap['x'], 0.0);
        node.transform.posY = _staticScalar(pMap['y'], 0.0);
        if (pMap['x'] is Map<String, Object?>) {
          _parseScalarProperty(
            pMap['x'] as Map<String, Object?>,
            TrackTargetKind.node,
            node.id,
            AnimatedProperty.positionX,
            compIdx: compIdx,
            ctx: ctx,
          );
        }
        if (pMap['y'] is Map<String, Object?>) {
          _parseScalarProperty(
            pMap['y'] as Map<String, Object?>,
            TrackTargetKind.node,
            node.id,
            AnimatedProperty.positionY,
            compIdx: compIdx,
            ctx: ctx,
          );
        }
      } else {
        final (double px, double py) = _staticVec2(pMap, 0, 0);
        node.transform.posX = px;
        node.transform.posY = py;
        _parseVec2Property(
          pMap,
          TrackTargetKind.node,
          node.id,
          AnimatedProperty.position,
          compIdx: compIdx,
          ctx: ctx,
        );
      }
    }

    if (ks['a'] is Map<String, Object?>) {
      _parseVec2Property(
        ks['a'] as Map<String, Object?>,
        TrackTargetKind.node,
        node.id,
        AnimatedProperty.anchor,
        compIdx: compIdx,
        ctx: ctx,
      );
    }

    final (double sx, double sy) = _staticVec2(ks['s'], 100, 100);
    node.transform.scaleX = sx / 100.0;
    node.transform.scaleY = sy / 100.0;
    if (ks['s'] is Map<String, Object?>) {
      final Map<String, Object?> sMap = ks['s'] as Map<String, Object?>;
      if (_isSplitVec2(sMap) || _hasDistinctPerAxisEasing(sMap)) {
        _parseVec2AsScalarTracks(
          sMap,
          TrackTargetKind.node,
          node.id,
          AnimatedProperty.scaleX,
          AnimatedProperty.scaleY,
          scale: 0.01,
          compIdx: compIdx,
          ctx: ctx,
        );
      } else {
        _parseVec2Property(
          sMap,
          TrackTargetKind.node,
          node.id,
          AnimatedProperty.scale,
          scale: 0.01,
          compIdx: compIdx,
          ctx: ctx,
        );
      }
    }

    // Support 3D Z-rotation (`ks['rz']`) fallback when 2D `ks['r']` is absent.
    final Object? rotRaw = ks['r'] ?? ks['rz'];
    node.transform.rotation = _staticScalar(rotRaw, 0.0) * math.pi / 180.0;
    if (rotRaw is Map<String, Object?>) {
      _parseScalarProperty(
        rotRaw,
        TrackTargetKind.node,
        node.id,
        AnimatedProperty.rotation,
        scale: math.pi / 180.0,
        compIdx: compIdx,
        ctx: ctx,
      );
    }

    node.transform.skew = -_staticScalar(ks['sk'], 0.0) * math.pi / 180.0;
    node.transform.skewAxis = -_staticScalar(ks['sa'], 0.0) * math.pi / 180.0;
    if (ks['sk'] is Map<String, Object?>) {
      _parseScalarProperty(
        ks['sk'] as Map<String, Object?>,
        TrackTargetKind.node,
        node.id,
        AnimatedProperty.skew,
        scale: -math.pi / 180.0,
        compIdx: compIdx,
        ctx: ctx,
      );
    }
    if (ks['sa'] is Map<String, Object?>) {
      _parseScalarProperty(
        ks['sa'] as Map<String, Object?>,
        TrackTargetKind.node,
        node.id,
        AnimatedProperty.skewAxis,
        scale: -math.pi / 180.0,
        compIdx: compIdx,
        ctx: ctx,
      );
    }

    if (includeOpacity) {
      node.opacity = _staticScalar(ks['o'], 100.0) / 100.0;
      if (ks['o'] is Map<String, Object?>) {
        _parseScalarProperty(
          ks['o'] as Map<String, Object?>,
          TrackTargetKind.node,
          node.id,
          AnimatedProperty.opacity,
          scale: 0.01,
          compIdx: compIdx,
          ctx: ctx,
        );
      }
    }
  }

  /// Synthesizes an auto-orient rotation track (`ao == 1`) by sampling the
  /// tangent direction `atan2(dy, dx)` of the node's animated position track
  /// and adding it to any existing base/animated rotation on [node].
  void _applyAutoOrient(
    Map<String, Object?> ks,
    IrNode node,
    int compIdx,
    _LottieContext ctx,
  ) {
    IrTrack? posTrack;
    IrTrack? posXTrack;
    IrTrack? posYTrack;
    IrTrack? rotTrack;
    for (final IrTrack tr in ctx.anim.tracks) {
      if (tr.targetKind != TrackTargetKind.node ||
          tr.compositionIndex != compIdx ||
          tr.targetId != node.id) {
        continue;
      }
      if (tr.property == AnimatedProperty.position) posTrack = tr;
      if (tr.property == AnimatedProperty.positionX) posXTrack = tr;
      if (tr.property == AnimatedProperty.positionY) posYTrack = tr;
      if (tr.property == AnimatedProperty.rotation) rotTrack = tr;
    }
    if (posTrack == null && posXTrack == null && posYTrack == null) return;

    double evalScalar(IrTrack? tr, double f, double fallback) {
      if (tr == null || tr.keyframes.isEmpty) return fallback;
      final List<IrKeyframe> kfs = tr.keyframes;
      if (f <= kfs.first.frame) return kfs.first.scalarValue;
      if (f >= kfs.last.frame) return kfs.last.scalarValue;
      for (int i = 0; i + 1 < kfs.length; i++) {
        final IrKeyframe a = kfs[i], b = kfs[i + 1];
        if (f <= b.frame) {
          if (a.interpolation == InterpolationMode.hold) return a.scalarValue;
          final double span = b.frame - a.frame;
          double u = span > 1e-6 ? ((f - a.frame) / span).clamp(0.0, 1.0) : 0.0;
          if (a.interpolation == InterpolationMode.cubicBezier) {
            u = _sampleCubicBezier(
                u, a.easingX1, a.easingY1, a.easingX2, a.easingY2);
          }
          return a.scalarValue + (b.scalarValue - a.scalarValue) * u;
        }
      }
      return kfs.last.scalarValue;
    }

    (double, double) evalPos(double f) {
      if (posTrack != null && posTrack.keyframes.isNotEmpty) {
        final List<IrKeyframe> kfs = posTrack.keyframes;
        if (f <= kfs.first.frame) return (kfs.first.vec2X, kfs.first.vec2Y);
        if (f >= kfs.last.frame) return (kfs.last.vec2X, kfs.last.vec2Y);
        for (int i = 0; i + 1 < kfs.length; i++) {
          final IrKeyframe a = kfs[i], b = kfs[i + 1];
          if (f <= b.frame) {
            if (a.interpolation == InterpolationMode.hold) {
              return (a.vec2X, a.vec2Y);
            }
            final double span = b.frame - a.frame;
            double u =
                span > 1e-6 ? ((f - a.frame) / span).clamp(0.0, 1.0) : 0.0;
            if (a.interpolation == InterpolationMode.cubicBezier) {
              u = _sampleCubicBezier(
                  u, a.easingX1, a.easingY1, a.easingX2, a.easingY2);
            }
            if (a.hasSpatialTangents) {
              final double mu = 1.0 - u;
              final double c1x = a.vec2X + a.spatialOutX;
              final double c1y = a.vec2Y + a.spatialOutY;
              final double c2x = b.vec2X + a.spatialInX;
              final double c2y = b.vec2Y + a.spatialInY;
              return (
                mu * mu * mu * a.vec2X +
                    3 * mu * mu * u * c1x +
                    3 * mu * u * u * c2x +
                    u * u * u * b.vec2X,
                mu * mu * mu * a.vec2Y +
                    3 * mu * mu * u * c1y +
                    3 * mu * u * u * c2y +
                    u * u * u * b.vec2Y,
              );
            }
            return (
              a.vec2X + (b.vec2X - a.vec2X) * u,
              a.vec2Y + (b.vec2Y - a.vec2Y) * u,
            );
          }
        }
        return (kfs.last.vec2X, kfs.last.vec2Y);
      }
      return (
        evalScalar(posXTrack, f, node.transform.posX),
        evalScalar(posYTrack, f, node.transform.posY),
      );
    }

    final Set<double> knotSet = <double>{};
    for (final IrTrack? tr in <IrTrack?>[
      posTrack,
      posXTrack,
      posYTrack,
      rotTrack
    ]) {
      if (tr == null) continue;
      for (final IrKeyframe k in tr.keyframes) {
        knotSet.add(k.frame);
      }
    }
    if (knotSet.length < 2) return;

    // Subdivide spans between position/rotation keyframes once to sample
    // tangent orientation smoothly along curved or eased motion paths.
    final List<double> sampleTimes = _buildSubdividedSampleFrames(
      knotSet,
      stepFrames: 2.0,
      maxSteps: 48,
    );
    if (sampleTimes.length < 2) return;

    final List<IrKeyframe> rotKfs = <IrKeyframe>[];
    double lastAng = 0.0;
    bool hasLast = false;
    final double tMin = sampleTimes.first;
    final double tMax = sampleTimes.last;
    for (final double t in sampleTimes) {
      final double eps = 0.05;
      final double ta = (t - eps).clamp(tMin, tMax);
      final double tb = (t + eps).clamp(tMin, tMax);
      final (double ax, double ay) = evalPos(ta);
      final (double bx, double by) = evalPos(tb);
      final double dx = bx - ax;
      final double dy = by - ay;
      double orient = lastAng;
      if (dx * dx + dy * dy > 1e-8) {
        orient = math.atan2(dy, dx);
        if (hasLast) {
          // Unwrap angle continuously across +-pi
          while (orient - lastAng > math.pi) {
            orient -= 2.0 * math.pi;
          }
          while (orient - lastAng < -math.pi) {
            orient += 2.0 * math.pi;
          }
        }
        lastAng = orient;
        hasLast = true;
      }
      final double baseRot = evalScalar(rotTrack, t, node.transform.rotation);
      rotKfs.add(
        IrKeyframe(
          frame: t,
          valueType: KeyframeValueType.scalar,
          interpolation: InterpolationMode.linear,
          scalarValue: baseRot + orient,
        ),
      );
    }

    if (rotKfs.isNotEmpty) {
      node.transform.rotation = rotKfs.first.scalarValue;
      if (rotTrack != null) {
        rotTrack.keyframes
          ..clear()
          ..addAll(rotKfs);
      } else {
        ctx.anim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: compIdx,
            targetId: node.id,
            property: AnimatedProperty.rotation,
            valueType: KeyframeValueType.scalar,
            keyframes: rotKfs,
          ),
        );
      }
    }
  }

  void _parseScalarProperty(
    Map<String, Object?> prop,
    TrackTargetKind targetKind,
    int targetId,
    AnimatedProperty property, {
    double scale = 1.0,
    double offset = 0.0,
    int compIdx = 0,
    required _LottieContext ctx,
  }) {
    if (!_isAnimatedProp(prop) || prop['k'] is! List<Object?>) return;
    final List<Object?> rawKfs = prop['k'] as List<Object?>;
    final List<IrKeyframe> kfs = <IrKeyframe>[];
    for (int i = 0; i < rawKfs.length; i++) {
      final Object? item = rawKfs[i];
      if (item is! Map<String, Object?>) continue;
      final double t = _num(item['t'], 0.0);
      double val;
      if (item['s'] != null) {
        val = _extractFirstNum(item['s'], 0.0);
      } else if (i > 0 && rawKfs[i - 1] is Map<String, Object?>) {
        val =
            _extractFirstNum((rawKfs[i - 1] as Map<String, Object?>)['e'], 0.0);
      } else {
        continue;
      }
      final (
        InterpolationMode interp,
        double x1,
        double y1,
        double x2,
        double y2
      ) = _parseEasing(item);
      kfs.add(
        IrKeyframe(
          frame: t,
          valueType: KeyframeValueType.scalar,
          interpolation: interp,
          easingX1: x1,
          easingY1: y1,
          easingX2: x2,
          easingY2: y2,
          scalarValue: offset + val * scale,
        ),
      );
    }
    if (kfs.length > 1) {
      ctx.anim.tracks.add(
        IrTrack(
          targetKind: targetKind,
          compositionIndex: compIdx,
          targetId: targetId,
          property: property,
          valueType: KeyframeValueType.scalar,
          keyframes: kfs,
        ),
      );
    }
  }

  void _parseVec2Property(
    Map<String, Object?> prop,
    TrackTargetKind targetKind,
    int targetId,
    AnimatedProperty property, {
    double scale = 1.0,
    int compIdx = 0,
    required _LottieContext ctx,
  }) {
    if (_isSplitVec2(prop)) {
      if (targetKind == TrackTargetKind.node &&
          property == AnimatedProperty.position) {
        _parseVec2AsScalarTracks(
          prop,
          targetKind,
          targetId,
          AnimatedProperty.positionX,
          AnimatedProperty.positionY,
          scale: scale,
          compIdx: compIdx,
          ctx: ctx,
        );
        return;
      }
      if (targetKind == TrackTargetKind.node &&
          property == AnimatedProperty.scale) {
        _parseVec2AsScalarTracks(
          prop,
          targetKind,
          targetId,
          AnimatedProperty.scaleX,
          AnimatedProperty.scaleY,
          scale: scale,
          compIdx: compIdx,
          ctx: ctx,
        );
        return;
      }
      final List<IrKeyframe> splitKfs = _extractVec2Keyframes(prop);
      if (splitKfs.length > 1) {
        for (final IrKeyframe kf in splitKfs) {
          kf.vec2X *= scale;
          kf.vec2Y *= scale;
        }
        ctx.anim.tracks.add(
          IrTrack(
            targetKind: targetKind,
            compositionIndex: compIdx,
            targetId: targetId,
            property: property,
            valueType: KeyframeValueType.vec2,
            keyframes: splitKfs,
          ),
        );
      }
      return;
    }
    if (!_isAnimatedProp(prop) || prop['k'] is! List<Object?>) return;
    final List<Object?> rawKfs = prop['k'] as List<Object?>;
    final List<IrKeyframe> kfs = <IrKeyframe>[];
    for (int i = 0; i < rawKfs.length; i++) {
      final Object? item = rawKfs[i];
      if (item is! Map<String, Object?>) continue;
      final double t = _num(item['t'], 0.0);
      final Object? src = item['s'] ??
          (i > 0 && rawKfs[i - 1] is Map<String, Object?>
              ? (rawKfs[i - 1] as Map<String, Object?>)['e']
              : null);
      if (src == null) continue;
      final (double vx, double vy) = _extractVec2(src, 0, 0);
      final (
        InterpolationMode interp,
        double x1,
        double y1,
        double x2,
        double y2
      ) = _parseEasing(item);
      final List<Object?> toList = _list(item['to']);
      final List<Object?> tiList = _list(item['ti']);
      final double toX = toList.length >= 2 ? _num(toList[0], 0.0) : 0.0;
      final double toY = toList.length >= 2 ? _num(toList[1], 0.0) : 0.0;
      final double tiX = tiList.length >= 2 ? _num(tiList[0], 0.0) : 0.0;
      final double tiY = tiList.length >= 2 ? _num(tiList[1], 0.0) : 0.0;
      bool hasSpatial = toList.length >= 2 &&
          tiList.length >= 2 &&
          (toX.abs() > 1e-4 ||
              toY.abs() > 1e-4 ||
              tiX.abs() > 1e-4 ||
              tiY.abs() > 1e-4);
      // After Effects emits collinear `to = +delta/6, ti = -delta/6` spatial
      // handles on straight-line motion keyframes. Under arc-length
      // parameterization (Lottie/AE spec), a collinear cubic Bezier is an exact
      // linear segment; keeping `hasSpatial = true` would distort uniform speed
      // by cubic parameter u != arc-length s.
      if (hasSpatial) {
        final Object? nextSrc = item['e'] ??
            (i + 1 < rawKfs.length && rawKfs[i + 1] is Map<String, Object?>
                ? (rawKfs[i + 1] as Map<String, Object?>)['s']
                : null);
        if (nextSrc != null) {
          final (double nx, double ny) = _extractVec2(nextSrc, vx, vy);
          final double dx = nx - vx;
          final double dy = ny - vy;
          final double segLen = math.sqrt(dx * dx + dy * dy);
          if (segLen > 1e-4) {
            final double crossOut = (dx * toY - dy * toX).abs() / segLen;
            final double crossIn = (dx * tiY - dy * tiX).abs() / segLen;
            if (crossOut < 0.05 && crossIn < 0.05) {
              hasSpatial = false;
            }
          }
        }
      }
      kfs.add(
        IrKeyframe(
          frame: t,
          valueType: KeyframeValueType.vec2,
          interpolation: interp,
          easingX1: x1,
          easingY1: y1,
          easingX2: x2,
          easingY2: y2,
          vec2X: vx * scale,
          vec2Y: vy * scale,
          hasSpatialTangents: hasSpatial,
          spatialOutX: hasSpatial ? toX * scale : 0.0,
          spatialOutY: hasSpatial ? toY * scale : 0.0,
          spatialInX: hasSpatial ? tiX * scale : 0.0,
          spatialInY: hasSpatial ? tiY * scale : 0.0,
        ),
      );
    }
    if (kfs.length > 1) {
      // H-IR-4: Resample genuinely curved spatial Bézier motion paths into
      // uniform arc-length linear sub-keyframes so all 3 backends match AE/Lottie
      // PathMetric speed at zero runtime cost.
      final List<IrKeyframe> finalKfs = resampleSpatialBezierKeyframes(kfs);
      ctx.anim.tracks.add(
        IrTrack(
          targetKind: targetKind,
          compositionIndex: compIdx,
          targetId: targetId,
          property: property,
          valueType: KeyframeValueType.vec2,
          keyframes: finalKfs,
        ),
      );
    }
  }

  /// Splits an animated 2D Lottie property (such as ellipse/rect `s` or split
  /// `s: true` vec2) into two scalar tracks ([propX], [propY]) with optional
  /// [scale] multiplier and per-axis cubic easing (`o.x`/`i.x` arrays).
  void _parseVec2AsScalarTracks(
    Map<String, Object?> prop,
    TrackTargetKind targetKind,
    int targetId,
    AnimatedProperty propX,
    AnimatedProperty propY, {
    double scale = 1.0,
    double offsetX = 0.0,
    double offsetY = 0.0,
    int compIdx = 0,
    required _LottieContext ctx,
  }) {
    if (_isSplitVec2(prop)) {
      if (prop['x'] is Map<String, Object?>) {
        _parseScalarProperty(
          prop['x'] as Map<String, Object?>,
          targetKind,
          targetId,
          propX,
          scale: scale,
          offset: offsetX,
          compIdx: compIdx,
          ctx: ctx,
        );
      }
      if (prop['y'] is Map<String, Object?>) {
        _parseScalarProperty(
          prop['y'] as Map<String, Object?>,
          targetKind,
          targetId,
          propY,
          scale: scale,
          offset: offsetY,
          compIdx: compIdx,
          ctx: ctx,
        );
      }
      return;
    }
    if (!_isAnimatedProp(prop) || prop['k'] is! List<Object?>) return;
    final List<Object?> rawKfs = prop['k'] as List<Object?>;
    final List<IrKeyframe> xKfs = <IrKeyframe>[];
    final List<IrKeyframe> yKfs = <IrKeyframe>[];
    for (int i = 0; i < rawKfs.length; i++) {
      final Object? item = rawKfs[i];
      if (item is! Map<String, Object?>) continue;
      final double t = _num(item['t'], 0.0);
      final Object? src = item['s'] ??
          (i > 0 && rawKfs[i - 1] is Map<String, Object?>
              ? (rawKfs[i - 1] as Map<String, Object?>)['e']
              : null);
      if (src == null) continue;
      final (double vx, double vy) = _extractVec2(src, 0, 0);
      final (
        InterpolationMode interpX,
        double x1X,
        double y1X,
        double x2X,
        double y2X
      ) = _parseEasing(item, axis: 0);
      final (
        InterpolationMode interpY,
        double x1Y,
        double y1Y,
        double x2Y,
        double y2Y
      ) = _parseEasing(item, axis: 1);
      xKfs.add(
        IrKeyframe(
          frame: t,
          valueType: KeyframeValueType.scalar,
          interpolation: interpX,
          easingX1: x1X,
          easingY1: y1X,
          easingX2: x2X,
          easingY2: y2X,
          scalarValue: offsetX + vx * scale,
        ),
      );
      yKfs.add(
        IrKeyframe(
          frame: t,
          valueType: KeyframeValueType.scalar,
          interpolation: interpY,
          easingX1: x1Y,
          easingY1: y1Y,
          easingX2: x2Y,
          easingY2: y2Y,
          scalarValue: offsetY + vy * scale,
        ),
      );
    }
    if (xKfs.length > 1) {
      ctx.anim.tracks.add(
        IrTrack(
          targetKind: targetKind,
          compositionIndex: compIdx,
          targetId: targetId,
          property: propX,
          valueType: KeyframeValueType.scalar,
          keyframes: xKfs,
        ),
      );
    }
    if (yKfs.length > 1) {
      ctx.anim.tracks.add(
        IrTrack(
          targetKind: targetKind,
          compositionIndex: compIdx,
          targetId: targetId,
          property: propY,
          valueType: KeyframeValueType.scalar,
          keyframes: yKfs,
        ),
      );
    }
  }

  void _parseColorProperty(
    Map<String, Object?> prop,
    TrackTargetKind targetKind,
    int targetId,
    _LottieContext ctx,
  ) {
    if (!_isAnimatedProp(prop) || prop['k'] is! List<Object?>) return;
    final List<Object?> rawKfs = prop['k'] as List<Object?>;
    final List<IrKeyframe> kfs = <IrKeyframe>[];
    for (int i = 0; i < rawKfs.length; i++) {
      final Object? item = rawKfs[i];
      if (item is! Map<String, Object?>) continue;
      final double t = _num(item['t'], 0.0);
      final Object? src = item['s'] ??
          (i > 0 && rawKfs[i - 1] is Map<String, Object?>
              ? (rawKfs[i - 1] as Map<String, Object?>)['e']
              : null);
      if (src == null) continue;
      final (
        InterpolationMode interp,
        double x1,
        double y1,
        double x2,
        double y2
      ) = _parseEasing(item);
      kfs.add(
        IrKeyframe(
          frame: t,
          valueType: KeyframeValueType.color,
          interpolation: interp,
          easingX1: x1,
          easingY1: y1,
          easingX2: x2,
          easingY2: y2,
          colorValue: _colorFromArray(src, 0xFFFFFFFF),
        ),
      );
    }
    if (kfs.length > 1) {
      // After Effects / Lottie spec (and dotlottie-rs / ThorVG / lottie-web)
      // interpolate color keyframes linearly in sRGB component space using the
      // keyframe's exact temporal easing curve.
      ctx.anim.tracks.add(
        IrTrack(
          targetKind: targetKind,
          targetId: targetId,
          property: AnimatedProperty.color,
          valueType: KeyframeValueType.color,
          keyframes: kfs,
        ),
      );
    }
  }

  bool _hasDistinctPerAxisEasing(Map<String, Object?> prop) {
    if (_isSplitVec2(prop) ||
        !_isAnimatedProp(prop) ||
        prop['k'] is! List<Object?>) {
      return false;
    }
    for (final Object? item in prop['k'] as List<Object?>) {
      if (item is! Map<String, Object?>) continue;
      final (
        InterpolationMode m0,
        double x10,
        double y10,
        double x20,
        double y20
      ) = _parseEasing(item, axis: 0);
      final (
        InterpolationMode m1,
        double x11,
        double y11,
        double x21,
        double y21
      ) = _parseEasing(item, axis: 1);
      if (m0 != m1 ||
          (x10 - x11).abs() > 1e-4 ||
          (y10 - y11).abs() > 1e-4 ||
          (x20 - x21).abs() > 1e-4 ||
          (y20 - y21).abs() > 1e-4) {
        return true;
      }
    }
    return false;
  }

  (InterpolationMode, double, double, double, double) _parseEasing(
    Map<String, Object?> kf, {
    int axis = 0,
  }) {
    if (_int(kf['h'], 0) == 1) {
      return (InterpolationMode.hold, 0.0, 0.0, 1.0, 1.0);
    }
    final Map<String, Object?>? o = kf['o'] as Map<String, Object?>?;
    final Map<String, Object?>? i = kf['i'] as Map<String, Object?>?;
    if (o != null && i != null) {
      final double x1 = _extractAxisNum(o['x'], axis, 0.0).clamp(0.0, 1.0);
      final double y1 = _extractAxisNum(o['y'], axis, 0.0);
      final double x2 = _extractAxisNum(i['x'], axis, 1.0).clamp(0.0, 1.0);
      final double y2 = _extractAxisNum(i['y'], axis, 1.0);
      if ((x1 - y1).abs() > 1e-4 || (x2 - y2).abs() > 1e-4) {
        return (InterpolationMode.cubicBezier, x1, y1, x2, y2);
      }
    }
    return (InterpolationMode.linear, 0.0, 0.0, 1.0, 1.0);
  }

  static CodecBlendMode _mapBlendMode(int bm) => switch (bm) {
        1 => CodecBlendMode.multiply,
        2 => CodecBlendMode.screen,
        3 => CodecBlendMode.overlay,
        4 => CodecBlendMode.darken,
        5 => CodecBlendMode.lighten,
        6 => CodecBlendMode.colorDodge,
        7 => CodecBlendMode.colorBurn,
        8 => CodecBlendMode.hardLight,
        9 => CodecBlendMode.softLight,
        10 => CodecBlendMode.difference,
        11 => CodecBlendMode.exclusion,
        12 => CodecBlendMode.hue,
        13 => CodecBlendMode.saturation,
        14 => CodecBlendMode.color,
        15 => CodecBlendMode.luminosity,
        16 => CodecBlendMode.plus,
        _ => CodecBlendMode.srcOver,
      };

  static Uint8List? _decodeDataUri(String uri) {
    final int idx = uri.indexOf('base64,');
    if (idx < 0) return null;
    try {
      return base64Decode(uri.substring(idx + 7));
    } catch (_) {
      return null;
    }
  }

  static double _num(Object? v, double fallback) =>
      v is num ? v.toDouble() : fallback;

  static int _int(Object? v, int fallback) => v is num ? v.round() : fallback;

  static List<Object?> _list(Object? v) =>
      v is List<Object?> ? v : const <Object?>[];

  static double _extractFirstNum(Object? v, double fallback) {
    if (v is num) return v.toDouble();
    if (v is List<Object?> && v.isNotEmpty) return _num(v.first, fallback);
    return fallback;
  }

  static double _extractAxisNum(Object? v, int axis, double fallback) {
    if (v is num) return v.toDouble();
    if (v is List<Object?> && v.isNotEmpty) {
      final int idx = axis >= 0 && axis < v.length ? axis : 0;
      return _num(v[idx], fallback);
    }
    return fallback;
  }

  static (double, double) _extractVec2(Object? v, double fx, double fy) {
    if (v is List<Object?> && v.length >= 2) {
      return (_num(v[0], fx), _num(v[1], fy));
    }
    return (fx, fy);
  }

  static bool _isSplitVec2(Map<String, Object?> prop) =>
      (prop['s'] == true || prop['s'] == 1) &&
      (prop.containsKey('x') || prop.containsKey('y'));

  static bool _isAnimatedProp(Map<String, Object?> prop) {
    if (_isSplitVec2(prop)) {
      final Object? x = prop['x'];
      final Object? y = prop['y'];
      return (x is Map<String, Object?> && _isAnimatedProp(x)) ||
          (y is Map<String, Object?> && _isAnimatedProp(y));
    }
    if (_int(prop['a'], 0) == 1) return true;
    final Object? k = prop['k'];
    return k is List<Object?> &&
        k.isNotEmpty &&
        k.first is Map<String, Object?>;
  }

  static void _collectPropKnots(Object? prop, Set<double> knots) {
    if (prop is! Map<String, Object?>) return;
    if (_isSplitVec2(prop)) {
      _collectPropKnots(prop['x'], knots);
      _collectPropKnots(prop['y'], knots);
      return;
    }
    if (!_isAnimatedProp(prop) || prop['k'] is! List<Object?>) return;
    for (final Object? item in prop['k'] as List<Object?>) {
      if (item is Map<String, Object?> && item['t'] is num) {
        knots.add((item['t']! as num).toDouble());
      }
    }
  }

  static List<double> _buildSubdividedSampleFrames(
    Set<double> knots, {
    double stepFrames = 3.0,
    int maxSteps = 24,
  }) {
    final List<double> sorted = knots.toList()..sort();
    if (sorted.length < 2) return sorted;
    final List<double> out = <double>[];
    for (int i = 0; i < sorted.length; i++) {
      out.add(sorted[i]);
      if (i + 1 < sorted.length) {
        final double t0 = sorted[i];
        final double t1 = sorted[i + 1];
        final double span = t1 - t0;
        if (span > 1e-4) {
          final int steps = (span / stepFrames).ceil().clamp(2, maxSteps);
          for (int s = 1; s < steps; s++) {
            out.add(t0 + span * (s / steps));
          }
        }
      }
    }
    return out;
  }

  static double _staticScalar(Object? prop, double fallback) {
    if (prop is num) return prop.toDouble();
    if (prop is! Map<String, Object?>) return fallback;
    final Object? k = prop['k'];
    if (_isAnimatedProp(prop) && k is List<Object?> && k.isNotEmpty) {
      final Object? first = k.first;
      if (first is Map<String, Object?>) {
        return _extractFirstNum(first['s'], fallback);
      }
    }
    return _extractFirstNum(k, fallback);
  }

  static (double, double) _staticVec2(Object? prop, double fx, double fy) {
    if (prop is! Map<String, Object?>) return (fx, fy);
    if (_isSplitVec2(prop)) {
      return (_staticScalar(prop['x'], fx), _staticScalar(prop['y'], fy));
    }
    final Object? k = prop['k'];
    if (_isAnimatedProp(prop) && k is List<Object?> && k.isNotEmpty) {
      final Object? first = k.first;
      if (first is Map<String, Object?>) {
        return _extractVec2(first['s'], fx, fy);
      }
    }
    return _extractVec2(k, fx, fy);
  }

  static int _staticColor(Object? prop, int fallback) {
    if (prop is! Map<String, Object?>) return fallback;
    final Object? k = prop['k'];
    if (_isAnimatedProp(prop) && k is List<Object?> && k.isNotEmpty) {
      final Object? first = k.first;
      if (first is Map<String, Object?>) {
        return _colorFromArray(first['s'], fallback);
      }
    }
    return _colorFromArray(k, fallback);
  }

  static int _colorFromArray(Object? raw, int fallback) {
    if (raw is! List<Object?> || raw.length < 3) return fallback;
    double r = _num(raw[0], 0);
    double g = _num(raw[1], 0);
    double b = _num(raw[2], 0);
    double a = raw.length >= 4 ? _num(raw[3], 1.0) : 1.0;
    // Handle both 0..1 and 0..255 legacy Lottie color & alpha ranges
    if (r > 1.0 || g > 1.0 || b > 1.0) {
      r /= 255.0;
      g /= 255.0;
      b /= 255.0;
    }
    if (a > 1.0) {
      a /= 255.0;
    }
    final int ai = (a * 255).round().clamp(0, 255);
    final int ri = (r * 255).round().clamp(0, 255);
    final int gi = (g * 255).round().clamp(0, 255);
    final int bi = (b * 255).round().clamp(0, 255);
    return (ai << 24) | (ri << 16) | (gi << 8) | bi;
  }

  static List<double> _staticFloatList(Object? prop) {
    if (prop is! Map<String, Object?>) return const <double>[];
    final Object? k = prop['k'];
    if (_isAnimatedProp(prop) && k is List<Object?> && k.isNotEmpty) {
      final Object? first = k.first;
      if (first is Map<String, Object?> && first['s'] is List<Object?>) {
        return (first['s'] as List<Object?>)
            .map((Object? e) => _num(e, 0.0))
            .toList();
      }
    }
    if (k is List<Object?>) {
      return k.map((Object? e) => _num(e, 0.0)).toList();
    }
    return const <double>[];
  }

  static double _snapFrame(double v) {
    final double r = v.roundToDouble();
    return (v - r).abs() < 1e-3 ? r : v;
  }
}

final class _LottieGlyph {
  const _LottieGlyph({required this.width, required this.shapes});

  final double width;
  final List<Object?> shapes;
}

final class _LottieContext {
  _LottieContext({required this.doc, required this.anim});

  final IrDocument doc;
  final IrAnimation anim;
  final Map<String, int> precompIndexById = <String, int>{};
  final Map<String, Map<String, Object?>> precompDefById =
      <String, Map<String, Object?>>{};
  final Map<(String, double, double), int> precompIndexByIdAndSize =
      <(String, double, double), int>{};
  final Set<int> precompSizedFromLayer = <int>{};
  final Set<int> precompDefaultUsed = <int>{};
  final Set<String> activePrecompCloneIds = <String>{};
  final Map<int, PathFillRule> fillRuleByPaintId = <int, PathFillRule>{};
  final Map<String, int> imageIdByAssetId = <String, int>{};
  final Map<String, (String family, String style)> fontInfoByName =
      <String, (String, String)>{};
  final Map<(String family, String style, String ch), _LottieGlyph> glyphs =
      <(String, String, String), _LottieGlyph>{};
  final Map<String, _LottieGlyph> glyphsByChar = <String, _LottieGlyph>{};
}
