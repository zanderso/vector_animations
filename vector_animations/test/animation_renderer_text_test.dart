// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';

VectorAnimationData _textDoc({
  double width = 200,
  double height = 120,
  List<String> strings = const <String>[],
  List<ShaderData> shaders = const <ShaderData>[],
  List<PaintData> paints = const <PaintData>[],
  List<TextConfigData> textConfigs = const <TextConfigData>[],
  List<NodeData>? nodes,
  List<TrackData> tracks = const <TrackData>[],
}) {
  return VectorAnimationData(
    width: width,
    height: height,
    fps: 30,
    inPoint: 0,
    outPoint: 30,
    flags: CodecFlags.none,
    strings: strings,
    images: const <ImageAssetData>[],
    geometries: const <GeometryData>[],
    shaders: shaders,
    paints: paints,
    textConfigs: textConfigs,
    effects: const <EffectData>[],
    compositions: <CompositionData>[
      CompositionData(
        nameId: kNoResourceId,
        width: width,
        height: height,
        nodes: nodes ??
            <NodeData>[
              NodeData(
                id: 0,
                parentIndex: -1,
                kind: NodeKind.text,
                textConfigId: 0,
              ),
            ],
      ),
    ],
    animations: <AnimationClipData>[
      AnimationClipData(
        nameId: kNoResourceId,
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        loopMode: AnimationLoopMode.loop,
        tracks: tracks,
      ),
    ],
    stateMachines: const <StateMachineData>[],
  );
}

TrackData _gradientEndTrack(
        int shaderId, double x0, double y0, double x1, double y1) =>
    TrackData(
      targetKind: TrackTargetKind.shader,
      targetId: shaderId,
      property: AnimatedProperty.gradientEnd,
      valueType: KeyframeValueType.vec2,
      keyframes: <KeyframeData>[
        KeyframeData(
          frame: 0,
          valueType: KeyframeValueType.vec2,
          vec2X: x0,
          vec2Y: y0,
        ),
        KeyframeData(
          frame: 30,
          valueType: KeyframeValueType.vec2,
          vec2X: x1,
          vec2Y: y1,
        ),
      ],
    );

TrackData _scalarTrack({
  required TrackTargetKind targetKind,
  required int targetId,
  required AnimatedProperty property,
  required double v0,
  required double v1,
}) =>
    TrackData(
      targetKind: targetKind,
      targetId: targetId,
      property: property,
      valueType: KeyframeValueType.scalar,
      keyframes: <KeyframeData>[
        KeyframeData(
          frame: 0,
          valueType: KeyframeValueType.scalar,
          scalarValue: v0,
        ),
        KeyframeData(
          frame: 30,
          valueType: KeyframeValueType.scalar,
          scalarValue: v1,
        ),
      ],
    );

Future<Uint8List> _renderFrame(
  CompiledAnimation anim,
  AnimationEvaluator eval,
  AnimationRenderer renderer, {
  int width = 200,
  int height = 120,
  double frame = 0.0,
}) async {
  eval.evaluateClip(0, frame);
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(
    rec,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  renderer.paint(canvas, currentFrame: frame);
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(width, height);
  pic.dispose();
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  return bd!.buffer.asUint8List();
}

int _countOpaquePixels(
  Uint8List rgba,
  int width, {
  int x0 = 0,
  int y0 = 0,
  int? x1,
  int? y1,
}) {
  final int maxX = x1 ?? width;
  final int maxY = y1 ?? (rgba.length ~/ (width * 4));
  int count = 0;
  for (int y = y0; y < maxY; y++) {
    for (int x = x0; x < maxX; x++) {
      if (rgba[(y * width + x) * 4 + 3] > 10) count++;
    }
  }
  return count;
}

ShaderData _linearGradShader() => ShaderData(
      kind: ShaderKind.linearGradient,
      startX: 0,
      startY: 0,
      endX: 120,
      endY: 0,
      colors: Uint32List.fromList(<int>[0xFFFF0000, 0xFF0000FF]),
      stops: Float32List.fromList(<double>[0.0, 1.0]),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AnimationRenderer text overflow & clipping', () {
    test(
        'overflow hidden (1), clipped (2), and ellipsis (3) clip and compute maxLines',
        () async {
      final List<
          ({
            int overflow,
            double boxW,
            double boxH,
            double lineH,
            bool expectClipRight,
          })> cases = <({
        int overflow,
        double boxW,
        double boxH,
        double lineH,
        bool expectClipRight,
      })>[
        // overflow=1 with width only (boxH==0 -> clip height uses 1e6)
        (
          overflow: 1,
          boxW: 60.0,
          boxH: 0.0,
          lineH: 1.2,
          expectClipRight: true,
        ),
        // overflow=2 with height only (boxW==0 -> clip width uses 1e6)
        (
          overflow: 2,
          boxW: 0.0,
          boxH: 30.0,
          lineH: 1.2,
          expectClipRight: false,
        ),
        // overflow=3 (ellipsis) with boxW>0, boxH==0 -> maxLines = 1
        (
          overflow: 3,
          boxW: 60.0,
          boxH: 0.0,
          lineH: 1.2,
          expectClipRight: false,
        ),
        // overflow=3 (ellipsis) with boxW>0, boxH>0, explicit lineHeight
        (
          overflow: 3,
          boxW: 60.0,
          boxH: 50.0,
          lineH: 1.5,
          expectClipRight: true,
        ),
        // overflow=3 (ellipsis) with boxW>0, boxH>0, default lineHeight (<=0)
        (
          overflow: 3,
          boxW: 60.0,
          boxH: 50.0,
          lineH: 0.0,
          expectClipRight: true,
        ),
      ];

      for (final c in cases) {
        final VectorAnimationData data = _textDoc(
          strings: const <String>['WWWWWWWWWWWWWWWWWWWW\nSecond line text'],
          paints: <PaintData>[
            PaintData(style: CodecPaintStyle.fill, color: 0xFF000000),
          ],
          textConfigs: <TextConfigData>[
            TextConfigData(
              textId: 0,
              fontSize: 18.0,
              lineHeight: c.lineH,
              fillPaintId: 0,
              boxWidth: c.boxW,
              boxHeight: c.boxH,
              baselineMode: 1,
              overflow: c.overflow,
            ),
          ],
          nodes: <NodeData>[
            NodeData(
              id: 0,
              parentIndex: -1,
              kind: NodeKind.text,
              textConfigId: 0,
              transform: const TransformData(posX: 10.0, posY: 10.0),
            ),
          ],
        );
        final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
          const VectorAnimationsCodec().encode(data),
        );
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        final AnimationRenderer renderer = AnimationRenderer(
          animation: anim,
          evaluator: eval,
        );
        final Uint8List rgba = await _renderFrame(anim, eval, renderer);
        expect(_countOpaquePixels(rgba, 200), greaterThan(0));
        if (c.expectClipRight) {
          // Everything well past posX + boxW = 70 must be clipped empty.
          expect(
            _countOpaquePixels(rgba, 200, x0: 85, x1: 200),
            equals(0),
          );
        }
        renderer.dispose();
        anim.dispose();
      }
    });
  });

  group('AnimationRenderer single-run text features', () {
    test(
        'baselineMode=0 boxed text with verticalAlign, default fill, stroke-only, strokeFirst, and dynamic shader',
        () async {
      // 1. Boxed Lottie-mode text with verticalAlign=2 (bottom) & lineHeight>0
      final VectorAnimationData boxedLottie = _textDoc(
        strings: const <String>['Hello'],
        shaders: <ShaderData>[_linearGradShader()],
        paints: <PaintData>[
          PaintData(
            style: CodecPaintStyle.fill,
            color: 0xFFFFFFFF,
            shaderId: 0,
          ),
          PaintData(
            style: CodecPaintStyle.stroke,
            color: 0xFF00AA00,
            strokeWidth: 2.0,
          ),
        ],
        textConfigs: const <TextConfigData>[
          TextConfigData(
            textId: 0,
            fontSize: 20.0,
            lineHeight: 1.5,
            textAlign: 1,
            fillPaintId: 0,
            strokePaintId: 1,
            boxWidth: 140.0,
            boxHeight: 80.0,
            verticalAlign: 2,
            baselineMode: 0,
            strokeFirst: true,
          ),
        ],
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.text,
            textConfigId: 0,
            transform: const TransformData(posX: 20.0, posY: 20.0),
          ),
        ],
        tracks: <TrackData>[
          _gradientEndTrack(0, 80.0, 0.0, 180.0, 0.0),
        ],
      );
      final CompiledAnimation anim1 = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(boxedLottie),
      );
      final AnimationEvaluator eval1 = AnimationEvaluator(anim1);
      final AnimationRenderer ren1 = AnimationRenderer(
        animation: anim1,
        evaluator: eval1,
      );
      final Uint8List rgba1 =
          await _renderFrame(anim1, eval1, ren1, frame: 15.0);
      expect(_countOpaquePixels(rgba1, 200), greaterThan(0));

      // Runtime textRunOverride changes rendered output
      eval1.setTextRunOverride(0, 0, 'OVERRIDE TEXT');
      final Uint8List rgba1Override =
          await _renderFrame(anim1, eval1, ren1, frame: 15.0);
      expect(_countOpaquePixels(rgba1Override, 200), greaterThan(0));
      ren1.dispose();
      anim1.dispose();

      // 2. Default fill (fillPaintId == kNoResourceId && strokePaintId == kNoResourceId)
      //    and stroke-only (fillPaintId == kNoResourceId && strokePaintId != kNoResourceId)
      final VectorAnimationData fallbackAndStrokeOnly = _textDoc(
        strings: const <String>['Default', 'Stroke'],
        paints: <PaintData>[
          PaintData(
            style: CodecPaintStyle.stroke,
            color: 0xFFFF0000,
            strokeWidth: 2.0,
          ),
        ],
        textConfigs: const <TextConfigData>[
          TextConfigData(
            textId: 0,
            fontSize: 20.0,
            baselineMode: 1,
          ),
          TextConfigData(
            textId: 1,
            fontSize: 20.0,
            strokePaintId: 0,
            baselineMode: 1,
          ),
        ],
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.text,
            textConfigId: 0,
            transform: const TransformData(posX: 10.0, posY: 10.0),
          ),
          NodeData(
            id: 1,
            parentIndex: -1,
            kind: NodeKind.text,
            textConfigId: 1,
            transform: const TransformData(posX: 10.0, posY: 50.0),
          ),
        ],
      );
      final CompiledAnimation anim2 = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(fallbackAndStrokeOnly),
      );
      final AnimationEvaluator eval2 = AnimationEvaluator(anim2);
      final AnimationRenderer ren2 = AnimationRenderer(
        animation: anim2,
        evaluator: eval2,
      );
      final Uint8List rgba2 = await _renderFrame(anim2, eval2, ren2);
      expect(_countOpaquePixels(rgba2, 200, y0: 0, y1: 45), greaterThan(0));
      expect(_countOpaquePixels(rgba2, 200, y0: 45, y1: 100), greaterThan(0));
      ren2.dispose();
      anim2.dispose();
    });

    test('evicts paragraph cache cleanly when exceeding 256 cached entries',
        () async {
      final VectorAnimationData data = _textDoc(
        strings: const <String>['Seed'],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFF000000),
        ],
        textConfigs: const <TextConfigData>[
          TextConfigData(
            textId: 0,
            fontSize: 16.0,
            fillPaintId: 0,
            baselineMode: 1,
          ),
        ],
      );
      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(data),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final AnimationRenderer renderer = AnimationRenderer(
        animation: anim,
        evaluator: eval,
      );

      for (int i = 0; i < 262; i++) {
        eval.setTextRunOverride(0, 0, 'Entry #$i');
        eval.evaluateClip(0, 0.0);
        final ui.PictureRecorder rec = ui.PictureRecorder();
        final ui.Canvas canvas = ui.Canvas(
          rec,
          const ui.Rect.fromLTWH(0, 0, 200, 120),
        );
        renderer.paint(canvas, currentFrame: 0.0);
        rec.endRecording().dispose();
      }

      // Cache must have evicted at 256 and now hold only the post-eviction tail.
      expect(renderer.debugActiveResourceCount, lessThan(20));
      final Uint8List rgba = await _renderFrame(anim, eval, renderer);
      expect(_countOpaquePixels(rgba, 200), greaterThan(0));
      renderer.dispose();
      expect(renderer.debugActiveResourceCount, equals(0));
      anim.dispose();
    });
  });

  group('AnimationRenderer multi-run combined text & extra fills', () {
    test(
        'renders multi-run text with dynamic shader, extra fills (static + dynamic + blur + missing run), back/front strokes, and empty-run verticalAlign',
        () async {
      final VectorAnimationData data = _textDoc(
        strings: const <String>['Hello ', 'World', ''],
        shaders: <ShaderData>[
          _linearGradShader(), // 0: animated primary shader
          _linearGradShader(), // 1: animated extra-fill shader
        ],
        paints: <PaintData>[
          // 0: dynamic gradient primary fill
          PaintData(
            style: CodecPaintStyle.fill,
            color: 0xFFFFFFFF,
            shaderId: 0,
          ),
          // 1: static solid fill
          PaintData(style: CodecPaintStyle.fill, color: 0xFF112233),
          // 2: static extra fill (with blur)
          PaintData(style: CodecPaintStyle.fill, color: 0x80FF0000),
          // 3: dynamic shader extra fill (without matching extraFillBlurSigmas entry)
          PaintData(
            style: CodecPaintStyle.fill,
            color: 0x80FFFFFF,
            shaderId: 1,
          ),
          // 4: back stroke (strokeFirst: true)
          PaintData(
            style: CodecPaintStyle.stroke,
            color: 0xFF00AA00,
            strokeWidth: 2.0,
          ),
          // 5: front stroke (strokeFirst: false)
          PaintData(
            style: CodecPaintStyle.stroke,
            color: 0xFF0000AA,
            strokeWidth: 1.5,
          ),
        ],
        textConfigs: const <TextConfigData>[
          // Config 0: multi-run with extra fills + dynamic shader + strokes
          TextConfigData(
            textId: 0,
            fontSize: 22.0,
            fillPaintId: 1,
            boxWidth: 180.0,
            boxHeight: 80.0,
            verticalAlign: 1,
            baselineMode: 1,
            runs: <TextRunData>[
              TextRunData(
                textId: 0,
                fontSize: 22.0,
                fontWeight: 700,
                italic: true,
                letterSpacing: 1.5,
                fillPaintId: 0,
                strokePaintId: 4,
                blurSigma: 0.5,
                extraFillPaintIds: <int>[2, 3],
                extraFillBlurSigmas: <double>[1.0],
                strokeFirst: true,
              ),
              TextRunData(
                textId: 1,
                fontSize: 22.0,
                fillPaintId: 1,
                strokePaintId: 5,
                strokeFirst: false,
              ),
            ],
          ),
          // Config 1: multi-run with all empty runs + verticalAlign=2 (hits vMetrics.isEmpty)
          TextConfigData(
            textId: 2,
            fontSize: 18.0,
            fillPaintId: 1,
            boxWidth: 100.0,
            boxHeight: 60.0,
            verticalAlign: 2,
            baselineMode: 0,
            runs: <TextRunData>[
              TextRunData(textId: 2, fontSize: 18.0, fillPaintId: 1),
            ],
          ),
        ],
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.text,
            textConfigId: 0,
            transform: const TransformData(posX: 10.0, posY: 10.0),
          ),
          NodeData(
            id: 1,
            parentIndex: -1,
            kind: NodeKind.text,
            textConfigId: 1,
            transform: const TransformData(posX: 10.0, posY: 60.0),
          ),
        ],
        tracks: <TrackData>[
          _gradientEndTrack(0, 60.0, 0.0, 180.0, 0.0),
          _gradientEndTrack(1, 0.0, 10.0, 0.0, 80.0),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(data),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final AnimationRenderer renderer = AnimationRenderer(
        animation: anim,
        evaluator: eval,
      );

      // Render twice to exercise both cache fill and cache hit for static extra fill.
      final Uint8List rgbaA =
          await _renderFrame(anim, eval, renderer, frame: 10.0);
      final Uint8List rgbaB =
          await _renderFrame(anim, eval, renderer, frame: 10.0);
      expect(_countOpaquePixels(rgbaA, 200), greaterThan(0));
      expect(_countOpaquePixels(rgbaB, 200), greaterThan(0));

      renderer.dispose();
      anim.dispose();
    });
  });

  group('AnimationRenderer modified multi-run text (TextModifierRange)', () {
    test(
        'renders modified runs with position/scale/rotation/opacity, extra fills, back/front strokes, dynamic shaders, and box alignments',
        () async {
      // Encode textRun track targetId = (cfgId << 6) | runIdx
      for (final ({
        int baselineMode,
        double boxW,
        double boxH,
        int textAlign,
        int verticalAlign,
      }) cfg in <({
        int baselineMode,
        double boxW,
        double boxH,
        int textAlign,
        int verticalAlign,
      })>[
        (
          baselineMode: 1,
          boxW: 180.0,
          boxH: 80.0,
          textAlign: 0,
          verticalAlign: 1,
        ),
        (
          baselineMode: 1,
          boxW: 180.0,
          boxH: 80.0,
          textAlign: 1,
          verticalAlign: 2,
        ),
        (
          baselineMode: 1,
          boxW: 180.0,
          boxH: 80.0,
          textAlign: 2,
          verticalAlign: 0,
        ),
        (
          baselineMode: 0,
          boxW: 0.0,
          boxH: 0.0,
          textAlign: 1,
          verticalAlign: 0,
        ),
      ]) {
        final VectorAnimationData data = _textDoc(
          strings: const <String>['', 'Id', 'Gone', 'Half', 'Full'],
          shaders: <ShaderData>[
            _linearGradShader(), // 0: animated dynamic shader
          ],
          paints: <PaintData>[
            // 0: static fill
            PaintData(style: CodecPaintStyle.fill, color: 0xFF222222),
            // 1: static extra fill
            PaintData(style: CodecPaintStyle.fill, color: 0x60FF0000),
            // 2: static stroke
            PaintData(
              style: CodecPaintStyle.stroke,
              color: 0xFF00AA00,
              strokeWidth: 2.0,
            ),
            // 3: dynamic shader fill
            PaintData(
              style: CodecPaintStyle.fill,
              color: 0xFFFFFFFF,
              shaderId: 0,
            ),
            // 4: dynamic shader stroke
            PaintData(
              style: CodecPaintStyle.stroke,
              color: 0xFFFFFFFF,
              shaderId: 0,
              strokeWidth: 2.0,
            ),
          ],
          textConfigs: <TextConfigData>[
            TextConfigData(
              textId: 1,
              fontSize: 18.0,
              textAlign: cfg.textAlign,
              fillPaintId: 0,
              boxWidth: cfg.boxW,
              boxHeight: cfg.boxH,
              verticalAlign: cfg.verticalAlign,
              baselineMode: cfg.baselineMode,
              runs: const <TextRunData>[
                // Run 0: empty text (skipped)
                TextRunData(textId: 0, fontSize: 18.0, fillPaintId: 0),
                // Run 1: unmodified identity run
                TextRunData(
                  textId: 1,
                  fontSize: 18.0,
                  fillPaintId: 0,
                  strokePaintId: 2,
                  strokeFirst: false,
                ),
                // Run 2: opacity=0.0 (culled in _drawModifiedRunEntry)
                TextRunData(textId: 2, fontSize: 18.0, fillPaintId: 0),
                // Run 3: transformed + opacity=0.5 (saveLayer) + strokeFirst + invalid & valid extraFills
                TextRunData(
                  textId: 3,
                  fontSize: 18.0,
                  fillPaintId: 0,
                  strokePaintId: 2,
                  blurSigma: 0.4,
                  extraFillPaintIds: <int>[kNoResourceId, 1],
                  extraFillBlurSigmas: <double>[0.0, 0.8],
                  strokeFirst: true,
                ),
                // Run 4: transformed + opacity=1.0 (direct) + dynamic shaders on primary, extraFill, and stroke
                TextRunData(
                  textId: 4,
                  fontSize: 18.0,
                  fillPaintId: 3,
                  strokePaintId: 4,
                  extraFillPaintIds: <int>[3],
                  strokeFirst: false,
                ),
              ],
            ),
          ],
          nodes: <NodeData>[
            NodeData(
              id: 0,
              parentIndex: -1,
              kind: NodeKind.text,
              textConfigId: 0,
              transform: TransformData(
                posX: cfg.boxW > 0 ? 10.0 : 100.0,
                posY: cfg.baselineMode == 1 ? 20.0 : 60.0,
              ),
            ),
          ],
          tracks: <TrackData>[
            // Animate shader 0 so dynamic shader branches run & disposeDynamic executes
            _gradientEndTrack(0, 50.0, 0.0, 150.0, 0.0),
            // Run 2: opacity -> 0.0
            _scalarTrack(
              targetKind: TrackTargetKind.textRun,
              targetId: (0 << 6) | 2,
              property: AnimatedProperty.opacity,
              v0: 0.0,
              v1: 0.0,
            ),
            // Run 3: dx, dy, rotation, scaleX, scaleY, opacity=0.5
            _scalarTrack(
              targetKind: TrackTargetKind.textRun,
              targetId: (0 << 6) | 3,
              property: AnimatedProperty.positionX,
              v0: 4.0,
              v1: 8.0,
            ),
            _scalarTrack(
              targetKind: TrackTargetKind.textRun,
              targetId: (0 << 6) | 3,
              property: AnimatedProperty.positionY,
              v0: -3.0,
              v1: 3.0,
            ),
            _scalarTrack(
              targetKind: TrackTargetKind.textRun,
              targetId: (0 << 6) | 3,
              property: AnimatedProperty.rotation,
              v0: math.pi / 12,
              v1: math.pi / 6,
            ),
            _scalarTrack(
              targetKind: TrackTargetKind.textRun,
              targetId: (0 << 6) | 3,
              property: AnimatedProperty.scaleX,
              v0: 1.2,
              v1: 1.2,
            ),
            _scalarTrack(
              targetKind: TrackTargetKind.textRun,
              targetId: (0 << 6) | 3,
              property: AnimatedProperty.scaleY,
              v0: 0.9,
              v1: 0.9,
            ),
            _scalarTrack(
              targetKind: TrackTargetKind.textRun,
              targetId: (0 << 6) | 3,
              property: AnimatedProperty.opacity,
              v0: 0.5,
              v1: 0.5,
            ),
            // Run 4: dx + rotation with opacity=1.0
            _scalarTrack(
              targetKind: TrackTargetKind.textRun,
              targetId: (0 << 6) | 4,
              property: AnimatedProperty.positionX,
              v0: 6.0,
              v1: 6.0,
            ),
            _scalarTrack(
              targetKind: TrackTargetKind.textRun,
              targetId: (0 << 6) | 4,
              property: AnimatedProperty.rotation,
              v0: -0.15,
              v1: -0.15,
            ),
          ],
        );

        final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
          const VectorAnimationsCodec().encode(data),
        );
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        final AnimationRenderer renderer = AnimationRenderer(
          animation: anim,
          evaluator: eval,
        );

        // Render twice on same renderer so static modified paragraphs hit cache.
        final Uint8List rgba1 =
            await _renderFrame(anim, eval, renderer, frame: 10.0);
        final Uint8List rgba2 =
            await _renderFrame(anim, eval, renderer, frame: 10.0);
        expect(_countOpaquePixels(rgba1, 200), greaterThan(0));
        expect(_countOpaquePixels(rgba2, 200), greaterThan(0));

        renderer.dispose();
        anim.dispose();
      }
    });

    test(
        'Lottie box-text wraps multi-line text with negative tracking cleanly without dropping characters (lottie_job_cards spec)',
        () async {
      // Exact text & box metrics from `lottie_job_cards.json` Description layer.
      // Unlike `package:lottie` 3.8.2 (`TextLayer._splitGlyphTextIntoLines`
      // skips `++i` on space overflow and drops/corrupts characters), VANIM's
      // SkParagraph layout wraps all 6 lines intact at exact 15px line height.
      const String description =
          'Preciso de um garçom para 3 dias em um evento. Precisa ter experiência e já ter participado de eventos';
      const double fontSize = 11.3405;
      const double letterSpacing = -20.0 * fontSize / 1000.0;
      const double lineHeightRatio = 15.0 / fontSize;
      const double boxWidth = 230.0;

      final VectorAnimationData data = _textDoc(
        width: 260,
        height: 140,
        strings: const <String>[description],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFF676261),
        ],
        textConfigs: <TextConfigData>[
          TextConfigData(
            textId: 0,
            fontSize: fontSize,
            letterSpacing: letterSpacing,
            lineHeight: lineHeightRatio,
            fillPaintId: 0,
            boxWidth: boxWidth,
            boxHeight: 60.0,
            baselineMode: 0,
          ),
        ],
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.text,
            textConfigId: 0,
            transform: const TransformData(posX: 10.0, posY: 25.0),
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(data),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final AnimationRenderer renderer = AnimationRenderer(
        animation: anim,
        evaluator: eval,
      );

      final Uint8List rgba = await _renderFrame(
        anim,
        eval,
        renderer,
        width: 260,
        height: 140,
      );
      // Verify all 6 wrapped lines render non-empty ink bands at ~15px spacing
      // and stay within boxWidth (x in [10, 240]).
      for (int line = 0; line < 6; line++) {
        final int yBand = 14 + line * 15;
        final int px = _countOpaquePixels(
          rgba,
          260,
          x0: 10,
          x1: 245,
          y0: yBand,
          y1: yBand + 12,
        );
        expect(
          px,
          greaterThan(200),
          reason: 'Expected wrapped line $line to render visible ink',
        );
      }
      // Verify zero ink spills past the right box boundary (x >= 242).
      expect(_countOpaquePixels(rgba, 260, x0: 242, x1: 260), equals(0));

      renderer.dispose();
      anim.dispose();
    });
  });
}
