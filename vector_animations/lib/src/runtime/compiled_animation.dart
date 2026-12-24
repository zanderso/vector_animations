// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Decoded runtime representation of a compiled VANIM animation with cached
/// `dart:ui` paths, shaders, images, static subtree `ui.Picture`s, and custom
/// GLSL fragment programs.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show
        FlutterMemoryAllocations,
        kFlutterMemoryAllocationsEnabled,
        visibleForTesting;
import 'package:meta/meta.dart' show internal;
import 'package:vector_animations_codec/vector_animations_codec.dart';

/// Optional callback used to resolve [ShaderKind.customGlsl] shaders into a
/// `dart:ui` [ui.Shader] (for example a configured `ui.FragmentShader`).
typedef CustomShaderResolver = ui.Shader? Function(
  ShaderData shader,
  VectorAnimationData data,
);

/// Holds decoded [VectorAnimationData] alongside pre-built `dart:ui` resources
/// so frame rendering avoids repeated allocations and parsing.
final class CompiledAnimation {
  CompiledAnimation._({
    required this.data,
    required this.staticPaths,
    required this.staticShaders,
    required this.decodedImages,
    required this.childrenByComp,
    required this.rootNodesByComp,
    required this.fontAscentRatioByFamily,
    required this.fontDescentRatioByFamily,
    required this.embeddedFontFamilies,
    required this.variableWghtFontFamilies,
    required Map<String, int> embeddedFontSignatureByFamily,
    this.luminanceMatteProgram,
    this.tintEffectProgram,
    this.customShaderResolver,
  }) : _embeddedFontSignatureByFamily = embeddedFontSignatureByFamily {
    if (kFlutterMemoryAllocationsEnabled) {
      FlutterMemoryAllocations.instance.dispatchObjectCreated(
        library: 'package:vector_animations/vector_animations.dart',
        className: '$CompiledAnimation',
        object: this,
      );
    }
  }

  /// Raw decoded codec model.
  final VectorAnimationData data;

  /// Pre-built `ui.Path` objects indexed by geometry ID (`null` for dynamic or
  /// animated geometries).
  final List<ui.Path?> staticPaths;

  /// Pre-built `ui.Shader` objects indexed by shader ID.
  final List<ui.Shader?> staticShaders;

  /// Decoded raster images indexed by image ID.
  final List<ui.Image?> decodedImages;

  /// Pre-built child adjacency lists per composition: `childrenByComp[ci][nodeId]`.
  final List<List<List<int>>> childrenByComp;

  /// Top-level node IDs (`parentIndex == -1`) per composition.
  final List<List<int>> rootNodesByComp;

  /// Embedded TrueType/OpenType typographic ascent ratio (`ascent / unitsPerEm`)
  /// keyed by font family name (matching HarfBuzz `hb_font_get_h_extents`), used
  /// to align Rive top-origin text (`baselineMode == 1`) without extra lineGap
  /// half-leading added by platform font engines.
  final Map<String, double> fontAscentRatioByFamily;

  /// Embedded TrueType/OpenType typographic descent ratio (`-descent / unitsPerEm`)
  /// keyed by font family name, used for exact Rive multi-line `hug`-height
  /// runtime Flexbox measurement.
  final Map<String, double> fontDescentRatioByFamily;

  /// All registered embedded single-face font family names in this asset.
  final Set<String> embeddedFontFamilies;

  /// Embedded font family names whose TTF/OTF contains an `'fvar'` `'wght'`
  /// variable weight axis (must use `FontWeight.normal` + `FontVariation('wght', w)`
  /// to prevent Skia/CoreText synthetic double-emboldening).
  final Set<String> variableWghtFontFamilies;

  final Map<String, int> _embeddedFontSignatureByFamily;

  /// Returns `true` when [family] is either not an embedded font of this asset
  /// (e.g. a platform font) or its embedded font bytes have already been
  /// registered with `dart:ui` via [fromBytes].
  bool isFontReadyForMeasurement(String? family) {
    if (family == null || family.isEmpty) return true;
    final int? sig = _embeddedFontSignatureByFamily[family];
    if (sig == null) return true;
    return _loadedFontSignatures.contains(sig);
  }

  /// Optional compiled GLSL fragment program for luminance track mattes.
  final ui.FragmentProgram? luminanceMatteProgram;

  /// Optional compiled GLSL fragment program for Lottie two-color tint effect.
  final ui.FragmentProgram? tintEffectProgram;

  /// Optional resolver for [ShaderKind.customGlsl] shader assets.
  final CustomShaderResolver? customShaderResolver;

  /// Cached `ui.Picture` recordings for static subtrees keyed by
  /// `(compIndex << 20) | nodeIndex`.
  final Map<int, ui.Picture> staticSubtreePictures = <int, ui.Picture>{};

  /// Cached pre-blurred `ui.Image` sprites for static-geometry, static-paint,
  /// static-blur leaf shapes under animated transforms, keyed by
  /// `(compIndex << 20) | nodeIndex`.
  final Map<int, ({ui.Image image, ui.Rect dstRect, double rasterScale})>
      cachedBlurredShapes =
      <int, ({ui.Image image, ui.Rect dstRect, double rasterScale})>{};

  ({
    List<List<bool>> canFoldOpacityByComp,
    List<List<bool>> canFoldBlendByComp,
    List<List<bool>> canCacheBlurredShapeByComp,
    List<List<bool>> staticSubtreeEligibleByComp,
  })? _rendererAnalysis;

  /// Returns cached immutable scene-graph analysis tables, computing them once
  /// via [compute] on first access.
  @internal
  ({
    List<List<bool>> canFoldOpacityByComp,
    List<List<bool>> canFoldBlendByComp,
    List<List<bool>> canCacheBlurredShapeByComp,
    List<List<bool>> staticSubtreeEligibleByComp,
  }) getOrComputeRendererAnalysis(
    ({
      List<List<bool>> canFoldOpacityByComp,
      List<List<bool>> canFoldBlendByComp,
      List<List<bool>> canCacheBlurredShapeByComp,
      List<List<bool>> staticSubtreeEligibleByComp,
    })
            Function(CompiledAnimation)
        compute,
  ) =>
      _rendererAnalysis ??= compute(this);

  bool _disposed = false;

  /// Whether [dispose] has been called.
  bool get isDisposed => _disposed;

  /// Logical canvas size of the animation.
  ui.Size get size => ui.Size(data.width, data.height);

  /// Names of all timeline animation clips in this asset.
  List<String> get animationNames => List<String>.generate(
        data.animations.length,
        (int i) => data.stringAt(data.animations[i].nameId) ?? 'Animation $i',
      );

  /// Names of all interactive state machines in this asset.
  List<String> get stateMachineNames => List<String>.generate(
        data.stateMachines.length,
        (int i) =>
            data.stringAt(data.stateMachines[i].nameId) ?? 'StateMachine $i',
      );

  /// Whether this animation declares any embedded or external audio assets.
  bool get hasAudio => data.audioAssets.isNotEmpty;

  /// Embedded or externally-referenced audio assets bundled in this animation.
  List<AudioAssetData> get audioAssets => data.audioAssets;

  /// Timed and event-bound audio playback cues declared by this animation.
  List<AudioCueData> get audioCues => data.audioCues;

  /// Synchronously decodes [bytes] and constructs static `dart:ui` paths and
  /// shaders (without waiting for async image or GLSL shader loads).
  factory CompiledAnimation.fromBytesSync(
    Uint8List bytes, {
    CustomShaderResolver? customShaderResolver,
  }) {
    const VectorAnimationsCodec codec = VectorAnimationsCodec();
    final VectorAnimationData data = codec.decode(bytes);
    return _buildSync(data, customShaderResolver: customShaderResolver);
  }

  static const String _kLuminanceMatteAsset =
      'packages/vector_animations/shaders/luminance_matte.frag';
  static const String _kTintEffectAsset =
      'packages/vector_animations/shaders/tint_effect.frag';

  static final Set<int> _loadedFontSignatures = <int>{};
  static final Map<int,
          ({double? ascent, double? descent, bool isVariableWght})>
      _fontMetricsCacheBySig =
      <int, ({double? ascent, double? descent, bool isVariableWght})>{};
  static final Map<String, Future<ui.FragmentProgram?>> _programFutures =
      <String, Future<ui.FragmentProgram?>>{};

  /// Number of cached parsed embedded font metric entries.
  @visibleForTesting
  static int get debugFontMetricsCacheSize => _fontMetricsCacheBySig.length;

  /// Clears the deduplicated embedded-font registration and font-metrics caches.
  ///
  /// Intended for unit tests that reload identical font bytes across isolated
  /// test runs.
  static void resetLoadedFontRegistry() {
    _loadedFontSignatures.clear();
    _fontMetricsCacheBySig.clear();
  }

  static bool _needsLuminanceMatteProgram(VectorAnimationData data) {
    for (final CompositionData c in data.compositions) {
      for (final NodeData n in c.nodes) {
        if (n.matteMode == MatteMode.luma ||
            n.matteMode == MatteMode.lumaInverted) {
          return true;
        }
      }
    }
    return false;
  }

  static Future<ui.FragmentProgram?> _loadCachedProgram(String assetKey) {
    final Future<ui.FragmentProgram?>? existing = _programFutures[assetKey];
    if (existing != null) return existing;
    late final Future<ui.FragmentProgram?> future;
    future = _tryLoadProgram(assetKey).then((ui.FragmentProgram? prog) {
      if (prog == null && identical(_programFutures[assetKey], future)) {
        _programFutures.remove(assetKey);
      }
      return prog;
    });
    _programFutures[assetKey] = future;
    return future;
  }

  /// Computes a deterministic 64-bit FNV-1a content hash for an embedded font
  /// asset so fonts with matching length/head/mid/tail bytes never collide.
  static int _computeFontSignature(
    String family,
    bool isCompressed,
    Uint8List bytes,
  ) {
    int hash = 0x811c9dc5;
    for (int i = 0; i < family.length; i++) {
      hash ^= family.codeUnitAt(i);
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
    }
    hash ^= isCompressed ? 1 : 0;
    hash = (hash * 0x01000193) & 0x7FFFFFFF;
    hash ^= bytes.length;
    hash = (hash * 0x01000193) & 0x7FFFFFFF;
    for (int i = 0; i < bytes.length; i++) {
      hash ^= bytes[i];
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
    }
    return hash;
  }

  /// Decodes [bytes], decodes any embedded raster images, registers embedded
  /// fonts, and loads bundled custom GLSL fragment programs if required by the
  /// asset.
  static Future<CompiledAnimation> fromBytes(
    Uint8List bytes, {
    CustomShaderResolver? customShaderResolver,
  }) async {
    const VectorAnimationsCodec codec = VectorAnimationsCodec();
    final VectorAnimationData data = codec.decode(bytes);

    final bool needsLuma = _needsLuminanceMatteProgram(data);
    final bool needsTint =
        data.effects.any((EffectData e) => e.kind == EffectKind.tint);

    List<ui.Image?> decodedImages = <ui.Image?>[];
    ui.FragmentProgram? lumaProg;
    ui.FragmentProgram? tintProg;

    // Run embedded font registration, image decoding, and cached bundled GLSL
    // fragment program loads concurrently in one `Future.wait`.
    final List<Future<void>> tasks = <Future<void>>[
      for (final FontAssetData font in data.fonts)
        _registerEmbeddedFont(data, font),
      if (data.images.isNotEmpty)
        Future.wait<ui.Image?>(
          List<Future<ui.Image?>>.generate(
            data.images.length,
            (int i) => _decodeEmbeddedImage(data.images[i]),
          ),
        ).then((List<ui.Image?> imgs) {
          decodedImages = imgs;
        }),
      if (needsLuma)
        _loadCachedProgram(_kLuminanceMatteAsset).then((ui.FragmentProgram? p) {
          lumaProg = p;
        }),
      if (needsTint)
        _loadCachedProgram(_kTintEffectAsset).then((ui.FragmentProgram? p) {
          tintProg = p;
        }),
    ];
    if (tasks.isNotEmpty) {
      await Future.wait<void>(tasks);
    }

    return _buildSync(
      data,
      decodedImages: decodedImages,
      luminanceMatteProgram: lumaProg,
      tintEffectProgram: tintProg,
      customShaderResolver: customShaderResolver,
    );
  }

  static Future<void> _registerEmbeddedFont(
    VectorAnimationData data,
    FontAssetData font,
  ) async {
    final String? family = data.stringAt(font.nameId);
    final Uint8List sigBytes = font.signatureBytes;
    if (family == null || family.isEmpty || sigBytes.isEmpty) return;
    final int sig = _computeFontSignature(
      family,
      font.isCompressed,
      sigBytes,
    );
    if (!_loadedFontSignatures.add(sig)) return;
    try {
      await ui.loadFontFromList(font.bytes, fontFamily: family);
    } catch (_) {
      _loadedFontSignatures.remove(sig);
    }
  }

  static Future<ui.Image?> _decodeEmbeddedImage(ImageAssetData img) async {
    try {
      if (img.format == CodecImageFormat.rgba8888) {
        final Completer<ui.Image> c = Completer<ui.Image>();
        ui.decodeImageFromPixels(
          img.bytes,
          img.width,
          img.height,
          ui.PixelFormat.rgba8888,
          c.complete,
        );
        return await c.future;
      }
      final ui.Codec imgCodec = await ui.instantiateImageCodec(img.bytes);
      final ui.FrameInfo fi = await imgCodec.getNextFrame();
      imgCodec.dispose();
      return fi.image;
    } catch (_) {
      // Keep null on invalid embedded image bytes
      return null;
    }
  }

  static Future<ui.FragmentProgram?> _tryLoadProgram(String assetKey) async {
    try {
      return await ui.FragmentProgram.fromAsset(assetKey);
    } catch (_) {
      return null;
    }
  }

  static Set<int> _collectAnimatedGeometries(VectorAnimationData data) {
    final Set<int> animatedGeoms = <int>{};
    for (final AnimationClipData clip in data.animations) {
      for (final TrackData t in clip.tracks) {
        if (t.targetKind == TrackTargetKind.geometry) {
          animatedGeoms.add(t.targetId);
        }
      }
    }
    for (final GeometrySkinData s in data.skins) {
      animatedGeoms.add(s.geometryId);
    }
    for (final DataBindData db in data.dataBindings) {
      if (db.targetKind == DataBindTargetKind.layoutWidth) {
        animatedGeoms.add(db.targetId);
      }
    }
    for (final LiveFlexNodeData lf in data.liveFlexNodes) {
      if (lf.rectGeometryIndex != kNoResourceId) {
        animatedGeoms.add(lf.rectGeometryIndex);
      }
    }
    return animatedGeoms;
  }

  static ({
    List<List<List<int>>> childrenByComp,
    List<List<int>> rootNodesByComp,
  }) _buildCompositionTrees(VectorAnimationData data) {
    final List<List<List<int>>> childrenByComp = <List<List<int>>>[];
    final List<List<int>> rootNodesByComp = <List<int>>[];
    for (final CompositionData comp in data.compositions) {
      final List<List<int>> children =
          List<List<int>>.generate(comp.nodes.length, (_) => <int>[]);
      final List<int> roots = <int>[];
      for (int i = 0; i < comp.nodes.length; i++) {
        final int p = comp.nodes[i].parentIndex;
        if (p >= 0 && p < comp.nodes.length) {
          children[p].add(i);
        } else {
          roots.add(i);
        }
      }
      childrenByComp.add(children);
      rootNodesByComp.add(roots);
    }
    return (childrenByComp: childrenByComp, rootNodesByComp: rootNodesByComp);
  }

  static ({double? ascent, double? descent, bool isVariableWght})
      _resolveFontMetrics(FontAssetData fa, int? sig) {
    if (sig != null) {
      final ({double? ascent, double? descent, bool isVariableWght})? cached =
          _fontMetricsCacheBySig[sig];
      if (cached != null) return cached;
      final ({double? ascent, double? descent, bool isVariableWght}) parsed =
          _parseTtfFontMetrics(fa.bytes);
      _fontMetricsCacheBySig[sig] = parsed;
      return parsed;
    }
    return (ascent: null, descent: null, isVariableWght: false);
  }

  static _EmbeddedFontMetadata _collectEmbeddedFontMetadata(
    VectorAnimationData data,
  ) {
    final Map<String, double> ascentByFamily = <String, double>{};
    final Map<String, double> descentByFamily = <String, double>{};
    final Set<String> families = <String>{};
    final Set<String> variableWght = <String>{};
    final Map<String, int> signatures = <String, int>{};
    for (final FontAssetData fa in data.fonts) {
      final String? fam = data.stringAt(fa.nameId);
      if (fam == null || fam.isEmpty) continue;
      families.add(fam);
      final Uint8List sigBytes = fa.signatureBytes;
      int? sig;
      if (sigBytes.isNotEmpty) {
        sig = _computeFontSignature(fam, fa.isCompressed, sigBytes);
        signatures[fam] = sig;
      }
      final ({double? ascent, double? descent, bool isVariableWght}) metrics =
          _resolveFontMetrics(fa, sig);
      final double? ascRatio = fa.ascentRatio ?? metrics.ascent;
      if (ascRatio != null && ascRatio > 0.0 && ascRatio < 2.5) {
        ascentByFamily[fam] = ascRatio;
      }
      final double? descRatio = metrics.descent;
      if (descRatio != null && descRatio > 0.0 && descRatio < 2.5) {
        descentByFamily[fam] = descRatio;
      }
      if (fa.isVariableWght ?? metrics.isVariableWght) {
        variableWght.add(fam);
      }
    }
    return _EmbeddedFontMetadata(
      ascentRatioByFamily: ascentByFamily,
      descentRatioByFamily: descentByFamily,
      embeddedFamilies: families,
      variableWghtFamilies: variableWght,
      signatureByFamily: signatures,
    );
  }

  static CompiledAnimation _buildSync(
    VectorAnimationData data, {
    List<ui.Image?>? decodedImages,
    ui.FragmentProgram? luminanceMatteProgram,
    ui.FragmentProgram? tintEffectProgram,
    CustomShaderResolver? customShaderResolver,
  }) {
    final Set<int> animatedGeoms = _collectAnimatedGeometries(data);
    final List<ui.Path?> staticPaths = List<ui.Path?>.generate(
      data.geometries.length,
      (int i) {
        final GeometryData g = data.geometries[i];
        if (animatedGeoms.contains(i) ||
            g.kind == GeometryKind.morphPath ||
            g.kind == GeometryKind.uvMesh) {
          return null;
        }
        return buildPathFromGeometry(g);
      },
    );

    final List<ui.Shader?> staticShaders = List<ui.Shader?>.generate(
      data.shaders.length,
      (int i) => buildShaderFromData(
        data.shaders[i],
        data: data,
        customShaderResolver: customShaderResolver,
      ),
    );

    final List<ui.Image?> resolvedImages =
        decodedImages ?? List<ui.Image?>.filled(data.images.length, null);
    final (
      :List<List<List<int>>> childrenByComp,
      :List<List<int>> rootNodesByComp,
    ) = _buildCompositionTrees(data);
    final _EmbeddedFontMetadata fontMeta = _collectEmbeddedFontMetadata(data);

    return CompiledAnimation._(
      data: data,
      staticPaths: staticPaths,
      staticShaders: staticShaders,
      decodedImages: resolvedImages,
      childrenByComp: childrenByComp,
      rootNodesByComp: rootNodesByComp,
      fontAscentRatioByFamily: fontMeta.ascentRatioByFamily,
      fontDescentRatioByFamily: fontMeta.descentRatioByFamily,
      embeddedFontFamilies: fontMeta.embeddedFamilies,
      variableWghtFontFamilies: fontMeta.variableWghtFamilies,
      embeddedFontSignatureByFamily: fontMeta.signatureByFamily,
      luminanceMatteProgram: luminanceMatteProgram,
      tintEffectProgram: tintEffectProgram,
      customShaderResolver: customShaderResolver,
    );
  }

  static _TtfTables? _parseTtfTables(Uint8List bytes) {
    if (bytes.length < 12) return null;
    final ByteData bd = ByteData.sublistView(bytes);
    final int numTables = bd.getUint16(4);
    if (12 + numTables * 16 > bytes.length) return null;
    int head = -1;
    int hhea = -1;
    int os2 = -1;
    int fvar = -1;
    for (int i = 0; i < numTables; i++) {
      final int rec = 12 + i * 16;
      final int off = bd.getUint32(rec + 8);
      switch (bd.getUint32(rec)) {
        case 0x68656164:
          head = off; // 'head'
        case 0x68686561:
          hhea = off; // 'hhea'
        case 0x4F532F32:
          os2 = off; // 'OS/2'
        case 0x66766172:
          fvar = off; // 'fvar'
      }
    }
    return _TtfTables(bd: bd, head: head, hhea: hhea, os2: os2, fvar: fvar);
  }

  static ({double? ascent, double? descent, bool isVariableWght})
      _parseTtfFontMetrics(Uint8List bytes) {
    final _TtfTables? tables = _parseTtfTables(bytes);
    if (tables == null) {
      return (ascent: null, descent: null, isVariableWght: false);
    }
    final (:double? ascent, :double? descent) =
        _parseTtfVerticalMetricsFromTables(tables, bytes.length);
    return (
      ascent: ascent,
      descent: descent,
      isVariableWght: _hasTtfVariableWghtFromTables(tables, bytes.length),
    );
  }

  static bool _hasTtfVariableWghtFromTables(_TtfTables tables, int byteLength) {
    if (tables.fvar < 0 || tables.fvar + 16 > byteLength) {
      return false;
    }
    final ByteData bd = tables.bd;
    final int axesOffset = bd.getUint16(tables.fvar + 4);
    final int axisCount = bd.getUint16(tables.fvar + 8);
    final int axisSize = bd.getUint16(tables.fvar + 10);
    if (axisSize < 20) return false;
    final int start = tables.fvar + axesOffset;
    for (int i = 0; i < axisCount; i++) {
      final int pos = start + i * axisSize;
      if (pos + 4 > byteLength) break;
      if (bd.getUint32(pos) == 0x77676874) return true;
    }
    return false;
  }

  static ({double? ascent, double? descent}) _parseTtfVerticalMetricsFromTables(
    _TtfTables tables,
    int byteLength,
  ) {
    if (tables.head < 0 || tables.head + 20 > byteLength) {
      return (ascent: null, descent: null);
    }
    final ByteData bd = tables.bd;
    final int upem = bd.getUint16(tables.head + 18);
    if (upem <= 0) return (ascent: null, descent: null);
    final bool useOs2 = tables.os2 >= 0 &&
        tables.os2 + 72 <= byteLength &&
        (bd.getUint16(tables.os2 + 62) & 0x80) != 0;
    final int os2Asc = useOs2 ? bd.getInt16(tables.os2 + 68) : 0;
    final int os2Desc = useOs2 ? bd.getInt16(tables.os2 + 70) : 0;
    double? ascent = os2Asc > 0 ? os2Asc / upem : null;
    double? descent = os2Desc < 0 ? (-os2Desc) / upem : null;
    final int hheaAsc =
        ascent == null && tables.hhea >= 0 && tables.hhea + 6 <= byteLength
            ? bd.getInt16(tables.hhea + 4)
            : 0;
    if (hheaAsc > 0) ascent = hheaAsc / upem;
    final int hheaDesc =
        descent == null && tables.hhea >= 0 && tables.hhea + 8 <= byteLength
            ? bd.getInt16(tables.hhea + 6)
            : 0;
    if (hheaDesc < 0) descent = (-hheaDesc) / upem;
    return (ascent: ascent, descent: descent);
  }

  /// Resolves [ui.FontWeight] and variable `wght` [ui.FontVariation] matching
  /// Rive's embedded/variable font conventions without synthetic double-bolding.
  (ui.FontWeight? weight, List<ui.FontVariation>? variations) resolveFontWeight(
    String? family,
    int rawWeight,
  ) {
    if (family != null && variableWghtFontFamilies.contains(family)) {
      return (
        ui.FontWeight.normal,
        <ui.FontVariation>[ui.FontVariation('wght', rawWeight.toDouble())],
      );
    }
    if (family != null && embeddedFontFamilies.contains(family)) {
      return (null, null);
    }
    final ui.FontWeight w = ui.FontWeight.values[
        ((rawWeight ~/ 100) - 1).clamp(0, ui.FontWeight.values.length - 1)];
    return (
      w,
      rawWeight != 400
          ? <ui.FontVariation>[ui.FontVariation('wght', rawWeight.toDouble())]
          : null,
    );
  }

  /// Applies Rive `line_breaker` whitespace-only wrapping (`-\u2060`) and
  /// centered/right trailing-space preservation (`\u2060`) for `ui.Paragraph`.
  static String prepareRiveText(
    String s, {
    required bool isRive,
    required bool hasBox,
    required int textAlign,
    bool isLastRun = true,
  }) {
    String out = s;
    if (isRive && hasBox) {
      if (out.contains('-')) {
        out = out.replaceAll('-', '-\u2060');
      }
      if (isLastRun &&
          (textAlign == 1 || textAlign == 2) &&
          out.endsWith(' ')) {
        out = '$out\u2060';
      }
    }
    return out;
  }

  ui.ParagraphBuilder _createParagraphBuilder(TextConfigData tc, bool hasBox) {
    final ui.TextAlign align = switch (tc.textAlign) {
      1 => ui.TextAlign.center,
      2 => ui.TextAlign.right,
      _ => ui.TextAlign.left,
    };
    return ui.ParagraphBuilder(
      ui.ParagraphStyle(
        textAlign: hasBox ? align : ui.TextAlign.left,
        fontSize: tc.fontSize,
      ),
    );
  }

  ui.Paragraph? _buildRunsParagraph(
    TextConfigData tc,
    Map<(int, int), String> textRunOverrides,
    int textConfigId,
    double? wrapWidth,
  ) {
    final bool hasBox = wrapWidth != null && wrapWidth > 0.0;
    final ui.ParagraphBuilder pb = _createParagraphBuilder(tc, hasBox);
    final double? runLineHeight =
        tc.lineHeight > 0.0 && (hasBox || tc.baselineMode == 0)
            ? tc.lineHeight
            : null;
    final bool isRive = tc.baselineMode == 1;
    bool hasAnyText = false;
    for (int ri = 0; ri < tc.runs.length; ri++) {
      final TextRunData r = tc.runs[ri];
      final String runText =
          textRunOverrides[(textConfigId, ri)] ?? data.stringAt(r.textId) ?? '';
      if (runText.isEmpty) continue;
      hasAnyText = true;
      final String? rFamily = data.stringAt(
        r.fontFamilyId != kNoResourceId ? r.fontFamilyId : tc.fontFamilyId,
      );
      final (ui.FontWeight? rWeight, List<ui.FontVariation>? rVars) =
          resolveFontWeight(rFamily, r.fontWeight);
      pb
        ..pushStyle(
          ui.TextStyle(
            fontSize: r.fontSize,
            fontFamily: rFamily,
            fontWeight: rWeight,
            fontVariations: rVars,
            fontStyle: r.italic ? ui.FontStyle.italic : ui.FontStyle.normal,
            letterSpacing: r.letterSpacing,
            height: runLineHeight,
          ),
        )
        ..addText(
          prepareRiveText(
            runText,
            isRive: isRive,
            hasBox: hasBox,
            textAlign: tc.textAlign,
            isLastRun: ri == tc.runs.length - 1,
          ),
        )
        ..pop();
    }
    if (!hasAnyText) return null;
    final double layoutWidth = hasBox ? wrapWidth : double.infinity;
    return pb.build()..layout(ui.ParagraphConstraints(width: layoutWidth));
  }

  ui.Paragraph? _buildSingleTextParagraph(
    TextConfigData tc,
    String? overrideText,
    double? wrapWidth,
  ) {
    final String text = overrideText ?? data.stringAt(tc.textId) ?? '';
    if (text.isEmpty) return null;
    final bool hasBox = wrapWidth != null && wrapWidth > 0.0;
    final ui.ParagraphBuilder pb = _createParagraphBuilder(tc, hasBox);
    final String? baseFamily = data.stringAt(tc.fontFamilyId);
    final (ui.FontWeight? w, List<ui.FontVariation>? vars) =
        resolveFontWeight(baseFamily, tc.fontWeight);
    pb
      ..pushStyle(
        ui.TextStyle(
          fontSize: tc.fontSize,
          fontFamily: baseFamily,
          fontWeight: w,
          fontVariations: vars,
          fontStyle: tc.italic ? ui.FontStyle.italic : ui.FontStyle.normal,
          letterSpacing: tc.letterSpacing,
          height: hasBox && tc.lineHeight > 0.0 ? tc.lineHeight : null,
        ),
      )
      ..addText(
        prepareRiveText(
          text,
          isRive: tc.baselineMode == 1,
          hasBox: hasBox,
          textAlign: tc.textAlign,
        ),
      )
      ..pop();
    final double layoutWidth = hasBox ? wrapWidth : double.infinity;
    return pb.build()..layout(ui.ParagraphConstraints(width: layoutWidth));
  }

  double _measureRiveLineHeight(
    TextConfigData tc,
    String? baseFamily,
    List<ui.LineMetrics> metrics,
  ) {
    final int lineCount = math.max(1, metrics.length);
    final double lhPx = tc.lineHeight * tc.fontSize;
    final double? ascR =
        baseFamily != null ? fontAscentRatioByFamily[baseFamily] : null;
    final double? descR =
        baseFamily != null ? fontDescentRatioByFamily[baseFamily] : null;
    if (ascR != null && descR != null && ascR + descR > 1e-6) {
      final double rawAsc = ascR * tc.fontSize;
      final double baseline0 = rawAsc > lhPx ? lhPx : rawAsc;
      return baseline0 +
          (lineCount - 1) * lhPx +
          lhPx * (descR / (ascR + descR));
    }
    if (metrics.isEmpty) return lineCount * lhPx;
    final ui.LineMetrics first = metrics.first;
    final ui.LineMetrics last = metrics.last;
    final double rawSpan = last.unscaledAscent + last.descent;
    final double effDesc =
        rawSpan > 1e-3 ? lhPx * (last.descent / rawSpan) : last.descent;
    final double baseline0 =
        first.unscaledAscent > lhPx ? lhPx : first.unscaledAscent;
    return baseline0 + (lineCount - 1) * lhPx + effDesc;
  }

  double _measureStandardHeight(
    TextConfigData tc,
    List<ui.LineMetrics> metrics,
    double fallbackHeight,
  ) {
    if (metrics.isEmpty) return fallbackHeight;
    final String? baseFamily = data.stringAt(tc.fontFamilyId);
    final ui.LineMetrics first = metrics.first;
    final ui.LineMetrics last = metrics.last;
    final double? ascR =
        baseFamily != null ? fontAscentRatioByFamily[baseFamily] : null;
    final double targetAsc =
        ascR != null ? ascR * tc.fontSize : first.unscaledAscent;
    final double leadOffset =
        tc.baselineMode == 1 ? (first.baseline - targetAsc) : 0.0;
    return math.max(0.0, last.baseline + last.descent - leadOffset);
  }

  /// Measures the live runtime `(width, height, lineCount)` of [tc] with any
  /// active [textRunOverrides] at [wrapWidth] (or unbounded when `null`),
  /// using the same `ui.Paragraph` styling and Rive line-height math as
  /// `AnimationRenderer`.
  ({double width, double height, int lineCount}) measureLiveText(
    TextConfigData tc,
    Map<(int, int), String> textRunOverrides,
    int textConfigId, {
    double? wrapWidth,
  }) {
    final bool hasBox = wrapWidth != null && wrapWidth > 0.0;
    final ui.Paragraph? p = tc.runs.isNotEmpty
        ? _buildRunsParagraph(tc, textRunOverrides, textConfigId, wrapWidth)
        : _buildSingleTextParagraph(
            tc,
            textRunOverrides[(textConfigId, 0)],
            wrapWidth,
          );
    if (p == null) {
      return (width: 0.0, height: 0.0, lineCount: 0);
    }
    try {
      final List<ui.LineMetrics> metrics = p.computeLineMetrics();
      final int lineCount = math.max(1, metrics.length);
      final double measuredW = hasBox ? wrapWidth : p.maxIntrinsicWidth;
      final String? baseFamily = data.stringAt(tc.fontFamilyId);
      final double measuredH = tc.baselineMode == 1 && tc.lineHeight > 0.0
          ? _measureRiveLineHeight(tc, baseFamily, metrics)
          : _measureStandardHeight(tc, metrics, p.height);
      return (width: measuredW, height: measuredH, lineCount: lineCount);
    } finally {
      p.dispose();
    }
  }

  /// Releases GPU resources (`ui.Image` and cached `ui.Picture` instances).
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (kFlutterMemoryAllocationsEnabled) {
      FlutterMemoryAllocations.instance.dispatchObjectDisposed(object: this);
    }
    for (final ui.Picture pic in staticSubtreePictures.values) {
      pic.dispose();
    }
    staticSubtreePictures.clear();
    for (final ({ui.Image image, ui.Rect dstRect, double rasterScale}) entry
        in cachedBlurredShapes.values) {
      entry.image.dispose();
    }
    cachedBlurredShapes.clear();
    for (int i = 0; i < decodedImages.length; i++) {
      decodedImages[i]?.dispose();
      decodedImages[i] = null;
    }
  }
}

final class _TtfTables {
  const _TtfTables({
    required this.bd,
    required this.head,
    required this.hhea,
    required this.os2,
    required this.fvar,
  });

  final ByteData bd;
  final int head;
  final int hhea;
  final int os2;
  final int fvar;
}

final class _EmbeddedFontMetadata {
  const _EmbeddedFontMetadata({
    required this.ascentRatioByFamily,
    required this.descentRatioByFamily,
    required this.embeddedFamilies,
    required this.variableWghtFamilies,
    required this.signatureByFamily,
  });

  final Map<String, double> ascentRatioByFamily;
  final Map<String, double> descentRatioByFamily;
  final Set<String> embeddedFamilies;
  final Set<String> variableWghtFamilies;
  final Map<String, int> signatureByFamily;
}

final class _PolystarSpec {
  const _PolystarSpec({
    required this.isStar,
    required this.pts,
    required this.cx,
    required this.cy,
    required this.outerR,
    required this.innerR,
    required this.outerRound,
    required this.innerRound,
    required this.rot,
    required this.total,
    required this.step,
  });

  final bool isStar;
  final int pts;
  final double cx;
  final double cy;
  final double outerR;
  final double innerR;
  final double outerRound;
  final double innerRound;
  final double rot;
  final int total;
  final double step;
}

/// Builds a `dart:ui` [ui.Path] from a [GeometryData] entry, optionally using
/// dynamic [overrideCoords] (morph path) or [overrideParams] (animated
/// parametric shape).
ui.Path buildPathFromGeometry(
  GeometryData geom, {
  Float32List? overrideCoords,
  Float32List? overrideParams,
  ui.Path? targetPath,
}) {
  final ui.Path path = targetPath != null ? (targetPath..reset()) : ui.Path();
  path.fillType = geom.fillRule == PathFillRule.evenOdd
      ? ui.PathFillType.evenOdd
      : ui.PathFillType.nonZero;

  switch (geom.kind) {
    case GeometryKind.staticPath:
    case GeometryKind.morphPath:
      final Uint8List? verbs = geom.verbs;
      final Float32List? coords = overrideCoords ?? geom.coordinates;
      if (verbs != null && coords != null) {
        _addVerbsToPath(path, verbs, coords);
      }
    case GeometryKind.rect:
      _addRectToPath(path, overrideParams ?? geom.params);
    case GeometryKind.ellipse:
      final Float32List? p = overrideParams ?? geom.params;
      if (p == null || p.length < 4) return path;
      final double cx = p[0], cy = p[1], rx = p[2], ry = p[3];
      // Start at 12 o'clock going clockwise (matching Lottie, Rive, and
      // vector_graphics so TrimPath and stroke dashes align identically).
      const double k = 0.5522847498307936;
      final double mx = rx * k;
      final double my = ry * k;
      path
        ..moveTo(cx, cy - ry)
        ..cubicTo(cx + mx, cy - ry, cx + rx, cy - my, cx + rx, cy)
        ..cubicTo(cx + rx, cy + my, cx + mx, cy + ry, cx, cy + ry)
        ..cubicTo(cx - mx, cy + ry, cx - rx, cy + my, cx - rx, cy)
        ..cubicTo(cx - rx, cy - my, cx - mx, cy - ry, cx, cy - ry)
        ..close();
    case GeometryKind.polystar:
      _addPolystarToPath(path, overrideParams ?? geom.params);
    case GeometryKind.uvMesh:
      // UV triangle meshes are rendered via `Canvas.drawVertices`, not `ui.Path`.
      break;
  }
  return path;
}

void _addVerbsToPath(ui.Path path, Uint8List verbs, Float32List coords) {
  int ci = 0;
  for (int i = 0; i < verbs.length; i++) {
    switch (verbs[i]) {
      case PathVerb.moveTo:
        if (ci + 2 <= coords.length) {
          path.moveTo(coords[ci], coords[ci + 1]);
        }
        ci += 2;
      case PathVerb.lineTo:
        if (ci + 2 <= coords.length) {
          path.lineTo(coords[ci], coords[ci + 1]);
        }
        ci += 2;
      case PathVerb.quadTo:
        if (ci + 4 <= coords.length) {
          path.quadraticBezierTo(
            coords[ci],
            coords[ci + 1],
            coords[ci + 2],
            coords[ci + 3],
          );
        }
        ci += 4;
      case PathVerb.cubicTo:
        if (ci + 6 <= coords.length) {
          path.cubicTo(
            coords[ci],
            coords[ci + 1],
            coords[ci + 2],
            coords[ci + 3],
            coords[ci + 4],
            coords[ci + 5],
          );
        }
        ci += 6;
      case PathVerb.close:
        path.close();
    }
  }
}

void _addRectToPath(ui.Path path, Float32List? p) {
  if (p == null || p.length < 4) return;
  final double x = p[0], y = p[1], w = p[2], h = p[3];
  final double rx = p.length > 4 ? p[4] : 0.0;
  final double ry = p.length > 5 ? p[5] : rx;
  if (rx > 0.0 || ry > 0.0) {
    path.addRRect(
      ui.RRect.fromRectXY(ui.Rect.fromLTWH(x, y, w, h), rx, ry),
    );
  } else {
    path.addRect(ui.Rect.fromLTWH(x, y, w, h));
  }
}

void _addPolystarToPath(ui.Path path, Float32List? p) {
  if (p == null || p.length < 6) return;
  final bool isStar = p[0] >= 0.5;
  final int pts = math.max(3, p[1].round());
  final double outerRound = p.length > 6 ? p[6] : 0.0;
  final double innerRound = p.length > 7 ? p[7] : 0.0;
  final double rot = p.length > 8 ? p[8] : 0.0;
  final int total = isStar ? pts * 2 : pts;
  final _PolystarSpec spec = _PolystarSpec(
    isStar: isStar,
    pts: pts,
    cx: p[2],
    cy: p[3],
    outerR: p[4],
    innerR: p[5],
    outerRound: outerRound,
    innerRound: innerRound,
    rot: rot,
    total: total,
    step: (2 * math.pi) / total,
  );
  final bool hasRound =
      outerRound.abs() > 1e-4 || (isStar && innerRound.abs() > 1e-4);
  if (hasRound) {
    _addRoundedPolystar(path, spec);
  } else {
    _addSharpPolystar(path, spec);
  }
  path.close();
}

void _addSharpPolystar(ui.Path path, _PolystarSpec s) {
  for (int i = 0; i < s.total; i++) {
    final double a = s.rot - math.pi / 2 + i * s.step;
    final double r = (s.isStar && i.isOdd) ? s.innerR : s.outerR;
    final double vx = s.cx + math.cos(a) * r;
    final double vy = s.cy + math.sin(a) * r;
    if (i == 0) {
      path.moveTo(vx, vy);
    } else {
      path.lineTo(vx, vy);
    }
  }
}

void _addRoundedPolystar(ui.Path path, _PolystarSpec s) {
  final List<(double x, double y, double tx, double ty)> verts =
      <(double, double, double, double)>[];
  for (int i = 0; i < s.total; i++) {
    final double a = s.rot - math.pi / 2 + i * s.step;
    final bool isInner = s.isStar && i.isOdd;
    final double r = isInner ? s.innerR : s.outerR;
    final double round = isInner ? s.innerRound : s.outerRound;
    final double vx = s.cx + math.cos(a) * r;
    final double vy = s.cy + math.sin(a) * r;
    final double tLen = (math.pi * r / s.pts) * (round / 100.0) * 0.5;
    verts.add((vx, vy, -math.sin(a) * tLen, math.cos(a) * tLen));
  }
  path.moveTo(verts.first.$1, verts.first.$2);
  for (int i = 0; i < s.total; i++) {
    final (double x0, double y0, double tx0, double ty0) = verts[i];
    final (double x1, double y1, double tx1, double ty1) =
        verts[(i + 1) % s.total];
    path.cubicTo(x0 + tx0, y0 + ty0, x1 - tx1, y1 - ty1, x1, y1);
  }
}

/// Builds a `dart:ui` [ui.Shader] from a [ShaderData] entry.
ui.Shader? buildShaderFromData(
  ShaderData shader, {
  VectorAnimationData? data,
  CustomShaderResolver? customShaderResolver,
}) {
  if (shader.kind == ShaderKind.customGlsl) {
    if (customShaderResolver != null && data != null) {
      return customShaderResolver(shader, data);
    }
    return null;
  }
  final Uint32List? rawColors = shader.colors;
  if (rawColors == null || rawColors.length < 2) {
    return null;
  }
  final List<ui.Color> colors = List<ui.Color>.generate(
    rawColors.length,
    (int i) => ui.Color(rawColors[i]),
  );
  final List<double>? stops =
      shader.stops != null && shader.stops!.length == colors.length
          ? shader.stops!.toList()
          : null;
  final ui.TileMode tileMode = switch (shader.tileMode) {
    CodecTileMode.clamp => ui.TileMode.clamp,
    CodecTileMode.repeated => ui.TileMode.repeated,
    CodecTileMode.mirror => ui.TileMode.mirror,
    CodecTileMode.decal => ui.TileMode.decal,
  };
  Float64List? mat4;
  if (shader.transform != null && shader.transform!.length == 6) {
    final Float32List m = shader.transform!;
    mat4 = Float64List.fromList(<double>[
      m[0],
      m[1],
      0,
      0,
      m[2],
      m[3],
      0,
      0,
      0,
      0,
      1,
      0,
      m[4],
      m[5],
      0,
      1,
    ]);
  }

  switch (shader.kind) {
    case ShaderKind.linearGradient:
      return ui.Gradient.linear(
        ui.Offset(shader.startX, shader.startY),
        ui.Offset(shader.endX, shader.endY),
        colors,
        stops,
        tileMode,
        mat4,
      );
    case ShaderKind.radialGradient:
      return ui.Gradient.radial(
        ui.Offset(shader.startX, shader.startY),
        math.max(0.001, shader.radius),
        colors,
        stops,
        tileMode,
        mat4,
        shader.focalX != null && shader.focalY != null
            ? ui.Offset(shader.focalX!, shader.focalY!)
            : null,
        shader.focalRadius,
      );
    case ShaderKind.sweepGradient:
      return ui.Gradient.sweep(
        ui.Offset(shader.startX, shader.startY),
        colors,
        stops,
        tileMode,
        shader.endX,
        shader.endY,
        mat4,
      );
    case ShaderKind.customGlsl:
      return null;
  }
}
