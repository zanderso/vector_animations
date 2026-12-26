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

part 'lottie_frontend_dotlottie.dart';
part 'lottie_frontend_effects.dart';
part 'lottie_frontend_expressions.dart';
part 'lottie_frontend_layers.dart';
part 'lottie_frontend_paints.dart';
part 'lottie_frontend_properties.dart';
part 'lottie_frontend_repeaters.dart';
part 'lottie_frontend_shapes.dart';
part 'lottie_frontend_state_machine.dart';
part 'lottie_frontend_text.dart';
part 'lottie_frontend_text_animators.dart';
part 'lottie_frontend_themes.dart';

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
    bool includeAudio = true,
  }) {
    final Object? decoded = jsonDecode(jsonSource);
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('Lottie JSON root must be a JSON object.');
    }
    return compileMap(
      decoded,
      sourceFormat: sourceFormat,
      includeAudio: includeAudio,
    );
  }

  /// Compiles a Telegram Animated Sticker (`.tgs` — gzip-compressed Lottie JSON
  /// per the official Telegram TGS specification) into an [IrDocument].
  IrDocument compileTgs(Uint8List tgsBytes, {bool includeAudio = true}) {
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
    return compileJson(text, sourceFormat: 'tgs', includeAudio: includeAudio);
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
    bool includeAudio = true,
  }) {
    return _compileDotLottieArchive(
      zipBytes,
      animationId: animationId,
      themeId: themeId,
      bundleAllAnimations: bundleAllAnimations,
      includeAudio: includeAudio,
    );
  }

  /// Compiles a decoded Lottie JSON map into an [IrDocument].
  IrDocument compileMap(
    Map<String, Object?> root, {
    Map<String, Uint8List>? archiveImages,
    Map<String, Uint8List>? archiveFonts,
    Map<String, Uint8List>? archiveAudio,
    String sourceFormat = 'lottie',
    bool includeAudio = true,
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
      archiveAudio: archiveAudio,
      includeAudio: includeAudio,
    );

    return doc;
  }
}

final class _LottieGlyph {
  const _LottieGlyph({required this.width, required this.shapes});

  final double width;
  final List<Object?> shapes;
}

final class _LottieAudioLayerSpec {
  const _LottieAudioLayerSpec({
    required this.assetId,
    required this.inPoint,
    required this.outPoint,
    required this.startTime,
    required this.volume,
  });

  final int assetId;
  final double inPoint;
  final double outPoint;
  final double startTime;
  final double volume;
}

final class _LottieContext {
  _LottieContext({
    required this.doc,
    required this.anim,
    required this.rootCompIdx,
    required this.mainAnimIdx,
    this.includeAudio = true,
  })  : currentCompIdx = rootCompIdx,
        currentLayerInFrame = anim.inPoint,
        currentLayerOutFrame = anim.outPoint;

  final IrDocument doc;
  final IrAnimation anim;
  final int rootCompIdx;
  final int mainAnimIdx;
  final bool includeAudio;
  int currentCompIdx;
  int currentLayerIndex = 1;
  double currentLayerInFrame;
  double currentLayerOutFrame;
  int expressionSeedCounter = 0;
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
  final Map<String, int> audioIdByAssetId = <String, int>{};
  final Map<int, List<_LottieAudioLayerSpec>> precompAudioByCompIdx =
      <int, List<_LottieAudioLayerSpec>>{};
  final Map<String, (String family, String style)> fontInfoByName =
      <String, (String, String)>{};
  final Map<(String family, String style, String ch), _LottieGlyph> glyphs =
      <(String, String, String), _LottieGlyph>{};
  final Map<String, _LottieGlyph> glyphsByChar = <String, _LottieGlyph>{};
}
