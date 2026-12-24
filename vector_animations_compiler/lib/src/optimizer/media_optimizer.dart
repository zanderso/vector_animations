// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Embedded media asset optimizer for VANIM and Flutter GPU outputs.
///
/// Optimizes embedded raster images, audio clips, and TrueType/OpenType fonts
/// for smaller binary size and faster runtime loading using off-the-shelf
/// pure-Dart packages (`package:image`, `package:wav`,
/// `package:glint_audio_pure`) with external CLI fallbacks (`cwebp`/`magick`,
/// `ffmpeg`, `hb-subset`/`pyftsubset`) when available on `PATH`.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:glint_audio_pure/glint_audio_pure.dart';
import 'package:image/image.dart' as img;
import 'package:meta/meta.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';
import 'package:wav/wav.dart';

import '../ir/ir.dart';
import 'optimization_config.dart';

/// Executable names used by [MediaOptimizer] when falling back to external CLI
/// tools.
final class MediaOptimizerTools {
  /// Creates a [MediaOptimizerTools] descriptor.
  const MediaOptimizerTools({
    this.cwebpExecutable = 'cwebp',
    this.magickExecutable = 'magick',
    this.ffmpegExecutable = 'ffmpeg',
    this.hbSubsetExecutable = 'hb-subset',
    this.pyftsubsetExecutable = 'pyftsubset',
  });

  /// `cwebp` executable name or path.
  final String cwebpExecutable;

  /// ImageMagick `magick` executable name or path.
  final String magickExecutable;

  /// `ffmpeg` executable name or path.
  final String ffmpegExecutable;

  /// HarfBuzz `hb-subset` executable name or path.
  final String hbSubsetExecutable;

  /// FontTools `pyftsubset` executable name or path.
  final String pyftsubsetExecutable;
}

/// Optimizes embedded raster images, audio clips, and fonts in an [IrDocument]
/// in place, replacing payloads only when the optimized output is strictly
/// smaller than the original (or when explicit image downscaling reduces
/// dimensions).
abstract final class MediaOptimizer {
  /// Clears the cached external CLI executable availability map (for testing).
  @visibleForTesting
  static void resetToolAvailabilityCache() {
    _cliToolAvailability.clear();
  }

  /// Runs all enabled media optimizations configured by [config] on [doc].
  static void optimizeDocument(
    IrDocument doc,
    OptimizationConfig config, {
    bool includeAudio = true,
    bool includeFonts = true,
    List<String>? warnings,
    MediaOptimizerTools tools = const MediaOptimizerTools(),
  }) {
    if (config.embeddedImageFormat != EmbeddedImageFormat.original ||
        config.maxEmbeddedImageDimension != null ||
        config.maxEmbeddedImageScale != null) {
      optimizeImages(
        doc,
        format: config.embeddedImageFormat,
        quality: config.embeddedImageQuality,
        maxDimension: config.maxEmbeddedImageDimension,
        maxScale: config.maxEmbeddedImageScale,
        warnings: warnings,
        tools: tools,
      );
    }
    if (includeAudio &&
        config.embeddedAudioFormat != EmbeddedAudioFormat.original) {
      optimizeAudio(
        doc,
        format: config.embeddedAudioFormat,
        bitrateKbps: config.embeddedAudioBitrateKbps,
        warnings: warnings,
        tools: tools,
      );
    }
    if (includeFonts && config.enableFontSubsetting) {
      optimizeFonts(
        doc,
        fontSubsetCharset: config.fontSubsetCharset,
        warnings: warnings,
        tools: tools,
      );
    }
  }

  /// Optimizes embedded raster images in [doc] according to [format],
  /// [quality], and optional downscaling bounds [maxDimension] / [maxScale].
  static void optimizeImages(
    IrDocument doc, {
    required EmbeddedImageFormat format,
    required int quality,
    int? maxDimension,
    double? maxScale,
    List<String>? warnings,
    MediaOptimizerTools tools = const MediaOptimizerTools(),
  }) {
    final bool hasResizeCap = maxDimension != null || maxScale != null;
    if (doc.images.isEmpty ||
        (format == EmbeddedImageFormat.original && !hasResizeCap)) {
      return;
    }
    final int clampedQuality = quality.clamp(0, 100);
    final Map<int, (double, double)>? renderedBounds =
        maxScale != null ? _computeMaxRenderedImageBounds(doc) : null;
    final _ImageOptState state = _ImageOptState(
      format: format,
      quality: clampedQuality,
      maxDimension: maxDimension,
      maxScale: maxScale,
      renderedBounds: renderedBounds,
      tools: tools,
      warnings: warnings,
    );
    try {
      for (int i = 0; i < doc.images.length; i++) {
        final IrImageAsset? replacement =
            _optimizeSingleImage(doc, doc.images[i], i, state);
        if (replacement != null) {
          doc.images[i] = replacement;
        }
        if (state.abortAll) return;
      }
    } finally {
      state.cleanup();
    }
  }

  /// Optimizes embedded audio assets in [doc] according to [format] and
  /// [bitrateKbps].
  static void optimizeAudio(
    IrDocument doc, {
    required EmbeddedAudioFormat format,
    required int bitrateKbps,
    List<String>? warnings,
    MediaOptimizerTools tools = const MediaOptimizerTools(),
  }) {
    if (doc.audioAssets.isEmpty || format == EmbeddedAudioFormat.original) {
      return;
    }
    final int clampedBitrate = bitrateKbps.clamp(32, 320);
    final _AudioOptState state = _AudioOptState(
      format: format,
      bitrateKbps: clampedBitrate,
      tools: tools,
      warnings: warnings,
    );
    try {
      for (int i = 0; i < doc.audioAssets.length; i++) {
        _optimizeSingleAudio(doc.audioAssets[i], i, state);
      }
    } finally {
      state.cleanup();
    }
  }

  /// Subsets embedded TrueType/OpenType fonts in [doc] to statically
  /// referenced Unicode code points via `hb-subset` (falling back to
  /// `pyftsubset`).
  ///
  /// Dynamic ViewModel `textRun` bindings whose source property is bounded
  /// (numeric, enum, boolean, or color) infer their reachable character set
  /// automatically. Unbounded string bindings are skipped unless
  /// [fontSubsetCharset] is specified (`'ascii'`, `'latin1'`, or explicit
  /// characters).
  static void optimizeFonts(
    IrDocument doc, {
    String? fontSubsetCharset,
    List<String>? warnings,
    MediaOptimizerTools tools = const MediaOptimizerTools(),
  }) {
    if (doc.fonts.isEmpty) return;
    final _FontUsageAnalysis usage =
        _analyzeFontUsage(doc, fontSubsetCharset: fontSubsetCharset);
    if (usage.skipAll) return;
    final _FontOptState state = _FontOptState(
      tools: tools,
      warnings: warnings,
    );
    try {
      for (int i = 0; i < doc.fonts.length; i++) {
        _subsetSingleFont(doc.fonts[i], i, usage, state);
        if (state.missingTools) return;
      }
    } finally {
      state.cleanup();
    }
  }
}

// ---------------------------------------------------------------------------
// Image Optimization
// ---------------------------------------------------------------------------

enum _CliStatus { encoded, failed, missingTools }

final class _ImageCandidate {
  const _ImageCandidate(this.format, this.bytes);

  final CodecImageFormat format;
  final Uint8List bytes;
}

final class _ImageOptState {
  _ImageOptState({
    required this.format,
    required this.quality,
    required this.maxDimension,
    required this.maxScale,
    required this.renderedBounds,
    required this.tools,
    required this.warnings,
  });

  final EmbeddedImageFormat format;
  final int quality;
  final int? maxDimension;
  final double? maxScale;
  final Map<int, (double, double)>? renderedBounds;
  final MediaOptimizerTools tools;
  final List<String>? warnings;
  Directory? tmpDir;
  bool webpToolsMissing = false;
  bool abortAll = false;

  Directory ensureTmpDir() =>
      tmpDir ??= Directory.systemTemp.createTempSync('vanim_img_');

  void cleanup() {
    try {
      tmpDir?.deleteSync(recursive: true);
    } catch (_) {}
  }
}

const Map<CodecImageFormat, String> _kImageExts = <CodecImageFormat, String>{
  CodecImageFormat.png: 'png',
  CodecImageFormat.jpeg: 'jpg',
  CodecImageFormat.webp: 'webp',
};

Set<(int, int)> _collectDynamicScaleNodes(IrDocument doc) {
  final Set<(int, int)> out = <(int, int)>{};
  for (final IrAnimation anim in doc.animations) {
    for (final IrTrack track in anim.tracks) {
      if (track.targetKind == TrackTargetKind.node &&
          (track.property == AnimatedProperty.scale ||
              track.property == AnimatedProperty.scaleX ||
              track.property == AnimatedProperty.scaleY)) {
        out.add((track.compositionIndex, track.targetId));
      }
    }
  }
  for (final IrDataBind db in doc.dataBindings) {
    if (db.targetKind == DataBindTargetKind.nodeScaleX ||
        db.targetKind == DataBindTargetKind.nodeScaleY) {
      out.add((db.compositionIndex, db.targetId));
    }
  }
  return out;
}

(double, double) _transformScale(IrTransform t) {
  final List<double>? m = t.affineMatrix;
  if (m != null && m.length >= 4) {
    return (
      math.sqrt(m[0] * m[0] + m[1] * m[1]),
      math.sqrt(m[2] * m[2] + m[3] * m[3]),
    );
  }
  return (t.scaleX.abs(), t.scaleY.abs());
}

(double, double) _estimateNodeRenderedSize(
  IrNode node,
  IrImageAsset asset,
  IrComposition comp,
  int compIdx,
  Map<int, IrNode> byId,
  Set<(int, int)> dynamicScaleNodes,
) {
  double accSx = 1.0;
  double accSy = 1.0;
  final Set<int> visited = <int>{};
  IrNode? cur = node;
  while (cur != null && visited.add(cur.id)) {
    if (dynamicScaleNodes.contains((compIdx, cur.id))) {
      return (comp.width, comp.height);
    }
    final (double sx, double sy) = _transformScale(cur.transform);
    accSx *= sx;
    accSy *= sy;
    cur = cur.parentId >= 0 ? byId[cur.parentId] : null;
  }
  final double baseW =
      node.imageWidth > 0 ? node.imageWidth : asset.width.toDouble();
  final double baseH =
      node.imageHeight > 0 ? node.imageHeight : asset.height.toDouble();
  final double rw = baseW * accSx;
  final double rh = baseH * accSy;
  if (rw <= 1e-6 || rh <= 1e-6) {
    return (comp.width, comp.height);
  }
  return (rw, rh);
}

Map<int, (double, double)> _computeMaxRenderedImageBounds(IrDocument doc) {
  final Set<(int, int)> dynamicScaleNodes = _collectDynamicScaleNodes(doc);
  final Map<int, (double, double)> bounds = <int, (double, double)>{};
  for (int ci = 0; ci < doc.compositions.length; ci++) {
    final IrComposition comp = doc.compositions[ci];
    final Map<int, IrNode> byId = <int, IrNode>{
      for (final IrNode n in comp.nodes) n.id: n,
    };
    for (final IrNode node in comp.nodes) {
      final int? imgId = node.imageId;
      if (imgId == null || imgId < 0 || imgId >= doc.images.length) continue;
      final (double rw, double rh) = _estimateNodeRenderedSize(
        node,
        doc.images[imgId],
        comp,
        ci,
        byId,
        dynamicScaleNodes,
      );
      final (double, double)? prev = bounds[imgId];
      bounds[imgId] = prev == null
          ? (rw, rh)
          : (math.max(prev.$1, rw), math.max(prev.$2, rh));
    }
  }
  return bounds;
}

(int?, int?) _resolveImageCap(IrDocument doc, int imageId, _ImageOptState s) {
  int? capW;
  int? capH;
  final double? scale = s.maxScale;
  if (scale != null && scale > 0) {
    final (double rw, double rh) =
        s.renderedBounds?[imageId] ?? (doc.width, doc.height);
    if (rw > 0 && rh > 0) {
      capW = math.max(1, (rw * scale).ceil());
      capH = math.max(1, (rh * scale).ceil());
    }
  }
  final int? maxDim = s.maxDimension;
  if (maxDim != null && maxDim > 0) {
    capW = capW == null ? maxDim : math.min(capW, maxDim);
    capH = capH == null ? maxDim : math.min(capH, maxDim);
  }
  return (capW, capH);
}

(int, int, bool) _computeTargetSize(
  int origW,
  int origH,
  int? capW,
  int? capH,
) {
  if (capW == null || capH == null || origW <= 0 || origH <= 0) {
    return (origW, origH, false);
  }
  if (origW <= capW && origH <= capH) {
    return (origW, origH, false);
  }
  final double ratio = math.min(capW / origW, capH / origH);
  final int tw = math.max(1, (origW * ratio).round());
  final int th = math.max(1, (origH * ratio).round());
  return (tw, th, tw < origW || th < origH);
}

void _preserveNodeImageDimensions(
  IrDocument doc,
  int imageId,
  int originalWidth,
  int originalHeight,
) {
  for (final IrComposition comp in doc.compositions) {
    for (final IrNode node in comp.nodes) {
      if (node.imageId != imageId) continue;
      if (node.imageWidth <= 0) {
        node.imageWidth = originalWidth.toDouble();
      }
      if (node.imageHeight <= 0) {
        node.imageHeight = originalHeight.toDouble();
      }
    }
  }
}

IrImageAsset? _optimizeSingleImage(
  IrDocument doc,
  IrImageAsset asset,
  int index,
  _ImageOptState state,
) {
  final (int? capW, int? capH) = _resolveImageCap(doc, index, state);
  final bool hasCap = capW != null && capH != null;
  if (asset.bytes.length < 64 && !hasCap) return null;

  final (int targetW, int targetH, bool needsResize) =
      _computeTargetSize(asset.width, asset.height, capW, capH);
  if (state.format == EmbeddedImageFormat.original && !needsResize) {
    return null;
  }
  if (state.format == EmbeddedImageFormat.webp) {
    return _optimizeImageExplicitWebp(
      doc,
      asset,
      index,
      state,
      targetW: targetW,
      targetH: targetH,
      needsResize: needsResize,
    );
  }
  bool webpAlreadyTried = false;
  if (state.format == EmbeddedImageFormat.auto &&
      !needsResize &&
      asset.format != CodecImageFormat.rgba8888) {
    final (bool handled, IrImageAsset? fastResult) =
        _tryFastAutoWebp(asset, index, state);
    if (handled) return fastResult;
    webpAlreadyTried = true;
  }
  return _optimizeImageDecoded(
    doc,
    asset,
    index,
    state,
    capW: capW,
    capH: capH,
    skipWebp: webpAlreadyTried,
  );
}

(bool, IrImageAsset?) _tryFastAutoWebp(
  IrImageAsset asset,
  int index,
  _ImageOptState state,
) {
  if (asset.format == CodecImageFormat.webp) {
    if (state.quality >= 100 || state.webpToolsMissing) {
      return (true, null);
    }
    final (_CliStatus status, Uint8List? outBytes) =
        _encodeWebpCli(asset.bytes, 'webp', index, state);
    if (status == _CliStatus.missingTools) {
      state.webpToolsMissing = true;
      return (true, null);
    }
    if (status == _CliStatus.encoded &&
        outBytes != null &&
        outBytes.isNotEmpty &&
        outBytes.length < asset.bytes.length) {
      return (
        true,
        IrImageAsset(
          format: CodecImageFormat.webp,
          width: asset.width,
          height: asset.height,
          bytes: outBytes,
          name: asset.name,
        ),
      );
    }
    return (true, null);
  }
  if (state.webpToolsMissing) return (false, null);
  final String ext = _kImageExts[asset.format] ?? 'png';
  final (_CliStatus status, Uint8List? outBytes) =
      _encodeWebpCli(asset.bytes, ext, index, state);
  if (status == _CliStatus.missingTools) {
    state.webpToolsMissing = true;
    return (false, null);
  }
  if (status == _CliStatus.encoded &&
      outBytes != null &&
      outBytes.isNotEmpty &&
      outBytes.length < asset.bytes.length) {
    return (
      true,
      IrImageAsset(
        format: CodecImageFormat.webp,
        width: asset.width,
        height: asset.height,
        bytes: outBytes,
        name: asset.name,
      ),
    );
  }
  return (false, null);
}

IrImageAsset? _optimizeImageDecoded(
  IrDocument doc,
  IrImageAsset asset,
  int index,
  _ImageOptState state, {
  required int? capW,
  required int? capH,
  required bool skipWebp,
}) {
  final img.Image? decoded = _decodeRasterImage(asset);
  if (decoded == null) {
    return _tryWebpResizeFallback(doc, asset, index, state, capW, capH);
  }
  final int origW = asset.width > 0 ? asset.width : decoded.width;
  final int origH = asset.height > 0 ? asset.height : decoded.height;
  final (int tw, int th, bool needsResize) =
      _computeTargetSize(origW, origH, capW, capH);
  if (state.format == EmbeddedImageFormat.original && !needsResize) {
    return null;
  }
  final img.Image working = needsResize
      ? img.copyResize(
          decoded,
          width: tw,
          height: th,
          interpolation: img.Interpolation.average,
        )
      : decoded;
  final bool hasAlpha = _imageHasRealAlpha(working);
  final bool strippedAlpha = !hasAlpha && working.numChannels == 4;
  final img.Image encodeSource =
      strippedAlpha ? working.convert(numChannels: 3) : working;

  final List<_ImageCandidate> candidates = _buildImageCandidates(
    asset,
    encodeSource,
    hasAlpha: hasAlpha,
    strippedAlpha: strippedAlpha,
    resized: needsResize,
    skipWebp: skipWebp && !needsResize,
    index: index,
    state: state,
  );
  final _ImageCandidate? best = _pickBestImageCandidate(
    candidates,
    maxBytes: needsResize ? null : asset.bytes.length,
  );
  if (best == null) return null;
  return _buildImageReplacement(
    doc,
    asset,
    index,
    format: best.format,
    bytes: best.bytes,
    origW: origW,
    origH: origH,
    targetW: tw,
    targetH: th,
    resized: needsResize,
  );
}

IrImageAsset? _tryWebpResizeFallback(
  IrDocument doc,
  IrImageAsset asset,
  int index,
  _ImageOptState state,
  int? capW,
  int? capH,
) {
  if (asset.format != CodecImageFormat.webp || state.webpToolsMissing) {
    return null;
  }
  final (int tw, int th, bool needsResize) =
      _computeTargetSize(asset.width, asset.height, capW, capH);
  if (!needsResize) return null;
  final (_CliStatus status, Uint8List? outBytes) = _encodeWebpCli(
    asset.bytes,
    'webp',
    index,
    state,
    resizeWidth: tw,
    resizeHeight: th,
  );
  if (status == _CliStatus.missingTools) {
    state.webpToolsMissing = true;
    return null;
  }
  if (status != _CliStatus.encoded || outBytes == null || outBytes.isEmpty) {
    return null;
  }
  _preserveNodeImageDimensions(doc, index, asset.width, asset.height);
  return IrImageAsset(
    format: CodecImageFormat.webp,
    width: tw,
    height: th,
    bytes: outBytes,
    name: asset.name,
  );
}

_ImageCandidate? _pickBestImageCandidate(
  List<_ImageCandidate> candidates, {
  required int? maxBytes,
}) {
  _ImageCandidate? best;
  int? bestLength = maxBytes;
  for (final _ImageCandidate c in candidates) {
    if (c.bytes.isEmpty) continue;
    if (bestLength == null || c.bytes.length < bestLength) {
      best = c;
      bestLength = c.bytes.length;
    }
  }
  return best;
}

IrImageAsset _buildImageReplacement(
  IrDocument doc,
  IrImageAsset asset,
  int index, {
  required CodecImageFormat format,
  required Uint8List bytes,
  required int origW,
  required int origH,
  required int targetW,
  required int targetH,
  required bool resized,
}) {
  if (resized) {
    _preserveNodeImageDimensions(doc, index, origW, origH);
  }
  return IrImageAsset(
    format: format,
    width: resized ? targetW : asset.width,
    height: resized ? targetH : asset.height,
    bytes: bytes,
    name: asset.name,
  );
}

IrImageAsset? _optimizeImageExplicitWebp(
  IrDocument doc,
  IrImageAsset asset,
  int index,
  _ImageOptState state, {
  required int targetW,
  required int targetH,
  required bool needsResize,
}) {
  if (asset.format == CodecImageFormat.webp &&
      !needsResize &&
      state.quality >= 100) {
    return null;
  }
  final int? reqW = needsResize ? targetW : null;
  final int? reqH = needsResize ? targetH : null;
  final Uint8List? inputBytes = _prepareWebpSourceBytes(
    asset,
    resizeWidth: reqW,
    resizeHeight: reqH,
  );
  if (inputBytes == null) return null;
  final bool useCliResize = asset.format != CodecImageFormat.rgba8888;
  final (_CliStatus status, Uint8List? outBytes) = _encodeWebpCli(
    inputBytes,
    _kImageExts[asset.format] ?? 'png',
    index,
    state,
    resizeWidth: useCliResize ? reqW : null,
    resizeHeight: useCliResize ? reqH : null,
  );
  if (status == _CliStatus.missingTools) {
    _warnMissingWebpTools(state);
    return null;
  }
  if (status != _CliStatus.encoded || outBytes == null || outBytes.isEmpty) {
    return null;
  }
  if (!needsResize && outBytes.length >= asset.bytes.length) {
    return null;
  }
  return _buildImageReplacement(
    doc,
    asset,
    index,
    format: CodecImageFormat.webp,
    bytes: outBytes,
    origW: asset.width,
    origH: asset.height,
    targetW: targetW,
    targetH: targetH,
    resized: needsResize,
  );
}

void _warnMissingWebpTools(_ImageOptState state) {
  state.warnings?.add(
    'WebP re-encoding requested (--image-format=webp), but neither '
    '"${state.tools.cwebpExecutable}" nor "${state.tools.magickExecutable}" '
    'was found on PATH; keeping original embedded images.',
  );
  state.abortAll = true;
}

Uint8List? _prepareWebpSourceBytes(
  IrImageAsset asset, {
  int? resizeWidth,
  int? resizeHeight,
}) {
  if (asset.format == CodecImageFormat.png ||
      asset.format == CodecImageFormat.jpeg ||
      asset.format == CodecImageFormat.webp) {
    return asset.bytes;
  }
  if (asset.format == CodecImageFormat.rgba8888) {
    final img.Image? decoded = _decodeRasterImage(asset);
    if (decoded == null) return null;
    final img.Image ready = (resizeWidth != null && resizeHeight != null)
        ? img.copyResize(
            decoded,
            width: resizeWidth,
            height: resizeHeight,
            interpolation: img.Interpolation.average,
          )
        : decoded;
    return Uint8List.fromList(img.encodePng(ready, level: 1));
  }
  return null;
}

List<_ImageCandidate> _buildImageCandidates(
  IrImageAsset asset,
  img.Image encodeSource, {
  required bool hasAlpha,
  required bool strippedAlpha,
  required bool resized,
  required bool skipWebp,
  required int index,
  required _ImageOptState state,
}) {
  final List<_ImageCandidate> out = <_ImageCandidate>[];
  switch (state.format) {
    case EmbeddedImageFormat.original:
      if (resized) {
        _addOriginalResizedCandidate(
          out,
          asset,
          encodeSource,
          hasAlpha: hasAlpha,
          index: index,
          state: state,
        );
      }
    case EmbeddedImageFormat.png:
      out.add(_ImageCandidate(
        CodecImageFormat.png,
        Uint8List.fromList(img.encodePng(encodeSource, level: 6)),
      ));
    case EmbeddedImageFormat.jpeg:
      if (!hasAlpha) {
        out.add(_ImageCandidate(
          CodecImageFormat.jpeg,
          Uint8List.fromList(
            img.encodeJpg(encodeSource, quality: state.quality),
          ),
        ));
      }
    case EmbeddedImageFormat.auto:
      _addAutoImageCandidates(
        out,
        asset,
        encodeSource,
        hasAlpha: hasAlpha,
        strippedAlpha: strippedAlpha,
        resized: resized,
        skipWebp: skipWebp,
        index: index,
        state: state,
      );
    case EmbeddedImageFormat.webp:
      break;
  }
  return out;
}

void _addOriginalResizedCandidate(
  List<_ImageCandidate> out,
  IrImageAsset asset,
  img.Image encodeSource, {
  required bool hasAlpha,
  required int index,
  required _ImageOptState state,
}) {
  switch (asset.format) {
    case CodecImageFormat.png:
      out.add(_ImageCandidate(
        CodecImageFormat.png,
        Uint8List.fromList(img.encodePng(encodeSource, level: 6)),
      ));
    case CodecImageFormat.jpeg:
      if (!hasAlpha) {
        out.add(_ImageCandidate(
          CodecImageFormat.jpeg,
          Uint8List.fromList(
            img.encodeJpg(encodeSource, quality: state.quality),
          ),
        ));
      } else {
        out.add(_ImageCandidate(
          CodecImageFormat.png,
          Uint8List.fromList(img.encodePng(encodeSource, level: 6)),
        ));
      }
    case CodecImageFormat.webp:
      final Uint8List pngBytes =
          Uint8List.fromList(img.encodePng(encodeSource, level: 1));
      final (_CliStatus status, Uint8List? webpBytes) =
          _encodeWebpCli(pngBytes, 'png', index, state);
      if (status == _CliStatus.encoded && webpBytes != null) {
        out.add(_ImageCandidate(CodecImageFormat.webp, webpBytes));
      } else {
        out.add(_ImageCandidate(
          CodecImageFormat.png,
          Uint8List.fromList(img.encodePng(encodeSource, level: 6)),
        ));
      }
    case CodecImageFormat.rgba8888:
      final img.Image rgba = encodeSource.numChannels == 4
          ? encodeSource
          : encodeSource.convert(numChannels: 4);
      out.add(_ImageCandidate(CodecImageFormat.rgba8888, rgba.toUint8List()));
  }
}

(bool, bool) _tryAddAutoWebpCandidate(
  List<_ImageCandidate> out,
  IrImageAsset asset,
  img.Image encodeSource, {
  required bool resized,
  required int index,
  required _ImageOptState state,
}) {
  final bool needsPngSrc = resized || asset.format == CodecImageFormat.rgba8888;
  Uint8List srcBytes = asset.bytes;
  if (needsPngSrc) {
    srcBytes = Uint8List.fromList(img.encodePng(encodeSource, level: 6));
    out.add(_ImageCandidate(CodecImageFormat.png, srcBytes));
  }
  final String ext = needsPngSrc ? 'png' : (_kImageExts[asset.format] ?? 'png');
  final (_CliStatus status, Uint8List? webpBytes) =
      _encodeWebpCli(srcBytes, ext, index, state);
  if (status == _CliStatus.missingTools) {
    state.webpToolsMissing = true;
    return (needsPngSrc, false);
  }
  if (status == _CliStatus.encoded && webpBytes != null) {
    out.add(_ImageCandidate(CodecImageFormat.webp, webpBytes));
    return (needsPngSrc, true);
  }
  return (needsPngSrc, false);
}

void _addAutoImageCandidates(
  List<_ImageCandidate> out,
  IrImageAsset asset,
  img.Image encodeSource, {
  required bool hasAlpha,
  required bool strippedAlpha,
  required bool resized,
  required bool skipWebp,
  required int index,
  required _ImageOptState state,
}) {
  bool addedPng = false;
  bool webpEncoded = false;
  if (!skipWebp && !state.webpToolsMissing) {
    (addedPng, webpEncoded) = _tryAddAutoWebpCandidate(
      out,
      asset,
      encodeSource,
      resized: resized,
      index: index,
      state: state,
    );
  }
  if (!hasAlpha && (resized || asset.format != CodecImageFormat.jpeg)) {
    out.add(_ImageCandidate(
      CodecImageFormat.jpeg,
      Uint8List.fromList(img.encodeJpg(encodeSource, quality: state.quality)),
    ));
  }
  final bool shouldTryPng = !addedPng &&
      (resized ||
          asset.format == CodecImageFormat.rgba8888 ||
          asset.format == CodecImageFormat.jpeg ||
          strippedAlpha ||
          !webpEncoded);
  if (shouldTryPng) {
    out.add(_ImageCandidate(
      CodecImageFormat.png,
      Uint8List.fromList(img.encodePng(encodeSource, level: 6)),
    ));
  }
}

img.Image? _decodeRasterImage(IrImageAsset asset) {
  try {
    if (asset.format == CodecImageFormat.rgba8888) {
      if (asset.width <= 0 || asset.height <= 0) return null;
      final int expected = asset.width * asset.height * 4;
      if (asset.bytes.length < expected) return null;
      return img.Image.fromBytes(
        width: asset.width,
        height: asset.height,
        bytes: asset.bytes.buffer,
        bytesOffset: asset.bytes.offsetInBytes,
        numChannels: 4,
      );
    }
    return img.decodeImage(asset.bytes);
  } on Object {
    return null;
  }
}

bool _imageHasRealAlpha(img.Image image) {
  if (!image.hasAlpha) return false;
  final num maxChannel = image.maxChannelValue;
  for (final img.Pixel p in image) {
    if (p.a < maxChannel) return true;
  }
  return false;
}

List<String> _buildCwebpArgs(
  String inPath,
  String outPath,
  int quality, {
  int? resizeWidth,
  int? resizeHeight,
}) {
  final List<String> args = quality >= 100
      ? <String>['-quiet', '-lossless', '-z', '9']
      : <String>['-quiet', '-q', '$quality', '-m', quality <= 80 ? '6' : '4'];
  if (resizeWidth != null && resizeHeight != null) {
    args.addAll(<String>['-resize', '$resizeWidth', '$resizeHeight']);
  }
  args.addAll(<String>[inPath, '-o', outPath]);
  return args;
}

List<String> _buildMagickWebpArgs(
  String inPath,
  String outPath,
  int quality, {
  int? resizeWidth,
  int? resizeHeight,
}) {
  final List<String> args = <String>[inPath];
  if (resizeWidth != null && resizeHeight != null) {
    args.addAll(<String>['-resize', '${resizeWidth}x$resizeHeight!']);
  }
  if (quality >= 100) {
    args.addAll(<String>['-define', 'webp:lossless=true', outPath]);
  } else {
    args.addAll(<String>['-quality', '$quality', outPath]);
  }
  return args;
}

(_CliStatus, Uint8List?) _encodeWebpCli(
  Uint8List sourceBytes,
  String ext,
  int index,
  _ImageOptState state, {
  int? resizeWidth,
  int? resizeHeight,
}) {
  if (_isCliToolKnownMissing(state.tools.cwebpExecutable) &&
      _isCliToolKnownMissing(state.tools.magickExecutable)) {
    return (_CliStatus.missingTools, null);
  }
  final Directory tmpDir = state.ensureTmpDir();
  final File inFile = File('${tmpDir.path}/in_$index.$ext')
    ..writeAsBytesSync(sourceBytes);
  final File outFile = File('${tmpDir.path}/out_$index.webp');
  if (outFile.existsSync()) outFile.deleteSync();

  final _CliStatus cwebpStatus = _runCli(
    state.tools.cwebpExecutable,
    _buildCwebpArgs(
      inFile.path,
      outFile.path,
      state.quality,
      resizeWidth: resizeWidth,
      resizeHeight: resizeHeight,
    ),
    outFile,
  );
  if (cwebpStatus == _CliStatus.encoded) {
    return (_CliStatus.encoded, outFile.readAsBytesSync());
  }
  if (cwebpStatus == _CliStatus.failed && ext != 'webp') {
    return (_CliStatus.failed, null);
  }
  final _CliStatus magickStatus = _runCli(
    state.tools.magickExecutable,
    _buildMagickWebpArgs(
      inFile.path,
      outFile.path,
      state.quality,
      resizeWidth: resizeWidth,
      resizeHeight: resizeHeight,
    ),
    outFile,
  );
  if (magickStatus == _CliStatus.encoded) {
    return (_CliStatus.encoded, outFile.readAsBytesSync());
  }
  if (magickStatus == _CliStatus.missingTools &&
      cwebpStatus == _CliStatus.failed) {
    return (_CliStatus.failed, null);
  }
  return (magickStatus, null);
}

// ---------------------------------------------------------------------------
// Audio Optimization
// ---------------------------------------------------------------------------

final class _AudioOptState {
  _AudioOptState({
    required this.format,
    required this.bitrateKbps,
    required this.tools,
    required this.warnings,
  });

  final EmbeddedAudioFormat format;
  final int bitrateKbps;
  final MediaOptimizerTools tools;
  final List<String>? warnings;
  Directory? tmpDir;
  bool ffmpegMissing = false;
  bool ffmpegWarned = false;

  Directory ensureTmpDir() =>
      tmpDir ??= Directory.systemTemp.createTempSync('vanim_aud_');

  void cleanup() {
    try {
      tmpDir?.deleteSync(recursive: true);
    } catch (_) {}
  }
}

const Map<CodecAudioFormat, String> _kAudioExts = <CodecAudioFormat, String>{
  CodecAudioFormat.mp3: 'mp3',
  CodecAudioFormat.wav: 'wav',
  CodecAudioFormat.ogg: 'ogg',
  CodecAudioFormat.flac: 'flac',
  CodecAudioFormat.m4a: 'm4a',
};

void _optimizeSingleAudio(
  IrAudioAsset asset,
  int index,
  _AudioOptState state,
) {
  final Uint8List? origBytes = asset.bytes;
  if (origBytes == null || origBytes.isEmpty) return;
  final CodecAudioFormat? targetFormat =
      _resolveTargetAudioFormat(asset.format, state.format);
  if (targetFormat == null) return;

  Uint8List? encoded;
  if (targetFormat == CodecAudioFormat.mp3 &&
      asset.format == CodecAudioFormat.wav) {
    encoded = _encodeWavToMp3PureDart(origBytes, state.bitrateKbps);
  }
  if (encoded == null && !state.ffmpegMissing) {
    encoded = _encodeAudioViaFfmpeg(
      origBytes,
      asset.format,
      targetFormat,
      index,
      state,
    );
  }
  if (encoded != null &&
      encoded.isNotEmpty &&
      encoded.length < origBytes.length) {
    asset.format = targetFormat;
    asset.bytes = encoded;
  }
}

CodecAudioFormat? _resolveTargetAudioFormat(
  CodecAudioFormat source,
  EmbeddedAudioFormat requested,
) =>
    switch (requested) {
      EmbeddedAudioFormat.original => null,
      EmbeddedAudioFormat.auto =>
        (source == CodecAudioFormat.wav || source == CodecAudioFormat.flac)
            ? CodecAudioFormat.mp3
            : null,
      EmbeddedAudioFormat.mp3 => CodecAudioFormat.mp3,
      EmbeddedAudioFormat.ogg ||
      EmbeddedAudioFormat.opus =>
        CodecAudioFormat.ogg,
    };

int _snapMp3Bitrate(int targetKbps) {
  int best = kMp3Bitrates.first;
  int bestDiff = (targetKbps - best).abs();
  for (final int br in kMp3Bitrates) {
    final int diff = (targetKbps - br).abs();
    if (diff < bestDiff) {
      best = br;
      bestDiff = diff;
    }
  }
  return best;
}

Uint8List? _encodeWavToMp3PureDart(Uint8List wavBytes, int bitrateKbps) {
  try {
    final Wav wav = Wav.read(wavBytes);
    if (wav.channels.isEmpty || wav.channels.length > 2) return null;
    if (!kMp3SampleRates.contains(wav.samplesPerSecond)) return null;
    final int br = _snapMp3Bitrate(bitrateKbps);
    if (wav.channels.length == 1) {
      return mp3EncodeMono(
        wav.channels[0],
        sampleRate: wav.samplesPerSecond,
        bitrate: br,
        shortBlocks: true,
      );
    }
    return mp3EncodeJointStereo(
      wav.channels[0],
      wav.channels[1],
      sampleRate: wav.samplesPerSecond,
      bitrate: br,
      shortBlocks: true,
    );
  } on Object {
    return null;
  }
}

Uint8List? _encodeAudioViaFfmpeg(
  Uint8List sourceBytes,
  CodecAudioFormat sourceFormat,
  CodecAudioFormat targetFormat,
  int index,
  _AudioOptState state,
) {
  if (_isCliToolKnownMissing(state.tools.ffmpegExecutable)) {
    state.ffmpegMissing = true;
    _warnMissingFfmpeg(state);
    return null;
  }
  final String inExt = _kAudioExts[sourceFormat] ?? 'bin';
  final String outExt = targetFormat == CodecAudioFormat.ogg ? 'ogg' : 'mp3';
  final Directory tmpDir = state.ensureTmpDir();
  final File inFile = File('${tmpDir.path}/in_$index.$inExt')
    ..writeAsBytesSync(sourceBytes);
  final File outFile = File('${tmpDir.path}/out_$index.$outExt');
  if (outFile.existsSync()) outFile.deleteSync();

  final List<List<String>> argSets = _ffmpegAudioArgSets(
    inFile.path,
    outFile.path,
    state.format,
    targetFormat,
    state.bitrateKbps,
  );
  for (final List<String> args in argSets) {
    final _CliStatus status =
        _runCli(state.tools.ffmpegExecutable, args, outFile);
    if (status == _CliStatus.missingTools) {
      state.ffmpegMissing = true;
      _warnMissingFfmpeg(state);
      return null;
    }
    if (status == _CliStatus.encoded) {
      return outFile.readAsBytesSync();
    }
  }
  return null;
}

List<List<String>> _ffmpegAudioArgSets(
  String inPath,
  String outPath,
  EmbeddedAudioFormat requestedFormat,
  CodecAudioFormat targetFormat,
  int bitrateKbps,
) {
  if (requestedFormat == EmbeddedAudioFormat.opus) {
    return <List<String>>[
      <String>[
        '-y',
        '-v',
        'error',
        '-i',
        inPath,
        '-vn',
        '-c:a',
        'libopus',
        '-b:a',
        '${bitrateKbps}k',
        '-f',
        'ogg',
        outPath,
      ],
    ];
  }
  if (targetFormat == CodecAudioFormat.ogg) {
    return <List<String>>[
      <String>[
        '-y',
        '-v',
        'error',
        '-i',
        inPath,
        '-vn',
        '-c:a',
        'libvorbis',
        '-b:a',
        '${bitrateKbps}k',
        outPath,
      ],
      <String>[
        '-y',
        '-v',
        'error',
        '-i',
        inPath,
        '-vn',
        '-ac',
        '2',
        '-c:a',
        'vorbis',
        '-strict',
        '-2',
        '-b:a',
        '${bitrateKbps}k',
        outPath,
      ],
    ];
  }
  return <List<String>>[
    <String>[
      '-y',
      '-v',
      'error',
      '-i',
      inPath,
      '-vn',
      '-c:a',
      'libmp3lame',
      '-b:a',
      '${bitrateKbps}k',
      outPath,
    ],
  ];
}

void _warnMissingFfmpeg(_AudioOptState state) {
  if (state.ffmpegWarned) return;
  state.ffmpegWarned = true;
  if (state.format == EmbeddedAudioFormat.mp3 ||
      state.format == EmbeddedAudioFormat.ogg ||
      state.format == EmbeddedAudioFormat.opus) {
    state.warnings?.add(
      'Audio re-encoding requested (--audio-format=${state.format.name}), '
      'but "${state.tools.ffmpegExecutable}" was not found on PATH; '
      'keeping original embedded audio.',
    );
  }
}

// ---------------------------------------------------------------------------
// Font Subsetting
// ---------------------------------------------------------------------------

const String _kNumericCharset = '0123456789.,-+% ';
const String _kHexCharset = '#0123456789ABCDEFabcdef.,-+% ';
const String _kBooleanCharset = 'truefalseTRUEFALSE01';

final class _FontUsageAnalysis {
  const _FontUsageAnalysis({
    required this.skipAll,
    required this.dynamicFamilies,
    required this.codePointsByFamily,
  });

  final bool skipAll;
  final Set<String> dynamicFamilies;
  final Map<String, Set<int>> codePointsByFamily;
}

final class _FontOptState {
  _FontOptState({
    required this.tools,
    required this.warnings,
  });

  final MediaOptimizerTools tools;
  final List<String>? warnings;
  Directory? tmpDir;
  bool missingTools = false;

  Directory ensureTmpDir() =>
      tmpDir ??= Directory.systemTemp.createTempSync('vanim_fnt_');

  void cleanup() {
    try {
      tmpDir?.deleteSync(recursive: true);
    } catch (_) {}
  }
}

Set<int>? _expandFontSubsetCharset(String? spec) {
  if (spec == null || spec.isEmpty) return null;
  if (spec == 'ascii') {
    return <int>{for (int cp = 0x20; cp <= 0x7E; cp++) cp};
  }
  if (spec == 'latin1') {
    return <int>{
      for (int cp = 0x20; cp <= 0x7E; cp++) cp,
      for (int cp = 0xA0; cp <= 0xFF; cp++) cp,
    };
  }
  return <int>{0x0020, ...spec.runes};
}

_FontUsageAnalysis _analyzeFontUsage(
  IrDocument doc, {
  String? fontSubsetCharset,
}) {
  final Set<int>? overrideRunes = _expandFontSubsetCharset(fontSubsetCharset);
  final Set<String> dynamicFamilies = <String>{};
  final Map<String, Set<int>> codePoints = <String, Set<int>>{};
  _collectStaticTextConfigRunes(doc.textConfigs, codePoints);
  _collectAnimatedTextTrackRunes(doc, codePoints);

  bool skipAll = false;
  for (final IrDataBind db in doc.dataBindings) {
    if (db.targetKind != DataBindTargetKind.textRun) continue;
    if (_processTextRunDataBind(doc, db, dynamicFamilies, codePoints)) {
      skipAll = true;
    }
  }

  if (overrideRunes != null) {
    for (final IrFontAsset font in doc.fonts) {
      codePoints.putIfAbsent(font.name, () => <int>{0x0020}).addAll(
            overrideRunes,
          );
    }
    return _FontUsageAnalysis(
      skipAll: false,
      dynamicFamilies: const <String>{},
      codePointsByFamily: codePoints,
    );
  }
  return _FontUsageAnalysis(
    skipAll: skipAll,
    dynamicFamilies: dynamicFamilies,
    codePointsByFamily: codePoints,
  );
}

bool _processTextRunDataBind(
  IrDocument doc,
  IrDataBind db,
  Set<String> dynamicFamilies,
  Map<String, Set<int>> codePoints,
) {
  if (db.targetId < 0 || db.targetId >= doc.textConfigs.length) {
    return true;
  }
  final Set<String>? targetFamilies = _collectTargetFamilies(
    doc.textConfigs[db.targetId],
    db.targetSubId,
  );
  if (targetFamilies == null) return true;
  final Set<int>? inferred = _inferDataBindRunes(doc, db);
  if (inferred != null) {
    for (final String fam in targetFamilies) {
      codePoints.putIfAbsent(fam, () => <int>{0x0020}).addAll(inferred);
    }
    return false;
  }
  dynamicFamilies.addAll(targetFamilies);
  return false;
}

Set<String>? _collectTargetFamilies(IrTextConfig tc, int targetSubId) {
  if (targetSubId != kNoResourceId &&
      targetSubId >= 0 &&
      targetSubId < tc.runs.length) {
    final String? fam = tc.runs[targetSubId].fontFamily ?? tc.fontFamily;
    return (fam == null || fam.isEmpty) ? null : <String>{fam};
  }
  final Set<String> families = <String>{};
  if (tc.fontFamily != null && tc.fontFamily!.isNotEmpty) {
    families.add(tc.fontFamily!);
  }
  for (final IrTextRun run in tc.runs) {
    final String? fam = run.fontFamily ?? tc.fontFamily;
    if (fam == null || fam.isEmpty) return null;
    families.add(fam);
  }
  return families.isEmpty ? null : families;
}

IrViewModelProperty? _lookupVmProperty(
  IrDocument doc,
  int vmIdx,
  int propIdx,
) {
  if (vmIdx < 0 || vmIdx >= doc.viewModels.length) return null;
  final List<IrViewModelProperty> props = doc.viewModels[vmIdx].properties;
  if (propIdx < 0 || propIdx >= props.length) return null;
  return props[propIdx];
}

IrViewModelProperty? _resolveBoundProperty(IrDocument doc, List<int> path) {
  if (path.length < 2) return null;
  int vmIdx = path[0];
  for (int i = 1; i < path.length - 1; i++) {
    final IrViewModelProperty? p = _lookupVmProperty(doc, vmIdx, path[i]);
    if (p == null) return null;
    if (p.kind != ViewModelPropertyKind.viewModel &&
        p.kind != ViewModelPropertyKind.list) {
      return null;
    }
    vmIdx = p.refIndex;
  }
  return _lookupVmProperty(doc, vmIdx, path.last);
}

Set<int> _numericBindingRunes(IrDataBind db) {
  final bool hasHex = db.converterChain.any(
    (DataConverterStepData s) =>
        s.kind == DataConverterStepKind.toStringFmt && (s.flags & 0x80) != 0,
  );
  return (hasHex ? _kHexCharset : _kNumericCharset).runes.toSet();
}

Set<int>? _inferDataBindRunes(IrDocument doc, IrDataBind db) {
  final IrViewModelProperty? prop = _resolveBoundProperty(doc, db.sourcePath);
  if (prop == null) return null;
  switch (prop.kind) {
    case ViewModelPropertyKind.number:
      return _numericBindingRunes(db);
    case ViewModelPropertyKind.enumVal:
      if (prop.refIndex < 0 || prop.refIndex >= doc.viewModelEnums.length) {
        return null;
      }
      final Set<int> out = <int>{...'0123456789'.runes};
      for (final String v in doc.viewModelEnums[prop.refIndex].values) {
        out.addAll(v.runes);
      }
      return out;
    case ViewModelPropertyKind.boolean:
      return <int>{..._kBooleanCharset.runes, ..._numericBindingRunes(db)};
    case ViewModelPropertyKind.color:
      return _kHexCharset.runes.toSet();
    case ViewModelPropertyKind.string:
    case ViewModelPropertyKind.trigger:
    case ViewModelPropertyKind.viewModel:
    case ViewModelPropertyKind.list:
      return null;
  }
}

void _addStringRunes(
  Map<String, Set<int>> map,
  String? family,
  String text, {
  bool includeEllipsis = false,
}) {
  if (family == null || family.isEmpty) return;
  final Set<int> bucket = map.putIfAbsent(family, () => <int>{0x0020});
  bucket.addAll(text.runes);
  if (includeEllipsis) {
    bucket.add(0x2026);
  }
}

void _collectStaticTextConfigRunes(
  List<IrTextConfig> textConfigs,
  Map<String, Set<int>> codePoints,
) {
  for (final IrTextConfig tc in textConfigs) {
    final bool ellipsis = tc.overflow == 3;
    _addStringRunes(
      codePoints,
      tc.fontFamily,
      tc.text,
      includeEllipsis: ellipsis,
    );
    for (final IrTextRun run in tc.runs) {
      _addStringRunes(
        codePoints,
        run.fontFamily ?? tc.fontFamily,
        run.text,
        includeEllipsis: ellipsis,
      );
    }
  }
}

void _collectAnimatedTextTrackRunes(
  IrDocument doc,
  Map<String, Set<int>> codePoints,
) {
  for (final IrAnimation anim in doc.animations) {
    for (final IrTrack track in anim.tracks) {
      _collectTrackRunes(doc.textConfigs, track, codePoints);
    }
  }
}

void _collectTrackRunes(
  List<IrTextConfig> textConfigs,
  IrTrack track,
  Map<String, Set<int>> codePoints,
) {
  if (track.targetKind != TrackTargetKind.textRun &&
      track.property != AnimatedProperty.textValue) {
    return;
  }
  final int tcId = track.targetId >> 6;
  if (tcId < 0 || tcId >= textConfigs.length) return;
  final IrTextConfig tc = textConfigs[tcId];
  final int runIdx = track.targetId & 0x3F;
  final String? family = (runIdx >= 0 && runIdx < tc.runs.length)
      ? (tc.runs[runIdx].fontFamily ?? tc.fontFamily)
      : tc.fontFamily;
  for (final IrKeyframe kf in track.keyframes) {
    final String? val = kf.stringValue;
    if (val != null) {
      _addStringRunes(codePoints, family, val);
    }
  }
}

void _subsetSingleFont(
  IrFontAsset font,
  int index,
  _FontUsageAnalysis usage,
  _FontOptState state,
) {
  if (font.bytes.length < 256) return;
  if (usage.dynamicFamilies.contains(font.name)) return;
  final Set<int>? runes = usage.codePointsByFamily[font.name];
  if (runes == null || runes.isEmpty) return;
  if (_isCliToolKnownMissing(state.tools.hbSubsetExecutable) &&
      _isCliToolKnownMissing(state.tools.pyftsubsetExecutable)) {
    state.missingTools = true;
    return;
  }

  final List<int> sorted = runes.toList()..sort();
  final String unicodeSpec = sorted
      .map(
          (int cp) => 'U+${cp.toRadixString(16).toUpperCase().padLeft(4, '0')}')
      .join('\n');

  final Directory tmpDir = state.ensureTmpDir();
  final String ext = _fontExtension(font.bytes);
  final File inFile = File('${tmpDir.path}/in_$index.$ext')
    ..writeAsBytesSync(font.bytes);
  final File codeFile = File('${tmpDir.path}/codes_$index.txt')
    ..writeAsStringSync('$unicodeSpec\n');
  final File outFile = File('${tmpDir.path}/out_$index.$ext');
  if (outFile.existsSync()) outFile.deleteSync();

  final List<String> args = <String>[
    inFile.path,
    '--unicodes-file=${codeFile.path}',
    '--output-file=${outFile.path}',
  ];
  _CliStatus status = _runCli(state.tools.hbSubsetExecutable, args, outFile);
  if (status == _CliStatus.missingTools) {
    status = _runCli(state.tools.pyftsubsetExecutable, args, outFile);
  }
  if (status == _CliStatus.missingTools) {
    state.missingTools = true;
    return;
  }
  if (status != _CliStatus.encoded) return;
  final Uint8List subsetBytes = outFile.readAsBytesSync();
  if (subsetBytes.isNotEmpty && subsetBytes.length < font.bytes.length) {
    font.bytes = subsetBytes;
  }
}

String _fontExtension(Uint8List bytes) {
  if (bytes.length >= 4 &&
      bytes[0] == 0x4F &&
      bytes[1] == 0x54 &&
      bytes[2] == 0x54 &&
      bytes[3] == 0x4F) {
    return 'otf';
  }
  return 'ttf';
}

// ---------------------------------------------------------------------------
// Shared CLI Runner & Availability Cache
// ---------------------------------------------------------------------------

final Map<String, bool> _cliToolAvailability = <String, bool>{};

bool _isCliToolKnownMissing(String executable) =>
    _cliToolAvailability[executable] == false;

_CliStatus _runCli(String executable, List<String> args, File outFile) {
  if (_cliToolAvailability[executable] == false) {
    return _CliStatus.missingTools;
  }
  try {
    final ProcessResult r = Process.runSync(executable, args);
    _cliToolAvailability[executable] = true;
    return (r.exitCode == 0 && outFile.existsSync())
        ? _CliStatus.encoded
        : _CliStatus.failed;
  } on ProcessException {
    _cliToolAvailability[executable] = false;
    return _CliStatus.missingTools;
  }
}
