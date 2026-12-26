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

IrDocument _dashLineDoc({
  required List<double> dashArray,
  double dashOffset = 0.0,
  CodecStrokeCap cap = CodecStrokeCap.butt,
  double strokeWidth = 6.0,
  bool closedRect = false,
  List<IrEffect>? effects,
  List<IrTrack>? tracks,
}) =>
    IrDocument(
      width: 128,
      height: 128,
      fps: 30,
      inPoint: 0,
      outPoint: 30,
      sourceFormat: 'test',
      geometries: <IrGeometry>[
        closedRect
            ? IrGeometry(
                kind: GeometryKind.rect,
                params: <double>[20.0, 20.0, 88.0, 88.0, 0.0],
              )
            : IrGeometry(
                kind: GeometryKind.staticPath,
                verbs: <int>[PathVerb.moveTo, PathVerb.lineTo],
                coordinates: <double>[12.0, 64.0, 116.0, 64.0],
              ),
      ],
      paints: <IrPaint>[
        IrPaint(
          style: CodecPaintStyle.stroke,
          color: 0xFFFFFFFF,
          strokeWidth: strokeWidth,
          strokeCap: cap,
          dashArray: dashArray,
          dashOffset: dashOffset,
        ),
      ],
      effects: effects,
      compositions: <IrComposition>[
        IrComposition(
          name: 'main',
          width: 128,
          height: 128,
          nodes: <IrNode>[
            IrNode(
              id: 0,
              name: 'dashed',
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

Future<Uint8List> _renderVanimRgba(
  IrDocument doc, {
  double frame = 0.0,
  int size = 128,
}) async {
  final Uint8List vanimBytes = const CodecEmitter().emitBytes(doc);
  final CompiledAnimation anim = await CompiledAnimation.fromBytes(vanimBytes);
  final AnimationEvaluator evaluator = AnimationEvaluator(anim);
  final AnimationRenderer renderer = AnimationRenderer(
    animation: anim,
    evaluator: evaluator,
  );
  try {
    evaluator.evaluateClip(0, frame);
    final ui.PictureRecorder rec = ui.PictureRecorder();
    final ui.Canvas canvas = ui.Canvas(
      rec,
      ui.Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
    );
    renderer.paint(canvas, currentFrame: frame);
    final ui.Picture pic = rec.endRecording();
    final ui.Image img = await pic.toImage(size, size);
    pic.dispose();
    try {
      final ByteData? bd =
          await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      expect(bd, isNotNull);
      return Uint8List.fromList(bd!.buffer.asUint8List());
    } finally {
      img.dispose();
    }
  } finally {
    renderer.dispose();
    anim.dispose();
  }
}

Future<Uint8List> _renderGpuRgba(
  FlutterGpuPipelineCache pipelines,
  Uint8List vgpuBytes, {
  double frame = 0.0,
  int size = 128,
  bool forceCpuFallback = false,
}) async {
  final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
    vgpuBytes,
    pipelines: pipelines,
  );
  final FlutterGpuRenderer renderer = FlutterGpuRenderer(
    anim,
    forceCpuComputeFallback: forceCpuFallback,
  );
  try {
    final ui.Image? img = await renderer.renderFrameAsync(frame, size, size);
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

double _rgbaRms(Uint8List a, Uint8List b) {
  expect(a.length, equals(b.length));
  double sumSq = 0.0;
  for (int i = 0; i < a.length; i++) {
    final double d = (a[i] - b[i]) / 255.0;
    sumSq += d * d;
  }
  return math.sqrt(sumSq / a.length);
}

Uint8List _checkerboardRgba(int size) {
  final Uint8List out = Uint8List(size * size * 4);
  for (int y = 0; y < size; y++) {
    for (int x = 0; x < size; x++) {
      final int v = ((x + y) & 1) == 0 ? 255 : 0;
      final int o = (y * size + x) * 4;
      out[o + 0] = v;
      out[o + 1] = v;
      out[o + 2] = v;
      out[o + 3] = 255;
    }
  }
  return out;
}

Future<Uint8List> _checkerboardPng(int size) async {
  final Uint8List rgba = _checkerboardRgba(size);
  final ui.ImmutableBuffer buf = await ui.ImmutableBuffer.fromUint8List(rgba);
  final ui.ImageDescriptor desc = ui.ImageDescriptor.raw(
    buf,
    width: size,
    height: size,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final ui.Codec codec = await desc.instantiateCodec();
  final ui.FrameInfo fi = await codec.getNextFrame();
  final ByteData? png =
      await fi.image.toByteData(format: ui.ImageByteFormat.png);
  fi.image.dispose();
  codec.dispose();
  desc.dispose();
  buf.dispose();
  return Uint8List.fromList(png!.buffer.asUint8List());
}

IrDocument _downscaledBitmapDoc(
  IrImageAsset asset, {
  double quadSize = 16.0,
  double offset = 24.0,
}) =>
    IrDocument(
      width: 64,
      height: 64,
      fps: 30,
      inPoint: 0,
      outPoint: 30,
      sourceFormat: 'svga',
      images: <IrImageAsset>[asset],
      compositions: <IrComposition>[
        IrComposition(
          name: 'main',
          width: 64,
          height: 64,
          nodes: <IrNode>[
            IrNode(
              id: 0,
              name: 'sprite',
              kind: NodeKind.image,
              imageId: 0,
              imageWidth: quadSize,
              imageHeight: quadSize,
              transform: IrTransform(posX: offset, posY: offset),
            ),
          ],
        ),
      ],
      animations: <IrAnimation>[
        IrAnimation(name: 'default', fps: 30, inPoint: 0, outPoint: 30),
      ],
    );

void main() {
  testWidgets(
      'Multi-segment dash-dot [14, 6, 4, 6] & dash-dot-dot [12, 4, 2, 4, 2, 4] match VANIM across caps',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();

      for (final List<double> pattern in <List<double>>[
        <double>[14, 6, 4, 6],
        <double>[12, 4, 2, 4, 2, 4],
        <double>[12, 4, 4], // odd length -> doubled [12, 4, 4, 12, 4, 4]
      ]) {
        for (final CodecStrokeCap cap in CodecStrokeCap.values) {
          final IrDocument doc = _dashLineDoc(
            dashArray: pattern,
            cap: cap,
            strokeWidth: 6.0,
          );
          final FlutterGpuOutput gpuOut = const FlutterGpuBackend().emit(doc);
          expect(gpuOut.warnings, isEmpty);
          final Uint8List vanimPx = await _renderVanimRgba(doc);
          final Uint8List gpuPx = await _renderGpuRgba(pipelines, gpuOut.bytes);
          final double rms = _rgbaRms(vanimPx, gpuPx);
          expect(
            rms,
            lessThan(0.03),
            reason: 'pattern=$pattern cap=$cap rms=$rms',
          );
        }
      }

      // Closed rectangle with dash-dot + round caps.
      final IrDocument closedDoc = _dashLineDoc(
        dashArray: <double>[14, 6, 4, 6],
        cap: CodecStrokeCap.round,
        closedRect: true,
      );
      final FlutterGpuOutput closedOut =
          const FlutterGpuBackend().emit(closedDoc);
      expect(closedOut.warnings, isEmpty);
      final double closedRms = _rgbaRms(
        await _renderVanimRgba(closedDoc),
        await _renderGpuRgba(pipelines, closedOut.bytes),
      );
      expect(closedRms, lessThan(0.04));
    });
  });

  testWidgets(
      'Animated dashOffset and animated multi-segment dashArray match VANIM on GPU and CPU fallback',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();

      // 1. Animated dashOffset on dash-dot [14, 6, 4, 6] with round caps.
      final IrDocument offsetDoc = _dashLineDoc(
        dashArray: <double>[14, 6, 4, 6],
        cap: CodecStrokeCap.round,
        tracks: <IrTrack>[
          IrTrack(
            targetKind: TrackTargetKind.paint,
            targetId: 0,
            property: AnimatedProperty.dashOffset,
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
                scalarValue: 24.0,
              ),
            ],
          ),
        ],
      );
      final FlutterGpuOutput offsetOut =
          const FlutterGpuBackend().emit(offsetDoc);
      expect(offsetOut.warnings, isEmpty);
      for (final double f in <double>[0.0, 15.0, 30.0]) {
        final Uint8List vanimPx = await _renderVanimRgba(offsetDoc, frame: f);
        final Uint8List gpuPx =
            await _renderGpuRgba(pipelines, offsetOut.bytes, frame: f);
        final Uint8List cpuPx = await _renderGpuRgba(
          pipelines,
          offsetOut.bytes,
          frame: f,
          forceCpuFallback: true,
        );
        expect(_rgbaRms(vanimPx, gpuPx), lessThan(0.03), reason: 'offset f=$f');
        expect(_rgbaRms(gpuPx, cpuPx), lessThan(0.005), reason: 'cpu f=$f');
      }

      // 2. Animated multi-segment dashArray ([16, 6, 4, 6] -> [8, 4, 10, 4]).
      final IrDocument animDashDoc = _dashLineDoc(
        dashArray: <double>[16, 6, 4, 6],
        cap: CodecStrokeCap.square,
        tracks: <IrTrack>[
          IrTrack(
            targetKind: TrackTargetKind.paint,
            targetId: 0,
            property: AnimatedProperty.dashArray,
            valueType: KeyframeValueType.floatList,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.floatList,
                floatListValue: <double>[16, 6, 4, 6],
              ),
              IrKeyframe(
                frame: 30,
                valueType: KeyframeValueType.floatList,
                floatListValue: <double>[8, 4, 10, 4],
              ),
            ],
          ),
        ],
      );
      final FlutterGpuOutput animDashOut =
          const FlutterGpuBackend().emit(animDashDoc);
      expect(animDashOut.warnings, isEmpty);
      for (final double f in <double>[0.0, 15.0, 30.0]) {
        final Uint8List vanimPx = await _renderVanimRgba(animDashDoc, frame: f);
        final Uint8List gpuPx =
            await _renderGpuRgba(pipelines, animDashOut.bytes, frame: f);
        final Uint8List cpuPx = await _renderGpuRgba(
          pipelines,
          animDashOut.bytes,
          frame: f,
          forceCpuFallback: true,
        );
        expect(
          _rgbaRms(vanimPx, gpuPx),
          lessThan(0.03),
          reason: 'animDash f=$f',
        );
        expect(_rgbaRms(gpuPx, cpuPx), lessThan(0.005));
      }

      // 3. Combined TrimPath + multi-segment dash-dot with round caps.
      final IrDocument trimDashDoc = _dashLineDoc(
        dashArray: <double>[14, 6, 4, 6],
        cap: CodecStrokeCap.round,
        effects: <IrEffect>[
          IrEffect(
              kind: EffectKind.trimPath, params: <double>[0.15, 0.85, 0.0]),
        ],
      );
      final FlutterGpuOutput trimDashOut =
          const FlutterGpuBackend().emit(trimDashDoc);
      expect(trimDashOut.warnings, isEmpty);
      expect(
        _rgbaRms(
          await _renderVanimRgba(trimDashDoc),
          await _renderGpuRgba(pipelines, trimDashOut.bytes),
        ),
        lessThan(0.03),
      );
    });
  });

  testWidgets(
      'Compile-time mipmaps eliminate minification aliasing on 1/8-scale checkerboard bitmap',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();

      final Uint8List pngBytes = await _checkerboardPng(128);
      final IrDocument doc = _downscaledBitmapDoc(
        IrImageAsset(
          name: 'checker_128',
          width: 128,
          height: 128,
          format: CodecImageFormat.png,
          bytes: pngBytes,
        ),
        quadSize: 16.0,
        offset: 24.0,
      );

      final FlutterGpuOutput noMipOut = const FlutterGpuBackend(
        options: FlutterGpuOptions(generateImageMipmaps: false),
      ).emit(doc);
      final FlutterGpuOutput mipOut = const FlutterGpuBackend(
        options: FlutterGpuOptions(generateImageMipmaps: true),
      ).emit(doc);

      // Verify uploaded GPU texture mipLevelCount.
      final FlutterGpuAnimation noMipAnim = await FlutterGpuAnimation.fromBytes(
        noMipOut.bytes,
        pipelines: pipelines,
      );
      final FlutterGpuAnimation mipAnim = await FlutterGpuAnimation.fromBytes(
        mipOut.bytes,
        pipelines: pipelines,
      );
      try {
        expect(noMipAnim.imageTextures.single.mipLevelCount, equals(1));
        if (pipelines.gpuContext.doesSupportManuallyMippedTextures) {
          expect(mipAnim.imageTextures.single.mipLevelCount, equals(7));
        }
      } finally {
        noMipAnim.dispose();
        mipAnim.dispose();
      }

      final Uint8List mipPx = await _renderGpuRgba(
        pipelines,
        mipOut.bytes,
        size: 64,
      );

      // Inspect interior pixels of the 16x16 quad at [24..40, 24..40]:
      // With trilinear mipmaps, the 128x128 black/white checkerboard downscaled
      // 8x must average cleanly to ~128 gray with near-zero pixel variance!
      if (pipelines.gpuContext.doesSupportManuallyMippedTextures) {
        double sum = 0.0;
        double sumSq = 0.0;
        int count = 0;
        for (int y = 26; y < 38; y++) {
          for (int x = 26; x < 38; x++) {
            final int o = (y * 64 + x) * 4;
            final double r = mipPx[o].toDouble();
            expect(mipPx[o + 3], equals(255));
            sum += r;
            sumSq += r * r;
            count++;
          }
        }
        final double mean = sum / count;
        final double stdDev =
            math.sqrt(math.max(0.0, sumSq / count - mean * mean));
        expect(mean, inInclusiveRange(118.0, 138.0));
        expect(stdDev, lessThan(8.0));
      }

      // Also verify raw RGBA8888 mipped bitmap uploads and renders cleanly.
      final IrDocument rgbaDoc = _downscaledBitmapDoc(
        IrImageAsset(
          name: 'checker_rgba',
          width: 64,
          height: 64,
          format: CodecImageFormat.rgba8888,
          bytes: _checkerboardRgba(64),
        ),
        quadSize: 8.0,
        offset: 28.0,
      );
      final FlutterGpuOutput rgbaMipOut = const FlutterGpuBackend(
        options: FlutterGpuOptions(generateImageMipmaps: true),
      ).emit(rgbaDoc);
      final Uint8List rgbaMipPx = await _renderGpuRgba(
        pipelines,
        rgbaMipOut.bytes,
        size: 64,
      );
      if (pipelines.gpuContext.doesSupportManuallyMippedTextures) {
        final int o = (32 * 64 + 32) * 4;
        expect(rgbaMipPx[o], inInclusiveRange(118, 138));
        expect(rgbaMipPx[o + 3], equals(255));
      }
    });
  });
}
