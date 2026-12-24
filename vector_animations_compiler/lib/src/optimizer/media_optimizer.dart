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
import 'dart:typed_data';

import 'package:glint_audio_pure/glint_audio_pure.dart';
import 'package:image/image.dart' as img;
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
/// smaller than the original.
abstract final class MediaOptimizer {
  /// Runs all enabled media optimizations configured by [config] on [doc].
  static void optimizeDocument(
    IrDocument doc,
    OptimizationConfig config, {
    bool includeAudio = true,
    bool includeFonts = true,
    List<String>? warnings,
    MediaOptimizerTools tools = const MediaOptimizerTools(),
  }) {
    if (config.embeddedImageFormat != EmbeddedImageFormat.original) {
      optimizeImages(
        doc,
        format: config.embeddedImageFormat,
        quality: config.embeddedImageQuality,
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
      optimizeFonts(doc, warnings: warnings, tools: tools);
    }
  }

  /// Optimizes embedded raster images in [doc] according to [format] and
  /// [quality].
  static void optimizeImages(
    IrDocument doc, {
    required EmbeddedImageFormat format,
    required int quality,
    List<String>? warnings,
    MediaOptimizerTools tools = const MediaOptimizerTools(),
  }) {
    if (doc.images.isEmpty || format == EmbeddedImageFormat.original) return;
    final int clampedQuality = quality.clamp(0, 100);
    final _ImageOptState state = _ImageOptState(
      format: format,
      quality: clampedQuality,
      tools: tools,
      warnings: warnings,
    );
    try {
      for (int i = 0; i < doc.images.length; i++) {
        final IrImageAsset? replacement = _optimizeSingleImage(
          doc.images[i],
          i,
          state,
        );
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
  /// Any font family targeted by a dynamic ViewModel `textRun` binding is
  /// skipped so runtime text changes never encounter missing glyphs.
  static void optimizeFonts(
    IrDocument doc, {
    List<String>? warnings,
    MediaOptimizerTools tools = const MediaOptimizerTools(),
  }) {
    if (doc.fonts.isEmpty) return;
    final _FontUsageAnalysis usage = _analyzeFontUsage(doc);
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
    required this.tools,
    required this.warnings,
  });

  final EmbeddedImageFormat format;
  final int quality;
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

IrImageAsset? _optimizeSingleImage(
  IrImageAsset asset,
  int index,
  _ImageOptState state,
) {
  if (asset.bytes.length < 64) return null;
  if (state.format == EmbeddedImageFormat.webp) {
    return _optimizeImageExplicitWebp(asset, index, state);
  }
  if (state.format == EmbeddedImageFormat.auto &&
      asset.format == CodecImageFormat.webp) {
    return null;
  }
  final img.Image? decoded = _decodeRasterImage(asset);
  if (decoded == null) return null;
  final bool hasAlpha = _imageHasRealAlpha(decoded);
  final img.Image encodeSource = (!hasAlpha && decoded.numChannels == 4)
      ? decoded.convert(numChannels: 3)
      : decoded;

  final List<_ImageCandidate> candidates = _buildImageCandidates(
    asset,
    encodeSource,
    hasAlpha: hasAlpha,
    strippedAlpha: !hasAlpha && decoded.numChannels == 4,
    index: index,
    state: state,
  );
  _ImageCandidate? best;
  int bestLength = asset.bytes.length;
  for (final _ImageCandidate c in candidates) {
    if (c.bytes.isNotEmpty && c.bytes.length < bestLength) {
      best = c;
      bestLength = c.bytes.length;
    }
  }
  if (best == null) return null;
  return IrImageAsset(
    format: best.format,
    width: asset.width,
    height: asset.height,
    bytes: best.bytes,
    name: asset.name,
  );
}

IrImageAsset? _optimizeImageExplicitWebp(
  IrImageAsset asset,
  int index,
  _ImageOptState state,
) {
  if (asset.format == CodecImageFormat.webp) return null;
  final Uint8List? inputBytes = _prepareWebpSourceBytes(asset);
  if (inputBytes == null) return null;
  final String ext = asset.format == CodecImageFormat.jpeg ? 'jpg' : 'png';
  final (_CliStatus status, Uint8List? outBytes) =
      _encodeWebpCli(inputBytes, ext, index, state);
  if (status == _CliStatus.missingTools) {
    state.warnings?.add(
      'WebP re-encoding requested (--image-format=webp), but neither '
      '"${state.tools.cwebpExecutable}" nor "${state.tools.magickExecutable}" '
      'was found on PATH; keeping original embedded images.',
    );
    state.abortAll = true;
    return null;
  }
  if (status != _CliStatus.encoded ||
      outBytes == null ||
      outBytes.isEmpty ||
      outBytes.length >= asset.bytes.length) {
    return null;
  }
  return IrImageAsset(
    format: CodecImageFormat.webp,
    width: asset.width,
    height: asset.height,
    bytes: outBytes,
    name: asset.name,
  );
}

Uint8List? _prepareWebpSourceBytes(IrImageAsset asset) {
  if (asset.format == CodecImageFormat.png ||
      asset.format == CodecImageFormat.jpeg) {
    return asset.bytes;
  }
  if (asset.format == CodecImageFormat.rgba8888) {
    final img.Image? decoded = _decodeRasterImage(asset);
    if (decoded == null) return null;
    return Uint8List.fromList(img.encodePng(decoded, level: 1));
  }
  return null;
}

List<_ImageCandidate> _buildImageCandidates(
  IrImageAsset asset,
  img.Image encodeSource, {
  required bool hasAlpha,
  required bool strippedAlpha,
  required int index,
  required _ImageOptState state,
}) {
  final List<_ImageCandidate> out = <_ImageCandidate>[];
  switch (state.format) {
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
        index: index,
        state: state,
      );
    case EmbeddedImageFormat.original:
    case EmbeddedImageFormat.webp:
      break;
  }
  return out;
}

void _addAutoImageCandidates(
  List<_ImageCandidate> out,
  IrImageAsset asset,
  img.Image encodeSource, {
  required bool hasAlpha,
  required bool strippedAlpha,
  required int index,
  required _ImageOptState state,
}) {
  Uint8List? encodedPng;
  bool webpEncoded = false;
  if (!state.webpToolsMissing) {
    final String ext = _kImageExts[asset.format] ?? 'png';
    Uint8List srcBytes = asset.bytes;
    if (asset.format == CodecImageFormat.rgba8888) {
      encodedPng = Uint8List.fromList(img.encodePng(encodeSource, level: 6));
      out.add(_ImageCandidate(CodecImageFormat.png, encodedPng));
      srcBytes = encodedPng;
    }
    final (_CliStatus status, Uint8List? webpBytes) =
        _encodeWebpCli(srcBytes, ext, index, state);
    if (status == _CliStatus.missingTools) {
      state.webpToolsMissing = true;
    } else if (status == _CliStatus.encoded && webpBytes != null) {
      out.add(_ImageCandidate(CodecImageFormat.webp, webpBytes));
      webpEncoded = true;
    }
  }
  if (!hasAlpha && asset.format != CodecImageFormat.jpeg) {
    out.add(_ImageCandidate(
      CodecImageFormat.jpeg,
      Uint8List.fromList(img.encodeJpg(encodeSource, quality: state.quality)),
    ));
  }
  final bool shouldTryPng = encodedPng == null &&
      (asset.format == CodecImageFormat.rgba8888 ||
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

(_CliStatus, Uint8List?) _encodeWebpCli(
  Uint8List sourceBytes,
  String ext,
  int index,
  _ImageOptState state,
) {
  final Directory tmpDir = state.ensureTmpDir();
  final File inFile = File('${tmpDir.path}/in_$index.$ext')
    ..writeAsBytesSync(sourceBytes);
  final File outFile = File('${tmpDir.path}/out_$index.webp');
  if (outFile.existsSync()) outFile.deleteSync();
  final int q = state.quality;
  final String method = q <= 80 ? '6' : '4';
  final List<String> cwebpArgs = q >= 100
      ? <String>[
          '-quiet',
          '-lossless',
          '-z',
          '9',
          inFile.path,
          '-o',
          outFile.path,
        ]
      : <String>[
          '-quiet',
          '-q',
          '$q',
          '-m',
          method,
          inFile.path,
          '-o',
          outFile.path,
        ];
  final _CliStatus cwebpStatus = _runCli(
    state.tools.cwebpExecutable,
    cwebpArgs,
    outFile,
  );
  if (cwebpStatus != _CliStatus.missingTools) {
    return (
      cwebpStatus,
      cwebpStatus == _CliStatus.encoded ? outFile.readAsBytesSync() : null,
    );
  }
  final List<String> magickArgs = q >= 100
      ? <String>[inFile.path, '-define', 'webp:lossless=true', outFile.path]
      : <String>[inFile.path, '-quality', '$q', outFile.path];
  final _CliStatus magickStatus = _runCli(
    state.tools.magickExecutable,
    magickArgs,
    outFile,
  );
  return (
    magickStatus,
    magickStatus == _CliStatus.encoded ? outFile.readAsBytesSync() : null,
  );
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
) {
  switch (requested) {
    case EmbeddedAudioFormat.original:
      return null;
    case EmbeddedAudioFormat.auto:
      return (source == CodecAudioFormat.wav || source == CodecAudioFormat.flac)
          ? CodecAudioFormat.mp3
          : null;
    case EmbeddedAudioFormat.mp3:
      return source == CodecAudioFormat.mp3 ? null : CodecAudioFormat.mp3;
    case EmbeddedAudioFormat.ogg:
      return source == CodecAudioFormat.ogg ? null : CodecAudioFormat.ogg;
  }
}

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
  CodecAudioFormat targetFormat,
  int bitrateKbps,
) {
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
      state.format == EmbeddedAudioFormat.ogg) {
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

_FontUsageAnalysis _analyzeFontUsage(IrDocument doc) {
  final Set<String> dynamicFamilies = <String>{};
  bool skipAll = false;
  for (final IrDataBind db in doc.dataBindings) {
    if (db.targetKind != DataBindTargetKind.textRun) continue;
    if (db.targetId < 0 || db.targetId >= doc.textConfigs.length) {
      skipAll = true;
      break;
    }
    if (_markDynamicTextConfig(doc.textConfigs[db.targetId], dynamicFamilies)) {
      skipAll = true;
      break;
    }
  }
  final Map<String, Set<int>> codePoints = <String, Set<int>>{};
  if (!skipAll) {
    _collectStaticTextConfigRunes(doc.textConfigs, codePoints);
    _collectAnimatedTextTrackRunes(doc, codePoints);
  }
  return _FontUsageAnalysis(
    skipAll: skipAll,
    dynamicFamilies: dynamicFamilies,
    codePointsByFamily: codePoints,
  );
}

bool _markDynamicTextConfig(IrTextConfig tc, Set<String> dynamicFamilies) {
  bool sawAnyFamily = false;
  if (tc.fontFamily != null && tc.fontFamily!.isNotEmpty) {
    dynamicFamilies.add(tc.fontFamily!);
    sawAnyFamily = true;
  }
  for (final IrTextRun run in tc.runs) {
    final String? fam = run.fontFamily ?? tc.fontFamily;
    if (fam == null || fam.isEmpty) return true;
    dynamicFamilies.add(fam);
    sawAnyFamily = true;
  }
  return !sawAnyFamily;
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
// Shared CLI Runner
// ---------------------------------------------------------------------------

_CliStatus _runCli(String executable, List<String> args, File outFile) {
  try {
    final ProcessResult r = Process.runSync(executable, args);
    return (r.exitCode == 0 && outFile.existsSync())
        ? _CliStatus.encoded
        : _CliStatus.failed;
  } on ProcessException {
    return _CliStatus.missingTools;
  }
}
