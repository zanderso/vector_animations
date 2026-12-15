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
    show FlutterMemoryAllocations, kFlutterMemoryAllocationsEnabled;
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

  static final Set<int> _loadedFontSignatures = <int>{};

  /// Clears the deduplicated embedded-font registration set.
  ///
  /// Intended for unit tests that reload identical font bytes across isolated
  /// test runs.
  static void resetLoadedFontRegistry() {
    _loadedFontSignatures.clear();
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

    // Register embedded TrueType/OpenType fonts concurrently (deduplicated
    // before lazy decompression via `signatureBytes` so already-registered
    // fonts pay zero zlib inflation cost).
    if (data.fonts.isNotEmpty) {
      await Future.wait<void>(
        List<Future<void>>.generate(data.fonts.length, (int i) async {
          final FontAssetData font = data.fonts[i];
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
        }),
      );
    }

    // Decode embedded images concurrently
    final List<ui.Image?> decodedImages =
        List<ui.Image?>.filled(data.images.length, null);
    if (data.images.isNotEmpty) {
      await Future.wait<void>(
        List<Future<void>>.generate(data.images.length, (int i) async {
          final ImageAssetData img = data.images[i];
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
              decodedImages[i] = await c.future;
            } else {
              final ui.Codec imgCodec =
                  await ui.instantiateImageCodec(img.bytes);
              final ui.FrameInfo fi = await imgCodec.getNextFrame();
              decodedImages[i] = fi.image;
              imgCodec.dispose();
            }
          } catch (_) {
            // Keep null on invalid embedded image bytes
          }
        }),
      );
    }

    // Load custom GLSL fragment shaders only when the asset uses them
    ui.FragmentProgram? lumaProg;
    ui.FragmentProgram? tintProg;
    final bool needsLuma = data.compositions.any(
      (CompositionData c) => c.nodes.any(
        (NodeData n) =>
            n.matteMode == MatteMode.luma ||
            n.matteMode == MatteMode.lumaInverted,
      ),
    );
    final bool needsTint =
        data.effects.any((EffectData e) => e.kind == EffectKind.tint);

    if (needsLuma) {
      lumaProg = await _tryLoadProgram(
        'packages/vector_animations/shaders/luminance_matte.frag',
      );
    }
    if (needsTint) {
      tintProg = await _tryLoadProgram(
        'packages/vector_animations/shaders/tint_effect.frag',
      );
    }

    return _buildSync(
      data,
      decodedImages: decodedImages,
      luminanceMatteProgram: lumaProg,
      tintEffectProgram: tintProg,
      customShaderResolver: customShaderResolver,
    );
  }

  static Future<ui.FragmentProgram?> _tryLoadProgram(String assetKey) async {
    try {
      return await ui.FragmentProgram.fromAsset(assetKey);
    } catch (_) {
      return null;
    }
  }

  static CompiledAnimation _buildSync(
    VectorAnimationData data, {
    List<ui.Image?>? decodedImages,
    ui.FragmentProgram? luminanceMatteProgram,
    ui.FragmentProgram? tintEffectProgram,
    CustomShaderResolver? customShaderResolver,
  }) {
    // Identify animated geometries so static geometries are cached once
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

    // Precompute tree adjacency lists for O(N) zero-allocation traversal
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

    final Map<String, double> fontAscentRatioByFamily = <String, double>{};
    final Map<String, double> fontDescentRatioByFamily = <String, double>{};
    final Set<String> embeddedFontFamilies = <String>{};
    final Set<String> variableWghtFontFamilies = <String>{};
    final Map<String, int> embeddedFontSignatureByFamily = <String, int>{};
    for (final FontAssetData fa in data.fonts) {
      final String? fam = data.stringAt(fa.nameId);
      if (fam == null || fam.isEmpty) continue;
      embeddedFontFamilies.add(fam);
      final Uint8List sigBytes = fa.signatureBytes;
      if (sigBytes.isNotEmpty) {
        embeddedFontSignatureByFamily[fam] = _computeFontSignature(
          fam,
          fa.isCompressed,
          sigBytes,
        );
      }
      final double? ratio = fa.ascentRatio ?? _parseTtfAscentRatio(fa.bytes);
      if (ratio != null && ratio > 0.0 && ratio < 2.5) {
        fontAscentRatioByFamily[fam] = ratio;
      }
      final double? descRatio = _parseTtfDescentRatio(fa.bytes);
      if (descRatio != null && descRatio > 0.0 && descRatio < 2.5) {
        fontDescentRatioByFamily[fam] = descRatio;
      }
      final bool isVar = fa.isVariableWght ?? _hasTtfVariableWght(fa.bytes);
      if (isVar) {
        variableWghtFontFamilies.add(fam);
      }
    }

    return CompiledAnimation._(
      data: data,
      staticPaths: staticPaths,
      staticShaders: staticShaders,
      decodedImages: resolvedImages,
      childrenByComp: childrenByComp,
      rootNodesByComp: rootNodesByComp,
      fontAscentRatioByFamily: fontAscentRatioByFamily,
      fontDescentRatioByFamily: fontDescentRatioByFamily,
      embeddedFontFamilies: embeddedFontFamilies,
      variableWghtFontFamilies: variableWghtFontFamilies,
      embeddedFontSignatureByFamily: embeddedFontSignatureByFamily,
      luminanceMatteProgram: luminanceMatteProgram,
      tintEffectProgram: tintEffectProgram,
      customShaderResolver: customShaderResolver,
    );
  }

  static bool _hasTtfVariableWght(Uint8List bytes) {
    if (bytes.length < 12) return false;
    final ByteData bd = ByteData.sublistView(bytes);
    final int numTables = bd.getUint16(4);
    if (12 + numTables * 16 > bytes.length) return false;
    int fvarOff = -1;
    for (int i = 0; i < numTables; i++) {
      final int rec = 12 + i * 16;
      if (bd.getUint32(rec) == 0x66766172) {
        fvarOff = bd.getUint32(rec + 8);
        break;
      }
    }
    if (fvarOff < 0 || fvarOff + 16 > bytes.length) return false;
    final int axesOffset = bd.getUint16(fvarOff + 4);
    final int axisCount = bd.getUint16(fvarOff + 8);
    final int axisSize = bd.getUint16(fvarOff + 10);
    if (axisSize < 20) return false;
    final int start = fvarOff + axesOffset;
    for (int i = 0; i < axisCount; i++) {
      final int pos = start + i * axisSize;
      if (pos + 4 > bytes.length) break;
      if (bd.getUint32(pos) == 0x77676874) return true;
    }
    return false;
  }

  static double? _parseTtfAscentRatio(Uint8List bytes) {
    if (bytes.length < 12) return null;
    final ByteData bd = ByteData.sublistView(bytes);
    final int numTables = bd.getUint16(4);
    if (12 + numTables * 16 > bytes.length) return null;
    int headOff = -1;
    int hheaOff = -1;
    int os2Off = -1;
    for (int i = 0; i < numTables; i++) {
      final int rec = 12 + i * 16;
      final int tag = bd.getUint32(rec);
      final int off = bd.getUint32(rec + 8);
      if (tag == 0x68656164) {
        headOff = off; // 'head'
      } else if (tag == 0x68686561) {
        hheaOff = off; // 'hhea'
      } else if (tag == 0x4F532F32) {
        os2Off = off; // 'OS/2'
      }
    }
    if (headOff < 0 || headOff + 20 > bytes.length) return null;
    final int upem = bd.getUint16(headOff + 18);
    if (upem <= 0) return null;
    if (os2Off >= 0 && os2Off + 72 <= bytes.length) {
      final int fsSelection = bd.getUint16(os2Off + 62);
      if ((fsSelection & 0x80) != 0) {
        final int typoAsc = bd.getInt16(os2Off + 68);
        if (typoAsc > 0) return typoAsc / upem;
      }
    }
    if (hheaOff >= 0 && hheaOff + 6 <= bytes.length) {
      final int hheaAsc = bd.getInt16(hheaOff + 4);
      if (hheaAsc > 0) return hheaAsc / upem;
    }
    return null;
  }

  static double? _parseTtfDescentRatio(Uint8List bytes) {
    if (bytes.length < 12) return null;
    final ByteData bd = ByteData.sublistView(bytes);
    final int numTables = bd.getUint16(4);
    if (12 + numTables * 16 > bytes.length) return null;
    int headOff = -1;
    int hheaOff = -1;
    int os2Off = -1;
    for (int i = 0; i < numTables; i++) {
      final int rec = 12 + i * 16;
      final int tag = bd.getUint32(rec);
      final int off = bd.getUint32(rec + 8);
      if (tag == 0x68656164) {
        headOff = off;
      } else if (tag == 0x68686561) {
        hheaOff = off;
      } else if (tag == 0x4F532F32) {
        os2Off = off;
      }
    }
    if (headOff < 0 || headOff + 20 > bytes.length) return null;
    final int upem = bd.getUint16(headOff + 18);
    if (upem <= 0) return null;
    if (os2Off >= 0 && os2Off + 72 <= bytes.length) {
      final int fsSelection = bd.getUint16(os2Off + 62);
      if ((fsSelection & 0x80) != 0) {
        final int typoDesc = bd.getInt16(os2Off + 70);
        if (typoDesc < 0) return (-typoDesc) / upem;
      }
    }
    if (hheaOff >= 0 && hheaOff + 8 <= bytes.length) {
      final int hheaDesc = bd.getInt16(hheaOff + 6);
      if (hheaDesc < 0) return (-hheaDesc) / upem;
    }
    return null;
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
    final double layoutWidth = hasBox ? wrapWidth : double.infinity;
    final ui.TextAlign align = switch (tc.textAlign) {
      1 => ui.TextAlign.center,
      2 => ui.TextAlign.right,
      _ => ui.TextAlign.left,
    };
    final ui.ParagraphBuilder pb = ui.ParagraphBuilder(
      ui.ParagraphStyle(
        textAlign: hasBox ? align : ui.TextAlign.left,
        fontSize: tc.fontSize,
      ),
    );
    final String? baseFamily = data.stringAt(tc.fontFamilyId);
    bool hasAnyText = false;
    if (tc.runs.isNotEmpty) {
      for (int ri = 0; ri < tc.runs.length; ri++) {
        final TextRunData r = tc.runs[ri];
        final String runText = textRunOverrides[(textConfigId, ri)] ??
            data.stringAt(r.textId) ??
            '';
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
              height: tc.lineHeight > 0.0 && (hasBox || tc.baselineMode == 0)
                  ? tc.lineHeight
                  : null,
            ),
          )
          ..addText(
            prepareRiveText(
              runText,
              isRive: tc.baselineMode == 1,
              hasBox: hasBox,
              textAlign: tc.textAlign,
              isLastRun: ri == tc.runs.length - 1,
            ),
          )
          ..pop();
      }
    } else {
      final String text =
          textRunOverrides[(textConfigId, 0)] ?? data.stringAt(tc.textId) ?? '';
      if (text.isNotEmpty) {
        hasAnyText = true;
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
      }
    }
    if (!hasAnyText) {
      return (width: 0.0, height: 0.0, lineCount: 0);
    }
    final ui.Paragraph p = pb.build()
      ..layout(ui.ParagraphConstraints(width: layoutWidth));
    try {
      final List<ui.LineMetrics> metrics = p.computeLineMetrics();
      final int lineCount = math.max(1, metrics.length);
      final double measuredW = hasBox ? wrapWidth : p.maxIntrinsicWidth;
      double measuredH;
      if (tc.baselineMode == 1 && tc.lineHeight > 0.0) {
        final double lhPx = tc.lineHeight * tc.fontSize;
        final double? ascR =
            baseFamily != null ? fontAscentRatioByFamily[baseFamily] : null;
        final double? descR =
            baseFamily != null ? fontDescentRatioByFamily[baseFamily] : null;
        if (ascR != null && descR != null && ascR + descR > 1e-6) {
          final double rawAsc = ascR * tc.fontSize;
          final double baseline0 = rawAsc > lhPx ? lhPx : rawAsc;
          measuredH = baseline0 +
              (lineCount - 1) * lhPx +
              lhPx * (descR / (ascR + descR));
        } else if (metrics.isNotEmpty) {
          final ui.LineMetrics first = metrics.first;
          final ui.LineMetrics last = metrics.last;
          final double rawSpan = last.unscaledAscent + last.descent;
          final double effDesc =
              rawSpan > 1e-3 ? lhPx * (last.descent / rawSpan) : last.descent;
          final double baseline0 =
              first.unscaledAscent > lhPx ? lhPx : first.unscaledAscent;
          measuredH = baseline0 + (lineCount - 1) * lhPx + effDesc;
        } else {
          measuredH = lineCount * lhPx;
        }
      } else if (metrics.isNotEmpty) {
        final ui.LineMetrics first = metrics.first;
        final ui.LineMetrics last = metrics.last;
        final double? ascR =
            baseFamily != null ? fontAscentRatioByFamily[baseFamily] : null;
        final double targetAsc =
            ascR != null ? ascR * tc.fontSize : first.unscaledAscent;
        final double leadOffset =
            tc.baselineMode == 1 ? (first.baseline - targetAsc) : 0.0;
        measuredH = math.max(0.0, last.baseline + last.descent - leadOffset);
      } else {
        measuredH = p.height;
      }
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
      if (verbs == null || coords == null) return path;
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
    case GeometryKind.rect:
      final Float32List? p = overrideParams ?? geom.params;
      if (p == null || p.length < 4) return path;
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
      final Float32List? p = overrideParams ?? geom.params;
      if (p == null || p.length < 6) return path;
      final bool isStar = p[0] >= 0.5;
      final int pts = math.max(3, p[1].round());
      final double cx = p[2], cy = p[3];
      final double outerR = p[4], innerR = p[5];
      final double outerRound = p.length > 6 ? p[6] : 0.0;
      final double innerRound = p.length > 7 ? p[7] : 0.0;
      final double rot = p.length > 8 ? p[8] : 0.0;
      final bool hasRound =
          outerRound.abs() > 1e-4 || (isStar && innerRound.abs() > 1e-4);
      final int total = isStar ? pts * 2 : pts;
      final double step = (2 * math.pi) / total;
      if (!hasRound) {
        for (int i = 0; i < total; i++) {
          final double a = rot - math.pi / 2 + i * step;
          final double r = (isStar && i.isOdd) ? innerR : outerR;
          final double vx = cx + math.cos(a) * r;
          final double vy = cy + math.sin(a) * r;
          if (i == 0) {
            path.moveTo(vx, vy);
          } else {
            path.lineTo(vx, vy);
          }
        }
      } else {
        final List<(double x, double y, double tx, double ty)> verts =
            <(double, double, double, double)>[];
        for (int i = 0; i < total; i++) {
          final double a = rot - math.pi / 2 + i * step;
          final bool isInner = isStar && i.isOdd;
          final double r = isInner ? innerR : outerR;
          final double round = isInner ? innerRound : outerRound;
          final double vx = cx + math.cos(a) * r;
          final double vy = cy + math.sin(a) * r;
          final double tLen = (math.pi * r / pts) * (round / 100.0) * 0.5;
          verts.add((vx, vy, -math.sin(a) * tLen, math.cos(a) * tLen));
        }
        path.moveTo(verts.first.$1, verts.first.$2);
        for (int i = 0; i < total; i++) {
          final (double x0, double y0, double tx0, double ty0) = verts[i];
          final (double x1, double y1, double tx1, double ty1) =
              verts[(i + 1) % total];
          path.cubicTo(
            x0 + tx0,
            y0 + ty0,
            x1 - tx1,
            y1 - ty1,
            x1,
            y1,
          );
        }
      }
      path.close();
    case GeometryKind.uvMesh:
      // UV triangle meshes are rendered via `Canvas.drawVertices`, not `ui.Path`.
      break;
  }
  return path;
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
