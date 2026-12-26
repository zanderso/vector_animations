// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// CLI and Flutter build-time asset transformer for `vector_animations_compiler`.
///
/// Supports standalone CLI invocation (`dart run vector_animations_compiler -i <in> -o <out>`)
/// as well as Flutter's `pubspec.yaml` asset transformation pipeline
/// (`--input=<src> --output=<dst> [args...]`, honoring exit codes and `stderr`
/// diagnostics).
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

const int _kExitUsage = 64;
const int _kExitDataErr = 65;
const int _kExitNoInput = 66;
const int _kExitCantCreat = 73;

void main(List<String> arguments) {
  final ArgParser parser = _buildArgParser();
  final ArgResults? args = _parseArgs(parser, arguments);
  if (args == null) return;

  final _CliRequest? req = _resolveCliRequest(parser, args);
  if (req == null) return;

  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  if (args.flag('list-animations')) {
    _runListAnimations(compiler, req);
    return;
  }

  try {
    final String outFmtOption = args.option('output-format') ?? 'vanim';
    if (outFmtOption == 'auto') {
      _compileAuto(compiler, args, req);
      return;
    }
    _compileSingleTarget(compiler, args, req, outFmtOption);
  } on Object catch (e) {
    stderr.writeln('Error compiling "${req.inputPath}": $e');
    exitCode = _kExitDataErr;
  }
}

final class _CliRequest {
  const _CliRequest({
    required this.inputPath,
    required this.inputBytes,
    required this.explicitInputFormat,
    required this.goal,
    required this.artboardName,
    required this.animationId,
    required this.themeId,
    required this.pruneUnusedArtboards,
    required this.stripAudio,
    required this.imageFormat,
    required this.imageQuality,
    required this.maxImageDim,
    required this.maxImageScale,
    required this.audioFormat,
    required this.audioBitrateKbps,
    required this.subsetFonts,
    required this.fontSubsetCharset,
    required this.flattenTolerance,
    required this.gpuImageMipmaps,
    required this.renderedWidth,
    required this.renderedHeight,
    required this.dpr,
    required this.concurrentInstances,
  });

  final String inputPath;
  final Uint8List inputBytes;
  final InputAnimationFormat? explicitInputFormat;
  final OptimizationGoal goal;
  final String? artboardName;
  final String? animationId;
  final String? themeId;
  final bool? pruneUnusedArtboards;
  final bool stripAudio;
  final EmbeddedImageFormat? imageFormat;
  final int? imageQuality;
  final int? maxImageDim;
  final double? maxImageScale;
  final EmbeddedAudioFormat? audioFormat;
  final int? audioBitrateKbps;
  final bool? subsetFonts;
  final String? fontSubsetCharset;
  final double? flattenTolerance;
  final bool gpuImageMipmaps;
  final double renderedWidth;
  final double renderedHeight;
  final double dpr;
  final int concurrentInstances;

  bool get hasMediaOverrides =>
      imageFormat != null ||
      imageQuality != null ||
      maxImageDim != null ||
      maxImageScale != null ||
      audioFormat != null ||
      audioBitrateKbps != null ||
      subsetFonts != null ||
      fontSubsetCharset != null;

  FlutterGpuOptions? get flutterGpuOptions =>
      (flattenTolerance != null || gpuImageMipmaps)
          ? FlutterGpuOptions(
              flattenTolerance: flattenTolerance ??
                  (goal == OptimizationGoal.size ? 0.30 : 0.12),
              compress: goal != OptimizationGoal.speed,
              generateImageMipmaps: gpuImageMipmaps,
            )
          : null;

  OptimizationConfig applyOverrides(OptimizationConfig base) => base.copyWith(
        embeddedImageFormat: imageFormat,
        embeddedImageQuality: imageQuality,
        maxEmbeddedImageDimension: maxImageDim,
        maxEmbeddedImageScale: maxImageScale,
        embeddedAudioFormat: audioFormat,
        embeddedAudioBitrateKbps: audioBitrateKbps,
        enableFontSubsetting: subsetFonts,
        fontSubsetCharset: fontSubsetCharset,
        pruneUnusedArtboards: pruneUnusedArtboards,
      );
}

ArgParser _buildArgParser() => ArgParser()
  ..addOption(
    'input',
    abbr: 'i',
    help:
        'Input animation file (.svg, .svga, .json, .lottie, .zip, .tgs, .riv).',
  )
  ..addOption(
    'output',
    abbr: 'o',
    help:
        'Output .vanim binary, .frag GLSL shader, or .vgpu Flutter GPU file path.',
  )
  ..addOption(
    'input-format',
    defaultsTo: 'auto',
    allowed: const <String>[
      'auto',
      'svg',
      'svga',
      'lottie',
      'dotlottie',
      'tgs',
      'rive',
    ],
    help:
        'Explicit input format override (auto, svg, svga, lottie, dotlottie, tgs, rive).',
  )
  ..addOption(
    'output-format',
    abbr: 'f',
    defaultsTo: 'vanim',
    allowed: const <String>[
      'vanim',
      'glsl',
      'flutter_gpu',
      'flutter-gpu',
      'vgpu',
      'auto',
    ],
    help:
        'Output target format: vanim (binary), glsl (.frag shader), flutter_gpu / vgpu (.vgpu binary), or auto.',
  )
  ..addOption(
    'animation-id',
    help: 'Animation ID to compile from a dotLottie (.lottie / .zip) archive.',
  )
  ..addOption(
    'theme-id',
    help: 'Theme ID to apply from a dotLottie v2 (.lottie) archive.',
  )
  ..addFlag(
    'list-animations',
    negatable: false,
    help:
        'List available animations (and themes/artboards) in the input file and exit.',
  )
  ..addOption(
    'device-tier',
    defaultsTo: 'mixed',
    allowed: const <String>['desktop', 'mobile', 'mixed'],
    help:
        'Target hardware tier used when --output-format=auto (desktop, mobile, mixed).',
  )
  ..addOption(
    'priority',
    defaultsTo: 'balanced',
    allowed: const <String>[
      'balanced',
      'max-fps',
      'min-cold-start',
      'min-bundle-size',
    ],
    help:
        'Selection priority when --output-format=auto (balanced, max-fps, min-cold-start, min-bundle-size).',
  )
  ..addOption(
    'platform',
    defaultsTo: 'impeller',
    allowed: const <String>['impeller', 'skia-or-web'],
    help:
        'Target runtime platform capability when --output-format=auto (impeller, skia-or-web).',
  )
  ..addOption(
    'rendered-width',
    defaultsTo: '300',
    help: 'Expected rendered logical width in px (--output-format=auto).',
  )
  ..addOption(
    'rendered-height',
    defaultsTo: '300',
    help: 'Expected rendered logical height in px (--output-format=auto).',
  )
  ..addOption(
    'dpr',
    defaultsTo: '2.0',
    help: 'Expected device pixel ratio (--output-format=auto).',
  )
  ..addOption(
    'concurrent-instances',
    defaultsTo: '1',
    help:
        'Expected number of concurrent on-screen instances (--output-format=auto).',
  )
  ..addFlag(
    'using-flutter-gpu',
    defaultsTo: false,
    help:
        'Assume host app already pays shared Flutter GPU pipeline cache warm-up (--output-format=auto).',
  )
  ..addOption(
    'optimize',
    abbr: 'O',
    defaultsTo: 'balanced',
    allowed: const <String>['none', 'size', 'speed', 'balanced'],
    help: 'Optimization goal profile (size, speed, balanced, none).',
  )
  ..addOption(
    'artboard',
    help:
        'Compile only the named Rive artboard (plus any transitively nested artboards).',
  )
  ..addFlag(
    'prune-unused-artboards',
    negatable: true,
    defaultsTo: false,
    help:
        'Prune secondary artboards not reachable from the root artboard and their unreferenced images.',
  )
  ..addFlag(
    'strip-audio',
    negatable: false,
    defaultsTo: false,
    help:
        'Strip embedded audio assets and audio cues from the compiled output.',
  )
  ..addOption(
    'image-format',
    defaultsTo: 'auto',
    allowed: const <String>['auto', 'original', 'webp', 'png', 'jpeg'],
    help:
        'Embedded raster image optimization format (auto, original, webp, png, jpeg).',
  )
  ..addOption(
    'image-quality',
    defaultsTo: '85',
    help: 'Quality (0..100; 100 = lossless WebP) for lossy image encoding.',
  )
  ..addOption(
    'max-image-dim',
    help:
        'Maximum width/height in pixels for embedded raster images (integer >= 16).',
  )
  ..addOption(
    'max-image-scale',
    help:
        'Maximum pixel density scale factor relative to rendered bounds for embedded images (positive number).',
  )
  ..addOption(
    'audio-format',
    defaultsTo: 'auto',
    allowed: const <String>['auto', 'original', 'mp3', 'ogg', 'opus'],
    help:
        'Embedded audio optimization format (auto, original, mp3, ogg, opus).',
  )
  ..addOption(
    'audio-bitrate',
    defaultsTo: '128',
    help: 'Target bitrate in kbps (32..320) for lossy audio re-encoding.',
  )
  ..addFlag(
    'subset-fonts',
    negatable: true,
    defaultsTo: true,
    help:
        'Subset embedded TTF/OTF fonts to statically used glyphs when hb-subset or pyftsubset is installed.',
  )
  ..addOption(
    'font-subset-charset',
    help:
        'Charset for subsetting dynamic fonts: ascii, latin1, or explicit characters.',
  )
  ..addOption(
    'flatten-tolerance',
    help:
        'Chord error tolerance in design units for Flutter GPU curve flattening (default: 0.12; 0.30 for --optimize=size).',
  )
  ..addFlag(
    'gpu-image-mipmaps',
    negatable: true,
    defaultsTo: false,
    help:
        'Generate compile-time Lanczos-3 mipmap chains for embedded raster images in .vgpu output (opt-in; adds ~33% image size).',
  )
  ..addFlag(
    'dump-ir',
    negatable: false,
    help: 'Print optimized IR summary to stdout.',
  )
  ..addFlag(
    'stats',
    negatable: false,
    help: 'Print size and optimization statistics.',
  )
  ..addFlag(
    'warn',
    negatable: false,
    help: 'Print compiler and backend warnings to stderr even without --stats.',
  )
  ..addFlag(
    'strict',
    negatable: false,
    help:
        'Treat compiler and backend warnings as errors (implies --warn and exits non-zero).',
  )
  ..addFlag('help', abbr: 'h', negatable: false, help: 'Show usage.');

ArgResults? _parseArgs(ArgParser parser, List<String> arguments) {
  final ArgResults args;
  try {
    args = parser.parse(arguments);
  } on FormatException catch (e) {
    stderr.writeln('Error: ${e.message}');
    stderr.writeln(parser.usage);
    exitCode = _kExitUsage;
    return null;
  }

  if (args.flag('help')) {
    stdout.writeln(
      'Usage: vector_animations_compiler -i <input> [-o <output>] [options]',
    );
    stdout.writeln(parser.usage);
    return null;
  }
  return args;
}

_CliRequest? _resolveCliRequest(ArgParser parser, ArgResults args) {
  final String? inputPath = args.option('input');
  if (inputPath == null || inputPath.isEmpty) {
    stderr.writeln('Error: Missing required option --input (-i).');
    stderr.writeln(
      'Usage: vector_animations_compiler -i <input> [-o <output>] [options]',
    );
    stderr.writeln(parser.usage);
    exitCode = _kExitUsage;
    return null;
  }

  final int? imageQuality = _parseIntInRange(
    args.option('image-quality') ?? '85',
    '--image-quality',
    min: 0,
    max: 100,
    expectedDesc: 'integer in 0..100',
  );
  final int? audioBitrate = _parseIntInRange(
    args.option('audio-bitrate') ?? '128',
    '--audio-bitrate',
    min: 32,
    max: 320,
    expectedDesc: 'integer in 32..320',
  );
  final double? renderedWidth = _parsePositiveDouble(
    args.option('rendered-width') ?? '300',
    '--rendered-width',
  );
  final double? renderedHeight = _parsePositiveDouble(
    args.option('rendered-height') ?? '300',
    '--rendered-height',
  );
  final double? dpr = _parsePositiveDouble(
    args.option('dpr') ?? '2.0',
    '--dpr',
  );
  final int? concurrentInstances = _parseIntInRange(
    args.option('concurrent-instances') ?? '1',
    '--concurrent-instances',
    min: 1,
    expectedDesc: 'integer >= 1',
  );
  final _OptionalCliOpts? optOpts = _parseOptionalCliOptions(args);
  if (imageQuality == null ||
      audioBitrate == null ||
      renderedWidth == null ||
      renderedHeight == null ||
      dpr == null ||
      concurrentInstances == null ||
      optOpts == null) {
    return null;
  }

  final Uint8List? inputBytes = _readInputFile(inputPath);
  if (inputBytes == null) return null;

  return _CliRequest(
    inputPath: inputPath,
    inputBytes: inputBytes,
    explicitInputFormat: switch (args.option('input-format')) {
      'svg' => InputAnimationFormat.svg,
      'svga' => InputAnimationFormat.svga,
      'lottie' => InputAnimationFormat.lottieJson,
      'dotlottie' => InputAnimationFormat.dotLottie,
      'tgs' => InputAnimationFormat.tgs,
      'rive' => InputAnimationFormat.rive,
      _ => null,
    },
    goal: switch (args.option('optimize')) {
      'none' => OptimizationGoal.none,
      'size' => OptimizationGoal.size,
      'speed' => OptimizationGoal.speed,
      _ => OptimizationGoal.balanced,
    },
    artboardName: args.option('artboard'),
    animationId: args.option('animation-id'),
    themeId: args.option('theme-id'),
    pruneUnusedArtboards: args.wasParsed('prune-unused-artboards')
        ? args.flag('prune-unused-artboards')
        : null,
    stripAudio: args.flag('strip-audio'),
    imageFormat: args.wasParsed('image-format')
        ? _parseImageFormat(args.option('image-format'))
        : null,
    imageQuality: args.wasParsed('image-quality') ? imageQuality : null,
    maxImageDim: optOpts.maxImageDim,
    maxImageScale: optOpts.maxImageScale,
    audioFormat: args.wasParsed('audio-format')
        ? _parseAudioFormat(args.option('audio-format'))
        : null,
    audioBitrateKbps: args.wasParsed('audio-bitrate') ? audioBitrate : null,
    subsetFonts:
        args.wasParsed('subset-fonts') ? args.flag('subset-fonts') : null,
    fontSubsetCharset: optOpts.fontSubsetCharset,
    flattenTolerance: optOpts.flattenTolerance,
    gpuImageMipmaps: args.flag('gpu-image-mipmaps'),
    renderedWidth: renderedWidth,
    renderedHeight: renderedHeight,
    dpr: dpr,
    concurrentInstances: concurrentInstances,
  );
}

typedef _OptionalCliOpts = ({
  double? flattenTolerance,
  String? fontSubsetCharset,
  int? maxImageDim,
  double? maxImageScale,
});

_OptionalCliOpts? _parseOptionalCliOptions(ArgResults args) {
  final (bool okTol, double? flattenTolerance) = _parseOptionalPositiveDouble(
    args,
    'flatten-tolerance',
    max: 100.0,
  );
  final (bool okDim, int? maxImageDim) = _parseOptionalIntInRange(
    args,
    'max-image-dim',
    min: 16,
    expectedDesc: 'integer >= 16',
  );
  final (bool okScale, double? maxImageScale) = _parseOptionalPositiveDouble(
    args,
    'max-image-scale',
  );
  final (bool okCharset, String? fontSubsetCharset) =
      _parseOptionalNonEmptyString(args, 'font-subset-charset');
  if (!okTol || !okDim || !okScale || !okCharset) return null;
  return (
    flattenTolerance: flattenTolerance,
    fontSubsetCharset: fontSubsetCharset,
    maxImageDim: maxImageDim,
    maxImageScale: maxImageScale,
  );
}

(bool, double?) _parseOptionalPositiveDouble(
  ArgResults args,
  String optionName, {
  double? max,
}) {
  if (!args.wasParsed(optionName)) return (true, null);
  final double? val = _parsePositiveDouble(
    args.option(optionName) ?? '',
    '--$optionName',
    max: max,
  );
  return (val != null, val);
}

(bool, int?) _parseOptionalIntInRange(
  ArgResults args,
  String optionName, {
  required int min,
  required String expectedDesc,
}) {
  if (!args.wasParsed(optionName)) return (true, null);
  final int? val = _parseIntInRange(
    args.option(optionName) ?? '',
    '--$optionName',
    min: min,
    expectedDesc: expectedDesc,
  );
  return (val != null, val);
}

(bool, String?) _parseOptionalNonEmptyString(
  ArgResults args,
  String optionName,
) {
  if (!args.wasParsed(optionName)) return (true, null);
  final String? val = args.option(optionName);
  if (val == null || val.isEmpty) {
    stderr.writeln(
      'Error: Invalid --$optionName "". Expected a non-empty value.',
    );
    exitCode = _kExitUsage;
    return (false, null);
  }
  return (true, val);
}

EmbeddedImageFormat _parseImageFormat(String? value) => switch (value) {
      'original' => EmbeddedImageFormat.original,
      'webp' => EmbeddedImageFormat.webp,
      'png' => EmbeddedImageFormat.png,
      'jpeg' => EmbeddedImageFormat.jpeg,
      _ => EmbeddedImageFormat.auto,
    };

EmbeddedAudioFormat _parseAudioFormat(String? value) => switch (value) {
      'original' => EmbeddedAudioFormat.original,
      'mp3' => EmbeddedAudioFormat.mp3,
      'ogg' => EmbeddedAudioFormat.ogg,
      'opus' => EmbeddedAudioFormat.opus,
      _ => EmbeddedAudioFormat.auto,
    };

Uint8List? _readInputFile(String inputPath) {
  final File inputFile = File(inputPath);
  if (!inputFile.existsSync()) {
    stderr.writeln('Input file not found: $inputPath');
    exitCode = _kExitNoInput;
    return null;
  }
  try {
    return inputFile.readAsBytesSync();
  } on FileSystemException catch (e) {
    stderr.writeln('Error reading input file "$inputPath": ${e.message}');
    exitCode = _kExitNoInput;
    return null;
  }
}

void _compileAuto(
  VectorAnimationCompiler compiler,
  ArgResults args,
  _CliRequest req,
) {
  final OptimizationConfig? autoOpt = req.hasMediaOverrides
      ? req.applyOverrides(OptimizationConfig.forGoal(req.goal))
      : null;

  final AutoCompilationResult result = compiler.compileBytesAuto(
    req.inputBytes,
    format: req.explicitInputFormat,
    filenameHint: req.inputPath,
    dotLottieAnimationId: req.animationId,
    dotLottieThemeId: req.themeId,
    artboardName: req.artboardName,
    pruneUnusedArtboards: req.pruneUnusedArtboards,
    includeAudio: !req.stripAudio,
    optimization: autoOpt,
    goal: req.goal,
    flutterGpuOptions: req.flutterGpuOptions,
    context: SelectionContext(
      deviceTier: switch (args.option('device-tier')) {
        'desktop' => DeviceTier.desktopMetal,
        'mobile' => DeviceTier.mobileMidLow,
        _ => DeviceTier.mixed,
      },
      renderedWidth: req.renderedWidth,
      renderedHeight: req.renderedHeight,
      devicePixelRatio: req.dpr,
      concurrentInstances: req.concurrentInstances,
      isAppUsingFlutterGpu: args.flag('using-flutter-gpu'),
      priority: switch (args.option('priority')) {
        'max-fps' => SelectionPriority.maxFps,
        'min-cold-start' => SelectionPriority.minColdStart,
        'min-bundle-size' => SelectionPriority.minBundleSize,
        _ => SelectionPriority.balanced,
      },
      platform: switch (args.option('platform')) {
        'skia-or-web' => TargetPlatformCapability.skiaOrWeb,
        _ => TargetPlatformCapability.impellerNative,
      },
    ),
  );
  if (!_handleWarnings(args, result.warnings)) return;
  final String outputPath =
      args.option('output') ?? '${req.inputPath}.${result.fileExtension}';
  if (!_writeOutputFile(
      outputPath, (File f) => f.writeAsBytesSync(result.bytes))) {
    return;
  }
  if (args.flag('dump-ir')) {
    stdout.writeln(result.ir.dump());
  }
  if (!args.flag('stats')) return;
  stdout.writeln('Auto-selected: ${result.selection.rationale}');
  if (result.vanim case final CompilationResult vanim) {
    _printVanimSummary(vanim, suffix: ' -> VANIM (.vanim)');
  } else if (result.glsl case final GlslCompilationResult glsl) {
    _printGlslSummary(glsl);
  } else if (result.flutterGpu case final FlutterGpuCompilationResult gpu) {
    _printFlutterGpuSummary(gpu);
  }
  _printWarningsAndReport(
    result.warnings,
    result.report,
    emitWarningsToStdout: !args.flag('warn') && !args.flag('strict'),
  );
}

void _compileSingleTarget(
  VectorAnimationCompiler compiler,
  ArgResults args,
  _CliRequest req,
  String outFmtOption,
) {
  final OutputFormat outFmt = switch (outFmtOption) {
    'glsl' => OutputFormat.glslShader,
    'flutter_gpu' || 'flutter-gpu' || 'vgpu' => OutputFormat.flutterGpu,
    _ => OutputFormat.vanim,
  };
  final OptimizationConfig? customOpt = req.hasMediaOverrides
      ? req.applyOverrides(
          VectorAnimationCompiler.resolveTargetConfig(req.goal, outFmt),
        )
      : null;

  switch (outFmt) {
    case OutputFormat.flutterGpu:
      _compileFlutterGpu(compiler, args, req, customOpt);
    case OutputFormat.glslShader:
      _compileGlsl(compiler, args, req, customOpt);
    case OutputFormat.vanim:
      _compileVanim(compiler, args, req, customOpt);
  }
}

void _compileFlutterGpu(
  VectorAnimationCompiler compiler,
  ArgResults args,
  _CliRequest req,
  OptimizationConfig? customOpt,
) {
  final FlutterGpuCompilationResult result = compiler.compileBytesToFlutterGpu(
    req.inputBytes,
    format: req.explicitInputFormat,
    filenameHint: req.inputPath,
    dotLottieAnimationId: req.animationId,
    dotLottieThemeId: req.themeId,
    artboardName: req.artboardName,
    pruneUnusedArtboards: req.pruneUnusedArtboards,
    optimization: customOpt,
    goal: req.goal,
    flutterGpuOptions: req.flutterGpuOptions,
  );
  if (!_handleWarnings(args, result.gpu.warnings)) return;
  final String outputPath = args.option('output') ?? '${req.inputPath}.vgpu';
  if (!_writeOutputFile(
      outputPath, (File f) => f.writeAsBytesSync(result.bytes))) {
    return;
  }
  if (args.flag('dump-ir')) stdout.writeln(result.ir.dump());
  if (args.flag('stats')) {
    _printFlutterGpuSummary(result);
    _printWarningsAndReport(
      result.gpu.warnings,
      result.report,
      emitWarningsToStdout: !args.flag('warn') && !args.flag('strict'),
    );
  }
}

void _compileGlsl(
  VectorAnimationCompiler compiler,
  ArgResults args,
  _CliRequest req,
  OptimizationConfig? customOpt,
) {
  final GlslCompilationResult result = compiler.compileBytesToGlsl(
    req.inputBytes,
    format: req.explicitInputFormat,
    filenameHint: req.inputPath,
    dotLottieAnimationId: req.animationId,
    dotLottieThemeId: req.themeId,
    artboardName: req.artboardName,
    pruneUnusedArtboards: req.pruneUnusedArtboards,
    optimization: customOpt,
    goal: req.goal,
  );
  if (!_handleWarnings(args, result.shader.warnings)) return;
  final String outputPath = args.option('output') ?? '${req.inputPath}.frag';
  if (!_writeOutputFile(
    outputPath,
    (File f) => f.writeAsStringSync(result.shader.glslSource),
  )) {
    return;
  }
  if (args.flag('dump-ir')) stdout.writeln(result.ir.dump());
  if (args.flag('stats')) {
    _printGlslSummary(result);
    _printWarningsAndReport(
      result.shader.warnings,
      result.report,
      emitWarningsToStdout: !args.flag('warn') && !args.flag('strict'),
    );
  }
}

void _compileVanim(
  VectorAnimationCompiler compiler,
  ArgResults args,
  _CliRequest req,
  OptimizationConfig? customOpt,
) {
  final CompilationResult result = compiler.compileBytes(
    req.inputBytes,
    format: req.explicitInputFormat,
    filenameHint: req.inputPath,
    dotLottieAnimationId: req.animationId,
    dotLottieThemeId: req.themeId,
    artboardName: req.artboardName,
    pruneUnusedArtboards: req.pruneUnusedArtboards,
    includeAudio: !req.stripAudio,
    optimization: customOpt,
    goal: req.goal,
  );
  if (!_handleWarnings(args, result.warnings)) return;
  final String outputPath = args.option('output') ?? '${req.inputPath}.vanim';
  if (!_writeOutputFile(
      outputPath, (File f) => f.writeAsBytesSync(result.bytes))) {
    return;
  }
  if (args.flag('dump-ir')) stdout.writeln(result.ir.dump());
  if (args.flag('stats')) {
    _printVanimSummary(result);
    _printWarningsAndReport(
      result.warnings,
      result.report,
      emitWarningsToStdout: !args.flag('warn') && !args.flag('strict'),
    );
  }
}

void _printVanimSummary(CompilationResult result, {String suffix = ''}) {
  stdout.writeln('Format: ${result.format.name}$suffix');
  stdout.writeln(
    'Size: ${result.inputByteLength} B -> ${result.bytes.length} B '
    '(${(result.sizeRatio * 100).toStringAsFixed(1)}%)',
  );
}

void _printGlslSummary(GlslCompilationResult result) {
  stdout.writeln('Format: ${result.format.name} -> Flutter GLSL (.frag)');
  stdout.writeln(
    'Size: ${result.inputByteLength} B -> ${result.bytes.length} B '
    '(shapes=${result.shader.shapeCount}, segments=${result.shader.segmentCount}, '
    'tracks=${result.shader.trackCount})',
  );
}

void _printFlutterGpuSummary(FlutterGpuCompilationResult result) {
  stdout.writeln('Format: ${result.format.name} -> Flutter GPU (.vgpu)');
  stdout.writeln(
    'Size: ${result.inputByteLength} B -> ${result.bytes.length} B '
    '(cmds=${result.gpu.drawCommandCount}, staticBatches=${result.gpu.staticBatchCount}, '
    'verts=${result.gpu.vertexCount}, tracks=${result.gpu.trackCount})',
  );
}

bool _handleWarnings(ArgResults args, List<String> warnings) {
  final bool strict = args.flag('strict');
  final bool warn = strict || args.flag('warn');
  if (!warn || warnings.isEmpty) return true;
  for (final String w in warnings) {
    stderr.writeln('Warning: $w');
  }
  if (strict) {
    stderr.writeln(
      'Error: ${warnings.length} warning(s) treated as errors (--strict).',
    );
    exitCode = _kExitDataErr;
    return false;
  }
  return true;
}

void _printWarningsAndReport(
  List<String> warnings,
  Object report, {
  required bool emitWarningsToStdout,
}) {
  if (emitWarningsToStdout) {
    for (final String w in warnings) {
      stdout.writeln('Warning: $w');
    }
  }
  stdout.writeln(report);
}

int? _parseIntInRange(
  String raw,
  String flagName, {
  required int min,
  int? max,
  required String expectedDesc,
}) {
  final int? parsed = int.tryParse(raw);
  if (parsed == null || parsed < min || (max != null && parsed > max)) {
    stderr.writeln('Error: Invalid $flagName "$raw". Expected $expectedDesc.');
    exitCode = _kExitUsage;
    return null;
  }
  return parsed;
}

double? _parsePositiveDouble(String raw, String flagName, {double? max}) {
  final double? v = double.tryParse(raw);
  if (v == null || !v.isFinite || v <= 0.0 || (max != null && v > max)) {
    final String desc = max != null
        ? 'a number in (0, ${max.toStringAsFixed(0)}]'
        : 'a positive number';
    stderr.writeln('Error: Invalid $flagName "$raw". Expected $desc.');
    exitCode = _kExitUsage;
    return null;
  }
  return v;
}

bool _writeOutputFile(String outputPath, void Function(File) write) {
  try {
    final File file = File(outputPath)..parent.createSync(recursive: true);
    write(file);
    return true;
  } on FileSystemException catch (e) {
    stderr.writeln('Error writing output file "$outputPath": ${e.message}');
    exitCode = _kExitCantCreat;
    return false;
  }
}

void _runListAnimations(VectorAnimationCompiler compiler, _CliRequest req) {
  try {
    final InputAnimationFormat fmt = req.explicitInputFormat ??
        compiler.detectFormat(req.inputBytes, filenameHint: req.inputPath);
    if (fmt == InputAnimationFormat.dotLottie) {
      final DotLottieManifest? manifest =
          compiler.lottieFrontend.inspectDotLottie(req.inputBytes);
      if (manifest != null) {
        _printDotLottieManifest(manifest);
        return;
      }
    }

    final ({InputAnimationFormat format, IrDocument ir}) inspected =
        compiler.inspectIr(
      req.inputBytes,
      format: fmt,
      filenameHint: req.inputPath,
      dotLottieAnimationId: req.animationId,
      dotLottieThemeId: req.themeId,
      artboardName: req.artboardName,
    );
    _printInspectedManifest(inspected.format, inspected.ir);
  } on Object catch (e) {
    stderr.writeln('Error inspecting "${req.inputPath}": $e');
    exitCode = _kExitDataErr;
  }
}

void _printDotLottieManifest(DotLottieManifest manifest) {
  stdout.writeln('Format: dotLottie (v${manifest.version})');
  if (manifest.initialAnimationId != null) {
    stdout.writeln('Initial animation: ${manifest.initialAnimationId}');
  }
  final List<String> animItems = <String>[
    for (final String id in manifest.animationIds)
      switch (manifest.initialThemeByAnimationId[id]) {
        final String theme when theme.isNotEmpty => '$id (defaultTheme=$theme)',
        _ => id,
      },
  ];
  _printBulletList('Animations', animItems, alwaysShow: true);
  _printBulletList('Themes', manifest.themeIds);
  _printBulletList('StateMachines', manifest.stateMachineIds);
}

void _printInspectedManifest(InputAnimationFormat format, IrDocument ir) {
  stdout.writeln('Format: ${format.name}');
  _printBulletList(
    'Artboards/Compositions',
    <String>[
      for (int i = 0; i < ir.compositions.length; i++)
        '[$i] ${ir.compositions[i].name ?? 'root'} '
            '(${ir.compositions[i].width.toStringAsFixed(0)}x'
            '${ir.compositions[i].height.toStringAsFixed(0)})',
    ],
    alwaysShow: true,
  );
  _printBulletList(
    'Animations',
    <String>[
      for (int i = 0; i < ir.animations.length; i++)
        '[$i] ${ir.animations[i].name ?? 'default'} '
            '(${ir.animations[i].inPoint}..${ir.animations[i].outPoint} '
            '@ ${ir.animations[i].fps}fps)',
    ],
    alwaysShow: true,
  );
  _printBulletList(
    'StateMachines',
    <String>[for (final IrStateMachine sm in ir.stateMachines) sm.name],
  );
}

void _printBulletList(
  String title,
  List<String> items, {
  bool alwaysShow = false,
}) {
  if (!alwaysShow && items.isEmpty) return;
  stdout.writeln('$title (${items.length}):');
  for (final String item in items) {
    stdout.writeln('  - $item');
  }
}
