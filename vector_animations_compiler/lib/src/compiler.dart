// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// High-level compiler facade orchestrating format detection, frontend
/// parsing, IR optimization, automatic backend selection, and emission for:
/// - VANIM binaries (`.vanim`, consumed by `package:vector_animations`)
/// - Flutter RuntimeEffect GLSL shaders (`.frag`, consumed by
///   `package:vector_animations_glsl`)
/// - Flutter GPU compute binaries (`.vgpu`, consumed by
///   `package:vector_animations_gpu`).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_animations_codec/vector_animations_codec.dart'
    show CodecImageFormat;

import 'backend/codec_emitter.dart';
import 'backend/flutter_gpu_backend.dart';
import 'backend/glsl_shader_backend.dart';
import 'backend_selector.dart';
import 'frontends/lottie_frontend.dart';
import 'frontends/rive_frontend.dart';
import 'frontends/svg_frontend.dart';
import 'frontends/svga_frontend.dart';
import 'ir/ir.dart';
import 'optimizer/optimization_config.dart';
import 'optimizer/optimizer.dart';

/// Supported output compilation targets.
enum OutputFormat {
  /// Compact binary `.vanim` stream consumed by `CompiledAnimation` /
  /// `VectorAnimation` (`package:vector_animations`).
  vanim,

  /// Self-contained Flutter RuntimeEffect GLSL fragment shader (`.frag`)
  /// consumed by `ui.FragmentProgram.fromAsset` / `VectorAnimationShader`
  /// (`package:vector_animations_glsl`).
  glslShader,

  /// Pre-tessellated GPU-compute binary (`.vgpu`) consumed by Flutter GPU
  /// (`FlutterGpuAnimation` / `FlutterGpuAnimationWidget` in
  /// `package:vector_animations_gpu`).
  flutterGpu,
}

/// Supported input vector animation formats.
enum InputAnimationFormat {
  /// Animated SVG 1.1 with SMIL elements (`.svg`).
  svg,

  /// SVGA 2.0 zlib-compressed Protobuf animation (`.svga`).
  svga,

  /// Lottie JSON animation (`.json`).
  lottieJson,

  /// dotLottie v1/v2 ZIP archive (`.lottie` or Lottie `.zip`).
  dotLottie,

  /// Telegram Animated Sticker (`.tgs` — gzip-compressed Lottie JSON).
  tgs,

  /// Rive binary animation (`.riv`).
  rive,
}

/// Output produced by [VectorAnimationCompiler].
final class CompilationResult {
  /// Creates a [CompilationResult].
  const CompilationResult({
    required this.format,
    required this.ir,
    required this.report,
    required this.bytes,
    required this.inputByteLength,
    this.warnings = const <String>[],
  });

  /// Detected or specified input format.
  final InputAnimationFormat format;

  /// Optimized Intermediate Representation.
  final IrDocument ir;

  /// Pass-by-pass optimization metrics.
  final OptimizationReport report;

  /// Encoded VANIM binary stream.
  final Uint8List bytes;

  /// Original input payload byte length.
  final int inputByteLength;

  /// Advisory compiler warnings emitted during compilation (for example,
  /// missing external `cwebp`/`magick` tools when WebP conversion is requested).
  final List<String> warnings;

  /// Compression ratio (`bytes.length / inputByteLength`).
  double get sizeRatio =>
      inputByteLength > 0 ? bytes.length / inputByteLength : 1.0;
}

/// Output produced by [VectorAnimationCompiler.compileBytesToGlsl].
final class GlslCompilationResult {
  /// Creates a [GlslCompilationResult].
  const GlslCompilationResult({
    required this.format,
    required this.ir,
    required this.report,
    required this.shader,
    required this.inputByteLength,
  });

  /// Detected or specified input format.
  final InputAnimationFormat format;

  /// Optimized Intermediate Representation.
  final IrDocument ir;

  /// Pass-by-pass optimization metrics.
  final OptimizationReport report;

  /// Generated Flutter GLSL fragment shader output and metadata.
  final GlslShaderOutput shader;

  /// Original input payload byte length.
  final int inputByteLength;

  /// UTF-8 encoded `.frag` bytes.
  Uint8List get bytes => Uint8List.fromList(utf8.encode(shader.glslSource));
}

/// Output produced by [VectorAnimationCompiler.compileBytesToFlutterGpu].
final class FlutterGpuCompilationResult {
  /// Creates a [FlutterGpuCompilationResult].
  const FlutterGpuCompilationResult({
    required this.format,
    required this.ir,
    required this.report,
    required this.gpu,
    required this.inputByteLength,
  });

  /// Detected or specified input format.
  final InputAnimationFormat format;

  /// Optimized Intermediate Representation.
  final IrDocument ir;

  /// Pass-by-pass optimization metrics.
  final OptimizationReport report;

  /// Generated `.vgpu` payload and statistics.
  final FlutterGpuOutput gpu;

  /// Original input payload byte length.
  final int inputByteLength;

  /// Encoded `.vgpu` binary bytes.
  Uint8List get bytes => gpu.bytes;
}

/// Output produced by [VectorAnimationCompiler.compileBytesAuto].
final class AutoCompilationResult {
  /// Creates an [AutoCompilationResult].
  const AutoCompilationResult({
    required this.selection,
    required this.bytes,
    required this.fileExtension,
    this.vanim,
    this.glsl,
    this.flutterGpu,
  });

  /// Backend selection decision, metrics, and cost estimates.
  final BackendSelectionResult selection;

  /// Final compiled artifact bytes (`.vanim`, UTF-8 `.frag`, or `.vgpu`).
  final Uint8List bytes;

  /// Recommended output file extension (`vanim`, `frag`, or `vgpu`).
  final String fileExtension;

  /// Populated when [OutputFormat.vanim] is selected.
  final CompilationResult? vanim;

  /// Populated when [OutputFormat.glslShader] is selected.
  final GlslCompilationResult? glsl;

  /// Populated when [OutputFormat.flutterGpu] is selected.
  final FlutterGpuCompilationResult? flutterGpu;

  /// Optimized IR from whichever target backend was selected.
  IrDocument get ir => (vanim?.ir ?? glsl?.ir ?? flutterGpu?.ir)!;

  /// Optimization report from whichever target backend was selected.
  OptimizationReport get report =>
      (vanim?.report ?? glsl?.report ?? flutterGpu?.report)!;

  /// Advisory compiler/backend warnings from whichever target was selected.
  List<String> get warnings =>
      vanim?.warnings ??
      glsl?.shader.warnings ??
      flutterGpu?.gpu.warnings ??
      const <String>[];
}

/// Compiles Animated SVG, SVGA, Lottie/dotLottie/TGS, and Rive files into
/// optimized VANIM binary streams (`package:vector_animations`), Flutter GLSL
/// fragment shaders (`package:vector_animations_glsl`), or Flutter GPU `.vgpu`
/// binaries (`package:vector_animations_gpu`).
final class VectorAnimationCompiler {
  /// Creates a [VectorAnimationCompiler].
  const VectorAnimationCompiler({
    this.svgFrontend = const SvgAnimationFrontend(),
    this.svgaFrontend = const SvgaFrontend(),
    this.lottieFrontend = const LottieFrontend(),
    this.riveFrontend = const RiveFrontend(),
    this.emitter = const CodecEmitter(),
    this.glslBackend = const GlslShaderBackend(),
    this.flutterGpuBackend = const FlutterGpuBackend(),
  });

  /// Animated SVG frontend.
  final SvgAnimationFrontend svgFrontend;

  /// SVGA 2.0 frontend.
  final SvgaFrontend svgaFrontend;

  /// Lottie & dotLottie frontend.
  final LottieFrontend lottieFrontend;

  /// Rive `.riv` frontend.
  final RiveFrontend riveFrontend;

  /// VANIM binary emitter.
  final CodecEmitter emitter;

  /// Flutter GLSL fragment shader backend.
  final GlslShaderBackend glslBackend;

  /// Flutter GPU (`.vgpu`) backend.
  final FlutterGpuBackend flutterGpuBackend;

  /// Returns backend-aware optimization passes tailored to [target].
  ///
  /// When [goal] is [OptimizationGoal.none], all passes (including
  /// `enableStaticSiblingCoalescing` and `pruneUnusedArtboards`) remain disabled.
  static OptimizationConfig resolveTargetConfig(
    OptimizationGoal goal,
    OutputFormat target,
  ) {
    final OptimizationConfig base = OptimizationConfig.forGoal(goal);
    if (goal == OptimizationGoal.none) return base;
    return switch (target) {
      // VANIM benefits from coalescing consecutive disjoint static same-paint
      // siblings into a single compound Canvas.drawPath.
      OutputFormat.vanim => base.copyWith(
          enableStaticSiblingCoalescing: true,
        ),
      // GLSL must preserve analytic parametric primitives (sdRRect/sdEllipse)
      // instead of baking them into 32-80 segment loops, and must keep sibling
      // shapes separate for per-shape AABB & 8x8 tile-grid culling.
      OutputFormat.glslShader => base.copyWith(
          enableStaticParametricBaking: false,
          enableStaticSubtreeAnalysis: false,
          enableStaticSiblingCoalescing: false,
        ),
      // Flutter GPU tessellates primitives directly at exact chord tolerance
      // and prefers separate contours for AOT ear-clipping & static batching.
      // It always renders only the selected root composition (+ nested precomps),
      // so unused sibling artboards and their unreferenced images are pruned.
      OutputFormat.flutterGpu => base.copyWith(
          enableStaticParametricBaking: false,
          enableStaticSubtreeAnalysis: false,
          enableStaticSiblingCoalescing: false,
          pruneUnusedArtboards: true,
        ),
    };
  }

  static const List<int> _kRiveMagic = <int>[0x52, 0x49, 0x56, 0x45];
  static const List<int> _kGzipMagic = <int>[0x1F, 0x8B];
  static const List<int> _kZipLocalMagic = <int>[0x50, 0x4B, 0x03, 0x04];
  static const List<int> _kZipCdMagic = <int>[0x50, 0x4B, 0x01, 0x02];
  static const List<int> _kZipEocdMagic = <int>[0x50, 0x4B, 0x05, 0x06];
  static const List<int> _kUtf8Bom = <int>[0xEF, 0xBB, 0xBF];

  static const Map<String, InputAnimationFormat> _kExtensionFormats =
      <String, InputAnimationFormat>{
    '.riv': InputAnimationFormat.rive,
    '.svga': InputAnimationFormat.svga,
    '.tgs': InputAnimationFormat.tgs,
    '.lottie': InputAnimationFormat.dotLottie,
    '.zip': InputAnimationFormat.dotLottie,
    '.svg': InputAnimationFormat.svg,
    '.json': InputAnimationFormat.lottieJson,
  };

  static bool _hasMagic(Uint8List bytes, int offset, List<int> magic) {
    if (offset < 0 || offset + magic.length > bytes.length) return false;
    for (int i = 0; i < magic.length; i++) {
      if (bytes[offset + i] != magic[i]) return false;
    }
    return true;
  }

  /// Validates an RFC 1950 zlib header (`CMF`/`FLG`) without preset dictionary,
  /// avoiding false positives on plain ASCII text starting with `'x'` (`0x78`).
  static bool _looksLikeZlibHeader(Uint8List bytes) {
    if (bytes.length < 2) return false;
    final int cmf = bytes[0];
    final int flg = bytes[1];
    final int cm = cmf & 0x0F;
    final int cinfo = (cmf >> 4) & 0x0F;
    if (cm != 8 || cinfo > 7) return false;
    if ((flg & 0x20) != 0) return false; // FDICT unused by SVGA
    return ((cmf << 8) | flg) % 31 == 0;
  }

  static int _readU16Le(Uint8List b, int off) => b[off] | (b[off + 1] << 8);

  static int _readU32Le(Uint8List b, int off) =>
      b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24);

  static bool _zipNameIsMovieSpec(Uint8List bytes, int nameOff, int nameLen) {
    if (nameLen <= 0 || nameOff + nameLen > bytes.length) return false;
    final String rawName = utf8.decode(
      Uint8List.sublistView(bytes, nameOff, nameOff + nameLen),
      allowMalformed: true,
    );
    final String norm = rawName.replaceAll('\\', '/');
    return norm == 'movie.spec' || norm.endsWith('/movie.spec');
  }

  static bool? _scanZipCentralDirectory(Uint8List bytes) {
    final int len = bytes.length;
    final int minEocd = math.max(0, len - 22 - 65535);
    int? cdStart;
    int cdEnd = 0;
    for (int eocd = len - 22; eocd >= minEocd; eocd--) {
      if (!_hasMagic(bytes, eocd, _kZipEocdMagic)) continue;
      final int cdSize = _readU32Le(bytes, eocd + 12);
      final int cdOffset = _readU32Le(bytes, eocd + 16);
      if (cdOffset >= 0 && cdSize >= 0 && cdOffset + cdSize <= len) {
        cdStart = cdOffset;
        cdEnd = cdOffset + cdSize;
        break;
      }
    }
    if (cdStart == null) return null;
    int pos = cdStart;
    while (pos + 46 <= cdEnd && _hasMagic(bytes, pos, _kZipCdMagic)) {
      final int nameLen = _readU16Le(bytes, pos + 28);
      final int extraLen = _readU16Le(bytes, pos + 30);
      final int commentLen = _readU16Le(bytes, pos + 32);
      if (pos + 46 + nameLen > cdEnd) break;
      if (_zipNameIsMovieSpec(bytes, pos + 46, nameLen)) return true;
      pos += 46 + nameLen + extraLen + commentLen;
    }
    return false;
  }

  static bool _scanZipLocalHeaders(Uint8List bytes) {
    final int len = bytes.length;
    int pos = 0;
    while (pos + 30 <= len && _hasMagic(bytes, pos, _kZipLocalMagic)) {
      final int flags = _readU16Le(bytes, pos + 6);
      final int compSize = _readU32Le(bytes, pos + 18);
      final int nameLen = _readU16Le(bytes, pos + 26);
      final int extraLen = _readU16Le(bytes, pos + 28);
      if (pos + 30 + nameLen > len) break;
      if (_zipNameIsMovieSpec(bytes, pos + 30, nameLen)) return true;
      if ((flags & 0x08) != 0) {
        break; // Streaming data descriptor; sizes unknown
      }
      final int nextPos = pos + 30 + nameLen + extraLen + compSize;
      if (nextPos <= pos || nextPos > len) break;
      pos = nextPos;
    }
    return false;
  }

  /// Scans ZIP directory entry names directly (without decompressing entries)
  /// to detect SVGA 1.x archives containing `movie.spec`.
  static bool _zipContainsMovieSpec(Uint8List bytes) {
    if (bytes.length < 22) return false;
    return _scanZipCentralDirectory(bytes) ?? _scanZipLocalHeaders(bytes);
  }

  static String _decodeUtf8(Uint8List bytes, {bool allowMalformed = false}) {
    final Uint8List view = _hasMagic(bytes, 0, _kUtf8Bom)
        ? Uint8List.sublistView(bytes, 3)
        : bytes;
    return utf8.decode(view, allowMalformed: allowMalformed);
  }

  /// Auto-detects the input format from [bytes] and optional [filenameHint].
  InputAnimationFormat detectFormat(Uint8List bytes, {String? filenameHint}) {
    if (_hasMagic(bytes, 0, _kRiveMagic)) {
      return InputAnimationFormat.rive;
    }
    // Gzip header (0x1F 0x8B): Telegram Animated Sticker (.tgs)
    if (_hasMagic(bytes, 0, _kGzipMagic)) {
      return InputAnimationFormat.tgs;
    }
    // ZIP container (PK\x03\x04): distinguish SVGA 1.x (`movie.spec`) from
    // dotLottie v1/v2 / Lottie ZIP archives without decompressing entries.
    if (_hasMagic(bytes, 0, _kZipLocalMagic)) {
      return _zipContainsMovieSpec(bytes)
          ? InputAnimationFormat.svga
          : InputAnimationFormat.dotLottie;
    }
    if (_looksLikeZlibHeader(bytes)) {
      return InputAnimationFormat.svga;
    }

    if (filenameHint != null) {
      final int dot = filenameHint.lastIndexOf('.');
      if (dot >= 0) {
        final InputAnimationFormat? extFmt =
            _kExtensionFormats[filenameHint.substring(dot).toLowerCase()];
        if (extFmt != null) return extFmt;
      }
    }

    // Sniff UTF-8 prefix (stripping optional UTF-8 BOM)
    final int prefixLen = math.min(bytes.length, 259);
    final String head = _decodeUtf8(
      Uint8List.sublistView(bytes, 0, prefixLen),
      allowMalformed: true,
    ).trimLeft();
    if (head.startsWith('{')) return InputAnimationFormat.lottieJson;
    if (head.startsWith('<')) return InputAnimationFormat.svg;

    throw const FormatException(
      'Unable to auto-detect input vector animation format.',
    );
  }

  GlslShaderBackend _resolveGlslBackend(GlslShaderOptions? options) =>
      options != null ? GlslShaderBackend(options: options) : glslBackend;

  FlutterGpuBackend _resolveFlutterGpuBackend(FlutterGpuOptions? options) =>
      options != null ? FlutterGpuBackend(options: options) : flutterGpuBackend;

  IrDocument _parseToIr(
    Uint8List bytes,
    InputAnimationFormat fmt, {
    String? dotLottieAnimationId,
    String? dotLottieThemeId,
    String? artboardName,
    bool pruneUnusedArtboards = false,
    bool enableNativeSkins = true,
    bool includeAudio = true,
  }) =>
      switch (fmt) {
        InputAnimationFormat.svg => svgFrontend.compile(_decodeUtf8(bytes)),
        InputAnimationFormat.svga =>
          svgaFrontend.compile(bytes, includeAudio: includeAudio),
        InputAnimationFormat.lottieJson => lottieFrontend.compileJson(
            _decodeUtf8(bytes),
            includeAudio: includeAudio,
          ),
        InputAnimationFormat.dotLottie => lottieFrontend.compileDotLottie(
            bytes,
            animationId: dotLottieAnimationId,
            themeId: dotLottieThemeId,
            includeAudio: includeAudio,
          ),
        InputAnimationFormat.tgs =>
          lottieFrontend.compileTgs(bytes, includeAudio: includeAudio),
        InputAnimationFormat.rive => riveFrontend.compile(
            bytes,
            enableNativeSkins: enableNativeSkins,
            artboardName: artboardName,
            pruneUnusedArtboards: pruneUnusedArtboards,
            includeAudio: includeAudio,
          ),
      };

  ({
    InputAnimationFormat format,
    OptimizationConfig config,
    IrDocument ir,
    OptimizationReport report,
  }) _prepareOptimizedIr(
    Uint8List bytes, {
    required OptimizationConfig baseConfig,
    required bool enableNativeSkins,
    bool includeAudio = true,
    InputAnimationFormat? format,
    String? filenameHint,
    String? dotLottieAnimationId,
    String? dotLottieThemeId,
    String? artboardName,
    bool? pruneUnusedArtboards,
  }) {
    final InputAnimationFormat fmt =
        format ?? detectFormat(bytes, filenameHint: filenameHint);
    final OptimizationConfig cfg = pruneUnusedArtboards == null
        ? baseConfig
        : baseConfig.copyWith(pruneUnusedArtboards: pruneUnusedArtboards);
    final IrDocument ir = _parseToIr(
      bytes,
      fmt,
      dotLottieAnimationId: dotLottieAnimationId,
      dotLottieThemeId: dotLottieThemeId,
      artboardName: artboardName,
      pruneUnusedArtboards: cfg.pruneUnusedArtboards,
      enableNativeSkins: enableNativeSkins,
      includeAudio: includeAudio,
    );
    final OptimizationReport report = IrOptimizer(cfg).optimize(ir);
    return (format: fmt, config: cfg, ir: ir, report: report);
  }

  FlutterGpuOutput _emitFlutterGpu(
    IrDocument ir,
    OptimizationConfig cfg,
    FlutterGpuOptions? options,
  ) {
    final List<String> webpWarnings = <String>[];
    if (cfg.embeddedImageFormat == EmbeddedImageFormat.webp) {
      reencodeEmbeddedImagesToWebp(
        ir,
        quality: cfg.embeddedImageQuality,
        warnings: webpWarnings,
      );
    }
    final FlutterGpuOutput gpu = _resolveFlutterGpuBackend(options).emit(ir);
    if (webpWarnings.isNotEmpty) {
      gpu.warnings.addAll(webpWarnings);
    }
    return gpu;
  }

  /// Compiles raw input [bytes] into an optimized VANIM binary stream (or a
  /// UTF-8 GLSL fragment shader / `.vgpu` binary when [outputFormat] is
  /// [OutputFormat.glslShader] / [OutputFormat.flutterGpu]).
  CompilationResult compileBytes(
    Uint8List bytes, {
    InputAnimationFormat? format,
    String? filenameHint,
    String? dotLottieAnimationId,
    String? dotLottieThemeId,
    String? artboardName,
    bool? pruneUnusedArtboards,
    bool includeAudio = true,
    OptimizationConfig? optimization,
    OptimizationGoal goal = OptimizationGoal.balanced,
    OutputFormat outputFormat = OutputFormat.vanim,
    GlslShaderOptions? glslOptions,
    FlutterGpuOptions? flutterGpuOptions,
  }) {
    final (
      format: InputAnimationFormat resolvedFormat,
      config: OptimizationConfig cfg,
      :IrDocument ir,
      :OptimizationReport report,
    ) = _prepareOptimizedIr(
      bytes,
      baseConfig: optimization ?? resolveTargetConfig(goal, outputFormat),
      enableNativeSkins: outputFormat != OutputFormat.glslShader,
      includeAudio: includeAudio && outputFormat == OutputFormat.vanim,
      format: format,
      filenameHint: filenameHint,
      dotLottieAnimationId: dotLottieAnimationId,
      dotLottieThemeId: dotLottieThemeId,
      artboardName: artboardName,
      pruneUnusedArtboards: pruneUnusedArtboards,
    );

    final List<String> warnings = <String>[];
    if (outputFormat != OutputFormat.glslShader &&
        cfg.embeddedImageFormat == EmbeddedImageFormat.webp) {
      reencodeEmbeddedImagesToWebp(
        ir,
        quality: cfg.embeddedImageQuality,
        warnings: warnings,
      );
    }
    final Uint8List outBytes;
    switch (outputFormat) {
      case OutputFormat.vanim:
        outBytes = emitter.emitBytes(ir);
      case OutputFormat.glslShader:
        final GlslShaderOutput shader =
            _resolveGlslBackend(glslOptions).emit(ir);
        warnings.addAll(shader.warnings);
        outBytes = Uint8List.fromList(utf8.encode(shader.glslSource));
      case OutputFormat.flutterGpu:
        final FlutterGpuOutput gpu =
            _resolveFlutterGpuBackend(flutterGpuOptions).emit(ir);
        warnings.addAll(gpu.warnings);
        outBytes = gpu.bytes;
    }

    return CompilationResult(
      format: resolvedFormat,
      ir: ir,
      report: report,
      bytes: outBytes,
      inputByteLength: bytes.length,
      warnings: warnings,
    );
  }

  /// Compiles raw input [bytes] into a pre-tessellated Flutter GPU `.vgpu`
  /// binary (`package:vector_animations_gpu`) along with draw-call and buffer
  /// metadata.
  FlutterGpuCompilationResult compileBytesToFlutterGpu(
    Uint8List bytes, {
    InputAnimationFormat? format,
    String? filenameHint,
    String? dotLottieAnimationId,
    String? dotLottieThemeId,
    String? artboardName,
    bool? pruneUnusedArtboards,
    OptimizationConfig? optimization,
    OptimizationGoal goal = OptimizationGoal.balanced,
    FlutterGpuOptions? flutterGpuOptions,
  }) {
    final (
      format: InputAnimationFormat resolvedFormat,
      config: OptimizationConfig cfg,
      :IrDocument ir,
      :OptimizationReport report,
    ) = _prepareOptimizedIr(
      bytes,
      baseConfig:
          optimization ?? resolveTargetConfig(goal, OutputFormat.flutterGpu),
      enableNativeSkins: true,
      includeAudio: false,
      format: format,
      filenameHint: filenameHint,
      dotLottieAnimationId: dotLottieAnimationId,
      dotLottieThemeId: dotLottieThemeId,
      artboardName: artboardName,
      pruneUnusedArtboards: pruneUnusedArtboards,
    );
    final FlutterGpuOutput gpu = _emitFlutterGpu(ir, cfg, flutterGpuOptions);

    return FlutterGpuCompilationResult(
      format: resolvedFormat,
      ir: ir,
      report: report,
      gpu: gpu,
      inputByteLength: bytes.length,
    );
  }

  /// Compiles raw input [bytes] into a Flutter `FragmentProgram`-compatible
  /// GLSL fragment shader (`package:vector_animations_glsl`) along with shader
  /// complexity metadata and warnings.
  GlslCompilationResult compileBytesToGlsl(
    Uint8List bytes, {
    InputAnimationFormat? format,
    String? filenameHint,
    String? dotLottieAnimationId,
    String? dotLottieThemeId,
    String? artboardName,
    bool? pruneUnusedArtboards,
    OptimizationConfig? optimization,
    OptimizationGoal goal = OptimizationGoal.balanced,
    GlslShaderOptions? glslOptions,
  }) {
    final (
      format: InputAnimationFormat resolvedFormat,
      :IrDocument ir,
      :OptimizationReport report,
      config: _,
    ) = _prepareOptimizedIr(
      bytes,
      baseConfig:
          optimization ?? resolveTargetConfig(goal, OutputFormat.glslShader),
      enableNativeSkins: false,
      includeAudio: false,
      format: format,
      filenameHint: filenameHint,
      dotLottieAnimationId: dotLottieAnimationId,
      dotLottieThemeId: dotLottieThemeId,
      artboardName: artboardName,
      pruneUnusedArtboards: pruneUnusedArtboards,
    );

    // GLSL shaders are pure-procedural and never embed raster images; skip
    // WebP re-encoding even if requested in [optimization].
    final GlslShaderOutput shader = _resolveGlslBackend(glslOptions).emit(ir);

    return GlslCompilationResult(
      format: resolvedFormat,
      ir: ir,
      report: report,
      shader: shader,
      inputByteLength: bytes.length,
    );
  }

  /// Compiles a dotLottie v1/v2 `.lottie` archive directly.
  CompilationResult compileDotLottie(
    Uint8List lottieZipBytes, {
    String? animationId,
    String? themeId,
    bool includeAudio = true,
    OptimizationGoal goal = OptimizationGoal.balanced,
    OptimizationConfig? optimization,
  }) =>
      compileBytes(
        lottieZipBytes,
        format: InputAnimationFormat.dotLottie,
        dotLottieAnimationId: animationId,
        dotLottieThemeId: themeId,
        includeAudio: includeAudio,
        goal: goal,
        optimization: optimization,
      );

  /// Compiles a Telegram Animated Sticker (`.tgs`) directly.
  CompilationResult compileTgs(
    Uint8List tgsBytes, {
    bool includeAudio = true,
    OptimizationGoal goal = OptimizationGoal.balanced,
    OptimizationConfig? optimization,
  }) =>
      compileBytes(
        tgsBytes,
        format: InputAnimationFormat.tgs,
        includeAudio: includeAudio,
        goal: goal,
        optimization: optimization,
      );

  /// Compiles an Animated SVG string directly.
  CompilationResult compileSvg(
    String svgSource, {
    OptimizationGoal goal = OptimizationGoal.balanced,
    OptimizationConfig? optimization,
  }) =>
      compileBytes(
        Uint8List.fromList(utf8.encode(svgSource)),
        format: InputAnimationFormat.svg,
        goal: goal,
        optimization: optimization,
      );

  /// Compiles a Lottie JSON string directly.
  CompilationResult compileLottieJson(
    String jsonSource, {
    bool includeAudio = true,
    OptimizationGoal goal = OptimizationGoal.balanced,
    OptimizationConfig? optimization,
  }) =>
      compileBytes(
        Uint8List.fromList(utf8.encode(jsonSource)),
        format: InputAnimationFormat.lottieJson,
        includeAudio: includeAudio,
        goal: goal,
        optimization: optimization,
      );

  /// Compiles an SVGA 2.0 binary payload directly.
  CompilationResult compileSvga(
    Uint8List svgaBytes, {
    bool includeAudio = true,
    OptimizationGoal goal = OptimizationGoal.balanced,
    OptimizationConfig? optimization,
  }) =>
      compileBytes(
        svgaBytes,
        format: InputAnimationFormat.svga,
        includeAudio: includeAudio,
        goal: goal,
        optimization: optimization,
      );

  /// Compiles a Rive `.riv` binary payload directly.
  CompilationResult compileRive(
    Uint8List rivBytes, {
    String? artboardName,
    bool? pruneUnusedArtboards,
    bool includeAudio = true,
    OptimizationGoal goal = OptimizationGoal.balanced,
    OptimizationConfig? optimization,
  }) =>
      compileBytes(
        rivBytes,
        format: InputAnimationFormat.rive,
        artboardName: artboardName,
        pruneUnusedArtboards: pruneUnusedArtboards,
        includeAudio: includeAudio,
        goal: goal,
        optimization: optimization,
      );

  OptimizationConfig _resolvePreSelectionConfig({
    required OptimizationGoal goal,
    OptimizationConfig? optimization,
    bool? pruneUnusedArtboards,
  }) {
    final OptimizationConfig base =
        optimization ?? OptimizationConfig.forGoal(goal);
    final OptimizationConfig neutral = optimization == null
        ? base.copyWith(
            enableStaticParametricBaking: false,
            enableStaticSiblingCoalescing: false,
          )
        : base;
    return pruneUnusedArtboards == null
        ? neutral
        : neutral.copyWith(pruneUnusedArtboards: pruneUnusedArtboards);
  }

  ({
    InputAnimationFormat format,
    OptimizationConfig config,
    IrDocument ir,
    OptimizationReport report,
  }) _preparePreSelectionIr(
    Uint8List inputBytes, {
    required OptimizationGoal goal,
    OptimizationConfig? optimization,
    bool? pruneUnusedArtboards,
    InputAnimationFormat? format,
    String? filenameHint,
    String? dotLottieAnimationId,
    String? dotLottieThemeId,
    String? artboardName,
    bool includeAudio = true,
  }) =>
      _prepareOptimizedIr(
        inputBytes,
        baseConfig: _resolvePreSelectionConfig(
          goal: goal,
          optimization: optimization,
          pruneUnusedArtboards: pruneUnusedArtboards,
        ),
        enableNativeSkins: true,
        includeAudio: includeAudio,
        format: format,
        filenameHint: filenameHint,
        dotLottieAnimationId: dotLottieAnimationId,
        dotLottieThemeId: dotLottieThemeId,
        artboardName: artboardName,
      );

  /// Analyzes [inputBytes] on post-optimization IR and recommends the optimal
  /// backend target under [context] using [BackendSelector] (`H-AUTO-1`).
  BackendSelectionResult selectBackend(
    Uint8List inputBytes, {
    InputAnimationFormat? format,
    String? filenameHint,
    String? dotLottieAnimationId,
    String? dotLottieThemeId,
    String? artboardName,
    bool? pruneUnusedArtboards,
    OptimizationConfig? optimization,
    OptimizationGoal goal = OptimizationGoal.balanced,
    SelectionContext context = const SelectionContext(),
    BackendSelector selector = const BackendSelector(),
  }) {
    final (:IrDocument ir, format: _, config: _, report: _) =
        _preparePreSelectionIr(
      inputBytes,
      goal: goal,
      optimization: optimization,
      pruneUnusedArtboards: pruneUnusedArtboards,
      format: format,
      filenameHint: filenameHint,
      dotLottieAnimationId: dotLottieAnimationId,
      dotLottieThemeId: dotLottieThemeId,
      artboardName: artboardName,
    );
    return selector.select(ir, context: context);
  }

  /// Parses [inputBytes] once, optimizes the IR, automatically selects the best
  /// target backend via [BackendSelector] on the post-optimization IR, and
  /// emits `.vanim`, `.frag`, or `.vgpu` (`H-AUTO-1`).
  AutoCompilationResult compileBytesAuto(
    Uint8List inputBytes, {
    InputAnimationFormat? format,
    String? filenameHint,
    String? dotLottieAnimationId,
    String? dotLottieThemeId,
    String? artboardName,
    bool? pruneUnusedArtboards,
    bool includeAudio = true,
    OptimizationConfig? optimization,
    OptimizationGoal goal = OptimizationGoal.balanced,
    SelectionContext context = const SelectionContext(),
    BackendSelector selector = const BackendSelector(),
    GlslShaderOptions? glslOptions,
    FlutterGpuOptions? flutterGpuOptions,
  }) {
    // Single parse + backend-neutral IR optimization before backend selection.
    final (
      format: InputAnimationFormat resolved,
      config: OptimizationConfig preCfg,
      :IrDocument ir,
      report: OptimizationReport initialReport,
    ) = _preparePreSelectionIr(
      inputBytes,
      goal: goal,
      optimization: optimization,
      pruneUnusedArtboards: pruneUnusedArtboards,
      format: format,
      filenameHint: filenameHint,
      dotLottieAnimationId: dotLottieAnimationId,
      dotLottieThemeId: dotLottieThemeId,
      artboardName: artboardName,
      includeAudio: includeAudio,
    );
    OptimizationReport report = initialReport;

    final BackendSelectionResult selection = selector.select(
      ir,
      context: context,
    );

    switch (selection.selected) {
      case OutputFormat.glslShader:
        // GLSL is pure-procedural: skip WebP re-encoding even if requested.
        final GlslShaderOutput shader =
            _resolveGlslBackend(glslOptions).emit(ir);
        final GlslCompilationResult r = GlslCompilationResult(
          format: resolved,
          ir: ir,
          report: report,
          shader: shader,
          inputByteLength: inputBytes.length,
        );
        return AutoCompilationResult(
          selection: selection,
          bytes: r.bytes,
          fileExtension: 'frag',
          glsl: r,
        );
      case OutputFormat.flutterGpu:
        final FlutterGpuOutput gpu =
            _emitFlutterGpu(ir, preCfg, flutterGpuOptions);
        final FlutterGpuCompilationResult r = FlutterGpuCompilationResult(
          format: resolved,
          ir: ir,
          report: report,
          gpu: gpu,
          inputByteLength: inputBytes.length,
        );
        return AutoCompilationResult(
          selection: selection,
          bytes: r.bytes,
          fileExtension: 'vgpu',
          flutterGpu: r,
        );
      case OutputFormat.vanim:
        // Apply VANIM-only static sibling coalescing when using a goal preset
        // (excluding OptimizationGoal.none) without re-parsing the input.
        if (optimization == null && goal != OptimizationGoal.none) {
          final OptimizationConfig coalesceCfg = preCfg.copyWith(
            enableConstantFolding: false,
            enableKeyframeReduction: false,
            enableOpacityPeephole: false,
            enableStaticParametricBaking: false,
            enableTransformFlattening: false,
            enableGroupCollapsing: false,
            enablePathSimplification: false,
            enableResourceDeduplication: false,
            enableStaticSiblingCoalescing: true,
          );
          final OptimizationReport postReport =
              IrOptimizer(coalesceCfg).optimize(ir);
          report = OptimizationReport(
            goal: report.goal,
            nodesBefore: report.nodesBefore,
            nodesAfter: postReport.nodesAfter,
            tracksBefore: report.tracksBefore,
            tracksAfter: postReport.tracksAfter,
            keyframesBefore: report.keyframesBefore,
            keyframesAfter: postReport.keyframesAfter,
            geometriesBefore: report.geometriesBefore,
            geometriesAfter: postReport.geometriesAfter,
            paintsBefore: report.paintsBefore,
            paintsAfter: postReport.paintsAfter,
            pathVerbsBefore: report.pathVerbsBefore,
            pathVerbsAfter: postReport.pathVerbsAfter,
            staticSubtreesTagged: postReport.staticSubtreesTagged,
            saveLayersEliminated: report.saveLayersEliminated,
            transformsFlattened: report.transformsFlattened,
            passesRun: <String>[
              ...report.passesRun,
              'StaticSiblingCoalescingPass',
            ],
          );
        }
        final List<String> warnings = <String>[];
        if (preCfg.embeddedImageFormat == EmbeddedImageFormat.webp) {
          reencodeEmbeddedImagesToWebp(
            ir,
            quality: preCfg.embeddedImageQuality,
            warnings: warnings,
          );
        }
        final Uint8List outBytes = emitter.emitBytes(ir);
        final CompilationResult r = CompilationResult(
          format: resolved,
          ir: ir,
          report: report,
          bytes: outBytes,
          inputByteLength: inputBytes.length,
          warnings: warnings,
        );
        return AutoCompilationResult(
          selection: selection,
          bytes: r.bytes,
          fileExtension: 'vanim',
          vanim: r,
        );
    }
  }

  static const Map<CodecImageFormat, String> _kWebpSourceExts =
      <CodecImageFormat, String>{
    CodecImageFormat.png: 'png',
    CodecImageFormat.jpeg: 'jpg',
  };

  /// Optionally re-encodes embedded PNG/JPEG raster assets in [doc] to WebP
  /// using native `cwebp` (falling back to ImageMagick `magick` if unavailable).
  /// Replaces an image's bytes ONLY when the WebP output is strictly smaller.
  ///
  /// Appends a diagnostic warning to [warnings] when neither `cwebp` nor
  /// `magick` is available on `PATH`.
  static void reencodeEmbeddedImagesToWebp(
    IrDocument doc, {
    required int quality,
    List<String>? warnings,
    String cwebpExecutable = 'cwebp',
    String magickExecutable = 'magick',
  }) {
    if (doc.images.isEmpty) return;
    final _WebpEncodeConfig cfg = _WebpEncodeConfig(
      quality: quality.clamp(0, 100),
      cwebpExecutable: cwebpExecutable,
      magickExecutable: magickExecutable,
    );
    Directory? tmpDir;
    try {
      for (int i = 0; i < doc.images.length; i++) {
        final IrImageAsset img = doc.images[i];
        final String? ext = _kWebpSourceExts[img.format];
        if (ext == null || img.bytes.length < 64) continue;
        tmpDir ??= Directory.systemTemp.createTempSync('vanim_webp_');
        final File inFile = File('${tmpDir.path}/in_$i.$ext')
          ..writeAsBytesSync(img.bytes);
        final File outFile = File('${tmpDir.path}/out_$i.webp');
        final _WebpEncodeStatus status =
            _encodeFileToWebp(inFile, outFile, cfg);
        if (status == _WebpEncodeStatus.missingTools) {
          warnings?.add(
            'WebP re-encoding requested (--image-format=webp), but neither '
            '"$cwebpExecutable" nor "$magickExecutable" was found on PATH; '
            'keeping original embedded images.',
          );
          return; // Neither cwebp nor magick installed; keep originals safely.
        }
        if (status != _WebpEncodeStatus.encoded) continue;
        final Uint8List webpBytes = outFile.readAsBytesSync();
        if (webpBytes.isNotEmpty && webpBytes.length < img.bytes.length) {
          doc.images[i] = IrImageAsset(
            format: CodecImageFormat.webp,
            width: img.width,
            height: img.height,
            bytes: webpBytes,
            name: img.name,
          );
        }
      }
    } finally {
      try {
        tmpDir?.deleteSync(recursive: true);
      } catch (_) {}
    }
  }
}

enum _WebpEncodeStatus { encoded, failed, missingTools }

final class _WebpEncodeConfig {
  const _WebpEncodeConfig({
    required this.quality,
    required this.cwebpExecutable,
    required this.magickExecutable,
  });

  final int quality;
  final String cwebpExecutable;
  final String magickExecutable;
}

_WebpEncodeStatus _encodeFileToWebp(
  File inFile,
  File outFile,
  _WebpEncodeConfig cfg,
) {
  final int q = cfg.quality;
  final List<String> cwebpArgs = q >= 100
      ? <String>[
          '-quiet',
          '-lossless',
          '-z',
          '9',
          inFile.path,
          '-o',
          outFile.path
        ]
      : <String>[
          '-quiet',
          '-q',
          '$q',
          '-m',
          '6',
          inFile.path,
          '-o',
          outFile.path
        ];
  try {
    final ProcessResult r = Process.runSync(cfg.cwebpExecutable, cwebpArgs);
    return (r.exitCode == 0 && outFile.existsSync())
        ? _WebpEncodeStatus.encoded
        : _WebpEncodeStatus.failed;
  } on ProcessException {
    final List<String> magickArgs = q >= 100
        ? <String>[inFile.path, '-define', 'webp:lossless=true', outFile.path]
        : <String>[inFile.path, '-quality', '$q', outFile.path];
    try {
      final ProcessResult r = Process.runSync(cfg.magickExecutable, magickArgs);
      return (r.exitCode == 0 && outFile.existsSync())
          ? _WebpEncodeStatus.encoded
          : _WebpEncodeStatus.failed;
    } on ProcessException {
      return _WebpEncodeStatus.missingTools;
    }
  }
}
