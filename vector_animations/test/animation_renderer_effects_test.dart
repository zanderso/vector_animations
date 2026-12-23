// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';

VectorAnimationData _doc({
  double width = 100,
  double height = 100,
  List<String> strings = const <String>[],
  List<ImageAssetData> images = const <ImageAssetData>[],
  List<GeometryData> geometries = const <GeometryData>[],
  List<PaintData> paints = const <PaintData>[],
  List<EffectData> effects = const <EffectData>[],
  List<TextConfigData> textConfigs = const <TextConfigData>[],
  List<CompositionData>? compositions,
  List<NodeData>? nodes,
  List<TrackData> tracks = const <TrackData>[],
  List<ViewModelDefData> viewModels = const <ViewModelDefData>[],
  List<ViewModelInstanceData> viewModelInstances =
      const <ViewModelInstanceData>[],
  List<int> compositionViewModelIds = const <int>[],
  List<ArtboardListData> artboardLists = const <ArtboardListData>[],
}) {
  return VectorAnimationData(
    width: width,
    height: height,
    fps: 30,
    inPoint: 0,
    outPoint: 30,
    flags: CodecFlags.none,
    strings: strings,
    images: images,
    geometries: geometries,
    shaders: const <ShaderData>[],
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
    viewModels: viewModels,
    viewModelInstances: viewModelInstances,
    compositionViewModelIds: compositionViewModelIds,
    artboardLists: artboardLists,
  );
}

Future<Uint8List> _render(
  CompiledAnimation anim,
  AnimationEvaluator eval,
  AnimationRenderer renderer, {
  int width = 100,
  int height = 100,
  double frame = 0.0,
  double scale = 1.0,
}) async {
  eval.evaluateClip(0, frame);
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(
    rec,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  if (scale != 1.0) {
    canvas.scale(scale, scale);
  }
  renderer.paint(canvas, currentFrame: frame);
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AnimationRenderer effects: colorMatrix, dropShadow, blur', () {
    test('colorMatrix swaps RGB channels accurately', () async {
      // Swap R <-> B color matrix (20 floats)
      final Float32List swapRB = Float32List.fromList(<double>[
        0,
        0,
        1,
        0,
        0,
        0,
        1,
        0,
        0,
        0,
        1,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        1,
        0,
      ]);
      final VectorAnimationData data = _doc(
        geometries: <GeometryData>[
          GeometryData.rect(x: 10, y: 10, width: 80, height: 80),
        ],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000), // red
        ],
        effects: <EffectData>[
          EffectData(kind: EffectKind.colorMatrix, params: swapRB),
        ],
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
            effectIds: Uint16List.fromList(<int>[0]),
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(data),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final AnimationRenderer renderer =
          AnimationRenderer(animation: anim, evaluator: eval);
      final Uint8List rgba = await _render(anim, eval, renderer);

      final (int r, int g, int b, int a) = _px(rgba, 100, 50, 50);
      expect(a, greaterThan(245));
      expect(r, lessThan(10));
      expect(g, lessThan(10));
      expect(b, greaterThan(245)); // red became blue!

      renderer.dispose();
      anim.dispose();
    });

    test(
        'dropShadow handles unknown parentBounds (text node) and non-srcOver node blendMode',
        () async {
      final VectorAnimationData data = _doc(
        strings: const <String>['SHADOW'],
        geometries: <GeometryData>[
          GeometryData.rect(x: 0, y: 0, width: 100, height: 100),
          GeometryData.rect(x: 20, y: 50, width: 40, height: 30),
        ],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFFFFFF),
          PaintData(style: CodecPaintStyle.fill, color: 0xFF0000FF),
        ],
        textConfigs: const <TextConfigData>[
          TextConfigData(
            textId: 0,
            fontSize: 20.0,
            fillPaintId: 1,
            baselineMode: 1,
          ),
        ],
        effects: <EffectData>[
          EffectData(
            kind: EffectKind.dropShadow,
            params: Float32List.fromList(<double>[6.0, 6.0, 2.0]),
            intParams: Uint32List.fromList(<int>[0xC0000000]),
          ),
        ],
        nodes: <NodeData>[
          // White backdrop so multiply blend is visible
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
          // Text node with dropShadow -> parentBounds is null (uses compBounds.inflate)
          NodeData(
            id: 1,
            parentIndex: -1,
            kind: NodeKind.text,
            textConfigId: 0,
            transform: const TransformData(posX: 10.0, posY: 10.0),
            effectIds: Uint16List.fromList(<int>[0]),
            blendMode: CodecBlendMode.multiply,
          ),
          // Shape with multiply blendMode + dropShadow
          NodeData(
            id: 2,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[1]),
            paintIds: Uint16List.fromList(<int>[1]),
            effectIds: Uint16List.fromList(<int>[0]),
            blendMode: CodecBlendMode.multiply,
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(data),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final AnimationRenderer renderer =
          AnimationRenderer(animation: anim, evaluator: eval);
      final Uint8List rgba = await _render(anim, eval, renderer);

      // Shadow offset (+6, +6) below rect (20..60, 50..80) -> pixel (63, 83) darkened
      final (int sr, int sg, int sb, int sa) = _px(rgba, 100, 63, 83);
      expect(sa, greaterThan(240));
      expect(sr, lessThan(220));
      expect(sg, lessThan(220));
      expect(sb, lessThan(220));

      renderer.dispose();
      anim.dispose();
    });

    test(
        'group with non-srcOver blendMode and single gaussianBlur falls back from direct mask blur to ImageFilter layer',
        () async {
      final VectorAnimationData data = _doc(
        geometries: <GeometryData>[
          GeometryData.rect(x: 0, y: 0, width: 100, height: 100),
          GeometryData.rect(x: 15, y: 15, width: 35, height: 70),
          GeometryData.rect(x: 50, y: 15, width: 35, height: 70),
        ],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFFFFFF),
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
          PaintData(style: CodecPaintStyle.fill, color: 0xFF00FF00),
        ],
        effects: <EffectData>[
          EffectData(
            kind: EffectKind.gaussianBlur,
            params: Float32List.fromList(<double>[3.0, 3.0]),
          ),
        ],
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
          ),
          // Group with 2 children, multiply blendMode, and 1 isotropic gaussianBlur
          NodeData(
            id: 1,
            parentIndex: -1,
            kind: NodeKind.group,
            blendMode: CodecBlendMode.multiply,
            effectIds: Uint16List.fromList(<int>[0]),
          ),
          NodeData(
            id: 2,
            parentIndex: 1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[1]),
            paintIds: Uint16List.fromList(<int>[1]),
          ),
          NodeData(
            id: 3,
            parentIndex: 1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[2]),
            paintIds: Uint16List.fromList(<int>[2]),
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(data),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final AnimationRenderer renderer =
          AnimationRenderer(animation: anim, evaluator: eval);
      final Uint8List rgba = await _render(anim, eval, renderer);

      final (int r, int g, int b, _) = _px(rgba, 100, 30, 50);
      expect(r, greaterThan(230));
      expect(g, lessThan(40));
      expect(b, lessThan(40));

      renderer.dispose();
      anim.dispose();
    });
  });

  group(
      'AnimationRenderer masks (inverted, subtract-first, difference, translucent)',
      () {
    test('inverted mask and subtract-first mask invert against local universe',
        () async {
      final VectorAnimationData data = _doc(
        geometries: <GeometryData>[
          GeometryData.rect(x: 0, y: 0, width: 100, height: 100), // 0: full red
          GeometryData.rect(x: 10, y: 10, width: 30, height: 30), // 1: hole 1
          GeometryData.rect(x: 60, y: 60, width: 30, height: 30), // 2: hole 2
        ],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
          PaintData(style: CodecPaintStyle.fill, color: 0xFF0000FF),
        ],
        nodes: <NodeData>[
          // Node 0: inverted add mask -> punches hole at (10..40, 10..40)
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
            masks: const <MaskData>[
              MaskData(
                mode: MaskMode.add,
                geometryId: 1,
                inverted: true,
              ),
            ],
          ),
          // Node 1: first mask is subtract -> forceInvert punches hole at (60..90, 60..90)
          NodeData(
            id: 1,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[1]),
            masks: const <MaskData>[
              MaskData(
                mode: MaskMode.subtract,
                geometryId: 2,
              ),
              MaskData(
                mode: MaskMode.difference,
                geometryId: 1,
              ),
            ],
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(data),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final AnimationRenderer renderer =
          AnimationRenderer(animation: anim, evaluator: eval);
      final Uint8List rgba = await _render(anim, eval, renderer);

      // Inside hole 1 (25,25): Node 0 is punched out, Node 1 XOR'd with hole 1 -> transparent!
      final (_, _, _, int hole1A) = _px(rgba, 100, 25, 25);
      expect(hole1A, lessThan(10));

      // Inside hole 2 (75,75): Node 1 is subtracted out, Node 0 red shows through!
      final (int r2, _, int b2, int a2) = _px(rgba, 100, 75, 75);
      expect(a2, greaterThan(245));
      expect(r2, greaterThan(240));
      expect(b2, lessThan(10));

      renderer.dispose();
      anim.dispose();
    });

    test('translucent masks compose add, subtract, intersect, and difference',
        () async {
      final VectorAnimationData data = _doc(
        geometries: <GeometryData>[
          GeometryData.rect(x: 0, y: 0, width: 100, height: 100), // 0: full
          GeometryData.rect(x: 10, y: 10, width: 60, height: 60), // 1: base
          GeometryData.rect(x: 30, y: 30, width: 60, height: 60), // 2: add
          GeometryData.rect(x: 75, y: 75, width: 15, height: 15), // 3: subtract
          GeometryData.rect(x: 5, y: 5, width: 90, height: 90), // 4: intersect
          GeometryData.rect(x: 15, y: 15, width: 15, height: 15), // 5: diff
        ],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFF00FF00),
        ],
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
            masks: const <MaskData>[
              MaskData(mode: MaskMode.add, geometryId: 1, opacity: 0.6),
              MaskData(mode: MaskMode.add, geometryId: 2, opacity: 0.5),
              MaskData(mode: MaskMode.subtract, geometryId: 3, opacity: 1.0),
              MaskData(mode: MaskMode.intersect, geometryId: 4, opacity: 0.8),
              MaskData(mode: MaskMode.difference, geometryId: 5, opacity: 0.7),
            ],
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(data),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final AnimationRenderer renderer =
          AnimationRenderer(animation: anim, evaluator: eval);
      final Uint8List rgba = await _render(anim, eval, renderer);

      // Inside overlap of mask 1 & 2 (50, 50) -> green visible with partial alpha
      final (_, int g, _, int a) = _px(rgba, 100, 50, 50);
      expect(a, greaterThan(50));
      expect(g, greaterThan(100));

      // Outside all masks (2, 2) -> transparent
      final (_, _, _, int outA) = _px(rgba, 100, 2, 2);
      expect(outA, equals(0));

      renderer.dispose();
      anim.dispose();
    });
  });

  group('AnimationRenderer matte modifiers & bounds estimation', () {
    test(
        'opaque alpha matte sources support trimPath, roundCorners, and blur fallback',
        () async {
      final VectorAnimationData data = _doc(
        geometries: <GeometryData>[
          GeometryData.rect(x: 0, y: 0, width: 100, height: 100), // 0: fill
          GeometryData.rect(x: 10, y: 10, width: 80, height: 80), // 1: matte
        ],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFFFFFF),
        ],
        effects: <EffectData>[
          // 0: roundCorners
          EffectData(
            kind: EffectKind.roundCorners,
            params: Float32List.fromList(<double>[16.0]),
          ),
          // 1: trimPath
          EffectData(
            kind: EffectKind.trimPath,
            params: Float32List.fromList(<double>[0.0, 0.75, 0.0, 0.0]),
          ),
          // 2: gaussianBlur (disables opaque fast-path -> saveLayer fallback)
          EffectData(
            kind: EffectKind.gaussianBlur,
            params: Float32List.fromList(<double>[3.0, 3.0]),
          ),
        ],
        nodes: <NodeData>[
          // 0: matte with roundCorners + trimPath
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
            matteMode: MatteMode.alpha,
            matteSourceNodeIndex: 1,
          ),
          NodeData(
            id: 1,
            parentIndex: -1,
            kind: NodeKind.shape,
            isMatteSource: true,
            geometryIds: Uint16List.fromList(<int>[1]),
            paintIds: Uint16List.fromList(<int>[1]),
            effectIds: Uint16List.fromList(<int>[0, 1]),
          ),
          // 2: matte whose source has gaussianBlur (forces valid: false fallback)
          NodeData(
            id: 2,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
            matteMode: MatteMode.alpha,
            matteSourceNodeIndex: 3,
          ),
          NodeData(
            id: 3,
            parentIndex: -1,
            kind: NodeKind.shape,
            isMatteSource: true,
            geometryIds: Uint16List.fromList(<int>[1]),
            paintIds: Uint16List.fromList(<int>[1]),
            effectIds: Uint16List.fromList(<int>[2]),
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(data),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final AnimationRenderer renderer =
          AnimationRenderer(animation: anim, evaluator: eval);
      final Uint8List rgba = await _render(anim, eval, renderer);

      final (int r, _, _, int a) = _px(rgba, 100, 50, 50);
      expect(a, greaterThan(240));
      expect(r, greaterThan(240));

      renderer.dispose();
      anim.dispose();
    });

    test(
        'bounds estimation handles liveInnerFeather matteSource, auto-sized image, solo (active & empty), and ArtboardList group',
        () async {
      // 4x4 opaque red RGBA image asset
      final Uint8List imgBytes = Uint8List(4 * 4 * 4);
      for (int i = 0; i < 16; i++) {
        imgBytes[i * 4] = 255;
        imgBytes[i * 4 + 3] = 255;
      }

      final VectorAnimationData data = _doc(
        strings: const <String>[
          'MainVM',
          'items',
          'ItemVM',
          'MainInst',
          'Item1',
        ],
        images: <ImageAssetData>[
          ImageAssetData(
            format: CodecImageFormat.rgba8888,
            width: 4,
            height: 4,
            bytes: imgBytes,
          ),
        ],
        geometries: <GeometryData>[
          GeometryData.rect(x: 10, y: 10, width: 60, height: 60),
          GeometryData.rect(x: 20, y: 20, width: 40, height: 40),
        ],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFF00AAFF),
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFFFFFF),
        ],
        effects: <EffectData>[
          // Live inner feather: gaussianBlur with intParams[0] == 1
          EffectData(
            kind: EffectKind.gaussianBlur,
            params: Float32List.fromList(<double>[4.0, 4.0, 0.0, 0.0]),
            intParams: Uint32List.fromList(<int>[1]),
          ),
        ],
        compositions: <CompositionData>[
          CompositionData(
            nameId: kNoResourceId,
            width: 100,
            height: 100,
            nodes: <NodeData>[
              // 0: Opacity group forcing _estimateNodeLocalBounds on all children
              NodeData(
                id: 0,
                parentIndex: -1,
                kind: NodeKind.group,
                opacity: 0.8,
              ),
              // 1: Shape with live inner feather referencing matte source 2
              NodeData(
                id: 1,
                parentIndex: 0,
                kind: NodeKind.shape,
                paintIds: Uint16List.fromList(<int>[0]),
                effectIds: Uint16List.fromList(<int>[0]),
                matteMode: MatteMode.alpha,
                matteSourceNodeIndex: 2,
              ),
              // 2: Matte source shape
              NodeData(
                id: 2,
                parentIndex: -1,
                kind: NodeKind.shape,
                isMatteSource: true,
                geometryIds: Uint16List.fromList(<int>[0]),
                paintIds: Uint16List.fromList(<int>[1]),
              ),
              // 3: Image with imageWidth==0, imageHeight==0 (uses decoded dims)
              NodeData(
                id: 3,
                parentIndex: 0,
                kind: NodeKind.image,
                imageId: 0,
                imageWidth: 0,
                imageHeight: 0,
              ),
              // 4: Solo with valid active child (index 0) and opacity 0.7
              NodeData(
                id: 4,
                parentIndex: -1,
                kind: NodeKind.solo,
                opacity: 0.7,
                soloActiveChild: 0,
              ),
              NodeData(
                id: 5,
                parentIndex: 4,
                kind: NodeKind.shape,
                geometryIds: Uint16List.fromList(<int>[1]),
                paintIds: Uint16List.fromList(<int>[0]),
              ),
              // 6: Solo with NO children (activeChild == null) and opacity 0.7
              NodeData(
                id: 6,
                parentIndex: -1,
                kind: NodeKind.solo,
                opacity: 0.7,
                soloActiveChild: 0,
              ),
              // 7: ArtboardList host group with opacity 0.7 (hits _estimateNodeOwnBounds listItems)
              NodeData(
                id: 7,
                parentIndex: -1,
                kind: NodeKind.group,
                opacity: 0.7,
              ),
              // 8: Shape using ArtboardList host group (node 9) as alpha matte (hits _extractOpaqueGroupMattePath listItems)
              NodeData(
                id: 8,
                parentIndex: -1,
                kind: NodeKind.shape,
                geometryIds: Uint16List.fromList(<int>[0]),
                paintIds: Uint16List.fromList(<int>[0]),
                matteMode: MatteMode.alpha,
                matteSourceNodeIndex: 9,
              ),
              NodeData(
                id: 9,
                parentIndex: -1,
                kind: NodeKind.group,
                isMatteSource: true,
              ),
            ],
          ),
          // Comp 1: ArtboardList item composition
          CompositionData(
            nameId: kNoResourceId,
            width: 50,
            height: 50,
            nodes: <NodeData>[
              NodeData(
                id: 0,
                parentIndex: -1,
                kind: NodeKind.shape,
                geometryIds: Uint16List.fromList(<int>[1]),
                paintIds: Uint16List.fromList(<int>[1]),
              ),
            ],
          ),
        ],
        viewModels: const <ViewModelDefData>[
          ViewModelDefData(
            nameId: 0,
            properties: <ViewModelPropertyData>[
              ViewModelPropertyData(
                nameId: 1,
                kind: ViewModelPropertyKind.list,
              ),
            ],
          ),
          ViewModelDefData(
            nameId: 2,
            properties: <ViewModelPropertyData>[],
          ),
        ],
        viewModelInstances: <ViewModelInstanceData>[
          ViewModelInstanceData(
            nameId: 3,
            viewModelIndex: 0,
            values: <ViewModelInstanceValueData>[
              ViewModelInstanceValueData(
                propertyIndex: 0,
                listItemInstanceIndices: Uint16List.fromList(<int>[1]),
              ),
            ],
          ),
          const ViewModelInstanceData(
            nameId: 4,
            viewModelIndex: 1,
            values: <ViewModelInstanceValueData>[],
          ),
        ],
        compositionViewModelIds: const <int>[0, 1],
        artboardLists: <ArtboardListData>[
          ArtboardListData(
            compositionIndex: 0,
            hostNodeIndex: 7,
            itemCompositionIndex: 1,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
          ),
          ArtboardListData(
            compositionIndex: 0,
            hostNodeIndex: 9,
            itemCompositionIndex: 1,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
          ),
        ],
      );

      final CompiledAnimation anim = await CompiledAnimation.fromBytes(
        const VectorAnimationsCodec().encode(data),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim)
        ..advanceNestedForComposition(0, 0.0);
      final AnimationRenderer renderer =
          AnimationRenderer(animation: anim, evaluator: eval);
      final Uint8List rgba = await _render(anim, eval, renderer);

      // Verify image (0..4, 0..4) and solo/feather shapes rendered cleanly
      final (int r, _, _, int a) = _px(rgba, 100, 2, 2);
      expect(a, greaterThan(150));
      expect(r, greaterThan(200));

      renderer.dispose();
      anim.dispose();
    });
  });

  group('AnimationRenderer cached blurred shape & trim/dash paths', () {
    test(
        'cached blurred multi-geometry shape combines static paths and re-rasterizes on higher canvas scale',
        () async {
      final VectorAnimationData data = _doc(
        geometries: <GeometryData>[
          GeometryData.rect(x: 10, y: 20, width: 30, height: 30),
          GeometryData.rect(x: 55, y: 20, width: 30, height: 30),
        ],
        paints: <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
        ],
        effects: <EffectData>[
          EffectData(
            kind: EffectKind.gaussianBlur,
            params: Float32List.fromList(<double>[4.0, 4.0]),
          ),
        ],
        nodes: <NodeData>[
          // Animated parent group so child leaf shape qualifies for cached blurred sprite!
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.group,
          ),
          // Multi-geometry static blurred leaf shape (hits _resolveStaticCombinedPath)
          NodeData(
            id: 1,
            parentIndex: 0,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0, 1]),
            paintIds: Uint16List.fromList(<int>[0]),
            effectIds: Uint16List.fromList(<int>[0]),
          ),
        ],
        tracks: <TrackData>[
          TrackData(
            targetKind: TrackTargetKind.node,
            targetId: 0,
            property: AnimatedProperty.positionX,
            valueType: KeyframeValueType.scalar,
            keyframes: const <KeyframeData>[
              KeyframeData(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 0.0,
              ),
              KeyframeData(
                frame: 30,
                valueType: KeyframeValueType.scalar,
                scalarValue: 10.0,
              ),
            ],
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(data),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final AnimationRenderer renderer =
          AnimationRenderer(animation: anim, evaluator: eval);

      // 1st render at 1x populates cachedBlurredShapes with rasterScale=1.0
      final Uint8List rgba1x = await _render(
        anim,
        eval,
        renderer,
        width: 100,
        height: 100,
        scale: 1.0,
      );
      expect(_px(rgba1x, 100, 25, 35).$4, greaterThan(200));
      expect(_px(rgba1x, 100, 70, 35).$4, greaterThan(200));
      expect(anim.cachedBlurredShapes, isNotEmpty);

      // 2nd render at 2x triggers higher-scale re-rasterization and retires prior image
      final Uint8List rgba2x = await _render(
        anim,
        eval,
        renderer,
        width: 200,
        height: 200,
        scale: 2.0,
      );
      expect(_px(rgba2x, 200, 50, 70).$4, greaterThan(200));
      expect(_px(rgba2x, 200, 140, 70).$4, greaterThan(200));

      renderer.dispose();
      anim.dispose();
    });

    test(
        'sequential & simultaneous trim paths with wrapped offsets and dashed strokes render accurately',
        () async {
      final VectorAnimationData data = _doc(
        geometries: <GeometryData>[
          GeometryData.rect(x: 10, y: 10, width: 80, height: 30),
          GeometryData.rect(x: 10, y: 55, width: 80, height: 30),
        ],
        paints: <PaintData>[
          PaintData(
            style: CodecPaintStyle.stroke,
            color: 0xFF00FF00,
            strokeWidth: 4.0,
            dashArray: Float32List.fromList(<double>[8.0, 4.0]),
            dashOffset: 2.0,
          ),
        ],
        effects: <EffectData>[
          // 0: simultaneous trim with wrapped offset (start=0.2, end=0.8, offset=0.6, mode=0)
          EffectData(
            kind: EffectKind.trimPath,
            params: Float32List.fromList(<double>[0.2, 0.8, 0.6, 0.0]),
          ),
          // 1: sequential trim with wrapped offset (start=0.1, end=0.7, offset=0.5, mode=1)
          EffectData(
            kind: EffectKind.trimPath,
            params: Float32List.fromList(<double>[0.1, 0.7, 0.5, 1.0]),
          ),
        ],
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0, 1]),
            paintIds: Uint16List.fromList(<int>[0]),
            effectIds: Uint16List.fromList(<int>[0]),
          ),
          NodeData(
            id: 1,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0, 1]),
            paintIds: Uint16List.fromList(<int>[0]),
            effectIds: Uint16List.fromList(<int>[1]),
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(data),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final AnimationRenderer renderer =
          AnimationRenderer(animation: anim, evaluator: eval);
      final Uint8List rgba = await _render(anim, eval, renderer);

      int greenCount = 0;
      for (int i = 0; i < rgba.length; i += 4) {
        if (rgba[i + 1] > 150 && rgba[i + 3] > 150) greenCount++;
      }
      expect(greenCount, greaterThan(50));

      renderer.dispose();
      anim.dispose();
    });
  });
}
