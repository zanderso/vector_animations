// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_glsl/vector_animations_glsl.dart';

const String _kShaderSourceA = '''
#version 460 core
#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uFrame;
uniform float uDpr;
out vec4 fragColor;

void main() {
  vec2 uv = FlutterFragCoord().xy / max(uSize, vec2(1.0));
  if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) {
    fragColor = vec4(0.0);
    return;
  }
  float r = clamp(uFrame / 60.0, 0.0, 1.0);
  float g = 0.25;
  float b = uv.x < 0.5 ? 0.8 : 0.2;
  fragColor = vec4(r, g, b, 1.0);
}
''';

const String _kShaderSourceB = '''
#version 460 core
#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uFrame;
uniform float uDpr;
out vec4 fragColor;

void main() {
  vec2 uv = FlutterFragCoord().xy / max(uSize, vec2(1.0));
  if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) {
    fragColor = vec4(0.0);
    return;
  }
  fragColor = vec4(0.0, 1.0, 0.0, 1.0);
}
''';

const String _kAssetA = 'shaders/test_vector_anim_a.frag';
const String _kAssetB = 'shaders/test_vector_anim_b.frag';

Future<void> _compileTestShader({
  required String source,
  required String outputAssetPath,
  required Directory tempDir,
}) async {
  final Directory engineDir = File(Platform.resolvedExecutable).parent;
  final String exeSuffix = Platform.isWindows ? '.exe' : '';
  File impellerc = File('${engineDir.path}/impellerc$exeSuffix');
  Directory shaderLibDir = Directory('${engineDir.path}/shader_lib');

  if (!impellerc.existsSync()) {
    // Fallback: search PATH for flutter SDK.
    final ProcessResult which = Process.runSync(
      Platform.isWindows ? 'where' : 'which',
      <String>['flutter'],
    );
    if (which.exitCode == 0) {
      final String flutterBin =
          (which.stdout as String).trim().split('\n').first.trim();
      final Directory flutterRoot =
          File(flutterBin).resolveSymbolicLinksSync().isNotEmpty
              ? File(File(flutterBin).resolveSymbolicLinksSync()).parent.parent
              : File(flutterBin).parent.parent;
      final Directory artifactsEngine =
          Directory('${flutterRoot.path}/bin/cache/artifacts/engine');
      if (artifactsEngine.existsSync()) {
        for (final FileSystemEntity ent in artifactsEngine.listSync()) {
          if (ent is Directory) {
            final File cand = File('${ent.path}/impellerc$exeSuffix');
            final Directory candLib = Directory('${ent.path}/shader_lib');
            if (cand.existsSync() && candLib.existsSync()) {
              impellerc = cand;
              shaderLibDir = candLib;
              break;
            }
          }
        }
      }
    }
  }

  if (!impellerc.existsSync() || !shaderLibDir.existsSync()) {
    throw StateError(
      'Unable to locate impellerc/shader_lib next to ${Platform.resolvedExecutable}',
    );
  }

  final String safeName = outputAssetPath.replaceAll('/', '_');
  final File srcFile = File('${tempDir.path}/$safeName.glsl')
    ..writeAsStringSync(source);
  final File spirvFile = File('${tempDir.path}/$safeName.spirv');
  final File outFile = File('build/unit_test_assets/$outputAssetPath');
  outFile.parent.createSync(recursive: true);

  final ProcessResult res = Process.runSync(impellerc.path, <String>[
    '--sksl',
    '--runtime-stage-metal',
    '--runtime-stage-gles',
    '--runtime-stage-vulkan',
    '--iplr',
    '--input=${srcFile.path}',
    '--input-type=frag',
    '--sl=${outFile.path}',
    '--spirv=${spirvFile.path}',
    '--include=${shaderLibDir.path}',
  ]);
  if (res.exitCode != 0) {
    throw StateError(
      'impellerc failed (${res.exitCode}): ${res.stdout}\n${res.stderr}',
    );
  }
}

Future<Uint8List> _renderPainterToRgba(
  VectorAnimationShaderPainter painter, {
  required int width,
  required int height,
}) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(
    rec,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  painter.paint(canvas, ui.Size(width.toDouble(), height.toDouble()));
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(width, height);
  pic.dispose();
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  return bd!.buffer.asUint8List();
}

(int r, int g, int b, int a) _px(Uint8List rgba, int width, int x, int y) {
  final int i = (y * width + x) * 4;
  return (rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3]);
}

Future<CompiledAnimation> _buildDummyCompiledAnimation() async {
  final VectorAnimationData data = VectorAnimationData(
    width: 64,
    height: 64,
    fps: 60,
    inPoint: 0,
    outPoint: 60,
    flags: CodecFlags.none,
    strings: const <String>[],
    images: const <ImageAssetData>[],
    geometries: <GeometryData>[
      GeometryData.rect(x: 0, y: 0, width: 64, height: 64),
    ],
    shaders: const <ShaderData>[],
    paints: <PaintData>[
      PaintData(style: CodecPaintStyle.fill, color: 0xFFFFFFFF),
    ],
    textConfigs: const <TextConfigData>[],
    effects: const <EffectData>[],
    compositions: <CompositionData>[
      CompositionData(
        nameId: kNoResourceId,
        width: 64,
        height: 64,
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
        ],
      ),
    ],
    animations: <AnimationClipData>[
      AnimationClipData(
        nameId: kNoResourceId,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        loopMode: AnimationLoopMode.loop,
        tracks: const <TrackData>[],
      ),
    ],
    stateMachines: const <StateMachineData>[],
  );
  final Uint8List bytes = const VectorAnimationsCodec().encode(data);
  return CompiledAnimation.fromBytes(bytes);
}

void main() {
  late Directory tempDir;
  late ui.FragmentProgram progA;
  late ui.FragmentProgram progB;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    tempDir = Directory.systemTemp.createTempSync('va_glsl_test_');
    await _compileTestShader(
      source: _kShaderSourceA,
      outputAssetPath: _kAssetA,
      tempDir: tempDir,
    );
    await _compileTestShader(
      source: _kShaderSourceB,
      outputAssetPath: _kAssetB,
      tempDir: tempDir,
    );
    progA = await ui.FragmentProgram.fromAsset(_kAssetA);
    progB = await ui.FragmentProgram.fromAsset(_kAssetB);
  });

  tearDownAll(() {
    for (final String asset in <String>[_kAssetA, _kAssetB]) {
      final File f = File('build/unit_test_assets/$asset');
      if (f.existsSync()) f.deleteSync();
    }
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('Real compiled .frag rendering, pixels, BoxFit & Alignment', () {
    test(
        'VectorAnimationShaderPainter renders non-empty pixels varying with uFrame',
        () async {
      final VectorAnimationShaderPainter painterF0 =
          VectorAnimationShaderPainter(program: progA, frame: 0.0);
      final Uint8List rgba0 =
          await _renderPainterToRgba(painterF0, width: 32, height: 32);
      painterF0.dispose();

      final VectorAnimationShaderPainter painterF60 =
          VectorAnimationShaderPainter(program: progA, frame: 60.0);
      final Uint8List rgba60 =
          await _renderPainterToRgba(painterF60, width: 32, height: 32);
      painterF60.dispose();

      // Left half at frame 0: R ~= 0, G ~= 64, B ~= 204, A == 255.
      final (int r0, int g0, int b0, int a0) = _px(rgba0, 32, 8, 16);
      expect(a0, equals(255));
      expect(r0, lessThan(10));
      expect(g0, inInclusiveRange(55, 75));
      expect(b0, inInclusiveRange(195, 215));

      // Left half at frame 60: R ~= 255, G ~= 64, B ~= 204, A == 255.
      final (int r60, int g60, int b60, int a60) = _px(rgba60, 32, 8, 16);
      expect(a60, equals(255));
      expect(r60, greaterThan(245));
      expect(g60, inInclusiveRange(55, 75));
      expect(b60, inInclusiveRange(195, 215));

      // Right half has lower blue (~51).
      final (_, _, int bRight, int aRight) = _px(rgba60, 32, 24, 16);
      expect(aRight, equals(255));
      expect(bRight, inInclusiveRange(40, 62));
    });

    test('BoxFit and Alignment position and scale shader output accurately',
        () async {
      const Size design = Size(40, 40);

      final VectorAnimationShaderPainter leftPainter =
          VectorAnimationShaderPainter(
        program: progB,
        frame: 0.0,
        designSize: design,
        fit: BoxFit.contain,
        alignment: Alignment.centerLeft,
      );
      final Uint8List rgbaLeft =
          await _renderPainterToRgba(leftPainter, width: 80, height: 40);
      leftPainter.dispose();

      expect(_px(rgbaLeft, 80, 20, 20).$2, greaterThan(245)); // green on left
      expect(_px(rgbaLeft, 80, 20, 20).$4, equals(255));
      expect(_px(rgbaLeft, 80, 60, 20).$4, equals(0)); // transparent on right

      final VectorAnimationShaderPainter rightPainter =
          VectorAnimationShaderPainter(
        program: progB,
        frame: 0.0,
        designSize: design,
        fit: BoxFit.contain,
        alignment: Alignment.centerRight,
      );
      final Uint8List rgbaRight =
          await _renderPainterToRgba(rightPainter, width: 80, height: 40);
      rightPainter.dispose();

      expect(_px(rgbaRight, 80, 20, 20).$4, equals(0)); // transparent on left
      expect(_px(rgbaRight, 80, 60, 20).$2, greaterThan(245)); // green on right
      expect(_px(rgbaRight, 80, 60, 20).$4, equals(255));

      final VectorAnimationShaderPainter fillPainter =
          VectorAnimationShaderPainter(
        program: progB,
        frame: 0.0,
        designSize: design,
        fit: BoxFit.fill,
      );
      final Uint8List rgbaFill =
          await _renderPainterToRgba(fillPainter, width: 80, height: 40);
      fillPainter.dispose();

      expect(_px(rgbaFill, 80, 10, 20).$4, equals(255));
      expect(_px(rgbaFill, 80, 70, 20).$4, equals(255));
    });

    testWidgets(
        'VectorAnimationShader.asset loads real .frag and paints non-empty pixels',
        (
      WidgetTester tester,
    ) async {
      final GlobalKey boundaryKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: const Center(
            child: VectorAnimationShader.asset(
              _kAssetA,
              duration: Duration(seconds: 1),
              outPoint: 60.0,
              progress: 1.0,
              width: 32,
              height: 32,
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      await tester.pump();

      expect(find.byType(CustomPaint), findsOneWidget);
      final CustomPaint cp =
          tester.widget<CustomPaint>(find.byType(CustomPaint));
      final VectorAnimationShaderPainter painter =
          cp.painter! as VectorAnimationShaderPainter;
      expect(painter.frame, equals(60.0));
      expect(painter.shader, isNotNull);

      final Uint8List rgba = await tester.runAsync(() async {
            final RenderRepaintBoundary boundary = boundaryKey.currentContext!
                .findRenderObject()! as RenderRepaintBoundary;
            final ui.Image img = await boundary.toImage(pixelRatio: 1.0);
            final ByteData? bd =
                await img.toByteData(format: ui.ImageByteFormat.rawRgba);
            img.dispose();
            return bd!.buffer.asUint8List();
          }) ??
          Uint8List(0);

      // Verify at least one painted pixel has high red & full alpha (frame 60).
      bool foundRedPixel = false;
      for (int i = 0; i + 3 < rgba.length; i += 4) {
        if (rgba[i] > 240 && rgba[i + 3] == 255) {
          foundRedPixel = true;
          break;
        }
      }
      expect(foundRedPixel, isTrue);
    });

    testWidgets(
        'VectorAnimationShader.program renders synchronously on first frame', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        VectorAnimationShader.program(
          progB,
          duration: const Duration(seconds: 1),
          outPoint: 60.0,
          progress: 0.5,
          width: 48,
          height: 48,
          fit: BoxFit.cover,
          alignment: Alignment.topLeft,
          designSize: const Size(48, 48),
        ),
      );
      // Immediately mounted with CustomPaint — zero async loading frame.
      expect(find.byType(CustomPaint), findsOneWidget);
      final VectorAnimationShaderPainter painter = tester
          .widget<CustomPaint>(find.byType(CustomPaint))
          .painter! as VectorAnimationShaderPainter;
      expect(painter.program, same(progB));
      expect(painter.frame, equals(30.0));
      expect(painter.fit, equals(BoxFit.cover));
      expect(painter.alignment, equals(Alignment.topLeft));
      expect(painter.designSize, equals(const Size(48, 48)));
      expect(painter.shader, isNotNull);
    });
  });

  group('Shader lifecycle, caching & dispose() cleanup', () {
    test(
        'VectorAnimationShaderPainter reuses owned FragmentShader across paint() calls and disposes cleanly',
        () {
      final VectorAnimationShaderPainter painter =
          VectorAnimationShaderPainter(program: progA, frame: 0.0);
      expect(painter.ownedShader, isNull);
      expect(painter.isDisposed, isFalse);

      ui.FragmentShader? firstOwned;
      for (int i = 0; i < 5; i++) {
        final ui.PictureRecorder rec = ui.PictureRecorder();
        final ui.Canvas canvas = ui.Canvas(rec);
        painter.paint(canvas, const Size(16, 16));
        rec.endRecording().dispose();
        firstOwned ??= painter.ownedShader;
        expect(painter.ownedShader, isNotNull);
        expect(painter.ownedShader, same(firstOwned));
      }

      expect(firstOwned!.debugDisposed, isFalse);
      painter.dispose();
      expect(painter.isDisposed, isTrue);
      expect(painter.ownedShader, isNull);
      expect(firstOwned.debugDisposed, isTrue);
    });

    test(
        'VectorAnimationShaderPainter.dispose() does not dispose externally owned shader',
        () {
      final ui.FragmentShader externalShader = progA.fragmentShader();
      final VectorAnimationShaderPainter painter = VectorAnimationShaderPainter(
        program: progA,
        shader: externalShader,
        frame: 0.0,
      );
      final ui.PictureRecorder rec = ui.PictureRecorder();
      painter.paint(ui.Canvas(rec), const Size(16, 16));
      rec.endRecording().dispose();

      expect(painter.ownedShader, isNull);
      painter.dispose();
      expect(externalShader.debugDisposed, isFalse);
      externalShader.dispose();
      expect(externalShader.debugDisposed, isTrue);
    });

    testWidgets(
        'VectorAnimationShader reuses one FragmentShader across ticks and disposes on unmount',
        (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        VectorAnimationShader.program(
          progA,
          duration: const Duration(seconds: 1),
          outPoint: 60.0,
          autoPlay: true,
          width: 40,
          height: 40,
        ),
      );

      final ui.FragmentShader shader0 = (tester
              .widget<CustomPaint>(find.byType(CustomPaint))
              .painter! as VectorAnimationShaderPainter)
          .shader!;
      expect(shader0.debugDisposed, isFalse);

      await tester.pump(const Duration(milliseconds: 250));
      final ui.FragmentShader shader1 = (tester
              .widget<CustomPaint>(find.byType(CustomPaint))
              .painter! as VectorAnimationShaderPainter)
          .shader!;
      expect(shader1, same(shader0));

      // Unmount widget -> cached FragmentShader must be disposed.
      await tester.pumpWidget(const SizedBox.shrink());
      expect(shader0.debugDisposed, isTrue);
    });
  });

  group('Controller sync and progress/repeat/autoPlay/duration updates', () {
    testWidgets('synchronizes frame with external VectorAnimationController', (
      WidgetTester tester,
    ) async {
      final CompiledAnimation compiled =
          (await tester.runAsync(_buildDummyCompiledAnimation))!;
      final VectorAnimationController ctrl = VectorAnimationController()
        ..attach(compiled);
      addTearDown(() {
        ctrl.dispose();
        compiled.dispose();
      });

      ctrl.seek(0.0);
      await tester.pumpWidget(
        VectorAnimationShader.program(
          progA,
          duration: const Duration(seconds: 2),
          inPoint: 10.0,
          outPoint: 60.0,
          controller: ctrl,
          width: 32,
          height: 32,
        ),
      );

      double currentFrame() =>
          (tester.widget<CustomPaint>(find.byType(CustomPaint)).painter!
                  as VectorAnimationShaderPainter)
              .frame;

      expect(currentFrame(), closeTo(10.0, 1e-4));

      ctrl.seek(0.5);
      await tester.pump();
      expect(currentFrame(), closeTo(35.0, 1e-4));

      ctrl.seek(1.0);
      await tester.pump();
      expect(currentFrame(), closeTo(60.0, 1e-4));
    });

    testWidgets('updates autoPlay, repeat, duration, and progress dynamically',
        (
      WidgetTester tester,
    ) async {
      double currentFrame() =>
          (tester.widget<CustomPaint>(find.byType(CustomPaint)).painter!
                  as VectorAnimationShaderPainter)
              .frame;

      // 1. autoPlay: false stays pinned at inPoint.
      await tester.pumpWidget(
        VectorAnimationShader.program(
          progA,
          duration: const Duration(milliseconds: 400),
          outPoint: 100.0,
          autoPlay: false,
          repeat: true,
          width: 32,
          height: 32,
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(currentFrame(), equals(0.0));

      // 2. autoPlay: true starts advancing.
      await tester.pumpWidget(
        VectorAnimationShader.program(
          progA,
          duration: const Duration(milliseconds: 400),
          outPoint: 100.0,
          autoPlay: true,
          repeat: true,
          width: 32,
          height: 32,
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(currentFrame(), closeTo(50.0, 5.0));

      // 3. Toggle repeat: true -> false stops at 100.0 instead of looping.
      await tester.pumpWidget(
        VectorAnimationShader.program(
          progA,
          duration: const Duration(milliseconds: 400),
          outPoint: 100.0,
          autoPlay: true,
          repeat: false,
          width: 32,
          height: 32,
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(currentFrame(), closeTo(100.0, 1e-3));
      await tester.pump(const Duration(milliseconds: 200));
      expect(currentFrame(), closeTo(100.0, 1e-3));

      // 4. Update duration + toggle repeat back to true resumes looping.
      await tester.pumpWidget(
        VectorAnimationShader.program(
          progA,
          duration: const Duration(milliseconds: 1000),
          outPoint: 100.0,
          autoPlay: true,
          repeat: true,
          width: 32,
          height: 32,
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(currentFrame(), closeTo(25.0, 5.0));

      // 5. Explicit progress overrides internal playback.
      await tester.pumpWidget(
        VectorAnimationShader.program(
          progA,
          duration: const Duration(milliseconds: 1000),
          outPoint: 100.0,
          autoPlay: true,
          repeat: true,
          progress: 0.75,
          width: 32,
          height: 32,
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(currentFrame(), closeTo(75.0, 1e-4));
    });
  });

  group('didUpdateWidget hot-swap & async load-generation race', () {
    testWidgets(
        'hot-swapping program disposes old shader and mounts new program', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        VectorAnimationShader.program(
          progA,
          duration: const Duration(seconds: 1),
          outPoint: 60.0,
          progress: 0.0,
          width: 32,
          height: 32,
        ),
      );
      final ui.FragmentShader oldShader = (tester
              .widget<CustomPaint>(find.byType(CustomPaint))
              .painter! as VectorAnimationShaderPainter)
          .shader!;
      expect(oldShader.debugDisposed, isFalse);

      await tester.pumpWidget(
        VectorAnimationShader.program(
          progB,
          duration: const Duration(seconds: 1),
          outPoint: 60.0,
          progress: 0.0,
          width: 32,
          height: 32,
        ),
      );

      expect(oldShader.debugDisposed, isTrue);
      final VectorAnimationShaderPainter newPainter = tester
          .widget<CustomPaint>(find.byType(CustomPaint))
          .painter! as VectorAnimationShaderPainter;
      expect(newPainter.program, same(progB));
      expect(newPainter.shader, isNotNull);
      expect(newPainter.shader!.debugDisposed, isFalse);
    });

    testWidgets(
        'load-generation counter prevents stale async asset load from overwriting newer swap',
        (
      WidgetTester tester,
    ) async {
      final Completer<ui.FragmentProgram> slowA =
          Completer<ui.FragmentProgram>();
      final Completer<ui.FragmentProgram> fastB =
          Completer<ui.FragmentProgram>();

      Future<ui.FragmentProgram> loader(String asset) {
        if (asset == 'slow_a.frag') return slowA.future;
        if (asset == 'fast_b.frag') return fastB.future;
        return Future<ui.FragmentProgram>.error(
            StateError('unexpected $asset'));
      }

      // 1. Mount asset A -> shows placeholder while slowA is pending.
      await tester.pumpWidget(
        VectorAnimationShader.asset(
          'slow_a.frag',
          duration: const Duration(seconds: 1),
          outPoint: 60.0,
          progress: 0.0,
          programLoader: loader,
          placeholderBuilder: (_) => const SizedBox(key: Key('loading')),
        ),
      );
      expect(find.byKey(const Key('loading')), findsOneWidget);

      // 2. Swap to asset B BEFORE asset A finishes.
      await tester.pumpWidget(
        VectorAnimationShader.asset(
          'fast_b.frag',
          duration: const Duration(seconds: 1),
          outPoint: 60.0,
          progress: 0.0,
          programLoader: loader,
          placeholderBuilder: (_) => const SizedBox(key: Key('loading')),
        ),
      );

      // 3. Asset B completes first -> mounts progB.
      fastB.complete(progB);
      await tester.pump();
      await tester.pump();

      expect(find.byType(CustomPaint), findsOneWidget);
      final VectorAnimationShaderPainter painterAfterB = tester
          .widget<CustomPaint>(find.byType(CustomPaint))
          .painter! as VectorAnimationShaderPainter;
      expect(painterAfterB.program, same(progB));
      final ui.FragmentShader shaderB = painterAfterB.shader!;

      // 4. Stale asset A finishes late -> MUST be ignored!
      slowA.complete(progA);
      await tester.pump();
      await tester.pump();

      final VectorAnimationShaderPainter painterAfterStaleA = tester
          .widget<CustomPaint>(find.byType(CustomPaint))
          .painter! as VectorAnimationShaderPainter;
      expect(painterAfterStaleA.program, same(progB));
      expect(painterAfterStaleA.shader, same(shaderB));
      expect(shaderB.debugDisposed, isFalse);
    });

    testWidgets(
        'stale async asset failure cannot overwrite newer successful load', (
      WidgetTester tester,
    ) async {
      final Completer<ui.FragmentProgram> failingOld =
          Completer<ui.FragmentProgram>();
      final Completer<ui.FragmentProgram> goodNew =
          Completer<ui.FragmentProgram>();

      Future<ui.FragmentProgram> loader(String asset) =>
          asset == 'old.frag' ? failingOld.future : goodNew.future;

      await tester.pumpWidget(
        VectorAnimationShader.asset(
          'old.frag',
          duration: const Duration(seconds: 1),
          outPoint: 60.0,
          progress: 0.0,
          programLoader: loader,
          errorBuilder: (_, __, ___) => const SizedBox(key: Key('err')),
        ),
      );

      await tester.pumpWidget(
        VectorAnimationShader.asset(
          'new.frag',
          duration: const Duration(seconds: 1),
          outPoint: 60.0,
          progress: 0.0,
          programLoader: loader,
          errorBuilder: (_, __, ___) => const SizedBox(key: Key('err')),
        ),
      );

      goodNew.complete(progB);
      await tester.pump();
      await tester.pump();
      expect(find.byType(CustomPaint), findsOneWidget);

      failingOld.completeError(Exception('stale network/asset failure'));
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('err')), findsNothing);
      expect(find.byType(CustomPaint), findsOneWidget);
    });
  });

  group('errorBuilder, placeholderBuilder & Directionality-free fallback', () {
    testWidgets(
        'default error fallback does not crash without Directionality or DefaultTextStyle',
        (
      WidgetTester tester,
    ) async {
      // Notice: NO MaterialApp, NO Directionality, NO DefaultTextStyle!
      await tester.pumpWidget(
        const Center(
          child: VectorAnimationShader.asset(
            'shaders/nonexistent_test.frag',
            duration: Duration(seconds: 1),
            outPoint: 60.0,
            autoPlay: false,
            width: 64,
            height: 64,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.byType(Text), findsNothing);
      final Size boxSize = tester.getSize(find.byType(VectorAnimationShader));
      expect(boxSize, equals(const Size(64, 64)));
    });

    testWidgets(
        'renders placeholderBuilder while loading and errorBuilder on failure',
        (
      WidgetTester tester,
    ) async {
      final Completer<ui.FragmentProgram> pending =
          Completer<ui.FragmentProgram>();
      Object? capturedError;
      StackTrace? capturedStack;

      await tester.pumpWidget(
        VectorAnimationShader.asset(
          'shaders/will_fail.frag',
          duration: const Duration(seconds: 1),
          outPoint: 60.0,
          autoPlay: false,
          programLoader: (_) => pending.future,
          placeholderBuilder: (_) => const SizedBox(
            key: Key('custom_placeholder'),
            width: 30,
            height: 30,
          ),
          errorBuilder: (_, Object error, StackTrace stack) {
            capturedError = error;
            capturedStack = stack;
            return const SizedBox(
              key: Key('custom_error'),
              width: 40,
              height: 40,
            );
          },
        ),
      );

      expect(find.byKey(const Key('custom_placeholder')), findsOneWidget);
      expect(find.byKey(const Key('custom_error')), findsNothing);

      pending.completeError(
        StateError('missing shader asset'),
        StackTrace.current,
      );
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('custom_placeholder')), findsNothing);
      expect(find.byKey(const Key('custom_error')), findsOneWidget);
      expect(capturedError, isA<StateError>());
      expect(capturedStack, isNotNull);
    });
  });

  group('Zero-rebuild animation ticks & CustomPaint flags', () {
    testWidgets(
        'internal controller ticks paint updated frames with zero widget rebuilds',
        (WidgetTester tester) async {
      final GlobalKey boundaryKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: Center(
            child: VectorAnimationShader.program(
              progA,
              duration: const Duration(milliseconds: 1000),
              outPoint: 60.0,
              autoPlay: true,
              repeat: false,
              width: 32,
              height: 32,
            ),
          ),
        ),
      );

      final CustomPaint cpInitial =
          tester.widget<CustomPaint>(find.byType(CustomPaint));
      final VectorAnimationShaderPainter painterInitial =
          cpInitial.painter! as VectorAnimationShaderPainter;
      expect(cpInitial.isComplex, isTrue);
      expect(cpInitial.willChange, isTrue);
      expect(painterInitial.repaint, isNotNull);
      expect(painterInitial.frameProvider, isNotNull);

      Future<int> sampleCenterRed() async {
        final Uint8List rgba = await tester.runAsync(() async {
              final RenderRepaintBoundary boundary = boundaryKey.currentContext!
                  .findRenderObject()! as RenderRepaintBoundary;
              final ui.Image img = await boundary.toImage(pixelRatio: 1.0);
              final ByteData? bd =
                  await img.toByteData(format: ui.ImageByteFormat.rawRgba);
              img.dispose();
              return bd!.buffer.asUint8List();
            }) ??
            Uint8List(0);
        // Center of 800x600 viewport contains the 32x32 centered widget.
        final RenderRepaintBoundary boundary = boundaryKey.currentContext!
            .findRenderObject()! as RenderRepaintBoundary;
        final int w = boundary.size.width.round();
        final int h = boundary.size.height.round();
        return _px(rgba, w, w ~/ 2, h ~/ 2).$1;
      }

      final int redAtStart = await sampleCenterRed();
      expect(redAtStart, lessThan(10));

      int rebuildCount = 0;
      final RebuildDirtyWidgetCallback? prevCallback =
          debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
        rebuildCount++;
        prevCallback?.call(e, builtOnce);
      };
      addTearDown(() => debugOnRebuildDirtyWidget = prevCallback);

      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(rebuildCount, equals(0));
      final CustomPaint cpAfter =
          tester.widget<CustomPaint>(find.byType(CustomPaint));
      expect(cpAfter, same(cpInitial));
      expect(cpAfter.painter, same(painterInitial));
      expect(painterInitial.frame, closeTo(60.0, 1e-3));

      final int redAtEnd = await sampleCenterRed();
      expect(redAtEnd, greaterThan(240));
    });

    testWidgets(
        'external VectorAnimationController ticks paint updated frames with zero widget rebuilds',
        (WidgetTester tester) async {
      final CompiledAnimation compiled =
          (await tester.runAsync(_buildDummyCompiledAnimation))!;
      final VectorAnimationController ctrl = VectorAnimationController()
        ..attach(compiled);
      addTearDown(() {
        ctrl.dispose();
        compiled.dispose();
      });

      ctrl.seek(0.0);
      final GlobalKey boundaryKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: Center(
            child: VectorAnimationShader.program(
              progA,
              duration: const Duration(seconds: 1),
              inPoint: 0.0,
              outPoint: 60.0,
              controller: ctrl,
              autoPlay: false,
              width: 32,
              height: 32,
            ),
          ),
        ),
      );

      final CustomPaint cpInitial =
          tester.widget<CustomPaint>(find.byType(CustomPaint));
      final VectorAnimationShaderPainter painterInitial =
          cpInitial.painter! as VectorAnimationShaderPainter;
      expect(cpInitial.isComplex, isTrue);
      expect(cpInitial.willChange, isTrue);
      expect(painterInitial.repaint, same(ctrl));
      expect(painterInitial.frameProvider, isNotNull);

      Future<int> sampleCenterRed() async {
        final Uint8List rgba = await tester.runAsync(() async {
              final RenderRepaintBoundary boundary = boundaryKey.currentContext!
                  .findRenderObject()! as RenderRepaintBoundary;
              final ui.Image img = await boundary.toImage(pixelRatio: 1.0);
              final ByteData? bd =
                  await img.toByteData(format: ui.ImageByteFormat.rawRgba);
              img.dispose();
              return bd!.buffer.asUint8List();
            }) ??
            Uint8List(0);
        final RenderRepaintBoundary boundary = boundaryKey.currentContext!
            .findRenderObject()! as RenderRepaintBoundary;
        final int w = boundary.size.width.round();
        final int h = boundary.size.height.round();
        return _px(rgba, w, w ~/ 2, h ~/ 2).$1;
      }

      expect(await sampleCenterRed(), lessThan(10));

      int rebuildCount = 0;
      final RebuildDirtyWidgetCallback? prevCallback =
          debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
        rebuildCount++;
        prevCallback?.call(e, builtOnce);
      };
      addTearDown(() => debugOnRebuildDirtyWidget = prevCallback);

      ctrl.seek(0.5);
      await tester.pump();
      expect(rebuildCount, equals(0));
      expect(painterInitial.frame, closeTo(30.0, 1e-4));

      ctrl.seek(1.0);
      await tester.pump();
      expect(rebuildCount, equals(0));
      expect(
        tester.widget<CustomPaint>(find.byType(CustomPaint)),
        same(cpInitial),
      );
      expect(painterInitial.frame, closeTo(60.0, 1e-4));
      expect(await sampleCenterRed(), greaterThan(240));

      // Updating inPoint/outPoint refreshes the frameProvider and repaints.
      debugOnRebuildDirtyWidget = prevCallback;
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: Center(
            child: VectorAnimationShader.program(
              progA,
              duration: const Duration(seconds: 1),
              inPoint: 0.0,
              outPoint: 30.0,
              controller: ctrl,
              autoPlay: false,
              width: 32,
              height: 32,
            ),
          ),
        ),
      );
      final VectorAnimationShaderPainter painterUpdated = tester
          .widget<CustomPaint>(find.byType(CustomPaint))
          .painter! as VectorAnimationShaderPainter;
      expect(painterUpdated.frame, closeTo(30.0, 1e-4));
      expect(painterUpdated.shouldRepaint(painterInitial), isTrue);
    });

    testWidgets(
        'sets isComplex and willChange accurately across playback modes',
        (WidgetTester tester) async {
      // Static progress -> isComplex: true, willChange: false.
      await tester.pumpWidget(
        VectorAnimationShader.program(
          progA,
          duration: const Duration(seconds: 1),
          outPoint: 60.0,
          progress: 0.5,
          autoPlay: true,
          width: 32,
          height: 32,
        ),
      );
      CustomPaint cp = tester.widget<CustomPaint>(find.byType(CustomPaint));
      expect(cp.isComplex, isTrue);
      expect(cp.willChange, isFalse);

      // Paused internal controller (autoPlay: false) -> willChange: false.
      await tester.pumpWidget(
        VectorAnimationShader.program(
          progA,
          duration: const Duration(seconds: 1),
          outPoint: 60.0,
          autoPlay: false,
          width: 32,
          height: 32,
        ),
      );
      cp = tester.widget<CustomPaint>(find.byType(CustomPaint));
      expect(cp.isComplex, isTrue);
      expect(cp.willChange, isFalse);

      // Playing internal controller (autoPlay: true) -> willChange: true.
      await tester.pumpWidget(
        VectorAnimationShader.program(
          progA,
          duration: const Duration(seconds: 1),
          outPoint: 60.0,
          autoPlay: true,
          width: 32,
          height: 32,
        ),
      );
      cp = tester.widget<CustomPaint>(find.byType(CustomPaint));
      expect(cp.isComplex, isTrue);
      expect(cp.willChange, isTrue);
    });
  });

  group('VectorAnimationShaderPainter API, shouldRepaint & dispose', () {
    test(
        'supports static frame and dynamic frameProvider + repaint with cached Paint',
        () async {
      // Backwards-compatible static frame usage.
      final VectorAnimationShaderPainter staticPainter =
          VectorAnimationShaderPainter(program: progA, frame: 30.0);
      expect(staticPainter.frame, equals(30.0));
      expect(staticPainter.frameProvider, isNull);
      expect(staticPainter.repaint, isNull);
      staticPainter.dispose();

      // Dynamic frameProvider + repaint listenable.
      final ValueNotifier<double> frameNotifier = ValueNotifier<double>(0.0);
      addTearDown(frameNotifier.dispose);
      final VectorAnimationShaderPainter dynamicPainter =
          VectorAnimationShaderPainter(
        program: progA,
        repaint: frameNotifier,
        frameProvider: () => frameNotifier.value,
      );
      expect(dynamicPainter.repaint, same(frameNotifier));
      expect(dynamicPainter.frame, equals(0.0));

      final Uint8List rgba0 =
          await _renderPainterToRgba(dynamicPainter, width: 16, height: 16);
      expect(_px(rgba0, 16, 4, 8).$1, lessThan(10));

      frameNotifier.value = 60.0;
      expect(dynamicPainter.frame, equals(60.0));
      final Uint8List rgba60 =
          await _renderPainterToRgba(dynamicPainter, width: 16, height: 16);
      expect(_px(rgba60, 16, 4, 8).$1, greaterThan(245));

      // Dispose is idempotent and prevents subsequent paints.
      dynamicPainter.dispose();
      expect(dynamicPainter.isDisposed, isTrue);
      expect(dynamicPainter.ownedShader, isNull);
      dynamicPainter.dispose();
      final Uint8List rgbaDisposed =
          await _renderPainterToRgba(dynamicPainter, width: 16, height: 16);
      expect(_px(rgbaDisposed, 16, 4, 8).$4, equals(0));
    });

    test('shouldRepaint compares all painter configuration fields accurately',
        () {
      final ChangeNotifier repaintA = ChangeNotifier();
      final ChangeNotifier repaintB = ChangeNotifier();
      addTearDown(() {
        repaintA.dispose();
        repaintB.dispose();
      });
      double providerA() => 10.0;
      double providerB() => 20.0;
      final ui.FragmentShader shaderA = progA.fragmentShader();
      final ui.FragmentShader shaderB = progA.fragmentShader();
      addTearDown(() {
        shaderA.dispose();
        shaderB.dispose();
      });

      final VectorAnimationShaderPainter baseStatic =
          VectorAnimationShaderPainter(
        program: progA,
        frame: 10.0,
        shader: shaderA,
        devicePixelRatio: 2.0,
        fit: BoxFit.contain,
        alignment: Alignment.center,
        designSize: const Size(64, 64),
        textDirection: TextDirection.ltr,
      );

      // Identical static configuration -> false.
      expect(
        VectorAnimationShaderPainter(
          program: progA,
          frame: 10.0,
          shader: shaderA,
          devicePixelRatio: 2.0,
          fit: BoxFit.contain,
          alignment: Alignment.center,
          designSize: const Size(64, 64),
          textDirection: TextDirection.ltr,
        ).shouldRepaint(baseStatic),
        isFalse,
      );

      // Each changed field triggers shouldRepaint == true.
      expect(
        VectorAnimationShaderPainter(
          program: progA,
          frame: 15.0,
          shader: shaderA,
          devicePixelRatio: 2.0,
          fit: BoxFit.contain,
          alignment: Alignment.center,
          designSize: const Size(64, 64),
          textDirection: TextDirection.ltr,
        ).shouldRepaint(baseStatic),
        isTrue,
      );
      expect(
        VectorAnimationShaderPainter(
          program: progB,
          frame: 10.0,
          shader: shaderA,
          devicePixelRatio: 2.0,
          fit: BoxFit.contain,
          alignment: Alignment.center,
          designSize: const Size(64, 64),
          textDirection: TextDirection.ltr,
        ).shouldRepaint(baseStatic),
        isTrue,
      );
      expect(
        VectorAnimationShaderPainter(
          program: progA,
          frame: 10.0,
          shader: shaderB,
          devicePixelRatio: 2.0,
          fit: BoxFit.contain,
          alignment: Alignment.center,
          designSize: const Size(64, 64),
          textDirection: TextDirection.ltr,
        ).shouldRepaint(baseStatic),
        isTrue,
      );
      expect(
        VectorAnimationShaderPainter(
          program: progA,
          frame: 10.0,
          shader: shaderA,
          devicePixelRatio: 3.0,
          fit: BoxFit.contain,
          alignment: Alignment.center,
          designSize: const Size(64, 64),
          textDirection: TextDirection.ltr,
        ).shouldRepaint(baseStatic),
        isTrue,
      );
      expect(
        VectorAnimationShaderPainter(
          program: progA,
          frame: 10.0,
          shader: shaderA,
          devicePixelRatio: 2.0,
          fit: BoxFit.cover,
          alignment: Alignment.center,
          designSize: const Size(64, 64),
          textDirection: TextDirection.ltr,
        ).shouldRepaint(baseStatic),
        isTrue,
      );
      expect(
        VectorAnimationShaderPainter(
          program: progA,
          frame: 10.0,
          shader: shaderA,
          devicePixelRatio: 2.0,
          fit: BoxFit.contain,
          alignment: Alignment.topLeft,
          designSize: const Size(64, 64),
          textDirection: TextDirection.ltr,
        ).shouldRepaint(baseStatic),
        isTrue,
      );
      expect(
        VectorAnimationShaderPainter(
          program: progA,
          frame: 10.0,
          shader: shaderA,
          devicePixelRatio: 2.0,
          fit: BoxFit.contain,
          alignment: Alignment.center,
          designSize: const Size(128, 128),
          textDirection: TextDirection.ltr,
        ).shouldRepaint(baseStatic),
        isTrue,
      );
      expect(
        VectorAnimationShaderPainter(
          program: progA,
          frame: 10.0,
          shader: shaderA,
          devicePixelRatio: 2.0,
          fit: BoxFit.contain,
          alignment: Alignment.center,
          designSize: const Size(64, 64),
          textDirection: TextDirection.rtl,
        ).shouldRepaint(baseStatic),
        isTrue,
      );

      // Dynamic frameProvider + repaint comparison.
      final VectorAnimationShaderPainter baseDynamic =
          VectorAnimationShaderPainter(
        program: progA,
        repaint: repaintA,
        frameProvider: providerA,
      );
      expect(
        VectorAnimationShaderPainter(
          program: progA,
          repaint: repaintA,
          frameProvider: providerA,
        ).shouldRepaint(baseDynamic),
        isFalse,
      );
      expect(
        VectorAnimationShaderPainter(
          program: progA,
          repaint: repaintB,
          frameProvider: providerA,
        ).shouldRepaint(baseDynamic),
        isTrue,
      );
      expect(
        VectorAnimationShaderPainter(
          program: progA,
          repaint: repaintA,
          frameProvider: providerB,
        ).shouldRepaint(baseDynamic),
        isTrue,
      );
    });
  });
}
