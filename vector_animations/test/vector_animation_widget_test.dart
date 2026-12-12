// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

Uint8List _compileTestSvg({OptimizationGoal goal = OptimizationGoal.balanced}) {
  const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200" width="200" height="200">
  <rect x="20" y="20" width="160" height="160" rx="24" fill="#1565C0"/>
  <circle cx="100" cy="100" r="30" fill="#FFD54F">
    <animate attributeName="r" values="20;50;20" dur="1s"/>
    <animate attributeName="fill" values="#FFD54F;#FF5252;#FFD54F" dur="1s"/>
  </circle>
</svg>
''';
  return const VectorAnimationCompiler().compileSvg(svg, goal: goal).bytes;
}

Uint8List _compileTestRiveWithStateMachine() {
  final RiveBinaryWriter w = RiveBinaryWriter();
  final int ab = w.addObject(RiveTypeKey.artboard, <int, Object>{
    RivePropKey.name: 'ToggleCard',
    RivePropKey.width: 200.0,
    RivePropKey.height: 120.0,
  });
  final int shape = w.addObject(RiveTypeKey.shape, <int, Object>{
    RivePropKey.name: 'Knob',
    RivePropKey.parentId: ab,
    RivePropKey.x: 60.0,
    RivePropKey.y: 60.0,
  });
  w.addObject(RiveTypeKey.ellipse, <int, Object>{
    RivePropKey.parentId: shape,
    RivePropKey.width: 60.0,
    RivePropKey.height: 60.0,
  });
  final int fill = w.addObject(RiveTypeKey.fill, <int, Object>{
    RivePropKey.parentId: shape,
  });
  final int col = w.addObject(RiveTypeKey.solidColor, <int, Object>{
    RivePropKey.parentId: fill,
    RivePropKey.colorValue: const RiveColor(0xFF42A5F5),
  });

  // Anim 0: Off
  w.addObject(RiveTypeKey.linearAnimation, <int, Object>{
    RivePropKey.name: 'Off',
    RivePropKey.animFps: 60,
    RivePropKey.animDuration: 30,
    RivePropKey.animLoop: 0,
  });
  w.addObject(
      RiveTypeKey.keyedObject, <int, Object>{RivePropKey.keyedObjectId: shape});
  w.addObject(RiveTypeKey.keyedProperty,
      <int, Object>{RivePropKey.keyedPropertyKey: RivePropKey.x});
  w.addObject(RiveTypeKey.keyFrameDouble,
      <int, Object>{RivePropKey.kfFrame: 0, RivePropKey.kfDoubleValue: 60.0});
  w.addObject(RiveTypeKey.keyFrameDouble,
      <int, Object>{RivePropKey.kfFrame: 30, RivePropKey.kfDoubleValue: 60.0});

  // Anim 1: On
  w.addObject(RiveTypeKey.linearAnimation, <int, Object>{
    RivePropKey.name: 'On',
    RivePropKey.animFps: 60,
    RivePropKey.animDuration: 30,
    RivePropKey.animLoop: 0,
  });
  w.addObject(
      RiveTypeKey.keyedObject, <int, Object>{RivePropKey.keyedObjectId: shape});
  w.addObject(RiveTypeKey.keyedProperty,
      <int, Object>{RivePropKey.keyedPropertyKey: RivePropKey.x});
  w.addObject(RiveTypeKey.keyFrameDouble,
      <int, Object>{RivePropKey.kfFrame: 0, RivePropKey.kfDoubleValue: 140.0});
  w.addObject(RiveTypeKey.keyFrameDouble,
      <int, Object>{RivePropKey.kfFrame: 30, RivePropKey.kfDoubleValue: 140.0});
  w.addObject(
      RiveTypeKey.keyedObject, <int, Object>{RivePropKey.keyedObjectId: col});
  w.addObject(RiveTypeKey.keyedProperty,
      <int, Object>{RivePropKey.keyedPropertyKey: RivePropKey.colorValue});
  w.addObject(RiveTypeKey.keyFrameColor, <int, Object>{
    RivePropKey.kfFrame: 0,
    RivePropKey.kfColorValue: const RiveColor(0xFF00E676)
  });
  w.addObject(RiveTypeKey.keyFrameColor, <int, Object>{
    RivePropKey.kfFrame: 30,
    RivePropKey.kfColorValue: const RiveColor(0xFF00E676)
  });

  // StateMachine
  w.addObject(
      RiveTypeKey.stateMachine, <int, Object>{RivePropKey.name: 'ToggleSM'});
  w.addObject(RiveTypeKey.stateMachineBool,
      <int, Object>{RivePropKey.name: 'enabled', RivePropKey.smBoolValue: 0});
  w.addObject(
      RiveTypeKey.stateMachineLayer, <int, Object>{RivePropKey.name: 'Main'});
  w.addObject(RiveTypeKey.entryState, <int, Object>{});
  w.addObject(RiveTypeKey.stateTransition,
      <int, Object>{RivePropKey.transitionStateToId: 1});
  w.addObject(RiveTypeKey.animationState,
      <int, Object>{RivePropKey.name: 'Off', RivePropKey.stateAnimationId: 0});
  w.addObject(RiveTypeKey.stateTransition,
      <int, Object>{RivePropKey.transitionStateToId: 2});
  w.addObject(RiveTypeKey.transitionCondition, <int, Object>{
    RivePropKey.conditionInputId: 0,
    RivePropKey.conditionOp: 0,
    RivePropKey.conditionValue: 1.0
  });
  w.addObject(RiveTypeKey.animationState,
      <int, Object>{RivePropKey.name: 'On', RivePropKey.stateAnimationId: 1});
  w.addObject(RiveTypeKey.stateTransition,
      <int, Object>{RivePropKey.transitionStateToId: 1});
  w.addObject(RiveTypeKey.transitionCondition, <int, Object>{
    RivePropKey.conditionInputId: 0,
    RivePropKey.conditionOp: 0,
    RivePropKey.conditionValue: 0.0
  });

  return const VectorAnimationCompiler().compileRive(w.toBytes()).bytes;
}

void main() {
  group('VectorAnimation widget', () {
    testWidgets('loads from memory, reports onLoaded, and advances playback',
        (WidgetTester tester) async {
      final Uint8List bytes = _compileTestSvg();
      final VectorAnimationController controller =
          VectorAnimationController(autoPlay: true);
      bool loadedCalled = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VectorAnimation.memory(
              bytes,
              controller: controller,
              width: 200,
              height: 200,
              semanticsLabel: 'Pulsing badge',
              onLoaded: (CompiledAnimation a, VectorAnimationController c) =>
                  loadedCalled = true,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(loadedCalled, isTrue);
      expect(controller.isLoaded, isTrue);
      expect(controller.currentFrame, greaterThan(0.0));
      expect(find.bySemanticsLabel('Pulsing badge'), findsOneWidget);

      controller.pause();
      final double pausedFrame = controller.currentFrame;
      await tester.pump(const Duration(milliseconds: 200));
      expect(controller.currentFrame, equals(pausedFrame));

      controller.seek(0.5);
      expect(controller.progress, closeTo(0.5, 0.01));

      controller.dispose();
    });

    testWidgets('renders errorBuilder when given corrupt bytes',
        (WidgetTester tester) async {
      final Uint8List badBytes = Uint8List.fromList(utf8.encode('not-vanim'));

      await tester.pumpWidget(
        MaterialApp(
          home: VectorAnimation.memory(
            badBytes,
            errorBuilder: (BuildContext ctx, Object error, StackTrace st) =>
                Text('ERR: $error'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('ERR:'), findsOneWidget);
    });

    testWidgets(
        'drives Rive StateMachine transitions via VectorAnimationControls',
        (WidgetTester tester) async {
      final Uint8List bytes = _compileTestRiveWithStateMachine();
      final VectorAnimationController controller = VectorAnimationController(
        autoPlay: true,
        initialStateMachineName: 'ToggleSM',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: <Widget>[
                VectorAnimation.memory(
                  bytes,
                  controller: controller,
                  width: 200,
                  height: 120,
                ),
                VectorAnimationControls(controller: controller),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(controller.isStateMachineActive, isTrue);
      expect(controller.activeStateName, equals('Off'));
      expect(find.text('State: Off'), findsOneWidget);

      // Tap the boolean input chip 'enabled'
      await tester.tap(find.text('enabled'));
      await tester.pump(const Duration(milliseconds: 50));

      expect(controller.getBoolInput('enabled'), isTrue);
      expect(controller.activeStateName, equals('On'));
      expect(find.text('State: On'), findsOneWidget);

      // Tap pause button
      await tester.tap(find.byTooltip('Pause'));
      await tester.pump();
      expect(controller.isPlaying, isFalse);

      // Tap 2.0x speed chip
      await tester.tap(find.text('2.0x'));
      await tester.pump();
      expect(controller.speed, closeTo(2.0, 1e-4));

      controller.dispose();
    });

    testWidgets('supports RTL mirroring when matchTextDirection is true',
        (WidgetTester tester) async {
      final Uint8List bytes = _compileTestSvg();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.rtl,
          child: VectorAnimation.memory(
            bytes,
            autoPlay: false,
            matchTextDirection: true,
            width: 100,
            height: 100,
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(Transform), findsOneWidget);
    });

    testWidgets(
        'renders dropShadow, tint, roundCorners, luma matte, repeater, and text without error',
        (WidgetTester tester) async {
      final VectorAnimationData data = VectorAnimationData(
        width: 200,
        height: 200,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: CodecFlags.fastEasingHints,
        strings: const <String>['Hello'],
        images: const <ImageAssetData>[],
        geometries: <GeometryData>[
          GeometryData.staticPath(
            verbs: Uint8List.fromList(<int>[
              PathVerb.moveTo,
              PathVerb.lineTo,
              PathVerb.lineTo,
              PathVerb.lineTo,
              PathVerb.close,
            ]),
            coordinates: Float32List.fromList(
                <double>[20, 20, 120, 20, 120, 120, 20, 120]),
          ),
          GeometryData.ellipse(cx: 70, cy: 70, rx: 50, ry: 50),
        ],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFF5722),
          PaintData(
              style: CodecPaintStyle.stroke, color: 0xFFFFFFFF, strokeWidth: 2),
        ],
        textConfigs: const <TextConfigData>[
          TextConfigData(
              textId: 0,
              fontSize: 18,
              textAlign: 1,
              fillPaintId: 0,
              strokePaintId: 1),
        ],
        effects: <EffectData>[
          EffectData(
              kind: EffectKind.dropShadow,
              params: Float32List.fromList(<double>[4, 4, 3]),
              intParams: Uint32List.fromList(<int>[0x80000000])),
          EffectData(
              kind: EffectKind.tint,
              params: Float32List.fromList(<double>[0.5]),
              intParams: Uint32List.fromList(<int>[0xFF000000, 0xFF00E5FF])),
          EffectData(
              kind: EffectKind.roundCorners,
              params: Float32List.fromList(<double>[12])),
          EffectData(
              kind: EffectKind.fillOverlay,
              params: Float32List.fromList(<double>[0.2]),
              intParams: Uint32List.fromList(<int>[0xFFFFFFFF])),
        ],
        compositions: const <CompositionData>[
          CompositionData(
            width: 200,
            height: 200,
            nodes: <NodeData>[
              NodeData(
                id: 0,
                kind: NodeKind.shape,
                matteMode: MatteMode.luma,
                matteSourceNodeIndex: 1,
                effectIds: <int>[0, 1, 2, 3],
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
              NodeData(
                id: 1,
                kind: NodeKind.shape,
                isMatteSource: true,
                geometryIds: <int>[1],
                paintIds: <int>[0],
              ),
              NodeData(id: 2, kind: NodeKind.text, textConfigId: 0),
            ],
          ),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
              fps: 60, inPoint: 0, outPoint: 60, tracks: <TrackData>[]),
        ],
        stateMachines: const <StateMachineData>[],
      );
      final Uint8List bytes = const VectorAnimationsCodec().encode(data);
      final VectorAnimationController ctrl =
          VectorAnimationController(autoPlay: false);
      await tester.pumpWidget(
        MaterialApp(
          home: VectorAnimation.memory(bytes,
              controller: ctrl, width: 200, height: 200),
        ),
      );
      await tester.pump();
      expect(ctrl.isLoaded, isTrue);

      // Verify clean detach when widget unmounts
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      expect(ctrl.isLoaded, isFalse);
      ctrl.dispose();
    });

    testWidgets(
      'keeps terminal-lifespan nodes visible at progress 1.0 while hiding early cutoffs',
      (WidgetTester tester) async {
        final VectorAnimationData data = VectorAnimationData(
          flags: 0,
          width: 64,
          height: 64,
          fps: 30,
          inPoint: 0,
          outPoint: 60,
          strings: const <String>[],
          images: const <ImageAssetData>[],
          geometries: <GeometryData>[
            // Left half: terminal node (outFrame == outPoint == 60)
            GeometryData(
              kind: GeometryKind.rect,
              params: Float32List.fromList(<double>[0, 0, 32, 64, 0, 0]),
            ),
            // Right half: early-cutoff node (outFrame == 30 < 60)
            GeometryData(
              kind: GeometryKind.rect,
              params: Float32List.fromList(<double>[32, 0, 32, 64, 0, 0]),
            ),
          ],
          shaders: const <ShaderData>[],
          paints: const <PaintData>[
            PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
            PaintData(style: CodecPaintStyle.fill, color: 0xFF00FF00),
          ],
          textConfigs: const <TextConfigData>[],
          effects: const <EffectData>[],
          compositions: const <CompositionData>[
            CompositionData(
              width: 64,
              height: 64,
              nodes: <NodeData>[
                NodeData(
                  id: 0,
                  kind: NodeKind.shape,
                  inFrame: 0,
                  outFrame: 60,
                  geometryIds: <int>[0],
                  paintIds: <int>[0],
                ),
                NodeData(
                  id: 1,
                  kind: NodeKind.shape,
                  inFrame: 0,
                  outFrame: 30,
                  geometryIds: <int>[1],
                  paintIds: <int>[1],
                ),
              ],
            ),
          ],
          animations: const <AnimationClipData>[
            AnimationClipData(
              fps: 30,
              inPoint: 0,
              outPoint: 60,
              tracks: <TrackData>[],
            ),
          ],
          stateMachines: const <StateMachineData>[],
        );

        final CompiledAnimation anim = await CompiledAnimation.fromBytes(
          const VectorAnimationsCodec().encode(data),
        );
        final AnimationEvaluator evaluator = AnimationEvaluator(anim);
        final AnimationRenderer renderer =
            AnimationRenderer(animation: anim, evaluator: evaluator);

        await tester.runAsync(() async {
          evaluator.evaluateClip(0, 60.0);
          final ui.PictureRecorder rec = ui.PictureRecorder();
          renderer.paint(ui.Canvas(rec), currentFrame: 60.0);
          final ui.Picture pic = rec.endRecording();
          final ui.Image img = await pic.toImage(64, 64);
          pic.dispose();
          final ByteData? bd =
              await img.toByteData(format: ui.ImageByteFormat.rawRgba);
          img.dispose();
          final Uint8List rgba = bd!.buffer.asUint8List();

          // Left half (16, 32) must remain opaque red at frame == outPoint
          final int leftIdx = (32 * 64 + 16) * 4;
          expect(rgba[leftIdx], greaterThan(240));
          expect(rgba[leftIdx + 3], greaterThan(240));

          // Right half (48, 32) had outFrame == 30 < 60, so must be transparent
          final int rightIdx = (32 * 64 + 48) * 4;
          expect(rgba[rightIdx + 3], equals(0));
        });
        anim.dispose();
      },
    );

    testWidgets(
      'TrimPath with start > 0 and end == 1.0 does not paint stray round-cap dot at path start',
      (WidgetTester tester) async {
        final VectorAnimationData data = VectorAnimationData(
          flags: 0,
          width: 100,
          height: 40,
          fps: 30,
          inPoint: 0,
          outPoint: 30,
          strings: const <String>[],
          images: const <ImageAssetData>[],
          geometries: <GeometryData>[
            GeometryData(
              kind: GeometryKind.staticPath,
              verbs:
                  Uint8List.fromList(<int>[PathVerb.moveTo, PathVerb.lineTo]),
              coordinates: Float32List.fromList(<double>[10, 20, 90, 20]),
            ),
          ],
          shaders: const <ShaderData>[],
          paints: const <PaintData>[
            PaintData(
              style: CodecPaintStyle.stroke,
              color: 0xFF0000FF,
              strokeWidth: 10,
              strokeCap: CodecStrokeCap.round,
            ),
          ],
          textConfigs: const <TextConfigData>[],
          effects: <EffectData>[
            EffectData(
              kind: EffectKind.trimPath,
              params: Float32List.fromList(<double>[0.5, 1.0, 0.0]),
              intParams:
                  Uint32List.fromList(<int>[TrimPathMode.simultaneously.index]),
            ),
          ],
          compositions: const <CompositionData>[
            CompositionData(
              width: 100,
              height: 40,
              nodes: <NodeData>[
                NodeData(
                  id: 0,
                  kind: NodeKind.shape,
                  geometryIds: <int>[0],
                  paintIds: <int>[0],
                  effectIds: <int>[0],
                ),
              ],
            ),
          ],
          animations: const <AnimationClipData>[
            AnimationClipData(
              fps: 30,
              inPoint: 0,
              outPoint: 30,
              tracks: <TrackData>[],
            ),
          ],
          stateMachines: const <StateMachineData>[],
        );

        final CompiledAnimation anim = await CompiledAnimation.fromBytes(
          const VectorAnimationsCodec().encode(data),
        );
        final AnimationEvaluator evaluator = AnimationEvaluator(anim);
        final AnimationRenderer renderer =
            AnimationRenderer(animation: anim, evaluator: evaluator);

        await tester.runAsync(() async {
          evaluator.evaluateClip(0, 0.0);
          final ui.PictureRecorder rec = ui.PictureRecorder();
          renderer.paint(ui.Canvas(rec), currentFrame: 0.0);
          final ui.Picture pic = rec.endRecording();
          final ui.Image img = await pic.toImage(100, 40);
          pic.dispose();
          final ByteData? bd =
              await img.toByteData(format: ui.ImageByteFormat.rawRgba);
          img.dispose();
          final Uint8List rgba = bd!.buffer.asUint8List();

          // Start of path (10, 20) must be completely transparent (trimmed off)
          final int startIdx = (20 * 100 + 10) * 4;
          expect(rgba[startIdx + 3], equals(0));

          // Second half (75, 20) must be opaque blue
          final int endIdx = (20 * 100 + 75) * 4;
          expect(rgba[endIdx + 2], greaterThan(240));
          expect(rgba[endIdx + 3], greaterThan(240));
        });
        anim.dispose();
      },
    );

    testWidgets(
      'selectComposition switches active composition geometry and widget sizing',
      (WidgetTester tester) async {
        final VectorAnimationData data = VectorAnimationData(
          flags: 0,
          width: 100,
          height: 100,
          fps: 60,
          inPoint: 0,
          outPoint: 60,
          strings: const <String>['ArtboardA', 'ArtboardB', 'ClipA', 'ClipB'],
          images: const <ImageAssetData>[],
          geometries: <GeometryData>[
            GeometryData.rect(x: 0, y: 0, width: 100, height: 100),
            GeometryData.rect(x: 0, y: 0, width: 160, height: 80),
          ],
          shaders: const <ShaderData>[],
          paints: const <PaintData>[
            PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
            PaintData(style: CodecPaintStyle.fill, color: 0xFF00FF00),
          ],
          textConfigs: const <TextConfigData>[],
          effects: const <EffectData>[],
          compositions: const <CompositionData>[
            CompositionData(
              nameId: 0,
              width: 100,
              height: 100,
              nodes: <NodeData>[
                NodeData(
                  id: 0,
                  kind: NodeKind.shape,
                  geometryIds: <int>[0],
                  paintIds: <int>[0],
                ),
              ],
            ),
            CompositionData(
              nameId: 1,
              width: 160,
              height: 80,
              nodes: <NodeData>[
                NodeData(
                  id: 0,
                  kind: NodeKind.shape,
                  geometryIds: <int>[1],
                  paintIds: <int>[1],
                ),
              ],
            ),
          ],
          animations: const <AnimationClipData>[
            AnimationClipData(
              nameId: 2,
              compositionIndex: 0,
              fps: 60,
              inPoint: 0,
              outPoint: 60,
              tracks: <TrackData>[],
            ),
            AnimationClipData(
              nameId: 3,
              compositionIndex: 1,
              fps: 60,
              inPoint: 0,
              outPoint: 30,
              tracks: <TrackData>[],
            ),
          ],
          stateMachines: const <StateMachineData>[],
        );

        final Uint8List bytes = const VectorAnimationsCodec().encode(data);
        final VectorAnimationController ctrl =
            VectorAnimationController(autoPlay: false);

        await tester.pumpWidget(
          MaterialApp(
            home: Center(
              child: VectorAnimation.memory(bytes, controller: ctrl),
            ),
          ),
        );
        await tester.pump();

        expect(
            ctrl.compositionNames, equals(<String>['ArtboardA', 'ArtboardB']));
        expect(ctrl.activeCompositionIndex, equals(0));
        expect(ctrl.activeAnimationIndex, equals(0));
        expect(tester.getSize(find.byType(VectorAnimation)),
            equals(const Size(100, 100)));

        // Switch to composition 1 -> updates active composition, clip, and layout size
        ctrl.selectComposition(1);
        await tester.pump();
        expect(ctrl.activeCompositionIndex, equals(1));
        expect(ctrl.activeAnimationIndex, equals(1));
        expect(tester.getSize(find.byType(VectorAnimation)),
            equals(const Size(160, 80)));

        // Selecting clip 0 switches back to composition 0
        ctrl.selectAnimation(0);
        await tester.pump();
        expect(ctrl.activeCompositionIndex, equals(0));
        expect(tester.getSize(find.byType(VectorAnimation)),
            equals(const Size(100, 100)));

        ctrl.dispose();
      },
    );

    testWidgets(
      'VectorAnimationControls infers smart numeric bounds (E-SM-1) and exposes compact speed menu (E-CTL-2)',
      (WidgetTester tester) async {
        final VectorAnimationData data = VectorAnimationData(
          flags: 0,
          width: 100,
          height: 100,
          fps: 60,
          inPoint: 0,
          outPoint: 60,
          strings: const <String>[
            'SM0',
            'rating',
            'Progress',
            'Indet Mix',
            'Number 1',
            'joy_x',
            'joy_y',
            'Layer0',
            'Idle',
            'Blend1D',
            'BlendDirect',
          ],
          images: const <ImageAssetData>[],
          geometries: <GeometryData>[
            GeometryData.rect(x: 0, y: 0, width: 100, height: 100),
          ],
          shaders: const <ShaderData>[],
          paints: const <PaintData>[
            PaintData(style: CodecPaintStyle.fill, color: 0xFF3F51B5),
          ],
          textConfigs: const <TextConfigData>[],
          effects: const <EffectData>[],
          compositions: const <CompositionData>[
            CompositionData(
              width: 100,
              height: 100,
              nodes: <NodeData>[
                NodeData(
                  id: 0,
                  kind: NodeKind.shape,
                  geometryIds: <int>[0],
                  paintIds: <int>[0],
                ),
              ],
            ),
          ],
          animations: const <AnimationClipData>[
            AnimationClipData(
                fps: 60, inPoint: 0, outPoint: 60, tracks: <TrackData>[]),
            AnimationClipData(
                fps: 60, inPoint: 0, outPoint: 60, tracks: <TrackData>[]),
          ],
          stateMachines: const <StateMachineData>[
            StateMachineData(
              nameId: 0,
              inputs: <StateMachineInputData>[
                StateMachineInputData(
                  nameId: 1,
                  kind: StateMachineInputKind.number,
                  defaultNumber: 0.0,
                ),
                StateMachineInputData(
                  nameId: 2,
                  kind: StateMachineInputKind.number,
                  defaultNumber: 0.0,
                ),
                StateMachineInputData(
                  nameId: 3,
                  kind: StateMachineInputKind.number,
                  defaultNumber: 0.0,
                ),
                StateMachineInputData(
                  nameId: 4,
                  kind: StateMachineInputKind.number,
                  defaultNumber: 0.0,
                ),
                StateMachineInputData(
                  nameId: 5,
                  kind: StateMachineInputKind.number,
                  defaultNumber: 0.0,
                ),
                StateMachineInputData(
                  nameId: 6,
                  kind: StateMachineInputKind.number,
                  defaultNumber: 0.0,
                ),
              ],
              layers: <StateMachineLayerData>[
                StateMachineLayerData(
                  nameId: 7,
                  states: <StateData>[
                    StateData(kind: StateKind.entry),
                    StateData(
                        kind: StateKind.animation,
                        nameId: 8,
                        animationIndex: 0),
                    StateData(
                      kind: StateKind.blend1D,
                      nameId: 9,
                      blendInputIndex: 3,
                      blendChildren: <Blend1DChildData>[
                        Blend1DChildData(animationIndex: 0, value: 0.0),
                        Blend1DChildData(animationIndex: 1, value: 4.0),
                      ],
                    ),
                    StateData(
                      kind: StateKind.blendDirect,
                      nameId: 10,
                      blendChildren: <Blend1DChildData>[
                        Blend1DChildData(animationIndex: 1, value: 2.0),
                      ],
                    ),
                  ],
                  transitions: <StateTransitionData>[
                    StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                    StateTransitionData(
                      fromStateIndex: 1,
                      toStateIndex: 2,
                      conditions: <TransitionConditionData>[
                        TransitionConditionData(
                          inputIndex: 0,
                          op: ConditionOp.equal,
                          numberValue: 5.0,
                        ),
                      ],
                    ),
                    StateTransitionData(
                      fromStateIndex: 1,
                      toStateIndex: 3,
                      conditions: <TransitionConditionData>[
                        TransitionConditionData(
                          inputIndex: 1,
                          op: ConditionOp.greaterThanOrEqual,
                          numberValue: 100.0,
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        );

        final Uint8List bytes = const VectorAnimationsCodec().encode(data);
        final VectorAnimationController ctrl =
            VectorAnimationController(autoPlay: true);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: <Widget>[
                  VectorAnimation.memory(bytes,
                      controller: ctrl, width: 100, height: 100),
                  VectorAnimationControls(
                    controller: ctrl,
                    showSpeedSelector: false,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        expect(ctrl.stateMachineNames, equals(<String>['SM0']));
        expect(ctrl.activateStateMachineByIndex(0), isTrue);
        await tester.pump(const Duration(milliseconds: 50));

        expect(ctrl.isStateMachineActive, isTrue);
        expect(ctrl.activeStateMachineSamples, isNotEmpty);

        // Verify joystick helper sets both _x and _y inputs
        ctrl.setJoystickInput('joy', 0.75, -0.5);
        expect(ctrl.getNumberInput('joy_x'), closeTo(0.75, 1e-6));
        expect(ctrl.getNumberInput('joy_y'), closeTo(-0.5, 1e-6));
        await tester.pump();

        // Check inferred Slider bounds (skipping the first timeline scrubber Slider)
        final List<Slider> sliders =
            tester.widgetList<Slider>(find.byType(Slider)).toList();
        expect(sliders.length, equals(7)); // 1 timeline + 6 number inputs
        expect((sliders[1].min, sliders[1].max), equals((0.0, 5.0))); // rating
        expect(
            (sliders[2].min, sliders[2].max), equals((0.0, 100.0))); // Progress
        expect((sliders[3].min, sliders[3].max),
            equals((0.0, 100.0))); // Indet Mix
        expect(
            (sliders[4].min, sliders[4].max), equals((0.0, 4.0))); // Number 1
        expect((sliders[5].min, sliders[5].max), equals((-1.0, 1.0))); // joy_x
        expect((sliders[6].min, sliders[6].max), equals((-1.0, 1.0))); // joy_y

        // Verify compact speed PopupMenuButton (E-CTL-2)
        await tester.tap(find.text('1x'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('1.5x'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(ctrl.speed, closeTo(1.5, 1e-6));

        ctrl.dispose();
      },
    );
  });
}
