// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';

IrDocument _centeredSquareDoc({
  int color = 0xFFFF0000,
  double x = 40.0,
  double y = 40.0,
  double size = 48.0,
  List<IrEffect>? effects,
  List<IrNode>? extraPrefixNodes,
  List<IrTrack>? tracks,
}) {
  final int targetId = extraPrefixNodes?.length ?? 0;
  return IrDocument(
    width: 128,
    height: 128,
    fps: 30,
    inPoint: 0,
    outPoint: 30,
    sourceFormat: 'test',
    geometries: <IrGeometry>[
      IrGeometry(
        kind: GeometryKind.rect,
        params: <double>[x, y, size, size, 0.0],
      ),
    ],
    paints: <IrPaint>[
      IrPaint(style: CodecPaintStyle.fill, color: color),
    ],
    effects: effects,
    compositions: <IrComposition>[
      IrComposition(
        name: 'main',
        width: 128,
        height: 128,
        nodes: <IrNode>[
          ...?extraPrefixNodes,
          IrNode(
            id: targetId,
            name: 'square',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: effects == null
                ? null
                : List<int>.generate(effects.length, (int i) => i),
          ),
        ],
      ),
    ],
    animations: <IrAnimation>[
      IrAnimation(
        name: 'default',
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        tracks: tracks,
      ),
    ],
  );
}

Future<Uint8List> _renderRgba(
  FlutterGpuPipelineCache pipelines,
  Uint8List vgpuBytes, {
  double frame = 0.0,
}) async {
  final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
    vgpuBytes,
    pipelines: pipelines,
  );
  final FlutterGpuRenderer renderer = FlutterGpuRenderer(anim);
  try {
    final ui.Image? img = await renderer.renderFrameAsync(frame, 128, 128);
    expect(img, isNotNull);
    final ByteData? bd =
        await img!.toByteData(format: ui.ImageByteFormat.rawRgba);
    expect(bd, isNotNull);
    return Uint8List.fromList(bd!.buffer.asUint8List());
  } finally {
    renderer.dispose();
    anim.dispose();
  }
}

(int r, int g, int b, int a) _pixelAt(Uint8List rgba, int x, int y) {
  final int off = (y * 128 + x) * 4;
  return (rgba[off], rgba[off + 1], rgba[off + 2], rgba[off + 3]);
}

void main() {
  testWidgets(
      'Full 4x5 colorMatrix (blitMode 10) renders exact grayscale & invert pixels',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();

      // 1. Grayscale of solid red (255, 0, 0) -> (~54, ~54, ~54, 255)
      final FlutterGpuOutput grayOut = const FlutterGpuBackend().emit(
        _centeredSquareDoc(
          color: 0xFFFF0000,
          effects: <IrEffect>[
            IrEffect(
              kind: EffectKind.colorMatrix,
              params: <double>[
                0.2126, 0.7152, 0.0722, 0, 0, //
                0.2126, 0.7152, 0.0722, 0, 0, //
                0.2126, 0.7152, 0.0722, 0, 0, //
                0, 0, 0, 1, 0, //
              ],
            ),
          ],
        ),
      );
      expect(grayOut.warnings, isEmpty);
      final Uint8List grayPx = await _renderRgba(pipelines, grayOut.bytes);
      final (int gr, int gg, int gb, int ga) = _pixelAt(grayPx, 64, 64);
      expect(gr, inInclusiveRange(52, 56));
      expect(gg, inInclusiveRange(52, 56));
      expect(gb, inInclusiveRange(52, 56));
      expect(ga, equals(255));

      // 2. Invert of solid red (255, 0, 0) -> (0, 255, 255, 255)
      final FlutterGpuOutput invOut = const FlutterGpuBackend().emit(
        _centeredSquareDoc(
          color: 0xFFFF0000,
          effects: <IrEffect>[
            IrEffect(
              kind: EffectKind.colorMatrix,
              params: <double>[
                -1, 0, 0, 0, 255, //
                0, -1, 0, 0, 255, //
                0, 0, -1, 0, 255, //
                0, 0, 0, 1, 0, //
              ],
            ),
          ],
        ),
      );
      expect(invOut.warnings, isEmpty);
      final Uint8List invPx = await _renderRgba(pipelines, invOut.bytes);
      final (int ir, int ig, int ib, int ia) = _pixelAt(invPx, 64, 64);
      expect(ir, lessThanOrEqualTo(2));
      expect(ig, greaterThanOrEqualTo(253));
      expect(ib, greaterThanOrEqualTo(253));
      expect(ia, equals(255));

      // 3. Chained colorMatrix (invert) + fillOverlay (0% opacity) exercises
      //    mid-stage `_runMidCompositePass` with blitMode == 10.
      final FlutterGpuOutput chainedOut = const FlutterGpuBackend().emit(
        _centeredSquareDoc(
          color: 0xFFFF0000,
          effects: <IrEffect>[
            IrEffect(
              kind: EffectKind.colorMatrix,
              params: <double>[
                -1, 0, 0, 0, 255, //
                0, -1, 0, 0, 255, //
                0, 0, -1, 0, 255, //
                0, 0, 0, 1, 0, //
              ],
            ),
            IrEffect(
              kind: EffectKind.fillOverlay,
              params: <double>[0.0],
              intParams: <int>[0xFF000000],
            ),
          ],
        ),
      );
      final Uint8List chainedPx =
          await _renderRgba(pipelines, chainedOut.bytes);
      final (int cr, int cg, int cb, int ca) = _pixelAt(chainedPx, 64, 64);
      expect(cr, lessThanOrEqualTo(2));
      expect(cg, greaterThanOrEqualTo(253));
      expect(cb, greaterThanOrEqualTo(253));
      expect(ca, equals(255));
    });
  });

  testWidgets('Anisotropic gaussianBlur blurs each axis independently',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();

      // 1. Horizontal-only blur: sigmaX=12, sigmaY=0
      // Square covers x=[40..88], y=[40..88].
      final FlutterGpuOutput hOut = const FlutterGpuBackend().emit(
        _centeredSquareDoc(
          color: 0xFFFFFFFF,
          effects: <IrEffect>[
            IrEffect(
              kind: EffectKind.gaussianBlur,
              params: <double>[12.0, 0.0],
            ),
          ],
        ),
      );
      expect(hOut.warnings, isEmpty);
      final Uint8List hPx = await _renderRgba(pipelines, hOut.bytes);
      // Horizontal outside edge (32, 64) & (96, 64) should be blurred (alpha > 40)
      expect(_pixelAt(hPx, 32, 64).$4, greaterThan(40));
      expect(_pixelAt(hPx, 96, 64).$4, greaterThan(40));
      // Vertical outside edge (64, 36) & (64, 92) must stay crisp (alpha == 0)
      expect(_pixelAt(hPx, 64, 36).$4, equals(0));
      expect(_pixelAt(hPx, 64, 92).$4, equals(0));

      // 2. Vertical-only blur: sigmaX=0, sigmaY=12
      final FlutterGpuOutput vOut = const FlutterGpuBackend().emit(
        _centeredSquareDoc(
          color: 0xFFFFFFFF,
          effects: <IrEffect>[
            IrEffect(
              kind: EffectKind.gaussianBlur,
              params: <double>[0.0, 12.0],
            ),
          ],
        ),
      );
      expect(vOut.warnings, isEmpty);
      final Uint8List vPx = await _renderRgba(pipelines, vOut.bytes);
      // Vertical outside edge (64, 32) & (64, 96) should be blurred (alpha > 40)
      expect(_pixelAt(vPx, 64, 32).$4, greaterThan(40));
      expect(_pixelAt(vPx, 64, 96).$4, greaterThan(40));
      // Horizontal outside edge (36, 64) & (92, 64) must stay crisp (alpha == 0)
      expect(_pixelAt(vPx, 36, 64).$4, equals(0));
      expect(_pixelAt(vPx, 92, 64).$4, equals(0));

      // 3. Animated blurSigmaY + multi-stage sigmaX > 12 (sigmaX=16, sigmaY=0->12)
      final FlutterGpuOutput animOut = const FlutterGpuBackend().emit(
        _centeredSquareDoc(
          color: 0xFFFFFFFF,
          effects: <IrEffect>[
            IrEffect(
              kind: EffectKind.gaussianBlur,
              params: <double>[16.0, 0.0],
            ),
          ],
          tracks: <IrTrack>[
            IrTrack(
              targetKind: TrackTargetKind.effect,
              targetId: 0,
              property: AnimatedProperty.blurSigmaY,
              valueType: KeyframeValueType.scalar,
              keyframes: <IrKeyframe>[
                IrKeyframe(
                  frame: 0,
                  valueType: KeyframeValueType.scalar,
                  scalarValue: 0.0,
                ),
                IrKeyframe(
                  frame: 30,
                  valueType: KeyframeValueType.scalar,
                  scalarValue: 12.0,
                ),
              ],
            ),
          ],
        ),
      );
      final Uint8List animPx0 =
          await _renderRgba(pipelines, animOut.bytes, frame: 0.0);
      final Uint8List animPx30 =
          await _renderRgba(pipelines, animOut.bytes, frame: 30.0);
      // At frame 0 (sigmaY=0): top edge stays sharp; at frame 30 (sigmaY=12): blurred!
      expect(_pixelAt(animPx0, 64, 34).$4, equals(0));
      expect(_pixelAt(animPx30, 64, 34).$4, greaterThan(30));
    });
  });

  testWidgets('Legacy blitMode == 9 colorMatrix remains backwards compatible',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();

      // Compile a doc with colorMatrix, then patch its compositeOffscreen
      // command in-place to legacy blitMode == 9 (diagonal scale + bias).
      final FlutterGpuOutput baseOut = const FlutterGpuBackend().emit(
        _centeredSquareDoc(
          color: 0xFFFF0000,
          effects: <IrEffect>[
            IrEffect(
              kind: EffectKind.colorMatrix,
              params: <double>[
                1, 0, 0, 0, 0, //
                0, 1, 0, 0, 0, //
                0, 0, 1, 0, 0, //
                0, 0, 0, 1, 0, //
              ],
            ),
          ],
        ),
      );
      final VgpuData data = VgpuCodec.decode(baseOut.bytes);
      bool patched = false;
      for (int i = 0; i < data.commandCount; i++) {
        final int off = i * kVgpuCommandStride;
        if (data.commands[off] == VgpuCmdOp.compositeOffscreen &&
            data.commands[off + 3] == 10) {
          data.commands[off + 3] = 9; // legacy blitMode 9
          // color0: scale R=0.5 (~128), G=1.0 (255), B=1.0 (255), A=1.0 (255)
          data.commands[off + 8] =
              (0xFF << 24) | (128 << 16) | (255 << 8) | 255;
          // color1: bias R=0, G=64/255, B=0
          data.commands[off + 9] = (0xFF << 24) | (0 << 16) | (64 << 8) | 0;
          patched = true;
        }
      }
      expect(patched, isTrue);

      final Uint8List legacyBytes = VgpuCodec.encode(data);
      final Uint8List px = await _renderRgba(pipelines, legacyBytes);
      final (int r, int g, int b, int a) = _pixelAt(px, 64, 64);
      expect(r, inInclusiveRange(126, 130));
      expect(g, inInclusiveRange(62, 66));
      expect(b, lessThanOrEqualTo(2));
      expect(a, equals(255));
    });
  });

  testWidgets('dropShadow with track index >= 1023 evaluates animated tracks',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();

      final List<IrNode> prefixNodes = <IrNode>[];
      final List<IrTrack> tracks = <IrTrack>[];
      for (int i = 0; i < 1025; i++) {
        prefixNodes.add(IrNode(id: i, name: 'p$i', kind: NodeKind.group));
        tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: i,
            property: AnimatedProperty.opacity,
            valueType: KeyframeValueType.scalar,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 1.0,
              ),
              IrKeyframe(
                frame: 30,
                valueType: KeyframeValueType.scalar,
                scalarValue: 0.5,
              ),
            ],
          ),
        );
      }
      tracks.addAll(<IrTrack>[
        IrTrack(
          targetKind: TrackTargetKind.effect,
          targetId: 0,
          property: AnimatedProperty.position,
          valueType: KeyframeValueType.vec2,
          keyframes: <IrKeyframe>[
            IrKeyframe(
              frame: 0,
              valueType: KeyframeValueType.vec2,
              vec2X: 0.0,
              vec2Y: 0.0,
            ),
            IrKeyframe(
              frame: 30,
              valueType: KeyframeValueType.vec2,
              vec2X: 20.0,
              vec2Y: 0.0,
            ),
          ],
        ),
        IrTrack(
          targetKind: TrackTargetKind.effect,
          targetId: 0,
          property: AnimatedProperty.color,
          valueType: KeyframeValueType.color,
          keyframes: <IrKeyframe>[
            IrKeyframe(
              frame: 0,
              valueType: KeyframeValueType.color,
              colorValue: 0xFF0000FF,
            ),
            IrKeyframe(
              frame: 30,
              valueType: KeyframeValueType.color,
              colorValue: 0xFF00FF00,
            ),
          ],
        ),
        IrTrack(
          targetKind: TrackTargetKind.effect,
          targetId: 0,
          property: AnimatedProperty.blurSigmaX,
          valueType: KeyframeValueType.scalar,
          keyframes: <IrKeyframe>[
            IrKeyframe(
              frame: 0,
              valueType: KeyframeValueType.scalar,
              scalarValue: 0.0,
            ),
            IrKeyframe(
              frame: 30,
              valueType: KeyframeValueType.scalar,
              scalarValue: 2.0,
            ),
          ],
        ),
      ]);

      final FlutterGpuOutput out = const FlutterGpuBackend().emit(
        _centeredSquareDoc(
          color: 0xFFFF0000,
          extraPrefixNodes: prefixNodes,
          effects: <IrEffect>[
            IrEffect(
              kind: EffectKind.dropShadow,
              params: <double>[0.0, 0.0, 0.0],
              intParams: <int>[0xFF0000FF],
            ),
          ],
          tracks: tracks,
        ),
      );
      expect(out.warnings, isEmpty);

      // At frame 0: offset=(0,0), shadow hidden behind red square -> (98, 64) transparent
      final Uint8List px0 = await _renderRgba(pipelines, out.bytes, frame: 0.0);
      expect(_pixelAt(px0, 98, 64).$4, equals(0));

      // At frame 30: offset=(20,0), green shadow shifted right into x=[60..108] -> (98, 64) is green!
      final Uint8List px30 =
          await _renderRgba(pipelines, out.bytes, frame: 30.0);
      final (int sr, int sg, int sb, int sa) = _pixelAt(px30, 98, 64);
      expect(sa, greaterThan(180));
      expect(sg, greaterThan(180));
      expect(sr, lessThan(40));
      expect(sb, lessThan(40));
    });
  });
}
