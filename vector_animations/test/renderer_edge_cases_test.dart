// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

Future<Uint8List> _renderToRgba(
  CompiledAnimation anim,
  AnimationEvaluator eval, {
  int width = 100,
  int height = 100,
  double frame = 0.0,
  bool enableStaticSubtreeCaching = true,
  Map<String, ui.Image>? imageOverrides,
  Set<String>? hiddenNodeNames,
  void Function(ui.Canvas canvas)? preTransform,
}) async {
  eval.evaluateClip(0, frame);
  final AnimationRenderer renderer = AnimationRenderer(
    animation: anim,
    evaluator: eval,
    enableStaticSubtreeCaching: enableStaticSubtreeCaching,
  );
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(
    rec,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  preTransform?.call(canvas);
  renderer.paint(
    canvas,
    currentFrame: frame,
    imageOverrides: imageOverrides,
    hiddenNodeNames: hiddenNodeNames,
  );
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(width, height);
  pic.dispose();
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  renderer.dispose();
  return bd!.buffer.asUint8List();
}

(int r, int g, int b, int a) _px(Uint8List rgba, int width, int x, int y) {
  final int i = (y * width + x) * 4;
  return (rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3]);
}

Future<ui.Image> _solidImage(int w, int h, int r, int g, int b, int a) async {
  final Uint8List pixels = Uint8List(w * h * 4);
  for (int i = 0; i < w * h; i++) {
    pixels[i * 4] = r;
    pixels[i * 4 + 1] = g;
    pixels[i * 4 + 2] = b;
    pixels[i * 4 + 3] = a;
  }
  final ui.ImmutableBuffer buf = await ui.ImmutableBuffer.fromUint8List(pixels);
  final ui.ImageDescriptor desc = ui.ImageDescriptor.raw(
    buf,
    width: w,
    height: h,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final ui.Codec codec = await desc.instantiateCodec();
  final ui.FrameInfo fi = await codec.getNextFrame();
  codec.dispose();
  desc.dispose();
  buf.dispose();
  return fi.image;
}

VectorAnimationData _doc({
  double width = 100,
  double height = 100,
  double outPoint = 30,
  List<String> strings = const <String>[],
  List<GeometryData> geometries = const <GeometryData>[],
  List<PaintData> paints = const <PaintData>[],
  List<ShaderData> shaders = const <ShaderData>[],
  List<EffectData> effects = const <EffectData>[],
  List<TextConfigData> textConfigs = const <TextConfigData>[],
  List<CompositionData>? compositions,
  List<NodeData>? nodes,
  List<AnimationClipData>? animations,
}) {
  return VectorAnimationData(
    width: width,
    height: height,
    fps: 30,
    inPoint: 0,
    outPoint: outPoint,
    flags: CodecFlags.none,
    strings: strings,
    images: const <ImageAssetData>[],
    geometries: geometries,
    shaders: shaders,
    paints: paints,
    textConfigs: textConfigs,
    effects: effects,
    compositions: compositions ??
        <CompositionData>[
          CompositionData(
            nameId: kNoResourceId,
            width: width,
            height: height,
            nodes: nodes ?? const <NodeData>[],
          ),
        ],
    animations: animations ??
        <AnimationClipData>[
          AnimationClipData(
            nameId: kNoResourceId,
            fps: 30,
            inPoint: 0,
            outPoint: outPoint,
            loopMode: AnimationLoopMode.loop,
            tracks: const <TrackData>[],
          ),
        ],
    stateMachines: const <StateMachineData>[],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('T3.1 — AnimationRenderer edge cases', () {
    test(
        'horizontal and vertical stroked lines render inside saveLayer and alpha mattes',
        () async {
      final VectorAnimationData data = _doc(
        geometries: <GeometryData>[
          // 0: horizontal line y=30, x=10..90 (zero height!)
          GeometryData(
            kind: GeometryKind.staticPath,
            verbs: Uint8List.fromList(<int>[PathVerb.moveTo, PathVerb.lineTo]),
            coordinates: Float32List.fromList(<double>[10, 30, 90, 30]),
          ),
          // 1: vertical line x=50, y=10..90 (zero width!)
          GeometryData(
            kind: GeometryKind.staticPath,
            verbs: Uint8List.fromList(<int>[PathVerb.moveTo, PathVerb.lineTo]),
            coordinates: Float32List.fromList(<double>[50, 10, 50, 90]),
          ),
          // 2: matte rect covering whole canvas
          GeometryData.rect(x: 0, y: 0, width: 100, height: 100),
        ],
        paints: <PaintData>[
          PaintData(
            style: CodecPaintStyle.stroke,
            color: 0xFFFF0000,
            strokeWidth: 6.0,
          ),
          PaintData(
            style: CodecPaintStyle.fill,
            color: 0x80FFFFFF, // semi-transparent matte to force saveLayer path
          ),
        ],
        nodes: <NodeData>[
          // Group with opacity 0.8 and 2 children -> forces saveLayer + _estimateNodeLocalBounds
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.group,
            opacity: 0.8,
            matteMode: MatteMode.alpha,
            matteSourceNodeIndex: 3,
          ),
          NodeData(
            id: 1,
            parentIndex: 0,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
          NodeData(
            id: 2,
            parentIndex: 0,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[1]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
          NodeData(
            id: 3,
            parentIndex: -1,
            kind: NodeKind.shape,
            isMatteSource: true,
            geometryIds: Uint16List.fromList(<int>[2]),
            paintIds: Uint16List.fromList(<int>[1]),
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
          const VectorAnimationsCodec().encode(data));
      final Uint8List rgba =
          await _renderToRgba(anim, AnimationEvaluator(anim));
      anim.dispose();

      // Horizontal line at (25, 30) and vertical line at (50, 75) must be visible!
      final (int hr, _, _, int ha) = _px(rgba, 100, 25, 30);
      final (int vr, _, _, int va) = _px(rgba, 100, 50, 75);
      expect(ha, greaterThan(50));
      expect(hr, greaterThan(50));
      expect(va, greaterThan(50));
      expect(vr, greaterThan(50));
    });

    test('blurred multi-child opacity group does not clip its blur halo',
        () async {
      final VectorAnimationData data = _doc(
        geometries: <GeometryData>[
          GeometryData.rect(x: 35, y: 35, width: 30, height: 30),
        ],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
        ],
        effects: <EffectData>[
          EffectData(
            kind: EffectKind.gaussianBlur,
            params: Float32List.fromList(<double>[8.0, 8.0]),
          ),
        ],
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.group,
            opacity: 0.7,
            effectIds: Uint16List.fromList(<int>[0]),
          ),
          NodeData(
            id: 1,
            parentIndex: 0,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
          NodeData(
            id: 2,
            parentIndex: 0,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
          const VectorAnimationsCodec().encode(data));
      final Uint8List rgba =
          await _renderToRgba(anim, AnimationEvaluator(anim));
      anim.dispose();

      // Pixel 6px outside the 35..65 rect (at x=29, y=50) must have non-zero blur halo
      final (_, _, _, int haloA) = _px(rgba, 100, 29, 50);
      expect(haloA, greaterThan(5));
    });

    test('plain precomp forwards imageOverrides and hiddenNodeNames', () async {
      final VectorAnimationData data = _doc(
        strings: const <String>['main', 'sub', 'heroImg', 'hideMe'],
        geometries: <GeometryData>[
          GeometryData.rect(x: 50, y: 0, width: 50, height: 100),
        ],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
        ],
        compositions: <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 100,
            height: 100,
            nodes: <NodeData>[
              NodeData(
                id: 0,
                parentIndex: -1,
                kind: NodeKind.precomp,
                precompIndex: 1,
              ),
            ],
          ),
          CompositionData(
            nameId: 1,
            width: 100,
            height: 100,
            nodes: <NodeData>[
              NodeData(
                id: 0,
                parentIndex: -1,
                nameId: 2, // 'heroImg'
                kind: NodeKind.image,
                imageWidth: 50,
                imageHeight: 100,
              ),
              NodeData(
                id: 1,
                parentIndex: -1,
                nameId: 3, // 'hideMe'
                kind: NodeKind.shape,
                geometryIds: Uint16List.fromList(<int>[0]),
                paintIds: Uint16List.fromList(<int>[0]),
              ),
            ],
          ),
        ],
      );

      final ui.Image blueImg = await _solidImage(4, 4, 0, 0, 255, 255);
      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
          const VectorAnimationsCodec().encode(data));
      final Uint8List rgba = await _renderToRgba(
        anim,
        AnimationEvaluator(anim),
        imageOverrides: <String, ui.Image>{'heroImg': blueImg},
        hiddenNodeNames: const <String>{'hideMe'},
      );
      blueImg.dispose();
      anim.dispose();

      // Left half shows overridden blue image
      final (int lr, int lg, int lb, int la) = _px(rgba, 100, 25, 50);
      expect(la, equals(255));
      expect(lb, greaterThan(240));
      expect(lr, lessThan(10));
      expect(lg, lessThan(10));
      // Right half ('hideMe') must be completely hidden!
      final (_, _, _, int ra) = _px(rgba, 100, 75, 50);
      expect(ra, equals(0));
    });

    test(
        'repeater inside translucent node uses saveLayer instead of folding opacity per copy',
        () async {
      // Two overlapping repeater copies at same position with node.opacity=0.5:
      // Correct compositing: draw both opaque copies into layer, then composite layer at 0.5 -> alpha ~128.
      // Buggy folding: draw each copy at 0.5 directly -> 0.5 + 0.5*(1-0.5) = 0.75 -> alpha ~191!
      final VectorAnimationData data = _doc(
        geometries: <GeometryData>[
          GeometryData.rect(x: 20, y: 20, width: 60, height: 60),
        ],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
        ],
        effects: <EffectData>[
          EffectData(
            kind: EffectKind.repeater,
            // copies=2, offset=0, ax=0, ay=0, px=0, py=0, sx=1, sy=1, rot=0, startOp=1, endOp=1
            params: Float32List.fromList(
              <double>[2, 0, 0, 0, 0, 0, 1, 1, 0, 1, 1],
            ),
          ),
        ],
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.shape,
            opacity: 0.5,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
            effectIds: Uint16List.fromList(<int>[0]),
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
          const VectorAnimationsCodec().encode(data));
      final Uint8List rgba =
          await _renderToRgba(anim, AnimationEvaluator(anim));
      anim.dispose();

      final (_, _, _, int a) = _px(rgba, 100, 50, 50);
      expect(a, inInclusiveRange(120, 136));
    });

    test(
        'mixed PathFillRule (nonZero + evenOdd) preserves each geometry winding rule',
        () async {
      // Two concentric clockwise squares in geometry 0 (nonZero -> solid center!)
      // and two concentric clockwise squares in geometry 1 (evenOdd -> hollow center!)
      GeometryData concentric(double ox, PathFillRule rule) {
        return GeometryData(
          kind: GeometryKind.staticPath,
          fillRule: rule,
          verbs: Uint8List.fromList(<int>[
            PathVerb.moveTo,
            PathVerb.lineTo,
            PathVerb.lineTo,
            PathVerb.lineTo,
            PathVerb.close,
            PathVerb.moveTo,
            PathVerb.lineTo,
            PathVerb.lineTo,
            PathVerb.lineTo,
            PathVerb.close,
          ]),
          coordinates: Float32List.fromList(<double>[
            ox,
            10,
            ox + 40,
            10,
            ox + 40,
            50,
            ox,
            50,
            ox + 10,
            20,
            ox + 30,
            20,
            ox + 30,
            40,
            ox + 10,
            40,
          ]),
        );
      }

      final VectorAnimationData data = _doc(
        geometries: <GeometryData>[
          concentric(5, PathFillRule.nonZero),
          concentric(55, PathFillRule.evenOdd),
        ],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFF00FF00),
        ],
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0, 1]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
          const VectorAnimationsCodec().encode(data));
      final Uint8List rgba =
          await _renderToRgba(anim, AnimationEvaluator(anim));
      anim.dispose();

      // Center of left nonZero concentric square (25, 30) must be FILLED
      expect(_px(rgba, 100, 25, 30).$4, equals(255));
      // Center of right evenOdd concentric square (75, 30) must be HOLLOW
      expect(_px(rgba, 100, 75, 30).$4, equals(0));
      // Outer ring of right evenOdd square (60, 30) must be FILLED
      expect(_px(rgba, 100, 60, 30).$4, equals(255));
    });

    test(
        'static subtree cache guards mid-clip descendant cutoffs and matches uncached rendering',
        () async {
      final VectorAnimationData data = _doc(
        outPoint: 30,
        geometries: <GeometryData>[
          GeometryData.rect(x: 10, y: 10, width: 30, height: 30),
          GeometryData.rect(x: 50, y: 10, width: 30, height: 30),
        ],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
        ],
        nodes: <NodeData>[
          // Parent mistakenly tagged isStaticSubtree even though child 2 cuts off at frame 15
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.group,
            isStaticSubtree: true,
          ),
          NodeData(
            id: 1,
            parentIndex: 0,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
          NodeData(
            id: 2,
            parentIndex: 0,
            kind: NodeKind.shape,
            inFrame: 0,
            outFrame: 15,
            geometryIds: Uint16List.fromList(<int>[1]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
        ],
      );

      final Uint8List encoded = const VectorAnimationsCodec().encode(data);
      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(encoded);
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final AnimationRenderer cachedRenderer = AnimationRenderer(
        animation: anim,
        evaluator: eval,
        enableStaticSubtreeCaching: true,
      );

      // Paint frame 5 (child 2 visible), then frame 20 (child 2 MUST disappear!)
      eval.evaluateClip(0, 5.0);
      final ui.PictureRecorder r1 = ui.PictureRecorder();
      cachedRenderer.paint(ui.Canvas(r1), currentFrame: 5.0);
      r1.endRecording().dispose();

      eval.evaluateClip(0, 20.0);
      final ui.PictureRecorder r2 = ui.PictureRecorder();
      cachedRenderer.paint(ui.Canvas(r2), currentFrame: 20.0);
      final ui.Picture p2 = r2.endRecording();
      final ui.Image img2 = await p2.toImage(100, 100);
      p2.dispose();
      final Uint8List rgba2 =
          (await img2.toByteData(format: ui.ImageByteFormat.rawRgba))!
              .buffer
              .asUint8List();
      img2.dispose();
      cachedRenderer.dispose();
      anim.dispose();

      expect(_px(rgba2, 100, 25, 25).$4, equals(255));
      expect(_px(rgba2, 100, 65, 25).$4, equals(0));
    });

    test('translucent MaskData.opacity < 1.0 modulates alpha accurately',
        () async {
      final VectorAnimationData data = _doc(
        geometries: <GeometryData>[
          GeometryData.rect(x: 0, y: 0, width: 100, height: 100),
          GeometryData.rect(x: 20, y: 20, width: 60, height: 60),
        ],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
        ],
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
            masks: <MaskData>[
              const MaskData(
                geometryId: 1,
                mode: MaskMode.add,
                opacity: 0.5,
              ),
            ],
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
          const VectorAnimationsCodec().encode(data));
      final Uint8List rgba =
          await _renderToRgba(anim, AnimationEvaluator(anim));
      anim.dispose();

      // Inside mask (50, 50): alpha ~128; outside mask (5, 5): alpha 0
      expect(_px(rgba, 100, 50, 50).$4, inInclusiveRange(120, 136));
      expect(_px(rgba, 100, 5, 5).$4, equals(0));
    });

    test(
        'radial gradient preserves base.radius when only gradientStops are animated',
        () async {
      final VectorAnimationData data = _doc(
        geometries: <GeometryData>[
          GeometryData.rect(x: 0, y: 0, width: 100, height: 100),
        ],
        shaders: <ShaderData>[
          ShaderData(
            kind: ShaderKind.radialGradient,
            startX: 50,
            startY: 50,
            // endX/endY omitted (0,0), radius explicitly 50.0!
            endX: 0,
            endY: 0,
            radius: 50.0,
            colors: Uint32List.fromList(<int>[0xFFFF0000, 0xFF0000FF]),
            stops: Float32List.fromList(<double>[0.0, 1.0]),
          ),
        ],
        paints: <PaintData>[
          PaintData(
              style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
        ],
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
        ],
        animations: <AnimationClipData>[
          AnimationClipData(
            nameId: kNoResourceId,
            fps: 30,
            inPoint: 0,
            outPoint: 30,
            loopMode: AnimationLoopMode.loop,
            tracks: <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.shader,
                targetId: 0,
                property: AnimatedProperty.gradientStops,
                valueType: KeyframeValueType.floatList,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: Float32List.fromList(<double>[
                      0.0, 0.0, 1.0, 0.0, 1.0, // green center
                      1.0, 0.0, 0.0, 1.0, 1.0, // blue edge
                    ]),
                  ),
                  KeyframeData(
                    frame: 30,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: Float32List.fromList(<double>[
                      0.0,
                      1.0,
                      0.0,
                      0.0,
                      1.0,
                      1.0,
                      0.0,
                      0.0,
                      1.0,
                      1.0,
                    ]),
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
          const VectorAnimationsCodec().encode(data));
      final Uint8List rgba =
          await _renderToRgba(anim, AnimationEvaluator(anim), frame: 0.0);
      anim.dispose();

      // At center (50,50): green; at halfway (75,50): blend of green & blue (NOT clamped to edge color!)
      final (int cr, int cg, int cb, _) = _px(rgba, 100, 50, 50);
      final (_, int mg, int mb, _) = _px(rgba, 100, 75, 50);
      expect(cg, greaterThan(230));
      expect(cr, lessThan(20));
      expect(cb, lessThan(20));
      expect(mg, inInclusiveRange(80, 180));
      expect(mb, inInclusiveRange(80, 180));
    });

    test(
        'text renders baselineMode==1 multi-line leadOffset and multi-run strokePaintId',
        () async {
      final VectorAnimationData data = _doc(
        width: 200,
        height: 120,
        strings: const <String>['Line1\nLine2', 'Hi', 'There'],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFF000000),
          PaintData(
            style: CodecPaintStyle.stroke,
            color: 0xFFFF0000,
            strokeWidth: 4.0,
            strokeCap: CodecStrokeCap.round,
            strokeJoin: CodecStrokeJoin.round,
          ),
          PaintData(style: CodecPaintStyle.fill, color: 0x00000000),
        ],
        textConfigs: <TextConfigData>[
          // 0: single-run baselineMode==1 multi-line
          const TextConfigData(
            textId: 0,
            fontSize: 20,
            fillPaintId: 0,
            baselineMode: 1,
            lineHeight: 1.5,
          ),
          // 1: multi-run with transparent fill & red strokePaintId on run 0
          TextConfigData(
            textId: kNoResourceId,
            fontSize: 28,
            fillPaintId: 2,
            baselineMode: 1,
            runs: <TextRunData>[
              const TextRunData(
                textId: 1,
                fontSize: 28,
                fillPaintId: 2,
                strokePaintId: 1,
              ),
              const TextRunData(
                textId: 2,
                fontSize: 28,
                fillPaintId: 0,
              ),
            ],
          ),
        ],
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.text,
            transform: const TransformData(posX: 10, posY: 10),
            textConfigId: 0,
          ),
          NodeData(
            id: 1,
            parentIndex: -1,
            kind: NodeKind.text,
            transform: const TransformData(posX: 10, posY: 75),
            textConfigId: 1,
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
          const VectorAnimationsCodec().encode(data));
      final Uint8List rgba = await _renderToRgba(
        anim,
        AnimationEvaluator(anim),
        width: 200,
        height: 120,
      );
      anim.dispose();

      // Check that multi-run strokePaintId produced red pixels in the y=70..115 band
      int redStrokePixels = 0;
      for (int y = 70; y < 115; y++) {
        for (int x = 5; x < 100; x++) {
          final (int r, int g, int b, int a) = _px(rgba, 200, x, y);
          if (a > 50 && r > 150 && g < 50 && b < 50) {
            redStrokePixels++;
          }
        }
      }
      expect(redStrokePixels, greaterThan(10));
    });

    test('customShaderResolver hook resolves ShaderKind.customGlsl', () async {
      final VectorAnimationData data = _doc(
        strings: const <String>['custom_rainbow'],
        geometries: <GeometryData>[
          GeometryData.rect(x: 0, y: 0, width: 100, height: 100),
        ],
        shaders: <ShaderData>[
          const ShaderData(
            kind: ShaderKind.customGlsl,
            customShaderNameId: 0,
          ),
        ],
        paints: <PaintData>[
          PaintData(
              style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
        ],
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
        ],
      );

      String? resolvedAssetName;
      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(data),
        customShaderResolver: (ShaderData s, VectorAnimationData d) {
          resolvedAssetName = d.stringAt(s.customShaderNameId);
          return ui.Gradient.linear(
            ui.Offset.zero,
            const ui.Offset(100, 0),
            const <ui.Color>[ui.Color(0xFF00FF00), ui.Color(0xFF00FF00)],
          );
        },
      );
      final Uint8List rgba =
          await _renderToRgba(anim, AnimationEvaluator(anim));
      anim.dispose();

      expect(resolvedAssetName, equals('custom_rainbow'));
      final (int r, int g, int b, int a) = _px(rgba, 100, 50, 50);
      expect(a, equals(255));
      expect(g, greaterThanOrEqualTo(252));
      expect(r, lessThanOrEqualTo(3));
      expect(b, lessThanOrEqualTo(3));
    });

    test(
      'small Bezier paths with advanced BlendMode + gaussianBlur (node, paint, and live inner feather) render visibly under Impeller',
      () async {
        // Construct a 4-cubic circle Bezier path (matching Rive Ellipse lowered
        // to staticPath, radius 16px, scaled down to ~7.5px on screen — well
        // inside Impeller's small-entity threshold where direct drawPath with
        // advanced BlendMode + MaskFilter.blur silently drops the draw call).
        const double rad = 16.0;
        const double k = rad * 0.5522847498;
        final GeometryData bezierCircle = GeometryData(
          kind: GeometryKind.staticPath,
          fillRule: PathFillRule.nonZero,
          verbs: Uint8List.fromList(<int>[
            PathVerb.moveTo,
            PathVerb.cubicTo,
            PathVerb.cubicTo,
            PathVerb.cubicTo,
            PathVerb.cubicTo,
            PathVerb.close,
          ]),
          coordinates: Float32List.fromList(<double>[
            0.0,
            -rad,
            k,
            -rad,
            rad,
            -k,
            rad,
            0.0,
            rad,
            k,
            k,
            rad,
            0.0,
            rad,
            -k,
            rad,
            -rad,
            k,
            -rad,
            0.0,
            -rad,
            -k,
            -k,
            -rad,
            0.0,
            -rad,
          ]),
        );

        final VectorAnimationData data = _doc(
          width: 200,
          height: 200,
          geometries: <GeometryData>[
            GeometryData.rect(x: 0, y: 0, width: 200, height: 200),
            bezierCircle,
          ],
          paints: <PaintData>[
            // 0: Mid-green backdrop (0xFF408050 -> RGB 64, 128, 80)
            PaintData(style: CodecPaintStyle.fill, color: 0xFF408050),
            // 1: Bright warm highlight (srcOver paint; blend hoisted to node)
            PaintData(style: CodecPaintStyle.fill, color: 0xFFFFFEE0),
            // 2: Paint-level softLight highlight (legacy / Lottie paint blend)
            PaintData(
              style: CodecPaintStyle.fill,
              color: 0xFFFCFFB9,
              blendMode: CodecBlendMode.softLight,
            ),
            // 3: Live inner feather rim highlight (srcOver paint; node lighten)
            PaintData(style: CodecPaintStyle.fill, color: 0xFFFFF5AA),
          ],
          effects: <EffectData>[
            // 0: Small Gaussian blur (sigma = 2.5, like Sobo eye light spot)
            EffectData(
              kind: EffectKind.gaussianBlur,
              params: Float32List.fromList(<double>[2.5, 2.5]),
            ),
            // 1: Medium Gaussian blur (sigma = 6.0, like Sobo stick glow)
            EffectData(
              kind: EffectKind.gaussianBlur,
              params: Float32List.fromList(<double>[6.0, 6.0]),
            ),
            // 2: Live inner feather (intParams=[1], offset=(10, 10), sigma=4.0)
            EffectData(
              kind: EffectKind.gaussianBlur,
              params: Float32List.fromList(<double>[4.0, 4.0, 10.0, 10.0]),
              intParams: Uint32List.fromList(<int>[1]),
            ),
          ],
          nodes: <NodeData>[
            // 0: Backdrop
            NodeData(
              id: 0,
              parentIndex: -1,
              kind: NodeKind.shape,
              geometryIds: Uint16List.fromList(<int>[0]),
              paintIds: Uint16List.fromList(<int>[0]),
            ),
            // 1: Node-level lighten + gaussianBlur at (50, 50)
            NodeData(
              id: 1,
              parentIndex: -1,
              kind: NodeKind.shape,
              blendMode: CodecBlendMode.lighten,
              transform: const TransformData(posX: 50, posY: 50),
              geometryIds: Uint16List.fromList(<int>[1]),
              paintIds: Uint16List.fromList(<int>[1]),
              effectIds: Uint16List.fromList(<int>[0]),
            ),
            // 2: Node-level softLight + gaussianBlur at (150, 50)
            NodeData(
              id: 2,
              parentIndex: -1,
              kind: NodeKind.shape,
              blendMode: CodecBlendMode.softLight,
              transform: const TransformData(posX: 150, posY: 50),
              geometryIds: Uint16List.fromList(<int>[1]),
              paintIds: Uint16List.fromList(<int>[1]),
              effectIds: Uint16List.fromList(<int>[1]),
            ),
            // 3: Paint-level softLight + gaussianBlur at (50, 150)
            NodeData(
              id: 3,
              parentIndex: -1,
              kind: NodeKind.shape,
              transform: const TransformData(posX: 50, posY: 150),
              geometryIds: Uint16List.fromList(<int>[1]),
              paintIds: Uint16List.fromList(<int>[2]),
              effectIds: Uint16List.fromList(<int>[1]),
            ),
            // 4: Small live inner feather with lighten + offset at (150, 150)
            NodeData(
              id: 4,
              parentIndex: -1,
              kind: NodeKind.shape,
              blendMode: CodecBlendMode.lighten,
              transform: const TransformData(posX: 150, posY: 150),
              geometryIds: Uint16List.fromList(<int>[1]),
              paintIds: Uint16List.fromList(<int>[3]),
              effectIds: Uint16List.fromList(<int>[2]),
            ),
          ],
        );

        final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
          const VectorAnimationsCodec().encode(data),
        );
        // Render at 100x100 (0.5x scale, matching Sobo 1080 -> ~500 viewport)
        final Uint8List rgba = await _renderToRgba(
          anim,
          AnimationEvaluator(anim),
          width: 100,
          height: 100,
          preTransform: (ui.Canvas c) => c.scale(0.5, 0.5),
        );
        anim.dispose();

        // Backdrop sample at (50, 50) -> RGB (64, 128, 80)
        final (int bgR, int bgG, int bgB, _) = _px(rgba, 100, 50, 50);
        expect(bgR, closeTo(64, 2));
        expect(bgG, closeTo(128, 2));
        expect(bgB, closeTo(80, 2));

        // 1) Node-level lighten + sigma=2.5 at (25, 25) must be bright warm white!
        final (int r1, int g1, int b1, _) = _px(rgba, 100, 25, 25);
        expect(r1, greaterThan(220),
            reason: 'Node lighten+blur dropped under Impeller');
        expect(g1, greaterThan(220));
        expect(b1, greaterThan(190));

        // 2) Node-level softLight + sigma=6.0 at (75, 25) must noticeably brighten backdrop!
        final (int r2, int g2, int b2, _) = _px(rgba, 100, 75, 25);
        expect(r2, greaterThan(bgR + 25),
            reason: 'Node softLight+blur dropped under Impeller');
        expect(g2, greaterThan(bgG + 25));
        expect(b2, greaterThan(bgB + 15));

        // 3) Paint-level softLight + sigma=6.0 at (25, 75) must noticeably brighten backdrop!
        final (int r3, int g3, int b3, _) = _px(rgba, 100, 25, 75);
        expect(r3, greaterThan(bgR + 25),
            reason: 'Paint softLight+blur dropped under Impeller');
        expect(g3, greaterThan(bgG + 25));
        expect(b3, greaterThan(bgB + 15));

        // 4) Small live inner feather with lighten + offset=(10,10) at (75, 75):
        //    top-left quadrant (71, 71) inside the circle must be brightly lit!
        final (int r4, int g4, _, _) = _px(rgba, 100, 71, 71);
        expect(r4, greaterThan(bgR + 50),
            reason: 'Small live inner feather lighten dropped under Impeller');
        expect(g4, greaterThan(bgG + 40));
      },
    );

    test(
      'SVG text paint-order="stroke" paints stroke behind fill (single-run and multi-run <tspan>)',
      () async {
        const VectorAnimationCompiler compiler = VectorAnimationCompiler();

        Future<({int whitePixels, int cyanPixels})> renderAndCount(
          String svg,
        ) async {
          final Uint8List bytes =
              compiler.compileSvg(svg, goal: OptimizationGoal.balanced).bytes;
          final CompiledAnimation anim = CompiledAnimation.fromBytesSync(bytes);
          final Uint8List rgba = await _renderToRgba(
            anim,
            AnimationEvaluator(anim),
            width: 200,
            height: 120,
          );
          anim.dispose();
          int white = 0;
          int cyan = 0;
          for (int i = 0; i < rgba.length; i += 4) {
            final int r = rgba[i];
            final int g = rgba[i + 1];
            final int b = rgba[i + 2];
            if (r > 235 && g > 235 && b > 235) {
              white++;
            } else if (r < 110 && g > 140 && b > 190) {
              cyan++;
            }
          }
          return (whitePixels: white, cyanPixels: cyan);
        }

        // Single-run <text>: thick stroke completely covers interior when fill-first,
        // while stroke-first keeps the white glyph fill on top surrounded by cyan halo.
        const String singleFillFirst = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="120">
  <rect width="200" height="120" fill="#101420"/>
  <text x="100" y="80" text-anchor="middle" font-size="40" font-weight="700"
        fill="#FFFFFF" stroke="#45B4E2" stroke-width="44" paint-order="fill">AB</text>
</svg>
''';
        const String singleStrokeFirst = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="120">
  <rect width="200" height="120" fill="#101420"/>
  <text x="100" y="80" text-anchor="middle" font-size="40" font-weight="700"
        fill="#FFFFFF" stroke="#45B4E2" stroke-width="44" paint-order="stroke">AB</text>
</svg>
''';
        final singleFillCounts = await renderAndCount(singleFillFirst);
        final singleStrokeCounts = await renderAndCount(singleStrokeFirst);
        expect(singleFillCounts.cyanPixels, greaterThan(500));
        expect(singleFillCounts.whitePixels, equals(0),
            reason:
                'paint-order="fill" must draw thick stroke over white fill');
        expect(singleStrokeCounts.whitePixels, greaterThan(500),
            reason: 'paint-order="stroke" must preserve white fill on top');
        expect(singleStrokeCounts.cyanPixels, greaterThan(500),
            reason: 'paint-order="stroke" must still render outer cyan stroke');

        // Multi-run <tspan>: mixed runs where one run uses paint-order="fill"
        // and the second <tspan> overrides to paint-order="stroke".
        const String multiRunFillOnly = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="120">
  <rect width="200" height="120" fill="#101420"/>
  <text x="100" y="80" text-anchor="middle" font-size="40" font-weight="700"
        fill="#FFFFFF" stroke="#45B4E2" stroke-width="44" paint-order="fill">A<tspan paint-order="fill">B</tspan></text>
</svg>
''';
        const String multiRunMixed = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="120">
  <rect width="200" height="120" fill="#101420"/>
  <text x="100" y="80" text-anchor="middle" font-size="40" font-weight="700"
        fill="#FFFFFF" stroke="#45B4E2" stroke-width="44" paint-order="fill">A<tspan paint-order="stroke">B</tspan></text>
</svg>
''';
        final multiFillCounts = await renderAndCount(multiRunFillOnly);
        final multiMixedCounts = await renderAndCount(multiRunMixed);
        expect(multiFillCounts.whitePixels, equals(0));
        expect(multiMixedCounts.whitePixels, greaterThan(250),
            reason:
                '<tspan paint-order="stroke"> must paint fill above stroke');
        expect(multiMixedCounts.cyanPixels, greaterThan(500));
      },
    );
  });
}
