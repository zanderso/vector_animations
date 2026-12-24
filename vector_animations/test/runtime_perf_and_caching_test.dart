// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';

/// Constructs a minimal synthetic TrueType binary containing `head`, `hhea`,
/// `OS/2`, and optionally `fvar` (with `'wght'` axis) tables so
/// `CompiledAnimation`'s TTF metadata parser can be tested deterministically
/// without bundling external font files.
Uint8List _buildSyntheticTtf({
  int unitsPerEm = 1000,
  int os2Ascent = 800,
  int os2Descent = -200,
  bool includeOs2UseTypoMetrics = true,
  int hheaAscent = 750,
  int hheaDescent = -250,
  bool includeVariableWght = false,
}) {
  final List<(int tag, Uint8List payload)> tables = <(int, Uint8List)>[];

  // 'head' table (minimum 20 bytes; unitsPerEm at offset 18)
  final ByteData head = ByteData(20)..setUint16(18, unitsPerEm);
  tables.add((0x68656164, head.buffer.asUint8List()));

  // 'hhea' table (minimum 8 bytes; ascent at 4, descent at 6)
  final ByteData hhea = ByteData(8)
    ..setInt16(4, hheaAscent)
    ..setInt16(6, hheaDescent);
  tables.add((0x68686561, hhea.buffer.asUint8List()));

  // 'OS/2' table (minimum 72 bytes; fsSelection at 62, sTypoAscender at 68,
  // sTypoDescender at 70)
  final ByteData os2 = ByteData(72)
    ..setUint16(62, includeOs2UseTypoMetrics ? 0x80 : 0x00)
    ..setInt16(68, os2Ascent)
    ..setInt16(70, os2Descent);
  tables.add((0x4F532F32, os2.buffer.asUint8List()));

  if (includeVariableWght) {
    // 'fvar' header (16 bytes) + 1 axis record (20 bytes) with tag 'wght'
    final ByteData fvar = ByteData(36)
      ..setUint16(4, 16) // axesArrayOffset
      ..setUint16(8, 1) // axisCount
      ..setUint16(10, 20) // axisSize
      ..setUint32(16, 0x77676874); // 'wght'
    tables.add((0x66766172, fvar.buffer.asUint8List()));
  }

  final int headerSize = 12 + tables.length * 16;
  int totalLen = headerSize;
  for (final (_, Uint8List payload) in tables) {
    totalLen += payload.length;
  }

  final Uint8List out = Uint8List(totalLen);
  final ByteData bd = ByteData.view(out.buffer)
    ..setUint32(0, 0x00010000)
    ..setUint16(4, tables.length);

  int dataOffset = headerSize;
  for (int i = 0; i < tables.length; i++) {
    final (int tag, Uint8List payload) = tables[i];
    final int rec = 12 + i * 16;
    bd
      ..setUint32(rec, tag)
      ..setUint32(rec + 8, dataOffset)
      ..setUint32(rec + 12, payload.length);
    out.setAll(dataOffset, payload);
    dataOffset += payload.length;
  }
  return out;
}

Uint8List _rgbaBytes(int w, int h, int r, int g, int b, int a) {
  final Uint8List pixels = Uint8List(w * h * 4);
  for (int i = 0; i < w * h; i++) {
    pixels[i * 4] = r;
    pixels[i * 4 + 1] = g;
    pixels[i * 4 + 2] = b;
    pixels[i * 4 + 3] = a;
  }
  return pixels;
}

Future<ui.Image> _solidImage(int w, int h, int r, int g, int b, int a) async {
  final Uint8List pixels = _rgbaBytes(w, h, r, g, b, a);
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

Future<Uint8List> _paintToRgba(
  AnimationRenderer renderer, {
  int width = 100,
  int height = 100,
  double frame = 0.0,
  Map<String, ui.Image>? imageOverrides,
}) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(
    rec,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  renderer.paint(
    canvas,
    currentFrame: frame,
    imageOverrides: imageOverrides,
  );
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

VectorAnimationData _buildDoc({
  int flags = CodecFlags.none,
  double width = 100,
  double height = 100,
  double outPoint = 60,
  List<String> strings = const <String>['Main'],
  List<ImageAssetData> images = const <ImageAssetData>[],
  List<FontAssetData> fonts = const <FontAssetData>[],
  List<GeometryData> geometries = const <GeometryData>[],
  List<ShaderData> shaders = const <ShaderData>[],
  List<PaintData> paints = const <PaintData>[],
  List<EffectData> effects = const <EffectData>[],
  List<TextConfigData> textConfigs = const <TextConfigData>[],
  List<CompositionData>? compositions,
  List<NodeData>? nodes,
  List<AnimationClipData>? animations,
  List<StateMachineData> stateMachines = const <StateMachineData>[],
  List<ViewModelDefData> viewModels = const <ViewModelDefData>[],
  List<ViewModelInstanceData> viewModelInstances =
      const <ViewModelInstanceData>[],
  List<int> compositionViewModelIds = const <int>[],
  List<NestedStateMachineData> nestedStateMachines =
      const <NestedStateMachineData>[],
  List<ArtboardListData> artboardLists = const <ArtboardListData>[],
}) {
  return VectorAnimationData(
    flags: flags,
    width: width,
    height: height,
    fps: 60,
    inPoint: 0,
    outPoint: outPoint,
    strings: strings,
    images: images,
    fonts: fonts,
    geometries: geometries,
    shaders: shaders,
    paints: paints,
    effects: effects,
    textConfigs: textConfigs,
    compositions: compositions ??
        <CompositionData>[
          CompositionData(
            nameId: 0,
            width: width,
            height: height,
            nodes: nodes ?? const <NodeData>[],
          ),
        ],
    animations: animations ??
        <AnimationClipData>[
          AnimationClipData(
            nameId: kNoResourceId,
            fps: 60,
            inPoint: 0,
            outPoint: outPoint,
            tracks: const <TrackData>[],
          ),
        ],
    stateMachines: stateMachines,
    viewModels: viewModels,
    viewModelInstances: viewModelInstances,
    compositionViewModelIds: compositionViewModelIds,
    nestedStateMachines: nestedStateMachines,
    artboardLists: artboardLists,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CompiledAnimation load caching and parallel loading', () {
    setUp(CompiledAnimation.resetLoadedFontRegistry);
    tearDown(CompiledAnimation.resetLoadedFontRegistry);

    test(
        'caches parsed font metrics by signature across reloads and clears on reset',
        () async {
      final Uint8List varTtf = _buildSyntheticTtf(
        unitsPerEm: 1000,
        os2Ascent: 820,
        os2Descent: -180,
        includeOs2UseTypoMetrics: true,
        includeVariableWght: true,
      );
      final Uint8List staticTtf = _buildSyntheticTtf(
        unitsPerEm: 1000,
        includeOs2UseTypoMetrics: false,
        hheaAscent: 760,
        hheaDescent: -240,
        includeVariableWght: false,
      );

      final VectorAnimationData doc = _buildDoc(
        flags: CodecFlags.compressedFontTrailer,
        strings: const <String>[
          'Main',
          'VarFont',
          'StaticFont',
          'EmptyFont',
          'Img0',
        ],
        fonts: <FontAssetData>[
          FontAssetData(nameId: 1, bytes: varTtf),
          FontAssetData(nameId: 2, bytes: staticTtf),
          FontAssetData(nameId: 3, bytes: Uint8List(0)),
        ],
        images: <ImageAssetData>[
          ImageAssetData(
            nameId: 4,
            format: CodecImageFormat.rgba8888,
            width: 4,
            height: 4,
            bytes: _rgbaBytes(4, 4, 255, 0, 0, 255),
          ),
        ],
        geometries: <GeometryData>[
          GeometryData.rect(x: 0, y: 0, width: 50, height: 50),
        ],
        paints: const <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFFF0000),
        ],
        effects: <EffectData>[
          EffectData(
            kind: EffectKind.tint,
            params: Float32List.fromList(<double>[1.0]),
            intParams: Uint32List.fromList(<int>[0xFF000000, 0xFFFFFFFF]),
          ),
        ],
        nodes: const <NodeData>[
          NodeData(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            isMatteSource: true,
          ),
          NodeData(
            id: 1,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            matteMode: MatteMode.luma,
            matteSourceNodeIndex: 0,
            effectIds: <int>[0],
          ),
        ],
      );

      final Uint8List encoded = const VectorAnimationsCodec().encode(doc);
      expect(CompiledAnimation.debugFontMetricsCacheSize, equals(0));

      final CompiledAnimation first =
          await CompiledAnimation.fromBytes(encoded);
      expect(CompiledAnimation.debugFontMetricsCacheSize, equals(2));
      expect(first.fontAscentRatioByFamily['VarFont'], closeTo(0.82, 1e-4));
      expect(first.fontDescentRatioByFamily['VarFont'], closeTo(0.18, 1e-4));
      expect(first.variableWghtFontFamilies, contains('VarFont'));
      expect(first.fontAscentRatioByFamily['StaticFont'], closeTo(0.76, 1e-4));
      expect(
        first.fontDescentRatioByFamily['StaticFont'],
        closeTo(0.24, 1e-4),
      );
      expect(first.variableWghtFontFamilies, isNot(contains('StaticFont')));
      expect(first.embeddedFontFamilies, contains('EmptyFont'));
      expect(first.decodedImages.length, equals(1));
      expect(first.decodedImages.first, isNotNull);

      // Reload identical encoded bytes: hits cached font metrics without
      // inflating compressed trailer bytes again, and reuses cached shaders.
      final CompiledAnimation second =
          await CompiledAnimation.fromBytes(encoded);
      expect(CompiledAnimation.debugFontMetricsCacheSize, equals(2));
      expect(second.fontAscentRatioByFamily['VarFont'], closeTo(0.82, 1e-4));
      expect(second.fontDescentRatioByFamily['VarFont'], closeTo(0.18, 1e-4));
      expect(second.variableWghtFontFamilies, contains('VarFont'));
      expect(second.fontAscentRatioByFamily['StaticFont'], closeTo(0.76, 1e-4));
      expect(
        second.fontDescentRatioByFamily['StaticFont'],
        closeTo(0.24, 1e-4),
      );
      if (first.luminanceMatteProgram != null) {
        expect(
          identical(
            first.luminanceMatteProgram,
            second.luminanceMatteProgram,
          ),
          isTrue,
        );
      }
      if (first.tintEffectProgram != null) {
        expect(
          identical(first.tintEffectProgram, second.tintEffectProgram),
          isTrue,
        );
      }

      first.dispose();
      second.dispose();

      CompiledAnimation.resetLoadedFontRegistry();
      expect(CompiledAnimation.debugFontMetricsCacheSize, equals(0));
    });

    test(
        'reuses immutable renderer analysis tables across multiple AnimationRenderer instances',
        () {
      final VectorAnimationData doc = _buildDoc(
        geometries: <GeometryData>[
          GeometryData.rect(x: 10, y: 10, width: 40, height: 40),
        ],
        paints: const <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFF00AAFF),
        ],
        effects: <EffectData>[
          EffectData(
            kind: EffectKind.gaussianBlur,
            params: Float32List.fromList(<double>[4.0, 4.0]),
          ),
        ],
        nodes: const <NodeData>[
          NodeData(id: 0, kind: NodeKind.group, isStaticSubtree: false),
          NodeData(
            id: 1,
            parentIndex: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[0],
          ),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.positionX,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0,
                  ),
                  KeyframeData(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 20,
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(doc),
      );
      final AnimationEvaluator eval1 = AnimationEvaluator(anim);
      final AnimationEvaluator eval2 = AnimationEvaluator(anim);
      final AnimationRenderer r1 =
          AnimationRenderer(animation: anim, evaluator: eval1);
      final AnimationRenderer r2 =
          AnimationRenderer(animation: anim, evaluator: eval2);

      expect(
        identical(r1.debugAnalysisTables, r2.debugAnalysisTables),
        isTrue,
      );
      expect(
        identical(
          r1.debugAnalysisTables.canFoldOpacityByComp,
          r2.debugAnalysisTables.canFoldOpacityByComp,
        ),
        isTrue,
      );
      expect(
        identical(
          r1.debugAnalysisTables.canFoldBlendByComp,
          r2.debugAnalysisTables.canFoldBlendByComp,
        ),
        isTrue,
      );
      expect(
        identical(
          r1.debugAnalysisTables.canCacheBlurredShapeByComp,
          r2.debugAnalysisTables.canCacheBlurredShapeByComp,
        ),
        isTrue,
      );
      expect(
        identical(
          r1.debugAnalysisTables.staticSubtreeEligibleByComp,
          r2.debugAnalysisTables.staticSubtreeEligibleByComp,
        ),
        isTrue,
      );
      expect(r1.debugAnalysisTables.canCacheBlurredShapeByComp[0][1], isTrue);

      r1.dispose();
      r2.dispose();
      anim.dispose();
    });
  });

  group('AnimationRenderer caching, fidelity, and dispose lifecycle', () {
    test(
        'caches static-geometry dashed strokes with fidelity, bounds eviction, and clears on dispose',
        () async {
      final VectorAnimationData doc = _buildDoc(
        geometries: <GeometryData>[
          GeometryData(
            kind: GeometryKind.staticPath,
            verbs: Uint8List.fromList(<int>[PathVerb.moveTo, PathVerb.lineTo]),
            coordinates: Float32List.fromList(<double>[10, 50, 90, 50]),
          ),
          // Dynamic rect (animated sizeX) to also populate `_dynamicGeomPaths`
          GeometryData.rect(x: 0, y: 0, width: 10, height: 10),
        ],
        paints: <PaintData>[
          PaintData(
            style: CodecPaintStyle.stroke,
            color: 0xFFFF0000,
            strokeWidth: 8.0,
            dashArray: Float32List.fromList(<double>[10.0, 10.0]),
          ),
          const PaintData(style: CodecPaintStyle.fill, color: 0xFF0000FF),
        ],
        nodes: const <NodeData>[
          NodeData(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          NodeData(
            id: 1,
            kind: NodeKind.shape,
            geometryIds: <int>[1],
            paintIds: <int>[1],
          ),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[
              TrackData(
                targetKind: TrackTargetKind.paint,
                targetId: 0,
                property: AnimatedProperty.dashOffset,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0.0,
                  ),
                  KeyframeData(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 20.0,
                  ),
                ],
              ),
              TrackData(
                targetKind: TrackTargetKind.geometry,
                targetId: 1,
                property: AnimatedProperty.sizeX,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 10.0,
                  ),
                  KeyframeData(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 20.0,
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(doc),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final AnimationRenderer renderer = AnimationRenderer(
        animation: anim,
        evaluator: eval,
        enableStaticSubtreeCaching: false,
      );

      // Frame 0: dashOffset == 0 -> x=15 is red, x=25 is transparent.
      eval.evaluateClip(0, 0);
      final Uint8List rgba0 = await _paintToRgba(renderer, frame: 0);
      expect(_px(rgba0, 100, 15, 50).$1, greaterThan(200));
      expect(_px(rgba0, 100, 25, 50).$4, equals(0));
      expect(renderer.debugDashedPathCacheSize, equals(1));
      expect(renderer.debugDynamicGeomPathCount, equals(1));

      // Repeat frame 0: hits cache without growing size.
      await _paintToRgba(renderer, frame: 0);
      expect(renderer.debugDashedPathCacheSize, equals(1));

      // Frame 30: dashOffset == 10 -> pattern shifted by half period:
      // x=15 is transparent, x=25 is red!
      eval.evaluateClip(0, 30);
      final Uint8List rgba30 = await _paintToRgba(renderer, frame: 30);
      expect(_px(rgba30, 100, 15, 50).$4, equals(0));
      expect(_px(rgba30, 100, 25, 50).$1, greaterThan(200));
      expect(renderer.debugDashedPathCacheSize, equals(2));

      // Frame 60: dashOffset == 20 -> wraps modulo 20 back to 0, hitting cache!
      eval.evaluateClip(0, 60);
      final Uint8List rgba60 = await _paintToRgba(renderer, frame: 60);
      expect(_px(rgba60, 100, 15, 50).$1, greaterThan(200));
      expect(_px(rgba60, 100, 25, 50).$4, equals(0));
      expect(renderer.debugDashedPathCacheSize, equals(2));

      // Sweep > 260 distinct offsets with an odd-length dash array to verify
      // bounded eviction at 256 entries and odd-pattern doubling.
      eval.paintStates[0].dashArray = Float32List.fromList(<double>[150.0]);
      for (int i = 0; i < 270; i++) {
        eval.paintStates[0].dashOffset = i.toDouble();
        final ui.PictureRecorder rec = ui.PictureRecorder();
        renderer.paint(ui.Canvas(rec), currentFrame: 0);
        rec.endRecording().dispose();
      }
      expect(renderer.debugDashedPathCacheSize, equals(256));

      // Dispose must clear `_dynamicGeomPaths`, `_dashedPathCache`, and all
      // other cached resources.
      renderer.dispose();
      expect(renderer.debugDynamicGeomPathCount, equals(0));
      expect(renderer.debugDashedPathCacheSize, equals(0));
      expect(renderer.debugActiveResourceCount, equals(0));
      anim.dispose();
    });

    test(
        'caches UV-mesh ui.ImageShader per image, invalidates on imageOverride swap, and disposes cleanly',
        () async {
      final VectorAnimationData doc = _buildDoc(
        strings: const <String>['Main', 'MeshNode', 'RedTex'],
        images: <ImageAssetData>[
          ImageAssetData(
            nameId: 2,
            format: CodecImageFormat.rgba8888,
            width: 4,
            height: 4,
            bytes: _rgbaBytes(4, 4, 255, 0, 0, 255),
          ),
        ],
        geometries: <GeometryData>[
          GeometryData(
            kind: GeometryKind.uvMesh,
            coordinates: Float32List.fromList(<double>[
              0,
              0,
              100,
              0,
              100,
              100,
              0,
              100,
            ]),
            params: Float32List.fromList(<double>[
              0,
              0,
              4,
              0,
              4,
              4,
              0,
              4,
            ]),
            indices: Uint16List.fromList(<int>[0, 1, 2, 0, 2, 3]),
          ),
        ],
        nodes: const <NodeData>[
          NodeData(
            id: 0,
            nameId: 1,
            kind: NodeKind.image,
            imageId: 0,
            imageWidth: 100,
            imageHeight: 100,
            geometryIds: <int>[0],
          ),
        ],
      );

      final CompiledAnimation anim = await CompiledAnimation.fromBytes(
        const VectorAnimationsCodec().encode(doc),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final AnimationRenderer renderer = AnimationRenderer(
        animation: anim,
        evaluator: eval,
        enableStaticSubtreeCaching: false,
      );
      final ui.Image greenImg = await _solidImage(4, 4, 0, 255, 0, 255);

      // Frame 1: renders default red image and caches ImageShader.
      final Uint8List rgba1 = await _paintToRgba(renderer);
      expect(_px(rgba1, 100, 50, 50).$1, greaterThan(200));
      expect(_px(rgba1, 100, 50, 50).$2, lessThan(20));
      final ui.ImageShader? shader1 = renderer.debugUvMeshShaderFor(0, 0);
      expect(shader1, isNotNull);
      expect(renderer.debugUvMeshShaderCacheSize, equals(1));

      // Frame 2: same ui.Image identity -> reuses exact same ImageShader.
      await _paintToRgba(renderer);
      expect(identical(renderer.debugUvMeshShaderFor(0, 0), shader1), isTrue);

      // Frame 3: swap via imageOverrides -> invalidates old shader & renders green.
      final Uint8List rgba3 = await _paintToRgba(
        renderer,
        imageOverrides: <String, ui.Image>{'MeshNode': greenImg},
      );
      expect(_px(rgba3, 100, 50, 50).$2, greaterThan(200));
      expect(_px(rgba3, 100, 50, 50).$1, lessThan(20));
      final ui.ImageShader? shader2 = renderer.debugUvMeshShaderFor(0, 0);
      expect(shader2, isNotNull);
      expect(identical(shader1, shader2), isFalse);
      expect(renderer.debugUvMeshShaderCacheSize, equals(1));

      // Frame 4: same override image -> reuses shader2.
      await _paintToRgba(
        renderer,
        imageOverrides: <String, ui.Image>{'MeshNode': greenImg},
      );
      expect(identical(renderer.debugUvMeshShaderFor(0, 0), shader2), isTrue);

      renderer.dispose();
      expect(renderer.debugUvMeshShaderCacheSize, equals(0));
      expect(renderer.debugActiveResourceCount, equals(0));
      greenImg.dispose();
      anim.dispose();
    });

    test(
        'reuses paint pass, default draw style, no-modifier singleton, and direct shader resolution across mixed nodes',
        () async {
      final VectorAnimationData doc = _buildDoc(
        geometries: <GeometryData>[
          GeometryData.rect(x: 10, y: 10, width: 30, height: 30),
          GeometryData.rect(x: 50, y: 10, width: 30, height: 30),
        ],
        shaders: <ShaderData>[
          ShaderData(
            kind: ShaderKind.linearGradient,
            startX: 10,
            startY: 10,
            endX: 40,
            endY: 40,
            colors: Uint32List.fromList(<int>[0xFFFF0000, 0xFF0000FF]),
            stops: Float32List.fromList(<double>[0.0, 1.0]),
          ),
        ],
        paints: <PaintData>[
          const PaintData(
            style: CodecPaintStyle.fill,
            color: 0xFFFFFFFF,
            shaderId: 0,
          ),
          PaintData(
            style: CodecPaintStyle.stroke,
            color: 0xFF00FF00,
            strokeWidth: 4.0,
            dashArray: Float32List.fromList(<double>[6.0, 4.0]),
          ),
        ],
        effects: <EffectData>[
          // Non-path-modifier effect (gaussianBlur) should still hit
          // `_kNoShapeModifiers` in `_extractShapeModifiers`.
          EffectData(
            kind: EffectKind.gaussianBlur,
            params: Float32List.fromList(<double>[1.0, 1.0]),
          ),
          // Repeater on dashed stroke exercises `_RepeaterContext` forwarding.
          EffectData(
            kind: EffectKind.repeater,
            params: Float32List.fromList(<double>[
              2.0,
              0.0,
              0.0,
              0.0,
              0.0,
              40.0,
              1.0,
              1.0,
              0.0,
              1.0,
              1.0,
            ]),
          ),
        ],
        nodes: const <NodeData>[
          NodeData(id: 0, kind: NodeKind.group),
          NodeData(id: 1, parentIndex: 0, kind: NodeKind.bone),
          NodeData(id: 2, parentIndex: 0, kind: NodeKind.nullNode),
          NodeData(
            id: 3,
            parentIndex: 0,
            kind: NodeKind.solo,
            soloActiveChild: 0,
          ),
          NodeData(
            id: 4,
            parentIndex: 3,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[0],
          ),
          NodeData(
            id: 5,
            parentIndex: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[1],
            paintIds: <int>[1],
            effectIds: <int>[1],
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(doc),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final AnimationRenderer renderer = AnimationRenderer(
        animation: anim,
        evaluator: eval,
        enableStaticSubtreeCaching: false,
      );

      // Static shader path
      final Uint8List rgba1 = await _paintToRgba(renderer);
      expect(_px(rgba1, 100, 20, 20).$4, greaterThan(200));

      // Dynamic dirty shader path
      eval.shaderStates[0]
        ..startX = 0.0
        ..endX = 100.0
        ..dirty = true;
      final Uint8List rgba2 = await _paintToRgba(renderer);
      expect(_px(rgba2, 100, 20, 20).$4, greaterThan(200));
      expect(renderer.debugDashedPathCacheSize, equals(1));

      renderer.dispose();
      anim.dispose();
    });
  });

  group('AnimationEvaluator cubic Bezier & node track blending', () {
    test(
        'solveCubicBezierY and bit-packed easing LUT preserve precision including overshoot and out-of-range handles',
        () {
      // Direct solver checks (Newton-Raphson, bisection steep curve, bounds,
      // and overshoot handles).
      expect(AnimationEvaluator.solveCubicBezierY(0.0, 0.25, 0.1, 0.25, 1.0),
          equals(0.0));
      expect(AnimationEvaluator.solveCubicBezierY(1.0, 0.25, 0.1, 0.25, 1.0),
          equals(1.0));
      expect(
        AnimationEvaluator.solveCubicBezierY(0.5, 0.0, 0.0, 1.0, 1.0),
        closeTo(0.5, 1e-4),
      );
      // Steep curve forcing bisection fallback (zero initial derivative at x1=0)
      final double steep =
          AnimationEvaluator.solveCubicBezierY(0.5, 0.0, 1.0, 0.0, 1.0);
      expect(steep, greaterThan(0.8));
      expect(steep, lessThanOrEqualTo(1.0));
      // Overshoot curve (y1 < 0, y2 > 1)
      final double overshootLow =
          AnimationEvaluator.solveCubicBezierY(0.15, 0.68, -0.6, 0.32, 1.6);
      final double overshootHigh =
          AnimationEvaluator.solveCubicBezierY(0.85, 0.68, -0.6, 0.32, 1.6);
      expect(overshootLow, lessThan(0.0));
      expect(overshootHigh, greaterThan(1.0));

      // Evaluator with fastEasingHints enabled: normal, overshoot, and extreme
      // out-of-range handles.
      final VectorAnimationData doc = _buildDoc(
        flags: CodecFlags.fastEasingHints,
        nodes: const <NodeData>[
          NodeData(id: 0, kind: NodeKind.group),
          NodeData(id: 1, kind: NodeKind.group),
          NodeData(id: 2, kind: NodeKind.group),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <TrackData>[
              // 0: standard ease-in-out
              TrackData(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.positionX,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0,
                    interpolation: InterpolationMode.cubicBezier,
                    easingX1: 0.42,
                    easingY1: 0.0,
                    easingX2: 0.58,
                    easingY2: 1.0,
                  ),
                  KeyframeData(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 100,
                  ),
                ],
              ),
              // 1: overshoot handles (inside packed range [-16.384, 16.383])
              TrackData(
                targetKind: TrackTargetKind.node,
                targetId: 1,
                property: AnimatedProperty.positionX,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0,
                    interpolation: InterpolationMode.cubicBezier,
                    easingX1: 0.68,
                    easingY1: -0.6,
                    easingX2: 0.32,
                    easingY2: 1.6,
                  ),
                  KeyframeData(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 100,
                  ),
                ],
              ),
              // 2: extreme out-of-range overshoot (y1 = 25.0, y2 = -25.0)
              // bypasses packed LUT and evaluates exact solver directly.
              TrackData(
                targetKind: TrackTargetKind.node,
                targetId: 2,
                property: AnimatedProperty.positionX,
                valueType: KeyframeValueType.scalar,
                keyframes: <KeyframeData>[
                  KeyframeData(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0,
                    interpolation: InterpolationMode.cubicBezier,
                    easingX1: 0.25,
                    easingY1: 25.0,
                    easingX2: 0.75,
                    easingY2: -25.0,
                  ),
                  KeyframeData(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 100,
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(doc),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);

      eval.evaluateClip(0, 9); // t = 0.15
      // Tracks 0 and 1 cached in LUT; Track 2 fell back to exact solver.
      expect(eval.easingLutCacheSize, equals(2));

      final double expectedStd =
          AnimationEvaluator.solveCubicBezierY(0.15, 0.42, 0.0, 0.58, 1.0) *
              100.0;
      final double expectedOver =
          AnimationEvaluator.solveCubicBezierY(0.15, 0.68, -0.6, 0.32, 1.6) *
              100.0;
      final double expectedExtreme =
          AnimationEvaluator.solveCubicBezierY(0.15, 0.25, 25.0, 0.75, -25.0) *
              100.0;

      expect(eval.nodeStatesByComp[0][0].posX, closeTo(expectedStd, 0.2));
      expect(eval.nodeStatesByComp[0][1].posX, closeTo(expectedOver, 0.3));
      expect(eval.nodeStatesByComp[0][1].posX, lessThan(0.0));
      expect(eval.nodeStatesByComp[0][2].posX, closeTo(expectedExtreme, 1e-3));

      eval.evaluateClip(0, 51); // t = 0.85 -> LUT cache hit
      expect(eval.easingLutCacheSize, equals(2));
      expect(eval.nodeStatesByComp[0][1].posX, greaterThan(100.0));

      anim.dispose();
    });
  });

  group('AnimationRenderer gated _pruneStaleNestedState', () {
    test(
        'skips pruning on steady frames and cleans up stale nested renderers when nested runtimes change or are removed',
        () async {
      final VectorAnimationData doc = _buildDoc(
        strings: const <String>[
          'ParentComp',
          'ChildComp',
          'ParentSM',
          'ChildSM',
          'VM',
          'items',
          'inst',
          'ItemVM',
        ],
        geometries: <GeometryData>[
          GeometryData.rect(x: 0, y: 0, width: 20, height: 20),
        ],
        paints: const <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFF00AA00),
        ],
        compositions: const <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 100,
            height: 100,
            nodes: <NodeData>[
              // 0: solo switching between nested precomp (node 1) and empty group (node 2)
              NodeData(id: 0, kind: NodeKind.solo, soloActiveChild: 0),
              NodeData(
                id: 1,
                parentIndex: 0,
                kind: NodeKind.precomp,
                precompIndex: 1,
              ),
              NodeData(id: 2, parentIndex: 0, kind: NodeKind.group),
              // 3: ArtboardList host group
              NodeData(id: 3, kind: NodeKind.group),
            ],
          ),
          CompositionData(
            nameId: 1,
            width: 20,
            height: 20,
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
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            compositionIndex: 0,
            tracks: <TrackData>[],
          ),
          AnimationClipData(
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            compositionIndex: 1,
            tracks: <TrackData>[],
          ),
        ],
        stateMachines: const <StateMachineData>[
          StateMachineData(
            nameId: 2,
            compositionIndex: 0,
            inputs: <StateMachineInputData>[],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(kind: StateKind.animation, animationIndex: 0),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                ],
              ),
            ],
            listeners: <StateMachineListenerData>[],
          ),
          StateMachineData(
            nameId: 3,
            compositionIndex: 1,
            inputs: <StateMachineInputData>[],
            layers: <StateMachineLayerData>[
              StateMachineLayerData(
                states: <StateData>[
                  StateData(kind: StateKind.entry),
                  StateData(kind: StateKind.animation, animationIndex: 1),
                ],
                transitions: <StateTransitionData>[
                  StateTransitionData(fromStateIndex: 0, toStateIndex: 1),
                ],
              ),
            ],
            listeners: <StateMachineListenerData>[],
          ),
        ],
        viewModels: const <ViewModelDefData>[
          ViewModelDefData(
            nameId: 4,
            properties: <ViewModelPropertyData>[
              ViewModelPropertyData(
                nameId: 5,
                kind: ViewModelPropertyKind.list,
                refIndex: 1,
              ),
            ],
          ),
          ViewModelDefData(
            nameId: 7,
            properties: <ViewModelPropertyData>[],
          ),
        ],
        viewModelInstances: const <ViewModelInstanceData>[
          ViewModelInstanceData(
            nameId: 6,
            viewModelIndex: 0,
            values: <ViewModelInstanceValueData>[],
          ),
          ViewModelInstanceData(
            nameId: 6,
            viewModelIndex: 1,
            values: <ViewModelInstanceValueData>[],
          ),
        ],
        compositionViewModelIds: const <int>[0, 1],
        nestedStateMachines: const <NestedStateMachineData>[
          NestedStateMachineData(
            compositionIndex: 0,
            precompNodeIndex: 1,
            targetStateMachineIndex: 1,
          ),
        ],
        artboardLists: <ArtboardListData>[
          ArtboardListData(
            compositionIndex: 0,
            hostNodeIndex: 3,
            itemCompositionIndex: 1,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
            maxItems: 4,
          ),
        ],
      );

      final CompiledAnimation anim = CompiledAnimation.fromBytesSync(
        const VectorAnimationsCodec().encode(doc),
      );
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final StateMachineRunner sm = eval.createStateMachineRunner(0);
      eval.stateMachine = sm;
      final AnimationRenderer renderer = AnimationRenderer(
        animation: anim,
        evaluator: eval,
        enableStaticSubtreeCaching: false,
      );

      final ViewModelRuntime vm = eval.viewModelRuntime!;
      final LiveViewModelInstance itemA = LiveViewModelInstance(
        name: 'itemA',
        viewModelIndex: 1,
        def: anim.data.viewModels[1],
        data: anim.data,
      );
      final LiveViewModelInstance itemB = LiveViewModelInstance(
        name: 'itemB',
        viewModelIndex: 1,
        def: anim.data.viewModels[1],
        data: anim.data,
      );
      expect(vm.listAdd(<int>[0, 0], itemA), isTrue);

      // Advance + paint frame 1: populates 2 nested renderers (precomp + 1 list item).
      eval.advanceStateMachine(1 / 60);
      await _paintToRgba(renderer);
      expect(renderer.debugNestedRendererCount, equals(2));

      // Frame 2 establishes signature baseline for the 2 nested renderers.
      eval.advanceStateMachine(1 / 60);
      await _paintToRgba(renderer);
      final int prunesAtSteady = renderer.debugNestedPruneCount;
      expect(prunesAtSteady, greaterThanOrEqualTo(1));

      // Steady frames 3..5: nothing changed -> prune is skipped completely!
      for (int i = 0; i < 3; i++) {
        eval.advanceStateMachine(1 / 60);
        await _paintToRgba(renderer);
      }
      expect(renderer.debugNestedPruneCount, equals(prunesAtSteady));
      expect(renderer.debugNestedRendererCount, equals(2));

      // Replace the ArtboardList item with a new instance (same length = 1,
      // different identity): prune MUST detect identity change and dispose old!
      vm.listRemoveAt(<int>[0, 0], 0);
      expect(vm.listAdd(<int>[0, 0], itemB), isTrue);
      eval.advanceStateMachine(1 / 60);
      await _paintToRgba(renderer);
      expect(renderer.debugNestedPruneCount, equals(prunesAtSteady + 1));
      expect(renderer.debugNestedRendererCount, equals(2));

      // Hide nested precomp via solo AND empty the ArtboardList:
      // both nested runtimes disappear and prune disposes both renderers!
      eval.nodeStatesByComp[0][0].soloActiveChild = 1;
      vm.listRemoveAt(<int>[0, 0], 0);
      eval.advanceStateMachine(1 / 60);
      await _paintToRgba(renderer);
      expect(renderer.debugNestedPruneCount, equals(prunesAtSteady + 2));
      expect(renderer.debugNestedRendererCount, equals(0));

      renderer.dispose();
      expect(renderer.debugActiveResourceCount, equals(0));
      anim.dispose();
    });
  });
}
