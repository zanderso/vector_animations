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
  final ArgParser parser = ArgParser()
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
      help:
          'Animation ID to compile from a dotLottie (.lottie / .zip) archive.',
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
    ..addOption(
      'image-format',
      defaultsTo: 'original',
      allowed: const <String>['original', 'webp'],
      help:
          'Optional embedded raster image re-encoding format (original, webp).',
    )
    ..addOption(
      'image-quality',
      defaultsTo: '85',
      help: 'Quality (0..100; 100 = lossless) when --image-format=webp.',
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
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Show usage.');

  final ArgResults args;
  try {
    args = parser.parse(arguments);
  } on FormatException catch (e) {
    stderr.writeln('Error: ${e.message}');
    stderr.writeln(parser.usage);
    exitCode = _kExitUsage;
    return;
  }

  if (args.flag('help')) {
    stdout.writeln(
      'Usage: vector_animations_compiler -i <input> [-o <output>] [options]',
    );
    stdout.writeln(parser.usage);
    return;
  }

  final String? inputPath = args.option('input');
  if (inputPath == null || inputPath.isEmpty) {
    stderr.writeln('Error: Missing required option --input (-i).');
    stderr.writeln(
      'Usage: vector_animations_compiler -i <input> [-o <output>] [options]',
    );
    stderr.writeln(parser.usage);
    exitCode = _kExitUsage;
    return;
  }

  // Strictly validate numeric options before touching disk.
  final String rawImageQuality = args.option('image-quality') ?? '85';
  final int? parsedImageQuality = int.tryParse(rawImageQuality);
  if (parsedImageQuality == null ||
      parsedImageQuality < 0 ||
      parsedImageQuality > 100) {
    stderr.writeln(
      'Error: Invalid --image-quality "$rawImageQuality". Expected integer in 0..100.',
    );
    exitCode = _kExitUsage;
    return;
  }

  final double? renderedWidth = _parsePositiveDouble(
    args.option('rendered-width') ?? '300',
    '--rendered-width',
  );
  if (renderedWidth == null) return;
  final double? renderedHeight = _parsePositiveDouble(
    args.option('rendered-height') ?? '300',
    '--rendered-height',
  );
  if (renderedHeight == null) return;
  final double? dpr = _parsePositiveDouble(
    args.option('dpr') ?? '2.0',
    '--dpr',
  );
  if (dpr == null) return;
  final String rawConcurrent = args.option('concurrent-instances') ?? '1';
  final int? concurrentInstances = int.tryParse(rawConcurrent);
  if (concurrentInstances == null || concurrentInstances < 1) {
    stderr.writeln(
      'Error: Invalid --concurrent-instances "$rawConcurrent". Expected integer >= 1.',
    );
    exitCode = _kExitUsage;
    return;
  }

  final File inputFile = File(inputPath);
  if (!inputFile.existsSync()) {
    stderr.writeln('Input file not found: $inputPath');
    exitCode = _kExitNoInput;
    return;
  }

  final Uint8List inputBytes;
  try {
    inputBytes = inputFile.readAsBytesSync();
  } on FileSystemException catch (e) {
    stderr.writeln('Error reading input file "$inputPath": ${e.message}');
    exitCode = _kExitNoInput;
    return;
  }

  final InputAnimationFormat? explicitInputFormat =
      switch (args.option('input-format')) {
    'svg' => InputAnimationFormat.svg,
    'svga' => InputAnimationFormat.svga,
    'lottie' => InputAnimationFormat.lottieJson,
    'dotlottie' => InputAnimationFormat.dotLottie,
    'tgs' => InputAnimationFormat.tgs,
    'rive' => InputAnimationFormat.rive,
    _ => null,
  };

  final OptimizationGoal goal = switch (args.option('optimize')) {
    'none' => OptimizationGoal.none,
    'size' => OptimizationGoal.size,
    'speed' => OptimizationGoal.speed,
    _ => OptimizationGoal.balanced,
  };

  final String? artboardName = args.option('artboard');
  final String? animationId = args.option('animation-id');
  final String? themeId = args.option('theme-id');
  final bool? pruneUnusedArtboards = args.wasParsed('prune-unused-artboards')
      ? args.flag('prune-unused-artboards')
      : null;
  final EmbeddedImageFormat imgFmt = args.option('image-format') == 'webp'
      ? EmbeddedImageFormat.webp
      : EmbeddedImageFormat.original;

  const VectorAnimationCompiler compiler = VectorAnimationCompiler();

  if (args.flag('list-animations')) {
    _runListAnimations(
      compiler: compiler,
      inputBytes: inputBytes,
      inputPath: inputPath,
      explicitInputFormat: explicitInputFormat,
      artboardName: artboardName,
    );
    return;
  }

  final String outFmtOption = args.option('output-format') ?? 'vanim';

  try {
    if (outFmtOption == 'auto') {
      final DeviceTier tier = switch (args.option('device-tier')) {
        'desktop' => DeviceTier.desktopMetal,
        'mobile' => DeviceTier.mobileMidLow,
        _ => DeviceTier.mixed,
      };
      final SelectionPriority priority = switch (args.option('priority')) {
        'max-fps' => SelectionPriority.maxFps,
        'min-cold-start' => SelectionPriority.minColdStart,
        'min-bundle-size' => SelectionPriority.minBundleSize,
        _ => SelectionPriority.balanced,
      };
      final TargetPlatformCapability platform =
          switch (args.option('platform')) {
        'skia-or-web' => TargetPlatformCapability.skiaOrWeb,
        _ => TargetPlatformCapability.impellerNative,
      };
      final OptimizationConfig? autoOpt = imgFmt == EmbeddedImageFormat.webp
          ? OptimizationConfig.forGoal(goal).copyWith(
              embeddedImageFormat: imgFmt,
              embeddedImageQuality: parsedImageQuality,
              pruneUnusedArtboards: pruneUnusedArtboards,
            )
          : null;

      final AutoCompilationResult result = compiler.compileBytesAuto(
        inputBytes,
        format: explicitInputFormat,
        filenameHint: inputPath,
        dotLottieAnimationId: animationId,
        dotLottieThemeId: themeId,
        artboardName: artboardName,
        pruneUnusedArtboards: pruneUnusedArtboards,
        optimization: autoOpt,
        goal: goal,
        context: SelectionContext(
          deviceTier: tier,
          renderedWidth: renderedWidth,
          renderedHeight: renderedHeight,
          devicePixelRatio: dpr,
          concurrentInstances: concurrentInstances,
          isAppUsingFlutterGpu: args.flag('using-flutter-gpu'),
          priority: priority,
          platform: platform,
        ),
      );
      final String outputPath =
          args.option('output') ?? '$inputPath.${result.fileExtension}';
      if (!_writeOutputBytes(outputPath, result.bytes)) return;
      if (args.flag('dump-ir')) {
        stdout.writeln(result.ir.dump());
      }
      if (args.flag('stats')) {
        stdout.writeln('Auto-selected: ${result.selection.rationale}');
        final CompilationResult? vanim = result.vanim;
        final GlslCompilationResult? glsl = result.glsl;
        final FlutterGpuCompilationResult? gpu = result.flutterGpu;
        if (vanim != null) {
          stdout.writeln('Format: ${vanim.format.name} -> VANIM (.vanim)');
          stdout.writeln(
            'Size: ${vanim.inputByteLength} B -> ${vanim.bytes.length} B '
            '(${(vanim.sizeRatio * 100).toStringAsFixed(1)}%)',
          );
        } else if (glsl != null) {
          stdout.writeln('Format: ${glsl.format.name} -> Flutter GLSL (.frag)');
          stdout.writeln(
            'Size: ${glsl.inputByteLength} B -> ${glsl.bytes.length} B '
            '(shapes=${glsl.shader.shapeCount}, segments=${glsl.shader.segmentCount}, '
            'tracks=${glsl.shader.trackCount})',
          );
        } else if (gpu != null) {
          stdout.writeln('Format: ${gpu.format.name} -> Flutter GPU (.vgpu)');
          stdout.writeln(
            'Size: ${gpu.inputByteLength} B -> ${gpu.bytes.length} B '
            '(cmds=${gpu.gpu.drawCommandCount}, staticBatches=${gpu.gpu.staticBatchCount}, '
            'verts=${gpu.gpu.vertexCount}, tracks=${gpu.gpu.trackCount})',
          );
        }
        for (final String w in result.warnings) {
          stdout.writeln('Warning: $w');
        }
        stdout.writeln(result.report);
      }
      return;
    }

    final OutputFormat outFmt = switch (outFmtOption) {
      'glsl' => OutputFormat.glslShader,
      'flutter_gpu' || 'flutter-gpu' || 'vgpu' => OutputFormat.flutterGpu,
      _ => OutputFormat.vanim,
    };

    final OptimizationConfig? customOpt = imgFmt == EmbeddedImageFormat.webp
        ? VectorAnimationCompiler.resolveTargetConfig(goal, outFmt).copyWith(
            embeddedImageFormat: imgFmt,
            embeddedImageQuality: parsedImageQuality,
            pruneUnusedArtboards: pruneUnusedArtboards,
          )
        : null;

    if (outFmt == OutputFormat.flutterGpu) {
      final FlutterGpuCompilationResult result =
          compiler.compileBytesToFlutterGpu(
        inputBytes,
        format: explicitInputFormat,
        filenameHint: inputPath,
        dotLottieAnimationId: animationId,
        dotLottieThemeId: themeId,
        artboardName: artboardName,
        pruneUnusedArtboards: pruneUnusedArtboards,
        optimization: customOpt,
        goal: goal,
      );
      final String outputPath = args.option('output') ?? '$inputPath.vgpu';
      if (!_writeOutputBytes(outputPath, result.bytes)) return;
      if (args.flag('dump-ir')) {
        stdout.writeln(result.ir.dump());
      }
      if (args.flag('stats')) {
        stdout.writeln('Format: ${result.format.name} -> Flutter GPU (.vgpu)');
        stdout.writeln(
          'Size: ${result.inputByteLength} B -> ${result.bytes.length} B '
          '(cmds=${result.gpu.drawCommandCount}, staticBatches=${result.gpu.staticBatchCount}, '
          'verts=${result.gpu.vertexCount}, tracks=${result.gpu.trackCount})',
        );
        for (final String w in result.gpu.warnings) {
          stdout.writeln('Warning: $w');
        }
        stdout.writeln(result.report);
      }
      return;
    }

    if (outFmt == OutputFormat.glslShader) {
      final GlslCompilationResult result = compiler.compileBytesToGlsl(
        inputBytes,
        format: explicitInputFormat,
        filenameHint: inputPath,
        dotLottieAnimationId: animationId,
        dotLottieThemeId: themeId,
        artboardName: artboardName,
        pruneUnusedArtboards: pruneUnusedArtboards,
        optimization: customOpt,
        goal: goal,
      );
      final String outputPath = args.option('output') ?? '$inputPath.frag';
      if (!_writeOutputString(outputPath, result.shader.glslSource)) return;
      if (args.flag('dump-ir')) {
        stdout.writeln(result.ir.dump());
      }
      if (args.flag('stats')) {
        stdout.writeln('Format: ${result.format.name} -> Flutter GLSL (.frag)');
        stdout.writeln(
          'Size: ${result.inputByteLength} B -> ${result.bytes.length} B '
          '(shapes=${result.shader.shapeCount}, segments=${result.shader.segmentCount}, '
          'tracks=${result.shader.trackCount})',
        );
        for (final String w in result.shader.warnings) {
          stdout.writeln('Warning: $w');
        }
        stdout.writeln(result.report);
      }
      return;
    }

    final CompilationResult result = compiler.compileBytes(
      inputBytes,
      format: explicitInputFormat,
      filenameHint: inputPath,
      dotLottieAnimationId: animationId,
      dotLottieThemeId: themeId,
      artboardName: artboardName,
      pruneUnusedArtboards: pruneUnusedArtboards,
      optimization: customOpt,
      goal: goal,
    );

    final String outputPath = args.option('output') ?? '$inputPath.vanim';
    if (!_writeOutputBytes(outputPath, result.bytes)) return;

    if (args.flag('dump-ir')) {
      stdout.writeln(result.ir.dump());
    }
    if (args.flag('stats')) {
      stdout.writeln('Format: ${result.format.name}');
      stdout.writeln(
        'Size: ${result.inputByteLength} B -> ${result.bytes.length} B '
        '(${(result.sizeRatio * 100).toStringAsFixed(1)}%)',
      );
      for (final String w in result.warnings) {
        stdout.writeln('Warning: $w');
      }
      stdout.writeln(result.report);
    }
  } on Object catch (e) {
    stderr.writeln('Error compiling "$inputPath": $e');
    exitCode = _kExitDataErr;
  }
}

double? _parsePositiveDouble(String raw, String flagName) {
  final double? v = double.tryParse(raw);
  if (v == null || !v.isFinite || v <= 0.0) {
    stderr.writeln(
      'Error: Invalid $flagName "$raw". Expected a positive number.',
    );
    exitCode = _kExitUsage;
    return null;
  }
  return v;
}

bool _writeOutputBytes(String outputPath, Uint8List bytes) {
  try {
    File(outputPath)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    return true;
  } on FileSystemException catch (e) {
    stderr.writeln('Error writing output file "$outputPath": ${e.message}');
    exitCode = _kExitCantCreat;
    return false;
  }
}

bool _writeOutputString(String outputPath, String content) {
  try {
    File(outputPath)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(content);
    return true;
  } on FileSystemException catch (e) {
    stderr.writeln('Error writing output file "$outputPath": ${e.message}');
    exitCode = _kExitCantCreat;
    return false;
  }
}

void _runListAnimations({
  required VectorAnimationCompiler compiler,
  required Uint8List inputBytes,
  required String inputPath,
  required InputAnimationFormat? explicitInputFormat,
  required String? artboardName,
}) {
  try {
    final InputAnimationFormat fmt = explicitInputFormat ??
        compiler.detectFormat(inputBytes, filenameHint: inputPath);
    if (fmt == InputAnimationFormat.dotLottie) {
      final DotLottieManifest? manifest =
          compiler.lottieFrontend.inspectDotLottie(inputBytes);
      if (manifest != null) {
        stdout.writeln('Format: dotLottie (v${manifest.version})');
        if (manifest.initialAnimationId != null) {
          stdout.writeln('Initial animation: ${manifest.initialAnimationId}');
        }
        stdout.writeln('Animations (${manifest.animationIds.length}):');
        for (final String id in manifest.animationIds) {
          final String? theme = manifest.initialThemeByAnimationId[id];
          final String suffix =
              theme != null && theme.isNotEmpty ? ' (defaultTheme=$theme)' : '';
          stdout.writeln('  - $id$suffix');
        }
        if (manifest.themeIds.isNotEmpty) {
          stdout.writeln('Themes (${manifest.themeIds.length}):');
          for (final String id in manifest.themeIds) {
            stdout.writeln('  - $id');
          }
        }
        if (manifest.stateMachineIds.isNotEmpty) {
          stdout.writeln(
            'StateMachines (${manifest.stateMachineIds.length}):',
          );
          for (final String id in manifest.stateMachineIds) {
            stdout.writeln('  - $id');
          }
        }
        return;
      }
    }

    final CompilationResult res = compiler.compileBytes(
      inputBytes,
      format: fmt,
      filenameHint: inputPath,
      artboardName: artboardName,
      goal: OptimizationGoal.none,
    );
    stdout.writeln('Format: ${res.format.name}');
    stdout.writeln('Artboards/Compositions (${res.ir.compositions.length}):');
    for (int i = 0; i < res.ir.compositions.length; i++) {
      final IrComposition c = res.ir.compositions[i];
      stdout.writeln(
        '  - [$i] ${c.name ?? 'root'} (${c.width.toStringAsFixed(0)}x${c.height.toStringAsFixed(0)})',
      );
    }
    stdout.writeln('Animations (${res.ir.animations.length}):');
    for (int i = 0; i < res.ir.animations.length; i++) {
      final IrAnimation a = res.ir.animations[i];
      stdout.writeln(
        '  - [$i] ${a.name ?? 'default'} (${a.inPoint}..${a.outPoint} @ ${a.fps}fps)',
      );
    }
    if (res.ir.stateMachines.isNotEmpty) {
      stdout.writeln('StateMachines (${res.ir.stateMachines.length}):');
      for (final IrStateMachine sm in res.ir.stateMachines) {
        stdout.writeln('  - ${sm.name}');
      }
    }
  } on Object catch (e) {
    stderr.writeln('Error inspecting "$inputPath": $e');
    exitCode = _kExitDataErr;
  }
}
