// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

String _repoPath(String relative) {
  final String candidate = '../$relative';
  if (File(candidate).existsSync()) return candidate;
  return relative;
}

const String _cleanSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128">
  <circle cx="64" cy="64" r="24" fill="#3a86ff">
    <animate attributeName="r" values="20;32;20" dur="1s" repeatCount="indefinite"/>
  </circle>
</svg>
''';

const String _svgWithDeadNode = '''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
  <rect x="0" y="0" width="10" height="10" visibility="hidden" fill="#ff0000"/>
  <circle cx="50" cy="50" r="20" fill="#00ff00"/>
</svg>
''';

const String _svgWithUnsupportedFeatures = '''
<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128">
  <defs>
    <filter id="fx">
      <feTurbulence type="fractalNoise" baseFrequency="0.05"/>
      <feDisplacementMap in="SourceGraphic" scale="10"/>
      <feMorphology operator="dilate" radius="2"/>
    </filter>
  </defs>
  <foreignObject x="0" y="0" width="64" height="64">
    <div>unsupported</div>
  </foreignObject>
  <circle cx="64" cy="64" r="24" fill="#3a86ff" filter="url(#fx)"/>
</svg>
''';

String _buildLottieJson({
  int w = 120,
  int h = 120,
  int ddd = 0,
  String? expression,
  bool splitPosition = false,
  String? slotId,
  List<double> color = const <double>[1, 0, 0, 1],
}) {
  final Map<String, Object?> opacityProp = <String, Object?>{
    'a': 0,
    'k': 100,
    if (expression != null) 'x': expression,
  };
  final Map<String, Object?> posProp = splitPosition
      ? <String, Object?>{
          's': true,
          'x': <String, Object?>{'a': 0, 'k': 60},
          'y': <String, Object?>{'a': 0, 'k': 60},
        }
      : <String, Object?>{
          'a': 0,
          'k': <double>[60, 60, 0],
        };
  return jsonEncode(<String, Object?>{
    'v': '5.7.4',
    'fr': 30,
    'ip': 0,
    'op': 30,
    'w': w,
    'h': h,
    'ddd': ddd,
    'nm': 'sample',
    'layers': <Object?>[
      <String, Object?>{
        'ddd': ddd,
        'ty': 4,
        'nm': 'rect',
        'ip': 0,
        'op': 30,
        'st': 0,
        'ks': <String, Object?>{
          'o': opacityProp,
          'r': <String, Object?>{'a': 0, 'k': 0},
          'p': posProp,
          'a': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[100, 100, 100],
          },
        },
        'shapes': <Object?>[
          <String, Object?>{
            'ty': 'rc',
            'p': <String, Object?>{
              'a': 0,
              'k': <double>[0, 0],
            },
            's': <String, Object?>{
              'a': 0,
              'k': <double>[40, 40],
            },
            'r': <String, Object?>{'a': 0, 'k': 0},
          },
          <String, Object?>{
            'ty': 'fl',
            'c': <String, Object?>{
              'a': 0,
              'k': color,
              if (slotId != null) 'sid': slotId,
            },
            'o': <String, Object?>{'a': 0, 'k': 100},
          },
        ],
      },
    ],
  });
}

Uint8List _makeDotLottieArchive({
  bool includeUnsupportedSecond = false,
}) {
  final Archive archive = Archive();
  final List<int> manifest = utf8.encode(
    jsonEncode(<String, Object?>{
      'version': '2.0',
      'initial': <String, Object?>{'animation': 'clean'},
      'animations': <Object?>[
        <String, Object?>{'id': 'clean'},
        <String, Object?>{'id': 'second'},
      ],
      'themes': <Object?>[
        <String, Object?>{'id': 'dark'},
      ],
    }),
  );
  final List<int> a1 = utf8.encode(_buildLottieJson(w: 100, h: 100));
  final List<int> a2 = utf8.encode(
    _buildLottieJson(
      w: 240,
      h: 180,
      ddd: includeUnsupportedSecond ? 1 : 0,
      expression:
          includeUnsupportedSecond ? 'var \$bm_rt; \$bm_rt = time * 10;' : null,
      slotId: 'fill_color',
      color: const <double>[1, 0, 0, 1],
    ),
  );
  final List<int> theme = utf8.encode(
    jsonEncode(<String, Object?>{
      'rules': <Object?>[
        <String, Object?>{
          'id': 'fill_color',
          'type': 'Color',
          'value': <double>[0, 1, 0, 1],
        },
      ],
    }),
  );
  archive
    ..addFile(ArchiveFile('manifest.json', manifest.length, manifest))
    ..addFile(ArchiveFile('a/clean.json', a1.length, a1))
    ..addFile(ArchiveFile('a/second.json', a2.length, a2))
    ..addFile(ArchiveFile('t/dark.json', theme.length, theme));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _makeRiveWithOutOfBandImage() {
  final RiveBinaryWriter w = RiveBinaryWriter();
  w.addObject(RiveTypeKey.backboard, <int, Object>{});
  w.addObject(RiveTypeKey.imageAsset, <int, Object>{
    RivePropKey.fileAssetId: 7,
    RivePropKey.fileAssetName: 'hero_bg.png',
  });
  w.addObject(RiveTypeKey.artboard, <int, Object>{
    RivePropKey.name: 'Main',
    RivePropKey.width: 128.0,
    RivePropKey.height: 128.0,
  });
  w.addObject(RiveTypeKey.image, <int, Object>{
    RivePropKey.name: 'HeroImage',
    RivePropKey.parentId: 0,
    RivePropKey.imageAssetId: 7,
  });
  return w.toBytes();
}

void main() {
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();

  group('VectorAnimationCompiler.inspectIr', () {
    test('inspects SVG directly without running optimization passes', () {
      final Uint8List bytes = Uint8List.fromList(utf8.encode(_svgWithDeadNode));
      final ({InputAnimationFormat format, IrDocument ir}) inspected =
          compiler.inspectIr(bytes, filenameHint: 'dead.svg');
      expect(inspected.format, equals(InputAnimationFormat.svg));
      expect(inspected.ir.compositions, hasLength(1));
      expect(inspected.ir.compositions.first.width, equals(100.0));
      // Unoptimized IR retains the hidden rect node that balanced optimization prunes.
      expect(inspected.ir.compositions.first.nodes.length, equals(2));
    });

    test('inspects Lottie JSON and dotLottie archives with animation/theme IDs',
        () {
      final Uint8List lottieBytes =
          Uint8List.fromList(utf8.encode(_buildLottieJson(w: 160, h: 90)));
      final ({InputAnimationFormat format, IrDocument ir}) lottieRes =
          compiler.inspectIr(lottieBytes, filenameHint: 'sample.json');
      expect(lottieRes.format, equals(InputAnimationFormat.lottieJson));
      expect(lottieRes.ir.compositions, hasLength(1));
      expect(lottieRes.ir.compositions.first.width, equals(160.0));
      expect(lottieRes.ir.animations, hasLength(1));

      final Uint8List dotLottieBytes = _makeDotLottieArchive();
      final ({InputAnimationFormat format, IrDocument ir}) dlRes =
          compiler.inspectIr(
        dotLottieBytes,
        dotLottieAnimationId: 'second',
        dotLottieThemeId: 'dark',
      );
      expect(dlRes.format, equals(InputAnimationFormat.dotLottie));
      expect(dlRes.ir.width, equals(240.0));
      expect(dlRes.ir.height, equals(180.0));
      expect(dlRes.ir.paints.first.color, equals(0xFF00FF00));
    });

    test('inspects multi-artboard Rive fixture (vehicles.riv) fast and cleanly',
        () {
      final File vehiclesFile = File(
        _repoPath('vector_animations/examples/gallery/assets/vehicles.riv'),
      );
      expect(vehiclesFile.existsSync(), isTrue);
      final Uint8List bytes = vehiclesFile.readAsBytesSync();

      final ({InputAnimationFormat format, IrDocument ir}) full =
          compiler.inspectIr(bytes, filenameHint: vehiclesFile.path);
      expect(full.format, equals(InputAnimationFormat.rive));
      expect(full.ir.compositions.length, greaterThan(1));
      final List<String?> names =
          full.ir.compositions.map((IrComposition c) => c.name).toList();
      expect(names, containsAll(<String>['Truck', 'Jeep']));
      expect(full.ir.animations, isNotEmpty);
      expect(full.ir.stateMachines, isNotEmpty);

      final ({InputAnimationFormat format, IrDocument ir}) jeepOnly =
          compiler.inspectIr(bytes, artboardName: 'Jeep');
      expect(jeepOnly.ir.compositions, hasLength(1));
      expect(jeepOnly.ir.compositions.first.name, equals('Jeep'));
    });
  });

  group('Frontend diagnostic warnings across all targets', () {
    test('SVG unsupported filters and <foreignObject> warn across all backends',
        () {
      final Uint8List warnBytes =
          Uint8List.fromList(utf8.encode(_svgWithUnsupportedFeatures));

      final CompilationResult vanim = compiler.compileBytes(warnBytes);
      expect(
        vanim.warnings,
        contains(allOf(
          contains('feDisplacementMap'),
          contains('feMorphology'),
          contains('feTurbulence'),
        )),
      );
      expect(vanim.warnings, contains(contains('<foreignObject>')));

      final GlslCompilationResult glsl = compiler.compileBytesToGlsl(warnBytes);
      expect(glsl.shader.warnings, contains(contains('feTurbulence')));
      expect(glsl.shader.warnings, contains(contains('<foreignObject>')));

      final FlutterGpuCompilationResult gpu =
          compiler.compileBytesToFlutterGpu(warnBytes);
      expect(gpu.gpu.warnings, contains(contains('feTurbulence')));
      expect(gpu.gpu.warnings, contains(contains('<foreignObject>')));

      // Auto target surfaces frontend diagnostics regardless of chosen backend.
      final AutoCompilationResult autoVanim = compiler.compileBytesAuto(
        warnBytes,
        context: const SelectionContext(
          deviceTier: DeviceTier.mobileMidLow,
          priority: SelectionPriority.minColdStart,
          platform: TargetPlatformCapability.skiaOrWeb,
        ),
      );
      expect(autoVanim.selection.selected, equals(OutputFormat.vanim));
      expect(autoVanim.warnings, contains(contains('<foreignObject>')));

      final AutoCompilationResult autoGlsl = compiler.compileBytesAuto(
        warnBytes,
        context: const SelectionContext(
          deviceTier: DeviceTier.desktopMetal,
          priority: SelectionPriority.maxFps,
        ),
      );
      expect(autoGlsl.selection.selected, equals(OutputFormat.glslShader));
      expect(autoGlsl.warnings, contains(contains('<foreignObject>')));

      final AutoCompilationResult autoGpu = compiler.compileBytesAuto(
        warnBytes,
        context: const SelectionContext(
          deviceTier: DeviceTier.desktopMetal,
          priority: SelectionPriority.balanced,
          renderedWidth: 900,
          renderedHeight: 900,
          devicePixelRatio: 2.0,
          isAppUsingFlutterGpu: true,
        ),
      );
      expect(autoGpu.warnings, contains(contains('<foreignObject>')));
    });

    test('clean SVG and 2D Lottie (with split x/y and empty x) emit 0 warnings',
        () {
      final Uint8List cleanSvgBytes =
          Uint8List.fromList(utf8.encode(_cleanSvg));
      expect(compiler.compileBytes(cleanSvgBytes).warnings, isEmpty);
      expect(
        compiler.compileBytesToGlsl(cleanSvgBytes).shader.warnings,
        isEmpty,
      );
      expect(
        compiler.compileBytesToFlutterGpu(cleanSvgBytes).gpu.warnings,
        isEmpty,
      );

      final String cleanLottie = _buildLottieJson(
        ddd: 0,
        expression: '',
        splitPosition: true,
      );
      final CompilationResult lottieRes =
          compiler.compileLottieJson(cleanLottie);
      expect(lottieRes.warnings, isEmpty);
    });

    test('Lottie JSON, TGS, and dotLottie warn on 3D layers and expressions',
        () {
      final String raw3dExpr = _buildLottieJson(
        ddd: 1,
        expression: 'var \$bm_rt; \$bm_rt = mul(time, 50);',
      );
      final CompilationResult jsonRes = compiler.compileLottieJson(raw3dExpr);
      expect(jsonRes.warnings, contains(contains('3D layers')));
      expect(jsonRes.warnings, contains(contains('expressions')));

      final Uint8List tgsBytes =
          Uint8List.fromList(GZipEncoder().encode(utf8.encode(raw3dExpr)));
      final CompilationResult tgsRes = compiler.compileTgs(tgsBytes);
      expect(tgsRes.warnings, contains(contains('TGS: 3D layers')));
      expect(tgsRes.warnings, contains(contains('TGS: Unbaked')));

      final Uint8List dotLottieBytes =
          _makeDotLottieArchive(includeUnsupportedSecond: true);
      final CompilationResult cleanAnim = compiler.compileDotLottie(
        dotLottieBytes,
        animationId: 'clean',
      );
      expect(cleanAnim.warnings, isEmpty);

      final CompilationResult secondAnim = compiler.compileDotLottie(
        dotLottieBytes,
        animationId: 'second',
      );
      expect(secondAnim.warnings, contains(contains('dotLottie: 3D layers')));
      expect(secondAnim.warnings, contains(contains('dotLottie: Unbaked')));

      // Unspecified animationId scans archive animation entries and deduplicates.
      final CompilationResult allAnims =
          compiler.compileDotLottie(dotLottieBytes);
      expect(allAnims.warnings, hasLength(2));
    });

    test('Rive out-of-band image asset emits unresolved placeholder warning',
        () {
      final Uint8List rivBytes = _makeRiveWithOutOfBandImage();
      final CompilationResult res = compiler.compileRive(rivBytes);
      expect(
        res.warnings,
        contains(allOf(
          contains('out-of-band image asset'),
          contains('hero_bg.png'),
        )),
      );
    });
  });

  group('CLI --list-animations, --warn, and --strict', () {
    late Directory tmpDir;
    late String cliKernelPath;
    late File cleanSvgFile;
    late File warnSvgFile;
    late File dotLottieFile;

    ProcessResult runCli(List<String> args) => Process.runSync(
          Platform.resolvedExecutable,
          <String>[cliKernelPath, ...args],
        );

    setUpAll(() {
      tmpDir = Directory.systemTemp.createTempSync('vanim_cli_diag_test_');
      cliKernelPath = '${tmpDir.path}/compiler_cli.dill';
      final ProcessResult compileRes = Process.runSync(
        Platform.resolvedExecutable,
        <String>[
          'compile',
          'kernel',
          'bin/vector_animations_compiler.dart',
          '-o',
          cliKernelPath,
        ],
      );
      expect(
        compileRes.exitCode,
        equals(0),
        reason: 'Failed to compile CLI kernel: ${compileRes.stderr}',
      );
      cleanSvgFile = File('${tmpDir.path}/clean.svg')
        ..writeAsStringSync(_cleanSvg);
      warnSvgFile = File('${tmpDir.path}/warn.svg')
        ..writeAsStringSync(_svgWithUnsupportedFeatures);
      dotLottieFile = File('${tmpDir.path}/multi.lottie')
        ..writeAsBytesSync(_makeDotLottieArchive());
    });

    tearDownAll(() {
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test('--help documents --warn and --strict flags', () {
      final ProcessResult res = runCli(<String>['--help']);
      expect(res.exitCode, equals(0));
      final String out = res.stdout as String;
      expect(out, contains('--warn'));
      expect(out, contains('--strict'));
    });

    test('--list-animations preserves exact output on vehicles.riv & dotLottie',
        () {
      final File vehiclesFile = File(
        _repoPath('vector_animations/examples/gallery/assets/vehicles.riv'),
      );
      expect(vehiclesFile.existsSync(), isTrue);

      final ProcessResult rivRes = runCli(<String>[
        '-i',
        vehiclesFile.path,
        '--list-animations',
      ]);
      expect(rivRes.exitCode, equals(0), reason: '${rivRes.stderr}');
      final String rivOut = rivRes.stdout as String;
      expect(rivOut, contains('Format: rive'));
      expect(rivOut, contains('Artboards/Compositions ('));
      expect(rivOut, contains('Truck'));
      expect(rivOut, contains('Jeep'));
      expect(rivOut, contains('Animations ('));
      expect(rivOut, contains('StateMachines ('));

      final ProcessResult dlRes = runCli(<String>[
        '-i',
        dotLottieFile.path,
        '--list-animations',
      ]);
      expect(dlRes.exitCode, equals(0), reason: '${dlRes.stderr}');
      final String dlOut = dlRes.stdout as String;
      expect(dlOut, contains('Format: dotLottie (v2.0)'));
      expect(dlOut, contains('Initial animation: clean'));
      expect(dlOut, contains('  - clean'));
      expect(dlOut, contains('  - second'));
      expect(dlOut, contains('Themes (1):'));
      expect(dlOut, contains('  - dark'));
    });

    test('default invocation stays completely quiet even when warnings exist',
        () {
      for (final String fmt in const <String>[
        'vanim',
        'glsl',
        'flutter_gpu',
        'auto',
      ]) {
        final String outPath = '${tmpDir.path}/quiet_$fmt.out';
        final ProcessResult res = runCli(<String>[
          '-i',
          warnSvgFile.path,
          '-o',
          outPath,
          '--output-format=$fmt',
        ]);
        expect(res.exitCode, equals(0), reason: 'fmt=$fmt ${res.stderr}');
        expect((res.stdout as String).trim(), isEmpty, reason: 'fmt=$fmt');
        expect((res.stderr as String).trim(), isEmpty, reason: 'fmt=$fmt');
        expect(File(outPath).existsSync(), isTrue, reason: 'fmt=$fmt');
      }
    });

    test('--warn prints warnings to stderr, writes output, and exits 0', () {
      for (final String fmt in const <String>[
        'vanim',
        'glsl',
        'flutter_gpu',
        'auto',
      ]) {
        final String outPath = '${tmpDir.path}/warn_$fmt.out';
        final ProcessResult res = runCli(<String>[
          '-i',
          warnSvgFile.path,
          '-o',
          outPath,
          '--output-format=$fmt',
          '--warn',
        ]);
        expect(res.exitCode, equals(0), reason: 'fmt=$fmt ${res.stderr}');
        expect((res.stdout as String).trim(), isEmpty, reason: 'fmt=$fmt');
        final String err = res.stderr as String;
        expect(err, contains('Warning: SVG: Unsupported <filter>'),
            reason: 'fmt=$fmt');
        expect(err, contains('Warning: SVG: <foreignObject>'),
            reason: 'fmt=$fmt');
        expect(File(outPath).existsSync(), isTrue, reason: 'fmt=$fmt');
      }

      // --warn + --stats emits warnings to stderr only (no duplicates on stdout).
      final String statsPath = '${tmpDir.path}/warn_stats.vanim';
      final ProcessResult warnStats = runCli(<String>[
        '-i',
        warnSvgFile.path,
        '-o',
        statsPath,
        '--warn',
        '--stats',
      ]);
      expect(warnStats.exitCode, equals(0));
      expect(warnStats.stderr as String, contains('Warning: SVG:'));
      expect(warnStats.stdout as String, contains('Format: svg'));
      expect(warnStats.stdout as String, isNot(contains('Warning:')));
    });

    test('--strict fails with exit 65 and writes no output on warnings', () {
      for (final String fmt in const <String>[
        'vanim',
        'glsl',
        'flutter_gpu',
        'auto',
      ]) {
        final String outPath = '${tmpDir.path}/strict_fail_$fmt.out';
        final ProcessResult res = runCli(<String>[
          '-i',
          warnSvgFile.path,
          '-o',
          outPath,
          '--output-format=$fmt',
          '--strict',
        ]);
        expect(res.exitCode, equals(65), reason: 'fmt=$fmt ${res.stderr}');
        expect((res.stdout as String).trim(), isEmpty, reason: 'fmt=$fmt');
        final String err = res.stderr as String;
        expect(err, contains('Warning:'), reason: 'fmt=$fmt');
        expect(
          err,
          contains('warning(s) treated as errors (--strict).'),
          reason: 'fmt=$fmt',
        );
        expect(
          File(outPath).existsSync(),
          isFalse,
          reason: 'Output file must not be written when --strict fails ($fmt)',
        );
      }
    });

    test('--strict succeeds with exit 0 and writes output on clean SVG', () {
      for (final String fmt in const <String>[
        'vanim',
        'glsl',
        'flutter_gpu',
        'auto',
      ]) {
        final String outPath = '${tmpDir.path}/strict_ok_$fmt.out';
        final ProcessResult res = runCli(<String>[
          '-i',
          cleanSvgFile.path,
          '-o',
          outPath,
          '--output-format=$fmt',
          '--strict',
        ]);
        expect(res.exitCode, equals(0), reason: 'fmt=$fmt ${res.stderr}');
        expect((res.stdout as String).trim(), isEmpty, reason: 'fmt=$fmt');
        expect((res.stderr as String).trim(), isEmpty, reason: 'fmt=$fmt');
        expect(File(outPath).existsSync(), isTrue, reason: 'fmt=$fmt');
      }
    });
  });
}
