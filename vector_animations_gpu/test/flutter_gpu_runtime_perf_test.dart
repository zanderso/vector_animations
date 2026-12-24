// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';

Uint8List _solidRgba2x2(int r, int g, int b, int a) => Uint8List.fromList(<int>[
      r,
      g,
      b,
      a,
      r,
      g,
      b,
      a,
      r,
      g,
      b,
      a,
      r,
      g,
      b,
      a,
    ]);

Future<Uint8List> _encodeSolidPng2x2(Color color) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final Canvas canvas = Canvas(rec);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 2, 2),
    Paint()..color = color,
  );
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(2, 2);
  pic.dispose();
  try {
    final ByteData? png = await img.toByteData(format: ui.ImageByteFormat.png);
    return png!.buffer.asUint8List();
  } finally {
    img.dispose();
  }
}

Future<Uint8List> _readImageRgba(ui.Image img) async {
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  return bd!.buffer.asUint8List();
}

void main() {
  testWidgets(
      'hasTopLevelProgBlend is precomputed once at load time and drives chunked W3C blend rendering',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();

      // 1. Plain animation without programmable blends -> hasTopLevelProgBlend == false.
      const String plainSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
  <rect x="0" y="0" width="64" height="64" fill="#2563EB"/>
</svg>
''';
      final Uint8List plainBytes = const VectorAnimationCompiler()
          .compileBytesToFlutterGpu(
            Uint8List.fromList(utf8.encode(plainSvg)),
            format: InputAnimationFormat.svg,
          )
          .bytes;
      final FlutterGpuAnimation plainAnim = await FlutterGpuAnimation.fromBytes(
        plainBytes,
        pipelines: pipelines,
      );
      expect(plainAnim.hasTopLevelProgBlend, isFalse);
      plainAnim.dispose();

      // 2. Animation with top-level CodecBlendMode.difference -> hasTopLevelProgBlend == true.
      final IrDocument progDoc = IrDocument(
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
      final FlutterGpuOutput progOut = const FlutterGpuBackend().emit(progDoc);
      final FlutterGpuAnimation progAnim = await FlutterGpuAnimation.fromBytes(
        progOut.bytes,
        pipelines: pipelines,
      );
      expect(progAnim.hasOffscreenCommands, isTrue);
      expect(progAnim.hasTopLevelProgBlend, isTrue);

      final FlutterGpuRenderer r = FlutterGpuRenderer(progAnim);
      final ui.Image? img = await r.renderFrameAsync(0.0, 64, 64);
      expect(img, isNotNull);
      final Uint8List px = await _readImageRgba(img!);
      img.dispose();
      // White difference Blue = Yellow (255, 255, 0)
      final int off = (32 * 64 + 32) * 4;
      expect(px[off], greaterThan(220));
      expect(px[off + 1], greaterThan(220));
      expect(px[off + 2], lessThan(30));
      expect(px[off + 3], equals(255));

      r.dispose();
      progAnim.dispose();
    });
  });

  testWidgets(
      'parallel embedded image decode preserves index order and deterministic error callbacks',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();
      final Uint8List greenPng =
          await _encodeSolidPng2x2(const Color(0xFF00FF00));

      final IrDocument doc = IrDocument(
        width: 64,
        height: 64,
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        sourceFormat: 'svga',
        images: <IrImageAsset>[
          IrImageAsset(
            name: 'img0_red_rgba',
            width: 2,
            height: 2,
            format: CodecImageFormat.rgba8888,
            bytes: _solidRgba2x2(255, 0, 0, 255),
          ),
          IrImageAsset(
            name: 'img1_corrupt_png',
            width: 2,
            height: 2,
            format: CodecImageFormat.png,
            bytes: Uint8List.fromList(<int>[1, 2, 3, 4, 5]),
          ),
          IrImageAsset(
            name: 'img2_green_png',
            width: 2,
            height: 2,
            format: CodecImageFormat.png,
            bytes: greenPng,
          ),
          IrImageAsset(
            name: 'img3_corrupt_jpeg',
            width: 2,
            height: 2,
            format: CodecImageFormat.jpeg,
            bytes: Uint8List.fromList(<int>[9, 8, 7, 6]),
          ),
          IrImageAsset(
            name: 'img4_blue_rgba',
            width: 2,
            height: 2,
            format: CodecImageFormat.rgba8888,
            bytes: _solidRgba2x2(0, 0, 255, 255),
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
                name: 'sprite_green_png',
                kind: NodeKind.image,
                imageId: 2,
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
      final List<int> errorIndices = <int>[];
      final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
        gpuOut.bytes,
        pipelines: pipelines,
        onImageDecodeError: (int idx, Object _, StackTrace __) {
          errorIndices.add(idx);
        },
      );

      expect(anim.imageTextures.length, equals(5));
      expect(anim.imageBindingSets.length, equals(5));
      expect(errorIndices, equals(<int>[1, 3]));
      expect(anim.loadWarnings.length, equals(2));
      expect(anim.loadWarnings[0], contains('#1'));
      expect(anim.loadWarnings[1], contains('#3'));

      // Verify image #2 (decoded asynchronously via instantiateImageCodec) is green.
      final FlutterGpuRenderer r = FlutterGpuRenderer(anim);
      final ui.Image? img = await r.renderFrameAsync(0.0, 64, 64);
      expect(img, isNotNull);
      final Uint8List px = await _readImageRgba(img!);
      img.dispose();
      final int off = (32 * 64 + 32) * 4;
      expect(px[off], lessThan(30));
      expect(px[off + 1], greaterThan(220));
      expect(px[off + 2], lessThan(30));
      expect(px[off + 3], equals(255));

      r.dispose();
      anim.dispose();
    });
  });

  testWidgets(
      'fromBytes overlaps pipeline load with VgpuCodec.decode and handles invalid bytes cleanly',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32">
  <rect x="0" y="0" width="32" height="32" fill="#10B981"/>
</svg>
''';
      final Uint8List validBytes = const VectorAnimationCompiler()
          .compileBytesToFlutterGpu(
            Uint8List.fromList(utf8.encode(svg)),
            format: InputAnimationFormat.svg,
          )
          .bytes;

      // pipelines == null path overlaps FlutterGpuPipelineCache.load() & VgpuCodec.decode.
      final FlutterGpuAnimation anim =
          await FlutterGpuAnimation.fromBytes(validBytes);
      expect(anim.size, equals(const ui.Size(32, 32)));
      anim.dispose();

      // Corrupt bytes with pipelines == null throw cleanly without leaking unhandled future error.
      await expectLater(
        FlutterGpuAnimation.fromBytes(Uint8List.fromList(<int>[0, 1, 2, 3])),
        throwsA(isA<Object>()),
      );
    });
  });

  testWidgets(
      'renderFrame short-circuits repeated paused frames safely with fresh ui.Image handles and invalidates on state mutations',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();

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
            bytes: _solidRgba2x2(255, 0, 0, 255),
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
      final FlutterGpuRenderer r = FlutterGpuRenderer(anim);

      // 1. Render initial frame async so GPU completes, then dispose handle #1.
      final ui.Image? img1 = await r.renderFrameAsync(0.0, 64, 64);
      expect(img1, isNotNull);
      final Uint8List px1 = await _readImageRgba(img1!);
      img1.dispose();
      expect(img1.debugDisposed, isTrue);

      // 2. Repeated renderFrame on the exact same (frame, w, h, revision) hits
      //    short-circuit and returns a FRESH non-disposed ui.Image handle!
      final ui.Image? img2 = r.renderFrame(0.0, 64, 64);
      expect(img2, isNotNull);
      expect(identical(img1, img2), isFalse);
      expect(img2!.debugDisposed, isFalse);
      final Uint8List px2 = await _readImageRgba(img2);
      expect(px2, equals(px1));
      img2.dispose();

      // 3. Two consecutive FlutterGpuAnimationPainter.paint() calls on the same
      //    paused frame succeed cleanly even though each paint() calls img.dispose().
      final FlutterGpuAnimationPainter painter = FlutterGpuAnimationPainter(
        renderer: r,
        frame: 0.0,
      );
      for (int i = 0; i < 2; i++) {
        final ui.PictureRecorder rec = ui.PictureRecorder();
        painter.paint(Canvas(rec), const Size(64, 64));
        rec.endRecording().dispose();
      }

      // 4. setImageRgba invalidates cache (red -> green) even at the same frame=0.0.
      r.setImageRgba(0, _solidRgba2x2(0, 255, 0, 255), 2, 2);
      final ui.Image? imgGreen = await r.renderFrameAsync(0.0, 64, 64);
      expect(imgGreen, isNotNull);
      final Uint8List pxGreen = await _readImageRgba(imgGreen!);
      imgGreen.dispose();
      final int centerOff = (32 * 64 + 32) * 4;
      expect(pxGreen[centerOff], lessThan(30));
      expect(pxGreen[centerOff + 1], greaterThan(220));

      // 5. setHidden invalidates cache -> transparent.
      r.setHidden(0, true);
      final ui.Image? imgHidden = await r.renderFrameAsync(0.0, 64, 64);
      expect(imgHidden, isNotNull);
      final Uint8List pxHidden = await _readImageRgba(imgHidden!);
      imgHidden.dispose();
      expect(pxHidden[centerOff + 3], equals(0));

      // 6. clearOverrides invalidates cache -> back to red.
      r.clearOverrides();
      final ui.Image? imgRestored = await r.renderFrameAsync(0.0, 64, 64);
      expect(imgRestored, isNotNull);
      final Uint8List pxRestored = await _readImageRgba(imgRestored!);
      imgRestored.dispose();
      expect(pxRestored[centerOff], greaterThan(220));
      expect(pxRestored[centerOff + 1], lessThan(30));

      // 7. Surface resize invalidates cache -> new dimensions.
      final ui.Image? imgSmall = r.renderFrame(0.0, 32, 32);
      expect(imgSmall, isNotNull);
      expect(imgSmall!.width, equals(32));
      expect(imgSmall.height, equals(32));
      imgSmall.dispose();

      // 8. Disposed renderer returns null cleanly from renderFrameAsync.
      r.dispose();
      expect(await r.renderFrameAsync(0.0, 64, 64), isNull);
      anim.dispose();
    });
  });
}
