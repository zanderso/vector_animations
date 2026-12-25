// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';

Future<Uint8List> _renderRgba(
  FlutterGpuRenderer r,
  double frame,
  int w,
  int h,
) async {
  final ui.Image? img = await r.renderFrameAsync(frame, w, h);
  expect(img, isNotNull);
  final ByteData? bd =
      await img!.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  return bd!.buffer.asUint8List();
}

double _rmsDiff(Uint8List a, Uint8List b) {
  final int n = math.min(a.length, b.length);
  if (n == 0) return 0.0;
  double s = 0.0;
  for (int i = 0; i < n; i++) {
    final double d = (a[i] - b[i]).toDouble();
    s += d * d;
  }
  return math.sqrt(s / n) / 255.0;
}

int _countOpaquePixels(Uint8List rgba) {
  int count = 0;
  for (int i = 3; i < rgba.length; i += 4) {
    if (rgba[i] > 16) count++;
  }
  return count;
}

IrDocument _buildSyntheticMorphDoc() {
  return IrDocument(
    width: 128,
    height: 128,
    fps: 30,
    inPoint: 0,
    outPoint: 30,
    sourceFormat: 'test',
    geometries: <IrGeometry>[
      IrGeometry(
        kind: GeometryKind.morphPath,
        verbs: <int>[
          PathVerb.moveTo,
          PathVerb.lineTo,
          PathVerb.lineTo,
          PathVerb.lineTo,
          PathVerb.close,
        ],
        coordinates: <double>[
          24.0,
          24.0,
          104.0,
          24.0,
          104.0,
          104.0,
          24.0,
          104.0,
        ],
      ),
    ],
    paints: <IrPaint>[
      IrPaint(style: CodecPaintStyle.fill, color: 0xFF2563EB),
    ],
    compositions: <IrComposition>[
      IrComposition(
        name: 'main',
        width: 128,
        height: 128,
        nodes: <IrNode>[
          IrNode(
            id: 0,
            name: 'morph_shape',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
        ],
      ),
    ],
    animations: <IrAnimation>[
      IrAnimation(
        name: 'morph',
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        tracks: <IrTrack>[
          IrTrack(
            targetKind: TrackTargetKind.geometry,
            targetId: 0,
            property: AnimatedProperty.pathVertices,
            valueType: KeyframeValueType.floatList,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.floatList,
                interpolation: InterpolationMode.linear,
                floatListValue: <double>[
                  24.0,
                  24.0,
                  104.0,
                  24.0,
                  104.0,
                  104.0,
                  24.0,
                  104.0,
                ],
              ),
              IrKeyframe(
                frame: 30,
                valueType: KeyframeValueType.floatList,
                interpolation: InterpolationMode.linear,
                floatListValue: <double>[
                  64.0,
                  12.0,
                  116.0,
                  64.0,
                  64.0,
                  116.0,
                  12.0,
                  64.0,
                ],
              ),
            ],
          ),
        ],
      ),
    ],
  );
}

File? _findGalleryAsset(String filename) {
  for (final String dir in const <String>[
    '../vector_animations/examples/gallery/assets',
    'vector_animations/examples/gallery/assets',
  ]) {
    final File f = File('$dir/$filename');
    if (f.existsSync()) return f;
  }
  return null;
}

void main() {
  testWidgets(
      'fp16 morphPoses matches float32 on both CPU fallback and live GPU compute',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      final IrDocument doc = _buildSyntheticMorphDoc();

      final FlutterGpuOutput f32Out = const FlutterGpuBackend(
        options: FlutterGpuOptions(halfMorphPoses: false),
      ).emit(doc);
      final FlutterGpuOutput fp16Out = const FlutterGpuBackend(
        options: FlutterGpuOptions(halfMorphPoses: true),
      ).emit(doc);

      final FlutterGpuAnimation f32Anim = await FlutterGpuAnimation.fromBytes(
        f32Out.bytes,
        pipelines: pipelines,
      );
      final FlutterGpuAnimation fp16Anim = await FlutterGpuAnimation.fromBytes(
        fp16Out.bytes,
        pipelines: pipelines,
      );

      expect(f32Anim.data.morphPoses, isNotEmpty);
      expect(f32Anim.data.morphPosesHalf, isNull);
      expect(fp16Anim.data.morphPoses, isEmpty);
      expect(fp16Anim.data.morphPosesHalf, isNotNull);
      expect(
        fp16Anim.data.morphPosesHalf!.length,
        equals(f32Anim.data.morphPoses.length ~/ 2),
      );

      final FlutterGpuRenderer f32Cpu = FlutterGpuRenderer(
        f32Anim,
        forceCpuComputeFallback: true,
      );
      final FlutterGpuRenderer fp16Cpu = FlutterGpuRenderer(
        fp16Anim,
        forceCpuComputeFallback: true,
      );
      final FlutterGpuRenderer f32Gpu = FlutterGpuRenderer(f32Anim);
      final FlutterGpuRenderer fp16Gpu = FlutterGpuRenderer(fp16Anim);

      try {
        for (final double frame in const <double>[0.0, 15.0, 30.0]) {
          final Uint8List f32CpuPx = await _renderRgba(f32Cpu, frame, 128, 128);
          final Uint8List fp16CpuPx =
              await _renderRgba(fp16Cpu, frame, 128, 128);
          expect(_countOpaquePixels(fp16CpuPx), greaterThan(1000));
          expect(_rmsDiff(f32CpuPx, fp16CpuPx), lessThan(0.005));

          final Uint8List f32GpuPx = await _renderRgba(f32Gpu, frame, 128, 128);
          final Uint8List fp16GpuPx =
              await _renderRgba(fp16Gpu, frame, 128, 128);
          expect(_countOpaquePixels(fp16GpuPx), greaterThan(1000));
          expect(_rmsDiff(f32GpuPx, fp16GpuPx), lessThan(0.005));
          expect(_rmsDiff(fp16CpuPx, fp16GpuPx), lessThan(0.005));
        }
      } finally {
        f32Cpu.dispose();
        fp16Cpu.dispose();
        f32Gpu.dispose();
        fp16Gpu.dispose();
        f32Anim.dispose();
        fp16Anim.dispose();
      }
    });
  });

  testWidgets(
      'fp16 morphPoses matches float32 for multi-clip rest-pose morph table on GPU & CPU',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      final IrDocument baseDoc = _buildSyntheticMorphDoc();
      // Add a second clip and a StateMachine so multi-clip morph table is emitted.
      final IrDocument multiDoc = IrDocument(
        width: baseDoc.width,
        height: baseDoc.height,
        fps: baseDoc.fps,
        inPoint: baseDoc.inPoint,
        outPoint: baseDoc.outPoint,
        sourceFormat: 'test',
        geometries: baseDoc.geometries,
        paints: baseDoc.paints,
        compositions: baseDoc.compositions,
        animations: <IrAnimation>[
          baseDoc.animations.first,
          IrAnimation(
            name: 'idle',
            fps: 30,
            inPoint: 0,
            outPoint: 30,
            tracks: const <IrTrack>[],
          ),
        ],
        stateMachines: <IrStateMachine>[
          IrStateMachine(name: 'SM'),
        ],
      );

      final FlutterGpuOutput f32Out = const FlutterGpuBackend(
        options: FlutterGpuOptions(
          halfMorphPoses: false,
          enableStateMachine: true,
        ),
      ).emit(multiDoc);
      final FlutterGpuOutput fp16Out = const FlutterGpuBackend(
        options: FlutterGpuOptions(
          halfMorphPoses: true,
          enableStateMachine: true,
        ),
      ).emit(multiDoc);

      final FlutterGpuAnimation f32Anim = await FlutterGpuAnimation.fromBytes(
        f32Out.bytes,
        pipelines: pipelines,
      );
      final FlutterGpuAnimation fp16Anim = await FlutterGpuAnimation.fromBytes(
        fp16Out.bytes,
        pipelines: pipelines,
      );
      expect(fp16Anim.data.morphPosesHalf, isNotNull);
      expect(fp16Anim.data.morphClipEntries, isNotEmpty);

      final FlutterGpuRenderer f32Cpu =
          FlutterGpuRenderer(f32Anim, forceCpuComputeFallback: true);
      final FlutterGpuRenderer fp16Cpu =
          FlutterGpuRenderer(fp16Anim, forceCpuComputeFallback: true);
      final FlutterGpuRenderer f32Gpu = FlutterGpuRenderer(f32Anim);
      final FlutterGpuRenderer fp16Gpu = FlutterGpuRenderer(fp16Anim);

      try {
        const List<(int, double, double)> blend = <(int, double, double)>[
          (1, 0.0, 1.0),
          (0, 15.0, 0.5),
        ];
        f32Cpu.setActiveClips(blend);
        fp16Cpu.setActiveClips(blend);
        f32Gpu.setActiveClips(blend);
        fp16Gpu.setActiveClips(blend);

        final Uint8List f32CpuPx = await _renderRgba(f32Cpu, 15.0, 128, 128);
        final Uint8List fp16CpuPx = await _renderRgba(fp16Cpu, 15.0, 128, 128);
        final Uint8List f32GpuPx = await _renderRgba(f32Gpu, 15.0, 128, 128);
        final Uint8List fp16GpuPx = await _renderRgba(fp16Gpu, 15.0, 128, 128);

        expect(_countOpaquePixels(fp16GpuPx), greaterThan(1000));
        expect(_rmsDiff(f32CpuPx, fp16CpuPx), lessThan(0.005));
        expect(_rmsDiff(f32GpuPx, fp16GpuPx), lessThan(0.005));
        expect(_rmsDiff(fp16CpuPx, fp16GpuPx), lessThan(0.005));
      } finally {
        f32Cpu.dispose();
        fp16Cpu.dispose();
        f32Gpu.dispose();
        fp16Gpu.dispose();
        f32Anim.dispose();
        fp16Anim.dispose();
      }
    });
  });

  testWidgets('fp16 morphPoses renders real morphed Lottie with pixel parity',
      (WidgetTester tester) async {
    final File? asset = _findGalleryAsset('lottie_happy2016.json');
    if (asset == null) return;

    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      final Uint8List srcBytes = asset.readAsBytesSync();
      const VectorAnimationCompiler compiler = VectorAnimationCompiler();

      final FlutterGpuCompilationResult f32Res =
          compiler.compileBytesToFlutterGpu(
        srcBytes,
        format: InputAnimationFormat.lottieJson,
        flutterGpuOptions: const FlutterGpuOptions(halfMorphPoses: false),
      );
      final FlutterGpuCompilationResult fp16Res =
          compiler.compileBytesToFlutterGpu(
        srcBytes,
        format: InputAnimationFormat.lottieJson,
        flutterGpuOptions: const FlutterGpuOptions(halfMorphPoses: true),
      );

      final FlutterGpuAnimation f32Anim = await FlutterGpuAnimation.fromBytes(
        f32Res.bytes,
        pipelines: pipelines,
      );
      final FlutterGpuAnimation fp16Anim = await FlutterGpuAnimation.fromBytes(
        fp16Res.bytes,
        pipelines: pipelines,
      );

      if (f32Anim.data.morphPoses.isNotEmpty) {
        expect(fp16Anim.data.morphPosesHalf, isNotNull);
        expect(fp16Anim.data.morphPoses, isEmpty);
      }

      final FlutterGpuRenderer f32Gpu = FlutterGpuRenderer(f32Anim);
      final FlutterGpuRenderer fp16Gpu = FlutterGpuRenderer(fp16Anim);
      try {
        for (final double frame in const <double>[10.0, 45.0]) {
          final Uint8List a = await _renderRgba(f32Gpu, frame, 256, 256);
          final Uint8List b = await _renderRgba(fp16Gpu, frame, 256, 256);
          expect(_countOpaquePixels(b), greaterThan(100));
          expect(_rmsDiff(a, b), lessThan(0.01));
        }
      } finally {
        f32Gpu.dispose();
        fp16Gpu.dispose();
        f32Anim.dispose();
        fp16Anim.dispose();
      }
    });
  });
}
