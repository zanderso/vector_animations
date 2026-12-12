// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_gpu/gpu.dart' as gpu;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

void main() {
  const String sampleSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128">
  <rect x="8" y="8" width="112" height="112" rx="16" fill="#2563EB"/>
  <circle cx="64" cy="64" r="32" fill="#FACC15" stroke="#FFFFFF" stroke-width="6">
    <animateTransform attributeName="transform" type="scale" values="0.8;1.2;0.8" dur="2s" repeatCount="indefinite"/>
  </circle>
</svg>
''';

  testWidgets(
      'FlutterGpuAnimation renders non-empty pixels via GPU compute + 4x MSAA',
      (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      final FlutterGpuCompilationResult compiled =
          const VectorAnimationCompiler().compileBytesToFlutterGpu(
        Uint8List.fromList(utf8.encode(sampleSvg)),
        format: InputAnimationFormat.svg,
      );

      final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
        compiled.bytes,
        pipelines: pipelines,
      );
      expect(anim.size, equals(const ui.Size(128, 128)));

      final FlutterGpuRenderer renderer = FlutterGpuRenderer(anim);
      final ui.Image? img = await renderer.renderFrameAsync(15.0, 128, 128);
      expect(img, isNotNull);
      expect(img!.width, equals(128));
      expect(img.height, equals(128));

      final ByteData? rgba =
          await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      expect(rgba, isNotNull);
      final Uint8List pixels = rgba!.buffer.asUint8List();
      // Center pixel (64, 64) should be yellow (#FACC15)
      final int centerOff = (64 * 128 + 64) * 4;
      expect(pixels[centerOff + 0], greaterThan(220)); // R
      expect(pixels[centerOff + 1], greaterThan(180)); // G
      expect(pixels[centerOff + 2], lessThan(60)); // B
      expect(pixels[centerOff + 3], equals(255)); // A

      // Outer rect pixel (20, 20) should be blue (#2563EB)
      final int outerOff = (20 * 128 + 20) * 4;
      expect(pixels[outerOff + 0], lessThan(60)); // R
      expect(pixels[outerOff + 1], inInclusiveRange(80, 120)); // G
      expect(pixels[outerOff + 2], greaterThan(210)); // B
      expect(pixels[outerOff + 3], equals(255)); // A
    });
  });

  testWidgets('FlutterGpuAnimationWidget mounts and paints cleanly', (
    WidgetTester tester,
  ) async {
    final FlutterGpuAnimation anim = await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      final FlutterGpuCompilationResult compiled =
          const VectorAnimationCompiler().compileBytesToFlutterGpu(
        Uint8List.fromList(utf8.encode(sampleSvg)),
        format: InputAnimationFormat.svg,
      );
      return FlutterGpuAnimation.fromBytes(
        compiled.bytes,
        pipelines: pipelines,
      );
    }) as FlutterGpuAnimation;

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: FlutterGpuAnimationWidget(
            animation: anim,
            fixedFrame: 10.0,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(FlutterGpuAnimationWidget), findsOneWidget);
    expect(find.byType(CustomPaint), findsOneWidget);
  });

  testWidgets(
      'FlutterGpuRenderer.setImageTexture and setHidden override embedded images',
      (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      // Build a minimal 64x64 SVGA-style document with a 2x2 red RGBA image.
      final Uint8List redPixels = Uint8List.fromList(<int>[
        255,
        0,
        0,
        255,
        255,
        0,
        0,
        255,
        255,
        0,
        0,
        255,
        255,
        0,
        0,
        255,
      ]);
      final IrDocument doc = IrDocument(
        width: 64,
        height: 64,
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        sourceFormat: 'svga',
        images: <IrImageAsset>[
          IrImageAsset(
            name: 'sprite0',
            width: 2,
            height: 2,
            format: CodecImageFormat.rgba8888,
            bytes: redPixels,
          ),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'main',
            width: 64,
            height: 64,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                name: 'sprite0',
                kind: NodeKind.image,
                imageId: 0,
                transform: IrTransform(scaleX: 32.0, scaleY: 32.0),
              ),
            ],
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(name: 'default', fps: 30, inPoint: 0, outPoint: 30),
        ],
      );
      final FlutterGpuOutput gpuOut = const FlutterGpuBackend().emit(doc);
      final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
        gpuOut.bytes,
        pipelines: pipelines,
      );
      final FlutterGpuRenderer renderer = FlutterGpuRenderer(anim);

      Future<(int r, int g, int b, int a)> sampleCenter() async {
        final ui.Image? img = await renderer.renderFrameAsync(0.0, 64, 64);
        final ByteData? bd =
            await img!.toByteData(format: ui.ImageByteFormat.rawRgba);
        final Uint8List px = bd!.buffer.asUint8List();
        final int off = (32 * 64 + 32) * 4;
        return (px[off], px[off + 1], px[off + 2], px[off + 3]);
      }

      // Default: red
      final (int r0, int g0, int b0, int a0) = await sampleCenter();
      expect(r0, greaterThan(220));
      expect(g0, lessThan(30));
      expect(a0, equals(255));

      // Swap texture to green via setImageTexture (tests 'img_tex' slot binding)
      final Uint8List greenPixels = Uint8List.fromList(<int>[
        0,
        255,
        0,
        255,
        0,
        255,
        0,
        255,
        0,
        255,
        0,
        255,
        0,
        255,
        0,
        255,
      ]);
      final gpu.Texture greenTex = pipelines.gpuContext.createTexture(
        gpu.StorageMode.hostVisible,
        2,
        2,
        format: gpu.PixelFormat.r8g8b8a8UNormInt,
        enableShaderReadUsage: true,
      )..overwrite(ByteData.sublistView(greenPixels));
      renderer.setImageTexture(0, greenTex);
      final (int r1, int g1, int b1, int a1) = await sampleCenter();
      expect(r1, lessThan(30));
      expect(g1, greaterThan(220));
      expect(b1, lessThan(30));
      expect(a1, equals(255));

      // Hide sprite via setHidden
      renderer.setHidden(0, true);
      final (int _, int _, int _, int a2) = await sampleCenter();
      expect(a2, equals(0));

      // Clear overrides -> back to red
      renderer.clearOverrides();
      final (int r3, int g3, int _, int a3) = await sampleCenter();
      expect(r3, greaterThan(220));
      expect(g3, lessThan(30));
      expect(a3, equals(255));
    });
  });

  testWidgets(
    'Phase 3 Flutter GPU multi-clip & nested offscreen regressions (Issues 2, 3-GPU, 6, 7, 8)',
    (WidgetTester tester) async {
      await tester.runAsync(() async {
        final FlutterGpuPipelineCache pipelines =
            await FlutterGpuPipelineCache.load();
        final Directory exAssets =
            Directory('../vector_animations/examples/gallery/assets')
                    .existsSync()
                ? Directory('../vector_animations/examples/gallery/assets')
                : Directory('vector_animations/examples/gallery/assets');
        if (!exAssets.existsSync()) {
          fail(
            'Required examples assets directory not found at '
            '../vector_animations/examples/gallery/assets (cwd: ${Directory.current.path}).',
          );
        }

        double rmsDiff(Uint8List a, Uint8List b) {
          final int n = math.min(a.length, b.length);
          if (n == 0) return 0.0;
          double s = 0.0;
          for (int i = 0; i < n; i++) {
            final double d = (a[i] - b[i]).toDouble();
            s += d * d;
          }
          return math.sqrt(s / n) / 255.0;
        }

        Future<Uint8List> renderRgba(
            FlutterGpuRenderer r, double frame, int s) async {
          final ui.Image? img = await r.renderFrameAsync(frame, s, s);
          expect(img, isNotNull);
          final ByteData? bd =
              await img!.toByteData(format: ui.ImageByteFormat.rawRgba);
          img.dispose();
          return bd!.buffer.asUint8List();
        }

        // Issue 2: Little Machine GPU lights blink when StateMachine triggers Insert_data / Work
        final File lmFile = File('${exAssets.path}/rive_little_machine.riv');
        expect(lmFile.existsSync(), isTrue, reason: 'Missing ${lmFile.path}');
        {
          final FlutterGpuCompilationResult lmGpu =
              const VectorAnimationCompiler().compileBytesToFlutterGpu(
            lmFile.readAsBytesSync(),
            format: InputAnimationFormat.rive,
            flutterGpuOptions:
                const FlutterGpuOptions(enableStateMachine: true),
          );
          final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
            lmGpu.bytes,
            pipelines: pipelines,
          );
          final FlutterGpuRenderer r = FlutterGpuRenderer(anim);
          r.advanceStateMachine(0.05);
          final Uint8List idlePx = await renderRgba(r, 0.0, 160);
          r.stateMachine!.fireTrigger('Trigger 1');
          r.advanceStateMachine(0.25);
          final Uint8List activePx1 = await renderRgba(r, 0.0, 160);
          r.advanceStateMachine(0.25);
          final Uint8List activePx2 = await renderRgba(r, 0.0, 160);
          expect(
            math.max(rmsDiff(idlePx, activePx1), rmsDiff(activePx1, activePx2)),
            greaterThan(0.01),
            reason:
                'Little Machine GPU lights must visibly blink via multi-clip compositeOffscreen opacity',
          );
          r.dispose();
          anim.dispose();
        }

        // Issue 3-GPU: Rocket nested matte inside animated-opacity group renders cleanly
        final File rocketFile = File('${exAssets.path}/rive_rocket.riv');
        expect(rocketFile.existsSync(), isTrue,
            reason: 'Missing ${rocketFile.path}');
        {
          final FlutterGpuCompilationResult rGpu =
              const VectorAnimationCompiler().compileBytesToFlutterGpu(
            rocketFile.readAsBytesSync(),
            format: InputAnimationFormat.rive,
            flutterGpuOptions:
                const FlutterGpuOptions(enableStateMachine: true),
          );
          final VgpuData vd = VgpuCodec.decode(rGpu.bytes);
          // Must contain nested offscreen commands (depth 2 matte inside group opacity)
          int maxDepth = 0;
          int curDepth = 0;
          for (int i = 0; i < vd.commandCount; i++) {
            final int op = vd.commands[i * kVgpuCommandStride];
            if (op == VgpuCmdOp.beginOffscreen &&
                vd.commands[i * kVgpuCommandStride + 1] == 0) {
              curDepth++;
              if (curDepth > maxDepth) maxDepth = curDepth;
            } else if (op == VgpuCmdOp.compositeOffscreen) {
              curDepth = math.max(0, curDepth - 1);
            }
          }
          expect(maxDepth, greaterThanOrEqualTo(2));
          final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
            rGpu.bytes,
            pipelines: pipelines,
          );
          final FlutterGpuRenderer r = FlutterGpuRenderer(anim);
          r.stateMachine!.setBool('Press', true);
          r.advanceStateMachine(0.35);
          final Uint8List px = await renderRgba(r, 0.0, 160);
          expect(px.length, equals(160 * 160 * 4));
          r.dispose();
          anim.dispose();
        }

        // Issue 6: URL Event Button GPU changes gradient colors when pressed
        final File urlBtnFile =
            File('${exAssets.path}/rive_url_event_button.riv');
        expect(urlBtnFile.existsSync(), isTrue,
            reason: 'Missing ${urlBtnFile.path}');
        {
          final FlutterGpuCompilationResult bGpu =
              const VectorAnimationCompiler().compileBytesToFlutterGpu(
            urlBtnFile.readAsBytesSync(),
            format: InputAnimationFormat.rive,
            flutterGpuOptions:
                const FlutterGpuOptions(enableStateMachine: true),
          );
          final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
            bGpu.bytes,
            pipelines: pipelines,
          );
          final FlutterGpuRenderer r = FlutterGpuRenderer(anim);
          r.advanceStateMachine(0.05);
          final Uint8List basePx = await renderRgba(r, 0.0, 160);
          final StateMachineRunner? smRunner = r.stateMachine;
          if (smRunner != null) {
            for (final StateMachineInputData inp in smRunner.machine.inputs) {
              final String? n = smRunner.data.stringAt(inp.nameId);
              if (n == null) continue;
              if (inp.kind == StateMachineInputKind.boolean) {
                smRunner.setBool(n, true);
              } else if (inp.kind == StateMachineInputKind.trigger) {
                smRunner.fireTrigger(n);
              }
            }
          }
          r.advanceStateMachine(0.25);
          final Uint8List pressedPx = await renderRgba(r, 0.0, 160);
          expect(
            rmsDiff(basePx, pressedPx),
            greaterThan(0.015),
            reason:
                'URL Event Button GPU must animate gradientStops across multi-clip SM transitions',
          );
          r.dispose();
          anim.dispose();
        }

        // Issue 7: Out-of-Band Clipped Image GPU morphs clip corners smoothly with zero end-of-transition pop
        final File oobFile =
            File('${exAssets.path}/rive_out_of_band_image.riv');
        expect(oobFile.existsSync(), isTrue, reason: 'Missing ${oobFile.path}');
        {
          final FlutterGpuCompilationResult oobGpu =
              const VectorAnimationCompiler().compileBytesToFlutterGpu(
            oobFile.readAsBytesSync(),
            format: InputAnimationFormat.rive,
            flutterGpuOptions:
                const FlutterGpuOptions(enableStateMachine: true),
          );
          final VgpuData vd = VgpuCodec.decode(oobGpu.bytes);
          expect(
            vd.morphClipEntries,
            isNotEmpty,
            reason: 'Out-of-Band Image must emit multi-clip morphClipEntries',
          );
          final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
            oobGpu.bytes,
            pipelines: pipelines,
          );
          final FlutterGpuRenderer r = FlutterGpuRenderer(anim);
          r.advanceStateMachine(0.02);
          r.stateMachine!.setBool('isHover', true);
          // Advance to t=0.25s, t=0.29s, and t=0.31s (transition duration is 0.30s)
          r.advanceStateMachine(0.25);
          final Uint8List px25 = await renderRgba(r, 0.0, 128);
          r.advanceStateMachine(0.04);
          final Uint8List px29 = await renderRgba(r, 0.0, 128);
          r.advanceStateMachine(0.02);
          final Uint8List px31 = await renderRgba(r, 0.0, 128);
          final double jumpEnd = rmsDiff(px29, px31);
          expect(
            jumpEnd,
            lessThan(0.02),
            reason:
                'Out-of-Band Clipped Image must NOT pop at t=0.30s transition completion (diff 0.25->0.29=${rmsDiff(px25, px29)}, 0.29->0.31=$jumpEnd)',
          );
          r.dispose();
          anim.dispose();
        }

        // Issue 8: Coyote GPU packs multi-clip morphClipEntries across Default/Horizontal/eyes
        final File coyoteFile =
            File('${exAssets.path}/rive_joystick_coyote.riv');
        expect(coyoteFile.existsSync(), isTrue,
            reason: 'Missing ${coyoteFile.path}');
        {
          final FlutterGpuCompilationResult cGpu =
              const VectorAnimationCompiler().compileBytesToFlutterGpu(
            coyoteFile.readAsBytesSync(),
            format: InputAnimationFormat.rive,
            flutterGpuOptions:
                const FlutterGpuOptions(enableStateMachine: true),
          );
          final VgpuData vd = VgpuCodec.decode(cGpu.bytes);
          expect(
            vd.morphClipEntries,
            isNotEmpty,
            reason:
                'Coyote GPU must pack multi-clip morphClipEntries for snout/head/ears/eyes',
          );
          final int validEntries = <int>[
            for (int i = 0; i < vd.morphClipEntries.length; i += 2)
              if (vd.morphClipEntries[i] != 0xFFFFFFFF) i,
          ].length;
          expect(
            validEntries,
            greaterThan(vd.morphGroups.length ~/ 8),
            reason:
                'Coyote morph groups must bind multiple clips (Default + Horizontal/eyes)',
          );
        }

        // Rewards Phase 4 (Tasks 4.1–4.4): unclipped artboard scissor, 8-clip
        // compute evaluation, ViewModelRuntime wiring, and child blur inside
        // animated-opacity groups.
        final File rewardsFile =
            File('${exAssets.path}/rive_joystick_rewards.riv');
        expect(rewardsFile.existsSync(), isTrue,
            reason: 'Missing ${rewardsFile.path}');
        {
          final Uint8List rewardsSrc = rewardsFile.readAsBytesSync();

          // Task 4.1: Reflection has clipToBounds == false (unclipped bottom 28%)
          final FlutterGpuCompilationResult reflGpu =
              const VectorAnimationCompiler().compileBytesToFlutterGpu(
            rewardsSrc,
            format: InputAnimationFormat.rive,
            artboardName: 'Reflection',
            flutterGpuOptions:
                const FlutterGpuOptions(enableStateMachine: true),
          );
          final VgpuData reflData = VgpuCodec.decode(reflGpu.bytes);
          expect(reflData.clipToBounds, isFalse);

          // Task 4.2 & 4.3: Item compiles with ViewModel schema in stateMachineBytes
          // and evaluates 6+ blended clips (numScale=50, Horizontal=80, Vertical=20)
          // producing non-empty pixels + switching Coin <-> Gem cleanly!
          final FlutterGpuCompilationResult itemGpu =
              const VectorAnimationCompiler().compileBytesToFlutterGpu(
            rewardsSrc,
            format: InputAnimationFormat.rive,
            artboardName: 'Item',
            flutterGpuOptions:
                const FlutterGpuOptions(enableStateMachine: true),
          );
          final FlutterGpuAnimation itemAnim =
              await FlutterGpuAnimation.fromBytes(
            itemGpu.bytes,
            pipelines: pipelines,
          );
          final FlutterGpuRenderer itemRenderer = FlutterGpuRenderer(itemAnim);
          expect(itemRenderer.stateMachine, isNotNull);
          expect(itemRenderer.viewModelRuntime, isNotNull);
          itemRenderer.stateMachine!.setNumber('numScale', 50.0);
          itemRenderer.stateMachine!.setNumber('Horizontal', 80.0);
          itemRenderer.stateMachine!.setNumber('Vertical', 20.0);
          itemRenderer.advanceStateMachine(0.05);
          final Uint8List itemCoinPx = await renderRgba(itemRenderer, 0.0, 128);
          int nonZeroCoin = 0;
          for (int i = 3; i < itemCoinPx.length; i += 4) {
            if (itemCoinPx[i] > 16) nonZeroCoin++;
          }
          expect(
            nonZeroCoin,
            greaterThan(200),
            reason:
                '8-clip GPU compute must render Item at numScale=50 (not blank)',
          );
          // Switch Item_Selection enum from Coin (0) -> Gem (1) via ViewModelRuntime
          expect(
            itemRenderer.viewModelRuntime!
                .setPropertyByName(0, 'Item_Selection', 1),
            isTrue,
          );
          itemRenderer.advanceStateMachine(0.1);
          final Uint8List itemGemPx = await renderRgba(itemRenderer, 0.0, 128);
          expect(
            rmsDiff(itemCoinPx, itemGemPx),
            greaterThan(0.03),
            reason:
                'GPU Item must visibly switch from Coin to Gem via ViewModelRuntime',
          );
          itemRenderer.dispose();
          itemAnim.dispose();

          // Task 4.3 & 4.4: Standalone GPU Chest stays closed at idle (VM-gated)
          // and keeps child blur pass instead of nesting group opacity layer.
          final FlutterGpuCompilationResult chestGpu =
              const VectorAnimationCompiler().compileBytesToFlutterGpu(
            rewardsSrc,
            format: InputAnimationFormat.rive,
            artboardName: 'Chest',
            flutterGpuOptions:
                const FlutterGpuOptions(enableStateMachine: true),
          );
          final FlutterGpuAnimation chestAnim =
              await FlutterGpuAnimation.fromBytes(
            chestGpu.bytes,
            pipelines: pipelines,
          );
          final FlutterGpuRenderer chestRenderer =
              FlutterGpuRenderer(chestAnim);
          expect(chestRenderer.viewModelRuntime, isNotNull);
          chestRenderer.advanceStateMachine(0.5);
          expect(
            chestRenderer.stateMachine!.activeStateNames,
            contains('Idle'),
            reason:
                'GPU Chest must stay closed in Idle when Button.Pressed has not fired',
          );
          chestRenderer.dispose();
          chestAnim.dispose();
        }
      });
    },
  );

  testWidgets('renderFrame handles dynamic surface resize cleanly', (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      final FlutterGpuCompilationResult compiled =
          const VectorAnimationCompiler().compileBytesToFlutterGpu(
        Uint8List.fromList(utf8.encode(sampleSvg)),
        format: InputAnimationFormat.svg,
      );
      final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
        compiled.bytes,
        pipelines: pipelines,
      );
      final FlutterGpuRenderer renderer = FlutterGpuRenderer(anim);

      for (final (int w, int h) in const <(int, int)>[
        (64, 64),
        (160, 120),
        (96, 128),
        (128, 128),
      ]) {
        final ui.Image? img = await renderer.renderFrameAsync(10.0, w, h);
        expect(img, isNotNull);
        expect(img!.width, equals(w));
        expect(img.height, equals(h));
        final ByteData? bd =
            await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        img.dispose();
        final Uint8List px = bd!.buffer.asUint8List();
        // Center pixel should be yellow (#FACC15) across all aspect ratios
        final int off = ((h ~/ 2) * w + (w ~/ 2)) * 4;
        expect(px[off + 0], greaterThan(220), reason: 'R at ${w}x$h');
        expect(px[off + 1], greaterThan(180), reason: 'G at ${w}x$h');
        expect(px[off + 2], lessThan(60), reason: 'B at ${w}x$h');
        expect(px[off + 3], equals(255), reason: 'A at ${w}x$h');
      }

      renderer.dispose();
      anim.dispose();
    });
  });

  testWidgets(
      'chunked offscreen rendering (> 24 top-level offscreens) composites all layers',
      (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      // Build a 128x128 document with 28 top-level offscreen blurred shapes
      // (> kMaxSinglePassOffscreens = 24), with the final shape painting green
      // at the center so we verify chunk carry-over through the last chunk.
      final List<IrGeometry> geoms = <IrGeometry>[
        IrGeometry(
          kind: GeometryKind.rect,
          params: <double>[0.0, 0.0, 128.0, 128.0, 0.0],
        ),
        IrGeometry(
          kind: GeometryKind.rect,
          params: <double>[44.0, 44.0, 40.0, 40.0, 0.0],
        ),
      ];
      final List<IrPaint> paints = <IrPaint>[
        IrPaint(style: CodecPaintStyle.fill, color: 0xFFDC2626), // red bg
        IrPaint(style: CodecPaintStyle.fill, color: 0xFF16A34A), // green center
      ];
      final List<IrEffect> effects = <IrEffect>[
        IrEffect(kind: EffectKind.gaussianBlur, params: <double>[1.5, 1.5]),
      ];
      final List<IrNode> nodes = <IrNode>[];
      for (int i = 0; i < 27; i++) {
        nodes.add(
          IrNode(
            id: i,
            name: 'blur_$i',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[0],
          ),
        );
      }
      nodes.add(
        IrNode(
          id: 27,
          name: 'blur_final_green',
          kind: NodeKind.shape,
          geometryIds: <int>[1],
          paintIds: <int>[1],
          effectIds: <int>[0],
        ),
      );
      final IrDocument doc = IrDocument(
        width: 128,
        height: 128,
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        sourceFormat: 'test',
        geometries: geoms,
        paints: paints,
        effects: effects,
        compositions: <IrComposition>[
          IrComposition(name: 'main', width: 128, height: 128, nodes: nodes),
        ],
        animations: <IrAnimation>[
          IrAnimation(name: 'default', fps: 30, inPoint: 0, outPoint: 30),
        ],
      );

      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
        out.bytes,
        pipelines: pipelines,
      );
      expect(anim.topLevelOffscreenCount, equals(28));

      final FlutterGpuRenderer renderer = FlutterGpuRenderer(anim);
      final ui.Image? img = await renderer.renderFrameAsync(0.0, 128, 128);
      expect(img, isNotNull);
      final ByteData? bd =
          await img!.toByteData(format: ui.ImageByteFormat.rawRgba);
      img.dispose();
      final Uint8List px = bd!.buffer.asUint8List();

      // Corner (12, 12) should be red carried over from chunk 0
      final int cornerOff = (12 * 128 + 12) * 4;
      expect(px[cornerOff + 0], greaterThan(180));
      expect(px[cornerOff + 1], lessThan(80));
      expect(px[cornerOff + 3], greaterThan(200));

      // Center (64, 64) should be green from the 28th offscreen block
      final int centerOff = (64 * 128 + 64) * 4;
      expect(px[centerOff + 0], lessThan(80));
      expect(px[centerOff + 1], greaterThan(130));
      expect(px[centerOff + 3], greaterThan(200));

      renderer.dispose();
      anim.dispose();
    });
  });

  testWidgets('programmable W3C blend (difference) composites accurately', (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      // White background (255, 255, 255) + blue rect (0, 0, 255) with
      // CodecBlendMode.difference -> |1 - (0,0,1)| = yellow (255, 255, 0)!
      final IrDocument doc = IrDocument(
        width: 64,
        height: 64,
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        sourceFormat: 'test',
        geometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[0.0, 0.0, 64.0, 64.0, 0.0],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF),
          IrPaint(
            style: CodecPaintStyle.fill,
            color: 0xFF0000FF,
            blendMode: CodecBlendMode.difference,
          ),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'main',
            width: 64,
            height: 64,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                name: 'bg',
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
              IrNode(
                id: 1,
                name: 'fg_diff',
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[1],
              ),
            ],
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(name: 'default', fps: 30, inPoint: 0, outPoint: 30),
        ],
      );

      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      expect(out.warnings, isEmpty);
      final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
        out.bytes,
        pipelines: pipelines,
      );
      final FlutterGpuRenderer renderer = FlutterGpuRenderer(anim);
      final ui.Image? img = await renderer.renderFrameAsync(0.0, 64, 64);
      expect(img, isNotNull);
      final ByteData? bd =
          await img!.toByteData(format: ui.ImageByteFormat.rawRgba);
      img.dispose();
      final Uint8List px = bd!.buffer.asUint8List();
      final int off = (32 * 64 + 32) * 4;
      expect(px[off + 0], greaterThan(235)); // R = 255
      expect(px[off + 1], greaterThan(235)); // G = 255
      expect(px[off + 2], lessThan(20)); // B = 0
      expect(px[off + 3], equals(255)); // A = 255

      renderer.dispose();
      anim.dispose();
    });
  });

  testWidgets('CPU host-buffer compute fallback matches GPU compute pixels', (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      final FlutterGpuCompilationResult compiled =
          const VectorAnimationCompiler().compileBytesToFlutterGpu(
        Uint8List.fromList(utf8.encode(sampleSvg)),
        format: InputAnimationFormat.svg,
      );
      final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
        compiled.bytes,
        pipelines: pipelines,
      );
      final FlutterGpuRenderer gpuRenderer = FlutterGpuRenderer(anim);
      final FlutterGpuRenderer cpuRenderer = FlutterGpuRenderer(
        anim,
        forceCpuComputeFallback: true,
      );
      expect(cpuRenderer.isUsingCpuComputeFallback, isTrue);

      final ui.Image? gpuImg =
          await gpuRenderer.renderFrameAsync(15.0, 128, 128);
      final ui.Image? cpuImg =
          await cpuRenderer.renderFrameAsync(15.0, 128, 128);
      expect(gpuImg, isNotNull);
      expect(cpuImg, isNotNull);

      final Uint8List gpuPx =
          (await gpuImg!.toByteData(format: ui.ImageByteFormat.rawRgba))!
              .buffer
              .asUint8List();
      final Uint8List cpuPx =
          (await cpuImg!.toByteData(format: ui.ImageByteFormat.rawRgba))!
              .buffer
              .asUint8List();
      gpuImg.dispose();
      cpuImg.dispose();

      double sumSq = 0.0;
      for (int i = 0; i < gpuPx.length; i++) {
        final double d = (gpuPx[i] - cpuPx[i]).toDouble();
        sumSq += d * d;
      }
      final double rms = math.sqrt(sumSq / gpuPx.length) / 255.0;
      expect(
        rms,
        lessThan(0.01),
        reason:
            'CPU compute fallback must closely match GPU compute output (rms=$rms)',
      );

      gpuRenderer.dispose();
      cpuRenderer.dispose();
      anim.dispose();
    });
  });

  testWidgets(
      'rejects corrupt .vgpu bytes and surfaces image / stateMachine decode errors',
      (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();

      // 1. Corrupt .vgpu bytes throw FormatException
      await expectLater(
        () => FlutterGpuAnimation.fromBytes(
          Uint8List.fromList(<int>[0xDE, 0xAD, 0xBE, 0xEF, 1, 2, 3, 4]),
          pipelines: pipelines,
        ),
        throwsA(isA<FormatException>()),
      );

      // 2. Corrupt embedded PNG image surfaces warning + callback instead of silent swallow
      final IrDocument badImgDoc = IrDocument(
        width: 32,
        height: 32,
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        sourceFormat: 'test',
        images: <IrImageAsset>[
          IrImageAsset(
            name: 'broken',
            width: 8,
            height: 8,
            format: CodecImageFormat.png,
            bytes: Uint8List.fromList(<int>[1, 2, 3, 4, 5, 6]),
          ),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'main',
            width: 32,
            height: 32,
            nodes: <IrNode>[
              IrNode(id: 0, name: 'img', kind: NodeKind.image, imageId: 0),
            ],
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(name: 'default', fps: 30, inPoint: 0, outPoint: 30),
        ],
      );
      final FlutterGpuOutput badImgOut =
          const FlutterGpuBackend().emit(badImgDoc);
      int? reportedImgIdx;
      Object? reportedImgErr;
      final FlutterGpuAnimation badImgAnim =
          await FlutterGpuAnimation.fromBytes(
        badImgOut.bytes,
        pipelines: pipelines,
        onImageDecodeError: (int idx, Object err, StackTrace _) {
          reportedImgIdx = idx;
          reportedImgErr = err;
        },
      );
      expect(reportedImgIdx, equals(0));
      expect(reportedImgErr, isNotNull);
      expect(badImgAnim.loadWarnings, isNotEmpty);
      badImgAnim.dispose();

      // 3. Corrupt stateMachineBytes surfaces error via stateMachineDecodeError + callback
      final VgpuData baseData = VgpuCodec.decode(badImgOut.bytes);
      final VgpuData badSmData = VgpuData(
        width: baseData.width,
        height: baseData.height,
        fps: baseData.fps,
        inPoint: baseData.inPoint,
        outPoint: baseData.outPoint,
        nodeCount: baseData.nodeCount,
        instanceCount: baseData.instanceCount,
        repeaterCount: baseData.repeaterCount,
        morphVertCount: baseData.morphVertCount,
        gradLutRows: baseData.gradLutRows,
        trackHeaders: baseData.trackHeaders,
        keyframeFloats: baseData.keyframeFloats,
        motionSamples: baseData.motionSamples,
        nodeStatics: baseData.nodeStatics,
        drawDefs: baseData.drawDefs,
        repeaterDefs: baseData.repeaterDefs,
        morphGroups: baseData.morphGroups,
        morphVertMap: baseData.morphVertMap,
        morphPoses: baseData.morphPoses,
        fillVertices: baseData.fillVertices,
        fillIndices: baseData.fillIndices,
        staticFillVertices: baseData.staticFillVertices,
        staticFillIndices: baseData.staticFillIndices,
        strokeVertices: baseData.strokeVertices,
        strokeIndices: baseData.strokeIndices,
        imageVertices: baseData.imageVertices,
        imageIndices: baseData.imageIndices,
        gradLutRgba: baseData.gradLutRgba,
        commands: baseData.commands,
        images: const <VgpuImageAsset>[],
        stateMachineBytes: Uint8List.fromList(<int>[0xBA, 0xAD, 0xF0, 0x0D]),
      );
      final FlutterGpuAnimation badSmAnim =
          await FlutterGpuAnimation.fromVgpuData(
        badSmData,
        pipelines: pipelines,
      );
      Object? smCallbackErr;
      final FlutterGpuRenderer badSmRenderer = FlutterGpuRenderer(
        badSmAnim,
        onStateMachineDecodeError: (Object err, StackTrace _) {
          smCallbackErr = err;
        },
      );
      expect(badSmRenderer.stateMachine, isNull);
      expect(badSmRenderer.stateMachineDecodeError, isNotNull);
      expect(smCallbackErr, isNotNull);
      badSmRenderer.dispose();
      badSmAnim.dispose();
    });
  });

  testWidgets(
      'FlutterGpuPipelineCache clears _loading on failure and succeeds on retry',
      (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      FlutterGpuPipelineCache.clearCache();
      await expectLater(
        () => FlutterGpuPipelineCache.load(
          assetKey: 'nonexistent/missing_bundle.shaderbundle',
        ),
        throwsA(anything),
      );
      // Retry with valid default asset key MUST succeed (cache is not poisoned!)
      final FlutterGpuPipelineCache recovered =
          await FlutterGpuPipelineCache.load();
      expect(recovered.isDisposed, isFalse);
      // Subsequent call returns the same cached instance
      final FlutterGpuPipelineCache second =
          await FlutterGpuPipelineCache.load();
      expect(identical(recovered, second), isTrue);
    });
  });

  testWidgets(
      'dispose() is idempotent on renderer, animation, and pipeline cache', (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      FlutterGpuPipelineCache.clearCache();
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      final FlutterGpuCompilationResult compiled =
          const VectorAnimationCompiler().compileBytesToFlutterGpu(
        Uint8List.fromList(utf8.encode(sampleSvg)),
        format: InputAnimationFormat.svg,
      );
      final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
        compiled.bytes,
        pipelines: pipelines,
      );
      final FlutterGpuRenderer renderer = FlutterGpuRenderer(anim);
      final ui.Image? before = await renderer.renderFrameAsync(0.0, 64, 64);
      expect(before, isNotNull);
      before!.dispose();

      // Dispose renderer twice (idempotent)
      renderer.dispose();
      renderer.dispose();
      expect(renderer.isDisposed, isTrue);
      expect(renderer.renderFrame(0.0, 64, 64), isNull);
      expect(await renderer.renderFrameAsync(0.0, 64, 64), isNull);

      // Dispose animation twice (idempotent)
      anim.dispose();
      anim.dispose();
      expect(anim.isDisposed, isTrue);

      // Dispose pipeline cache twice (idempotent) and verify fresh reload works
      pipelines.dispose();
      pipelines.dispose();
      expect(pipelines.isDisposed, isTrue);

      final FlutterGpuPipelineCache reloaded =
          await FlutterGpuPipelineCache.load();
      expect(reloaded.isDisposed, isFalse);
      expect(identical(reloaded, pipelines), isFalse);
    });
  });

  testWidgets(
      'FlutterGpuAnimationWidget.memory supports errorBuilder, BoxFit, pingPong, and dispose',
      (
    WidgetTester tester,
  ) async {
    // 1. Corrupt bytes trigger errorBuilder
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterGpuAnimationWidget.memory(
          Uint8List.fromList(<int>[0, 1, 2, 3]),
          placeholderBuilder: (_) => const Text('loading'),
          errorBuilder: (_, Object err, __) => Text('err:${err.runtimeType}'),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(find.textContaining('err:'), findsOneWidget);

    // 2. Valid memory bytes with BoxFit.cover, Alignment.topLeft, pingPong, and disposal on unmount
    final Uint8List validVgpu = const VectorAnimationCompiler()
        .compileBytesToFlutterGpu(
          Uint8List.fromList(utf8.encode(sampleSvg)),
          format: InputAnimationFormat.svg,
        )
        .bytes;
    FlutterGpuRenderer? capturedRenderer;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: FlutterGpuAnimationWidget.memory(
            validVgpu,
            width: 160,
            height: 100,
            fit: BoxFit.cover,
            alignment: Alignment.topLeft,
            loopMode: AnimationLoopMode.pingPong,
            onRendererReady: (FlutterGpuRenderer r) {
              capturedRenderer = r;
            },
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    expect(capturedRenderer, isNotNull);
    expect(capturedRenderer!.isDisposed, isFalse);

    // Advance pingPong across multiple frames (forward + reverse bounce)
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump(const Duration(milliseconds: 1500));

    // Unmount disposes renderer cleanly
    await tester.pumpWidget(const SizedBox.shrink());
    expect(capturedRenderer!.isDisposed, isTrue);
  });
}
