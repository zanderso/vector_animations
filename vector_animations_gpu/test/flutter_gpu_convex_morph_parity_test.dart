// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';

const int _kSize = 128;

IrDocument _buildConvexMorphDoc({bool withGradient = false}) {
  // 8-vertex square morphing smoothly into a regular octagon (single closed
  // strictly-convex contour).
  final List<double> square8 = <double>[
    104.0, 64.0, //
    104.0, 104.0, //
    64.0, 104.0, //
    24.0, 104.0, //
    24.0, 64.0, //
    24.0, 24.0, //
    64.0, 24.0, //
    104.0, 24.0, //
  ];
  final List<double> octagon8 = <double>[
    for (int i = 0; i < 8; i++) ...<double>[
      64.0 + math.cos((2.0 * math.pi * i) / 8.0) * 48.0,
      64.0 + math.sin((2.0 * math.pi * i) / 8.0) * 48.0,
    ],
  ];
  final List<int> verbs = <int>[
    PathVerb.moveTo,
    for (int i = 1; i < 8; i++) PathVerb.lineTo,
    PathVerb.close,
  ];
  return IrDocument(
    width: _kSize.toDouble(),
    height: _kSize.toDouble(),
    fps: 30,
    inPoint: 0,
    outPoint: 30,
    sourceFormat: 'test',
    geometries: <IrGeometry>[
      IrGeometry(
        kind: GeometryKind.morphPath,
        verbs: verbs,
        coordinates: square8,
      ),
    ],
    shaders: withGradient
        ? <IrShader>[
            IrShader(
              kind: ShaderKind.linearGradient,
              startX: 16.0,
              startY: 16.0,
              endX: 112.0,
              endY: 112.0,
              colors: <int>[0xFF2563EB, 0xFFEC4899],
              stops: <double>[0.0, 1.0],
            ),
          ]
        : null,
    paints: <IrPaint>[
      IrPaint(
        style: CodecPaintStyle.fill,
        color: 0xFF2563EB,
        opacity: 0.8,
        shaderId: withGradient ? 0 : kNoResourceId,
      ),
    ],
    compositions: <IrComposition>[
      IrComposition(
        name: 'main',
        width: _kSize.toDouble(),
        height: _kSize.toDouble(),
        nodes: <IrNode>[
          IrNode(
            id: 0,
            name: 'convex_morph',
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
                floatListValue: square8,
              ),
              IrKeyframe(
                frame: 30,
                valueType: KeyframeValueType.floatList,
                floatListValue: octagon8,
              ),
            ],
          ),
        ],
      ),
    ],
  );
}

Future<Uint8List> _renderVanimRgba(
  AnimationEvaluator evaluator,
  AnimationRenderer renderer,
  double frame,
) async {
  evaluator.evaluateClip(0, frame);
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(
    rec,
    ui.Rect.fromLTWH(0, 0, _kSize.toDouble(), _kSize.toDouble()),
  );
  renderer.paint(canvas, currentFrame: frame);
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(_kSize, _kSize);
  pic.dispose();
  try {
    final ByteData? bd =
        await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    expect(bd, isNotNull);
    return Uint8List.fromList(bd!.buffer.asUint8List());
  } finally {
    img.dispose();
  }
}

Future<Uint8List> _renderVgpuRgba(
  FlutterGpuRenderer renderer,
  double frame,
) async {
  final ui.Image? img = await renderer.renderFrameAsync(frame, _kSize, _kSize);
  expect(img, isNotNull);
  try {
    final ByteData? bd =
        await img!.toByteData(format: ui.ImageByteFormat.rawRgba);
    expect(bd, isNotNull);
    return Uint8List.fromList(bd!.buffer.asUint8List());
  } finally {
    img!.dispose();
  }
}

double _rmsDiff(Uint8List a, Uint8List b) {
  final int n = math.min(a.length, b.length);
  if (n == 0) return 0.0;
  double sum = 0.0;
  for (int i = 0; i < n; i++) {
    final double d = (a[i] - b[i]).toDouble();
    sum += d * d;
  }
  return math.sqrt(sum / n) / 255.0;
}

int _countVisiblePixels(Uint8List rgba) {
  int count = 0;
  for (int i = 3; i < rgba.length; i += 4) {
    if (rgba[i] > 16) count++;
  }
  return count;
}

void main() {
  testWidgets(
      'L-ENG-6: convex morph fill compiled with drawFillDirect matches VANIM pixels across t=0..1',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();

      for (final bool withGradient in const <bool>[false, true]) {
        final IrDocument doc = _buildConvexMorphDoc(withGradient: withGradient);
        final FlutterGpuOutput vgpuOut = const FlutterGpuBackend().emit(doc);

        // Verify compiler upgraded this convex morph to single-pass drawFillDirect.
        bool sawDirectMorph = false;
        bool sawStencilMorph = false;
        for (int i = 0; i < vgpuOut.data.commandCount; i++) {
          final int off = i * kVgpuCommandStride;
          final int op = vgpuOut.data.commands[off];
          if (op == VgpuCmdOp.drawFillDirect &&
              vgpuOut.data.commands[off + 7] == 1) {
            sawDirectMorph = true;
          } else if (op == VgpuCmdOp.drawFillStencilCover &&
              vgpuOut.data.commands[off + 10] == 1) {
            sawStencilMorph = true;
          }
        }
        expect(sawDirectMorph, isTrue);
        expect(sawStencilMorph, isFalse);

        final Uint8List vanimBytes = const CodecEmitter().emitBytes(doc);
        final CompiledAnimation vanimAnim =
            await CompiledAnimation.fromBytes(vanimBytes);
        final AnimationEvaluator vanimEvaluator = AnimationEvaluator(vanimAnim);
        final AnimationRenderer vanimRenderer = AnimationRenderer(
          animation: vanimAnim,
          evaluator: vanimEvaluator,
        );

        final FlutterGpuAnimation gpuAnim = await FlutterGpuAnimation.fromBytes(
          vgpuOut.bytes,
          pipelines: pipelines,
        );
        final FlutterGpuRenderer gpuRenderer = FlutterGpuRenderer(gpuAnim);
        final FlutterGpuRenderer cpuRenderer = FlutterGpuRenderer(
          gpuAnim,
          forceCpuComputeFallback: true,
        );

        try {
          for (final double t in const <double>[0.0, 0.25, 0.5, 0.75, 1.0]) {
            final double frame = t * 30.0;
            final Uint8List vanimPx = await _renderVanimRgba(
              vanimEvaluator,
              vanimRenderer,
              frame,
            );
            final Uint8List gpuPx = await _renderVgpuRgba(gpuRenderer, frame);
            final Uint8List cpuPx = await _renderVgpuRgba(cpuRenderer, frame);

            expect(
              _countVisiblePixels(gpuPx),
              greaterThan(5000),
              reason: 'withGradient=$withGradient t=$t',
            );
            expect(
              _rmsDiff(vanimPx, gpuPx),
              lessThan(0.015),
              reason: 'VANIM vs GPU drawFillDirect mismatch at '
                  'withGradient=$withGradient t=$t',
            );
            expect(
              _rmsDiff(gpuPx, cpuPx),
              lessThan(0.005),
              reason: 'GPU vs CPU fallback mismatch at '
                  'withGradient=$withGradient t=$t',
            );
          }
        } finally {
          gpuRenderer.dispose();
          cpuRenderer.dispose();
          gpuAnim.dispose();
          vanimRenderer.dispose();
          vanimAnim.dispose();
        }
      }
    });
  });
}
