// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_glsl/vector_animations_glsl.dart';

const String _kParityShaderSource = '''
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
  float g = 0.8;
  float b = 0.2;
  fragColor = vec4(r, g, b, 1.0);
}
''';

const String _kParityAsset = 'shaders/test_parity_shader.frag';

Future<void> _compileParityShader({
  required String source,
  required String outputAssetPath,
  required Directory tempDir,
}) async {
  final Directory engineDir = File(Platform.resolvedExecutable).parent;
  final String exeSuffix = Platform.isWindows ? '.exe' : '';
  File impellerc = File('${engineDir.path}/impellerc$exeSuffix');
  Directory shaderLibDir = Directory('${engineDir.path}/shader_lib');

  if (!impellerc.existsSync()) {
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

Future<Uint8List> _renderPainterRgba(
  VectorAnimationShaderPainter painter, {
  int width = 16,
  int height = 16,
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

VectorAnimationShaderPainter _findPainter(WidgetTester tester) =>
    tester.widget<CustomPaint>(find.byType(CustomPaint)).painter!
        as VectorAnimationShaderPainter;

void main() {
  late Directory tempDir;
  late ui.FragmentProgram prog;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    tempDir = Directory.systemTemp.createTempSync('va_glsl_parity_test_');
    await _compileParityShader(
      source: _kParityShaderSource,
      outputAssetPath: _kParityAsset,
      tempDir: tempDir,
    );
    prog = await ui.FragmentProgram.fromAsset(_kParityAsset);
  });

  tearDown(() {
    VectorAnimationShader.clearProgramCache();
  });

  tearDownAll(() {
    final File f = File('build/unit_test_assets/$_kParityAsset');
    if (f.existsSync()) f.deleteSync();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('Accessibility & Reduced Motion', () {
    testWidgets('exposes semanticsLabel and respects excludeFromSemantics', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: VectorAnimationShader.program(
              prog,
              duration: const Duration(seconds: 1),
              outPoint: 60.0,
              progress: 0.5,
              width: 40,
              height: 40,
              semanticsLabel: 'Loading spinner',
            ),
          ),
        );

        expect(
          tester.getSemantics(find.byType(VectorAnimationShader)),
          matchesSemantics(label: 'Loading spinner', isImage: true),
        );

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: VectorAnimationShader.program(
              prog,
              duration: const Duration(seconds: 1),
              outPoint: 60.0,
              progress: 0.5,
              width: 40,
              height: 40,
              semanticsLabel: 'Hidden spinner',
              excludeFromSemantics: true,
            ),
          ),
        );

        expect(
          find.descendant(
            of: find.byType(VectorAnimationShader),
            matching: find.byType(Semantics),
          ),
          findsNothing,
        );
      } finally {
        handle.dispose();
      }
    });

    testWidgets(
        'respectReducedMotion pauses internal playback when disableAnimations is true',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: VectorAnimationShader.program(
            prog,
            duration: const Duration(milliseconds: 500),
            outPoint: 60.0,
            autoPlay: true,
            width: 40,
            height: 40,
          ),
        ),
      );

      await tester.pump(const Duration(milliseconds: 250));
      expect(_findPainter(tester).frame, equals(0.0));
      expect(
        tester.widget<CustomPaint>(find.byType(CustomPaint)).willChange,
        isFalse,
      );

      // Disabling reduced motion resumes playback.
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: false),
          child: VectorAnimationShader.program(
            prog,
            duration: const Duration(milliseconds: 500),
            outPoint: 60.0,
            autoPlay: true,
            width: 40,
            height: 40,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(_findPainter(tester).frame, greaterThan(15.0));

      // respectReducedMotion: false plays even when disableAnimations is true.
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: VectorAnimationShader.program(
            prog,
            duration: const Duration(milliseconds: 500),
            outPoint: 60.0,
            autoPlay: true,
            respectReducedMotion: false,
            width: 40,
            height: 40,
          ),
        ),
      );
      final double before = _findPainter(tester).frame;
      await tester.pump(const Duration(milliseconds: 100));
      expect(_findPainter(tester).frame, isNot(equals(before)));
    });
  });

  group('Frame-rate throttling (maxFps)', () {
    testWidgets('throttles repaint notifications to at most maxFps updates/sec',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        VectorAnimationShader.program(
          prog,
          duration: const Duration(seconds: 1),
          outPoint: 60.0,
          autoPlay: true,
          maxFps: 10.0,
          width: 32,
          height: 32,
        ),
      );

      int repaintCount = 0;
      final Listenable repaint = _findPainter(tester).repaint!;
      repaint.addListener(() => repaintCount++);

      // Pump 15 frames at 16ms each (240ms total): at 10 FPS (100ms interval),
      // at most 2 updates should fire.
      for (int i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(repaintCount, inInclusiveRange(1, 2));
      expect(_findPainter(tester).frame, greaterThan(5.0));
    });
  });

  group('Visual modifiers (colorFilter, opacity, matchTextDirection)', () {
    test(
        'VectorAnimationShaderPainter applies opacity and colorFilter to pixels',
        () async {
      final VectorAnimationShaderPainter full = VectorAnimationShaderPainter(
        program: prog,
        frame: 0.0,
        opacity: 1.0,
      );
      final Uint8List rgbaFull = await _renderPainterRgba(full);
      full.dispose();
      final (int rFull, int gFull, int _, int aFull) = _px(rgbaFull, 16, 8, 8);
      expect(aFull, equals(255));
      expect(rFull, lessThan(10));
      expect(gFull, greaterThan(190));

      final VectorAnimationShaderPainter half = VectorAnimationShaderPainter(
        program: prog,
        frame: 0.0,
        opacity: 0.5,
      );
      final Uint8List rgbaHalf = await _renderPainterRgba(half);
      half.dispose();
      final int aHalf = _px(rgbaHalf, 16, 8, 8).$4;
      expect(aHalf, inInclusiveRange(115, 140));

      final VectorAnimationShaderPainter zero = VectorAnimationShaderPainter(
        program: prog,
        frame: 0.0,
        opacity: 0.0,
      );
      final Uint8List rgbaZero = await _renderPainterRgba(zero);
      zero.dispose();
      expect(_px(rgbaZero, 16, 8, 8).$4, equals(0));

      const ColorFilter redFilter =
          ColorFilter.mode(Color(0xFFFF0000), BlendMode.srcIn);
      final VectorAnimationShaderPainter tinted = VectorAnimationShaderPainter(
        program: prog,
        frame: 0.0,
        colorFilter: redFilter,
      );
      final Uint8List rgbaTinted = await _renderPainterRgba(tinted);
      tinted.dispose();
      final (int rTint, int gTint, int bTint, int aTint) =
          _px(rgbaTinted, 16, 8, 8);
      expect(aTint, equals(255));
      expect(rTint, greaterThan(240));
      expect(gTint, lessThan(10));
      expect(bTint, lessThan(10));

      final VectorAnimationShaderPainter halfTinted =
          VectorAnimationShaderPainter(
        program: prog,
        frame: 0.0,
        opacity: 0.5,
        colorFilter: redFilter,
      );
      final Uint8List rgbaHalfTinted = await _renderPainterRgba(halfTinted);
      halfTinted.dispose();
      final (int rHalfTint, int gHalfTint, int bHalfTint, int aHalfTint) =
          _px(rgbaHalfTinted, 16, 8, 8);
      expect(aHalfTint, inInclusiveRange(115, 140));
      expect(rHalfTint, inInclusiveRange(115, 140));
      expect(gHalfTint, lessThan(10));
      expect(bHalfTint, lessThan(10));

      // shouldRepaint detects colorFilter and opacity changes.
      final VectorAnimationShaderPainter base =
          VectorAnimationShaderPainter(program: prog, frame: 0.0);
      expect(
        VectorAnimationShaderPainter(
          program: prog,
          frame: 0.0,
          opacity: 0.4,
        ).shouldRepaint(base),
        isTrue,
      );
      expect(
        VectorAnimationShaderPainter(
          program: prog,
          frame: 0.0,
          colorFilter: redFilter,
        ).shouldRepaint(base),
        isTrue,
      );
    });

    testWidgets('matchTextDirection mirrors horizontally only in RTL', (
      WidgetTester tester,
    ) async {
      const ColorFilter cf =
          ColorFilter.mode(Color(0xFF0000FF), BlendMode.modulate);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.rtl,
          child: VectorAnimationShader.program(
            prog,
            duration: const Duration(seconds: 1),
            outPoint: 60.0,
            progress: 0.0,
            width: 40,
            height: 40,
            colorFilter: cf,
            opacity: 0.75,
            matchTextDirection: true,
          ),
        ),
      );

      final VectorAnimationShaderPainter painter = _findPainter(tester);
      expect(painter.colorFilter, equals(cf));
      expect(painter.opacity, equals(0.75));

      final Finder flipFinder = find.descendant(
        of: find.byType(VectorAnimationShader),
        matching: find.byType(Transform),
      );
      expect(flipFinder, findsOneWidget);
      final Transform flip = tester.widget<Transform>(flipFinder);
      expect(flip.transform.storage[0], equals(-1.0));

      // LTR should not insert a mirror Transform.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: VectorAnimationShader.program(
            prog,
            duration: const Duration(seconds: 1),
            outPoint: 60.0,
            progress: 0.0,
            width: 40,
            height: 40,
            matchTextDirection: true,
          ),
        ),
      );
      expect(flipFinder, findsNothing);
    });
  });

  group('Playback parity (loopMode, speed, onComplete, onLoop)', () {
    testWidgets('oneShot stops at outPoint and fires onComplete once', (
      WidgetTester tester,
    ) async {
      int completeCount = 0;
      await tester.pumpWidget(
        VectorAnimationShader.program(
          prog,
          duration: const Duration(milliseconds: 400),
          outPoint: 60.0,
          loopMode: AnimationLoopMode.oneShot,
          onComplete: () => completeCount++,
          width: 32,
          height: 32,
        ),
      );

      await tester.pump(const Duration(milliseconds: 200));
      expect(_findPainter(tester).frame, closeTo(30.0, 2.0));
      expect(completeCount, equals(0));

      await tester.pump(const Duration(milliseconds: 250));
      expect(_findPainter(tester).frame, closeTo(60.0, 1e-3));
      expect(completeCount, equals(1));

      await tester.pump(const Duration(milliseconds: 300));
      expect(_findPainter(tester).frame, closeTo(60.0, 1e-3));
      expect(completeCount, equals(1));
    });

    testWidgets(
        'negative speed plays in reverse and completes oneShot at inPoint',
        (WidgetTester tester) async {
      int completeCount = 0;
      await tester.pumpWidget(
        VectorAnimationShader.program(
          prog,
          duration: const Duration(milliseconds: 400),
          inPoint: 10.0,
          outPoint: 50.0,
          loopMode: AnimationLoopMode.oneShot,
          speed: -1.0,
          onComplete: () => completeCount++,
          width: 32,
          height: 32,
        ),
      );

      expect(_findPainter(tester).frame, closeTo(50.0, 1e-3));
      await tester.pump(const Duration(milliseconds: 200));
      expect(_findPainter(tester).frame, closeTo(30.0, 2.0));
      expect(completeCount, equals(0));

      await tester.pump(const Duration(milliseconds: 250));
      expect(_findPainter(tester).frame, closeTo(10.0, 1e-3));
      expect(completeCount, equals(1));
    });

    testWidgets('loop wraps and fires onLoop at custom speed', (
      WidgetTester tester,
    ) async {
      int loopCount = 0;
      await tester.pumpWidget(
        VectorAnimationShader.program(
          prog,
          duration: const Duration(milliseconds: 400),
          outPoint: 100.0,
          loopMode: AnimationLoopMode.loop,
          speed: 2.0,
          onLoop: () => loopCount++,
          width: 32,
          height: 32,
        ),
      );

      // At 2x speed over 400ms duration, cycle period is 200ms.
      await tester.pump(const Duration(milliseconds: 100));
      expect(_findPainter(tester).frame, closeTo(50.0, 2.0));
      expect(loopCount, equals(0));

      await tester.pump(const Duration(milliseconds: 150));
      expect(_findPainter(tester).frame, closeTo(25.0, 3.0));
      expect(loopCount, equals(1));

      await tester.pump(const Duration(milliseconds: 200));
      expect(loopCount, equals(2));
    });

    testWidgets('pingPong bounces forward and backward and fires onLoop', (
      WidgetTester tester,
    ) async {
      int loopCount = 0;
      await tester.pumpWidget(
        VectorAnimationShader.program(
          prog,
          duration: const Duration(milliseconds: 400),
          outPoint: 100.0,
          loopMode: AnimationLoopMode.pingPong,
          onLoop: () => loopCount++,
          width: 32,
          height: 32,
        ),
      );

      await tester.pump(const Duration(milliseconds: 200));
      expect(_findPainter(tester).frame, closeTo(50.0, 2.0));
      expect(loopCount, equals(0));

      // Cross 1.0 -> bounces back toward 75.0.
      await tester.pump(const Duration(milliseconds: 300));
      expect(_findPainter(tester).frame, closeTo(75.0, 3.0));
      expect(loopCount, equals(1));

      // Cross 0.0 -> bounces forward again to 25.0.
      await tester.pump(const Duration(milliseconds: 400));
      expect(_findPainter(tester).frame, closeTo(25.0, 3.0));
      expect(loopCount, equals(2));
    });
  });

  group('Shared FragmentProgram asset cache', () {
    testWidgets(
        'shares one compiled FragmentProgram across instances, clears on demand, and retries after error',
        (WidgetTester tester) async {
      int loadCalls = 0;
      Future<ui.FragmentProgram> countingLoader(String key) async {
        loadCalls++;
        return prog;
      }

      // Mount two instances simultaneously for the same asset key.
      await tester.pumpWidget(
        Row(
          textDirection: TextDirection.ltr,
          children: <Widget>[
            VectorAnimationShader.asset(
              'shaders/shared_a.frag',
              duration: const Duration(seconds: 1),
              outPoint: 60.0,
              progress: 0.0,
              width: 24,
              height: 24,
              programLoader: countingLoader,
            ),
            VectorAnimationShader.asset(
              'shaders/shared_a.frag',
              duration: const Duration(seconds: 1),
              outPoint: 60.0,
              progress: 0.5,
              width: 24,
              height: 24,
              programLoader: countingLoader,
            ),
          ],
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(loadCalls, equals(1));
      final List<CustomPaint> paints =
          tester.widgetList<CustomPaint>(find.byType(CustomPaint)).toList();
      expect(paints, hasLength(2));
      expect(
        (paints[0].painter! as VectorAnimationShaderPainter).program,
        same((paints[1].painter! as VectorAnimationShaderPainter).program),
      );

      // Clearing cache forces reload on next mount.
      VectorAnimationShader.clearProgramCache();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        VectorAnimationShader.asset(
          'shaders/shared_a.frag',
          duration: const Duration(seconds: 1),
          outPoint: 60.0,
          progress: 0.0,
          width: 24,
          height: 24,
          programLoader: countingLoader,
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(loadCalls, equals(2));

      // Failed load is evicted so a subsequent retry succeeds.
      int flakyAttempts = 0;
      Future<ui.FragmentProgram> flakyLoader(String key) async {
        flakyAttempts++;
        if (flakyAttempts == 1) {
          throw StateError('transient load error');
        }
        return prog;
      }

      await tester.pumpWidget(
        VectorAnimationShader.asset(
          'shaders/flaky.frag',
          duration: const Duration(seconds: 1),
          outPoint: 60.0,
          progress: 0.0,
          width: 24,
          height: 24,
          programLoader: flakyLoader,
          errorBuilder: (_, __, ___) => const SizedBox(key: Key('flaky_err')),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(flakyAttempts, equals(1));
      expect(find.byKey(const Key('flaky_err')), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        VectorAnimationShader.asset(
          'shaders/flaky.frag',
          duration: const Duration(seconds: 1),
          outPoint: 60.0,
          progress: 0.0,
          width: 24,
          height: 24,
          programLoader: flakyLoader,
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(flakyAttempts, equals(2));
      expect(find.byType(CustomPaint), findsOneWidget);
    });
  });
}
