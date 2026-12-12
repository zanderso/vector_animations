// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';

Future<Uint8List> _renderWithTransform(
  CompiledAnimation anim, {
  required int width,
  required int height,
  double offsetX = 0.0,
  double offsetY = 0.0,
  double scale = 1.0,
}) async {
  final AnimationEvaluator eval = AnimationEvaluator(anim)
    ..evaluateClip(0, 0.0);
  final AnimationRenderer renderer = AnimationRenderer(
    animation: anim,
    evaluator: eval,
  );
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(
    rec,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  canvas
    ..translate(offsetX, offsetY)
    ..scale(scale, scale);
  renderer.paint(canvas, currentFrame: 0.0);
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

VectorAnimationData _buildLumaMatteDoc({required bool inverted}) {
  return VectorAnimationData(
    width: 100,
    height: 100,
    fps: 30,
    inPoint: 0,
    outPoint: 30,
    flags: CodecFlags.none,
    strings: const <String>[],
    images: const <ImageAssetData>[],
    geometries: <GeometryData>[
      GeometryData.rect(x: 0, y: 0, width: 100, height: 100), // 0: full source
      GeometryData.rect(
          x: 0, y: 0, width: 50, height: 100), // 1: left half white matte
      GeometryData.rect(
          x: 50, y: 0, width: 50, height: 100), // 2: right half 50% gray matte
    ],
    shaders: const <ShaderData>[],
    paints: <PaintData>[
      PaintData(
          style: CodecPaintStyle.fill, color: 0xFFFF0000), // 0: red source
      PaintData(style: CodecPaintStyle.fill, color: 0xFFFFFFFF), // 1: luma 1.0
      PaintData(
          style: CodecPaintStyle.fill, color: 0xFF808080), // 2: luma ~0.502
    ],
    textConfigs: const <TextConfigData>[],
    effects: const <EffectData>[],
    compositions: <CompositionData>[
      CompositionData(
        nameId: kNoResourceId,
        width: 100,
        height: 100,
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.shape,
            geometryIds: Uint16List.fromList(<int>[0]),
            paintIds: Uint16List.fromList(<int>[0]),
            matteMode: inverted ? MatteMode.lumaInverted : MatteMode.luma,
            matteSourceNodeIndex: 1,
          ),
          NodeData(
            id: 1,
            parentIndex: -1,
            kind: NodeKind.group,
            isMatteSource: true,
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
      ),
    ],
    animations: <AnimationClipData>[
      AnimationClipData(
        nameId: kNoResourceId,
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        loopMode: AnimationLoopMode.loop,
        tracks: const <TrackData>[],
      ),
    ],
    stateMachines: const <StateMachineData>[],
  );
}

VectorAnimationData _buildTintDoc({
  int blackColor = 0xFF0000FF,
  int whiteColor = 0xFF00FF00,
  double amount = 1.0,
  bool addBlur = false,
}) {
  return VectorAnimationData(
    width: 100,
    height: 100,
    fps: 30,
    inPoint: 0,
    outPoint: 30,
    flags: CodecFlags.none,
    strings: const <String>[],
    images: const <ImageAssetData>[],
    geometries: <GeometryData>[
      GeometryData.rect(x: 0, y: 0, width: 50, height: 100), // 0: black half
      GeometryData.rect(x: 50, y: 0, width: 50, height: 100), // 1: white half
    ],
    shaders: const <ShaderData>[],
    paints: <PaintData>[
      PaintData(style: CodecPaintStyle.fill, color: 0xFF000000),
      PaintData(style: CodecPaintStyle.fill, color: 0xFFFFFFFF),
    ],
    textConfigs: const <TextConfigData>[],
    effects: <EffectData>[
      EffectData(
        kind: EffectKind.tint,
        params: Float32List.fromList(<double>[amount]),
        intParams: Uint32List.fromList(<int>[blackColor, whiteColor]),
      ),
      if (addBlur)
        EffectData(
          kind: EffectKind.gaussianBlur,
          params: Float32List.fromList(<double>[2.0, 2.0]),
        ),
    ],
    compositions: <CompositionData>[
      CompositionData(
        nameId: kNoResourceId,
        width: 100,
        height: 100,
        nodes: <NodeData>[
          NodeData(
            id: 0,
            parentIndex: -1,
            kind: NodeKind.group,
            effectIds: Uint16List.fromList(
              addBlur ? <int>[0, 1] : <int>[0],
            ),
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
            paintIds: Uint16List.fromList(<int>[1]),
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
        tracks: const <TrackData>[],
      ),
    ],
    stateMachines: const <StateMachineData>[],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('T3.2 — GLSL luminance_matte.frag & tint_effect.frag alignment & alpha',
      () {
    test(
        'luma and lumaInverted mattes align accurately under offset=(37,53), scale=1.5, dpr=2.0',
        () async {
      for (final bool inverted in <bool>[false, true]) {
        final Uint8List bytes = const VectorAnimationsCodec()
            .encode(_buildLumaMatteDoc(inverted: inverted));
        final CompiledAnimation anim = await CompiledAnimation.fromBytes(bytes);

        // Render at combined scale = 1.5 * 2.0 (simulating scale=1.5 @ dpr=2.0) + offset (37, 53)
        const int outW = 400;
        const int outH = 400;
        final Uint8List rgba = await _renderWithTransform(
          anim,
          width: outW,
          height: outH,
          offsetX: 37.0,
          offsetY: 53.0,
          scale: 3.0,
        );
        anim.dispose();

        // Sample center of left half (comp x=25, y=50) -> canvas (37 + 75, 53 + 150) = (112, 203)
        // Sample center of right half (comp x=75, y=50) -> canvas (37 + 225, 53 + 150) = (262, 203)
        final (_, _, _, int leftA) = _px(rgba, outW, 112, 203);
        final (_, _, _, int rightA) = _px(rgba, outW, 262, 203);
        // Outside comp bounds (10, 10) must be transparent!
        final (_, _, _, int outsideA) = _px(rgba, outW, 10, 10);
        expect(outsideA, equals(0));

        if (!inverted) {
          expect(leftA, greaterThan(245));
          expect(rightA, inInclusiveRange(118, 138));
        } else {
          expect(leftA, lessThan(10));
          expect(rightA, inInclusiveRange(118, 138));
        }
      }
    });

    test(
        'tint shader aligns accurately under offset=(37,53), scale=1.5*2.0, honors alpha, and does not double-tint with blur',
        () async {
      // 1. Standalone tint with translucent whiteColor (alpha=0.5 -> 0x8000FF00)
      final Uint8List bytes = const VectorAnimationsCodec().encode(
        _buildTintDoc(
          blackColor: 0xFF0000FF, // opaque blue for black pixels
          whiteColor: 0x8000FF00, // 50% alpha green for white pixels
          amount: 1.0,
        ),
      );
      final CompiledAnimation anim = await CompiledAnimation.fromBytes(bytes);
      const int outW = 400;
      const int outH = 400;
      final Uint8List rgba = await _renderWithTransform(
        anim,
        width: outW,
        height: outH,
        offsetX: 37.0,
        offsetY: 53.0,
        scale: 3.0,
      );
      final bool usedGlsl = anim.tintEffectProgram != null;
      anim.dispose();

      // Left half (black -> opaque blue): (112, 203)
      final (int lr, int lg, int lb, int la) = _px(rgba, outW, 112, 203);
      expect(la, greaterThan(245));
      expect(lb, greaterThan(240));
      expect(lr, lessThan(10));
      expect(lg, lessThan(10));

      // Right half (white -> green; alpha=128 when GLSL shader loaded)
      final (int rr, int rg, int rb, int ra) = _px(rgba, outW, 262, 203);
      expect(rg, greaterThan(100));
      expect(rr, lessThan(10));
      expect(rb, lessThan(10));
      if (usedGlsl) {
        expect(ra, inInclusiveRange(120, 136));
      }

      // 2. Tint paired with gaussianBlur must NOT double-tint (amount=0.5 -> halfway blend, not 0.75!)
      final Uint8List blurTintBytes = const VectorAnimationsCodec().encode(
        _buildTintDoc(
          blackColor: 0xFF0000FF,
          whiteColor: 0xFF0000FF, // map everything toward pure blue at 50%
          amount: 0.5,
          addBlur: true,
        ),
      );
      final CompiledAnimation blurTintAnim =
          await CompiledAnimation.fromBytes(blurTintBytes);
      final Uint8List btRgba = await _renderWithTransform(
        blurTintAnim,
        width: 100,
        height: 100,
      );
      blurTintAnim.dispose();

      // Interior of white half (75, 50): 50% mix between white (255,255,255) and blue (0,0,255)
      // -> RGB should be (~128, ~128, 255), NOT double-tinted (~64, ~64, 255)!
      final (int br, int bg, int bb, int ba) = _px(btRgba, 100, 75, 50);
      expect(ba, greaterThan(245));
      expect(br, inInclusiveRange(115, 145));
      expect(bg, inInclusiveRange(115, 145));
      expect(bb, greaterThan(240));
    });
  });
}
